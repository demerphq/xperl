#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('B');
    skip_all_without_dynamic_extension('Encode');
    skip_all_without_dynamic_extension('PerlIO/encoding');
    skip_all('requires Unix pipes on ASCII')
        if $^O eq 'MSWin32' || !$Config::Config{d_pipe} || ord('A') != 65;
}
use v5.40;
use async;
use XPerl::IO;
use Encode ();
use PerlIO::encoding ();
use Errno qw(EAGAIN EWOULDBLOCK EBUSY);
no warnings 'experimental::builtin';
skip_all('requires the native PerlIO adapter') unless XPerl::IO::_perlio_available();
alarm 30;

sub endpoints () {
    pipe(my $reader, my $writer) or die $!;
    return ($reader, $writer);
}

sub fill ($writer) {
    IO::Handle::blocking($writer, 0);
    my $length = 0;
    while (defined(my $count = syswrite($writer, 'p' x 4096))) { $length += $count }
    die $! unless $! == EAGAIN || $! == EWOULDBLOCK;
    return $length;
}

{
    my ($reader, $writer) = endpoints();
    is(run(XPerl::IO->write_all($writer, 'abc')), 3, 'a byte stream accepts output');
    is(run(XPerl::IO->finish($writer)), undef, 'finish drains output without closing');
    is(run(XPerl::IO->finish($writer)), undef, 'finish is idempotent');
    ok(defined fileno($writer), 'a finished descriptor remains open');
    my $ok = eval { run(XPerl::IO->write($writer, 'x')); 1 };
    ok(!$ok && XPerl::IO::_details(${^ERROR_OBJ})->{errno} == EBUSY,
        'finished output rejects new input');
    is(run(XPerl::IO->read($reader, 3, 0)), 'abc', 'finish preserves the accepted bytes');
    is(run(XPerl::IO->close($writer)), 1, 'graceful close completes after finish');
    is(run(XPerl::IO->read($reader, 1, 0)), '', 'graceful close delivers EOF');
    is(run(XPerl::IO->close($reader)), 1, 'a read-only handle needs no output finalization');
}

for my $operation ('finish', 'close') {
    for my $ending ('timeout', 'cancel') {
        my ($reader, $writer) = endpoints();
        my $filled = fill($writer);
        binmode($writer, ':encoding(UTF-8)') or die $!;
        is(run(XPerl::IO->write_all($writer, "\xe2", 0)), 1,
            "$operation/$ending: flush retains an incomplete internal UTF-8 prefix");
        my $oracle = "\xe2";
        Encode::_utf8_on($oracle);
        my $expected;
        {
            local $SIG{__WARN__} = sub { };
            $expected = Encode::find_encoding('UTF-8')->encode($oracle,
                $PerlIO::encoding::fallback & ~Encode::STOP_AT_PARTIAL());
        }
        my $warnings = 0;
        my $root = async sub () {
            my $task = XPerl::IO->$operation($writer, $ending eq 'timeout' ? 0 : 5);
            if ($ending eq 'cancel') {
                await XPerl::Task->delay(0);
                is($task->state, 'waiting', "$operation suspends under output backpressure");
                $task->cancel;
            }
            my $ok = eval { await $task; 1 };
            my $failure = ${^ERROR_OBJ};
            ok(!$ok && $failure->has_diagnostic($ending eq 'timeout'
                ? 'ERROR_ASYNC_IO_TIMEOUT' : 'ERROR_ASYNC_TASK_CANCELLED'),
                "$operation/$ending: the expected failure is delivered");
            ok(defined fileno($writer), "$operation/$ending: the handle remains open");
            is(scalar keys %{$XPerl::Task::SCHEDULER->{io}}, 0,
                "$operation/$ending: readiness registration is released");
            $ok = eval { await XPerl::IO->write($writer, 'x', 0); 1 };
            ok(!$ok && XPerl::IO::_details(${^ERROR_OBJ})->{errno} == EBUSY,
                "$operation/$ending: finalization cannot be undone by another write");
            my $close = XPerl::IO->close($writer, 5);
            await XPerl::Task->delay(0);
            is($close->state, 'waiting', 'a resumed close waits before closing the descriptor');
            $ok = eval { await XPerl::IO->read($writer, 1, 0); 1 };
            ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
                'a pending close owns both directions');
            my $receive = (async sub () {
                my $bytes = '';
                while (length(my $part = await XPerl::IO->read($reader, 4096, 5))) {
                    $bytes .= $part;
                }
                return $bytes;
            })->();
            is(await $close, 1, 'the resumed close completes after output drains');
            return await $receive;
        };
        my $received;
        {
            local $SIG{__WARN__} = sub { ++$warnings };
            $received = run($root->());
        }
        is($received, ('p' x $filled) . $expected,
            "$operation/$ending: the final fallback is transmitted exactly once");
        is($warnings, 1, "$operation/$ending: retries do not repeat finalization warnings");
        XPerl::IO->close_now($reader);
    }
}

