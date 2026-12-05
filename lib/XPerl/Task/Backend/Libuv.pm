package XPerl::Task::Backend::Libuv;
use v5.40;
use feature 'defer';
no warnings qw(experimental::defer experimental::builtin);
use XPerl::Task ();
use XPerl::Async::IO::Worker ();
use XPerl::Async::IO::UV ();
use Config ();
our $VERSION = '0.01';
BEGIN {
    die XPerl::Exception->_from_code('ERROR_ASYNC_LIBUV_UNAVAILABLE')
        unless XPerl::Async::IO::UV::_available();
    die XPerl::Exception->_from_code('ERROR_ASYNC_LIBUV_SIGPIPE')
        unless XPerl::Async::IO::Worker::_sigpipe_available();
    XPerl::Async::IO::UV->import(qw(
        _next_id _publish_read _adopt _submit _release _withdraw _watch _has_service _usable
        _pump_unless_writing _wait_events
        _observe_write _pending _pump _ready _events _stats _close _reset
        _test_pause_owner_exit _test_owner_exit_state _test_release_owner_exit
    ));
}

sub _guard ($code) {
    my $guard = XPerl::Async::IO::Worker::_sigpipe_guard()
        // die XPerl::Exception->_from_code('ERROR_ASYNC_LIBUV_SIGPIPE');
    defer { XPerl::Async::IO::Worker::_sigpipe_release($guard) }
    return $code->();
}

sub adopt_duplicate ($handle, $pipe = 0, $identity = undef) {
    return _adopt_duplicate($handle, $pipe, 0, $identity);
}

sub try_adopt_duplicate ($handle, $pipe = 0, $identity = undef) {
    return _adopt_duplicate($handle, $pipe, 1, $identity);
}

sub _identity_integer ($value, $maximum) {
    return 0 unless defined($value) && !ref($value) && $value =~ /\A[0-9]+\z/;
    my $digits = "$value";
    $digits =~ s/\A0+(?=.)//;
    # Decimal comparison avoids rounding an overflowing UV to the same NV
    # as its maximum, or wrapping a descriptor to the unchecked -1 sentinel.
    return length($digits) < length($maximum)
        || (length($digits) == length($maximum) && $digits le $maximum);
}

sub _adopt_duplicate ($handle, $pipe, $capacity_optional, $identity) {
    require XPerl::Async::IO;
    my $int_max = ((1 << (8 * $Config::Config{intsize} - 2)) - 1) * 2 + 1;
    die XPerl::Async::IO::_error('adopt', 'Invalid saved handle identity')
        if defined($identity) && (ref($identity) ne 'ARRAY' || @$identity != 3
            || !_identity_integer($identity->[0], "$int_max")
            || !_identity_integer($identity->[1], '' . ~0)
            || !_identity_integer($identity->[2], '' . ~0));
    my $type = builtin::reftype($handle) // '';
    die XPerl::Async::IO::_error('adopt', 'A real filehandle reference is required', 0, 0)
        unless $type eq 'GLOB' || $type eq 'IO';
    die XPerl::Async::IO::_error('adopt', 'Tied handles are not supported', 0, 0)
        if defined tied(*$handle);
    unless (defined fileno($handle)) {
        die XPerl::Async::IO::_error('adopt', 'Closed filehandle', 0, 0);
    }
    my $id = _next_id();
    # Own the duplicate before adoption can return through a signal handler.
    my $stream = bless {id => $id}, 'XPerl::Task::Backend::Libuv::Stream';
    my @expected = defined $identity ? @$identity : (-1, 0, 0);
    return undef unless _adopt($id, -1, $pipe, $handle, $capacity_optional, @expected);
    return $stream;
}

sub _stream_id ($stream, $operation) {
    require XPerl::Async::IO;
    die XPerl::Async::IO::_error($operation, 'Invalid or cloned libuv backend stream')
        unless builtin::blessed($stream) && $stream->isa('XPerl::Task::Backend::Libuv::Stream');
    return $stream->{id};
}

sub close_stream ($stream) { _close(_stream_id($stream, 'close')) }

