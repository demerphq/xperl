#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use xperl;
use builtin qw(refaddr);
use XPerl::Exception ();

$SIG{ALRM} = sub { die "generator call test timed out\n" };
alarm 30;

{
    my $generator = gen {
        my ($initial) = @_;
        my $resume = yield $initial + await XPerl::Task->resolved(2);
        await XPerl::Task->delay(0);
        yield $resume;
        return 99;
    };
    my $main = async sub () {
        is($generator->(40), 42, 'a direct generator call preserves initial arguments');
        is($generator->('resumed'), 'resumed', 'a direct call relays pending await and resume arguments');
        is($generator->(), 99, 'a direct call returns the generator final result');
        ok($generator->completed, 'the generator retains completion state');
    };
    run($main->());
}

{
    my @contexts;
    my $main = async sub () {
        my $make = sub {
            return gen {
                push @contexts, !defined wantarray ? 'void' : wantarray ? 'list' : 'scalar';
                await XPerl::Task->delay(0);
                yield 10, 20, 30;
                return 40, 50;
            };
        };
        my $list = $make->();
        my @yielded = $list->();
        ok(eq_array(\@yielded, [10, 20, 30]), 'a list call preserves all yielded values after await');
        my @returned = $list->();
        ok(eq_array(\@returned, [40, 50]), 'a list call preserves all returned values');
        my $scalar = $make->();
        is(scalar $scalar->(), 10, 'a scalar call returns the first yielded value');
        my $void = $make->();
        $void->();
        ok(eq_array(\@contexts, [qw(list scalar void)]), 'the body sees the original list scalar or void context');
    };
    run($main->());
}

{
    my ($initial, $resumed) = ('before', 'resume');
    my $generator = gen {
        $_[0] = 'initial alias';
        my @next = yield 1;
        $next[0] = 'local copy';
        yield $_[0];
    };
    my $main = async sub () {
        is($generator->($initial), 1, 'a direct call can yield before any await');
        is($initial, 'initial alias', 'initial argument aliases reach the original caller scalar');
        is($generator->($resumed), 'initial alias', 'saved argument aliases survive a later call');
        is($resumed, 'resume', 'assigning a copied resume value does not change its caller');
    };
    run($main->());
}

{
    my $generator = gen {
        await XPerl::Task->delay(0);
        yield @_;
    };
    sub inherited_generator_args {
        my $generator = shift;
        return &$generator;
    }
    my $main = async sub () {
        my @values = inherited_generator_args($generator, 'a', 'b');
        ok(eq_array(\@values, ['a', 'b']), 'a bare ampersand generator call inherits its caller arguments');
    };
    run($main->());
}

{
    my @events;
    sub generator_scheduling_handoff { cede; }
    my $generator = gen {
        push @events, 'generator';
        generator_scheduling_handoff();
        push @events, 'resumed';
        yield 42;
    };
    my $main = async sub () {
        my $other = async sub () { push @events, 'other' };
        my $peer = $other->();
        is($generator->(), 42, 'a direct call relays scheduling yields from ordinary helpers');
        await $peer;
        ok(eq_array(\@events, [qw(generator other resumed)]), 'a relayed cede lets another task run');
    };
    run($main->());
}

{
    my ($source, $resolver) = XPerl::Task->deferred;
    my $generator = gen { yield await $source };
    my $consumer = async sub () { return $generator->() };
    my $main = async sub () {
        my $first = $consumer->();
        cede;
        my $failure;
        try { $generator->() }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY'), 'a suspended direct call holds an exclusive generator claim');
        $first->cancel;
        ok(!$source->failed && !$source->completed, 'cancelling a direct caller leaves its awaited source usable');
        my $replacement = $consumer->();
        cede;
        $resolver->resolve(42);
        is(await $replacement, 42, 'a replacement caller replays the saved wait after cancellation');
    };
    run($main->());
}

{
    my $primary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my $generator = gen { await XPerl::Task->rejected($primary) };
    my $main = async sub () {
        my $failure;
        try { $generator->() }
        catch ($cause, $exception) { $failure = $exception }
        is(refaddr($failure), refaddr($primary), 'a direct generator await preserves canonical failure identity');
    };
    run($main->());
}

