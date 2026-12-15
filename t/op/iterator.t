#!./perl

BEGIN {
    chdir 't' if -d 't';
    unshift @INC, '../lib';
    require './test.pl';
}

use iterator;
use generator;

plan tests => 73;

my @items = qw(one two three);
my $index = 0;
my $iterator = iterator->new(sub {
    return $items[$index++] if $index < @items;
    CORE::__SUB__->set_state(iterator::COMPLETED);
    return 'result';
});

is(ref($iterator), 'iterator', 'iterator is a blessed coderef');
ok(ref($iterator) eq 'iterator', 'iterator remains a code reference');
ok($iterator->running, 'new iterator is running');
ok(!$iterator->finished, 'new iterator is not finished');
is($iterator->state, iterator::RUNNING, 'new iterator has running state');
is($iterator->(), 'one', 'iterator returns its first value');
ok($iterator->running, 'iterator remains running before final value');
is($iterator->(), 'two', 'iterator returns its second value');
is($iterator->(), 'three', 'iterator returns its final value');
ok($iterator->running, 'and only its next call shows that it was the last');
is($iterator->(), 'result', 'which returns the result');
ok($iterator->completed, 'iterator can mark itself completed');
ok($iterator->exhausted, 'completed iterator is exhausted');
ok($iterator->finished, 'completed iterator is finished');
ok(iterator::finished($iterator), 'finished package function works');
is(iterator::finished(sub {}), undef,
   'finished package function rejects a plain sub');
is(iterator::state($iterator), iterator::COMPLETED,
   'state package function works');
ok(!iterator::running($iterator), 'running package function sees completion');

iterator::set_state($iterator, iterator::RUNNING);
ok($iterator->running, 'package setter changes iterator state');
$iterator->set_state(iterator::COMPLETED);
ok($iterator->completed, 'method setter changes iterator state');

my $generator = gen { yield 1 };
ok($generator->isa('iterator'), 'generator inherits from iterator');
ok(iterator::running($generator), 'iterator predicate accepts generators');
is(iterator::state($generator), iterator::RUNNING,
   'iterator state maps generator suspension state');
eval { $generator->set_state(iterator::COMPLETED) };
like($@, qr/cannot set the state of a generator/,
     'ordinary iterator setter cannot modify a generator');

my $failed = iterator->new(sub { die "iterator failure\n" });
my $failure_result = eval { $failed->() };
like($@, qr/iterator failure/, 'iterator exception is rethrown');
ok(!$failure_result, 'failed iterator call has no result');
ok(!$failed->failed, 'escaping exception does not choose iterator state');
$failed->set_state(iterator::FAILED);
ok($failed->failed, 'caller can mark an iterator failed');
ok($failed->exhausted, 'failed iterator is exhausted');
ok($failed->finished, 'failed iterator is finished');
ok(!$failed->completed, 'failed iterator is not completed');

my $caught = iterator->new(sub {
    my $caught = eval { die "handled inside iterator\n" };
    return 42;
});
is($caught->(), 42, 'iterator can catch its own exception');
ok($caught->running, 'caught exception does not fail iterator');
ok(!$caught->failed, 'iterator remains non-failed after inner eval');

# The constructor works on the sub it is given, so it refuses one which
# already has a lifecycle.
{
    my $made = iterator->new(sub { 1 });
    ok(!eval { iterator->new($made); 1 }, 'the constructor refuses an iterator');
    like($@, qr/already an iterator or a generator/, 'and says why');
    ok(${^ERROR_OBJ}->has_diagnostic('ERROR_ITERATOR_CONSTRUCTOR_ALREADY_ITERATOR'),
       'with a diagnostic of its own');
    is(ref $made, 'iterator', 'the iterator it was given is left alone');

    my $made_generator = gen { yield 1; yield 2 };
    ok(!eval { iterator->new($made_generator); 1 }, 'the constructor refuses a generator');
    is(ref $made_generator, 'generator', 'which keeps its class');
    is($made_generator->(), 1, 'and still runs');

    ok(!iterator->can('restart') && !iterator->can('restartable'),
       'iterators have no restart protocol');
}

