#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use xperl;
use builtin qw(refaddr weaken);
use XPerl::Task::Group;
use XPerl::Exception ();

$SIG{ALRM} = sub { die "task group test timed out\n" };
alarm 30;

{
    my $failure;
    try { XPerl::Task::Group->start(sub { 42 }) }
    catch ($cause, $exception) { $failure = $exception }
    ok($failure->has_diagnostic('ERROR_ASYNC_GROUP_CONTEXT'), 'groups require an active run');
}

{
    my @finished;
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            $group->spawn(sub { await XPerl::Task->delay(0); push @finished, 'child' });
            $group->subgroup(sub ($nested) {
                $nested->spawn(sub { await XPerl::Task->delay(0); push @finished, 'nested' });
                return 'subgroup body';
            });
            return 42;
        });
        cede;
        my $late;
        try { $group->spawn(sub { die 'late member ran' }) }
        catch ($cause, $exception) { $late = $exception }
        ok($late && $late->has_diagnostic('ERROR_ASYNC_GROUP_CLOSED'),
            'body completion seals admission while children finish');
        my $withdrawn = $group->join;
        my $survivor = $group->join;
        $withdrawn->cancel;
        is(await $survivor, 42, 'joining waits for children and returns the body scalar');
        ok(eq_array([sort @finished], [qw(child nested)]), 'nested owned work finishes before the join');
        ok($withdrawn->failed, 'cancelling one join observer leaves it cancelled');
        is(await $group->join, 42, 'other and repeated join observers retain the result');
    };
    run($main->());
}

{
    my ($source, $resolver) = XPerl::Task->deferred;
    my $primary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my @cleanup;
    my $main = async sub () {
        my $unrelated = async sub () { return await $source };
        my $observer = $unrelated->();
        my $group = XPerl::Task::Group->start(sub ($group) {
            defer { push @cleanup, 'body' }
            $group->spawn(sub {
                defer { push @cleanup, 'sibling' }
                return await $source;
            });
            $group->spawn(sub { await XPerl::Task->delay(0); die $primary });
            return await $source;
        });
        my $failure;
        try { await $group->join }
        catch ($cause, $exception) { $failure = $exception }
        is(refaddr($failure), refaddr($primary), 'a group preserves its first canonical failure');
        ok(eq_array([sort @cleanup], [qw(body sibling)]), 'a failure unwinds the owned body and sibling');
        ok(!$source->failed && !$source->completed, 'owned cancellation leaves a borrowed source pending');
        $resolver->resolve('kept');
        is(await $observer, 'kept', 'unrelated work still observes the shared source');
    };
    run($main->());
}

{
    my $after_stop;
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            $group->spawn(sub {
                $group->stop;
                $after_stop = 1;
                cede;
            });
            await XPerl::Task->delay(100);
        });
        my $failure;
        try { await $group->join }
        catch ($cause, $exception) { $failure = $exception }
        ok($after_stop, 'a member can request stop without unwinding its running frame');
        ok($failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'), 'stop publishes its default reason');
        ok(!$group->stop, 'repeating stop does not change the terminal result');
    };
    run($main->());
}

{
    my $primary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $secondary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            $group->spawn(sub {
                defer { die $secondary }
                await XPerl::Task->delay(100);
            });
            await XPerl::Task->delay(0);
            die $primary;
        });
        my $failure;
        try { await $group->join }
        catch ($cause, $exception) { $failure = $exception }
        is(refaddr($failure), refaddr($primary), 'sibling cleanup cannot replace the primary failure');
        my $cleanup = $group->cleanup_failures;
        ok(@$cleanup && refaddr($cleanup->[0]) == refaddr($secondary),
            'cleanup failures retain their canonical exception for inspection');
    };
    run($main->());
}

{
    my ($group, $escaped);
    my $main = async sub () {
        $group = XPerl::Task::Group->start(sub { await XPerl::Task->delay(100) });
        $escaped = $group->join;
        return 'root ended';
    };
    is(run($main->()), 'root ended', 'the run can finish with an unfinished group');
    ok($group->failed && $escaped->failed, 'forced run teardown retires the group and escaped join');
    ok($group->finished, 'a failed group is finished');
}

