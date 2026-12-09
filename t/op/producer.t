#!./perl

BEGIN {
    chdir 't' if -d 't';
    unshift @INC, '../lib';
    require './test.pl';
}

use producer;
use generator;

plan tests => 35;

my @items = qw(one two three);
my $index = 0;
my $producer = producer->new(sub {
    CORE::__SUB__->set_state(producer::COMPLETED) if $index == $#items;
    return $items[$index++];
});

is(ref($producer), 'producer', 'producer is a blessed coderef');
ok(ref($producer) eq 'producer', 'producer remains a code reference');
ok($producer->running, 'new producer is running');
is($producer->state, producer::RUNNING, 'new producer has running state');
is($producer->(), 'one', 'producer returns its first value');
ok($producer->running, 'producer remains running before final value');
is($producer->(), 'two', 'producer returns its second value');
is($producer->(), 'three', 'producer returns its final value');
ok($producer->completed, 'producer can mark itself completed');
ok($producer->exhausted, 'completed producer is exhausted');
is(producer::state($producer), producer::COMPLETED,
   'state package function works');
ok(!producer::running($producer), 'running package function sees completion');
ok(!$producer->restartable, 'ordinary producers are not restartable by default');
eval { $producer->restart };
like($@, qr/does not support restarting/,
    'default restart reports unsupported operation');

my $next_val = producer->new(sub {
    return wantarray ? @_ : $_[0];
});
is($next_val->next_val(11), 11, 'next_val forwards scalar calls');
is(join(',', $next_val->next_val(12, 13)), '12,13',
    'next_val preserves list context');

producer::set_state($producer, producer::RUNNING);
ok($producer->running, 'package setter changes producer state');
$producer->set_state(producer::COMPLETED);
ok($producer->completed, 'method setter changes producer state');

my $generator = gen { yield 1 };
ok($generator->isa('producer'), 'generator inherits from producer');
ok(!$generator->restartable, 'generators are not restartable by default');
my $method_generator = gen { yield @_ };
is(join(',', $method_generator->next_val(21, 22)), '21,22',
    'generator inherits next_val');
ok(producer::running($generator), 'producer predicate accepts generators');
is(producer::state($generator), producer::RUNNING,
   'producer state maps generator suspension state');
eval { $generator->set_state(producer::COMPLETED) };
like($@, qr/cannot set the state of a generator/,
     'ordinary producer setter cannot modify a generator');

my $failed = producer->new(sub { die "producer failure\n" });
my $failure_result = eval { $failed->() };
like($@, qr/producer failure/, 'producer exception is rethrown');
ok(!$failure_result, 'failed producer call has no result');
ok(!$failed->failed, 'escaping exception does not choose producer state');
$failed->set_state(producer::FAILED);
ok($failed->failed, 'caller can mark an producer failed');
ok($failed->exhausted, 'failed producer is exhausted');
ok(!$failed->completed, 'failed producer is not completed');

my $caught = producer->new(sub {
    my $caught = eval { die "handled inside producer\n" };
    return 42;
});
is($caught->(), 42, 'producer can catch its own exception');
ok($caught->running, 'caught exception does not fail producer');
ok(!$caught->failed, 'producer remains non-failed after inner eval');

# A subclass constructs through the inherited constructor.
{
    package Test::Producer;
    our @ISA = ('producer');
}
my $subclassed = Test::Producer->new(sub { 7 });
is(ref($subclassed), 'Test::Producer', 'constructor blesses into the invoking class');
ok($subclassed->running, 'subclassed producer has lifecycle state');
