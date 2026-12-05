#!perl

use v5.40;

use Test::More;
use Scalar::Util qw(weaken);
use XPerl::Heap;

# Run code that should die, and return its exception object.
sub dies :prototype(&) ($code) {
    return eval { $code->(); 1 } ? undef : (${^ERROR_OBJ} // $@);
}

sub dies_with ($code, $diagnostic, $name) {
    my $error = &dies($code);
    ok($error && ref $error && $error->has_diagnostic($diagnostic), $name)
        or diag("got: " . ($error // 'no exception'));
}

sub drain ($heap) {
    my @got;
    while ($heap->size) {
        my ($key, $value) = $heap->pop;
        push @got, [ $key, $value ];
    }
    return @got;
}

sub drain_values ($heap) {
    return map { $_->[1] } drain($heap);
}

# Basic operation.

{
    my $heap = XPerl::Heap->new;
    is($heap->size, 0, 'a new heap is empty');
    is_deeply([ $heap->peek ], [], 'peek on an empty heap is the empty list');
    is_deeply([ $heap->pop ], [], 'pop on an empty heap is the empty list');
    is(scalar $heap->pop, undef, 'scalar pop on an empty heap is undef');

    my @keys = (5, 3, 9, 1, 7, 3.5, -2, 0, 1e9, -1e-9);
    $heap->insert($_, "v$_") for @keys;
    is($heap->size, scalar @keys, 'size counts the entries');

    my ($key, $value) = $heap->peek;
    is($key, -2, 'peek returns the smallest key');
    is($value, 'v-2', '... and its value');
    is(scalar $heap->peek, 'v-2', 'scalar peek returns the value');
    is($heap->size, scalar @keys, 'peek does not remove');

    is_deeply([ map { $_->[0] } drain($heap) ], [ sort { $a <=> $b } @keys ],
        'numeric keys come out smallest first');

    $heap->insert(1);
    is_deeply([ $heap->pop ], [ 1, undef ], 'the value defaults to undef');
}

{
    my $heap = XPerl::Heap->new(order => 'max');
    $heap->insert($_, $_) for 4, 10, 2, 8;
    is_deeply([ drain_values($heap) ], [ 10, 8, 4, 2 ],
        'order => max puts the largest first');
}

{
    my $heap = XPerl::Heap->new(keys => 'str');
    $heap->insert($_, $_) for qw(b 10 a 9 B);
    is_deeply([ drain_values($heap) ], [ sort qw(b 10 a 9 B) ],
        'string keys use string order');

    $heap = XPerl::Heap->new(keys => 'str', order => 'max');
    $heap->insert($_, $_) for qw(b 10 a 9 B);
    is_deeply([ drain_values($heap) ], [ reverse sort qw(b 10 a 9 B) ],
        'string keys in max order');

    $heap = XPerl::Heap->new(keys => 'str');
    $heap->insert("\x{100}", 1);
    $heap->insert("\xff", 2);
    is_deeply([ drain_values($heap) ], [ 2, 1 ], 'string keys compare by code point');
}

{
    my $heap = XPerl::Heap->new(cmp => sub { $a->{at} <=> $b->{at} });
    $heap->insert({ at => $_ }, $_) for 3, 1, 2;
    is_deeply([ drain_values($heap) ], [ 1, 2, 3 ], 'cmp sub using $a and $b');

    $heap = XPerl::Heap->new(cmp => sub ($x, $y) { length $x <=> length $y });
    $heap->insert($_, $_) for qw(ccc a bb);
    is_deeply([ drain_values($heap) ], [ qw(a bb ccc) ], 'cmp sub with a signature');

    $heap = XPerl::Heap->new(cmp => sub { $a <=> $b }, order => 'max');
    $heap->insert($_, $_) for 3, 1, 2;
    is_deeply([ drain_values($heap) ], [ 3, 2, 1 ], 'order => max reverses a cmp sub');

    my $outer = 'untouched';
    {
        local our ($a, $b) = ('outer a', 'outer b');
        $heap = XPerl::Heap->new(cmp => sub { $a <=> $b });
        $heap->insert($_) for 1 .. 5;
        is($a, 'outer a', '$a is restored after a heap operation');
        is($b, 'outer b', '$b is restored after a heap operation');
    }
}

{
    my $heap = XPerl::Heap->new;
    my $h = $heap->insert(1.5, 'x');
    is($h->key, 1.5, 'numeric keys keep fractions');
    { no warnings 'numeric'; $heap->insert('12abc') }
    is(($heap->pop)[0], 1.5, 'keys are numified');
}

# Stability: equal keys come out in insertion order, in every mode.

for my $case (
    [ 'num min', [], 1, 2 ],
    [ 'num max', [ order => 'max' ], 2, 1 ],
    [ 'str min', [ keys => 'str' ], 'a', 'b' ],
    [ 'str max', [ keys => 'str', order => 'max' ], 'b', 'a' ],
    [ 'cmp min', [ cmp => sub { $a <=> $b } ], 1, 2 ],
    [ 'cmp max', [ cmp => sub { $a <=> $b }, order => 'max' ], 2, 1 ],
) {
    my ($name, $opts, $first, $second) = @$case;
    my $heap = XPerl::Heap->new(@$opts);
    my (@first, @second);

    for my $i (1 .. 40) {
        my $key = $i % 3 ? $first : $second;
        $heap->insert($key, $i);
        push @{ $key eq $first ? \@first : \@second }, $i;
    }

    is_deeply([ drain_values($heap) ], [ @first, @second ],
        "$name: equal keys come out in insertion order");
}

# Handles.

{
    my $heap = XPerl::Heap->new;
    my $h = $heap->insert(3, 'three');
    isa_ok($h, 'XPerl::Heap::Handle');
    ok($h->active, 'a new handle is active');
    is($h->key, 3, 'handle key');
    is($h->value, 'three', 'handle value');

    $heap->pop;
    ok(!$h->active, 'a popped handle is inactive');
    is($h->key, 3, 'its key is still readable');
    is($h->value, 'three', 'its value is still readable');

    dies_with(sub { $heap->remove($h) }, 'ERROR_HEAP_HANDLE_INACTIVE',
        'remove through an inactive handle dies');
    dies_with(sub { $heap->rekey($h, 1) }, 'ERROR_HEAP_HANDLE_INACTIVE',
        'rekey through an inactive handle dies');

    my $other = XPerl::Heap->new;
    my $foreign = $other->insert(1);
    dies_with(sub { $heap->remove($foreign) }, 'ERROR_HEAP_HANDLE_FOREIGN',
        'a handle from another heap is refused');
    ok($foreign->active, '... and stays active');

    my $r = $heap->insert(4, 'four');
    my ($key, $value) = $heap->remove($r);
    is_deeply([ $key, $value ], [ 4, 'four' ], 'remove returns the key and value');
    ok(!$r->active, 'a removed handle is inactive');
    is($heap->size, 0, 'remove takes the entry out');

    $r = $heap->insert(5, 'five');
    is(scalar $heap->remove($r), 'five', 'scalar remove returns the value');
}

{
    my $heap = XPerl::Heap->new;
    my $h = $heap->insert(1, 'one');
    weaken(my $weak = $heap);
    undef $heap;
    ok(!defined $weak, 'a handle does not keep its heap alive');
    ok(!$h->active, 'a handle to a freed heap is inactive');
    is($h->value, 'one', '... and keeps its value');
}

# remove and rekey at every position, checked against sort.

{
    my @keys = (8, 3, 3, 12, 0, 7, 7, 7, 15, -1, 4, 9, 3, 11);

    for my $i (0 .. $#keys) {
        my $heap = XPerl::Heap->new;
        my @handles = map { $heap->insert($keys[$_], $_) } 0 .. $#keys;

        $heap->remove($handles[$i]);
        my @want = map { $_->[1] }
                   sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] }
                   map { [ $keys[$_], $_ ] } grep { $_ != $i } 0 .. $#keys;
        is_deeply([ drain_values($heap) ], \@want, "remove entry $i");

        for my $new (-5, $keys[$i], 6, 100) {
            $heap = XPerl::Heap->new;
            @handles = map { $heap->insert($keys[$_], $_) } 0 .. $#keys;

            $heap->rekey($handles[$i], $new);
            is($handles[$i]->key, $new, "rekey entry $i to $new updates the handle");

            my @k = @keys;
            $k[$i] = $new;
            @want = map { $_->[1] }
                    sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] }
                    map { [ $k[$_], $_ ] } 0 .. $#k;
            is_deeply([ drain_values($heap) ], \@want, "rekey entry $i to $new");
        }
    }
}

