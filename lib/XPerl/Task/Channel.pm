package XPerl::Task::Channel;

use v5.40;
use feature qw(async defer generator);
no warnings qw(experimental::defer);
use XPerl::Exception ();
use XPerl::Task ();

our $VERSION = '0.02';

sub CLONE_SKIP { return 1 }

sub _positive_limit ($capacity, $option = undef) {
    my $capacity_text = defined $capacity && !ref($capacity)
        ? "$capacity" : '';
    ($capacity_text) = $capacity_text =~ /\A([0-9]+)\z/;
    my $error = sub {
        return defined $option
            ? XPerl::Exception->_from_code('ERROR_ASYNC_CHANNEL_OPTION', option => $option)
            : XPerl::Exception->_from_code('ERROR_ASYNC_CHANNEL_CAPACITY');
    };
    die $error->() unless defined $capacity_text;
    $capacity_text =~ s/\A0+//;
    die $error->() unless length $capacity_text;
    my $max_capacity = sprintf('%u', -1);
    die $error->()
        if length($capacity_text) > length($max_capacity)
            || (length($capacity_text) == length($max_capacity)
                && $capacity_text gt $max_capacity);
    return 0 + $capacity_text;
}

sub new ($class, $capacity, @options) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_CHANNEL_OPTION', option => 'options')
        if @options % 2;
    my %options = @options;
    my %known = map { $_ => 1 } qw(max_buffer_bytes max_pending_bytes max_pending_sends);
    for my $option (keys %options) {
        die XPerl::Exception->_from_code('ERROR_ASYNC_CHANNEL_OPTION', option => $option)
            unless $known{$option};
        $options{$option} = _positive_limit($options{$option}, $option);
    }
    my $numeric_capacity = _positive_limit($capacity);
    my $buffer_bytes = $options{max_buffer_bytes} // 0;
    my $pending_bytes = $options{max_pending_bytes} // $buffer_bytes;
    my $pending_sends = $options{max_pending_sends}
        // ($buffer_bytes || $pending_bytes ? $numeric_capacity : 0);
    return bless {
        capacity => $numeric_capacity,
        max_buffer_bytes => $buffer_bytes,
        max_pending_bytes => $pending_bytes,
        max_pending_sends => $pending_sends,
        reservations => [],
        items => [],
        senders => [],
        receivers => [],
        closed => 0,
        pump_queued => 0,
    }, $class;
}

sub send ($self, $value) {
    my $snapshot = $value;
    if ($self->{max_buffer_bytes} || $self->{max_pending_bytes}) {
        die XPerl::Exception->_from_code('ERROR_ASYNC_CHANNEL_VALUE')
            unless defined $snapshot && !ref($snapshot);
        $snapshot = "$snapshot";
        die XPerl::Exception->_from_code('ERROR_ASYNC_CHANNEL_VALUE')
            unless utf8::downgrade($snapshot, 1);
        my $limit = $self->{max_buffer_bytes};
        die XPerl::Exception->_from_code('ERROR_ASYNC_CHANNEL_LIMIT',
            limit_name => 'max_buffer_bytes', limit => $limit)
            if $limit && length($snapshot) > $limit;
    }
    return XPerl::Task::_channel_pending('XPerl::Task', $self, 'send', $snapshot);
}

sub receive ($self) {
    return XPerl::Task::_channel_pending('XPerl::Task', $self, 'receive');
}

sub close ($self) {
    return XPerl::Task::_channel_close($self);
}

# What iter($channel) draws on: a generator which receives until the
# channel has been closed and emptied. Each call makes a new one, and
# several can take from one channel, each item going to one of them.
#
# A consumer can be cancelled, or stop early, while its generator is
# waiting for an item. The receive it had asked for must not stay queued,
# or the next item sent would go to it and be lost. The generator is
# unwound when its consumer lets go of it, and withdraws the request then.
sub ITER ($self) {
    return gen {
        my $request;
        defer { $request->cancel if $request }

        while (1) {
            $request = $self->receive;
            my $outcome = await $request;
            undef $request;
            last unless $outcome->[0];
            yield $outcome->[1];
        }
        return;
    };
}

1;

__END__

=head1 NAME

XPerl::Task::Channel - bounded FIFO communication between tasks

=head1 SYNOPSIS

    use xperl;
    use XPerl::Task::Channel;

    async sub main () {
        my $channel = XPerl::Task::Channel->new(2);
        my $sender = $channel->send(undef);
        my $outcome = await $channel->receive;
        await $sender;
        return $outcome; # [1, undef]
    }

=head1 DESCRIPTION

This experimental channel passes values between cooperative tasks. Its
buffer holds at most the positive integer capacity supplied to C<new>.
Items and waiting senders and receivers are handled in FIFO order.
Capacity must be a positive integer that fits the interpreter's unsigned
integer type. An invalid capacity throws the structured
C<ERROR_ASYNC_CHANNEL_CAPACITY> diagnostic.

