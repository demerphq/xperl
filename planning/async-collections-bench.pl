use xperl;
use XPerl::Task ();
use XBench;
use XStats::Full ();
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC clock_getres);
use JSON::PP ();
use Config;

my $bench = XBench->new(min_samples => 10, max_samples => 40,
    max_seconds => 5, target_rel_precision => 0.05);
for my $count (100, 1000, 5000) {
    my @inputs = map { XPerl::Task->resolved($_) } 1 .. $count;
    run(XPerl::Task->all(@inputs));
    $bench->add(name => "all-$count", operations => $count,
        resolution => clock_getres(CLOCK_MONOTONIC), measure => sub {
            my $start = clock_gettime(CLOCK_MONOTONIC);
            my $values = run(XPerl::Task->all(@inputs));
            my $elapsed = clock_gettime(CLOCK_MONOTONIC) - $start;
            die 'incorrect collection' unless @$values == $count
                && $values->[0] == 1 && $values->[-1] == $count;
            return $elapsed;
        });
}
my $results = $bench->run;
say JSON::PP->new->canonical->pretty->encode({
    interpreter => $^X,
    config => { map { $_ => $Config{$_} } qw(cc optimize ccflags useithreads) },
    workload => 'collection creation and run over pre-resolved inputs',
    results => [map { $_->as_hash } @$results],
});
