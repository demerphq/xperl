#!./perl
use strict;
use warnings;
use Config;
use Test::More;
use XS::APItest ();
use Errno qw(EAGAIN EWOULDBLOCK EIO EBUSY);

plan skip_all => 'requires PerlIO and nonblocking Unix pipes'
    unless $Config{useperlio} && $^O ne 'MSWin32'
        && $Config{d_fcntl} && $Config{d_pipe};
plan skip_all => 'requires IO::Handle'
    unless eval { require IO::Handle; 1 };

sub would_block {
    return $_[0] == EAGAIN || $_[0] == EWOULDBLOCK;
}

my $cr = chr utf8::unicode_to_native(0x0d);
my $lf = chr utf8::unicode_to_native(0x0a);
my $crlf = $cr . $lf;

sub pipes {
    pipe(my $reader, my $writer) or die "pipe: $!";
    binmode($reader, ':raw:perlio') or die "binmode reader: $!";
    binmode($writer, ':raw:perlio') or die "binmode writer: $!";
    defined IO::Handle::blocking($reader, 0) or die "nonblocking reader: $!";
    defined IO::Handle::blocking($writer, 0) or die "nonblocking writer: $!";
    return ($reader, $writer);
}

for my $errno (EAGAIN, EWOULDBLOCK, EIO, 0) {
    my $result = XS::APItest::perlio_flush_test($errno);
    is($result->[0], 8, 'a failed flush preserves the accepted input count');
    is($result->[1], $errno || EIO, 'a zero-progress write becomes an I/O error');
    is(!!$result->[2], !would_block($errno),
        'only a permanent failure sets the error flag');
    is($result->[3], 'abc', 'the lower layer accepts a prefix before failure');
    is($result->[4], 0, 'a flush retry succeeds after the failure clears');
    is($result->[5], 'abcdefgh', 'a flush retry sends only the retained suffix');
}

subtest 'stacked byte buffers' => sub {
    for my $errno (EAGAIN, EWOULDBLOCK, EIO, 0) {
        my $result = XS::APItest::perlio_flush_test($errno, 0, 0, 1);
        is($result->[0], 8, 'a stacked write reports its accepted input');
        is($result->[1], $errno || EIO, 'a stacked flush reports the downstream failure');
        is(!!$result->[2], !would_block($errno),
            'a stacked flush propagates only permanent errors');
        is($result->[4], 0, 'a stacked flush resumes after the failure clears');
        is($result->[5], 'abcdefgh', 'a stacked flush preserves the retained suffix');
    }
};

{
    my ($reader, $writer) = pipes();
    my ($count, $data, $errno, $error, $eof)
        = XS::APItest::perlio_read($reader, 16);
    ok(would_block($errno), 'an empty pipe reports would-block');
    ok(!$error, 'would-block does not poison the buffering layer');
    ok(!$eof, 'would-block is distinct from EOF');

    is(syswrite($writer, 'abc'), 3, 'supply input after would-block');
    ($count, $data, $errno, $error, $eof)
        = XS::APItest::perlio_read($reader, 16);
    is($count, 3, 'a read returns partial progress before would-block');
    is($data, 'abc', 'a read retains the supplied bytes');
    ok(!$error && !$eof, 'a short nonblocking read sets neither error nor EOF');

    is(syswrite($writer, 'def'), 3, 'supply more input without clearerr');
    ($count, $data) = XS::APItest::perlio_read($reader, 3);
    is($data, 'def', 'reading resumes without clearing an error');
    close($writer) or die "close writer: $!";
    ($count, $data, $errno, $error, $eof)
        = XS::APItest::perlio_read($reader, 16);
    is($count, 0, 'a closed and drained pipe returns no bytes');
    ok($eof && !$error, 'a closed and drained pipe reports EOF');
}

