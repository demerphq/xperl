use v5.40;
use async;
use feature 'defer';
no warnings qw(experimental::builtin experimental::defer redefine);
use Config;
use Getopt::Long qw(GetOptions);

my ($counts, $waves, $interval, $minimum, $maximum, $seconds, $precision) =
    ('128,512', 32, 0.002, 8, 24, 60, 0.05);
my ($instrument, $probe_lib, $fairness) = (1, undef, 0);
GetOptions('counts=s' => \$counts, 'waves=i' => \$waves,
    'interval=f' => \$interval, 'min-samples=i' => \$minimum,
    'max-samples=i' => \$maximum, 'max-seconds=f' => \$seconds,
    'precision=f' => \$precision, 'instrument!' => \$instrument,
    'probe-lib=s' => \$probe_lib, 'fairness!' => \$fairness)
    or die "Invalid benchmark options\n";
die "Use positive counts, waves, interval and sample limits\n"
    unless $counts =~ /\A[1-9][0-9]*(?:,[1-9][0-9]*)*\z/ && !@ARGV
        && $waves > 0 && $waves <= 4096 && $interval > 0
        && $minimum >= 2 && $maximum >= $minimum;

unshift @INC, $probe_lib if defined $probe_lib;
require XBench;
require XStats::Full;
require XPerl::Async::IO;
require Time::HiRes;
require XPerl::JSON;
require Digest::SHA;
require POSIX;
require DynaLoader;
die "This benchmark requires the native libuv backend\n"
    unless XPerl::Task::_native_backend();

my $native_snapshot;
if (defined $probe_lib) {
    my $symbol = DynaLoader::dl_find_symbol_anywhere('xperl_async_dispatch_snapshot')
        or die "The selected native library has no dispatch probe\n";
    $native_snapshot = DynaLoader::dl_install_xsub(
        'XPerl::Benchmark::DispatchProbe::snapshot', $symbol);
}
my $native_library;
{
    no warnings 'once';
    ($native_library) = grep { m{/auto/XPerl/Async/IO/UV/UV\.[^/]+\z} }
        @DynaLoader::dl_shared_objects;
}
die "Cannot identify the loaded native library\n" unless defined $native_library;

sub now () { Time::HiRes::clock_gettime(Time::HiRes::CLOCK_MONOTONIC()) }

sub digest ($path) {
    open my $file, '<', $path or die "$path: $!";
    binmode $file;
    return Digest::SHA->new(256)->addfile($file)->hexdigest;
}

sub progress_window ($row, $time) {
    my $index = int(($time - $row->{progress_start}) / 0.1);
    return $row->{progress}{$index} //= {
        contender_turns => 0, read_completions => 0, timer_observations => 0,
        readiness_events => $instrument ? 0 : undef,
        max_contender_gap_seconds => 0, max_timer_lateness_seconds => 0,
    };
}

