#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('XPerl/Async/IO/UV');
    skip_all_without_dynamic_extension('XPerl/Async/IO/Worker');
    require XPerl::Async::IO::UV;
    skip_all('native libuv backend unavailable') unless XPerl::Async::IO::UV::_available();
    # Public readiness needs nonblocking descriptors, and most cases here
    # use pipes and fork. Windows anonymous pipes cannot be nonblocking.
    skip_all('requires nonblocking pipes and fork') if $^O eq 'MSWin32';
}
use v5.40;
use async;
use XPerl::Async::IO;
use IO::Handle;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use Errno qw(EAGAIN EWOULDBLOCK EPIPE EMFILE ENFILE ENOMEM);
use POSIX ();

no warnings qw(experimental::builtin redefine);

# libuv retires closed watches over later loop turns, and a loaded machine
# can need many. Wait for the count to drain rather than for a fixed time.
sub drain_closed_watches () {
    my $deadline = time + 20;
    run(XPerl::Task->delay(.01))
        while XPerl::Async::IO::UV::_stats()->[6] && time < $deadline;
    return XPerl::Async::IO::UV::_stats()->[6];
}

alarm 60;

fresh_perl_is(<<'PERL', 'lazy', {}, 'a timer-only run does not load the native backend');
use async;
no warnings 'experimental::builtin';
run(XPerl::Task->delay(0));
print exists $INC{'XPerl/Async/IO/UV.pm'} ? 'loaded' : 'lazy';
PERL

{
    pipe(my $reader, my $writer) or die $!;
    my $root = async sub () {
        my $read = XPerl::Async::IO->read($reader, 3);
        await XPerl::Task->delay(0);
        isa_ok(XPerl::Task::_sched_get_backend($XPerl::Task::SCHEDULER), 'XPerl::Task::Backend::Libuv');
        await XPerl::Async::IO->write_all($writer, 'abc');
        return await $read;
    };
    is(run($root->()), 'abc', 'public I/O selects libuv without a backend override');
    ok(!exists $INC{'IO/Poll.pm'}, 'native public I/O does not load IO::Poll');
}

