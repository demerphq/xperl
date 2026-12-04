#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('B');
    skip_all('requires POSIX pipes') if $^O eq 'MSWin32' || !$Config::Config{d_pipe};
}
use strict;
use warnings;
use async;
use XPerl::Async::IO;
use IO::Socket::INET;
use Socket qw(AF_INET SOCK_STREAM sockaddr_in inet_aton);
no warnings 'experimental::builtin';
$SIG{ALRM} = sub { die "async I/O test timed out\n" };
alarm 60;

sub pipe_pair () {
    pipe(my $reader, my $writer) or die $!;
    return ($reader, $writer);
}
sub task_error ($task) {
    my $ok = eval { run($task); 1 };
    die 'expected failure' if $ok;
    return $@;
}

{
    my ($r, $w) = pipe_pair();
    my @events;
    my $root = async sub () {
        my $reader = XPerl::Async::IO->read($r, 16);
        await XPerl::Task->delay(0.002);
        push @events, 'timer';
        is($reader->state, 'waiting', 'the reader suspended instead of blocking the timer');
        is(await XPerl::Async::IO->write_all($w, 'hello'), 5, 'write_all returns the byte count');
        push @events, await $reader;
        return 1;
    };
    ok(run($root->()), 'pipe I/O completes');
    is("@events", 'timer hello', 'I/O and timers cooperate');
    is(run(XPerl::Async::IO->read($r, 0)), '', 'a zero-length read is immediate');
    is(run(XPerl::Async::IO->write($w, '')), 0, 'an empty write is immediate');
    XPerl::Async::IO->close_now($w);
    is(run(XPerl::Async::IO->read($r, 16)), '', 'EOF returns an empty byte string');
}

{
    my ($r, $w) = pipe_pair();
    syswrite($w, 'tail');
    close $w;
    is(run(XPerl::Async::IO->read($r, 16)), 'tail', 'hangup preserves unread data');
    is(run(XPerl::Async::IO->read($r, 16)), '', 'EOF follows the final bytes');
}

{
    my ($r, $w) = pipe_pair();
    my $error = task_error(XPerl::Async::IO->read($r, 1, 0.002));
    isa_ok($error, 'XPerl::Exception');
    like("$error", qr/timed out/, 'a read deadline fails the operation');
    is(XPerl::Async::IO::_details($error)->{transferred}, 0, 'read timeout reports no transferred bytes');
    my $root = async sub () {
        my $reader = XPerl::Async::IO->read($r, 1);
        await XPerl::Async::IO->write($w, 'x');
        return await $reader;
    };
    is(run($root->()), 'x', 'timeout releases the reader claim');
}

{
    my ($r, $w) = pipe_pair();
    my $root = async sub () {
        my $reader = XPerl::Async::IO->read($r, 1);
        await XPerl::Task->delay(0);
        $reader->cancel;
        is(scalar keys %{XPerl::Task::_sched_get_io($XPerl::Task::SCHEDULER)}, 0, 'cancelling a read removes its private readiness wait');
        my $again = XPerl::Async::IO->read($r, 1);
        await XPerl::Async::IO->write($w, 'y');
        return await $again;
    };
    is(run($root->()), 'y', 'cancellation releases the reader claim');
}

{
    my ($r, $w) = pipe_pair();
    my $root = async sub () {
        my $a = XPerl::Async::IO->_readable($r);
        my $b = XPerl::Async::IO->_readable($r);
        await XPerl::Task->delay(0);
        $a->cancel;
        is(scalar keys %{XPerl::Task::_sched_get_io($XPerl::Task::SCHEDULER)}, 1, 'cancelling one watch preserves the other');
        await XPerl::Async::IO->write($w, 'z');
        await $b;
        return await XPerl::Async::IO->read($r, 1);
    };
    is(run($root->()), 'z', 'readiness does not consume input');
}

{
    my ($r, $w) = pipe_pair();
    my $root = async sub () {
        my $reader = XPerl::Async::IO->read($r, 1);
        await XPerl::Task->delay(0);
        my $ok = eval { await XPerl::Async::IO->read($r, 1); 1 };
        ok(!$ok, 'concurrent readers are rejected');
        like("$@", qr/Another reader/, 'the conflict identifies the active direction');
        $reader->cancel;
        return 1;
    };
    ok(run($root->()), 'reader conflict can be caught');
}

