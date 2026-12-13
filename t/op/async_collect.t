#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}

use xperl;
use XPerl::Task ();

async sub answer ($value) {
    cede;
    return $value;
}

ok(eq_array(run(XPerl::Task->all()), []), 'an empty collection succeeds');
ok(eq_array(run(collect()), []), 'collect accepts an empty list');
{
    async sub letters () { my @letters = qw(a b c); return @letters }
    ok(eq_array(run(collect(letters(), scalar letters(), letters())), [qw(a b c 3 a b c)]),
        'collect concatenates saved values and respects explicit scalar context');
    async sub values_after_cede (@values) { cede; return @values }
    my $ref = [1, 2];
    my ($slow) = values_after_cede('first', $ref);
    my ($empty) = values_after_cede();
    my ($undefined) = values_after_cede(undef);
    my $ready = XPerl::Task->resolved('ready');
    my $values = run(XPerl::Task->all($slow, $ready, $empty, $undefined, $slow));
    ok(eq_array($values, ['first', $ref, 'ready', undef, 'first', $ref]),
        'all preserves input order, duplicates, empty lists, undef and references');
    my $named = run(collect({slow => $slow, empty => $empty, ready => $ready}));
    ok($named->{slow} == $ref && exists $named->{empty} && !defined $named->{empty}
        && $named->{ready} eq 'ready', 'named inputs each supply one scalar');
    sub pair () { return answer(1), answer(2) }
    ok(eq_array(run(collect(pair(), answer(3))), [1, 2, 3]),
        'the first expression can supply several tasks');
}
{
    my $first = answer(10);
    my $second = answer(20);
    my $group = collect($first, $second, $first);
    isa_ok($group, 'XPerl::Task');
    ok(!$first->completed && !$second->completed,
        'collect returns before executing its inputs');
    my $root = async sub () { return await $group };
    ok(eq_array(run($root->()), [10, 20, 10]),
        'await collect preserves input order and duplicate positions');
}
{
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $caught;
    try { run(collect(XPerl::Task->rejected($failure))) }
    catch ($cause, $exception) { $caught = $exception }
    is(refaddr($caught), refaddr($failure),
        'collect propagates the original input exception');
}
fresh_perl_is(q{
    use builtin qw(collect run);
    no warnings 'experimental::builtin';
    print scalar @{run(collect())};
}, '0', {}, 'collect loads the task implementation without use async');
{
    my $value = {identity => 1};
    my %tasks = (
        first => answer($value),
        second => XPerl::Task->resolved(undef),
        duplicate => XPerl::Task->resolved($value),
    );
    my $group = collect(%tasks);
    %tasks = (replacement => answer('ignored'));
    my $results = run($group);
    ok(eq_array([sort keys %$results], [qw(duplicate first second)]),
        'hash collection snapshots its original keys');
    is(refaddr($results->{first}), refaddr($value),
        'hash collection preserves result identity');
    ok(exists $results->{second} && !defined $results->{second},
        'hash collection retains undefined results');
    is(refaddr($results->{duplicate}), refaddr($value),
        'hash collection associates values with their keys');
    my %empty;
    is(ref(run(collect(%empty))), 'HASH', 'an empty hash produces a hash');
    my @array = (answer(1), answer(2));
    my $array_group = collect(@array);
    @array = (answer(99));
    ok(eq_array(run($array_group), [1, 2]),
        'array shorthand snapshots its task inputs');
    ok(eq_array(run(collect([answer(3), answer(4)])), [3, 4]),
        'explicit array references work');
    is(run(collect({key => answer(5)}))->{key}, 5,
        'explicit hash references work');
    ok(eq_array(run(collect(@array, answer(100))), [99, 100]),
        'array shorthand accepts additional task arguments');
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $root = async sub () {
        my ($shared, $producer) = XPerl::Task->deferred;
        my $caught;
        try { await collect({pending => $shared,
                            failed => XPerl::Task->rejected($failure)}) }
        catch ($cause, $exception) { $caught = $exception }
        is(refaddr($caught), refaddr($failure),
            'hash collection reports failure without waiting for every input');
        ok(!$shared->failed && !$shared->completed,
            'hash collection leaves borrowed inputs pending');
        $producer->resolve(42);
        return await $shared;
    };
    is(run($root->()), 42, 'borrowed hash input survives collection failure');
}
ok(eq_array(run(XPerl::Task->all_settled()), []),
    'an empty settled collection succeeds');

