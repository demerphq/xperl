package XPerl::Async::IO::Process;
use v5.40;
use feature qw(async defer);
no warnings qw(experimental::defer experimental::builtin);
use XPerl::Async::IO ();
use XPerl::Task ();
use XPerl::Async::IO::UV ();

our $VERSION = '0.01';
use constant _MAX_BYTES => 16 * 1024 * 1024;

sub _limit ($value) {
    die XPerl::Async::IO::_error('process', 'Output limits must be integers from zero to 16 MiB')
        unless defined $value && !ref($value) && $value =~ /\A[0-9]+\z/
            && $value <= _MAX_BYTES;
    return 0 + $value;
}

sub capture ($class, $argv, %options) {
    die XPerl::Async::IO::_error('process', 'Native process support is unavailable in this build')
        unless XPerl::Async::IO::UV::_available()
            && XPerl::Async::IO::UV::_process_available();
    die XPerl::Async::IO::_error('process', 'Expected a nonempty argument array with at most 256 entries')
        unless ref($argv) eq 'ARRAY' && @$argv && @$argv <= 256;
    my @arguments;
    my $argument_bytes = 0;
    for my $argument (@$argv) {
        my $bytes = XPerl::Async::IO::_bytes($argument, 'process');
        $argument_bytes += length($bytes) + 1;
        die XPerl::Async::IO::_error('process', 'Arguments must be NUL-free and fit within one MiB')
            if index($bytes, "\0") >= 0 || $argument_bytes > 1024 * 1024;
        push @arguments, $bytes;
    }
    die XPerl::Async::IO::_error('process', 'The executable name must not be empty') unless length $arguments[0];
    for my $key (keys %options) {
        die XPerl::Async::IO::_error('process', "Unknown process option: $key")
            unless $key eq 'input' || $key eq 'timeout' || $key eq 'max_stdout' || $key eq 'max_stderr';
    }
    my $input = XPerl::Async::IO::_bytes($options{input} // '', 'process');
    my $stdout = _limit($options{max_stdout} // 1024 * 1024);
    my $stderr = _limit($options{max_stderr} // 1024 * 1024);
    die XPerl::Async::IO::_error('process', 'Input and output reservations must fit within 16 MiB')
        if length($input) + $stdout + $stderr > _MAX_BYTES;
    return _capture(\@arguments, $input, $stdout, $stderr, XPerl::Async::IO::_deadline($options{timeout}));
}

async sub _capture ($arguments, $input, $stdout, $stderr, $deadline) {
    die XPerl::Async::IO::_timeout_error('process')
        if defined $deadline && XPerl::Task::_now() >= $deadline;
    require XPerl::Task::Backend::Libuv;
    my $id = XPerl::Async::IO::UV::_next_id();
    defer { XPerl::Async::IO::UV::_process_release($id) }
    my $error = XPerl::Task::Backend::Libuv::_guard(sub {
        XPerl::Async::IO::UV::_process_start($id, $arguments, $input, $stdout, $stderr);
    });
    die XPerl::Async::IO::_os_error('process', -$error) if $error;
    open my $notice, '<&', XPerl::Async::IO::UV::_process_notification($id)
        or die XPerl::Async::IO::_os_error('process notification', XPerl::Async::IO::_errno());
    binmode($notice, ':raw')
        or die XPerl::Async::IO::_os_error('process notification', XPerl::Async::IO::_errno());
    defer { close $notice }
    my $ready = XPerl::Task::_io_wait($notice, XPerl::Task::_READ(), $deadline,
        XPerl::Async::IO::_error('process', 'Process notification handle was closed'),
        XPerl::Async::IO::_timeout_error('process'));
    defer { $ready->cancel unless $ready->completed || $ready->failed }
    await $ready;
    my $result = XPerl::Async::IO::UV::_process_result($id);
    die XPerl::Async::IO::_error('process', 'Native process notification has no result') unless $result;
    if ($result->[1]) {
        die XPerl::Exception->_from_code('ERROR_ASYNC_IO_LIMIT',
            operation => 'process', resource => $result->[1] == 1 ? 'stdout_bytes' : 'stderr_bytes',
            limit => $result->[1] == 1 ? $stdout : $stderr,
            used => 0, requested => $result->[2], errno => 0, transferred => 0, progress_known => 0);
    }
    die XPerl::Async::IO::_os_error('process', -$result->[0]) if $result->[0];
    return {exit_status => $result->[3], signal => $result->[4],
        stdout => $result->[5], stderr => $result->[6]};
}

# The poll interval without a pidfd starts short, so a child that ends at
# once costs little, and doubles up to a bound that keeps a long wait cheap.
use constant _POLL_FIRST => 0.001;
use constant _POLL_LAST  => 0.05;

sub wait ($class, $child, $timeout = undef) {
    require XPerl::Fork;
    require Scalar::Util;
    require POSIX;

    # A PID names the newest record for it, as waitpid would. A Windows
    # pseudo-process has a negative one.
    unless (Scalar::Util::blessed($child) && $child->isa('XPerl::Fork::Process')) {
        my $pid = $child;
        die XPerl::Async::IO::_error('wait',
                'Expected a child process object or a process ID')
            unless defined $pid && !ref($pid) && $pid =~ /\A-?[0-9]+\z/;
        $child = XPerl::Fork::child($pid);
    }
    die XPerl::Async::IO::_os_error('wait', POSIX::ECHILD())
        unless $child && $child->is_current;
    return _wait($child, XPerl::Async::IO::_deadline($timeout));
}

async sub _wait ($child, $deadline) {
    my $interval = _POLL_FIRST;
    my $watched;

    while (1) {
        # try_wait reaps this child only and runs its exit hooks, just as
        # a blocking wait would. Other children are left to their owners.
        {
            local $!;
            $! = 0;
            return $child if $child->try_wait;
            die XPerl::Async::IO::_os_error('wait', POSIX::ECHILD())
                if $! == POSIX::ECHILD();
        }
        die XPerl::Async::IO::_timeout_error('wait', 0, 'Wait timed out')
            if defined $deadline && XPerl::Task::_now() >= $deadline;

        # A pidfd becomes readable when the child ends, so the driver can
        # park the task on it. It is watched once: if the child is still
        # not collectable after that, fall back to polling.
        my $fd = $watched++ ? undef : $child->_pidfd_dup;
        if (defined $fd) {
            open my $pidfd, '<&=', $fd
                or die XPerl::Async::IO::_os_error('wait', XPerl::Async::IO::_errno());
            defer { close $pidfd }
            my $ready = XPerl::Task::_io_wait($pidfd, XPerl::Task::_READ(), $deadline,
                XPerl::Async::IO::_error('wait', 'Process descriptor was closed'),
                XPerl::Async::IO::_timeout_error('wait', 0, 'Wait timed out'));
            defer { $ready->cancel unless $ready->completed || $ready->failed }
            await $ready;
            next;
        }

        # Without a pidfd there is nothing to watch, so look again after a
        # delay that never passes the deadline.
        my $sleep = $interval;
        if (defined $deadline) {
            my $left = $deadline - XPerl::Task::_now();
            $sleep = $left if $left < $sleep;
            $sleep = 0 if $sleep < 0;
        }
        await XPerl::Task->delay($sleep);
        $interval *= 2;
        $interval = _POLL_LAST if $interval > _POLL_LAST;
    }
}

1;

__END__

=head1 NAME

XPerl::Async::IO::Process - asynchronous subprocess capture and child waits

=head1 SYNOPSIS

    use async;
    use XPerl::Async::IO::Process;
    no warnings 'experimental::builtin';

    async sub main () {
        my $result = await XPerl::Async::IO::Process->capture(
            ['/usr/bin/tr', 'a-z', 'A-Z'],
            input => "hello\n", timeout => 5,
        );
        die "child failed\n"
            if $result->{signal} || $result->{exit_status};
        print $result->{stdout};
    }

    run(main());

=head1 DESCRIPTION

C<capture(\@argv, %options)> returns a task owning one direct child process
and its standard streams. Awaiting it returns a hash with C<stdout>,
C<stderr>, C<exit_status> and C<signal>. The task finishes after the child
has been reaped and both output streams have reached EOF. Nonzero exit
status and termination by signal are returned as results. Spawn, stream,
timeout and output-limit failures throw structured L<XPerl::Exception>
objects using the diagnostics described in L<XPerl::Async::IO>.

The command is an argument array, without shell expansion. A name without a
slash is searched using C<PATH>. Arguments are captured when C<capture> is
called and must be NUL-free byte strings. There may be at most 256 arguments,
using at most one MiB including their terminating NULs. Encode Unicode
arguments explicitly. The environment and working directory are inherited
when execution starts. The task is lazy: an unstarted task creates no child.

This experimental provider currently requires the Linux native libuv
backend and its SIGPIPE guard. Other builds reject the request. Process
creation uses libuv's spawn call on the driver thread; the operating
system's fork/exec handshake can delay that call. Input feeding, output
draining and exit observation then proceed through native callbacks while
other tasks run. Independently started capture tasks execute concurrently.

=head1 OPTIONS

=over 4

=item input

A byte string to feed to the child's standard input. Omitted or undefined
input means an empty string. The provider closes stdin when input is sent,
so the child sees EOF. Input is captured at the method call. The provider
feeds input and drains both output streams concurrently, avoiding the
deadlock caused by writing all input before reading output.
If the child closes stdin early, unsent input is discarded. That alone
does not fail capture or terminate the child.

=item max_stdout, max_stderr

Separate maximum captured byte counts, each defaulting to one MiB.
Exceeding either limit fails with C<ERROR_ASYNC_IO_LIMIT>, closes the
streams and terminates the child. No partial result is returned. The
diagnostic identifies C<stdout_bytes> or C<stderr_bytes>; C<requested> is
the observed prefix length, which can be a lower bound on eventual output.
Zero accepts an empty stream. Each limit is at most 16 MiB, and the sum of
input bytes and both output reservations must fit within 16 MiB.

=item timeout

Optional nonnegative seconds measured from the method call, covering
startup, input, output and exit. Expiry fails the task and requests child
termination. A request already expired before execution creates no child.
Zero therefore does not start a child. Omit it or pass C<undef> to wait
indefinitely.

=back

=head1 OWNERSHIP AND CANCELLATION

Cancellation or run teardown closes the owned standard streams and sends
C<SIGKILL> to the direct child if it has not exited. The native service
retains responsibility for reaping it and retiring native callbacks.
Cancellation ends the logical task before physical retirement necessarily
finishes; later driver runs and interpreter shutdown perform that cleanup.
Interpreter shutdown kills and reaps outstanding owned children before
destroying their native loop. An operating-system delay in delivering
termination or reaping can therefore delay shutdown.

The provider owns the direct child, not its descendants. Descendants can
keep inherited output streams open after that child exits; use a timeout
when running a program with that behavior. This interface does not create
process groups, manage terminal sessions or offer interactive streams.
Awaiting the capture task borrows its outcome; explicitly cancelling that
task terminates the operation.

Owned children are invisible to the program's own child handling. C<wait>
and C<waitpid(-1, ...)> never return them, they raise no C<SIGCHLD>, and
setting C<$SIG{CHLD}> to C<'IGNORE'> does not discard their status. Code
that reaps its own children, including a C<SIGCHLD> handler that loops on
C<waitpid(-1, WNOHANG)>, can therefore run alongside captures. To achieve
this, each program runs under a small supervisor process that collects its
exit status and dies with it, so process listings show one extra process
per capture. This needs the Linux C<clone3> system call, available since
kernel 5.3. Where the kernel or a sandbox refuses it,
children are started with C<fork>, and the program must then neither reap
them itself nor ignore C<SIGCHLD>, or their captures do not complete.

The interpreter's native service admits at most 16 captures and reserves
at most 64 MiB for their input and output buffers. Exhausting either budget
fails with an I/O error retaining C<EAGAIN>. Reservations remain charged
until all native callbacks retire, including after logical cancellation.

=head1 WAITING FOR A FORKED CHILD

    my $pid = fork // die "fork: $!";
    if (!$pid) { do_work(); exit 0 }

    async sub supervise ($pid) {
        my $child = await XPerl::Async::IO::Process->wait($pid, 60);
        warn 'worker failed' if $child->exit_code;
    }

C<wait($child, $timeout)> returns a task that finishes once a child the
program forked itself has ended, while other tasks keep running. C<$child>
is an C<XPerl::Fork::Process> object, described in L<XPerl::Fork>, or the
PID of a child of this interpreter, which names its newest record as
C<XPerl::Fork::child> does.
The task's result is that object, with the status counted as delivered.
Read the status from the object rather than from C<$?>, which other tasks
may have changed by the time the awaiting task resumes.

Collecting the child is a wait for that child only, as
C<< $child->try_wait >> does. Its exit hooks and C<on_exit> callbacks run
in the waiting task, and other children are left for their own waits. A
child that has already ended is collected at once.

On Linux, where the child's record holds a pidfd, the task watches a
duplicate of it and costs nothing while the child runs. Elsewhere, on
Windows pseudo-processes included, it looks again after a delay that
starts at a millisecond and doubles up to 50 milliseconds.

The optional C<$timeout> is in seconds. When it expires the task fails
with an C<ERROR_ASYNC_IO_TIMEOUT> exception and the child keeps running;
the program may kill it or await it again. Cancelling the task likewise
leaves the child alone. A PID or object that is not a running or
uncollected child of this interpreter fails with C<ECHILD>, and an
argument that is neither fails at once.

=head1 SEE ALSO

L<perlasync>, L<XPerl::Task::Group>, L<XPerl::Async::IO>, L<XPerl::Fork>

=cut