# Errors.

{
    my $heap = XPerl::Heap->new;
    dies_with(sub { $heap->insert("NaN" + 0, 1) }, 'ERROR_HEAP_KEY_NAN',
        'a NaN key is refused');
    is($heap->size, 0, '... and nothing is inserted');

    my $h = $heap->insert(1);
    dies_with(sub { $heap->rekey($h, 9**9**9 - 9**9**9) }, 'ERROR_HEAP_KEY_NAN',
        'rekey to NaN is refused');
    is($h->key, 1, '... and the key is unchanged');

    dies_with(sub { XPerl::Heap->new('order') }, 'ERROR_HEAP_OPTIONS_ODD',
        'an odd option list dies');
    dies_with(sub { XPerl::Heap->new(colour => 'red') }, 'ERROR_HEAP_OPTION_UNKNOWN',
        'an unknown option dies');
    dies_with(sub { XPerl::Heap->new(order => 'up') }, 'ERROR_HEAP_OPTION_VALUE',
        'a bad order dies');
    dies_with(sub { XPerl::Heap->new(keys => 'int') }, 'ERROR_HEAP_OPTION_VALUE',
        'a bad keys value dies');
    dies_with(sub { XPerl::Heap->new(cmp => 'foo') }, 'ERROR_HEAP_OPTION_VALUE',
        'a cmp that is not code dies');
    dies_with(sub { XPerl::Heap->new(cmp => sub { 0 }, keys => 'str') },
        'ERROR_HEAP_OPTION_CONFLICT', 'cmp and keys conflict');
    dies_with(sub { XPerl::Heap->new(keys => 'str', cmp => sub { 0 }) },
        'ERROR_HEAP_OPTION_CONFLICT', 'keys and cmp conflict');

    dies_with(sub { XPerl::Heap::pop('XPerl::Heap') }, 'ERROR_HEAP_OBJECT_INVALID',
        'a method on a non-object dies');
    dies_with(sub { XPerl::Heap::Handle::key($heap) }, 'ERROR_HEAP_OBJECT_INVALID',
        'a handle method on a heap dies');

    my $error = dies { XPerl::Heap->new(colour => 'red') };
    like("$error", qr/colour/, 'the message names the unknown option');
}

