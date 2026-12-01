#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('B');
}
use strict;
use warnings;
use async;
no warnings qw(experimental::builtin redefine);

{
    package CompletionBackend;
    use v5.40;
    sub new ($class) { return bless {events => [], submitted => [], retired => []}, $class }
    sub submit ($self, $token, $operation) {
        push @{$self->{submitted}}, $token;
        push @{$self->{events}}, [$token, @$operation];
    }
    sub wait ($self, $timeout) {
        die 'unexpected empty wait' unless @{$self->{events}};
        my $events = $self->{events};
        $self->{events} = [];
        return $events;
    }
    sub release ($self, $token, $reason) {
        # Submitted events stay queued, as if physical work had already finished.
        push @{$self->{retired}}, $token;
        push @{$self->{releases}}, [$token, $reason];
    }
    sub close ($self) { ++$self->{closed} }
}

{
    my @loops;
    local *XPerl::Task::_new_backend = sub {
        my $backend = CompletionBackend->new;
        push @loops, $backend;
        return $backend;
    };
    my $later = XPerl::Task::_io_submit(['done', 'first']);
    is(scalar @loops, 0, 'creating a request outside run does not start native work');
    is(run($later), 'first', 'a completion-only backend supplies a result without a handle');
    is($loops[0]{closed}, 1, 'the driver closes its backend on success');
    is($loops[0]{releases}[0][1], 'delivered',
        'successful delivery releases interest without requesting cancellation');

    my $error = bless {}, 'BackendFailure';
    my $root = async sub () {
        my $cancelled = XPerl::Task::_io_submit(['done', 'late result']);
        $cancelled->cancel;
        my $failed = XPerl::Task::_io_submit(['error', $error]);
        my $final = XPerl::Task::_io_submit(['done', 'live result']);
        my $ok = eval { await $failed; 1 };
        my $caught = $@;
        return [$cancelled->state, $ok, $caught, await $final];
    };
    my $results = run($root->());
    is($results->[0], 'failed', 'a late result cannot revive a cancelled operation');
    ok(!$results->[1] && $results->[2] == $error, 'the waiting execution receives the original exception');
    is($results->[3], 'live result', 'another request in the same batch still completes');
    is(scalar @loops, 2, 'separate runs have separate backends');
    my @ids = @{$loops[1]{submitted}};
    ok(@ids == 3 && $ids[0] < $ids[1] && $ids[1] < $ids[2],
        'later requests get fresh tokens in the same run');
    is($loops[1]{closed}, 1, 'cleanup runs once after cancellation and completion');
    is(join(',', map { $_->[1] } @{$loops[1]{releases}}),
        'cancelled,delivered,delivered',
        'native failure delivery is distinct from logical cancellation');
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my $timeout = bless {}, 'BackendTimeout';
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_new_backend = sub { $backend };
    my $wait = \&CompletionBackend::wait;
    local *CompletionBackend::wait = sub {
        $now = 200;
        return $wait->(@_);
    };
    my $ok = eval { run(XPerl::Task::_io_submit(['done', 42], 101, $timeout)); 1 };
    ok(!$ok && $@ == $timeout, 'a result arriving after its deadline loses to the timeout');
    is($backend->{closed}, 1, 'the driver closes its backend after root failure');
    is($backend->{releases}[0][1], 'cancelled',
        'a timeout withdraws interest in native work');
    $ok = eval { run(XPerl::Task::_io_submit(['done', 42], 101, $timeout)); 1 };
    ok(!$ok && $@ == $timeout, 'a queued request can expire before run starts');
    is(scalar @{$backend->{submitted}}, 1, 'expired work was never submitted');
}

{
    my $failure = bless {}, 'SubmissionFailed';
    my $backend = CompletionBackend->new;
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::submit = sub { die $failure };
    local *CompletionBackend::close = sub { die 'close failed too' };
    my $ok = eval { run(XPerl::Task::_io_submit([])); 1 };
    ok(!$ok && $@ == $failure, 'submission failure takes precedence over a backend close failure');
    is(scalar @{$backend->{retired}}, 1, 'failed registration retires its token');
    is($backend->{releases}[0][1], 'rejected',
        'submission rejection requests cleanup of partial initialization');
}

