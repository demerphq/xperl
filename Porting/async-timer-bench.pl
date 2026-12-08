use v5.40;
use async;
no warnings 'experimental::builtin';
use Config;
use Getopt::Long qw(GetOptions);

my ($counts, $turns, $minimum, $maximum, $seconds, $precision) =
    ('0,512', 100, 10, 40, 60, 0.03);
GetOptions('counts=s' => \$counts, 'turns=i' => \$turns,
    'min-samples=i' => \$minimum, 'max-samples=i' => \$maximum,
    'max-seconds=f' => \$seconds, 'precision=f' => \$precision)
    or die "Invalid benchmark options\n";
die "Use --counts 0,512 --turns 100 with positive sample and time limits\n"
    unless $counts =~ /\A[0-9]+(?:,[0-9]+)*\z/ && !@ARGV
        && $turns > 0 && $turns <= 1_000_000
        && $minimum >= 2 && $maximum >= $minimum;

# Load native measurement helpers at runtime so Porting can syntax-check
# this script with miniperl as well as with the complete interpreter.
require XBench;
require Time::HiRes;
require Digest::SHA;
require XPerl::JSON;
require POSIX;
require XPerl::Async::IO;
die "This benchmark requires the native libuv backend\n"
    unless XPerl::Task::_native_backend();

sub now () { Time::HiRes::clock_gettime(Time::HiRes::CLOCK_MONOTONIC()) }

sub measure ($count, $phase) {
    my (@readers, @writers);
    for (1..$count) {
        pipe(my $reader, my $writer) or die "pipe: $!";
        push @readers, $reader;
        push @writers, $writer;
    }
    my $body = async sub () {
        my $start = now();
        my @reads = map { XPerl::Async::IO->read($_, 1, 300) } @readers;
        await XPerl::Task->delay(0);
        my $admission = now() - $start;
        die "Read admission did not park every operation\n"
            if grep { $_->state ne 'waiting' } @reads;
        return $admission if $phase eq 'admission';

        $start = now();
        for (1..$turns) { await XPerl::Task->delay(0) }
        my $elapsed = now() - $start;
        die "A quiet read completed during the measurement\n"
            if grep { $_->state ne 'waiting' } @reads;
        return $elapsed;
    };
    my $elapsed = run($body->());
    XPerl::Async::IO::UV::_reset();
    return $elapsed;
}

sub digest ($path) {
    open my $file, '<', $path or die "$path: $!";
    binmode $file;
    return Digest::SHA->new(256)->addfile($file)->hexdigest;
}

my $bench = XBench->new(min_samples => $minimum, max_samples => $maximum,
    max_seconds => $seconds, target_rel_precision => $precision);
my $resolution = Time::HiRes::clock_getres(Time::HiRes::CLOCK_MONOTONIC());
for my $count (split ',', $counts) {
    $count = 0 + $count;
    for my $phase ($count ? ('admission', 'quiet') : ('quiet')) {
        # Report only the selected phase. Pipe setup, run teardown and
        # result checks stay outside its duration and inside XBench's budget.
        $bench->add(name => "$phase-$count",
            measure => sub { measure($count, $phase) },
            operations => $phase eq 'admission' ? $count : $turns,
            resolution => $resolution);
    }
}
my $results = $bench->run;
say XPerl::JSON->new->canonical->pretty->encode({
    interpreter => $^X, interpreter_sha256 => digest($^X),
    task_module => $INC{'XPerl/Task.pm'},
    task_sha256 => digest($INC{'XPerl/Task.pm'}),
    benchmark_sha256 => digest(__FILE__),
    perl => "$^V", xbench_version => $XBench::VERSION,
    config => {map { $_ => $Config{$_} }
        qw(cc gccversion optimize ccflags useithreads usemultiplicity)},
    os => $^O, descriptor_limit => POSIX::sysconf(POSIX::_SC_OPEN_MAX()),
    counts => $counts, turns => $turns, read_timeout_seconds => 300,
    results => [map { $_->as_hash } @$results],
});
