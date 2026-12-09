package iterator;

use v5.40;
no warnings 'experimental::equ';

use producer ();

# A private request that asks the closure for its next item without taking
# it. The methods below are its only users, so the closure stays the sole
# owner of its buffer.
my $PEEK = \my $peek_request;

# Keep a batch's remaining items here, rather than on a consumer's stack.
# A loop which stops early can then resume the same iterator without losing
# the rest of that batch. Only producers have lifecycle state; any other
# callable gives one item per call until it returns the stop value.
sub _iter {
    my ($source, $stop) = @_;
    my $has_stop = @_ == 2;
    my $native = defined producer::state($source);
    my @pending;
    my $done;
    my $checked;    # the first pending item is known not to be the stop

    require builtin;
    my $call_method = defined(builtin::blessed($source))
                      && UNIVERSAL::can($source, 'CALL');

    my $iterator = producer->new(sub {
        my $peeking = @_ && ref $_[0] && $_[0] == $PEEK;
        return if producer::state(__SUB__) != producer::RUNNING;

        # The producer and overloaded comparison can call this iterator
        # again. If that call completes it, the outer call must stop too.
        while (!@pending && !$done) {
            if ($native) {
                my $state = producer::state($source);
                if (!defined($state) || $state != producer::RUNNING) {
                    $done = 1;
                    last;
                }
                my @values = $call_method ? $source->CALL() : $source->();
                return if producer::state(__SUB__) != producer::RUNNING;
                @pending = @values;
                $done = producer::state($source) != producer::RUNNING;
            }
            else {
                my $value = $call_method ? $source->CALL() : $source->();
                return if producer::state(__SUB__) != producer::RUNNING;
                push @pending, $value;
            }
        }

        unless (@pending) {
            producer::set_state(__SUB__, producer::COMPLETED);
            return;
        }

        if ($has_stop && !$checked) {
            my $is_stop = $pending[0] equ $stop;
            return if producer::state(__SUB__) != producer::RUNNING;
            if ($is_stop) {
                @pending = ();
                producer::set_state(__SUB__, producer::COMPLETED);
                return;
            }
            $checked = 1;
        }
        return $pending[0] if $peeking;

        my $value = shift @pending;
        $checked = 0;
        producer::set_state(__SUB__, producer::COMPLETED) if $done && !@pending;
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
yields a list, is split into its items, and the iterator keeps the items
it has not handed out yet.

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
