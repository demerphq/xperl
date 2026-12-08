use v5.40;
use async;
use XPerl::Async::IO;
use XPerl::Async::IO::Disk;
use XPerl::Async::IO::DNS;
use XPerl::Async::IO::UDP;
use XPerl::Async::IO::Process;
use IO::Socket::INET;
use Socket qw(SOCK_STREAM AI_NUMERICHOST AI_NUMERICSERV);
use File::Temp ();
use File::Spec ();
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
use XPerl::JSON ();
use Config;
use Digest::SHA;
use DynaLoader ();
use POSIX ();
use Getopt::Long qw(GetOptions);
no warnings 'experimental::builtin';

require XPerl::Async::IO::TLS;

my ($seconds, $rounds, $series, $worker) = (3, 5, 3, 0);
GetOptions('seconds=f' => \$seconds, 'rounds=i' => \$rounds,
    'series=i' => \$series, 'worker!' => \$worker) or die "Invalid options\n";
die "Use positive seconds, rounds and series\n"
    unless $seconds > 0 && $rounds > 0 && $series > 0 && !@ARGV;
die "This resource probe requires Linux native services and SSL\n"
    unless $^O eq 'linux' && XPerl::Task::_native_backend()
        && XPerl::Async::IO::Worker::_available(0) && XPerl::Async::IO::Worker::_available(1);

sub now () { clock_gettime(CLOCK_MONOTONIC) }

sub digest ($path) {
    open my $file, '<', $path or die "$path: $!";
    binmode $file;
    return Digest::SHA->new(256)->addfile($file)->hexdigest;
}

sub memory () {
    open my $file, '<', '/proc/self/smaps_rollup' or die $!;
    my %data;
    while (<$file>) { $data{$1} = 1024 * $2 if /\A(\w+):\s+(\d+) kB/ }
    close $file or die $!;
    opendir my $directory, '/proc/self/fd' or die $!;
    my @fds = grep { /\A[0-9]+\z/ } readdir $directory;
    closedir $directory or die $!;
    return {rss_bytes => $data{Rss}, pss_bytes => $data{Pss},
        private_clean_bytes => $data{Private_Clean},
        private_dirty_bytes => $data{Private_Dirty},
        anonymous_bytes => $data{Anonymous},
        private_bytes => $data{Private_Clean} + $data{Private_Dirty},
        descriptors => @fds - 1};
}

sub resources () {
    my $native = XPerl::Async::IO::UV::_stats();
    return {memory => memory(), native => $native,
        processes => XPerl::Async::IO::UV::_process_count(),
        disk => XPerl::Async::IO::Worker::_debug_state(0),
        dns => XPerl::Async::IO::Worker::_debug_state(1)};
}

sub sockets () {
    my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1) or die $!;
    my $client = IO::Socket::INET->new(PeerAddr => '127.0.0.1',
        PeerPort => $listener->sockport) or die $!;
    return ($client, $listener->accept // die $!);
}

my $payload = "mixed\0traffic\xff\n" x 2048;
my $certs = File::Spec->rel2abs('cpan/IO-Socket-SSL/t/certs');

async sub transfer ($read, $write, $end, $row) {
    do {
        my $input = (async sub () {
            my $bytes = '';
            while (length($bytes) < length($payload)) {
                my $part = await $read->(length($payload) - length($bytes));
                die "Unexpected EOF\n" unless length $part;
                $bytes .= $part;
            }
            return $bytes;
        })->();
        die "Incomplete write\n" unless await $write->($payload) == length($payload);
        die "Changed stream data\n" unless await $input eq $payload;
        ++$row->{operations};
        $row->{bytes} += length $payload;
    } while (now() < $end);
}

