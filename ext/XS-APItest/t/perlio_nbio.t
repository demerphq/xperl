#!./perl
use strict;
use warnings;
use Config;
use Test::More;
use XS::APItest ();
use Errno qw(EAGAIN EWOULDBLOCK EIO);

plan skip_all => 'requires nonblocking Unix pipes and PerlIO'
    unless $Config{useperlio} && $Config{d_fcntl} && $Config{d_pipe}
        && $^O ne 'MSWin32';
plan skip_all => 'requires IO::Handle'
    unless eval { require IO::Handle; 1 };
$SIG{ALRM} = sub { die "nonblocking PerlIO test timed out\n" };
alarm 30;

use constant {
    ERROR => -1, UNSUPPORTED => -2, WAIT => 0, PROGRESS => 1, EOF => 2,
    DONE => 3, READ => 1, WRITE => 2, FINISH => 4,
};

sub would_block {
    return $_[0] == EAGAIN || $_[0] == EWOULDBLOCK;
}

my $cr = chr utf8::unicode_to_native(0x0d);
my $lf = chr utf8::unicode_to_native(0x0a);
my $crlf = $cr . $lf;

sub pipes {
    pipe(my $reader, my $writer) or die "pipe: $!";
    for my $handle ($reader, $writer) {
        binmode($handle, ':raw:perlio') or die "binmode: $!";
        defined IO::Handle::blocking($handle, 0) or die "nonblocking: $!";
    }
    return ($reader, $writer);
}

sub no_wait {
    my ($result, $label) = @_;
    is($result->{fd}, -1, "$label has no wait descriptor");
    is($result->{events}, 0, "$label has no wait interest");
}

subtest 'eligibility and explicit read outcomes' => sub {
    my ($reader, $writer) = pipes();
    is(XS::APItest::perlio_nbio_capabilities($reader), READ, 'read end supports layered reads');
    is(XS::APItest::perlio_nbio_capabilities($writer), WRITE | FINISH, 'write end supports layered writes and finish');
    IO::Handle::blocking($reader, 1);
    my $result = XS::APItest::perlio_nbio_read($reader, 8);
    is($result->{status}, UNSUPPORTED, 'blocking descriptor is rejected before reading');
    is($result->{transferred}, 0, 'a rejected read consumes no input');
    no_wait($result, 'rejection');
    IO::Handle::blocking($reader, 0);

    $result = XS::APItest::perlio_nbio_read($reader, 0);
    is($result->{status}, PROGRESS, 'an empty read succeeds without testing EOF');
    is($result->{transferred}, 0, 'an empty read transfers nothing');
    $result = XS::APItest::perlio_nbio_read($reader, 8);
    is($result->{status}, WAIT, 'an empty open pipe requests a wait');
    is($result->{fd}, fileno($reader), 'wait identifies the descriptor');
    is($result->{events}, READ, 'wait identifies read interest');
    is($result->{error}, 0, 'waiting is not an error');

    syswrite($writer, 'abc') == 3 or die "write: $!";
    $result = XS::APItest::perlio_nbio_read($reader, 8);
    is($result->{status}, PROGRESS, 'a short read reports progress');
    is($result->{data}, 'abc', 'a short read returns its bytes');
    is($result->{transferred}, 3, 'a short read accounts for progress');
    no_wait($result, 'progress');
    close($writer) or die "close writer: $!";
    $result = XS::APItest::perlio_nbio_read($reader, 8);
    is($result->{status}, EOF, 'a drained closed pipe reports EOF');
    no_wait($result, 'EOF');
    close($reader) or die "close reader: $!";
    $result = XS::APItest::perlio_nbio_read($reader, 8);
    is($result->{status}, ERROR, 'a closed handle reports failure');
};

subtest 'CRLF waits preserve newline translation' => sub {
    for my $layers (':crlf', ':crlf:perlio', ':crlf:encoding(UTF-8)') {
        next if $layers =~ /encoding/
            && (ord('A') != 65 || !eval { require PerlIO::encoding; 1 });
        my ($reader, $writer) = pipes();
        binmode($reader, $layers) or die "binmode $layers: $!";
        is(XS::APItest::perlio_nbio_capabilities($reader), READ,
            "$layers supports native reads");
        syswrite($writer, $cr) == 1 or die "write: $!";
        my $result = XS::APItest::perlio_nbio_read($reader, 8);
        is($result->{status}, WAIT, "$layers retains an incomplete CRLF");
        is($result->{transferred}, 0, 'pending CR delivers no bytes');
        is($result->{events}, READ, 'pending CR requests read readiness');
        syswrite($writer, "${lf}end$cr") == 5 or die "write: $!";
        $result = XS::APItest::perlio_nbio_read($reader, 8);
        is($result->{data}, "\nend", 'read resolves CRLF and retains the next CR');
        close($writer) or die "close writer: $!";
        $result = XS::APItest::perlio_nbio_read($reader, 8);
        is($result->{data}, $cr, 'EOF delivers a bare CR');
        is(XS::APItest::perlio_nbio_read($reader, 8)->{status}, EOF,
            'EOF follows the bare CR');
    }
};

