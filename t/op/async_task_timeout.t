#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('POSIX');
    skip_all_without_dynamic_extension('List::Util');
}
use xperl;
use XPerl::Task ();

{
    async sub values_after_cede (@values) { cede; return @values }
    for my $values ([], [undef], [qw(a b c)]) {
        my ($source) = values_after_cede(@$values);
        my $observer = $source->with_timeout(60);
        ok(eq_array([run($observer)], $values), 'observer forwards a pending source result');
        ok(eq_array([run($source->with_timeout(0))], $values),
            'observer forwards a completed source result');
    }
}
{
    my $source = XPerl::Task->resolved('ready');
    is(run($source->with_timeout(0)), 'ready', 'an already terminal source supplies its result');
}
{
    my ($source, $producer) = XPerl::Task->deferred;
    my $caught;
    try { run($source->with_timeout(0)) }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught && $caught->has_diagnostic('ERROR_ASYNC_TASK_TIMEOUT'),
        'an unfinished source times out through a structured diagnostic');
    ok(!$source->completed && !$source->failed, 'a zero timeout does not enroll its borrowed source');
    $producer->resolve('later');
    is($source->result, 'later', 'the borrowed result remains available');
}
{
    my ($source, $producer) = XPerl::Task->deferred;
    my $root = (async sub () {
        my $observer = $source->with_timeout(1000);
        cede;
        $producer->resolve(undef);
        my $value = await $observer;
        is(scalar keys %{XPerl::Task::_sched_get_timers($XPerl::Task::SCHEDULER)}, 0,
            'successful observation retires its private timer before the root ends');
        return $value;
    })->();
    ok(!defined run($root), 'a successful undefined result cancels its private deadline');
}
{
    my $clock = 100;
    no warnings 'redefine';
    local *XPerl::Task::_now = sub () { $clock };
    my ($source, $producer) = XPerl::Task->deferred;
    my $root = (async sub () {
        my $observer = $source->with_timeout(1);
        my $advance = (async sub () { $clock = 500 })->();
        my $caught;
        try { await $observer } catch ($cause, $exception) { $caught = $exception }
        ok($caught && $caught->has_diagnostic('ERROR_ASYNC_TASK_TIMEOUT'),
            'the driver observes expiry of a private deadline');
        is(scalar keys %{XPerl::Task::_sched_get_timers($XPerl::Task::SCHEDULER)}, 0,
            'expiry retires the private timer before the root ends');
        ok(!$source->completed && !$source->failed, 'expiry preserves the borrowed source');
        $producer->resolve('after expiry');
        await $advance;
        return await $source;
    })->();
    is(run($root), 'after expiry', 'a longer-lived root can reuse the timed-out source');
}
{
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $source = XPerl::Task->rejected($failure);
    my $caught;
    try { run($source->with_timeout(1)) }
    catch ($cause, $exception) { $caught = $exception }
    is(refaddr($caught), refaddr($failure), 'source failure retains its exception');
}
for my $invalid (undef, -1, 'no', [], 'Inf', 'NaN') {
    my $caught;
    try { XPerl::Task->resolved(1)->with_timeout($invalid) }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught && $caught->has_diagnostic('ERROR_ASYNC_TIMEOUT_DURATION'),
        'invalid timeout duration uses the catalog');
}

