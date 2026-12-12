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
use XPerl::Task::Backend::Poll;
use IO::Socket::INET;
use IO::Select;
use File::Spec;
use Errno qw(EAGAIN ENOMEM EBADF);
use POSIX ();
no warnings qw(redefine experimental::builtin);
alarm 60;
my $certs = File::Spec->rel2abs('../cpan/IO-Socket-SSL/t/certs');

sub sockets () {
    my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1) or die $!;
    my $a = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $listener->sockport) or die $!;
    return ($a, $listener->accept // die $!);
}

async sub connect_pair ($a, $b) {
    my $client = XPerl::Async::IO::TLS->client($a, 'server.local', {SSL_ca_file => "$certs/test-ca.pem"}, 5);
    my $server = XPerl::Async::IO::TLS->server($b,
        {SSL_cert_file => "$certs/server-cert.pem", SSL_key_file => "$certs/server-key.pem"}, 5);
    # Settle both, so a failure on one side is not left unobserved when
    # the other side fails first.
    my $settled = await XPerl::Task->all_settled($client, $server);
    return [map { $_->result } @$settled];
}

sub pipe_owner () {
    pipe(my $reader, my $writer) or die $!;
    return XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
}

unless (XPerl::Async::IO::UV::_identity_supported()) {
    my ($a, $b) = sockets();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    ok(!$client->{state}{completion_input_selected}
        && !$server->{state}{completion_input_selected},
        'inexact native identities select readiness for both endpoints');
    is(run($client->write_all('readiness', 5)), 9, 'readiness writes on this build');
    is(run($server->read(100, 5)), 'readiness', 'readiness reads on this build');
    $_->close for ($client, $server);
    alarm 0;
    done_testing;
    exit;
}

my @held = map { pipe_owner() } 1..15;
my ($a, $b) = sockets();
my $limits = 0;
local $SIG{__EXCEPT__} = sub ($error) {
    ++$limits if $error->has_diagnostic('ERROR_ASYNC_IO_LIMIT');
};
my ($client, $server) = @{run(connect_pair($a, $b))};
ok($client->{state}{completion_input_selected}, 'the first endpoint takes the final native slot');
ok(!$server->{state}{completion_input_selected}, 'capacity selects readiness for the other endpoint');
is($limits, 0, 'normal capacity selection emits no exception');
is(XPerl::Async::IO::UV::_stats()->[10], 16, 'selection retains the bounded native stream count');
is(run($client->write_all('native to readiness', 5)), 19, 'the native endpoint writes through mixed selection');
is(run($server->read(100, 5)), 'native to readiness', 'the readiness endpoint receives the native record');
is(run($server->write_all('readiness to native', 5)), 19, 'the readiness endpoint writes through mixed selection');
is(run($client->read(100, 5)), 'readiness to native', 'the native endpoint receives the readiness record');

XPerl::Task::Backend::Libuv::close_stream(pop @held);
pipe(my $probe_reader, my $probe_writer) or die $!;
ok(!defined XPerl::Task::Backend::Libuv::try_adopt_duplicate($probe_reader, 1),
    'logical close does not release a native slot before physical retirement');
XPerl::Task::Backend::Libuv::_pump_ready();
{
    my $adopt = \&XPerl::Async::IO::TLS::_completion_stream;
    my $attempts = 0;
    local *XPerl::Async::IO::TLS::_completion_stream = sub ($state) { ++$attempts; $adopt->($state) };
    my $write = \&XPerl::Async::IO::_write_once;
    my $blocked;
    local *XPerl::Async::IO::_write_once = sub ($state, @args) {
        return (undef, EAGAIN) if $state == $server->{state} && !$blocked++;
        return $write->($state, @args);
    };
    is(run($server->write_all('still readiness', 5)), 15, 'a freed slot does not change existing output');
    is($attempts, 0, 'backpressure does not reconsider the stored readiness choice');
    ok(!$server->{state}{completion_input_selected}, 'input keeps its original readiness choice');
    is(run($client->read(100, 5)), 'still readiness', 'the mixed connection remains usable');
}
my ($later_a, $later_b) = sockets();
my ($later_client, $later_server) = @{run(connect_pair($later_a, $later_b))};
ok($later_client->{state}{completion_input_selected}, 'a later upgrade takes the retired native slot');
ok(!$later_server->{state}{completion_input_selected}, 'the later peer uses readiness when capacity fills again');
$_->close for ($client, $server, $later_client, $later_server);
XPerl::Task::Backend::Libuv::close_stream($_) for @held;
@held = ();
XPerl::Task::Backend::Libuv::_pump_ready();
is(XPerl::Async::IO::UV::_stats()->[10], 0, 'all stream owners physically retire before reset');
XPerl::Async::IO::UV::_reset();