{
    my ($r, $w) = pipe_pair();
    my $root = async sub () {
        my $reader = XPerl::Async::IO->read($r, 1);
        await XPerl::Task->delay(0);
        XPerl::Async::IO->close_now($r);
        my $ok = eval { await $reader; 1 };
        ok(!$ok, 'closing a watched handle fails the pending read');
        like("$@", qr/closed/, 'close reaches the waiter as an exception');
        return scalar keys %{XPerl::Task::_sched_get_io($XPerl::Task::SCHEDULER)};
    };
    is(run($root->()), 0, 'close removes readiness registrations');
}

{
    my ($r, $w) = pipe_pair();
    my ($replacement, $replacement_writer) = pipe_pair();
    my $root = async sub () {
        my $reader = XPerl::Async::IO->read($r, 1);
        await XPerl::Task->delay(0);
        syswrite($w, 'old');
        # The zero-delay task lets readiness wake the reader, but is already
        # ahead of that reader in the ready queue when it closes the handle.
        await XPerl::Task->delay(0);
        close $r;
        open($r, '<&', $replacement) or die $!;
        syswrite($replacement_writer, 'new');
        my $ok = eval { await $reader; 1 };
        ok(!$ok, 'a ready reader rejects a replaced handle before its syscall');
        sysread($r, my $bytes, 3);
        return $bytes;
    };
    is(run($root->()), 'new', 'the old operation cannot steal replacement input');
}

{
    my ($r, $w) = pipe_pair();
    my ($other_r, $other_w) = pipe_pair();
    my $read = XPerl::Async::IO->read($r, 3);
    $r = $other_r;
    syswrite($w, 'old');
    syswrite($other_w, 'new');
    is(run($read), 'old', 'an unstarted read captures the original handle');
    my $payload = 'snapshot';
    my $write = XPerl::Async::IO->write_all($other_w, $payload);
    $payload = 'changed';
    is(run($write), 8, 'an unstarted write captures its bytes');
    sysread($other_r, my $bytes, 11);
    is($bytes, 'newsnapshot', 'later argument assignment leaves captured write bytes intact');
}

{
    my ($r, $w) = pipe_pair();
    my $payload = 'a' x (1024 * 1024);
    my $root = async sub () {
        my $writer = XPerl::Async::IO->write_all($w, $payload);
        my $bytes = '';
        while (length($bytes) < length($payload)) {
            $bytes .= await XPerl::Async::IO->read($r, 8192);
        }
        is(await $writer, length($payload), 'write_all survives partial nonblocking writes');
        return $bytes;
    };
    is(run($root->()), $payload, 'backpressure preserves all bytes in order');
}

{
    my ($r, $w) = pipe_pair();
    my $error = task_error(XPerl::Async::IO->write_all($w, 'b' x (1024 * 1024), 0.002));
    like("$error", qr/timed out/, 'a blocked write times out');
    ok(XPerl::Async::IO::_details($error)->{transferred} > 0 && XPerl::Async::IO::_details($error)->{transferred} < 1024 * 1024, 'timeout retains partial-write progress');
    XPerl::Async::IO->close_now($w);
}

{
    my ($r, $w) = pipe_pair();
    close $r;
    my $error = task_error(XPerl::Async::IO->write($w, 'broken'));
    isa_ok($error, 'XPerl::Exception');
    ok(XPerl::Async::IO::_details($error)->{errno}, 'a broken pipe fails the task without killing the process');
    XPerl::Async::IO->close_now($w);
}

{
    my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 4)
        or die "listen: $!";
    socket(my $client, AF_INET, SOCK_STREAM, 0) or die $!;
    my $address = sockaddr_in($listener->sockport, inet_aton('127.0.0.1'));
    my $root = async sub () {
        my $accept = XPerl::Async::IO->accept($listener, 1);
        ok(await XPerl::Async::IO->connect($client, $address, 1), 'connect completes after checking SO_ERROR');
        my $server = await $accept;
        ok(defined fileno($server), 'accept returns an open socket');
        my $read = XPerl::Async::IO->read($server, 4, 1);
        await XPerl::Async::IO->write_all($client, 'ping', 1);
        is(await $read, 'ping', 'accepted socket participates in asynchronous I/O');
        XPerl::Async::IO->close_now($server);
        XPerl::Async::IO->close_now($client);
        return 1;
    };
    ok(run($root->()), 'socket exchange completes');
    XPerl::Async::IO->close_now($listener);
}

