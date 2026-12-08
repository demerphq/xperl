package XPerl::Fork;

# Most of the functions documented here are built into the interpreter
# and are available without loading this module. fork_sub() and
# wait_for_children() are defined here.

use strict;
use warnings;

our $VERSION = '0.02';

my %FORK_SUB_OPTIONS = (
    args       => 'any',
    callback   => 'code',
    auto_sweep => 'any',
    jitter     => 'seconds',
    result     => 'any',
);

my %WAIT_OPTIONS = (
    once          => 'any',
    timeout       => 'seconds',
    deadline      => 'seconds',
    child_timeout => 'seconds',
    kill_after    => 'seconds',
    callback      => 'code',
    all           => 'any',
);

# When wait_for_children() sent TERM to a child it is escalating, so a
# later call, in single-pass use, does not send it again.
use Hash::Util::FieldHash ();
Hash::Util::FieldHash::fieldhash(my %TERM_SENT);

# On Windows a child is a pseudo-process, a thread of this process. TERM
# sent to one ends the whole process, parent included, and perlfork names
# KILL as the only way to end one, so a child that overruns gets KILL.
my $TIMEOUT_SIGNAL = $^O eq 'MSWin32' ? 'KILL' : 'TERM';

# For fork_sub(..., result => 1): the file a child writes its result to,
# until the parent reads it, and then the decoded result.
Hash::Util::FieldHash::fieldhash(my %RESULT_FILE);
Hash::Util::FieldHash::fieldhash(my %RESULT);

sub fork_sub {
    my $pool = $_[0];

    # fork_sub(undef, ...) creates the pool, and stores it in the caller's
    # variable when it was given one.
    if (!defined $pool) {
        $pool = [];
        $_[0] = $pool unless Internals::SvREADONLY($_[0]);
    }
    my (undef, $body, @options) = @_;
    my $opt = _fork_sub_options('XPerl::Fork::fork_sub', \%FORK_SUB_OPTIONS,
                                $pool, $body, @options);

    reap($pool) if $opt->{auto_sweep} // 1;

    # The result travels through a file opened before the fork: a pipe
    # would block a child with a large result until the parent reads it.
    # In scalar context tempfile() returns a file with no name, unlinked
    # at once, or on Windows deleted once its last handle is closed. The
    # child's handle shares the parent's open file, so the parent only
    # has to seek back to read what the child wrote.
    my $result_file;
    if ($opt->{result}) {
        require Sereal::Encoder;
        require Sereal::Decoder;
        require File::Temp;
        require Sub::Util;
        $result_file = File::Temp::tempfile();
        binmode $result_file;
    }

    my $pid = fork;
    return undef unless defined $pid;
    if (!$pid) {
        # The parent's handlers must not run in the child, and its
        # random sequence must not be shared by every child.
        # %SIG can hold names this platform has no signal for, as on
        # Windows, and resetting those only warns.
        no warnings 'signal';
        for my $sig (keys %SIG) {
            next if $sig =~ /^__/;
            my $handler = $SIG{$sig};
            $SIG{$sig} = 'DEFAULT'
                if defined $handler && $handler ne 'DEFAULT';
        }
        srand();
        select undef, undef, undef, rand $opt->{jitter} if $opt->{jitter};
        $body = _result_writer($body, $result_file) if $result_file;
        _run_body($body, $opt->{args});
    }

    # A record leaves the table only once its child has ended and been
    # delivered, which nothing can do between the fork and here, unless
    # the kernel discards statuses because SIGCHLD is ignored.
    my $child = child($pid) // return $pid;
    $child->_attach($opt->{args}, $opt->{callback})
        if exists $opt->{args} || exists $opt->{callback};
    $RESULT_FILE{$child} = $result_file if $result_file;
    push @$pool, $child;
    return $child;
}

# Wrap a fork_sub body so that the child writes what it returns. The
# wrapper takes the body's name, so a failure report still names the
# caller's sub, and a result that cannot be encoded or written fails the
# body like any other exception. The handle is closed, not only flushed:
# the child ends without destructors, and close reports a full disk.
sub _result_writer {
    my ($body, $file) = @_;

    my $writer = sub {
        my @result = $body->(@_);
        print {$file} Sereal::Encoder::encode_sereal(\@result)
            or _result_failed();
        close $file or _result_failed();
        return;
    };
    return Sub::Util::set_subname(Sub::Util::subname($body), $writer);
}

sub _result_failed {
    die XPerl::Exception->_from_code('ERROR_FORK_SUB_RESULT_IO',
        error => "$!");
}

package XPerl::Fork::Process;

sub result {
    my ($child) = @_;

    # Nothing to read before the child has ended, so keep the file.
    if (exists $RESULT_FILE{$child} && $child->exited) {
        my $file = delete $RESULT_FILE{$child};
        my $data = '';

        # Only a body that returned has written a result.
        if ($child->exit_code == 0) {
            seek $file, 0, 0 or XPerl::Fork::_result_failed();
            local $/;
            $data = <$file> // '';
        }
        close $file;
        $RESULT{$child} = length $data
            ? Sereal::Decoder::decode_sereal($data) : [];
    }

    my $result = $RESULT{$child} or return;
    return wantarray ? @$result : $result->[0];
}

