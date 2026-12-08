#!perl
#
# Tests for the integer hash table in inthash.h, driven through
# XS::APItest::inthash. A Perl hash models the expected contents, and
# inthash_check verifies the probe invariants of the slot array.

use strict;
use warnings;

use Test::More;
use XS::APItest;

# The XS functions live in this package.
package XS::APItest::inthash;

use Test::More;

sub is_consistent { !defined inthash_check() }

sub contents_ok {
    my ($model, $name) = @_;
    my $problem = inthash_check();
    is($problem, undef, "$name: slot array is consistent");
    is(inthash_count(), scalar(keys %$model), "$name: count");

    my $bad = 0;
    for my $key (keys %$model) {
        my @got = inthash_fetch($key);
        $bad++ unless @got == 1 && $got[0] == $model->{$key};
    }
    is($bad, 0, "$name: every key fetches its value");

    my @walked = sort { $a <=> $b } inthash_walk(0);
    is_deeply(\@walked, [sort { $a <=> $b } keys %$model],
              "$name: iteration visits each key once");
}

# Basic operations, including key 0, an ordinary key.
inthash_reset(0);
is(inthash_slots(), 0, 'a new table has no index');
is_deeply([inthash_fetch(5)], [], 'a missing key fetches nothing');
inthash_store(5, 50);
inthash_store(0, 7);
inthash_store(5, 51);
is_deeply([inthash_fetch(5)], [51], 'storing an existing key replaces its value');
is_deeply([inthash_fetch(0)], [7], 'key 0 can be stored');
is(inthash_count(), 2, 'key 0 is counted');
is_deeply([sort { $a <=> $b } inthash_walk(0)], [0, 5], 'iteration includes key 0');
is_deeply([inthash_delete(0)], [7], 'deleting key 0 returns its value');
is_deeply([inthash_delete(0)], [], 'a deleted key 0 is gone');
is_deeply([inthash_delete(5)], [51], 'deleting a key returns its value');
is(inthash_count(), 0, 'the table is empty');

# Growth from a small table, with address-like keys that share low bits.
{
    my %model;
    inthash_reset(0);
    for my $i (1 .. 1000) {
        my $key = 0x7f00_0000 + $i * 48;
        inthash_store($key, $i);
        $model{$key} = $i;
    }
    contents_ok(\%model, 'growth with address-like keys');
    cmp_ok(inthash_slots(), '>=', 1000 * 4 / 3, 'the table grew within its load limit');
}

# A size hint reserves room that the first store allocates, so the
# constructor makes no allocation it could leak.
inthash_reset(100);
is(inthash_slots(), 0, 'a sized table allocates nothing before its first store');
inthash_store(1, 1);
my $slots = inthash_slots();
cmp_ok($slots, '>=', 100 * 4 / 3, 'the first store allocates the reserved index');
inthash_store($_, $_) for 2 .. 100;
is(inthash_slots(), $slots, 'a size hint avoids growth');
contents_ok({ map { ($_ => $_) } 1 .. 100 }, 'a sized table holds its reservation');
inthash_reset(2);
inthash_store($_, $_) for 1 .. 2;
is(inthash_slots(), 0, q{a small reservation still scans});
inthash_reset(3);
inthash_store(1, 1);
cmp_ok(inthash_slots(), q{>=}, 64, q{a reservation past the scan limit indexes});

# Random stores and deletes. Deletion shifts later entries back over the
# hole, and a table used this way must stay consistent and keep its size.
{
    srand(20261208);
    my (%model, $wrong);
    $wrong = 0;
    inthash_reset(0);
    my @pool = map { int(rand(2**31)) * 8 } 1 .. 300;
    push @pool, 0;
    for my $round (1 .. 20_000) {
        my $key = $pool[rand @pool];
        if (rand() < 0.5) {
            inthash_store($key, $round);
            $model{$key} = $round;
        }
        else {
            my @got = inthash_delete($key);
            my @want = exists $model{$key} ? (delete $model{$key}) : ();
            $wrong++ unless "@got" eq "@want";
        }
        unless ($round % 2_000) {
            ok(is_consistent(), "consistent after $round random operations")
                or last;
        }
    }
    is($wrong, 0, "deletes during churn return the stored values");
    contents_ok(\%model, 'random churn');
    cmp_ok(inthash_slots(), '<=', 1024, 'churn over a bounded key set does not keep growing');
}