# The operation retains its owner even before the first run. Settlement
# drops that reference after releasing logical interest in the request.
sub read_task ($stream, $length, $timeout = undef) {
    require XPerl::Async::IO;
    my $plain = defined $length ? "$length" : '';
    die XPerl::Async::IO::_error('read', 'The length must be a nonnegative integer')
        unless $plain =~ /\A[0-9]+\z/ && $plain <= 0x7fffffff;
    my $size = $plain > 65536 ? 65536 : 0 + $plain;
    my $deadline = XPerl::Async::IO::_deadline($timeout);
    return XPerl::Task::_io_submit([_stream_id($stream, 'read'), 1, $size, $deadline, undef, $stream],
        $deadline, defined $deadline ? XPerl::Async::IO::_timeout_error('read', 0, 'libuv backend timeout') : undef);
}

sub write_task ($stream, $bytes, $timeout = undef) {
    require XPerl::Async::IO;
    $bytes = XPerl::Async::IO::_bytes($bytes);
    my $deadline = XPerl::Async::IO::_deadline($timeout);
    return XPerl::Task::_io_submit([_stream_id($stream, 'write'), 2, "$bytes", $deadline, undef, $stream],
        $deadline, defined $deadline ? XPerl::Async::IO::_timeout_error('write', undef, 'libuv backend timeout') : undef);
}

sub shutdown_task ($stream, $timeout = undef) {
    require XPerl::Async::IO;
    my $deadline = XPerl::Async::IO::_deadline($timeout);
    return XPerl::Task::_io_submit([_stream_id($stream, 'shutdown'), 3, undef, $deadline, undef, $stream],
        $deadline, defined $deadline ? XPerl::Async::IO::_timeout_error('shutdown', 0, 'libuv backend timeout') : undef);
}

sub timeout_write_task ($stream, $bytes, $timeout) {
    require XPerl::Async::IO;
    die XPerl::Async::IO::_error('timeout', 'Exact progress requires a timeout') unless defined $timeout;
    $bytes = XPerl::Async::IO::_bytes($bytes);
    my $deadline = XPerl::Async::IO::_deadline($timeout);
    my $error = XPerl::Async::IO::_timeout_error('write', 0, 'libuv backend timeout');
    return XPerl::Task::_io_submit([_stream_id($stream, 'write'), 2, "$bytes", $deadline, $error, $stream],
        $deadline, $error);
}

# A facade belongs to one run. Its IDs refer to interpreter-owned native
# requests, so a later run can reuse a token without accepting an old result.
sub new ($class) { return bless {tokens => {}, requests => {}, timeout_errors => {}}, $class }
sub CLONE_SKIP { return 1 }

# A failed first registration can leave the facade without a service.
# Do not retry initialization before its waiter can handle that failure.
sub needs_pump ($self) { return _has_service() && _pending() }

sub watch ($self, $token, $handle, $interest) {
    my $id = _next_id();
    $self->{tokens}{$token} = $id;
    $self->{requests}{$id} = $token;
    defer { _release($id, 0) unless exists $self->{requests}{$id} }
    _watch($id, fileno($handle), $interest);
}

sub submit ($self, $token, $operation) {
    my ($stream, $kind, $value, $deadline) = @$operation;
    my $id = _next_id();
    $self->{tokens}{$token} = $id;
    $self->{requests}{$id} = $token;
    if (defined $operation->[4]) {
        $self->{timeout_errors}{$id} = $operation->[4];
    }
    # Cancellation can remove the maps before submission has installed its
    # native request. Disarm by the saved ID if submission then goes ahead.
    defer { _release($id, 0) unless exists $self->{requests}{$id} }
    _guard(sub {
        my $budget = defined $deadline ? $deadline - XPerl::Task::_now() : -1;
        $budget = 0 if defined $deadline && $budget < 0;
        _submit($id, $stream, $kind, $value, $budget);
    });
    # C owns the bytes after admission, including a queued successor.
    # Keep the stream owner and timeout template, but drop the Perl snapshot.
    $operation->[2] = undef if $kind == 2;
}

