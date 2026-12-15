package XPerl::Task;

use v5.40;
use feature qw(async defer try);
no warnings qw(experimental::builtin experimental::defer);
use builtin qw(blessed refaddr weaken cede);
use constant { _READ => 1, _WRITE => 2, _IO_DELIVERY_ROWS => 64 };
use Config ();
use XPerl::Exception ();

# The core keeps task fields in a structure and installs their accessors.
BEGIN { _boot_fields() }

our $VERSION = '0.01';
our $SCHEDULER;
our $REGISTRATION_OWNER;
our $SIGNAL_HOLD;    # this execution's signal hold count, set up by the core
my %OWNED;           # owned tasks, held weakly: see _owner_settle_due

sub _with_registration_owner ($owned, $factory) {
    local $REGISTRATION_OWNER = $owned;
    return $factory->();
}

sub owned_by ($self, $owner) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_OWNER') unless ref $owner;
    _bind_owner($self, $owner);
    return $self;
}

sub _bind_owner ($task, $owner) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    return if _get_state($task) >= 2 || defined _get_owner($task);
    _set_owner($task, $owner);
    weaken(_get_owner($task));
    _owner_track($owner, $task);
    _fiber_owner(_get_fiber($task), $owner) if _get_fiber($task);
    weaken($OWNED{refaddr($task)} = $task);
}

# Owned tasks, held weakly. At each suspension an execution weakens the
# references to its owner that only it holds. One that other code also
# held, through a closure handed to a caller for example, stays strong.
# If the other code lets go while the task waits, the owner would live
# until the task resumes, which for an idle connection may be never. The
# driver checks for that at most once a second: while it is idle, between
# turns when it is never idle, and before it reports that nothing can run.
sub _owner_settle_due ($force = 0) {
    return unless %OWNED;
    my $now = _now();
    return if !$force && defined $SCHEDULER->{owner_settle_after}
        && $now < $SCHEDULER->{owner_settle_after};
    $SCHEDULER->{owner_settle_after} = $now + 1;
    for my $id (keys %OWNED) {
        my $task = $OWNED{$id};
        if (!defined $task || _get_state($task) >= 2) {
            delete $OWNED{$id};
            next;
        }
        _owner_settle(_get_fiber($task)) if _get_fiber($task);
    }
}

# Called by the owner's free magic with its pending tasks. The owner is
# still being freed, so only mark the tasks and let the driver cancel them.
sub _owner_freed (@tasks) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    for my $task (@tasks) {
        next if _get_state($task) >= 2;
        _set_owner_gone($task, 1);
        next unless $SCHEDULER && !_sched_get_closing($SCHEDULER);
        push @{_sched_get_ready($SCHEDULER)}, [$task, 'orphan'];
        _bump_epoch();
    }
}

# A native producer owns the work behind this task. It completes on the
# interpreter thread, without a suspended Perl body for the request itself.
# A deadline with a timeout error fails the task when it passes, and one
# without resolves it, as delay() does. A task never fails with undef: a
# waiter already suspended on it would resume as though it had succeeded.
sub _pending ($deadline = undef, $timeout_error = undef) {
    my $task = _task_new(__PACKAGE__, state => 0, waiters => [], external => 1);
    if (defined $deadline) {
        _set_deadline($task, $deadline);
        _set_timeout_error($task, $timeout_error) if defined $timeout_error;
    }
    return _register($task);
}

sub _channel_pending ($class, $channel, $direction, $value = undef) {
    my $operation = {
        channel => $channel,
        direction => $direction,
        enrolled => 0,
    };
    $operation->{value} = $value if $direction eq 'send';
    my $task = _task_new($class, state => 0, waiters => [], external => 1, channel_op => $operation);
    try {
        _channel_reserve($task) if $direction eq 'send';
        _register($task);
        return $task;
    }
    catch ($cause, $exception) {
        if (_get_state($task) < 2 && _get_channel_op($task)) {
            try { _channel_cancel($task, $exception) }
            catch ($cancel_cause, $cancel_exception) {
                _propagate(_poison_driver($cancel_exception));
            }
        }
        _propagate($exception);
    }
}

sub resolved ($class, $value = undef) {
    return _task_new($class, state => 2, value => $value, waiters => []);
}

sub rejected ($class, $error) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_EXCEPTION_REQUIRED') unless defined $error;
    return _task_new($class, state => 3, error => $error, waiters => []);
}

sub deferred ($class) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_DEFERRED_LIST_CONTEXT')
        unless wantarray;
    require XPerl::Task::Resolver;
    my $task = _task_new($class, state => 0, waiters => [], external => 1, deferred => 1);
    my $resolver = bless {
        task => $task,
        abandonment => XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED'),
    }, 'XPerl::Task::Resolver';
    _register($task);
    return ($task, $resolver);
}

sub all ($class, @inputs) {
    _validate_inputs(@inputs);
    return _new_collection($class, 'values', \@inputs);
}

sub _collect (@inputs) {
    if (@inputs && ref($inputs[0]) eq 'ARRAY') {
        my $array = shift @inputs;
        return __PACKAGE__->all(@$array, @inputs);
    }
    if (@inputs == 1 && ref($inputs[0]) eq 'HASH') {
        my $hash = $inputs[0];
        my @keys = keys %$hash;
        my @tasks = @{$hash}{@keys};
        _validate_inputs(@tasks);
        return _new_collection(__PACKAGE__, 'values', \@tasks, 1, \@keys);
    }
    return __PACKAGE__->all(@inputs);
}

sub all_settled ($class, @inputs) {
    _validate_inputs(@inputs);
    return _new_collection($class, 'tasks', \@inputs);
}

sub race ($class, $first, @others) {
    my @inputs = ($first, @others);
    _validate_inputs(@inputs);
    return _new_collection($class, 'first', \@inputs);
}

sub with_timeout ($self, $seconds) {
    _validate_inputs($self);
    my $duration = _timeout_duration($seconds);
    my $deadline = _now() + $duration;
    my $error = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_TIMEOUT',
        seconds => "$duration");
    # The observer forwards every saved value, even when its caller stores
    # the handle in a scalar and a later waiter requests the list.
    my ($observer) = _timeout_observer($self, $deadline, $error);
    return $observer;
}

sub _timeout_duration ($seconds) {
    require Scalar::Util;
    require POSIX;
    die XPerl::Exception->_from_code('ERROR_ASYNC_TIMEOUT_DURATION')
        unless defined $seconds && !ref($seconds)
            && Scalar::Util::looks_like_number($seconds)
            && POSIX::isfinite($seconds) && $seconds >= 0;
    return 0 + $seconds;
}

async sub _timeout_observer ($source, $deadline, $error) {
    return await $source if _get_state($source) >= 2;
    if ($deadline <= _now()) {
        # The timeout has won, as in the race below, which then takes
        # responsibility for a source failing later.
        _set_failure_observed($source, 1);
        die $error;
    }
    my $owned = [];
    # This finalizer runs after the primary cleanup handlers. Keep ownership
    # until then so an interruption before a primary handler is entered does
    # not leave its private task registered in a continuing run.
    defer {
        for my $task (reverse @$owned) {
            _retire_private($task) if _get_state($task) < 2;
        }
    }
    my $timer = _task_new(__PACKAGE__, state => 0, waiters => [], external => 1,
        deadline => $deadline, timeout_error => $error);
    push @$owned, $timer;
    defer { _retire_private($timer) }

    # Own both private operations before either joins the run. A signal
    # between construction and cleanup registration cannot orphan work.
    my $race = _new_collection(__PACKAGE__, 'first', [$timer, $source], 0);
    push @$owned, $race;
    defer { _retire_private($race) }
    _register($timer);
    return await $race;
}

sub _retire_private ($task, $reason = undef) {
    try { $task->cancel($reason) }
    catch ($cause, $exception) {
        # A caught cleanup error must not leave a private operation active.
        # Fatal driver cleanup owns another attempt to retire this task.
        _propagate(_poison_driver($exception));
    }
}

sub _retire_owned ($owned) {
    for my $task (reverse @$owned) {
        _retire_private($task) if _get_state($task) < 2;
    }
}

sub _new_collection ($class, $mode, $inputs, $register = 1, $keys = undef) {
    my $task = _task_new($class, state => 0, waiters => [], external => 1,
        collection => {
            mode => $mode, inputs => $inputs, nodes => [], values => [],
            remaining => scalar @$inputs, cursor => 0, enrolled => 0,
        });
    _get_collection($task)->{keys} = $keys if defined $keys;
    _get_collection($task)->{winner_unclaimed} = 1 if $mode eq 'first';
    try { _register($task) if $register }
    catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
    return $task;
}

# Inputs can have other observers. Retire only this collection's weak
# subscriptions, leaving the operations themselves owned by their callers.
sub _detach_collection ($data) {
    my %sources;
    for my $node (@{$data->{nodes}}) {
        next if _get_state($node) >= 2;
        _set_state($node, 2);
        my $source = _delete_dependency($node);
        next unless defined $source && _get_state($source) < 2;
        _set_stale_waiters($source, _get_stale_waiters($source) + 1);
        $sources{refaddr($source)} = $source;
    }
    _compact_waiters($_) for values %sources;
}

