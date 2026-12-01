package XPerl::Task::CancellationSource;

use v5.40;
use XPerl::Task ();
require XPerl::Task::CancellationToken;

our $VERSION = '0.01';

sub new ($class) {
    my ($task, $resolver) = XPerl::Task->deferred;
    my $token = bless {task => $task}, 'XPerl::Task::CancellationToken';
    return bless {resolver => $resolver, token => $token}, $class;
}

sub token ($self) {
    return $self->{token};
}

sub request ($self, $reason = undef) {
    my $accepted = $self->{resolver}->resolve($reason);
    return 0 unless $accepted;
    return $self->{token}->requested;
}

sub CLONE_SKIP { return 1 }

1;

__END__

=head1 NAME

XPerl::Task::CancellationSource - request cooperative cancellation

=head1 SYNOPSIS

    use async;
    use XPerl::Task::CancellationSource;

    my $source = XPerl::Task::CancellationSource->new;
    my $token = $source->token;

    my $worker = async sub () {
        while (!$token->requested) {
            await XPerl::Task->delay(0.01);
        }

        return 'stopped';
    };

    my $requester = async sub () {
        await XPerl::Task->delay(0.1);
        $source->request('no longer needed');
    };

    my $root = async sub () {
        my $work = $worker->();
        my $request = $requester->();
        await $request;
        return await $work;
    };

    my $acknowledgement = run($root->());

=head1 DESCRIPTION

This experimental API separates a cancellation request from the work that
may respond to it. A source publishes one request through a deferred task.
The token lets consumers inspect the request or await it. The request does
not stop a task, interrupt an operation or guarantee that a worker will
finish. A worker decides where to check the token and how to clean up. Its
execution task's terminal result tells the caller when it finished. A worker
that must affirm it handled the request should return that acknowledgement
explicitly.

C<new> creates a source and its token. C<token> returns the same read-only
token each time. C<request($reason)> returns true when it publishes the
first reason. Later calls return false and leave the first reason unchanged.
If this publication settles the task as failed, C<request> propagates the
failure. If the task was already terminal, C<request> returns false. The
reason can be any scalar, including C<undef> or a reference. Its reference
identity is retained. Use C<requested> to distinguish a pending request
from a request whose reason is C<undef>.

Keep the source alive for as long as a request may be made. The source owns
the deferred task's resolver. If the last source reference is dropped while
the result is pending, the existing task abandonment failure is published.
A token whose result fails propagates that same task failure from
C<requested>, C<reason> and C<wait_task>.

C<wait_task> returns a new observer task on every call. Each successful
observer resolves to the token, which identifies the request branch when
used with C<XPerl::Task-E<gt>race>. Read the reason through the token. Cancelling
one observer does not cancel the shared request or another observer.

The default driver cancels unfinished tasks registered in its run. If the
shared deferred result is registered in a run that ends before a request,
the result becomes cancelled and a retained source cannot revive it.
Observers also follow the driver's normal run ownership and teardown rules.
Create a source outside a run if its request must outlive a particular run,
and keep its pending result out of that run until it is needed.

This API is experimental and may change.
Sources and their tokens belong to the interpreter that created them and
cannot be transferred between interpreters.

=head1 SEE ALSO

L<XPerl::Task>, L<XPerl::Task::CancellationToken>

=cut
