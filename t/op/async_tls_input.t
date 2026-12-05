#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require XPerl::Task;
    skip_all('requires native completion and SSL') unless eval {
        XPerl::Task::_native_backend() && require IO::Socket::SSL;
    };
}
use v5.40;
use async;
use XPerl::Async::IO::TLS;
use XPerl::Task::Backend::Libuv;
use IO::Socket::INET;
use Socket qw(SOL_SOCKET SO_SNDBUF SO_RCVBUF IPPROTO_TCP TCP_NODELAY AF_UNIX SOCK_STREAM PF_UNSPEC);
use File::Spec;
use Errno qw(EAGAIN);
no warnings qw(redefine experimental::builtin);
alarm 60;
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
local *XPerl::Async::IO::TLS::_completion_reads = sub ($state) { 1 };
local *XPerl::Async::IO::TLS::_completion_stream = sub ($state) {
    die 'submission inside the SSL engine' if $state->{engine_depth};
    return XPerl::Task::Backend::Libuv::adopt_duplicate($state->handle);
};
my $certs = File::Spec->rel2abs('../cpan/IO-Socket-SSL/t/certs');

sub connection_pair ($small = 0, $local = 0) {
    my ($a, $b);
    if ($local) { socketpair($a, $b, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $! }
    else {
        my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
            Listen => 1, ReuseAddr => 1) or die $!;
        $a = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $listener->sockport) or die $!;
        $b = $listener->accept or die $!;
        setsockopt($b, IPPROTO_TCP, TCP_NODELAY, pack('i', 1)) or die $!;
    }
    if ($small) {
        setsockopt($a, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
        setsockopt($b, SOL_SOCKET, SO_RCVBUF, pack('i', 16384)) or die $!;
    }
    my $connect = async sub () {
        my $client = XPerl::Async::IO::TLS->client($a, 'server.local', {SSL_ca_file => "$certs/test-ca.pem"}, 5);
        my $server = XPerl::Async::IO::TLS->server($b,
            {SSL_cert_file => "$certs/server-cert.pem", SSL_key_file => "$certs/server-key.pem"}, 5);
        return [await $client, await $server];
    };
    return (@{run($connect->())}, $a, $b);
}

sub retired ($label) {
    XPerl::Task::Backend::Libuv::_pump(0);
    is(XPerl::Async::IO::UV::_stats()->[0], 0, "$label retires native requests before reset");
    XPerl::Async::IO::UV::_reset();
}

