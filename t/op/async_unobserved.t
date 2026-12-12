#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}
use v5.40;
use async;
use XPerl::Task ();
use XPerl::Task::Group ();
use feature qw(try multisub);
no warnings qw(experimental::builtin experimental::try experimental::multisub);

# A task failure that nothing observes is reported once, as a warning in
# the async category, when the task is freed. Awaiting the task, calling
# result, collecting it, owning it in a group or detaching it all count as
# observing it. Cancellation is not a failure for this purpose.

my $CODE = 'WARNING_ASYNC_UNOBSERVED_TASK_FAILURE';

# Run the code and return the warnings delivered while it ran, with the
# canonical exception for each.
sub warnings_from :prototype(&) ($code) {
    my @warnings;
    local $SIG{__WARN__} = sub ($text) {
        push @warnings, { text => $text, exception => ${^CUR_ERROR_OBJ} };
    };
    $code->();
    return @warnings;
}

sub unobserved (@warnings) {
    return grep {
        $_->{exception} && $_->{exception}->has_diagnostic($CODE)
    } @warnings;
}

async sub fails ($message) {
    die $message;
}

async sub fails_later ($message) {
    cede;
    die $message;
}

async sub succeeds ($value) {
    cede;
    return $value;
}

async sub sleeps () {
    await XPerl::Task->delay(60);
    return 'woke';
}

async sub detaches_success ($value) {
    my $task = succeeds($value)->detach;
    cede for 1 .. 3;
    return $task;
}

# A failure nobody looks at.

my $fail_line = __LINE__ + 1;
async sub fails_here () { die "child failed" }

async sub ignores_child () {
    fails_here();
    cede for 1 .. 3;
    return 'root succeeded';
}

{
    my $result;
    my @warnings = warnings_from { $result = run(ignores_child()) };
    is($result, 'root succeeded', 'an ignored child failure does not fail the root');
    my @reported = unobserved(@warnings);
    is(scalar @warnings, 1, 'an ignored child failure warns');
    is(scalar @reported, 1, 'the warning carries its catalog diagnostic');
    like($warnings[0]{text}, qr/child failed at \S+ line $fail_line\b/,
        'the warning includes the original failure and its location');
}

async sub keeps_and_inspects_state () {
    my $child = fails("state only\n");
    cede for 1 .. 3;
    my $failed = $child->failed;
    my $state = $child->state;
    return "$failed $state";
}

{
    my $result;
    my @warnings = warnings_from { $result = run(keeps_and_inspects_state()) };
    is($result, '1 failed', 'the root saw the child fail through its state');
    is(scalar unobserved(@warnings), 1,
        'reading state or failed does not observe the failure');
}

# Observing a failure.

async sub awaits_child () {
    try { await fails("awaited\n") }
    catch ($cause) { return "caught $cause" }
}

{
    my $result;
    my @warnings = warnings_from { $result = run(awaits_child()) };
    is($result, "caught awaited\n", 'the awaiting task catches the failure');
    is(scalar @warnings, 0, 'an awaited failure does not warn');
}

async sub awaits_after_failure () {
    my $child = fails("awaited late\n");
    cede for 1 .. 3;
    try { await $child }
    catch ($cause) { return "caught $cause" }
}

{
    my $result;
    my @warnings = warnings_from { $result = run(awaits_after_failure()) };
    is($result, "caught awaited late\n", 'an await after the failure catches it');
    is(scalar @warnings, 0, 'awaiting an already failed task does not warn');
}

async sub inspects_result () {
    my $child = fails("inspected\n");
    cede for 1 .. 3;
    return eval { $child->result; 1 } ? 'no failure' : "result threw $@";
}

{
    my $result;
    my @warnings = warnings_from { $result = run(inspects_result()) };
    is($result, "result threw inspected\n", 'result raises the failure');
    is(scalar @warnings, 0, 'calling result observes the failure');
}

async sub returns_child () {
    my $child = fails("returned\n");
    cede for 1 .. 3;
    return $child;
}

{
    my @warnings = warnings_from {
        my $child = run(returns_child());
        ok($child->failed, 'a failed child can outlive its run');
        ok(!eval { $child->result; 1 }, 'its result is still available afterwards');
    };
    is(scalar @warnings, 0, 'a failure observed after the run does not warn');
}

{
    my @warnings = warnings_from {
        ok(!eval { run(fails("root failure\n")); 1 }, 'run raises the root failure');
    };
    is(scalar @warnings, 0, 'run observes the root failure');
}

# A failure propagated into an awaiting task belongs to that task.

async sub middle () {
    return await fails("inner failure\n");
}

async sub awaits_middle () {
    try { await middle() }
    catch ($cause) { return "caught $cause" }
}