SKIP: {
    skip('requires PerlIO::via', 5) unless eval { require PerlIO::via; 1 };
    {
        package PerlIO::via::FillNativeCapacity;
        our ($fill, $calls);
        sub PUSHED { bless {}, shift }
        sub FILENO {
            my $fd = fileno($_[-1]);
            $fill->() if ++$calls == 2;
            return $fd;
        }
    }
    my @owners = map { pipe_owner() } 1..15;
    local $PerlIO::via::FillNativeCapacity::calls = 0;
    local $PerlIO::via::FillNativeCapacity::fill = sub { push @owners, pipe_owner() };
    pipe(my $reader, my $writer) or die $!;
    binmode($reader, ':via(FillNativeCapacity)') or die $!;
    my $before = $limits;
    my $stream = XPerl::Task::Backend::Libuv::try_adopt_duplicate($reader, 1);
    ok(!defined $stream, 'capacity filled by a descriptor callback refuses the actual adoption');
    is($PerlIO::via::FillNativeCapacity::calls, 2, 'capacity changes after the facade validates its handle');
    is($limits, $before, 'racing capacity refusal emits no exception');
    syswrite($writer, 'x') == 1 or die $!;
    sysread($reader, my $byte, 1) == 1 or die $!;
    is($byte, 'x', 'refused adoption leaves the original endpoint usable');
    is(XPerl::Async::IO::UV::_stats()->[10], 16, 'refused adoption neither adds nor releases a native owner');
    XPerl::Task::Backend::Libuv::close_stream($_) for @owners;
    @owners = ();
    XPerl::Task::Backend::Libuv::_pump_ready();
    XPerl::Async::IO::UV::_reset();
}

{
    local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Poll->new };
    my ($a, $b) = sockets();
    my ($client, $server) = @{run(connect_pair($a, $b))};
    ok(!$client->{state}{completion_input_selected} && !$server->{state}{completion_input_selected},
        'the actual Poll backend selects readiness despite native availability');
    ok(!XPerl::Async::IO::UV::_has_service(), 'Poll handshakes create no native stream service');
    $_->close for ($client, $server);
}

{
    my ($a, $b) = sockets();
    local *XPerl::Async::IO::TLS::_completion_family = sub ($state) { -1 };
    my ($client, $server) = @{run(connect_pair($a, $b))};
    ok(!$client->{state}{completion_input_selected} && !$server->{state}{completion_input_selected},
        'an ineligible socket family selects readiness');
    is(XPerl::Async::IO::UV::_stats()->[10], 0, 'ineligible families create no native stream owners');
    $_->close for ($client, $server);
    XPerl::Async::IO::UV::_reset();
}

{
    my ($a, $b) = sockets();
    local *XPerl::Async::IO::UV::_identity_supported = sub () { 0 };
    my ($client, $server) = @{run(connect_pair($a, $b))};
    ok(!$client->{state}{completion_input_selected} && !$server->{state}{completion_input_selected},
        'unrepresentable native identity widths select readiness');
    is(XPerl::Async::IO::UV::_stats()->[10], 0, 'identity fallback creates no native stream owners');
    $_->close for ($client, $server);
    XPerl::Async::IO::UV::_reset();
}

{
    my ($a, $b) = sockets();
    local *XPerl::Async::IO::TLS::_completion_stream = sub ($state) {
        die XPerl::Async::IO::_os_error('adopt', ENOMEM, 0);
    };
    my $ok = eval { run(connect_pair($a, $b)); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && $error->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE', operation => 'adopt', errno => ENOMEM),
        'real adoption failures remain visible rather than selecting readiness');
    my $details = XPerl::Async::IO::_details($error);
    ok($details->{operation} eq 'TLS handshake' && $details->{transferred} == 0,
        'adoption failure preserves handshake context and zero plaintext progress');
    ok(!defined fileno($a) && !defined fileno($b), 'failed upgrade closes the owned transports');
}

