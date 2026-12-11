#!./perl

# A task's run loop enters the generators its body calls, and the ones they
# call, as a chain. An await or a cede anywhere in the chain suspends all of
# it, and resuming the task continues at the execution which was waiting.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use xperl;
use XPerl::Exception ();

$SIG{ALRM} = sub { die "generator chain test timed out\n" };
alarm 60;

# A task which finishes one scheduler turn from now.
sub later ($value) {
    return (async sub () { await XPerl::Task->delay(0); return $value })->();
}

sub failure_of ($code) {
    my $failure;
    try { $code->() }
    catch ($cause, $exception) { $failure = $exception }
    return $failure;
}

# Values, contexts and scheduling through three generators.
{
    my @events;
    my $leaf = gen {
        push @events, 'leaf starts';
        cede;
        push @events, 'leaf resumes';
        my @values = (await(later(1)), 2, 3);
        yield @values;
        return 'leaf ends';
    };
    my $middle = gen {
        my @values = $leaf->();
        push @events, "middle got @values";
        yield map { $_ * 10 } @values;
        yield scalar $leaf->();
    };
    my $top = gen {
        my @values = $middle->();
        yield @values, 'top';
        yield scalar $middle->();
    };
    my $main = async sub () {
        my $peer = (async sub () { push @events, 'peer' })->();
        my @values = $top->();
        is("@values", '10 20 30 top', 'values pass up through generators which were suspended');
        is("@events", 'leaf starts peer leaf resumes middle got 1 2 3',
            'a cede three generators down lets another task run');
        is($top->(), 'leaf ends', 'a later call reaches the same generators again');
        ok($leaf->completed, 'and the innermost one has ended');
        await $peer;
    };
    run($main->());
}

# Each level used to need C stack for a resume of its own and for the Perl
# code which drove it, so this depth overflowed it.
fresh_perl_is(<<'PERL', '20000', {}, 'a deep chain of generators suspends and resumes');
use xperl;
no warnings 'recursion';
my $make;
$make = sub ($depth) {
    gen {
        return await((async sub () { await XPerl::Task->delay(0); return 0 })->())
            unless $depth;
        my $inner = $make->($depth - 1);
        return 1 + $inner->();
    }
};
my $main = async sub () { return scalar $make->(20000)->() };
print run($main->());
PERL

# A wait which fails is raised where the wait was made.
{
    my ($source, $resolver) = XPerl::Task->deferred;
    my $leaf = gen {
        my $ok = eval { await $source; 1 };
        yield $ok ? 'no error' : "caught $@";
    };
    my $middle = gen { yield $leaf->() };
    my $main = async sub () {
        my $caller = (async sub () { return $middle->() })->();
        cede;
        $resolver->reject("the wait failed\n");
        is(await($caller), "caught the wait failed\n",
            "a failed wait is raised at the generator's own await");
    };
    run($main->());
}

# An exception after the chain has been resumed fails each caller in turn.
{
    my $leaf = gen { await later(1); die "leaf died\n" };
    my $middle = gen { yield $leaf->() };
    my $main = async sub () {
        my $ok = eval { $middle->(); 1 };
        ok(!$ok, 'an exception in a resumed generator reaches the task');
        is($@, "leaf died\n", 'with its message');
        ok($leaf->failed && $middle->failed, 'and both generators have failed');
    };
    run($main->());
}

# Every suspended generator is held by its caller.
{
    my ($source, $resolver) = XPerl::Task->deferred;
    my $inner = gen { yield 1 + await $source };
    my $outer = gen { yield 10 * $inner->() };
    my $consumer = async sub () { return $outer->() };
    my $main = async sub () {
        my $first = $consumer->();
        cede;

        my $failure = failure_of(sub { $outer->() });
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY'),
            'a generator suspended beneath a task cannot be called');
        $failure = failure_of(sub { $inner->() });
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY'),
            'nor can one suspended beneath that');
        $failure = failure_of(sub { for my $item (iter($inner)) { } });
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY'),
            'nor pulled by a loop');

        $first->cancel;
        ok(!$source->failed && !$source->completed, 'cancelling the task leaves the awaited task alone');
        $failure = failure_of(sub { $inner->() });
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY'),
            'the inner generator is still held by the outer one');

        my $second = $consumer->();
        cede;
        $resolver->resolve(4);
        is(await($second), 50, 'a later caller takes the wait over through both generators');
    };
    run($main->());
}

