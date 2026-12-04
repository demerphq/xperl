#!./perl

# Seeded stress of nonblocking PerlIO writes. Each case runs a writer
# through rounds of write_all and write calls with random sizes, zero-time
# probes, timeouts and cancellations, against a reader that reads in random
# sizes and is cancelled at random, over pipes and socket pairs, with and
# without :crlf and :encoding layers.
#
# Every round writes units tagged for that round, so once the reader has
# the whole stream it can split it back into rounds. Each round's part must
# be a prefix of what that round asked to write, and its length must be the
# progress the write reported: the count it returned, or the amount its
# timeout reported. A cancelled write reports nothing, so any prefix is
# accepted there.
#
# Set PERL_ASYNC_IO_STRESS to "seed" or "seed,cases" for a longer run.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all('requires ASCII') unless ord('A') == 65;
    skip_all('not on Windows') if $^O eq 'MSWin32';
}

use v5.40;
use async;
use XPerl::Async::IO ();
use Config;
use Errno qw(EAGAIN EWOULDBLOCK);
use IO::Handle ();
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
no warnings qw(experimental::builtin experimental::defer);

skip_all('requires the native Unix PerlIO adapter')
    unless XPerl::Async::IO::_perlio_available();

my ($seed, $cases) = split /,/, $ENV{PERL_ASYNC_IO_STRESS} // '';
$seed  //= 1;
$cases //= 12;
die "PERL_ASYNC_IO_STRESS must be SEED or SEED,CASES\n"
    unless $seed =~ /\A[0-9]+\z/ && $seed <= 0xffffffff
        && $cases =~ /\A[0-9]+\z/ && $cases > 0;

# A private generator, so a failing seed replays exactly.
my $random = 0 + $seed;
sub choose ($limit) {
    $random = (1664525 * $random + 1013904223) & 0xffffffff;
    return int(($random / 4294967296) * $limit);
}

my @history;
sub record ($message) {
    push @history, $message;
    shift @history while @history > 24;
}

sub endpoints ($socket) {
    my ($reader, $writer);
    if ($socket) {
        socketpair($reader, $writer, AF_UNIX, SOCK_STREAM, PF_UNSPEC)
            or die "socketpair: $!";
    }
    else {
        pipe($reader, $writer) or die "pipe: $!";
    }
    for my $handle ($reader, $writer) {
        defined IO::Handle::blocking($handle, 0) or die "nonblocking: $!";
    }
    return ($reader, $writer);
}

# Fill the kernel buffer so the first writes have to wait for the reader.
sub prefill ($writer) {
    my $length = 0;
    while (defined(my $count = syswrite($writer, 'p' x 4096))) {
        die 'prefill made no progress' unless $count;
        $length += $count;
    }
    die "prefill: $!" unless $! == EAGAIN || $! == EWOULDBLOCK;
    return 'p' x $length;
}

# The tag that starts each unit of a round. Tags never occur in a unit's
# body and differ between nearby rounds, so the stream splits unambiguously.
sub tag ($encoded, $round) {
    return chr(0x100 + $round) if $encoded;
    my @letters = ('A' .. 'Z', 'a' .. 'z');
    return $letters[$round % 52] . $letters[int($round / 52) % 52];
}

# Split the stream back into rounds. Returns the length in characters each
# round contributed, or a message describing the first inconsistency. The
# comparison runs on encoded bytes, where offsets cost nothing; a round's
# part ends at the first byte that differs from its chunk.
sub split_rounds ($stream, $chunks) {
    my @lengths;
    utf8::encode($stream);
    my $at = 0;
    for my $round (0 .. $#$chunks) {
        my $chunk = $chunks->[$round];
        utf8::encode($chunk);
        my $window = substr($stream, $at, length($chunk));
        my ($same) = ($window ^. substr($chunk, 0, length($window))) =~ /\A(\0*)/;
        # Neighbouring tags can share leading bytes, so step back to the
        # last whole character of the chunk.
        my $part = substr($chunk, 0, length($same));
        chop $part until utf8::decode(my $copy = $part);
        $at += length($part);
        utf8::decode($part);
        push @lengths, length($part);
    }
    return (undef, 'the stream has data that no round wrote at byte ' . $at)
        if $at != length($stream);
    return (\@lengths);
}

