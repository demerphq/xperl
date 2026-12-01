#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use v5.40;
use async;
use XPerl::Task ();
use generator;
use builtin qw(refaddr);
use feature 'try';
no warnings qw(experimental::builtin experimental::try);

async sub reject_while_waiting ($task, $resolver, $failure, $records) {
    my $waiter = await_and_continue($task, $records);
    cede;
    is($waiter->state, 'waiting', 'the consumer has suspended before rejection');
    $resolver->reject($failure);
    return await $waiter;
}

async sub die_in_body () {
    die "body failure\n";
}

async sub await_and_continue ($task, $records) {
    my $await_line = __LINE__ + 1;
    try { await $task }
    catch ($cause, $exception) {
        push @$records, [$cause, $exception, $await_line];
    }
    return await XPerl::Task->resolved('continued');
}

async sub await_and_capture ($task, $records) {
    try { await $task }
    catch ($cause, $exception) {
        push @$records, [$cause, $exception];
    }
}

async sub consume_generator ($generator) {
    return XPerl::Task::next_value($generator);
}

sub check_string_rejection ($label, $task, $records) {
    my $result = run(await_and_continue($task, $records));
    is($result, 'continued', "$label continues after catch");
    my ($cause, $exception) = @{$records->[-1]};
    isa_ok($exception, 'XPerl::Exception', "$label catch has canonical exception");
    is(refaddr($cause), refaddr($exception),
        "$label scalar cause uses the canonical compatibility value");
    like("$exception", qr/failure/, "$label retains its original message");
}

sub check_false_rejection ($label, $value) {
    my @records;
    is(run(await_and_continue(XPerl::Task->rejected($value), \@records)),
        'continued', "$label rejection remains a failure and is catchable");
    my ($cause, $exception) = @{$records[0]};
    isa_ok($exception, 'XPerl::Exception',
        "$label rejection has a canonical exception");
    is(refaddr($cause), refaddr($exception),
        "$label rejection uses the canonical compatibility value");
}

my @records;
check_string_rejection('immediate',
    XPerl::Task->rejected("immediate failure\n"), \@records);
check_false_rejection('zero', 0);
check_false_rejection('empty string', '');

my ($deferred, $resolver) = XPerl::Task->deferred;
my $deferred_result = run(reject_while_waiting($deferred, $resolver,
    "deferred failure\n", \@records));
is($deferred_result, 'continued', 'deferred catch continues after waiting');
my ($deferred_cause, $deferred_exception) = @{$records[-1]};
isa_ok($deferred_exception, 'XPerl::Exception',
    'deferred catch has canonical exception');
is(refaddr($deferred_cause), refaddr($deferred_exception),
    'deferred scalar cause uses the canonical compatibility value');
like("$deferred_exception", qr/deferred failure/,
    'deferred rejection retains its original message');
check_string_rejection('repeated deferred', $deferred, \@records);

for my $record (@records) {
    my ($cause, $exception, $line) = @$record;
    my $location = $exception->contents->[0]->location;
    my $frame = $exception->stack_trace->[0];
    is($location->{file}, __FILE__, 'raw rejection diagnostic names the consumer file');
    is($location->{line}, $line, 'raw rejection diagnostic points at the await');
    is($frame->{file}, __FILE__, 'raw rejection stack starts in the consumer file');
    is($frame->{line}, $line, 'raw rejection captures the stack at the await');
}

my $hook_task = XPerl::Task->rejected("hooked failure\n");
my @hook_records;
my @raw_hook_calls;
{
    local $SIG{__EXCEPT__} = sub { push @raw_hook_calls, $_[0] };
    run(await_and_capture($hook_task, \@hook_records));
}
is(scalar @raw_hook_calls, 1,
    'a raw rejection uses standard exception hook delivery');
is(refaddr($raw_hook_calls[0]), refaddr($hook_records[0][1]),
    'the exception hook sees the canonical raw-rejection envelope');

my @adapter_records;
my @adapter_hook_calls;
my $adapted = gen {
    try { await XPerl::Task->rejected("adapter failure\n") }
    catch ($cause, $exception) {
        push @adapter_records, [$cause, $exception];
        yield 'adapter caught';
    }
};
{
    local $SIG{__EXCEPT__} = sub { push @adapter_hook_calls, $_[0] };
    is(run(consume_generator($adapted)), 'adapter caught',
        'generator adapter resumes after catching a raw rejection');
}
is(scalar @adapter_hook_calls, 1,
    'generator adapter does not redeliver its caught rejection');
isa_ok($adapter_records[0][1], 'XPerl::Exception',
    'generator adapter catch has canonical exception');
is(refaddr($adapter_hook_calls[0]), refaddr($adapter_records[0][1]),
    'generator adapter hook and catch share the canonical exception');

