#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('B');
    skip_all('requires Unix nonblocking PerlIO')
        if $^O eq 'MSWin32' || !$Config::Config{d_pipe};
}
use v5.40;
use async;
use XPerl::Async::IO;
use Errno qw(EAGAIN EWOULDBLOCK);
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
no warnings 'experimental::builtin';
skip_all('requires native PerlIO bindings') unless XPerl::Async::IO::_perlio_available();
alarm 30;

sub endpoints () {
    pipe(my $reader, my $writer) or die $!;
    return ($reader, $writer);
}

sub fill ($writer) {
    IO::Handle::blocking($writer, 0);
    my $length = 0;
    while (defined(my $count = syswrite($writer, 'f' x 4096))) {
        $length += $count;
    }
    die "fill: $!" unless $! == EAGAIN || $! == EWOULDBLOCK;
    return $length;
}

{
    my ($reader, $writer) = endpoints();
    syswrite($writer, 'abc') == 3 or die $!;
    CORE::read($reader, my $first, 1) == 1 or die $!;
    is($first, 'a', 'synchronous input primes PerlIO read-ahead');
    is(run(XPerl::Async::IO->read_bytes($reader, 2, 0)), 'bc',
        'async read consumes buffered input before polling the descriptor');
    is(run(XPerl::Async::IO->write_bytes($writer, 'x', 0)), 1,
        'a small buffered write completes without a newline');
    is(run(XPerl::Async::IO->read_bytes($reader, 1, 0)), 'x',
        'write completion drains the output buffer');
    XPerl::Async::IO->close_now($_) for ($writer, $reader);
}

