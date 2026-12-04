#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require XPerl::Task;
    skip_all('requires native completion and SSL') unless eval {
        XPerl::Task::_native_backend() && XPerl::Async::IO::UV::_identity_supported()
            && require IO::Socket::SSL;
    };
}
use v5.40;
use async;
use XPerl::Async::IO::TLS;
use XPerl::Task::Backend::Libuv;
use IO::Socket::INET;
use Socket qw(SOL_SOCKET SO_SNDBUF SO_RCVBUF);
use File::Spec;
use POSIX ();
no warnings qw(experimental::builtin redefine);
alarm 45;
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
my $certs = File::Spec->rel2abs('../cpan/IO-Socket-SSL/t/certs');
sub connection_pair () {
    my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1) or die $!;
    my $raw_client = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $listener->sockport) or die $!;
    my $raw_server = $listener->accept or die $!;
    setsockopt($raw_client, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    setsockopt($raw_server, SOL_SOCKET, SO_RCVBUF, pack('i', 16384)) or die $!;
    my $connect = async sub () {
        my $client = XPerl::Async::IO::TLS->client($raw_client, 'server.local',
            {SSL_ca_file => "$certs/test-ca.pem"}, 5);
        my $server = XPerl::Async::IO::TLS->server($raw_server,
            {SSL_cert_file => "$certs/server-cert.pem", SSL_key_file => "$certs/server-key.pem"}, 5);
        return [await $client, await $server];
    };
    return (@{run($connect->())}, $raw_client, $raw_server);
}
my ($client, $server, $raw_client, $raw_server) = connection_pair();
local *XPerl::Async::IO::TLS::_completion_stream = sub ($state) {
    ok(!$state->{engine_depth}, 'native submission starts outside the SSL engine guard');
    return XPerl::Task::Backend::Libuv::adopt_duplicate($state->{handle});
};
my $payload = "abc\0\xff" x 200000;
my @native_writes;
my $submit = \&XPerl::Task::Backend::Libuv::_submit;
local *XPerl::Task::Backend::Libuv::_submit = sub ($id, @args) {
    push @native_writes, [$id, $args[0]] if $args[1] == 2;
    return $submit->($id, @args);
};
my $work = async sub () {
    my $write = $client->write_all($payload, 15);
    my $state = $client->{state};
    my ($native_id, $physical);
    while (1) {
        die 'writer completed before backpressure' if $write->completed || $write->failed;
        my $pending = $state->{completion_write};
        $native_id = $pending && defined XPerl::Task::_get_token($pending)
            ? XPerl::Task::_sched_get_backend($XPerl::Task::SCHEDULER)->{tokens}{XPerl::Task::_get_token($pending)} : undef;
        $physical = defined $native_id ? XPerl::Task::Backend::Libuv::_observe_write($native_id) : undef;
        last if $physical && !$physical->[0] && $physical->[3];
        await XPerl::Task->delay(0);
    }
    ok(!$physical->[0], 'ciphertext output is physically pending');
    my $reply = $server->write_all('reverse traffic', 5);
    is(await $client->read(100, 5), 'reverse traffic',
        'peer input decrypts while native ciphertext output is blocked');
    $physical = XPerl::Task::Backend::Libuv::_observe_write($native_id);
    ok($physical && !$physical->[0] && $physical->[3],
        'the read did not need the native writer to finish');
    await $reply;
    my $read = (async sub () {
        my $bytes = '';
        while (length($bytes) < length($payload)) {
            my $part = await $server->read(65536, 15);
            die 'early EOF' unless length $part;
            $bytes .= $part;
        }
        return $bytes;
    })->();
    return [await $write, await $read];
};
my $result = run($work->());
is($result->[0], length($payload), 'native ciphertext writes retain plaintext progress');
is($result->[1], $payload, 'ciphertext prefixes are acknowledged exactly once');
ok(@native_writes > 0, 'the public TLS operation used the native completion path');
ok(!exists $client->{state}{completion_write}, 'successful output consumes its retained completion');
my $owner = $client->{state}{completion_stream}{id};
my $before = @native_writes;
{
    my $write = \&XPerl::Async::IO::_write_once;
    my $blocked;
    local *XPerl::Async::IO::_write_once = sub ($state, @args) {
        return (undef, Errno::EAGAIN()) if $state == $client->{state} && !$blocked++;
        return $write->($state, @args);
    };
    is(run($client->write_all('later run', 5)), 9, 'the native stream owner survives a later run');
}
ok(@native_writes > $before && $native_writes[-1][1] == $owner,
    'a new native write reuses the same owner in the later run');
is(run($server->read(100, 5)), 'later run', 'later input follows the original ciphertext exactly');
my $shutdown = async sub () {
    my $a = $client->shutdown(5);
    my $b = $server->shutdown(5);
    return [await $a, await $b];
};
is(join(',', @{run($shutdown->())}), '1,1', 'authenticated shutdown works after native output');
is(XPerl::Async::IO::UV::_stats()->[0], 0, 'TLS shutdown retires logical and native requests');
XPerl::Async::IO::UV::_reset();