{
    my ($reader, $writer) = endpoints();
    local $PerlIO::encoding::fallback = 0;
    binmode($writer, ':encoding(UTF-8)') or die $!;
    is(run(XPerl::IO->write_all($writer, "\xe2")), 1, 'zero fallback captures partial input');
    is(run(XPerl::IO->close($writer)), 1, 'zero CHECK still consumes finalized input');
    is(run(XPerl::IO->read($reader, 16, 0)), "\xef\xbf\xbd",
        'zero fallback emits the replacement character');
    XPerl::IO->close_now($reader);
}

for my $fallback (Encode::FB_CROAK(), Encode::FB_QUIET()) {
    my ($reader, $writer) = endpoints();
    local $PerlIO::encoding::fallback = $fallback;
    binmode($writer, ':encoding(UTF-8)') or die $!;
    run(XPerl::IO->write_all($writer, "\xe2"));
    my $ok = eval { run(XPerl::IO->close($writer)); 1 };
    ok(!$ok, 'a rejecting final-input policy fails graceful close');
    ok(defined fileno($writer), 'a final-input error leaves the descriptor open');
    ok(!XPerl::IO->close_now($writer), 'explicit close abandons the rejected prefix with an error');
    ok(!defined fileno($writer), 'abandoning a rejected prefix still closes the handle');
    XPerl::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    local $PerlIO::encoding::fallback = 0;
    binmode($reader, ':encoding(UTF-8)') or die $!;
    syswrite($writer, "\xe2") == 1 or die $!;
    close($writer);
    is(run(XPerl::IO->read($reader, 16)), "\xef\xbf\xbd",
        'zero CHECK also consumes incomplete input finalized at EOF');
    is(run(XPerl::IO->read($reader, 16)), '', 'EOF follows zero-CHECK input finalization');
    XPerl::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    my $root = async sub () {
        my $read = XPerl::IO->read($reader, 1);
        await XPerl::Task->delay(0);
        my $ok = eval { await XPerl::IO->close($reader, 0); 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
            'graceful close rejects an active reader');
        $read->cancel;
        return await XPerl::IO->close($reader);
    };
    is(run($root->()), 1, 'the reader can be closed after its operation ends');
    XPerl::IO->close_now($writer);
}

{
    my ($reader, $writer) = endpoints();
    binmode($writer, ':encoding(UTF-8)') or die $!;
    run(XPerl::IO->write_all($writer, "\xe2"));
    my $ok;
    {
        local $SIG{__WARN__} = sub { XPerl::IO->close_now($writer) };
        $ok = eval { run(XPerl::IO->finish($writer)); 1 };
    }
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
        'closing inside a finalization warning safely fails the native attempt');
    ok(!defined fileno($writer), 'callback close retains ownership of descriptor cleanup');
    XPerl::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    binmode($writer, ':encoding(UTF-8)') or die $!;
    run(XPerl::IO->write_all($writer, "\xe2"));
    my $reason = bless {}, 'FinishWarningFailure';
    my ($ok, $failure);
    {
        local $SIG{__WARN__} = sub { die $reason };
        $ok = eval { run(XPerl::IO->finish($writer)); 1 };
        $failure = $@;
    }
    ok(!$ok && $failure == $reason, 'finalization preserves a user-thrown reference');
    {
        local $SIG{__WARN__} = sub { };
        is(run(XPerl::IO->finish($writer)), undef,
            'a codec exception releases ownership so finish can resume');
    }
    is(run(XPerl::IO->close($writer)), 1, 'a retried finalization can be closed');
    my $bytes = run(XPerl::IO->read($reader, 64, 0));
    ok(length($bytes) > 0, 'the retried finalization emits its fallback');
    is(run(XPerl::IO->read($reader, 64, 0)), '', 'the fallback is not repeated');
    XPerl::IO->close_now($reader);
}

{
    my ($reader, $writer) = endpoints();
    my $close = XPerl::IO->close($writer, 1);
    ok($close->isa('XPerl::Task'), 'close returns a task');
    ok(defined fileno($writer), 'an unstarted close leaves the handle open');
    is(run($close), 1, 'awaited close returns true');
    ok(!defined fileno($writer), 'awaited close closes the handle');
    run(XPerl::IO->close($reader, 1));
}

alarm 0;
done_testing();
