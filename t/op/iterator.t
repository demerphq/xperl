#!./perl

BEGIN {
    chdir 't' if -d 't';
    unshift @INC, '../lib';
    require './test.pl';
}

use v5.40;
use builtin 'iter';
no warnings 'experimental::builtin';
use generator;

plan tests => 46;

# What iter() returns in scalar context.
{
    my $it = iter(gen { yield 1, 2; yield 3 });
    is(ref($it), 'iterator', 'iter() returns an iterator');
    ok(!$it->isa('producer'), 'an iterator is not a producer');
    ok(scalar(iter($it)) == $it, 'iter() of an iterator is the same iterator');
}

# Taking items one at a time, across multi-value yields.
{
    my $it = iter(gen { yield 1, 2; yield 3 });
    ok($it->more, 'more before the first item');
    is($it->(), 1, 'first item of a multi-value yield');
    is($it->(), 2, 'second item of the same yield');
    ok($it->more, 'more before the last item');
    is($it->(), 3, 'item from the next yield');
    ok(!$it->more, 'no more after the last item');
    is(scalar(my @rest = $it->()), 0, 'taking past the end gives the empty list');
}

# undef is an item, so more and peek must tell it from the end.
{
    my $it = iter(gen { yield undef; yield 0 });
    ok($it->more, 'more sees an undef item');
    my @peeked = $it->peek;
    is(scalar @peeked, 1, 'peek returns an undef item as one value');
    ok(!defined $it->(), 'undef item is taken');
    is($it->peek, 0, 'peek sees a false item');
    is($it->(), 0, 'false item is taken');
    is(scalar(my @end = $it->peek), 0, 'peek at the end gives the empty list');
}

# peek and more do not consume, and do not pull more than needed.
{
    my $calls = 0;
    my $it = iter(gen { for my $n (1 .. 3) { $calls++; yield $n } });
    is($it->peek, 1, 'peek sees the first item');
    is($it->peek, 1, 'peek again sees the same item');
    ok($it->more, 'more after peek');
    is($calls, 1, 'peek and more pulled the source once');
    is($it->(), 1, 'the peeked item is still taken next');
}

# skip discards items without storing them.
{
    my $it = iter(gen { yield $_ for 1 .. 10 });
    is($it->skip, 1, 'skip takes one item by default');
    is($it->skip(3), 3, 'skip takes a count');
    is($it->(), 5, 'the next item follows the skipped ones');
    is($it->skip(100), 5, 'skip stops at the end and reports how many it took');
    ok(!$it->more, 'nothing is left after skipping to the end');
}

# A stop value ends the stream when it is peeked as well as when taken.
{
    my @values = (1, 2, 'end', 3);
    my $it = iter(sub { shift @values }, 'end');
    is($it->(), 1, 'stop-value source gives its first item');
    is($it->(), 2, 'stop-value source gives its second item');
    ok(!$it->more, 'more sees the stop value as the end');
}

# A loop over an iterator continues where method calls left off.
{
    my $it = iter(gen { yield $_ for 1 .. 5 });
    $it->skip(2);
    my @seen;
    push @seen, $_ for iter($it);
    is("@seen", '3 4 5', 'a loop takes the items that are left');
}

# The iterator class must load on its own, before anything else has
# loaded the producer class.
fresh_perl_is(<<'CODE', '1 2 3', {}, 'iter() works in a program that loads nothing else');
use builtin 'iter';
no warnings 'experimental::builtin';
my @values = (1, 2, 3, undef);
print join ' ', iter(sub { shift @values }, undef);
CODE

# A producer has one stream of items, whichever iterator takes them. What
# one iterator leaves behind outlives it.
{
    my $producer = gen { yield 1, 2, 3; yield 4 };
    is(iter($producer)->(), 1, 'a temporary iterator takes the first item');

    my ($second) = iter($producer);
    is($second, 2, 'a list assignment continues the same batch');

    my ($left, $right) = (scalar(iter($producer)), scalar(iter($producer)));
    is($left->peek, 3, 'one iterator peeks at the next item');
    is($right->(), 3, 'another iterator takes the peeked item');

    is($left->(), 4, 'the first iterator carries on after it');
    ok(!$left->more, 'the first iterator sees the end');
    ok(!$right->more, 'the other iterator sees the end too');
}

# Loops pull in C and direct calls pull in Perl, from the same buffer.
{
    my @batches = ([1, 2], [], [undef, 3], [4, 5, 6]);
    my $producer = producer->new(sub {
        my $batch = shift @batches;
        __SUB__->set_state(producer::COMPLETED) if !@batches;
        return @$batch;
    });

    my $it = iter($producer);
    my @seen = $it->();
    for (iter($it)) { push @seen, $_; last if @seen == 3 }
    push @seen, $it->peek, $it->();
    push @seen, $_ for iter($producer);

    is(join(' ', map { $_ // 'undef' } @seen), '1 2 undef 3 3 4 5 6',
       'a loop and direct calls share their place in the sequence');
    ok(!$it->more, 'an empty or undef batch did not end it early');
}

# The stop comparison gives the same answer on both paths.
{
    package Test::Equal;
    use overload 'eq' => sub { ${ $_[0] } eq lc $_[1] }, '""' => sub { ${ $_[0] } };
}
for my $case (
    ['string',   [1, '1.0', 'x', 9], 'x',                                  '1 1.0'],
    ['undef',    ['', 0, undef, 9],  undef,                                ' 0'],
    ['overload', ['a', 'END', 9],    bless(\(my $o = 'end'), 'Test::Equal'), 'a'],
) {
    my ($name, $values, $stop, $want) = @$case;

    my @queue = @$values;
    my @looped;
    push @looped, $_ for iter(sub { shift @queue }, $stop);
    is("@looped", $want, "$name stop value ends a loop");

    @queue = @$values;
    my $it = iter(sub { shift @queue }, $stop);
    my @called;
    while (my @item = $it->()) { push @called, @item }
    is("@called", $want, "$name stop value ends direct calls");
}
