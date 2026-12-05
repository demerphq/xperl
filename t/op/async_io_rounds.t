#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('XPerl/Async/IO/UV');
    skip_all_without_dynamic_extension('XPerl/Async/IO/Worker');
}
use v5.40;
use async;
use XPerl::Async::IO;
use POSIX ();
no warnings qw(experimental::builtin redefine);

skip_all('native readiness backend unavailable') unless XPerl::Task::_native_backend();
# Every case parks public readiness on a pipe, and Windows anonymous pipes
# cannot be nonblocking.
skip_all('requires nonblocking pipes') if $^O eq 'MSWin32';
plan(tests => 43);
alarm 60;

for my $timeout (undef, 1) {
    pipe(my $reader, my $writer) or die $!;
    my $built = 0;
    my $make_timeout = \&XPerl::Async::IO::_timeout_error;
    local *XPerl::Async::IO::_timeout_error = sub (@args) {
        ++$built;
        return $make_timeout->(@args);
    };
    my $root = async sub () {
        my $read = XPerl::Async::IO->read($reader, 1, $timeout);
        await XPerl::Task->delay(0);
        CORE::syswrite($writer, 'x') == 1 or die $!;
        return await $read;
    };
    is(run($root->()), 'x', 'a parked read completes with or without a deadline');
    is($built, defined $timeout ? 1 : 0,
        'only a timed wait prepares a timeout diagnostic');
}

{
    pipe(my $reader, my $writer) or die $!;
    my @aliases;
    for (1..8) {
        open my $alias, '<&', $reader or die $!;
        push @aliases, $alias;
    }
    my $checks = 0;
    my %checked;
    # Native admission and _io_valid both check identity through the
    # extension, so count the checks there.
    my $validate = \&XPerl::Async::IO::UV::_handle_valid;
    local *XPerl::Async::IO::UV::_handle_valid = sub ($io) {
        ++$checks;
        ++$checked{$io->{fd}};
        return $validate->($io);
    };
    my $root = async sub () {
        my @reads = map { XPerl::Async::IO->read($_, 1) } @aliases;
        await XPerl::Task->delay(0);
        is(scalar(grep { $_->state eq 'waiting' } @reads), scalar(@reads),
            'each public read has registered its own wait');
        is(scalar(keys %checked), scalar(@reads), 'each admitted handle was checked');
        cmp_ok($checks, '<', 4 * @reads,
            'admitting a ready queue of reads avoids rescanning all earlier watches on every turn');
    };
    run($root->());
}

{
    my (@readers, @writers);
    for (1..8) {
        pipe(my $reader, my $writer) or die $!;
        push @readers, $reader;
        push @writers, $writer;
    }
    my ($active, $checks, $pumps) = (0, 0, 0);
    my $validate = \&XPerl::Task::_io_valid;
    local *XPerl::Task::_io_valid = sub ($io) {
        ++$checks if $active;
        return $validate->($io);
    };
    # Count native pumps. A turn with nothing ready pumps without the facade.
    my $pump = \&XPerl::Task::Backend::Libuv::_pump_unless_writing;
    local *XPerl::Task::Backend::Libuv::_pump_unless_writing = sub () {
        ++$pumps if $active;
        return $pump->();
    };
    my $root = async sub () {
        my @reads = map { XPerl::Async::IO->read($_, 1) } @readers;
        await XPerl::Task->delay(0);
        is(scalar(grep { $_->state eq 'waiting' } @reads), scalar(@reads),
            'quiet reads are parked before the sole runnable task yields');
        $active = 1;
        for (1..256) { await XPerl::Task->delay(0) }
        $active = 0;
        cmp_ok($checks, '<', 16 * @reads,
            'a short ready queue amortizes idle handle validation');
        cmp_ok($pumps, '>=', 256, 'the sole yielding task continues polling events every turn');
    };
    run($root->());
}