sub profile ($count) {
    my (@readers, @writers);
    for (1..$count) {
        pipe(my $reader, my $writer) or die "pipe (check descriptor limit): $!";
        push @readers, $reader;
        push @writers, $writer;
    }
    pipe(my $start_reader, my $start_writer) or die "start pipe: $!";
    my ($timing_reader, $timing_writer);
    pipe($timing_reader, $timing_writer) or die "timing pipe: $!" if $fairness;
    my $producer = fork() // die "fork: $!";
    if (!$producer) {
        close $start_writer;
        close $timing_reader if $fairness;
        close $_ for @readers;
        sysread($start_reader, my $go, 1) == 1 or POSIX::_exit(2);
        my $next = now();
        my ($first, $last, $max_lateness) = ($next, $next, 0);
        for my $wave (1..$waves) {
            my $remaining = $next - now();
            Time::HiRes::sleep($remaining) if $remaining > 0;
            if ($fairness) {
                my $late = now() - $next;
                $max_lateness = $late if $late > $max_lateness;
            }
            my $byte = chr(65 + $wave % 26);
            syswrite($_, $byte) == 1 or POSIX::_exit(3) for @writers;
            $last = now() if $fairness;
            $next += $interval;
        }
        if ($fairness) {
            close $_ for @writers;
            my $wire = XPerl::JSON->new->encode([$first, $last, $max_lateness]);
            syswrite($timing_writer, $wire) == length($wire) or POSIX::_exit(4);
        }
        POSIX::_exit(0);
    }
    my $reaped = 0;
    defer {
        unless ($reaped) {
            kill 'TERM', $producer;
            waitpid($producer, 0);
        }
    }
    close $start_reader;
    close $timing_writer if $fairness;
    close $_ for @writers;

    my $row = {map { $_ => 0 } qw(poll_seconds backend_seconds rows_seconds
        finish_seconds max_poll_seconds max_batch events poll_calls turns)};
    $row->{verified_bytes} = $count * $waves;
    $row->{timer_lateness_seconds} = [];
    my ($active, $in_poll, $finishing) = (0, 0, 0);
    my ($last_turn, $pending_timer, $pending_timing);
    $row->{timer_samples} = [] if $fairness && $instrument;
    my $poll = \&XPerl::Task::_poll_io;
    my $wait = \&XPerl::Task::Backend::Libuv::wait;
    my $events = \&XPerl::Task::Backend::Libuv::_events;
    my $finish = \&XPerl::Task::_finish;

    local *XPerl::Task::_poll_io = sub (@args) {
        return $poll->(@args) unless $active && $instrument;
        ++$in_poll;
        defer { --$in_poll }
        my $start = now();
        my $result = $poll->(@args);
        my $elapsed = now() - $start;
        $row->{poll_seconds} += $elapsed;
        ++$row->{poll_calls};
        $row->{max_poll_seconds} = $elapsed if $elapsed > $row->{max_poll_seconds};
        return $result;
    };
    local *XPerl::Task::Backend::Libuv::wait = sub ($self, $timeout) {
        return $wait->($self, $timeout) unless $active && $instrument;
        die "Unexpected blocking wait while contender is runnable\n"
            if !defined $timeout || $timeout != 0;
        my $start = now();
        my $result = $wait->($self, $timeout);
        my $stop = now();
        $row->{backend_seconds} += $stop - $start;
        $row->{events} += @$result;
        $row->{max_batch} = @$result if @$result > $row->{max_batch};
        progress_window($row, $stop)->{readiness_events} += @$result if $fairness;
        return $result;
    };
    local *XPerl::Task::Backend::Libuv::_events = sub () {
        return $events->() unless $active && $instrument;
        my $start = now();
        my $result = $events->();
        $row->{rows_seconds} += now() - $start;
        return $result;
    };
    local *XPerl::Task::_finish = sub (@args) {
        return $finish->(@args) unless $active && $instrument;
        my $tracked = $fairness && $pending_timer && !exists($pending_timing->{settled_at})
            && builtin::refaddr($args[0]) == builtin::refaddr($pending_timer);
        unless ($in_poll && !$finishing) {
            my $result = $finish->(@args);
            if ($tracked && $pending_timer->{state} >= 2) {
                $pending_timing->{settled_at} = now();
                $pending_timing->{ready_queue_depth} = @{$XPerl::Task::SCHEDULER->{ready}};
            }
            return $result;
        }
        $finishing = 1;
        defer { $finishing = 0 }
        my $start = now();
        my $result = $finish->(@args);
        $row->{finish_seconds} += now() - $start;
        if ($tracked && $pending_timer->{state} >= 2) {
            $pending_timing->{settled_at} = now();
            $pending_timing->{ready_queue_depth} = @{$XPerl::Task::SCHEDULER->{ready}};
        }
        return $result;
    };
    unless ($instrument) {
        *XPerl::Task::_poll_io = $poll;
        *XPerl::Task::Backend::Libuv::wait = $wait;
        *XPerl::Task::Backend::Libuv::_events = $events;
        *XPerl::Task::_finish = $finish;
    }

    my $body = async sub () {
        my $done = 0;
        my @first = map { XPerl::Async::IO->read($_, 1) } @readers;
        my $index = 0;
        my @reads = map {
            my $handle = $_;
            my $first = $first[$index++];
            (async sub () {
                for my $wave (1..$waves) {
                    my $value = await ($wave == 1 ? $first : XPerl::Async::IO->read($handle, 1));
                    die "Unexpected byte in wave $wave\n" unless $value eq chr(65 + $wave % 26);
                    ++progress_window($row, now())->{read_completions} if $fairness && $active;
                }
            })->();
        } @readers;
        await XPerl::Task->delay(0);
        die "Read admission did not park every operation\n"
            if keys(%{$XPerl::Task::SCHEDULER->{io}}) != $count
                || grep { $_->state ne 'waiting' || !$_->{dependency}{io} } @first;

        my ($contender_armed, $ticker_armed, $pending_deadline);
        my $contender = (async sub () {
            $contender_armed = 1;
            while (!$done) {
                await XPerl::Task->delay(0);
                ++$row->{turns} if $active && !$done;
                if ($fairness && $active) {
                    my $time = now();
                    my $window = progress_window($row, $time);
                    ++$window->{contender_turns};
                    my $gap = $time - ($last_turn // $row->{progress_start});
                    $window->{max_contender_gap_seconds} = $gap
                        if $gap > $window->{max_contender_gap_seconds};
                    $last_turn = $time;
                }
            }
        })->();
        my $ticker = (async sub () {
            while (!$done) {
                my $timer = XPerl::Task->delay(0.005);
                my $deadline = $timer->{deadline};
                $pending_deadline = $deadline;
                if ($fairness && $instrument) {
                    $pending_timer = $timer;
                    $pending_timing = {deadline => $deadline};
                    push @{$row->{timer_samples}}, $pending_timing;
                }
                $ticker_armed = 1;
                await $timer;
                if ($active && !$done) {
                    my $time = now();
                    $pending_timing->{continued_at} = $time if $fairness && $instrument;
                    my $late = $time - $deadline;
                    push @{$row->{timer_lateness_seconds}}, $late;
                    if ($fairness && $active) {
                        my $window = progress_window($row, $time);
                        ++$window->{timer_observations};
                        $window->{max_timer_lateness_seconds} = $late
                            if $late > $window->{max_timer_lateness_seconds};
                    }
                }
            }
        })->();
        await XPerl::Task->delay(0) until $contender_armed && $ticker_armed;

        $active = 1;
        $native_snapshot->(1) if $native_snapshot && $instrument;
        my $start = now();
        $row->{progress_start} = $start if $fairness;
        syswrite($start_writer, 's') == 1 or die "start producer: $!";
        await $_ for @reads;
        my $stop = now();
        $row->{drain_seconds} = $stop - $start;
        if ($fairness) {
            if ($instrument) {
                $row->{timer_state_at_drain} = $pending_timer->state;
                $row->{timer_samples} = [map {
                    my $sample = $_;
                    +{deadline_seconds => $sample->{deadline} - $start,
                        settlement_lateness_seconds => exists($sample->{settled_at})
                            ? $sample->{settled_at} - $sample->{deadline} : undef,
                        continuation_lateness_seconds => exists($sample->{continued_at})
                            ? $sample->{continued_at} - $sample->{deadline} : undef,
                        dispatch_delay_seconds => exists($sample->{continued_at})
                            && exists($sample->{settled_at})
                            ? $sample->{continued_at} - $sample->{settled_at} : undef,
                        ready_queue_depth => $sample->{ready_queue_depth}}
                } @{$row->{timer_samples}}];
            }
            $row->{pending_timer_overdue_seconds} = $stop > $pending_deadline
                ? $stop - $pending_deadline : 0;
            my $window = progress_window($row, $stop);
            my $gap = $stop - ($last_turn // $start);
            $window->{max_contender_gap_seconds} = $gap
                if $gap > $window->{max_contender_gap_seconds};
        }
        $active = 0;
        if ($native_snapshot && $instrument) {
            @{$row}{qw(native_calls native_seconds max_native_seconds)} = @{$native_snapshot->(0)};
        }
        $done = 1;
        await $contender;
        await $ticker;
    };
    run($body->());
    $reaped = waitpid($producer, 0) == $producer;
    $reaped && !$? or die "Producer failed: $?\n";
    if ($fairness) {
        my $wire = do { local $/; <$timing_reader> };
        my ($first, $last, $late) = @{XPerl::JSON->new->decode($wire)};
        $row->{producer_seconds} = $last - $first;
        $row->{producer_start_seconds} = $first - $row->{progress_start};
        $row->{producer_finish_seconds} = $last - $row->{progress_start};
        $row->{producer_max_wave_start_lateness_seconds} = $late;
        my $progress = delete $row->{progress};
        delete $row->{progress_start};
        # Include empty windows so a long pause cannot disappear from the
        # report. The last window may cover less than 100 ms.
        $row->{progress_windows} = [map {
            {start_seconds => $_ * 0.1,
                duration_seconds => $_ * 0.1 + 0.1 > $row->{drain_seconds}
                    ? $row->{drain_seconds} - $_ * 0.1 : 0.1,
                %{ $progress->{$_} // {
                    contender_turns => 0, read_completions => 0, timer_observations => 0,
                    readiness_events => $instrument ? 0 : undef,
                    max_contender_gap_seconds => 0, max_timer_lateness_seconds => 0,
                } }}
        } 0..int($row->{drain_seconds} / 0.1)];
        $row->{contender_max_gap_seconds} = XStats::Full->new([
            map { $_->{max_contender_gap_seconds} } @{$row->{progress_windows}}
        ])->max;
    }
    XPerl::Async::IO::UV::_reset();
    if ($instrument) {
        $row->{backend_other_seconds} = $row->{backend_seconds} - $row->{rows_seconds}
            - ($row->{native_seconds} // 0);
        $row->{poll_other_seconds} = $row->{poll_seconds} - $row->{backend_seconds}
            - $row->{finish_seconds};
    }
    else {
        delete @{$row}{qw(poll_seconds backend_seconds rows_seconds finish_seconds
            max_poll_seconds max_batch events poll_calls)};
    }
    return $row;
}

my (@observations, $phase);
my $bench = XBench->new(min_samples => $minimum, max_samples => $maximum,
    max_seconds => $seconds, target_rel_precision => $precision, seed => 1);
for my $count (split ',', $counts) {
    $bench->add(name => "dispatch-$count", operations => $count * $waves,
        resolution => Time::HiRes::clock_getres(Time::HiRes::CLOCK_MONOTONIC()),
        before_sample => sub ($current, $operations) { $phase = $current },
        measure => sub {
            my $row = profile(0 + $count);
            push @observations, {count => 0 + $count, phase => $phase, %$row};
            return $row->{drain_seconds};
        });
}
my $results = $bench->run;
my @components;
for my $count (split ',', $counts) {
    my @rows = grep { $_->{count} == $count && $_->{phase} eq 'sample' } @observations;
    my %summary;
    for my $key (sort grep { /_seconds\z/ && ref($rows[0]{$_}) ne 'ARRAY' } keys %{$rows[0]}) {
        my $stats = XStats::Full->new([map { $_->{$key} } @rows]);
        $summary{$key} = {mean => $stats->mean, median => $stats->median,
            interval => $stats->bootstrap_interval(seed => 1, resamples => 2000)};
    }
    push @components, {count => 0 + $count, summary => \%summary};
}
say XPerl::JSON->new->canonical->pretty->encode({
    interpreter => $^X, interpreter_sha256 => digest($^X),
    benchmark_sha256 => digest(__FILE__), task_sha256 => digest($INC{'XPerl/Task.pm'}),
    backend_sha256 => digest($INC{'XPerl/Task/Backend/Libuv.pm'}),
    native_library => $native_library, native_library_sha256 => digest($native_library),
    libuv_version => XPerl::Async::IO::UV::_libuv_version(),
    config => {map { $_ => $Config{$_} }
        qw(cc gccversion optimize ccflags archname osvers useithreads usemultiplicity)},
    uname => [POSIX::uname()],
    os => $^O, descriptor_limit => POSIX::sysconf(POSIX::_SC_OPEN_MAX()),
    waves => $waves, producer_interval_seconds => $interval,
    progress_window_seconds => $fairness ? 0.1 : undef,
    instrumented => $instrument, native_probe => $probe_lib,
    results => [map { $_->as_hash } @$results],
    components => \@components, observations => \@observations,
});

=head1 NAME

async_dispatch_bench - measure async dispatch stages under repeated input

=head1 SYNOPSIS

From a built Linux source tree:

    ./perl -Ilib Porting/build-async-dispatch-probe.pl \
        ../tmp/dispatch-probe
    ./perl -Ilib Porting/async-dispatch-bench.pl --counts 128,512 \
        --probe-lib ../tmp/dispatch-probe/lib \
        > ../tmp/dispatch.json
    ./perl -Ilib Porting/async-dispatch-bench.pl --counts 128,512 \
        --no-instrument > ../tmp/dispatch-control.json

=head1 DESCRIPTION

A separate process writes paced waves of bytes to pipes. Async readers
consume and verify every byte while a timer and an explicitly yielding task
compete for execution. Pipe setup, initial read admission and final cleanup
are outside the reported drain time. Slow receivers can make the producer
miss its requested schedule. This is a finite repeated-input workload,
not an indefinite stability test or a fairness guarantee.

XBench controls sampling and precision stopping for drain time per byte.
The JSON includes its raw samples, stopping reason and precision result.
Stage summaries use XStats on the same sample workloads, excluding warmup.
Their intervals describe means across samples, including the mean of each
sample's longest poll. They are not tail-latency percentiles. Precision
stopping applies to drain time, not independently to every stage.

C<poll_seconds> includes backend work, identity checks, deadline handling
and settlement. C<backend_seconds> includes native pumping, event row
construction and conversion to driver records. C<rows_seconds> measures
native-to-Perl row construction. C<finish_seconds> measures outermost
C<_finish> calls inside the poll, including timer settlement and observer
notification. C<poll_other_seconds> is the remaining poll time.

The optional probe measures C<uv_run> directly in an isolated copy of the
native extension. C<backend_other_seconds> subtracts that time and row
construction from the backend total. Without the probe it includes native
loop time. Residuals include measurement overhead, guards and bookkeeping;
they do not isolate conversion alone. Timings overlap as described above
and must not all be added together.

The probe needs a GNU-compatible linker and existing native object files.
Its builder requires a new output directory and records the commands and
object digests in C<build.json>.
Neither helper changes the normal native library. Use C<--no-instrument>
without C<--probe-lib> to measure the same workload without timing wrappers.
Instrumentation changes costs and batching; compare both modes before
drawing end-to-end performance conclusions. Never install the probe as a
production library.

Compare observed events with verified bytes. Several bytes may be available
before a reader rearms, so not every read requires a readiness observation.
The timer records continuation latency against its registered deadline and
does not create replacement samples for ticks missed while delayed.

C<--fairness> adds 100 ms progress windows for verified reads, timer
continuations and the yielding task. Empty windows are retained. The
longest contender gap includes the interval from measurement start to its
first turn and from its last turn to drain completion. Timer lateness is
measured when its continuation runs, rather than when the timer settles.
Instrumented fairness runs pair each ticker timer's deadline, settlement
and continuation. Settlement is recorded after that timer's C<_finish>
returns, including settlements outside I/O polling. The ready-queue depth
at that point helps distinguish late settlement from delayed execution.
That depth includes the ticker itself and may include stale queue entries.
Dispatch delay includes driver work between runnable tasks as well as
execution of earlier tasks.
An absent settlement or continuation is reported as null, and
C<timer_state_at_drain> distinguishes a pending timer from one whose
continuation has not run. These timestamps add instrumentation overhead.
The final window may be shorter. An unobserved timer at drain completion
has no continuation sample. C<pending_timer_overdue_seconds> records how
far its deadline has passed at that point. Instrumented windows include
readiness rows, grouped by backend wait return time. Control windows leave
that field undefined, rather than reporting an unmeasured zero.
The producer reports actual start and finish times and its worst wave-start
delay against the requested schedule.
These clocks and counters add overhead in both instrumented and control
modes. Compare like modes, and inspect the producer times and observed
events before describing the load as sustained readiness activity.

=cut
