use v5.40;
use async;
use feature 'defer';
no warnings qw(experimental::builtin experimental::defer);
use Config;
use Getopt::Long qw(GetOptions);

my ($counts, $duration, $minimum, $maximum, $budget, $precision) =
    ('0,100,1000,10000', 1, 3, 5, 90, 0.1);
my ($worker, $peer_port, $peer_count);
my $cycles = 1;
GetOptions('counts=s' => \$counts, 'idle-seconds=f' => \$duration,
    'min-samples=i' => \$minimum, 'max-samples=i' => \$maximum,
    'max-seconds=f' => \$budget, 'precision=f' => \$precision, 'cycles=i' => \$cycles,
    'worker=i' => \$worker, 'peer-port=i' => \$peer_port,
    'peer-count=i' => \$peer_count) or die "Invalid benchmark options\n";
die "Use nonnegative counts and positive durations and sample limits\n"
    unless !@ARGV && $counts =~ /\A[0-9]+(?:,[0-9]+)*\z/
        && $duration > 0 && $duration <= 60
        && $minimum >= 2 && $maximum >= $minimum
        && $budget > 0 && $budget <= 3600 && $precision > 0 && $precision < 1
        && $cycles >= 1 && $cycles <= 1000;

# Keep dynamic dependencies out of compile-time loading so miniperl can
# syntax-check the benchmark along with the other Porting scripts.
require IO::Socket::IP;
require Socket;
require POSIX;
if (defined $peer_port) {
    die "Invalid peer arguments\n" unless $peer_port > 0 && $peer_port <= 65535
        && defined($peer_count) && $peer_count >= 0;
    $| = 1;
    say 'ready';
    my $command;
    sysread(STDIN, $command, 1) == 1 && $command eq 's' or die "Peer start failed\n";
    my @sockets = map {
        IO::Socket::IP->new(PeerHost => '127.0.0.1', PeerPort => $peer_port,
            Type => Socket::SOCK_STREAM()) // die "peer connect: $!"
    } 1 .. $peer_count;
    sysread(STDIN, $command, 1) == 1 && $command eq 'q' or die "Peer stop failed\n";
    exit 0;
}

die "This benchmark requires Linux smaps_rollup\n" unless $^O eq 'linux' && -r '/proc/self/smaps_rollup';
require Time::HiRes;
require XPerl::JSON;
require XPerl::Async::IO;
require Digest::SHA;
require IPC::Open2;
require IO::Select;
require Errno;
require DynaLoader;
die "This benchmark requires the native libuv backend\n" unless XPerl::Task::_native_backend();

sub now () { Time::HiRes::clock_gettime(Time::HiRes::CLOCK_MONOTONIC()) }
sub cpu () { Time::HiRes::clock_gettime(Time::HiRes::CLOCK_PROCESS_CPUTIME_ID()) }

sub digest ($path) {
    open my $file, '<', $path or die "$path: $!";
    binmode $file;
    return Digest::SHA->new(256)->addfile($file)->hexdigest;
}

sub identity () {
    my $native_library;
    {
        no warnings 'once';
        ($native_library) = grep { m{/auto/XPerl/Async/IO/UV/UV\.[^/]+\z} } @DynaLoader::dl_shared_objects;
    }
    die "Cannot identify the native library\n" unless defined $native_library;
    return {interpreter => $^X, interpreter_sha256 => digest($^X),
        benchmark_sha256 => digest(__FILE__), task_module => $INC{'XPerl/Task.pm'},
        task_sha256 => digest($INC{'XPerl/Task.pm'}), io_module => $INC{'XPerl/Async/IO.pm'},
        io_sha256 => digest($INC{'XPerl/Async/IO.pm'}),
        backend_module => $INC{'XPerl/Task/Backend/Libuv.pm'},
        backend_sha256 => digest($INC{'XPerl/Task/Backend/Libuv.pm'}),
        native_library => $native_library, native_library_sha256 => digest($native_library),
        libuv_version => XPerl::Async::IO::UV::_libuv_version(),
        config => {map { $_ => $Config{$_} } qw(cc gccversion optimize ccflags archname osvers useithreads usemultiplicity)}};
}

