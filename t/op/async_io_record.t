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
use IO::Handle ();
use Errno qw(EAGAIN EWOULDBLOCK);
no warnings 'experimental::builtin';
skip_all('requires native PerlIO bindings') unless XPerl::Async::IO::_perlio_available();
alarm 60;

sub endpoints ($layers = ':encoding(UTF-8)') {
    pipe(my $reader, my $writer) or die $!;
    binmode($_, ":raw$layers") or die $! for ($reader, $writer);
    return ($reader, $writer);
}

for my $layers (':raw', ':encoding(UTF-8)', ':crlf:encoding(UTF-8)') {
    for my $separator ("\n", 'abab', "\xe9", '', \3, undef) {
        my $text = "\n\n0\xe9ababx\n\n\ny\xe9\n\n\nlast";
        my $external = '';
        open(my $encode, ">:raw$layers", \$external) or die $!;
        print {$encode} $text;
        CORE::close($encode) or die $!;
        open(my $control, "<:raw$layers", \$external) or die $!;
        my @expected;
        {
            local $/ = $separator;
            while (defined(my $record = CORE::readline($control))) { push @expected, $record }
        }
        my ($reader, $writer) = endpoints($layers);
        my $root = async sub () {
            my $send = (async sub () {
                await XPerl::Async::IO->write_all($writer, $text, 5);
                await XPerl::Async::IO->close($writer, 5);
            })->();
            my @got;
            while (1) {
                my $request;
                { local $/ = $separator; $request = XPerl::Async::IO->readline($reader, 5) }
                my $record = await $request;
                last unless defined $record;
                push @got, $record;
            }
            await $send;
            return \@got;
        };
        my $got = run($root->());
        is(join('|', @$got), join('|', @expected), "$layers record contents match synchronous IO");
        is(scalar @$got, scalar @expected, "$layers record count matches synchronous IO");
        XPerl::Async::IO->close_now($reader);
    }
}

{
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->print($writer, ["prefix\x{20ac}"], 1));
    my $root = async sub () {
        my $request = XPerl::Async::IO->readline($reader, 5);
        await XPerl::Task->delay(0);
        is($request->state, 'waiting', 'an incomplete record waits');
        $request->cancel;
        my $ok = eval { await $request; 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'a partial record read can be cancelled');
        is(CORE::getc($reader), 'p', 'ordinary getc sees the cancelled record prefix');
        await XPerl::Async::IO->say($writer, ['suffix'], 1);
        is(await XPerl::Async::IO->readline($reader, 1), "refix\x{20ac}suffix\n",
            'async readline sees the unconsumed prefix after synchronous input');
    };
    run($root->());
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->print($writer, ["long\x{20ac}"], 1));
    my $ok = eval { run(XPerl::Async::IO->readline($reader, 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'),
        'an incomplete record times out');
    run(XPerl::Async::IO->say($writer, ['tail'], 1));
    is(CORE::readline($reader), "long\x{20ac}tail\n",
        'ordinary readline sees the complete retained prefix after timeout');
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

for my $layers (':raw', ':encoding(UTF-8)') {
    my ($reader, $writer) = endpoints($layers);
    run(XPerl::Async::IO->close($writer, 1));
    is(run(XPerl::Async::IO->slurp($reader, 1)), '', "$layers empty slurp returns an empty string once");
    is(run(XPerl::Async::IO->slurp($reader, 1)), undef, "$layers subsequent slurp returns undef");
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    my $text = ("abab\x{20ac}" x 50000) . "\nlast";
    my $root = async sub () {
        my $send = (async sub () {
            await XPerl::Async::IO->write_all($writer, $text, 5);
            await XPerl::Async::IO->close($writer, 5);
        })->();
        is(await XPerl::Async::IO->readline($reader, 5), substr($text, 0, -4),
            'a record larger than the native attempt bound stays intact');
        is(await XPerl::Async::IO->slurp($reader, 5), 'last', 'slurp includes retained read-ahead');
        await $send;
    };
    run($root->());
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->print($writer, ['firstabababnext'], 1));
    my $request;
    { local $/ = 'ababab'; $request = XPerl::Async::IO->readline($reader, 1) }
    is(run($request), 'firstababab', 'the record separator is captured at request time');
    is(IO::Handle::input_line_number($reader), 1, 'async records update the handle line count');
    is($., 1, 'async records select the handle for the current line number');
    my $ok = eval { run(XPerl::Async::IO->readline($reader, 0)); 1 };
    ok(!$ok, 'a changed separator can suspend on retained read-ahead');
    {
        local $/ = 'ex';
        is(run(XPerl::Async::IO->readline($reader, 1)), 'nex',
            'changing a separator rescans the unconsumed prefix');
    }
    is(CORE::getc($reader), 't', 'ordinary input sees read-ahead after a separator change');
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->print($writer, ["copy\x{20ac}"], 1));
    eval { run(XPerl::Async::IO->readline($reader, 0)) };
    open(my $copy, '<&', $reader) or die $!;
    is(CORE::read($copy, my $copied, 5), 5, 'duplication preserves an unreturned record');
    is($copied, "copy\x{20ac}", 'the duplicate owns a copy of the logical prefix');
    CORE::close($copy);
    run(XPerl::Async::IO->say($writer, ['tail'], 1));
    is(run(XPerl::Async::IO->readline($reader, 1)), "copy\x{20ac}tail\n",
        'reading a duplicate leaves the original prefix intact');
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    my ($reader, $writer) = endpoints();
    binmode($writer, ':raw') or die $!;
    syswrite($writer, "\xff") == 1 or die $!;
    my $ok;
    {
        local $SIG{__WARN__} = sub { CORE::close($reader) };
        $ok = eval { run(XPerl::Async::IO->readline($reader, 0)); 1 };
    }
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
        'a codec warning callback can close during record accumulation');
    ok(!defined fileno($reader), 'the callback-closed record handle stays closed');
    XPerl::Async::IO->close_now($writer);
}