# Only a task can wait with a generator which is waiting.
{
    my ($source, $resolver) = XPerl::Task->deferred;
    my $waiting = gen { yield await $source };
    my $plain = gen { yield $waiting->() };
    my $main = async sub () {
        my $caller = (async sub () { return $waiting->() })->();
        cede;
        $caller->cancel;

        my @sorted;
        my $failure = failure_of(sub { @sorted = sort { $waiting->(); $a <=> $b } 2, 1 });
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_GENERATOR_ADAPTER_REQUIRED'),
            'a waiting generator cannot be called from a native callback');

        $resolver->resolve(7);
        is($plain->(), 7, 'a generator called from a task can take the wait over');
    };
    run($main->());

    my ($other, $unused) = XPerl::Task->deferred;
    my $stranded = gen { yield await $other };
    my $leave = async sub () {
        my $caller = (async sub () { return $stranded->() })->();
        cede;
        $caller->cancel;
    };
    run($leave->());
    my $failure = failure_of(sub { $stranded->() });
    ok($failure && $failure->has_diagnostic('ERROR_ASYNC_GENERATOR_ADAPTER_REQUIRED'),
        'a waiting generator cannot be called outside a task');
    my $wrapper = gen { yield $stranded->() };
    $failure = failure_of(sub { $wrapper->() });
    ok($failure && $failure->has_diagnostic('ERROR_ASYNC_GENERATOR_ADAPTER_REQUIRED'),
        'nor from a generator which no task is running');
}

# A caller which cannot be suspended is told so at its call. The generator
# is left waiting, and a later call finds the answer.
{
    my $leaf = gen {
        my $value = await later(5);
        yield "leaf got $value";
    };
    my $main = async sub () {
        my $failure = failure_of(sub { local %SIG; $leaf->() });
        ok($failure && $failure->has_diagnostic('ERROR_ITERATOR_GENERATOR_LOCALIZATION_UNSUPPORTED'),
            'a task which cannot be suspended gets the error at its call');
        ok(!$leaf->failed && !$leaf->completed, 'the generator is still suspended');
        is($leaf->(), 'leaf got 5', 'and its next caller receives what it was waiting for');
    };
    run($main->());

    my $inner = gen { yield 'inner got ' . await later(6) };
    my $outer = gen {
        my $failure = failure_of(sub { local %SIG; $inner->() });
        yield $failure
            && $failure->has_diagnostic('ERROR_ITERATOR_GENERATOR_LOCALIZATION_UNSUPPORTED');
        yield $inner->();
    };
    my $nested = async sub () {
        ok($outer->(), 'a generator which cannot be suspended gets the error at its call');
        is($outer->(), 'inner got 6', 'and can call the waiting generator again');
    };
    run($nested->());

    # The refused wait must not be left pending in the generator.
    my $refused = gen {
        my $failure = failure_of(sub { local %SIG; await later(1) });
        my $value = await later(2);
        yield $failure
            && $failure->has_diagnostic('ERROR_ITERATOR_GENERATOR_LOCALIZATION_UNSUPPORTED')
            ? "refused then $value" : 'not refused';
    };
    my $caller = gen { yield $refused->() };
    my $retry = async sub () { return $caller->() };
    is(run($retry->()), 'refused then 2',
        'a generator whose own wait was refused can wait again');
}

