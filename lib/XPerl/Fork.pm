package XPerl::Fork;

# The functions documented here are built into the interpreter and are
# available without loading this module. Loading it only sets $VERSION.

our $VERSION = '0.01';

1;

__END__

=head1 NAME

XPerl::Fork - hooks around fork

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

=head1 FUNCTIONS

=head2 at_fork

    my $guard = XPerl::Fork::at_fork(prepare => $code, parent => $code,
                                     child => $code);

Registers hooks. Each key is optional, and an undefined value registers
nothing for that kind. It returns an C<XPerl::Fork::Hook> guard object;
when the guard is destroyed, the hooks are deregistered. Called in void
context, where nothing could hold the guard, the hooks stay registered
for the life of the interpreter.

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

=head1 CONSTANTS

=head2 EXIT_CHILD_HOOK_FAILED

The exit status of a child whose C<child> hook died: 120. It is distinct
from C<die>'s usual 255, the shell's 126, 127 and 128 plus a signal
number, C<timeout>'s 124, C<git bisect>'s 125, and the F<sysexits.h>
codes 64 to 78. C<die> can exit with any C<errno> value, and 120 is
C<EISNAM> on Linux, which no current system call returns.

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

=head1 SEE ALSO

L<perlfunc/fork>, L<perlfork>

=cut