package XPerl::Fork;

sub wait_for_children {
    my ($pool, @options) = @_;
    my $opt = _wait_options('XPerl::Fork::wait_for_children',
                            \%WAIT_OPTIONS, $pool, @options);

    # undef with all => 1 waits for every child of this interpreter. The
    # pool is a snapshot: children forked later, even by a callback, are
    # not added to it.
    $pool = [children()] unless defined $pool;

    my %wait_args = (@options, pool => $pool);
    my $limit = $opt->{child_timeout};
    my $kill_after = $opt->{kill_after};
    my (@delivered, @errors);

    require Time::HiRes;
    my $deadline = $opt->{deadline};
    if (defined $opt->{timeout}) {
        my $end = Time::HiRes::time() + $opt->{timeout};
        $deadline = $end if !defined $deadline || $end < $deadline;
    }

    while (1) {
        # Members a callback adds belong to the next pass.
        my @members = @$pool;
        my (%done, @done);

        reap($pool, deliver => 1);
        for my $child (@members) {
            my $id = builtin::refaddr($child);

            next if $done{$id};
            next unless $child->exited || !$child->is_current;
            $done{$id} = 1;
            push @done, $child;
        }

        # Every member that has ended leaves the pool before any callback
        # runs, so a callback sees the pool as it will be.
        @$pool = grep { !$done{builtin::refaddr($_)} } @$pool if @done;
        for my $child (@done) {
            delete $TERM_SENT{$child};

            # An inert member, inherited from a parent process or copied
            # into another thread, has nothing to deliver here.
            next unless $child->is_current;
            push @delivered, $child;
            for my $callback ($child->_take_callback, $opt->{callback}) {
                next unless $callback;
                local $@;
                eval { $callback->($child, \%wait_args); 1 }
                    or push @errors, $@;
            }
        }
        last if @errors || !@$pool;

        my $now = Time::HiRes::time();
        my $wake = $deadline;
        if (defined $limit) {
            for my $child (@$pool) {
                next if $child->exited || !$child->is_current;
                my $started = $child->started // next;
                my $term_at = $started + $limit;
                my $kill_at = defined $kill_after && $TIMEOUT_SIGNAL ne 'KILL'
                    ? $term_at + $kill_after : undef;

                if ($now >= $term_at && !$TERM_SENT{$child}) {
                    $child->kill($TIMEOUT_SIGNAL);
                    $TERM_SENT{$child} = 1;
                }
                if (defined $kill_at && $now >= $kill_at) {
                    $child->kill('KILL');
                    $kill_at = undef;
                }
                my @due = ($TERM_SENT{$child} ? () : $term_at, $kill_at // ());
                for my $due (@due) {
                    $wake = $due if !defined $wake || $due < $wake;
                }
            }
        }
        last if $opt->{once} || defined $deadline && $now >= $deadline;
        _wait_any($pool, defined $wake ? $wake - $now : undef);
    }

    if (@errors) {
        warn $errors[$_] for 1 .. $#errors;
        die $errors[0];
    }
    return wantarray ? @delivered : scalar @delivered;
}

1;

__END__

=head1 NAME

XPerl::Fork - hooks around fork, and records of children

=head1 SYNOPSIS

    # As package subs, found wherever they are defined:
    package My::Pool;
    sub FORK_PREPARE { lock_everything() }
    sub FORK_PARENT  { my ($pid) = @_; unlock_everything() }
    sub FORK_CHILD   { unlock_everything(); reconnect() }

    # Or registered with a guard:
    my $guard = XPerl::Fork::at_fork(
        prepare => sub { ... },
        parent  => sub { my ($pid) = @_; ... },
        child   => sub { ... },
    );
    undef $guard;    # deregisters the hooks

    # Collect children that have ended, without blocking:
    for my $child (XPerl::Fork::reap()) {
        printf "%d exited with %d\n", $child->pid, $child->status >> 8;
    }

    # Run workers and supervise them (needs "use XPerl::Fork"):
    use XPerl::Fork;
    my @pool;
    XPerl::Fork::fork_sub(\@pool, sub { my ($job) = @_; work($job) },
                          args => $_) for @jobs;
    XPerl::Fork::wait_for_children(\@pool, child_timeout => 60,
        callback => sub { my ($child) = @_; say $child->state });

=head1 DESCRIPTION

This interface is experimental and may change.

Fork hooks let a library act around every Perl fork, wherever the fork
comes from. They run for C<fork> and for a piped open with no command
(C<open my $fh, '-|'> or C<'|-'>), which fork and return into Perl code
in the child. They do not run for C<system>, backticks, or a piped open
with a command, whose child runs another program straight away. Nor do
they run for L</fork_for_exec>, a fork for a child that will exec.

There are three kinds of hook:

=over 4

=item prepare

Runs in the parent before the fork. A C<prepare> hook that dies abandons
the fork: no child is created, and the hook's exception propagates from
C<fork> once the fork has been unwound, as described under
L</Registrations and abandoned forks>.

=item parent

Runs in the parent after the fork, with the child's PID as its argument.
A C<parent> hook that dies does not stop the other C<parent> hooks, and
does not make the fork fail: C<fork> still returns the child's PID, so
code that retries a failed fork never mistakes a live child for a failed
one. Each failure is reported as a warning in the C<misc> category,
which is on by default, once all the C<parent> hooks have run. The
warnings are delivered inside an C<eval>, so a C<__WARN__> handler that
dies, or a fatal warning, cannot take the PID away either:

    Fork parent hook My::Pool::FORK_PARENT failed after fork created
    child process 4242: ...

=item child

Runs in the child after the fork, before C<fork> returns there. If a
C<child> hook dies, the child reports the exception, wrapped in an
C<ERROR_FORK_CHILD_HOOK_FAILED> diagnostic that names the hook, and
exits at once with status C<XPerl::Fork::EXIT_CHILD_HOOK_FAILED>.
C<fork> never returns in that child, and its C<END> blocks and object
destructors do not run, because they belong to the parent. Only handles
whose layers are all core layers are flushed, since the child is ending
because something failed. If a C<child> hook calls C<exit>, the child
ends at once with the status it asked for, before anything is unwound,
so not even the destructors of the scopes around the C<fork> run. Every
handle is flushed first, including those with a layer such as
C<:encoding>.

Operations that end the process themselves are outside this rule:
C<kill>, C<POSIX::_exit> and a bare C<dump>, which aborts, so a child
ended by C<dump> in a hook dies by C<SIGABRT> rather than with status
120.

=back

An C<exit> in a C<prepare> or C<parent> hook is an ordinary C<exit> of
the parent: its C<END> blocks and destructors run, and in a C<parent>
hook the child has already been made.

Hooks cannot leave the call by control flow. C<last>, C<next>, C<redo> or
C<goto> aimed at a loop or label outside the hook fails with
C<ERROR_CONTROL_FLOW_SCOPE_CONTAINED_ESCAPE>, as in C<Can't "last" out of
a fork hook>, which is then handled as the hook dying. The loop around
the C<fork> carries on. Use C<return> to leave a hook early.

Hooks run with C<$@> localized, and C<$!>, C<$?> and
C<${^CHILD_ERROR_NATIVE}> are preserved around every hook, so a hook
that runs C<system> does not change what the code around the fork sees.
An exception object counts as a failure even if its C<bool> overload is
false. A failure is passed to C<$SIG{__DIE__}> once, where it was
thrown, and not again when C<fork> rethrows it or the child reports it.

Safe signals are held from the first C<prepare> hook to the last
C<parent> hook, and in the child until its C<child> hooks are done. A
handler that forks or dies therefore runs just after C<fork> returns
rather than inside a hook. The hold is the interpreter's own, so it also
covers a generator or task that a hook runs, and
C<$XPerl::Task::SIGNAL_HOLD> cannot lift it. The cost is that a signal
cannot interrupt a hook that is stuck.

A signal that arrives while the C<child> hooks run is delivered in the
child once C<fork> returns there, as it would be just after a stock
C<fork>. A handler that dies then unwinds into the code around the
C<fork> in the child, such as an C<eval>, so a handler that may run in a
child should check C<$$>.

The hold covers safe signals only. With C<PERL_SIGNALS=unsafe>, handlers
run inside hooks, and the error raised when too many signals are pending
can be raised there too.

Every handle is flushed before the C<prepare> hooks run, and again after
them, so that output a hook buffers is not copied into the child, where
both processes would write it. A layer such as C<:via> that dies in the
second flush abandons the fork.

=head2 Registrations and abandoned forks

Hooks belong to registrations. A package that defines any of
C<FORK_PREPARE>, C<FORK_PARENT> and C<FORK_CHILD> is one registration,
and each C<at_fork> call is another. Each fork takes one snapshot of the
registrations before the first C<prepare> hook runs, and uses it
throughout, so a registration added or removed by a hook takes part from
the next fork.

A hook runs once per fork however many packages it is installed in. Each
unique sub runs at most once in each phase, however many registrations
hold it: an anonymous sub installed in several packages, a sub imported
from another package, or one sub passed to several C<at_fork> calls. It
runs at its first position in the order the phase runs in. Closures
created separately, such as one per package, are separate subs, and each
runs. Dropping one guard leaves the sub running for the other
registrations that still hold it.

Because a package may expect its own call, a sub installed as the same
hook of two packages that it does not belong to is reported once, at the
first fork that sees it, with a warning in the C<misc> category,
controlled by the warnings in effect where C<fork> is called. A library
hook imported into its callers is held by its own package too and is not
reported, and neither is a sub shared between C<at_fork> registrations.

A fork is abandoned when a C<prepare> hook dies, when the fork itself
fails, or when the setup around it fails, such as creating the pipe for
a piped open. The C<parent> hooks of the registrations whose C<prepare>
hook ran to completion then run with C<undef> as their argument, so that
they can undo what those hooks did, as with C<pthread_atfork> in the GNU
C library. They run in the inverse of the order the C<prepare> hooks ran
in. A registration whose C<prepare> hook died owns whatever that hook
did before it died, and when that sub is shared, so does every
registration holding it. One whose C<prepare> hook had not run yet, or
that has no C<prepare> hook, is left out. A C<parent> hook that dies
while a fork is abandoned does not stop the others. It is reported as a
warning, and the fork's own error still propagates.

When a piped open with no command must retry a fork that failed for want
of resources, each attempt is unwound before Perl sleeps, and the next
attempt prepares afresh.

A fork, or a piped open with no command, started from inside a
C<prepare>, C<parent> or C<child> hook fails with
C<ERROR_FORK_NESTED_IN_HOOK>: the hooks of the outer fork may hold locks
the inner one would need.

=head2 Package subs

A package that defines a sub named C<FORK_PREPARE>, C<FORK_PARENT> or
C<FORK_CHILD> has it called at every fork. The subs are found by name in
the package that defines them and called as plain subs, not methods:
there is no inheritance, so a subclass does not run its parent's hook a
second time. A sub defined at run time, by C<eval> or glob assignment,
takes part from then on, and one that has been undefined or whose
package has been deleted is skipped. A glob that only caches an
inherited method, as calling C<< Derived->FORK_CHILD >> leaves behind,
is not a hook. Install hooks by defining subs or assigning to globs; an
entry stored straight into a stash with other means may be missed.

=head2 Order

Package and C<at_fork> registrations share one order: the order they
were made. A package registers when it first creates a glob of any of
the hook names. That is normally when the module defining the subs is
compiled, but any earlier mention of the name, even a lookup, creates
the glob. An C<at_fork> registration is made when C<at_fork> is called.
So a module that calls C<at_fork> as it loads, and one that defines
C<FORK_CHILD>, take their places in the order they load, whichever way
each registers.

C<prepare> hooks run in reverse registration order; C<parent> and
C<child> hooks run in registration order, as with C<pthread_atfork>.
Lower-level libraries tend to load first, so their C<prepare> hooks run
last, closest to the fork, and their C<child> hooks run first.

=head1 CHILD RECORDS

The interpreter keeps a record of each child it creates: by C<fork>, a
piped open with or without a command, C<system>, backticks and
L</fork_for_exec>. A record is made in the parent straight after the
fork, before any hook or signal handler can run, and stays until the
child's exit status has been handed to a waiter, or until it is known
that there is no status to hand over. Each record is an
L</XPerl::Fork::Process> object, and the same object is returned every
time.

Every wait in the core updates the record of the child it collects at
once, with no chance for Perl code to run in between: C<wait>,
C<waitpid>, closing a piped handle, C<system> and backticks. L</reap>
collects children without handing their statuses to anyone, and a later
C<wait> or C<waitpid> answers from the record as the kernel would have,
in the order the children were created. C<waitpid(0, ...)> and
C<waitpid(-$pgid, ...)> match the process group the child was in when it
was created or last reaped.

When C<wait> or C<waitpid> hands over the status of a child that has
ended, it returns the child's L</XPerl::Fork::Process> object instead of
its PID: the same object L</child> and L</reap> give for a child the
interpreter created, or one holding only the PID and status, of kind
C<unknown>, for a child it did not. The object reads as the PID, so code
that compares, formats or stores the result as before keeps working.
C<-1>, C<0> and the PID of a stopped or continued child are still plain
numbers. C<fork> and C<open> still return plain PIDs.

A piped handle and C<system> each keep their own claim on their child's
status. If a C<$SIG{CHLD}> handler or another wait collects the child
first, C<close> and C<system> still return the child's real status
rather than failing with C<ECHILD>. Statuses of C<system> and backtick
children are never handed to C<wait>.

A status can be lost: C<$SIG{CHLD} = 'IGNORE'> makes the kernel discard
it, and code outside the interpreter, such as an XS event loop, can reap
a child itself. A wait that fails with C<ECHILD> completes the records
it covers as lost, and each fork, and each piped open with no command,
probes a few open records in turn for children whose statuses have gone.
L</children> and L</child> probe the records they return. On Linux each
record holds a pidfd while its child runs, so a probe cannot mistake an
unrelated process that was given the same PID for the child; if no
descriptor is available, the record does without one.

A child process starts with no records: the records of its parent's
children are left alone, and objects it inherits are inert. They report
what they knew, and nothing waits for them, completes them or runs hooks
for them. Objects copied into a new thread are inert in the same way.

=head2 Exit hooks

    package My::Pool;
    sub FORK_EXIT { my ($child) = @_; forget_worker($child->pid) }

    my $guard = XPerl::Fork::at_fork(
        exit => sub { my ($child) = @_; ... },
    );

A C<FORK_EXIT> package sub, or an C<exit> hook registered with
L</at_fork>, runs once for each child that ran the fork hooks, those of
C<fork> and of a piped open with no command, when the interpreter learns
how the child ended, whichever wait collected it. It runs in the process
that created the child, with the child's L</XPerl::Fork::Process> object
as its argument. Registrations are taken as they stand when the hooks
run, in registration order, and each unique sub runs once per child.

Exit hooks never run inside a wait or a signal handler. They run at the
next C<fork>, C<wait>, C<waitpid>, explicit C<close>, piped open with no
command, or call to one of the functions below, outside any fork hook,
with C<$@> localized and C<$!>, C<$?> and C<${^CHILD_ERROR_NATIVE}>
preserved. A hook that dies does not stop the others. Each failure is
reported as a warning in the C<misc> category once all the hooks for
that child have run, and kept as an C<ERROR_FORK_EXIT_HOOK_FAILED>
diagnostic in the object's C<exit_hook_failures>. Exit hooks that are
still due when the interpreter is destroyed do not run.

=head1 FUNCTIONS

=head2 at_fork

    my $guard = XPerl::Fork::at_fork(prepare => $code, parent => $code,
                                     child => $code, exit => $code);
    XPerl::Fork::at_fork(child => $code, permanent => 1);

Registers hooks. Each key is optional, and an undefined value registers
nothing for that kind. The C<exit> hook is described under
L</Exit hooks>. It returns an C<XPerl::Fork::Hook> guard object; when
the guard is destroyed, the hooks are deregistered.

With C<< permanent => 1 >> the hooks stay registered for the life of the
interpreter, and C<at_fork> returns nothing. Without it, calling
C<at_fork> in void context is an error,
C<ERROR_FORK_AT_FORK_VOID_CONTEXT>, since nothing could hold the guard.
The context is not taken as a request for a permanent registration,
because a call inside a wrapper sub takes its context from however the
wrapper is called.

A guard dropped in the same statement is not detected. In
C<< XPerl::Fork::at_fork(...) or die >> the guard is a temporary, freed
at the end of the statement, and the hooks are deregistered at once.
Keep the guard in a variable that lives as long as the hooks should.

=head2 fork_for_exec

    my $pid = XPerl::Fork::fork_for_exec() // die "fork: $!";
    if (!$pid) { exec @command or POSIX::_exit(127) }

Forks like C<fork>, for a child that will exec another program, as POSIX
C<_Fork> does. It returns the child's PID in the parent, 0 in the child,
and C<undef> with C<$!> set if the fork failed.

No fork hooks run: neither the C<prepare> and C<parent> hooks, which get
the parent ready for a child that runs Perl code, nor the C<child>
hooks. So running a command never depends on every library's C<child>
hook succeeding, and C<fork_for_exec> is allowed inside fork hooks,
where C<fork> is refused. L<IPC::Open3> uses it for every command except
C<->.

The child inherits the parent's state as it is, including locks and
connections that the hooks would have dealt with, and continues from
where C<fork_for_exec> was called, inside a hook if it was called from
one. It should do no more than set up descriptors and exec, and should
end with C<POSIX::_exit> if the exec fails. Its C<END> blocks and
destructors, if it reaches them, belong to the parent. Handles are
flushed before the fork, as C<system> does.

It is unavailable where C<fork> is emulated, as on Windows, and dies
there with C<ERROR_SYSTEM_SYSCALL_FUNCTION_UNAVAILABLE>.

=head2 reap

    my @done  = XPerl::Fork::reap();
    my @done  = XPerl::Fork::reap(\@children);
    my $count = XPerl::Fork::reap(deliver => 0);

Collects, without blocking, children that have ended. With no array
reference it covers every child in the table; with one, only the
L</XPerl::Fork::Process> objects in the array, each once, skipping inert
ones. An element that is not such an object is an error,
C<ERROR_FORK_NOT_A_PROCESS>. An empty array covers no children.

It returns the objects of the children it covered that have ended and
whose statuses no waiter has had, including ones collected earlier and
not yet handed over, together with any it found lost. In list context
their statuses count as handed over, so a later C<wait> does not return
them again. In scalar context it returns how many there are and hands
nothing over, leaving the statuses for C<wait> and C<waitpid>. The
C<deliver> option overrides the context: C<< deliver => 0 >> leaves the
statuses for a later wait, and C<< deliver => 1 >> hands them over. An
option other than C<deliver> is an error,
C<ERROR_FORK_OPTION_UNKNOWN>, and so is an odd number of option
arguments, C<ERROR_FORK_OPTIONS_ODD>.

=head2 children

    my @children = XPerl::Fork::children();

Returns the objects of the children in the table, in the order they were
created, after probing each that is still open for a lost status. A
child found lost is returned this once. In scalar context it returns
their number.

=head2 child

    my $child = XPerl::Fork::child($pid);

Returns the object of the most recent child with this PID that is still
in the table, probing it if it is open, or C<undef> if there is none.

=head2 report_exit

    XPerl::Fork::report_exit($child, $status);

Hands over the raw wait status of a child that code outside the
interpreter reaped, such as an event loop's own C<SIGCHLD> handling.
C<$child> is the child's L</XPerl::Fork::Process> object, taken while
the child was running; the object names one child, so a late report
cannot complete a later child given the same PID. The record completes
with the status, which a later C<wait> or C<waitpid> returns, and the
child's exit hooks run. It returns true if it completed the record, and
false if the record was already complete, is inert, or C<$status>
describes a stopped or continued child. Passing anything else is an
error, C<ERROR_FORK_NOT_A_PROCESS>. XS code uses C<fork_child_token()>
and C<fork_report_exit()> from L<perlapi>.

=head2 fork_sub

    use XPerl::Fork;
    my $child = XPerl::Fork::fork_sub(\@pool, sub { ... }, %options);
    my $child = XPerl::Fork::fork_sub(my $pool, sub { ... });

Runs a sub in a new child process and returns the child's
L</XPerl::Fork::Process> object, after pushing it onto the pool, an
array the caller owns. If the pool argument is an undefined variable, an
array reference is stored in it first; a literal C<undef> gets a new
array that nothing else refers to. An object may be in any number of
pools. If the fork fails, C<fork_sub> returns C<undef> with C<$!> set,
as C<fork> does.

Unlike the functions above, C<fork_sub> and L</wait_for_children> are
defined in this module, so a program must load it with
C<use XPerl::Fork>.

The child is forked as C<fork> forks one, so the fork hooks run and the
child gets a record. In the child, every signal handler that is set is
reset to its default, C<srand> is called so that the children do not
share the parent's random sequence, and the body runs. Its argument is
the C<args> option. The body is contained like a fork hook: loop control
and C<goto> cannot leave it. The child then ends at once, without
running C<END> blocks or destructors, which belong to the parent:

=over 4

=item *

with 0 if the body returns;

=item *

with the status C<exit> asks for, if the body calls it;

=item *

with 121, L</EXIT_SUB_FAILED>, if the body dies. The child reports the
exception on standard error first, wrapped in
C<ERROR_FORK_SUB_BODY_FAILED>, which names the body.

=back

The options are:

=over 4

=item args

The caller's data for this child. It is passed to the body and is kept
on the object, as C<< $child->args >>. A reference is shared, not
copied, within the parent.

=item callback

A code reference that L</wait_for_children> calls once, the first time
it delivers this child, before its own callback. It is called as
C<< $callback->($child, \%wait_args) >>.

=item auto_sweep

Before forking, C<fork_sub> collects the members of the pool that have
ended, with L<< C<reap(\@pool)>|/reap >>, so that their statuses do not
wait as zombies. A false value turns that off.

=item jitter

A number of seconds. The child sleeps for a random time up to it before
the body runs, so that many children started together do not start their
work at the same moment.

=item result

A true value to send what the body returns back to the parent, where
L</result> reads it. The body is called in list context, and its return
values are encoded with L<Sereal::Encoder> and written to a temporary
file that C<fork_sub> opens before forking. The file is deleted for you,
so nothing is left behind, and its space is freed once the parent has
read the result or the object is freed. A return value that Sereal cannot
encode, such as a code reference, fails the body as an exception would.

=back

An unknown option is an error, C<ERROR_FORK_OPTION_UNKNOWN>, as is an
odd number of option arguments, C<ERROR_FORK_OPTIONS_ODD>. A C<callback>
that is not a code reference, or a C<jitter> that is not a number of
seconds, is C<ERROR_FORK_OPTION_INVALID>. A body that is not a code
reference is C<ERROR_FORK_CALLBACK_NOT_CODE>, and a pool that is neither
an array reference nor C<undef> is C<ERROR_FORK_POOL_NOT_ARRAY>.

=head2 wait_for_children

    use XPerl::Fork;
    my @done = XPerl::Fork::wait_for_children(\@pool, %wait_args);
    my $count = XPerl::Fork::wait_for_children(\@pool, once => 1);

Waits for the members of a pool to end, and delivers them: each one that
has ended is removed from the pool and handed to the callbacks. It
returns the delivered objects in the order they were delivered, or in
scalar context their number. By default it waits until the pool is
empty.

With C<undef> for the pool and the C<all> option, it waits for every
child in this interpreter's table, as L</children> returns them when it
is called:

    XPerl::Fork::wait_for_children(undef, all => 1, timeout => 30);

That includes children that other modules started and are waiting for
themselves, and C<child_timeout> and C<kill_after> signal them too, so
prefer a pool of your own. C<undef> without C<all> is an error,
C<ERROR_FORK_WAIT_ALL_NOT_REQUESTED>, so that an unset pool variable
cannot reach every child by accident.

Only the pool's own members are waited for and delivered; other children
stay for C<wait>, C<waitpid> or another pool. A member that another
pool, or C<waitpid>, has already delivered is delivered again here, so
each pool sees each of its members end once. An inert member, one
inherited from a parent process or copied into another thread, is
removed without being delivered.

Each pass collects the members that have ended, removes them all from
the pool, and then runs the callbacks for each in turn: the member's own
C<callback> from L</fork_sub>, the first time it is delivered anywhere,
then the C<callback> given here. Both are called as
C<< $callback->($child, \%wait_args) >>, where C<%wait_args> holds the
arguments given to C<wait_for_children> and C<pool>, the pool itself, so
a callback can start more children into it. Members a callback adds are
waited for from the next pass. If a callback dies, the other members of
the pass are still delivered; then C<wait_for_children> dies with the
first exception, after warning with any others.

Between passes it sleeps until a member may have ended. On Linux it
polls the members' pidfds, which needs no signal handler. Elsewhere it
installs a C<SIGCHLD> handler only while it sleeps, which calls any
handler installed before it, and looks again at least every second.

The wait arguments are:

=over 4

=item once

Make one pass, without sleeping, and return. This lets a caller that has
its own loop deliver whatever has ended.

=item timeout

=item deadline

Return once C<timeout> seconds have passed, or once the time, in seconds
since the epoch, reaches C<deadline>, even if members are still running.
They stay in the pool.

=item child_timeout

Send C<TERM> to a member still running this many seconds after it
started, as its L</started> time gives it.

On Windows, where a child is a pseudo-process, it sends C<KILL> instead:
C<TERM> sent to a pseudo-process ends the whole process, the parent
included. See L<perlfork>.

=item kill_after

With C<child_timeout>, send C<KILL> to a member still running this many
seconds after C<TERM> was due. Without it, only C<TERM> is sent.
It has no effect on Windows, where C<child_timeout> already sends
C<KILL>.

=item callback

A code reference called for each member delivered.

=item all

A true value, with C<undef> for the pool, to wait for every child of
this interpreter. It is an error, C<ERROR_FORK_OPTION_INVALID>, with a
pool.

=back

The signals are sent with L</kill>, so a member known to have ended is
never signalled. They are sent while C<wait_for_children> runs, so with
C<once> they go out on the first pass after they fall due. Errors in the
arguments are reported as for L</fork_sub>.

=head1 CONSTANTS

=head2 EXIT_CHILD_HOOK_FAILED

The exit status of a child whose C<child> hook died: 120. It is distinct
from C<die>'s usual 255, the shell's 126, 127 and 128 plus a signal
number, C<timeout>'s 124, C<git bisect>'s 125, and the F<sysexits.h>
codes 64 to 78. C<die> can exit with any C<errno> value, and 120 is
C<EISNAM> on Linux, which no current system call returns.

=head2 EXIT_SUB_FAILED

The exit status of a L</fork_sub> child whose body died: 121, chosen for
the same reasons as C<EXIT_CHILD_HOOK_FAILED> and distinct from it.

=head1 XPerl::Fork::Process

The objects that describe children. The interpreter creates them, and
they have no constructor. Each accessor takes no arguments:

=over 4

=item pid

The child's process ID.

=item kind

How the child was created: C<fork>, C<pipe> for a piped open with no
command, C<command_pipe> for one with a command, C<system>,
C<backticks>, or C<fork_for_exec>. It is C<unknown> for an object
C<wait> or C<waitpid> made for a child the interpreter did not create.

=item started

When the child was created, in seconds since the epoch, with a
fractional part where the system provides one. C<undef> if the
interpreter did not create the child.

=item exited

True once the interpreter knows how the child ended: it was reaped, its
status was reported, or its status was found lost.

=item has_status

True if the child has ended and its exit status is known.

=item status

The raw wait status, as C<$?> would hold it, or C<undef> while the child
runs. If the status was lost it dies with C<ERROR_FORK_STATUS_LOST>,
naming the cause.

=item lost_by

Why the status is unknown, or C<undef> if it is not: C<ignored> if the
C<SIGCHLD> disposition discarded it, C<foreign> if something else reaped
the child, or C<unknown> if the disposition changed while the child ran,
so either could be true.

=item state

What became of the child, as one word: C<running> until the interpreter
knows how it ended, then C<exited> if it ended by calling C<exit> or
returning from C<main>, C<signalled> if a signal ended it, or C<lost> if
its status was lost. Unlike C<status>, it never dies.

=item exit_code

The child's exit code, C<< $status >> 8 >> as with C<$?>, if it exited.
C<undef> while it runs or if a signal ended it. Dies as C<status> does
if the status was lost.

=item signal

The number of the signal that ended the child, or C<undef> while it runs
or if it exited. Dies as C<status> does if the status was lost.

=item core_dumped

True if a signal ended the child and it left a core dump. Dies as
C<status> does if the status was lost.

=item args

The caller's data the child was started with, or C<undef>.

=item TO_JSON

The PID, for JSON encoders with C<convert_blessed>, so that an object
encodes as the PID it stands for.

=item delivered

True once the status has been handed to a waiter: a wait that collected
the child, a C<wait> answered from the record, C<close>, C<system>, or
L</reap> in list context.

=item pgid

The child's process group, as read when the child was created or last
reaped, or C<undef> if it could not be read.

=item has_pidfd

True while the record holds a pidfd for the child.

=item hook_failures

The exception collecting what the C<parent> hooks threw at the child's
fork, or C<undef>.

=item exit_hook_failures

The exception collecting what the exit hooks threw for the child, or
C<undef>.

=item generation

The fork generation of the process that created the child. It changes in
each new child process.

=item is_current

False if the object is inert: it was inherited from the parent process
or copied into another thread.

=back

The objects also have these methods:

=over 4

=item kill

    $child->kill;            # TERM
    $child->kill('HUP');
    $child->kill(9);

Sends a signal, by name or number, to the child, and returns true if it
was sent. Once the interpreter knows the child has ended, its PID may
belong to another process, so the signal is refused: C<kill> returns
false with C<$!> set to C<ESRCH>, as it does for an inert object. On
Linux, while the record holds a pidfd, the signal is sent through it and
reaches no other process. An unknown signal name dies as it does for the
built-in C<kill>.

On Windows the child is a pseudo-process. As with the built-in C<kill>,
C<TERM> sent to one ends the whole process, the parent included, so use
C<KILL> there. See L<perlfork>.
C<KILL> ends the child at once with exit code 9, and since Windows then
forgets the child, C<kill> records that status itself for the next wait
to deliver.

=item wait

    my $child = $child->wait;

Waits for this child only, blocking, and returns the object once the
child has ended, with C<$?> and C<${^CHILD_ERROR_NATIVE}> set as
C<waitpid> sets them and the status counted as delivered. If the status
was lost, C<$?> is -1. If the child had already ended, it returns at
once. An inert object returns C<undef> with C<$!> set to C<ECHILD>.

=item try_wait

    if ($child->try_wait) { ... }

As C<wait>, without blocking: returns C<undef> while the child runs.
To await a child from async code, see
L<XPerl::Async::IO::Process/WAITING FOR A FORKED CHILD>.

=item on_exit

    $child->on_exit(sub { my ($child) = @_; ... });

Adds a callback that runs once, with the object as its argument, when
the interpreter learns how the child ended. It runs where the exit hooks
run, after them, and failures are reported as theirs are, as described
under L</Exit hooks>. Callbacks run in the order they were added. If the
child has already ended, the callback runs before C<on_exit> returns.
Unlike the exit hooks, callbacks run for children of every kind. A
callback that is not a code reference dies with
C<ERROR_FORK_CALLBACK_NOT_CODE>; for an inert object nothing is added
and C<on_exit> returns false.

=item result

    my $child = XPerl::Fork::fork_sub(\@pool,
        sub { return \%summary }, result => 1);
    XPerl::Fork::wait_for_children(\@pool);
    my $summary = $child->result;

Returns what the body of a C<fork_sub> child started with the C<result>
option returned: the list in list context, its first value in scalar
context. The first call after the child has ended reads the result and
closes its file; later calls return the same values. Before the child
has ended, and for a child that did not exit with 0, it returns an
empty list, or C<undef> in scalar context. So does a body that ended by
calling C<exit>, since it never returned.

=back

An object reads as its child's PID, as a number and as a string, so it
can be compared with C<==>, used as a hash key or formatted with C<%d>
as the PID can. C<kill> and C<syscall> take one in place of a PID.
Anything that tells references apart, such as C<ref>, or that refuses
objects, such as a JSON encoder without C<convert_blessed>, sees the
object; C<< 0+$child >> or C<< $child->pid >> gives the plain number.

The class is minimal by design and will grow. Do not rely on the objects
being scalars of any particular kind. A copy made without the
interpreter's help, as L<Storable> makes, still reads as the PID, but
its accessors die with C<ERROR_FORK_NOT_A_PROCESS>.

=head1 THREADS AND WINDOWS

A new thread gets a copy of the C<at_fork> registrations, and a guard
copied into the thread deregisters the thread's copy.

On Windows C<fork> is emulated by cloning the interpreter into a new
thread, the pseudo-process. The C<prepare> and C<parent> hooks run in
the parent as usual. The pseudo-process starts at the statement after
C<fork> rather than returning from it, and its C<child> hooks run there,
before that statement. C<CLONE> methods have already run by then, so
C<CLONE> precedes C<FORK_CHILD>.

Where a real child would end with C<_exit()>, such as when a C<child>
hook dies or calls C<exit>, the pseudo-process ends its own thread at
once instead. No C<END> block, destructor or other Perl code runs. Its
descriptors are closed, so that pipes to the parent see end of file, the
parent's C<waitpid> gets the exit status, and the memory its interpreter
allocated is released wholesale. Memory shared between interpreters and
resources held by extensions outside Perl's memory are not released.
Unlike a real process's children, its own pseudo-processes keep running.

The parent keeps a record of each pseudo-process, and the pseudo-process
starts with no records of its own, as a forked child does. No pidfd is
taken, and lost statuses are not probed for.

=head1 SEE ALSO

L<perlfunc/fork>, L<perlfork>

=cut