{
    my $failure = bless {}, 'PartialSubmissionFailed';
    my $backend = CompletionBackend->new;
    my $submit = \&CompletionBackend::submit;
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::submit = sub ($self, $token, $operation) {
        $submit->($self, $token, $operation);
        die $failure if @{$self->{submitted}} == 1;
    };
    my $root = async sub () {
        my $failed = XPerl::Task::_io_submit(['done', 'stale']);
        my $sibling = XPerl::Task::_io_submit(['done', 'sibling']);
        my $ok = eval { await $failed; 1 };
        my $error = $@;
        my $structured = ${^ERROR_OBJ};
        my $value = await $sibling;
        return [!$ok && $error == $failure, $value,
            builtin::refaddr($failed->{error}) == builtin::refaddr($structured)];
    };
    my $results = run($root->());
    ok($results->[0] && $results->[2],
        'partial submission failure keeps its exception after a late completion');
    is($results->[1], 'sibling', 'a rejected submission leaves sibling delivery intact');
    is(join(',', map { $_->[1] } @{$backend->{releases}}), 'rejected,delivered',
        'partial submission and sibling delivery each release interest once');
}

{
    my $backend = CompletionBackend->new;
    my $submit = \&CompletionBackend::submit;
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::submit = sub ($self, $token, $operation) {
        $submit->($self, $token, $operation);
        push @{$self->{events}}, [$token, 'done', 'duplicate'];
    };
    is(run(XPerl::Task::_io_submit(['done', 'original'])), 'original',
        'duplicate completion cannot replace the first result');
    is(scalar @{$backend->{retired}}, 1, 'duplicate delivery releases interest once');
}

{
    my $now = 100;
    my @sleeps;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_sleep = sub ($seconds) {
        push @sleeps, $seconds;
        $now += $seconds;
    };
    local *XPerl::Task::_new_backend = sub { die 'timer-only run created a backend' };
    my $root = async sub () {
        my $early = XPerl::Task->delay(2);
        my $late = XPerl::Task->delay(5);
        await $early;
        my $first = XPerl::Task::_now();
        await $late;
        return [$first, XPerl::Task::_now()];
    };
    is(join(',', @{run($root->())}), '102,105',
        'simulated time preserves independent timer deadlines');
    is(join(',', @sleeps), '2,3',
        'timer-only waits use the injected waiting mechanism');
}

{
    my $backend = CompletionBackend->new;
    $backend->{physical} = 2;
    my $now = 100;
    my @waits;
    my @sleeps;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_existing_backend = sub { $backend };
    local *XPerl::Task::_new_backend = sub { die 'unexpected new service' };
    no warnings 'once';
    local *CompletionBackend::needs_pump = sub ($self) { $self->{physical} > 0 };
    local *CompletionBackend::wait = sub ($self, $seconds) {
        push @waits, $seconds;
        --$self->{physical};
        $now += $seconds / 2;
        return [];
    };
    local *XPerl::Task::_sleep = sub ($seconds) {
        push @sleeps, $seconds;
        $now += $seconds;
    };
    run(XPerl::Task->delay(2));
    is(join(',', @waits), '2,1', 'timer-only run pumps native work left by an earlier run');
    is(join(',', @sleeps), '0.5', 'timer-only sleep resumes after native retirement');
    is($backend->{closed}, 1, 'later run closes its facade after retiring earlier work');
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my @waits;
    my $timeout = bless {}, 'BackendTimeout';
    local *XPerl::Task::_new_backend = sub { $backend };
    local *XPerl::Task::_now = sub { $now };
    local *CompletionBackend::wait = sub ($self, $seconds) {
        push @waits, $seconds;
        $now += $seconds;
        return [];
    };
    my $ok = eval { run(XPerl::Task::_io_submit(['done', 'unused'], 107, $timeout)); 1 };
    ok(!$ok && $@ == $timeout, 'an empty event batch still allows a deadline to expire');
    is(join(',', @waits), '7', 'the next deadline bounds a native wait');
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my $timeout = bless {}, 'BackendTimeout';
    local *XPerl::Task::_new_backend = sub { $backend };
    local *XPerl::Task::_now = sub { $now };
    local *CompletionBackend::wait = sub ($self, $seconds) {
        $now = 200;
        return [];
    };
    my $root = async sub () {
        my $request = XPerl::Task::_io_submit(['done', 'unused'], 101, $timeout);
        my $observer = async sub () {
            return $request->failed && $request->{error} == $timeout;
        };
        return await $observer->();
    };
    ok(run($root->()), 'an empty probe processes expired timers before runnable Perl');
}

