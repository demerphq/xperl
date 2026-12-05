package XPerl::Heapify;

use v5.40;

our $VERSION = '0.09';

require Exporter;
our @ISA = qw(Exporter);

our %EXPORT_TAGS = (
    all => [
        qw(heap_parent_idx heap_left_child_idx heap_right_child_idx),
        map { ("min_$_", "max_$_", "minstr_$_", "maxstr_$_") }
            qw(heapify heap_shift heap_push heap_adjust_top heap_adjust_item),
    ],
);
our @EXPORT_OK = @{ $EXPORT_TAGS{all} };
our @EXPORT    = ();

for my $prefix (qw(max min maxstr minstr)) {
    $EXPORT_TAGS{$prefix} = [ grep { /^${prefix}_/ } @EXPORT_OK ];
}
$EXPORT_TAGS{idx} = [ grep { /_idx\z/ } @EXPORT_OK ];

require XSLoader;
XSLoader::load('XPerl::Heapify', $VERSION);

1;
__END__

=head1 NAME

XPerl::Heapify - heap primitives for Perl arrays

=head1 SYNOPSIS

    use XPerl::Heapify qw(max_heapify max_heap_shift);

    my @array = (1 .. 10);
    max_heapify(@array);
    while (defined(my $top = max_heap_shift(@array))) {
        print $top;
    }

=head1 DESCRIPTION

A heap is an array treated as a balanced binary tree. Each item obeys an
ordering constraint with its parent and its children, but not with its
siblings. This puts the array into "nearly" sorted order more cheaply than
a sort would.

The tree needs no child pointers. The parent of the item at index I<i> is
at C<int((i-1)/2)>, and its children are at C<2*i+1> and C<2*i+2>.

Heapifying an array takes O(N) comparisons, where a sort takes
O(N log N). Reading the top item is O(1), and removing it or inserting a
new item is O(log N). A program that needs only the top K items of an
array can find them faster than by sorting it, and needs no wrapper
objects to represent the tree.

The heap algorithms are part of the interpreter, and this module applies
them directly to the array's elements.

=head2 Interface

All operations work in place on the array passed as the first argument.
Each requires that the array was first heapified with the matching
C<*_heapify> function. Most return the top of the heap after the
operation. The C<*_heap_shift> functions return the top before removing
it.

Every function comes in four variants. The C<max_> and C<min_> forms
order the items numerically, largest or smallest first. The C<maxstr_>
and C<minstr_> forms order them as strings. To order objects, overload
C<< <=> >> or C<cmp>, or the numeric or string conversion, to give the
ordering you need.

The array must not be tied. It is read-only while an operation runs, so
an overloaded comparison that tries to add or remove array elements dies
instead of corrupting the heap. If a comparison dies part way through an
operation, the array still holds all of its items, but the heap order may
be broken. Call the matching C<*_heapify> function to restore it.

Equal items do not come out in any particular order.

=head2 Exports

Nothing is exported by default. Request functions by name, or use the
C<:all> tag. The C<:max>, C<:min>, C<:maxstr>, C<:minstr> and C<:idx>
tags export the functions with that prefix or suffix.

=head1 FUNCTIONS

=over 4

=item $max = max_heapify(@array)

=item $min = min_heapify(@array)

=item $maxstr = maxstr_heapify(@array)

=item $minstr = minstr_heapify(@array)

Put the array into heap order and return its top item. The other
functions of the same variant require this first.

=item $max = max_heap_shift(@array)

=item $min = min_heap_shift(@array)

=item $maxstr = maxstr_heap_shift(@array)

=item $minstr = minstr_heap_shift(@array)

Remove the top item from a heapified array and return it, keeping the
rest of the array in heap order. An empty array returns the empty list.

=item $max = max_heap_push(@array, $item)

=item $min = min_heap_push(@array, $item)

=item $maxstr = maxstr_heap_push(@array, $item)

=item $minstr = minstr_heap_push(@array, $item)

Add a copy of C<$item> to a heapified array, keeping it in heap order,
and return the new top item.

=item $max = max_heap_adjust_top(@array)

=item $min = min_heap_adjust_top(@array)

=item $maxstr = maxstr_heap_adjust_top(@array)

=item $minstr = minstr_heap_adjust_top(@array)

Restore the heap order after the value of the top item, C<$array[0]>, has
changed, and return the new top item.

=item $max = max_heap_adjust_item(@array, $idx)

=item $min = min_heap_adjust_item(@array, $idx)

=item $maxstr = maxstr_heap_adjust_item(@array, $idx)

=item $minstr = minstr_heap_adjust_item(@array, $idx)

Restore the heap order after the value of the item at C<$idx> has
changed, and return the new top item. C<$idx> defaults to 0. An index
outside the array does nothing and returns the empty list.

=item $idx = heap_parent_idx($idx)

Return the index of the parent of the item at C<$idx>, or undef when
C<$idx> is 0.

=item $idx = heap_left_child_idx($idx)

=item $idx = heap_right_child_idx($idx)

Return the index of the left or right child of the item at C<$idx>.

The three index functions die with an C<ERROR_HEAP_INDEX_NEGATIVE>
diagnostic when C<$idx> is negative.

=back

=head1 DIAGNOSTICS

=over 4

=item C<ERROR_HEAP_ARRAY_TIED>

The array passed to a heap function is tied.

=item C<ERROR_HEAP_INDEX_NEGATIVE>

An index function was given a negative index.

=back

A read-only array dies with the usual "Modification of a read-only value
attempted" error.

=head1 HISTORY

This module is Yves Orton's CPAN distribution Algorithm::Heapify::XS,
renamed and taken into XPerl. It keeps that module's functions and export
tags, but uses the interpreter's heap implementation. It can differ where
that is an improvement. For example, a negative index passed to a
C<*_heap_adjust_item> function is now ignored rather than read from before
the start of the array.

Perl 5 users can get similar functionality from Algorithm::Heapify::XS
and Array::Heap on CPAN.

=head1 SEE ALSO

L<XPerl::Heap>, a priority queue of keyed values with handles for
removing or rekeying entries.

=head1 AUTHOR

Yves Orton

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2018, 2026 by Yves Orton

This software is released under the MIT License:

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the
following conditions:

The above copyright notice and this permission notice shall be included
in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN
NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE
USE OR OTHER DEALINGS IN THE SOFTWARE.

=cut
