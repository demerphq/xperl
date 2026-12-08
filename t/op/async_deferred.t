#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use v5.40;
use async;
use builtin qw(blessed refaddr weaken);
use Config ();
no warnings 'experimental::builtin';

my ($task, $resolver) = XPerl::Task->deferred;
is($task->state, 'pending', 'a deferred task starts pending');
ok($resolver->resolve('value'), 'the producer settles its result');
is(run($task), 'value', 'settlement before driving is available');
ok(!$resolver->resolve('other'), 'a second result is ignored');
is($task->result, 'value', 'the first result is retained');

SKIP: {
    skip('requires Hash::Util storage inspection', 1)
        unless eval { require Hash::Util; Hash::Util->can('hash_storage_info') };
    local $ENV{PERL_HASH_LINEAR_MAX} = 4;
    fresh_perl_is(<<'PERL', '42', {}, 'deferred publication prepares its compact owner map and leaves the run registry');
use async;
no warnings 'experimental::builtin';
use Hash::Util qw(hash_storage_info);
my $main = async sub () {
    my ($task, $owner) = XPerl::Task->deferred;
    die "expected two compact owner entries\n"
        unless keys(%$owner) == 2 && hash_storage_info($owner)->{linear};
    my $registered = XPerl::Task::_sched_registered_count($XPerl::Task::SCHEDULER);
    die "expected the root and the deferred task in the run registry\n"
        unless $registered == 2;
    $owner->resolve(42) or die "publication failed\n";
    die "resolver retirement lost its prepared index\n"
        unless !keys(%$owner) && hash_storage_info($owner)->{index_capacity};
    die "publication did not leave the run registry\n"
        unless XPerl::Task::_sched_registered_count($XPerl::Task::SCHEDULER) == $registered - 1;
    return await $task;
};
print run($main->());
PERL
}

{
    my ($task, $resolver) = XPerl::Task->deferred;
    ok($resolver->resolve, 'undef is a successful result');
    ok(!defined run($task), 'an undef result is available');
}

SKIP: {
    skip('requires taint support', 1)
        if exists($Config::Config{taint_support}) && !$Config::Config{taint_support};
    fresh_perl_is(<<'PERL', 'ok', {switches => ['-T']}, 'tainted input does not taint task bookkeeping');
use async;
no warnings 'experimental::builtin';
{
    package TaintedPublicationInput;
    sub TIESCALAR { bless {}, shift }
    sub FETCH { return 'abc' . substr($^X, 0, 0) }
}
my $main = async sub () {
    my ($task, $owner) = XPerl::Task->deferred;
    tie my $input, 'TaintedPublicationInput';
    XPerl::Task::Resolver::_publish($owner, 2, $input) or die "publication failed\n";
    die "result lost taint\n" unless builtin::is_tainted($task->result);
    die "state inherited input taint\n" if builtin::is_tainted(XPerl::Task::_get_state($task));
    die "epoch inherited input taint\n" if builtin::is_tainted(XPerl::Task::_sched_get_epoch($XPerl::Task::SCHEDULER));
    my ($next, $producer) = XPerl::Task->deferred;
    $producer->resolve(42) or die "subsequent publication failed\n";
    die "wrong result\n" unless await $task eq 'abc' && await $next == 42;
    return 'ok';
};
print run($main->());
PERL
}

{
    my ($task, $resolver) = XPerl::Task->deferred;
    my $exception = bless {}, 'TestFailure';
    ok($resolver->reject($exception), 'the producer rejects its result');
    eval { run($task) };
    is(refaddr($@), refaddr($exception), 'rejection preserves user exception identity');
    ok(!$resolver->resolve('late'), 'success cannot replace failure');
}

{
    my ($task, $resolver) = XPerl::Task->deferred;
    eval { $resolver->reject(undef) };
    is($@->contents->[0]->code, 'ERROR_ASYNC_TASK_EXCEPTION_REQUIRED',
        'an undefined rejection uses a catalogued diagnostic');
    is($task->state, 'pending', 'an invalid rejection does not settle the task');
    $resolver->resolve;
    eval { my $only_one = XPerl::Task->deferred };
    is($@->contents->[0]->code, 'ERROR_ASYNC_DEFERRED_LIST_CONTEXT',
        'deferred requires a task and resolver pair');
}