{
    my ($reader, $writer) = pipes();
    syswrite($writer, "first\nsecond\n") == 13 or die "write: $!";
    my ($count, $data) = XS::APItest::perlio_read($reader, 6);
    is($data, "first\n", 'consume the first buffered record');
    my $bits = '';
    vec($bits, fileno($reader), 1) = 1;
    is(select($bits, undef, undef, 0), 0,
        'the descriptor has no readable input after read-ahead');
    ($count, $data) = XS::APItest::perlio_read($reader, 7);
    is($data, "second\n", 'buffered input is available without a readiness event');
}

sub output_roundtrip {
    my ($layers, $input, $expected) = @_;
    my ($reader, $writer) = pipes();
    binmode($writer, $layers) or die "binmode $layers: $!";
    my ($accepted, $received, $blocked, $poisoned) = (0, '', 0, 0);

    for (1 .. 256) {
        if ($accepted < length($input)) {
            my ($count, $errno, $error)
                = XS::APItest::perlio_write($writer, $input, $accepted);
            $accepted += $count if $count > 0;
            $blocked++ if would_block($errno);
            $poisoned ||= $error;
            last if $count < 0 && !would_block($errno);
        }
        my ($result, $errno, $error) = XS::APItest::perlio_flush($writer);
        $blocked++ if $result < 0 && would_block($errno);
        $poisoned ||= $error;

        while (1) {
            my $count = sysread($reader, my $buffer, 16384);
            last if !defined($count) && would_block(0 + $!);
            die "drain: $!" unless defined($count) && $count > 0;
            $received .= $buffer;
        }
        last if $accepted == length($input) && $result == 0;
    }
    ok($blocked, 'output encounters backpressure');
    ok(!$poisoned, 'backpressure does not poison buffered output');
    is($accepted, length($input), 'writes account for every accepted byte');
    is(length($received), length($expected), 'retrying flush retains every byte');
    ok($received eq $expected, 'partial writes and flush retries preserve byte order');
}

subtest 'byte buffering' => sub {
    my $input = join '', map { pack 'N', $_ } 0 .. 131071;
    output_roundtrip(':raw', $input, $input);
};

subtest 'CRLF output preserves expanded bytes' => sub {
    for my $errno (EAGAIN, EWOULDBLOCK, EIO, 0) {
        my $result = XS::APItest::perlio_flush_test($errno, 0, 0, 0, 1);
        is($result->[0], 7, 'a failed flush reports accepted input bytes');
        is($result->[1], $errno || EIO, 'a failed CRLF flush preserves errno');
        is(!!$result->[2], !would_block($errno),
            'only a permanent CRLF failure sets an error');
        is($result->[3], "ab$cr", 'a short write splits an expanded newline');
        is($result->[4], 0, 'a CRLF flush retry succeeds');
        is($result->[5], "ab${crlf}cdef", 'a retry retains the LF without repeating CR');
    }
    my $input = "abc\n\r\ndef\r\0\xff" x 40000;
    (my $expected = $input) =~ s/\n/$crlf/g;
    output_roundtrip(':raw:crlf', $input, $expected);
};

subtest 'CRLF input waits for the byte after CR' => sub {
    for my $tail ($lf, 'x', '') {
        my ($reader, $writer) = pipes();
        binmode($reader, ':crlf') or die "crlf reader: $!";
        is(syswrite($writer, "prefix$cr"), 7, 'supply a trailing CR');
        my ($count, $data, $errno, $error, $eof)
            = XS::APItest::perlio_read($reader, 32);
        is($data, 'prefix', 'return the available prefix before waiting');
        ($count, $data, $errno, $error, $eof)
            = XS::APItest::perlio_read($reader, 32);
        ok($count <= 0 && would_block($errno), 'a trailing CR waits for input');
        ok(!$error && !$eof, 'a pending CR sets neither error nor EOF');
        syswrite($writer, $tail) == length($tail) or die "write tail: $!";
        close($writer) or die "close writer: $!";
        ($count, $data) = XS::APItest::perlio_read($reader, 32);
        is($data, $tail eq $lf ? "\n" : "$cr$tail",
            'resolve the CR using the next byte or EOF');
        ($count, $data, $errno, $error, $eof)
            = XS::APItest::perlio_read($reader, 32);
        ok($count == 0 && $eof && !$error, 'EOF does not repeat the CR');
    }
};