my $one = answer(1);
my $two = answer(2);
ok(eq_array(run(XPerl::Task->all($one, $two)), [1, 2]),
    'a collection starts inputs created before its run');
ok(eq_array(run(XPerl::Task->all($one, $one)), [1, 1]),
    'duplicate inputs retain their result positions');
ok(eq_array(run(XPerl::Task->all(XPerl::Task->resolved(undef),
    XPerl::Task->resolved(0))), [undef, 0]), 'undefined and false results succeed');

{
    my @finished;
    async sub finish_after ($name, $suspensions) {
        cede for 1 .. $suspensions;
        push @finished, $name;
        return $name;
    }
    my $result = run(XPerl::Task->all(finish_after('first', 3),
                                     finish_after('second', 0)));
    ok(eq_array(\@finished, ['second', 'first']), 'input execution overlaps');
    ok(eq_array($result, ['first', 'second']), 'results follow input order');
}

{
    my ($shared, $producer) = XPerl::Task->deferred;
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $root = async sub () {
        my $group = XPerl::Task->all($shared, XPerl::Task->rejected($failure));
        my $caught;
        try { await $group }
        catch ($cause, $exception) { $caught = $exception }
        is(refaddr($caught), refaddr($failure), 'early failure preserves its exception');
        ok(!$shared->failed && !$shared->completed, 'failure leaves borrowed work pending');
        $producer->resolve('later');
        return await $shared;
    };
    is(run($root->()), 'later', 'a borrowed input survives collection failure');
}

{
    my $failed = XPerl::Task->rejected('expected failure');
    my $succeeded = answer(3);
    my $outcomes = run(XPerl::Task->all_settled($failed, $succeeded, $failed));
    is(refaddr($outcomes->[0]), refaddr($failed), 'settled failure retains its task');
    is(refaddr($outcomes->[1]), refaddr($succeeded), 'settled success retains its task');
    is(refaddr($outcomes->[2]), refaddr($failed), 'settled duplicates retain identity');
    ok($failed->failed && $succeeded->completed, 'every settled input is terminal');
}

{
    my ($shared, $producer) = XPerl::Task->deferred;
    my $root = async sub () {
        my $group = XPerl::Task->all($shared);
        my $other = (async sub () { return await $shared })->();
        cede;
        cede;
        $group->cancel;
        ok($group->failed, 'collection cancellation is terminal');
        ok(!$shared->failed && !$shared->completed, 'cancellation preserves borrowed work');
        $producer->resolve('shared result');
        return await $other;
    };
    is(run($root->()), 'shared result', 'another observer retains its subscription');
}

{
    my $started = 0;
    my $input = (async sub () { ++$started })->();
    my $group = XPerl::Task->all($input);
    $group->cancel;
    is($started, 0, 'cancelling an unstarted collection does not start its inputs');
    ok(!$input->failed && !$input->completed, 'unstarted input remains available');
    is(run($input), 1, 'the input can run independently later');
}

for my $invalid (undef, 7, [], bless({}, 'NotATask')) {
    my $caught;
    try { XPerl::Task->all($one, $invalid) }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught && $caught->has_diagnostic('ERROR_ASYNC_TASK_REQUIRED'),
        'invalid collection input uses the normal task diagnostic');
}

# The scheduler keeps a task's fields in a structure it attaches when it
# makes the task. A hash blessed into the class by hand has none.
{
    my $forged = bless {state => 2, value => 1}, 'XPerl::Task';
    my $caught;
    try { XPerl::Task->all($one, $forged) }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught && $caught->has_diagnostic('ERROR_ASYNC_TASK_REQUIRED'),
        'a hand-blessed hash is not a collection input');
    undef $caught;
    try { XPerl::Task::_get_state($forged) }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught && $caught->has_diagnostic('ERROR_ASYNC_TASK_RECORD'),
        'field access on a hand-blessed hash reports a missing task record');
}

