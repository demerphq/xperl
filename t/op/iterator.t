#!./perl

BEGIN {
    chdir 't' if -d 't';
    unshift @INC, '../lib';
    require './test.pl';
}

use iterator;
use generator;

plan tests => 38;

my @items = qw(one two three);
my $index = 0;
my $iterator = iterator->new(sub {
    CORE::__SUB__->set_state(iterator::COMPLETED) if $index == $#items;
    return $items[$index++];
});

is(ref($iterator), 'iterator', 'iterator is a blessed coderef');
ok(ref($iterator) eq 'iterator', 'iterator remains a code reference');
ok($iterator->running, 'new iterator is running');
is($iterator->state, iterator::RUNNING, 'new iterator has running state');
is($iterator->(), 'one', 'iterator returns its first value');
ok($iterator->running, 'iterator remains running before final value');
is($iterator->(), 'two', 'iterator returns its second value');
is($iterator->(), 'three', 'iterator returns its final value');
ok($iterator->completed, 'iterator can mark itself completed');
ok($iterator->exhausted, 'completed iterator is exhausted');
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

    # An anonymous sub which closes over nothing is one sub, however many
    # times the expression is evaluated.
    my @shared = map { eval { iterator->new(sub { 1 }) } } 1, 2;
    ok($shared[0] && !$shared[1], 'a sub which closes over nothing can be made an iterator once');

    ok(!iterator->can('restart') && !iterator->can('restartable'),
       'iterators have no restart protocol');
}
# A subclass constructs through the inherited constructor.
{
    package Test::Iterator;
    our @ISA = ('iterator');
}
my $subclassed = Test::Iterator->new(sub { 7 });
is(ref($subclassed), 'Test::Iterator', 'constructor blesses into the invoking class');
ok($subclassed->running, 'subclassed iterator has lifecycle state');
