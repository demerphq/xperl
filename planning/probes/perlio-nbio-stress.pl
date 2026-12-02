#!./perl
use v5.40;
use async;
use XPerl::Async::IO ();
use Config;
use Errno qw(EAGAIN EWOULDBLOCK);
use IO::Handle ();
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
no warnings qw(experimental::builtin experimental::defer);

my ($seed, $cases) = @ARGV;
$seed //= 1;
$cases //= 100;
die "Usage: $0 [seed [cases]]\n"
    unless @ARGV <= 2 && $seed =~ /\A[0-9]+\z/ && $seed <= 0xffffffff
        && $cases =~ /\A[0-9]+\z/ && $cases > 0;
die "Requires the native Unix PerlIO adapter and ASCII\n"
    unless $^O ne 'MSWin32' && ord('A') == 65 && XPerl::Async::IO::_perlio_available();

my $random = 0 + $seed;
sub choose ($limit) {
    $random = (1664525 * $random + 1013904223) & 0xffffffff;
    return int(($random / 4294967296) * $limit);
}

my %stats = (timeouts => 0, cancels => 0, read_timeouts => 0, read_cancels => 0,
    aborts => 0, accepted => 0, received => 0);
my @history;
sub record ($message) {
    push @history, $message;
    shift @history while @history > 16;
}

