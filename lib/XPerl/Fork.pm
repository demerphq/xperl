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
with a command, whose child runs another program straight away.

There are three kinds of hook:

=over 4

=item prepare

Runs in the parent before the fork. A C<prepare> hook that dies abandons
the fork: no child is created, and the hook's exception propagates from
C<fork> once the fork has been unwound, as described under
L</Abandoned forks>.

=item parent

Runs in the parent after the fork, with the child's PID as its argument.
A C<parent> hook that dies does not stop the other C<parent> hooks, and
does not make the fork fail: C<fork> still returns the child's PID, so
code that retries a failed fork never mistakes a live child for a failed
one. Each failure is reported as a warning in the C<misc> category, which
is on by default, once all the C<parent> hooks have run:

    Fork parent hook My::Pool::FORK_PARENT failed after fork created
    child process 4242: ...

=item child

Runs in the child after the fork, before C<fork> returns there. If a
C<child> hook dies, the child reports the exception, wrapped in an
C<ERROR_FORK_CHILD_HOOK_FAILED> diagnostic that names the hook, and exits
at once with status C<XPerl::Fork::EXIT_CHILD_HOOK_FAILED>. C<fork> never
returns in that child, and its C<END> blocks and object destructors do
not run, because they belong to the parent. If a C<child> hook calls
C<exit>, the child also ends at once with the status it asked for, again
without C<END> blocks or destructors.

=back

Hooks cannot leave the call by control flow. C<last>, C<next>, C<redo> or
C<goto> naming a label outside the hook fails with the usual "Label not
found" or "Can't find label" error, which is then handled as the hook
dying.

Hooks run with C<$@> localized, and C<$!> is preserved around every
hook.

=head2 Abandoned forks

Each fork takes one snapshot of the hooks before the first C<prepare>
hook runs, and uses it for all three kinds, so a hook registered or
deregistered by another hook takes part from the next fork.

A fork is abandoned when a C<prepare> hook dies, when the fork itself
fails, or when the setup around it fails, such as creating the pipe for
a piped open. The C<parent> hooks then run with C<undef> as their
argument, so they can undo what the C<prepare> hooks did, as with
C<pthread_atfork> in the GNU C library. Only registrations that finished
preparing take part: a package or C<at_fork> registration whose
C<prepare> hook died, or had not run yet, is left out. A registration
without a C<prepare> hook counts as prepared. A C<parent> hook that dies
while a fork is abandoned is reported as a warning, and the fork's own
error still propagates.

=head2 Package subs

A package that defines a sub named C<FORK_PREPARE>, C<FORK_PARENT> or
C<FORK_CHILD> has it called at every fork. The subs are found by name in
the package that defines them and called as plain subs, not methods:
there is no inheritance, so a subclass does not run its parent's hook a
second time. A sub defined at run time, by C<eval> or glob assignment,
takes part from then on, and one that has been undefined or whose package
has been deleted is skipped. A sub aliased into several packages runs once,
and a glob that only caches an inherited method, as calling
C<< Derived->FORK_CHILD >> leaves behind, is not a hook. Install hooks by
defining subs or assigning to globs; an entry stored straight into a stash
with other means may be missed.

=head2 Order

Package subs count as registered before every C<at_fork> registration,
in the order their packages first created a glob of that name. That is
normally when the module defining the sub was compiled, but any earlier
mention of the name, even a lookup, creates the glob. C<at_fork>
registrations follow in the order they were made.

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

On Windows, C<fork> is emulated by cloning the interpreter into a new
thread, which runs C<CLONE>. The C<prepare> hooks run before the clone,
the C<parent> hooks in the parent after it, and the C<child> hooks in the
new pseudo-process before it continues. The child takes its own snapshot
of the hooks, from its copy of the interpreter. A child that must end does so
with C<exit> rather than C<_exit>, which would end the whole process.
This path is untested.

=head1 SEE ALSO

L<perlfunc/fork>, L<perlfork>

=cut
