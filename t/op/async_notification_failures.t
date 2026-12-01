#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use v5.40;
use strict;
use warnings;
use async;
use builtin qw(refaddr);
use XPerl::Exception ();
use XPerl::Task ();
no warnings 'experimental::builtin';

{
    package FailOnSecondFetch;

    sub TIESCALAR {
        my ($class, $failure) = @_;
        return bless {failure => $failure, value => undef, fetches => 0}, $class;
    }

    sub STORE { $_[0]{value} = $_[1] }

    sub FETCH {
        my ($self) = @_;
        die $self->{failure} if ++$self->{fetches} == 2;
        return $self->{value};
    }
}

async sub wait_for_gate ($gate) {
    await $gate;
    return 'source completed';
}

async sub observe_source ($source) {
    return await $source;
}

async sub fail_normally () {
    die "ordinary task failure\n";
}

async sub catch_normal_failure () {
    my $ok = eval { await fail_normally(); 1 };
    ok(!$ok, 'an ordinary task exception remains catchable');
    like($@, qr/ordinary task failure/,
        'the caught task exception retains its original message');
    isa_ok(${^ERROR_OBJ}, 'XPerl::Exception',
        'the caught task exception remains canonical');
    return await XPerl::Task->resolved('recovered');
}

sub with_resume_failure ($holder, $failure, $body) {
    my $resume_waiter = \&XPerl::Task::_resume_waiter;
    my $armed = 1;
    no warnings 'redefine';
    local *XPerl::Task::_resume_waiter = sub ($source, $waiter) {
        if ($armed && $holder->{source}
            && refaddr($source) == refaddr($holder->{source})) {
            $armed = 0;
            die $failure;
        }
        return $resume_waiter->($source, $waiter);
    };
    return $body->();
}

sub with_wake_failure ($holder, $failure, $body) {
    my $wake = \&XPerl::Task::_wake;
    my $armed = 1;
    no warnings 'redefine';
    local *XPerl::Task::_wake = sub ($source) {
        if ($armed && $holder->{source}
            && refaddr($source) == refaddr($holder->{source})) {
            $armed = 0;
            die $failure;
        }
        return $wake->($source);
    };
    return $body->();
}

sub with_queue_failure ($holder, $failure, $body) {
    my $queue_runnable = \&XPerl::Task::_queue_runnable;
    my $armed = 1;
    no warnings 'redefine';
    local *XPerl::Task::_queue_runnable = sub ($task) {
        if ($armed && $holder->{waiter}
            && refaddr($task) == refaddr($holder->{waiter})) {
            $armed = 0;
            $task->{queued} = 1;
            die $failure;
        }
        return $queue_runnable->($task);
    };
    return $body->();
}

sub with_post_queue_failure ($holder, $failure, $body) {
    my $queue_runnable = \&XPerl::Task::_queue_runnable;
    my $armed = 1;
    no warnings 'redefine';
    local *XPerl::Task::_queue_runnable = sub ($task) {
        $queue_runnable->($task);
        if ($armed && $holder->{waiter}
            && refaddr($task) == refaddr($holder->{waiter})) {
            $armed = 0;
            die $failure;
        }
        return;
    };
    return $body->();
}

sub assert_waiters_retired ($label, $first, $second) {
    is($first->state, 'failed', "$label first waiter is retired");
    is($second->state, 'failed', "$label second waiter is retired");
    ok(!defined $first->{dependency}, "$label first waiter detached");
    ok(!defined $second->{dependency}, "$label second waiter detached");
}

is(run(catch_normal_failure()), 'recovered',
    'a caught user failure does not poison the task driver');

{
    my %holder;
    my ($root, $source, $first, $second);
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $cancel_error = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');

    my $cancel_during_settlement = async sub () {
        my ($gate, $gate_resolver) = XPerl::Task->deferred;
        $holder{gate_resolver} = $gate_resolver;
        $source = wait_for_gate($gate);
        $holder{source} = $source;
        $first = observe_source($source);
        $second = observe_source($source);
        cede;

        is(scalar(grep { defined } @{$source->{waiters}}), 2,
            'both waiters are suspended before settlement failure');
        my $ok = eval { $source->cancel($cancel_error); 1 };
        my $caught = ${^ERROR_OBJ} // $@;
        ok(!$ok, 'cancellation reports a post-publication settlement failure');
        is(refaddr($caught), refaddr($failure),
            'cancellation preserves the settlement exception');
        return 'application caught settlement failure';
    };
    $root = $cancel_during_settlement->();

    my $ok = eval {
        with_wake_failure(\%holder, $failure, sub { run($root); 1 });
    };
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'a caught settlement failure aborts run');
    is(refaddr($error), refaddr($failure),
        'run preserves the settlement exception');
    is($source->state, 'failed', 'source remains terminal after settlement failure');
    assert_waiters_retired('settlement-failure teardown', $first, $second);
}

