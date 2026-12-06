#!./perl -Ilib
# Sustained mixed-load soak for XPerl async I/O.
#
# Runs plain TCP, TLS, pipe, UDP, disk, DNS, timer, timeout, cancellation,
# ownership and child-process work concurrently in one driver for a fixed
# time, with connection churn. Every transfer is checked byte for byte.
# Each sample interval it writes one JSON line with process resources,
# scheduler table sizes, driver lateness and per-workload progress. At the
# end it writes a summary and exits non-zero if data was corrupted, a
# workload failed unexpectedly or stalled, or descriptors leaked.
#
# usage: ./perl -Ilib planning/async-soak.pl [--duration SECONDS]
#            [--interval SECONDS] [--tcp N] [--tls N] [--log FILE]

use v5.40;
use async;
no warnings 'experimental::builtin';

use XPerl::Async::IO;
use XPerl::Async::IO::Disk;
use XPerl::Async::IO::DNS;
use XPerl::Async::IO::TLS;
use XPerl::Async::IO::UDP;
use XPerl::Async::IO::Process;
use XPerl::Async::IO::UV;
use IO::Socket::INET ();
use Socket qw(AF_INET SOCK_STREAM AI_NUMERICHOST AI_NUMERICSERV
    pack_sockaddr_in inet_aton);
use File::Temp ();
use File::Spec ();
use FindBin ();
use Getopt::Long qw(GetOptions);
use JSON::PP ();
use Time::HiRes qw(time);

my %opt = (duration => 600, interval => 10, tcp => 8, tls => 4, log => '-');
GetOptions(\%opt, 'duration=i', 'interval=i', 'tcp=i', 'tls=i', 'log=s')
    or die "usage: async-soak.pl [--duration S] [--interval S] [--tcp N] [--tls N] [--log FILE]\n";

my $json = JSON::PP->new->canonical;
my $log_fh = \*STDOUT;
if ($opt{log} ne '-') {
    open $log_fh, '>', $opt{log} or die "cannot write $opt{log}: $!\n";
}
$log_fh->autoflush(1);
sub emit ($record) { print {$log_fh} $json->encode($record), "\n" }

my $certs = File::Spec->rel2abs("$FindBin::Bin/../cpan/IO-Socket-SSL/t/certs");
my %server_options = (SSL_cert_file => "$certs/server-cert.pem", SSL_key_file => "$certs/server-key.pem");
my %client_options = (SSL_ca_file => "$certs/test-ca.pem");
my $directory = File::Spec->rel2abs(File::Temp::tempdir(CLEANUP => 1));
my $processes = XPerl::Async::IO::UV::_available();

# Shared state. Workers stop starting new iterations once $stop is set.
my $stop = 0;
my (%ops, %errors, @lateness);
my $error_limit = 1000;

# Set by fail(), so a worker can pause instead of spinning on a persistent
# error.
my $backoff = 0;

