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

=head1 DESCRIPTION

The C<iterator> package provides the lifecycle protocol used by callable
iterators.  An iterator is a blessed code reference, so it remains callable
with the normal Perl syntax.

The constructor marks the code reference as C<RUNNING>.  The iterator body
uses C<__SUB__> to say when it has ended:

    my $it = iterator->new(sub {
        state $i = 0;
        return $items[$i++] if $i < @items;
        __SUB__->set_state(iterator::COMPLETED);
        return;
    });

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

C<step>, C<items> and C<result> take an iterator forward one call at a time.
See L<perliterator/STEPPING>.

The C<generator> package is a specialized iterator.  Its continuation and
state behavior are documented separately.

The usual spelling for the current callable is C<__SUB__>.  Its fully
qualified spelling, C<CORE::__SUB__>, is also available when the unqualified
keyword is not enabled.

The constructor refuses a code reference which is already an iterator or a
generator.  Either has a lifecycle of its own, and a second one laid over it
would not be kept up to date.

=cut
