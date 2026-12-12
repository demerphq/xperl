#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use xperl;
use XPerl::Task ();

{
    package RacePayload;
    sub TIESCALAR ($class, $value, $fetch) { bless {value => $value, fetch => $fetch}, $class }
    sub STORE ($self, $value) { $self->{value} = $value }
    sub FETCH ($self) {
        my $fetch = delete $self->{fetch};
        $fetch->() if $fetch;
        return $self->{value};
    }
}

is(run(XPerl::Task->race(XPerl::Task->resolved('first'),
    XPerl::Task->resolved('second'))), 'first', 'ready inputs are observed in enrollment order');
ok(!defined run(XPerl::Task->race(XPerl::Task->resolved(undef))),
    'an undefined winner is successful');
{
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $caught;
    try { run(XPerl::Task->race(XPerl::Task->rejected($failure))) }
    catch ($cause, $exception) { $caught = $exception }
    is(refaddr($caught), refaddr($failure), 'a winning failure retains its exception');
}
{
    my ($source, $producer) = XPerl::Task->deferred;
    my $root = (async sub () {
        is(await XPerl::Task->race($source, XPerl::Task->resolved('winner')),
            'winner', 'a ready alternative wins over a pending input');
        ok(!$source->completed && !$source->failed, 'losing input remains pending');
        $producer->resolve('later');
        return await $source;
    })->();
    is(run($root), 'later', 'borrowed work remains usable');
}
{
    my $root;
    $root = (async sub () {
        return await XPerl::Task->race($root, XPerl::Task->resolved('escape'));
    })->();
    is(run($root), 'escape', 'a ready alternative breaks a dependency cycle');
}
{
    my $root;
    $root = (async sub () {
        await XPerl::Task->race($root, XPerl::Task->delay(0));
        return 'timer';
    })->();
    is(run($root), 'timer', 'a timer breaks a dependency cycle');
}
{
    my $root;
    $root = (async sub () { return await XPerl::Task->race($root, $root) })->();
    my $caught;
    try { run($root) } catch ($cause, $exception) { $caught = $exception }
    like("$caught", qr/Circular task dependency/, 'all alternatives can form a true cycle');
}
{
    my $root;
    $root = (async sub () {
        return await XPerl::Task->race($root,
            XPerl::Task->all($root, XPerl::Task->rejected('known failure')));
    })->();
    my $caught;
    try { run($root) } catch ($cause, $exception) { $caught = $exception }
    like("$caught", qr/known failure/, 'an unobserved terminal failure can release an inner all');
}
{
    my $root;
    $root = (async sub () {
        my $a = (async sub () { return await $root })->();
        my $b = (async sub () { return await $root })->();
        return await XPerl::Task->race($a, $b);
    })->();
    my $caught;
    try { run($root) } catch ($cause, $exception) { $caught = $exception }
    like("$caught", qr/Circular task dependency/,
        'the last alternative to block detects a late-closing cycle');
}
{
    my $caught;
    try { XPerl::Task->race() } catch ($cause, $exception) { $caught = $exception }
    ok(defined $caught, 'a race requires an input');
}

{
    my $root;
    $root = (async sub () {
        return await XPerl::Task->all_settled(
            XPerl::Task->race($root, XPerl::Task->resolved('ready')), $root);
    })->();
    my $caught;
    try { run($root) } catch ($cause, $exception) { $caught = $exception }
    like("$caught", qr/Circular task dependency/,
        'a successful alternative does not release an enclosing all_settled');
}
{
    my $root;
    $root = (async sub () {
        return await XPerl::Task->race(
            XPerl::Task->all_settled($root, XPerl::Task->resolved('blocked')),
            XPerl::Task->resolved('ready'));
    })->();
    is(run($root), 'ready', 'a successful alternative releases an enclosing race');
}