sub fail ($kind, $message) {
    ++$backoff;
    ++$errors{$kind};
    emit({event => 'error', kind => $kind, message => "$message" =~ s/\s+\z//r, time => time})
        if $errors{$kind} <= 20;
    $stop = 1 if $errors{$kind} >= $error_limit;
}

# Deterministic but varied payloads, so corruption shows as a mismatch
# rather than as an accidentally equal repeated pattern.
sub payload ($seed, $length) {
    my $block = join '', map { chr(($seed * 31 + $_ * 7) % 256) } 0 .. 255;
    return substr($block x (int($length / 256) + 1), 0, $length);
}

sub fd_count () {
    opendir my $dh, '/proc/self/fd' or return undef;
    my $count = () = grep { !/^\./ } readdir $dh;
    return $count - 1;    # the directory handle itself
}

sub rss_kib () {
    open my $fh, '<', '/proc/self/status' or return undef;
    while (<$fh>) { return $1 if /^VmRSS:\s+(\d+)/ }
    return undef;
}

# A listener accepts one connection at a time, so each worker has its own.
sub listener () {
    my $listener = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
        Listen => 16, ReuseAddr => 1);
    return $listener || die "listen: $!";
}

# Pauses briefly when an error happened since the last call.
async sub settle () {
    return unless $backoff;
    $backoff = 0;
    await XPerl::Task->delay(0.1);
}

async sub tcp_pair ($listener) {
    socket(my $client, AF_INET, SOCK_STREAM, 0) or die "socket: $!";
    my $accept = XPerl::Async::IO->accept($listener, 10);
    await XPerl::Async::IO->connect($client,
        pack_sockaddr_in($listener->sockport, inet_aton('127.0.0.1')), 10);
    return [$client, await $accept];
}

# Moves one payload each way through a pair of endpoints and checks it.
async sub exchange ($name, $seed, $send_a, $recv_b, $send_b, $recv_a) {
    my $length = 1 + int(rand(256 * 1024));
    my ($forward, $back) = (payload($seed, $length), payload($seed + 1, $length));
    my $read_all = async sub ($recv, $want) {
        my $got = '';
        while (length($got) < $want) {
            my $part = await $recv->($want - length($got));
            die "$name: early EOF\n" unless length $part;
            $got .= $part;
        }
        return $got;
    };
    my $at_b = $read_all->($recv_b, $length);
    my $at_a = $read_all->($recv_a, $length);
    await $send_a->($forward);
    await $send_b->($back);
    fail("$name-data", "$name: forward payload changed") unless await $at_b eq $forward;
    fail("$name-data", "$name: return payload changed") unless await $at_a eq $back;
    $ops{$name} += 2;
}

# Plain TCP: exchange on one connection for a while, then replace it.
async sub tcp_worker ($id) {
    my $listener = listener();
    my $seed = $id * 1000;
    while (!$stop) {
        my $pair = eval { await tcp_pair($listener) };
        unless ($pair) { fail('tcp', $@); await settle(); next }
        my ($a, $b) = @$pair;
        for (1 .. 20 + int(rand(30))) {
            last if $stop;
            my $ok = eval {
                await exchange('tcp', ++$seed,
                    sub ($bytes) { XPerl::Async::IO->write_all($a, $bytes, 10) },
                    sub ($n) { XPerl::Async::IO->read($b, $n, 10) },
                    sub ($bytes) { XPerl::Async::IO->write_all($b, $bytes, 10) },
                    sub ($n) { XPerl::Async::IO->read($a, $n, 10) });
                1;
            };
            fail('tcp', $@) unless $ok;
            last unless $ok;
        }
        XPerl::Async::IO->close_now($_) for $a, $b;
        ++$ops{'tcp-reconnect'};
    }
    close $listener;
}

# TLS over its own connection, with a new handshake after each batch.
async sub tls_worker ($id) {
    my $listener = listener();
    my $seed = $id * 1000 + 500_000;
    while (!$stop) {
        my ($client, $server);
        my $ok = eval {
            my ($a, $b) = @{await tcp_pair($listener)};
            my $c = XPerl::Async::IO::TLS->client($a, 'server.local', \%client_options, 20);
            my $s = XPerl::Async::IO::TLS->server($b, \%server_options, 20);
            ($client, $server) = (await $c, await $s);
            ++$ops{'tls-handshake'};
            for (1 .. 10 + int(rand(20))) {
                last if $stop;
                await exchange('tls', ++$seed,
                    sub ($bytes) { $client->write_all($bytes, 20) },
                    sub ($n) { $server->read($n, 20) },
                    sub ($bytes) { $server->write_all($bytes, 20) },
                    sub ($n) { $client->read($n, 20) });
            }
            1;
        };
        fail('tls', $@) unless $ok;
        await settle();
        for my $end ($client, $server) { eval { $end->close } if $end }
    }
    close $listener;
}

async sub pipe_worker () {
    my $seed = 900_000;
    while (!$stop) {
        pipe(my $r, my $w) or die "pipe: $!";
        for (1 .. 50) {
            last if $stop;
            my $length = 1 + int(rand(128 * 1024));
            my $bytes = payload(++$seed, $length);
            my $ok = eval {
                my $reader = (async sub () {
                    my $got = '';
                    while (length($got) < $length) {
                        my $part = await XPerl::Async::IO->read($r, $length - length($got), 10);
                        die "pipe: early EOF\n" unless length $part;
                        $got .= $part;
                    }
                    return $got;
                })->();
                await XPerl::Async::IO->write_all($w, $bytes, 10);
                fail('pipe-data', 'pipe payload changed') unless await $reader eq $bytes;
                ++$ops{pipe};
                1;
            };
            fail('pipe', $@) unless $ok;
            last unless $ok;
        }
        XPerl::Async::IO->close_now($_) for $r, $w;
    }
}

async sub udp_worker () {
    my $udp = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'udp')
        or die "udp: $!";
    binmode $udp;
    my $seed = 950_000;
    while (!$stop) {
        my $bytes = payload(++$seed, 1 + int(rand(8192)));
        my $ok = eval {
            my $packet = XPerl::Async::IO::UDP->receive($udp, 65535, 10);
            await XPerl::Async::IO::UDP->send($udp, $bytes, getsockname($udp), 10);
            fail('udp-data', 'datagram changed') unless (await $packet)->{bytes} eq $bytes;
            ++$ops{udp};
            1;
        };
        fail('udp', $@) unless $ok;
        await settle();
    }
    XPerl::Async::IO::UDP->close($udp);
}

