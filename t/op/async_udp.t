#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('B');
}
use xperl;
use IO::Socket::INET;
use XPerl::Async::IO::UDP;

$SIG{ALRM} = sub { die "async UDP test timed out\n" };
alarm 30;

sub socket_pair () {
    my @sockets;
    for (1 .. 2) {
        my $socket = IO::Socket::INET->new(
            LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'udp',
        ) or die $!;
        binmode $socket or die $!;
        push @sockets, $socket;
    }
    return @sockets;
}

{
    my ($client, $server) = socket_pair();
    my $address = getsockname($server);
    my $payload = 'first';
    my $send = XPerl::Async::IO::UDP->send($client, $payload, $address, 1);
    $payload = 'changed';
    my $main = async sub () {
        is(await $send, 5, 'send returns the accepted datagram byte count');
        my $packet = await XPerl::Async::IO::UDP->receive($server, 32, 1);
        is($packet->{bytes}, 'first', 'send captures its payload before the task starts');
        is($packet->{peer}, getsockname($client), 'receive returns the packed peer address');
        await XPerl::Async::IO::UDP->send($server, 'reply', $packet->{peer}, 1);
        is((await XPerl::Async::IO::UDP->receive($client, 32, 1))->{bytes}, 'reply',
            'the peer address can be used to reply');
        await XPerl::Async::IO::UDP->send($client, 'a', $address, 1);
        await XPerl::Async::IO::UDP->send($client, 'bc', $address, 1);
        is((await XPerl::Async::IO::UDP->receive($server, 32, 1))->{bytes}, 'a', 'the first packet keeps its boundary');
        is((await XPerl::Async::IO::UDP->receive($server, 32, 1))->{bytes}, 'bc', 'the second packet is a separate receive');
        is(await XPerl::Async::IO::UDP->send($client, '', $address, 1), 0, 'sending no bytes emits an empty datagram');
        is((await XPerl::Async::IO::UDP->receive($server, 0, 1))->{bytes}, '', 'an empty datagram is an item with a zero limit');
        ok(defined fileno($client) && defined fileno($server), 'successful operations leave borrowed sockets open');
    };
    run($main->());
    close $client;
    close $server;
}

{
    my ($client, $server) = socket_pair();
    CORE::connect($client, getsockname($server)) or die $!;
    my $main = async sub () {
        is(await XPerl::Async::IO::UDP->send($client, 'connected', undef, 1), 9,
            'connected datagram sockets can omit the destination');
        is((await XPerl::Async::IO::UDP->receive($server, 32, 1))->{bytes}, 'connected',
            'a connected send arrives as one datagram');
    };
    run($main->());
    close $client;
    close $server;
}

{
    my ($client, $server) = socket_pair();
    my $main = async sub () {
        my $pending = XPerl::Async::IO::UDP->receive($server, 32);
        cede;
        my $failure;
        try { await XPerl::Async::IO::UDP->receive($server, 32) }
        catch ($cause, $exception) { $failure = $exception }
        like("$failure", qr/Another reader operation is active/, 'a second receiver cannot take the first claim');
        ok(!$pending->failed && !$pending->completed, 'the first receiver stays pending');
        $pending->cancel;
        await XPerl::Async::IO::UDP->send($client, 'kept', getsockname($server), 1);
        is((await XPerl::Async::IO::UDP->receive($server, 32, 1))->{bytes}, 'kept',
            'cancelling a pending receive releases its claim without consuming a packet');
        try { await XPerl::Async::IO::UDP->receive($server, 32, 0) }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'), 'an empty zero-time receive reports timeout');
        ok(defined fileno($server), 'timeout and cancellation leave the borrowed socket open');
    };
    run($main->());
    close $client;
    close $server;
}

{
    my ($client, $server) = socket_pair();
    my $expired = XPerl::Async::IO::UDP->receive($server, 32, 0.001);
    CORE::send($client, 'available', 0, getsockname($server)) == 9 or die $!;
    my $main = async sub () {
        await XPerl::Task->delay(0.005);
        my $failure;
        try { await $expired }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'), 'positive deadlines include time before enrollment');
        is((await XPerl::Async::IO::UDP->receive($server, 32, 0))->{bytes}, 'available',
            'an expired undriven operation leaves the queued packet for an immediate probe');
    };
    run($main->());
    close $client;
    close $server;
}

{
    my ($client, $server) = socket_pair();
    my $main = async sub () {
        await XPerl::Async::IO::UDP->send($client, 'oversize', getsockname($server), 1);
        await XPerl::Async::IO::UDP->send($client, 'ok', getsockname($server), 1);
        my $failure;
        try { await XPerl::Async::IO::UDP->receive($server, 3, 1) }
        catch ($cause, $exception) { $failure = $exception }
        my $diagnostic = $failure->find_diagnostic('ERROR_ASYNC_IO_LIMIT',
            resource => 'datagram_bytes', limit => 3);
        ok($diagnostic && !defined $diagnostic->transferred, 'oversized datagrams report a typed limit with unknown full progress');
        is((await XPerl::Async::IO::UDP->receive($server, 3, 1))->{bytes}, 'ok',
            'an oversized receive discards the entire datagram without a truncated remainder');
        try { XPerl::Async::IO::UDP->send($client, 'x' x 65536, getsockname($server)) }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_IO_LIMIT', limit => 65535),
            'an oversized send is rejected before retaining a task');
        try { XPerl::Async::IO::UDP->send($client, "\x{100}", getsockname($server)) }
        catch ($cause, $exception) { $failure = $exception }
        like("$failure", qr/defined byte string/, 'wide text is rejected as a datagram payload');
        try { XPerl::Async::IO::UDP->receive($server, -1) }
        catch ($cause, $exception) { $failure = $exception }
        like("$failure", qr/receive limit/, 'invalid receive limits fail before enrollment');
        try { XPerl::Async::IO->read($server, 32) }
        catch ($cause, $exception) { $failure = $exception }
        like("$failure", qr/Only stream sockets/, 'stream operations still reject datagram sockets');
    };
    run($main->());
    close $client;
    close $server;
}

{
    my ($client, $server) = socket_pair();
    my $main = async sub () {
        my $read = XPerl::Async::IO::UDP->receive($server, 32);
        cede;
        ok(XPerl::Async::IO::UDP->close($server), 'UDP close explicitly closes the socket');
        my $failure;
        try { await $read }
        catch ($cause, $exception) { $failure = $exception }
        like("$failure", qr/closed|replaced/, 'explicit close wakes pending receives with the handle failure');
    };
    run($main->());
    close $client;
}

SKIP: {
    require Config;
    skip('requires SIGPIPE', 3) unless $Config::Config{sig_name} =~ /\bPIPE\b/;
    my ($client, $server) = socket_pair();
    CORE::connect($client, getsockname($server)) or die $!;
    skip('datagram write shutdown is unavailable', 3) unless CORE::shutdown($client, 1);
    my $signals = 0;
    local $SIG{PIPE} = sub { ++$signals };
    my $handler = $SIG{PIPE};
    my $main = async sub () {
        my $failure;
        try { await XPerl::Async::IO::UDP->send($client, 'closed', undef, 1) }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE'),
            'a shut down datagram sender reports its system error');
        is($signals, 0, 'a failed datagram send does not raise SIGPIPE');
        is($SIG{PIPE}, $handler, 'a failed datagram send preserves the application signal handler');
    };
    run($main->());
    close $client;
    close $server;
}

alarm 0;
done_testing();