SKIP: {
    skip('requires ithreads', 2) unless $Config::Config{useithreads};
    require threads;
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->print($writer, ["clone\x{20ac}"], 1));
    eval { run(XPerl::Async::IO->readline($reader, 0)) };
    my $thread = threads->create(sub {
        CORE::read($reader, my $copy, 6) == 6 or die $!;
        return $copy;
    });
    is($thread->join, "clone\x{20ac}", 'an interpreter clone owns its retained record prefix');
    run(XPerl::Async::IO->say($writer, ['tail'], 1));
    is(run(XPerl::Async::IO->readline($reader, 1)), "clone\x{20ac}tail\n",
        'the parent prefix survives reading the interpreter clone');
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    my ($reader, $writer) = endpoints(':raw');
    run(XPerl::Async::IO->print($writer, ["line\nretained"], 1));
    is(run(XPerl::Async::IO->readline($reader, 1)), "line\n", 'a binary record retains read-ahead');
    my $ok = eval { XPerl::Async::IO::_state($reader); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
        'raw takeover rejects the record buffer while it retains input');
    is(run(XPerl::Async::IO->read($reader, 8, 1)), 'retained', 'normal reads drain the record buffer');
    $ok = eval { XPerl::Async::IO::_state($reader); 1 };
    ok($ok, 'an empty binary record layer permits raw transport takeover');
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

SKIP: {
    skip('requires XS::APItest', 2) unless eval { require XS::APItest; 1 };
    for my $operation ('readline', 'slurp') {
        my ($reader, $writer) = endpoints(':raw');
        XS::APItest::perlio_nbio_error_layer($reader);
        my $ok = eval { run(XPerl::Async::IO->$operation($reader, 0)); 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE',
                operation => $operation, errno => Errno::EIO()),
            "$operation preserves downstream EIO instead of returning EOF");
        XPerl::Async::IO->close_now($_) for ($reader, $writer);
    }
}