async sub disk_worker ($id) {
    my $seed = 960_000 + $id * 1000;
    while (!$stop) {
        my $path = "$directory/file-$id-" . ($seed % 16);
        my $bytes = payload(++$seed, 1 + int(rand(512 * 1024)));
        my $ok = eval {
            await XPerl::Async::IO::Disk->write_file($path, $bytes, 20);
            my $back = await XPerl::Async::IO::Disk->read_file($path, length($bytes), 20);
            fail('disk-data', 'file contents changed') unless $back eq $bytes;
            my $stat = await XPerl::Async::IO::Disk->stat($path, 20);
            my $names = await XPerl::Async::IO::Disk->read_dir($directory, 4096, 1024 * 1024, 20);
            fail('disk-data', 'directory listing lost a file')
                unless grep { "$directory/$_" eq $path } @$names;
            $ops{disk} += 4;
            1;
        };
        fail('disk', $@) unless $ok;
        await settle();
    }
}

async sub dns_worker () {
    my %numeric = (socktype => SOCK_STREAM, flags => AI_NUMERICHOST | AI_NUMERICSERV);
    my %named = (socktype => SOCK_STREAM);
    while (!$stop) {
        my $ok = eval {
            my $a = await XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%numeric, 10);
            my $b = await XPerl::Async::IO::DNS->resolve('localhost', '80', \%named, 10);
            fail('dns-data', 'missing address') unless @$a && @$b;
            $ops{dns} += 2;
            1;
        };
        fail('dns', $@) unless $ok;
        await settle();
        await XPerl::Task->delay(0.005);
    }
}

# Timer churn: short waits, and long waits that are almost always
# cancelled, as I/O timeouts are in a server.
async sub timer_worker () {
    my @long;
    while (!$stop) {
        my @short = map { XPerl::Task->delay(rand(0.02)) } 1 .. 20;
        push @long, XPerl::Task->delay(3600) for 1 .. 20;
        while (@long > 2000) {
            my $victim = splice(@long, int(rand(@long)), 1);
            $victim->cancel;
            ++$ops{'timer-cancel'};
        }
        await $_ for @short;
        $ops{timer} += 20;
    }
    $_->cancel for @long;
}

# Reads that must time out, and reads that are cancelled while parked.
async sub timeout_worker () {
    pipe(my $r, my $w) or die "pipe: $!";
    while (!$stop) {
        my $ok = eval { await XPerl::Async::IO->read($r, 1, 0.02); 1 };
        if ($ok) { fail('timeout', 'an idle read returned data') }
        else { ++$ops{'timeout-expired'} }

        my $pending = XPerl::Async::IO->read($r, 1, 10);
        await XPerl::Task->delay(0);
        $pending->cancel;
        my $cancelled = !eval { await $pending; 1 };
        if ($cancelled) { ++$ops{'read-cancelled'} }
        else { fail('cancel', 'a cancelled read completed') }
    }
    XPerl::Async::IO->close_now($_) for $r, $w;
}

package Soak::Owner {
    our $live = 0;
    sub new ($class) { ++$live; return bless {}, $class }
    sub DESTROY { --$live }
}

# Owners dropped while their tasks wait must free the owner and cancel
# the task.
async sub owner_worker () {
    while (!$stop) {
        my @tasks;
        {
            my @owners = map { Soak::Owner->new } 1 .. 10;
            @tasks = map {
                my $owner = $_;
                (async sub ($o) { await XPerl::Task->delay(3600) })->($owner)->owned_by($owner);
            } @owners;
            await XPerl::Task->delay(0.001);
        }
        await XPerl::Task->delay(0.01);
        $ops{owned} += 10;
        my $alive = grep { !$_->failed } @tasks;
        if ($alive) {
            # The idle owner check may run up to a second later.
            await XPerl::Task->delay(1.5);
            $alive = grep { !$_->failed } @tasks;
            fail('owner', "$alive owned tasks outlived their owners") if $alive;
        }
    }
}

