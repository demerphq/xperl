package XPerl::Async::IO::WorkerService;
use v5.40;
use feature qw(async defer);
no warnings qw(experimental::builtin experimental::defer);
use builtin qw(refaddr weaken);
use XPerl::Async::IO ();
use XPerl::Task ();
use Errno qw(EAGAIN);
my %services;
sub CLONE { %services = () }

sub get ($class, $kind) {
    require XPerl::Async::IO::Worker;
    die XPerl::Async::IO::_error('worker', 'This native service is unavailable')
        unless XPerl::Async::IO::Worker::_available($kind);
    my $context = XPerl::Async::IO::Worker::_context_id();
    die XPerl::Async::IO::_error('worker', 'The worker context has not been cloned') unless $context;
    my $owner = "$$:$context";
    my $service = $services{$kind};
    if (!$service || $service->{owner} ne $owner) {
        # Disk and DNS work run on libuv's thread pool when the UV
        # extension is loaded before the native service starts. Otherwise
        # the service uses its own thread.
        _load_pool();
        $service = $services{$kind} = bless {
            kind => $kind, owner => $owner, requests => {}, spaces => {},
            space_queue => [], space_skips => 0,
        }, $class;
    }
    return $service;
}

sub _load_pool () {
    state $built = do {
        require Config;
        " $Config::Config{extensions} " =~ m{ XPerl/Async/IO/UV };
    };
    return unless $built && !$INC{'XPerl/Async/IO/UV.pm'};
    # A failed load leaves the services on their own threads, as on
    # systems without the backend.
    local $@;
    eval { require XPerl::Async::IO::UV; 1 };
    return;
}

sub _notify ($self) {
    return $self->{notification} if $self->{notification};
    my $fd = XPerl::Async::IO::Worker::_notification_fd($self->{kind});
    die XPerl::Async::IO::_os_error('native worker', XPerl::Async::IO::_errno()) if $fd < 0;
    # The Perl handle owns a duplicate. Its destruction cannot close the
    # service's read end while a native worker is publishing a completion.
    open my $handle, '<&', $fd or die XPerl::Async::IO::_os_error('worker notification', XPerl::Async::IO::_errno());
    binmode($handle, ':raw') or die XPerl::Async::IO::_os_error('worker notification', XPerl::Async::IO::_errno());
    $self->{notification} = $handle;
    return $self->{notification};
}

sub _start_pump ($self) {
    return if $self->{pump} && !$self->{pump}->completed && !$self->{pump}->failed;
    $self->{pump} = $self->_pump();
    weaken($self->{pump});
}

async sub _pump ($self) {
    my $ok = eval {
        while (keys %{$self->{requests}}) {
            my $rows = XPerl::Async::IO::Worker::_take($self->{kind});
            die XPerl::Async::IO::_os_error('worker results', XPerl::Async::IO::_errno()) unless defined $rows;
            for my $row (@$rows) {
                my $request = delete $self->{requests}{$row->[0]};
                next unless $request;
                my $future = $request->{future};
                next if $future->completed || $future->failed;
                if ($row->[2] || $row->[6]) {
                    my $error;
                    my $formatted = eval {
                        $error = $row->[6]
                            ? XPerl::Async::IO::DNS::_resolver_error($row->[6], $row->[2])
                            : XPerl::Async::IO::_os_error($request->{operation}, $row->[2], $row->[5]);
                        1;
                    };
                    # Formatting is Perl code. Its exception must finish this
                    # request too, without losing other collected results.
                    $error = ${^ERROR_OBJ} // $@ unless $formatted;
                    XPerl::Task::_finish($future, 3, $error);
                }
                else {
                    XPerl::Task::_finish($future, 2, $row);
                }
            }
            if (@$rows) {
                # One collected request wakes one queued producer. Waking
                # everybody would repeatedly retry a full native queue.
                $self->_wake_producers(scalar @$rows);
            }
            last unless keys %{$self->{requests}};
            await XPerl::Async::IO->_readable($self->_notify());
        }
        1;
    };
    if (!$ok) {
        my $error = ${^ERROR_OBJ} // $@;
        for my $id (keys %{$self->{requests}}) {
            XPerl::Async::IO::Worker::_cancel($id, $self->{kind});
            my $future = $self->{requests}{$id}{future};
            XPerl::Task::_finish($future, 3, $error) unless $future->completed || $future->failed;
        }
        my @waiting = values %{$self->{spaces}};
        %{$self->{spaces}} = ();
        @{$self->{space_queue}} = ();
        $self->{space_skips} = 0;
        for my $space (@waiting) {
            XPerl::Task::_finish($space, 3, $error) unless $space->completed || $space->failed;
        }
        die $error;
    }
    return;
}