# A comparison that dies leaves the heap usable and loses nothing.

my ($die_at, $calls) = (0, 0);

for my $mode (q(cmp), q(str)) {

    package Local::Key {
        use overload
            'cmp' => sub ($l, $r, $swap) {
                die "comparison died\n" if $die_at && ++$calls == $die_at;
                my $c = $l->[0] <=> $r->[0];
                $swap ? -$c : $c;
            },
            '""' => sub { $_[0][0] },
            '0+' => sub { $_[0][0] },
            fallback => 1;
    }

    my @opts = $mode eq 'cmp'
        ? (cmp => sub { die "comparison died\n" if $die_at && ++$calls == $die_at;
                        $a <=> $b })
        : (keys => 'str');
    my $key = $mode eq 'cmp' ? sub { $_[0] } : sub { bless [ $_[0] ], 'Local::Key' };

    for my $n (1 .. 30) {
        my $heap = XPerl::Heap->new(@opts);
        my @keys = map { ($_ * 7) % 23 } 1 .. 20;
        my @handles = map { $heap->insert($key->($keys[$_]), $_) } 0 .. $#keys;

        ($die_at, $calls) = ($n, 0);
        my $ok = eval {
            $heap->insert($key->(-1), 'new');
            $heap->pop;
            $heap->rekey($handles[10], $key->(30));
            $heap->remove($handles[5]);
            $heap->pop;
            1;
        };
        $die_at = 0;

        if (!$ok) {
            is($@, "comparison died\n", "$mode: comparison $n died");
        }

        my $size = $heap->size;
        my @got = drain($heap);
        is(scalar @got, $size, "$mode: die at $n leaves a consistent size");
        is_deeply([ map { 0 + $_->[0] } @got ],
                  [ sort { $a <=> $b } map { 0 + $_->[0] } @got ],
                  "$mode: die at $n then drain is ordered");

        my %seen;
        $seen{$_->[1]}++ for @got;
        ok(!grep({ $_ > 1 } values %seen), "$mode: die at $n duplicates nothing");
        ok(!grep({ $_->active } @handles), "$mode: die at $n leaves no stray handles");
    }
}

# A comparison that dies during insert() leaves the caller without a
# handle, so the new entry must not stay in the heap.

{
    package Local::Freed {
        sub new ($class, $flag) { bless [ $flag ], $class }
        sub DESTROY ($self) { ${ $self->[0] }++ }
    }

    my $die_at = 0;
    my $calls = 0;
    my $heap = XPerl::Heap->new(cmp => sub {
        die "comparison died\n" if $die_at && ++$calls == $die_at;
        $a <=> $b;
    });
    my @handles = map { $heap->insert($_ * 2, $_) } 1 .. 15;

    for my $n (1 .. 4) {
        my $freed = 0;
        ($die_at, $calls) = ($n, 0);
        my $ok = eval { $heap->insert(-1, Local::Freed->new(\$freed)); 1 };
        $die_at = 0;
        ok(!$ok, "insert dies at comparison $n");
        is($heap->size, 15, "... and its entry is taken back out");
        is($freed, 1, "... and its value is freed");
    }
    is_deeply([ map { $_->[1] } drain($heap) ], [ 1 .. 15 ],
        'the remaining entries drain in order');
    ok(!grep({ $_->active } @handles), 'and all their handles are inactive');
}

# A comparison must not change its own heap.