{
    socketpair(my $socket, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    open my $alias, '+<&', $socket or die $!;
    my $root = async sub () {
        my $one = XPerl::Task::_io_wait($socket, 1, undef, 'closed', undef);
        my $two = XPerl::Task::_io_wait($alias, 1, undef, 'closed', undef);
        my $writable = XPerl::Task::_io_wait($socket, 2, undef, 'closed', undef);
        is(XPerl::Async::IO::UV::_stats()->[6], 1, 'socket aliases share one native watch');
        await $writable;
        ok(!$one->completed && !$two->completed, 'writability does not finish read subscriptions');
        $one->cancel;
        CORE::syswrite($peer, 'x') // die $!;
        await $two;
        CORE::sysread($socket, my $bytes, 1) // die $!;
        return $bytes;
    };
    is(run($root->()), 'x', 'cancelling one alias preserves another subscription');
}

{
    socketpair(my $socket, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    defined $socket->blocking(0) or die $!;
    my @aliases;
    for (1..4) {
        open my $alias, '<&', $socket or die $!;
        push @aliases, $alias;
    }
    my $filled = 0;
    for my $block ('p' x 8192, 'p') {
        while (defined(my $count = CORE::syswrite($socket, $block))) {
            $filled += $count;
        }
        die $! unless $! == EAGAIN || $! == EWOULDBLOCK;
    }
    my $drain = sub () {
        my $remaining = $filled;
        while ($remaining) {
            my $count = CORE::sysread($peer, my $bytes, $remaining);
            die 'short socket prefill' unless $count;
            $remaining -= $count;
        }
    };
    my $root = async sub () {
        my @reads = map { XPerl::Async::IO->read($_, 1) } @aliases;
        my $write = XPerl::Async::IO->write($socket, 'x');
        await XPerl::Task->delay(0);
        is(scalar(grep { $_->state eq 'waiting' } (@reads, $write)), 1 + @aliases,
            'public reads on duplicated handles park alongside the blocked writer');
        is(XPerl::Async::IO::UV::_stats()->[6], 1, 'the public operations share one socket watch');
        $drain->();
        is(await $write, 1, 'draining the peer wakes the public writer');
        is(scalar(grep { $_->state eq 'waiting' } @reads), scalar(@aliases),
            'opposite-direction public reads remain parked');
    };
    run($root->());
    CORE::sysread($peer, my $byte, 1) == 1 or die $!;
    is($byte, 'x', 'the peer received the byte from the public write');
}

{
    pipe(my $reader, my $writer) or die $!;
    my $read;
    my $wait = \&XPerl::Task::Backend::Libuv::wait;
    local *XPerl::Task::Backend::Libuv::wait = sub ($self, $seconds) {
        my $events = $wait->($self, $seconds);
        $read->cancel if $read && $events && @$events;
        return $events;
    };
    my $root = async sub () {
        $read = XPerl::Async::IO->read($reader, 3);
        await XPerl::Task->delay(0);
        CORE::syswrite($writer, 'abc') // die $!;
        eval { await $read };
        CORE::sysread($reader, my $bytes, 3) // die $!;
        return $bytes;
    };
    is(run($root->()), 'abc', 'cancellation after notification leaves bytes for direct sysread');
}

{
    pipe(my $reader, my $writer) or die $!;
    $reader->blocking(0);
    $writer->blocking(0);
    my $block = 'x' x 65536;
    binmode($writer, ':raw:pop') or die $!;
    1 while defined CORE::syswrite($writer, $block);
    die $! unless $! == EAGAIN || $! == EWOULDBLOCK;
    my $root = async sub () {
        my $write = XPerl::Async::IO->write($writer, 'z');
        await XPerl::Task->delay(0);
        $write->cancel;
        return 1;
    };
    run($root->());
    CORE::close($writer) or die $!;
    my $count;
    do { $count = CORE::sysread($reader, my $bytes, 65536) } while defined $count && $count;
    is($count, 0, 'cancelling a watch permits peer EOF without another native pump');
    is(drain_closed_watches(), 0, 'a later run retires closed watch storage');
}

{
    pipe(my $reader, my $writer) or die $!;
    my $reuse = POSIX::dup(fileno($reader));
    die $! if $reuse < 0;
    POSIX::close($reuse);
    my ($next_reader, $next_writer);
    my $root = async sub () {
        my $watch = XPerl::Task::_io_wait($reader, 1, undef, 'closed', undef);
        $watch->cancel;
        pipe($next_reader, $next_writer) or die $!;
        is(fileno($next_reader), $reuse, 'a cancelled watch releases its duplicate immediately');
        XPerl::Async::IO::UV::_pump(0);
        CORE::syswrite($next_writer, 'n') // die $!;
        CORE::sysread($next_reader, my $bytes, 1) // die $!;
        return $bytes;
    };
    is(run($root->()), 'n', 'a late close callback does not close a reused descriptor');
}

{
    pipe(my $reader, my $writer) or die $!;
    my $root = async sub () {
        my $write = XPerl::Async::IO->write_all($writer, 'x' x (4 * 1024 * 1024));
        await XPerl::Task->delay(0);
        CORE::close($reader) or die $!;
        eval { await $write };
        return $@;
    };
    my $failure = run($root->());
    is($failure->contents->[0]->code, 'ERROR_ASYNC_IO_SYSTEM_FAILURE',
        'a poll error lets the public write report its syscall failure');
    is(XPerl::Async::IO::_details($failure)->{errno}, EPIPE, 'a broken pipe retains the actual errno');
    ok(XPerl::Async::IO::_details($failure)->{transferred} > 0,
        'a broken pipe retains progress from before the failure');
    XPerl::Async::IO->close_now($writer);
}

SKIP: {
    my (@readers, @writers, @duplicates);
    my $capacity = 1;
    for (1..160) {
        my ($reader, $writer);
        unless (pipe($reader, $writer)) {
            die $! unless $! == EMFILE || $! == ENFILE;
            $capacity = 0;
            last;
        }
        # Reserve enough descriptors for the native watches as well.
        my $duplicate = POSIX::dup(fileno($reader));
        if (!defined $duplicate || $duplicate < 0) {
            die $! unless $! == EMFILE || $! == ENFILE;
            $capacity = 0;
            last;
        }
        push @duplicates, $duplicate;
        push @readers, $reader;
        push @writers, $writer;
    }
    POSIX::close($_) for @duplicates;
    skip('insufficient file descriptors for a large watch batch', 4) unless $capacity;
    my $root = async sub () {
        my @reads = map { XPerl::Async::IO->read($_, 1) } @readers;
        await XPerl::Task->delay(0);
        is(scalar(grep { $_->failed } @reads), 0, 'public watches are not limited by the stream experiment');
        is(scalar(keys %{XPerl::Task::_sched_get_io($XPerl::Task::SCHEDULER)}), scalar(@reads), 'all public reads retain their watches');
        return 1;
    };
    ok(run($root->()), 'root completion cancels a large batch of public reads');
    is(drain_closed_watches(), 0, 'large watch batches retire completely');
}

fresh_perl_is(<<'PERL', 'child:parent', {}, 'fork between runs leaves the parent native service intact');
use async;
no warnings 'experimental::builtin';
use XPerl::Async::IO;
sub exchange {
    pipe(my $r, my $w) or die $!;
    my $body = async sub () {
        my $read = XPerl::Async::IO->read($r, 1);
        await XPerl::Task->delay(0);
        await XPerl::Async::IO->write($w, 'x');
        return await $read;
    };
    return run($body->());
}
exchange() eq 'x' or die;
my $pid = fork // die $!;
if (!$pid) {
    alarm 5;
    run(XPerl::Task->delay(.001));
    exchange() eq 'x' or die;
    print 'child:';
    exit;
}
waitpid($pid, 0) == $pid && $? == 0 or die 'child failed';
exchange() eq 'x' or die;
print 'parent';
PERL

# A child forked inside a run inherits that run, but not the native service
# behind its pending I/O. Its next use of the backend fails instead of
# touching state the parent still owns, even when the child's task returns
# and the run only has to cancel the read. A new run in the child then works,
# and nothing the child does disturbs the parent's pending read.
fresh_perl_is(<<'PERL', 'child:forked,fresh=c;parent:p', {}, 'fork inside a run fails the inherited run in the child only');
use async;
no warnings 'experimental::builtin';
use XPerl::Async::IO;
use POSIX ();
$| = 1;
pipe(my $r, my $w) or die $!;
pipe(my $child_r, my $child_w) or die $!;
my $pid;
my $root = async sub () {
    my $pending = XPerl::Async::IO->read($r, 1, 5);
    await XPerl::Task->delay(0);
    $pid = fork // die $!;
    return 'child' unless $pid;
    await XPerl::Task->delay(0.05);
    await XPerl::Async::IO->write($w, 'p');
    return await $pending;
};
my $result = eval { run($root->()) };
if (!$pid) {
    alarm 5;
    my $forked = !defined $result
        && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_LIBUV_FORKED');
    my $fresh = run(async sub () {
        await XPerl::Async::IO->write($child_w, 'c');
        return await XPerl::Async::IO->read($child_r, 1, 2);
    }->());
    print 'child:', ($forked ? 'forked' : "unexpected: $@"), ",fresh=$fresh;";
    POSIX::_exit(0);
}
waitpid($pid, 0) == $pid && $? == 0 or die 'child failed';
print "parent:$result";
PERL

fresh_perl_is(<<'PERL', 'signal', {}, 'an idle native wait returns to Perl signal handlers');
use async;
no warnings 'experimental::builtin';
use XPerl::Async::IO;
use Time::HiRes qw(ualarm);
pipe(my $r, my $w) or die $!;
my $read = XPerl::Async::IO->read($r, 1);
my $signalled;
local $SIG{ALRM} = sub { $signalled = 1; $read->cancel };
ualarm(50000);
eval { run($read) };
ualarm(0);
print $signalled && $read->failed ? 'signal' : 'missed';
PERL

fresh_perl_is(<<'PERL', 'signal', {}, 'readiness waits do not consume an application SIGPIPE');
use async;
no warnings 'experimental::builtin';
use XPerl::Async::IO;
use Time::HiRes qw(usleep);
use POSIX ();
pipe(my $r, my $w) or die $!;
my $read = XPerl::Async::IO->read($r, 1);
my $signalled;
local $SIG{PIPE} = sub { $signalled = 1; $read->cancel };
my $parent = $$;
my $pid = fork // die $!;
if (!$pid) {
    usleep(50000);
    kill 'PIPE', $parent;
    POSIX::_exit(0);
}
eval { run($read) };
waitpid($pid, 0);
print $signalled && $read->failed ? 'signal' : 'missed';
PERL

fresh_perl_is(<<'PERL', 'awake', {}, 'a cancellation at native wait entry cannot lose its wakeup');
use async;
no warnings qw(experimental::builtin redefine);
use XPerl::Async::IO;
use XPerl::Task::Backend::Libuv;
use Time::HiRes qw(ualarm);
pipe(my $r, my $w) or die $!;
my ($pending, $read, $injected, $rescued);
my $wait = \&XPerl::Task::Backend::Libuv::_wait_events;
local *XPerl::Task::Backend::Libuv::_wait_events = sub (@arguments) {
    unless ($injected++) { $pending->cancel }
    return $wait->(@arguments);
};
local $SIG{ALRM} = sub { $rescued = 1; $read->cancel };
ualarm(200000);
my $root = async sub () {
    $pending = XPerl::Task::_pending();
    $read = XPerl::Async::IO->read($r, 1);
    await $pending;
};
eval { run($root->()) };
ualarm(0);
print $injected && !$rescued ? 'awake' : 'lost';
PERL

fresh_perl_is(<<'PERL', 'awake', {}, 'root cancellation before poll entry cannot leave the driver asleep');
use async;
no warnings qw(experimental::builtin redefine);
use XPerl::Async::IO;
use Time::HiRes qw(ualarm);
pipe(my $r, my $w) or die $!;
my ($root, $read, $injected, $rescued);
my $poll = \&XPerl::Task::_poll_io;
local *XPerl::Task::_poll_io = sub ($timeout, @rest) {
    if (!defined $timeout && !$injected++) { $root->cancel }
    return $poll->($timeout, @rest);
};
local $SIG{ALRM} = sub { $rescued = 1; $read->cancel };
ualarm(200000);
$root = (async sub () {
    my $pending = XPerl::Task::_pending();
    $read = XPerl::Async::IO->read($r, 1);
    await $pending;
})->();
eval { run($root) };
ualarm(0);
print $injected && !$rescued ? 'awake' : 'lost';
PERL

fresh_perl_is(<<'PERL', 'expired', {}, 'native setup cannot extend an already expired wait budget');
use async;
no warnings 'experimental::builtin';
use XPerl::Async::IO;
use XPerl::Task::Backend::Libuv;
use Time::HiRes qw(ualarm);
pipe(my $r, my $w) or die $!;
my $rescued;
local $SIG{ALRM} = sub { $rescued = 1 };
my $root = async sub () {
    XPerl::Task::_io_wait($r, 1, undef, 'closed', undef);
    XPerl::Async::IO::UV::_pump(0);
    ualarm(100000);
    XPerl::Async::IO::UV::_wait_events(5, XPerl::Task::_sched_get_epoch($XPerl::Task::SCHEDULER), XPerl::Task::_now() - 1);
    ualarm(0);
    return !$rescued;
};
print run($root->()) ? 'expired' : 'late';
PERL

{
    local $ENV{PERL_SIGNALS} = 'unsafe';
    fresh_perl_is(<<'PERL', 'fallback', {}, 'unsafe signal mode uses the fallback backend');
use async;
no warnings 'experimental::builtin';
use XPerl::Async::IO;
pipe(my $r, my $w) or die $!;
my $root = async sub () {
    my $read = XPerl::Async::IO->read($r, 1);
    await XPerl::Task->delay(0);
    my $fallback = XPerl::Task::_sched_get_backend($XPerl::Task::SCHEDULER)->isa('XPerl::Task::Backend::Poll');
    $read->cancel;
    return $fallback;
};
print run($root->()) ? 'fallback' : 'wrong';
PERL
}

# A run can retire earlier native work before installing its new watch.
# Do not publish the injected error until registration supplies its id.
for my $operation (qw(read readable)) {
    pipe(my $reader, my $writer) or die $!;
    my ($id, $registrations);
    my $watch = \&XPerl::Task::Backend::Libuv::_watch;
    local *XPerl::Task::Backend::Libuv::_watch = sub (@arguments) {
        $id = $arguments[0];
        ++$registrations;
        $watch->(@arguments);
    };
    local *XPerl::Task::Backend::Libuv::_ready = sub { defined $id };
    local *XPerl::Task::Backend::Libuv::_events = sub {
        return defined $id ? [[$id, -ENOMEM, undef, 'watch_error']] : [];
    };
    my $task = $operation eq 'read' ? XPerl::Async::IO->read($reader, 1)
                                  : XPerl::Async::IO->_readable($reader);
    my $ok = eval { run($task); 1 };
    my $error = $@;
    ok(!$ok && $task->failed, "$operation does not treat registration failure as readiness");
    my $diagnostic = XPerl::Async::IO::_diagnostic($error);
    ok($diagnostic && $diagnostic->isa('XPerl::Diagnostic::Error::IO::Async::SystemFailure'),
        "$operation reports a structured registration error");
    is($diagnostic ? $diagnostic->errno : undef, ENOMEM,
        "$operation retains the registration errno");
    is(XPerl::Async::IO::_details($error)->{operation}, $operation,
        "$operation identifies the public operation in its error context");
    is($registrations, 1, "$operation does not retry a failed registration indefinitely");
}

{
    pipe(my $reader, my $writer) or die $!;
    my $id;
    binmode($writer, ':raw:pop') or die $!;
    my $watch = \&XPerl::Task::Backend::Libuv::_watch;
    local *XPerl::Task::Backend::Libuv::_watch = sub (@arguments) {
        $id = $arguments[0];
        $watch->(@arguments);
    };
    local *XPerl::Task::Backend::Libuv::_ready = sub { defined $id };
    local *XPerl::Task::Backend::Libuv::_events = sub {
        return defined $id ? [[$id, -ENOMEM, undef, 'watch_error']] : [];
    };
    my $payload = 'x' x (1024 * 1024);
    eval { run(XPerl::Async::IO->write_all($writer, $payload)) };
    my $error = $@;
    CORE::close($writer) or die $!;
    my $received = '';
    while (1) {
        my $count = CORE::sysread($reader, my $bytes, 65536);
        die $! unless defined $count;
        last unless $count;
        $received .= $bytes;
    }
    ok(length($received) > 0, 'the write made real progress before registration failed');
    my $details = XPerl::Async::IO::_details($error);
    is($details->{operation}, 'write', 'registration failure retains the public operation');
    is($details->{errno}, ENOMEM, 'partial write retains the registration errno');
    is($details->{transferred}, length($received), 'reported progress matches bytes read through peer EOF');
    is($received, substr($payload, 0, $details->{transferred}), 'the peer received exactly the reported prefix');
}

done_testing();
