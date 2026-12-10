#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}

use xperl;
use iterator;
use generator;

$SIG{ALRM} = sub { die "iterator step test timed out\n" };
alarm 60;

sub list_is ($got, $expected, $name) {
    ok(eq_array($got, $expected), $name)
        or diag('got: ' . join ', ', map { $_ // 'undef' } @$got);
}

# An iterator written by hand which returns each batch in turn, followed by
# what it was called with, and then a result.
sub by_hand (@batches) {
    return iterator->new(sub {
        return (@{ shift @batches }, @_) if @batches;
        CORE::__SUB__->set_state(iterator::COMPLETED);
        return ('result', 'more');
    });
}

sub generated (@batches) {
    return gen {
        my @sent;
        @sent = yield(@$_, @sent) for @batches;
        return ('result', 'more');
    };
}

my %make = (iterator => \&by_hand, generator => \&generated);

# State and items, for both kinds.
for my $kind (sort keys %make) {
    my $make = $make{$kind};

    # What a step returns says nothing about the items, and what the items
    # are says nothing about the state.
    my $it = $make->([1, 2], [], [undef], [0], ['']);
    list_is([$it->items], [], "$kind: there are no items before the first step");

    my @seen;
    while ($it->step) { push @seen, [$it->items] }
    is(scalar @seen, 5, '... each batch is a step, with an empty one among them');
    list_is($seen[0], [1, 2], '... with all the items of a batch');
    list_is($seen[1], [], '... or none');
    list_is($seen[2], [undef], '... undef is an item');
    list_is([map { @$_ } @seen[3, 4]], [0, ''], '... as are other false values');

    ok($it->completed, '... and the last step completed it');
    list_is([$it->items], [], '... which leaves no items');
    list_is([$it->result], ['result', 'more'], '... but a result');
    ok(!$it->step, '... and no further step');
    list_is([$it->result], ['result', 'more'], '... which changes nothing');

    # The value of step itself.
    $it = $make->([1], [2], [3]);
    my @list = ('a', $it->step, 'b');
    list_is(\@list, ['a', true, 'b'], "$kind: step is one true value in a list");
    ok(is_bool($list[1]), '... a boolean');
    $it->step;
    list_is([$it->items], [2], '... a step in void context is still a step');
    is(scalar($it->items), 2, '... and items gives the first in scalar context');
    list_is([$it->items], [2], '... as often as it is asked');
    $it->step;
    list_is([$it->step], [false], '... the end is one false value');

    $it = $make->();
    ok(!$it->step && $it->completed, "$kind: one with no items ends at the first step");
    list_is([$it->result], ['result', 'more'], '... with its result');

    # Arguments.
    $it = $make->([1], [2], [3]);
    $it->step;
    $it->step('sent', 'in');
    list_is([$it->items], [2, 'sent', 'in'], "$kind: step passes its arguments on");

    # Items iter() left over come first.
    $it = $make->([1, 2, 3], [4]);
    my ($first) = iter($it);
    ok(!eval { $it->step('argument'); 1 }, "$kind: step refuses arguments while items are left over");
    ok(${^ERROR_OBJ}->has_diagnostic('ERROR_ITERATOR_STEP_UNEXPECTED_ARGUMENTS'), '... with a diagnostic of its own');

    ok($it->step, '... and without any, what is left over is a step');
    list_is([$it->items], [2, 3], '... which gives the items');
    $it->step('argument');
    is(($it->items)[0], 4, '... and the next one calls it again');
    list_is([iter($it)], [], '... which leaves nothing for iter()');

    # By reference.
    my $step  = $it->can('step');
    my $again = $make->([1]);
    ok($step->($again), "$kind: step can be called by reference");
}

# A subclass inherits them.
{
    package IterSubclass;
    our @ISA = 'iterator';
}
{
    my $n = 0;
    my $it = IterSubclass->new(sub { return ++$n });
    $it->step;
    is(scalar($it->items), 1, 'a subclass of iterator can be stepped');
}

# Failure.
{
    my $error = bless [], 'StepError';
    for my $kind ('iterator', 'generator') {
        my $it = $kind eq 'iterator'
            ? do { my $n = 0; iterator->new(sub { die $error if $n++; return 1 }) }
            : gen { yield 1; die $error };

        $it->step;
        ok(!eval { $it->step; 1 }, "$kind: a step which dies");
        is($@, $error, '... throws what it died with');
        ok($it->failed, '... and leaves it failed');
        list_is([$it->items], [], '... with no items');
        list_is([$it->result], [], '... or result');
        ok(!eval { $it->step; 1 }, '... and a further step throws');
        isnt($@, $error, '... something else');
    }

    my $it = iterator->new(sub { 1 });
    $it->set_state(iterator::FAILED);
    ok(!eval { $it->step; 1 }, 'an iterator which was marked failed cannot be stepped');
    ok(${^ERROR_OBJ}->has_diagnostic('ERROR_ITERATOR_STEP_FAILED'), '... and there is a diagnostic for it');

    for my $not (undef, 'name', {}, sub { 1 }) {
        ok(!eval { iterator::step($not); 1 }
                && ${^ERROR_OBJ}->has_diagnostic('ERROR_ITERATOR_STEP_ITERATOR_REQUIRED'),
            'step refuses ' . (ref $not || $not // 'undef'));
    }
}

# The iterator leaving a loop of its caller's.
{
    no warnings 'exiting';
    my $it = iterator->new(sub { last OUTER });
    ok(!eval { OUTER: for (1) { $it->step } 1 }, 'an iterator cannot leave a loop around the step');
    like($@, qr/Label not found for "last OUTER"/, '... as it cannot leave one over iter()');
}

# Inside a generator, where the step is made by the generator's own loop.
{
    my $inner = generated([1, 2], [], [3]);
    my $outer = gen {
        while ($inner->step) { yield scalar(() = $inner->items), $inner->items }
        return $inner->result;
    };
    list_is([iter($outer)], [2, 1, 2, 0, 1, 3], 'a generator steps another');
    list_is([$outer->result], ['result', 'more'], '... and has its result');

    my $hand = by_hand([1], [2]);
    $outer = gen { my @all = ('a', $hand->step, 'b', $hand->step, $hand->step, 'c'); yield @all; return };
    list_is([iter($outer)], ['a', true, 'b', true, false, 'c'], '... and an iterator, in the middle of a list');

    my $dying = iterator->new(sub { die "inside\n" });
    $outer = gen { my $ok = eval { $dying->step; 1 }; yield $ok ? 'no error' : $@; return };
    list_is([iter($outer)], ["inside\n"], '... which can die');
    ok($dying->failed, '... and has then failed');

    my $itself;
    $itself = gen { $itself->step; yield 1 };
    ok(!eval { $itself->step; 1 }, 'a generator cannot step itself');
}

# Through code which is not run by the owning loop.
{
    my $it = generated([3], [1], [2]);
    my @sorted = sort { $it->step; $a <=> $b } 2, 1;
    list_is([$it->items], [3], 'a sort block can step a generator');

    sub through_goto { goto &iterator::step }
    through_goto($it);
    list_is([$it->items], [1], 'so can a goto');
}

# In a task either kind can wait.
{
    my sub pause { XPerl::Task->delay(0) }
    my %waits = (
        iterator => sub {
            my $n = 0;
            return iterator->new(sub {
                await pause();
                return ($n, @_) if ++$n < 3;
                CORE::__SUB__->set_state(iterator::COMPLETED);
                return 'result';
            });
        },
        generator => sub {
            return gen {
                my @sent;
                for my $n (1, 2) { await pause(); @sent = yield $n, @sent }
                await pause();
                return 'result';
            };
        },
    );

    for my $kind (sort keys %waits) {
        my $make = $waits{$kind};
        my $main = async sub () {
            my @events;
            my $peer = (async sub () { for (1 .. 4) { push @events, 'peer'; cede } })->();

            my $it = $make->();
            while ($it->step) { push @events, $it->items }
            my @items = grep { $_ ne 'peer' } @events;
            list_is(\@items, [1, 2], "$kind: a step in a task can wait");
            like("@events", qr{peer.*2}, '... while other tasks run');
            is(scalar($it->result), 'result', '... and it has a result at the end');
            await $peer;

            $it = $make->();
            my @list = ('a', $it->step, $it->step('sent'), 'b');
            list_is(\@list, ['a', true, true, 'b'], '... in the middle of a list');
            list_is([$it->items], [2, 'sent'], '... with arguments');

            # A step of a generator from a generator which the task runs.
            my $inner = $make->();
            my $outer = gen { while ($inner->step) { yield $inner->items } return $inner->result };
            my @all;
            while ($outer->step) { push @all, $outer->items }
            list_is([@all, $outer->result], [1, 2, 'result'], '... from a generator in the task');

            my $caught = eval { my @sorted = sort { $make->()->step; $a <=> $b } 2, 1; 1 };
            ok(!$caught, '... but not from a sort block');
        };
        run($main->());
    }

    run((async sub () {
        my $it = iterator->new(sub { await pause(); die "late\n" });
        ok(!eval { $it->step; 1 } && $@ eq "late\n", 'an iterator can die after waiting');
        ok($it->failed, '... and has then failed');

        $it = iterator->new(sub { await XPerl::Task->delay(5) });
        my $task = (async sub () { $it->step })->();
        await pause();
        $task->cancel;
        eval { await $task };
        ok($it->running, 'one whose task is cancelled as it waits has not failed');
    })->());
}

# The methods are there without loading anything.
fresh_perl_is(<<'CODE', '1 2 done', {}, 'a generator can be stepped in a program which loads nothing');
use feature 'generator';
no warnings;
my $g = gen { yield 1; yield 2; return 'done' };
print $g->items, ' ' while $g->step;
print $g->result;
CODE

alarm 0;
done_testing();