{
    my %holder;
    my ($root, $source, $first, $second);
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $cancel_error = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');

    my $cancel_waiters = async sub () {
        my ($gate, $gate_resolver) = XPerl::Task->deferred;
        $holder{gate_resolver} = $gate_resolver;
        $source = wait_for_gate($gate);
        $holder{source} = $source;
        $first = observe_source($source);
        $second = observe_source($source);
        cede;

        is(scalar(grep { defined } @{$source->{waiters}}), 2,
            'both waiters are suspended before cancellation');
        my $ok = eval { $source->cancel($cancel_error); 1 };
        my $caught = ${^ERROR_OBJ} // $@;
        ok(!$ok, 'cancellation reports a notification failure');
        is(refaddr($caught), refaddr($failure),
            'cancellation preserves the notification exception');
        return 'application caught cancellation failure';
    };
    $root = $cancel_waiters->();

    my $ok = eval {
        with_resume_failure(\%holder, $failure, sub { run($root); 1 });
    };
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'a caught cancellation notification failure aborts run');
    is(refaddr($error), refaddr($failure),
        'run preserves the cancellation notification exception');
    is($source->state, 'failed', 'cancelled source remains terminal');
    assert_waiters_retired('cancellation teardown', $first, $second);
}

{
    my %holder;
    my ($root, $source, $first, $second);
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');

    my $complete_with_waiters = async sub () {
        my ($gate, $resolver) = XPerl::Task->deferred;
        $source = wait_for_gate($gate);
        $holder{source} = $source;
        $first = observe_source($source);
        $second = observe_source($source);
        cede;

        is(scalar(grep { defined } @{$source->{waiters}}), 2,
            'both waiters are suspended before completion');
        $resolver->resolve('release') or die 'gate did not resolve';
        cede;
        cede;
        return 'root must not report success';
    };
    $root = $complete_with_waiters->();

    my $ok = eval {
        with_resume_failure(\%holder, $failure, sub { run($root); 1 });
    };
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'a completion notification failure aborts run');
    is(refaddr($error), refaddr($failure),
        'run preserves the completion notification exception');
    is($source->state, 'completed',
        'the completed source keeps its published result');
    is($root->state, 'failed',
        'the driver does not accept the root success after notification failure');
    assert_waiters_retired('completion teardown', $first, $second);
}

{
    my ($root, $source, $first, $second);
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $cancel_error = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');

    my $observe_failure = async sub ($task) {
        my $ok = eval { await $task; 1 };
        return $ok ? 'source succeeded' : 'source failed';
    };
    my $cancel_with_tied_fetch = async sub () {
        $source = XPerl::Task->delay(1000);
        tie $source->{error}, 'FailOnSecondFetch', $failure;
        $first = $observe_failure->($source);
        $second = $observe_failure->($source);
        await XPerl::Task->delay(0);

        is(scalar(grep { defined } @{$source->{waiters}}), 2,
            'both observers wait before the tied fetch failure');
        my $ok = eval { $source->cancel($cancel_error); 1 };
        my $caught = ${^ERROR_OBJ} // $@;
        ok(!$ok, 'the caller catches the interrupted waiter handoff');
        is(refaddr($caught), refaddr($failure),
            'the caller receives the tied fetch exception');
        return 'root caught the cancellation failure';
    };
    $root = $cancel_with_tied_fetch->();

    my $ok = eval { run($root); 1 };
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'run reports a lost live waiter handoff');
    is(refaddr($error), refaddr($failure),
        'run retains the original tied fetch exception');
    is($source->state, 'failed', 'the source remains terminal');
    ok($first->failed && $second->failed,
        'unfinished observers are retired during fatal run cleanup');
}

{
    my %holder;
    my ($root, $source, $first, $second);
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $cancel_error = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');

    my $cancel_after_queue = async sub () {
        $source = XPerl::Task->delay(1000);
        $first = observe_source($source);
        $second = observe_source($source);
        $holder{waiter} = $second;
        await XPerl::Task->delay(0);
        is(scalar(grep { defined } @{$source->{waiters}}), 2,
            'both observers wait before the queue marker failure');

        my $ok = eval { $source->cancel($cancel_error); 1 };
        my $caught = ${^ERROR_OBJ} // $@;
        ok(!$ok, 'the caller catches failure after the queued marker is set');
        is(refaddr($caught), refaddr($failure),
            'the caller receives the queue interruption');
        return 'root caught the queue failure';
    };
    $root = $cancel_after_queue->();

    my $ok = eval {
        with_queue_failure(\%holder, $failure, sub { run($root); 1 });
    };
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'run reports a waiter that was marked queued but not inserted');
    is(refaddr($error), refaddr($failure),
        'run preserves the queue interruption');
    assert_waiters_retired('queued waiter teardown', $first, $second);
}

{
    my %holder;
    my ($root, $source, $waiter);
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $cancel_error = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');

    my $cancel_after_queue = async sub () {
        $source = XPerl::Task->delay(1000);
        $waiter = observe_source($source);
        $holder{waiter} = $waiter;
        await XPerl::Task->delay(0);
        my $ok = eval { $source->cancel($cancel_error); 1 };
        ok(!$ok, 'the caller catches an error after physical queue insertion');
        is(refaddr(${^ERROR_OBJ} // $@), refaddr($failure),
            'the caller receives the post-insertion exception');
        my $waiter_ok = eval { await $waiter; 1 };
        ok(!$waiter_ok, 'the observer receives the source failure');
        is(refaddr(${^ERROR_OBJ} // $@), refaddr($cancel_error),
            'the observer receives the published cancellation exception');
        return 'root continues after completed notification';
    };
    $root = $cancel_after_queue->();

    my $ok = eval {
        with_post_queue_failure(\%holder, $failure, sub { run($root); 1 });
    };
    ok($ok, 'a physically queued waiter keeps the run recoverable');
}

done_testing();