{
    package CancelSiblingOnDestroy;
    our @tasks;
    sub DESTROY {
        $_->cancel for grep { !$_->failed && !$_->completed } @tasks;
    }
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    local *XPerl::Task::_new_backend = sub { $backend };
    local *XPerl::Task::_now = sub { $now };
    local *CompletionBackend::submit = sub ($self, $token, $operation) {
        push @{$self->{submitted}}, $token;
    };
    local *CompletionBackend::wait = sub ($self, $seconds) {
        $now = 200;
        return [];
    };
    local $SIG{__WARN__} = sub { die @_ };
    local @CancelSiblingOnDestroy::tasks;
    my $root = async sub () {
        @CancelSiblingOnDestroy::tasks = map {
            XPerl::Task::_io_submit(bless({}, 'CancelSiblingOnDestroy'), 101, 'timeout');
        } 1..2;
        for my $task (@CancelSiblingOnDestroy::tasks) {
            eval { await $task };
        }
        return !grep { !$_->failed } @CancelSiblingOnDestroy::tasks;
    };
    ok(run($root->()), 'request destruction may cancel a sibling during timer expiry');
    is(scalar @{$backend->{retired}}, 2, 'destructor cancellation retires both tokens once');
}

{
    my $failure = bless {}, 'BackendUnavailable';
    local *XPerl::Task::_new_backend = sub { die $failure };
    my $root = async sub () {
        my $request = XPerl::Task::_io_submit([]);
        my $ok = eval { await $request; 1 };
        return !$ok && $@ == $failure;
    };
    ok(run($root->()), 'an awaited operation can handle a backend startup failure');
}

