use v5.40;
use async;
use XPerl::Async::IO;
use XPerl::Task::Backend::Poll;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
use Config;
use POSIX ();
use XPerl::JSON ();
no warnings qw(experimental::builtin redefine);

my $sizes = shift // '100,250';
my $wakes = shift // 25;
my $samples = shift // 3;
my $mode = shift // 'both';
die 'Usage: counts wakes samples [facade|public|both]'
    unless $sizes =~ /\A[1-9][0-9]*(?:,[1-9][0-9]*)*\z/
        && $wakes =~ /\A[1-9][0-9]*\z/ && $samples =~ /\A[1-9][0-9]*\z/
        && $mode =~ /\A(?:facade|public|both)\z/ && !@ARGV;

require XPerl::Task::Backend::Libuv;

sub measured ($code) {
    my ($user, $system) = times;
    my $start = clock_gettime(CLOCK_MONOTONIC);
    $code->();
    my $wall = clock_gettime(CLOCK_MONOTONIC) - $start;
    my ($end_user, $end_system) = times;
    my $cpu = $end_user + $end_system - $user - $system;
    $cpu = 0 if $cpu < 0;
    return { wall => $wall, cpu => $cpu };
}

sub endpoints ($count) {
    my (@readers, @peers);
    for (1..$count) {
        socketpair(my $reader, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC)
            or die "socketpair (check the descriptor limit): $!";
        push @readers, $reader;
        push @peers, $peer;
    }
    return (\@readers, \@peers);
}

sub cancellation_order ($count, $sample) {
    my @order = 0..$count-1;
    srand(1729 + $sample);
    for (my $i = $#order; $i > 0; --$i) {
        my $j = int(rand($i + 1));
        @order[$i, $j] = @order[$j, $i];
    }
    return \@order;
}

sub facade ($class, $readers, $peers, $order) {
    my $backend = $class->new;
    my @tokens;
    my $serial = 0;
    my %phases;
    $phases{register} = measured(sub {
        for my $handle (@$readers) {
            push @tokens, ++$serial;
            $backend->watch($serial, $handle, 1);
        }
        # Include deferred kernel registration here so the sparse phase
        # measures sockets whose watches are already armed.
        my $events = $backend->wait(0);
        die 'Unexpected initial readiness' unless $events && !@$events;
    });
    $phases{sparse} = measured(sub {
        for my $round (0..$wakes-1) {
            my $index = ($round * 7919) % @$readers;
            CORE::syswrite($peers->[$index], 'x') == 1 or die $!;
            my $events;
            for (1..100) {
                $events = $backend->wait(0);
                last if $events && @$events;
            }
            die 'Wrong readiness delivery' unless $events && @$events == 1
                && $events->[0][0] == $tokens[$index] && $events->[0][1] eq 'ready';
            my $bytes;
            CORE::sysread($readers->[$index], $bytes, 1) == 1 && $bytes eq 'x' or die $!;
            $backend->release($tokens[$index], 'delivered');
            $tokens[$index] = ++$serial;
            $backend->watch($serial, $readers->[$index], 1);
        }
    });
    $phases{cancel} = measured(sub { $backend->release($tokens[$_], 'cancelled') for @$order });
    $phases{retire} = measured(sub {
        $backend->wait(0) if $backend->can('needs_pump') && $backend->needs_pump;
    });
    die 'Unretired native watches' if $backend->can('needs_pump') && $backend->needs_pump;
    $backend->close;
    return \%phases;
}

sub public_driver ($class, $readers, $peers, $order) {
    local *XPerl::Task::_new_backend = sub { $class->new };
    local *XPerl::Task::_existing_backend = sub { undef };
    my $body = async sub () {
        my (@reads, %phases);
        $phases{register} = measured(sub {
            @reads = map { XPerl::Async::IO->read($_, 1) } @$readers;
            await XPerl::Task->delay(0);
        });
        $phases{sparse} = measured(sub {
            for my $round (0..$wakes-1) {
                my $index = ($round * 7919) % @$readers;
                CORE::syswrite($peers->[$index], 'x') == 1 or die $!;
                my $bytes = await $reads[$index];
                die 'Wrong public read result' unless $bytes eq 'x';
                $reads[$index] = XPerl::Async::IO->read($readers->[$index], 1);
                await XPerl::Task->delay(0);
            }
        });
        $phases{cancel} = measured(sub { $reads[$_]->cancel for @$order });
        $phases{retire} = measured(sub { XPerl::Task::_poll_io(0) });
        die 'Unretired public watches' if XPerl::Task::_backend_pending();
        return \%phases;
    };
    return run($body->());
}

my @results;
for my $count (split ',', $sizes) {
    for my $sample (1..$samples) {
        my $order = cancellation_order($count, $sample);
        for my $level ($mode eq 'both' ? qw(facade public) : $mode) {
            for my $backend ($sample % 2 ? qw(poll uv) : qw(uv poll)) {
                warn "$level $backend: count=$count sample=$sample\n"
                    if $ENV{XPERL_ASYNC_BENCH_PROGRESS};
                # Socket creation and native service teardown are outside
                # each timed phase. Public driver costs are kept separate.
                my ($readers, $peers) = endpoints($count);
                my $class = $backend eq 'uv' ? 'XPerl::Task::Backend::Libuv' : 'XPerl::Task::Backend::Poll';
                my $phases = $level eq 'facade'
                    ? facade($class, $readers, $peers, $order)
                    : public_driver($class, $readers, $peers, $order);
                push @results, {count => 0 + $count, sample => $sample,
                    level => $level, backend => $backend, phases => $phases};
                XPerl::Async::IO::UV::_reset() if XPerl::Async::IO::UV::_has_service();
            }
        }
    }
}
say XPerl::JSON->new->canonical->pretty->encode({
    perl => "$^V", threads => $Config{useithreads}, cc => $Config{cc},
    ccflags => $Config{ccflags}, optimize => $Config{optimize}, os => $^O,
    descriptor_limit => POSIX::sysconf(POSIX::_SC_OPEN_MAX()),
    wakes => 0 + $wakes, samples => 0 + $samples, results => \@results,
});