{
    my ($r, $w) = pipe_pair();
    my $wait = XPerl::Async::IO->_readable($r, 60);
    my $root = async sub () {
        await XPerl::Task->delay(0);
        return 'finished';
    };
    # An outside task is not adopted unless awaited or explicitly driven.
    is(run($root->()), 'finished', 'an unrelated outside I/O task stays unstarted');
    is($wait->state, 'pending', 'outside readiness task remains pending');
    $wait->cancel;
}

{
    my ($r, $w) = pipe_pair();
    my $root = async sub () {
        my $reader = XPerl::Async::IO->read($r, 1, 30);
        await XPerl::Task->delay(0);
        $reader->cancel;
        is(scalar keys %{XPerl::Task::_sched_get_timers($XPerl::Task::SCHEDULER)}, 0, 'cancellation removes the I/O deadline too');
        my $writer = XPerl::Async::IO->write_all($w, 'c' x (1024 * 1024));
        await XPerl::Task->delay(0);
        $writer->cancel;
        is(scalar keys %{XPerl::Task::_sched_get_io($XPerl::Task::SCHEDULER)}, 0, 'cancelling a blocked writer removes its watch');
        my $prefix = await XPerl::Async::IO->read($r, 1024 * 1024);
        ok(length($prefix) > 0, 'cancellation does not undo a written prefix');
        my $drain = (async sub () {
            my $suffix = '';
            while (length(my $part = await XPerl::Async::IO->read($r, 65536))) {
                $suffix .= $part;
            }
            return $suffix;
        })->();
        is(await XPerl::Async::IO->write($w, 'next'), 4, 'cancelled writer releases its direction');
        XPerl::Async::IO->close_now($w);
        like(await $drain, qr/next\z/, 'retained buffered output precedes the next write');
        return 1;
    };
    ok(run($root->()), 'write cancellation completes cleanly');
}

{
    my ($r, $w) = pipe_pair();
    my $reader;
    my $root = async sub () {
        $reader = XPerl::Async::IO->read($r, 1, 30);
        await XPerl::Task->delay(0);
        return 'done';
    };
    is(run($root->()), 'done', 'a root can return while I/O remains pending');
    ok($reader->failed, 'root completion cancels its unfinished I/O');
    ok(defined fileno($r), 'root cleanup leaves the caller handle open');
    syswrite($w, 'a');
    is(run(XPerl::Async::IO->read($r, 1)), 'a', 'another run can reuse the abandoned reader handle');
}

