use v5.40;
use async;
no warnings 'experimental::builtin';
use XPerl::Async::IO::TLS;
use IO::Socket::INET ();
use File::Spec ();
use FindBin ();
use Time::HiRes qw(time);
use JSON::PP ();

my $size = shift // (64 * 1024 * 1024);
my $mode = shift // 'oneway';
die "usage: async-tls-bench.pl [bytes [oneway|duplex]]\n"
    unless $size =~ /\A[0-9]+\z/ && $size > 0 && $size <= 0x7fff_ffff
        && ($mode eq 'oneway' || $mode eq 'duplex') && !@ARGV;

my $cpu_clock = eval { Time::HiRes::CLOCK_PROCESS_CPUTIME_ID() };
sub cpu_time () {
    return Time::HiRes::clock_gettime($cpu_clock) if defined $cpu_clock;
    my ($user, $system) = times;
    return $user + $system;
}

$SIG{ALRM} = sub { die "TLS benchmark timed out\n" };
alarm 60;
my $certs = File::Spec->rel2abs("$FindBin::Bin/../cpan/IO-Socket-SSL/t/certs");
my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
    Listen => 5, ReuseAddr => 1) or die $!;
my $a = IO::Socket::INET->new(PeerAddr => '127.0.0.1',
    PeerPort => $listener->sockport) or die $!;
my $b = $listener->accept or die $!;

my $connect = async sub () {
    my $client = XPerl::Async::IO::TLS->client($a, 'server.local',
        {SSL_ca_file => "$certs/test-ca.pem"}, 20);
    my $server = XPerl::Async::IO::TLS->server($b,
        {SSL_cert_file => "$certs/server-cert.pem", SSL_key_file => "$certs/server-key.pem"}, 20);
    return [await $client, await $server];
};
my $start = time;
my ($client, $server) = @{run($connect->())};
my $handshake = time - $start;
my $ssl_socket = $client->{state}{ssl} // $client->{state}{handle};
my $protocol = Net::SSLeay::get_version($ssl_socket->_get_ssl_object);

async sub receive ($connection, $byte) {
    my $total = 0;
    while ($total < $size) {
        my $bytes = await $connection->read(16384, 20);
        die "early TLS EOF\n" unless length $bytes;
        die "incorrect TLS payload\n" unless $bytes eq $byte x length($bytes);
        $total += length $bytes;
    }
    return $total;
}

my $work = async sub () {
    my $writer = $client->write_all('x' x $size, 20);
    my $reader = receive($server, 'x');
    my ($reverse_writer, $reverse_reader);
    if ($mode eq 'duplex') {
        $reverse_writer = $server->write_all('y' x $size, 20);
        $reverse_reader = receive($client, 'y');
    }
    my $total = (await $writer) + (await $reader);
    $total += (await $reverse_writer) + (await $reverse_reader) if $reverse_writer;
    return $total;
};
my $directions = $mode eq 'duplex' ? 2 : 1;
$start = time;
my $cpu_start = cpu_time();
die "incorrect TLS byte count\n" unless run($work->()) == 2 * $directions * $size;
my $elapsed = time - $start;
my $cpu = cpu_time() - $cpu_start;
$client->close;
$server->close;
alarm 0;

print JSON::PP->new->canonical->encode({
    mode => $mode, bytes_per_direction => 0 + $size,
    handshake_seconds => $handshake, elapsed_seconds => $elapsed,
    cpu_seconds => $cpu, protocol => $protocol,
    openssl => Net::SSLeay::SSLeay_version(0),
}), "\n";
