#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all('requires native SIGPIPE protection and SSL') unless eval {
        require XPerl::Async::IO::Worker;
        require IO::Socket::SSL;
        XPerl::Async::IO::Worker::_sigpipe_available();
    };
}
use strict;
use warnings;
use async;
use XPerl::Async::IO::TLS;
use XPerl::Async::IO::QueuedWriter;
use XPerl::Async::IO::BufferedReader;
use IO::Socket::INET ();
use File::Spec ();
use POSIX qw(SIGPIPE SIG_BLOCK SIG_UNBLOCK SIG_SETMASK);
use Socket qw(SOL_SOCKET SO_SNDBUF);
no warnings 'experimental::builtin';
$SIG{ALRM} = sub { die "async TLS test timed out\n" };
alarm 90;
my $certs = File::Spec->rel2abs('../cpan/IO-Socket-SSL/t/certs');
my %server_options = (SSL_cert_file => "$certs/server-cert.pem", SSL_key_file => "$certs/server-key.pem");
my %client_options = (SSL_ca_file => "$certs/test-ca.pem");

sub pair () {
    my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
        Listen => 5, ReuseAddr => 1) or die $!;
    my $client = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $listener->sockport) or die $!;
    my $server = $listener->accept or die $!;
    return ($client, $server);
}
async sub connect_pair ($client, $server, $hostname = 'server.local') {
    my $ct = XPerl::Async::IO::TLS->client($client, $hostname, \%client_options, 2);
    my $st = XPerl::Async::IO::TLS->server($server, \%server_options, 2);
    return [await $ct, await $st];
}
sub failure ($task) {
    return undef if eval { run($task); 1 };
    return $@;
}

{
    my ($raw_client, $raw_server) = pair();
    my ($client, $server) = @{run(connect_pair($raw_client, $raw_server))};
    my $expected = join '', map { "frame $_\n" } 1 .. 40;
    my $main = async sub () {
        my $writer = XPerl::Async::IO::QueuedWriter->new($client,
            capacity => 2, max_buffer_bytes => 32, write_timeout => 2);
        my $reader = XPerl::Async::IO::BufferedReader->new($server, max_buffer_bytes => 32);
        my $consumer = async sub () {
            my $bytes = '';
            $bytes .= await $reader->read_until("\n", 2) while length($bytes) < length($expected);
            return $bytes;
        };
        my $received = $consumer->();
        await $writer->enqueue("frame $_\n") for 1 .. 40;
        is(await $writer->finish, length($expected), 'queued TLS output reports written bytes');
        is(await $received, $expected, 'queued TLS output preserves frame order');
        await $server->write_all(pack('N', 5) . 'reply', 2);
        my $reply_reader = XPerl::Async::IO::BufferedReader->new($client);
        is(await $reply_reader->read_frame(2), 'reply',
            'finishing queued output keeps TLS usable for framed input');
    };
    run($main->());
    $client->close;
    $server->close;
}

{
    my ($raw_client, $raw_server) = pair();
    my $pair = run(connect_pair($raw_client, $raw_server));
    my ($client, $server) = @$pair;
    isa_ok($client, 'XPerl::Async::IO::TLS');
    isa_ok($server, 'XPerl::Async::IO::TLS');
    is(run($client->write_all("abc\0def")), 7, 'TLS writes binary data');
    is(run($server->read(1)), 'a', 'TLS can return a partial read');
    is(run($server->read(6, .1)), "bc\0def", 'buffered plaintext is read without another readiness event');
    is(run($server->write('reply')), 5, 'TLS write returns a byte count');
    is(run($client->read(5)), 'reply', 'encrypted traffic works in both directions');
    is(run($client->read(0)), '', 'a zero-length read does not wait');
    is(run($client->write_all('')), 0, 'an empty write makes no network call');
    my $ok = eval { XPerl::Async::IO->read($raw_client, 1); 1 };
    ok(!$ok && XPerl::Async::IO::_diagnostic($@), 'raw reads reject an SSL socket');
    my $both = async sub () {
        my $a = $client->shutdown(2);
        my $b = $server->shutdown(2);
        await $a;
        await $b;
        return 1;
    };
    ok(run($both->()), 'both peers exchange close notifications cooperatively');
    ok(!defined fileno($raw_client) && !defined fileno($raw_server), 'TLS shutdown closes both transports');
    ok($client->close && $server->close, 'closing an already closed TLS connection is harmless');
}

