package XPerl::Async::IO::UDP;

use v5.40;
use feature qw(async defer);
use builtin qw(cede);
no warnings qw(experimental::builtin experimental::defer);
use Socket qw(SOCK_DGRAM);
use Errno qw(EINTR EAGAIN EWOULDBLOCK EMSGSIZE);
use XPerl::Async::IO ();
use XPerl::Task ();
use XPerl::Exception ();

our $VERSION = '0.01';
use constant _MAX_DATAGRAM_BYTES => 65535;
use constant _ATTEMPTS_PER_TURN => 8;

sub _limit_error ($operation, $limit, $requested, $known) {
    return XPerl::Exception->_from_code('ERROR_ASYNC_IO_LIMIT',
        operation => $operation, resource => 'datagram_bytes',
        limit => $limit, used => 0, requested => $requested,
        errno => 0, transferred => 0, progress_known => $known);
}

sub _receive_limit ($value) {
    die XPerl::Async::IO::_error('udp_receive', 'A receive limit must be an integer from 0 to 65535')
        unless defined $value && !ref($value) && $value =~ /\A[0-9]+\z/;
    $value =~ s/\A0+(?=[0-9])//;
    die XPerl::Async::IO::_error('udp_receive', 'A receive limit must be an integer from 0 to 65535')
        if length($value) > 5 || $value > _MAX_DATAGRAM_BYTES;
    return 0 + $value;
}

sub receive ($class, $handle, $max_bytes = _MAX_DATAGRAM_BYTES, $timeout = undef) {
    my $limit = _receive_limit($max_bytes);
    my $probe = 0;
    my $deadline = XPerl::Async::IO::_deadline($timeout, \$probe);
    return _receive(XPerl::Async::IO::_state($handle, SOCK_DGRAM), $limit, $deadline, $probe);
}

sub send ($class, $handle, $bytes, $address = undef, $timeout = undef) {
    my $payload = XPerl::Async::IO::_bytes($bytes, 'udp_send');
    die _limit_error('udp_send', _MAX_DATAGRAM_BYTES, length($payload), 1)
        if length($payload) > _MAX_DATAGRAM_BYTES;
    my $target = defined $address ? XPerl::Async::IO::_bytes($address, 'udp_send') : undef;
    my $probe = 0;
    my $deadline = XPerl::Async::IO::_deadline($timeout, \$probe);
    return _send(XPerl::Async::IO::_state($handle, SOCK_DGRAM), $payload, $target, $deadline, $probe);
}

sub _check_deadline ($deadline, $probe, $attempt, $operation) {
    die XPerl::Async::IO::_timeout_error($operation)
        if defined $deadline && XPerl::Task::_now() >= $deadline
            && !($probe && !$attempt);
}

async sub _receive ($state, $limit, $deadline, $probe) {
    XPerl::Async::IO::_claim($state, 'reader', 'udp_receive');
    defer { $state->set_reader(undef) }
    my $attempt = 0;
    my $remaining = _ATTEMPTS_PER_TURN;
    while (1) {
        XPerl::Async::IO::_check($state, 'udp_receive');
        _check_deadline($deadline, $probe, $attempt, 'udp_receive');
        if (!$remaining && !$probe) {
            cede;
            $remaining = _ATTEMPTS_PER_TURN;
            next;
        }
        --$remaining;
        ++$attempt;
        # One extra byte detects oversize without returning a truncated
        # application message. recv consumes that entire datagram.
        my $peer = CORE::recv($state->{handle}, my $bytes, $limit + 1, 0);
        if (defined $peer) {
            die _limit_error('udp_receive', $limit, length($bytes), 0)
                if length($bytes) > $limit;
            return {bytes => $bytes, peer => $peer};
        }
        my $errno = XPerl::Async::IO::_errno();
        die _limit_error('udp_receive', $limit, $limit + 1, 0)
            if $errno == EMSGSIZE;
        next if $errno == EINTR;
        die XPerl::Async::IO::_os_error('udp_receive', $errno)
            unless $errno == EAGAIN || $errno == EWOULDBLOCK;
        XPerl::Async::IO::_wait($state, XPerl::Task::_READ(), $deadline, 'udp_receive');
        $remaining = _ATTEMPTS_PER_TURN;
    }
}

