package XPerl::Task::CancellationToken;

use v5.40;
use feature qw(async);
no warnings qw(experimental::defer);

our $VERSION = '0.01';

sub requested ($self) {
    my $state = $self->{task}->state;
    return 0 if $state eq 'pending' || $state eq 'waiting';
    $self->{task}->result if $state eq 'failed';
    return 1;
}

sub reason ($self) {
    my $state = $self->{task}->state;
    return undef if $state eq 'pending' || $state eq 'waiting';
    return $self->{task}->result;
}

sub wait_task ($self) {
    return _wait_for_request($self);
}

sub CLONE_SKIP { return 1 }

async sub _wait_for_request ($self) {
    await $self->{task};
    return $self;
}

1;

__END__

=head1 NAME

XPerl::Task::CancellationToken - observe a cooperative cancellation request

=head1 DESCRIPTION

This experimental read-only token is created by
L<XPerl::Task::CancellationSource>. C<requested> returns false while its
request is pending and true after the request is published. C<reason>
returns C<undef> while pending, or the published reason after a request.
Since a requested reason may itself be C<undef>, check C<requested> to
distinguish those states. If the underlying task fails, both methods
propagate its existing exception.

C<wait_task> returns a new ordinary observer task each time. When the
request arrives, the observer resolves to this token. The result is a token
rather than a reason so a race can identify which branch completed even
when a work result equals the reason. The reason remains available through
C<reason>. The caller owns each observer. C<XPerl::Task-E<gt>race> borrows its
input tasks and does not cancel a losing observer. Reuse one wait task across
races in a worker scope, then cancel it when that scope exits:

    my $stop = $token->wait_task;
    defer {
        $stop->cancel unless $stop->completed || $stop->failed;
    }

    my $winner = await XPerl::Task->race($work, $stop);

If the work result wins and another race follows in this scope, reuse C<$stop>
in that race. Cancelling an observer leaves the shared request and other
observers usable.

The token does not retain its source. If the source is dropped while the
request is pending, the deferred resolver publishes the existing abandoned
task failure. A run that takes ownership of the pending result may cancel it
at teardown according to the normal L<XPerl::Task> rules.

This API is experimental and may change.
Tokens belong to the interpreter that created them and cannot be transferred
between interpreters.

=head1 SEE ALSO

L<XPerl::Task>, L<XPerl::Task::CancellationSource>

=cut
