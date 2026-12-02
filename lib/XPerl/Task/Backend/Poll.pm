package XPerl::Task::Backend::Poll;
use v5.40;
use IO::Poll qw(POLLIN POLLOUT POLLHUP POLLERR POLLNVAL);
use XPerl::Task ();

sub new ($class) { return bless {}, $class }
sub CLONE_SKIP { return 1 }

sub watch ($self, $token, $handle, $interest) {
    my $mask = 0;
    $mask |= POLLIN  if $interest & XPerl::Task::_READ;
    $mask |= POLLOUT if $interest & XPerl::Task::_WRITE;
    $self->{$token} = [$handle, $mask];
}

sub release ($self, $token, $reason) { delete $self->{$token}; return }
sub close ($self) { %$self = (); return }

sub wait ($self, $timeout) {
    my $poll = IO::Poll->new;
    my %watching = %$self;
    for my $watch (values %watching) {
        my ($handle, $mask) = @$watch;
        $poll->mask($handle, ($poll->mask($handle) // 0) | $mask);
    }
    return [] unless $poll->handles;
    # IO::Poll converts seconds to signed milliseconds. Round up short
    # waits so the driver can sleep until a timer expires.
    if (defined $timeout && $timeout > 0) {
        $timeout = 2_147_483 if $timeout > 2_147_483;
        my $milliseconds = int($timeout * 1000);
        ++$milliseconds if $milliseconds < $timeout * 1000;
        $timeout = $milliseconds / 1000;
    }
    my $result = $poll->poll($timeout);
    return undef if $result < 0;
    return [] unless $result;
    my @events;
    for my $token (keys %watching) {
        my ($handle, $mask) = @{$watching{$token}};
        # EOF and errors wake the operation so it can retry its syscall.
        push @events, [$token, 'ready']
            if $poll->events($handle) & ($mask | POLLHUP | POLLERR | POLLNVAL);
    }
    return \@events;
}

1;

=head1 NAME

XPerl::Task::Backend::Poll - readiness fallback for the task driver

=head1 DESCRIPTION

This backend implements the task driver's readiness contract with
L<IO::Poll>. It is the fallback where the native libuv service is
unavailable or cannot safely be used in the current context.

This documentation is for debugging. Direct use is unsupported. The
interface is unstable and has no backward-compatibility guarantees.

C<watch> records a handle and read or write interest under a run token.
C<wait> snapshots those registrations and returns readiness records. The
driver checks that each token still belongs to a live operation before
delivering it. C<release> removes a registration, and C<close> clears the
run's registrations. Handles remain owned by their callers.

This backend provides readiness notification. Native completion operations
are handled by other providers. Application code uses L<XPerl::Async::IO> and
L<XPerl::Task> without choosing a backend.

=cut