# A generator which cannot be re-entered on the way back down is reported
# to its caller. The wait is still there, and so is its answer.
{
    require Tie::Array;
    our @held;
    my $localized;
    my ($source, $resolver) = XPerl::Task->deferred;
    my $leaf = gen { yield 'leaf got ' . await $source };
    my $middle = gen {
        local @held = ('kept');
        $localized = \@held;
        yield $leaf->() . " with @held";
    };
    my $main = async sub () {
        my $caller = (async sub () {
            my $failure = failure_of(sub { $middle->() });
            untie @$localized;
            return [$failure, scalar $middle->()];
        })->();
        cede;
        tie @$localized, 'Tie::StdArray';
        $resolver->resolve(9);
        my ($failure, $value) = @{ await $caller };
        ok($failure && $failure->has_diagnostic('ERROR_ITERATOR_GENERATOR_CONTINUATION_UNAVAILABLE'),
            'a generator whose saved bindings have gone stale is reported at the call to it');
        is($value, 'leaf got 9 with kept', 'and the wait is answered once it can be re-entered');
    };
    run($main->());

    # What the caller was resumed with belongs to that wait. It must not
    # turn up later in the caller.
    my ($failing, $rejecter) = XPerl::Task->deferred;
    my $waiter = gen { local @held = ('kept'); $localized = \@held; yield await $failing };
    my $driven = gen {
        my $failure = failure_of(sub { $waiter->() });
        my $resumed = yield $failure ? 'caught' : 'not caught';
        yield "resumed with $resumed";
    };
    my $driver = async sub () {
        my $task = (async sub () { return scalar $driven->() })->();
        cede;
        tie @$localized, 'Tie::StdArray';
        $rejecter->reject("the wait failed\n");
        my $value = await $task;
        untie @$localized;
        return $value;
    };
    is(run($driver->()), 'caught', 'the caller sees the failed re-entry');
    is($driven->('a value'), 'resumed with a value',
        'and the failure of the wait is not raised at its next yield');
}

# Perl code which runs while a caller is being parked finds the generator
# beneath it already taken. Here it is the destructor of a closure the task
# had finished with, released when the task is next parked.
{
    my @seen;
    my ($source, $resolver) = XPerl::Task->deferred;
    my $leaf = gen { yield 'leaf got ' . await $source };
    package ChainMeddler {
        sub new ($class) { return bless [], $class }
        sub DESTROY ($self) {
            my $failure = main::failure_of(sub { $leaf->() });
            push @seen, $failure && $failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY')
                ? 'held' : 'not held';
        }
    }
    my $main = async sub () {
        my $task = (async sub () {
            {
                my $meddler = ChainMeddler->new;
                my $closure = sub { await later(1); return $meddler };
                $closure->();
            }
            return $leaf->();
        })->();
        cede for 1 .. 4;
        is("@seen", 'held', 'a generator is held while its caller is being parked');
        ok(!$leaf->failed, 'and is not disturbed');
        $resolver->resolve(7);
        is(await($task), 'leaf got 7', 'the task then resumes through it');
    };
    run($main->());
}

# Each call runs the body in its own context, as it does outside a task.
{
    my $generator = gen {
        my $first = wantarray;
        yield 'first';
        return ($first ? 'list' : 'scalar', wantarray ? 'list' : 'scalar', 'last');
    };
    my $main = async sub () {
        my $scalar = $generator->();
        my @list = $generator->();
        is("@list", 'scalar list last', 'the context of each call from a task reaches the body');
    };
    run($main->());
}

