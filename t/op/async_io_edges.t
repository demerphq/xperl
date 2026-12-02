#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('B');
    skip_all('requires POSIX pipes') if $^O eq 'MSWin32' || !$Config::Config{d_pipe};
}
use v5.40;
use async;
use XPerl::Async::IO;
use IO::Socket::INET;
use Socket qw(AF_INET SOCK_STREAM SOL_SOCKET SO_SNDBUF SO_RCVBUF sockaddr_in inet_aton);
no warnings 'experimental::builtin';
alarm 60;

sub endpoints ($kind) {
    if ($kind eq 'pipe') {
        pipe(my $reader, my $writer) or die $!;
        binmode($writer, ':raw:pop') or die $!;
        return ($reader, $writer);
    }
    my $listener = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 4,
    ) or die $!;
    setsockopt($listener, SOL_SOCKET, SO_RCVBUF, pack('i', 4096)) or die $!;
    socket(my $writer, AF_INET, SOCK_STREAM, 0) or die $!;
    setsockopt($writer, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    my $address = sockaddr_in($listener->sockport, inet_aton('127.0.0.1'));
    my $root = async sub () {
        my $accept = XPerl::Async::IO->accept($listener, 2);
        await XPerl::Async::IO->connect($writer, $address, 2);
        return await $accept;
    };
    my $reader = run($root->());
    binmode($writer, ':raw:pop') or die $!;
    XPerl::Async::IO->close_now($listener);
    return ($reader, $writer);
}

for my $kind (qw(pipe TCP)) {
    my ($reader, $writer) = endpoints($kind);
    is(run(XPerl::Async::IO->write($writer, 'a', 0)), 1,
        "$kind zero-time write sends immediately available bytes");
    run(XPerl::Async::IO->_readable($reader, 2));
    is(run(XPerl::Async::IO->read($reader, 1, 0)), 'a',
        "$kind zero-time read returns immediately available bytes");
    my $ok = eval { run(XPerl::Async::IO->read($reader, 1, 0)); 1 };
    ok(!$ok && XPerl::Async::IO::_diagnostic($@)->code eq 'ERROR_ASYNC_IO_TIMEOUT',
        "$kind empty zero-time read reports a timeout");
    XPerl::Async::IO->close_now($_) for ($reader, $writer);

    ($reader, $writer) = endpoints($kind);
    my $payload = '01234567' x (512 * 1024);
    my $count = run(XPerl::Async::IO->write($writer, $payload, 0));
    ok($count > 0 && $count < length($payload),
        "$kind write succeeds with a short count under backpressure");
    XPerl::Async::IO->close_now($writer);
    my $received = '';
    while (1) {
        my $part = run(XPerl::Async::IO->read($reader, 65536, 2));
        last unless length($part);
        $received .= $part;
    }
    is($received, substr($payload, 0, $count),
        "$kind short write delivers exactly its reported prefix");
    XPerl::Async::IO->close_now($reader);

    ($reader, $writer) = endpoints($kind);
    # Fill without a reader. TCP acknowledgments can briefly free more send
    # space, so allow progress until a call actually encounters backpressure.
    my $timeout;
    for (1..256) {
        $ok = eval { run(XPerl::Async::IO->write($writer, $payload, 0)); 1 };
        if (!$ok) {
            $timeout = $@;
            last;
        }
    }
    ok($timeout && XPerl::Async::IO::_diagnostic($timeout)->code eq 'ERROR_ASYNC_IO_TIMEOUT',
        "$kind blocked zero-time write reports a timeout");
    is($timeout ? XPerl::Async::IO::_diagnostic($timeout)->transferred : undef, 0,
        "$kind blocked write reports no progress in that call");
    XPerl::Async::IO->close_now($writer);
    XPerl::Async::IO->close_now($reader);
}

{
    my ($server, $client) = endpoints('TCP');
    ok(defined fileno($server), 'accepted socket survives its original run');
    my $root = async sub () {
        my $read = XPerl::Async::IO->read($server, 4, 2);
        await XPerl::Task->delay(0);
        is($read->state, 'waiting', 'accepted socket read parks in the later run');
        await XPerl::Async::IO->write_all($client, 'next', 2);
        return await $read;
    };
    is(run($root->()), 'next', 'accepted socket can park and read in a later run');
    XPerl::Async::IO->close_now($server);
    is(run(XPerl::Async::IO->read($client, 1, 2)), '',
        'closing the accepted socket delivers EOF in another run');
    XPerl::Async::IO->close_now($client);
}

alarm 0;
done_testing();
