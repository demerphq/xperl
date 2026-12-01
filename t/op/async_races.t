#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use v5.40;
use async;
use feature 'defer';
use builtin qw(refaddr weaken);
no warnings qw(experimental::builtin experimental::defer);

# Inputs are borrowed. This example owns only its observer tasks and the
# inputs explicitly listed as owned, such as a private timeout timer.
# The first observer to publish wins. This does not order physical events
# which became available before their observers could run.
sub first_result ($inputs, $owned = [], $observed = [], $started = undef) {
    my ($winner, $publish) = XPerl::Task->deferred;
    my @observers;
    my $starting = 0;
    defer {
        for my $task (@observers, @$owned) {
            $task->cancel unless $task->completed || $task->failed;
        }
    }
    for my $index (0..$#$inputs) {
        my $input = $inputs->[$index];
        my $observer = (async sub () {
            ++$starting;
            $started->resolve if defined $started && $starting == @$inputs;
            my $value;
            my $ok = eval { $value = await $input; 1 };
            $publish->resolve([$index, !!$ok, $ok ? $value : (${^ERROR_OBJ} // $@)]);
        })->();
        push @observers, $observer;
        push @$observed, $observer;
    }
    return await $winner;
}

{
    my $main = async sub () {
        my $result = first_result([
            XPerl::Task->resolved(undef), XPerl::Task->resolved('other'),
        ]);
        is($result->[0], 0, 'the FIFO driver observes already available inputs in registration order');
        ok($result->[1], 'an undef winner is successful');
        ok(!defined $result->[2], 'an undef winner keeps its value');
    };
    run($main->());
}

{
    my $main = async sub () {
        my ($source, $producer) = XPerl::Task->deferred;
        my $timeout = XPerl::Task->delay(100);
        my $work = (async sub () {
            await XPerl::Task->delay(0);
            $producer->resolve('source');
        })->();
        my @observers;
        my $result = first_result([$source, $timeout], [$timeout], \@observers);
        is($result->[0], 0, 'the source can win against an owned timeout');
        ok($result->[1], 'a successful race retains its success marker');
        is($result->[2], 'source', 'the winner supplies its value');
        ok($timeout->failed, 'the race cancels its losing private timer');
        ok(!grep({ !$_->completed && !$_->failed } @observers), 'all race observers are terminal before returning');
        await $work;
    };
    run($main->());
}

{
    my $main = async sub () {
        my ($source, $producer) = XPerl::Task->deferred;
        my $sibling = (async sub () { return await $source })->();
        my $timeout = XPerl::Task->delay(0);
        my @observers;
        my $result = first_result([$source, $timeout], [$timeout], \@observers);
        is($result->[0], 1, 'the timeout can win against an unfinished source');
        ok($timeout->completed, 'the winning timeout remains completed');
        is($source->state, 'pending', 'a timeout leaves the borrowed source pending');
        is($sibling->state, 'waiting', 'a sibling observer keeps waiting for that source');
        ok($observers[0]->failed, 'the losing race observer is cancelled');
        $producer->resolve('later');
        is(await $sibling, 'later', 'the shared source can still satisfy its sibling');
    };
    run($main->());
}

{
    my $main = async sub () {
        my ($source, $producer) = XPerl::Task->deferred;
        my $timeout = XPerl::Task->delay(100);
        my ($started, $publish_started) = XPerl::Task->deferred;
        my @observers;
        my $race = (async sub () {
            return first_result([$source, $timeout], [$timeout], \@observers, $publish_started);
        })->();
        await $started;
        is(scalar(grep { $_->state eq 'waiting' } @observers), 2, 'the race observers have suspended');
        $race->cancel;
        ok($race->failed, 'the race owner can be cancelled');
        ok(!grep({ !$_->failed } @observers), 'owner cleanup cancels its observers');
        ok($timeout->failed, 'owner cleanup cancels its private timer');
        is($source->state, 'pending', 'owner cleanup preserves a borrowed source');
        $producer->resolve('survives');
        is(await $source, 'survives', 'the borrowed result survives cancellation of the whole race');
    };
    run($main->());
}

{
    my $main = async sub () {
        my ($failed, $producer) = XPerl::Task->deferred;
        $failed->cancel;
        eval { $failed->result };
        my $exception = ${^ERROR_OBJ};
        my $timeout = XPerl::Task->delay(100);
        my $result = first_result([$failed, $timeout], [$timeout]);
        is($result->[0], 0, 'a failed input can win a race');
        ok(!$result->[1], 'the race retains the failure marker');
        is(refaddr($result->[2]), refaddr($exception), 'the winning failure keeps its canonical exception');
        is($result->[2]->contents->[0]->code, 'ERROR_ASYNC_TASK_CANCELLED',
            'the winning failure retains its diagnostic');
        ok($timeout->failed, 'a failed winner still cancels the owned timer');
    };
    run($main->());
}

{
    my $main = async sub () {
        my ($source, $producer) = XPerl::Task->deferred;
        my @weak;
        for (1..64) {
            my $timeout = XPerl::Task->delay(0);
            my @observers;
            first_result([$source, $timeout], [$timeout], \@observers);
            for my $observer (@observers) {
                push @weak, $observer;
                weaken($weak[-1]);
            }
        }
        is(scalar(grep { defined } @weak), 0, 'repeated timeouts release all race observers');
        is($source->state, 'pending', 'repeated timeouts preserve the shared source');
        $producer->resolve(undef);
        ok(!defined await $source, 'the surviving source can publish an undef result');
    };
    run($main->());
}

{
    my $main = async sub () {
        my ($ended, $publish_end) = XPerl::Task->deferred;
        my (@events, $original_failure);
        my $application = (async sub () {
            my ($cleanup_ready, $allow_cleanup) = XPerl::Task->deferred;
            my ($started, $publish_started) = XPerl::Task->deferred;
            my ($blocked, $release_blocked) = XPerl::Task->deferred;
            my $child = (async sub () {
                defer { push @events, 'unwound' }
                await $cleanup_ready;
                push @events, 'cleanup started';
                $publish_started->resolve;
                await $blocked;
                push @events, 'cleanup finished';
            })->();
            eval { die "application failed\n" };
            $original_failure = ${^ERROR_OBJ} // $@;
            $allow_cleanup->resolve;
            await $started;
            my $deadline = XPerl::Task->delay(0);
            my $outcome = first_result([$child, $deadline], [$deadline]);
            is($outcome->[0], 1, 'the grace deadline wins against unfinished cleanup');
            is($child->state, 'waiting', 'graceful cleanup is still suspended at its deadline');
            $child->cancel;
            ok($child->failed, 'the owner explicitly terminates unfinished cleanup');
            $publish_end->resolve(join(',', @events));
            die $original_failure;
        })->();
        my $observer = (async sub () { return await $ended })->();
        my $ok = eval { await $application; 1 };
        my $caught = ${^ERROR_OBJ} // $@;
        ok(!$ok, 'forced child cleanup preserves application failure');
        is(refaddr($caught), refaddr($original_failure), 'escalation preserves the original exception envelope');
        is(await $observer, 'cleanup started,unwound', 'end notification follows forced scope unwind');
    };
    run($main->());
}

done_testing();
