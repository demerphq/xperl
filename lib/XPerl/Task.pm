package XPerl::Task;

use v5.40;
use feature qw(async defer try);
no warnings qw(experimental::builtin experimental::defer);
use builtin qw(blessed refaddr weaken cede);
use constant { _READ => 1, _WRITE => 2, _IO_DELIVERY_ROWS => 64 };
use Config ();
use XPerl::Exception ();

our $VERSION = '0.01';
our $SCHEDULER;
our $REGISTRATION_OWNER;
our $SIGNAL_HOLD;    # this execution's signal hold count, set up by the core
my %OWNED;           # owned tasks, held weakly: see _owner_settle_due

sub _with_registration_owner ($owned, $factory) {
    local $REGISTRATION_OWNER = $owned;
    return $factory->();
}

sub _register ($task) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    # Work started by a task bound to an owner belongs to that owner too:
    # the methods it awaits and the I/O they start. Each is cancelled with it.
    if ($SCHEDULER and my $current = $SCHEDULER->{current}) {
        _bind_owner($task, $current->{owner}) if defined $current->{owner};
    }
    # Record private factory results before enrollment can expose them to
    # the driver. The caller can unwind them even if the factory throws.
    push @$REGISTRATION_OWNER, $task if $REGISTRATION_OWNER;
    if ($SCHEDULER) {
        _enqueue($task);
    }
    return $task;
}

sub owned_by ($self, $owner) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_OWNER') unless ref $owner;
    _bind_owner($self, $owner);
    return $self;
}

sub _bind_owner ($task, $owner) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    return if $task->{state} >= 2 || defined $task->{owner};
    weaken($task->{owner} = $owner);
    _owner_track($owner, $task);
    _fiber_owner($task->{fiber}, $owner) if $task->{fiber};
    weaken($OWNED{refaddr($task)} = $task);
}

# Owned tasks, held weakly. At each suspension an execution weakens the
# references to its owner that only it holds. One that other code also
# held, through a closure handed to a caller for example, stays strong.
# If the other code lets go while the task waits, the owner would live
# until the task resumes, which for an idle connection may be never. The
# driver checks for that once a second while it is idle, and before it
# reports that nothing can run.
sub _owner_settle_due ($force = 0) {
    return unless %OWNED;
    my $now = _now();
    return if !$force && defined $SCHEDULER->{owner_settle_after}
        && $now < $SCHEDULER->{owner_settle_after};
    $SCHEDULER->{owner_settle_after} = $now + 1;
    for my $id (keys %OWNED) {
        my $task = $OWNED{$id};
        if (!defined $task || $task->{state} >= 2) {
            delete $OWNED{$id};
            next;
        }
        _owner_settle($task->{fiber}) if $task->{fiber};
    }
}

# Called by the owner's free magic with its pending tasks. The owner is
# still being freed, so only mark the tasks and let the driver cancel them.
sub _owner_freed (@tasks) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    for my $task (@tasks) {
        next if $task->{state} >= 2;
        $task->{owner_gone} = 1;
        next unless $SCHEDULER && !$SCHEDULER->{closing};
        push @{$SCHEDULER->{ready}}, [$task, 'orphan'];
        ++$SCHEDULER->{epoch};
    }
}

sub _new ($fiber, $args) {
    return _register(bless {
        state => 0, fiber => $fiber, args => $args, waiters => [],
    }, __PACKAGE__);
}

# A native producer owns the work behind this task. It completes on the
# interpreter thread, without a suspended Perl body for the request itself.
sub _pending ($deadline = undef, $timeout_error = undef) {
    my $task = bless {state => 0, waiters => [], external => 1}, __PACKAGE__;
    if (defined $deadline) {
        $task->{deadline} = $deadline;
        $task->{timeout_error} = $timeout_error;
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
    my $task = bless {
        state => 0, waiters => [], external => 1, channel_op => $operation,
    }, $class;
    try {
        _channel_reserve($task) if $direction eq 'send';
        _register($task);
        return $task;
    }
    catch ($cause, $exception) {
        if ($task->{state} < 2 && $task->{channel_op}) {
            try { _channel_cancel($task, $exception) }
            catch ($cancel_cause, $cancel_exception) {
                _propagate(_poison_driver($cancel_exception));
            }
        }
        _propagate($exception);
    }
}

sub resolved ($class, $value = undef) {
    return bless {state => 2, value => $value, waiters => []}, $class;
}

sub rejected ($class, $error) {
    die 'A rejected task requires an exception' unless defined $error;
    return bless {state => 3, error => $error, waiters => []}, $class;
}

sub deferred ($class) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_DEFERRED_LIST_CONTEXT')
        unless wantarray;
    require XPerl::Task::Resolver;
    my $task = bless {state => 0, waiters => [], external => 1, deferred => 1}, $class;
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
    return _timeout_observer($self, $deadline, $error);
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
    return await $source if $source->{state} >= 2;
    die $error if $deadline <= _now();
    my $owned = [];
    # This finalizer runs after the primary cleanup handlers. Keep ownership
    # until then so an interruption before a primary handler is entered does
    # not leave its private task registered in a continuing run.
    defer {
        for my $task (reverse @$owned) {
            _retire_private($task) if $task->{state} < 2;
        }
    }
    my $timer = bless {
        state => 0, waiters => [], external => 1,
        deadline => $deadline, timeout_error => $error,
    }, __PACKAGE__;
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
        _retire_private($task) if $task->{state} < 2;
    }
}

sub _new_collection ($class, $mode, $inputs, $register = 1, $keys = undef) {
    my $task = bless {
        state => 0, waiters => [], external => 1,
        collection => {
            mode => $mode, inputs => $inputs, nodes => [], values => [],
            remaining => scalar @$inputs, cursor => 0, enrolled => 0,
        },
    }, $class;
    $task->{collection}{keys} = $keys if defined $keys;
    $task->{collection}{winner_unclaimed} = 1 if $mode eq 'first';
    try { _register($task) if $register }
    catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
    return $task;
}