SKIP: {
    skip 'PerlIO::encoding is unavailable', 4
        unless eval { require Encode; require PerlIO::encoding; 1 };

    subtest 'encoded output with a controlled short write' => sub {
        my $expected = Encode::encode('UTF-16LE', 'abcdefgh');
        for my $errno (EAGAIN, EWOULDBLOCK, EIO, 0) {
            my $result = XS::APItest::perlio_flush_test($errno, 1, 1);
            is($result->[0], 8, 'an encoded write reports its accepted input');
            is($result->[1], $errno || EIO, 'encoded output reports the downstream failure');
            is(!!$result->[2], !would_block($errno),
                'encoded output distinguishes temporary and permanent errors');
            is($result->[3], substr($expected, 0, 3), 'the sink accepts a partial encoded character');
            is($result->[4], 0, 'encoded flush resumes after the failure clears');
            is($result->[5], $expected, 'encoded flush resumes at the saved byte offset');
            is($result->[6], -1, 'a recursive flush does not send the pending bytes again');
            is($result->[7], EBUSY, 'a recursive flush reports that draining is in progress');
        }
    };

    subtest 'split encoded input' => sub {
        my ($reader, $writer) = pipes();
        binmode($reader, ':encoding(UTF-8)') or die "encoding reader: $!";
        my $bytes = Encode::encode('UTF-8', "\x{20ac}");
        syswrite($writer, substr($bytes, 0, 1)) == 1 or die "write: $!";
        my ($count, $data, $errno, $error, $eof)
            = XS::APItest::perlio_read($reader, 16);
        is($count, 0, 'an incomplete character produces no decoded bytes');
        ok(would_block($errno) && !$error && !$eof,
            'an incomplete character waits without error or EOF');

        syswrite($writer, substr($bytes, 1)) == length($bytes) - 1
            or die "write: $!";
        ($count, $data, $errno, $error, $eof)
            = XS::APItest::perlio_read($reader, 16);
        is($data, $bytes, 'a retry completes the saved character');
        ok(!$error && !$eof, 'the completed character leaves the stream usable');
        close($writer) or die "close writer: $!";
        ($count, $data, $errno, $error, $eof)
            = XS::APItest::perlio_read($reader, 16);
        ok($eof && !$error, 'encoded input reports EOF after the writer closes');
    };

    subtest 'encoded output with backpressure' => sub {
        my $text = "a\x{20ac}\x{10000}\n" x 32768;
        output_roundtrip(':encoding(UTF-16LE)',
            Encode::encode('UTF-8', $text), Encode::encode('UTF-16LE', $text));
    };

    subtest 'line-oriented decoder' => sub {
        my $encoding = Encode::find_encoding('iso-2022-jp');
        plan skip_all => 'requires a line-oriented encoding'
            unless $encoding && $encoding->needs_lines;
        my ($reader, $writer) = pipes();
        binmode($reader, ':encoding(iso-2022-jp)') or die "encoding reader: $!";
        syswrite($writer, 'abc') == 3 or die "write: $!";
        my ($count, $data, $errno, $error, $eof)
            = XS::APItest::perlio_read($reader, 16);
        is($count, 0, 'a line-oriented decoder retains an incomplete line');
        ok(would_block($errno) && !$error && !$eof,
            'an incomplete line waits without finalizing the decoder');
        syswrite($writer, "def\n") == 4 or die "write: $!";
        ($count, $data, $errno, $error, $eof)
            = XS::APItest::perlio_read($reader, 16);
        is($data, "abcdef\n", 'a retry completes the retained line');
        ok(!$error && !$eof, 'a completed line leaves the decoder usable');
    };
}

done_testing();
