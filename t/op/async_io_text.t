#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension($_) for qw(IO Time::HiRes B Encode PerlIO/encoding);
    skip_all('requires native Unix layered IO on ASCII')
        if $^O eq 'MSWin32' || !$Config::Config{d_pipe} || ord('A') != 65;
}
use v5.40;
use async;
use XPerl::Async::IO;
use Encode ();
use IO::Handle ();
use Errno qw(EAGAIN EWOULDBLOCK);
no warnings 'experimental::builtin';
skip_all('requires native PerlIO bindings') unless XPerl::Async::IO::_perlio_available();
alarm 30;

sub endpoints ($layers = ':encoding(UTF-8)') {
    pipe(my $reader, my $writer) or die $!;
    binmode($_, ":raw$layers") or die $! for ($reader, $writer);
    return ($reader, $writer);
}

for my $layers (':encoding(UTF-8)', ':crlf:encoding(UTF-8)') {
    my ($reader, $writer) = endpoints($layers);
    my $text = "a\x{e9}\x{20ac}\x{10000}\n" x 2000;
    my $root = async sub () {
        my $send = (async sub () {
            my $count = await XPerl::Async::IO->write_all($writer, $text, 5);
            await XPerl::Async::IO->close($writer, 5);
            return $count;
        })->();
        my $received = '';
        while (length(my $part = await XPerl::Async::IO->read($reader, 7, 5))) {
            ok(utf8::is_utf8($part), "$layers read returns a character string")
                unless length($received);
            die 'read exceeds its character limit' if length($part) > 7;
            die 'read returns malformed internal UTF-8' unless utf8::valid($part);
            $received .= $part;
        }
        is(await $send, length($text), "$layers write counts characters");
        await XPerl::Async::IO->close($reader, 5);
        return $received;
    };
    is(run($root->()), $text, "$layers round trip needs no caller conversion");
}