# Inputs can have other observers. Retire only this collection's weak
# subscriptions, leaving the operations themselves owned by their callers.
sub _detach_collection ($data) {
    my %sources;
    for my $node (@{$data->{nodes}}) {
        next if $node->{state} >= 2;
        $node->{state} = 2;
        my $source = delete $node->{dependency};
        next unless defined $source && $source->{state} < 2;
        ++$source->{stale_waiters};
        $sources{refaddr($source)} = $source;
    }
    _compact_waiters($_) for values %sources;
}

sub _settle_collection ($task, $data) {
    return if $task->{state} >= 2 || !$data->{enrolled};
    if ($data->{mode} eq 'first') {
        my $winner = $data->{winner} or return;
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
            @values{@{$data->{keys}}} = @$result;
            $result = \%values;
        }
        _publish_collection($task, 2, $result);
    }
}

sub _observe_collection ($source, $node) {
    my $task = $node->{collection_owner};
    return unless defined $task && $task->{state} < 2 && $node->{state} < 2;
    return if $source->{state} < 2;
    try {
        my $data = $task->{collection} or return;
        if ($data->{mode} eq 'first') {
            if (delete $data->{winner_unclaimed}) {
                # Fetching a value can run user code which completes another
                # input. Claim this observation in one hash operation before
                # fetching its payload, so reentrant observers cannot win too.
                my $state = $source->{state};
                my $value = $source->{$state == 3 ? 'error' : 'value'};
                return if $task->{state} >= 2;
                $data->{winner} = [$state, $value];
            }
        } elsif ($data->{mode} eq 'values' && $source->{state} == 3) {
            $data->{failure} = $source->{error} unless exists $data->{failure};
        } elsif (!exists $data->{failure}) {
            my $value = $data->{mode} eq 'tasks' ? $source : $source->{value};
            return if $task->{state} >= 2;
            $data->{values}[$node->{index}] = $value;
        }
        return if $task->{state} >= 2;
        $node->{state} = 2;
        delete $node->{dependency};
        --$data->{remaining};
        _settle_collection($task, $data);
    }
    catch ($cause, $exception) {
        return if $task->{state} >= 2;
        _propagate(_poison_driver($exception));
    }
}

# Queue activation rather than calling nested collections recursively.
# A finite slice also lets already enrolled inputs make progress while a
# large collection registers the rest of its snapshot.
sub _activate_collection ($task) {
    return if $task->{state} >= 2;
    my $data = $task->{collection} or return;
    my $inputs = $data->{inputs};
    my $end = $data->{cursor} + 64;
    $end = @$inputs if $end > @$inputs;
    for my $index ($data->{cursor} .. $end - 1) {
        return if $task->{state} >= 2;
        my $source = $inputs->[$index];
        my $node = _subscribe_collection($task, $data, $source, $index);
        return unless $node;
        if ($source->{state} < 2) {
            _compact_waiters($source) if $source->{stale_waiters};
            _enqueue($source);
        }
        _observe_collection($source, $node) if $source->{state} >= 2;
    }
    $data->{cursor} = $end;
    return if $task->{state} >= 2;
    if ($end < @$inputs) {
        push @{$SCHEDULER->{ready}}, [$task, 'collection'];
    } else {
        $data->{enrolled} = 1;
        _settle_collection($task, $data);
    }
}

sub delay ($class, $seconds) {
    die 'A task delay must be nonnegative' unless defined $seconds && $seconds >= 0;
    return _register(bless {
        state => 0, deadline => _now() + $seconds, waiters => [],
    }, $class);
}

