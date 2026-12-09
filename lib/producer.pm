package producer;

use v5.40;

sub RUNNING   () { 1 }
sub COMPLETED () { 2 }
sub FAILED    () { 3 }

sub next_val {
    my $producer = shift;
    return $producer->(@_);
}

sub restartable {
    return;
}

sub restart {
    die "producer does not support restarting\n";
}

1;

=head1 NAME

producer - lifecycle protocol for callable producers

=head1 DESCRIPTION

A producer is a blessed code reference that returns the next batch of a
sequence each time it is called.  The C<producer> package provides its
lifecycle protocol.  Because a producer is a code reference, it remains
callable with the normal Perl syntax.

The C<next_val> method is a convenience spelling for calling that code
reference.  It forwards all arguments and preserves the caller's context.

The constructor marks the code reference as C<RUNNING>.  The producer body
can use C<__SUB__> to set its state before returning its final batch:

    my $p = producer->new(sub {
        state $i = 0;
        __SUB__->set_state(producer::COMPLETED) if $i == $#items;
        return $items[$i++];
    });

The state describes whether another call may produce a value.  A completed
producer may still return its final batch on the call that marks it
completed.  An empty return is therefore not, by itself, evidence of
exhaustion.

A producer is expected to maintain this state accurately.  In particular, it
must mark itself C<COMPLETED> when it has no more results to produce.  This is
what allows callers to distinguish an ordinary empty return from the end of a
sequence.  Perl does not automatically mark a producer C<FAILED> when its
body dies; the producer implementation or its caller decides whether that is
the appropriate state.

The C<generator> package is a specialized producer.  Its continuation and
state behavior are documented separately.  L<builtin/iter> turns any
producer into an L<iterator>, which hands out one item at a time.

The usual spelling for the current callable is C<__SUB__>.  Its fully
qualified spelling, C<CORE::__SUB__>, is also available when the unqualified
keyword is not enabled.

The default producer is not restartable.  Classes that can recreate their
sequence may override C<restartable> and C<restart>; the base C<restart>
method reports that restarting is unsupported.

See L<perliterator> for the complete guide.

=cut