{
    my @pairs = map { [pipe_pair()] } 1..12;
    my $root = async sub () {
        my @readers = map { XPerl::Async::IO->read($_->[0], 2) } @pairs;
        await XPerl::Task->delay(0);
        for my $index (reverse 0..$#pairs) {
            await XPerl::Async::IO->write_all($pairs[$index][1], sprintf '%02d', $index);
        }
        my @values;
        for my $reader (@readers) { push @values, await $reader }
        return join ',', @values;
    };
    is(run($root->()), join(',', map { sprintf '%02d', $_ } 0..$#pairs), 'many descriptors wake their own readers');
}

{
    my ($r, $w) = pipe_pair();
    my $root = async sub () {
        my $reader = XPerl::Async::IO->read($r, 1);
        await XPerl::Task->delay(0);
        syswrite($w, 'f');
        my $turns = 0;
        while (!$reader->completed && ++$turns < 100) {
            await XPerl::Task->delay(0);
        }
        ok($reader->completed, 'runnable timer tasks do not starve I/O polling');
        return await $reader;
    };
    is(run($root->()), 'f', 'fair polling delivers the pending byte');
}

{
    my ($r, $w) = pipe_pair();
    my $error = task_error(XPerl::Async::IO->read($r, 1, 1e-6));
    like("$error", qr/timed out/, 'a sub-millisecond deadline accepts scientific notation');
    for my $timeout (-1, 'NaN', 'Inf', 'bad') {
        my $ok = eval { XPerl::Async::IO->read($r, 1, $timeout); 1 };
        ok(!$ok, "invalid timeout $timeout is rejected");
    }
    my $ok = eval { XPerl::Async::IO->write($w, "\x{100}"); 1 };
    ok(!$ok, 'wide-character output requires explicit encoding');
    binmode($r, ':utf8');
    $ok = eval { XPerl::Async::IO->read($r, 1); 1 };
    ok(!$ok, 'character decoding layers are rejected');
}

{
    my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 4)
        or die $!;
    my $address = sockaddr_in($listener->sockport, inet_aton('127.0.0.1'));
    close $listener;
    socket(my $client, AF_INET, SOCK_STREAM, 0) or die $!;
    my $error = task_error(XPerl::Async::IO->connect($client, $address, 1));
    isa_ok($error->contents->[0], 'XPerl::Diagnostic::Error::IO::Async::SystemFailure');
    is(XPerl::Async::IO::_details($error)->{operation}, 'connect', 'refused connection belongs to the connect task');
    ok(XPerl::Async::IO::_details($error)->{errno}, 'write readiness alone is not reported as connection success');
}

{
    my ($r, $w) = pipe_pair();
    syswrite($w, 'q');
    is(run(XPerl::Async::IO->_readable($r, 0)), undef, 'zero-time readable probes existing input');
    is(run(XPerl::Async::IO->_writable($w, 0)), undef, 'zero-time writable probes available space');
    my $root = async sub () {
        await XPerl::Async::IO->read($r, 1);
        my $reader = XPerl::Async::IO->read($r, 1);
        await XPerl::Task->delay(0);
        my $io = *{$r}{IO};
        my $ok = eval { await XPerl::Async::IO->read($io, 1, 0.002); 1 };
        ok(!$ok, 'an IO-slot alias shares the reader claim');
        like("$@", qr/Another reader/, 'the alias fails for a conflict, rather than timing out');
        XPerl::Async::IO->close_now($io);
        $ok = eval { await $reader; 1 };
        ok(!$ok, 'close through the IO slot wakes a watcher registered through the glob');
        return 1;
    };
    ok(run($root->()), 'glob and IO references share ownership');
}

fresh_perl_is(<<'CHILD', 'failed:absent', {}, 'a deleted SIGPIPE key does not restore process termination');
use async;
use XPerl::Async::IO;
no warnings 'experimental::builtin';
pipe(my $r, my $w) or die $!;
close $r;
delete $SIG{PIPE};
my $ok = eval { run(XPerl::Async::IO->write($w, 'x')); 1 };
print !$ok && ref($@) && XPerl::Async::IO::_details($@)->{errno} ? 'failed:' : 'wrong:',
    exists $SIG{PIPE} ? 'present' : 'absent';
XPerl::Async::IO->close_now($w);
CHILD

{
    my $a = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 4) or die $!;
    my $b = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 4) or die $!;
    socket(my $client, AF_INET, SOCK_STREAM, 0) or die $!;
    my $address_a = sockaddr_in($a->sockport, inet_aton('127.0.0.1'));
    my $address_b = sockaddr_in($b->sockport, inet_aton('127.0.0.1'));
    ok(run(XPerl::Async::IO->connect($client, $address_a, 1)), 'first connection succeeds');
    my $error = task_error(XPerl::Async::IO->connect($client, $address_b, 1));
    ok(XPerl::Async::IO::_details($error)->{errno}, 'an existing connection is not reported as a new connection to another peer');
}

{
    socket(my $datagram, AF_INET, Socket::SOCK_DGRAM(), 0) or die $!;
    my $ok = eval { XPerl::Async::IO->read($datagram, 1); 1 };
    ok(!$ok, 'datagram sockets are outside the stream API');
    open my $file, '<', 'op/async_io.t' or die $!;
    $ok = eval { XPerl::Async::IO->close_now($file); 1 };
    ok(!$ok && defined fileno($file), 'close validates the same handle contract as other operations');
}

{
    my ($r, $w) = pipe_pair();
    my $old = XPerl::Async::IO->read($r, 1);
    XPerl::Async::IO->close_now($r);
    my ($new_r, $new_w) = pipe_pair();
    open($r, '<&', $new_r) or die $!;
    syswrite($new_w, 'n');
    is(run(XPerl::Async::IO->read($r, 1)), 'n', 'explicit close releases the cache entry for a new handle generation');
    like('' . task_error($old), qr/closed/, 'an old unstarted operation keeps its closed state');
}

SKIP: {
    skip 'requires ithreads', 1 unless $Config::Config{useithreads};
    skip 'requires SIGPIPE', 1 unless $Config::Config{sig_name} =~ /(?:\A| )PIPE(?: |\z)/;
    skip 'requires threads extension', 1 unless eval { require threads; 1 };
    fresh_perl_is(<<'CHILD', 'rejected', {}, 'worker pipe writes are rejected when the native guard is unavailable');
use async;
use XPerl::Async::IO;
use threads;
no warnings 'experimental::builtin';
no warnings 'redefine';
*XPerl::Async::IO::_signal_guard_available = sub { 0 };
print threads->create(sub {
    pipe(my $r, my $w) or die $!;
    close $r;
    my $ok = eval { run(XPerl::Async::IO->write($w, 'x')); 1 };
    return !$ok && XPerl::Async::IO::_diagnostic($@) && !XPerl::Async::IO::_details($@)->{errno} ? 'rejected' : 'wrong';
})->join;
CHILD
}