sub exercise ($case) {
    my $encoded = $case % 2;
    my $crlf = $case % 8 >= 4;
    my $socket = $Config{d_sockpair} && ($case % 4 >= 2);
    my $abort = !$encoded && !$crlf && $case % 6 == 0;
    my ($reader, $writer) = endpoints($socket);
    defer {
        local $@;
        local ${^ERROR_OBJ};
        eval { XPerl::Async::IO->close_now($writer) if defined fileno($writer) };
        eval { XPerl::Async::IO->close_now($reader) if defined fileno($reader) };
    }

    my $layers = ($crlf ? ':crlf' : '') . ($encoded ? ':encoding(UTF-8)' : '');
    binmode($reader, $layers) or die "reader layers: $!" if length($layers);
    my $body = $encoded ? "\x{20ac}\x{10000}\r\n\r" : "\0\x80\xff\r\n\r";
    my $read_operation = $encoded ? 'read' : 'read_bytes';
    my $write_operation = $encoded ? 'write' : 'write_bytes';
    my $write_all_operation = $encoded ? 'write_all' : 'write_all_bytes';
    my $rounds = 6 + choose(18);

    my ($prefix, $received) = ('', '');
    my (@chunks, @reported);
    my ($paused, $current_read, $closed, $aborted_at) = (1, undef, 0, undef);

    my $root = async sub () {
        # A read on an empty stream must time out at once with no wait, and
        # a waiting read must cancel cleanly.
        my $failure;
        try { await XPerl::Async::IO->$read_operation($reader, 1 + choose(16384), 0) }
        catch ($cause, $exception) { $failure = $exception }
        die 'empty read did not time out' unless $failure
            && $failure->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT');
        my $cancel_read = XPerl::Async::IO->$read_operation($reader, 1 + choose(16384), 5);
        await XPerl::Task->delay(0);
        die 'empty read did not suspend' unless $cancel_read->state eq 'waiting';
        $cancel_read->cancel;
        $failure = undef;
        try { await $cancel_read }
        catch ($cause, $exception) { $failure = $exception }
        die 'read cancellation lost its diagnostic' unless $failure
            && $failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED');
        die 'cancelled read retained a readiness registration'
            if keys %{$XPerl::Task::SCHEDULER->{io}};

        $prefix = prefill($writer);
        binmode($writer, $layers) or die "writer layers: $!" if length($layers);

        my $receive = (async sub () {
            while (1) {
                await XPerl::Task->delay(0) while $paused;
                $current_read = XPerl::Async::IO->$read_operation($reader, 1 + choose(16384), 5);
                my ($data, $failure);
                try { $data = await $current_read }
                catch ($cause, $exception) { $failure = $exception }
                $current_read = undef;
                if ($failure) {
                    die $failure unless $failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED');
                    next;
                }
                last unless length($data);
                $received .= $data;
                await XPerl::Task->delay(0) if choose(4) == 0;
            }
            return;
        })->();

        for my $round (0 .. $rounds - 1) {
            my $tag = tag($encoded, $round);
            my $chunk = ($tag . $body) x (1 + choose(int(65536 / length($tag . $body))));
            push @chunks, $chunk;

            # Mode 0 probes once without waiting, 1 is cancelled if it has
            # to wait, 2 waits, and 3 is a single write.
            my $mode = $round == 0 ? ($case % 3) : choose(4);
            $paused = 1;
            my $writing = $mode == 3
                ? XPerl::Async::IO->$write_operation($writer, $chunk, 5)
                : XPerl::Async::IO->$write_all_operation($writer, $chunk, $mode == 0 ? 0 : 5);
            await XPerl::Task->delay(0);
            my $aborting = $abort && $round == 0;
            if ($aborting) {
                XPerl::Async::IO->close_now($writer);
                $closed = 1;
                $aborted_at = $round;
            }
            elsif ($mode == 1 && !$writing->completed && !$writing->failed) {
                $writing->cancel;
            }
            $current_read->cancel
                if $current_read && $current_read->state eq 'waiting' && choose(3) == 0;
            $paused = 0;

            my ($count, $failure);
            try { $count = await $writing }
            catch ($cause, $exception) { $failure = $exception }
            if (!$failure) {
                die 'a completed write_all reported a short count'
                    if $mode != 3 && $count != length($chunk);
                $reported[$round] = $count;
            }
            elsif (my $timeout = $failure->find_diagnostic('ERROR_ASYNC_IO_TIMEOUT')) {
                $reported[$round] = $timeout->transferred;
            }
            elsif ($failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED')) {
                $reported[$round] = undef;
            }
            elsif (!$aborting || !$failure->has_diagnostic('ERROR_ASYNC_IO_FAILURE')) {
                die $failure;
            }
            record("round=$round mode=$mode asked=" . length($chunk) . ' reported='
                . ($reported[$round] // ($failure ? 'none' : '?')));
            die 'more than one readiness wait remains after the writer ends'
                if keys(%{$XPerl::Task::SCHEDULER->{io}}) > 1;
            last if $aborting;
            await XPerl::Task->delay(0);
        }
        unless ($closed) {
            await XPerl::Async::IO->close($writer, 5);
            $closed = 1;
        }
        $paused = 0;
        await $receive;
        die 'readiness registrations survived stream completion'
            if keys %{$XPerl::Task::SCHEDULER->{io}};
        return;
    };
    run($root->());

    die 'the reader lost or changed the prefilled bytes'
        unless substr($received, 0, length($prefix)) eq $prefix
            || (defined $aborted_at && $prefix =~ /\A\Q$received\E/);
    my ($lengths, $problem) = split_rounds(substr($received, length($prefix)), \@chunks);
    die $problem if $problem;
    for my $round (0 .. $#chunks) {
        next if defined $aborted_at && $round == $aborted_at;
        next unless defined $reported[$round];
        die "round $round reported $reported[$round] but the reader got $lengths->[$round]"
            unless $reported[$round] == $lengths->[$round];
    }
    XPerl::Async::IO->close_now($reader);
    record("case=$case encoded=$encoded crlf=$crlf socket=$socket abort=$abort complete");
    return;
}

local $SIG{ALRM} = sub { die "stress run timed out\n" };
alarm 60 + $cases;
for my $case (0 .. $cases - 1) {
    @history = ("seed=$seed case=$case");
    my $failure;
    try { exercise($case) }
    catch ($cause, $exception) { $failure = $exception }
    ok(!$failure, "seed $seed case $case") or diag(join("\n", @history, "$failure"));
}
alarm 0;

done_testing();