{
    my ($cancelled, $owner) = XPerl::Task->deferred;
    $cancelled->cancel;
    my (@seen, $exception);
    {
        local $SIG{__EXCEPT__} = sub { push @seen, $_[0] };
        eval { $cancelled->result };
        $exception = ${^ERROR_OBJ};
        my ($task, $resolver) = XPerl::Task->deferred;
        $resolver->reject($exception);
        eval { run($task) };
        is(refaddr(${^ERROR_OBJ}), refaddr($exception),
            'canonical rejection keeps the exception envelope');
    }
    is(scalar @seen, 1, 'forwarding the cancellation through run visits the hook once');
    is(refaddr($seen[0]), refaddr($exception), 'the hook sees the original exception');
    is($exception->contents->[0]->code, 'ERROR_ASYNC_TASK_CANCELLED',
        'rejection preserves the original diagnostic');
}

{
    my ($task, $resolver) = XPerl::Task->deferred;
    my $other = $resolver;
    undef $resolver;
    is($task->state, 'pending', 'another resolver reference preserves responsibility');
    undef $other;
    ok($task->failed, 'losing the last resolver fails the result');
    eval { $task->result };
    isa_ok($@, 'XPerl::Exception');
    isa_ok($@->contents->[0], 'XPerl::Diagnostic::Error::Async::Abandoned');
    is($@->contents->[0]->code, 'ERROR_ASYNC_TASK_ABANDONED',
        'abandonment differs from task cancellation');
}

{
    my $task;
    my $exception = bless {}, 'UnwindFailure';
    eval {
        my $resolver;
        ($task, $resolver) = XPerl::Task->deferred;
        die $exception;
    };
    is(refaddr($@), refaddr($exception), 'producer destruction preserves the unwinding exception');
    ok($task->failed, 'unwinding still settles an abandoned result');
}

{
    my ($task, $resolver) = XPerl::Task->deferred;
    my $payload = [];
    my $weak = $payload;
    weaken($weak);
    $resolver->resolve($payload);
    undef $payload;
    undef $task;
    ok(!defined $weak, 'a spent resolver does not retain the result');
    ok(!$resolver->resolve, 'a spent resolver stays terminal without its task');

    my ($self_task, $self_resolver) = XPerl::Task->deferred;
    my $self_weak = $self_resolver;
    weaken($self_weak);
    $self_resolver->resolve($self_resolver);
    undef $self_resolver;
    undef $self_task;
    ok(!defined $self_weak, 'publishing the resolver does not create a cycle');
}

{
    my ($task, $resolver) = XPerl::Task->deferred;
    $task->cancel;
    ok(!$resolver->resolve('late'), 'consumer cancellation wins over late settlement');
    eval { $task->result };
    is($@->contents->[0]->code, 'ERROR_ASYNC_TASK_CANCELLED',
        'late settlement preserves cancellation');
}

{
    my ($source, $producer) = XPerl::Task->deferred;
    my @events;
    my $main = async sub () {
        my $a = (async sub () { push @events, await $source })->();
        my $b = (async sub () { push @events, await $source })->();
        await XPerl::Task->delay(0);
        $a->cancel;
        ok($producer->resolve('done'), 'a sibling can still receive the result');
        is(scalar @events, 0, 'settlement does not resume observers inline');
        await $b;
        ok($a->failed, 'the cancelled observer stays failed');
        return join(',', @events);
    };
    is(run($main->()), 'done', 'the surviving observer receives the shared result');
}

{
    my ($source, $producer) = XPerl::Task->deferred;
    my $main = async sub () {
        my $observer = (async sub () { await $source })->();
        await XPerl::Task->delay(0);
        undef $producer;
        my $ok = eval { await $observer; 1 };
        ok(!$ok, 'abandonment wakes a suspended observer');
        return $@->contents->[0]->code;
    };
    is(run($main->()), 'ERROR_ASYNC_TASK_ABANDONED', 'the observer receives abandonment');
}

{
    my ($source, $producer);
    my $main = async sub () {
        ($source, $producer) = XPerl::Task->deferred;
        return 'finished';
    };
    is(run($main->()), 'finished', 'the root may finish before its producer');
    ok($source->failed, 'run teardown cancels its unfinished result');
    ok(!$producer->resolve('late'), 'a retained producer cannot revive a previous run');
}

