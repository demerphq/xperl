package XPerl::Task::Resolver;

use v5.40;
use XPerl::Task ();

our $VERSION = '0.01';

sub resolve ($self, $value = undef) {
    return _publish($self, 2, $value);
}

sub reject ($self, $exception) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_EXCEPTION_REQUIRED')
        unless defined $exception;
    return _publish($self, 3, $exception);
}

sub CLONE_SKIP { return 1 }

1;

__END__

=head1 NAME

XPerl::Task::Resolver - settle a library-produced task result

=head1 SYNOPSIS

    my ($finished, $producer) = XPerl::Task->deferred;
    # Give $finished to observers. Keep $producer until work finishes.
    $producer->resolve($value);
    # Or: $producer->reject($exception);

=head1 DESCRIPTION

This experimental interface lets a library publish a result without
exposing scheduler state. Create a task and its resolver together through
C<XPerl::Task-E<gt>deferred>. A resolver has no independent constructor.

C<resolve($value)> completes the task, defaulting to undef.
C<reject($exception)> fails it. Rejection requires a defined exception and
preserves its identity, including user-thrown references. Use the existing
XPerl exception framework when defining library errors.

Each method returns true for the first settlement and false after the task
has completed, failed or been cancelled. Settlement queues waiting tasks
for the scheduler. It never resumes their Perl bodies inside the producer's
call. Settlement alone cannot drive an event loop or wake another thread.

Keep the resolver alive until the producer finishes. Its last reference
owns responsibility for publishing a result. Dropping it while the task is
pending fails the task with C<ERROR_ASYNC_TASK_ABANDONED>. This is distinct
from C<ERROR_ASYNC_TASK_CANCELLED>, which comes from cancelling the task.
No result is published during global interpreter destruction.

The task does not retain its resolver. The resolver releases its task after
settlement or after observing that the task was cancelled. Keeping a spent
resolver therefore does not keep the result alive.

The default driver cancels unfinished tasks registered in its run. A
resolver retained beyond that run cannot revive its cancelled task. A task
created outside a run is registered when awaited, and may be settled before
it is first driven. Nested driver calls and cross-interpreter use are not
supported.

Cancelling an observer does not cancel a shared source task. A queue can use
a deferred task as a notification: publish availability, then let a resumed
receiver claim an item. Do not remove the item merely to notify a receiver,
since it may be cancelled before it resumes.

=head1 SEE ALSO

L<XPerl::Task>

=cut