{
    my ($client, $server) = pair();
    my $error = failure(connect_pair($client, $server, 'wrong.example'));
    isa_ok($error, 'XPerl::Exception');
    like("$error", qr/(?:certificate|verify|hostname)/i, 'hostname verification failure is reported');
    ok(!defined fileno($client), 'a failed handshake closes the client transport');
    ok(!defined fileno($server), 'run cleanup closes the other unfinished handshake');
}
{
    my ($client, $server) = pair();
    my $error = failure(XPerl::Async::IO::TLS->client($client, 'server.local', \%client_options, .01));
    like("$error", qr/timed out/, 'a stalled handshake respects its deadline');
    ok(!defined fileno($client), 'a timed-out handshake closes the transport');
    close $server;
}
{
    my ($client, $server) = pair();
    my $raw_task = XPerl::Async::IO->read($client, 1);
    my $pair = run(connect_pair($client, $server));
    my $error = failure($raw_task);
    like("$error", qr/belongs to its TLS/, 'a raw task created before upgrade cannot consume TLS bytes');
    $_->close for @$pair;
}
{
    my ($client, $server) = pair();
    my $work = async sub () {
        my $raw = XPerl::Async::IO->read($client, 1);
        await XPerl::Task->delay(.001);
        my $tls = XPerl::Async::IO::TLS->client($client, 'server.local', \%client_options, 1);
        my $ok = eval { await $tls; 1 };
        my $error = $@;
        $raw->cancel;
        return !$ok && "$error" =~ /raw I\/O operation is active/;
    };
    ok(run($work->()), 'upgrade rejects an active raw read');
    close $client;
    close $server;
}
{
    my ($client, $server) = pair();
    my $pair = run(connect_pair($client, $server));
    my $error = failure($pair->[0]->read(1, .01));
    like("$error", qr/timed out/, 'a TLS read respects its deadline');
    ok(!defined fileno($client), 'a failed data operation closes its transport');
    $pair->[1]->close;
}
{
    my ($client, $server) = pair();
    my $pair = run(connect_pair($client, $server));
    my $work = async sub () {
        my $read = $pair->[0]->read(1);
        await XPerl::Task->delay(.001);
        $read->cancel;
        return $read->failed;
    };
    ok(run($work->()), 'a suspended TLS read can be cancelled');
    ok(!defined fileno($client), 'cancellation closes the TLS connection');
    $pair->[1]->close;
}
{
    my ($client, $server) = pair();
    my $pair = run(connect_pair($client, $server));
    undef $pair;
    ok(!defined fileno($client) && !defined fileno($server), 'abandoned connection objects release their transports');
}

SKIP: {
    # Windows stat reports no device or inode for sockets and pipes, so the
    # driver cannot tell a descriptor replaced by dup2 from the original.
    skip('Windows descriptors have no stat identity', 4) if $^O eq 'MSWin32';
    my ($raw_client, $raw_server) = pair();
    my ($client, $server) = @{run(connect_pair($raw_client, $raw_server))};
    pipe(my $reader, my $writer) or die $!;
    my $work = async sub () {
        my $read = $client->read(1, 2);
        await XPerl::Task->delay(0);
        POSIX::dup2(fileno($writer), fileno($raw_client)) >= 0 or die $!;
        eval { await $read };
        return ${^ERROR_OBJ};
    };
    my $error = run($work->());
    ok($error->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
        'replacing a parked TLS descriptor fails its original operation');
    close $writer;
    is(syswrite($raw_client, 'r'), 1, 'TLS cleanup leaves a replacement descriptor open');
    my $byte;
    is(sysread($reader, $byte, 1), 1, 'the replacement descriptor remains usable');
    is($byte, 'r', 'cleanup does not redirect or discard replacement output');
    close $raw_client;
    $server->close;
}

SKIP: {
    skip('requires PerlIO::via', 2) unless eval { require PerlIO::via; 1 };
    {
        package PerlIO::via::TLSCleanupThrow;
        our $failure;
        sub PUSHED { bless {}, shift }
        sub FILENO {
            die $failure if $failure;
            return fileno($_[-1]);
        }
    }
    my ($raw_client, $raw_server) = pair();
    my ($client, $server) = @{run(connect_pair($raw_client, $raw_server))};
    my $exception = XPerl::Async::IO::_error('TLS close', 'Injected descriptor callback failure');
    local $PerlIO::via::TLSCleanupThrow::failure;
    my $work = async sub () {
        my $read = $client->read(1, 2);
        await XPerl::Task->delay(0);
        binmode($raw_client, ':via(TLSCleanupThrow)') or die $!;
        $PerlIO::via::TLSCleanupThrow::failure = $exception;
        eval { $client->close };
        my $error = ${^ERROR_OBJ};
        $PerlIO::via::TLSCleanupThrow::failure = undef;
        eval { await $read };
        return [$error, $read->failed && !$client->{state}{ssl}
            && !keys(%{$client->{state}{waiters}})];
    };
    my $result = run($work->());
    is(builtin::refaddr($result->[0]), builtin::refaddr($exception),
        'TLS close preserves an exception from descriptor identification');
    ok($result->[1], 'descriptor identification failure does not strand independent TLS cleanup');
    binmode($raw_client, ':pop') or die $!;
    close $raw_client;
    $server->close;
}

