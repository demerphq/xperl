#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use v5.40;
use async;
use feature qw(generator);
use builtin qw(iter refaddr weaken);
use XPerl::Task::CancellationSource;
no warnings qw(experimental::builtin experimental::defer);

{
    my $source = XPerl::Task::CancellationSource->new;
    my $token = $source->token;

    ok(!$token->requested, 'a new token has no request');
    ok(!defined $token->reason, 'a pending token has no reason');
    is(refaddr($source->token), refaddr($token), 'the source returns its token');

    ok($source->request, 'a request with an undefined reason is accepted');
    ok($token->requested, 'the request is visible separately from its reason');
    ok(!defined $token->reason, 'an accepted undefined reason stays undefined');
    ok(!$source->request('later'), 'a repeated request is ignored');
    ok(!defined $token->reason, 'a repeated request cannot replace the first reason');

    my $observed = run($token->wait_task);
    is(refaddr($observed), refaddr($token), 'a completed wait resolves to its token');
}

{
    my $reason = [];
    my $source = XPerl::Task::CancellationSource->new;
    my $token = $source->token;
    my $reason_ref = $reason;
    weaken($reason_ref);

    ok($source->request($reason), 'a reference reason is accepted');
    undef $reason;
    is(refaddr($token->reason), refaddr($reason_ref), 'the token retains reference identity');
}

{
    my $reason = 'initial';
    my $source = XPerl::Task::CancellationSource->new;
    my $token = $source->token;

    ok($source->request($reason), 'a scalar reason is accepted');
    $reason = 'changed';
    is($token->reason, 'initial', 'the reason is captured when request is called');
}

{
    package ReentrantCancellationReason {
        sub TIESCALAR { bless {source => $_[1]}, $_[0] }
        sub FETCH {
            my ($self) = @_;
            $self->{source}->request('inner') unless $self->{requested}++;
            return 'outer';
        }
    }

    my $source = XPerl::Task::CancellationSource->new;
    tie my $reason, 'ReentrantCancellationReason', $source;

    ok(!$source->request($reason), 'a reentrant request can settle first');
    is($source->token->reason, 'inner', 'the first reentrant publication is retained');
}

{
    my ($source, $token, $first, $second);
    my $root = async sub () {
        $source = XPerl::Task::CancellationSource->new;
        $token = $source->token;
        $first = $token->wait_task;
        $second = $token->wait_task;

        ok(refaddr($first) != refaddr($second), 'each wait returns a distinct observer');
        cede;
        ok($first->state eq 'waiting' && $second->state eq 'waiting',
            'both observers wait on the shared request');

        $first->cancel;
        ok($source->request('stop'), 'the source accepts a request after observers wait');
        is(refaddr(await $second), refaddr($token), 'the surviving observer receives the token');
        ok($first->failed, 'cancelling one observer leaves it cancelled');
        is($token->reason, 'stop', 'the token retains the published reason');

        my $late = await $token->wait_task;
        is(refaddr($late), refaddr($token), 'a later observer sees an earlier request');
        return 'acknowledged';
    };

    is(run($root->()), 'acknowledged', 'waiter cancellation does not affect the source');
}

{
    my ($source, $token);
    my $root = async sub () {
        $source = XPerl::Task::CancellationSource->new;
        $token = $source->token;
        my $wait = $token->wait_task;
        cede;
        return 'root finished';
    };

    is(run($root->()), 'root finished', 'a run can finish before a request');
    my $caught;
    try { $token->requested }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
        'run teardown is visible through requested');

    $caught = undef;
    try { $token->reason }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
        'run teardown is visible through reason');

    $caught = undef;
    try { run($token->wait_task) }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
        'a later observer propagates run teardown');
}

{
    my $source;
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $request_failure;
    my $root = async sub () {
        $source = XPerl::Task::CancellationSource->new;
        XPerl::Task::_sched_set_backend_error($XPerl::Task::SCHEDULER, $failure);
        defer { XPerl::Task::_sched_delete_backend_error($XPerl::Task::SCHEDULER) }
        try { $source->request('must not report success') }
        catch ($cause, $exception) { $request_failure = $exception }
        return 'driver finished';
    };

    is(run($root->()), 'driver finished', 'the driver scope exits after a failed publication');
    is(refaddr($request_failure), refaddr($failure),
        'request propagates a terminal publication failure');

    for my $query (
        ['requested', sub { $source->token->requested }],
        ['reason', sub { $source->token->reason }],
        ['wait_task', sub { run($source->token->wait_task) }],
    ) {
        my $caught;
        try { $query->[1]->() }
        catch ($cause, $exception) { $caught = $exception }
        is(refaddr($caught), refaddr($failure),
            "$query->[0] preserves the terminal publication failure");
    }
}

{
    my $token;
    {
        my $source = XPerl::Task::CancellationSource->new;
        $token = $source->token;
    }

    my $caught;
    try { $token->requested }
    catch ($cause, $exception) { $caught = $exception }
    isa_ok($caught, 'XPerl::Exception');
    ok($caught->has_diagnostic('ERROR_ASYNC_TASK_ABANDONED'),
        'dropping a pending source publishes the existing abandonment failure');

    $caught = undef;
    try { $token->reason }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_TASK_ABANDONED'),
        'reason propagates source abandonment');

    $caught = undef;
    try { run($token->wait_task) }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_TASK_ABANDONED'),
        'a waiter propagates source abandonment');
}