# An anonymous sub which closes over nothing is one sub, however many
# times the expression is evaluated. The iterators made from it are still
# independent.
{
    our %calls;
    sub make_counter {
        return iterator->new(sub { my $self = CORE::__SUB__; return join '-', 'n', ++$calls{$self}, $self->state });
    }
    my ($one, $two) = (make_counter(), make_counter());
    isnt($one, $two, 'a sub which closes over nothing makes a new iterator each time');
    is($one->(), 'n-1-1', 'the first runs');

    $one->set_state(iterator::COMPLETED);
    ok($one->completed && $two->running, 'completing it leaves the second running');
    is($two->(), 'n-1-1', '__SUB__ is the iterator and not the sub they came from');
    is($one->(), 'n-2-2', 'in the first as well');

    my $three = make_counter();
    ok($three->running, 'one made after that is running');
    undef $_ for $one, $two;
    is($three->(), 'n-1-1', 'and outlives them');

    my $plain = sub { return 'plain' };
    my $made = iterator->new($plain);
    is(ref $plain, 'CODE', 'the sub which was given is left alone');
    is($made->() . $plain->(), 'plainplain', 'and both can be called');

    # Constants, and a closure made inside, belong to whichever is running.
    my @makers = map { iterator->new(sub { my $x = shift; my $add = sub { $x + 100 }; return $add->() . 'const' }) } 1, 2;
    is($makers[0]->(1) . $makers[1]->(2), '101const102const', 'an inner closure sees the right variables');

    my @lexical = map { iterator->new(sub { my $x = shift; my sub add { $x + 100 } return add() }) } 1;
    is($lexical[0]->(1), 101, 'a sub with a lexical sub in it still makes an iterator');
}

# What an iterator returned from the call which ended it is its result.
{
    use builtin 'iter';
    no warnings 'experimental::builtin';

    my $make = sub {
        my @queue = @_;
        return iterator->new(sub {
            return shift @queue if @queue;
            CORE::__SUB__->set_state(iterator::COMPLETED);
            return ('result', undef, 'more');
        });
    };
    my %source = (
        'a hand-written iterator' => $make,
        'a generator' => sub { my @queue = @_; gen { yield $_ for @queue; return ('result', undef, 'more') } },
    );

    for my $kind (sort keys %source) {
        my $it = $source{$kind}->(1, 2);
        is(scalar(() = $it->result), 0, "$kind has no result to begin with");
        is(scalar($it->result), undef, '... which is undef in scalar context');

        my ($first) = iter($it);
        is(scalar(() = $it->result), 0, '... nor while it runs');
        my @rest = iter($it);
        ok(eq_array([$it->result], ['result', undef, 'more']), '... and then all that it returned');
        is(scalar($it->result), 'result', '... of which a scalar gets the first');

        my @again = iter($it);
        ok(eq_array([$it->result], ['result', undef, 'more']), '... and it keeps that');
        is($it->ITER, $it, '... and is itself what it is iterated over with');
    }

    my $it = $make->();
    is(scalar(() = iter($it)), 0, 'an iterator can have no items');
    is(scalar($it->result), 'result', '... and have a result');

    $it->set_state(iterator::RUNNING);
    is(scalar(() = $it->result), 0, 'one which is made to run again has none');

    $it = $make->();
    $it->();
    is(scalar(() = $it->result), 0, 'nor one which was called directly, as its caller has that');
}

# A subclass constructs through the inherited constructor.
{
    package Test::Iterator;
    our @ISA = ('iterator');
}
my $subclassed = Test::Iterator->new(sub { 7 });
is(ref($subclassed), 'Test::Iterator', 'constructor blesses into the invoking class');
ok($subclassed->running, 'subclassed iterator has lifecycle state');