{
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            $group->spawn(sub { await $group->join });
            return 'body';
        });
        my $failure;
        try { await $group->join }
        catch ($cause, $exception) { $failure = $exception }
        like("$failure", qr/Circular task dependency/, 'a member cannot join its own group unconditionally');
        my $allowed = XPerl::Task::Group->start(sub ($group) {
            $group->spawn(sub {
                await XPerl::Task->race($group->join, XPerl::Task->delay(0));
                return 'child';
            });
            return 42;
        });
        is(await $allowed->join, 42, 'an independent race alternative permits progress');
    };
    run($main->());
}

{
    my $owned;
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            $group->spawn_task(sub { return $owned = XPerl::Task->delay(100) });
            await XPerl::Task->delay(100);
        });
        cede;
        cede;
        $group->stop;
        try { await $group->join } catch ($cause, $exception) { }
        ok($owned && $owned->failed, 'owned task factories retire their private operations');
    };
    run($main->());
}

{
    my ($member, $injected);
    my $admit = \&XPerl::Task::_group_admit;
    no warnings 'redefine';
    local *XPerl::Task::_group_admit = sub ($owner, $task, $body) {
        $admit->($owner, $task, $body);
        unless ($body || $injected++) {
            $member = $task;
            die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
        }
    };
    my $ran;
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            try { $group->spawn(sub { $ran = 1 }) }
            catch ($cause, $exception) { }
            return 'caught admission error';
        });
        my $failure;
        try { await $group->join }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_TASK_ABANDONED'),
            'an admitted member failure remains visible when its caller catches the handoff error');
        ok($member->failed && !$ran, 'an interrupted admission has one retired member which never starts');
    };
    run($main->());
}

{
    my $primary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my ($group, $injected);
    my $publish = \&XPerl::Task::_group_publish;
    no warnings 'redefine';
    local *XPerl::Task::_group_publish = sub ($task, $state, $value) {
        if ($group && XPerl::Task::_get_group($task) && $state == 2 && !$injected++) {
            $group->stop($primary);
        }
        return $publish->($task, $state, $value);
    };
    my $main = async sub () {
        $group = XPerl::Task::Group->start(sub { return 'body result' });
        my $failure;
        try { await $group->join }
        catch ($cause, $exception) { $failure = $exception }
        ok($injected && $failure && refaddr($failure) == refaddr($primary),
            'a stop before final publication cannot be replaced by stale body success');
    };
    run($main->());
}

{
    my @unwound;
    my ($subgroup, $started);
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            $subgroup = $group->subgroup(sub ($nested) {
                defer { push @unwound, 'nested body' }
                $nested->spawn(sub {
                    defer { push @unwound, 'nested child' }
                    $started = 1;
                    await XPerl::Task->delay(100);
                });
                await XPerl::Task->delay(100);
            });
            await XPerl::Task->delay(100);
        });
        # Stop only once the whole tree is running. A timer can expire
        # before a busy machine gives the nested child its first turn.
        await XPerl::Task->delay(0) until $started;
        $group->stop;
        try { await $group->join } catch ($cause, $exception) { }
        ok($subgroup->failed && eq_array([sort @unwound], ['nested body', 'nested child']),
            'parent completion follows the owned subgroup and descendant unwind');
    };
    run($main->());
}

{
    my ($shared, $resolver) = XPerl::Task->deferred;
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            $group->spawn_task(sub { return $shared });
            return 'body';
        });
        my $failure;
        try { await $group->join }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_GROUP_FACTORY'),
            'a task factory cannot claim an existing borrowed pending task');
        ok(!$shared->failed && !$shared->completed,
            'rejecting the factory preserves its borrowed task');
        $resolver->resolve('shared');
        is(await $shared, 'shared', 'the borrowed result stays usable');
    };
    run($main->());
}

{
    my $weak;
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            my $member = $group->spawn(sub { return 1 });
            $weak = $member;
            weaken($weak);
            await $member;
            undef $member;
            cede;
            ok(!defined $weak, 'completed members release their ownership references');
            return 42;
        });
        is(await $group->join, 42, 'releasing a member preserves the group result');
    };
    run($main->());
}