# A call which continues the wait a cancelled call left behind runs the
# body in its own context as well. That holds when the awaited task fails
# and the body catches the failure, as it does when the task resolves.
{
    my $seen;
    my $make = sub ($source) {
        return gen {
            eval { await $source };
            $seen = wantarray ? 'list' : defined wantarray ? 'scalar' : 'void';
            return ('first', 'middle', 'last');
        };
    };

    # The call which is cancelled while the generator waits.
    my %abandoned = (
        list   => async sub ($generator) { my @got = $generator->(); return },
        scalar => async sub ($generator) { my $got = $generator->(); return },
        void   => async sub ($generator) { $generator->(); return },
    );

    # Each way of entering the generator again, with the context its body
    # should then see and what that gives the caller.
    my @continued = (
        [ 'a call in list context', 'list', 'first middle last',
          async sub ($generator) { my @got = $generator->(); return "@got" } ],

        [ 'a call in scalar context', 'scalar', 'last',
          async sub ($generator) { my $got = $generator->(); return $got } ],

        [ 'a call in void context', 'void', 'nothing',
          async sub ($generator) { $generator->(); return 'nothing' } ],

        [ 'a loop over iter()', 'list', 'first middle last',
          async sub ($generator) {
              for my $item (iter($generator)) { }
              return join ' ', $generator->result;
          } ],

        [ 'yield_from in list context', 'list', 'first middle last',
          async sub ($generator) {
              my $outer = gen { my @got = yield_from $generator; return "@got" };
              return scalar $outer->();
          } ],

        [ 'yield_from in scalar context', 'scalar', 'last',
          async sub ($generator) {
              my $outer = gen { my $got = yield_from $generator; return $got };
              return scalar $outer->();
          } ],

        [ 'a call from another generator', 'list', 'first middle last',
          async sub ($generator) {
              my $outer = gen { my @got = $generator->(); return "@got" };
              return scalar $outer->();
          } ],
    );

    my $main = async sub () {
        for my $outcome (qw(resolves fails)) {
            for my $case (@continued) {
                my ($how, $context, $values, $continue) = @$case;

                for my $first (grep { $_ ne $context } sort keys %abandoned) {
                    my ($source, $resolver) = XPerl::Task->deferred;
                    my $generator = $make->($source);
                    my $cancelled = $abandoned{$first}->($generator);
                    cede;
                    $cancelled->cancel;

                    my $second = $continue->($generator);
                    cede;
                    $outcome eq 'resolves' ? $resolver->resolve(1)
                                           : $resolver->reject("failed\n");
                    my $got = await $second;
                    is("$seen: $got", "$context: $values",
                        "$how after a cancelled $first call, when the awaited task $outcome");
                }
            }
        }
    };
    run($main->());
}

# Each execution keeps its own dynamic scope across the suspension.
{
    our $scope = 'global';
    my $leaf = gen {
        my $before = $scope;
        await later(1);
        yield "$before then $scope";
    };
    my $middle = gen { local $scope = 'middle'; yield $leaf->() };
    my $main = async sub () {
        local $scope = 'task';
        my $peer = (async sub () { return $scope })->();
        is($middle->(), 'middle then middle', "a caller's local is back in place after the suspension");
        is(await($peer), 'global', 'another task did not see it meanwhile');
        is($scope, 'task', "and the task's own local is intact");
    };
    run($main->());
    is($scope, 'global', 'nothing is left localized afterwards');
}

# Cancelling the task unwinds its frames, and the generators go with the
# last references to them.
{
    my @destroyed;
    package ChainCanary {
        sub new ($class, $name) { return bless [$name], $class }
        sub DESTROY ($self) { push @destroyed, $self->[0] }
    }
    my ($source, $resolver) = XPerl::Task->deferred;
    my $main = async sub () {
        my $task = (async sub () {
            my $canary = ChainCanary->new('task');
            my $leaf = gen { my $canary = ChainCanary->new('leaf'); yield await $source };
            my $middle = gen { my $canary = ChainCanary->new('middle'); yield $leaf->() };
            return $middle->();
        })->();
        cede;
        is(scalar @destroyed, 0, 'nothing is released while the chain is suspended');
        $task->cancel;
        is("@destroyed", 'task middle leaf', 'cancelling the task releases every suspended frame');
    };
    run($main->());
}

# A nested run loop beneath a chain still cannot suspend.
{
    my $leaf = gen { await later(1); yield 1 };
    my $middle = gen { my @sorted = sort { $leaf->(); $a <=> $b } 2, 1; yield "@sorted" };
    my $main = async sub () {
        my $failure = failure_of(sub { $middle->() });
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_NATIVE_SUSPENSION_UNSUPPORTED'),
            'a generator called by a native callback beneath a chain cannot suspend it');
    };
    run($main->());
}

