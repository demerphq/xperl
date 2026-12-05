#!perl
#
# Tests for the core heap functions in heap.c, driven through
# XS::APItest::heap with a C comparator that can be told to croak.

use strict;
use warnings;

use Test::More;
use XS::APItest;

sub drain {
    my @got;
    while (defined(my $key = heap_pop())) {
        push @got, $key;
    }
    return @got;
}

sub state_ok {
    my ($want_count, $want_ordered, $name) = @_;
    my ($count, $indexes_ok, $ordered) = heap_state();

    is($count, $want_count, "$name: count");
    ok($indexes_ok, "$name: every element is in its recorded slot");
    is(!!$ordered, !!$want_ordered, "$name: heap order")
        if defined $want_ordered;
}

my @keys = (17, 3, 42, 8, 8, 25, -4, 0, 99, 13, 8, 61, 5);
my @sorted = sort { $a <=> $b } @keys;

{
    heap_reset(\@keys);
    heap_push($_) for @keys;
    state_ok(scalar @keys, 1, 'push');
    is_deeply([ drain() ], \@sorted, 'pop returns the keys in order');
    state_ok(0, 1, 'drained');
}

{
    heap_reset(\@keys);
    heap_load_all();
    state_ok(scalar @keys, 1, 'heapify');
    is_deeply([ drain() ], \@sorted, 'heapify then pop');
}

for my $n (0 .. 3) {
    heap_reset([ (1) x $n ]);
    heap_load_all();
    state_ok($n, 1, "heapify of $n elements");
    is_deeply([ drain() ], [ (1) x $n ], "drain of $n elements");
}

# Remove and rekey every key in turn, so each position in the tree is hit.
for my $victim (@keys) {
    heap_reset(\@keys);
    heap_load_all();
    is(heap_remove($victim), $victim, "remove $victim");
    state_ok(@keys - 1, 1, "after removing $victim");

    my @want = @sorted;
    for my $i (0 .. $#want) {
        if ($want[$i] == $victim) { splice @want, $i, 1; last }
    }
    is_deeply([ drain() ], \@want, "drain after removing $victim");
}

for my $victim (@keys) {
    for my $new (-100, 10, 1000) {
        heap_reset(\@keys);
        heap_load_all();
        heap_rekey($victim, $new);
        state_ok(scalar @keys, 1, "rekey $victim to $new");

        my @want = @keys;
        for my $i (0 .. $#want) {
            if ($want[$i] == $victim) { $want[$i] = $new; last }
        }
        is_deeply([ drain() ], [ sort { $a <=> $b } @want ],
            "drain after rekeying $victim to $new");
    }
}

{
    # The explicit sift functions.
    heap_reset(\@keys);
    heap_load_all();
    heap_sift(scalar(@keys) - 1, -1000);
    state_ok(scalar @keys, 1, 'sift up');
    heap_sift(0, 1000);
    state_ok(scalar @keys, 1, 'sift down');
}

# A comparator that dies part way through must leave every element in the
# array, with its recorded index correct. heapify then restores the order.
for my $die_at (1 .. 40) {
    heap_reset(\@keys);
    heap_load_all();
    heap_die_after($die_at);

    my $ok = eval {
        heap_remove($keys[5]);
        heap_rekey($keys[2], -50);
        heap_pop() for 1 .. 4;
        1;
    };
    heap_die_after(0);

    my ($n, $indexes_ok) = heap_state();
    ok($indexes_ok, "comparator died at $die_at: indexes still match");

    if (!$ok) {
        like($@, qr/heap test comparator died/, "die at $die_at propagates");
        heap_heapify();
        state_ok($n, 1, "repaired after dying at $die_at");
    }

    my @rest = drain();
    is(scalar @rest, $n, "die at $die_at: drain returns every element");
    is_deeply(\@rest, [ sort { $a <=> $b } @rest ],
        "die at $die_at: drain is ordered");
}

{
    # A push interrupted by the comparator leaves the element in the heap.
    heap_reset([ @keys, -10 ]);
    heap_push($_) for @keys;
    heap_die_after(1);
    ok(!eval { heap_push(-10); 1 }, 'push can die');
    heap_die_after(0);
    state_ok(@keys + 1, undef, 'after the interrupted push');
    heap_heapify();
    is_deeply([ drain() ], [ -10, @sorted ], 'the pushed element is kept');
}

{
    # The ready-made SV comparators.
    my $big = ~0;
    is_deeply([ heap_sv_compare(2, 10) ], [ -1, 1 ],
        'numeric and string order differ');
    is_deeply([ heap_sv_compare($big, $big - 1) ], [ 1, 1 ],
        'large UVs compare exactly');
    is_deeply([ heap_sv_compare(do { no warnings; "NaN" + 0 }, 1) ], [ 0, 1 ],
        'NaN compares equal numerically');
    {
        no warnings qw(uninitialized numeric);
        is_deeply([ heap_sv_compare(undef, "") ], [ 0, 0 ],
            'undef is empty and zero');
    }

    package Local::Str {
        use overload 'cmp' => sub { my ($l, $r, $swap) = @_;
                                    my $c = $l->[0] cmp (ref $r ? $r->[0] : $r);
                                    $swap ? -$c : $c },
                     '<=>' => sub { 0 },
                     '""' => sub { "never" };
    }
    my ($x, $y) = (bless([ "b" ], 'Local::Str'), bless([ "a" ], 'Local::Str'));
    is((heap_sv_compare($x, $y))[1], 1,
        'string comparison uses the cmp overload');
}

done_testing;