sub _settle_collection ($task, $data) {
    return if _get_state($task) >= 2 || !$data->{enrolled};
    if ($data->{mode} eq 'first') {
        my $winner = $data->{winner} or return;
        # A decided race takes responsibility for the inputs that lost, so
        # a loser that fails later, such as a timed-out source, is not
        # reported as unobserved.
        _set_failure_observed($_, 1) for @{$data->{inputs}};
        _publish_collection($task, $winner->[0], $winner->[1]);
        try { _detach_collection($data) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
        return;
    }
    return unless exists $data->{failure} || !$data->{remaining};
    if (exists $data->{failure}) {
        _publish_collection($task, 3, $data->{failure});
        try { _detach_collection($data) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
    } else {
        # Every subscription has delivered its result. Native publication
        # retires the context, so there is no further queue cleanup to run.
        my $result = $data->{values};
        if (exists $data->{keys}) {
            my %values;
            @values{@{$data->{keys}}} = map { scalar _result_values($_) } @$result;
            $result = \%values;
        } elsif ($data->{mode} eq 'values') {
            $result = [map { _result_values($_) } @$result];
        }
        _publish_collection($task, 2, $result);
    }
}

sub _observe_collection ($source, $node) {
    my $task = _get_collection_owner($node);
    return unless defined $task && _get_state($task) < 2 && _get_state($node) < 2;
    return if _get_state($source) < 2;
    try {
        my $data = _get_collection($task) or return;
        if ($data->{mode} eq 'first') {
            if (delete $data->{winner_unclaimed}) {
                # Fetching a value can run user code which completes another
                # input. Claim this observation in one hash operation before
                # fetching its payload, so reentrant observers cannot win too.
                my $state = _get_state($source);
                my $value = $state == 3 ? _get_error($source) : _get_value($source);
                _set_failure_observed($source, 1) if $state == 3;
                return if _get_state($task) >= 2;
                $data->{winner} = [$state, $value];
            }
        } elsif ($data->{mode} eq 'values' && _get_state($source) == 3) {
            $data->{failure} = _get_error($source) unless exists $data->{failure};
            _set_failure_observed($source, 1);
        } elsif (!exists $data->{failure}) {
            # all_settled hands each finished task to its caller to inspect.
            _set_failure_observed($source, 1) if $data->{mode} eq 'tasks';
            my $value = $data->{mode} eq 'tasks'
                ? $source : _get_value($source);
            return if _get_state($task) >= 2;
            $data->{values}[$node->{index}] = $value;
        }
        return if _get_state($task) >= 2;
        _set_state($node, 2);
        _delete_dependency($node);
        --$data->{remaining};
        _settle_collection($task, $data);
    }
    catch ($cause, $exception) {
        return if _get_state($task) >= 2;
        _propagate(_poison_driver($exception));
    }
}

# Queue activation rather than calling nested collections recursively.
# A finite slice also lets already enrolled inputs make progress while a
# large collection registers the rest of its snapshot.
sub _activate_collection ($task) {
    return if _get_state($task) >= 2;
    my $data = _get_collection($task) or return;
    my $inputs = $data->{inputs};
    my $end = $data->{cursor} + 64;
    $end = @$inputs if $end > @$inputs;
    for my $index ($data->{cursor} .. $end - 1) {
        return if _get_state($task) >= 2;
        my $source = $inputs->[$index];
        my $node = _subscribe_collection($task, $data, $source, $index);
        return unless $node;
        if (_get_state($source) < 2) {
            _compact_waiters($source) if _get_stale_waiters($source);
            _enqueue($source);
        }
        _observe_collection($source, $node) if _get_state($source) >= 2;
    }
    $data->{cursor} = $end;
    return if _get_state($task) >= 2;
    if ($end < @$inputs) {
        push @{_sched_get_ready($SCHEDULER)}, [$task, 'collection'];
    } else {
        $data->{enrolled} = 1;
        _settle_collection($task, $data);
    }
}

sub delay ($class, $seconds) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_DELAY_INVALID') unless defined $seconds && $seconds >= 0;
    return _register(_task_new($class, state => 0, deadline => _now() + $seconds, waiters => []));
}

# The core provides _now on its monotonic clock where the platform has one.
# Elsewhere the clock is chosen on first use, not as this module loads.
unless (defined &_now) {
    *_now = sub () {
        state $clock = do {
            local $@;
            local ${^ERROR_OBJ};
            require Time::HiRes;
            my $id = eval { Time::HiRes::CLOCK_MONOTONIC() };
            defined $id && eval { Time::HiRes::clock_gettime($id) >= 0 }
                ? sub { Time::HiRes::clock_gettime($id) }
                : \&Time::HiRes::time;
        };
        return $clock->();
    };
}

sub _sleep ($seconds) {
    if (_native_backend()) {
        my $status = XPerl::Async::IO::UV::_wait_events($seconds,
            $SCHEDULER->{wait_epoch}, $SCHEDULER->{wait_until}, 1);
        return if $status >= 0;
        require Errno;
        return if -$status == Errno::EINTR();
        local $! = -$status;
        die XPerl::Exception->_from_code('ERROR_ASYNC_IO_SYSTEM_FAILURE',
            operation => 'timer wait', message => "$!", errno => 0 - $status,
            transferred => 0, progress_known => 1);
    }
    require Time::HiRes;
    Time::HiRes::sleep($seconds);
}

sub state ($self) {
    # A parked step task waits on readiness rather than another task.
    my $waiting = defined _get_dependency($self) || (_get_step($self) && _get_io($self));
    my $state = _get_state($self);
    return $waiting ? 'waiting' : 'pending' if $state < 2;
    return (qw(pending waiting completed failed))[$state];
}
sub running ($self) { return !!_get_running($self) }
sub completed ($self) { return _get_state($self) == 2 }
sub failed ($self) { return _get_state($self) == 3 }
sub finished ($self) { return _get_state($self) >= 2 }
sub result ($self) {
    if (_get_state($self) == 3) {
        _set_failure_observed($self, 1);
        _propagate(_get_error($self));
    }
    die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_INCOMPLETE') unless _get_state($self) == 2;
    return _result_values(_get_value($self));
}

# Declares that nothing will observe this task's outcome, so a failure
# is not reported when the task is freed. It changes nothing else.
sub detach ($self) {
    _set_detached($self, 1);
    return $self;
}

sub CLONE_SKIP { return 1 }
sub CLONE { undef $SCHEDULER }

sub _native_backend () {
    state $native = do {
        my %built = map { $_ => 1 } split ' ', $Config::Config{extensions};
        my $class;
        if ($built{'XPerl/Async/IO/UV'} && $built{'XPerl/Async/IO/Worker'}) {
            require XPerl::Async::IO::UV;
            require XPerl::Async::IO::Worker;
            if (XPerl::Async::IO::UV::_available() && XPerl::Async::IO::Worker::_sigpipe_available()) {
                require XPerl::Task::Backend::Libuv;
                $class = 'XPerl::Task::Backend::Libuv';
            }
        }
        $class;
    };
    return $native && XPerl::Async::IO::UV::_usable() ? $native : undef;
}

sub _new_backend () {
    my $native = _native_backend();
    return $native->new if $native;
    require XPerl::Task::Backend::Poll;
    return XPerl::Task::Backend::Poll->new;
}

# A native service may have retirement work left by an earlier run.
# Reuse its facade without creating a service for ordinary timer-only runs.
sub _existing_backend () {
    return undef unless $INC{'XPerl/Task/Backend/Libuv.pm'}
        && XPerl::Async::IO::UV::_has_service() && XPerl::Async::IO::UV::_pending();
    return XPerl::Task::Backend::Libuv->new;
}

# The core implements the hot path in C (xperl_task_core.h): _register,
# _new, _enqueue, _queue_runnable, _wait, _resume_waiter, _compact_waiters,
# _wake, _finish and _drive. It hands collections, groups, channels and
# native I/O registrations to the _pp versions below.
sub _enqueue_pp ($task) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    return if _sched_get_closing($SCHEDULER);
    return if _get_state($task) >= 2 || _get_queued($task);
    _bump_epoch();
    my $event_task = _has_io($task) || _has_request($task);
    if ($event_task) {
        die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
        die XPerl::Exception->_from_code('ERROR_ASYNC_IO_REGISTER_DURING_EXPIRY') if _sched_get_preparing_expiry($SCHEDULER);
    }
    _sched_register_task($SCHEDULER, $task);
    if (_get_state($task) >= 2) {
        _sched_unregister_task($SCHEDULER, $task);
        return;
    }
    if (my $collection = _get_collection($task)) {
        try { _queue_collection($task, $collection) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
        return;
    }
    if (_get_channel_op($task)) {
        try { _channel_enroll($task) }
        catch ($cause, $exception) {
            try { _channel_cancel($task, $exception) }
            catch ($cancel_cause, $cancel_exception) {
                _propagate(_poison_driver($cancel_exception));
            }
            _propagate($exception);
        }
        return;
    }
    if (_get_group($task)) {
        try { _group_queue($task) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
        return;
    }
    if (_get_external($task)) {
        _timer_add($task) if _has_deadline($task);
        return;
    }
    if ($event_task) {
        return if _has_token($task);
        if (_has_request($task) && defined _get_deadline($task) && _get_deadline($task) <= _now()) {
            _finish($task, 3, _get_timeout_error($task));
            return;
        }
        if (_get_io($task) && !_io_valid(_get_io($task))) {
            _finish($task, 3, _io_closed_error(_get_io($task)));
            return;
        }
        local $@;
        local ${^ERROR_OBJ};
        my $ok = eval {
            my $backend = _sched_get_backend($SCHEDULER) // do {
                _sched_set_backend($SCHEDULER, _new_backend());
                _sched_get_backend($SCHEDULER);
            };
            die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
            my $token = (_sched_get_next_token($SCHEDULER) // 0) + 1;
            _sched_set_next_token($SCHEDULER, $token);
            _set_token($task, $token);
            _sched_get_io($SCHEDULER)->{$token} = $task;
            _timer_add($task) if _has_deadline($task);
            if (my $io = _get_io($task)) {
                die XPerl::Exception->_from_code('ERROR_ASYNC_BACKEND_WATCH_UNSUPPORTED') unless $backend->can('watch');
                die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
                $backend->watch($token, $io->{handle}, $io->{interest});
            }
            else {
                die XPerl::Exception->_from_code('ERROR_ASYNC_BACKEND_SUBMIT_UNSUPPORTED') unless $backend->can('submit');
                die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
                $backend->submit($token, _get_request($task));
            }
            1;
        };
        _finish($task, 3, _io_error($task, ${^ERROR_OBJ} // $@), 'rejected') unless $ok;
        return;
    }
    if (_has_deadline($task)) {
        _timer_add($task);
        return;
    }
    _queue_runnable($task);
}

# The interrupted I/O map of the running scheduler, made when first needed.
sub _interrupted_io () {
    _sched_set_interrupted_io($SCHEDULER, {}) unless _sched_get_interrupted_io($SCHEDULER);
    return _sched_get_interrupted_io($SCHEDULER);
}

sub _poison_driver ($failure) {
    return $failure unless $SCHEDULER;
    _sched_set_backend_error($SCHEDULER, $failure)
        unless defined _sched_get_backend_error($SCHEDULER);
    return _sched_get_backend_error($SCHEDULER);
}

sub _has_live_waiters ($task) {
    my $id = refaddr($task);
    for my $key (qw(waiters notifying_waiters)) {
        my $queue = $key eq 'waiters' ? _get_waiters($task) : $task->{notifying_waiters};
        for my $waiter (@{$queue // []}) {
            next unless defined $waiter && _get_state($waiter) < 2;
            next if _has_collection_owner($waiter)
                && (!defined _get_collection_owner($waiter)
                    || _get_state(_get_collection_owner($waiter)) >= 2);
            return 1 if (refaddr(_get_dependency($waiter)) // 0) == $id
                || $key eq 'notifying_waiters';
        }
    }
    return 0;
}

sub _wake_pp ($task) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    my $waiters = _get_waiters($task);
    return unless $waiters && @$waiters;
    my ($ok, $failure, $handoff_failed, $done, $current, $current_live);
    $done = 0;
    {
        local $@;
        local ${^ERROR_OBJ};
        $ok = eval {
            $task->{notifying_waiters} = $waiters;
            _set_stale_waiters($task, 0);
            _delete_waiters($task);
            for my $waiter (@$waiters) {
                $current = $waiter;
                $current_live = defined $waiter && _get_state($waiter) < 2
                    && (refaddr(_get_dependency($waiter)) // 0) == refaddr($task);
                my ($resumed, $resume_failure);
                {
                    local $@;
                    local ${^ERROR_OBJ};
                    $resumed = eval { _resume_waiter($task, $waiter); 1 };
                    $resume_failure = ${^ERROR_OBJ} // $@ unless $resumed;
                }
                if (!$resumed && defined $waiter && _get_state($waiter) >= 2) {
                    ++$done;
                    $current_live = 0;
                    next;
                }
                unless ($resumed) {
                    $failure = $resume_failure;
                    $handoff_failed = 1;
                    last;
                }
                ++$done;
                $current_live = 0;
            }
            delete $task->{notifying_waiters} unless $handoff_failed;
            !$handoff_failed;
        };
        $failure = ${^ERROR_OBJ} // $@ unless $ok || $handoff_failed;
    }
    if (!$ok) {
        my $lost;
        {
            local $@;
            local ${^ERROR_OBJ};
            my $classified = eval {
                my $current_delivered = defined $current
                    && _get_state($current) >= 2;
                if (!$current_delivered && defined $current) {
                    for my $ready (@{$SCHEDULER ? _sched_get_ready($SCHEDULER) // [] : []}) {
                        if (refaddr($ready) == refaddr($current)) {
                            $current_delivered = 1;
                            last;
                        }
                    }
                }
                $lost = ($handoff_failed || $current_live)
                    && defined $current && _get_state($current) < 2
                    && !$current_delivered;
                for my $index ($done .. $#$waiters) {
                    my $waiter = $waiters->[$index];
                    next if defined $waiter && defined $current
                        && refaddr($waiter) == refaddr($current)
                        && $current_delivered;
                    next unless defined $waiter && _get_state($waiter) < 2;
                    if ((refaddr(_get_dependency($waiter)) // 0) == refaddr($task)) {
                        $lost = 1;
                        last;
                    }
                }
                1;
            };
            $lost = 1 unless $classified;
        }
        $failure = _poison_driver($failure) if $lost;
        delete $task->{notifying_waiters};
        die $failure;
    }
}

sub _finish_pp ($task, $state, $value, $release = 'cancelled') {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    return 0 if _get_state($task) >= 2 || $task->{settling};
    my $grouped = _get_group_owner($task) || _get_group($task);
    local $task->{settling} = $grouped ? 0 : 1;
    return 0 if _get_state($task) >= 2;
    if ($SCHEDULER) {
        _bump_epoch();
        # A caught exception can interrupt settlement after the terminal
        # state is stored but before the timer is removed. The next poll
        # must visit that entry to retire it.
        _sched_delete_timer_hint($SCHEDULER) if _sched_get_timer_hint($SCHEDULER)
            && _has_deadline($task)
            && exists _sched_get_timers($SCHEDULER)->{refaddr($task)};
    }
    if (defined(my $token = _delete_token($task))) {
        # A late completion can arrive after cancellation or timeout.
        # Retire the token before telling the backend to release its interest.
        delete _sched_get_io($SCHEDULER)->{$token};
        local $@;
        local ${^ERROR_OBJ};
        my $retired = eval { _sched_get_backend($SCHEDULER)->release($token, $release); 1 };
        # Release can throw before native retirement. Cleanup owns a retry
        # even when this task becomes terminal before the run ends.
        _interrupted_io()->{$token} = $task unless $retired;
        if (!$retired && $state == 2) {
            # An operation that already failed keeps its original exception.
            # In either case its waiters must still get a terminal result.
            $value = ${^ERROR_OBJ} // $@;
            $state = 3;
        }
    }
    if ($state == 2 && $SCHEDULER && _sched_has_backend_error($SCHEDULER)
        && _sched_task_registered($SCHEDULER, $task)) {
        $state = 3;
        $value = _sched_get_backend_error($SCHEDULER);
    }
    # Releasing native interest can fail. Publish the result only after
    # that decision, so observers cannot see success followed by failure.
    my ($ok, $failure);
    {
        local $@;
        local ${^ERROR_OBJ};
        $ok = eval {
            if ($grouped) {
                return 0 unless _group_publish($task, $state, $value);
            } else {
                $state == 2 ? _set_value($task, $value) : _set_error($task, $value);
                _set_state($task, $state);
            }
            my $dependency = _delete_dependency($task);
            if (defined $dependency) {
                if (_get_state($dependency) < 2) {
                    _set_stale_waiters($dependency, _get_stale_waiters($dependency) + 1);
                    _compact_waiters($dependency);
                }
            }
            _delete_resume_value($task);
            _delete_resume_error($task);
            _delete_args($task);
            _delete_fiber($task);
            _delete_io($task);
            _delete_request($task);
            _wake($task);
            if ($SCHEDULER) {
                _sched_unregister_task($SCHEDULER, $task);
                delete _sched_get_timers($SCHEDULER)->{refaddr($task)};
            }
            1;
        };
        $failure = ${^ERROR_OBJ} // $@ unless $ok;
    }
    unless ($ok) {
        if ($SCHEDULER && _get_state($task) >= 2) {
            my ($has_live, $classified);
            {
                local $@;
                local ${^ERROR_OBJ};
                $classified = eval { $has_live = _has_live_waiters($task); 1 };
            }
            $failure = _poison_driver($failure)
                if !$classified || $has_live;

            # Retire driver ownership after terminal publication. Keep a
            # timer entry for the next sweep when no observer handoff failed.
            _sched_unregister_task($SCHEDULER, $task);
            delete _sched_get_timers($SCHEDULER)->{refaddr($task)}
                if _sched_has_backend_error($SCHEDULER);
            my $dependency = _delete_dependency($task);
            if (defined $dependency && _get_state($dependency) < 2) {
                _set_stale_waiters($dependency, _get_stale_waiters($dependency) + 1);
                local $@;
                local ${^ERROR_OBJ};
                eval { _compact_waiters($dependency); 1 };
            }
            for my $clear (\&_delete_dependency, \&_delete_resume_value,
                \&_delete_resume_error, \&_delete_args, \&_delete_fiber,
                \&_delete_io, \&_delete_request, \&_delete_waiters,
                sub ($task) { delete $task->{notifying_waiters} }) {
                local $@;
                local ${^ERROR_OBJ};
                eval { $clear->($task); 1 };
            }
        }
        die $failure;
    }
    return 1;
}

sub cancel ($self, $error = undef) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    return if _get_state($self) >= 2 || $self->{settling};
    if (_get_running($self)) {
        # The caller may be a signal handler or a callback that interrupted
        # this task's body, or the body itself. None of them can unwind a
        # frame that is still executing, so cancel at the next suspension.
        _set_cancel_request($self, $error
            // XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED'))
            unless defined _get_cancel_request($self);
        return;
    }
    return if $self->{closing};
    # A cancellation is not a failure for unobserved failure reports.
    _set_failure_observed($self, 1);
    local $self->{closing} = 1;
    local $@;
    local ${^ERROR_OBJ};
    $error //= XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    if (_get_group($self)) {
        XPerl::Task::Group::_cancel($self, $error);
        return;
    }
    if (_get_channel_op($self)) {
        try { _channel_cancel($self, $error) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
        return;
    }
    if (my $collection = _get_collection($self)) {
        try {
            _publish_collection($self, 3, $error);
            _detach_collection($collection);
        }
        catch ($cause, $exception) {
            # No Perl body needs unwinding here. Finish a cancellation
            # interrupted before publication, then report its original error.
            _publish_collection($self, 3, $exception) if _get_state($self) < 2;
            _propagate(_poison_driver($exception));
        }
        return;
    }
    if ($self->{deferred}) {
        _cancel_deferred($self, $error);
        return;
    }
    my $fiber = _delete_fiber($self);
    my $ok = eval { _close($fiber) if $fiber; 1 };
    my $failure = $ok ? undef : (${^ERROR_OBJ} // $@);
    _finish($self, 3, $failure // $error);
    die $failure unless $ok;
}

sub _check_collection_cycle ($task, $dependency) {
    my @pending = ($dependency);
    my (%seen, %nodes, %parents);
    my $target = refaddr($task);

    # Keep the graph alive while inspecting it. Collections need all inputs
    # or one alternative, and a failed input can release a values collection
    # without waiting for its other inputs.
    while (@pending) {
        my $source = pop @pending;
        my $id = refaddr($source);
        next if exists $seen{$id};
        $seen{$id} = $source;
        next if $id == $target;
        my (@inputs, $kind);
        my $outcome = 0;
        if (_get_state($source) < 2) {
            if (my $data = _get_collection($source)) {
                if (exists $data->{failure}) {
                    $outcome = 3;
                } elsif ($data->{winner}) {
                    $outcome = $data->{winner}[0];
                } elsif ($data->{mode} eq 'first' && !$data->{cursor}
                         && $data->{winner_unclaimed}
                         && _get_state($data->{inputs}[0]) >= 2) {
                    # Enrollment observes the first input before installing
                    # any competing subscription. Its terminal state fixes
                    # the outcome even before its payload has been fetched.
                    $outcome = _get_state($data->{inputs}[0]);
                } else {
                    @inputs = @{$data->{inputs}};
                    $kind = $data->{mode};
                    if ($kind eq 'first') {
                        # Enrollment observes this terminal input before it
                        # can subscribe to anything later in the list. Earlier
                        # subscriptions can compete, but later ones cannot win.
                        for my $i ($data->{cursor} .. $#inputs) {
                            next if _get_state($inputs[$i]) < 2;
                            splice @inputs, $i + 1;
                            last;
                        }
                    }
                    $outcome = 2 unless @inputs;
                }
            } elsif (my $group = _get_group($source)) {
                if ($group->{failed}) {
                    $outcome = 3;
                } else {
                    @inputs = values %{$group->{members}};
                    $kind = 'tasks';
                }
            } elsif (defined _get_dependency($source)) {
                @inputs = (_get_dependency($source));
                $kind = 'dependency';
            }
        } else {
            $outcome = _get_state($source);
        }
        $nodes{$id} = {kind => $kind // 'leaf', outcome => $outcome,
            inputs => [map { refaddr($_) } @inputs]};
        if (@inputs) {
            for my $input (@inputs) {
                push @{$parents{refaddr($input)}}, $id;
            }
            push @pending, @inputs;
        }
    }

    # First find an upper bound on independent success and failure. Ordinary
    # Perl bodies can produce either once their dependency is available.
    # Collections preserve more information: all can fail from any failure,
    # while all_settled needs every outcome and succeeds. No payload is fetched.
    my (%possible, %may_succeed, %may_fail, %success_needed, %settlement_needed);
    my @ready;
    my $may_complete = sub ($id, $success, $failure) {
        if (!$possible{$id}) {
            $possible{$id} = 1;
            push @ready, [$id, 0];
        }
        if ($success && !$may_succeed{$id}) {
            $may_succeed{$id} = 1;
            push @ready, [$id, 1];
        }
        if ($failure && !$may_fail{$id}) {
            $may_fail{$id} = 1;
            push @ready, [$id, 2];
        }
    };
    for my $id (keys %nodes) {
        my $node = $nodes{$id};
        if (@{$node->{inputs}}) {
            $success_needed{$id} = scalar @{$node->{inputs}};
            $settlement_needed{$id} = scalar @{$node->{inputs}};
        } else {
            $may_complete->($id, $node->{outcome} != 3, $node->{outcome} != 2);
        }
    }
    for (my $i = 0; $i < @ready; ++$i) {
        my ($id, $event) = @{$ready[$i]};
        for my $parent (@{$parents{$id} // []}) {
            my $kind = $nodes{$parent}{kind};
            if ($kind eq 'dependency' && !$event) {
                $may_complete->($parent, 1, 1);
            } elsif ($kind eq 'tasks' && !$event) {
                $may_complete->($parent, 1, 0) if --$settlement_needed{$parent} == 0;
            } elsif ($kind eq 'values') {
                $may_complete->($parent, 0, 1) if $event == 2;
                $may_complete->($parent, 1, 0)
                    if $event == 1 && --$success_needed{$parent} == 0;
            } elsif ($kind eq 'first') {
                $may_complete->($parent, $event == 1, $event == 2) if $event;
            }
        }
    }

    my (%available, %remaining);
    my @events;
    my $mark = sub ($id) {
        if (!$available{$id}) {
            $available{$id} = 1;
            push @events, $id;
        }
    };
    for my $id (keys %nodes) {
        my $node = $nodes{$id};
        my $inputs = $node->{inputs};
        if (@$inputs) {
            $remaining{$id} = $node->{kind} eq 'first'
                || $node->{kind} eq 'dependency' ? 1 : scalar @$inputs;
        } else {
            $mark->($id);
        }
    }
    # Now establish actual independent progress. If an available child has
    # no possible success in the upper bound, it releases a values collection
    # through failure. Otherwise that collection needs all its children.
    # Duplicate input occurrences count in both directions in both passes.
    for (my $i = 0; $i < @events; ++$i) {
        my $id = $events[$i];
        for my $parent (@{$parents{$id} // []}) {
            next if $available{$parent};
            $mark->($parent) if ($nodes{$parent}{kind} eq 'values' && !$may_succeed{$id})
                || --$remaining{$parent} == 0;
        }
    }
    die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CIRCULAR_DEPENDENCY')
        unless _get_state($dependency) >= 2 || $available{refaddr($dependency)};
}

sub _wait_pp ($task, $dependency) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    my $cursor = $dependency;
    while (defined $cursor) {
        die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CIRCULAR_DEPENDENCY') if refaddr($cursor) == refaddr($task);
        if (_get_collection($cursor) || _get_group($cursor)) {
            _check_collection_cycle($task, $cursor);
            last;
        }
        $cursor = _get_dependency($cursor);
    }
    _set_dependency($task, $dependency);
    {
        local $dependency->{editing_waiters} = 1;
        _set_waiters($dependency, []) unless defined _get_waiters($dependency);
        my $queue = _get_waiters($dependency);
        weaken($queue->[@$queue] = $task);
    }
    _compact_waiters($dependency) if _get_stale_waiters($dependency);
    if (_get_state($dependency) >= 2) {
        _wake($dependency);
        _resume_waiter($dependency, $task);
    }
    else {
        _enqueue($dependency);
    }
}

sub _drive_pp ($task) {
    die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
    # Native publication queues notifications alongside ordinary tasks, so
    # observers run in the driver rather than inside a producer's call.
    if (ref($task) eq 'ARRAY') {
        if (($task->[1] // '') eq 'collection') {
            _activate_collection($task->[0]);
        } elsif (($task->[1] // '') eq 'channel') {
            _drive_channel($task->[0]);
        } elsif (($task->[1] // '') eq 'orphan') {
            $task->[0]->cancel if _get_state($task->[0]) < 2;
        } else {
            _wake($task->[0]);
        }
        return;
    }
    return if _get_state($task) >= 2;
    _set_queued($task, 0);
    if (_get_owner_gone($task)) {
        # The body's references to its owner are undefined now. Cancel the
        # task rather than resume it.
        $task->cancel;
        return;
    }
    if (_get_group($task)) {
        try { XPerl::Task::Group::_drive($task) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
        return;
    }
    my $packet;
    local $@;
    local ${^ERROR_OBJ};
    my $ok = do {
        my $was_running = _get_running($task);
        _set_running($task, 1);
        defer { _set_running($task, $was_running) }
        # Make the task current until this block ends, as local would.
        my ($had_current, $outer_current)
            = (_sched_has_current($SCHEDULER), _sched_get_current($SCHEDULER));
        _sched_set_current($SCHEDULER, $task);
        defer {
            $had_current ? _sched_set_current($SCHEDULER, $outer_current)
                : _sched_delete_current($SCHEDULER);
        }
        eval {
            my $args = _delete_args($task) // [_delete_resume_value($task)];
            $packet = _step(_get_fiber($task), $args, _delete_resume_error($task));
            die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
            if ($packet->[0] == 0) {
                _finish($task, 2, $packet->[1]);
            }
            elsif ($packet->[0] == 2) {
                _wait($task, $packet->[1]);
            }
            elsif ($packet->[0] == 3) {
                _set_args($task, []);
                _queue_runnable($task);
            }
            else {
                die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_GENERATOR_YIELD');
            }
            1;
        };
    };
    _finish($task, 3, ${^ERROR_OBJ} // $@) unless $ok;

    # A cancellation requested while the body ran applies now that it has
    # suspended. A body that finished first has already settled the task.
    if (_has_cancel_request($task)) {
        my $error = _delete_cancel_request($task);
        $task->cancel($error) if _get_state($task) < 2;
    }
}

sub _drive_channel ($channel) {
    try {
        for (1..64) {
            last unless _channel_pump_one($channel);
        }
        _channel_pump_finish($channel);
    }
    catch ($cause, $exception) {
        try { _channel_pump_finish($channel) }
        catch ($finish_cause, $finish_exception) {
            _propagate(_poison_driver($finish_exception));
        }
        _propagate($exception);
    }
}

# New timer registrations follow the last future timer in an ordered scan.
# When the known prefix is still in the future, examine a single addition
# directly. A larger suffix, a missing anchor or a reached deadline uses
# the registry's original order for the entire observed batch.
# Keep only a weak reference to the boundary task, so the shortcut cannot
# delay its destruction. A hint becomes usable after batch settlement has
# finished. Cancellation and signal-driven changes can invalidate it first.
sub _timer_candidates ($now, $due) {
    my $timers = _sched_get_timers($SCHEDULER);
    my $epoch = _sched_get_epoch($SCHEDULER);
    my $old = _sched_get_timer_hint($SCHEDULER);
    my $hint = {};
    _sched_set_timer_hint($SCHEDULER, $hint);
    my $prefix = $old && $old->{complete} ? $old->{prefix} : undef;
    my $after = $prefix && $prefix->{earliest} > $now
        ? _timer_after($timers, $prefix->{anchor}, $prefix->{id}) : undef;
    my $earliest = defined $after ? $prefix->{earliest} : undef;
    my @ids = defined $after ? ($after ? ($after) : ()) : keys %$timers;
    my ($anchor_id, $uncacheable);
    for my $id (@ids) {
        my $task = $timers->{$id};
        $uncacheable = 1 if defined $task && ref($task) ne __PACKAGE__;
        next unless $task;
        if (_get_state($task) >= 2) {
            delete $timers->{$id};
            next;
        }
        my $deadline = _get_deadline($task);
        $uncacheable = 1 if $task->{settling} || ref $deadline;
        if ($deadline <= $now) {
            push @$due, $task;
        } elsif (!$uncacheable) {
            $earliest = $deadline if !defined $earliest || $deadline < $earliest;
            $anchor_id = $id;
        }
    }
    # A signal can cancel a snapshotted ID and register its replacement
    # later in the hash. Only publish a boundary from a stable collection.
    return if $uncacheable;
    if (defined $anchor_id) {
        my $next = {earliest => $earliest, id => $anchor_id};
        weaken($next->{anchor} = $timers->{$anchor_id}) if defined $timers->{$anchor_id};
        $hint->{prefix} = $next;
    } elsif (defined $after) {
        $hint->{prefix} = $prefix;
    }
    return if _sched_get_epoch($SCHEDULER) != $epoch;
    return $hint;
}

sub _poll_timers_pp () {
    die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
    my $count = keys %{_sched_get_timers($SCHEDULER)};
    return unless $count;
    my $now = _now();
    my @due;
    my $hint;
    # Small registries cost less to scan than to maintain a scan boundary.
    if ($count >= 64) {
        $hint = _timer_candidates($now, \@due);
    } else {
        for my $id (keys %{_sched_get_timers($SCHEDULER)}) {
            my $task = _sched_get_timers($SCHEDULER)->{$id} or next;
            if (_get_state($task) >= 2) {
                delete _sched_get_timers($SCHEDULER)->{$id};
            }
            elsif (_get_deadline($task) <= $now) {
                push @due, $task;
            }
        }
    }
    unless (@due) {
        $hint->{complete} = 1 if $hint;
        return;
    }
    my @tokens = map { _get_token($_) } grep { _has_token($_) } @due;
    my $backend = _sched_get_backend($SCHEDULER);
    my @old_errors;
    if (@tokens && $backend && $backend->can('prepare_expiry')) {
        my %original_due = map { _has_token($_) ? (_get_token($_) => $_) : () } @due;
        # A shared loop can advance sibling requests. Withdraw the complete
        # observed due batch before harvesting progress or publishing errors.
        my ($had_preparing, $outer_preparing) = (_sched_has_preparing_expiry($SCHEDULER),
            _sched_get_preparing_expiry($SCHEDULER));
        _sched_set_preparing_expiry($SCHEDULER, 1);
        defer {
            $had_preparing ? _sched_set_preparing_expiry($SCHEDULER, $outer_preparing)
                : _sched_delete_preparing_expiry($SCHEDULER);
        }
        local $@;
        local ${^ERROR_OBJ};
        my $ok = eval {
            my $replacement = $backend->prepare_expiry(\@tokens);
            if (defined $replacement) {
                die XPerl::Exception->_from_code('ERROR_ASYNC_BACKEND_EXPIRY_RESULT')
                    unless ref($replacement) eq 'HASH';
                my %final = %$replacement;
                for my $token (keys %final) {
                    die XPerl::Exception->_from_code('ERROR_ASYNC_BACKEND_EXPIRY_FOREIGN')
                        unless exists $original_due{$token};
                    die XPerl::Exception->_from_code('ERROR_ASYNC_BACKEND_EXPIRY_EXCEPTION')
                        unless defined $final{$token};
                }
                # Hold the old payloads through settlement. Replacing one must
                # not run a destructor halfway through installing this batch.
                for my $token (keys %final) {
                    my $task = $original_due{$token};
                    next if _get_state($task) >= 2 || !_has_token($task)
                        || _get_token($task) != $token;
                    push @old_errors, _get_timeout_error($task);
                    _set_timeout_error($task, $final{$token});
                    if (my $io = _get_io($task)) {
                        push @old_errors, $io->{timeout_error};
                        $io->{timeout_error} = $final{$token};
                    }
                }
            }
            1;
        };
        unless ($ok) {
            # A probe can run inside a user eval. Catching this failure must
            # not resume a run whose native batch was only partly withdrawn.
            _sched_set_backend_error($SCHEDULER, ${^ERROR_OBJ} // $@);
            die _sched_get_backend_error($SCHEDULER);
        }
    }
    for my $task (@due) {
        next if _get_state($task) >= 2;
        delete _sched_get_timers($SCHEDULER)->{refaddr($task)};
        if (my $io = _get_io($task)) {
            _finish($task, 3, $io->{timeout_error});
        }
        elsif (_has_timeout_error($task)) {
            _finish($task, 3, _get_timeout_error($task));
        }
        else {
            _finish($task, 2, undef);
        }
    }
    $hint->{complete} = 1 if $hint;
}

# Readiness is a task producer, not a suspended Perl execution. The I/O
# operation owns this private wait and cancels it when its scope unwinds.
# The closed-handle exception may be given as a sub that builds it, since
# most waits never need it and building one costs more than the wait.
sub _io_closed_error ($io) {
    my $error = $io->{closed_error};
    return $error->() if ref $error eq 'CODE';
    # A step task gives the builder and its arguments, saving a closure.
    return $error->[0]->(@$error[1 .. $#$error]) if ref $error eq 'ARRAY';
    return $error;
}

sub _io_wait ($handle, $interest, $deadline, $closed_error, $timeout_error) {
    my @identity = stat($handle);
    my $task = _task_new(__PACKAGE__, state => 0, waiters => [], io => {
            handle => $handle, fd => fileno($handle), interest => $interest,
            device => $identity[0], inode => $identity[1],
            closed_error => $closed_error, timeout_error => $timeout_error,
        });
    _set_deadline($task, $deadline) if defined $deadline;
    return _register($task);
}

# A step task runs an operation without a fiber. The driver calls the step
# with the task each time it runs. The step returns (0, $value) to finish,
# (1) after it has set the task's io field to park on readiness, or (2) to
# give other tasks a turn. When the readiness arrives the driver queues the
# task to run its step again. Like an async sub, the task does nothing
# until the driver first runs it. The operation is an object whose
# wait_error method gives a failed readiness wait its operation's context.
sub _step_task ($step, $operation) {
    return _new_step($step, $operation);
}

# A readiness failure belongs to the operation a step task runs, as it
# does when an async sub waits on a separate readiness task.
sub _io_error ($task, $error) {
    my $op = _get_step($task) && _get_op($task);
    return $op ? $op->wait_error($error) : $error;
}

sub _io_rearm ($task) {
    my $token = _delete_token($task);
    delete _sched_get_io($SCHEDULER)->{$token};
    _delete_io($task);
    # The deadline bounds the wait. Readiness ends that wait, as it settled
    # a separate readiness task, and parking again restores the deadline.
    delete _sched_get_timers($SCHEDULER)->{refaddr($task)};
    _delete_deadline($task);
    _delete_timeout_error($task);
    local $@;
    local ${^ERROR_OBJ};
    my $retired = eval { _sched_get_backend($SCHEDULER)->release($token, 'delivered'); 1 };
    unless ($retired) {
        _interrupted_io()->{$token} = $task;
        _finish($task, 3, ${^ERROR_OBJ} // $@);
        return;
    }
    _queue_runnable($task);
}

# A completion backend does the operation itself. It can finish this task
# with a value or an exception without ever watching a file descriptor.
sub _io_submit ($request, $deadline = undef, $timeout_error = undef) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_IO_REQUEST_TIMEOUT_REQUIRED')
        if defined $deadline && !defined $timeout_error;
    my $task = _task_new(__PACKAGE__, state => 0, waiters => [], request => $request);
    if (defined $deadline) {
        _set_deadline($task, $deadline);
        _set_timeout_error($task, $timeout_error);
    }
    return _register($task);
}

sub _io_closed ($handle) {
    return unless $SCHEDULER;
    my @watching = values %{_sched_get_io($SCHEDULER)};
    for my $task (@watching) {
        my $io = _get_io($task) or next;
        _finish($task, 3, _io_closed_error($io)) if refaddr($io->{handle}) == refaddr($handle);
    }
}

sub _io_valid ($io) {
    if (defined &XPerl::Async::IO::UV::_handle_valid) {
        my $valid = XPerl::Async::IO::UV::_handle_valid($io);
        return $valid if defined $valid;
    }
    my $fd = fileno($io->{handle});
    return 0 unless defined $fd && defined $io->{fd} && $fd == $io->{fd};
    my @identity = stat($io->{handle});
    return @identity && defined $io->{device} && defined $io->{inode}
        && $identity[0] == $io->{device} && $identity[1] == $io->{inode};
}

# Let tasks run between finite slices of an observed batch. A queued row
# is not a terminal result: cancellation and deadlines can win before its
# slice. Count stale rows too, so a cancelled batch cannot monopolize a turn.
sub _deliver_io_events () {
    die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
    # Ordered hashes preserve arrival order. Identity keys let a probe
    # remove its snapshot without shifting a newer one into its place.
    my $batches = _sched_get_io_batches($SCHEDULER);
    my ($batch) = values %$batches;
    return unless $batch;
    local $@;
    local ${^ERROR_OBJ};
    my $frame = {settling => 0};
    my $ok = eval { _deliver_io_slice($batch, $frame); 1 };
    return if $ok;
    my $error = ${^ERROR_OBJ} // $@;
    # A caught probe error must not strand a claimed completion. Rows stay
    # in the snapshot until handled, so we can distinguish lost delivery
    # from an exception raised after a successful atomic publication.
    my $task = $frame->{task};
    my $lost = $task && ($frame->{settling} || _get_state($task) < 2);
    if ($frame->{settling}) {
        # Ordinary settlement can unwind after removing the token but
        # before notifying waiters. Keep ownership through run cleanup.
        _interrupted_io()->{$frame->{token}} = $task;
    }
    my $checked = eval {
        my $claimed = $batch->{next} < $batch->{end} ? $batch->{next} : $batch->{end};
        for my $index (0..$claimed - 1) {
            my $row = $batch->{events}[$index];
            next unless defined $row;
            my $task = _sched_get_io($SCHEDULER)->{$row->[0]};
            if ($task && _get_state($task) < 2) { $lost = 1; last }
        }
        1;
    };
    _sched_set_backend_error($SCHEDULER, $error)
        if (!$checked || $lost) && !defined _sched_get_backend_error($SCHEDULER);
    die _sched_get_backend_error($SCHEDULER) // $error;
}

sub _deliver_io_slice ($batch, $frame) {
    my $batches = _sched_get_io_batches($SCHEDULER);
    my $id = refaddr($batch);
    _poll_timers();
    # A release callback can run a synchronous probe. It may drain this
    # snapshot and collect another one before control returns here.
    die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
    return unless exists $batches->{$id};
    for (1.._IO_DELIVERY_ROWS) {
        last if _get_state(_sched_get_root($SCHEDULER)) >= 2;
        # Advance before callbacks so a nested probe cannot replay a row.
        my $index = $batch->{next}++;
        last if $index >= $batch->{end};
        my $event = $batch->{events}[$index];
        die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
        my ($token, $kind, $value) = @$event;
        my $task = _sched_get_io($SCHEDULER)->{$token};
        unless ($task) {
            delete $batch->{events}[$index];
            next;
        }
        $frame->{task} = $task;
        $frame->{token} = $token;
        my $io = _get_io($task);
        if ($io && !_io_valid($io)) {
            $frame->{settling} = 1;
            _finish($task, 3, _io_closed_error($io));
        }
        elsif ($kind eq 'error') {
            $frame->{settling} = 1;
            _finish($task, 3, _io_error($task, $value), 'delivered');
        }
        elsif (!$io && $kind eq 'publish') {
            # The provider can commit reserved input only while publishing
            # this task's result and durable observer notification.
            local $@;
            local ${^ERROR_OBJ};
            my $ok = eval {
                _sched_get_backend($SCHEDULER)->publish($task, $token, $value);
                1;
            };
            unless ($ok) {
                my $error = ${^ERROR_OBJ} // $@;
                die $error if _get_state($task) >= 2;
                $frame->{settling} = 1;
                _finish($task, 3, $error);
            }
        }
        elsif ($io && $kind eq 'ready' && _get_step($task)) {
            $frame->{settling} = 1;
            _io_rearm($task);
        }
        elsif (($io && $kind eq 'ready') || (!$io && $kind eq 'done')) {
            $frame->{settling} = 1;
            _finish($task, 2, $value, 'delivered');
        }
        else {
            die XPerl::Exception->_from_code('ERROR_ASYNC_BACKEND_EVENT_UNKNOWN', kind => $kind);
        }
        $frame->{settling} = 0;
        delete $batch->{events}[$index];
        delete $frame->{task};
        last unless exists $batches->{$id};
    }
    # Retire by identity. A nested probe may already have replaced the head.
    delete $batches->{$id} if $batch->{next} >= $batch->{end};
    die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
}

# Checking every parked handle is the expensive part of a turn with many
# idle operations. Perl code closes and replaces descriptors through the
# core, which counts each change, so a sweep is needed only after that
# count moves. C code that bypasses the core can close a descriptor
# unseen, so sweep at least once a second while the driver is active.
# Platforms whose core cannot count changes sweep whenever asked.
sub _io_sweep_due () {
    my $generation = _fd_generation();
    return 1 unless defined $generation;
    my $now = _now();
    return 0 if defined $SCHEDULER->{fd_generation}
        && $generation == $SCHEDULER->{fd_generation}
        && $now < $SCHEDULER->{fd_sweep_after};
    # Record the count before sweeping: a close during the sweep must
    # cause another one.
    $SCHEDULER->{fd_generation} = $generation;
    $SCHEDULER->{fd_sweep_after} = $now + 1;
    return 1;
}

sub _poll_io ($timeout, $probe = 0, $validate = 1) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    local $SCHEDULER->{wait_epoch} = _sched_get_epoch($SCHEDULER) // 0;
    die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
    die XPerl::Exception->_from_code('ERROR_ASYNC_IO_POLL_CLOSING') if _sched_get_closing($SCHEDULER);
    die XPerl::Exception->_from_code('ERROR_ASYNC_IO_POLL_DURING_EXPIRY') if _sched_get_preparing_expiry($SCHEDULER);
    return 0 if _get_state(_sched_get_root($SCHEDULER)) >= 2;
    if ($validate) {
        my @waiting = values %{_sched_get_io($SCHEDULER)};
        for my $task (@waiting) {
            die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
            my $io = _get_io($task) or next;
            unless (_io_valid($io)) {
                _finish($task, 3, _io_closed_error($io));
                $timeout = 0;
            }
        }
    }
    if ($probe) {
        _deliver_io_events() while keys(%{_sched_get_io_batches($SCHEDULER)}) && _get_state(_sched_get_root($SCHEDULER)) < 2;
        return 0 if _get_state(_sched_get_root($SCHEDULER)) >= 2;
    }
    elsif (keys %{_sched_get_io_batches($SCHEDULER)}) {
        _deliver_io_events();
        die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
        return 0;
    }
    my $waiting = keys %{_sched_get_io($SCHEDULER)} || _backend_pending();
    die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
    return 0 unless $waiting;
    $timeout = 0 if @{_sched_get_ready($SCHEDULER)};
    if (!defined $timeout || $timeout > 0) {
        # A signal handler may have added a timer since the driver chose
        # its delay. The native wait checks the epoch again at entry.
        my $now = _now();
        my ($known, $next) = _timer_next();
        my @deadlines = $known ? (defined $next ? ($next) : ())
            : map { _get_deadline($_) } values %{_sched_get_timers($SCHEDULER)};
        for my $deadline (@deadlines) {
            my $delay = $deadline - $now;
            $delay = 0 if $delay < 0;
            $timeout = $delay if !defined $timeout || $delay < $timeout;
        }
    }
    my $events = _sched_get_backend($SCHEDULER)->wait($timeout);
    die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
    if (!defined $events) {
        my $errno = 0 + $!;
        require Errno;
        return 0 if $errno == Errno::EINTR();
        $! = $errno;
        return -1 if $probe;
        die XPerl::Exception->_from_code('ERROR_ASYNC_IO_SYSTEM_FAILURE',
            operation => 'I/O wait', message => "$!", errno => $errno,
            transferred => 0, progress_known => 1);
    }
    # Keep one snapshot until delivery retires it. Polling again while it
    # is queued could collect the same unacknowledged native rows repeatedly.
    unless (@$events) {
        _poll_timers();
        die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
        return 0;
    }
    my $batch = {events => $events, next => 0, end => scalar @$events};
    _sched_get_io_batches($SCHEDULER)->{refaddr($batch)} = $batch;
    _deliver_io_events();
    if ($probe) {
        _deliver_io_events() while keys(%{_sched_get_io_batches($SCHEDULER)}) && _get_state(_sched_get_root($SCHEDULER)) < 2;
    }
    die _sched_get_backend_error($SCHEDULER) if _sched_has_backend_error($SCHEDULER);
    return 0;
}

# A zero-time probe may collect events for other operations. Deliver the
# outstanding observations, then take a fresh snapshot for this probe.
sub _io_probe ($handle, $interest) {
    my $task = _io_wait($handle, $interest, undef, undef, undef);
    defer {
        local $!;
        $task->cancel unless $task->completed || $task->failed;
    }
    my $result = _poll_io(0, 1);
    my $errno = 0 + $! if $result < 0;
    my $ready = $task->completed;
    if ($task->failed && defined _get_error($task)) {
        _set_failure_observed($task, 1);
        die _get_error($task);
    }
    if ($result < 0) { $! = $errno; return -1 }
    return $ready ? 1 : 0;
}

sub _run ($root) {
    state $next_scheduler_id = 0;
    die XPerl::Exception->_from_code('ERROR_ASYNC_RUN_TASK_REQUIRED') unless blessed($root) && $root->isa(__PACKAGE__);
    die XPerl::Exception->_from_code('ERROR_ASYNC_RUN_NESTED') if $SCHEDULER;
    return $root->result if _get_state($root) >= 2;
    # run delivers the root's outcome, whether by returning or throwing.
    _set_failure_observed($root, 1);
    # Hold signals for the whole run. Task bodies run in their own contexts
    # and receive them normally; the driver delivers its own at the top of
    # each turn.
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    local $@;
    local ${^ERROR_OBJ};
    local $SCHEDULER = _sched_new(id => ++$next_scheduler_id, root => $root,
        ready => [], timers => {}, io => {}, io_batches => {}, epoch => 0);
    my $ok = eval {
        _sched_set_backend($SCHEDULER, _existing_backend());
        _enqueue($root);
        while (_get_state($root) < 2) {
            # The core runs turns while a task is ready. Each delivers
            # signals, finishes due timers, pumps I/O and runs one task.
            last unless _run_ready($root);
            my $idle_epoch = _sched_get_epoch($SCHEDULER);
            if (keys(%{_sched_get_io_batches($SCHEDULER)}) || keys %{_sched_get_timers($SCHEDULER)} || keys %{_sched_get_io($SCHEDULER)} || _backend_pending()) {
                # The heap answers unless a deadline object needs a scan.
                my ($known, $next) = _timer_next();
                unless ($known) {
                    for my $task (values %{_sched_get_timers($SCHEDULER)}) {
                        $next = _get_deadline($task)
                            if !defined $next || _get_deadline($task) < $next;
                    }
                }
                my $delay = defined $next ? $next - _now() : undef;
                $delay = 0 if defined $delay && $delay < 0;
                if (keys(%{_sched_get_io_batches($SCHEDULER)}) || keys %{_sched_get_io($SCHEDULER)} || _backend_pending()) {
                    _owner_settle_due();
                    # A pending handler may publish a result: run it before deciding.
                    _dispatch_signals();
                    next if @{_sched_get_ready($SCHEDULER)} || _sched_get_epoch($SCHEDULER) != $idle_epoch;
                    _poll_io($delay, 0,
                        ref(_sched_get_backend($SCHEDULER)) ne 'XPerl::Task::Backend::Libuv'
                            || _io_sweep_due());
                }
                elsif (defined $delay && $delay > 0) {
                    _owner_settle_due();
                    # A pending handler may publish a result: run it before deciding.
                    _dispatch_signals();
                    next if @{_sched_get_ready($SCHEDULER)} || _sched_get_epoch($SCHEDULER) != $idle_epoch;
                    local $SCHEDULER->{wait_epoch} = $idle_epoch;
                    local $SCHEDULER->{wait_until} = $next;
                    _sleep($delay);
                }
            }
            elsif (_get_state($root) < 2) {
                _owner_settle_due(1);
                # A pending handler may publish a result: run it before deciding.
                _dispatch_signals();
                next if @{_sched_get_ready($SCHEDULER)} || _sched_get_epoch($SCHEDULER) != $idle_epoch;
                die XPerl::Exception->_from_code('ERROR_ASYNC_RUN_STALLED');
            }
        }
        1;
    };
    my $error = _sched_has_backend_error($SCHEDULER) ? _sched_get_backend_error($SCHEDULER)
        : !$ok ? (${^ERROR_OBJ} // $@)
        : _get_state($root) == 3 ? _get_error($root) : undef;
    # The default driver owns tasks it starts. Unfinished tasks unwind when
    # the root finishes, rather than retaining an abandoned execution stack.
    my $cleanup_failure;
    _sched_set_closing($SCHEDULER, 1);
    # Unwinding an I/O operation also cancels its private readiness task.
    # Cancelling removes tasks from the registry, so work on a copy.
    my @unfinished = _sched_registered_tasks($SCHEDULER);
    for my $task (@unfinished) {
        if (_get_state($task) >= 2) {
            delete $task->{notifying_waiters};
            next;
        }
        # Work the driver retires at close is cancelled, not failed, even
        # when cancel is interrupted and a fallback below retires it.
        _set_failure_observed($task, 1);
        my $cleaned = eval { $task->cancel; 1 };
        unless ($cleaned) {
            my $failure = ${^ERROR_OBJ};
            $cleanup_failure //= $failure;
            if (_get_state($task) < 2 && _get_group($task)) {
                try { XPerl::Task::Group::_cancel($task, $failure) }
                catch ($cause, $exception) { $cleanup_failure //= $exception }
            } elsif (_get_state($task) < 2 && _get_channel_op($task)) {
                # Channel operations have no Perl body to unwind. If a signal
                # interrupted cancel before its native transaction, retire
                # the ticket so it cannot consume a message in a later run.
                try { _channel_cancel($task, $failure) }
                catch ($cause, $exception) { $cleanup_failure //= $exception }
            } elsif (_get_state($task) < 2 && _get_collection($task)) {
                # Collection cancellation has no execution stack or user
                # cleanup to repeat. Retire its result if an interruption
                # prevented cancel from reaching native publication.
                eval { _publish_collection($task, 3, $failure); 1 };
            }
        }
    }
    # A signal can interrupt settlement after its terminal state is stored.
    # Finish retiring those registrations even though cancel now skips them.
    if (my $interrupted = _sched_delete_interrupted_io($SCHEDULER)) {
        for my $token (keys %$interrupted) {
            my $task = $interrupted->{$token};
            my $cleaned = eval {
                _sched_get_backend($SCHEDULER)->release($token, 'cancelled');
                _delete_io($task);
                _delete_request($task);
                _delete_waiters($task);
                delete _sched_get_io($SCHEDULER)->{$token};
                _sched_unregister_task($SCHEDULER, $task);
                delete _sched_get_timers($SCHEDULER)->{refaddr($task)};
                1;
            };
            $cleanup_failure //= ${^ERROR_OBJ} // $@ unless $cleaned;
        }
    }
    my $discarded = eval { _sched_delete_io_batches($SCHEDULER); 1 };
    $cleanup_failure //= ${^ERROR_OBJ} // $@ unless $discarded;
    if (my $backend = _sched_delete_backend($SCHEDULER)) {
        my $closed = eval { $backend->close; 1 };
        $cleanup_failure //= ${^ERROR_OBJ} // $@ unless $closed;
    }
    $error = _sched_get_backend_error($SCHEDULER) if !defined $error && _sched_has_backend_error($SCHEDULER);
    _propagate($error) if defined $error;
    _propagate($cleanup_failure) if defined $cleanup_failure;
    return $root->result;
}

1;

=head1 NAME

XPerl::Task - experimental cooperative async executions

=head1 SYNOPSIS

    use async;
    no warnings 'experimental::builtin';

    async sub fetch ($id) {
        await XPerl::Task->delay(0.01);
        return "user $id";
    }

    async sub main () {
        my $a = fetch(1);
        my $b = fetch(2);
        return [await $a, await $b];
    }

    my $users = run(main());

=head1 EXECUTION

See L<perlasynctut> for complete examples and L<perlasync> for an overview
of the async language features and I/O APIs.

An async call returns a task object. The body runs with its own Perl
call stack in the context determined at the call site. See
L<perlasync/Creation, arguments and return values>.

C<await> returns a completed task's saved values or raises its exception.
If the task is unfinished, it suspends the current execution. Ordinary
nested Perl helpers may await without being declared async themselves.

If a task body throws, C<await>, C<run> and C<result> forward the same
exception with its original stack. Hooks run when the exception is first
delivered. An uncaught error is reported to STDERR even if it passed
through other tasks on its way out. When a producer rejects a task with
a string or user reference, each observer receives ordinary exception
delivery for that value. See L<perlexcept>.

A failure that nothing awaits, collects or reads with C<result> is
reported as an C<async> warning when the task is freed. C<detach> marks
a task whose failure the caller accepts, and returns the task. It has no
other effect. See L<perlasync/Unobserved failures>.

C<cede;> gives other ready tasks a scheduling opportunity. It puts the
current task at the back of the ready queue without creating a timer or
dependency. A lone task can resume immediately. C<cede> accepts no
values and returns C<undef> in scalar context or an empty list in list
context. C<use async> and C<use xperl> import this builtin. Ordinary Perl
helpers can import it explicitly with C<use builtin 'cede'>. Native callbacks
and C<defer> blocks cannot suspend this way.

Inside a generator body, C<yield> sends values to its caller. C<cede> gives
the scheduler a turn without producing generator values. A direct call from
a task relays that handoff and continues waiting for an actual generator
value. C<await XPerl::Task-E<gt>delay(0)> retains its timer behavior: it
gives other tasks a turn as C<cede> does, but makes a task and a timer to
do it, and costs several times as much.

The call retains argument aliases. A signature binds its parameters when
the task starts. Lexical variables, closure bindings and supported dynamic
localizations survive suspension. See L<perlgenerator> for localization
restrictions. An unsupported active localization rejects the wait before
registering a dependency. The execution can catch that exception and retry
after leaving the offending scope.

Each task starts with undefined regex captures. Later matches and their
captures survive suspension independently of other tasks. An empty pattern
uses that task's previous match, rather than its caller's. The regex
restrictions described in L<perlgenerator> apply to unfinished awaits too.

This is a prototype, not a stable public API. Task fields and the private
execution methods are implementation details. There is no parallel Perl
execution within a driver and no scheduling check in ordinary opcode
dispatch.

Named recursive calls create tasks normally. C<__SUB__> currently refers to
the underlying Perl body, so invoking it bypasses task creation. Recursive
async code must use its declared name in this prototype.

C<my async sub> and C<state async sub> follow the usual lexical-sub scope
and closure rules. Calling either returns a task. A C<my> declaration
creates a new lexical function each time execution reaches it, while a
C<state> declaration keeps its function and its state between calls.

    sub make_adder ($offset) {
        my async sub add ($value) {
            return $offset + $value;
        }
        return \&add;
    }

For named lexical recursion, forward-declare with C<my sub name;> before
the C<async sub name (...) { ... }> definition. Async declarations require
a body and cannot expose an lvalue result through their returned task.

C<async multi sub> defines an asynchronous multisub. Every clause in the
group must use that spelling. Calling the multisub returns a task, and
argument dispatch happens when the task starts. Clause guards and bodies
can await. A no-match failure belongs to the task and reports the original
call location when propagated by C<run> or C<await>.

=head1 METHODS

C<async method> defines a method whose calls return tasks. The body has
normal C<$self>, field access, signatures and C<SUPER> lookup. Roles may
provide async methods, and C<my async method> and C<state async method>
define private lexical methods. Anonymous C<async method> expressions
create method references.

    class Counter {
        field $value = 0;
        async method add($amount) {
            await XPerl::Task->delay(0.01);
            return $value += $amount;
        }
    }

Each call keeps its receiver alive and captures the receiver's value
before saving the creator's environment. Reassigning the caller's scalar
does not change a pending call. C<$self> and field access use that same
captured object. Other arguments retain the usual async alias semantics.

C<async multi method> dispatches over the arguments after C<$self>. Every
clause must be async, and both guards and bodies may await.

Automatic C<DESTROY> and C<TEARDOWN> hooks require synchronous cleanup and
cannot be async. Their callers discard return values and cannot await a
task. A private lexical helper with either name does not register a hook.

References to an undefined name or an ordinary forward declaration
identify the task factory once its async definition is installed.
Redefining an existing function keeps the usual Perl behavior: old
references retain the previous definition. Callbacks while installing a
package definition receive its callable factory too.

=head1 DEFAULT DRIVER

The built-in C<run($task)> drives its root and tasks scheduled within that
run. Ready tasks run in queue order until they await or finish. A task
created inside an active run joins its ready queue. Outside a run, a new
task stays unstarted until passed to C<run> or awaited by a running task.
Unrelated tasks created outside the run are left alone.

The driver returns the root's value or raises its exception. When the root
finishes, it cancels unfinished work belonging to that run. Cleanup-created
tasks remain unstarted and may be run later. Cleanup follows the generator
warning rules. An escaping exception is propagated after the other tasks
have unwound. The root's failure takes precedence over cleanup failures.

Nested calls to the default driver are rejected. A new interpreter starts
with a fresh driver. Tasks and their saved executions cannot be transferred
between interpreters.

The driver supports task dependencies, timers and the socket and pipe
operations in L<XPerl::Async::IO>. Supported Linux and Windows MSVC builds
use the bundled libuv event backend, described in
L<XPerl::Task::Backend::Libuv>. Other builds use L<IO::Poll> through
L<XPerl::Task::Backend::Poll>. A child process with inherited
native state uses the fallback, as does C<PERL_SIGNALS=unsafe> mode.
The same wait covers timers and notifications from the disk and DNS
workers. The driver wakes the tasks that can now make progress.
It delivers queued I/O observations in slices, checking timers before each
slice and allowing a ready task to run between them. An observation does
not make its task terminal. Cancellation or expiry can win while delivery
is queued. Explicit zero-time I/O probes process outstanding observations
and take a fresh snapshot before returning.

Slicing limits the ordinary driver's row examinations. It does not impose
a wall-clock bound on native polling, timer handling, callbacks or an
explicit synchronous probe. Perl code still needs to return, await or
otherwise yield control for other tasks to run.

Ordinary blocking Perl I/O is unchanged. Timers use the system's monotonic
clock. On platforms without one, C<delay> uses Time::HiRes, with a
wall-clock fallback, so it requires that extension, as do timer-only waits
on builds without the libuv backend. Native timer-only waits observe signal-driven task
publication without creating a libuv loop. On fallback builds, a result
published by a signal handler just before a timer-only sleep may wait until
that sleep ends. Other drivers can use the same private execution
operations; those operations are experimental too.

A child forked inside a run inherits that run, but not the native service
behind its I/O. If the run has used native I/O, the child's next use of the
event backend raises C<ERROR_ASYNC_LIBUV_FORKED> rather than touch state the
parent still owns. That includes the cleanup after the child's root returns,
which cancels the inherited operations. Nothing the child does affects the
parent's pending operations. Once the inherited run has failed, the child
can start a new run, which uses the fallback backend. Where possible, fork
before starting a run, as L<XPerl::Async::IO::Disk> advises for the native
workers.

=head1 OPERATIONS

C<XPerl::Task-E<gt>resolved($value)> creates an available result.
C<XPerl::Task-E<gt>rejected($exception)> creates a failed result.
C<XPerl::Task-E<gt>delay($seconds)> creates a timer which completes with
undef. The delay must be nonnegative.

=head2 Collecting results

C<collect(@tasks)>, imported by C<use async> or C<use xperl>, is equivalent
to C<XPerl::Task-E<gt>all(@tasks)>. Both return a task to await.
C<collect(%tasks)> instead produces a hash reference with the same keys
and the input tasks' scalar results as values. C<collect> accepts explicit
array and hash references too. Its inputs are captured when it is called.

C<XPerl::Task-E<gt>all(@tasks)> returns a task whose result is an array
reference containing all the values saved by each input, in argument order.
An empty list contributes no elements. A returned C<undef> or array
reference contributes one element. Repeating an input repeats its values
at that position and runs the task once.
The collection fails with the first input failure it observes, without
waiting for the remaining results. When several inputs have already failed,
there is no guarantee that the earliest failure in time is observed first.

C<XPerl::Task-E<gt>all_settled(@tasks)> waits for every input to become
terminal. Its result is an array reference of the original input tasks in
argument order. Inspect C<completed> or C<failed>, then use C<result> to
obtain a value or propagate that input's exception. The collection does not
read or propagate failed inputs' exceptions itself.

    my $values = await XPerl::Task->all(operation_a(), operation_b());
    my ($a, $b) = @$values;

Both methods validate and retain a snapshot of their arguments. They return
pending tasks, including for an empty input list, which completes with an
empty array reference when driven. Driving a collection enrolls its inputs
in the current run, including tasks created before that run. Enrollment
finishes before an observed input failure is published.

The inputs are borrowed. Failure or cancellation of a collection removes
its subscriptions without cancelling those inputs. Cancellation prevents
further enrollment but does not revoke inputs already admitted to the run.
The default driver's lifetime rules apply independently: if the collection
is the root, its completion ends the run and cancels unfinished participating
tasks. Await the collection inside a longer-lived root when other work must
continue after its failure. A collection releases retained inputs when it
becomes terminal. C<all_settled> deliberately retains them in its result.

=head2 Racing results

C<XPerl::Task-E<gt>race($first, @others)> returns a task which supplies the
first terminal input outcome it observes. A successful input supplies its
value, including C<undef>; a failed input supplies its exception. At least
one input is required. This is an observation order, not a comparison of
when external events physically occurred. Inputs already terminal when
enrollment begins are observed in argument order.

    my $value = await XPerl::Task->race(operation_a(), operation_b());

Like the other collections, a race enrolls its input snapshot before
publishing its outcome. Losing inputs are borrowed: they remain usable
after the race ends or is cancelled. Finishing a root race ends the default
driver's run, which separately cancels unfinished participating tasks.
Once a race has an outcome it counts as observing every input, so a
losing input that fails afterwards is not reported as an unobserved
failure.
Use a longer-lived root when losing operations need to continue.

A race can complete through one independent alternative even if another
input depends on its awaiting task. For example, a timer can release that
wait. The driver checks the dependency graph for circular waits, accounting
for the different completion rules of races and all-input collections.
Dependencies hidden inside external producers are not visible to this check.

=head2 Observer timeouts

C<$task-E<gt>with_timeout($seconds)> returns a distinct task which observes
the source result with a private deadline. The observer preserves every
value the source returned, including an empty list. A list reader gets
all those values, and a scalar reader gets the last value or C<undef>.
A source failure propagates as it would under C<await>. Expiry fails the
observer with C<ERROR_ASYNC_TASK_TIMEOUT>, an
C<XPerl::Diagnostic::Error::Async::Timeout> diagnostic. Its C<seconds>
parameter records the requested duration.

    my $value = await $shared_lookup->with_timeout(0.5);

The duration must be a nonnegative finite number. It starts when
C<with_timeout> is called, including time before the observer is driven.
If the source is already terminal when the observer first executes, that
outcome wins even if the deadline has passed. Otherwise an expired deadline
can fail the observer without starting its source.

Expiry is cooperative. A source may complete after the deadline but before
the driver next observes expiry. This method supplies an observed outcome;
it does not interrupt a running Perl body or impose a hard elapsed-time
limit. Timers use the driver's monotonic clock when available, with its
wall-clock fallback otherwise.

An expired observer counts as observing its source, so a source that
fails after the deadline is not reported as an unobserved failure. Code
that must learn of that failure can still await the source.

The observer owns its private deadline and waiting relationship. Completion,
failure and cancellation retire both. They do not cancel the borrowed
source or affect another observer. The default driver still cancels
unfinished participating tasks when its root ends. Keep the root alive if
the source must continue after a timeout.

Validation uses the base C<Scalar::Util> and C<POSIX> modules; timers require
C<Time::HiRes>.

=head2 Supplying a result

C<my ($task, $resolver) = XPerl::Task-E<gt>deferred> creates a pending
result for a library to settle later. Pass the task to consumers and keep
the resolver with the producer. C<$resolver-E<gt>resolve($value)> supplies
its value, and C<$resolver-E<gt>reject($exception)> supplies its failure.
Both return true if they settle the task, or false if it is already
terminal. Settlement makes observers runnable; it does not call them.

The resolver keeps the task alive. Dropping the last reference to an
unsettled resolver fails its task with an
C<XPerl::Diagnostic::Error::Async::Abandoned> diagnostic. Cancelling the
task or ending its scheduler run makes later settlement return false.
Resolvers and tasks cannot be transferred between interpreters. See
L<XPerl::Task::Resolver> for producer ownership and cleanup rules.

C<$task-E<gt>state> returns C<pending>, C<waiting>, C<completed> or
C<failed>. C<running> identifies execution inside the task's body.
C<completed> and C<failed> test terminal states, and C<finished> is true in
either of them. A task that completes with an empty list or C<undef> is
finished like any other. C<result> reads a completed value, rethrows a
failure, or raises an exception if the task is unfinished. Iterators and
generators also have C<finished>, with the same meaning.

C<$task-E<gt>cancel> explicitly unwinds an unstarted or suspended task.
Cancelling a task which awaits another task removes only its own waiting
relationship. The shared task and its other observers continue normally.
Cancellation remains terminal if it interrupts delivery of that shared
task's result.
Scope cleanup runs with that execution's bindings installed. Its waiters
receive an C<XPerl::Exception> containing an
C<XPerl::Diagnostic::Error::Async::Cancelled> diagnostic, or an optional exception
passed to C<cancel>. Cancellation is terminal, even if cleanup reports an
error. Repeating it on a terminal task has no effect. Cancelling the
running task, from its own body or from a signal handler or callback that
interrupted it, records the request. The task is cancelled when it next
suspends, or keeps its result if it returns first.

C<< $task->owned_by($owner) >> binds a pending task to the object that
owns it and returns the task. The owner must be a reference. While the
task is suspended, its own references to the owner are weak, so a pending
task does not keep its owner alive. When the owner is freed, the task is
cancelled at the driver's next turn instead of resuming. Tasks that an
owned task creates while it runs, such as the async methods it awaits and
the I/O operations they start, belong to the same owner. A task keeps its
first owner. See L<perlasync/Tasks owned by an object>.

=head1 GENERATORS

Ordinary generator calls made from a task automatically relay pending
awaits and scheduling yields. They preserve scalar/list/void context and
argument aliases, returning the generator's yielded values or final result.
Each call holds an exclusive claim through suspension. Cancellation releases
the claim, and a later call can continue the saved wait without inventing
its result. A borrowed awaited task is not cancelled with its caller.

A generator called from a task can call other generators, and an await in
any of them suspends the task. If the task or one of those generators
cannot be suspended at the point of its call, for example inside
C<local %SIG>, the error is raised at that call. The generator which
was waiting keeps its wait for a later caller.

Inside tasks, lazy C<for> loops over C<iter($generator)> relay pending waits
and C<cede> too. The loop retains its pending pull through suspension and
releases it on unwind. Each variable in a multi-variable loop is bound
before pulling the next item. C<last> stops pulling, and the
generator keeps queued values for another loop. Cancelling a loop releases
its generator claim while leaving borrowed dependencies available.

Outside a task, direct calls and iteration cannot relay pending waits.

=head1 NATIVE BOUNDARIES

The saved execution contains Perl frames, not native C frames. An unresolved
await inside an XS, sort, regex or similar native callback is rejected.
Awaiting an already available result there is permitted because it does not
suspend. The owning execution loop enforces this distinction even when a
callback uses the same Perl stack.

Ordinary C<eval BLOCK> can span a wait. C<eval STRING> currently retains
compiler save entries which are not isolated, so an unresolved wait there
is rejected by the localization guard.

=head1 EVENT BACKEND INTERFACE

This section describes the private interface between the default driver
and its event backends. It is for debugging. Direct use is unsupported.
The interface is unstable and has no backward-compatibility guarantees.
See L<XPerl::Task::Backend::Libuv> and L<XPerl::Task::Backend::Poll> for
the two shipped backends.

=head2 Ownership

The driver keeps the ready queue, deadlines, cancellation, exceptions and
the decision to resume a task. Only the driver resumes Perl code. It
creates a backend when a run first registers I/O, and closes it when that
run ends. A timer-only run does not create one. At run entry the driver
reuses a facade for an existing native service which still has retirement
work, without creating a new service. A backend belongs to one interpreter.

Each registration gets a fresh token for the life of the run. A backend
may support readiness, completion or both. A readiness backend implements
C<watch>, and a completion backend implements C<submit>. Registering an
operation which the backend cannot accept fails that task.

=head2 Methods

=over 4

=item C<watch($token, $handle, $interest)>

Registers interest in reading, writing or both. Optional. Readiness
registrations are logically one-shot, although a native watcher may serve
later tokens.

=item C<submit($token, $request)>

Starts a backend-specific operation. Optional. Submission must not call
the scheduler or settle tasks. A backend queues immediate completions and
returns them from C<wait>.

=item C<wait($seconds)>

Returns a batch of event records. A zero timeout must not block, and an
undefined timeout permits an indefinite wait. An undefined return reports
an OS wait failure through C<$!>. The driver retries an interrupted wait.
A backend may throw an exception for other failures.

=item C<release($token, $reason)>

Removes logical interest. An unknown or already released token is
harmless. Registration may throw after partial initialization, so
C<release> must tolerate that case too.

=item C<close()>

Ends this run's association with the backend. The driver calls it after
retiring the run's registrations. A failure is reported as a cleanup
failure of the run.

=item C<needs_pump()>

Optional. Returns true when physical work or close callbacks need service
even though no task is waiting on the backend.

=item C<prepare_expiry(\@tokens)>

Optional. Withdraws the operations in a due timeout batch before the
driver settles them. See L</Timeout preparation>.

=item C<publish($task, $token, $payload)>

Optional. Atomically commits reserved input together with the task's
result and the notification of its waiters. The driver calls it for a
C<publish> record.

=back

=head2 Event records

C<wait> returns a fresh array reference of records. The backend must not
modify that array after returning it. An empty array means no events.
Each record is one of:

    [$token, 'ready']
    [$token, 'done',    $value]
    [$token, 'error',   $exception]
    [$token, 'publish', $payload]

Readiness tokens accept C<ready> or C<error>. Submitted operations accept
C<done>, C<error> or C<publish>. Any other combination fails the run.
Records for retired tokens are ignored, and the first accepted terminal
record for a token wins.

=head2 Delivery slices

The driver keeps the returned batch as a snapshot and examines at most 64
rows, C<_IO_DELIVERY_ROWS>, on an ordinary turn. Stale and duplicate rows
count toward that limit, so a cancelled batch cannot monopolize a turn.
Due timers are checked before each slice, and a ready task can run between
slices. Live rows keep their returned order.

A queued row is not a terminal result. Expiry or cancellation can retire
its token before its slice is delivered. Native read bytes stay unconsumed
until C<publish> accepts them.

The driver drains the snapshot before polling again, because a native
provider could otherwise return the same unacknowledged rows repeatedly.
New native arrivals wait while an older snapshot drains. The driver clears
handled slots as it goes, so payloads are freed during delivery rather
than all at the end.

An explicit zero-time probe is synchronous and is not limited to one slice.
It drains outstanding rows, takes a fresh zero-time snapshot for its newly
registered handle, and drains that too before returning.

If an exception interrupts a claimed row before its task settles, the run
fails. A one-shot producer cannot be required to return that row again.
An exception after a successful C<publish> does not undo the committed
result. When ordinary settlement is interrupted after its token was
removed, the driver keeps the task and retries the release during run
cleanup. A native backend therefore keeps the native identity until
retirement is safe.

=head2 Release reasons

The driver passes C<delivered> after a successful or failed delivery,
C<cancelled> when it withdraws interest, including timeout and run
teardown, and C<rejected> when C<watch> or C<submit> throws. Delivery does
not request cancellation. Rejection requires cleaning up any partial
initialization. Cancellation may request best-effort native cancellation,
but it does not permit freeing storage that native work still uses.

The driver retires a token before it calls C<release>, so a late result
cannot wake another task. A native backend still owns the request, its
buffers and handles until the operating system has finished with them. If
C<release> throws, the driver still wakes the waiters. A successful
operation then fails with the cleanup exception, and a failed operation
keeps its original exception.

=head2 Timeout preparation

Before settling due deadlines, the driver passes C<prepare_expiry> the
tokens of the whole batch observed at that clock reading. A backend which
needs final timeout metadata must withdraw all of those operations before
it pumps a shared native loop. It may then collect native-only callbacks,
but it must not run Perl continuations. Polling the driver during
preparation is rejected.

The method returns undef when no exception needs replacing. Otherwise it
returns a hash reference mapping due tokens to final timeout exceptions.
The driver rejects a foreign token or an undefined exception, and installs
the complete map before it settles any task in the batch. A task which was
cancelled during preparation keeps its own result.

A preparation failure is fatal to the run, even when a probe's caller
catches it. The driver records the original error, rejects further native
admission and cleans up before reporting it.

=head2 Testing

Tests replace C<XPerl::Task::_new_backend>, C<_now> and C<_sleep> to drive
the scheduler with a fake backend and clock. A test completion backend can
return queued C<done> records from C<wait> without watching a handle.

=cut