subtest 'CRLF finish drains expanded output once' => sub {
    my ($reader, $writer) = pipes();
    binmode($writer, ':crlf') or die "binmode crlf: $!";
    is(XS::APItest::perlio_nbio_capabilities($writer), WRITE | FINISH,
        'CRLF supports writes and finish');
    my $result = XS::APItest::perlio_nbio_write($writer, "a\nb\r\n");
    is($result->{transferred}, 5, 'write counts input bytes before expansion');
    is(XS::APItest::perlio_nbio_finish($writer)->{status}, DONE,
        'finish drains CRLF output');
    is(XS::APItest::perlio_nbio_finish($writer)->{status}, DONE,
        'CRLF finish is idempotent');
    is(sysread($reader, my $wire, 32), 7, 'read the expanded bytes');
    is($wire, "a${crlf}b${cr}$crlf", 'finish preserves the exact expansion');
};

subtest 'shared CRLF buffers preserve read-ahead on a direction change' => sub {
    plan skip_all => 'requires Unix socketpair'
        unless $Config{d_sockpair} && eval { require Socket; 1 };
    socketpair(my $local, my $peer, Socket::AF_UNIX(), Socket::SOCK_STREAM(), 0)
        or die "socketpair: $!";
    $local = XS::APItest::perlio_duplex($local);
    IO::Handle::blocking($local, 0);
    binmode($local, ':crlf') or die "binmode crlf: $!";
    syswrite($peer, "a${crlf}b") == 4 or die "write: $!";
    is(XS::APItest::perlio_nbio_read($local, 1)->{data}, 'a',
        'a shared CRLF buffer retains read-ahead');
    is(XS::APItest::perlio_nbio_capabilities($local), READ,
        'unread CRLF input withholds output capabilities');
    is(XS::APItest::perlio_nbio_write($local, 'X')->{status}, UNSUPPORTED,
        'a direction change cannot overwrite input');
    is(XS::APItest::perlio_nbio_finish($local)->{status}, UNSUPPORTED,
        'finish cannot overwrite unread input');
    is(XS::APItest::perlio_nbio_read($local, 2)->{data}, "\nb",
        'rejected output preserves translated input');
    is(XS::APItest::perlio_nbio_write($local, "X\n")->{transferred}, 2,
        'a drained CRLF buffer switches to output');
    is(XS::APItest::perlio_nbio_finish($local)->{status}, DONE,
        'finish drains output after changing direction');
    sysread($peer, my $wire, 32) == 3 or die "read: $!";
    is($wire, "X$crlf", 'the direction change never echoes input');
};

subtest 'old method tables remain usable and unsupported' => sub {
    my ($reader, $writer) = pipes();
    XS::APItest::perlio_legacy_layer($reader);
    syswrite($writer, 'untouched') == 9 or die "write: $!";
    my $result = XS::APItest::perlio_nbio_read($reader, 9);
    is($result->{status}, UNSUPPORTED, 'a legacy layer has no implicit capability');
    is($result->{transferred}, 0, 'an unsupported layer is not called');
    is(sysread($reader, my $bytes, 9), 9, 'the descriptor still holds the input');
    is($bytes, 'untouched', 'unsupported stacks do not consume input');
};

subtest 'unbuffered descriptors and rejected transforms' => sub {
    my ($reader, $writer) = pipes();
    binmode($reader, ':pop') or die "pop: $!";
    is(XS::APItest::perlio_nbio_capabilities($reader), READ, 'a bare unix layer is supported');
    is(XS::APItest::perlio_nbio_read($reader, 1)->{status}, WAIT,
        'an unbuffered read has the same wait contract');
    binmode($reader, ':perlio:utf8') or die "utf8 flag: $!";
    is(XS::APItest::perlio_nbio_read($reader, 1)->{status}, UNSUPPORTED,
        'a UTF-8 flag alone does not qualify as a decoder');

    open(my $file, '+>', undef) or die "temporary file: $!";
    binmode($file, ':raw:perlio') or die "file binmode: $!";
    IO::Handle::blocking($file, 0);
    is(XS::APItest::perlio_nbio_read($file, 1)->{status}, UNSUPPORTED,
        'regular files are rejected even with O_NONBLOCK');
};