sub round ($path) {
    my ($a, $b) = sockets();
    my ($tls_a, $tls_b) = sockets();
    pipe(my $reader, my $writer) or die $!;
    my $udp = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
        Proto => 'udp') or die $!;
    binmode $udp or die $!;
    my ($directory) = $path =~ m{\A(.*)/[^/]+\z};
    my ($client, $server, $result);
    my $main = async sub () {
        my $opening_client = XPerl::Async::IO::TLS->client($tls_a, 'server.local',
            {SSL_ca_file => "$certs/test-ca.pem"}, 10);
        my $opening_server = XPerl::Async::IO::TLS->server($tls_b,
            {SSL_cert_file => "$certs/server-cert.pem", SSL_key_file => "$certs/server-key.pem"}, 10);
        ($client, $server) = (await $opening_client, await $opening_server);
        my $row = {map { $_ => {operations => 0, bytes => 0} }
            qw(tcp_forward tcp_reverse tls_forward tls_reverse disk dns directory udp process cancellation)};
        $row->{native_tls_endpoints} = ($client->{state}{completion_input_selected} ? 1 : 0)
            + ($server->{state}{completion_input_selected} ? 1 : 0);
        my $start = now();
        my $end = $start + $seconds;
        my @tasks = (
            transfer(sub ($n) { XPerl::Async::IO->read($b, $n, 10) },
                sub ($bytes) { XPerl::Async::IO->write_all($a, $bytes, 10) }, $end, $row->{tcp_forward}),
            transfer(sub ($n) { XPerl::Async::IO->read($a, $n, 10) },
                sub ($bytes) { XPerl::Async::IO->write_all($b, $bytes, 10) }, $end, $row->{tcp_reverse}),
            transfer(sub ($n) { $server->read($n, 10) },
                sub ($bytes) { $client->write_all($bytes, 10) }, $end, $row->{tls_forward}),
            transfer(sub ($n) { $client->read($n, 10) },
                sub ($bytes) { $server->write_all($bytes, 10) }, $end, $row->{tls_reverse}),
            (async sub () {
                do {
                    die "Incomplete disk write\n"
                        unless await XPerl::Async::IO::Disk->write_file($path, $payload, 10) == length $payload;
                    die "Changed disk data\n"
                        unless await XPerl::Async::IO::Disk->read_file($path, length($payload), 10) eq $payload;
                    ++$row->{disk}{operations};
                    $row->{disk}{bytes} += 2 * length $payload;
                } while (now() < $end);
            })->(),
            (async sub () {
                do {
                    my $addresses = await XPerl::Async::IO::DNS->resolve('127.0.0.1', '443',
                        {socktype => SOCK_STREAM, flags => AI_NUMERICHOST | AI_NUMERICSERV}, 10);
                    die "Missing numeric address\n" unless @$addresses;
                    ++$row->{dns}{operations};
                } while (now() < $end);
            })->(),
            (async sub () {
                do {
                    my $pending = XPerl::Async::IO->read($reader, 1, 10);
                    await XPerl::Task->delay(0);
                    die "Read did not park\n" unless $pending->state eq 'waiting';
                    $pending->cancel;
                    my $ok = eval { await $pending; 1 };
                    my $error = ${^ERROR_OBJ};
                    die "Wrong cancellation outcome\n" unless !$ok && builtin::blessed($error)
                        && $error->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED');
                    die "Read claim retained\n" unless await XPerl::Async::IO->read($reader, 0, 0) eq '';
                    ++$row->{cancellation}{operations};
                } while (now() < $end);
            })->(),
            (async sub () {
                do {
                    my $names = await XPerl::Async::IO::Disk->read_dir($directory, 4096, 1024 * 1024, 10);
                    die "Directory returned dot entries\n" if grep { $_ eq '.' || $_ eq '..' } @$names;
                    ++$row->{directory}{operations};
                } while (now() < $end);
            })->(),
            (async sub () {
                do {
                    my $incoming = XPerl::Async::IO::UDP->receive($udp, length($payload), 10);
                    await XPerl::Async::IO::UDP->send($udp, $payload, getsockname($udp), 10);
                    die "Changed datagram\n" unless (await $incoming)->{bytes} eq $payload;
                    ++$row->{udp}{operations};
                    $row->{udp}{bytes} += 2 * length $payload;
                } while (now() < $end);
            })->(),
            (async sub () {
                do {
                    my $capture = await XPerl::Async::IO::Process->capture([
                        $^X, '-e', 'binmode STDIN; binmode STDOUT; local $/; print scalar reverse <STDIN>',
                    ], input => $payload, max_stdout => length($payload), max_stderr => 0, timeout => 10);
                    die "Changed process output\n" unless $capture->{stdout} eq scalar reverse $payload;
                    die "Child failed\n" if $capture->{exit_status} || $capture->{signal};
                    ++$row->{process}{operations};
                    $row->{process}{bytes} += 2 * length $payload;
                } while (now() < $end);
            })->(),
            (async sub () {
                do {
                    my $timer = XPerl::Task->delay(0.01);
                    my $deadline = $timer->{deadline};
                    await $timer;
                    push @{$row->{timer_lateness_seconds}}, now() - $deadline;
                } while (now() < $end);
            })->(),
            (async sub () {
                do {
                    ++$row->{runnable_turns};
                    cede;
                } while (now() < $end);
            })->(),
        );
        await $_ for @tasks;
        $row->{seconds} = now() - $start;
        return $row;
    };
    $result = run($main->());
    $_->close for ($client, $server);
    XPerl::Async::IO->close_now($_) for ($a, $b, $reader, $writer);
    XPerl::Async::IO::UDP->close($udp);
    undef $main;
    undef $client;
    undef $server;
    XPerl::Task::Backend::Libuv::_pump_ready();
    $result->{retired} = resources();
    die "Native stream/request retained after retirement\n"
        if grep { $result->{retired}{native}[$_] } (0, 6, 7, 10);
    die "Native process retained after retirement\n" if $result->{retired}{processes};
    for my $kind (qw(disk dns)) {
        my $state = $result->{retired}{$kind};
        die "Worker resources retained\n" if $state->{outstanding} || $state->{bytes}
            || $state->{queued} || $state->{active};
    }
    return $result;
}