async sub process_worker () {
    my $seed = 990_000;
    while (!$stop) {
        my $bytes = payload(++$seed, 1 + int(rand(64 * 1024)));
        my $ok = eval {
            my $result = await XPerl::Async::IO::Process->capture([
                $^X, '-e', 'binmode STDIN; binmode STDOUT; local $/; print scalar reverse <STDIN>',
            ], input => $bytes, timeout => 20);
            fail('process-data', 'child output changed')
                unless $result->{stdout} eq reverse($bytes) && !$result->{exit_status};
            ++$ops{process};
            1;
        };
        fail('process', $@) unless $ok;
        await XPerl::Task->delay(0.2);
    }
}

# Driver lateness: how much later than requested a short timer fires.
async sub heartbeat () {
    while (!$stop) {
        my $start = time;
        await XPerl::Task->delay(0.01);
        push @lateness, time - $start - 0.01;
    }
}

sub table_size ($getter) {
    my $table = eval { $getter->($XPerl::Task::SCHEDULER) };
    return ref $table eq 'HASH' ? scalar(keys %$table) : undef;
}

# Writes one sample per interval and flags a workload that made no progress.
async sub sampler ($started) {
    my %last;
    my $next = $started + $opt{interval};
    while (!$stop) {
        await XPerl::Task->delay($next - time) if $next > time;
        $next += $opt{interval};
        my @late = sort { $a <=> $b } splice @lateness;
        my %delta = map { $_ => ($ops{$_} // 0) - ($last{$_} // 0) } keys %ops;
        %last = %ops;
        my @stalled = grep { !$delta{$_} } qw(tcp tls pipe udp disk dns timer);
        push @stalled, 'heartbeat' unless @late;
        emit({
            event => 'sample',
            elapsed => sprintf('%.1f', time - $started) + 0,
            rss_kib => rss_kib(),
            fds => fd_count(),
            timers => table_size(\&XPerl::Task::_sched_get_timers),
            io => table_size(\&XPerl::Task::_sched_get_io),
            owners_live => $Soak::Owner::live,
            lateness_ms => @late ? {
                p50 => sprintf('%.2f', 1000 * $late[$#late / 2]) + 0,
                p99 => sprintf('%.2f', 1000 * $late[int($#late * 0.99)]) + 0,
                max => sprintf('%.2f', 1000 * $late[-1]) + 0,
            } : undef,
            ops => \%delta,
            errors => {%errors},
        });
        # A sample taken while the workloads wind down says nothing about
        # stalls: some have already stopped.
        fail('stall', "no progress in: @stalled") if @stalled && !$stop;
    }
}

# The backend opens its long-lived descriptors on first use: the poller,
# io_uring and eventfd handles and the helpers' wakeup pipes. A short
# warm-up of the same workload opens them before the baseline is counted.
sub soak ($seconds, $started) {
    $stop = 0;
    my $root = async sub () {
        my @workers = (
            (map { tcp_worker($_) } 1 .. $opt{tcp}),
            (map { tls_worker($_) } 1 .. $opt{tls}),
            pipe_worker(), udp_worker(), disk_worker(1), disk_worker(2),
            dns_worker(), timer_worker(), timeout_worker(), owner_worker(),
            heartbeat(),
            ($processes ? process_worker() : ()),
        );
        my $sampler = defined $started ? sampler($started) : undef;
        my $begin = time;
        await XPerl::Task->delay(0.25) until $stop || time - $begin >= $seconds;
        $stop = 1;
        for my $worker (@workers) {
            my $ok = eval { await $worker; 1 };
            fail('worker', $@) unless $ok;
        }
        await $sampler if $sampler;
        return 1;
    };
    my $completed = eval { run($root->()) };
    fail('driver', $@) unless $completed;
}

soak(2, undef);
%ops = ();
my $fds_before = fd_count();
my $started = time;
emit({event => 'start', time => $started, pid => $$, perl => "$^V", options => \%opt,
    native_processes => $processes ? 1 : 0, fds => $fds_before, rss_kib => rss_kib()});

soak($opt{duration}, $started);

my $leaked_fds = fd_count() - $fds_before;
if ($ENV{SOAK_FD_DEBUG}) {
    opendir my $dh, '/proc/self/fd';
    print STDERR "fd $_ -> ", (readlink("/proc/self/fd/$_") // '?'), "\n" for sort { $a <=> $b } grep { /^\d+$/ } readdir $dh;
}
my $failed = keys %errors;
emit({event => 'end', elapsed => time - $started, fds => fd_count(),
    fd_growth => $leaked_fds, rss_kib => rss_kib(), errors => {%errors},
    ops_total => {%ops}, owners_live => $Soak::Owner::live,
    verdict => ($failed || $leaked_fds > 0) ? 'FAIL' : 'PASS'});
exit(($failed || $leaked_fds > 0) ? 1 : 0);
