package iterator;

use v5.40;
no warnings 'experimental::equ';

sub RUNNING   () { 1 }
sub COMPLETED () { 2 }
sub FAILED    () { 3 }

# The Perl side of taking an item for iter(). Loops, map and grep pull in C
# instead (iter_direct_pull in run.c). Both work on the buffer passed here.
# An iterator owns its buffer, so a loop that stops early leaves the rest of
# a batch for the next iter().
#
# Only iterators have lifecycle state, which alone says when they end. Any
# other callable gives one item per call until it returns the stop value or,
# without a stop value, gives a batch per call until it returns none.
sub _iter {
    my ($source, $items, $stop) = @_;
    my $has_stop = @_ == 3;
    my $native = defined iterator::state($source);
    my $done;

    require builtin;
    my $call_method = defined(builtin::blessed($source))
                      && UNIVERSAL::can($source, 'CALL');

    # A generator says it has ended on the call after its last yield, and
    # what that call gives back is what its body returned. That is the
    # generator's result, for a direct call or a "yield_from" to use, and
    # not one more item. A hand-written iterator has no such call: it marks
    # itself complete as it hands over its last item.
    # What the source is called decides nothing here. A generator can be
    # blessed into another class, and something else into this one. One
    # stepped through a CALL method is whatever that method makes of it.
    my $generator = $native && !$call_method
                    && iterator::_is_generator($source);

    my $adapter = iterator->new(sub {
        return if iterator::state(__SUB__) != RUNNING;

        # The producer and overloaded comparison can call this adapter
        # again. If that call completes it, the outer call must stop too.
        # If it leaves values in the buffer, those come first.
        #
        # This is not written as a loop. A producer which left with next
        # or last would then be steering a loop in here, where it should
        # be told that it has no loop to leave.
      PULL:
        if (!@$items && !$done) {
            if ($native) {
                my $state = iterator::state($source);
                if (!defined($state) || $state != RUNNING) {
                    $done = 1;
                }
                else {
                    my @values = $call_method ? $source->CALL() : $source->();
                    return if iterator::state(__SUB__) != RUNNING;
                    $done = iterator::state($source) != RUNNING;
                    push @$items, @values unless $done && $generator;
                }
            }
            elsif ($has_stop) {
                my $value = $call_method ? $source->CALL() : $source->();
                return if iterator::state(__SUB__) != RUNNING;
                push @$items, $value;
            }
            else {
                my @values = $call_method ? $source->CALL() : $source->();
                return if iterator::state(__SUB__) != RUNNING;
                $done = !@values;
                push @$items, @values;
            }
            goto PULL if !@$items && !$done;
        }

        unless (@$items) {
            iterator::set_state(__SUB__, COMPLETED);
            return;
        }
        my $value = shift @$items;
        my $is_stop = $has_stop && $value equ $stop;
        return if iterator::state(__SUB__) != RUNNING;
        if ($is_stop) {
            iterator::set_state(__SUB__, COMPLETED);
            return;
        }
        iterator::set_state(__SUB__, COMPLETED) if $done && !@$items;
        return $value;
    });

    # The core runs the source itself and keeps to the same rules. It is
    # given the flag, and has the buffer, so that the two stay in step.
    return ($adapter, \$done);
}

1;

=head1 NAME

iterator - lifecycle protocol for callable iterators

=head1 DESCRIPTION

The C<iterator> package provides the lifecycle protocol used by callable
iterators.  An iterator is a blessed code reference, so it remains callable
with the normal Perl syntax.

The constructor marks the code reference as C<RUNNING>.  The iterator body can
    use C<__SUB__> to set its state before returning its final value:

    my $it = iterator->new(sub {
        state $i = 0;
        __SUB__->set_state(iterator::COMPLETED) if $i == $#items;
        return $items[$i++];
    });

The state describes whether another call may produce a value.  A completed
iterator may still return its final value on the call that marks it completed.
An empty return is therefore not, by itself, evidence of exhaustion.

An iterator is expected to maintain this state accurately.  In particular, it
must mark itself C<COMPLETED> when it has no more results to produce.  This is
what allows callers to distinguish an ordinary empty return from the end of a
sequence.  Perl does not automatically mark an iterator C<FAILED> when its
body dies; the iterator implementation or its caller decides whether that is
the appropriate state.

The C<generator> package is a specialized iterator.  Its continuation and
state behavior are documented separately.

The usual spelling for the current callable is C<__SUB__>.  Its fully
qualified spelling, C<CORE::__SUB__>, is also available when the unqualified
keyword is not enabled.

The constructor refuses a code reference which is already an iterator or a
generator.  Either has a lifecycle of its own, and a second one laid over it
would not be kept up to date.

=cut