{
    my ($raw_client, $raw_server) = pair();
    setsockopt($raw_client, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    my $pair = run(connect_pair($raw_client, $raw_server));
    my ($client, $server) = @$pair;
    my $bytes = "abc\0\xff" x 100000;
    my $work = async sub () {
        my $writer = $client->write_all($bytes, 5);
        my $reader = (async sub () {
            my $received = '';
            while (length($received) < length($bytes)) {
                my $part = await $server->read(4096, 5);
                die 'early TLS EOF' unless length($part);
                $received .= $part;
            }
            return $received;
        })->();
        return [await $writer, await $reader];
    };
    my $result = run($work->());
    is($result->[0], length($bytes), 'a full TLS write resumes under socket backpressure');
    is($result->[1], $bytes, 'partial SSL writes preserve every unconsumed byte');
    $client->close;
    $server->close;
}
{
    my ($raw_client, $raw_server) = pair();
    setsockopt($raw_client, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    my $pair = run(connect_pair($raw_client, $raw_server));
    # No one reads, so the write stalls once the socket buffer is full. The
    # timeout must still leave time for the first write on a busy machine.
    my $error = failure($pair->[0]->write_all('x' x 1000000, .25));
    isa_ok($error, 'XPerl::Exception');
    ok(XPerl::Async::IO::_details($error)->{transferred} > 0 && XPerl::Async::IO::_details($error)->{transferred} < 1000000,
        'a write timeout reports known accepted bytes');
    ok(!defined fileno($raw_client), 'a timed-out partial write closes the transport');
    $pair->[1]->close;
}

{
    my ($raw_client, $raw_server) = pair();
    my $pair = run(connect_pair($raw_client, $raw_server));
    my ($client, $server) = @$pair;
    my $work = async sub () {
        my $read = $client->read(1, 2);
        await XPerl::Task->delay(.001);
        my $ok = eval { await $client->read(1); 1 };
        my $error = $@;
        await $server->write('a');
        my $byte = await $read;
        my $count = await $client->write('b');
        return [$ok, $error, $byte, $count, await $server->read(1)];
    };
    my $result = run($work->());
    ok(!$result->[0] && XPerl::Async::IO::_diagnostic($result->[1]), 'a second TLS reader raises a typed error');
    like("$result->[1]", qr/Another TLS reader operation is active/, 'the overlap diagnostic identifies the conflict');
    is($result->[2], 'a', 'the original TLS read remains usable after overlap rejection');
    ok($result->[3] == 1 && $result->[4] eq 'b', 'a subsequent TLS write remains usable');
    $client->close;
    $server->close;
}

# Windows has neither signal masks nor SIGPIPE, and the guard is empty there.
SKIP: {
    skip(q{requires POSIX signal masks}, 6) if $^O eq q{MSWin32};

# A throwing Perl callback must not leave SIGPIPE blocked on this thread.
{
    my ($before, $after) = (POSIX::SigSet->new, POSIX::SigSet->new);
    POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $before);
    my $exception = bless {}, 'TLSCallbackFailure';
    my $ok = eval { XPerl::Async::IO::TLS::_attempt(sub { die $exception }); 1 };
    my $error = $@;
    POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $after);
    ok(!$ok && $error == $exception, 'an SSL callback exception retains its identity');
    is($after->ismember(SIGPIPE), $before->ismember(SIGPIPE), 'a throwing callback restores the SIGPIPE mask');
}

SKIP: {
    skip 'requires ithreads', 1 unless $Config::Config{useithreads};
    fresh_perl_is(<<'CHILD', 'protected', {}, 'a broken peer cannot kill a child interpreter with SIGPIPE');
use XPerl::Async::IO::TLS;
use XPerl::Async::IO::Worker;
use threads ();
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
$SIG{PIPE} = 'DEFAULT';
my $child = threads->create(sub {
    socketpair(my $a, my $b, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    close $b;
    my $result = XPerl::Async::IO::TLS::_attempt(sub { CORE::syswrite($a, 'x') });
    return !defined $result->[0] ? 'protected' : 'wrong';
});
print $child->join;
CHILD
}

fresh_perl_is(<<'CHILD', 'pending:blocked', {}, 'a signal pending before the guard is preserved');
use XPerl::Async::IO::Worker;
use POSIX qw(SIGPIPE SIG_BLOCK SIG_UNBLOCK);
my $set = POSIX::SigSet->new(SIGPIPE);
POSIX::sigprocmask(SIG_BLOCK, $set);
kill SIGPIPE, $$;
my $guard = XPerl::Async::IO::Worker::_sigpipe_guard() or die $!;
XPerl::Async::IO::Worker::_sigpipe_release($guard);
my $pending = POSIX::SigSet->new;
POSIX::sigpending($pending);
my $mask = POSIX::SigSet->new;
POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $mask);
print($pending->ismember(SIGPIPE) ? 'pending' : 'lost');
print($mask->ismember(SIGPIPE) ? ':blocked' : ':unblocked');
$SIG{PIPE} = 'IGNORE';
POSIX::sigprocmask(SIG_UNBLOCK, $set);
CHILD

fresh_perl_is(<<'CHILD', 'clear:blocked', {}, 'a broken write does not leave a fresh SIGPIPE pending');
use XPerl::Async::IO::TLS;
use XPerl::Async::IO::Worker;
use POSIX qw(SIGPIPE SIG_BLOCK SIG_UNBLOCK);
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
my $set = POSIX::SigSet->new(SIGPIPE);
POSIX::sigprocmask(SIG_BLOCK, $set);
socketpair(my $a, my $b, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
close $b;
XPerl::Async::IO::TLS::_attempt(sub { CORE::syswrite($a, 'x') });
my $pending = POSIX::SigSet->new;
POSIX::sigpending($pending);
my $mask = POSIX::SigSet->new;
POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $mask);
print($pending->ismember(SIGPIPE) ? 'pending' : 'clear');
print($mask->ismember(SIGPIPE) ? ':blocked' : ':unblocked');
$SIG{PIPE} = 'IGNORE';
POSIX::sigprocmask(SIG_UNBLOCK, $set);
CHILD

fresh_perl_is(<<'CHILD', 'eof:pending:blocked', {}, 'real TLS EOF and shutdown preserve a pending SIGPIPE');
use async;
use XPerl::Async::IO::TLS;
use POSIX qw(SIGPIPE SIG_BLOCK SIG_UNBLOCK);
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use File::Spec;
no warnings 'experimental::builtin';
alarm 10;
my $certs = File::Spec->rel2abs('../cpan/IO-Socket-SSL/t/certs');
socketpair(my $a, my $b, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
my $set = POSIX::SigSet->new(SIGPIPE);
POSIX::sigprocmask(SIG_BLOCK, $set);
kill SIGPIPE, $$;
async sub work () {
    my $ct = XPerl::Async::IO::TLS->client($a, 'server.local', {SSL_ca_file => "$certs/test-ca.pem"}, 2);
    my $st = XPerl::Async::IO::TLS->server($b, {
        SSL_cert_file => "$certs/server-cert.pem", SSL_key_file => "$certs/server-key.pem"}, 2);
    my $client = await $ct;
    my $server = await $st;
    my $cs = $client->shutdown(2);
    my $first = await $server->read(1, 2);
    my $again = await $server->read(1, 2);
    my $ss = $server->shutdown(2);
    await $cs;
    await $ss;
    return !length($first) && !length($again);
}
print(run(work()) ? 'eof' : 'wrong');
my $pending = POSIX::SigSet->new;
POSIX::sigpending($pending);
my $mask = POSIX::SigSet->new;
POSIX::sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $mask);
print($pending->ismember(SIGPIPE) ? ':pending' : ':lost');
print($mask->ismember(SIGPIPE) ? ':blocked' : ':unblocked');
$SIG{PIPE} = 'IGNORE';
POSIX::sigprocmask(SIG_UNBLOCK, $set);
alarm 0;
CHILD
}