{
    my $group;
    my $input = (async sub () { return await $group })->();
    $group = XPerl::Task->all($input);
    my $caught;
    try { run($group) }
    catch ($cause, $exception) { $caught = $exception }
    like("$caught", qr/Circular task dependency/, 'collection edges participate in cycle detection');
}

{
    my $calls = 0;
    my $input = (async sub () { ++$calls; cede; return 'once' })->();
    my $group = XPerl::Task->all($input, $input, $input);
    $input = XPerl::Task->resolved('replacement');
    ok(eq_array(run($group), [('once') x 3]),
        'inputs are a snapshot rather than aliases to argument variables');
    is($calls, 1, 'a repeated pending input executes once');
}

{
    my $group = XPerl::Task->all(XPerl::Task->resolved('leaf'));
    $group = XPerl::Task->all($group) for 1 .. 200;
    my $value = run($group);
    $value = $value->[0] for 1 .. 201;
    is($value, 'leaf', 'nested collections activate without recursive Perl calls');
}

{
    my $group = XPerl::Task->all(XPerl::Task->resolved('shared leaf'));
    $group = XPerl::Task->all($group, $group) for 1 .. 80;
    my $value = run((async sub () { return await $group })->());
    $value = $value->[0] for 1 .. 81;
    is($value, 'shared leaf', 'cycle checks visit shared dependency graphs once');
}

{
    my $input = XPerl::Task->delay(1000);
    my $weak = $input;
    weaken($weak);
    my $group = XPerl::Task->all($input);
    undef $input;
    $group->cancel;
    ok(!defined $weak, 'a cancelled collection releases its unstarted inputs');
}

{
    my $input = XPerl::Task->delay(1000);
    my $weak = $input;
    weaken($weak);
    my $group = XPerl::Task->all($input, XPerl::Task->rejected('failure'));
    undef $input;
    try { run($group) } catch ($cause, $exception) { }
    ok(!defined $weak, 'a failed collection releases inputs after run teardown');
}

{
    my $input = XPerl::Task->resolved('retained outcome');
    my $weak = $input;
    weaken($weak);
    my $group = XPerl::Task->all_settled($input);
    undef $input;
    my $outcomes = run($group);
    ok(defined $weak && refaddr($outcomes->[0]) == refaddr($weak),
        'settled outcomes deliberately retain their original task');
    undef $outcomes;
    undef $group;
    ok(!defined $weak, 'dropping settled outcomes releases their input tasks');
}

for my $seed (17, 83, 211) {
    my (@inputs, @producers);
    for (0 .. 31) {
        my ($task, $resolver) = XPerl::Task->deferred;
        push @inputs, $task;
        push @producers, $resolver;
    }
    my @order = 0 .. $#inputs;
    my $random = $seed;
    for (my $i = $#order; $i > 0; --$i) {
        $random = ($random * 1664525 + 1013904223) & 0xffffffff;
        my $j = $random % ($i + 1);
        @order[$i, $j] = @order[$j, $i];
    }
    my $root = (async sub () {
        my $group = XPerl::Task->all(@inputs);
        cede;
        for my $index (@order) {
            $producers[$index]->resolve($index);
            cede;
        }
        return await $group;
    })->();
    ok(eq_array(run($root), [0 .. 31]),
        "randomized producer order retains input positions (seed $seed)");
}

{
    my ($source, $producer) = XPerl::Task->deferred;
    my $maximum = 0;
    my $root = (async sub () {
        for (1 .. 200) {
            my $group = XPerl::Task->all($source);
            cede;
            $group->cancel;
            my $slots = scalar @{XPerl::Task::_get_waiters($source)};
            $maximum = $slots if $slots > $maximum;
        }
        ok(!$source->completed && !$source->failed,
            'repeated collection cancellation preserves the shared operation');
        $producer->resolve('done');
        return await $source;
    })->();
    is(run($root), 'done', 'the shared operation remains usable after cancellation churn');
    cmp_ok($maximum, '<=', 32, 'cancelled collection subscriptions have bounded queue retention');
}

