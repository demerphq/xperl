#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all('requires native workers and TLS') unless eval {
        require XPerl::Async::IO::Worker;
        require IO::Socket::SSL;
        XPerl::Async::IO::Worker::_available() && XPerl::Async::IO::Worker::_available(1)
            && XPerl::Async::IO::Worker::_sigpipe_available();
    };
}
use v5.40;
use async;
use XPerl::Async::IO;
use XPerl::Async::IO::Disk;
use XPerl::Async::IO::DNS;
use XPerl::Async::IO::TLS;
use XPerl::Async::IO::UDP;
use XPerl::Async::IO::Process;
use IO::Socket::INET;
use Socket qw(SOCK_STREAM AI_NUMERICHOST AI_NUMERICSERV);
use File::Temp ();
use File::Spec ();
no warnings 'experimental::builtin';
alarm 90;

my $directory = File::Spec->rel2abs(File::Temp::tempdir(DIR => '.', CLEANUP => 1));
my $certs = File::Spec->rel2abs('../cpan/IO-Socket-SSL/t/certs');
my %server_options = (SSL_cert_file => "$certs/server-cert.pem", SSL_key_file => "$certs/server-key.pem");
my %client_options = (SSL_ca_file => "$certs/test-ca.pem");
my %hints = (socktype => SOCK_STREAM, flags => AI_NUMERICHOST | AI_NUMERICSERV);
my $payload = "mixed\0traffic\n" x 2048;
my $processes = XPerl::Async::IO::UV::_available();

sub sockets () {
    my $listener = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 4,
    ) or die $!;
    my $client = IO::Socket::INET->new(
        PeerAddr => '127.0.0.1', PeerPort => $listener->sockport,
    ) or die $!;
    my $server = $listener->accept or die $!;
    return ($client, $server);
}

async sub transfer ($read, $write) {
    for (1..20) {
        my $input = (async sub () {
            my $bytes = '';
            while (length($bytes) < length($payload)) {
                my $part = await $read->(length($payload) - length($bytes));
                die 'unexpected stream EOF' unless length($part);
                $bytes .= $part;
            }
            return $bytes;
        })->();
        die 'incomplete stream write' unless await $write->($payload) == length($payload);
        die 'mixed stream data changed' unless await $input eq $payload;
    }
    return 'stream';
}

for my $round (1..2) {
    my ($raw_client, $raw_server) = sockets();
    my ($tls_raw_client, $tls_raw_server) = sockets();
    pipe(my $reader, my $writer) or die $!;
    my $udp = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
        Proto => 'udp') or die $!;
    binmode $udp;
    my ($client, $server);
    my $root = async sub () {
        my $client_handshake = XPerl::Async::IO::TLS->client($tls_raw_client, 'server.local', \%client_options, 5);
        my $server_handshake = XPerl::Async::IO::TLS->server($tls_raw_server, \%server_options, 5);
        $client = await $client_handshake;
        $server = await $server_handshake;

        my @tasks = (
            transfer(sub ($length) { XPerl::Async::IO->read($raw_server, $length, 5) },
                sub ($bytes) { XPerl::Async::IO->write_all($raw_client, $bytes, 5) }),
            transfer(sub ($length) { XPerl::Async::IO->read($raw_client, $length, 5) },
                sub ($bytes) { XPerl::Async::IO->write_all($raw_server, $bytes, 5) }),
            transfer(sub ($length) { $server->read($length, 5) },
                sub ($bytes) { $client->write_all($bytes, 5) }),
            transfer(sub ($length) { $client->read($length, 5) },
                sub ($bytes) { $server->write_all($bytes, 5) }),
            (async sub () {
                for (1..20) {
                    await XPerl::Async::IO::Disk->write_file("$directory/data", $payload, 5);
                    die 'mixed disk data changed'
                        unless await XPerl::Async::IO::Disk->read_file("$directory/data", length($payload), 5) eq $payload;
                    my $names = await XPerl::Async::IO::Disk->read_dir($directory);
                    die 'mixed directory result changed' unless grep { $_ eq 'data' } @$names;
                }
                return 'disk';
            })->(),
            (async sub () {
                for (1..20) {
                    my $addresses = await XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints, 5);
                    die 'missing numeric address' unless @$addresses;
                }
                return 'DNS';
            })->(),
            (async sub () {
                for (1..20) { await XPerl::Task->delay(.001) }
                return 'timers';
            })->(),
            (async sub () {
                for (1..20) {
                    my $pending = XPerl::Async::IO->read($reader, 1, 5);
                    await XPerl::Task->delay(0);
                    die 'read did not park before cancellation' unless $pending->state eq 'waiting';
                    $pending->cancel;
                    my $ok = eval { await $pending; 1 };
                    my $error = $@;
                    die 'read failed without the cancellation diagnostic'
                        unless !$ok && ref($error) && $error->isa('XPerl::Exception')
                            && $error->contents->[0]->code eq 'ERROR_ASYNC_TASK_CANCELLED';
                    die 'cancelled read retained its claim' unless await XPerl::Async::IO->read($reader, 0, 0) eq '';
                }
                return 'cancellation';
            })->(),
            (async sub () {
                for (1..1000) { await XPerl::Task->delay(0) }
                return 'runnable';
            })->(),
            (async sub () {
                for (1..20) {
                    my $packet = XPerl::Async::IO::UDP->receive($udp, length($payload), 5);
                    await XPerl::Async::IO::UDP->send($udp, $payload, getsockname($udp), 5);
                    die 'mixed datagram changed' unless (await $packet)->{bytes} eq $payload;
                }
                return 'UDP';
            })->(),
        );
        if ($processes) {
            push @tasks, (async sub () {
                for (1..5) {
                    my $result = await XPerl::Async::IO::Process->capture([
                        $^X, '-e', 'binmode STDIN; binmode STDOUT; local $/; print scalar reverse <STDIN>',
                    ], input => $payload, timeout => 5);
                    die 'mixed process output changed'
                        unless $result->{stdout} eq scalar reverse $payload;
                    die 'mixed process failed'
                        if $result->{exit_status} || $result->{signal} || length $result->{stderr};
                }
                return 'processes';
            })->();
        }
        my @results;
        for my $task (@tasks) { push @results, await $task }
        return join ',', @results;
    };
    is(run($root->()), 'stream,stream,stream,stream,disk,DNS,timers,cancellation,runnable,UDP'
            . ($processes ? ',processes' : ''),
        "mixed streams, workers, datagrams, child processes and cancellation complete in run $round");
    $client->close;
    $server->close;
    XPerl::Async::IO->close_now($_) for ($raw_client, $raw_server, $reader, $writer);
    XPerl::Async::IO::UDP->close($udp);
}

alarm 0;
done_testing();