{
    my ($client, $server) = pair();
    my $pair = run(connect_pair($client, $server));
    $pair->[0]->close;
    my $error = failure($pair->[1]->read(1, 1));
    isa_ok($error, 'XPerl::Exception');
    ok(!defined fileno($server), 'an abrupt close fails instead of returning clean TLS EOF');
}

{
    my ($client, $server) = pair();
    my $error = failure(XPerl::Async::IO::TLS->client($client, 'server.local',
        {SSL_ca_file => "$certs/missing-ca.pem"}, 1));
    ok(defined $error, 'certificate configuration failures reach the caller');
    ok(!defined fileno($client), 'certificate setup failure closes the owned transport');
    close $server;
}


async sub read_exact ($connection, $length) {
    my $bytes = '';
    while (length($bytes) < $length) {
        my $part = await $connection->read(4096, 5);
        die 'early TLS EOF' unless length($part);
        $bytes .= $part;
    }
    return $bytes;
}

{
    my ($a, $b) = pair();
    setsockopt($_, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $! for ($a, $b);
    my ($client, $server) = @{run(connect_pair($a, $b))};
    my ($left, $right) = ("a\0\xff" x 200000, "b\0\xfe" x 200000);
    my $work = async sub () {
        my $aw = $client->write_all($left, 5);
        my $bw = $server->write_all($right, 5);
        my $ar = read_exact($client, length($right));
        my $br = read_exact($server, length($left));
        return [await $aw, await $bw, await $ar, await $br];
    };
    my $result = run($work->());
    is($result->[0], length($left), 'the client completes a write while reading');
    is($result->[1], length($right), 'the server completes a write while reading');
    is($result->[2], $right, 'client input survives simultaneous bidirectional backpressure');
    is($result->[3], $left, 'server input survives simultaneous bidirectional backpressure');
    ok(length($client->{state}{out}) == 0 && length($server->{state}{out}) == 0,
        'successful writes leave no ciphertext waiting for a later run');
    $client->close;
    $server->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    run($client->write_all('a single record'));
    my $read = \&XPerl::Async::IO::TLS::_wire_read;
    my $calls = 0;
    no warnings 'redefine';
    local *XPerl::Async::IO::TLS::_wire_read = sub ($state, $length) {
        return (undef, '', Errno::EAGAIN()) if ++$calls == 2;
        return $read->($state, $calls == 1 ? 7 : $length);
    };
    is(run($server->read(100, 1)), 'a single record',
        'a record split inside its body needs no following record to complete');
    ok($calls >= 3, 'the split record crosses a would-block result');
    $client->close;
    $server->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    my $now = \&XPerl::Task::_now;
    my $write = \&XPerl::Async::IO::_write_once;
    my $elapsed = 0;
    no warnings 'redefine';
    local *XPerl::Task::_now = sub { $now->() + $elapsed };
    local *XPerl::Async::IO::_write_once = sub ($state, $bytes, $offset) {
        my @result = $write->($state, $bytes, $offset);
        $elapsed += 1 if defined $result[0] && $result[0] > 0;
        return @result;
    };
    my $error = failure($client->write_all('x' x 1048576, .1));
    like("$error", qr/timed out/, 'continuous wire progress cannot evade an absolute deadline');
    is(XPerl::Async::IO::_details($error)->{operation}, 'TLS write', 'progress deadline errors identify the public operation');
    ok(XPerl::Async::IO::_details($error)->{transferred} > 0 && XPerl::Async::IO::_details($error)->{transferred} < 1048576,
        'progress deadline errors retain accepted plaintext bytes');
    $server->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    my $write = \&XPerl::Async::IO::_write_once;
    no warnings 'redefine';
    local *XPerl::Async::IO::_write_once = sub ($state, $bytes, $offset) {
        return (length($bytes) - $offset, 0) if $state == $client->{state};
        return $write->($state, $bytes, $offset);
    };
    my $work = async sub () {
        my $writer = $client->write_all('x' x 1000000);
        my $observer = (async sub () { return !$writer->completed })->();
        await $writer;
        return await $observer;
    };
    ok(run($work->()), 'a continuously writable TLS connection yields to other tasks');
    $client->close;
    $server->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    my $original = \&Net::SSLeay::read;
    no warnings 'redefine';
    local *Net::SSLeay::read = sub {
        $client->close;
        return $original->(@_);
    };
    my $error = failure($client->read(1, 1));
    isa_ok($error, 'XPerl::Exception');
    ok(!defined fileno($a), 'close during an SSL callback defers freeing the borrowed SSL object');
    $server->close;
}

{
    my ($a, $b) = pair();
    setsockopt($a, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    my ($client, $server) = @{run(connect_pair($a, $b))};
    my ($reader, $writer);
    my $work = async sub () {
        $reader = $client->read(1, 2);
        $writer = $client->write_all('x' x 1000000, 2);
        await XPerl::Task->delay(.001);
        $reader->cancel;
        eval { await $writer };
        return $reader->failed && $writer->failed;
    };
    ok(run($work->()), 'cancelling one direction terminates a blocked operation in the other');
    ok(!defined fileno($a), 'duplex cancellation closes its transport');
    $server->close;
}

{
    my ($raw_client, $raw_server) = pair();
    my ($client, $server) = @{run(connect_pair($raw_client, $raw_server))};
    my $work = async sub () {
        # The connection owns this read. Request observers only wait for its
        # result, so losing one observer must not cancel the shared transport.
        my $read = $server->read(3, 2);
        my $first = (async sub () { return await $read })->();
        my $second = (async sub () { return await $read })->();
        await XPerl::Task->delay(0);
        is($first->state, 'waiting', 'a logical TLS observer waits for the connection read');
        is($second->state, 'waiting', 'its sibling observes the same pending TLS read');
        is($read->state, 'waiting', 'the connection-owned TLS read has already suspended');
        $first->cancel;
        ok(!$read->failed && !$read->completed, 'observer cancellation leaves the shared TLS read pending');
        ok(defined fileno($raw_server), 'observer cancellation leaves the TLS transport open');
        is(await $client->write_all('abc', 2), 3, 'the peer can still send encrypted input');
        is(await $second, 'abc', 'the surviving observer receives the shared plaintext');
        ok($first->failed, 'the cancelled logical observer stays failed');
        my $next = $server->read(3, 2);
        await $client->write_all('xyz', 2);
        is(await $next, 'xyz', 'the shared TLS pump remains usable for the next read');
        my $client_close = $client->shutdown(2);
        my $server_close = $server->shutdown(2);
        await $client_close;
        await $server_close;
        return 1;
    };
    ok(run($work->()), 'logical request cancellation preserves connection-owned TLS work');
}

for my $background (0, 1) {
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    my $write = \&XPerl::Async::IO::_write_once;
    my $read = \&XPerl::Async::IO::TLS::_wire_read;
    my $calls = 0;
    no warnings 'redefine';
    # This fixture injects syscall errors. Native completion failures have
    # their own fixture, since they bypass the second syscall attempt.
    local *XPerl::Async::IO::TLS::_completion_writes = sub ($state) { return 0 };
    local *XPerl::Async::IO::_write_once = sub ($state, $bytes, $offset) {
        if ($state == $client->{state}) {
            return (undef, $background && ++$calls == 1 ? Errno::EAGAIN() : Errno::EIO());
        }
        return $write->($state, $bytes, $offset);
    };
    local *XPerl::Async::IO::TLS::_wire_read = sub ($state, $length) {
        return (undef, '', Errno::EAGAIN()) if $state == $client->{state};
        return $read->($state, $length);
    };
    my $error = failure($client->write('x' x 100, 1));
    is(XPerl::Async::IO::_details($error)->{operation}, 'TLS write', 'wire errors identify the public write operation');
    is(XPerl::Async::IO::_details($error)->{errno}, Errno::EIO(), 'wire errors preserve their numeric errno');
    is(XPerl::Async::IO::_details($error)->{transferred}, 100, 'wire errors retain the accepted plaintext count');
    my ($context) = reverse grep { $_->code eq 'NOTE_ASYNC_IO_OPERATION' } @{$error->contents};
    ok($context, 'wire failure includes a public operation-context diagnostic');
    my %public = map { $_->{name} => $_->{value} } @{$context->params};
    is($public{operation}, 'TLS write', 'public inspection identifies the logical write');
    ok($public{progress_known} && $public{transferred} == 100,
        'public diagnostic parameters expose accepted plaintext progress');
    $server->close;
}

{
    require File::Temp;
    my $certificate = do {
        open my $in, '<', "$certs/server-cert.pem" or die $!;
        local $/;
        <$in>;
    };
    my $chain = File::Temp->new(DIR => '.', UNLINK => 1);
    print {$chain} $certificate x 300;
    my $filename = File::Spec->rel2abs($chain->filename);
    close $chain or die $!;
    my ($a, $b) = pair();
    # Building a 300-certificate flight is slow under sanitizers and load.
    # The limit, not the deadline, must end this handshake.
    my $work = async sub () {
        my $client = XPerl::Async::IO::TLS->client($a, 'server.local', \%client_options, 20);
        my $server = XPerl::Async::IO::TLS->server($b,
            {SSL_cert_file => $filename, SSL_key_file => "$certs/server-key.pem"}, 20);
        return await $server;
    };
    my $error = failure($work->());
    like("$error", qr/Ciphertext output exceeds its buffer limit/,
        'an oversized certificate flight fails instead of retaining unlimited ciphertext');
    ok(!defined fileno($a) && !defined fileno($b), 'a rejected flight releases both handshake transports');
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    my $now = \&XPerl::Task::_now;
    my $write = \&XPerl::Async::IO::_write_once;
    my ($elapsed, $calls) = (0, 0);
    no warnings 'redefine';
    local *XPerl::Task::_now = sub { $now->() + $elapsed };
    local *XPerl::Async::IO::_write_once = sub { ++$calls; return $write->(@_) };
    my $task = $client->write_all('x' x 65536, .1);
    $elapsed = 1;
    my $error = failure($task);
    like("$error", qr/timed out/, 'a positive timeout can expire before its task starts');
    is($calls, 0, 'an expired queued write makes no socket write attempt');
    is(XPerl::Async::IO::_details($error)->{transferred}, 0, 'an expired queued write accepts no plaintext');
    $server->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    is(run($client->write('ready', 0)), 5, 'a zero timeout permits immediate TLS write progress');
    is(run($server->read(5, 0)), 'ready', 'a zero-timeout read processes an immediately available record');
    $client->close;
    $server->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    run($server->write('q'));
    my $native = $client->{state}{ssl}->_get_ssl_object;
    my $read = \&Net::SSLeay::read;
    my $issued = 0;
    no warnings 'redefine';
    local *Net::SSLeay::read = sub {
        my @result = $read->(@_);
        # Model a successful native read which produces control output too.
        # The close notification is real TLS data, not a fabricated frame.
        if (!$issued && $_[0] == $native && defined $result[0] && length($result[0])) {
            Net::SSLeay::shutdown($native);
            $issued = 1;
        }
        return @result;
    };
    is(run($client->read(1, 1)), 'q', 'a successful read can generate TLS control output');
    ok($issued && !length($client->{state}{out}), 'the last read flushes its control output before returning');
    is(run($server->read(1, 1)), '', 'the peer receives that notification in a separate run');
    $client->close;
    $server->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    run($server->write('x'));
    my $checkpoint = \&XPerl::Async::IO::TLS::_checkpoint;
    my $read = \&Net::SSLeay::read;
    my ($checks, $native_reads) = (0, 0);
    no warnings 'redefine';
    local *XPerl::Async::IO::TLS::_checkpoint = sub {
        await XPerl::Task->delay(0) if $_[1] eq 'TLS read' && ++$checks == 2;
        return $checkpoint->(@_);
    };
    local *Net::SSLeay::read = sub {
        die 'read entered during a pending write retry' if ($client->{state}{retry_owner} // '') eq 'writer';
        ++$native_reads;
        return $read->(@_);
    };
    my $work = async sub () {
        my $reader = $client->read(1, 2);
        my $owner = (async sub () {
            $client->{state}{retry_owner} = 'writer';
            await XPerl::Task->delay(0);
            my $deferred = !$native_reads;
            delete $client->{state}{retry_owner};
            XPerl::Async::IO::TLS::_changed($client->{state});
            return $deferred;
        })->();
        return [await $reader, await $owner];
    };
    my $result = run($work->());
    is($result->[0], 'x', 'a reader resumes after retry ownership is released');
    ok($result->[1], 'fairness yields precede the final SSL ownership check');
    $client->close;
    $server->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    my $write = \&XPerl::Async::IO::_write_once;
    no warnings 'redefine';
    local *XPerl::Async::IO::_write_once = sub ($state, $bytes, $offset) {
        substr($bytes, 0, 1, "\xff") if $state == $client->{state};
        return $write->($state, $bytes, $offset);
    };
    my $read = \&Net::SSLeay::read;
    my $error_string = \&Net::SSLeay::ERR_error_string;
    my $native_errno;
    local *Net::SSLeay::read = sub {
        my @result = $read->(@_);
        $native_errno = 0 + $! unless defined $result[0];
        return @result;
    };
    local *Net::SSLeay::ERR_error_string = sub {
        $! = Errno::EIO();
        return $error_string->(@_);
    };
    run($client->write('bad record'));
    my $error = failure($server->read(100, 1));
    isa_ok($error, 'XPerl::Exception');
    is(XPerl::Async::IO::_details($error)->{operation}, 'TLS read', 'a malformed record identifies the failed read');
    like("$error", qr/SSL read error/, 'a native protocol failure reaches the caller');
    is(XPerl::Async::IO::_details($error)->{errno}, $native_errno, 'TLS errors retain errno while formatting diagnostics');
    ok(!defined fileno($b), 'a malformed record closes its transport');
    $client->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    my $exception = bless {}, 'TLSNativeFailure';
    no warnings 'redefine';
    local *Net::SSLeay::read = sub { die $exception };
    my $error = failure($server->read(1, 1));
    is(builtin::refaddr($error), builtin::refaddr($exception),
        'an exception from a native call retains its original reference');
    ok(!defined fileno($b), 'an exception from a native call closes its transport');
    $client->close;
}

{
    my ($a, $b) = pair();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    no warnings 'redefine';
    local *Net::SSLeay::read = sub {
        $server->{state}{ssl}->stop_SSL(SSL_no_shutdown => 1);
        return ('', 0);
    };
    my $error = failure($server->read(1, 1));
    isa_ok($error, 'XPerl::Exception');
    like("$error", qr/SSL session ended during a data call/,
        'losing the native owner does not count as authenticated EOF');
    ok(!defined fileno($b), 'losing the native owner closes the transport');
    $client->close;
}

alarm 0;

# TLS takes over a stream only while no layer holds input it has read
# ahead. These use TLS objects, so they live here with the other TLS tests.
SKIP: {
    require Config;
    skip('requires Unix socketpair', 4) unless $Config::Config{d_sockpair};
    socketpair(my $local, my $peer, Socket::AF_UNIX(), Socket::SOCK_STREAM(), Socket::PF_UNSPEC())
        or die $!;
    my $upgrade = XPerl::Async::IO::TLS->client($local, 'localhost', {}, 0);
    syswrite($peer, 'abc') == 3 or die $!;
    is(run(XPerl::Async::IO->read_bytes($local, 1, 0)), 'a', 'input can arrive after a TLS task is created');
    my $ok = eval { XPerl::Async::IO::TLS->client($local, 'localhost', {}, 0); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
        'TLS task creation rejects existing read-ahead');
    $ok = eval { run($upgrade); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
        'a deferred TLS upgrade rechecks read-ahead before taking ownership');
    is(run(XPerl::Async::IO->read_bytes($local, 2, 0)), 'bc', 'rejected TLS takeover leaves the stream usable');
    XPerl::Async::IO->close_now($_) for ($local, $peer);
}

# Code that runs while the SSL object is borrowed, such as a signal
# handler, can call back into the same connection. Each operation must
# fail with a typed error, queue behind the active one, or close the
# connection cleanly. None may enter OpenSSL on the borrowed object.
{
    require Config;
    my $usr1 = grep { $_ eq 'USR1' } split ' ', $Config::Config{sig_name};
    my %expect = (
        read => 'Another TLS reader operation is active',
        shutdown => 'A TLS I/O operation is active',
    );
    for my $case (qw(read write shutdown close)) {
        my ($a, $b) = pair();
        my ($client, $server) = @{run(connect_pair($a, $b))};
        my $original = \&Net::SSLeay::read;
        my ($inner, $inner_error, $entered);
        my $close = sub { $client->close };
        local $SIG{USR1} = $close if $usr1;
        my ($got, $error);
        {
            no warnings 'redefine';
            local *Net::SSLeay::read = sub {
                unless ($entered++) {
                    if ($case eq 'read') { $inner = $client->read(1, 1) }
                    elsif ($case eq 'write') { $inner = $client->write('y', 1) }
                    elsif ($case eq 'shutdown') { $inner = $client->shutdown(1) }
                    else {
                        # Deliver the signal while still inside the borrowed
                        # call. Windows cannot signal its own process, so
                        # there the handler's code runs directly.
                        if ($usr1) { kill 'USR1', $$ } else { $close->() }
                        my $spin = 0;
                        $spin++ for 1 .. 1000;
                    }
                }
                return $original->(@_);
            };
            my $outer = async sub () {
                # Send the input only once the nested operation has run. A
                # nested operation starts on a later scheduler turn, and
                # if the bytes were already there the borrowed read could
                # finish first and leave a nested read nothing to refuse.
                my $read = $client->read(5, 1);
                for (1 .. 200) {
                    last if $entered && (!$inner || $inner->completed || $inner->failed);
                    await XPerl::Task->delay(0.01);
                }
                my $peer = $server->write('hello', 1);
                my $bytes = await $read;
                await $peer;
                # Settle the nested operation in this run. A later run would
                # find it already cancelled by this run's cleanup.
                if ($inner) {
                    my $ok = eval { await $inner; 1 };
                    $inner_error = $ok ? '' : "$@";
                }
                return $bytes;
            };
            $error = failure($outer->()) // '';
            $got = $error ? undef : 'hello';
        }
        if ($case eq 'close') {
            like($error, qr/TLS connection closed/, 'closing from a signal handler fails the borrowed read');
            ok(!defined fileno($a), 'and closes the transport after the borrow ends');
        }
        else {
            is($got, 'hello', "a reentrant $case leaves the borrowed read intact");
            if ($case eq 'write') {
                ok(!$inner_error, 'the reentrant write runs as its own task afterwards');
            }
            else {
                like($inner_error, qr/\Q$expect{$case}\E/, "the reentrant $case is refused");
            }
        }
        eval { $client->close };
        eval { $server->close };
    }
}

done_testing();