alarm int(($rounds + 1) * $seconds * ($worker ? 1 : $series) + 60);
my $json = XPerl::JSON->new->canonical;
if ($worker) {
    my $directory = File::Spec->rel2abs(File::Temp::tempdir(DIR => '.', CLEANUP => 1));
    my $baseline = round("$directory/warmup")->{retired};
    say $json->encode({baseline => $baseline});
    for (1..$rounds) {
        my $row = round("$directory/data");
        die "Descriptor count changed after retirement\n"
            unless $row->{retired}{memory}{descriptors} == $baseline->{memory}{descriptors};
        say $json->encode({round => $row});
    }
}
else {
    my @rows;
    for (1..$series) {
        open my $child, '-|', $^X, '-Ilib', __FILE__, '--worker',
            '--seconds', $seconds, '--rounds', $rounds or die $!;
        my $data = {rounds => []};
        while (my $line = <$child>) {
            my $record = $json->decode($line);
            if (exists $record->{baseline}) { $data->{baseline} = $record->{baseline} }
            else { push @{$data->{rounds}}, $record->{round} }
        }
        close $child or die "Mixed worker failed: $?\n";
        die "Missing mixed worker records\n"
            unless exists($data->{baseline}) && @{$data->{rounds}} == $rounds;
        push @rows, $data;
    }
    my ($native_library) = grep { m{/auto/XPerl/Async/IO/UV/UV\.[^/]+\z} }
        @DynaLoader::dl_shared_objects;
    my ($worker_library) = grep { m{/auto/XPerl/Async/IO/Worker/Worker\.[^/]+\z} }
        @DynaLoader::dl_shared_objects;
    say $json->pretty->encode({seconds_per_round => $seconds, rounds => $rounds,
        series => \@rows, perl => "$^V", libuv => XPerl::Async::IO::UV::_libuv_version(),
        interpreter_sha256 => digest($^X), script_sha256 => digest(__FILE__),
        task_sha256 => digest($INC{'XPerl/Task.pm'}),
        io_sha256 => digest($INC{'XPerl/Async/IO.pm'}),
        worker_service_sha256 => digest($INC{'XPerl/Async/IO/WorkerService.pm'}),
        tls_sha256 => digest($INC{'XPerl/Async/IO/TLS.pm'}),
        process_sha256 => digest($INC{'XPerl/Async/IO/Process.pm'}),
        udp_sha256 => digest($INC{'XPerl/Async/IO/UDP.pm'}),
        disk_sha256 => digest($INC{'XPerl/Async/IO/Disk.pm'}),
        native_library_sha256 => digest($native_library), uname => [POSIX::uname()],
        worker_library_sha256 => digest($worker_library),
        descriptor_limit => POSIX::sysconf(POSIX::_SC_OPEN_MAX()),
        config => {map { $_ => $Config{$_} } qw(cc gccversion optimize ccflags archname useithreads)}});
}

=head1 NAME

async_mixed_stress - observe repeated mixed async work and retired resources

=head1 SYNOPSIS

    ./perl -Ilib Porting/async-mixed-stress.pl \
        --seconds 3 --rounds 5 --series 3

=head1 DESCRIPTION

Fresh worker interpreters each warm the services, record a memory baseline,
then repeat concurrent verified TCP/TLS traffic, disk reads and writes,
directory enumeration, UDP, subprocess input/capture, numeric DNS, read
cancellation, timers and a task that repeatedly calls C<cede>.
Each round records completed operations, bytes and timer continuation
lateness. Connections close before native and worker resource checks.
The native service is retained across rounds rather than reset to hide
outstanding work. Linux process memory and descriptor readings are paired
with the same worker's warm baseline.
Workers publish each round's record to the controller rather than retaining
history in the measured process. Its current round's measurement storage
and allocator retention are included in the memory readings.

These are resource and progress observations on a finite workload. Allocator
retention can increase private memory without a leak. Zero outstanding native
requests does not measure total Perl, OpenSSL or kernel memory. The driver
is cooperative, and these measurements are not a scheduling latency bound.
This probe requires a built Linux tree and the bundled SSL test certificates.

=cut
