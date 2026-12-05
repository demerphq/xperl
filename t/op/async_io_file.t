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
use xperl;
use XPerl::Async::IO;
use Fcntl qw(O_RDONLY O_WRONLY O_CREAT O_EXCL);
use Fcntl qw(SEEK_SET SEEK_CUR SEEK_END);
use Cwd qw(getcwd);
use IO::Handle ();
use constant NBIO_PROGRESS => 1;

skip_all('requires native PerlIO bindings') unless XPerl::Async::IO::_perlio_available();
alarm 60;

for my $layers (':raw', ':encoding(UTF-8)', ':crlf:encoding(UTF-8)') {
    my $path = tempfile();
    my $text = $layers eq ':raw' ? "a\x00\xff\n" x 20000 : "a\x{20ac}\n" x 20000;
    my $writer = run(XPerl::Async::IO->open(">$layers", $path, 5));
    ok(defined fileno($writer), "$layers open returns a real handle");
    is(run(XPerl::Async::IO->write_all($writer, $text, 5)), length($text),
        "$layers file output counts logical characters");
    ok(run(XPerl::Async::IO->close($writer, 5)), "$layers close awaits final output");
    ok(!defined fileno($writer), "$layers closed handle has no descriptor");

    my $reader = run(XPerl::Async::IO->open("<$layers", $path, 5));
    is(run(XPerl::Async::IO->slurp($reader, 5)), $text,
        "$layers file layers decode without caller conversion");
    ok(run(XPerl::Async::IO->eof($reader, 5)), "$layers EOF follows decoded input");
    ok(run(XPerl::Async::IO->close($reader, 5)), "$layers read-only close succeeds");
}

{
    my $path = tempfile();
    my $writer = run(XPerl::Async::IO->sysopen($path, O_WRONLY | O_CREAT | O_EXCL, 0600, 5));
    run(XPerl::Async::IO->write_all($writer, "first\n", 5));
    run(XPerl::Async::IO->close($writer, 5));
    my $append = run(XPerl::Async::IO->open('>>', $path, 5));
    run(XPerl::Async::IO->print($append, ["second\n"], 5));
    run(XPerl::Async::IO->close($append, 5));
    my $reader = run(XPerl::Async::IO->sysopen($path, O_RDONLY, 0, 5));
    is(run(XPerl::Async::IO->readline($reader, 5)), "first\n", 'sysopen shares record IO');
    is(run(XPerl::Async::IO->readline($reader, 5)), "second\n", 'append preserves existing output');
    run(XPerl::Async::IO->close($reader, 5));
}