async sub _send ($state, $bytes, $address, $deadline, $probe) {
    XPerl::Async::IO::_claim($state, 'writer', 'udp_send');
    defer { $state->set_writer(undef) }
    my $attempt = 0;
    my $remaining = _ATTEMPTS_PER_TURN;
    while (1) {
        XPerl::Async::IO::_check($state, 'udp_send');
        _check_deadline($deadline, $probe, $attempt, 'udp_send');
        if (!$remaining && !$probe) {
            cede;
            $remaining = _ATTEMPTS_PER_TURN;
            next;
        }
        --$remaining;
        ++$attempt;
        my ($count, $errno) = XPerl::Async::IO::_send_datagram_once($state, $bytes, $address);
        if (defined $count) {
            die XPerl::Async::IO::_error('udp_send', 'The datagram was only partially sent', 0, $count)
                if $count != length($bytes);
            return $count;
        }
        next if $errno == EINTR;
        die XPerl::Async::IO::_os_error('udp_send', $errno)
            unless $errno == EAGAIN || $errno == EWOULDBLOCK;
        XPerl::Async::IO::_wait($state, XPerl::Task::_WRITE(), $deadline, 'udp_send');
        $remaining = _ATTEMPTS_PER_TURN;
    }
}

sub close ($class, $handle) {
    return XPerl::Async::IO::_close_state(XPerl::Async::IO::_state($handle, SOCK_DGRAM));
}

1;

__END__

=head1 NAME

XPerl::Async::IO::UDP - asynchronous byte datagrams on borrowed sockets

=head1 SYNOPSIS

    use xperl;
    use IO::Socket::INET;
    use XPerl::Async::IO::UDP;

    my $server = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'udp',
    ) or die $!;
    my $client = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'udp',
    ) or die $!;
    binmode $_ for $server, $client;

    async sub reply ($socket) {
        my $packet = await XPerl::Async::IO::UDP->receive(
            $socket, 8192, 5,
        );
        return await XPerl::Async::IO::UDP->send(
            $socket, uc($packet->{bytes}), $packet->{peer}, 5,
        );
    }

    async sub main () {
        my $reply = reply($server);
        await XPerl::Async::IO::UDP->send(
            $client, 'ping', getsockname($server), 5,
        );
        my $packet = await XPerl::Async::IO::UDP->receive(
            $client, 8192, 5,
        );
        await $reply;
        return $packet->{bytes};
    }

    say run(main()); # PING
    close $client;
    close $server;

=head1 DESCRIPTION

Each C<receive($socket, $max_bytes, $timeout)> task consumes one datagram and
returns a hash containing C<bytes> and the packed C<peer> address from
C<recv>. The default receive limit is 65535 bytes. Zero-length datagrams are
ordinary messages, including with a receive limit of zero. They are never
interpreted as stream EOF. Addresses remain opaque socket addresses suitable
for a reply; callers create, bind and optionally connect their own sockets.

If the next datagram exceeds the limit, the operation consumes it and throws
C<ERROR_ASYNC_IO_LIMIT>. It never returns a truncated application message.
The diagnostic's C<requested> size is the observed prefix, which can be a
lower bound on the actual size. The full consumed length is unknown, so
C<progress_known> is false. At most C<$max_bytes + 1> bytes are read.

C<send($socket, $bytes, $address, $timeout)> sends one datagram and returns
its byte count. Omit the address, or pass C<undef>, for a connected socket.
Sending an empty string sends an actual empty datagram. Payloads are captured
as byte strings at the method call and limited to 65535 bytes; the operating
system or address family can impose a smaller limit. A partial send fails
without sending any remainder as another datagram. UDP does not guarantee
delivery, ordering or freedom from duplication. Success means the local
send was accepted, not that a remote application received it.

These operations borrow byte-oriented datagram sockets and leave them open
after success, timeout and cancellation. The socket remains nonblocking.
One receive and one send can be active concurrently on the same socket;
overlapping operations in the same direction are rejected. Raw stream,
buffered-stream and TLS helpers do not accept datagram sockets. Text and
custom PerlIO transformations are unsupported. Decode complete datagrams
in the application.

Timeouts are optional nonnegative seconds, measured from the method call.
Expiry is cooperative and ends that operation. Zero requests an immediate
syscall probe without waiting. Cancelling an operation removes its pending
readiness interest and releases its direction claim. It cannot retract a
datagram already sent or restore one already consumed. C<close($socket)>
explicitly closes the borrowed socket and wakes pending operations with
the existing handle-closed failure.

The readiness backend must support the socket on the current platform.
Sends use the raw I/O layer's SIGPIPE protection. If per-call and native
thread-local protection are both unavailable, sends in child interpreters
are rejected instead of changing the process-wide signal disposition.
This API is experimental and may change.

=head1 SEE ALSO

L<XPerl::Async::IO>, L<Socket>, L<perlasync>

=cut