{
    my ($source, $producer) = XPerl::Task->deferred;
    # A run failure belongs to its own work, not to an unrelated result.
    local $XPerl::Task::SCHEDULER = XPerl::Task::_sched_new(
        tasks => {}, backend_error => bless({}, 'UnrelatedBackendFailure'),
    );
    ok($producer->resolve('separate'), 'an unrelated run can publish a result');
    is($source->result, 'separate', 'that run does not substitute its backend error');
}

{
    # Notification is separate from claiming a queue item. Cancellation
    # after notification must leave the item for another receiver.
    my @items;
    my ($available, $producer) = XPerl::Task->deferred;
    my $receive = async sub () {
        await $available;
        return shift @items;
    };
    my $main = async sub () {
        my $first = $receive->();
        await XPerl::Task->delay(0);
        push @items, 'event';
        $producer->resolve;
        $first->cancel;
        my $second = $receive->();
        is(await $second, 'event', 'cancelling a notified receiver leaves its event available');
        is(scalar @items, 0, 'the surviving receiver claims the item once');
        return $first->failed;
    };
    ok(run($main->()), 'the original notified receiver stays cancelled');
}

SKIP: {
    skip('requires ithreads', 4) unless $Config::Config{useithreads};
    skip('requires threads', 4) unless eval { require threads; 1 };
    my ($task, $producer) = XPerl::Task->deferred;
    my $child = threads->create(sub {
        my ($own, $resolver) = XPerl::Task->deferred;
        $resolver->resolve('child');
        return [!blessed($task), !blessed($producer), run($own)];
    });
    my $result = $child->join;
    ok($result->[0], 'a child does not inherit a usable parent task');
    ok($result->[1], 'a child does not inherit a usable parent resolver');
    is($result->[2], 'child', 'a child can settle its own result');
    $producer->resolve('parent');
    is(run($task), 'parent', 'cloning does not abandon the parent result');
}

fresh_perl_is(<<'PERL', 'exit', {}, 'global destruction does not publish abandoned results');
use XPerl::Task;
my $finish = \&XPerl::Task::Resolver::DESTROY;
{
    no warnings 'redefine';
    *XPerl::Task::Resolver::DESTROY = sub {
        my $task = $_[0]{task};
        my $result = $finish->(@_);
        print 'published' if ${^GLOBAL_PHASE} eq 'DESTRUCT' && $task->failed;
        return $result;
    };
}
our ($task, $resolver) = XPerl::Task->deferred;
print 'exit';
PERL

SKIP: {
    skip('requires SIGUSR1', 1) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
    fresh_perl_is(<<'PERL', 'cancelled 0 won 1', {}, 'signals arbitrate cancellation and settlement once');
use XPerl::Task;
our ($task, $resolver);
package SignalOnInput {
    sub TIESCALAR { bless {}, $_[0] }
    sub FETCH {
        my ($self) = @_;
        kill 'USR1', $$ unless $self->{sent}++;
        return 'lost';
    }
}
local $SIG{USR1} = sub { $task->cancel("cancelled\n") };
($task, $resolver) = XPerl::Task->deferred;
tie my $input, 'SignalOnInput';
my $accepted = $resolver->resolve($input);
print($task->failed ? 'cancelled' : 'revived', ' ', 0 + $accepted, ' ');
($task, $resolver) = XPerl::Task->deferred;
$accepted = $resolver->resolve('won');
kill 'USR1', $$;
print $task->result, " $accepted";
PERL
}

{
    my $main = async sub () {
        my $count = XPerl::Task::_sched_registered_count($XPerl::Task::SCHEDULER);
        my $ok = eval { my ($bad, $owner) = XPerl::Task->resolved->deferred; 1 };
        ok(!$ok, 'deferred on an object rejects an invalid class');
        is(XPerl::Task::_sched_registered_count($XPerl::Task::SCHEDULER), $count,
            'failed construction does not register an ownerless result');
    };
    run($main->());
}

