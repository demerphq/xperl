use v5.40;
use async;
use XPerl::Async::IO;
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
use Config;
use POSIX ();
use XPerl::JSON ();
no warnings qw(experimental::builtin redefine);

my $sizes = shift // '100,1000';
my $rounds = shift // 3;
my $samples = shift // 3;
my $mode = shift // 'burst';
die 'Usage: counts rounds samples [burst|quiet]'
    unless $sizes =~ /\A[1-9][0-9]*(?:,[1-9][0-9]*)*\z/
        && $rounds =~ /\A[1-9][0-9]*\z/
        && $samples =~ /\A[1-9][0-9]*\z/ && !@ARGV && $mode =~ /\A(?:burst|quiet)\z/;
die 'This benchmark requires the native libuv backend'
    unless XPerl::Task::_native_backend();

sub now () { clock_gettime(CLOCK_MONOTONIC) }

sub quiet_sample ($count) {
    my (@readers, @writers, @measurements);
    for (1..$count) {
        pipe(my $reader, my $writer) or die "pipe (check the descriptor limit): $!";
        push @readers, $reader;
        push @writers, $writer;
    }
    my ($active, $checks) = (0, 0);
    my $validate = \&XPerl::Task::_io_valid;
    local *XPerl::Task::_io_valid = sub ($io) {
        ++$checks if $active;
        return $validate->($io);
    };
    my $body = async sub () {
        my @reads = map { XPerl::Async::IO->read($_, 1) } @readers;
        await XPerl::Task->delay(0);
        die 'Read admission did not park every operation'
            if grep { $_->state ne 'waiting' } @reads;
        for my $round (1..$rounds) {
            $checks = 0;
            $active = 1;
            my $start = now();
            for (1..100) { await XPerl::Task->delay(0) }
            push @measurements, {round => $round, turns => 100,
                seconds => now() - $start, validation_checks => $checks};
            $active = 0;
        }
    };
    run($body->());
    XPerl::Async::IO::UV::_reset();
    return \@measurements;
}

sub sample ($count) {
    my (@readers, @writers, @measurements);
    for (1..$count) {
        pipe(my $reader, my $writer) or die "pipe (check the descriptor limit): $!";
        push @readers, $reader;
        push @writers, $writer;
    }
    my ($active, $timer);
    # A timer can settle promptly but wait behind readers in the runnable
    # queue. Record both times before deciding where its latency comes from.
    my $poll_timers = \&XPerl::Task::_poll_timers;
    local *XPerl::Task::_poll_timers = sub () {
        $poll_timers->();
        if ($active && $timer->completed && !exists $active->{timer_settled_at}) {
            $active->{timer_settled_at} = now();
        }
    };
    # The outer poll includes identity checks and task settlement. The
    # backend wait measures native polling and event conversion separately.
    my $poll_io = \&XPerl::Task::_poll_io;
    local *XPerl::Task::_poll_io = sub (@args) {
        return $poll_io->(@args) unless $active;
        my $start = now();
        my $result = $poll_io->(@args);
        my $elapsed = now() - $start;
        $active->{max_poll_seconds} = $elapsed
            if $elapsed > $active->{max_poll_seconds};
        return $result;
    };
    my $wait = \&XPerl::Task::Backend::Libuv::wait;
    local *XPerl::Task::Backend::Libuv::wait = sub ($self, $seconds) {
        return $wait->($self, $seconds) unless $active && defined $seconds && $seconds == 0;
        my $start = now();
        my $events = $wait->($self, $seconds);
        my $elapsed = now() - $start;
        ++$active->{pumps};
        $active->{pump_events} += @$events if defined $events;
        $active->{max_pump_seconds} = $elapsed
            if $elapsed > $active->{max_pump_seconds};
        return $events;
    };
    my $body = async sub () {
        for my $round (1..$rounds) {
            my @reads = map { XPerl::Async::IO->read($_, 1) } @readers;
            my ($reads_done, $timer_done, $turns_before_drain) = (0, 0, 0);
            my $row = {round => $round,
                pumps => 0, pump_events => 0, max_pump_seconds => 0,
                max_poll_seconds => 0};
            my $start;
            my $drainer = (async sub () {
                for my $read (@reads) {
                    die 'Wrong public read result' unless await $read eq 'x';
                }
                $row->{drain_seconds} = now() - $start;
                $reads_done = 1;
            })->();
            await XPerl::Task->delay(0);
            die 'Read admission did not park every operation'
                if grep { $_->state ne 'waiting' } @reads;
            my $producer_start = now();
            CORE::syswrite($_, 'x') == 1 or die $! for @writers;
            $row->{producer_seconds} = now() - $producer_start;
            my $contender = (async sub () {
                while (!$reads_done || !$timer_done) {
                    ++$turns_before_drain unless $reads_done;
                    await XPerl::Task->delay(0);
                }
            })->();
            $start = now();
            $timer = XPerl::Task->delay(0.001);
            my $deadline = $timer->{deadline};
            $active = $row;
            await $timer;
            $row->{timer_lateness_seconds} = now() - $deadline;
            $timer_done = 1;
            await $drainer;
            await $contender;
            $row->{timer_settlement_lateness_seconds} = $row->{timer_settled_at} - $deadline;
            $row->{timer_dispatch_delay_seconds} = $row->{timer_lateness_seconds}
                - $row->{timer_settlement_lateness_seconds};
            delete $row->{timer_settled_at};
            $active = undef;
            $row->{contender_turns_before_drain} = $turns_before_drain;
            push @measurements, $row;
        }
    };
    run($body->());
    XPerl::Async::IO::UV::_reset();
    return \@measurements;
}

alarm 120;
my @results;
for my $count (split ',', $sizes) {
    for my $index (1..$samples) {
        push @results, {count => 0 + $count, sample => $index,
            rounds => $mode eq 'quiet' ? quiet_sample(0 + $count) : sample(0 + $count)};
    }
}
alarm 0;
say XPerl::JSON->new->canonical->pretty->encode({
    perl => "$^V", threads => $Config{useithreads}, cc => $Config{cc},
    ccflags => $Config{ccflags}, optimize => $Config{optimize}, os => $^O,
    descriptor_limit => POSIX::sysconf(POSIX::_SC_OPEN_MAX()),
    mode => $mode, timer_seconds => $mode eq 'burst' ? 0.001 : undef,
    samples => 0 + $samples, results => \@results,
});
