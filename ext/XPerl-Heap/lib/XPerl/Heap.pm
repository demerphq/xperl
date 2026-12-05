package XPerl::Heap;

use v5.40;

our $VERSION = '0.01';

require XSLoader;
XSLoader::load('XPerl::Heap', $VERSION);

1;
__END__

=head1 NAME

XPerl::Heap - a priority queue of keyed values with handles

=head1 SYNOPSIS

    use XPerl::Heap;

    my $heap = XPerl::Heap->new;    # numeric keys, smallest first
    my $heap = XPerl::Heap->new(order => 'max', keys => 'str');
    my $heap = XPerl::Heap->new(
        cmp => sub ($x, $y) { $x->{at} <=> $y->{at} });

    my $handle = $heap->insert($key, $value);
    my ($key, $value) = $heap->peek;
    my ($key, $value) = $heap->pop;
    my $count = $heap->size;

    $heap->rekey($handle, $new_key);
    my ($key, $value) = $heap->remove($handle);

    $handle->key; $handle->value; $handle->active;

    while (defined(my $job = $heap->pop)) {
        ...
    }

=head1 DESCRIPTION

An XPerl::Heap holds values ordered by a key. The entry with the first key
in the heap's order can be read in O(1) and removed in O(log n), and an
entry can be inserted in O(log n). Entries with equal keys come out in the
order they were inserted.

C<insert> returns a handle to the new entry. The handle can remove the
entry or change its key in O(log n), wherever the entry has moved to in
the heap. A handle does not keep its heap alive.

The heap algorithms are part of the interpreter. To use them directly on
the elements of a Perl array, see L<XPerl::Heapify>.

=head1 METHODS

=over 4

=item new(%options)

Create an empty heap. The options are:

=over 4

=item order => 'min' | 'max'

Whether the smallest or the largest key comes out first. The default is
C<'min'>.

=item keys => 'num' | 'str'

Whether keys compare as numbers, with C<< <=> >>, or as strings, with
C<cmp>. The default is C<'num'>.

Numeric keys are converted to floating point numbers when they are
inserted, and the heap stores only that number. Comparing them runs no
Perl code. Integers beyond the precision of an NV lose that precision. A
key that is not a number is converted as C<0+> would convert it, and a NaN
key dies.

String keys are copied when they are inserted. Comparisons honour C<cmp>
and string overloading, but not C<use locale>.

=item cmp => sub { ... }

Compare keys with this sub, which is called the way C<sort> calls its
block. The two keys are in C<$a> and C<$b> of the package where the sub
was compiled, and are also passed as arguments. It returns a negative
number, zero or a positive number. With C<< order => 'max' >>, its result
is reversed. Keys are stored as copies of the inserted scalars. This
option cannot be combined with C<keys>.

=back

=item insert($key, $value)

Add an entry and return a handle to it. C<$value> defaults to undef. The
key and value are copied. In void context no handle is made.

=item peek

Return the first entry without removing it. In list context this returns
the key and the value, and in scalar context only the value. An empty heap
returns the empty list, or undef in scalar context.

=item pop

Remove and return the first entry, as C<peek> returns it.

=item size

Return the number of entries in the heap.

=item remove($handle)

Remove the entry the handle refers to and return it, as C<pop> does. The
handle must be active and must belong to this heap.

=item rekey($handle, $new_key)

Change the key of the entry the handle refers to and move it to its new
place in the order. The entry keeps its place among entries with equal
keys according to when it was first inserted.

=back

=head2 Handles

A handle is an XPerl::Heap::Handle object with these methods:

=over 4

=item key

=item value

The entry's current key and value. These remain readable after the entry
has left the heap.

=item active

True while the entry is in a heap. It becomes false once the entry is
popped or removed, or the heap is freed.

=back

=head2 Comparisons that die

String overloading and C<cmp> subs run Perl code, which can die. When a
comparison dies, the exception propagates from the heap method, and no entry
is lost. An entry being popped or removed stays in the heap. An entry being
inserted is taken out again, because its handle never reached the caller.
The heap's order may be broken at that point, so the next operation rebuilds
it first.

A comparison sub must not change the heap it is comparing for. Such a call
dies with C<ERROR_HEAP_BUSY>. It may read the heap's size.

=head2 Threads

A heap and its handles are cloned into a new thread like other data. The
new thread's handles refer to the new thread's copy of the heap.

=head1 DIAGNOSTICS

Errors are thrown as structured exceptions with these diagnostic codes:

=over 4

=item C<ERROR_HEAP_BUSY>

A heap method was called from a comparison that the same heap is running.

=item C<ERROR_HEAP_HANDLE_FOREIGN>

The handle refers to an entry in a different heap.

=item C<ERROR_HEAP_HANDLE_INACTIVE>

The handle's entry has been popped or removed.

=item C<ERROR_HEAP_KEY_NAN>

A numeric heap was given a NaN key.

=item C<ERROR_HEAP_OBJECT_INVALID>

A method was called on something other than a heap or a handle.

=item C<ERROR_HEAP_OPTION_CONFLICT>

C<new> was given both C<cmp> and C<keys>.

=item C<ERROR_HEAP_OPTION_UNKNOWN>

C<new> was given an option it does not know.

=item C<ERROR_HEAP_OPTION_VALUE>

An option to C<new> has a value it does not accept.

=item C<ERROR_HEAP_OPTIONS_ODD>

C<new> was given an odd number of arguments after the class.

=back

=head1 SEE ALSO

L<XPerl::Heapify>, heap functions for plain arrays, which derives from
Yves Orton's CPAN module Algorithm::Heapify::XS.

Perl 5 users can get similar functionality from Algorithm::Heapify::XS
and Array::Heap on CPAN.

=head1 COPYRIGHT AND LICENSE

This module is part of XPerl. You may distribute it under the same terms as
Perl itself.

=cut