subtest 'a checked descriptor is checked again after it changes' => sub {
    require POSIX;
    my ($reader, $writer) = pipes();
    is(XS::APItest::perlio_nbio_capabilities($reader), READ, 'the pipe qualifies');
    IO::Handle::blocking($reader, 1);
    is(XS::APItest::perlio_nbio_capabilities($reader), 0,
        'a blocking mode is noticed after a check');
    IO::Handle::blocking($reader, 0);
    is(XS::APItest::perlio_nbio_capabilities($reader), READ, 'nonblocking again');

    open(my $file, '+>', undef) or die "temporary file: $!";
    IO::Handle::blocking($file, 0);
    defined POSIX::dup2(fileno($file), fileno($reader)) or die "dup2: $!";
    is(XS::APItest::perlio_nbio_capabilities($reader), 0,
        'a regular file put in place of the pipe is rejected');
};

subtest 'capability registration is explicit and replaceable' => sub {
    my ($reader, $writer) = pipes();
    XS::APItest::perlio_nbio_passthrough($reader);
    is(XS::APItest::perlio_nbio_capabilities($reader), 0,
        'inherited buffering helpers do not imply nonblocking support');
    XS::APItest::perlio_nbio_register(1);
    is(XS::APItest::perlio_nbio_capabilities($reader), READ,
        'registration qualifies the layer explicitly');
    syswrite($writer, 'registered') == 10 or die "write: $!";
    is(XS::APItest::perlio_nbio_read($reader, 10)->{data}, 'registered',
        'registered layers participate in native reads');
    XS::APItest::perlio_nbio_register(0);
    is(XS::APItest::perlio_nbio_read($reader, 1)->{status}, UNSUPPORTED,
        'replacing a registration takes effect on the next attempt');
    XS::APItest::perlio_nbio_register(1);
};

subtest 'bounded writes and resumable output' => sub {
    my ($reader, $writer) = pipes();
    my $input = join '', map { pack 'N', $_ } 0 .. 131071;
    my ($offset, $received, $waits) = (0, '', 0);
    for (1 .. 1024) {
        for (1 .. 2) {
            last if $offset == length($input);
            my $result = XS::APItest::perlio_nbio_write($writer, $input, $offset);
            ok($result->{transferred} <= 65536, 'each write has a bounded input count');
            $offset += $result->{transferred};
            die "native write error $result->{error}" if $result->{status} < 0;
            if ($result->{status} == WAIT) {
                is($result->{fd}, fileno($writer), 'write wait identifies its descriptor');
                is($result->{events}, WRITE, 'write wait requests output capacity');
                $waits++;
            }
        }
        my $flush = XS::APItest::perlio_nbio_flush($writer);
        die "native flush error $flush->{error}" if $flush->{status} < 0;
        is($flush->{transferred}, 0, 'flush does not count external bytes as input');
        $waits++ if $flush->{status} == WAIT;
        while (1) {
            my $count = sysread($reader, my $buffer, 16384);
            last if !defined($count) && would_block(0 + $!);
            die "drain: $!" unless defined($count) && $count > 0;
            $received .= $buffer;
        }
        last if $offset == length($input) && $flush->{status} == DONE;
    }
    ok($waits, 'output encounters backpressure');
    is($offset, length($input), 'writes account for all input');
    ok($received eq $input, 'retrying writes and flushes preserves the byte stream');
};