{
    my $clock = 100;
    no warnings 'redefine';
    local *XPerl::Task::_now = sub () { $clock };
    my ($source, $producer) = XPerl::Task->deferred;
    my $observer = $source->with_timeout(1);
    $clock = 500;
    $producer->resolve('late but ready');
    is(run($observer), 'late but ready',
        'a terminal source wins when the observer first starts after its deadline');
}
{
    my $clock = 100;
    no warnings 'redefine';
    local *XPerl::Task::_now = sub () { $clock };
    my $started = 0;
    my $source = (async sub () { ++$started })->();
    my $observer = $source->with_timeout(1);
    $clock = 500;
    my $caught;
    try { run($observer) } catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_TASK_TIMEOUT'), 'an unstarted observer retains its original deadline');
    is($started, 0, 'an expired observer does not start its borrowed source');
}
for my $yield_first (0, 1) {
    my $clock = 100;
    no warnings 'redefine';
    local *XPerl::Task::_now = sub () { $clock };
    my $root = (async sub () {
        my $source = (async sub () {
            cede if $yield_first;
            $clock = 500;
            return 'source';
        })->();
        return await $source->with_timeout(1);
    })->();
    my ($result, $caught);
    try { $result = run($root) } catch ($cause, $exception) { $caught = $exception }
    if ($yield_first) {
        ok($caught && $caught->has_diagnostic('ERROR_ASYNC_TASK_TIMEOUT'),
            'an expired private timer wins when both inputs are terminal before enrollment');
    } else {
        is($result, 'source', 'a result ready before the observer starts wins');
    }
}
{
    my ($source, $producer) = XPerl::Task->deferred;
    my $root = (async sub () {
        my $observer = $source->with_timeout(1000);
        my $sibling = (async sub () { return await $source })->();
        cede;
        cede;
        is(scalar(grep { defined } @{XPerl::Task::_get_waiters($source)}), 2,
            'both the timeout race and sibling have subscribed');
        $observer->cancel;
        ok($observer->failed, 'a pending timeout observer can be cancelled');
        is(scalar keys %{XPerl::Task::_sched_get_timers($XPerl::Task::SCHEDULER)}, 0,
            'cancelling an observer retires its private timer');
        ok(!$source->completed && !$source->failed, 'cancellation preserves the borrowed source');
        $producer->resolve('sibling');
        return await $sibling;
    })->();
    is(run($root), 'sibling', 'another observer survives cancellation');
}
{
    my $source = (async sub () { return 'not started' })->();
    my $observer = $source->with_timeout(1000);
    $observer->cancel;
    ok(!$source->completed && !$source->failed, 'cancelling before start leaves the source untouched');
    is(run($source), 'not started', 'the source can subsequently run independently');
}
{
    my ($source, $producer) = XPerl::Task->deferred;
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my ($owned_timer, $caught);
    my $continued = 0;
    my $cancel = \&XPerl::Task::cancel;
    my $armed = 1;
    {
        no warnings 'redefine';
        local *XPerl::Task::cancel = sub ($task, @args) {
            if ($armed && XPerl::Task::_has_timeout_error($task)) {
                $armed = 0;
                $owned_timer = $task;
                die $failure;
            }
            return $cancel->($task, @args);
        };
        try {
            run((async sub () {
                my $observer = $source->with_timeout(1000);
                cede;
                $producer->resolve('win');
                try { await $observer } catch ($cause, $exception) { }
                $continued = 1;
                return 'cleanup failure caught';
            })->());
        }
        catch ($cause, $exception) { $caught = $exception }
    }
    ok(!$continued, 'private-retirement failure prevents the waiting root from continuing');
    is(refaddr($caught), refaddr($failure), 'run preserves the private-retirement exception');
    ok($owned_timer && $owned_timer->failed, 'run cleanup retires the interrupted private timer');
}

{
    my ($source, $producer) = XPerl::Task->deferred;
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $retire = \&XPerl::Task::_retire_private;
    my $armed = 1;
    my $result;
    {
        no warnings 'redefine';
        local *XPerl::Task::_retire_private = sub ($task) {
            if ($armed && XPerl::Task::_has_timeout_error($task) && XPerl::Task::_get_state($task) < 2) {
                $armed = 0;
                die $failure;
            }
            return $retire->($task);
        };
        $result = run((async sub () {
            my $observer = $source->with_timeout(1000);
            cede;
            cede;
            $producer->resolve('source won');
            my $caught;
            try { await $observer } catch ($cause, $exception) { $caught = $exception }
            is(refaddr($caught), refaddr($failure),
                'interrupted cleanup dispatch preserves its exception');
            is(scalar keys %{XPerl::Task::_sched_get_timers($XPerl::Task::SCHEDULER)}, 0,
                'fallback retires a timer when its primary cleanup cannot start');
            return 'recovered with no private resources';
        })->());
    }
    is($result, 'recovered with no private resources',
        'the root can recover after fallback retirement finishes');
}

done_testing();
