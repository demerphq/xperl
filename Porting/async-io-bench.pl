use v5.40;
use async;
use XPerl::Task::Backend::Poll;
use XPerl::Async::IO;
use IO::Socket::IP;
use Socket qw(SOCK_STREAM);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
use Config;
use XPerl::JSON ();
no warnings qw(experimental::builtin redefine);

my $megabytes = shift // 16;
my $samples = shift // 5;
die 'Use positive integer MiB and sample counts' unless $megabytes =~ /\A[1-9][0-9]*\z/
    && $samples =~ /\A[1-9][0-9]*\z/;
my $chunk = 'x' x 65536;
require XPerl::Task::Backend::Libuv;
my $total = $megabytes * 1024 * 1024;
my @results;
for my $sample (0..$samples) {
    for my $backend ($sample % 2 ? ('native', 'uv', 'poll') : ('poll', 'uv', 'native')) {
        my $listener = IO::Socket::IP->new(LocalHost => '127.0.0.1', LocalPort => 0,
            Listen => 1, ReuseAddr => 1, Type => SOCK_STREAM) or die $!;
        my $client = IO::Socket::IP->new(PeerHost => '127.0.0.1',
            PeerPort => $listener->sockport, Type => SOCK_STREAM) or die $!;
        my $server = $listener->accept or die $!;
        my ($write, $read);
        local *XPerl::Task::_new_backend = $backend eq 'poll' ? sub { XPerl::Task::Backend::Poll->new }
            : sub { XPerl::Task::Backend::Libuv->new };
        local *XPerl::Task::_existing_backend = $backend eq 'poll' ? sub { undef }
            : sub { XPerl::Task::Backend::Libuv::_has_service() ? XPerl::Task::Backend::Libuv->new : undef };
        if ($backend eq 'native') {
            my $writer = XPerl::Task::Backend::Libuv::adopt_duplicate($client);
            my $reader = XPerl::Task::Backend::Libuv::adopt_duplicate($server);
            $write = sub { XPerl::Task::Backend::Libuv::write_task($writer, $chunk) };
            $read = sub { XPerl::Task::Backend::Libuv::read_task($reader, length($chunk)) };
        }
        else {
            $write = sub { XPerl::Async::IO->write_all($client, $chunk) };
            $read = sub { XPerl::Async::IO->read($server, length($chunk)) };
        }
        my $sender = async sub () {
            for (1..$total / length($chunk)) { await $write->() }
        };
        my $receiver = async sub () {
            my $bytes = 0;
            while ($bytes < $total) {
                my $part = await $read->();
                die 'Premature benchmark EOF' unless length $part;
                $bytes += length $part;
            }
            return $bytes;
        };
        my $root = async sub () {
            my $sending = $sender->();
            my $receiving = $receiver->();
            await $sending;
            return await $receiving;
        };
        my $start = clock_gettime(CLOCK_MONOTONIC);
        my $received = run($root->());
        my $seconds = clock_gettime(CLOCK_MONOTONIC) - $start;
        die 'Incorrect benchmark byte count' unless $received == $total;
        push @results, {backend => $backend, sample => $sample, seconds => $seconds,
            mib_per_second => $megabytes / $seconds} if $sample;
        XPerl::Task::Backend::Libuv::_reset() if $backend ne 'poll';
    }
}
say XPerl::JSON->new->canonical->pretty->encode({
    perl => $^V . '', threads => $Config{useithreads}, cc => $Config{cc},
    ccflags => $Config{ccflags}, optimize => $Config{optimize}, os => $^O,
    bytes_per_sample => $total, chunk_bytes => length($chunk),
    warmup_per_backend => 1, results => \@results,
});