my $thrown = bless {}, 'AsyncRejectedObject';
my $object_task = XPerl::Task->rejected($thrown);
my @object_records;
run(await_and_capture($object_task, \@object_records));
my ($object_cause, $object_exception) = @{$object_records[0]};
ok(refaddr($object_cause) == refaddr($thrown),
    'a rejected user object keeps its original catch value');
isa_ok($object_exception, 'XPerl::Exception',
    'a rejected user object has a canonical catch exception');
is($object_exception->contents->[0]->code, 'ERROR_USER_REFERENCE',
    'the canonical object records the original user reference');

my $body_cause;
my $body_exception;
try { run(die_in_body()) }
catch ($cause, $exception) {
    $body_cause = $cause;
    $body_exception = $exception;
}
isa_ok($body_exception, 'XPerl::Exception',
    'a body die has the ordinary canonical exception');
is(refaddr($body_cause), refaddr($body_exception),
    'a body die uses the canonical compatibility value');

my ($run_cause, $run_exception);
try { run(XPerl::Task->rejected("top-level failure\n")) }
catch ($cause, $exception) {
    $run_cause = $cause;
    $run_exception = $exception;
}
isa_ok($run_exception, 'XPerl::Exception',
    'top-level run rejection has the ordinary canonical exception');
is(refaddr($run_cause), refaddr($run_exception),
    'top-level run rejection uses the canonical compatibility value');
like("$run_exception", qr/top-level failure/,
    'top-level run rejection retains its original message');

my $canonical;
eval { die "canonical failure\n" };
$canonical = ${^ERROR_OBJ};
my $canonical_task = XPerl::Task->rejected($canonical);
my @hook_calls;
my @canonical_records;
{
    local $SIG{__EXCEPT__} = sub { push @hook_calls, $_[0] };
    run(await_and_capture($canonical_task, \@canonical_records));
}
my ($canonical_cause, $canonical_caught) = @{$canonical_records[0]};
is(refaddr($canonical_caught), refaddr($canonical),
    'await preserves a rejected canonical exception identity');
is(refaddr($canonical_cause), refaddr($canonical),
    'await preserves the canonical compatibility value');
is(scalar @hook_calls, 0,
    'await does not deliver an already canonical exception to hooks again');
my ($previous_task, $previous_resolver) = XPerl::Task->deferred;
my @previous_wait_records;
my @previous_wait_hooks;
{
    local $SIG{__EXCEPT__} = sub { push @previous_wait_hooks, $_[0] };
    run(reject_while_waiting($previous_task, $previous_resolver,
        $canonical, \@previous_wait_records));
}
is(scalar @previous_wait_hooks, 0,
    'waiting await does not redeliver a completed canonical exception');
is(refaddr($previous_wait_records[0][1]), refaddr($canonical),
    'waiting await preserves the completed canonical exception identity');

my $fresh_canonical = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
my $fresh_task = XPerl::Task->rejected($fresh_canonical);
my @fresh_hook_calls;
my @fresh_records;
{
    local $SIG{__EXCEPT__} = sub { push @fresh_hook_calls, $_[0] };
    run(await_and_capture($fresh_task, \@fresh_records));
}
is(scalar @fresh_hook_calls, 1,
    'a fresh canonical rejection receives normal exception hook delivery');
is(refaddr($fresh_hook_calls[0]), refaddr($fresh_canonical),
    'the hook receives the fresh canonical rejection');
is(refaddr($fresh_records[0][1]), refaddr($fresh_canonical),
    'await preserves the fresh canonical exception identity');

my ($fresh_wait_task, $fresh_wait_resolver) = XPerl::Task->deferred;
my $fresh_wait_exception = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
my @fresh_wait_records;
my @fresh_wait_hooks;
{
    local $SIG{__EXCEPT__} = sub { push @fresh_wait_hooks, $_[0] };
    run(reject_while_waiting($fresh_wait_task, $fresh_wait_resolver,
        $fresh_wait_exception, \@fresh_wait_records));
}
is(scalar @fresh_wait_hooks, 1,
    'waiting await delivers a fresh canonical exception to hooks');
is(refaddr($fresh_wait_hooks[0]), refaddr($fresh_wait_exception),
    'the hook receives the fresh canonical exception after waiting');
is(refaddr($fresh_wait_records[0][1]), refaddr($fresh_wait_exception),
    'waiting await preserves the fresh canonical exception identity');