{
    my $result;
    my @warnings = warnings_from { $result = run(awaits_middle()) };
    is($result, "caught inner failure\n", 'the failure propagates through the chain');
    is(scalar @warnings, 0, 'a failure handled further up the chain does not warn');
}

async sub ignores_middle () {
    middle();
    cede for 1 .. 5;
    return 'root succeeded';
}

{
    my @warnings = warnings_from { run(ignores_middle()) };
    is(scalar unobserved(@warnings), 1,
        'a propagated failure is reported once, by the task nobody awaited');
    like($warnings[0]{text} // '', qr/inner failure/,
        'the report carries the original failure');
}

# Collections and groups.

async sub collects_failure () {
    try { await collect(fails("collected\n"), succeeds(1)) }
    catch ($cause) { return "caught $cause" }
}

{
    my $result;
    my @warnings = warnings_from { $result = run(collects_failure()) };
    is($result, "caught collected\n", 'the collection reports the input failure');
    is(scalar @warnings, 0, 'an input failure delivered to a collection does not warn');
}

async sub settles_all () {
    my $settled = await XPerl::Task->all_settled(fails("settled\n"), succeeds(2));
    return join ',', map { $_->state } @$settled;
}

{
    my $result;
    my @warnings = warnings_from { $result = run(settles_all()) };
    is($result, 'failed,completed', 'all_settled hands back both tasks');
    is(scalar @warnings, 0, 'all_settled observes the failures it collects');
}

async sub races_failure () {
    try { await XPerl::Task->race(fails("raced\n"), sleeps()) }
    catch ($cause) { return "caught $cause" }
}

{
    my $result;
    my @warnings = warnings_from { $result = run(races_failure()) };
    is($result, "caught raced\n", 'the race reports the winning failure');
    is(scalar @warnings, 0, 'a failure that wins a race does not warn');
}

# A race that has been decided has taken responsibility for its losers.

async sub loses_race () {
    my $winner = await XPerl::Task->race(succeeds('won'),
        fails_after_delay("lost race\n"));
    await XPerl::Task->delay(0.05);
    return $winner;
}

async sub fails_after_delay ($message) {
    await XPerl::Task->delay(0.01);
    die $message;
}

{
    my $result;
    my @warnings = warnings_from { $result = run(loses_race()) };
    is($result, 'won', 'the first input to finish wins the race');

    local $::TODO = 'a race does not observe its losers';
    is(scalar unobserved(@warnings), 0,
        'a loser that fails after the race is decided does not warn');
}

async sub times_out_source ($seconds) {
    my $outcome;
    try { await fails_after_delay("source failed\n")->with_timeout($seconds) }
    catch ($cause, $exception) {
        $outcome = $exception->has_diagnostic('ERROR_ASYNC_TASK_TIMEOUT')
            ? 'timed out' : "other: $cause";
    }
    await XPerl::Task->delay(0.05);
    return $outcome;
}

# A zero timeout expires before the race starts; a short one, in it.
for my $seconds (0, 0.001) {
    my $result;
    my @warnings = warnings_from { $result = run(times_out_source($seconds)) };
    is($result, 'timed out', "the timeout wins over a slow source ($seconds s)");

    local $::TODO = 'with_timeout does not observe its source';
    is(scalar unobserved(@warnings), 0,
        "a source that fails after its timeout does not warn ($seconds s)");
}

async sub ignores_race () {
    XPerl::Task->race(fails_later("ignored race\n"));
    cede for 1 .. 5;
    return 'root succeeded';
}

{
    my @warnings = warnings_from { run(ignores_race()) };
    is(scalar unobserved(@warnings), 1,
        'an ignored race still reports the failure it settled with');
}

async sub ignores_collection () {
    collect(fails("collection ignored\n"));
    cede for 1 .. 5;
    return 'root succeeded';
}

{
    my @warnings = warnings_from { run(ignores_collection()) };
    is(scalar unobserved(@warnings), 1,
        'an ignored collection reports its failure once');
}

async sub joins_group () {
    my $group = XPerl::Task::Group->start(sub ($group) {
        $group->spawn(sub { die "member failed\n" });
        return 'body';
    });
    try { await $group->join }
    catch ($cause) { return "caught $cause" }
}

{
    my $result;
    my @warnings = warnings_from { $result = run(joins_group()) };
    is($result, "caught member failed\n", 'joining the group reports the member failure');
    is(scalar @warnings, 0, 'a member failure owned by a joined group does not warn');
}

# Detaching.

async sub detaches_child () {
    fails("detached\n")->detach;
    cede for 1 .. 3;
    return 'root succeeded';
}