SKIP: {
    skip('requires SIGUSR1', 1) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
    fresh_perl_is(<<'PERL', 'caught 42 42 released', {}, 'interrupted publication preserves notification and releases producer ownership');
use async;
use builtin 'weaken';
no warnings 'experimental::builtin';
local $SIG{USR1} = sub { die "interrupted publication\n" };
my ($source, $producer) = XPerl::Task->deferred;
my $weak = $source;
weaken($weak);
my $main = async sub () {
    my $a = (async sub () { await $source })->();
    my $b = (async sub () { await $source })->();
    await XPerl::Task->delay(0);
    my $publish = \&XPerl::Task::Resolver::_publish;
    my $ok;
    {
        no warnings 'redefine';
        local *XPerl::Task::Resolver::_publish = sub {
            my $accepted = $publish->(@_);
            kill 'USR1', $$;
            return $accepted;
        };
        $ok = eval { $producer->resolve(42); 1 };
    }
    print $ok ? 'missed' : 'caught';
    print ' ', await $a, ' ', await $b;
    undef $source;
    await XPerl::Task->delay(0);
    print defined($weak) ? ' retained' : ' released';
};
run($main->());
PERL
}

{
    package ThrowingInput {
        sub TIESCALAR { bless {}, $_[0] }
        sub FETCH { die "input failed\n" }
    }
    my ($task, $resolver) = XPerl::Task->deferred;
    tie my $input, 'ThrowingInput';
    my $ok = eval { $resolver->resolve($input); 1 };
    ok(!$ok, 'failure while preparing input interrupts resolution');
    is($task->state, 'pending', 'an uncommitted result remains retryable');
    ok($resolver->reject('retry failure'), 'the producer can choose the opposite outcome');
    eval { $task->result };
    like("$@", qr/retry failure/, 'retry publishes only its own outcome');
    ok(!XPerl::Task::_has_value($task), 'an interrupted success leaves no payload on the failed task');
}

{
    package ReentrantInput {
        sub TIESCALAR { bless {resolver => $_[1]}, $_[0] }
        sub FETCH { $_[0]{resolver}->resolve('inner'); return 'outer' }
    }
    my ($task, $resolver) = XPerl::Task->deferred;
    tie my $input, 'ReentrantInput', $resolver;
    ok(!XPerl::Task::Resolver::_publish($resolver, 2, $input),
        'input magic can settle the result before the outer attempt');
    is($task->result, 'inner', 'native publication rechecks after input magic');
}

{
    package FalseDeferred {
        our @ISA = ('XPerl::Task');
        use overload bool => sub { 0 }, fallback => 1;
    }
    my ($task, $resolver) = FalseDeferred->deferred;
    ok($resolver->resolve('false task'), 'a false-valued subclass has a usable resolver');
    is(run($task), 'false task', 'the subclass retains ordinary task semantics');
}

SKIP: {
    skip('requires SIGUSR1', 1) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
    fresh_perl_is(<<'PERL', '42', {}, 'signal publication is runnable without another ready task');
use async;
no warnings 'experimental::builtin';
my ($source, $producer) = XPerl::Task->deferred;
my $armed;
local $SIG{USR1} = sub { $producer->resolve(42) };
my $poll = \&XPerl::Task::_poll_timers;
{
    no warnings 'redefine';
    local *XPerl::Task::_poll_timers = sub {
        kill 'USR1', $$ if $armed && !$source->completed;
        return $poll->(@_);
    };
    my $main = async sub () { $armed = 1; return await $source };
    print run($main->());
}
PERL
}

SKIP: {
    skip('requires SIGUSR1', 1) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
    fresh_perl_is(<<'PERL', '42', {}, 'publication after an empty queue shift prevents a false deadlock');
use async;
no warnings 'experimental::builtin';
my ($source, $producer) = XPerl::Task->deferred;
my $armed;
local $SIG{USR1} = sub { $producer->resolve(42) };
{
    no warnings 'redefine';
    local *XPerl::Task::_backend_pending = sub {
        kill 'USR1', $$ if $armed && !$source->completed;
        return 0;
    };
    my $main = async sub () { $armed = 1; return await $source };
    print run($main->());
}
PERL
}

SKIP: {
    skip('requires Hash::Util::FieldHash', 6)
        unless eval { require Hash::Util::FieldHash; 1 };
    my %metadata;
    &Hash::Util::FieldHash::fieldhash(\%metadata);
    my ($task, $producer) = XPerl::Task->deferred;
    $metadata{$task} = 'task';
    $metadata{$producer} = 'producer';
    my $main = async sub () {
        my $work = (async sub () {
            await XPerl::Task->delay(0);
            $producer->resolve('metadata');
        })->();
        return await $task;
    };
    is(run($main->()), 'metadata', 'task and producer support field-hash metadata during a wait');
    is($metadata{$task}, 'task', 'task identity metadata survives resolution');
    is($metadata{$producer}, 'producer', 'producer identity metadata survives resolution');
    my ($abandoned, $owner) = XPerl::Task->deferred;
    $metadata{$abandoned} = 'abandoned';
    $metadata{$owner} = 'owner';
    undef $owner;
    ok($abandoned->failed, 'metadata does not prevent abandonment');
    eval { $abandoned->result };
    is($@->contents->[0]->code, 'ERROR_ASYNC_TASK_ABANDONED',
        'metadata preserves the abandonment diagnostic');
    is(scalar(keys %metadata), 3, 'producer destruction removes its identity metadata');
}

