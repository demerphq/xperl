package iterator;

use v5.40;

sub RUNNING   () { 1 }
sub COMPLETED () { 2 }
sub FAILED    () { 3 }

# Makes the adapter for a source, which iter() draws its items through. The
# core runs the source itself (iter_direct_pull in run.c) and keeps what it
# needs on the adapter, including the flag returned here, which it sets once
# the source has ended.
#
# It only calls the adapter for a source which is not a reference at all, to
# have strict refuse it. A loop over iter() compares its stop value as of
# this sub, whose pragmas are the ones that apply.
sub _iter {
    my ($source) = @_;
    my $done;

    return (iterator->new(sub { $source->() }), \$done);
}

1;

=head1 NAME

iterator - lifecycle protocol for callable iterators

=head1 SYNOPSIS

    use v5.40;
    use iterator;
    use builtin 'iter';
    no warnings 'experimental::builtin';

    my @items = qw(red green blue);
    my $it = iterator->new(sub {
        state $i = 0;
        return $items[$i++] if $i < @items;
        __SUB__->set_state(iterator::COMPLETED);
        return;
    });

    for my $item (iter($it)) { say $item }

=head1 DESCRIPTION

The C<iterator> package provides the lifecycle protocol used by callable
iterators.  An iterator is a blessed code reference, so it remains callable
with the normal Perl syntax.  L<perliterator> is the guide to writing and
using them.

The constructor marks the code reference as C<RUNNING>.  The iterator body
uses C<__SUB__> to say when it has ended, as in the example above.

The call which marks the iterator C<COMPLETED> gives no item. Anything that
call returns is the iterator's result, as what a generator returns is its
own. The state is all that says whether the sequence has ended, so an empty
return is not, by itself, evidence of that.

An iterator is expected to maintain this state accurately.  In particular, it
must mark itself C<COMPLETED> when it has no more items to produce.  This is
what allows callers to distinguish an ordinary empty return from the end of a
sequence.  When its body dies inside C<iter> or C<step>, it is marked
C<FAILED>.  Perl does not see a direct call, after which the iterator or its
caller decides whether that is the appropriate state.

The C<generator> class is a subclass.  Perl manages the state of a
generator.  See L<perlgenerator>.

The usual spelling for the current callable is C<__SUB__>.  Its fully
qualified spelling, C<CORE::__SUB__>, is also available when the unqualified
keyword is not enabled.

The constructor refuses a code reference which is already an iterator or a
generator.  Either has a lifecycle of its own, and a second one laid over it
would not be kept up to date.

This class is experimental and may change in a future release.

=head1 CONSTANTS

C<iterator::RUNNING>, C<iterator::COMPLETED> and C<iterator::FAILED> are the
states an iterator can be in.  They are defined once the module is loaded.

=head1 METHODS

=over 4

=item iterator->new($code)

Makes an iterator of a code reference and returns it.

=item $it->step(@args)

Calls the iterator with C<@args> for its next items.  Returns true, or false
if that call ended it.  Dies if it has failed.  See
L<perliterator/STEPPING>.

=item $it->items

What the last C<step> produced.  Gives the first item in scalar context.

=item $it->result

What the call which completed the iterator returned, or nothing if it has
not completed.  See L<perliterator/THE RESULT>.

=item $it->set_state($state)

Sets the state.  It is an error to set that of a generator.

=item $it->running

=item $it->completed

=item $it->failed

=item $it->exhausted

=item $it->finished

These ask about the state.  An iterator is exhausted when it has completed
or failed.  C<finished> is another name for C<exhausted>, shared with
L<XPerl::Task>.  They can also be called as functions, such as
C<iterator::running($it)>, which return C<undef> for something that is not
an iterator.

=item $it->ITER

Returns the iterator itself.  L<C<iter>|builtin/iter> calls the method of
this name on other objects.

=back

=head1 SEE ALSO

L<perliterator>, L<perlgenerator>, L<generator>, L<builtin/iter>

=cut