subtest 'a layered read can require write readiness' => sub {
    plan skip_all => 'requires Unix socketpair'
        unless eval { require Socket; Socket->import(qw(AF_UNIX SOCK_STREAM)); 1 }
            && $Config{d_sockpair};
    socketpair(my $local, my $peer, Socket::AF_UNIX(), Socket::SOCK_STREAM(), 0)
        or die "socketpair: $!";
    for my $handle ($local, $peer) {
        binmode($handle, ':raw:perlio') or die "socket binmode: $!";
        IO::Handle::blocking($handle, 0);
    }
    $local = XS::APItest::perlio_duplex($local);
    is(XS::APItest::perlio_nbio_capabilities($local), READ | WRITE | FINISH,
        'a stream socket supports both directions');
    while (defined(syswrite($local, 'x' x 16384))) { }
    would_block(0 + $!) or die "fill socket: $!";
    is(XS::APItest::perlio_nbio_write($local, 'pending')->{status}, PROGRESS,
        'the top layer accepts pending output');
    my $result = XS::APItest::perlio_nbio_read($local, 1);
    is($result->{status}, WAIT, 'the read cannot flush pending output yet');
    is($result->{events}, WRITE, 'the actual dependency is writability');
    is($result->{fd}, fileno($local), 'the dependency identifies the local socket');
    while (defined(sysread($peer, my $buffer, 16384))) { }
    would_block(0 + $!) or die "drain socket: $!";
    is(XS::APItest::perlio_nbio_flush($local)->{status}, DONE, 'output drains after peer progress');
    syswrite($peer, 'r') == 1 or die "peer write: $!";
    $result = XS::APItest::perlio_nbio_read($local, 1);
    is($result->{data}, 'r', 'the original read resumes');
    no_wait($result, 'the resumed read');

    socket(my $datagram, Socket::AF_UNIX(), Socket::SOCK_DGRAM(), 0)
        or die "datagram socket: $!";
    binmode($datagram, ':raw:perlio') or die "datagram binmode: $!";
    IO::Handle::blocking($datagram, 0);
    is(XS::APItest::perlio_nbio_read($datagram, 1)->{status}, UNSUPPORTED,
        'datagrams are rejected by the stream interface');
};

subtest 'audited UTF-8 layers and decoder finalization' => sub {
    plan skip_all => 'requires Encode on ASCII'
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    my ($reader, $writer) = pipes();
    binmode($reader, ':encoding(UTF-8)') or die "encoding: $!";
    is(XS::APItest::perlio_nbio_capabilities($reader), READ, 'native UTF-8 decoding is supported');
    my $bytes = Encode::encode('UTF-8', "\x{20ac}");
    syswrite($writer, substr($bytes, 0, 1)) == 1 or die "write: $!";
    is(XS::APItest::perlio_nbio_read($reader, 16)->{status}, WAIT,
        'a split character waits without producing data');
    syswrite($writer, substr($bytes, 1)) == 2 or die "write: $!";
    is(XS::APItest::perlio_nbio_read($reader, 16)->{data}, $bytes,
        'the decoder resumes its incomplete character');
    {
        no warnings qw(redefine once);
        local *Encode::utf8::decode = sub { die 'a replaced decoder must not run' };
        is(XS::APItest::perlio_nbio_read($reader, 1)->{status}, UNSUPPORTED,
            'replacing a codec method invalidates eligibility');
    }
    {
        no warnings qw(redefine once);
        local *Encode::Encoding::renewed = sub { die 'native reads must not call this helper' };
        syswrite($writer, 'ok') == 2 or die "write: $!";
        is(XS::APItest::perlio_nbio_read($reader, 16)->{data}, 'ok',
            'native decoding does not invoke a replaceable renewed helper');
    }
    syswrite($writer, substr($bytes, 0, 1)) == 1 or die "write: $!";
    close($writer) or die "close writer: $!";
    my $result;
    my @warnings;
    {
        local $SIG{__WARN__} = sub { push @warnings, @_ };
        $result = XS::APItest::perlio_nbio_read($reader, 16);
    }
    is($result->{status}, PROGRESS, 'EOF finalizes a pending UTF-8 prefix');
    is($result->{data}, '\\xE2', 'the decoder applies its configured fallback at EOF');
    ok(@warnings, 'truncated input retains the configured warning behavior');
    is(XS::APItest::perlio_nbio_read($reader, 16)->{status}, EOF,
        'EOF follows the finalized prefix');

    ($reader, $writer) = pipes();
    # ISO-2022-JP is written in Perl and keeps shift state between calls.
    binmode($reader, ':encoding(iso-2022-jp)') or die "encoding: $!";
    is(XS::APItest::perlio_nbio_read($reader, 1)->{status}, UNSUPPORTED,
        'a codec written in Perl is rejected');
};

