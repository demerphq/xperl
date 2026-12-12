package XPerl::Task::CleanupScope;

use v5.40;
use feature qw(async defer);
use builtin qw(reftype);
no warnings qw(experimental::defer experimental::builtin);
use XPerl::Task::Group ();
use XPerl::Exception ();

our $VERSION = '0.01';

sub start ($class, $body, @options) {
    XPerl::Task::Group::_run_context();
    _callback($body);
    die XPerl::Exception->_from_code('ERROR_ASYNC_SCOPE_OPTION') if @options % 2;
    my %options = @options;
    die XPerl::Exception->_from_code('ERROR_ASYNC_SCOPE_OPTION')
        if grep { $_ ne 'cleanup_timeout' && $_ ne 'args' } keys %options;
    my $args = $options{args} // [];
    die XPerl::Exception->_from_code('ERROR_ASYNC_SCOPE_OPTION') unless ref($args) eq 'ARRAY';
    my $timeout = exists $options{cleanup_timeout}
        ? XPerl::Task::_timeout_duration($options{cleanup_timeout}) : undef;
    my $self = bless {
        phase => 'body', cleanups => [], cleanup_failures => [], owned_reports => [],
        cleanup_timeout => $timeout,
    }, $class;
    $self->{group} = XPerl::Task::Group->start(sub {
        return _execute($self, $body, $args);
    });
    return $self;
}

sub _callback ($callback) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_SCOPE_CALLBACK')
        unless ref($callback) && (reftype($callback) // '') eq 'CODE';
}

sub defer_async ($self, $callback, @args) {
    _callback($callback);
    my $data = XPerl::Task::_get_group($self->{group}{task});
    die XPerl::Exception->_from_code('ERROR_ASYNC_SCOPE_CLOSED')
        unless $self->{phase} eq 'body' && $data && !$data->{failed};
    push @{$self->{cleanups}}, [$callback, \@args];
    return;
}

sub spawn ($self, $callback, @args) {
    return _body_group($self)->spawn($callback, @args);
}

sub spawn_task ($self, $factory, @args) {
    return _body_group($self)->spawn_task($factory, @args);
}

sub subgroup ($self, $callback, @args) {
    return _body_group($self)->subgroup($callback, @args);
}

sub _body_group ($self) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_SCOPE_CLOSED')
        unless $self->{phase} eq 'body' && $self->{body_group};
    return $self->{body_group};
}

sub join ($self) { return $self->{group}->join }
sub token ($self) { return $self->{group}->token }
sub stop ($self, $reason = undef) { return $self->{group}->stop($reason) }
sub completed ($self) { return $self->{group}->completed }
sub failed ($self) { return $self->{group}->failed }
sub cleanup_failures ($self) {
    return [@{$self->{cleanup_failures}},
        (map { @{$_->{cleanup_failures}} } @{$self->{owned_reports}}),
        @{$self->{group}->cleanup_failures}];
}

sub request_cancel ($self, $reason = undef) {
    my $accepted = $self->{group}->request_cancel($reason);
    if (my $body = $self->{body_group}) {
        $body->request_cancel($self->token->reason);
    }
    return $accepted;
}

sub shutdown ($self, $grace, $reason = undef) {
    XPerl::Task::_timeout_duration($grace);
    $reason //= XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    $self->request_cancel($reason);
    return $self->{group}->shutdown($grace, $reason);
}

sub _execute ($self, $body, $args) {
    defer {
        $self->{phase} = 'closed';
        delete $self->{body_group};
        $self->{cleanups} = [];
    }
    my $owned = [];
    defer { _retire_work($owned) }
    defer { _retire_work($owned) }
    my $group = XPerl::Task::_with_registration_owner($owned, sub {
        return XPerl::Task::Group->start(sub { return scalar $body->($self, @$args) });
    });
    push @{$self->{owned_reports}}, $group->{report};
    $self->{body_group} = $group;
    $group->request_cancel($self->token->reason) if $self->token->requested;
    my $primary;
    my $join = XPerl::Task::_with_registration_owner($owned, sub { return $group->join });
    try { await $join }
    catch ($cause, $exception) { $primary = $exception }
    $self->{phase} = 'cleanup';
    delete $self->{body_group};
    while (my $cleanup = pop @{$self->{cleanups}}) {
        my $failure;
        try { $failure = _cleanup($self, $cleanup, $group->{task}) }
        catch ($cause, $exception) { $failure = $exception }
        if ($failure) {
            push @{$self->{cleanup_failures}}, $failure;
            $primary //= $failure;
        }
    }
    XPerl::Task::_propagate($primary) if $primary;
    return $group->{task}->result;
}