{
    my $heap;
    my $seen_size;
    my $armed = 1;
    $heap = XPerl::Heap->new(cmp => sub {
        $seen_size = $heap->size;
        $heap->insert(0) if $armed && ($a == 99 || $b == 99);
        $a <=> $b;
    });
    $heap->insert($_) for 1 .. 3;
    is($seen_size, 3, 'a comparison can read the size');

    dies_with(sub { $heap->insert(99) }, 'ERROR_HEAP_BUSY',
        'a comparison that changes its heap dies');
    $armed = 0;
    is($heap->size, 3, 'the failed outer insert is taken back out');
    is_deeply([ map { $_->[0] } drain($heap) ], [ 1, 2, 3 ],
        'the heap is intact afterwards');

    my $other = XPerl::Heap->new(cmp => sub { $a <=> $b });
    $heap = XPerl::Heap->new(cmp => sub { $other->insert($a); $a <=> $b });
    $heap->insert($_) for 1 .. 3;
    ok($other->size > 0, 'a comparison can change a different heap');
    undef $heap;
}

{
    # Dropping the last reference to the heap inside a comparison frees it
    # only when the operation ends.
    my $heap;
    my $drop = 0;
    $heap = XPerl::Heap->new(cmp => sub { undef $heap if $drop; $a <=> $b });
    my $first = $heap->insert(1);
    $drop = 1;
    my $h = $heap->insert(2);
    ok(!defined $heap, q(the comparison dropped the reference));
    ok(!$h->active, q(the heap was freed after the operation));
    is($h->value, undef, q(the new entry survives in its handle));
    ok(!$first->active, q(other handles see the heap gone));
}

# Values and keys are released.

{
    my $destroyed = 0;
    package Local::Counted {
        sub new ($class, $n) { bless [ $n ], $class }
        sub DESTROY { $destroyed++ }
    }

    {
        my $heap = XPerl::Heap->new;
        my @h = map { $heap->insert($_, Local::Counted->new($_)) } 1 .. 10;
        $heap->pop for 1 .. 3;
        $heap->remove($h[5]);
    }
    is($destroyed, 10, 'values are freed with the heap and handles');

    $destroyed = 0;
    {
        my $heap = XPerl::Heap->new(cmp => sub { $a->[0] <=> $b->[0] });
        $heap->insert(Local::Counted->new($_), Local::Counted->new($_)) for 1 .. 10;
        my $h = $heap->insert(Local::Counted->new(0));
        $heap->rekey($h, Local::Counted->new(20));
        $heap->pop for 1 .. 4;
    }
    is($destroyed, 22, 'keys and values are freed in cmp mode');
}

# Large randomized cross-check against a sorted model.

for my $mode ('num', 'str', 'cmp', 'num max') {
    my @opts = $mode eq 'num'     ? ()
             : $mode eq 'str'     ? (keys => 'str')
             : $mode eq 'cmp'     ? (cmp => sub { $a <=> $b })
             :                      (order => 'max');
    my $max = $mode eq 'num max';
    my $heap = XPerl::Heap->new(@opts);

    my $seq = 0;
    my %live;           # seq => [ key, seq, handle ]
    my $model_cmp = $mode eq 'str'
        ? sub { $_[0][0] cmp $_[1][0] || $_[0][1] <=> $_[1][1] }
        : $max
        ? sub { $_[1][0] <=> $_[0][0] || $_[0][1] <=> $_[1][1] }
        : sub { $_[0][0] <=> $_[1][0] || $_[0][1] <=> $_[1][1] };
    my $first = sub {
        my ($best) = sort { $model_cmp->($a, $b) } values %live;
        return $best;
    };

    srand(42);
    my $bad = 0;
    for my $step (1 .. 3000) {
        my $op = rand;
        my $key = int(rand(50));

        if ($op < 0.45 || !%live) {
            my $h = $heap->insert($key, $seq);
            $live{$seq} = [ $key, $seq, $h ];
            $seq++;
        }
        elsif ($op < 0.70) {
            my $want = $first->();
            my ($k, $v) = $heap->pop;
            $bad++ unless $v == $want->[1] && $k == $want->[0];
            delete $live{$v};
        }
        elsif ($op < 0.85) {
            my @seqs = keys %live;
            my $victim = $live{ $seqs[ rand @seqs ] };
            my ($k, $v) = $heap->remove($victim->[2]);
            $bad++ unless $v == $victim->[1];
            delete $live{$v};
        }
        else {
            my @seqs = keys %live;
            my $victim = $live{ $seqs[ rand @seqs ] };
            $heap->rekey($victim->[2], $key);
            $victim->[0] = $key;
        }

        $bad++ unless $heap->size == keys %live;
    }

    my @want = map { $_->[1] } sort { $model_cmp->($a, $b) } values %live;
    is($bad, 0, "$mode: random operations match the model");
    is_deeply([ drain_values($heap) ], \@want, "$mode: final drain matches the model");
}

done_testing;