sub endpoints ($socket) {
    my ($reader, $writer);
    if ($socket) {
        socketpair($reader, $writer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die "socketpair: $!";
    }
    else {
        pipe($reader, $writer) or die "pipe: $!";
    }
    for my $handle ($reader, $writer) {
        defined IO::Handle::blocking($handle, 0) or die "nonblocking: $!";
    }
    return ($reader, $writer);
}

sub prefill ($writer) {
    my $length = 0;
    while (defined(my $count = syswrite($writer, 'p' x 4096))) {
        die 'prefill made no progress' unless $count;
        $length += $count;
    }
    die "prefill: $!" unless $! == EAGAIN || $! == EWOULDBLOCK;
    return 'p' x $length;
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
    my $prefix = '';
    my $layers = ($crlf ? ':crlf' : '') . ($encoded ? ':encoding(UTF-8)' : '');
    binmode($reader, $layers) or die "reader layers: $!" if length($layers);
    my $unit = $encoded ? "a\x{20ac}\x{10000}\r\n\r"
                        : "a\0\x80\xff\r\n\r";
    my $read_operation = $encoded ? 'read' : 'read_bytes';
    my $write_operation = $encoded ? 'write' : 'write_bytes';
    my $write_all_operation = $encoded ? 'write_all' : 'write_all_bytes';
    my $payload = $unit x (4096 + choose(8192));
    my ($accepted, $received) = ('', '');
    my ($paused, $current_read, $closed) = (1, undef, 0);
    my $native_write = \&XPerl::Async::IO::Worker::_perlio_write;
    no warnings 'redefine';
    # Cancellation deliberately hides progress from the public caller. The
    # oracle observes accepted input at the native boundary without changing it.
    local *XPerl::Async::IO::Worker::_perlio_write = sub ($stream, $bytes, $offset, @mode) {
        my $result = $native_write->($stream, $bytes, $offset, @mode);
        my $piece = substr($bytes, $offset, $result->{transferred});
        die 'text write accepted an incomplete internal character'
            if $encoded && !utf8::decode($piece);
        $accepted .= $piece;
        return $result;
    };

    my $root = async sub () {
        my $failure;
        try { await XPerl::Async::IO->$read_operation($reader, 1 + choose(16384), 0) }
        catch ($cause, $exception) { $failure = $exception }
        die 'empty read did not time out' unless $failure
            && $failure->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT');
        ++$stats{read_timeouts};
        my $cancel_read = XPerl::Async::IO->$read_operation($reader, 1 + choose(16384), 5);
        await XPerl::Task->delay(0);
        die 'empty read did not suspend' unless $cancel_read->state eq 'waiting';
        $cancel_read->cancel;
        $failure = undef;
        try { await $cancel_read }
        catch ($cause, $exception) { $failure = $exception }
        die 'read cancellation lost its diagnostic' unless $failure
            && $failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED');
        ++$stats{read_cancels};
        die 'cancelled read retained a readiness registration'
            if keys %{$XPerl::Task::SCHEDULER->{io}};
        $prefix = prefill($writer);
        binmode($writer, $layers) or die "writer layers: $!" if length($layers);
        my $receive = (async sub () {
            while (1) {
                await XPerl::Task->delay(0) while $paused;
                $current_read = XPerl::Async::IO->$read_operation($reader, 1 + choose(16384), 5);
                my ($bytes, $failure);
                try { $bytes = await $current_read }
                catch ($cause, $exception) { $failure = $exception }
                $current_read = undef;
                if ($failure) {
                    die $failure unless $failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED');
                    ++$stats{read_cancels};
                    next;
                }
                last unless length($bytes);
                $received .= $bytes;
                record('read ' . length($bytes));
                await XPerl::Task->delay(0) if choose(4) == 0;
            }
            return;
        })->();

        my $round = 0;
        while (length($accepted) < length($payload)) {
            die 'too many rounds without completing input' if ++$round > 2000;
            my $before = length($accepted);
            my $chunk = substr($payload, $before, 1 + choose(65536));
            my $mode = $round == 1 ? ($case % 3) : choose(4);
            $paused = 1;
            my $writing = $mode == 3
                ? XPerl::Async::IO->$write_operation($writer, $chunk, 5)
                : XPerl::Async::IO->$write_all_operation($writer, $chunk, $mode == 0 ? 0 : 5);
            await XPerl::Task->delay(0);
            my $aborting = $abort && $round == 1;
            if ($aborting) {
                XPerl::Async::IO->close_now($writer);
                $closed = 1;
                ++$stats{aborts};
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
            my $progress = length($accepted) - $before;
            record("round=$round mode=$mode requested=" . length($chunk)
                . " accepted=$progress status=" . ($failure ? 'failed' : 'done'));
            if ($failure) {
                if (my $timeout = $failure->find_diagnostic('ERROR_ASYNC_IO_TIMEOUT')) {
                    die 'timeout misreports accepted input' unless $timeout->transferred == $progress;
                    ++$stats{timeouts};
                }
                elsif ($failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED')) {
                    ++$stats{cancels};
                }
                elsif (!$aborting || !$failure->has_diagnostic('ERROR_ASYNC_IO_FAILURE')) {
                    die $failure;
                }
            }
            else {
                die 'successful write misreports accepted input' unless $count == $progress;
            }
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
    my $expected = $prefix . $accepted;
    if ($abort) {
        die 'aborted stream lost bytes already accepted by the kernel'
            if length($received) < length($prefix);
        die 'aborted stream contains bytes outside the accepted prefix'
            unless $received eq substr($expected, 0, length($received));
    }
    else {
        die 'accepted input is not the complete payload' unless $accepted eq $payload;
        die 'stream lost, duplicated or changed bytes' unless $received eq $expected;
    }
    $stats{accepted} += length($accepted);
    $stats{received} += length($received);
    XPerl::Async::IO->close_now($reader);
    record("case=$case encoded=$encoded crlf=$crlf socket=$socket abort=$abort complete");
}

$SIG{ALRM} = sub { die "stress run timed out\n" };
alarm 120;
for my $case (0 .. $cases - 1) {
    @history = ("seed=$seed case=$case");
    my $failure;
    try { exercise($case) }
    catch ($cause, $exception) { $failure = $exception }
    if ($failure) {
        print STDERR "seed=$seed case=$case\n";
        print STDERR join("\n", @history), "\n";
        die $failure;
    }
}
alarm 0;
say "nbio stress seed=$seed cases=$cases ",
    join(' ', map { "$_=$stats{$_}" } sort keys %stats);