{
    my $reason = [];
    my $weak_reason = $reason;
    weaken($weak_reason);
    my $source = XPerl::Task::CancellationSource->new;
    my $token = $source->token;

    $source->request($reason);
    undef $reason;
    ok(defined $weak_reason, 'the request retains its reason while observable');
    undef $source;
    undef $token;
    ok(!defined $weak_reason, 'dropping source and token releases the reason');
}

{
    my $source = XPerl::Task::CancellationSource->new;
    my $token = $source->token;
    my @weak_stops;

    my $race_scope = async sub ($token, $weak_stops) {
        my $stop = $token->wait_task;
        push @$weak_stops, $stop;
        weaken($weak_stops->[-1]);

        defer {
            $stop->cancel unless $stop->completed || $stop->failed;
        }

        for (1..16) {
            my $work = (async sub () {
                cede;
                return 'ready';
            })->();
            is(await XPerl::Task->race($work, $stop), 'ready',
                'work wins while the same stop observer is reused');
            ok($stop->state eq 'waiting',
                'a work-winning race leaves its borrowed observer pending');
        }

        return 'scope finished';
    };

    my $root = async sub () {
        is(await $race_scope->($token, \@weak_stops), 'scope finished',
            'the owned stop observer is cleaned up with its scope');
        cede;
        ok(!$token->requested, 'retiring the observer leaves the token pending');
        ok($source->request('after races'), 'the token remains usable after race cleanup');
        is(refaddr(await $token->wait_task), refaddr($token),
            'a new observer receives the later request');
        return 'complete';
    };

    is(run($root->()), 'complete', 'work-winning races do not retain live observers');
    ok(!defined $weak_stops[0], 'scope cleanup releases the sole stop observer');
}

{
    my $source = XPerl::Task::CancellationSource->new;
    my $token = $source->token;
    my $root = async sub () {
        my $work = async sub () {
            while (!$token->requested) {
                cede;
            }
            return 'acknowledged';
        };
        my $requester = async sub () {
            cede;
            $source->request('cooperate');
            return;
        };
        my $work_task = $work->();
        my $request_task = $requester->();
        await $request_task;
        return await $work_task;
    };

    is(run($root->()), 'acknowledged',
        'worker completion acknowledges an explicit cooperative check');
}

{
    my $source = XPerl::Task::CancellationSource->new;
    my $token = $source->token;
    my $root = async sub () {
        my $work = async sub () {
            await XPerl::Task->delay(0.01);
            return 'work';
        };
        my $requester = async sub () {
            cede;
            $source->request('stop');
        };
        my $work_task = $work->();
        my $request_task = $requester->();
        my $winner = await XPerl::Task->race($work_task, $token->wait_task);
        await $request_task;
        return $winner;
    };

    is(refaddr(run($root->())), refaddr($token),
        'the token identifies the request branch in a race');
}

# Cancelling a suspended task unwinds its scopes before cancel() returns.
{
    package CancelGuard {
        our @log;
        sub new ($class, $name) { bless [$name], $class }
        sub DESTROY ($self) { push @log, $self->[0] }
    }
    our $setting = 'outside';

    # Start a task, let it reach its await, and report what cancelling it
    # released.
    async sub released_by_cancel ($body) {
        my $task = $body->();
        await XPerl::Task->delay(0);
        is($task->state, 'waiting', 'the task is suspended');
        is("@CancelGuard::log", '', 'nothing has been released yet');

        $task->cancel;
        my $released = "@CancelGuard::log";
        @CancelGuard::log = ();
        ok($task->failed, 'the task is cancelled');
        return $released;
    }

    my $lexicals = run(released_by_cancel(async sub () {
        my $outer = CancelGuard->new('outer');
        {
            my $inner = CancelGuard->new('inner');
            await XPerl::Task->delay(60);
        }
    }));
    is($lexicals, 'inner outer', 'lexicals go, innermost scope first');

    my $blocks = run(released_by_cancel(async sub () {
        local $setting = 'inside';
        defer { push @CancelGuard::log, "defer:$setting" }
        try {
            my $guard = CancelGuard->new('guard');
            await XPerl::Task->delay(60);
        }
        catch ($e) { push @CancelGuard::log, 'caught' }
        push @CancelGuard::log, 'resumed';
    }));
    is($blocks, 'guard defer:inside', 'cleanup blocks run, and nothing sees an exception');
    is($setting, 'outside', 'a local value is restored');

    my $called = run(released_by_cancel(async sub () {
        my $sub = sub {
            my $guard = CancelGuard->new('in call');
            await XPerl::Task->delay(60);
        };
        $sub->();
    }));
    is($called, 'in call', 'the frame of a call the task was making goes too');

    my $generator = run(released_by_cancel(async sub () {
        for my $item (iter(gen {
            my $guard = CancelGuard->new('in generator');
            await XPerl::Task->delay(60);
            yield 1;
        })) { }
    }));
    is($generator, 'in generator', 'and that of a generator it was looping over');
}

# A task made outside a run starts only when something in a run awaits it.
# Cancelling it before then leaves nothing to unwind.
{
    my $started = 0;
    my $task = (async sub ($guard) { $started = 1; await XPerl::Task->delay(60) })
        ->(CancelGuard->new('argument'));
    run((async sub () {
        await XPerl::Task->delay(0);
        $task->cancel;
    })->());

    ok(!$started, 'the body of an unstarted task never runs');
    ok($task->failed, 'it is cancelled all the same');
    is("@CancelGuard::log", 'argument', 'and lets go of its arguments');
}

done_testing();
1;
