#!./perl
# Run with the installed interpreter and its private and architecture
# library directories. Remaining arguments are the bundled SSL test
# certificate directory and a writable scratch directory. Clear PERL5OPT,
# PERL5LIB and PERLLIB before starting the interpreter.
my @library_roots;
BEGIN {
    return if $^C && !@ARGV;
    die "Usage: installed-perl async-installed-smoke.pl privlib archlib certs scratch\n"
        unless @ARGV == 4;
    @library_roots = splice @ARGV, 0, 2;
    @INC = @library_roots;
}
use v5.40;
use async;
use XPerl::Async::IO;
use XPerl::Async::IO::Disk;
use XPerl::Async::IO::DNS;
use XPerl::Async::IO::UDP;
use XPerl::Async::IO::Process;
use XPerl::Async::IO::BufferedReader;
use XPerl::Async::IO::QueuedWriter;
use XPerl::Task::Channel;
use XPerl::Task::Group;
use XPerl::Task::CleanupScope;
use Test::More;
use File::Temp qw(tempfile);
use Cwd qw(abs_path);
use IO::Socket::INET;
use Socket qw(AF_INET SOCK_STREAM);
no warnings 'experimental::builtin';
require XPerl::Async::IO::TLS;
my ($certificate_dir, $scratch) = @ARGV;
$certificate_dir = abs_path($certificate_dir) // die "Missing certificate directory\n";
$scratch = abs_path($scratch) // die "Missing scratch directory\n";
@library_roots = map { abs_path($_) // die "Missing library directory: $_\n" } @library_roots;
$SIG{ALRM} = sub { die "installed async smoke timed out\n" };
alarm 30;

my $main = async sub () {
    my ($source, $producer) = XPerl::Task->deferred;
    my $a = (async sub () { await $source })->();
    my $b = (async sub () { await $source })->();
    await XPerl::Task->delay(0);
    $a->cancel;
    $producer->resolve('installed');
    is(await $b, 'installed', 'installed resolver wakes its surviving observer');
    ok($a->failed, 'installed observer cancellation stays terminal');

    my $abandoned;
    {
        my $owner;
        ($abandoned, $owner) = XPerl::Task->deferred;
    }
    eval { $abandoned->result };
    is($@->contents->[0]->code, 'ERROR_ASYNC_TASK_ABANDONED', 'installed abandonment diagnostic is available');

    my $channel = XPerl::Task::Channel->new(1);
    my $group = XPerl::Task::Group->start(sub ($group) {
        $group->spawn_task(sub { return $channel->send('owned') });
        my $incoming = $group->spawn_task(sub { return $channel->receive });
        return (await $incoming)->[1];
    });
    is(await $group->join, 'owned', 'installed groups own channel operations');
    $channel->close;

    pipe(my $reader, my $writer) or die $!;
    my $read = XPerl::Async::IO->read($reader, 3, 2);
    is(await XPerl::Async::IO->write_all($writer, 'abc', 2), 3, 'installed pipe write completes');
    is(await $read, 'abc', 'installed pipe read completes');
    my $queued = XPerl::Async::IO::QueuedWriter->new($writer, max_buffer_bytes => 128);
    my $buffered = XPerl::Async::IO::BufferedReader->new($reader, max_buffer_bytes => 128);
    my $scope = XPerl::Task::CleanupScope->start(sub ($scope) {
        $scope->defer_async(sub ($cleanup, $outcome) {
            my $flush = $cleanup->spawn_task(sub { return $queued->finish });
            is(await $flush, 7, 'installed awaited cleanup drains queued output');
            is($outcome->result, 'body', 'installed cleanup preserves the body outcome');
        });
        my $admission = $scope->spawn_task(sub { return $queued->enqueue("queued\n") });
        await $admission;
        return 'body';
    }, cleanup_timeout => 2);
    my $line = $buffered->read_until("\n", 2);
    is(await $scope->join, 'body', 'installed cleanup scope joins its flush');
    is(await $line, "queued\n", 'installed buffered input reads queued output');
    XPerl::Async::IO->close_now($reader);
    XPerl::Async::IO->close_now($writer);

    my ($file, $path) = tempfile(DIR => $scratch, UNLINK => 1);
    close $file or die $!;
    is(await XPerl::Async::IO::Disk->write_file($path, 'disk', 2), 4, 'installed disk worker writes');
    is(await XPerl::Async::IO::Disk->read_file($path, 100, 2), 'disk', 'installed disk worker reads');
    my $names = await XPerl::Async::IO::Disk->read_dir($scratch);
    my ($basename) = $path =~ m{/([^/]+)\z};
    ok(grep($_ eq $basename, @$names), 'installed disk worker enumerates directories');
    my $child = await XPerl::Async::IO::Process->capture([$^X, '-e', 'print "child"'], timeout => 2);
    is($child->{stdout}, 'child', 'installed process provider captures output');
    is($child->{exit_status}, 0, 'installed process provider observes exit');

    my $udp = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
        Proto => 'udp') or die $!;
    binmode $udp;
    my $packet = XPerl::Async::IO::UDP->receive($udp, 32, 2);
    is(await XPerl::Async::IO::UDP->send($udp, 'datagram', getsockname($udp), 2), 8,
        'installed UDP provider sends');
    is((await $packet)->{bytes}, 'datagram', 'installed UDP provider receives');
    XPerl::Async::IO::UDP->close($udp);
    my $addresses = await XPerl::Async::IO::DNS->resolve('localhost', '80',
        {family => AF_INET, socktype => SOCK_STREAM}, 2);
    ok(@$addresses, 'installed resolver worker resolves localhost');

    my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
        Listen => 1, Proto => 'tcp') or die $!;
    my $client = IO::Socket::INET->new(PeerAddr => '127.0.0.1',
        PeerPort => $listener->sockport, Proto => 'tcp') or die $!;
    my $server = $listener->accept or die $!;
    my $client_task = XPerl::Async::IO::TLS->client($client, 'server.local',
        {SSL_ca_file => "$certificate_dir/test-ca.pem"}, 2);
    my $server_task = XPerl::Async::IO::TLS->server($server,
        {SSL_cert_file => "$certificate_dir/server-cert.pem",
         SSL_key_file => "$certificate_dir/server-key.pem"}, 2);
    my ($tls_client, $tls_server) = (await $client_task, await $server_task);
    my $plaintext = $tls_server->read(3, 2);
    is(await $tls_client->write_all('tls', 2), 3, 'installed TLS write completes');
    is(await $plaintext, 'tls', 'installed TLS read completes');
    my $client_close = $tls_client->shutdown(2);
    my $server_close = $tls_server->shutdown(2);
    await $client_close;
    await $server_close;
    close $listener;
    return 1;
};
ok(run($main->()), 'the installed default driver completes');
my @outside;
for my $module (keys %INC) {
    my $loaded = $INC{$module};
    if (!defined $loaded || ref $loaded) {
        push @outside, "$module (no file origin)";
        next;
    }
    my $path = abs_path($loaded);
    if (!defined $path || !-f $path) {
        push @outside, "$module (missing file: $loaded)";
        next;
    }
    push @outside, $loaded unless grep { index($path, "$_/") == 0 } @library_roots;
}
is_deeply(\@outside, [], 'all loaded Perl modules come from the installed library directories');
alarm 0;
done_testing();
