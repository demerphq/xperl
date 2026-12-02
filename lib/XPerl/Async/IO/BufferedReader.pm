package XPerl::Async::IO::BufferedReader;

use v5.40;
use feature qw(async defer);
no warnings qw(experimental::builtin experimental::defer);
use builtin qw(blessed refaddr weaken);
use XPerl::Async::IO ();
use XPerl::Task ();
use XPerl::Exception ();

our $VERSION = '0.02';

use constant _READ_CHUNK => 16 * 1024;

my %readers;

{
    package XPerl::Diagnostic::Error::IO::Async::Framing;
    sub message ($self) { return $self->render('legacy') }
}

sub _error ($condition, $operation, $transferred = 0, %params) {
    return XPerl::Exception->_from_code("ERROR_ASYNC_READER_$condition",
        operation => $operation, transferred => 0 + $transferred,
        progress_known => 1, errno => 0, %params);
}

sub new ($class, $source, @options) {
    die _error('OPTION', 'buffered reader', 0, option => 'options')
        if @options % 2;
    my %options = @options;
    my %known = (max_buffer_bytes => 1, max_frame_bytes => 1);
    for my $option (keys %options) {
        die _error('OPTION', 'buffered reader', 0, option => $option)
            unless $known{$option};
    }

    my $limit = $options{max_buffer_bytes} // 64 * 1024;
    die _error('OPTION', 'buffered reader', 0, option => 'max_buffer_bytes')
        unless defined $limit && !ref($limit) && $limit =~ /\A[0-9]+\z/
            && $limit > 0 && $limit <= 0x7fffffff;
    my $frame_limit = $options{max_frame_bytes} // $limit;
    die _error('OPTION', 'buffered reader', 0, option => 'max_frame_bytes')
        unless defined $frame_limit && !ref($frame_limit) && $frame_limit =~ /\A[0-9]+\z/
            && $frame_limit > 0 && $frame_limit <= $limit;

    my $tls = blessed($source) && $source->isa('XPerl::Async::IO::TLS');
    my $state = $tls ? undef : XPerl::Async::IO::_state($source,
        Socket::SOCK_STREAM(), XPerl::Async::IO::_perlio_available());
    my $identity = $tls ? 'tls:' . refaddr($source) : 'handle:' . refaddr($state);
    die _error('OWNER', 'buffered reader')
        if $readers{$identity};

    my $self = bless {
        stream => $source,
        raw_state => $state,
        tls => $tls,
        identity => $identity,
        max_buffer_bytes => 0 + $limit,
        max_frame_bytes => 0 + $frame_limit,
        input => {buffer => '', eof => 0},
    }, $class;
    $readers{$identity} = $self;
    weaken($readers{$identity});
    return $self;
}

sub _clock ($timeout) {
    my $probe = 0;
    my $deadline = XPerl::Async::IO::_deadline($timeout, \$probe);
    return {deadline => $deadline, probe => $probe};
}

sub _remaining ($clock, $operation, $transferred) {
    return undef unless defined $clock->{deadline};
    return 0 if $clock->{probe};

    my $remaining = $clock->{deadline} - XPerl::Task::_now();
    die XPerl::Async::IO::_timeout_error($operation, $transferred) if $remaining <= 0;
    return $remaining;
}

sub _limit_error ($self, $operation, $used, $requested, $limit = undef) {
    return XPerl::Exception->_from_code('ERROR_ASYNC_IO_LIMIT',
        operation => $operation, resource => defined $limit ? 'frame_bytes' : 'buffer_bytes',
        limit => defined $limit ? $limit : $self->{max_buffer_bytes},
        used => 0 + $used, requested => 0 + $requested,
        errno => 0, transferred => 0 + $used, progress_known => 1);
}

sub _claim ($self, $operation, $claim) {
    die _error('ACTIVE', $operation)
        if $self->{reading};
    $self->{reading} = $claim;
}