SKIP: {
    skip 'requires native SIGPIPE protection', 3 unless eval {
        require XPerl::Async::IO::Worker;
        XPerl::Async::IO::Worker::_sigpipe_available();
    };
    fresh_perl_is(<<'CHILD', 'failed:pending:blocked', {}, 'a pipe write preserves an already pending SIGPIPE');
use async;
use XPerl::Async::IO;
use POSIX qw(SIGPIPE SIG_BLOCK SIG_UNBLOCK);
no warnings 'experimental::builtin';
$SIG{PIPE} = 'DEFAULT';
my $set = POSIX::SigSet->new(SIGPIPE);
POSIX::sigprocmask(SIG_BLOCK, $set);
kill SIGPIPE, $$;
pipe(my $r, my $w) or die $!;
close $r;
my $ok = eval { run(XPerl::Async::IO->write($w, 'x')); 1 };
print !$ok && ref($@) && XPerl::Async::IO::_details($@)->{errno} ? 'failed' : 'wrong';
my $pending = POSIX::SigSet->new;
POSIX::sigpending($pending);
my $mask = POSIX::SigSet->new;
POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $mask);
print $pending->ismember(SIGPIPE) ? ':pending' : ':lost';
print $mask->ismember(SIGPIPE) ? ':blocked' : ':unblocked';
$SIG{PIPE} = 'IGNORE';
POSIX::sigprocmask(SIG_UNBLOCK, $set);
CHILD

    fresh_perl_is(<<'CHILD', 'failed:clear:unblocked', {}, 'a pipe write discards the SIGPIPE it raises');
use async;
use XPerl::Async::IO;
use POSIX qw(SIGPIPE SIG_BLOCK SIG_UNBLOCK);
no warnings 'experimental::builtin';
$| = 1;
$SIG{PIPE} = 'DEFAULT';
POSIX::sigprocmask(SIG_UNBLOCK, POSIX::SigSet->new(SIGPIPE));
pipe(my $r, my $w) or die $!;
# The first write checks the handle, so the second runs natively.
run(XPerl::Async::IO->write($w, 'a'));
close $r;
my $ok = eval { run(XPerl::Async::IO->write($w, 'x')); 1 };
print !$ok && ref($@) && XPerl::Async::IO::_details($@)->{errno} ? 'failed' : 'wrong';
my $pending = POSIX::SigSet->new;
POSIX::sigpending($pending);
print $pending->ismember(SIGPIPE) ? ':pending' : ':clear';
my $mask = POSIX::SigSet->new;
POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $mask);
print $mask->ismember(SIGPIPE) ? ':blocked' : ':unblocked';
$SIG{PIPE} = 'IGNORE';
CHILD

    fresh_perl_is(<<'CHILD', 'same:unblocked:clear', {}, 'an exception during write cleanup does not leak the signal mask');
use async;
use XPerl::Async::IO;
use POSIX qw(SIGPIPE SIG_BLOCK SIG_UNBLOCK);
no warnings 'experimental::builtin';
no warnings 'redefine';
$SIG{PIPE} = 'DEFAULT';
POSIX::sigprocmask(SIG_UNBLOCK, POSIX::SigSet->new(SIGPIPE));
my $failure = bless {}, 'WriteFailure';
*XPerl::Async::IO::_perlio_available = sub { 0 };
*XPerl::Async::IO::_errno = sub { die $failure };
pipe(my $r, my $w) or die $!;
close $r;
my $ok = eval { run(XPerl::Async::IO->write($w, 'x')); 1 };
print !$ok && $@ == $failure ? 'same' : 'wrong';
my $mask = POSIX::SigSet->new;
POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $mask);
print $mask->ismember(SIGPIPE) ? ':blocked' : ':unblocked';
my $pending = POSIX::SigSet->new;
POSIX::sigpending($pending);
print $pending->ismember(SIGPIPE) ? ':pending' : ':clear';
CHILD
}