for my $kind ('all', 'race', 'blocked-race', 'recorded-race', 'failure-first', 'waiting-all', 'terminal-prefix', 'only-failure') {
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $root;
    $root = (async sub () {
        my $failed = XPerl::Task->rejected($failure);
        my ($pending, $producer) = $kind eq 'only-failure' ? XPerl::Task->deferred : ();
        my $nested = $kind eq 'all' ? XPerl::Task->all($failed)
            : $kind eq 'blocked-race' ? XPerl::Task->race($root, $failed)
            : $kind eq 'terminal-prefix' ? XPerl::Task->race(
                $root, $failed, XPerl::Task->resolved('too late'))
            : $kind eq 'waiting-all' ? XPerl::Task->race(
                XPerl::Task->all($root, XPerl::Task->resolved('ok'))->detach, $failed)
            : $kind eq 'only-failure' ? XPerl::Task->race(
                XPerl::Task->all($root, $pending)->detach, $failed)
            : XPerl::Task->race($failed,
                map { XPerl::Task->resolved($_) } 1 .. ($kind eq 'recorded-race' ? 70
                    : $kind eq 'failure-first' ? 1 : 0));
        cede if $kind eq 'recorded-race';
        return await XPerl::Task->race($root, XPerl::Task->all($root, $nested));
    })->();
    my $caught;
    try { run($root) } catch ($cause, $exception) { $caught = $exception }
    is(refaddr($caught), refaddr($failure),
        "an independent failure propagates through nested collections ($kind)");
}
{
    my $root;
    $root = (async sub () {
        return await XPerl::Task->all($root, XPerl::Task->race(
            XPerl::Task->resolved('success'), XPerl::Task->rejected('failure')->detach));
    })->();
    my $caught;
    try { run($root) } catch ($cause, $exception) { $caught = $exception }
    like("$caught", qr/Circular task dependency/,
        'a possibly successful race is not presumed to release an all through failure');
}

for my $delayed (0, 1) {
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $root = (async sub () {
        my $second = XPerl::Task->delay(1000);
        my $first = $delayed ? (async sub () { cede; return 'first value' })->()
            : XPerl::Task->resolved('first value');
        XPerl::Task::_has_value($first) or XPerl::Task::_set_value($first, undef);
        tie ${\ XPerl::Task::_get_value($first)}, 'RacePayload', 'first value', sub { $second->cancel($failure) };
        return await XPerl::Task->race($second, $first);
    })->();
    is(run($root), 'first value',
        "payload callbacks cannot replace the first observation (delayed=$delayed)");
}

for my $delayed (0, 1) {
    for my $action ('throw', 'cancel') {
        my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
        my $cancel = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
        my $race;
        my $root = (async sub () {
            my $source = $delayed ? (async sub () { cede; return 'value' })->()
                : XPerl::Task->resolved('value');
            XPerl::Task::_has_value($source) or XPerl::Task::_set_value($source, undef);
            tie ${\ XPerl::Task::_get_value($source)}, 'RacePayload', 'value', sub {
                $race->cancel($cancel) if $action eq 'cancel';
                die $failure;
            };
            $race = XPerl::Task->race($source);
            try { await $race } catch ($cause, $exception) {
                die $exception if $action eq 'cancel';
            }
            return 'caught a failed handoff';
        })->();
        my $caught;
        try { run($root) } catch ($cause, $exception) { $caught = $exception }
        is(refaddr($caught), refaddr($action eq 'cancel' ? $cancel : $failure),
            "winning payload $action preserves its exception (delayed=$delayed)");
        ok($race->failed && !XPerl::Task::_has_collection($race),
            "winning payload $action releases private state (delayed=$delayed)");
    }
}
{
    my $fetches = 0;
    my $loser = XPerl::Task->resolved('unneeded');
    XPerl::Task::_has_value($loser) or XPerl::Task::_set_value($loser, undef);
    tie ${\ XPerl::Task::_get_value($loser)}, 'RacePayload', 'unneeded', sub { ++$fetches; die 'losing FETCH' };
    is(run(XPerl::Task->race(XPerl::Task->resolved('winner'), $loser)), 'winner',
        'a losing payload cannot change the race outcome');
    is($fetches, 0, 'losing payloads are not fetched');
}
{
    my $root;
    $root = (async sub () {
        my $alternative = XPerl::Task->race($root, XPerl::Task->resolved('leaf'));
        my $left = XPerl::Task->all($alternative, $alternative);
        my $right = XPerl::Task->all($alternative);
        return await XPerl::Task->all($left, $right);
    })->();
    my $values = run($root);
    ok(eq_array($values->[0], ['leaf', 'leaf'])
        && eq_array($values->[1], ['leaf']), 'shared alternatives and duplicate required edges progress');
}
{
    my ($source, $producer) = XPerl::Task->deferred;
    my $root = (async sub () {
        my $race = XPerl::Task->race($source, XPerl::Task->delay(1000));
        my $sibling = (async sub () { return await $source })->();
        cede;
        $race->cancel;
        ok($race->failed, 'a pending race can be cancelled');
        ok(!$source->completed && !$source->failed, 'cancellation preserves a borrowed source');
        $producer->resolve('sibling');
        return await $sibling;
    })->();
    is(run($root), 'sibling', 'another observer survives race cancellation');
}

done_testing();