# Reads install paired handlers before claiming the stream. A failed claim
# must not release another read's ownership, and an interrupted handler can
# be retried by the other handler.
sub _release_claim ($self, $claim) {
    delete $self->{reading}
        if $self->{reading} && refaddr($self->{reading}) == refaddr($claim);
}

sub read_exactly ($self, $length, $timeout = undef) {
    die _error('LENGTH', 'read_exactly')
        unless defined $length && !ref($length) && $length =~ /\A[0-9]+\z/
            && $length <= 0x7fffffff;
    $length = 0 + $length;
    die $self->_limit_error('read_exactly', length($self->{input}{buffer}), $length)
        if $length > $self->{max_buffer_bytes};

    return _read_exact($self, $length, _clock($timeout));
}

async sub _read_exact ($self, $length, $clock) {
    my $claim = {};
    defer { _release_claim($self, $claim) }
    defer { _release_claim($self, $claim) }
    _claim($self, 'read_exactly', $claim);

    die delete $self->{failure} if exists $self->{failure};
    _check_frame($self, 'read_exactly');
    return _take_exact($self, $length, $clock, 'read_exactly');
}

sub _take_exact ($self, $length, $clock, $operation) {
    _ensure_length($self, $length, $clock, $operation);
    return substr($self->{input}{buffer}, 0, $length, '');
}

sub _ensure_length ($self, $length, $clock, $operation, $clean_eof = 0) {
    while (length($self->{input}{buffer}) < $length && !$self->{input}{eof}) {
        my $used = length($self->{input}{buffer});
        my $wanted = $length - $used;
        my $remaining = $self->{max_buffer_bytes} - $used;
        $wanted = $remaining if $wanted > $remaining;
        $wanted = _READ_CHUNK if $wanted > _READ_CHUNK;
        last unless _fill($self, $wanted, $clock, $operation);
    }

    my $available = length($self->{input}{buffer});
    return 0 if $clean_eof && !$available && $self->{input}{eof};
    die _error('EOF', $operation, $available, expected => $length)
        if $available < $length;

    return 1;
}

sub read_until ($self, $delimiter, $timeout = undef) {
    my $needle = $delimiter;
    die _error('DELIMITER', 'read_until')
        unless defined $needle && !ref($needle) && length($needle)
            && utf8::downgrade($needle, 1);
    die $self->_limit_error('read_until', length($self->{input}{buffer}), length($needle))
        if length($needle) > $self->{max_buffer_bytes};

    return _read_until($self, $needle, _clock($timeout));
}

async sub _read_until ($self, $delimiter, $clock) {
    my $claim = {};
    defer { _release_claim($self, $claim) }
    defer { _release_claim($self, $claim) }
    _claim($self, 'read_until', $claim);

    die delete $self->{failure} if exists $self->{failure};
    _check_frame($self, 'read_until');
    while (1) {
        my $position = index($self->{input}{buffer}, $delimiter);
        if ($position >= 0) {
            my $length = $position + length($delimiter);
            return substr($self->{input}{buffer}, 0, $length, '');
        }

        if ($self->{input}{eof}) {
            return substr($self->{input}{buffer}, 0, length($self->{input}{buffer}), '');
        }

        my $used = length($self->{input}{buffer});
        die $self->_limit_error('read_until', $used, 1)
            if $used >= $self->{max_buffer_bytes};
        my $wanted = $self->{max_buffer_bytes} - $used;
        $wanted = _READ_CHUNK if $wanted > _READ_CHUNK;
        my $filled = _fill($self, $wanted, $clock, 'read_until');
        return substr($self->{input}{buffer}, 0, length($self->{input}{buffer}), '') unless $filled;
    }
}

sub _check_frame ($self, $operation) {
    die _error('FRAME_PENDING', $operation, length($self->{input}{buffer}))
        if defined $self->{input}{frame_length};
}

sub read_frame ($self, $timeout = undef) {
    die $self->_limit_error('read_frame', length($self->{input}{buffer}), 4)
        if $self->{max_buffer_bytes} < 4;
    return _read_frame($self, _clock($timeout));
}

