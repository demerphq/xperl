#!perl

use v5.40;

use Config;
use Test::More;

BEGIN {
    plan skip_all => 'needs ithreads' unless $Config{useithreads};
}

use threads;
use XPerl::Heap;

# A new thread gets its own copy of each heap. Handles in the new thread
# refer to that copy, so changes on either side are not seen by the other.

my $num = XPerl::Heap->new;
my @num_handles = map { $num->insert($_, "n$_") } 5, 1, 4, 2, 3;

my $cmp = XPerl::Heap->new(cmp => sub { $b <=> $a });
my @cmp_handles = map { $cmp->insert($_, "c$_") } 5, 1, 4, 2, 3;

my $str = XPerl::Heap->new(keys => 'str');
$str->insert($_, $_) for qw(pear apple fig);

my $popped = $num->insert(0, 'gone');
$num->pop;

my $result = threads->create(sub {
    my @out;

    # Handles still point at the right entries in the copied heaps.
    $num->remove($num_handles[2]);
    $num->rekey($num_handles[0], -1);
    push @out, join ',', map { scalar $num->pop } 1 .. $num->size;

    $cmp->remove($cmp_handles[1]);
    push @out, join ',', map { scalar $cmp->pop } 1 .. $cmp->size;

    push @out, join ',', map { scalar $str->pop } 1 .. $str->size;

    push @out, $popped->active ? 'active' : 'inactive';
    push @out, $num_handles[1]->active ? 'active' : 'inactive';

    # The copy is a working heap.
    $num->insert(7, 'n7');
    push @out, scalar $num->peek;

    return join ';', @out;
})->join;

is($result, 'n5,n1,n2,n3;c5,c4,c3,c2;apple,fig,pear;inactive;inactive;n7',
    'the thread works on its own copies through cloned handles');

is($num->size, 5, 'the parent heap is unchanged');
ok($num_handles[2]->active, 'the parent handles are still active');
is(join(',', map { scalar $num->pop } 1 .. $num->size), 'n1,n2,n3,n4,n5',
    'the parent heap still drains in order');
is(join(',', map { scalar $cmp->pop } 1 .. $cmp->size), 'c5,c4,c3,c2,c1',
    'the parent cmp heap still drains in order');

# A handle whose heap is gone in the parent is inactive in the thread too.
my $orphan;
{
    my $gone = XPerl::Heap->new;
    $orphan = $gone->insert(1, 'orphan');
}
is(threads->create(sub { ($orphan->active ? 1 : 0) . $orphan->value })->join,
    '0orphan', 'an orphaned handle clones as inactive');

done_testing;