# Deleting the current entry during iteration visits every other entry
# exactly once, wherever the deletions shift entries.
for my $every (1, 2, 3, 7) {
    my %model;
    inthash_reset(0);
    for my $i (1 .. 500) {
        my $key = $i * 64;
        inthash_store($key, $i);
        $model{$key} = $i;
    }
    inthash_store(0, 0);
    $model{0} = 0;

    my @walked = inthash_walk($every);
    my %seen;
    $seen{$_}++ for @walked;
    is(scalar(grep { $_ != 1 } values %seen), 0,
       "deleting every ${every}th entry: no key visited twice");
    is(scalar(keys %seen), scalar(keys %model),
       "deleting every ${every}th entry: every key visited");

    my $n = 0;
    for my $key (@walked) {
        delete $model{$key} unless ++$n % $every;
    }
    contents_ok(\%model, "after deleting every ${every}th entry");
}

# A small table scans its entries and gains an index when it outgrows
# that. Churn around the boundary must keep both forms consistent.
{
    inthash_reset(0);
    inthash_store($_ * 8, $_) for 1 .. 2;
    is(inthash_slots(), 0, q{two entries need no index});
    ok(is_consistent(), 'a scanned table is consistent');
    inthash_store(24, 3);
    cmp_ok(inthash_slots(), q{>=}, 64, q{a third entry builds an index});
    contents_ok({ map { ($_ * 8 => $_) } 1 .. 3 }, 'after building the index');

    srand(8);
    my (%model, $wrong);
    $wrong = 0;
    inthash_reset(0);
    my @pool = map { $_ * 24 } 1 .. 4;
    for my $round (1 .. 5_000) {
        my $key = $pool[rand @pool];
        if (rand() < 0.5) {
            inthash_store($key, $round);
            $model{$key} = $round;
        }
        else {
            my @got = inthash_delete($key);
            my @want = exists $model{$key} ? (delete $model{$key}) : ();
            $wrong++ unless "@got" eq "@want";
        }
        $wrong++ unless is_consistent();
    }
    is($wrong, 0, 'churn across the scan limit stays consistent');
    contents_ok(\%model, 'after churn across the scan limit');
}

# Find-or-insert adds a key once.
{
    inthash_reset(0);
    ok(inthash_lvalue(40, 4), 'the first lvalue lookup adds the key');
    ok(!inthash_lvalue(40, 5), 'a second lvalue lookup finds it');
    is_deeply([inthash_fetch(40)], [4], 'the value from the first lookup stays');
    ok(inthash_lvalue(0, 1), 'key 0 can be added by lvalue lookup');
    is(inthash_count(), 2, 'both keys are counted');
}