for my $waiting (0, 1) {
    my ($warning, $caught);
    {
        local $SIG{__WARN__} = sub {};
        local $SIG{__EXCEPT__} = sub { $warning = $_[0] };
        warn "previous warning\n";
    }
    ok(!$warning->has_errors, 'the original warning did not unwind');
    my (@hooks, @dies, @records);
    {
        local $SIG{__EXCEPT__} = sub { push @hooks, $_[0] };
        local $SIG{__DIE__} = sub { push @dies, $_[0] };
        if ($waiting) {
            my ($task, $resolver) = XPerl::Task->deferred;
            run(reject_while_waiting($task, $resolver, $warning, \@records));
        }
        else {
            run(await_and_capture(XPerl::Task->rejected($warning), \@records));
        }
        $caught = $records[0][1];
    }
    my $delivery = $waiting ? 'suspended' : 'immediate';
    is(refaddr($caught), refaddr($warning), "$delivery await retains the warning envelope");
    ok($caught->has_errors, 'rejecting a previously delivered warning makes it fatal');
    is(scalar @hooks, 1, 'promotion to a rejection starts a fatal delivery episode');
    is(scalar @dies, 1, 'the promoted rejection reaches the die hook');
}

async sub forward ($task) { return await $task }

{
    my (@hooks, @dies, $caught);
    local $SIG{__EXCEPT__} = sub { push @hooks, $_[0] };
    local $SIG{__DIE__} = sub { push @dies, $_[0] };
    my $root = forward(die_in_body());
    try { run($root) }
    catch ($cause, $exception) { $caught = $exception }
    is(refaddr($caught), refaddr($hooks[0]), 'the root forwards the original envelope');
    like($caught->stack_trace->[0]{file}, qr/async_rejection\.t\z/,
        'the root preserves the stack from the task body');
    try { $root->result }
    catch ($cause, $exception) {
        is(refaddr($exception), refaddr($caught), 'reading the result keeps its envelope');
    }
    is(scalar @hooks, 1, 'await, run and result forward the original hook delivery');
    is(scalar @dies, 1, 'implicit forwarding invokes the die hook once');
    try { die $caught }
    catch ($cause, $exception) {}
    is(scalar @hooks, 2, 'an explicit rethrow starts another hook episode');
    is(scalar @dies, 2, 'an explicit rethrow reaches the die hook');
}

for my $observe ('await $task', 'run($task)', '$task->result') {
    my $program = <<'PERL';
use xperl;
use XPerl::Task ();
local $SIG{__EXCEPT__} = sub { print STDERR "hook\n" };
my $error;
try { die "unhandled rejection\n" }
catch ($cause, $exception) { $error = $exception }
my $task = XPerl::Task->rejected($error);
PERL
    my $output = fresh_perl("$program\n$observe;", {});
    my $status = $?;
    ok($status, "$observe exits unsuccessfully for an uncaught rejection");
    is($output, "hook\nunhandled rejection", "$observe reports the fatal error once");
}

fresh_perl_is(<<'PERL', 'promoted warning', {}, 'uncaught promotion prints its warning');
use xperl;
use XPerl::Task ();
my $warning;
{
    local $SIG{__WARN__} = sub {};
    local $SIG{__EXCEPT__} = sub { $warning = $_[0] };
    warn "promoted warning\n";
}
async sub reject_warning () { return await XPerl::Task->rejected($warning) }
run(reject_warning());
PERL

my $groups = fresh_perl(<<'PERL', {});
use xperl;
use XPerl::Task ();
my $error = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
{
    local $SIG{__EXCEPT__} = sub { $error->append($_[0]->contents->[0]) };
    local $SIG{__WARN__} = sub { print STDERR "warning handled\n" };
    warn "a warning\n";
}
$error->append(XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED')->contents->[0]);
my $task = XPerl::Task->rejected($error);
{
    try { await $task } catch ($cause, $exception) {}
}
local ${^DIAG_RENDER} = 'JSON';
run($task);
PERL
my @lines = split /\n/, $groups;
is(scalar @lines, 3, 'a handled warning and two forwarded errors appear once each');
is($lines[0], 'warning handled', 'the original delivery handles the warning');
like($lines[1], qr/"code":"ERROR_ASYNC_TASK_CANCELLED"/, 'the first fatal group has its own record');
like($lines[2], qr/"code":"ERROR_ASYNC_TASK_ABANDONED"/, 'the second fatal group has its own record');

fresh_perl_is(<<'PERL', 'fatal from task', {}, 'reentry from tied STDERR reports the error once');
use xperl;
use XPerl::Task ();
our $task;
try { die "fatal from task\n" }
catch ($cause, $exception) { $task = XPerl::Task->rejected($exception) }
package ErrorSink {
    sub TIEHANDLE ($class) { bless {}, $class }
    sub PRINT ($self, $text) {
        print STDOUT $text;
        $main::task->result;
    }
}
tie *STDERR, 'ErrorSink';
$task->result;
PERL

done_testing();