{
    my $path = tempfile();
    my $ok = eval { run(XPerl::Async::IO->open('<', $path, 5)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
        'a missing file reports an OS error through the exception framework');
}

{
    my $directory = tempfile();
    mkdir($directory) or die $!;
    my $renamed = "$directory-renamed";
    my $cwd = getcwd();
    chdir($directory) or die $!;
    my $request = XPerl::Async::IO->open('>', 'relative', 5);
    chdir($cwd) or die $!;
    rename($directory, $renamed) or die $!;
    my $writer = run($request);
    run(XPerl::Async::IO->write_all($writer, 'snapshot', 5));
    run(XPerl::Async::IO->close($writer, 5));
    ok(-f "$renamed/relative", 'relative open retains the request-time directory after rename');
    unlink("$renamed/relative") or die $!;
    rmdir($renamed) or die $!;
}

{
    my $path = tempfile();
    CORE::open(my $seed, '>', $path) or die $!;
    CORE::print {$seed} 'data' or die $!;
    CORE::close($seed) or die $!;
    my $reader = run(XPerl::Async::IO->open('<', $path, 5));
    my $ok = eval { run(XPerl::Async::IO->write_all($reader, 'wrong direction', 5)); 1 };
    ok(!$ok, 'write to a read-only async file fails without a native assertion');
    is(run(XPerl::Async::IO->slurp($reader, 5)), 'data', 'a rejected write preserves readable data');
    run(XPerl::Async::IO->close($reader, 5));
}

for my $layers (':raw', ':encoding(UTF-8)', ':crlf:encoding(UTF-8)') {
    my $path = tempfile();
    my $text = $layers eq ':raw' ? "ab\ncd\n" : "a\x{20ac}\nb\x{e9}\n";
    CORE::open(my $seed, ">$layers", $path) or die $!;
    CORE::print {$seed} $text or die $!;
    CORE::close($seed) or die $!;
    CORE::open(my $ordinary, "<$layers", $path) or die $!;
    my $expected = <$ordinary>;
    my $cookie = CORE::tell($ordinary);
    my $second = <$ordinary>;
    CORE::close($ordinary) or die $!;
    my $reader = run(XPerl::Async::IO->open("<$layers", $path, 5));
    is(run(XPerl::Async::IO->readline($reader, 5)), $expected, "$layers first record");
    is(run(XPerl::Async::IO->tell($reader, 5)), $cookie, "$layers tell matches synchronous IO");
    ok(!run(XPerl::Async::IO->eof($reader, 5)), "$layers EOF probe sees the next record");
    is(run(XPerl::Async::IO->tell($reader, 5)), $cookie, "$layers EOF probe preserves position");
    is(run(XPerl::Async::IO->readline($reader, 5)), $second, "$layers second record");
    ok(run(XPerl::Async::IO->seek($reader, $cookie, SEEK_SET, 5)), "$layers restore saved cookie");
    is(run(XPerl::Async::IO->readline($reader, 5)), $second, "$layers restored record");
    ok(run(XPerl::Async::IO->seek($reader, 0, SEEK_END, 5)), "$layers seek to worker-reported end");
    ok(run(XPerl::Async::IO->eof($reader, 5)), "$layers EOF at end position");
    run(XPerl::Async::IO->close($reader, 5));
}

for my $layers (':raw', ':encoding(UTF-8)', ':crlf:encoding(UTF-8)') {
    my $path = tempfile();
    my $writer = run(XPerl::Async::IO->open('>', $path, 5));
    run(XPerl::Async::IO->write_all($writer, 'abc', 5));
    run(XPerl::Async::IO->close($writer, 5));
    my $append = run(XPerl::Async::IO->open(">>$layers", $path, 5));
    CORE::open(my $other, '>>', $path) or die $!;
    CORE::print {$other} 'external' or die $!;
    CORE::close($other) or die $!;
    my $payload = $layers eq ':raw' ? "Z\n" : "\x{20ac}\n";
    run(XPerl::Async::IO->write_all($append, $payload, 5));
    my $expected = $layers eq ':raw' ? 13 : $layers =~ /crlf/ ? 16 : 15;
    is(run(XPerl::Async::IO->tell($append, 5)), $expected,
        "$layers append tell includes output from another handle");
    run(XPerl::Async::IO->close($append, 5));
}

{
    my $path = tempfile();
    my $handle = run(XPerl::Async::IO->open('+>', $path, 5));
    run(XPerl::Async::IO->write_all($handle, "abc\ndef\n", 5));
    run(XPerl::Async::IO->seek($handle, 0, SEEK_SET, 5));
    is(run(XPerl::Async::IO->readline($handle, 5)), "abc\n", 'update file reads first record');
    run(XPerl::Async::IO->write_all($handle, 'Z', 5));
    is(run(XPerl::Async::IO->slurp($handle, 5)), "ef\n", 'output switches at the logical read position');
    run(XPerl::Async::IO->close($handle, 5));
}

{
    my $path = tempfile();
    my $writer = run(XPerl::Async::IO->open('>', $path, 5));
    run(XPerl::Async::IO->write_all($writer, "one\ntwo\n", 5));
    run(XPerl::Async::IO->close($writer, 5));
    my $reader = run(XPerl::Async::IO->open('<', $path, 5));
    is(run(XPerl::Async::IO->readline($reader, 5)), "one\n", 'retain a record position before metadata failure');
    my $cookie = run(XPerl::Async::IO->tell($reader, 5));
    my $ok = eval { run(XPerl::Async::IO->seek($reader, -1000, SEEK_END, 5)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
        'a seek before the start reports its metadata error');
    is(run(XPerl::Async::IO->tell($reader, 5)), $cookie, 'failed end metadata preserves logical position');
    is(run(XPerl::Async::IO->readline($reader, 5)), "two\n", 'failed end metadata preserves decoded input');
    my $abandoned = XPerl::Async::IO::Worker::_file_end($reader, -1);
    ok($abandoned->{request}, 'end preparation has its own request identity');
    CORE::open(my $other, '>>', $path) or die $!;
    CORE::print {$other} 'tail' or die $!;
    CORE::close($other) or die $!;
    run(XPerl::Async::IO->seek($reader, 0, SEEK_END, 5));
    is(run(XPerl::Async::IO->tell($reader, 5)), 12, 'a new seek does not adopt abandoned metadata');
    run(XPerl::Async::IO->close($reader, 5));
}

{
    require Time::HiRes;
    my $path = tempfile();
    my $handle = run(XPerl::Async::IO->open('>', $path, 5));
    run(XPerl::Async::IO->finish($handle, 5));
    my $descriptor = fileno($handle);
    my $result = XPerl::Async::IO::Worker::_file_close($handle);
    ok(!defined(fileno($handle)) || fileno($handle) < 0,
        'physical close withdraws the public descriptor before teardown');
    my $ok = eval { XPerl::Async::IO->write($handle, 'late', 5); 1 };
    ok(!$ok, 'a closing file rejects new output');
    my $until = Time::HiRes::time() + 5;
    while ($result->{status} == XPerl::Async::IO::_NBIO_WAIT()) {
        die 'physical close did not finish' if Time::HiRes::time() > $until;
        Time::HiRes::sleep(.001);
        $result = XPerl::Async::IO::Worker::_file_close($handle);
    }
    is($result->{status}, XPerl::Async::IO::_NBIO_DONE(), 'physical close completion can outlive its initiating operation');
    my (@fill, $replacement);
    for (0 .. $descriptor) {
        CORE::open(my $next, '+>', tempfile()) or die $!;
        if (fileno($next) == $descriptor) {
            $replacement = $next;
            last;
        }
        push @fill, $next;
    }
    ok(defined($replacement), 'reuse the physically closed source descriptor');
    ok(run(XPerl::Async::IO->close($handle, 5)), 'a later close adopts physical completion');
    ok(CORE::print({$replacement} 'still open'), 'adopting close leaves the recycled descriptor open');
    CORE::close($replacement) or die $!;
    CORE::close($_) or die $! for @fill;
}

# An interrupted record read keeps its unreturned prefix in the record
# layer. Consuming part of it in another record mode or through ordinary
# reads must still give the cookie synchronous IO reports at the same
# point, including through newline translation and decoding.
my %endings = (
    lf    => join('', map { "line $_ caf\x{e9}\n" } 1 .. 2000),
    crlf  => join('', map { "line $_ caf\x{e9}\r\n" } 1 .. 2000),
    mixed => join('', map { "line $_ caf\x{e9}" . ($_ % 3 ? "\r\n" : "\n") } 1 .. 2000),
);
for my $ending (sort keys %endings) {
    my $path = tempfile();
    CORE::open(my $seed, '>:raw:encoding(UTF-8)', $path) or die $!;
    CORE::print {$seed} $endings{$ending} or die $!;
    CORE::close($seed) or die $!;
    for my $layers (':raw', ':crlf', ':encoding(UTF-8)', ':crlf:encoding(UTF-8)') {
        require Time::HiRes;
        my $name = "$ending $layers";
        my $reader = run(XPerl::Async::IO->open("<$layers", $path, 5));
        CORE::open(my $control, "<$layers", $path) or die $!;
        my $until = Time::HiRes::time() + 5;
        my ($result, $chunks) = (undef, 2);
        do {
            die 'record prefix did not arrive' if Time::HiRes::time() > $until;
            $result = XPerl::Async::IO::Worker::_perlio_record($reader, 3, '');
            die 'record prefix failed' if $result->{status} < 0;
            Time::HiRes::sleep(.001) if $result->{status} == XPerl::Async::IO::_NBIO_WAIT();
            --$chunks if $result->{status} == NBIO_PROGRESS;
        } while ($chunks && !exists $result->{data});
        ok(!exists($result->{data}), "$name an unfinished slurp retains its prefix");
        is(run(XPerl::Async::IO->tell($reader, 5)), CORE::tell($control),
            "$name retained input has its original cookie");

        my $line = <$control>;
        is(run(XPerl::Async::IO->readline($reader, 5)), $line,
            "$name a record in another mode comes from the prefix");
        is(run(XPerl::Async::IO->tell($reader, 5)), CORE::tell($control),
            "$name a partly consumed prefix reports the exact cookie");

        CORE::read($control, my $want, 3);
        CORE::read($reader, my $got, 3) == 3 or die $!;
        is($got, $want, "$name ordinary reads consume the same prefix");
        is(run(XPerl::Async::IO->tell($reader, 5)), CORE::tell($control),
            "$name ordinary reads keep the cookie exact");

        my $cookie = CORE::tell($control);
        $line = <$control>;
        ok(run(XPerl::Async::IO->seek($reader, 0, SEEK_CUR, 5)),
            "$name a relative seek inside the prefix succeeds");
        is(run(XPerl::Async::IO->readline($reader, 5)), $line,
            "$name a relative seek resumes at the same input");

        ok(run(XPerl::Async::IO->seek($reader, $cookie, SEEK_SET, 5)),
            "$name restore a cookie taken inside the prefix");
        is(run(XPerl::Async::IO->readline($reader, 5)), $line,
            "$name the restored cookie resumes at the same input");
        run(XPerl::Async::IO->close($reader, 5));
        CORE::close($control);
    }
}

SKIP: {
    skip('requires ithreads', 1) unless $Config::Config{useithreads};
    fresh_perl_is(<<'PERL', 'ok', {}, 'a thread clone cannot share a live file transport');
use xperl;
use XPerl::Async::IO;
use threads;
use File::Temp ();
my ($seed, $path) = File::Temp::tempfile(UNLINK => 1);
print {$seed} 'parent' or die $!;
close($seed) or die $!;
my $handle = run(XPerl::Async::IO->open('<', $path, 5));
my $child = threads->create(sub {
    my $ok = eval { run(XPerl::Async::IO->read($handle, 1, 5)); 1 };
    return !$ok;
});
die 'child accepted the parent transport' unless $child->join;
die 'parent input changed' unless run(XPerl::Async::IO->slurp($handle, 5)) eq 'parent';
run(XPerl::Async::IO->close($handle, 5));
print 'ok';
PERL
}

SKIP: {
    skip('requires fork', 2) unless $Config::Config{d_fork};
    require POSIX;
    my $path = tempfile();
    CORE::open(my $seed, '>', $path) or die $!;
    CORE::print {$seed} 'parent' or die $!;
    CORE::close($seed) or die $!;
    my $reader = run(XPerl::Async::IO->open('<', $path, 5));
    my $pid = fork();
    die $! unless defined $pid;
    if (!$pid) {
        alarm 5;
        my $ok = eval { XPerl::Async::IO->read($reader, 1, 5); 1 };
        CORE::close($reader);
        POSIX::_exit($ok ? 1 : 0);
    }
    waitpid($pid, 0) == $pid or die $!;
    is($?, 0, 'fork child rejects the inherited file and disposes its layers');
    is(run(XPerl::Async::IO->slurp($reader, 5)), 'parent',
        'child teardown preserves the parent worker and input position');
    run(XPerl::Async::IO->close($reader, 5));
}

for my $layer ('stdio', 'scalar') {
    my $path = tempfile();
    CORE::open(my $seed, '>', $path) or die $!;
    CORE::close($seed) or die $!;
    my $ok = eval { run(XPerl::Async::IO->open("<:$layer", $path, 5)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE')
        && ${^ERROR_OBJ} =~ /The :$layer layer cannot be used with async files/,
        "async open names the unusable :$layer layer");
}

# Adopting an ordinary handle gives a worker-backed copy with its own
# position, starting where the handle stands. The original stays usable.
{
    my $path = tempfile();
    CORE::open(my $seed, '>', $path) or die $!;
    CORE::print {$seed} "one\ntwo\nthree\n" or die $!;
    CORE::close($seed) or die $!;

    CORE::open(my $plain, '<', $path) or die $!;
    sysread($plain, my $first, 4) == 4 or die $!;
    my $async = run(XPerl::Async::IO->adopt($plain, 5));
    ok(defined fileno($async) && fileno($async) != fileno($plain),
        'adopt returns a handle on its own descriptor');
    is(run(XPerl::Async::IO->readline($async, 5)), "two\n",
        'the adopted handle starts at the original position');
    is(run(XPerl::Async::IO->slurp($async, 5)), "three\n", 'and reads on from there');
    is(sysseek($plain, 0, SEEK_CUR), 4, 'reading the copy leaves the original position alone');
    sysread($plain, my $rest, 100);
    is($rest, "two\nthree\n", 'the original handle still reads');
    ok(run(XPerl::Async::IO->close($async, 5)), 'the adopted handle closes');
    ok(defined fileno($plain), 'closing the copy leaves the original open');
    CORE::close($plain);
}

{
    my $path = tempfile();
    CORE::open(my $plain, '>>', $path) or die $!;
    CORE::print {$plain} "kept\n" or die $!;
    my $ok = eval { run(XPerl::Async::IO->adopt($plain, 5)); 1 };
    ok(!$ok && ${^ERROR_OBJ} =~ /unwritten output/, 'adopt refuses a handle with unflushed output');
    $plain->flush;
    my $async = run(XPerl::Async::IO->adopt($plain, 5));
    run(XPerl::Async::IO->print($async, ["added\n"], 5));
    ok(run(XPerl::Async::IO->close($async, 5)), 'an adopted append handle writes and closes');
    CORE::close($plain) or die $!;
    CORE::open(my $check, '<', $path) or die $!;
    is(do { local $/; <$check> }, "kept\nadded\n", 'appended output follows the original output');
}

{
    my $path = tempfile();
    CORE::open(my $seed, '>', $path) or die $!;
    CORE::print {$seed} "a\nb\n" or die $!;
    CORE::close($seed) or die $!;
    CORE::open(my $plain, '<', $path) or die $!;
    my $line = <$plain>;
    my $adopted = run(XPerl::Async::IO->adopt($plain, 5));
    is(run(XPerl::Async::IO->readline($adopted, 5)), "b\n",
        'adopt gives back input the handle read ahead');
    is(scalar(<$plain>), "b\n", 'and the original handle still reads from its own position');
    run(XPerl::Async::IO->close($adopted, 5));
    CORE::close($plain);

    pipe(my $r, my $w) or die $!;
    my $ok = eval { run(XPerl::Async::IO->adopt($r, 5)); 1 };
    ok(!$ok && ${^ERROR_OBJ} =~ /Only regular files/, 'adopt refuses a pipe');

    my $async = run(XPerl::Async::IO->open('<', $path, 5));
    $ok = eval { run(XPerl::Async::IO->adopt($async, 5)); 1 };
    ok(!$ok && ${^ERROR_OBJ} =~ /already an async file/, 'adopt refuses an async file');
    run(XPerl::Async::IO->close($async, 5));
}

# The adopted file has its own position, so neither duplicating it nor
# reading the duplicate moves the original handle.
SKIP: {
    skip('requires /proc descriptor reopening', 2) unless $^O eq 'linux' && -d '/proc/self/fd';
    my $path = tempfile();
    CORE::open(my $seed, '>', $path) or die $!;
    CORE::print {$seed} "one\ntwo\nthree\n" or die $!;
    CORE::close($seed) or die $!;
    CORE::open(my $plain, '<', $path) or die $!;
    sysread($plain, my $first, 4) == 4 or die $!;
    my $async = run(XPerl::Async::IO->adopt($plain, 5));
    run(XPerl::Async::IO->readline($async, 5));
    CORE::open(my $copy, '<&', $async) or die "dup: $!";
    my $line = <$copy>;
    is($line, "three\n", 'a duplicate of an adopted file starts at its position');
    is(sysseek($plain, 0, SEEK_CUR), 4, 'and the original handle has not moved');
    CORE::close($copy);
    run(XPerl::Async::IO->close($async, 5));
    CORE::close($plain);
}

# Input decoded through an encoding layer is given back too.
{
    my $path = tempfile();
    CORE::open(my $seed, '>:raw', $path) or die $!;
    CORE::print {$seed} "a\xe2\x82\xac\nb\xe2\x82\xac\n" or die $!;
    CORE::close($seed) or die $!;
    CORE::open(my $plain, '<:encoding(UTF-8)', $path) or die $!;
    my $line = <$plain>;
    my $async = run(XPerl::Async::IO->adopt($plain, 5));
    binmode($async, ':encoding(UTF-8)') or die $!;
    is(run(XPerl::Async::IO->readline($async, 5)), "b\x{20ac}\n",
        'adopt after encoded reads continues at the next character');
    run(XPerl::Async::IO->close($async, 5));
    CORE::close($plain);
}

# A read and append async file duplicates at its logical position, not
# at the end of the file.
{
    my $path = tempfile();
    CORE::open(my $seed, '>', $path) or die $!;
    CORE::print {$seed} "abcdefghijklm\n" or die $!;
    CORE::close($seed) or die $!;
    my $async = run(XPerl::Async::IO->open('+>>', $path, 5));
    run(XPerl::Async::IO->seek($async, 4, SEEK_SET, 5));
    CORE::open(my $copy, '<&', $async) or die "dup: $!";
    is(scalar(<$copy>), "efghijklm\n", 'an append file duplicates at its position');
    CORE::close($copy);
    run(XPerl::Async::IO->close($async, 5));
}

# A layer that reads while it is pushed, as PerlIO::gzip does to check the
# gzip header, can never work on an async handle. Async open and binmode
# report that instead of the EAGAIN the push failed with.
SKIP: {
    skip('requires XS::APItest', 4) unless eval { require XS::APItest; 1 };
    XS::APItest::perlio_define_push_read_layer();
    my $path = tempfile();
    CORE::open(my $seed, '>', $path) or die $!;
    CORE::print {$seed} "header\n" or die $!;
    CORE::close($seed) or die $!;

    my $ok = eval { run(XPerl::Async::IO->open('<:APItest_push_read', $path, 5)); 1 };
    ok(!$ok && "${^ERROR_OBJ}" =~ /does not support nonblocking/,
        'async open refuses a layer that reads while it is pushed');

    my $async = run(XPerl::Async::IO->open('<', $path, 5));
    $ok = eval { run(XPerl::Async::IO->binmode($async, ':APItest_push_read', 5)); 1 };
    ok(!$ok && "${^ERROR_OBJ}" =~ /does not support nonblocking/,
        'so does async binmode on a file');
    is(run(XPerl::Async::IO->readline($async, 5)), "header\n",
        'and the refused layer is removed again, leaving the handle usable');
    run(XPerl::Async::IO->close($async, 5));

    SKIP: {
        skip('requires POSIX pipes', 1) if $^O eq 'MSWin32';
        pipe(my $r, my $w) or die $!;
        $ok = eval { run(XPerl::Async::IO->binmode($r, ':APItest_push_read', 5)); 1 };
        ok(!$ok && "${^ERROR_OBJ}" =~ /does not support nonblocking/,
            'and on a pipe with nothing to read yet');
    }
}

# Duplicating an async file gives an ordinary handle at the async file's
# logical position, with read-ahead accounted for.
{
    my $path = tempfile();
    CORE::open(my $seed, '>', $path) or die $!;
    CORE::print {$seed} "alpha\nbeta\ngamma\n" or die $!;
    CORE::close($seed) or die $!;
    my $async = run(XPerl::Async::IO->open('<', $path, 5));
    is(run(XPerl::Async::IO->readline($async, 5)), "alpha\n", 'the async file reads a line');
    ok(CORE::open(my $copy, '<&', $async), 'an async file can be duplicated')
        or diag("dup: $!");
    ok(!XPerl::Async::IO::Worker::_file_info($copy), 'the duplicate is an ordinary handle');
    is(scalar(<$copy>), "beta\n", 'the duplicate starts at the logical position');
    is(run(XPerl::Async::IO->readline($async, 5)), "beta\n",
        'the async file keeps its own position');
    CORE::close($copy);
    run(XPerl::Async::IO->close($async, 5));

    my $out = tempfile();
    my $writer = run(XPerl::Async::IO->open('>', $out, 5));
    run(XPerl::Async::IO->write_all($writer, "head\n", 5));
    ok(CORE::open(my $sync, '>&', $writer), 'an async output file can be duplicated')
        or diag("dup: $!");
    CORE::print {$sync} "tail\n";
    CORE::close($sync) or die $!;
    run(XPerl::Async::IO->close($writer, 5));
    CORE::open(my $check, '<', $out) or die $!;
    is(do { local $/; <$check> }, "head\ntail\n", 'the duplicate writes after the async output');
}

{
    my $path = tempfile();
    CORE::open(my $seed, '>:raw', $path) or die $!;
    CORE::print {$seed} "a\xe2\x82\xac\nb\xe2\x82\xac\n" or die $!;
    CORE::close($seed) or die $!;
    my $async = run(XPerl::Async::IO->open('<:encoding(UTF-8)', $path, 5));
    is(run(XPerl::Async::IO->readline($async, 5)), "a\x{20ac}\n", 'an encoded async file reads a line');
    ok(CORE::open(my $copy, '<&', $async), 'an encoded async file can be duplicated');
    is(scalar(<$copy>), "b\x{20ac}\n", 'the duplicate decodes from the logical position');
    CORE::close($copy);
    run(XPerl::Async::IO->close($async, 5));
}

done_testing();
