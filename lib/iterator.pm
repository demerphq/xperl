package iterator;

use v5.40;
no warnings 'experimental::equ';

use producer ();

# A private request that asks the closure for its next item without taking
# it. The methods below are its only users, so the closure stays the sole
# owner of its buffer.
my $PEEK = \my $peek_request;

# The Perl side of taking an item. Loops, map and grep pull in C instead
# (S_iter_pull in run.c), except in a task, where the pull has to be a Perl
# call so that the source can await. Both work on the buffer passed here.
# A producer owns its buffer, so a loop that stops early leaves the rest of
# a batch for whichever iterator comes next.
#
# Only producers have lifecycle state, which alone says when they end. Any
# other callable gives one item per call until it returns the stop value or,
# without a stop value, gives a batch per call until it returns none.
sub _iter {
    my ($source, $items, $stop) = @_;
    my $has_stop = @_ == 3;
    my $native = defined producer::state($source);

    require builtin;
    my $call_method = defined(builtin::blessed($source))
                      && UNIVERSAL::can($source, 'CALL');

    my $iterator = producer->new(sub {
        my $peeking = @_ && ref $_[0] && $_[0] == $PEEK;

        # The producer and overloaded comparison can call this iterator
        # again. If that call completes it, the outer call must stop too.
        while (producer::state(__SUB__) == producer::RUNNING && !@$items) {
            if ($native) {
                last if producer::state($source) != producer::RUNNING;
                push @$items, $call_method ? $source->CALL() : $source->();
            }
            elsif ($has_stop) {
                push @$items,
                    scalar($call_method ? $source->CALL() : $source->());
            }
            else {
                my @batch = $call_method ? $source->CALL() : $source->();
                last unless @batch;
                push @$items, @batch;
            }
        }
        return if producer::state(__SUB__) != producer::RUNNING;

        if (!@$items) {
            producer::set_state(__SUB__, producer::COMPLETED);
            return;
        }

        my $value = $peeking ? $items->[0] : shift @$items;

        if ($has_stop) {
            my $is_stop = $value equ $stop;
            return if producer::state(__SUB__) != producer::RUNNING;

            # The stop value is consumed, even by a peek.
            if ($is_stop) {
                shift @$items if $peeking;
                producer::set_state(__SUB__, producer::COMPLETED);
                return;
            }
        }
        return $value if $peeking;

        producer::set_state(__SUB__, producer::COMPLETED)
            if $native && !@$items
            && producer::state($source) != producer::RUNNING;
        return $value;
    });
    return bless $iterator, __PACKAGE__;
}

sub more ($self) {
    my @next = $self->($PEEK);
    return !!@next;
}

sub peek ($self) {
    my @next = $self->($PEEK);
    return @next ? $next[0] : ();
}

sub skip ($self, $count = 1) {
    my $skipped = 0;
    while ($skipped < $count && $self->more) {
        $self->();
        $skipped++;
    }
    return $skipped;
}

1;

=head1 NAME

iterator - one item at a time from a producer

=head1 SYNOPSIS

    use builtin 'iter';

    my $it = iter($producer);
    while ($it->more) {
        my $item = $it->();
        ...
    }

    my $next = $it->peek;
    $it->skip(10);

=head1 DESCRIPTION

L<builtin/iter> returns an iterator when it is called in scalar context.
The iterator hands out the items of its source one at a time.  A source
that returns several values from one call, such as a generator that
yields a list, is split into its items, and those not handed out yet are
kept for the next iterator over the same L<producer>.

Calling the iterator, C<< $it->() >>, takes the next item.  At the end it
returns the empty list.  Since C<undef> can be an item, use C<more> to
decide whether to take another.

Calling C<iter> on an iterator returns the same iterator.

=head1 METHODS

=over

=item more

True if another item is available.  It may have to call the source to
find out, but it keeps the item it obtained for the next call.

=item peek

Returns the next item without taking it, or the empty list at the end.

=item skip

=item skip COUNT

Takes and discards up to COUNT items, one by default.  Returns the number
of items skipped, which is less than COUNT only at the end.

=back

An iterator is not a L<producer>.  See L<perliterator> for how the two
relate.

=cut