{
    my ($reader, $writer) = endpoints();
    binmode($writer, ':raw') or die $!;
    syswrite($writer, "\xe2") == 1 or die $!;
    my $ok = eval { run(XPerl::Async::IO->read($reader, 1, 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'),
        'partial external input waits without returning a partial character');
    syswrite($writer, "\x82\xacX") == 3 or die $!;
    is(run(XPerl::Async::IO->read($reader, 1, 0)), "\x{20ac}",
        'one character read completes decoder state after timeout');
    CORE::read($reader, my $sync, 1) == 1 or die $!;
    is($sync, 'X', 'synchronous read consumes the same PerlIO read-ahead');
    XPerl::Async::IO->close_now($_) for ($writer, $reader);
}

{
    my ($reader, $writer) = endpoints();
    my $latin1 = "\xe9";
    is(run(XPerl::Async::IO->write_all($writer, $latin1, 0)), 1,
        'an encoding handle interprets a byte scalar as Perl characters');
    is(run(XPerl::Async::IO->read($reader, 1, 0)), "\x{e9}",
        'byte scalar output is upgraded before encoding, like synchronous print');
    ok(!utf8::is_utf8($latin1), 'writing does not change the caller scalar flag');
    XPerl::Async::IO->close_now($_) for ($writer, $reader);
}

{
    my ($reader, $writer) = endpoints();
    my $bytes = Encode::encode('UTF-8', "\x{20ac}");
    is(run(XPerl::Async::IO->write_all_bytes($writer, $bytes, 0)), 3,
        'explicit native byte output retains byte counts');
    is(run(XPerl::Async::IO->read_bytes($reader, 1, 0)), "\xe2",
        'explicit byte input can split the internal representation');
    is(run(XPerl::Async::IO->read_bytes($reader, 2, 0)), "\x82\xac",
        'explicit byte input returns the remaining native bytes');
    XPerl::Async::IO->close_now($_) for ($writer, $reader);
}

{
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->write_all($writer, "\x{20ac}", 0));
    is(run(XPerl::Async::IO->read_bytes($reader, 1, 0)), "\xe2", 'consume a byte prefix explicitly');
    my $ok = eval { run(XPerl::Async::IO->read($reader, 1, 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
        'text input diagnoses a byte/text boundary mismatch');
    is(run(XPerl::Async::IO->read_bytes($reader, 2, 0)), "\x82\xac",
        'failed text input preserves bytes for explicit recovery');
    XPerl::Async::IO->close_now($_) for ($writer, $reader);
}

{
    pipe(my $reader, my $writer) or die $!;
    IO::Handle::blocking($writer, 0);
    my $prefill = 0;
    while (defined(my $n = syswrite($writer, 'p' x 4096))) { $prefill += $n }
    die $! unless $! == EAGAIN || $! == EWOULDBLOCK;
    binmode($_, ':encoding(UTF-8)') or die $! for ($reader, $writer);
    my $text = "\x{20ac}" x 20000;
    my $ok = eval { run(XPerl::Async::IO->write_all($writer, $text, 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'),
        'output backpressure reports a timeout');
    my $accepted = XPerl::Async::IO::_details(${^ERROR_OBJ})->{transferred};
    ok($accepted > 0 && $accepted < length($text),
        'timeout progress counts an accepted character prefix');
    my $root = async sub () {
        my $receive = (async sub () {
            my $all = '';
            while (length(my $part = await XPerl::Async::IO->read($reader, 1024, 5))) {
                $all .= $part;
            }
            return $all;
        })->();
        await XPerl::Async::IO->flush($writer, 5);
        is(await XPerl::Async::IO->write_all($writer, substr($text, $accepted), 5),
            length($text) - $accepted, 'the caller resumes using a character offset');
        await XPerl::Async::IO->close($writer, 5);
        return await $receive;
    };
    is(run($root->()), ('p' x $prefill) . $text,
        'resuming a timed-out text write loses or duplicates no character');
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    binmode($writer, ':raw') or die $!;
    syswrite($writer, "\xe2") == 1 or die $!;
    my $root = async sub () {
        my $read = XPerl::Async::IO->read($reader, 1, 5);
        await XPerl::Task->delay(0);
        is($read->state, 'waiting', 'an incomplete character suspends a text read');
        $read->cancel;
        my $ok = eval { await $read; 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'a suspended text read can be cancelled');
        syswrite($writer, "\x82\xac") == 2 or die $!;
        CORE::read($reader, my $sync, 1) == 1 or die $!;
        is($sync, "\x{20ac}", 'synchronous input resumes the decoder after cancellation');
    };
    run($root->());
    XPerl::Async::IO->close_now($_) for ($writer, $reader);
}

{
    my ($reader, $writer) = endpoints();
    binmode($writer, ':raw') or die $!;
    syswrite($writer, "\xff") == 1 or die $!;
    my $ok;
    {
        local $SIG{__WARN__} = sub { CORE::close($reader) };
        $ok = eval { run(XPerl::Async::IO->read($reader, 1, 0)); 1 };
    }
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
        'a codec warning handler can close during a character read');
    ok(!defined fileno($reader), 'the callback-closed handle stays closed');
    XPerl::Async::IO->close_now($writer);
}

{
    my ($reader, $writer) = endpoints(':crlf:encoding(UTF-8)');
    my $text = "0\x{e9}\x{20ac}\n";
    run(XPerl::Async::IO->write_all($writer, $text, 1));
    run(XPerl::Async::IO->close($writer, 1));
    is(run(XPerl::Async::IO->getc($reader, 1)), $_,
        'getc returns one logical character, including a false string')
        for split //, $text;
    is(run(XPerl::Async::IO->getc($reader, 1)), undef, 'getc returns undef at EOF');
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    my $root = async sub () {
        my $pending = XPerl::Async::IO->getc($reader, 5);
        await XPerl::Task->delay(0);
        is($pending->state, 'waiting', 'getc waits for input');
        $pending->cancel;
        my $ok = eval { await $pending; 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'getc cancellation releases its operation');
        await XPerl::Async::IO->say($writer, ["\x{20ac}"], 1);
        is(await XPerl::Async::IO->getc($reader, 1), "\x{20ac}",
            'another reader can follow a cancelled getc');
        is(CORE::getc($reader), "\n", 'synchronous getc sees shared read-ahead');
    };
    run($root->());
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    package AsyncPrintValue;
    use overload '""' => sub ($self, @) { ++$self->{calls}; return $self->{value} },
        fallback => 1;
}

for my $method ('print', 'say') {
    my ($reader, $writer) = endpoints(':crlf:encoding(UTF-8)');
    my $value = bless { value => "\x{20ac}", calls => 0 }, 'AsyncPrintValue';
    my @values = ("\xe9", $value, 42);
    my ($task, $expected);
    {
        local $, = '|';
        local $\ = '!';
        open(my $capture, '>:utf8', \$expected) or die $!;
        if ($method eq 'say') { CORE::say {$capture} @values }
        else { CORE::print {$capture} @values }
        CORE::close($capture) or die $!;
        utf8::decode($expected);
        $value->{calls} = 0;
        $task = XPerl::Async::IO->$method($writer, \@values, 1);
    }
    $value->{value} = 'changed';
    @values = ('replaced');
    is(run($task), 1, "$method returns true after writing its snapshot");
    is($value->{calls}, 1, "$method stringifies an object once at request time");
    run(XPerl::Async::IO->close($writer, 1));
    my $received = '';
    while (length(my $part = run(XPerl::Async::IO->read($reader, 100, 1)))) {
        $received .= $part;
    }
    is($received, $expected, "$method matches core output with separators and text layers");
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints(':raw');
    is(run(XPerl::Async::IO->print($writer, [], 0)), 1, 'empty print succeeds');
    is(run(XPerl::Async::IO->say($writer, [], 1)), 1, 'empty say succeeds');
    is(run(XPerl::Async::IO->getc($reader, 1)), "\n", 'empty say emits a newline');
    my $ok = eval { run(XPerl::Async::IO->getc($reader, 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT', operation => 'getc'),
        'getc timeout identifies the public operation');
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

for my $method ('print', 'say') {
    my ($reader, $writer) = endpoints(':raw');
    IO::Handle::blocking($writer, 0);
    my $prefill = 0;
    while (defined(my $n = syswrite($writer, 'p' x 4096))) { $prefill += $n }
    die $! unless $! == EAGAIN || $! == EWOULDBLOCK;
    binmode($_, ':encoding(UTF-8)') or die $! for ($reader, $writer);
    my $text = "\x{20ac}" x 20000;
    my $formatted = $text . ($method eq 'say' ? "\n" : '');
    my $ok = eval { run(XPerl::Async::IO->$method($writer, [$text], 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT', operation => $method),
        "$method timeout identifies the public operation");
    my $accepted = XPerl::Async::IO::_details(${^ERROR_OBJ})->{transferred};
    ok($accepted > 0 && $accepted < length($formatted),
        "$method timeout reports a logical prefix of formatted output");
    my $root = async sub () {
        my $receive = (async sub () {
            my $all = '';
            while (length(my $part = await XPerl::Async::IO->read($reader, 1024, 5))) {
                $all .= $part;
            }
            return $all;
        })->();
        await XPerl::Async::IO->flush($writer, 5);
        await XPerl::Async::IO->close($writer, 5);
        return await $receive;
    };
    is(run($root->()), ('p' x $prefill) . substr($formatted, 0, $accepted),
        "$method retains exactly its accepted prefix after timeout");
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints(':raw');
    my @warnings;
    {
        local $SIG{__WARN__} = sub { push @warnings, shift };
        run(XPerl::Async::IO->print($writer, ["\x{20ac}"], 1));
    }
    is(scalar @warnings, 1, 'binary print preserves the core wide-character warning');
    is(run(XPerl::Async::IO->read($reader, 10, 1)), "\xe2\x82\xac",
        'binary print preserves core wide-character output bytes');
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

for my $method ('print', 'say') {
    my ($reader, $writer) = endpoints();
    my @warnings;
    {
        no warnings 'uninitialized';
        local $SIG{__WARN__} = sub { push @warnings, shift };
        run(XPerl::Async::IO->$method($writer, [undef], 1));
    }
    is(scalar @warnings, 0, "$method honors disabled caller warnings");
    my $ok;
    {
        use warnings FATAL => 'uninitialized';
        $ok = eval { XPerl::Async::IO->$method($writer, [undef], 1); 1 };
    }
    ok(!$ok, "$method honors fatal caller warnings before starting output");
    is(run(XPerl::Async::IO->write_all($writer, 'x', 1)), 1,
        "$method formatting failure leaves the writer available");
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    my ($reader, $writer) = endpoints(':crlf:encoding(UTF-8)');
    my $value = bless { value => "\x{20ac}", calls => 0 }, 'AsyncPrintValue';
    my @values = ("\xe9", $value, 42);
    my ($task, $expected);
    {
        # Like core printf, the method ignores $, and $\.
        local $, = '|';
        local $\ = '!';
        open(my $capture, '>:utf8', \$expected) or die $!;
        CORE::printf {$capture} "%s-%s-%03d\n", @values;
        CORE::close($capture) or die $!;
        utf8::decode($expected);
        $value->{calls} = 0;
        $task = XPerl::Async::IO->printf($writer, "%s-%s-%03d\n", \@values, 1);
    }
    $value->{value} = 'changed';
    @values = ('replaced');
    is(run($task), 1, 'printf returns true after writing its snapshot');
    is($value->{calls}, 1, 'printf stringifies an object once at request time');
    run(XPerl::Async::IO->close($writer, 1));
    my $received = '';
    while (length(my $part = run(XPerl::Async::IO->read($reader, 100, 1)))) {
        $received .= $part;
    }
    is($received, $expected, 'printf matches core output with text layers');
    is($received, "\x{e9}-\x{20ac}-042\n", 'printf ignores the output separators');
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints(':raw');
    my @warnings;
    {
        local $SIG{__WARN__} = sub { push @warnings, shift };
        no warnings 'missing';
        run(XPerl::Async::IO->printf($writer, '%s%s', ['a'], 1));
    }
    is(scalar @warnings, 0, 'printf honors disabled caller warnings');
    {
        local $SIG{__WARN__} = sub { push @warnings, shift };
        use warnings 'missing';
        run(XPerl::Async::IO->printf($writer, '%s%s', ['b'], 1));
    }
    like($warnings[0] // '', qr/Missing argument in printf/,
        'printf reports core formatting warnings');
    is(run(XPerl::Async::IO->read($reader, 10, 1)), 'ab', 'printf writes its formatted text');

    for my $case ([undef, [], 'an undefined format'], ['%s', 'x', 'a values scalar']) {
        my ($format, $values, $name) = @$case;
        my $ok = eval { XPerl::Async::IO->printf($writer, $format, $values, 1); 1 };
        ok(!$ok, "printf rejects $name");
    }
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

SKIP: {
    require './loc_tools.pl';
    skip('no LC_NUMERIC locale support', 1) unless locales_enabled('LC_NUMERIC');
    require POSIX;
    my $original = POSIX::setlocale(POSIX::LC_NUMERIC());
    my ($comma) = grep {
        POSIX::setlocale(POSIX::LC_NUMERIC(), $_)
            && POSIX::localeconv()->{decimal_point} eq ','
    } find_locales('LC_NUMERIC');
    skip('no locale with a comma decimal point', 1) unless defined $comma;
    POSIX::setlocale(POSIX::LC_NUMERIC(), $comma);
    my ($reader, $writer) = endpoints(':raw');
    {
        use locale;
        run(XPerl::Async::IO->printf($writer, '%.1f ', [1.5], 1));
        run(XPerl::Async::IO->print($writer, [2.5, ' '], 1));
    }
    run(XPerl::Async::IO->printf($writer, '%.1f', [3.5], 1));
    POSIX::setlocale(POSIX::LC_NUMERIC(), $original);
    is(run(XPerl::Async::IO->read($reader, 20, 1)), '1,5 2,5 3.5',
        'formatted output follows the caller\'s locale scope');
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

fresh_perl_is(<<'PERL', 'ok', {}, 'a cold async layer load preserves direct CV warning hooks');
use xperl;
pipe(my $reader, my $writer) or die $!;
my @warnings;
local $SIG{__WARN__} = sub { push @warnings, shift };
my $root = async sub {
    binmode($writer, ':encoding(UTF-8)') or die $!;
    print {$writer} chr(0x20ac);
    close $writer or die $!;
};
run($root->());
read($reader, my $bytes, 3) == 3 or die $!;
die 'wrong encoding' unless $bytes eq "\xe2\x82\xac";
warn "outside\n";
die 'warning hook not restored' unless @warnings == 1 && $warnings[0] eq "outside\n";
print 'ok';
PERL

fresh_perl_is(<<'PERL', 'ok', { switches => ['-T'] }, 'native layered reads preserve input taint');
use xperl;
use XPerl::Async::IO;
use Scalar::Util qw(tainted);
for my $record (0, 1) {
    pipe(my $reader, my $writer) or die $!;
    print {$writer} "input\n" or die $!;
    close($writer) or die $!;
    my $value = run($record
        ? XPerl::Async::IO->readline($reader, 5)
        : XPerl::Async::IO->read($reader, 6, 5));
    die 'input lost its taint' unless tainted($value);
    XPerl::Async::IO->close_now($reader);
}
print 'ok';
PERL

# Newline translation above a wide encoding, the only order that works
# for UTF-16 and UTF-32. The input arrives a byte at a time, so a code
# unit and a CR LF pair are split across waits.
for my $encoding ('UTF-16LE', 'UTF-32BE', 'UTF-8') {
    my ($reader, $writer) = endpoints(":encoding($encoding):crlf");
    my $bytes = Encode::encode($encoding, "caf\x{e9}\r\nline\r\n\x{263a}\r\nrec;ord;");
    binmode $writer, ':raw';
    my $root = async sub () {
        my $feeder = (async sub () {
            for my $byte (split //, $bytes) {
                await XPerl::Async::IO->write_all($writer, $byte, 5);
                await XPerl::Task->delay(0);
            }
            await XPerl::Async::IO->close($writer, 5);
        })->();
        my @lines;
        push @lines, await XPerl::Async::IO->readline($reader, 5) for 1 .. 3;
        {
            local $/ = ';';
            push @lines, await XPerl::Async::IO->readline($reader, 5);
        }
        await $feeder;
        return \@lines;
    };
    is("@{run($root->())}", "caf\x{e9}\n line\n \x{263a}\n rec;",
        "$encoding below :crlf: lines split across waits are translated");
    XPerl::Async::IO->close_now($reader);

    ($reader, $writer) = endpoints(":encoding($encoding):crlf");
    my $text = "caf\x{e9}\n\x{263a}\n" x 2000;
    my $writing = async sub () {
        my $drain = (async sub () {
            my $all = '';
            binmode $reader, ':raw';
            while (length(my $chunk = await XPerl::Async::IO->read($reader, 4096, 5))) {
                $all .= $chunk;
            }
            return $all;
        })->();
        my $count = await XPerl::Async::IO->write_all($writer, $text, 5);
        await XPerl::Async::IO->close($writer, 5);
        return [$count, await $drain];
    };
    my ($count, $written) = @{run($writing->())};
    is($count, length $text, "$encoding below :crlf: the write counts characters");
    ok($written eq Encode::encode($encoding, $text =~ s/\n/\r\n/gr),
        "$encoding below :crlf: output is encoded after newline expansion");
    XPerl::Async::IO->close_now($reader);
}

{
    # A bare :utf8 flag claims characters without decoding anything.
    my ($reader, $writer) = endpoints(':utf8');
    ok(!eval { run(XPerl::Async::IO->readline($reader, 1)); 1 },
        'a bare :utf8 flag is still refused');
    close $_ for ($reader, $writer);
}

alarm 0;
done_testing();