# Clearing a few entries from a large index clears only their slots, and
# a table much larger than its last use gives its memory back.
{
    # A sparse clear empties only the slots in use.
    inthash_reset(2000);
    inthash_store($_ * 8, $_) for 1 .. 10;
    my $slots = inthash_slots();
    inthash_clear();
    is(inthash_slots(), $slots, 'a moderate table keeps its index on clear');
    ok(is_consistent(), 'a sparse clear leaves a consistent index');
    is_deeply([inthash_fetch(16)], [], 'a sparse clear removes the keys');

    inthash_store($_ * 8, $_) for 1 .. 100;
    contents_ok({ map { ($_ * 8 => $_) } 1 .. 100 }, 'refill after a sparse clear');

    # A large index survives a few small uses in a row.
    inthash_reset(100_000);
    inthash_store(8, 1);
    my $big = inthash_slots();
    for (1 .. 7) {
        inthash_store($_ * 8, $_) for 1 .. 100;
        inthash_clear();
    }
    is(inthash_slots(), $big, 'a few small uses keep a large index');

    # A large use in between starts the count again.
    inthash_store($_ * 8, $_) for 1 .. 100_000;
    inthash_clear();
    for (1 .. 7) {
        inthash_store($_ * 8, $_) for 1 .. 100;
        inthash_clear();
    }
    is(inthash_slots(), $big, 'a large use restarts the count');

    # One more small use frees the arrays, and the table works afterwards.
    inthash_store($_ * 8, $_) for 1 .. 100;
    inthash_clear();
    is(inthash_slots(), 0, 'many small uses in a row free a large index');

    inthash_store($_ * 8, $_) for 1 .. 20;
    contents_ok({ map { ($_ * 8 => $_) } 1 .. 20 }, 'refill after freeing');

    # Clears that find the table empty count as small uses too, so a table
    # filled once and afterwards left unused still gives its memory back.
    inthash_reset(0);
    inthash_store($_ * 8, $_) for 1 .. 100_000;
    inthash_clear();
    $slots = inthash_slots();
    inthash_clear() for 1 .. 7;
    is(inthash_slots(), $slots, 'a few empty clears keep a large index');

    inthash_clear();
    is(inthash_slots(), 0, 'many empty clears in a row free a large index');

    # A full clear right after filling keeps the index.
    inthash_reset(0);
    inthash_store($_ * 8, $_) for 1 .. 100_000;
    $slots = inthash_slots();
    inthash_clear();
    is(inthash_slots(), $slots, 'a table cleared after filling it keeps its index');
}

# A probe for a missing key ends at the first empty slot, even when the
# key's tag is the lowest possible one and XORing it with the empty slot
# leaves a value just past the last entry number.
{
    # A table large enough that such a key turns up quickly.
    inthash_reset(0);
    inthash_store($_ * 8, $_) for 1 .. 500;

    my $key = inthash_edge_key();
    ok($key, 'found a missing key with the lowest tag and an empty home slot');

    # Lookups of the missing key stop at its empty home slot.
    is(scalar(() = inthash_fetch($key)), 0,
       'a missing key with the lowest tag is not found');
    is(scalar(() = inthash_delete($key)), 0,
       'a missing key with the lowest tag is not deleted');

    # Once stored, it is found like any other key.
    inthash_store($key, 7);
    is((inthash_fetch($key))[0], 7, 'a key with the lowest tag can be stored');
    ok(is_consistent(), 'the table stays consistent');
}

# Changing the table during a walk, other than by deleting the entry just
# returned, is caught.
{
    inthash_reset(0);
    inthash_store($_ * 8, $_) for 1 .. 20;
    my ($first) = inthash_walk(0);
    my $other = $first == 8 ? 16 : 8;
    ok(!eval { inthash_walk_mutate(1_000_000, 1); 1 }
       && $@ =~ /inthash table changed during iteration/,
       'storing a new key during a walk is caught');
    ok(!eval { inthash_walk_mutate($other, 0); 1 }
       && $@ =~ /inthash table changed during iteration/,
       'deleting another key during a walk is caught');
    ok(eval { inthash_walk_mutate($first, 1); 1 },
       'replacing a value during a walk is allowed');
    inthash_reset(0);
    inthash_store($_ * 8, $_) for 1 .. 2;
    ok(!eval { inthash_walk_clear(); 1 }
       && $@ =~ /inthash table changed during iteration/,
       'clearing a two-entry table during a walk is caught');
}

inthash_store(1, 1);
inthash_clear();
is(inthash_count(), 0, 'clear empties the table');
ok(is_consistent(), 'a cleared table is consistent');

inthash_release();

done_testing();