async sub _read_frame ($self, $clock) {
    my $claim = {};
    defer { _release_claim($self, $claim) }
    defer { _release_claim($self, $claim) }
    _claim($self, 'read_frame', $claim);
    die delete $self->{failure} if exists $self->{failure};

    unless (defined $self->{input}{frame_length}) {
        return undef unless _ensure_length($self, 4, $clock, 'read_frame', 1);
        my $input = $self->{input};
        my $length = unpack('N', substr($input->{buffer}, 0, 4));
        _replace_input($self, {%$input,
            buffer => substr($input->{buffer}, 4), frame_length => $length});
    }
    my $length = $self->{input}{frame_length};
    die $self->_limit_error('read_frame', length($self->{input}{buffer}), $length,
        $self->{max_frame_bytes}) if $length > $self->{max_frame_bytes};
    _ensure_length($self, $length, $clock, 'read_frame');
    my $input = $self->{input};
    my $bytes = substr($input->{buffer}, 0, $length);
    _replace_input($self, {%$input,
        buffer => substr($input->{buffer}, $length), frame_length => undef});
    return $bytes;
}

sub _fill ($self, $wanted, $clock, $operation) {
    my $transferred = length($self->{input}{buffer});
    _remaining($clock, $operation, $transferred);
    my $owned = [];
    my $read;
    my $handled = 0;
    defer { _cleanup_read($self, $read, $handled, $owned) }
    defer { _cleanup_read($self, $read, $handled, $owned) }
    my $bytes;
    try {
        $read = XPerl::Task::_with_registration_owner($owned, sub {
            # Keep the original absolute deadline across every short read.
            return $self->{tls}
                ? XPerl::Async::IO::TLS::_read($self->{stream}, $wanted, $clock)
                : XPerl::Async::IO::_read($self->{raw_state}, $wanted, $clock->{deadline},
                    XPerl::Async::IO::_perlio_available());
        });
        $bytes = await $read;
    }
    catch ($cause, $exception) {
        $handled = 1;
        die XPerl::Async::IO::_operation_error($exception, $operation,
            length($self->{input}{buffer}));
    }

    _append_input($self, $bytes, $read);
    $handled = 1;
    return length($bytes) ? 1 : 0;
}

sub _cleanup_read ($self, $read, $handled, $owned) {
    if (!$handled && $read) {
        if ($read->completed) {
            _append_input($self, $read->result, $read);
        }
        elsif ($read->failed) {
            try { $read->result }
            catch ($cause, $exception) { $self->{failure} = $exception }
        }
    }
    XPerl::Task::_retire_owned($owned);
    return;
}

sub _append_input ($self, $bytes, $read) {
    my $input = $self->{input};
    return if $input->{accepted} && refaddr($input->{accepted}) == refaddr($read);
    if (length $bytes) {
        die $self->_limit_error('buffered reader', length($input->{buffer}), length($bytes))
            if length($self->{input}{buffer}) + length($bytes) > $self->{max_buffer_bytes};
    }
    # Publish the accepted source and retained bytes together. Cleanup can
    # retry this step if an interruption happens before the caller returns.
    my $next = {%$input,
        buffer => $input->{buffer} . $bytes,
        eof => length($bytes) ? $input->{eof} : 1,
        accepted => $read,
    };
    _replace_input($self, $next);
    return;
}

sub _replace_input ($self, $input) {
    weaken($input->{accepted}) if defined $input->{accepted};
    $self->{input} = $input;
    return;
}

sub CLONE_SKIP { return 1 }

sub CLONE { %readers = () }

sub DESTROY ($self) {
    my $identity = delete $self->{identity};
    return unless defined $identity;
    my $owner = $readers{$identity};
    delete $readers{$identity}
        unless defined $owner && refaddr($owner) != refaddr($self);
}

1;

__END__

=head1 NAME

XPerl::Async::IO::BufferedReader - read framed byte streams with retained input