sub prepare_expiry ($self, $tokens) {
    my @ids = map { $self->{tokens}{$_} } grep { exists $self->{tokens}{$_} } @$tokens;
    my @progress = map { [$_, $self->{requests}{$_}, $self->{timeout_errors}{$_}] }
        grep { exists $self->{timeout_errors}{$_} } @ids;
    my $live = sub ($entry) {
        my ($id, $token) = @$entry;
        return exists $self->{requests}{$id} && $self->{requests}{$id} == $token
            && exists $self->{tokens}{$token} && $self->{tokens}{$token} == $id;
    };
    _withdraw($_) for @ids;
    return unless @progress;
    my $pending = 0;
    for my $entry (@progress) {
        next unless $live->($entry);
        my $row = _observe_write($entry->[0]);
        next unless $live->($entry);
        $pending = 1 unless $row && $row->[0];
    }
    _guard(sub { _pump(0) }) if $pending;
    my @final;
    for my $entry (@progress) {
        next unless $live->($entry);
        my $row = _observe_write($entry->[0]);
        next unless $live->($entry);
        die XPerl::Async::IO::_error('write', 'Exact write progress is unavailable after withdrawal', 0, undef)
            unless $row && $row->[0];
        push @final, [$entry, $row->[1]];
    }
    my %replacement;
    for my $final (@final) {
        my ($entry, $count) = @$final;
        next unless $live->($entry);
        $replacement{$entry->[1]} = XPerl::Async::IO::_with_progress($entry->[2], $count);
    }
    return \%replacement;
}

sub _pump_ready () {
    _guard(sub { _pump(0) }) unless _pump_unless_writing();
}