sub _wake_producers ($self, $credits) {
    while ($credits && @{$self->{space_queue}}) {
        my $key = shift @{$self->{space_queue}};
        my $space = delete $self->{spaces}{$key};
        if (!$space) { --$self->{space_skips}; next }
        next if $space->completed || $space->failed;
        --$credits;
        XPerl::Task::_finish($space, 2, undef);
    }
}

sub _wait_space ($self, $deadline, $label, $retry) {
    my $space = XPerl::Task::_pending($deadline,
        XPerl::Async::IO::_timeout_error($label, undef, 'Native I/O timed out'));
    my $key = refaddr($space);
    $self->{spaces}{$key} = $space;
    push @{$self->{space_queue}}, $key;
    defer {
        # A wakeup permits a retry. If this producer never gets to submit,
        # its caller must pass that opportunity to another waiting producer.
        $retry->[0] = 1 if $space->completed;
        if (delete $self->{spaces}{$key}) {
            ++$self->{space_skips};
            if ($self->{space_skips} > 128 && $self->{space_skips} > @{$self->{space_queue}} / 2) {
                @{$self->{space_queue}} = grep { exists $self->{spaces}{$_} } @{$self->{space_queue}};
                $self->{space_skips} = 0;
            }
        }
        $space->cancel unless $space->completed || $space->failed;
    }
    $self->_start_pump();
    await $space;
}

# Native work starts later than task creation. Check expiry before submission
# so a queued task cannot begin new work after its deadline.
sub _remaining ($self, $deadline, $label) {
    return -1 unless defined $deadline;
    my $remaining = $deadline - XPerl::Task::_now();
    die XPerl::Async::IO::_timeout_error($label, undef, 'Native I/O timed out') if $remaining <= 0;
    return $remaining;
}

async sub request ($self, $label, $deadline, $submit, @arguments) {
    my $retry = [0];
    defer { $self->_wake_producers(1) if $retry->[0] }
    $self->_remaining($deadline, $label);
    $self->_notify();
    my $id;
    while (!defined $id) {
        my $remaining = $self->_remaining($deadline, $label);
        $id = $submit->(@arguments, $remaining);
        if (defined $id) { $retry->[0] = 0; last }
        my $error = XPerl::Async::IO::_errno();
        die XPerl::Async::IO::_os_error($label, $error) unless $error == EAGAIN;
        $retry->[0] = 0;
        $self->_wait_space($deadline, $label, $retry);
    }
    my $future = XPerl::Task::_pending($deadline,
        XPerl::Async::IO::_timeout_error($label, undef, 'Native I/O timed out'));
    $self->{requests}{$id} = {future => $future, operation => $label};
    # Cancellation finishes the task promptly. The native request keeps its
    # own descriptors and buffers until physical completion or service exit.
    defer { XPerl::Async::IO::Worker::_cancel($id, $self->{kind}) if exists $self->{requests}{$id} }
    $self->_start_pump();
    my $row = await $future;
    return $row;
}

1;

=head1 NAME

XPerl::Async::IO::WorkerService - private task adapter for native completions

=head1 DESCRIPTION

This adapter shares task ownership, backpressure and completion delivery
between L<XPerl::Async::IO::Disk> and L<XPerl::Async::IO::DNS>. The native operations live
in L<XPerl::Async::IO::Worker>.

This documentation is for debugging. Direct use is unsupported. The
interface is unstable and has no backward-compatibility guarantees.

C<get> selects the service for the current process, native interpreter
context and operation kind. C<request> submits work, waits for capacity
when needed, and waits for its result. A task pump collects native results
and completes the corresponding logical requests. The notification handle
owns a duplicate, so releasing it cannot close the native worker's pipe.

Getting a service loads L<XPerl::Async::IO::UV> when it is built, so that
disk and DNS work run on libuv's thread pool.

Cancellation ends the logical wait. Native descriptors and buffers remain
owned by the worker until physical completion and retirement. The adapter's
service cache is cleared when an interpreter is cloned.

=cut
