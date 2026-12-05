#!perl

# Behaviour XPerl::Heapify adds to Algorithm::Heapify::XS: the array guards,
# structured errors, and recovery from a comparison that dies.

use v5.40;

use Test::More;
use Tie::Array;
use XPerl::Heapify ':all';

sub error_has ($code, $diagnostic, $name) {
    my $ok = eval { $code->(); 1 };
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$ok && ref $error && $error->has_diagnostic($diagnostic), $name)
        or diag("got: " . ($ok ? 'no exception' : $error));
}

{
    is(heap_parent_idx(0), undef, 'the root has no parent');
    is(heap_parent_idx(5), 2, 'parent index');
    is(heap_left_child_idx(2), 5, 'left child index');
    is(heap_right_child_idx(2), 6, 'right child index');

    error_has(sub { heap_parent_idx(-1) }, 'ERROR_HEAP_INDEX_NEGATIVE',
        'a negative parent index dies');
    error_has(sub { heap_left_child_idx(-3) }, 'ERROR_HEAP_INDEX_NEGATIVE',
        'a negative child index dies');
    my $error = eval { heap_right_child_idx(-7); 1 } ? '' : "$@";
    like($error, qr/-7/, 'the message shows the index');
}

{
    my @heap = (5, 3, 8, 1);
    min_heapify(@heap);
    is_deeply([ min_heap_adjust_item(@heap, -1) ], [],
        'a negative index to adjust_item does nothing');
    is_deeply([ min_heap_adjust_item(@heap, 4) ], [],
        'an index past the end does nothing');
    is_deeply([ min_heap_shift(@{[]}) ], [], 'shift on an empty array');
    is_deeply([ max_heapify(@{[]}) ], [], 'heapify of an empty array');
}

{
    tie my @tied, 'Tie::StdArray';
    @tied = (3, 1, 2);
    error_has(sub { min_heapify(@tied) }, 'ERROR_HEAP_ARRAY_TIED',
        'a tied array is refused');
    error_has(sub { min_heap_push(@tied, 0) }, 'ERROR_HEAP_ARRAY_TIED',
        'push onto a tied array is refused');
    is(scalar @tied, 3, '... and the tied array is unchanged');

    my @ro = (3, 1, 2);
    Internals::SvREADONLY(@ro, 1);
    ok(!eval { min_heapify(@ro); 1 }, 'a read-only array is refused');
    like($@, qr/read-only/, '... with the usual message');
}

{
    # Sparse arrays have NULL slots, which compare as undef.
    my @sparse;
    $sparse[3] = 2;
    $sparse[5] = 1;
    no warnings 'uninitialized';
    min_heapify(@sparse);
    my @got;
    push @got, min_heap_shift(@sparse) while @sparse;
    is_deeply([ grep { defined } @got ], [ 1, 2 ], 'a sparse array drains');
    is(scalar @got, 6, '... with every slot');
}

{
    # The array is read-only while the comparison runs.
    my @heap;
    package Local::Meddler {
        use overload '<=>' => sub { push @heap, 0; 0 }, fallback => 1;
    }
    @heap = map { bless [ $_ ], 'Local::Meddler' } 1 .. 4;
    ok(!eval { max_heapify(@heap); 1 }, 'changing the array from a comparison dies');
    like($@, qr/read-only/, '... as a read-only modification');
    is(scalar @heap, 4, '... and the array keeps its elements');
    push @heap, 1;
    is(scalar @heap, 5, 'the array is writable again afterwards');
}

{
    # A comparison that dies part way leaves every element in the array.
    my $calls = 0;
    my $die_at = 0;
    package Local::Fragile {
        use overload
            '<=>' => sub ($l, $r, $swap) {
                die "comparison died\n" if $die_at && ++$calls == $die_at;
                my $c = $l->[0] <=> (ref $r ? $r->[0] : $r);
                $swap ? -$c : $c;
            },
            fallback => 1;
    }

    my @values = map { ($_ * 7) % 31 } 1 .. 30;
    for my $n (1 .. 60) {
        my @heap = map { bless [ $_ ], 'Local::Fragile' } @values;
        min_heapify(@heap);

        ($die_at, $calls) = ($n, 0);
        my $ok = eval {
            min_heap_push(@heap, bless [ -1 ], 'Local::Fragile');
            min_heap_shift(@heap) for 1 .. 3;
            $heap[4][0] = 100;
            min_heap_adjust_item(@heap, 4);
            1;
        };
        $die_at = 0;

        my $have = scalar @heap;
        min_heapify(@heap);
        my @got;
        push @got, min_heap_shift(@heap)->[0] while @heap;
        is(scalar @got, $have, "die at $n: no element is lost");
        is_deeply(\@got, [ sort { $a <=> $b } @got ], "die at $n: order restored");
    }
}

done_testing;