sub idle_race ($kind, $boundary) {
    my $label = "$kind $boundary cancellation";
    my ($client, $server, $a, $b) = connection_pair();
    my ($ciphertext, $blocked, $injected, $retained) = ('', 0, 0, 0);
    my $raw_write = \&XPerl::Async::IO::_write_once;
    local *XPerl::Async::IO::_write_once = sub ($state, $bytes, $offset) {
        if ($state == $server->{state}) {
            $ciphertext .= substr($bytes, $offset);
            return (length($bytes) - $offset, 0);
        }
        return (undef, EAGAIN) if $state == $client->{state} && !$blocked++;
        return $raw_write->($state, $bytes, $offset);
    };
    my $inject = sub ($read) {
        return if $injected++;
        if ($kind eq 'bytes') {
            syswrite($b, $ciphertext) == length($ciphertext) or die $!;
        }
        elsif ($kind eq 'eof') { CORE::shutdown($b, 1) or die $! }
        else { $server->close }
        XPerl::Task::_poll_io(0, 1);
        $retained = $read->completed || $read->failed;
    };
    my $idle = \&XPerl::Async::IO::TLS::_idle_input;
    local *XPerl::Async::IO::TLS::_idle_input = sub ($state) {
        my $read = $state->{completion_read};
        $inject->($read) if $boundary eq 'before' && $state == $client->{state}
            && $read && !$read->completed && !$read->failed && length($ciphertext);
        return $idle->($state);
    };
    my $cancel = \&XPerl::Task::cancel;
    local *XPerl::Task::cancel = sub ($task, @args) {
        my $read = $client->{state}{completion_read};
        $inject->($read) if $boundary eq 'during' && $read
            && builtin::refaddr($task) == builtin::refaddr($read)
            && !$read->completed && !$read->failed && length($ciphertext);
        return $cancel->($task, @args);
    };
    my $first = async sub () {
        await $server->write_all('saved first record', 5);
        await $client->write_all('request', 5);
        return 1;
    };
    ok(run($first->()), "$label completes the last operation of the first run");
    my $held = $client->{state}{completion_read};
    ok($injected && $retained && $held && ($held->completed || $held->failed),
        "$label retains its terminal source across idle cleanup and run teardown");
    {
        local *XPerl::Async::IO::_write_once = $raw_write;
        local *XPerl::Async::IO::TLS::_completion_reads = sub ($state) { 0 };
        if ($kind eq 'bytes') {
            is(run($client->read(100, 0)), 'saved first record',
                "$label recovers the retained record once without waiting");
            is(run($server->read(100, 5)), 'request', "$label preserves outgoing traffic");
            run($server->write_all('following record', 5));
            is(run($client->read(100, 5)), 'following record',
                "$label keeps native selection and input order in the later run");
            my $finish = async sub () {
                my $peer = $server->shutdown(5);
                is(await $client->read(100, 5), '', "$label observes authenticated EOF");
                await $client->shutdown(5);
                await $peer;
            };
            run($finish->());
        }
        else {
            my $ok = eval { run($client->read(100, 5)); 1 };
            my $error = ${^ERROR_OBJ};
            my $code = $kind eq 'eof' ? 'ERROR_ASYNC_IO_FAILURE' : 'ERROR_ASYNC_IO_LIBUV';
            ok(!$ok && $error->has_diagnostic($code),
                "$label preserves unauthenticated EOF or the genuine native failure");
            $client->close;
            $server->close;
        }
    }
    retired($label);
}

for my $kind (qw(bytes eof error)) {
    idle_race($kind, $_) for qw(before during);
}

{
    my ($client, $server) = connection_pair();
    my $write = \&XPerl::Async::IO::_write_once;
    my $blocked;
    local *XPerl::Async::IO::_write_once = sub ($state, @args) {
        return (undef, EAGAIN) if $state == $client->{state} && !$blocked++;
        return $write->($state, @args);
    };
    my $exception = XPerl::Async::IO::_error('TLS idle', 'Injected idle cleanup failure');
    my $cancel = \&XPerl::Task::cancel;
    my $injected;
    local *XPerl::Task::cancel = sub ($task, @args) {
        my $read = $client->{state}{completion_read};
        my $target = $read && builtin::refaddr($task) == builtin::refaddr($read);
        my $result = $cancel->($task, @args);
        die $exception if $target && !$injected++;
        return $result;
    };
    my $ok = eval { run($client->write_all('request', 5)); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && $injected && $error->has_diagnostic('ERROR_ASYNC_IO_FAILURE',
        message => 'Injected idle cleanup failure'),
        'failure after idle cancellation preserves the original exception');
    ok($client->{state}->closed, 'interrupted idle cleanup closes the connection before reuse');
    $server->close;
    retired('idle cleanup failure');
}

