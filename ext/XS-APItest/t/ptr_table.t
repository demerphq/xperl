#!perl -w
use strict;

use XS::APItest;
use Test::More;

# Some addresses for testing.
my $a = [];
my $h = {};
my $c = sub {};

my $t1 = XS::APItest::PtrTable->new();
isa_ok($t1, 'XS::APItest::PtrTable');
my $t2 = XS::APItest::PtrTable->new();
isa_ok($t2, 'XS::APItest::PtrTable');
cmp_ok($t1, '!=', $t2, 'Not the same object');

undef $t2;

# Still here? :-)
isa_ok($t1, 'XS::APItest::PtrTable');

is($t1->fetch($a), 0, 'Not found');
is($t1->fetch($h), 0, 'Not found');
is($t1->fetch($c), 0, 'Not found');

$t1->store($a, $h);

cmp_ok($t1->fetch($a), '==', $h, 'Found');
is($t1->fetch($h), 0, 'Not found');
is($t1->fetch($c), 0, 'Not found');

$t1->split();

cmp_ok($t1->fetch($a), '==', $h, 'Found');
is($t1->fetch($h), 0, 'Not found');
is($t1->fetch($c), 0, 'Not found');

# A freed table is kept, emptied, for the next one created, so a new
# table must never see an earlier table's entries.
{
    undef $t1;
    my $t3 = XS::APItest::PtrTable->new();
    is($t3->fetch($a), 0, 'A reused table starts empty');

    # Only one table is kept, so a second live table is a fresh one.
    my $t4 = XS::APItest::PtrTable->new();
    $t3->store($a, $h);
    $t4->store($a, $c);
    cmp_ok($t3->fetch($a), '==', $h, 'Two live tables are independent');
    cmp_ok($t4->fetch($a), '==', $c, '... in both directions');
}

# A table holds many entries, and its memory serves the next table.
{
    my @keys = map { [] } 1 .. 20000;
    my $big = XS::APItest::PtrTable->new();

    # Map each key to the next one, so every value is distinct.
    $big->store($keys[$_], $keys[$_ + 1]) for 0 .. $#keys - 1;

    my $wrong = grep { $big->fetch($keys[$_]) != $keys[$_ + 1] } 0 .. $#keys - 1;
    is($wrong, 0, 'Every entry of a large table is found');
    is($big->fetch($keys[-1]), 0, '... and an absent key is not');

    # Reuse the freed table and fill it again.
    undef $big;
    my $again = XS::APItest::PtrTable->new();
    my $stale = grep { $again->fetch($_) } @keys;
    is($stale, 0, 'A reused large table holds none of its old entries');

    $again->store($keys[$_], $keys[0]) for 0 .. 999;
    $wrong = grep { $again->fetch($keys[$_]) != $keys[0] } 0 .. 999;
    is($wrong, 0, '... and stores new ones');
}

# One lookup that fetches or, on a miss, stores.
{
    my $t = XS::APItest::PtrTable->new();

    is($t->fetch_or_store($a, $h), 0, 'fetch_or_store reports a miss');
    cmp_ok($t->fetch($a), '==', $h, '... and stores the new value');

    cmp_ok($t->fetch_or_store($a, $c), '==', $h, 'A hit returns the old value');
    cmp_ok($t->fetch($a), '==', $h, '... and leaves it in place');
}

# Counting and walking the entries.
{
    my $t = XS::APItest::PtrTable->new();

    is($t->count, 0, 'An empty table counts no entries');
    is(scalar(my @none = $t->walk), 0, '... and a walk visits none');

    $t->store($a, $h);
    $t->store($h, $c);
    $t->store($c, $a);
    $t->store($a, $c);
    is($t->count, 3, 'Storing an existing key does not add an entry');

    my %seen = $t->walk;
    is_deeply(\%seen, { 0+$a => 0+$c, 0+$h => 0+$c, 0+$c => 0+$a },
        'A walk visits each entry once, with its value');

    # A visitor may change the values in place.
    $t->point_home;
    my $wrong = grep { $t->fetch($_) != $_ } $a, $h, $c;
    is($wrong, 0, 'Values changed by a visitor are kept');
    is($t->count, 3, '... and the walk adds no entries');
}

done_testing();