{
    my $main = async sub () {
        my ($task, $resolver) = XPerl::Task->deferred;
        my $payload = [];
        my $weak = $payload;
        weaken($weak);
        $resolver->resolve($payload);
        undef $payload;
        undef $task;
        ok(!defined $weak, 'an unobserved result is released without another driver turn');
    };
    run($main->());
}

SKIP: {
    skip('requires SIGUSR1', 2) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
    fresh_perl_is(<<'PERL', '42', {}, 'publication during timer-only idle preparation does not sleep');
use async;
no warnings 'experimental::builtin';
my ($source, $producer) = XPerl::Task->deferred;
my $armed;
local $SIG{USR1} = sub { $producer->resolve(42) };
{
    no warnings 'redefine';
    local *XPerl::Task::_backend_pending = sub {
        kill 'USR1', $$ if $armed && !$source->completed;
        return 0;
    };
    local *XPerl::Task::_sleep = sub { die 'slept despite a queued result' };
    my $main = async sub () {
        XPerl::Task->delay(100);
        $armed = 1;
        return await $source;
    };
    print run($main->());
}
PERL
    fresh_perl_is(<<'PERL', 'ERROR_ASYNC_TASK_CANCELLED ERROR_ASYNC_TASK_CANCELLED', {}, 'a signal handler cannot interrupt cancellation before its commit');
use XPerl::Task;
our $resolver;
local $SIG{USR1} = sub { undef $resolver; die "interrupted cancel\n" };
my $cancel = \&XPerl::Task::_cancel_deferred;
my @codes;
for my $before (1, 0) {
    my $task;
    ($task, $resolver) = XPerl::Task->deferred;
    {
        no warnings 'redefine';
        local *XPerl::Task::_cancel_deferred = sub {
            kill 'USR1', $$ if $before;
            $cancel->(@_);
            kill 'USR1', $$ unless $before;
        };
        eval { $task->cancel };
    }
    die 'cancel left a pending result' unless $task->failed;
    eval { $task->result };
    push @codes, $@->contents->[0]->code;
}
print join ' ', @codes;
PERL
}

SKIP: {
    skip('requires native timer waits and SIGUSR1', 2)
        unless $Config::Config{sig_name} =~ /\bUSR1\b/
            && eval { XPerl::Task::_native_backend() };
    fresh_perl_is(<<'PERL', 'idle 42 idle', {}, 'native timer wait rechecks publication after sleep entry without creating a service');
use async;
no warnings 'experimental::builtin';
require XPerl::Async::IO::UV;
run(XPerl::Task->delay(.001));
print XPerl::Async::IO::UV::_has_service() ? 'service ' : 'idle ';
my ($source, $producer) = XPerl::Task->deferred;
local $SIG{USR1} = sub { $producer->resolve(42) };
local $SIG{ALRM} = sub { die 'timer wait did not observe publication' };
my $sleep = \&XPerl::Task::_sleep;
{
    no warnings 'redefine';
    local *XPerl::Task::_sleep = sub {
        kill 'USR1', $$;
        alarm 3;
        $sleep->(@_);
        alarm 0;
    };
    my $main = async sub () {
        XPerl::Task->delay(100);
        return await $source;
    };
    print run($main->());
}
print XPerl::Async::IO::UV::_has_service() ? ' service' : ' idle';
PERL
    {
        require Errno;
        no warnings 'redefine';
        local *XPerl::Async::IO::UV::_wait_events = sub { return -Errno::ENOMEM() };
        eval { run(XPerl::Task->delay(100)) };
        is($@->contents->[0]->code, 'ERROR_ASYNC_IO_SYSTEM_FAILURE',
            'native timer wait failures use the exception framework');
    }
}

done_testing();