sub pending_probe ($phase) {
    my ($client, $server, $a, $b) = connection_pair(1);
    my $ciphertext = '';
    my $raw_write = \&XPerl::Async::IO::_write_once;
    local *XPerl::Async::IO::_write_once = sub ($state, $bytes, $offset) {
        if ($state == $server->{state}) {
            $ciphertext .= substr($bytes, $offset);
            return (length($bytes) - $offset, 0);
        }
        return $raw_write->($state, $bytes, $offset);
    };
    my $wire = \&XPerl::Async::IO::TLS::_wire_read;
    my $injected = 0;
    local *XPerl::Async::IO::TLS::_wire_read = sub ($state, $length) {
        if ($state == $client->{state} && exists($state->{clocks}{'TLS read'})
            && $state->{clocks}{'TLS read'}{probe} && !$injected++) {
            syswrite($b, $ciphertext) == length($ciphertext) or die $!;
        }
        return $wire->($state, $length);
    };
    my $engine = \&XPerl::Async::IO::TLS::_engine;
    my $published;
    local *XPerl::Async::IO::TLS::_engine = sub ($state, $action, @args) {
        my $result = $engine->($state, $action, @args);
        if ($phase eq 'published' && $state == $client->{state} && $injected && !$published++) {
            die 'probe entered inside the SSL engine' if $state->{engine_depth};
            XPerl::Task::_poll_io(0, 1);
            my $source = $state->{completion_read};
            ok($source && $source->completed,
                'the source is published before the production zero-time check');
        }
        return $result;
    };
    my $work = async sub () {
        await $server->write_all('ready native record', 5);
        my $write = $client->write_all('x' x (8 * 1024 * 1024), 5);
        my $source;
        while (1) {
            $source = $client->{state}{completion_read};
            last if $source && !$source->completed && !$source->failed;
            die 'writer ended before the pending-read probe' if $write->completed || $write->failed;
            await XPerl::Task->delay(0);
        }
        is(await $client->read(100, 0), 'ready native record',
            "$phase zero-time reader processes an existing native request");
        ok($injected && $source->completed, "$phase existing native source delivers the injected record");
        $write->cancel;
    };
    run($work->());
    $server->close;
    retired("$phase zero-time probe");
}
pending_probe($_) for qw(pending published);

for my $bad (undef, [], "\x{100}", 'x' x 65537) {
    my ($client, $server) = connection_pair();
    run($server->write_all('input', 5));
    my $wire = \&XPerl::Async::IO::TLS::_wire_read;
    my $injected;
    local *XPerl::Async::IO::TLS::_wire_read = sub ($state, $length) {
        my $read = $state->{completion_read};
        XPerl::Task::_set_value($read, $bad) if $state == $client->{state} && $read && $read->completed && !$injected++;
        return $wire->($state, $length);
    };
    my $ok = eval { run($client->read(100, 5)); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && $injected && $error->has_diagnostic('ERROR_ASYNC_IO_FAILURE',
        message => 'Native input has an invalid byte result'),
        'invalid native input fails before it becomes BIO data or wire EOF');
    ok($client->{state}->closed, 'invalid input closes the connection before any retry');
    $server->close;
    retired('invalid input');
}

{
    my ($client, $server) = connection_pair();
    run($server->write_all('handoff record', 5));
    my $feed = \&Net::SSLeay::BIO_write;
    my ($injected, $owned);
    my $exception = XPerl::Async::IO::_error('TLS transport', 'Injected input handoff failure');
    local *Net::SSLeay::BIO_write = sub ($bio, $bytes) {
        if (defined($client->{state}{rbio}) && $bio == $client->{state}{rbio} && !$injected++) {
            $owned = $client->{state}{completion_read} && $client->{state}{completion_read}->completed;
            $feed->($bio, $bytes);
            die $exception;
        }
        return $feed->($bio, $bytes);
    };
    my $ok = eval { run($client->read(100, 5)); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && $owned && $error->has_diagnostic('ERROR_ASYNC_IO_FAILURE',
        message => 'Injected input handoff failure'),
        'the native task owns its prefix through an interrupted BIO handoff');
    $ok = eval { run($client->read(100, 5)); 1 };
    ok(!$ok && $client->{state}->closed, 'a failed handoff cannot replay the input');
    $server->close;
    retired('interrupted handoff');
}

{
    my ($client, $server) = connection_pair(0, 1);
    is(run($client->write_all("local\0\xff", 5)), 7, 'native Unix-domain TLS output preserves binary bytes');
    is(run($server->read(100, 5)), "local\0\xff", 'native Unix-domain TLS input preserves binary bytes');
    my $finish = async sub () {
        my $a = $client->shutdown(5);
        my $b = $server->shutdown(5);
        return [await $a, await $b];
    };
    is(join(',', @{run($finish->())}), '1,1', 'native Unix-domain TLS shutdown remains authenticated');
    retired('Unix-domain TLS');
}

alarm 0;
done_testing;