{
    my $result;
    my @warnings = warnings_from { $result = eval { run(detaches_child()) } };
    is(scalar @warnings, 0, 'a detached failure does not warn');
    is($result, 'root succeeded', 'detach returns the task for chaining');
}

async sub detaches_failed_child () {
    my $child = fails("detached after failure\n");
    cede for 1 .. 3;
    my $failed = $child->failed;
    $child->detach;
    return $failed;
}

{
    my $result;
    my @warnings = warnings_from { $result = eval { run(detaches_failed_child()) } };
    is(scalar @warnings, 0, 'detaching an already failed task does not warn');
    ok($result, 'the task had failed before it was detached');
}

{
    my $result;
    my @warnings = warnings_from {
        $result = eval { run(detaches_success(q{kept})) };
    };

    is(scalar @warnings, 0, 'detaching a successful task does not warn');
    ok($result && $result->completed, 'a detached task still runs');
    is($result && $result->result, 'kept', 'and keeps its result');
}

# Cancellation is not a failure for this purpose.

async sub cancels_child () {
    my $child = sleeps();
    cede;
    $child->cancel;
    return $child->state;
}

{
    my $result;
    my @warnings = warnings_from { $result = run(cancels_child()) };
    is($result, 'failed', 'the child was cancelled');
    is(scalar @warnings, 0, 'cancelling a task does not warn');
}

async sub leaves_straggler () {
    sleeps();
    cede;
    return 'root succeeded';
}

{
    my @warnings = warnings_from { run(leaves_straggler()) };
    is(scalar @warnings, 0, 'a task the driver cancels at the end of the run does not warn');
}

async sub cancels_awaited () {
    my $child = sleeps();
    my $waiter = (async sub { await $child })->();
    cede for 1 .. 2;
    $child->cancel;
    cede for 1 .. 2;
    return $waiter->state;
}

{
    my $result;
    my @warnings = warnings_from { $result = run(cancels_awaited()) };
    is($result, 'failed', 'the waiter failed with the cancellation');
    is(scalar unobserved(@warnings), 1,
        'a waiter failing from a cancellation it did not handle still warns');
}

{
    my @warnings = warnings_from {
        my $unstarted = fails("never started\n");
        undef $unstarted;
    };
    is(scalar @warnings, 0, 'an unstarted task does not warn');
}

{
    my @warnings = warnings_from {
        my ($task, $resolver) = XPerl::Task->deferred;
        undef $resolver;
        ok($task->failed, 'dropping the resolver fails the task');
        undef $task;
    };
    is(scalar @warnings, 0, 'an abandoned deferred task does not warn');
}

{
    my @warnings = warnings_from {
        my $task = XPerl::Task->rejected("rejected\n");
        undef $task;
    };
    is(scalar unobserved(@warnings), 1, 'a rejected task nobody observes warns');
}

# A multisub call that matches no clause fails its task.

async multi sub only_numbers ($value if $value =~ /^\d+\z/) { return $value }

async sub ignores_no_match () {
    only_numbers('letters');
    cede for 1 .. 3;
    return 'root succeeded';
}

{
    my @warnings = warnings_from { run(ignores_no_match()) };
    is(scalar unobserved(@warnings), 1, 'an ignored no-match failure warns');
}

# Silencing the warning.

{
    my ($result, $compiled);
    my @warnings = warnings_from {
        $compiled = eval q{
            no warnings 'async';
            async sub quiet_child () { die "quiet\n" }
            async sub quiet_root () {
                quiet_child();
                cede for 1 .. 3;
                return 'root succeeded';
            }
            $result = run(quiet_root());
            1;
        };
    };
    is(scalar unobserved(@warnings), 0,
        'no warnings "async" where the task is created silences the warning');
    ok($compiled, 'the async warnings category exists') or diag($@);
    is($result, 'root succeeded', 'the quiet run succeeded');
}

{
    my $result;
    my $handled = 0;
    my @warnings = warnings_from {
        local $SIG{__EXCEPT__} = sub ($exception) {
            return unless $exception->has_diagnostic($CODE);
            ++$handled;
        };
        $result = run(ignores_child());
    };
    is($result, 'root succeeded', 'the run succeeds under an exception hook');
    is($handled, 1, 'the exception hook receives the warning');
}

# The report on standard error.

fresh_perl_like(<<'EOF',
use v5.40;
use async;
no warnings 'experimental::builtin';
async sub child () { die "child failed" }
async sub root () { child(); cede for 1 .. 3; return "ok\n" }
print run(root());
EOF
    qr/\AAsync task failure was never observed: child failed at - line 4\.\nok\z/,
    {}, 'an unobserved failure is reported on standard error during the run');

done_testing();