{
    my ($a, $b) = sockets();
    my $task = XPerl::Async::IO::TLS->client($a, 'server.local', {SSL_ca_file => "$certs/test-ca.pem"}, 1);
    my $clock = \&XPerl::Task::_now;
    local *XPerl::Task::_now = sub () { $clock->() + 2 };
    my $attempted = 0;
    local *XPerl::Async::IO::TLS::_completion_stream = sub ($state) { ++$attempted; die 'late adoption' };
    my $ok = eval { run($task); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && $error->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT', operation => 'TLS handshake'),
        'an expired handshake fails before selecting its transport');
    is($attempted, 0, 'an expired handshake creates no native owner');
    close $b;
}

SKIP: {
    skip('requires PerlIO::via', 24) unless eval { require PerlIO::via; 1 };
    {
        package PerlIO::via::AlternateTLSSocket;
        our ($armed, $calls, $other, $backup, $mode, $restore);
        sub PUSHED { bless {}, shift }
        sub FILENO {
            my $fd = fileno($_[-1]);
            if ($restore) {
                POSIX::dup2($backup, $fd) >= 0 or die $!;
                $restore = 0;
            }
            if ($armed && ++$calls == 2) {
                return $other if $mode eq 'different';
                POSIX::dup2($other, $fd) >= 0 or die $!;
                $restore = 1;
            }
            return $fd;
        }
    }
    for my $full (0, 1) {
        for my $mode (qw(different reused)) {
            my @owners = $full ? map { pipe_owner() } 1..16 : ();
            my ($a, $b) = sockets();
            my ($other, $peer) = sockets();
            my $backup = POSIX::dup(fileno($a));
            defined($backup) && $backup >= 0 or die $!;
            local $PerlIO::via::AlternateTLSSocket::armed = 0;
            local $PerlIO::via::AlternateTLSSocket::calls = 0;
            local $PerlIO::via::AlternateTLSSocket::restore = 0;
            local $PerlIO::via::AlternateTLSSocket::mode = $mode;
            local $PerlIO::via::AlternateTLSSocket::other = fileno($other);
            local $PerlIO::via::AlternateTLSSocket::backup = $backup;
            binmode($a, ':via(AlternateTLSSocket)') or die $!;
            my $allowed = eval { XPerl::Async::IO::_state($a); 1 };
            my $layer_error = ${^ERROR_OBJ};
            ok(!$allowed && $layer_error->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
                'the public stream API rejects the custom descriptor layer');
            # Bypass public layer validation to exercise the native
            # descriptor-race guard independently of that earlier rejection.
            local *XPerl::Async::IO::_byte_layers = sub { 1 };
            syswrite($peer, 'other socket data') == 17 or die $!;
            my $adopt = \&XPerl::Task::Backend::Libuv::try_adopt_duplicate;
            local *XPerl::Task::Backend::Libuv::try_adopt_duplicate = sub (@args) {
                local $PerlIO::via::AlternateTLSSocket::armed = 1;
                return $adopt->(@args);
            };
            my $ok = eval {
                run(XPerl::Async::IO::TLS->client($a, 'server.local', {SSL_ca_file => "$certs/test-ca.pem"}, 2));
                1;
            };
            my $error = ${^ERROR_OBJ};
            ok(!$ok && $error->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE',
                operation => 'adopt', errno => EBADF),
                "$mode descriptor mismatch fails adoption even with capacity full=$full");
            my $details = XPerl::Async::IO::_details($error);
            ok($details->{operation} eq 'TLS handshake' && $details->{transferred} == 0,
                "$mode mismatch preserves handshake context and zero progress");
            my @ready = IO::Select->new($other)->can_read(1);
            my $bytes = '';
            sysread($other, $bytes, 100) if @ready;
            is($bytes, 'other socket data', "$mode adoption does not consume another socket's input");
            my @sent = IO::Select->new($peer)->can_read(0);
            is(scalar(@sent), 0,
                "$mode adoption sends no TLS traffic to the other socket");
            is(XPerl::Async::IO::UV::_stats()->[10], $full ? 16 : 0,
                "$mode refused adoption does not retain a foreign owner");
            POSIX::close($backup) == 0 or die $!;
            close $b;
            XPerl::Task::Backend::Libuv::close_stream($_) for @owners;
            @owners = ();
            XPerl::Task::Backend::Libuv::_pump_ready();
            XPerl::Async::IO::UV::_reset();
        }
    }
}

alarm 0;
done_testing;