sub wait ($self, $seconds) {
    my $until = defined $seconds && $seconds > 0 ? XPerl::Task::_now() + $seconds : -1;
    _pump_ready();
    unless (_ready() || (defined $seconds && $seconds == 0)) {
        my $status = _wait_events($seconds // -1,
            $XPerl::Task::SCHEDULER->{wait_epoch} // 0, $until);
        if ($status < 0) { $! = -$status; return undef }
        _pump_ready();
    }
    my @events;
    for my $row (@{_events()}) {
        my ($id, $status, $value, $kind) = @$row;
        my $token = $self->{requests}{$id} // next;
        if (defined $kind && $kind eq 'publish') {
            push @events, [$token, $kind, $row];
            next;
        }
        if (defined $kind && $kind eq 'watch_error') {
            require XPerl::Async::IO;
            push @events, [$token, 'error', XPerl::Async::IO::_os_error('poll', -$status, undef)];
            next;
        }
        if (defined $kind && ($kind eq 'read_error' || $kind eq 'write_error' || $kind eq 'shutdown_error')) {
            require XPerl::Async::IO;
            my $operation = $kind eq 'read_error' ? 'read' : $kind eq 'write_error' ? 'write' : 'shutdown';
            my $error = XPerl::Async::IO::_make_error('LIBUV', $operation, $row->[5], 0, $value,
                uv_status => $status, uv_name => $row->[4]);
            push @events, [$token, 'error', $error];
            next;
        }
        # Poll errors wake the public operation, which checks the handle
        # and retrieves its real syscall error. libuv can report EBADF for
        # a valid socket with a refused connection or a broken pipe.
        if (defined $kind && $kind eq 'ready') {
            push @events, [$token, 'ready'];
        }
        elsif ($status) {
            push @events, [$token, 'error', XPerl::Exception->_from_code(
                'ERROR_ASYNC_IO_LIBUV_PROTOCOL', uv_status => $status)];
        }
        else { push @events, [$token, $kind // 'done', $value] }
    }
    return \@events;
}

sub publish ($self, $task, $token, $completion) {
    return _publish_read($self, $task, $token, $completion->[0], $completion->[2]);
}

sub release ($self, $token, $reason) {
    my $id = $self->{tokens}{$token} // return;
    # Keep the ID until native retirement is safe. A signal can interrupt
    # the Perl bookkeeping, and run cleanup must be able to retry it.
    _release($id, $reason eq 'delivered');
    delete $self->{requests}{$id};
    delete $self->{timeout_errors}{$id};
    delete $self->{tokens}{$token};
}

sub close ($self) {
    die XPerl::Exception->_from_code('ERROR_ASYNC_BACKEND_CLOSE_BUSY') if keys %{$self->{tokens}};
    return;
}

package XPerl::Task::Backend::Libuv::Stream;
sub CLONE_SKIP { return 1 }

1;

=head1 NAME

XPerl::Task::Backend::Libuv - libuv event backend for XPerl tasks

=head1 DESCRIPTION

This internal backend uses the bundled native service in L<XPerl::Async::IO::UV>.
The built-in driver selects it on supported Linux and Windows MSVC builds.
It translates
native events into the task driver's readiness and completion records.

This documentation is for debugging. Direct use is unsupported. The
interface is unstable and has no backward-compatibility guarantees.

=head1 LIFETIME

Each instance belongs to one C<run> and maps that run's tokens to native
request identities. The native service belongs to the interpreter and can
survive separate runs. C<close> checks that logical registrations have been
retired. Native requests can finish later, including during another run.

Native callbacks record events. The task driver processes them after the
native loop returns, and schedules Perl continuations through its ready
queue. Native callbacks never resume task bodies directly.

=head1 DRIVER OPERATIONS

C<watch> installs one-shot readiness interest. C<submit> starts an opaque
native operation. C<wait> harvests readiness and completion records for the
driver to process. C<release> retires logical interest, while C<needs_pump>
reports native work which still needs attention.

C<publish> accepts a reserved read result while recording task success and
observer notification together. Withdrawing a read leaves received bytes
in the native stream. C<prepare_expiry> withdraws the observed timeout batch
before collecting native write progress.

Terminal native read, write and shutdown failures use the structured I/O diagnostics.
They retain the signed libuv status, its name and message, the operation
and the final native byte count. A libuv status is not an OS errno.
Scheduler expiry uses the ordinary timeout diagnostic. A read timeout
delivers zero bytes. Ordinary C<write_task> timeouts conservatively report
unknown progress, even when expiry happens before submission. The separate
C<timeout_write_task> experiment requires exact progress evidence and may
advance native retirement to obtain it. A withdrawal failure retains its
native status with unknown progress. Missing final callback evidence is a
structured I/O failure with unknown progress. Either failure aborts the
run rather than publishing an exact-count timeout.

Admission uses the public byte-string and finite-timeout checks. Busy
directions and invalid arguments produce known-zero I/O failures. Capacity
errors identify the resource and limit. Read requests may ask for more than
the native buffer size and complete with a shorter result. The read length
is converted once before validation, including overloaded integer values.
Long finite timeouts retain their scheduler deadline; the native guard
saturates at its clock's integer limit.

=head1 STREAM OWNERSHIP

C<adopt_duplicate> accepts connected TCP and Unix-domain stream sockets.
The optional pipe flag selects a FIFO. Unix-domain sockets are recognized
from their address family and use libuv's pipe stream handle. Datagram
sockets are rejected through the structured I/O exception framework.

C<try_adopt_duplicate> makes the same adoption attempt but returns undef
when native stream capacity is full. The capacity check follows any handle
callbacks and precedes allocation or descriptor duplication. Invalid
arguments, duplicate ownership and OS or libuv failures still throw their
canonical diagnostics. Strict C<adopt_duplicate> retains its capacity error.
An optional saved identity supplies descriptor, device and inode. Native
adoption checks the descriptor returned by PerlIO against that snapshot
before duplication, including when capacity is full.

C<XPerl::Task::Backend::Libuv::Stream> owns a duplicated descriptor. Pending
operations retain it until logical settlement. Its final reference
schedules native close, and requests retain their own storage until native
retirement. Destruction does not pump the loop. Closing the final owner of
a cancelled write can stop its remaining output.
Setting the duplicate nonblocking changes the shared file-status flags on
surviving aliases of the original descriptor.

Streams and backend instances cannot be transferred to another interpreter.
Live native loop operations remain on the owning OS thread. See
L<XPerl::Async::IO::UV> for the native service and debugging probes.

=head1 OUTGOING SHUTDOWN

C<shutdown_task> drains admitted output and closes the socket's write side.
It returns true on success and leaves input usable. A queued successor to
a cancelled write is submitted before shutdown. New writes are rejected
while shutdown is reserved and after libuv accepts it. FIFOs do not support
this operation and are rejected without disabling their output.

Cancellation or timeout withdraws a shutdown which has not reached libuv.
After native acceptance, it only ends the task's interest. The native
request must reach its callback, and the socket may already be half-closed.
Repeating shutdown returns the recorded callback outcome. A failed native
callback does not reopen output. Immediate rejection releases the
reservation and permits retry.

Half-close affects every descriptor alias, including the original Perl
handle. Keeping a duplicate alive cannot preserve its ability to write.
Use explicit stream close to abandon input and pending native operations.

=cut