subtest 'codec warning callbacks cannot invalidate borrowed arguments' => sub {
    plan skip_all => 'requires Encode on ASCII'
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    my ($reader, $writer) = pipes();
    binmode($reader, ':encoding(UTF-8)') or die "encoding reader: $!";
    syswrite($writer, "\xff") == 1 or die "write: $!";
    close($writer) or die "close writer: $!";
    my $result;
    my $warned = 0;
    {
        local $SIG{__WARN__} = sub { $warned++; close($reader) };
        $result = XS::APItest::perlio_nbio_read($reader, 16);
    }
    ok($warned, 'decoding invokes the configured warning handler');
    is($result->{status}, ERROR, 'closing during decode returns an error safely');
    no_wait($result, 'a stream closed by its decoder warning');

    ($reader, $writer) = pipes();
    binmode($reader, ':encoding(UTF-8)') or die "encoding reader: $!";
    syswrite($writer, "\xff") == 1 or die "write: $!";
    my $nested;
    {
        local $SIG{__WARN__} = sub {
            $nested = XS::APItest::perlio_nbio_read($reader, 1);
        };
        $result = XS::APItest::perlio_nbio_read($reader, 16);
    }
    is($nested->{status}, ERROR, 'recursive native operations are rejected');
    is($result->{status}, PROGRESS, 'the outer decoder retains its progress');
    is(XS::APItest::perlio_nbio_capabilities($reader), READ,
        'the stream is no longer busy after the attempt');

    ($reader, $writer) = pipes();
    binmode($writer, ':encoding(UTF-8)') or die "encoding writer: $!";
    my $surrogate = chr(0xd800);
    utf8::encode($surrogate);
    is(XS::APItest::perlio_nbio_write($writer, $surrogate)->{status}, PROGRESS,
        'the layer accepts input before encoding it');
    $warned = 0;
    {
        local $SIG{__WARN__} = sub { $warned++; close($writer) };
        $result = XS::APItest::perlio_nbio_flush($writer);
    }
    ok($warned, 'encoding invokes the configured warning handler');
    is($result->{status}, ERROR, 'closing during encode returns an error safely');
};

subtest 'codec exceptions release native operation ownership' => sub {
    plan skip_all => 'requires Encode on ASCII'
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    my ($reader, $writer) = pipes();
    binmode($reader, ':encoding(UTF-8)') or die "encoding reader: $!";
    syswrite($writer, "\xff") == 1 or die "write: $!";
    my $exception;
    {
        local $SIG{__WARN__} = sub { die "codec warning interrupted\n" };
        eval { XS::APItest::perlio_nbio_read($reader, 16) };
        $exception = $@;
    }
    like($exception, qr/codec warning interrupted/, 'codec exceptions propagate');
    is(XS::APItest::perlio_nbio_capabilities($reader), READ,
        'unwinding releases native operation ownership');
};

subtest 'callback changes cannot make a native read block' => sub {
    plan skip_all => 'requires Encode on ASCII'
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    my ($reader, $writer) = pipes();
    binmode($reader, ':encoding(UTF-8)') or die "encoding reader: $!";
    syswrite($writer, "\xff") == 1 or die "write: $!";
    my $result;
    {
        local $SIG{__WARN__} = sub { IO::Handle::blocking($reader, 1) };
        $result = XS::APItest::perlio_nbio_read($reader, 16);
    }
    is($result->{status}, ERROR, 'a descriptor changed to blocking mode fails promptly');
    ok($result->{transferred}, 'the failure preserves progress made before the change');
    is(length($result->{data}), $result->{transferred}, 'the returned buffer contains that progress');
    no_wait($result, 'a descriptor-mode failure');
};