{
    package CancelDueSibling;
    our (@tasks, $error);
    sub DESTROY {
        $_->cancel($error) for grep { !$_->completed && !$_->failed } @tasks;
    }
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my @batches;
    my @at_release;
    my $timeout = bless {}, 'PreparedTimeout';
    my $cancelled = bless {}, 'PreparedSiblingCancelled';
    local @CancelDueSibling::tasks;
    local $CancelDueSibling::error = $cancelled;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::prepare_expiry = sub ($self, $tokens) {
        push @batches, [@$tokens];
        $self->{prepared} = [@$tokens];
        return undef;
    };
    my $release = \&CompletionBackend::release;
    local *CompletionBackend::release = sub ($self, $token, $reason) {
        push @at_release, [@{$self->{prepared} // []}];
        $release->($self, $token, $reason);
    };
    my $wait = \&CompletionBackend::wait;
    local *CompletionBackend::wait = sub ($self, $seconds) {
        $now = 101;
        return $wait->($self, $seconds);
    };
    my $root = async sub () {
        my $ordinary = XPerl::Task->delay(1);
        @CancelDueSibling::tasks = map {
            XPerl::Task::_io_submit(bless(['done', 'expired'], 'CancelDueSibling'), 101, $timeout);
        } 1..2;
        my $future = XPerl::Task::_io_submit(['done', 'future'], 102, $timeout);
        await $ordinary;
        return await $future;
    };
    is(run($root->()), 'future', 'future request survives preparation of the observed due batch');
    is(scalar @batches, 1, 'the due batch is prepared once');
    is(join(',', sort {$a <=> $b} @{$batches[0]}), '1,2',
        'preparation includes both due tokens and excludes ordinary and future timers');
    ok(!grep({ @$_ != 2 } @at_release), 'all native withdrawals precede every release in the batch');
    is(join(',', sort {$a <=> $b} @{$backend->{retired}}), '1,2,3',
        'destructor cancellation releases each registration once');
    is(scalar(grep { $_->{error} == $cancelled } @CancelDueSibling::tasks), 1,
        'a sibling cancelled during settlement retains its own exception');
}

{
    my $backend = CompletionBackend->new;
    my $failure = bless {}, 'PrepareFailed';
    my $close_failure = bless {}, 'CloseAfterPrepareFailed';
    my $now = 100;
    my ($caught, $prevented);
    open my $fh, '<', 'op/async_backend.t' or die $!;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_new_backend = sub { $backend };
    no warnings 'once';
    local *CompletionBackend::watch = sub ($self, $token, $handle, $interest) {
        push @{$self->{events}}, [$token, 'ready'];
    };
    local *CompletionBackend::prepare_expiry = sub ($self, $tokens) {
        $self->{partly_withdrawn} = $tokens->[0];
        die $failure;
    };
    local *CompletionBackend::close = sub ($self) { ++$self->{closed}; die $close_failure };
    my $wait = \&CompletionBackend::wait;
    local *CompletionBackend::wait = sub ($self, $seconds) {
        $now = 101;
        ++$self->{waits};
        return $wait->($self, $seconds);
    };
    my $root = async sub () {
        XPerl::Task::_io_submit(['done', 'first'], 101, 'timeout');
        XPerl::Task::_io_submit(['done', 'second'], 101, 'timeout');
        XPerl::Task::_io_submit(['done', 'future'], 102, 'timeout');
        my $ok = eval { XPerl::Task::_io_probe($fh, XPerl::Task::_READ); 1 };
        $caught = !$ok && $@ == $failure;
        $ok = eval { XPerl::Task::_io_submit(['done', 'must not submit']); 1 };
        $prevented = !$ok;
        return 'caught';
    };
    my $ok = eval { run($root->()); 1 };
    ok(!$ok && $@ == $failure && $caught,
        'caught probe preparation failure remains the original run failure');
    ok($prevented && @{$backend->{submitted}} == 3, 'failed preparation prevents further native admission');
    is(join(',', sort {$a <=> $b} @{$backend->{retired}}), '1,2,3,4',
        'partial preparation failure releases due, future and probe registrations');
    is($backend->{waits}, 1, 'cleanup does not pump a partially withdrawn batch');
    is($backend->{closed}, 1, 'partial preparation failure closes the facade once');
    my $later = async sub () { return !keys %{$XPerl::Task::SCHEDULER->{io}} };
    ok(run($later->()), 'a new run starts without the prior fatal backend error');
}

{
    my $retirement = bless {}, 'RetirementFailed';
    my $operation = bless {}, 'OperationFailed';
    my $backend = CompletionBackend->new;
    local *XPerl::Task::_now = sub { 100 };
    local *XPerl::Task::_new_backend = sub { $backend };
    my %failed;
    my $release = \&CompletionBackend::release;
    local *CompletionBackend::release = sub ($self, $token, $reason) {
        die $retirement if ($token == $self->{submitted}[0] || $token == $self->{submitted}[1])
            && !$failed{$token}++;
        $release->($self, $token, $reason);
    };
    my $root = async sub () {
        my $limit = XPerl::Task::_now() + 60;
        my $first = XPerl::Task::_io_submit(['done', 21], $limit, 'timed out');
        my $second = XPerl::Task::_io_submit(['error', $operation], $limit, 'timed out');
        my $last = XPerl::Task::_io_submit(['done', 42]);
        my @errors;
        for my $task ($first, $second) {
            my $ok = eval { await $task; 1 };
            push @errors, $ok ? undef : $@;
        }
        return [@errors, await $last, scalar(keys %{$XPerl::Task::SCHEDULER->{io}}),
            scalar(keys %{$XPerl::Task::SCHEDULER->{timers}})];
    };
    my $results = run($root->());
    ok($results->[0] == $retirement, 'retirement failure reaches a waiter on a successful request');
    ok($results->[1] == $operation, 'a failed request keeps its original error when retirement also fails');
    is($results->[2], 42, 'retirement failure leaves sibling completions runnable');
    is(join(',', @$results[3, 4]), '0,0', 'failed retirement clears registrations and deadlines');
    is($backend->{closed}, 1, 'the backend closes after handling a retirement failure');
    is(join(',', sort { $a <=> $b } @{$backend->{retired}}), join(',', @{$backend->{submitted}}),
        'cleanup retries failed retirement before closing the backend');
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my ($blocked, $waits, $watches, $submits, $releases, $unchanged) = (0, 0, 0, 0, 0, 0);
    open my $fh, '<', 'op/async_backend.t' or die $!;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::watch = sub ($self, $token, $handle, $interest) {
        ++$watches;
        push @{$self->{events}}, [$token, 'ready'];
    };
    my $submit = \&CompletionBackend::submit;
    local *CompletionBackend::submit = sub (@args) { ++$submits; $submit->(@args) };
    my $release = \&CompletionBackend::release;
    local *CompletionBackend::release = sub (@args) { ++$releases; $release->(@args) };
    local *CompletionBackend::prepare_expiry = sub ($self, $tokens) {
        my $sizes = sub { join(',', map { scalar keys %{$XPerl::Task::SCHEDULER->{$_}} } qw(tasks io timers)) };
        my $before = join(',', $watches, $submits, $releases, $waits, $sizes->());
        my $ok = eval { XPerl::Task::_io_probe($fh, XPerl::Task::_READ); 1 };
        $blocked = !$ok && $@ =~ /during deadline preparation/;
        $ok = eval { XPerl::Task::_io_submit(['done', 'nested']); 1 };
        $unchanged = !$ok && $before eq join(',', $watches, $submits, $releases, $waits, $sizes->());
        return undef;
    };
    my $wait = \&CompletionBackend::wait;
    local *CompletionBackend::wait = sub ($self, $seconds) {
        ++$waits;
        $now = 101;
        return $wait->($self, $seconds);
    };
    my $root = async sub () {
        my $task = XPerl::Task::_io_submit(['done', 1], 101, 'timeout');
        my $ok = eval { await $task; 1 };
        return !$ok;
    };
    ok(run($root->()) && $blocked, 'preparation rejects a nested readiness pump without reentering the backend');
    is($waits, 1, 'nested probe cannot advance native work during partial withdrawal');
    ok($unchanged, 'rejected nested I/O changes neither scheduler ownership nor backend state');
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my ($target, $future, $caught);
    my $failure = bless {}, 'PrepareDuringReleaseFailed';
    open my $fh, '<', 'op/async_backend.t' or die $!;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::watch = sub ($self, $token, $handle, $interest) {
        push @{$self->{events}}, [$token, 'ready'];
    };
    local *CompletionBackend::prepare_expiry = sub { die $failure };
    my $release = \&CompletionBackend::release;
    local *CompletionBackend::release = sub ($self, $token, $reason) {
        if ($token == 1 && $reason eq 'delivered') {
            $now = 101;
            my $ok = eval { XPerl::Task::_io_probe($fh, XPerl::Task::_READ); 1 };
            $caught = !$ok && $@ == $failure;
        }
        $release->($self, $token, $reason);
    };
    my $root = async sub () {
        $target = XPerl::Task::_io_submit(['done', 42]);
        XPerl::Task::_io_submit(['done', 'due'], 101, 'timeout');
        $future = XPerl::Task::_io_submit(['done', 'future'], 102, 'timeout');
        return await $target;
    };
    my $ok = eval { run($root->()); 1 };
    ok(!$ok && $@ == $failure && $caught, 'preparation failure during release remains fatal to the run');
    $ok = eval { $target->result; 1 };
    ok(!$ok && $@ == $failure && $target->failed, 'release cannot publish success after catching a fatal preparation failure');
    ok($future->failed && !$future->completed, 'later batch events are not consumed after fatal settlement');
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my ($blocked, $prepared, $waits) = (0, 0, 0);
    open my $fh, '<', 'op/async_backend.t' or die $!;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::prepare_expiry = sub { ++$prepared; die 'must not prepare during cleanup' };
    local *CompletionBackend::wait = sub { ++$waits; die 'must not wait during cleanup' };
    my $release = \&CompletionBackend::release;
    local *CompletionBackend::release = sub ($self, $token, $reason) {
        unless ($blocked) {
            my $ok = eval { XPerl::Task::_io_probe($fh, XPerl::Task::_READ); 1 };
            $blocked = !$ok && $@ =~ /run is closing/;
        }
        $release->($self, $token, $reason);
    };
    my $root = async sub () {
        XPerl::Task::_io_submit(['done', 'first'], 101, 'timeout');
        XPerl::Task::_io_submit(['done', 'second'], 101, 'timeout');
        $now = 200;
        return 'root result';
    };
    is(run($root->()), 'root result', 'caught cleanup probe cannot start another expiry sweep');
    ok($blocked && !$prepared && !$waits, 'closing run rejects pumping before entering the backend');
    is(join(',', sort {$a <=> $b} @{$backend->{retired}}), '1,2', 'cleanup still releases both overdue requests');
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my @tasks;
    my $old = bless {}, 'OriginalTimeout';
    my $replacement = bless {}, 'FinalTimeout';
    my $cancelled = bless {}, 'CancelledDuringPreparation';
    my @at_release;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::prepare_expiry = sub ($self, $tokens) {
        my %final = map { $_ => $replacement } @$tokens;
        $tasks[2]->cancel($cancelled);
        return \%final;
    };
    my $release = \&CompletionBackend::release;
    local *CompletionBackend::release = sub ($self, $token, $reason) {
        push @at_release, [map { $_->{timeout_error} } @tasks] if $token == 1;
        $release->($self, $token, $reason);
    };
    my $wait = \&CompletionBackend::wait;
    local *CompletionBackend::wait = sub (@args) { $now = 101; $wait->(@args) };
    my $root = async sub () {
        @tasks = map { XPerl::Task::_io_submit(['done', 'stale'], 101, $old) } 1..3;
        my $ok = eval { await $tasks[0]; 1 };
        return !$ok && $@ == $replacement;
    };
    ok(run($root->()), 'a prepared timeout replaces the original payload');
    ok($at_release[0][0] == $replacement && $at_release[0][1] == $replacement,
        'the full replacement batch is installed before settlement starts');
    ok($tasks[2]{error} == $cancelled,
        'a task cancelled during preparation retains its cancellation');
    ok($tasks[2]{timeout_error} == $old,
        'a cancelled task does not receive a later timeout replacement');
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my ($caught, $waits) = (0, 0);
    my $failure = bless {}, 'PrepareDuringInvalidScanFailed';
    open my $watched, '<', 'op/async_backend.t' or die $!;
    open my $probe, '<', 'op/async_backend.t' or die $!;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::watch = sub ($self, $token, $handle, $interest) {
        push @{$self->{events}}, [$token, 'ready'];
    };
    local *CompletionBackend::prepare_expiry = sub { die $failure };
    my $wait = \&CompletionBackend::wait;
    local *CompletionBackend::wait = sub (@args) { ++$waits; $wait->(@args) };
    my $release = \&CompletionBackend::release;
    local *CompletionBackend::release = sub ($self, $token, $reason) {
        if ($token == 1 && !$caught) {
            $now = 101;
            my $ok = eval { XPerl::Task::_io_probe($probe, XPerl::Task::_READ); 1 };
            $caught = !$ok && $@ == $failure;
        }
        $release->($self, $token, $reason);
    };
    my $root = async sub () {
        my $watch = XPerl::Task::_io_wait($watched, XPerl::Task::_READ,
            undef, 'closed handle', undef);
        XPerl::Task::_io_submit(['done', 'due'], 101, 'timeout');
        close $watched or die $!;
        return await $watch;
    };
    my $ok = eval { run($root->()); 1 };
    ok(!$ok && $@ == $failure && $caught,
        'fatal preparation during invalid-handle cleanup ends the run');
    is($waits, 1, 'invalid-handle scan does not wait again after a caught fatal error');
}

{
    package MixedBackend;
    our @ISA = ('CompletionBackend');
    sub watch ($self, $token, $handle, $interest) {
        push @{$self->{events}}, [$token, 'ready'];
    }
}

{
    my $failure = bless {}, 'ReleaseFailed';
    my $backend = CompletionBackend->new;
    my $request = XPerl::Task::_io_submit(['done', 42]);
    my ($terminal, $accessible);
    local *XPerl::Task::_new_backend = sub { $backend };
    my $attempts = 0;
    my $release = \&CompletionBackend::release;
    local *CompletionBackend::release = sub ($self, $token, $reason) {
        return $release->($self, $token, $reason) if $attempts++;
        $terminal = $request->completed || $request->failed;
        $accessible = eval { $request->result; 1 };
        $request->cancel;
        die $failure;
    };
    my $ok = eval { run($request); 1 };
    ok(!$ok && $@ == $failure, 'release failure is the single published terminal result');
    ok(!$terminal && !$accessible, 'release cannot observe a provisional successful result');
}

SKIP: {
    no warnings 'once';
    skip('IO::Poll is not available', 2) unless eval { require IO::Poll; 1 };
    require XPerl::Task::Backend::Poll;
    open my $fh, '<', 'op/async_backend.t' or die $!;
    my $backend = XPerl::Task::Backend::Poll->new;
    $backend->watch($_, $fh, XPerl::Task::_READ) for 1, 2;
    local *IO::Poll::poll = sub { 1 };
    local *IO::Poll::events = sub {
        $backend->release($_, 'cancelled') for 1, 2;
        $backend->watch(3, $fh, XPerl::Task::_READ);
        return IO::Poll::POLLIN();
    };
    my $events = $backend->wait(0);
    is(join(',', sort map { $_->[0] } @$events), '1,2',
        'watch removal during collection preserves the polled snapshot');
    ok(exists $backend->{3}, 'a new watch is retained for the next poll');
}

{
    # A probe inside a running task can collect another task's event.
    open my $fh, '<', 'op/async_backend.t' or die $!;
    local *XPerl::Task::_new_backend = sub { MixedBackend->new };
    my $root = async sub () {
        my $other = XPerl::Task::_io_submit(['done', 51]);
        my $ready = XPerl::Task::_io_probe($fh, XPerl::Task::_READ);
        return [$ready, $other->completed, await $other];
    };
    is(join(',', @{run($root->())}), '1,1,51', 'a readiness probe preserves the full batch of events');
}

{
    package TimerOnRelease;
    sub DESTROY { $_[0][0]->() }
}

{
    my $backend = CompletionBackend->new;
    my $now = 100;
    my @batches;
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::_new_backend = sub { $backend };
    local *CompletionBackend::submit = sub {};
    local *CompletionBackend::wait = sub { [] };
    local *CompletionBackend::prepare_expiry = sub ($self, $tokens) {
        push @batches, [@$tokens];
        return undef;
    };
    my $timeout = bless {}, 'BackendTimeout';
    my $root = async sub () {
        my @future = map { XPerl::Task->delay(1000 + $_) } 1..80;
        my $first = XPerl::Task::_io_submit(['done'], 108, $timeout);
        my $second = XPerl::Task::_io_submit(['done'], 105, $timeout);
        await XPerl::Task->delay(0);
        my $third = XPerl::Task::_io_submit(['done'], 101, $timeout);
        my $order = join ',', map { $_->{token} } ($first, $second, $third);
        $now = 110;
        XPerl::Task::_poll_timers();
        is(join(',', @{$batches[0]}), $order,
            'overdue requests join one batch in registration order across different deadlines');
        ok(!grep({ !$_->failed || $_->{error} != $timeout } ($first, $second, $third)),
            'the entire observed batch retains the original timeout');

        # A caught signal can interrupt cancel after the task is terminal
        # and before _finish gets to the timer registry.
        SKIP: {
            require Config;
            skip('requires SIGUSR1', 3) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
            my $id = builtin::refaddr($future[3]);
            {
                my $wake = \&XPerl::Task::_wake;
                local $SIG{USR1} = sub { die 'interrupted settlement' };
                local *XPerl::Task::_wake = sub ($task) {
                    kill 'USR1', $$ if builtin::refaddr($task) == $id;
                    return $wake->($task);
                };
                eval { $future[3]->cancel };
                ok($future[3]->failed && "$@" =~ /interrupted settlement/,
                    'the signal interrupts cancellation after terminal publication');
                ok(!exists $XPerl::Task::SCHEDULER->{tasks}{$id},
                    'interrupted terminal cancellation retires task ownership');
            }
            XPerl::Task::_poll_timers();
            ok(!exists $XPerl::Task::SCHEDULER->{timers}{$id},
                'the next timer poll retires the interrupted cancellation');
        }

        my $created;
        my $operation = bless [sub { $created = XPerl::Task->delay(0) }], 'TimerOnRelease';
        my $request = XPerl::Task::_io_submit($operation, 111, $timeout);
        undef $operation;
        $now = 111;
        XPerl::Task::_poll_timers();
        ok($request->failed && defined $created, 'expiry cleanup registered a new timer');
        XPerl::Task::_poll_timers();
        ok($created->completed, 'a timer registered during retirement survives cache publication');

        my $anchor = XPerl::Task->delay(4000);
        XPerl::Task::_poll_timers();
        my $weak = $anchor;
        builtin::weaken($weak);
        $anchor->cancel;
        undef $anchor;
        ok(!defined $weak, 'retaining a scan boundary does not retain its timer task');
        my $next = XPerl::Task->delay(0);
        XPerl::Task::_poll_timers();
        ok($next->completed, 'a new due timer survives removal of the old scan boundary');
    };
    run($root->());
}

SKIP: {
    skip('the suffix lookup is disabled with unsafe signals', 7)
        if ($ENV{PERL_SIGNALS} // '') eq 'unsafe';
    my @tasks = map { XPerl::Task->resolved } 1..80;
    my @ids = map { builtin::refaddr($_) } @tasks;
    my %timers;
    @timers{@ids} = @tasks;
    my $after = sub ($index) {
        return XPerl::Task::_timer_after(\%timers, $tasks[$index], $ids[$index]);
    };
    is($after->(-1), 0, 'the last timer has an empty suffix');
    is($after->(-2), $ids[-1], 'a single later registration returns its ID');
    ok(!defined $after->(-3), 'multiple later registrations require an ordered scan');

    keys %timers;
    my $first = each %timers;
    $after->(-2);
    my $second = each %timers;
    is("$first,$second", "$ids[0],$ids[1]", 'the suffix lookup preserves the hash iterator');

    $timers{$ids[-1]} = XPerl::Task->resolved;
    ok(!defined $after->(-1), 'the same key with a different referent rejects the old anchor');
    delete $timers{$ids[-1]};
    my @tail;
    for (1..400) {
        my $task = XPerl::Task->resolved;
        my $id = builtin::refaddr($task);
        $timers{$id} = $task;
        push @tail, $id;
    }
    delete @timers{@tail[0..$#tail - 1]};
    ok(!defined $after->(-2), 'a long suffix of vacant slots falls back even with one later timer');
    keys %timers = 2048;
    is($after->(-2), $tail[-1], 'compaction keeps the live anchor and the remaining timer in order');
}

done_testing;