{
    my $reason = {request => 'finish cleanup'};
    my ($ready, $signal) = XPerl::Task->deferred;
    my @finished;
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            my $token = $group->token;
            $group->subgroup(sub ($nested) {
                my $stop = $nested->token->wait_task;
                await $stop;
                is(refaddr($nested->token->reason), refaddr($reason),
                    'a parent request reaches its existing subgroup');
                await XPerl::Task->delay(0);
                push @finished, 'nested';
            });
            $signal->resolve;
            await $token->wait_task;
            my $failure;
            try { $group->spawn(sub { die 'late admission' }) }
            catch ($cause, $exception) { $failure = $exception }
            ok($failure->has_diagnostic('ERROR_ASYNC_GROUP_CLOSED'),
                'a cooperative request seals admission');
            await XPerl::Task->delay(0);
            push @finished, 'body';
            return 'acknowledged';
        });
        await $ready;
        ok($group->request_cancel($reason), 'a group accepts its first cooperative request');
        ok(!$group->request_cancel('replacement'), 'repeated requests preserve the first reason');
        is(await $group->join, 'acknowledged', 'cooperative cleanup may await and return normally');
        ok(eq_array([sort @finished], [qw(body nested)]), 'joining follows awaited descendant cleanup');
    };
    run($main->());
}

{
    my $unwound;
    my $reason = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub {
            defer { $unwound = 1 }
            await XPerl::Task->delay(100);
        });
        cede;
        my $failure;
        try { await $group->shutdown(0.001, $reason) }
        catch ($cause, $exception) { $failure = $exception }
        is(refaddr($failure), refaddr($reason), 'grace expiry forces termination with the supplied reason');
        ok($unwound && $group->failed, 'forced shutdown finishes after owned unwind');
    };
    run($main->());
}

{
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub ($group) {
            await $group->token->wait_task;
            await XPerl::Task->delay(0);
            return 'clean shutdown';
        });
        is(await $group->shutdown(1), 'clean shutdown',
            'shutdown preserves normal acknowledgement within its grace period');
    };
    run($main->());
}

{
    my ($release, $resolver) = XPerl::Task->deferred;
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub { return await $release });
        my $failure;
        try { $group->shutdown(-1) }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_TIMEOUT_DURATION') && !$group->token->requested,
            'invalid grace periods do not publish a request');
        my $shutdown = $group->shutdown(0);
        $shutdown->cancel;
        cede;
        ok(!$group->failed && $group->token->requested,
            'withdrawing a shutdown observer leaves the cooperative request and group alive');
        $resolver->resolve('still alive');
        is(await $group->join, 'still alive', 'another observer can join after shutdown withdrawal');
    };
    run($main->());
}

{
    my $main = async sub () {
        my $group = XPerl::Task::Group->start(sub { return 42 });
        my $request = $group->token->{task};
        is(await $group->join, 42, 'an unrequested group completes normally');
        ok($request->failed, 'normal completion retires the private unrequested token task');
    };
    run($main->());
}

{
    my ($group, $injected, $ran);
    my $admit = \&XPerl::Task::_group_admit;
    no warnings 'redefine';
    local *XPerl::Task::_group_admit = sub ($owner, $member, $body) {
        $group->request_cancel if $group && !$body && !$injected++;
        return $admit->($owner, $member, $body);
    };
    my $main = async sub () {
        $group = XPerl::Task::Group->start(sub ($group) {
            my $failure;
            try { $group->spawn(sub { $ran = 1 }) }
            catch ($cause, $exception) { $failure = $exception }
            ok($failure->has_diagnostic('ERROR_ASYNC_GROUP_CLOSED'),
                'native admission checks a request published after the Perl admission check');
            return 42;
        });
        is(await $group->join, 42, 'rejected late admission leaves no outstanding member');
        ok(!$ran, 'the rejected member never starts');
    };
    run($main->());
}

alarm 0;
done_testing();