subtest 'cloned interpreters own their capability registrations' => sub {
    plan skip_all => 'requires ithreads'
        unless $Config{useithreads} && eval { require threads; 1 };
    my ($reader, $writer) = pipes();
    XS::APItest::perlio_nbio_passthrough($reader);
    my $thread = threads->create(sub {
        my $before = XS::APItest::perlio_nbio_capabilities($reader);
        XS::APItest::perlio_nbio_register(0);
        return [$before, XS::APItest::perlio_nbio_capabilities($reader)];
    });
    is_deeply($thread->join, [READ, 0], 'the clone inherits and can replace its query');
    is(XS::APItest::perlio_nbio_capabilities($reader), READ,
        'the parent registration is unchanged');
};
subtest 'cloned interpreters retain qualified UTF-8 codecs' => sub {
    plan skip_all => 'requires ithreads and Encode on ASCII'
        unless $Config{useithreads} && ord('A') == 65
            && eval { require threads; require Encode; require PerlIO::encoding; 1 };
    my ($reader, $writer) = pipes();
    binmode($reader, ':encoding(UTF-8)') or die "encoding reader: $!";
    syswrite($writer, "\xe2\x82\xac") == 3 or die "write: $!";
    my $thread = threads->create(sub {
        my $capabilities = XS::APItest::perlio_nbio_capabilities($reader);
        my $result = XS::APItest::perlio_nbio_read($reader, 3);
        return [$capabilities, $result->{status}, $result->{data}];
    });
    is_deeply($thread->join, [READ, PROGRESS, "\xe2\x82\xac"],
        'the clone qualifies and invokes its retained native decoder');
    is(XS::APItest::perlio_nbio_capabilities($reader), READ,
        'the parent codec remains qualified');
};
subtest 'finish is explicit, idempotent and ends native writes' => sub {
    my ($reader, $writer) = pipes();
    my $result = XS::APItest::perlio_nbio_write($writer, 'done');
    is($result->{status}, PROGRESS, 'the native stream accepts output');
    $result = XS::APItest::perlio_nbio_finish($writer);
    is($result->{status}, DONE, 'native finish completes');
    is($result->{transferred}, 0, 'finish accepts no new input');
    no_wait($result, 'completed finish');
    is(XS::APItest::perlio_nbio_finish($writer)->{status}, DONE,
        'completed finish can be repeated');
    $result = XS::APItest::perlio_nbio_write($writer, 'x');
    is($result->{status}, ERROR, 'finished output rejects new input');
    is($result->{transferred}, 0, 'the rejected input was not accepted');
    no_wait($result, 'a write after finish');
    sysread($reader, my $bytes, 16) == 4 or die $!;
    is($bytes, 'done', 'finish emits the accepted output exactly once');
    ok(defined fileno($writer), 'native finish leaves descriptor ownership to the caller');

    ($reader, $writer) = pipes();
    XS::APItest::perlio_nbio_passthrough($writer);
    XS::APItest::perlio_nbio_register(1);
    is(XS::APItest::perlio_nbio_capabilities($writer), WRITE,
        'a custom byte layer opts into writes without finish');
    is(XS::APItest::perlio_nbio_finish($writer)->{status}, UNSUPPORTED,
        'buffering helper inheritance does not imply finish support');
};
subtest 'stacked encoders finalize from the top down' => sub {
    plan skip_all => 'requires Encode on ASCII'
        unless ord('A') == 65 && eval { require Encode; require PerlIO::encoding; 1 };
    my ($reader, $writer) = pipes();
    binmode($writer, ':encoding(UTF-8):encoding(UTF-8)') or die $!;
    my $payload = Encode::encode('UTF-8', "aa" . ("\x{20ac}" x 600)) . "\xe2";
    my $prefix = substr($payload, 0, -1);
    my $last = "\xe2";
    Encode::_utf8_on($last);
    my $fallback;
    {
        no warnings 'once';
        local $SIG{__WARN__} = sub { };
        $fallback = Encode::find_encoding('UTF-8')->encode($last,
            $PerlIO::encoding::fallback & ~Encode::STOP_AT_PARTIAL());
    }
    my $result = XS::APItest::perlio_nbio_write($writer, $payload);
    is($result->{transferred}, length($payload), 'the stack accepts input across buffer boundaries');
    {
        local $SIG{__WARN__} = sub { };
        $result = XS::APItest::perlio_nbio_finish($writer);
    }
    is($result->{status}, DONE, 'all encoder layers finish');
    sysread($reader, my $bytes, 8192) > 0 or die $!;
    is($bytes, $prefix . $fallback, 'lower encoders see complete input before finalization');
};
subtest 'scalar reads retain incomplete logical characters in the layer' => sub {
    plan skip_all => 'requires ASCII UTF-8' unless ord('A') == 65;
    my ($reader, $writer) = pipes();
    XS::APItest::perlio_nbio_text_layer($reader);
    syswrite($writer, "\xe2\x82") == 2 or die "write: $!";
    my $result = XS::APItest::perlio_nbio_read_sv($reader, 1);
    is($result->{status}, WAIT, 'a decoded unit spanning attempts waits without spinning');
    is($result->{transferred}, 0, 'an unfinished logical character reports no progress');
    is($result->{events}, READ, 'logical wait preserves the transport dependency');
    syswrite($writer, "\xacX") == 2 or die "write: $!";
    $result = XS::APItest::perlio_nbio_read_sv($reader, 1);
    is($result->{data}, "\x{20ac}", 'a retry completes the retained character');
    is($result->{transferred}, 1, 'scalar progress counts characters');
    is(XS::APItest::perlio_nbio_read_sv($reader, 1)->{data}, 'X',
        'character completion leaves the following input available');
    syswrite($writer, "\xe2\x82\xac") == 3 or die "write: $!";
    is(XS::APItest::perlio_nbio_read($reader, 1)->{data}, "\xe2",
        'explicit byte input can consume a character prefix');
    $result = XS::APItest::perlio_nbio_read_sv($reader, 1);
    is($result->{status}, ERROR, 'text input diagnoses a byte/text boundary mismatch');
    is($result->{transferred}, 0, 'invalid internal UTF-8 is not exposed as characters');
    is(XS::APItest::perlio_nbio_read($reader, 2)->{data}, "\x82\xac",
        'byte recovery retains the invalid internal suffix');
    XS::APItest::perlio_nbio_register(1);
};