sub _now () {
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
    my $waiting = defined $self->{dependency};
    my $state = $self->{state};
    return $waiting ? 'waiting' : 'pending' if $state < 2;
    return (qw(pending waiting completed failed))[$state];
}
sub running ($self) { return !!$self->{running} }
sub completed ($self) { return $self->{state} == 2 }
sub failed ($self) { return $self->{state} == 3 }
sub result ($self) {
    _propagate($self->{error}) if $self->{state} == 3;
    die 'Task has not completed' unless $self->{state} == 2;
    return $self->{value};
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

sub _backend_pending () {
    my $backend = $SCHEDULER->{backend} or return 0;
    return $backend->can('needs_pump') && $backend->needs_pump;
}

sub _enqueue ($task) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    return if $SCHEDULER->{closing};
    return if $task->{state} >= 2 || $task->{queued};
    ++$SCHEDULER->{epoch};
    my $event_task = exists $task->{io} || exists $task->{request};
    if ($event_task) {
        die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
        die 'Cannot register I/O during deadline preparation' if $SCHEDULER->{preparing_expiry};
    }
    $SCHEDULER->{tasks}{refaddr($task)} = $task;
    if ($task->{state} >= 2) {
        delete $SCHEDULER->{tasks}{refaddr($task)};
        return;
    }
    if (my $collection = $task->{collection}) {
        try { _queue_collection($task, $collection) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
        return;
    }
    if ($task->{channel_op}) {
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
    if ($task->{group}) {
        try { _group_queue($task) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
        return;
    }
    if ($task->{external}) {
        $SCHEDULER->{timers}{refaddr($task)} = $task if exists $task->{deadline};
        return;
    }
    if ($event_task) {
        return if exists $task->{token};
        if (exists $task->{request} && defined $task->{deadline} && $task->{deadline} <= _now()) {
            _finish($task, 3, $task->{timeout_error});
            return;
        }
        if ($task->{io} && !_io_valid($task->{io})) {
            _finish($task, 3, _io_closed_error($task->{io}));
            return;
        }
        local $@;
        local ${^ERROR_OBJ};
        my $ok = eval {
            my $backend = $SCHEDULER->{backend} //= _new_backend();
            die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
            my $token = $task->{token} = ++$SCHEDULER->{next_token};
            $SCHEDULER->{io}{$token} = $task;
            $SCHEDULER->{timers}{refaddr($task)} = $task if exists $task->{deadline};
            if (my $io = $task->{io}) {
                die 'The event backend cannot watch filehandles' unless $backend->can('watch');
                die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
                $backend->watch($token, $io->{handle}, $io->{interest});
            }
            else {
                die 'The event backend cannot submit I/O requests' unless $backend->can('submit');
                die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
                $backend->submit($token, $task->{request});
            }
            1;
        };
        _finish($task, 3, ${^ERROR_OBJ} // $@, 'rejected') unless $ok;
        return;
    }
    if (exists $task->{deadline}) {
        $SCHEDULER->{timers}{refaddr($task)} = $task;
        return;
    }
    _queue_runnable($task);
}

sub _queue_runnable ($task) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    return if $SCHEDULER->{closing} || $task->{state} >= 2 || $task->{queued}
        || defined $task->{dependency};
    $task->{queued} = 1;
    push @{$SCHEDULER->{ready}}, $task;
}

sub _compact_waiters ($source) {
    return if $source->{state} >= 2 || $source->{editing_waiters};
    my $stale = $source->{stale_waiters} // 0;
    my $queue = $source->{waiters} // return;
    my $length = @$queue;
    return unless $stale >= 32 && $stale * 2 >= $length;
    local $source->{editing_waiters} = 1;
    delete $source->{stale_waiters};
    my $retained = 0;
    # Compact the original prefix. A signal handler can settle the source
    # while we work, so do not reinstall an array that _wake has detached.
    for my $index (0..$length-1) {
        my $waiter = $queue->[$index];
        next unless defined $waiter && $waiter->{state} < 2
            && (refaddr($waiter->{dependency}) // 0) == refaddr($source);
        weaken($queue->[$retained] = $waiter) if $retained != $index;
        ++$retained;
    }
    splice @$queue, $retained, $length - $retained;
}

# The dependency marks waiting. Waking a task never writes its numeric
# state, so a signal handler's cancellation cannot be overwritten here.
sub _resume_waiter ($source, $waiter) {
    return unless defined $waiter && $waiter->{state} < 2
        && (refaddr($waiter->{dependency}) // 0) == refaddr($source);
    if (exists $waiter->{collection_owner}) {
        _observe_collection($source, $waiter);
        return;
    }
    delete $waiter->{dependency};
    if ($source->{state} == 3) { $waiter->{resume_error} = $source->{error} }
    else { $waiter->{resume_value} = $source->{value} }
    # Fetching the result can run user code or a signal handler. A task
    # cancelled during that handoff keeps its terminal state and result.
    if ($waiter->{state} >= 2) {
        delete $waiter->{resume_value};
        delete $waiter->{resume_error};
        return;
    }
    # A suspended waiter already belongs to this run. Do not reacquire
    # registry ownership after a signal handler has cancelled it.
    _queue_runnable($waiter);
}

sub _poison_driver ($failure) {
    return $failure unless $SCHEDULER;
    $SCHEDULER->{backend_error} //= $failure;
    return $SCHEDULER->{backend_error};
}

sub _has_live_waiters ($task) {
    my $id = refaddr($task);
    for my $key (qw(waiters notifying_waiters)) {
        for my $waiter (@{$task->{$key} // []}) {
            next unless defined $waiter && $waiter->{state} < 2;
            next if exists $waiter->{collection_owner}
                && (!defined $waiter->{collection_owner}
                    || $waiter->{collection_owner}{state} >= 2);
            return 1 if (refaddr($waiter->{dependency}) // 0) == $id
                || $key eq 'notifying_waiters';
        }
    }
    return 0;
}

sub _wake ($task) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    my $waiters = $task->{waiters};
    return unless $waiters && @$waiters;
    my ($ok, $failure, $handoff_failed, $done, $current, $current_live);
    $done = 0;
    {
        local $@;
        local ${^ERROR_OBJ};
        $ok = eval {
            $task->{notifying_waiters} = $waiters;
            delete $task->{stale_waiters};
            delete $task->{waiters};
            for my $waiter (@$waiters) {
                $current = $waiter;
                $current_live = defined $waiter && $waiter->{state} < 2
                    && (refaddr($waiter->{dependency}) // 0) == refaddr($task);
                my ($resumed, $resume_failure);
                {
                    local $@;
                    local ${^ERROR_OBJ};
                    $resumed = eval { _resume_waiter($task, $waiter); 1 };
                    $resume_failure = ${^ERROR_OBJ} // $@ unless $resumed;
                }
                if (!$resumed && defined $waiter && $waiter->{state} >= 2) {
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
                    && $current->{state} >= 2;
                if (!$current_delivered && defined $current) {
                    for my $ready (@{$SCHEDULER ? $SCHEDULER->{ready} // [] : []}) {
                        if (refaddr($ready) == refaddr($current)) {
                            $current_delivered = 1;
                            last;
                        }
                    }
                }
                $lost = ($handoff_failed || $current_live)
                    && defined $current && $current->{state} < 2
                    && !$current_delivered;
                for my $index ($done .. $#$waiters) {
                    my $waiter = $waiters->[$index];
                    next if defined $waiter && defined $current
                        && refaddr($waiter) == refaddr($current)
                        && $current_delivered;
                    next unless defined $waiter && $waiter->{state} < 2;
                    if ((refaddr($waiter->{dependency}) // 0) == refaddr($task)) {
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

sub _finish ($task, $state, $value, $release = 'cancelled') {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    return 0 if $task->{state} >= 2 || $task->{settling};
    my $grouped = $task->{group_owner} || $task->{group};
    local $task->{settling} = $grouped ? 0 : 1;
    return 0 if $task->{state} >= 2;
    if ($SCHEDULER) {
        ++$SCHEDULER->{epoch};
        # A caught exception can interrupt settlement after the terminal
        # state is stored but before the timer is removed. The next poll
        # must visit that entry to retire it.
        delete $SCHEDULER->{timer_hint} if $SCHEDULER->{timer_hint}
            && exists $task->{deadline}
            && exists $SCHEDULER->{timers}{refaddr($task)};
    }
    if (defined(my $token = delete $task->{token})) {
        # A late completion can arrive after cancellation or timeout.
        # Retire the token before telling the backend to release its interest.
        delete $SCHEDULER->{io}{$token};
        local $@;
        local ${^ERROR_OBJ};
        my $retired = eval { $SCHEDULER->{backend}->release($token, $release); 1 };
        # Release can throw before native retirement. Cleanup owns a retry
        # even when this task becomes terminal before the run ends.
        $SCHEDULER->{interrupted_io}{$token} = $task unless $retired;
        if (!$retired && $state == 2) {
            # An operation that already failed keeps its original exception.
            # In either case its waiters must still get a terminal result.
            $value = ${^ERROR_OBJ} // $@;
            $state = 3;
        }
    }
    if ($state == 2 && $SCHEDULER && exists $SCHEDULER->{backend_error}
        && exists $SCHEDULER->{tasks}{refaddr($task)}) {
        $state = 3;
        $value = $SCHEDULER->{backend_error};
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
                $task->{$state == 2 ? 'value' : 'error'} = $value;
                $task->{state} = $state;
            }
            my $dependency = delete $task->{dependency};
            if (defined $dependency) {
                if ($dependency->{state} < 2) {
                    ++$dependency->{stale_waiters};
                    _compact_waiters($dependency);
                }
            }
            delete $task->{resume_value};
            delete $task->{resume_error};
            delete $task->{args};
            delete $task->{fiber};
            delete $task->{io};
            delete $task->{request};
            _wake($task);
            if ($SCHEDULER) {
                delete $SCHEDULER->{tasks}{refaddr($task)};
                delete $SCHEDULER->{timers}{refaddr($task)};
            }
            1;
        };
        $failure = ${^ERROR_OBJ} // $@ unless $ok;
    }
    unless ($ok) {
        if ($SCHEDULER && $task->{state} >= 2) {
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
            delete $SCHEDULER->{tasks}{refaddr($task)};
            delete $SCHEDULER->{timers}{refaddr($task)}
                if exists $SCHEDULER->{backend_error};
            my $dependency = delete $task->{dependency};
            if (defined $dependency && $dependency->{state} < 2) {
                ++$dependency->{stale_waiters};
                local $@;
                local ${^ERROR_OBJ};
                eval { _compact_waiters($dependency); 1 };
            }
            for my $key (qw(dependency resume_value resume_error args fiber io request waiters notifying_waiters)) {
                local $@;
                local ${^ERROR_OBJ};
                eval { delete $task->{$key}; 1 };
            }
        }
        die $failure;
    }
    return 1;
}

sub cancel ($self, $error = undef) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    return if $self->{state} >= 2 || $self->{settling};
    if ($self->{running}) {
        # The caller may be a signal handler or a callback that interrupted
        # this task's body, or the body itself. None of them can unwind a
        # frame that is still executing, so cancel at the next suspension.
        $self->{cancel_request} //= $error
            // XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
        return;
    }
    return if $self->{closing};
    local $self->{closing} = 1;
    local $@;
    local ${^ERROR_OBJ};
    $error //= XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    if ($self->{group}) {
        XPerl::Task::Group::_cancel($self, $error);
        return;
    }
    if ($self->{channel_op}) {
        try { _channel_cancel($self, $error) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
        return;
    }
    if (my $collection = $self->{collection}) {
        try {
            _publish_collection($self, 3, $error);
            _detach_collection($collection);
        }
        catch ($cause, $exception) {
            # No Perl body needs unwinding here. Finish a cancellation
            # interrupted before publication, then report its original error.
            _publish_collection($self, 3, $exception) if $self->{state} < 2;
            _propagate(_poison_driver($exception));
        }
        return;
    }
    if ($self->{deferred}) {
        _cancel_deferred($self, $error);
        return;
    }
    my $fiber = delete $self->{fiber};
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
        if ($source->{state} < 2) {
            if (my $data = $source->{collection}) {
                if (exists $data->{failure}) {
                    $outcome = 3;
                } elsif ($data->{winner}) {
                    $outcome = $data->{winner}[0];
                } elsif ($data->{mode} eq 'first' && !$data->{cursor}
                         && $data->{winner_unclaimed}
                         && $data->{inputs}[0]{state} >= 2) {
                    # Enrollment observes the first input before installing
                    # any competing subscription. Its terminal state fixes
                    # the outcome even before its payload has been fetched.
                    $outcome = $data->{inputs}[0]{state};
                } else {
                    @inputs = @{$data->{inputs}};
                    $kind = $data->{mode};
                    if ($kind eq 'first') {
                        # Enrollment observes this terminal input before it
                        # can subscribe to anything later in the list. Earlier
                        # subscriptions can compete, but later ones cannot win.
                        for my $i ($data->{cursor} .. $#inputs) {
                            next if $inputs[$i]{state} < 2;
                            splice @inputs, $i + 1;
                            last;
                        }
                    }
                    $outcome = 2 unless @inputs;
                }
            } elsif (my $group = $source->{group}) {
                if ($group->{failed}) {
                    $outcome = 3;
                } else {
                    @inputs = values %{$group->{members}};
                    $kind = 'tasks';
                }
            } elsif (defined $source->{dependency}) {
                @inputs = ($source->{dependency});
                $kind = 'dependency';
            }
        } else {
            $outcome = $source->{state};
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
    die 'Circular task dependency'
        unless $dependency->{state} >= 2 || $available{refaddr($dependency)};
}

sub _wait ($task, $dependency) {
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    my $cursor = $dependency;
    while (defined $cursor) {
        die 'Circular task dependency' if refaddr($cursor) == refaddr($task);
        if ($cursor->{collection} || $cursor->{group}) {
            _check_collection_cycle($task, $cursor);
            last;
        }
        $cursor = $cursor->{dependency};
    }
    $task->{dependency} = $dependency;
    {
        local $dependency->{editing_waiters} = 1;
        my $queue = $dependency->{waiters} //= [];
        weaken($queue->[@$queue] = $task);
    }
    _compact_waiters($dependency) if $dependency->{stale_waiters};
    if ($dependency->{state} >= 2) {
        _wake($dependency);
        _resume_waiter($dependency, $task);
    }
    else {
        _enqueue($dependency);
    }
}

sub _drive ($task) {
    die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
    # Native publication queues notifications alongside ordinary tasks, so
    # observers run in the driver rather than inside a producer's call.
    if (ref($task) eq 'ARRAY') {
        if (($task->[1] // '') eq 'collection') {
            _activate_collection($task->[0]);
        } elsif (($task->[1] // '') eq 'channel') {
            _drive_channel($task->[0]);
        } elsif (($task->[1] // '') eq 'orphan') {
            $task->[0]->cancel if $task->[0]{state} < 2;
        } else {
            _wake($task->[0]);
        }
        return;
    }
    return if $task->{state} >= 2;
    $task->{queued} = 0;
    if ($task->{owner_gone}) {
        # The body's references to its owner are undefined now. Cancel the
        # task rather than resume it.
        $task->cancel;
        return;
    }
    if ($task->{group}) {
        try { XPerl::Task::Group::_drive($task) }
        catch ($cause, $exception) { _propagate(_poison_driver($exception)) }
        return;
    }
    my $packet;
    local $@;
    local ${^ERROR_OBJ};
    my $ok = do {
        local $task->{running} = 1;
        local $SCHEDULER->{current} = $task;
        eval {
            my $args = delete $task->{args} // [delete $task->{resume_value}];
            $packet = _step($task->{fiber}, $args, delete $task->{resume_error}, undef);
            die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
            if ($packet->[0] == 0) {
                _finish($task, 2, $packet->[1]);
            }
            elsif ($packet->[0] == 2) {
                _wait($task, $packet->[1]);
            }
            elsif ($packet->[0] == 3) {
                $task->{args} = [];
                _queue_runnable($task);
            }
            else {
                die 'An async task cannot yield generator values';
            }
            1;
        };
    };
    _finish($task, 3, ${^ERROR_OBJ} // $@) unless $ok;

    # A cancellation requested while the body ran applies now that it has
    # suspended. A body that finished first has already settled the task.
    if (exists $task->{cancel_request}) {
        my $error = delete $task->{cancel_request};
        $task->cancel($error) if $task->{state} < 2;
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
    my $timers = $SCHEDULER->{timers};
    my $epoch = $SCHEDULER->{epoch};
    my $old = $SCHEDULER->{timer_hint};
    my $hint = $SCHEDULER->{timer_hint} = {};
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
        if ($task->{state} >= 2) {
            delete $timers->{$id};
            next;
        }
        my $deadline = $task->{deadline};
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
    return if $SCHEDULER->{epoch} != $epoch;
    return $hint;
}

sub _poll_timers () {
    die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
    my $count = keys %{$SCHEDULER->{timers}};
    return unless $count;
    my $now = _now();
    my @due;
    my $hint;
    # Small registries cost less to scan than to maintain a scan boundary.
    if ($count >= 64) {
        $hint = _timer_candidates($now, \@due);
    } else {
        for my $id (keys %{$SCHEDULER->{timers}}) {
            my $task = $SCHEDULER->{timers}{$id} or next;
            if ($task->{state} >= 2) {
                delete $SCHEDULER->{timers}{$id};
            }
            elsif ($task->{deadline} <= $now) {
                push @due, $task;
            }
        }
    }
    unless (@due) {
        $hint->{complete} = 1 if $hint;
        return;
    }
    my @tokens = map { $_->{token} } grep { exists $_->{token} } @due;
    my $backend = $SCHEDULER->{backend};
    my @old_errors;
    if (@tokens && $backend && $backend->can('prepare_expiry')) {
        my %original_due = map { exists $_->{token} ? ($_->{token} => $_) : () } @due;
        # A shared loop can advance sibling requests. Withdraw the complete
        # observed due batch before harvesting progress or publishing errors.
        local $SCHEDULER->{preparing_expiry} = 1;
        local $@;
        local ${^ERROR_OBJ};
        my $ok = eval {
            my $replacement = $backend->prepare_expiry(\@tokens);
            if (defined $replacement) {
                die 'Deadline preparation must return a replacement map or undef'
                    unless ref($replacement) eq 'HASH';
                my %final = %$replacement;
                for my $token (keys %final) {
                    die 'Deadline replacement does not belong to the due batch'
                        unless exists $original_due{$token};
                    die 'Deadline replacement requires an exception'
                        unless defined $final{$token};
                }
                # Hold the old payloads through settlement. Replacing one must
                # not run a destructor halfway through installing this batch.
                for my $token (keys %final) {
                    my $task = $original_due{$token};
                    next if $task->{state} >= 2 || !exists $task->{token}
                        || $task->{token} != $token;
                    push @old_errors, $task->{timeout_error};
                    $task->{timeout_error} = $final{$token};
                    if (my $io = $task->{io}) {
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
            $SCHEDULER->{backend_error} = ${^ERROR_OBJ} // $@;
            die $SCHEDULER->{backend_error};
        }
    }
    for my $task (@due) {
        next if $task->{state} >= 2;
        delete $SCHEDULER->{timers}{refaddr($task)};
        if (my $io = $task->{io}) {
            _finish($task, 3, $io->{timeout_error});
        }
        elsif (exists $task->{timeout_error}) {
            _finish($task, 3, $task->{timeout_error});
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
    return ref $error eq 'CODE' ? $error->() : $error;
}

sub _io_wait ($handle, $interest, $deadline, $closed_error, $timeout_error) {
    my @identity = stat($handle);
    my $task = bless {
        state => 0, waiters => [], io => {
            handle => $handle, fd => fileno($handle), interest => $interest,
            device => $identity[0], inode => $identity[1],
            closed_error => $closed_error, timeout_error => $timeout_error,
        },
    }, __PACKAGE__;
    $task->{deadline} = $deadline if defined $deadline;
    return _register($task);
}

# A completion backend does the operation itself. It can finish this task
# with a value or an exception without ever watching a file descriptor.
sub _io_submit ($request, $deadline = undef, $timeout_error = undef) {
    die 'A request deadline requires a timeout exception'
        if defined $deadline && !defined $timeout_error;
    my $task = bless {state => 0, waiters => [], request => $request}, __PACKAGE__;
    if (defined $deadline) {
        $task->{deadline} = $deadline;
        $task->{timeout_error} = $timeout_error;
    }
    return _register($task);
}

sub _io_closed ($handle) {
    return unless $SCHEDULER;
    my @watching = values %{$SCHEDULER->{io}};
    for my $task (@watching) {
        my $io = $task->{io} or next;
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
    die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
    # Ordered hashes preserve arrival order. Identity keys let a probe
    # remove its snapshot without shifting a newer one into its place.
    my $batches = $SCHEDULER->{io_batches};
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
    my $lost = $task && ($frame->{settling} || $task->{state} < 2);
    if ($frame->{settling}) {
        # Ordinary settlement can unwind after removing the token but
        # before notifying waiters. Keep ownership through run cleanup.
        $SCHEDULER->{interrupted_io}{$frame->{token}} = $task;
    }
    my $checked = eval {
        my $claimed = $batch->{next} < $batch->{end} ? $batch->{next} : $batch->{end};
        for my $index (0..$claimed - 1) {
            my $row = $batch->{events}[$index];
            next unless defined $row;
            my $task = $SCHEDULER->{io}{$row->[0]};
            if ($task && $task->{state} < 2) { $lost = 1; last }
        }
        1;
    };
    $SCHEDULER->{backend_error} //= $error if !$checked || $lost;
    die $SCHEDULER->{backend_error} // $error;
}

sub _deliver_io_slice ($batch, $frame) {
    my $batches = $SCHEDULER->{io_batches};
    my $id = refaddr($batch);
    _poll_timers();
    # A release callback can run a synchronous probe. It may drain this
    # snapshot and collect another one before control returns here.
    die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
    return unless exists $batches->{$id};
    for (1.._IO_DELIVERY_ROWS) {
        last if $SCHEDULER->{root}{state} >= 2;
        # Advance before callbacks so a nested probe cannot replay a row.
        my $index = $batch->{next}++;
        last if $index >= $batch->{end};
        my $event = $batch->{events}[$index];
        die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
        my ($token, $kind, $value) = @$event;
        my $task = $SCHEDULER->{io}{$token};
        unless ($task) {
            delete $batch->{events}[$index];
            next;
        }
        $frame->{task} = $task;
        $frame->{token} = $token;
        my $io = $task->{io};
        if ($io && !_io_valid($io)) {
            $frame->{settling} = 1;
            _finish($task, 3, _io_closed_error($io));
        }
        elsif ($kind eq 'error') {
            $frame->{settling} = 1;
            _finish($task, 3, $value, 'delivered');
        }
        elsif (!$io && $kind eq 'publish') {
            # The provider can commit reserved input only while publishing
            # this task's result and durable observer notification.
            local $@;
            local ${^ERROR_OBJ};
            my $ok = eval {
                $SCHEDULER->{backend}->publish($task, $token, $value);
                1;
            };
            unless ($ok) {
                my $error = ${^ERROR_OBJ} // $@;
                die $error if $task->{state} >= 2;
                $frame->{settling} = 1;
                _finish($task, 3, $error);
            }
        }
        elsif (($io && $kind eq 'ready') || (!$io && $kind eq 'done')) {
            $frame->{settling} = 1;
            _finish($task, 2, $value, 'delivered');
        }
        else {
            die "Unexpected I/O backend event '$kind'";
        }
        $frame->{settling} = 0;
        delete $batch->{events}[$index];
        delete $frame->{task};
        last unless exists $batches->{$id};
    }
    # Retire by identity. A nested probe may already have replaced the head.
    delete $batches->{$id} if $batch->{next} >= $batch->{end};
    die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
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
    local $SCHEDULER->{wait_epoch} = $SCHEDULER->{epoch} // 0;
    die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
    die 'Cannot poll I/O while the run is closing' if $SCHEDULER->{closing};
    die 'Cannot poll I/O during deadline preparation' if $SCHEDULER->{preparing_expiry};
    return 0 if $SCHEDULER->{root}{state} >= 2;
    if ($validate) {
        my @waiting = values %{$SCHEDULER->{io}};
        for my $task (@waiting) {
            die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
            my $io = $task->{io} or next;
            unless (_io_valid($io)) {
                _finish($task, 3, _io_closed_error($io));
                $timeout = 0;
            }
        }
    }
    if ($probe) {
        _deliver_io_events() while keys(%{$SCHEDULER->{io_batches}}) && $SCHEDULER->{root}{state} < 2;
        return 0 if $SCHEDULER->{root}{state} >= 2;
    }
    elsif (keys %{$SCHEDULER->{io_batches}}) {
        _deliver_io_events();
        die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
        return 0;
    }
    my $waiting = keys %{$SCHEDULER->{io}} || _backend_pending();
    die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
    return 0 unless $waiting;
    $timeout = 0 if @{$SCHEDULER->{ready}};
    if (!defined $timeout || $timeout > 0) {
        # A signal handler may have added a timer since the driver chose
        # its delay. The native wait checks the epoch again at entry.
        my $now = _now();
        for my $task (values %{$SCHEDULER->{timers}}) {
            my $delay = $task->{deadline} - $now;
            $delay = 0 if $delay < 0;
            $timeout = $delay if !defined $timeout || $delay < $timeout;
        }
    }
    my $events = $SCHEDULER->{backend}->wait($timeout);
    die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
    if (!defined $events) {
        my $errno = 0 + $!;
        require Errno;
        return 0 if $errno == Errno::EINTR();
        $! = $errno;
        return -1 if $probe;
        die "I/O wait failed: $!";
    }
    # Keep one snapshot until delivery retires it. Polling again while it
    # is queued could collect the same unacknowledged native rows repeatedly.
    unless (@$events) {
        _poll_timers();
        die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
        return 0;
    }
    my $batch = {events => $events, next => 0, end => scalar @$events};
    $SCHEDULER->{io_batches}{refaddr($batch)} = $batch;
    _deliver_io_events();
    if ($probe) {
        _deliver_io_events() while keys(%{$SCHEDULER->{io_batches}}) && $SCHEDULER->{root}{state} < 2;
    }
    die $SCHEDULER->{backend_error} if exists $SCHEDULER->{backend_error};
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
    die $task->{error} if $task->failed && defined $task->{error};
    if ($result < 0) { $! = $errno; return -1 }
    return $ready ? 1 : 0;
}

sub _run ($root) {
    state $next_scheduler_id = 0;
    die 'run requires an XPerl::Task' unless blessed($root) && $root->isa(__PACKAGE__);
    die 'run cannot be nested' if $SCHEDULER;
    return $root->result if $root->{state} >= 2;
    # Hold signals for the whole run. Task bodies run in their own contexts
    # and receive them normally; the driver delivers its own at the top of
    # each turn.
    local $SIGNAL_HOLD = $SIGNAL_HOLD + 1;
    local $@;
    local ${^ERROR_OBJ};
    local $SCHEDULER = {id => ++$next_scheduler_id, root => $root,
        ready => [], tasks => {}, timers => {}, io => {}, io_batches => {}, epoch => 0};
    my $ok = eval {
        $SCHEDULER->{backend} = _existing_backend();
        _enqueue($root);
        my $io_scan_remaining = 0;
        while ($root->{state} < 2) {
            _dispatch_signals();
            _poll_timers();
            last if $root->{state} >= 2;
            if (@{$SCHEDULER->{ready}}) {
                my $validate = 1;
                # Native watches own duplicates, so they keep watching the
                # original endpoint if a caller replaces its descriptor.
                # Batch the defensive sweeps so quiet handles do not make
                # every turn expensive when only one task keeps yielding.
                # Admission and delivery check identity separately. Pump
                # events every turn unless an existing snapshot is being
                # delivered. Recheck deadlines before its next slice.
                if (ref($SCHEDULER->{backend}) eq 'XPerl::Task::Backend::Libuv') {
                    $validate = 0;
                    unless ($io_scan_remaining) {
                        $validate = _io_sweep_due();
                        $io_scan_remaining = 64;
                    }
                    --$io_scan_remaining;
                }
                else {
                    $io_scan_remaining = 0;
                }
                _poll_io(0, 0, $validate)
                    if keys(%{$SCHEDULER->{io_batches}}) || keys %{$SCHEDULER->{io}} || _backend_pending();
            }
            else {
                $io_scan_remaining = 0;
            }
            last if $root->{state} >= 2;
            my $idle_epoch = $SCHEDULER->{epoch};
            if (my $task = shift @{$SCHEDULER->{ready}}) {
                _drive($task);
            }
            elsif (keys(%{$SCHEDULER->{io_batches}}) || keys %{$SCHEDULER->{timers}} || keys %{$SCHEDULER->{io}} || _backend_pending()) {
                my $next;
                for my $task (values %{$SCHEDULER->{timers}}) {
                    $next = $task->{deadline}
                        if !defined $next || $task->{deadline} < $next;
                }
                my $delay = defined $next ? $next - _now() : undef;
                $delay = 0 if defined $delay && $delay < 0;
                if (keys(%{$SCHEDULER->{io_batches}}) || keys %{$SCHEDULER->{io}} || _backend_pending()) {
                    _owner_settle_due();
                    # A pending handler may publish a result: run it before deciding.
                    _dispatch_signals();
                    next if @{$SCHEDULER->{ready}} || $SCHEDULER->{epoch} != $idle_epoch;
                    _poll_io($delay, 0,
                        ref($SCHEDULER->{backend}) ne 'XPerl::Task::Backend::Libuv'
                            || _io_sweep_due());
                }
                elsif (defined $delay && $delay > 0) {
                    _owner_settle_due();
                    # A pending handler may publish a result: run it before deciding.
                    _dispatch_signals();
                    next if @{$SCHEDULER->{ready}} || $SCHEDULER->{epoch} != $idle_epoch;
                    local $SCHEDULER->{wait_epoch} = $idle_epoch;
                    local $SCHEDULER->{wait_until} = $next;
                    _sleep($delay);
                }
            }
            elsif ($root->{state} < 2) {
                _owner_settle_due(1);
                # A pending handler may publish a result: run it before deciding.
                _dispatch_signals();
                next if @{$SCHEDULER->{ready}} || $SCHEDULER->{epoch} != $idle_epoch;
                die 'No runnable task can complete this run';
            }
        }
        1;
    };
    my $error = exists $SCHEDULER->{backend_error} ? $SCHEDULER->{backend_error}
        : !$ok ? (${^ERROR_OBJ} // $@)
        : $root->{state} == 3 ? $root->{error} : undef;
    # The default driver owns tasks it starts. Unfinished tasks unwind when
    # the root finishes, rather than retaining an abandoned execution stack.
    my $cleanup_failure;
    $SCHEDULER->{closing} = 1;
    # Unwinding an I/O operation also cancels its private readiness task.
    # Own the snapshot rather than iterating aliases to removable hash slots.
    my @unfinished = values %{$SCHEDULER->{tasks}};
    for my $task (@unfinished) {
        if ($task->{state} >= 2) {
            delete $task->{notifying_waiters};
            next;
        }
        my $cleaned = eval { $task->cancel; 1 };
        unless ($cleaned) {
            my $failure = ${^ERROR_OBJ};
            $cleanup_failure //= $failure;
            if ($task->{state} < 2 && $task->{group}) {
                try { XPerl::Task::Group::_cancel($task, $failure) }
                catch ($cause, $exception) { $cleanup_failure //= $exception }
            } elsif ($task->{state} < 2 && $task->{channel_op}) {
                # Channel operations have no Perl body to unwind. If a signal
                # interrupted cancel before its native transaction, retire
                # the ticket so it cannot consume a message in a later run.
                try { _channel_cancel($task, $failure) }
                catch ($cause, $exception) { $cleanup_failure //= $exception }
            } elsif ($task->{state} < 2 && $task->{collection}) {
                # Collection cancellation has no execution stack or user
                # cleanup to repeat. Retire its result if an interruption
                # prevented cancel from reaching native publication.
                eval { _publish_collection($task, 3, $failure); 1 };
            }
        }
    }
    # A signal can interrupt settlement after its terminal state is stored.
    # Finish retiring those registrations even though cancel now skips them.
    if (my $interrupted = delete $SCHEDULER->{interrupted_io}) {
        for my $token (keys %$interrupted) {
            my $task = $interrupted->{$token};
            my $cleaned = eval {
                $SCHEDULER->{backend}->release($token, 'cancelled');
                delete @{$task}{qw(io request waiters)};
                delete $SCHEDULER->{io}{$token};
                delete $SCHEDULER->{tasks}{refaddr($task)};
                delete $SCHEDULER->{timers}{refaddr($task)};
                1;
            };
            $cleanup_failure //= ${^ERROR_OBJ} // $@ unless $cleaned;
        }
    }
    my $discarded = eval { delete $SCHEDULER->{io_batches}; 1 };
    $cleanup_failure //= ${^ERROR_OBJ} // $@ unless $discarded;
    if (my $backend = delete $SCHEDULER->{backend}) {
        my $closed = eval { $backend->close; 1 };
        $cleanup_failure //= ${^ERROR_OBJ} // $@ unless $closed;
    }
    $error = $SCHEDULER->{backend_error} if !defined $error && exists $SCHEDULER->{backend_error};
    _propagate($error) if defined $error;
    _propagate($cleanup_failure) if defined $cleanup_failure;
    return $root->result;
}

sub next_value ($generator) {
    local $@;
    local ${^ERROR_OBJ};
    my ($args, $error) = ([], undef);
    my $lease = _claim($generator);
    $args = undef;
    while (1) {
        my $packet = _step($generator, $args, $error, $lease);
        return $packet->[1] unless $packet->[0] == 2 || $packet->[0] == 3;
        my $value;
        my $ok = eval {
            if ($packet->[0] == 3) { cede; }
            else { $value = await $packet->[1]; }
            1;
        };
        $error = $ok ? undef : (${^ERROR_OBJ} // $@);
        $args = $packet->[0] == 3 ? [] : [$value];
    }
}

sub _iter_next ($adapter, $values) {
    my @next = $adapter->();
    @$values = @next ? ($next[-1]) : ();
    return;
}

sub _generator_call {
    my $context = wantarray;
    my $generator = shift;
    my $args = \@_;
    my $lease = _claim($generator);
    my $want = !defined $context ? 1 : $context ? 3 : 2;
    my ($error, $first) = (undef, 1);
    local $@;
    local ${^ERROR_OBJ};
    while (1) {
        my $packet = _step($generator, $args, $error, $lease, $want, $first);
        $first = 0;
        unless ($packet->[0] == 2 || $packet->[0] == 3) {
            return unless defined $context;
            return @{$packet->[2]} if $context;
            return $packet->[1];
        }
        my $value;
        my $ok = eval {
            if ($packet->[0] == 3) { cede; }
            else { $value = await $packet->[1]; }
            1;
        };
        $error = $ok ? undef : (${^ERROR_OBJ} // $@);
        $args = $packet->[0] == 3 ? [] : [$value];
    }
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

An async call returns a task object. Its body runs in scalar context when
driven, with its own Perl call stack. C<await> returns a completed task's
value or raises its exception. If the task is unfinished, it suspends the
current execution. Ordinary nested Perl helpers may await without being
declared async themselves.

If a task body throws, C<await>, C<run> and C<result> forward the same
exception with its original stack. Hooks run when the exception is first
delivered. An uncaught error is reported to STDERR even if it passed
through other tasks on its way out. When a producer rejects a task with
a string or user reference, each observer receives ordinary exception
delivery for that value. See L<perlexcept>.

C<cede;> gives other ready tasks a scheduling opportunity. It puts the
current task at the back of the ready queue without creating a timer or
dependency. A lone task can resume immediately. C<cede> accepts no
values and returns C<undef> in scalar context or an empty list in list
context. C<use async> and C<use xperl> import this builtin. Ordinary Perl
helpers can import it explicitly with C<use builtin 'cede'>. Native callbacks
and C<defer> blocks cannot suspend this way.

Inside a generator body, C<yield> sends values to its caller. C<cede> gives
the scheduler a turn without producing generator values. Direct calls from
tasks and C<next_value> relay that handoff and continue waiting for an actual
generator value. C<await XPerl::Task-E<gt>delay(0)> retains its timer behavior.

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
operations in L<XPerl::Async::IO>. Supported Linux builds use the bundled libuv
event backend, described in L<XPerl::Task::Backend::Libuv>. Other builds use
L<IO::Poll> through L<XPerl::Task::Backend::Poll>. A child process with inherited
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

Ordinary blocking Perl I/O is unchanged. C<delay> uses Time::HiRes, so it
requires that extension. Timers use a monotonic clock when available, with
a wall-clock fallback. Native timer-only waits observe signal-driven task
publication without creating a libuv loop. On fallback builds, a result
published by a signal handler just before a timer-only sleep may wait until
that sleep ends. Other drivers can use the same private execution
operations; those operations are experimental too.

=head1 OPERATIONS

C<XPerl::Task-E<gt>resolved($value)> creates an available result.
C<XPerl::Task-E<gt>rejected($exception)> creates a failed result.
C<XPerl::Task-E<gt>delay($seconds)> creates a timer which completes with
undef. The delay must be nonnegative.

=head2 Collecting results

C<collect(@tasks)>, imported by C<use async> or C<use xperl>, is equivalent
to C<XPerl::Task-E<gt>all(@tasks)>. Both return a task to await.
C<collect(%tasks)> instead produces a hash reference with the same keys
and the input tasks' results as values. C<collect> accepts explicit array
and hash references too. Its inputs are captured when it is called.

C<XPerl::Task-E<gt>all(@tasks)> returns a task whose result is an array
reference of input values in argument order. Duplicate inputs retain their
positions but execute only once. An undefined value is a successful result.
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
Use a longer-lived root when losing operations need to continue.

A race can complete through one independent alternative even if another
input depends on its awaiting task. For example, a timer can release that
wait. The driver checks the dependency graph for circular waits, accounting
for the different completion rules of races and all-input collections.
Dependencies hidden inside external producers are not visible to this check.

=head2 Observer timeouts

C<$task-E<gt>with_timeout($seconds)> returns a distinct task which observes
the source result with a private deadline. A successful source supplies its
value; a source failure propagates as it would under C<await>. Expiry fails the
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
C<completed> and C<failed> test terminal states. C<result> reads a completed
value, rethrows a failure, or raises an exception if the task is unfinished.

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

C<XPerl::Task::next_value($generator)> drives a generator until its next
ordinary yield or completion. An await inside the generator suspends its
outer task through this adapter. The child execution returns to the adapter
before the outer execution suspends, so no native resume frame is retained.

The adapter owns an exclusive claim across each call, including any waits.
Competing adapters and raw generator calls are rejected while that claim is
active. Exceptions and cancellation release it. A replacement adapter can
continue waiting for the saved dependency.

Inside tasks, lazy C<for> loops over C<iter($generator)> relay pending waits
and C<cede> too. The loop retains its pending pull through suspension and
releases it on unwind. Each variable in a multi-variable loop is bound
before pulling the next item. C<last> stops pulling, and retaining the
adapter preserves queued values for another loop. Cancelling a loop releases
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

=cut