{
    my $main = async sub () {
        my $generator = gen { await XPerl::Task->delay(0); yield 42 };
        my $failure;
        try { my @sorted = sort { $generator->(); $a <=> $b } (2, 1) }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_NATIVE_SUSPENSION_UNSUPPORTED'),
            'a generator invoked by a native callback cannot suspend its native caller');
    };
    run($main->());
}

# A yield is refused where it cannot suspend, beneath a task as anywhere
# else. When the generator catches the refusal inside the block, the
# operation around it carries on, and the values of the refused yield must
# not be kept for the task to take as the result of the call.
{
    my %refusing = (
        'a sort block' => gen {
            my @sorted = sort { eval { yield 'refused' }; $a <=> $b } 3, 1, 2;
            yield "sorted @sorted";
            return 'finished';
        },
        'a regex code block' => gen {
            my $matched = 'abc' =~ /b(?{ eval { yield 'refused' } })c/ ? 'matched' : 'no match';
            yield $matched;
            return 'finished';
        },
        'a defer block' => gen {
            { defer { eval { yield 'refused' } } }
            yield 'left the block';
            return 'finished';
        },
        'a finally block' => gen {
            try { 1 } catch ($error) { } finally { eval { yield 'refused' } }
            yield 'left the block';
            return 'finished';
        },
    );
    my %carried_on = (
        'a sort block'       => 'sorted 1 2 3',
        'a regex code block' => 'matched',
        'a defer block'      => 'left the block',
        'a finally block'    => 'left the block',
    );
    my $main = async sub () {
        for my $where (sort keys %refusing) {
            my $generator = $refusing{$where};
            my @first = $generator->();
            ok(eq_array(\@first, [ $carried_on{$where} ]),
                "a yield refused and caught in $where leaves nothing for a direct call in a task");
            is($generator->(), 'finished', "... and the generator carries on to its end after $where");
        }
    };
    run($main->());
}

{
    my $inner = gen { await XPerl::Task->delay(0); yield 40, 2 };
    my $outer = gen { my @values = $inner->(); yield @values };
    my $main = async sub () {
        my @values = $outer->();
        ok(eq_array(\@values, [40, 2]), 'automatic calls relay through nested generators');
    };
    run($main->());
}

{
    package GeneratorCallScalar;
    sub TIESCALAR { return bless {generator => $_[1], calls => 0}, $_[0] }
    sub FETCH { ++$_[0]{calls}; return $_[0]{generator} }
    package main;
    my $generator = gen { await XPerl::Task->delay(0); yield 42 };
    tie my $slot, 'GeneratorCallScalar', $generator;
    my $main = async sub () {
        is($slot->(), 42, 'a fetched generator callable can relay a wait');
        is(tied($slot)->{calls}, 1, 'automatic dispatch fetches a magical callable once');
    };
    run($main->());
}

{
    package GeneratorCallOverload;
    use overload '&{}' => sub { ++$_[0]{calls}; return $_[0]{generator} }, fallback => 1;
    package main;
    my $generator = gen { await XPerl::Task->delay(0); yield 42 };
    my $object = bless {generator => $generator, calls => 0}, 'GeneratorCallOverload';
    my $main = async sub () {
        is($object->(), 42, 'an overloaded generator callable can relay a wait');
        is($object->{calls}, 1, 'automatic dispatch resolves callable overload once');
    };
    run($main->());
}

{
    my @events;
    my $generator = gen {
        push @events, 'before delay';
        await XPerl::Task->delay(0);
        push @events, 'after delay';
        cede;
        push @events, 'after cede';
        yield;
        yield undef;
        yield 42;
    };
    my $main = async sub () {
        my $other = async sub () { push @events, 'other task' };
        my $peer = $other->();
        my @empty = $generator->();
        ok(eq_array(\@events, ['before delay', 'other task', 'after delay', 'after cede']),
            'zero delay and cede schedule work without returning a generator value');
        is(scalar @empty, 0, 'bare generator yield returns an empty value list');
        ok(!$generator->completed, 'empty generator yield is a suspension rather than completion');
        my @undefined = $generator->();
        ok(@undefined == 1 && !defined $undefined[0], 'yield undef is distinct from an empty generator yield');
        is($generator->(), 42, 'scheduling waits and empty yields preserve later generator values');
        await $peer;
    };
    run($main->());
}

alarm 0;
done_testing();
