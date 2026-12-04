package XPerl::Async::IO::QueuedWriter;

use v5.40;
use feature qw(async defer);
use builtin qw(blessed refaddr weaken);
no warnings qw(experimental::builtin experimental::defer);
use XPerl::Async::IO ();
use XPerl::Task ();
use XPerl::Task::Channel ();
use XPerl::Exception ();

our $VERSION = '0.03';
my %writers;

sub new ($class, $stream, @options) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_WRITER_CONTEXT')
        unless $XPerl::Task::SCHEDULER && !XPerl::Task::_sched_get_closing($XPerl::Task::SCHEDULER);
    die XPerl::Exception->_from_code('ERROR_ASYNC_CHANNEL_OPTION', option => 'options')
        if @options % 2;
    my %options = @options;
    my $capacity = delete($options{capacity}) // 16;
    my $timeout = delete $options{write_timeout};
    XPerl::Async::IO::_deadline($timeout);
    $options{max_buffer_bytes} //= 65536;
    my $queue = XPerl::Task::Channel->new($capacity, %options);
    my $tls = blessed($stream) && $stream->isa('XPerl::Async::IO::TLS');
    my $state = $tls ? $stream : XPerl::Async::IO::_state($stream,
        Socket::SOCK_STREAM(), XPerl::Async::IO::_perlio_available());
    my $key = refaddr($state);
    if (my $owner = $writers{$key}) {
        die XPerl::Exception->_from_code('ERROR_ASYNC_WRITER_IN_USE')
            if $owner->{worker} && !$owner->{worker}->completed && !$owner->{worker}->failed;
    }
    my $self = bless {
        stream => $stream, raw_state => $tls ? undef : $state,
        tls => $tls, key => $key, queue => $queue,
        write_timeout => $timeout, transferred => 0,
    }, $class;
    $writers{$key} = $self;
    weaken($writers{$key});
    $self->{worker} = _drain($self, $queue);
    return $self;
}

sub enqueue ($self, $bytes) {
    $self->{worker}->result if $self->{worker}->failed;
    return $self->{queue}->send($bytes);
}

sub finish ($self) {
    $self->{queue}->close if $self->{queue};
    return _join($self->{worker});
}

async sub _join ($worker) { return await $worker }

sub cancel ($self, $reason = undef) {
    $self->{queue}->close if $self->{queue};
    $self->{worker}->cancel($reason);
    _release($self);
    return;
}

sub _release ($self) {
    my $owner = $writers{$self->{key}};
    delete $writers{$self->{key}}
        if $owner && refaddr($owner) == refaddr($self);
    return;
}

async sub _drain ($self, $queue) {
    my $owned = [];
    # Keep a second cleanup handler in case an interruption prevents the
    # first handler from entering its cleanup function.
    defer { _cleanup($self, $queue, $owned) }
    defer { _cleanup($self, $queue, $owned) }
    try {
        while (1) {
            $owned = [];
            my $operation = XPerl::Task::_with_registration_owner($owned,
                sub { $queue->receive });
            my $item = await $operation;
            last unless $item->[0];
            $operation = XPerl::Task::_with_registration_owner($owned, sub {
                return $self->{tls}
                    ? $self->{stream}->write_all($item->[1], $self->{write_timeout})
                    : XPerl::Async::IO->write_all_bytes($self->{stream}, $item->[1], $self->{write_timeout});
            });
            $self->{transferred} += await $operation;
        }
        return $self->{transferred};
    }
    catch ($cause, $exception) {
        $queue->close;
        delete $self->{queue};
        die XPerl::Async::IO::_operation_error($exception, 'queued write', $self->{transferred});
    }
}

sub _cleanup ($self, $queue, $owned) {
    $queue->close;
    XPerl::Task::_retire_owned($owned);
    _release($self);
    return;
}

sub CLONE_SKIP { return 1 }
sub CLONE { %writers = () }

sub DESTROY ($self) { _release($self) }

1;

__END__

=head1 NAME

XPerl::Async::IO::QueuedWriter - bounded ordered stream output

=head1 SYNOPSIS

    use xperl;
    use XPerl::Async::IO::QueuedWriter;

    async sub send_reply ($socket) {
        my $writer = XPerl::Async::IO::QueuedWriter->new($socket,
            max_buffer_bytes => 65536, max_pending_sends => 8);
        await $writer->enqueue("header\r\n");
        await $writer->enqueue("body\r\n");
        return await $writer->finish;
    }

=head1 DESCRIPTION

Create a writer inside an active C<run>. It borrows a supported stream socket or
pipe, or a connection returned by L<XPerl::Async::IO::TLS>. One driver-owned task
serializes the output. The writer does not close its underlying stream on
normal completion. Do not mix direct writes with a queued writer.

C<enqueue($bytes)> returns a task which resolves true when the queue accepts
its byte-string snapshot. Await it to apply backpressure. Queue admission
does not mean the bytes have reached the transport. If the queue is closed,
the result is false. Exceeding a pending budget throws synchronously without
retaining another payload. After a transport failure, further calls throw
that failure.

C<finish> closes admission and returns a fresh task observing the worker.
It succeeds with the total number of bytes written after every admitted
item has been written, or propagates the transport failure. Await enqueue
operations before finishing: sends still waiting for admission resolve false
when admission closes. Cancelling one finish observer leaves the worker and
other observers available.

C<cancel($reason)> terminates the worker and its current owned I/O operation.
Pending sends resolve false. The default reason is ordinary task cancellation.
The raw handle remains open; cancelling TLS I/O follows the TLS connection's
close policy. The enclosing run also terminates an unfinished worker when
its root ends. Await C<finish> to keep the run alive until output completes.

Constructor options C<capacity>, C<max_buffer_bytes>, C<max_pending_bytes>
and C<max_pending_sends> select the L<XPerl::Task::Channel/RESOURCE LIMITS>.
The defaults are an item capacity of 16, a buffer-byte limit of 65536,
the same pending-byte limit, and a pending-send limit equal to the item
capacity. The active write can hold one additional item, whose size is
bounded by the buffer-byte limit. Payload-byte budgets exclude allocator
overhead and copies owned by the transport.

C<write_timeout> optionally sets a separate deadline for each transport
write. Queue waiting time is separate. A caller can use C<with_timeout>
on a finish observer and explicitly cancel the writer if it decides to
terminate output after that wait expires.

The writer retains the original transport diagnostic and adds queued-write
context recording progress before the failing item. The transport diagnostic
retains its own partial-item progress. The writer releases its queued
payloads after failure; it does not replay them automatically.

Supported PerlIO stacks and their native byte units follow L<XPerl::Async::IO>.
After failure or cancellation, accepted output can remain in the borrowed
handle's PerlIO buffers even though the writer releases its own queue.
After timeout or cancellation, C<XPerl::Async::IO-E<gt>flush> can drain retained
output. It does not clear a permanent stream error. Explicitly close an
abandoned handle through C<XPerl::Async::IO>.

This API is experimental and may change.

=head1 SEE ALSO

L<XPerl::Task::Channel>, L<XPerl::Async::IO>, L<XPerl::Async::IO::TLS>, L<perlasync>

=cut