SKIP: {
    skip('requires Unix socketpair and the APItest duplex fixture', 7)
        unless $Config::Config{d_sockpair} && eval { require XS::APItest; 1 };
    socketpair(my $local, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    $local = XS::APItest::perlio_duplex($local);
    syswrite($peer, 'abc') == 3 or die $!;
    is(run(XPerl::Async::IO->read_bytes($local, 1, 0)), 'a', 'a shared duplex stream retains read-ahead');
    my $ok = eval { run(XPerl::Async::IO->write_bytes($local, 'X', 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
        'a shared read buffer cannot be reused for output while input remains');
    is(run(XPerl::Async::IO->read_bytes($local, 2, 0)), 'bc', 'the rejected switch preserves unread input');
    is(run(XPerl::Async::IO->write_bytes($local, 'X', 0)), 1, 'output resumes after read-ahead is consumed');
    sysread($peer, my $bytes, 16) == 1 or die $!;
    is($bytes, 'X', 'consumed input is never echoed into output');
    XPerl::Async::IO->close_now($_) for ($local, $peer);

    socketpair($local, $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    IO::Handle::blocking($local, 0);
    IO::Handle::blocking($peer, 0);
    $local = XS::APItest::perlio_duplex($local);
    while (defined(syswrite($local, 'f' x 16384))) { }
    die $! unless $! == EAGAIN || $! == EWOULDBLOCK;
    print {$local} 'pending' or die $!;
    my @interests;
    my $wait = \&XPerl::Task::_io_wait;
    no warnings 'redefine';
    local *XPerl::Task::_io_wait = sub ($handle, $mask, @rest) {
        push @interests, $mask;
        return $wait->($handle, $mask, @rest);
    };
    my $root = async sub () {
        my $read = XPerl::Async::IO->read_bytes($local, 1, 2);
        await XPerl::Task->delay(0);
        is(XPerl::Task::_get_io($read) ? XPerl::Task::_get_io($read)->{interest} : $interests[0], 2,
            'the read registers the actual output readiness dependency');
        while (defined(sysread($peer, my $buffer, 16384))) { }
        syswrite($peer, 'r') == 1 or die $!;
        return await $read;
    };
    is(run($root->()), 'r', 'the read resumes after its pending output drains');
    XPerl::Async::IO->close_now($_) for ($local, $peer);
}

SKIP: {
    skip('requires Unix socketpair', 3) unless $Config::Config{d_sockpair};
    socketpair(my $local, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    syswrite($peer, 'abc') == 3 or die $!;
    is(run(XPerl::Async::IO->read_bytes($local, 1, 0)), 'a', 'a plaintext read can prefetch later protocol bytes');
    my $ok = eval { XPerl::Async::IO::_state($local); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
        'raw transport takeover rejects retained PerlIO data');
    is(run(XPerl::Async::IO->read_bytes($local, 2, 0)), 'bc', 'a rejected takeover preserves the retained bytes');
    XPerl::Async::IO->close_now($_) for ($local, $peer);
}

SKIP: {
    skip('requires native UTF-8 codec on ASCII', 3)
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    my ($reader, $writer) = endpoints();
    binmode($reader, ':encoding(UTF-8)') or die $!;
    syswrite($writer, "\xff") == 1 or die $!;
    my $bytes;
    {
        local $SIG{__WARN__} = sub { IO::Handle::blocking($reader, 1) };
        $bytes = run(XPerl::Async::IO->read_bytes($reader, 16, 0));
    }
    ok(length($bytes) > 0, 'a read delivers decoded bytes consumed before a permanent failure');
    IO::Handle::blocking($reader, 0);
    my $ok = eval { run(XPerl::Async::IO->read_bytes($reader, 16, 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
        'the retained error fails a later read');
    is(XPerl::Async::IO::_details(${^ERROR_OBJ})->{transferred}, 0,
        'the later failure does not count bytes already returned');
    XPerl::Async::IO->close_now($_) for ($writer, $reader);
}


SKIP: {
    skip('requires native UTF-8 codec on ASCII', 3)
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    require XPerl::Async::IO::BufferedReader;
    require XPerl::Async::IO::QueuedWriter;
    my ($input, $output) = endpoints();
    binmode($_, ':encoding(UTF-8)') or die $! for ($input, $output);
    my $expected = Encode::encode('UTF-8', "\x{20ac}\x{10000}\n");
    my $reader = XPerl::Async::IO::BufferedReader->new($input);
    my $root = async sub () {
        my $writer = XPerl::Async::IO::QueuedWriter->new($output);
        my $read = $reader->read_until("\n", 2);
        ok(await $writer->enqueue($expected), 'the queued writer admits internal UTF-8 bytes');
        is(await $writer->finish, length($expected), 'queued completion counts the native input bytes');
        return await $read;
    };
    is(run($root->()), $expected, 'the framing adapters honor their underlying encoding layers');
    XPerl::Async::IO->close_now($_) for ($output, $input);
}

SKIP: {
    skip('requires native UTF-8 codec on ASCII', 5)
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    my ($reader, $writer) = endpoints();
    binmode($_, ':raw:perlio:encoding(UTF-8)') or die $! for ($reader, $writer);
    my $payload = Encode::encode('UTF-8', "a\x{20ac}\x{10000}\n" x 131072);
    my $root = async sub () {
        my $receive = (async sub () {
            my $bytes = '';
            while (length(my $part = await XPerl::Async::IO->read_bytes($reader, 4093, 5))) {
                $bytes .= $part;
            }
            return $bytes;
        })->();
        await XPerl::Task->delay(0);
        is($receive->state, 'waiting', 'an encoded read suspends while a timer runs');
        is(await XPerl::Async::IO->write_all_bytes($writer, $payload, 5), length($payload),
            'encoded write_all counts accepted internal UTF-8 bytes');
        XPerl::Async::IO->close_now($writer);
        return await $receive;
    };
    my $received = run($root->());
    ok($received eq $payload, 'encoded backpressure preserves the full byte stream');
    ok(!utf8::is_utf8($received), 'the public byte API returns internal UTF-8 as bytes');
    is(run(XPerl::Async::IO->read_bytes($reader, 1, 0)), '', 'encoded EOF remains EOF');
    XPerl::Async::IO->close_now($reader);
}

for my $ending ('timeout', 'cancel') {
    my ($reader, $writer) = endpoints();
    my $filled = fill($writer);
    my $root = async sub () {
        my $write = XPerl::Async::IO->write_all_bytes($writer, 'tail', $ending eq 'timeout' ? 0 : undef);
        if ($ending eq 'cancel') {
            await XPerl::Task->delay(0);
            is($write->state, 'waiting', 'buffered output waits for transport space');
            $write->cancel;
        }
        my $ok = eval { await $write; 1 };
        my $exception = ${^ERROR_OBJ};
        ok(!$ok && $exception->has_diagnostic($ending eq 'timeout'
            ? 'ERROR_ASYNC_IO_TIMEOUT' : 'ERROR_ASYNC_TASK_CANCELLED'),
            "$ending ends the writer through the normal diagnostic framework");
        is($exception->find_diagnostic('ERROR_ASYNC_IO_TIMEOUT')->transferred, 4,
            'a drain timeout reports input accepted into the layer') if $ending eq 'timeout';
        is(scalar keys %{XPerl::Task::_sched_get_io($XPerl::Task::SCHEDULER)}, 0,
            "$ending removes the private readiness wait");
        my $receive = (async sub () {
            my $bytes = '';
            while (length(my $part = await XPerl::Async::IO->read_bytes($reader, 4096, 2))) {
                $bytes .= $part;
            }
            return $bytes;
        })->();
        is(await XPerl::Async::IO->flush($writer, 2), undef,
            "$ending releases the writer claim for a resumable flush");
        XPerl::Async::IO->close_now($writer);
        return await $receive;
    };
    is(run($root->()), ('f' x $filled) . 'tail',
        "$ending retains accepted output without dropping or duplicating it");
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    my $root = async sub () {
        my $read = XPerl::Async::IO->read_bytes($reader, 1, 2);
        await XPerl::Task->delay(0);
        binmode($reader, ':utf8') or die $!;
        syswrite($writer, 'x') == 1 or die $!;
        my $ok = eval { await $read; 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
            'a pending read rejects a newly unsupported layer stack');
        binmode($reader, ':raw') or die $!;
        return await XPerl::Async::IO->read_bytes($reader, 1, 0);
    };
    is(run($root->()), 'x', 'the rejected operation leaves input unconsumed');
    XPerl::Async::IO->close_now($_) for ($writer, $reader);
}

{
    my ($reader, $writer) = endpoints();
    close($reader);
    my $ok = eval { run(XPerl::Async::IO->write_bytes($writer, 'broken')); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
        'a native buffered flush reports a broken pipe without terminating the process');
    is(XPerl::Async::IO::_details(${^ERROR_OBJ})->{transferred}, 6,
        'the flush failure retains the accepted input count');
    ok(!XPerl::Async::IO->close_now($writer), 'guarded close safely reports its retained flush failure');
}

SKIP: {
    my ($reader, $writer) = endpoints();
    IO::Handle::blocking($_, 0) for ($reader, $writer);
    # Give the pipe room for more than one writer turn, so the writer has to
    # yield without a readiness wait. F_SETPIPE_SZ is 1031 on Linux.
    my $room = $^O eq 'linux' ? fcntl($writer, 1031, 1 << 20) : undef;
    skip 'requires a pipe with room for a whole writer turn', 4
        unless $room && $room >= 1 << 20;
    my $payload = 'abcd' x (512 * 1024);
    my ($received, $first, $most) = ('', undef, 0);
    my $root = async sub () {
        my $writing = XPerl::Async::IO->write_all_bytes($writer, $payload);
        # Drain between writer turns. Each drain sees what one turn wrote.
        # The drain checks $! in its own sub: fetching it leaves cleanup in
        # the current scope, which a yield cannot carry.
        my $drain = sub () {
            my $turn = 0;
            while (defined(my $count = sysread($reader, my $part, 65536))) {
                die 'unexpected EOF' unless $count;
                $received .= $part;
                $turn += $count;
            }
            die $! unless $! == EAGAIN || $! == EWOULDBLOCK;
            return $turn;
        };
        my $draining = (async sub () {
            while ($writing->state ne 'completed' && $writing->state ne 'failed') {
                my $turn = $drain->();
                $first //= $turn if $turn;
                $most = $turn if $turn > $most;
                builtin::cede();
            }
        })->();
        my $count = await $writing;
        await $draining;
        while (defined(my $count = sysread($reader, my $part, 65536)) ) {
            last unless $count;
            $received .= $part;
        }
        return $count;
    };
    is(run($root->()), length($payload), 'a continuously writable native stream completes');
    ok($first && $first < length($payload),
        'the native writer yields to other tasks before completing');
    cmp_ok($most, '<=', 8 * 65536, 'each native writer turn has bounded input progress');
    ok($received eq $payload, 'native fairness checkpoints preserve every byte');
    XPerl::Async::IO->close_now($_) for ($writer, $reader);
}

my $cr = chr utf8::unicode_to_native(0x0d);
my $lf = chr utf8::unicode_to_native(0x0a);
my $crlf = $cr . $lf;

{
    my ($reader, $writer) = endpoints();
    binmode($reader, ':crlf') or die $!;
    syswrite($writer, $cr) == 1 or die $!;
    my $ok = eval { run(XPerl::Async::IO->read_bytes($reader, 8, 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'),
        'a trailing CR waits instead of completing a read');
    my $root = async sub () {
        my $read = XPerl::Async::IO->read_bytes($reader, 8, 5);
        await XPerl::Task->delay(0);
        is($read->state, 'waiting', 'a retained CR waits again after timeout');
        $read->cancel;
        eval { await $read };
        ok(${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'a read retaining CR can be cancelled');
        syswrite($writer, "${lf}x$cr") == 3 or die $!;
        is(await XPerl::Async::IO->read_bytes($reader, 8, 5), "\nx",
            'retry after cancellation resolves CRLF once');
        await XPerl::Async::IO->close($writer);
        is(await XPerl::Async::IO->read_bytes($reader, 8, 5), $cr, 'EOF resolves a final bare CR');
        is(await XPerl::Async::IO->read_bytes($reader, 8, 5), '', 'a final CR is not repeated');
        await XPerl::Async::IO->close($reader);
    };
    run($root->());
}

for my $layers (':crlf', ':crlf:encoding(UTF-8)') {
    next if $layers =~ /encoding/
        && (ord('A') != 65 || !eval { require PerlIO::encoding; 1 });
    my ($reader, $writer) = endpoints();
    my $filled = fill($writer);
    binmode($writer, $layers) or die $!;
    my $payload = "boundary\n\r\n\0" x 20000;
    (my $expected = $payload) =~ s/\n/$crlf/g;
    my $root = async sub () {
        my $write = XPerl::Async::IO->write_all_bytes($writer, $payload, 5);
        await XPerl::Task->delay(0.01);
        is($write->state, 'waiting', "$layers output suspends under backpressure");
        my $receive = (async sub () {
            my $bytes = '';
            while (length(my $part = await XPerl::Async::IO->read_bytes($reader, 4096, 5))) {
                $bytes .= $part;
            }
            return $bytes;
        })->();
        is(await $write, length($payload), "$layers counts bytes before expansion");
        is(await XPerl::Async::IO->close($writer), 1, "$layers closes after draining");
        my $received = await $receive;
        is(length($received), $filled + length($expected), "$layers preserves expanded length");
        ok($received eq ('f' x $filled) . $expected, "$layers preserves the exact wire bytes");
        await XPerl::Async::IO->close($reader);
    };
    run($root->());
}

alarm 0;
# Encode's table codecs and its UTF-16 and UTF-32 codecs decode whatever
# part of a character a nonblocking read delivers, keeping the rest for
# the next read, and encode output the same way.
SKIP: {
    skip('requires Encode on ASCII', 24)
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    my %text = (
        'iso-8859-1' => "caf\x{e9}\n",
        'cp1252'     => "\x{20ac}5\n",
        'shiftjis'   => "\x{3042}\x{3044}x\n",
        'euc-jp'     => "\x{3042}x\n",
        'UTF-16'     => "a\x{1F600}\x{20ac}\n",
        'UTF-16LE'   => "a\x{1F600}\n",
        'UTF-32'     => "\x{20ac}\n",
        'UCS-2BE'    => "ab\x{e9}\n",
    );
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    for my $encoding (sort keys %text) {
        my $text = $text{$encoding};
        my $bytes = Encode::encode($encoding, $text);
        my ($reader, $writer) = endpoints();
        binmode($reader, ":encoding($encoding)") or die $!;
        binmode($writer);
        $writer->autoflush(1);
        my $root = async sub () {
            my $line = (async sub () { await XPerl::Async::IO->readline($reader, 5) })->();
            for my $byte (split //, $bytes) {
                print {$writer} $byte;
                await XPerl::Task->delay(0.002);
            }
            return await $line;
        };
        is(run($root->()), $text, "$encoding input arriving a byte at a time decodes");
        close $_ for $reader, $writer;

        ($reader, $writer) = endpoints();
        binmode($writer, ":encoding($encoding)") or die $!;
        $root = async sub () {
            await XPerl::Async::IO->write_all($writer, $text, 5);
            await XPerl::Async::IO->finish($writer, 5);
            return 1;
        };
        ok(run($root->()), "$encoding output is written");
        close $writer;
        binmode($reader);
        is(Encode::decode($encoding, do { local $/; <$reader> }), $text,
            "$encoding output encodes as Encode does");
        close $reader;
    }
    is("@warnings", '', 'partial characters between reads do not warn');
}

# Input that ends inside a character fails, as the error PerlIO records
# for a synchronous read.
SKIP: {
    skip('requires Encode on ASCII', 2)
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    for my $case (['shiftjis', "a\x82"], ['UTF-16LE', "a\0b"]) {
        my ($encoding, $bytes) = @$case;
        my ($reader, $writer) = endpoints();
        binmode($reader, ":encoding($encoding)") or die $!;
        syswrite($writer, $bytes) == length($bytes) or die $!;
        close $writer;
        local $SIG{__WARN__} = sub {};
        my $ok = eval { run(XPerl::Async::IO->slurp($reader, 5)); 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
            "$encoding input truncated inside a character fails");
        close $reader;
    }
}

# Perl code that replaces a codec method could do anything during a read,
# so such a codec is refused.
SKIP: {
    skip('requires Encode on ASCII', 1)
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    fresh_perl_is(<<'PERL', 'refused', {}, 'a replaced table codec method is refused');
use v5.40;
use async;
use XPerl::Async::IO;
no warnings qw(redefine experimental::builtin);
require Encode;
my $decode = \&Encode::XS::decode;
*Encode::XS::decode = sub { goto &$decode };
pipe(my $reader, my $writer) or die $!;
binmode($reader, ':encoding(iso-8859-1)') or die $!;
syswrite($writer, "x\n");
my $ok = eval { run(XPerl::Async::IO->readline($reader, 5)); 1 };
print $ok ? 'accepted' : 'refused';
PERL
}

done_testing();
