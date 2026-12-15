package XPerl::Task::Group;

use v5.40;
use feature qw(async generator defer);
use builtin qw(blessed refaddr reftype);
no warnings qw(experimental::builtin experimental::defer);
use XPerl::Task ();
use XPerl::Task::CancellationSource ();
use XPerl::Exception ();

our $VERSION = '0.01';

sub _callback ($callback) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_GROUP_CALLBACK')
        unless ref($callback) && (reftype($callback) // '') eq 'CODE';
}

sub _run_context ($self = undef) {
    my $scheduler = $XPerl::Task::SCHEDULER;
    die XPerl::Exception->_from_code('ERROR_ASYNC_GROUP_CONTEXT')
        unless $scheduler && !XPerl::Task::_sched_get_closing($scheduler)
            && (!$self || $self->{run_id} == $scheduler->{id});
    return $scheduler;
}

sub start ($class, $callback, @args) {
    return _start($class, $callback, \@args);
}

sub _start ($class, $callback, $args, $parent = undef) {
    my $scheduler = _run_context();
    _callback($callback);
    my $report = {cleanup_failures => []};
    my $task = XPerl::Task::_task_new('XPerl::Task',
        state => 0, queued => 0, waiters => [], external => 1,
        group => {members => {}, remaining => 0, open => 1,
            body_done => 0, body_value => undef, failed => 0, failure => undef,
            report => $report});
    my $self = bless {task => $task, run_id => $scheduler->{id}, report => $report}, $class;
    try {
        my $source = XPerl::Task::CancellationSource->new;
        $self->{source} = XPerl::Task::_get_group($task)->{source} = $source;
        XPerl::Task::_get_group($task)->{cancel_task} = $source->token->{task};
        XPerl::Task::_group_admit($parent, $task, 0) if $parent;
        _inherit_owner($parent, $task) if $parent;
        XPerl::Task::_register($task);
        _spawn($self, $callback, [$self, @$args], 1);
        return $self;
    }
    catch ($cause, $exception) {
        XPerl::Task::_retire_private($task, $exception) if XPerl::Task::_get_state($task) < 2;
        XPerl::Task::_propagate($exception);
    }
}

sub _open ($self) {
    _run_context($self);
    my $data = XPerl::Task::_get_group($self->{task});
    die XPerl::Exception->_from_code('ERROR_ASYNC_GROUP_CLOSED')
        unless $data && $data->{open} && XPerl::Task::_get_state($data->{cancel_task}) < 2;
    return $data;
}

sub spawn ($self, $callback, @args) {
    return _spawn($self, $callback, \@args, 0);
}

sub _spawn ($self, $callback, $args, $body) {
    _open($self);
    _callback($callback);
    my $fiber = gen {
        my ($code, $arguments) = @_;
        return scalar $code->(@$arguments);
    };
    my $member = XPerl::Task::_task_new('XPerl::Task',
        state => 0, queued => 0, waiters => [], fiber => $fiber,
        args => [$callback, $args]);
    try {
        XPerl::Task::_group_admit($self->{task}, $member, $body);
        _inherit_owner($self->{task}, $member);
        XPerl::Task::_register($member);
        return $member;
    }
    catch ($cause, $exception) {
        XPerl::Task::_retire_private($member, $exception) if XPerl::Task::_get_state($member) < 2;
        XPerl::Task::_propagate($exception);
    }
}

sub spawn_task ($self, $factory, @args) {
    _callback($factory);
    return $self->spawn(sub {
        my $owned = [];
        defer { XPerl::Task::_retire_owned($owned) }
        defer { XPerl::Task::_retire_owned($owned) }
        my $source = XPerl::Task::_with_registration_owner($owned,
            sub { $factory->(@args) });
        XPerl::Task::_validate_inputs($source);
        die XPerl::Exception->_from_code('ERROR_ASYNC_GROUP_FACTORY')
            if !$source->completed && !$source->failed
                && !grep { refaddr($_) == refaddr($source) } @$owned;
        return await $source;
    });
}

sub owned_by ($self, $owner) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_OWNER') unless ref $owner;
    _bind_owner($self->{task}, $owner);
    return $self;
}