# The core counts descriptor closes and replacements, so the driver can skip
# its sweep of idle handles while nothing has changed.
SKIP: {
    my $start = XPerl::Task::_fd_generation();
    skip('the core does not count descriptor changes here', 8) unless defined $start;
    my $moved = sub ($label, $code) {
        my $before = XPerl::Task::_fd_generation();
        $code->();
        isnt(XPerl::Task::_fd_generation(), $before, "$label changes the descriptor count");
    };
    pipe(my $a, my $b) or die $!;
    $moved->('CORE::close', sub { close $a or die $! });
    pipe(my $c, my $d) or die $!;
    $moved->('POSIX::close', sub { POSIX::close(fileno($c)) // die $! });
    $moved->('POSIX::dup2', sub { POSIX::dup2(fileno($d), fileno($b)) // die $! });
    open my $saved, '>&', \*STDERR or die $!;
    $moved->('reopening a standard handle',
        sub { open STDERR, '>&', $b or die $!; open STDERR, '>&', $saved or die $! });

    my (@readers, @writers);
    for (1..8) {
        pipe(my $reader, my $writer) or die $!;
        push @readers, $reader;
        push @writers, $writer;
    }
    my ($active, $checks) = (0, 0);
    my $validate = \&XPerl::Task::_io_valid;
    local *XPerl::Task::_io_valid = sub ($io) {
        ++$checks if $active;
        return $validate->($io);
    };
    # Freeze the clock so the once-a-second fallback sweep cannot run.
    my $now = XPerl::Task::_now();
    local *XPerl::Task::_now = sub () { $now };
    my $root = async sub () {
        my @reads = map { XPerl::Async::IO->read($_, 1) } @readers;
        await XPerl::Task->delay(0);
        $active = 1;
        for (1..256) { await XPerl::Task->delay(0) }
        is($checks, 0, 'idle handles are not rechecked while no descriptor changes');
        pipe(my $other, my $other_writer) or die $!;
        close $other or die $!;
        for (1..65) { await XPerl::Task->delay(0) }
        $active = 0;
        cmp_ok($checks, '>=', scalar(@reads),
            'closing any descriptor brings the next sweep within the dispatch bound');
        CORE::syswrite($_, 'x') for @writers;
        return join '', map { await $_ } @reads;
    };
    is(run($root->()), 'x' x 8, 'the parked reads still complete');
    cmp_ok(XPerl::Task::_fd_generation(), '!=', $start, 'the count moved during the test');
}

{
    pipe(my $reader, my $writer) or die $!;
    pipe(my $replacement, my $replacement_writer) or die $!;
    CORE::syswrite($replacement_writer, 'n') == 1 or die $!;
    my $root = async sub () {
        my $read = XPerl::Async::IO->read($reader, 1, 2);
        await XPerl::Task->delay(0);
        is($read->state, 'waiting', 'the sole-yielder read is parked before dup2');
        my $watch = XPerl::Task::_get_dependency($read) // $read;
        defined(POSIX::dup2(fileno($replacement), fileno($reader))) or die $!;
        my $observed;
        for my $turn (1..65) {
            await XPerl::Task->delay(0);
            if ($watch->failed) { $observed = $turn; last }
        }
        cmp_ok($observed // 66, '<=', 64,
            'quiet descriptor replacement is detected within the dispatch bound');
        eval { await $read };
        return $@;
    };
    my $diagnostic = XPerl::Async::IO::_diagnostic(run($root->()));
    is($diagnostic && $diagnostic->code, 'ERROR_ASYNC_IO_FAILURE',
        'the sole-yielder read reports the replaced handle');
    CORE::sysread($reader, my $byte, 1) // die $!;
    is($byte, 'n', 'the sole-yielder read leaves replacement input untouched');
}

for my $expected ('x', 'ab') {
    my (@readers, @writers);
    for (1..length $expected) {
        pipe(my $reader, my $writer) or die $!;
        push @readers, $reader;
        push @writers, $writer;
    }
    my $now = 100;
    local *XPerl::Task::_now = sub () { $now };
    my $root = async sub () {
        my @reads = map { XPerl::Async::IO->read($_, 1, 1) } @readers;
        await XPerl::Task->delay(0);
        is(scalar(grep { $_->state eq 'waiting' } @reads), scalar(@reads),
            "all reads for '$expected' are parked before the writer runs");
        (async sub () {
            for my $i (0..$#writers) {
                CORE::syswrite($writers[$i], substr($expected, $i, 1)) == 1 or die $!;
            }
        })->();
        (async sub () { $now = 102 })->();
        my @results;
        for my $read (@reads) {
            my $byte = eval { await $read };
            push @results, defined $byte ? $byte : $@->contents->[0]->code;
        }
        return join '', @results;
    };
    is(run($root->()), $expected, length($expected) == 1
        ? 'readiness is observed before the next runnable task advances the clock'
        : 'reads in one delivery slice beat the next task clock change');
}

for my $case ('old endpoint ready', 'old endpoint silent', 'idle driver') {
    pipe(my $reader, my $writer) or die $!;
    pipe(my $replacement, my $replacement_writer) or die $!;
    CORE::syswrite($replacement_writer, 'n') // die $!;
    close $replacement_writer or die $!;
    open my $original, '<&', $reader or die $!;
    my $replace = sub () {
        my $fd = fileno($reader);
        defined(POSIX::dup2(fileno($replacement), $fd)) or die $!;
        if ($case eq 'old endpoint ready') {
            CORE::syswrite($writer, 'o') // die $!;
        }
    };

    my $root = async sub () {
        my $read = XPerl::Async::IO->read($reader, 1, 2);
        await XPerl::Task->delay(0);
        is($read->state, 'waiting', "$case: the public read is parked before dup2");
        if ($case eq 'idle driver') {
            $replace->();
        }
        else {
            # The readiness task can settle while its public reader is
            # queued behind our observers. Inspect the watch at that point.
            my $watch = XPerl::Task::_get_dependency($read) // $read;
            (async sub () { $replace->() })->();
            my $turn = async sub () { return };
            if ($case eq 'old endpoint silent') {
                $turn->() for 1..63;
            }
            (async sub () {
                ok(defined $watch && $watch->failed,
                    "$case: the driver rejects the watch while the FIFO is busy");
            })->();
            $turn->() for 1..10;
        }
        eval { await $read };
        return $@;
    };

    my $error = run($root->());
    my $diagnostic = XPerl::Async::IO::_diagnostic($error);
    is($diagnostic && $diagnostic->code, 'ERROR_ASYNC_IO_FAILURE',
        "$case: the public read reports the replaced handle");
    CORE::sysread($reader, my $new_byte, 1) // die $!;
    is($new_byte, 'n', "$case: the read leaves the replacement byte untouched");
    if ($case eq 'old endpoint ready') {
        close $writer or die $!;
        CORE::sysread($original, my $old_byte, 1) // die $!;
        is($old_byte, 'o', 'the obsolete readiness event leaves the original byte untouched');
    }
}

# A handle checked by an earlier operation is reused without a new check
# while no descriptor changes. Its mode and layers are still checked on each
# operation, and a replaced descriptor is checked again.
{
    pipe(my $reader, my $writer) or die $!;
    pipe(my $replacement, my $replacement_writer) or die $!;
    CORE::syswrite($replacement_writer, "z") == 1 or die $!;
    my $checks = 0;
    my $check = \&XPerl::Async::IO::_state;
    local *XPerl::Async::IO::_state = sub (@args) {
        ++$checks;
        return $check->(@args);
    };
    # The driver keeps a finished task until its next turn. Take a turn so
    # the next read finds no live state and uses the recorded check.
    my $turn = async sub () { await XPerl::Task->delay(0) };
    my $root = async sub () {
        CORE::syswrite($writer, "abc") == 3 or die $!;
        my @got = await XPerl::Async::IO->read($reader, 1);
        await $turn->();
        push @got, await XPerl::Async::IO->read($reader, 1);
        is($checks, 1, "a second read of an unchanged handle reuses its check");

        await $turn->();
        $reader->blocking(1);
        push @got, await XPerl::Async::IO->read($reader, 1);
        ok(!$reader->blocking, "a reused check makes the descriptor nonblocking again");

        await $turn->();
        defined(POSIX::dup2(fileno($replacement), fileno($reader))) or die $!;
        push @got, await XPerl::Async::IO->read($reader, 1);
        is($checks, 2, "a replaced descriptor is checked again");

        binmode($reader, ":utf8") or die $!;
        my $rejected = !eval { await XPerl::Async::IO->read($reader, 1); 1 };
        ok($rejected, "a layer change after a reused check is still rejected");
        return join "", @got;
    };
    is(run($root->()), "abcz", "reads through the reused check deliver their bytes in order");
}

alarm 0;