{
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->say($writer, ["\x{20ac}"], 1));
    is(XPerl::Async::IO->fileno($reader), CORE::fileno($reader), 'fileno is an immediate descriptor query');
    is(run(XPerl::Async::IO->eof($reader, 1)), 0, 'eof sees buffered logical input');
    is(run(XPerl::Async::IO->eof($reader, 1)), 0, 'repeated eof does not consume input');
    is(IO::Handle::input_line_number($reader), 0, 'eof does not advance the line count');
    is(run(XPerl::Async::IO->readline($reader, 1)), "\x{20ac}\n", 'record input sees the prefix inspected by eof');
    my $ok = eval { run(XPerl::Async::IO->eof($reader, 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT', operation => 'eof'),
        'eof waits for logical data or EOF, not readiness alone');
    run(XPerl::Async::IO->close($writer, 1));
    is(run(XPerl::Async::IO->eof($reader, 1)), 1, 'eof reports the closed input stream');
    run(XPerl::Async::IO->close($reader, 1));
    is(XPerl::Async::IO->fileno($reader), undef, 'fileno returns undef on a closed handle');
}

{
    my ($reader, $writer) = endpoints(':raw');
    run(XPerl::Async::IO->write_all($writer, "\xe2\x82\xac\n", 1));
    is(run(XPerl::Async::IO->eof($reader, 1)), 0, 'a binary eof probe retains byte read-ahead');
    is(run(XPerl::Async::IO->binmode($reader, ':encoding(UTF-8)', 1)), 1,
        'binmode applies a text layer to an idle input handle');
    is(run(XPerl::Async::IO->readline($reader, 1)), "\x{20ac}\n",
        'binmode preserves retained byte input beneath the new decoder');
    is(run(XPerl::Async::IO->binmode($writer, ':encoding(UTF-8)', 1)), 1,
        'binmode applies a text layer to an idle output handle');
    run(XPerl::Async::IO->say($writer, ["\x{10000}"], 1));
    is(run(XPerl::Async::IO->readline($reader, 1)), "\x{10000}\n",
        'output after binmode follows the new encoding');
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    my ($reader, $writer) = endpoints(':raw');
    my $root = async sub () {
        my $request = XPerl::Async::IO->read($reader, 1, 5);
        await XPerl::Task->delay(0);
        my $ok = eval { await XPerl::Async::IO->binmode($reader, ':encoding(UTF-8)', 1); 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE', operation => 'binmode'),
            'binmode rejects a handle with an active reader');
        $request->cancel;
        eval { await $request };
        is(await XPerl::Async::IO->binmode($reader, ':encoding(UTF-8)', 1), 1,
            'binmode succeeds after reader cancellation releases ownership');
    };
    run($root->());
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    my ($reader, $writer) = endpoints(':raw');
    IO::Handle::blocking($writer, 0);
    1 while defined syswrite($writer, 'p' x 4096);
    die $! unless $! == EAGAIN || $! == EWOULDBLOCK;
    eval { run(XPerl::Async::IO->write_all($writer, 'x' x 100000, 0)) };
    my $root = async sub () {
        my $change = XPerl::Async::IO->binmode($writer, ':encoding(UTF-8)', 5);
        await XPerl::Task->delay(0);
        is($change->state, 'waiting', 'binmode waits while old output drains');
        $change->cancel;
        my $ok = eval { await $change; 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'a waiting binmode can be cancelled');
        ok(!grep($_ eq 'encoding', PerlIO::get_layers($writer)),
            'cancelling the drain leaves the old layer configuration');
    };
    run($root->());
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    my ($reader, $writer) = endpoints(':raw');
    run(XPerl::Async::IO->say($writer, ['x'], 1));
    is(run(XPerl::Async::IO->readline($reader, 1)), "x\n", 'record buffering precedes ordinary EOF');
    run(XPerl::Async::IO->close($writer, 1));
    is(CORE::getc($reader), undef, 'ordinary getc observes EOF after the buffered record');
    is(run(XPerl::Async::IO->slurp($reader, 1)), undef,
        'slurp preserves an EOF already observed by ordinary input');
    XPerl::Async::IO->close_now($reader);
}

for my $probe ('async', 'sync') {
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->close($writer, 1));
    ok($probe eq 'async' ? run(XPerl::Async::IO->eof($reader, 1)) : CORE::eof($reader),
        "$probe EOF sees an initially empty stream");
    is(run(XPerl::Async::IO->slurp($reader, 1)), '',
        "$probe EOF inspection preserves the first empty slurp");
    is(run(XPerl::Async::IO->slurp($reader, 1)), undef,
        "$probe EOF inspection does not repeat the empty slurp");
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->say($writer, ['x'], 1));
    run(XPerl::Async::IO->close($writer, 1));
    is(CORE::readline($reader), "x\n", 'ordinary input completes a record first');
    is(run(XPerl::Async::IO->slurp($reader, 1)), undef,
        'async slurp preserves the ordinary handle record state');
    XPerl::Async::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    run(XPerl::Async::IO->close($writer, 1));
    is(run(XPerl::Async::IO->slurp($reader, 1)), '', 'async input completes the empty slurp first');
    local $/ = undef;
    is(CORE::readline($reader), undef, 'ordinary slurp sees the async handle record state');
    XPerl::Async::IO->close_now($reader);
}

alarm 0;
done_testing();