# A group keeps its first owner, like a task, and so do its members and
# subgroups. Members admitted later take the owner from their group.
sub _bind_owner ($task, $owner) {
    XPerl::Task::_bind_owner($task, $owner);
    my $data = XPerl::Task::_get_group($task) or return;
    _bind_owner($_, $owner) for values %{$data->{members}};
    return;
}

sub _inherit_owner ($group, $task) {
    my $owner = XPerl::Task::_get_owner($group);
    _bind_owner($task, $owner) if defined $owner;
    return;
}

sub subgroup ($self, $callback, @args) {
    _open($self);
    return _start(ref($self), $callback, \@args, $self->{task});
}

sub join ($self) { return _join($self->{task}) }
async sub _join ($task) { return await $task }

sub token ($self) { return $self->{source}->token }

sub request_cancel ($self, $reason = undef) {
    return 0 if XPerl::Task::_get_state($self->{task}) >= 2;
    _run_context($self);
    return _request($self->{task}, $reason);
}

sub _request ($task, $reason) {
    my $data = XPerl::Task::_get_group($task) or return 0;
    my $source = $data->{source} or return 0;
    return 0 if XPerl::Task::_get_state($data->{cancel_task}) == 3;
    my $accepted = $source->request($reason);
    my $first = $source->token->reason;
    for my $member (values %{$data->{members}}) {
        _request($member, $first) if XPerl::Task::_get_group($member);
    }
    return $accepted;
}

sub shutdown ($self, $grace, $reason = undef) {
    my $duration = XPerl::Task::_timeout_duration($grace);
    my $deadline = XPerl::Task::_now() + $duration;
    $reason //= XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    $self->request_cancel($reason);
    my $timeout = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_TIMEOUT',
        seconds => "$duration");
    return _shutdown($self, $deadline, $reason, $timeout);
}

async sub _shutdown ($self, $deadline, $reason, $timeout) {
    my $task = $self->{task};
    return await $task if XPerl::Task::_get_state($task) >= 2;
    my $owned = [];
    defer { XPerl::Task::_retire_owned($owned) }
    defer { XPerl::Task::_retire_owned($owned) }
    my $observer = XPerl::Task::_with_registration_owner($owned, sub {
        return XPerl::Task::_timeout_observer($task, $deadline, $timeout);
    });
    try { return await $observer }
    catch ($cause, $exception) {
        return await $task if XPerl::Task::_get_state($task) >= 2;
        XPerl::Task::_propagate($exception)
            unless $exception->has_diagnostic('ERROR_ASYNC_TASK_TIMEOUT');
    }
    $self->stop($reason);
    return await $task;
}

sub stop ($self, $reason = undef) {
    return 0 if XPerl::Task::_get_state($self->{task}) >= 2;
    _run_context($self);
    $reason //= XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    return XPerl::Task::_group_stop($self->{task}, $reason);
}

sub completed ($self) { return $self->{task}->completed }
sub failed ($self) { return $self->{task}->failed }
sub finished ($self) { return $self->{task}->finished }
sub cleanup_failures ($self) { return [@{$self->{report}{cleanup_failures}}] }

sub _drive ($task) {
    my $data = XPerl::Task::_get_group($task) or return;
    if ($data->{failed}) {
        _cancel($task, $data->{failure});
    } elsif (!$data->{open} && !$data->{remaining}) {
        _retire_request($data);
        XPerl::Task::_finish($task, 2, $data->{body_value});
    }
    return;
}

sub _cancel ($task, $reason) {
    my $data = XPerl::Task::_get_group($task) or return;
    XPerl::Task::_group_stop($task, $reason);
    my $primary = $data->{failure};
    _request($task, $primary);
    for my $member (values %{$data->{members}}) {
        next if XPerl::Task::_get_state($member) >= 2;
        try { $member->cancel($primary) }
        catch ($cause, $exception) {
            push @{$data->{report}{cleanup_failures}}, $exception;
            XPerl::Task::_retire_private($member, $primary) if XPerl::Task::_get_state($member) < 2;
        }
    }
    unless ($data->{remaining}) {
        _retire_request($data);
        XPerl::Task::_finish($task, 3, $primary);
    }
    return;
}

sub _retire_request ($data) {
    my $request = $data->{cancel_task};
    XPerl::Task::_retire_private($request) if $request && XPerl::Task::_get_state($request) < 2;
}

sub CLONE_SKIP { return 1 }

1;

__END__