# A caller which is suspended again and again inside one call runs no
# statement of its own meanwhile. The tasks it reports waiting for must not
# be kept until that call ends.
{
    require Scalar::Util;
    my $most = 0;
    my $waits = gen {
        my @seen;
        for my $round (1 .. 50) {
            my $task = later($round);
            push @seen, $task;
            Scalar::Util::weaken($seen[-1]);
            await $task;
            undef $task;
            my $alive = grep { defined } @seen;
            $most = $alive if $alive > $most;
        }
        yield 'finished';
        return;
    };
    my $main = async sub () { return scalar $waits->() };
    is(run($main->()), 'finished', 'a generator can wait many times within one call');
    cmp_ok($most, '<=', 3, 'and the tasks it waited for are not kept by its caller');
}

# "yield_from" beneath a task. The generator delegated to can wait, and the
# delegating one is suspended in the middle of the delegation either way:
# with the task when the other one waits, on its own when it yields.
{
    my $inner = gen {
        yield await later(10);
        yield await later(20);
        return 'returned';
    };
    my $outer = gen { my $result = yield_from $inner; yield $result; return };
    my $main = async sub () {
        my @values;
        push @values, scalar $outer->() for 1 .. 3;
        return "@values";
    };
    is(run($main->()), '10 20 returned', 'a generator delegated to can await beneath a task');

    my $items = gen { for my $item (1 .. 3) { await later(0); yield $item } return };
    my $wrapped = gen { yield 0; yield_from $items; yield 4; return };
    my $loop = async sub () {
        my @values;
        for my $value (iter($wrapped)) { push @values, $value }
        return "@values";
    };
    is(run($loop->()), '0 1 2 3 4', 'a loop over iter() of a delegating generator');

    my ($source, $resolver) = XPerl::Task->deferred;
    my $waits = gen { yield 1 + await $source; return 'returned' };
    my $delegates = gen { my $result = yield_from $waits; yield "then $result"; return };
    my $takeover = async sub () {
        my $first = (async sub () { return scalar $delegates->() })->();
        cede;
        my $failure = failure_of(sub { $delegates->() });
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY'),
            'a delegating generator suspended beneath a task is held');
        $first->cancel;
        my $second = (async sub () {
            return join ',', scalar $delegates->(), scalar $delegates->();
        })->();
        cede;
        $resolver->resolve(41);
        return await $second;
    };
    is(run($takeover->()), '42,then returned',
        'another task takes the wait over through the delegation');
}

# Parking the delegating generator can run a destructor, which must find
# the generator delegated to already taken.
{
    my @seen;
    my $inner = gen { yield 1; yield 2; return 'returned' };
    package DelegateMeddler {
        sub new ($class) { return bless [], $class }
        sub DESTROY ($self) {
            my $failure = main::failure_of(sub { $inner->() });
            push @seen, $failure && $failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY')
                ? 'held' : 'not held';
        }
    }
    my $outer = gen {
        {
            my $meddler = DelegateMeddler->new;
            my $closure = sub { await later(1); return $meddler };
            $closure->();
        }
        my $result = yield_from $inner;
        yield "then $result";
        return;
    };
    my $main = async sub () {
        my @values;
        push @values, scalar $outer->() for 1 .. 3;
        return "@values (@seen)";
    };
    is(run($main->()), '1 2 then returned (held)',
        'a generator delegated to is held while the delegating one is being parked');
}

# exit from a resumed chain unwinds every execution, innermost first.
fresh_perl_is(<<'PERL', "leaf cleanup\nmiddle cleanup\ntask cleanup\nEND\n", {}, 'exit from a resumed generator unwinds its callers and the task');
use xperl;
use experimental qw(defer);
END { print "END\n" }
my $leaf = gen {
    defer { print "leaf cleanup\n" }
    await((async sub () { await XPerl::Task->delay(0) })->());
    exit 3;
};
my $middle = gen { defer { print "middle cleanup\n" } yield $leaf->() };
my $main = async sub () { defer { print "task cleanup\n" } $middle->() };
run($main->());
PERL
is($? >> 8, 3, 'and the exit status is kept');

alarm 0;
done_testing();