subtest 'scalar reads tolerate repeated positive short native reads' => sub {
    plan skip_all => 'requires ASCII UTF-8' unless ord('A') == 65;
    my ($reader, $writer) = pipes();
    XS::APItest::perlio_nbio_text_layer($reader, 1);
    syswrite($writer, "\xf0\x90\x80\x80X") == 5 or die "write: $!";
    my $result = XS::APItest::perlio_nbio_read_sv($reader, 1);
    is($result->{status}, PROGRESS, 'a one-byte native Read can complete a character');
    is($result->{data}, "\x{10000}", 'positive short reads assemble the complete unit');
    is($result->{transferred}, 1, 'completion counts the character once');
    is(XS::APItest::perlio_nbio_read_sv($reader, 1)->{data}, 'X',
        'completion consumes no following character');
};

subtest 'scalar byte reads reset a reused destination representation' => sub {
    my ($reader, $writer) = pipes();
    my $target = "\x{10000}";
    syswrite($writer, "\xff") == 1 or die "write: $!";
    my $result = XS::APItest::perlio_nbio_read_sv($reader, 1, $target);
    is($result->{data}, "\xff", 'a binary stream returns its byte unchanged');
    ok(!utf8::is_utf8($target), 'a byte read clears the previous character flag');
    is($result->{transferred}, 1, 'byte progress counts bytes');
    close($writer) or die "close writer: $!";
    is(XS::APItest::perlio_nbio_read_sv($reader, 1)->{status}, EOF,
        'a drained binary scalar read reports EOF');
    is(XS::APItest::perlio_nbio_read_sv($reader, 0)->{status}, PROGRESS,
        'a zero-length scalar read succeeds even after EOF');
};

{
    my ($reader, $writer) = pipes();
    XS::APItest::perlio_nbio_error_layer($reader);
    my $result = XS::APItest::perlio_nbio_read($reader, 1);
    is($result->{status}, ERROR, 'a stream error takes precedence over simultaneous EOF');
    is($result->{error}, EIO, 'the native result preserves the stream errno');
    close $reader;
    close $writer;
}

{
    my ($reader, $writer) = pipes();
    my $descriptor = fileno($reader);
    XS::APItest::perlio_nbio_transport($reader, 0);
    is(XS::APItest::perlio_nbio_capabilities($reader), 0,
        'a custom terminal layer requires transport registration');
    XS::APItest::perlio_nbio_transport($reader, 1);
    ok(XS::APItest::perlio_nbio_capabilities($reader) & READ,
        'an audited terminal transport can support native reads');
    is(fileno($reader), -1, 'the public descriptor is independent of readiness');
    my $result = XS::APItest::perlio_nbio_read($reader, 1);
    is($result->{status}, WAIT, 'a registered transport reports a native wait');
    is($result->{fd}, $descriptor, 'wait metadata uses the registered readiness descriptor');
    is($result->{events}, READ, 'wait metadata preserves transport read readiness');
    syswrite($writer, 'x') == 1 or die "write: $!";
    $result = XS::APItest::perlio_nbio_read($reader, 1);
    is($result->{data}, 'x', 'registered transport input passes through normal buffering');
    is($result->{fd}, -1, 'a progress result does not expose a readiness descriptor');
    is($result->{events}, 0, 'a progress result has no readiness events');
    XS::APItest::perlio_nbio_transport($writer, 1);
    ok(XS::APItest::perlio_nbio_capabilities($writer) & WRITE,
        'the terminal transport advertises output independently');
    is(XS::APItest::perlio_nbio_write($writer, 'y', 0)->{transferred}, 1,
        'a registered transport accepts output');
    is(XS::APItest::perlio_nbio_flush($writer)->{status}, DONE,
        'a registered transport drains buffered output');
    is(XS::APItest::perlio_nbio_read($reader, 1)->{data}, 'y',
        'transport output reaches its peer');
    XS::APItest::perlio_nbio_transport($reader, 0);
    is(XS::APItest::perlio_nbio_capabilities($reader), 0,
        'ordinary layer registration removes terminal-transport qualification');
    XS::APItest::perlio_nbio_transport($reader, 1);
    close $reader;
    close $writer;
}

SKIP: {
    skip 'requires ithreads', 1 unless $Config{useithreads};
    require threads;
    my $thread = threads->create(sub {
        my ($reader, $writer) = pipes();
        XS::APItest::perlio_nbio_transport($reader, -1);
        my $result = XS::APItest::perlio_nbio_read($reader, 1);
        my $valid = $result->{status} == WAIT && $result->{fd} >= 0;
        close $reader;
        close $writer;
        return $valid;
    });
    ok($thread->join, 'cloned registries preserve terminal readiness callbacks');
}