C<send($value)> returns a task which completes with true when the value is
admitted to the buffer. It completes with false if C<close> takes effect
first. The call snapshots the scalar value immediately. References keep
their identity, while later reassignment of the caller's scalar does not
change the queued value.

C<receive> returns a task which completes with C<[1, $value]> when it takes
an item. The leading flag distinguishes an item whose value is C<undef>
from the end-of-channel result C<[0, undef]>.

C<close> is idempotent and returns true only for the call which closes the
channel. It wakes blocked operations. Buffered items remain available to
receivers. Once they are drained, waiting and future receivers complete
with C<[0, undef]>. Blocked and future senders complete with false.

Cancelling a send or receive task removes only that operation. It does not
cancel the channel or other operations. A task created inside a running
driver is enrolled immediately. A task created outside a run is enrolled
when it is first driven.

=head1 ITERATION

Inside a task, a channel can be consumed with C<for>, C<map> or C<grep>
over C<iter($channel)>:

    for my $item (iter($channel)) {
        ...
    }

Each pass receives one item, waiting for it if need be, and the loop ends
when the channel has been closed and emptied. An item whose value is
C<undef> is an item like any other. Several loops can draw on one channel,
and each item goes to one of them. A loop which stops early, or whose task
is cancelled while it waits, withdraws its request, so no item is lost to
it. One case remains. An item which has already been handed to a loop is
lost if that loop's task is cancelled before it next runs, as it is for a
task which was waiting on C<receive> itself. C<iter> gets all this from
the channel's C<ITER> method, which returns a new generator each time. See
L<builtin/iter>.

=head1 RESOURCE LIMITS

C<new> also accepts C<max_buffer_bytes>, C<max_pending_bytes> and
C<max_pending_sends>. Each supplied limit must be a positive integer which
fits the interpreter's unsigned integer type. Unknown or invalid options
throw C<ERROR_ASYNC_CHANNEL_OPTION>.

    my $channel = XPerl::Task::Channel->new(16,
        max_buffer_bytes  => 65536,
        max_pending_bytes => 65536,
        max_pending_sends => 8);

C<max_buffer_bytes> bounds the total payload bytes admitted to the buffer.
A send waits until its entire payload fits both the item and byte limits.
An item larger than the byte limit fails immediately. Waiting sends keep
their FIFO order even when a later, smaller payload could fit first.

C<max_pending_bytes> bounds payload bytes held by unfinished sends, and
C<max_pending_sends> bounds their number. These reservations include tasks
created outside a run. Exceeding either limit makes C<send> throw
C<ERROR_ASYNC_CHANNEL_LIMIT> synchronously, without returning a task or
retaining that payload. The diagnostic carries C<limit_name> and C<limit>.
Admission, cancellation and dropping an undriven send release its reservation.
The caller can retry after releasing capacity.

If C<max_buffer_bytes> is supplied, C<max_pending_bytes> defaults to the same
value. If either byte limit is supplied, C<max_pending_sends> defaults to
the item capacity. Otherwise unspecified limits are disabled.

Either byte limit makes the channel accept only defined, non-reference
values which can be represented as byte strings. It snapshots their bytes;
wide characters throw C<ERROR_ASYNC_CHANNEL_VALUE>. Encode text before
sending it. Without byte limits, channels retain their ordinary scalar and
reference semantics. A pending-send count limit alone does not measure the
objects reachable through a reference.

The byte budgets count payload lengths, independently for buffered and
pending data. They do not measure allocator overhead or data retained by
callers after receiving an item. Closed sends resolve false without reserving
payload capacity.

This is a public experimental API. The interface is unstable and has no
backward-compatibility guarantees.

=head1 PRODUCER AND CONSUMER

Await each send to apply backpressure to the producer. Keep both tasks
alive until the producer closes the channel and the consumer drains it:

    use xperl;
    use XPerl::Task::Channel;

    async sub produce ($channel) {
        for my $value (1 .. 100) {
            return unless await $channel->send($value);
        }
        $channel->close;
    }

    async sub consume ($channel) {
        my @values;
        while (1) {
            my $item = await $channel->receive;
            last unless $item->[0];
            push @values, $item->[1];
        }
        return \@values;
    }

    async sub main () {
        my $channel = XPerl::Task::Channel->new(4);
        my $producer = produce($channel);
        my $consumer = consume($channel);
        await $producer;
        return await $consumer;
    }

    my $values = run(main());

The producer waits whenever the buffer is full. A completed send means the
channel admitted the item, rather than that the consumer finished processing
it. Closing the channel signals the end of production without discarding
buffered values.

=head1 SEE ALSO

L<perlasync>, L<XPerl::Task>

=cut