=head1 NAME

XPerl::Task::Group - own and join nested cooperative tasks

=head1 SYNOPSIS

    use xperl;
    use XPerl::Task::Group;

    async sub main () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            my $first = $group->spawn(sub {
                await XPerl::Task->delay(0.01);
                return 10;
            });
            $group->spawn(sub {
                await XPerl::Task->delay(0.02);
                return 20;
            });
            return await $first;
        });
        return await $group->join;
    }

    say run(main()); # 10, after both children finish

=head1 DESCRIPTION

C<start($body, @args)> creates a group in the active run. Its body receives
the group followed by C<@args>. C<spawn($body, @args)> creates an owned task
executing an ordinary Perl callback in scalar context. These callbacks can
await through ordinary nested helpers. C<subgroup($body, @args)> creates an
owned nested group whose body receives that subgroup.

Returning from the body closes admission. Existing members and subgroups
finish normally, and the group succeeds with the body's scalar result after
all owned members are terminal. Saved handles reject late admission with
C<ERROR_ASYNC_GROUP_CLOSED>. The run retains live group state even when its
caller drops the handle.

The first owned failure closes admission and records the primary exception.
The driver then terminates unfinished owned members and subgroups. A member
can call C<stop($reason)> to request the same policy without unwinding its own
running frame. The default reason is ordinary task cancellation. Repeated
stops do not replace the first failure. Completion follows owned cleanup.
Exceptions raised during sibling cancellation do not replace the primary;
C<cleanup_failures> returns their canonical exception objects.

=head2 Cooperative shutdown

C<token> returns the group's read-only cancellation token.
C<request_cancel($reason)> publishes the first request, closes admission and
forwards that reason to existing subgroups. It returns true for the first
request and false thereafter. Workers continue executing and choose where
to check the token or await its C<wait_task>. Their terminal results
acknowledge completion, so a worker can await cleanup before returning.
Requesting cancellation alone imposes no deadline and does not fail a group.

C<shutdown($grace_seconds, $reason)> requests cancellation immediately and
returns an observing task. The grace interval starts at the method call.
If the group finishes within it, the observer returns or throws the group's
actual outcome. Otherwise it calls C<stop> and waits for owned unwind before
throwing the termination reason. The default termination reason is task
cancellation. A group failure keeps its first primary exception.

Each shutdown observer owns its own deadline. Cancelling that observer
withdraws its escalation policy, leaving the latched request and group alive.
Keep the enclosing root pending until shutdown finishes. Grace periods allow
cooperative execution; they cannot interrupt code that never yields to the
driver. Ordinary C<defer> blocks remain synchronous.

Forced failure publishes a request before terminating members. The first
request reason is preserved independently of the group's primary failure.
An unrequested token's pending task is cancelled when its group ends normally;
retained token observers then receive ordinary task cancellation. Requested
tokens retain their published reason after completion.

Each C<join> returns an independent observing task. Cancelling one observer
leaves the group and other observers available. Keep the enclosing root alive
by awaiting its group. Ending the run terminates unfinished groups and their
members. A member cannot wait unconditionally for its own group to finish;
dependency checks reject that cycle. A race with an independent timer can
still make progress.

C<spawn> owns the callback execution. Awaiting a task obtained elsewhere
borrows it, preserving shared results. To own a newly created I/O operation
or asynchronous call as well, use C<spawn_task($factory, @args)>:

    my $read = $group->spawn_task(sub {
        return XPerl::Async::IO->read($socket, 8192);
    });

The factory must synchronously return its new task. Its registrations are
captured before enrollment, so cancellation or an interrupted factory retires
that work. Returning an existing unfinished borrowed task is rejected.
Already terminal tasks have no unfinished work to own and are accepted.

C<owned_by($owner)> binds the group to the object that owns it and returns
the group, with the same rules as a task's C<owned_by> in L<XPerl::Task>. Its members and
subgroups belong to the owner too, including members spawned later from
tasks that have no owner. When the owner is freed, the group is cancelled
and its members unwind without resuming. A group started by an owned task
already belongs to that task's owner. A group keeps its first owner.

Groups belong to their creating run and are not shared across threads.
This API is experimental and may change.

=head1 SEE ALSO

L<XPerl::Task>, L<perlasync>, L<XPerl::Task::CancellationSource>

=cut