SKIP: {
    skip 'requires ithreads and native SIGPIPE protection', 1
        unless $Config::Config{useithreads} && eval {
            require threads;
            require XPerl::Async::IO::Worker;
            XPerl::Async::IO::Worker::_sigpipe_available();
        };
    fresh_perl_is(<<'CHILD', 'copied:cancelled:failed', {}, 'worker pipe writes handle backpressure, cancellation and broken peers');
use async;
use XPerl::Async::IO;
use threads ();
use Errno qw(EPIPE EAGAIN EWOULDBLOCK);
use POSIX qw(SIGPIPE SIG_BLOCK SIG_UNBLOCK);
no warnings 'experimental::builtin';
$SIG{PIPE} = 'DEFAULT';
POSIX::sigprocmask(SIG_UNBLOCK, POSIX::SigSet->new(SIGPIPE));
alarm 20;
async sub exchange ($r, $w, $payload) {
    my $writer = XPerl::Async::IO->write_all($w, $payload);
    my $reader = (async sub () {
        my $received = '';
        while (length($received) < length($payload)) {
            my $mask = POSIX::SigSet->new;
            POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $mask);
            die 'write left SIGPIPE blocked across await' if $mask->ismember(SIGPIPE);
            my $bytes = await XPerl::Async::IO->read($r, 4096);
            die 'early EOF' unless length($bytes);
            $received .= $bytes;
        }
        return $received;
    })->();
    my $count = await $writer;
    return $count == length($payload) && (await $reader) eq $payload;
}
async sub abandon ($w) {
    my $writer = XPerl::Async::IO->write($w, 'x');
    await XPerl::Task->delay(.001);
    my $waiting = $writer->state eq 'waiting';
    my $mask = POSIX::SigSet->new;
    POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $mask);
    $writer->cancel;
    return $waiting && $writer->failed && !$mask->ismember(SIGPIPE) && defined fileno($w);
}
print threads->create(sub {
    pipe(my $r, my $w) or die $!;
    my $copied = run(exchange($r, $w, "abc\0\xff" x 100000));
    # Fill the now-nonblocking pipe so the next write must suspend.
    while (defined syswrite($w, 'q' x 4096)) {}
    die "pipe fill failed: $!" unless $! == EAGAIN || $! == EWOULDBLOCK;
    while (defined syswrite($w, 'q')) {}
    die "pipe fill failed: $!" unless $! == EAGAIN || $! == EWOULDBLOCK;
    my $cancelled = run(abandon($w));
    close $r;
    my $ok = eval { run(XPerl::Async::IO->write($w, 'broken')); 1 };
    my $failed = !$ok && XPerl::Async::IO::_diagnostic($@)
        && XPerl::Async::IO::_details($@)->{errno} == EPIPE;
    XPerl::Async::IO->close_now($w);
    return ($copied ? 'copied' : 'wrong')
        . ($cancelled ? ':cancelled' : ':wrong')
        . ($failed ? ':failed' : ':wrong');
})->join;
alarm 0;
CHILD
}

SKIP: {
    skip 'requires ithreads and MSG_NOSIGNAL', 1
        unless $Config::Config{useithreads}
        && eval { my $flag = Socket::MSG_NOSIGNAL(); require threads; defined $flag };
    fresh_perl_is(<<'CHILD', 'x:failed', {}, 'worker socket writes use per-send SIGPIPE suppression');
use async;
use XPerl::Async::IO;
use threads;
use Socket qw(AF_UNIX SOCK_STREAM);
no warnings 'experimental::builtin';
no warnings 'redefine';
*XPerl::Async::IO::_perlio_available = sub { 0 };
print threads->create(sub {
    socketpair(my $a, my $b, AF_UNIX, SOCK_STREAM, 0) or die $!;
    run(XPerl::Async::IO->write($a, 'x'));
    sysread($b, my $byte, 1);
    close $b;
    my $ok = eval { run(XPerl::Async::IO->write($a, 'broken')); 1 };
    return $byte . (!$ok && XPerl::Async::IO::_diagnostic($@) ? ':failed' : ':wrong');
})->join;
CHILD
}

fresh_perl_is(<<'CHILD', 'translated', {}, 'output CRLF layers are checked independently of input');
use async;
no warnings 'experimental::builtin';
use XPerl::Async::IO;
use Socket qw(AF_UNIX SOCK_STREAM);
use open IN => ':raw', OUT => ':crlf';
socketpair(my $a, my $b, AF_UNIX, SOCK_STREAM, 0) or die $!;
run(XPerl::Async::IO->write($a, "x\n"));
sysread($b, my $wire, 8) == 3 or die $!;
my $crlf = join '', map { chr utf8::unicode_to_native($_) } 13, 10;
print $wire eq "x$crlf" ? 'translated' : 'wrong';
CHILD

alarm 0;
done_testing();