for my $case (qw(cancel timeout replacement native_failure)) {
    my ($client, $server, $handle) = connection_pair();
    my ($reader, $writer);
    if ($case eq 'replacement') { pipe($reader, $writer) or die $! }
    my $wire_read = \&XPerl::Async::IO::TLS::_wire_read;
    local *XPerl::Async::IO::TLS::_wire_read = sub ($state, $length) {
        return (undef, '', Errno::EAGAIN())
            if $case eq 'native_failure' && $state == $client->{state};
        return $wire_read->($state, $length);
    };
    my $advance = 0;
    my $clock = \&XPerl::Task::_now;
    local *XPerl::Task::_now = sub () { $clock->() + $advance };
    my $work = async sub () {
        my $write = $client->write_all($payload, 5);
        while (1) {
            die 'writer ended before the lifecycle probe' if $write->completed || $write->failed;
            my $pending = $client->{state}{completion_write};
            my $id = $pending && defined XPerl::Task::_get_token($pending)
                ? XPerl::Task::_sched_get_backend($XPerl::Task::SCHEDULER)->{tokens}{XPerl::Task::_get_token($pending)} : undef;
            my $row = defined $id ? XPerl::Task::Backend::Libuv::_observe_write($id) : undef;
            last if $row && !$row->[0] && $row->[3];
            await XPerl::Task->delay(0);
        }
        if ($case eq 'cancel') { $write->cancel }
        elsif ($case eq 'timeout') { $advance = 10 }
        elsif ($case eq 'native_failure') { $server->close }
        else { POSIX::dup2(fileno($writer), fileno($handle)) >= 0 or die $! }
        eval { await $write };
        return ${^ERROR_OBJ};
    };
    my $error = run($work->());
    my $code = $case eq 'cancel' ? 'ERROR_ASYNC_TASK_CANCELLED'
        : $case eq 'timeout' ? 'ERROR_ASYNC_IO_TIMEOUT'
        : $case eq 'native_failure' ? 'ERROR_ASYNC_IO_LIBUV' : 'ERROR_ASYNC_IO_FAILURE';
    ok($error->has_diagnostic($code), "$case retains its structured TLS failure");
    if ($case eq 'native_failure') {
        my $details = XPerl::Async::IO::_details($error);
        ok($details->{operation} eq 'TLS write' && $details->{transferred} > 0,
            'a native wire failure retains public plaintext progress separately');
    }
    if ($case eq 'replacement') {
        close $writer;
        is(syswrite($handle, 'r'), 1, 'native cleanup leaves the replacement descriptor open');
        my $byte;
        is(sysread($reader, $byte, 1), 1, 'the replacement remains usable after a parked native write');
        is($byte, 'r', 'native retirement does not close or redirect the replacement');
        close $handle;
    }
    else { ok(!defined fileno($handle), "$case closes the original TLS socket") }
    $server->close;
    XPerl::Task::Backend::Libuv::_pump(0);
    is(XPerl::Async::IO::UV::_stats()->[0], 0, "$case physically retires native output before reset");
    XPerl::Async::IO::UV::_reset();
}

SKIP: {
    skip('requires PerlIO::via', 1) unless eval { require PerlIO::via; 1 };
    {
        package PerlIO::via::TLSCloseFailure;
        our ($failure, $calls);
        sub PUSHED { bless {}, shift }
        sub FILENO {
            if ($failure) { ++$calls; die $failure }
            return fileno($_[-1]);
        }
    }
    my ($client, $server, $handle) = connection_pair();
    my $exception = XPerl::Async::IO::_error('TLS close', 'Injected descriptor callback failure');
    local $PerlIO::via::TLSCloseFailure::failure;
    local $PerlIO::via::TLSCloseFailure::calls = 0;
    my $work = async sub () {
        my $write = $client->write_all($payload, 5);
        while (!$client->{state}{completion_write}) { await XPerl::Task->delay(0) }
        my $read = $client->read(1, 5);
        await XPerl::Task->delay(0);
        binmode($handle, ':via(TLSCloseFailure)') or die $!;
        $PerlIO::via::TLSCloseFailure::failure = $exception;
        my $ok = eval { $client->close; 1 };
        my $error = ${^ERROR_OBJ};
        $PerlIO::via::TLSCloseFailure::failure = undef;
        eval { await $read };
        eval { await $write };
        return !$ok && builtin::refaddr($error) == builtin::refaddr($exception)
            && $read->failed && $write->failed && !$client->{state}{ssl}
            && !keys(%{$client->{state}{waiters}})
            && $PerlIO::via::TLSCloseFailure::calls >= 2;
    };
    my $cleaned = run($work->());
    binmode($handle, ':pop') or die $!;
    close $handle;
    $server->close;
    XPerl::Task::Backend::Libuv::_pump(0);
    ok($cleaned && !XPerl::Async::IO::UV::_stats()->[0],
        'throwing descriptor callbacks preserve the exception and finish independent TLS cleanup');
    XPerl::Async::IO::UV::_reset();
}
alarm 0;
done_testing;