{
    my ($reader, $writer) = pipes();
    pipe(my $blocking, my $blocking_writer) or die "pipe: $!";
    XS::APItest::perlio_nbio_transport($reader);
    XS::APItest::perlio_nbio_transport_targets(-1, fileno($blocking));
    my $result = XS::APItest::perlio_nbio_read($reader, 1);
    is($result->{status}, ERROR, 'a transport cannot emit a newly selected blocking wait fd');
    is($result->{fd}, -1, 'a rejected wait descriptor is not published');
    is($result->{events}, 0, 'a rejected wait has no readiness events');
    XS::APItest::perlio_nbio_transport_targets();
    syswrite($writer, 'z') == 1 or die "write: $!";
    XS::APItest::perlio_nbio_transport_targets(-1, fileno($blocking));
    $result = XS::APItest::perlio_nbio_read($reader, 1);
    is($result->{status}, PROGRESS, 'completed input does not resolve an unused wait descriptor');
    is($result->{data}, 'z', 'completed input survives a change in unused readiness state');
    XS::APItest::perlio_nbio_transport_targets();
    close $_ for ($reader, $writer, $blocking, $blocking_writer);
}

{
    my ($notification, $writer) = pipes();
    open my $regular, '<', $0 or die "open: $!";
    binmode($regular, ':raw') or die "binmode: $!";
    defined IO::Handle::blocking($regular, 0) or die "nonblocking: $!";
    XS::APItest::perlio_nbio_transport_targets(fileno($notification));
    XS::APItest::perlio_nbio_builtin_transport();
    is(XS::APItest::perlio_nbio_capabilities($regular), 0,
        'transport registration cannot bypass builtin unix file-type checks');
    XS::APItest::perlio_nbio_transport_targets();
    close $_ for ($regular, $notification, $writer);
}

subtest 'append tell observes the descriptor after a completed flush' => sub {
    require File::Temp;
    my ($seed, $path) = File::Temp::tempfile(UNLINK => 1);
    print {$seed} 'abc' or die $!;
    close($seed) or die $!;
    open my $append, '>>:raw:perlio', $path or die $!;
    open my $other, '>>:raw', $path or die $!;
    print {$other} 'external' or die $!;
    close($other) or die $!;
    print {$append} 'Z' or die $!;
    $append->flush or die $!;
    is(tell($append), 12, 'tell includes external append output after flush cleared WRBUF');
    close($append) or die $!;
};

subtest 'position callbacks require an explicit capability and preserve lifetime' => sub {
    my ($reader, $writer) = pipes();
    is(XS::APItest::perlio_nbio_tell($reader)->{status}, UNSUPPORTED,
        'ordinary nonblocking pipes do not advertise positioning');
    XS::APItest::perlio_nbio_position_transport($reader);
    is(XS::APItest::perlio_nbio_seek($reader, 17, 0)->{status}, DONE,
        'an audited transport accepts a seek');
    is(XS::APItest::perlio_nbio_tell($reader)->{position}, 17,
        'tell returns the transport cookie');
    XS::APItest::perlio_nbio_position_mode(1);
    my $result = XS::APItest::perlio_nbio_tell($reader);
    is($result->{status}, WAIT, 'tell can wait for transport completion');
    is($result->{position}, -123, 'a pending tell leaves its output unchanged');
    is($result->{fd}, fileno($reader), 'position wait identifies the notification descriptor');
    is(XS::APItest::perlio_nbio_seek($reader, 42, 0)->{status}, WAIT,
        'seek preserves a readiness dependency');
    XS::APItest::perlio_nbio_position_mode(0);
    is(XS::APItest::perlio_nbio_tell($reader)->{position}, 17,
        'a waiting seek has not changed the position');
    XS::APItest::perlio_nbio_position_mode(2);
    is(XS::APItest::perlio_nbio_tell($reader)->{status}, ERROR,
        'a tell callback can close its stream without invalid memory access');
    close($writer) or die $!;
};

subtest 'a layer can decline cloning without a pointer-table assertion' => sub {
    plan skip_all => 'requires ithreads' unless $Config{useithreads};
    require threads;
    my ($reader, $writer) = pipes();
    XS::APItest::perlio_noclone($reader);
    my $child = threads->create(sub { return defined fileno($reader) });
    ok(!$child->join, 'the child receives no stream when its layer declines duplication');
    ok(defined fileno($reader), 'the parent retains its original stream');
    close $_ for ($reader, $writer);
};

alarm 0;
done_testing();