sub _cleanup ($self, $entry, $outcome) {
    my $owned = [];
    defer { _retire_work($owned) }
    defer { _retire_work($owned) }
    my ($callback, $args) = @$entry;
    my $group = XPerl::Task::_with_registration_owner($owned, sub {
        return XPerl::Task::Group->start(sub ($cleanup) {
            return scalar $callback->($cleanup, $outcome, @$args);
        });
    });
    push @{$self->{owned_reports}}, $group->{report};
    my $observer = XPerl::Task::_with_registration_owner($owned, sub {
        my $join = $group->join;
        return $join unless defined $self->{cleanup_timeout};
        # After a timeout this join can still fail with the group. The
        # second join below reports that outcome, so this one is detached.
        return $join->detach->with_timeout($self->{cleanup_timeout});
    });
    my $failure;
    try { await $observer }
    catch ($cause, $exception) {
        $failure = $exception;
        unless ($group->completed || $group->failed) {
            $group->stop($exception);
            my $join = XPerl::Task::_with_registration_owner($owned, sub { return $group->join });
            try { await $join } catch ($cause, $ignored) { }
        }
    }
    return $failure;
}

sub _retire_work ($owned) {
    # Let each owner collect cancellation cleanup failures before retiring
    # the individual registrations captured during group construction.
    for my $task (@$owned) {
        XPerl::Task::_retire_private($task) if XPerl::Task::_get_state($task) < 2 && XPerl::Task::_get_group($task);
    }
    XPerl::Task::_retire_owned($owned);
}

sub CLONE_SKIP { return 1 }

1;

__END__

=head1 NAME

XPerl::Task::CleanupScope - await owned cleanup after a task group finishes

=head1 SYNOPSIS

    my $scope = XPerl::Task::CleanupScope->start(sub ($scope) {
        $scope->defer_async(sub ($cleanup, $outcome) {
            my $flush = $cleanup->spawn_task(sub {
                return $writer->finish;
            });
            await $flush;
        });
        return await produce_output();
    }, cleanup_timeout => 1);
    my $result = await $scope->join;

=head1 DESCRIPTION

This experimental scope owns a body group and an ordered cleanup stack.
C<start($body, %options)> requires an active run. The ordinary body callback
receives the scope, followed by the optional C<args> array's values.
C<spawn>, C<spawn_task> and C<subgroup> own body work through
L<XPerl::Task::Group>. The body group's first failure terminates unfinished
body work. Cleanup begins after every body member has finished or unwound.

C<defer_async($callback, @args)> registers a handler while body work is
active. Handlers execute in reverse registration order after normal return
or failure. Each ordinary callback receives its own cleanup group, the
terminal body-outcome task and C<@args>. It can await and create owned work
through that group. The outcome task exposes C<completed>, C<failed> and
C<result>. A failure in one handler does not skip later handlers.

C<cleanup_timeout> optionally limits each handler and its owned group in
seconds, starting when that handler is admitted. On expiry the scope
terminates that cleanup group, joins its unwind and proceeds to the next
handler. Omit the option for no per-handler deadline. As with other task
deadlines, code must yield to the driver for timeout processing.

C<join> returns an independent observer. It resolves to the body's scalar
result after cleanup, or throws the original body failure. If the body
succeeds and cleanup fails, the first cleanup failure becomes primary.
C<cleanup_failures> returns canonical exceptions from handlers and owned
cancellation cleanup without replacing the body failure.

C<token> and C<request_cancel($reason)> provide cooperative cancellation
for body work. A request permits ordinary awaited cleanup. C<shutdown>
applies a grace period to the entire scope, including cleanup. C<stop>,
grace expiry and ending the enclosing run force termination of active owned
work. Forced termination cannot start pending asynchronous handlers or
finish suspended handlers. Use synchronous C<defer> for resources that must
be released during forced unwind. Keep the enclosing root pending by joining
the scope throughout normal or cooperative cleanup.

Each callback owns its execution. Awaiting a task obtained elsewhere borrows
it. Use the callback's group C<spawn_task> with a synchronous factory when
its cancellation must terminate a private asynchronous operation too.
Scopes belong to their creating run and cannot be shared across threads.

=head1 SEE ALSO

L<XPerl::Task::Group>, L<perlasync>

=cut