sub memory () {
    open my $file, '<', '/proc/self/smaps_rollup' or die "smaps_rollup: $!";
    my %values;
    while (<$file>) { $values{$1} = 1024 * $2 if /\A(\w+):\s+(\d+) kB/ }
    close $file or die $!;
    die "Incomplete process memory data\n" unless exists $values{Rss} && exists $values{Pss}
        && exists $values{Private_Clean} && exists $values{Private_Dirty};
    opendir my $directory, '/proc/self/fd' or die $!;
    my $fds = -1;
    while (defined(my $entry = readdir $directory)) { ++$fds if $entry =~ /\A[0-9]+\z/ }
    closedir $directory or die $!;
    return {rss_bytes => $values{Rss}, pss_bytes => $values{Pss},
        private_bytes => $values{Private_Clean} + $values{Private_Dirty},
        swap_bytes => $values{Swap} // 0, descriptors => $fds};
}

sub observation ($count, $reset_service) {
    local $SIG{ALRM} = sub { die "Idle benchmark timed out\n" };
    alarm 300;
    defer { alarm 0 }
    my $listener = IO::Socket::IP->new(LocalHost => '127.0.0.1', LocalPort => 0,
        Listen => 128, ReuseAddr => 1, Type => Socket::SOCK_STREAM()) or die "listen: $!";
    my ($from_peer, $to_peer);
    my $pid = IPC::Open2::open2($from_peer, $to_peer, $^X, '-Ilib', __FILE__,
        '--peer-port', $listener->sockport, '--peer-count', $count);
    my $reaped = 0;
    defer {
        unless ($reaped) {
            kill 'TERM', $pid;
            waitpid($pid, 0);
        }
    }
    <$from_peer> eq "ready\n" or die "Peer did not become ready\n";
    close $from_peer or die $!;
    $listener->blocking(0);
    my $incoming = IO::Select->new($listener);
    # Warm the same service and driver before every baseline. The peer has
    # exec'd and loaded its modules, so it no longer shares our heap pages.
    XPerl::Async::IO::UV::_stats();
    run((async sub () { await XPerl::Task->delay(0.001) })->());
    memory();
    my $row = {count => $count};
    my (@connections, $cleanup_started);
    my $body = async sub () {
        $row->{baseline} = memory();
        my $start = now();
        {
            local $SIG{PIPE} = 'IGNORE';
            syswrite($to_peer, 's') == 1 or die "start peer: $!";
        }
        while (@connections < $count) {
            my $status = waitpid($pid, POSIX::WNOHANG());
            if ($status == $pid) {
                $reaped = 1;
                die "Peer exited during admission: $?\n";
            }
            die "Cannot check peer status: $!" if $status < 0;
            next unless $incoming->can_read(0.1);
            if (my $connection = $listener->accept) { push @connections, $connection }
            elsif ($! != Errno::EAGAIN() && $! != Errno::EWOULDBLOCK() && $! != Errno::EINTR()) {
                die "accept: $!";
            }
        }
        $row->{connect_seconds} = now() - $start;
        $row->{connected} = memory();
        die "Unexpected connected descriptor count\n"
            unless $row->{connected}{descriptors} == $row->{baseline}{descriptors} + $count;

        $start = now();
        my @reads = map { XPerl::Async::IO->read($_, 1) } @connections;
        await XPerl::Task->delay(0);
        $row->{admission_seconds} = now() - $start;
        die "Reads did not park\n" if grep { $_->state ne 'waiting' } @reads;
        my $native = XPerl::Async::IO::UV::_stats();
        die "Native watches do not match connections\n" unless $native->[6] == $count && $native->[7] == $count;
        $row->{native_record_bytes} = $native->[9];
        $row->{parked} = memory();
        die "Unexpected parked descriptor count\n"
            unless $row->{parked}{descriptors} == $row->{connected}{descriptors} + $count;

        my $cpu_start = cpu();
        $start = now();
        await XPerl::Task->delay($duration);
        $row->{idle_seconds} = now() - $start;
        $row->{idle_cpu_seconds} = cpu() - $cpu_start;
        $row->{idle_cpu_fraction} = $row->{idle_cpu_seconds} / $row->{idle_seconds};
        die "An idle read completed\n" if grep { $_->state ne 'waiting' } @reads;
        $row->{after_idle} = memory();

        $cleanup_started = now();
        $_->cancel for @reads;
        @reads = ();
        XPerl::Task::_poll_io(0);
        die "Native retirement is incomplete\n" if XPerl::Task::_backend_pending();
        close $_ or die "close connection: $!" for @connections;
        @connections = ();
        $native = XPerl::Async::IO::UV::_stats();
        die "Retired connections retain native watches\n" if $native->[6] || $native->[7];
    };
    run($body->());
    $row->{cleanup_seconds} = now() - $cleanup_started;
    # Returning from run also releases cancelled tasks held by its ready
    # queue. Native retirement alone does not release those Perl references.
    $row->{retired} = memory();
    die "Cleanup retained descriptors\n"
        unless $row->{retired}{descriptors} == $row->{baseline}{descriptors};
    {
        local $SIG{PIPE} = 'IGNORE';
        syswrite($to_peer, 'q') == 1 or die "stop peer: $!";
    }
    close $to_peer or die $!;
    $reaped = waitpid($pid, 0) == $pid;
    $reaped && !$? or die "Peer failed: $?\n";
    XPerl::Async::IO::UV::_reset() if $reset_service;
    return $row;
}

if (defined $worker) {
    die "Invalid worker count\n" if $worker < 0;
    my $identity = identity();
    my $outside_fds;
    if ($cycles > 1) {
        XPerl::Async::IO::UV::_stats();
        $outside_fds = memory()->{descriptors};
    }
    $| = 1;
    for my $cycle (1 .. $cycles) {
        die "Native service did not survive a cycle\n"
            if $cycle > 1 && !XPerl::Async::IO::UV::_has_service();
        my $row = observation($worker, $cycles == 1);
        if ($cycles > 1) {
            $row->{between_cycles} = memory();
            die "Cycle teardown retained descriptors\n"
                unless $row->{between_cycles}{descriptors} == $outside_fds;
        }
        # Stream history to the controller so it cannot accumulate in the
        # process whose retained memory we are measuring.
        say XPerl::JSON->new->canonical->encode({%$row, cycle => $cycle,
            worker_pid => $$, identity => $identity});
    }
    XPerl::Async::IO::UV::_reset() if $cycles > 1;
    exit 0;
}

require XBench;
require XStats::Full;
my (@observations, $phase, $identity_json);
my $bench = XBench->new(min_samples => $minimum, max_samples => $maximum,
    max_seconds => $budget, target_rel_precision => $precision, seed => 1);
for my $count (split ',', $counts) {
    $bench->add(name => "idle-tcp-$count", operations => $cycles,
        resolution => Time::HiRes::clock_getres(Time::HiRes::CLOCK_PROCESS_CPUTIME_ID()),
        before_sample => sub ($current, $operations) { $phase = $current },
        measure => sub {
            open my $run, '-|', $^X, '-Ilib', __FILE__, '--worker', $count,
                '--idle-seconds', $duration, '--cycles', $cycles or die "start worker: $!";
            my @rows;
            while (my $json = <$run>) {
                my $row = XPerl::JSON::decode_json($json);
                die "Wrong worker cycle\n" unless $row->{cycle} == 1 + @rows
                    && $row->{count} == $count;
                die "Worker changed during a series\n"
                    if @rows && $rows[0]{worker_pid} != $row->{worker_pid};
                my $actual = XPerl::JSON->new->canonical->encode($row->{identity});
                $identity_json //= $actual;
                die "Measured code changed between observations\n" if $identity_json ne $actual;
                push @rows, $row;
            }
            close $run;
            die "Worker failed: $?\n" if $?;
            die "Incomplete worker series\n" unless @rows == $cycles;
            push @observations, $cycles == 1 ? {phase => $phase, %{$rows[0]}}
                : {phase => $phase, count => 0 + $count, cycles => \@rows};
            my $total = 0;
            $total += $_->{idle_cpu_seconds} for @rows;
            return $total;
        });
}
my $results = $bench->run;
my @summaries;
for my $count (split ',', $counts) {
    for my $cycle (1 .. $cycles) {
        my @rows = map { $cycles == 1 ? $_ : $_->{cycles}[$cycle - 1] }
            grep { $_->{count} == $count && $_->{phase} eq 'sample' } @observations;
        my %values;
        for my $key (qw(connect_seconds admission_seconds idle_seconds idle_cpu_seconds idle_cpu_fraction cleanup_seconds native_record_bytes)) {
            $values{$key} = [map { $_->{$key} } @rows];
        }
        for my $stage (qw(baseline connected parked after_idle retired), $cycles > 1 ? 'between_cycles' : ()) {
            for my $metric (qw(rss_bytes pss_bytes private_bytes swap_bytes descriptors)) {
                $values{"${stage}_$metric"} = [map { $_->{$stage}{$metric} } @rows];
            }
        }
        if ($count) {
            for my $metric (qw(rss_bytes pss_bytes private_bytes)) {
                $values{"total_${metric}_per_connection"} =
                    [map { ($_->{parked}{$metric} - $_->{baseline}{$metric}) / $count } @rows];
                $values{"async_${metric}_per_connection"} =
                    [map { ($_->{parked}{$metric} - $_->{connected}{$metric}) / $count } @rows];
            }
        }
        my %summary;
        for my $metric (sort keys %values) {
            my $stats = XStats::Full->new($values{$metric});
            $summary{$metric} = {mean => $stats->mean, median => $stats->median,
                interval => $stats->bootstrap_interval(seed => 1, resamples => 2000)};
        }
        push @summaries, {count => 0 + $count, cycle => $cycle, summary => \%summary};
    }
}
my @growth;
if ($cycles > 1) {
    for my $count (split ',', $counts) {
        my @series = grep { $_->{count} == $count && $_->{phase} eq 'sample' } @observations;
        my %paired;
        for my $early (1, $cycles > 2 ? 2 : ()) {
            for my $metric (qw(rss_bytes pss_bytes private_bytes descriptors)) {
                my @deltas = map {
                    $_->{cycles}[-1]{between_cycles}{$metric}
                        - $_->{cycles}[$early - 1]{between_cycles}{$metric}
                } @series;
                my $stats = XStats::Full->new(\@deltas);
                $paired{"cycle_${early}_to_last"}{$metric} = {
                    raw_differences => \@deltas, mean => $stats->mean, median => $stats->median,
                    interval => $stats->bootstrap_interval(seed => 1, resamples => 2000)};
            }
        }
        push @growth, {count => 0 + $count, independent_workers => scalar @series,
            last_cycle => $cycles, paired => \%paired};
    }
}
say XPerl::JSON->new->canonical->pretty->encode({
    controller => identity(), measured_code => XPerl::JSON::decode_json($identity_json),
    uname => [POSIX::uname()], descriptor_limit => POSIX::sysconf(POSIX::_SC_OPEN_MAX()),
    idle_seconds_requested => $duration, peer_memory_included => XPerl::JSON::false(),
    kernel_memory_included => XPerl::JSON::false(),
    cycles_per_worker => $cycles, service_reused => $cycles > 1 ? XPerl::JSON::true() : XPerl::JSON::false(),
    results => [map { $_->as_hash } @$results], summaries => \@summaries,
    observations => \@observations, reuse_growth => \@growth,
});

=head1 NAME

async_idle_bench - measure process memory and CPU with idle async TCP reads

=head1 SYNOPSIS

From a built Linux source tree, with a sufficient descriptor limit:

    ./perl -Ilib Porting/async-idle-bench.pl --counts 0,100,1000,10000 \
        > ../tmp/async-idle.json

=head1 DESCRIPTION

Each observation starts a fresh interpreter. A separate process holds the
peer sockets, while the measured process accepts TCP connections and parks
one public async read on each. Checks require every read to remain waiting,
every connection to own a native watch, and cleanup to release all watched
descriptors. No application data is sent.

Memory snapshots include the whole measured process: RSS, proportional
resident size (PSS), private resident pages and swap. Baseline includes a
warmed driver, listener and peer control channel. Connected adds sockets.
Parked adds async reads and native watches. Retired follows cancellation,
descriptor cleanup and return from the driver. Allocators and cached storage
may retain resident pages after cleanup. The peer process and kernel socket
memory are excluded. The result is not total system memory per connection.

The idle interval has one timer wake. Its process CPU time includes the
driver's work around that wait. It is not a sustained timer-load test.
Compare zero connections and multiple idle durations before interpreting
CPU divided by wall time as an idle CPU requirement.

XBench samples process CPU time per observation. XStats summarizes memory
and phase times from the same observations, excluding warmup. Precision
stopping applies to CPU time, not independently to the other metrics.
Per-connection memory deltas include allocator effects and fixed costs.
Inspect raw observations and spread rather than treating them as exact
object sizes. PSS can change when other processes share mapped pages.

This Linux measurement does not establish Windows behavior, fairness under
active I/O, indefinite stability or a supported connection limit.

Workers load the source tree's C<lib> directory. Each worker records its
actual module and native-library identities, separately from the controller.
The run rejects observations with different code identities.

Use C<--cycles 20> to repeat connection admission, cancellation and driver
return in each measured interpreter. Its native service stays alive between
cycles. Each cycle gets a fresh listener and peer process. JSON records are
streamed to the controller so measurement history stays outside the measured
heap. Every cycle still checks waiting reads, native watches and descriptor
retirement. Resident memory after cleanup can then be compared across reuse.
Additional snapshots after peer and listener teardown check that descriptor
use returns to the same baseline across cycles.

XBench samples the average idle CPU time over a complete series. XStats
summarizes each cycle position across independent worker series. Cycles
within one worker are not pooled as independent samples. The zero-connection
series exposes fixed harness and serialization costs. Early cycles can warm
allocator and encoder storage, so inspect the complete trajectory before
attributing retained growth to the runtime.

C<reuse_growth> records paired last-minus-early memory differences within
each worker, then summarizes those differences across workers. It includes
both the first and second cycles as early references when available. Memory
deltas per connection in a reused cycle describe growth beyond that cycle's
baseline. Absolute snapshots describe its retained process footprint.

=cut