=head1 SYNOPSIS

    use xperl;
    use XPerl::Async::IO::BufferedReader;

    async sub receive($socket) {
        my $reader = XPerl::Async::IO::BufferedReader->new(
            $socket, max_buffer_bytes => 65536);

        my $header = await $reader->read_until("\r\n\r\n", 5);
        my $body = await $reader->read_exactly(12, 5);
        return [$header, $body];
    }

=head1 DESCRIPTION

This experimental reader adds exact-length, delimiter and length-prefixed
reads over the existing task-based byte I/O APIs. Pass a supported socket or pipe
handle, or a connection returned by L<XPerl::Async::IO::TLS>. All values are
byte strings. Supported PerlIO stacks follow L<XPerl::Async::IO>; encoding layers
produce internal UTF-8 bytes. The reader adds no character decoding of its
own. Decode only after the protocol has supplied a complete byte sequence.
Its buffer limits exclude storage retained by the underlying PerlIO layers.

C<new($stream, max_buffer_bytes =E<gt> $limit)> owns the stream's buffered
read position. Keep one reader for a stream and do not mix it with direct
reads or another reader. The reader serializes its own read operations and
rejects an overlapping read. Dropping the reader discards bytes it has read
ahead but does not close the underlying stream. The default buffer limit is
65536 bytes. C<max_frame_bytes> optionally sets a smaller limit for frame
bodies; its default is the buffer limit. Limits must be positive integers
no larger than 2147483647, and the frame limit cannot exceed the buffer limit.

C<read_exactly($length, $timeout)> returns exactly the requested number of
bytes. A premature EOF fails with C<ERROR_ASYNC_READER_EOF>, retaining the
expected and available byte counts as typed parameters.
It consumes no buffered bytes unless the full length is available. If a
timeout or cancellation interrupts the operation, input already retained by
the reader remains available for a later operation. The timeout is one
deadline for the whole call.

C<read_until($delimiter, $timeout)> returns bytes through the delimiter,
including the delimiter. Any following bytes remain buffered. The delimiter
must be a nonempty byte string. At EOF, the method returns remaining
unterminated bytes as a final record, or an empty string when no bytes remain.

C<read_frame($timeout)> reads a four-byte unsigned network-order length
followed by that many payload bytes. The result excludes the header. An empty
frame returns an empty string; EOF between frames returns undef. An incomplete
header or body throws C<ERROR_ASYNC_READER_EOF>. Both parts share one deadline.
This operation requires a buffer limit of at least four bytes.

    my $payload = await $reader->read_frame(5);
    if (defined $payload) {
        # Process one complete binary payload, including an empty one.
    }

After a timeout or cancellation leaves a parsed frame unfinished, retry
C<read_frame> to continue that frame. Its parsed length and buffered body
prefix remain available. Other read methods reject the unfinished frame so
they cannot consume its body as unrelated input. An oversized header fails
before its body is read; the caller must handle that protocol error rather
than treating the body as a new frame.

The configured buffer limit bounds read-ahead. An exact-length request larger
than that limit, a delimiter larger than the limit, or a delimiter search
that fills the buffer without finding its delimiter fails through the
C<ERROR_ASYNC_IO_LIMIT> diagnostic with typed limit and progress parameters.
Delimiter and exact-length reads can implement other protocol formats.

The reader owns each underlying read task. Cancelling a pending raw read
releases its reader claim and leaves the handle open. The TLS adapter closes
its connection when its read is cancelled or times out, following the TLS
operation contract. I/O failures retain their canonical exception and gain
the framed operation context and buffered byte progress.

This API is experimental and may change.

=head1 DIAGNOSTICS

Framing and reader-state errors use
C<XPerl::Diagnostic::Error::IO::Async::Framing>. It inherits the asynchronous
I/O diagnostic interface and retains operation and progress parameters.
Direct construction of this implementation class is unsupported; its
interface and hierarchy are unstable and have no backward-compatibility
guarantees. Inspect canonical exceptions with C<find_diagnostic> and
C<has_diagnostic>. Transport failures retain their original diagnostics.

=head1 SEE ALSO

L<XPerl::Async::IO>, L<XPerl::Async::IO::TLS>, L<XPerl::Task>

=cut