{
    my $group;
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $root;
    $root = (async sub () {
        $group = XPerl::Task->all(XPerl::Task->rejected($failure),
            (map { XPerl::Task->resolved($_) } 1 .. 64), $root);
        cede;
        my $caught;
        try { await $group }
        catch ($cause, $exception) { $caught = $exception }
        return $caught;
    })->();
    is(refaddr(run($root)), refaddr($failure),
        'observed failure needs no completion edge to a remaining input');
}

{
    my $input = answer('not started');
    my $group = XPerl::Task->all($input);
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $queue = \&XPerl::Task::_queue_collection;
    my $armed = 1;
    my $caught;
    {
        no warnings 'redefine';
        local *XPerl::Task::_queue_collection = sub (@args) {
            if ($armed) { $armed = 0; die $failure }
            return $queue->(@args);
        };
        try {
            run((async sub () {
                try { await $group } catch ($cause, $exception) { }
                return 'must not hide enrollment failure';
            })->());
        }
        catch ($cause, $exception) { $caught = $exception }
    }
    is(refaddr($caught), refaddr($failure),
        'interrupted enrollment is durable even if its observer catches it');
    ok($group->failed && !XPerl::Task::_has_collection($group),
        'run teardown retires the interrupted collection and its inputs');
    is(run($input), 'not started', 'unadmitted input remains independently usable');
}

{
    my $started = 0;
    my $input = (async sub () { ++$started })->();
    my $group = XPerl::Task->all($input);
    my $subscribe = \&XPerl::Task::_subscribe_collection;
    my $armed = 1;
    {
        no warnings 'redefine';
        local *XPerl::Task::_subscribe_collection = sub (@args) {
            if ($armed) { $armed = 0; $group->cancel }
            return $subscribe->(@args);
        };
        try { run($group) } catch ($cause, $exception) { }
    }
    ok($group->failed, 'cancellation before input admission is terminal');
    is($started, 0, 'an input is not admitted after collection cancellation');
    is(scalar @{XPerl::Task::_get_waiters($input)}, 0, 'cancelled admission leaves no stale subscription');
}

{
    my $group;
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $publish = \&XPerl::Task::_publish_collection;
    my $armed = 1;
    my $caught;
    {
        no warnings 'redefine';
        local *XPerl::Task::_publish_collection = sub (@args) {
            if ($armed) { $armed = 0; die $failure }
            return $publish->(@args);
        };
        try {
            run((async sub () {
                $group = XPerl::Task->all(XPerl::Task->delay(1000));
                cede;
                return 'root finished';
            })->());
        }
        catch ($cause, $exception) { $caught = $exception }
    }
    is(refaddr($caught), refaddr($failure), 'shutdown preserves an interrupted cancellation error');
    ok($group->failed && !XPerl::Task::_has_collection($group),
        'interrupted shutdown leaves an escaped collection terminal');
    try { run($group) } catch ($cause, $exception) { }
    ok($group->failed, 'a later run cannot reactivate a retired collection');
}

for my $delayed (0, 1) {
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $cleanup = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my ($source, $producer) = $delayed
        ? XPerl::Task->deferred : (XPerl::Task->rejected($failure), undef);
    my ($group, $data_id, $caught);
    my $detach = \&XPerl::Task::_detach_collection;
    my $armed = 1;
    {
        no warnings 'redefine';
        local *XPerl::Task::_detach_collection = sub ($data) {
            if ($armed && defined $data_id && refaddr($data) == $data_id) {
                $armed = 0;
                die $cleanup;
            }
            return $detach->($data);
        };
        try {
            run((async sub () {
                $group = XPerl::Task->all($source, XPerl::Task->delay(1000))->detach;
                $data_id = refaddr(XPerl::Task::_get_collection($group));
                if ($delayed) { cede; $producer->reject($failure) }
                try { await $group } catch ($cause, $exception) { }
                return 'caught collection failure';
            })->());
        }
        catch ($cause, $exception) { $caught = $exception }
    }
    is(refaddr($caught), refaddr($cleanup),
        "postpublication retirement failure is durable (delayed=$delayed)");
    ok($group->failed && !XPerl::Task::_has_collection($group),
        "retirement failure preserves terminal publication (delayed=$delayed)");
    is(refaddr(XPerl::Task::_get_error($group)), refaddr($failure),
        "retirement failure does not replace the collection outcome (delayed=$delayed)");
}

done_testing();
