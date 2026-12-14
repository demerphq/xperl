#!./perl
# Name lookups on libuv's shared thread pool: their own per-interpreter
# share, cancellation of queued lookups, other interpreters and fork.
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all('requires native lookups on the libuv pool') unless eval {
        require XPerl::Async::IO::Worker;
        require XPerl::Async::IO::UV;
        XPerl::Async::IO::Worker::_available(1) && XPerl::Async::IO::UV::_available();
    };
}
use strict;
use warnings;
use async;
use XPerl::Async::IO::DNS;
use XPerl::Async::IO::Disk;
use Socket qw(SOCK_STREAM AI_NUMERICHOST AI_NUMERICSERV);
use Errno qw(ECANCELED);
use File::Spec ();
use IO::Poll qw(POLLIN);
use Time::HiRes ();
use POSIX ();
no warnings 'experimental::builtin';
$SIG{ALRM} = sub { die "async DNS pool test timed out\n" };
alarm 90;

my %hints = (socktype => SOCK_STREAM, flags => AI_NUMERICHOST | AI_NUMERICSERV);
my $source = File::Spec->rel2abs('op/async_dns_pool.t');

sub lookup_state () { XPerl::Async::IO::Worker::_debug_state(1) }
sub disk_state () { XPerl::Async::IO::Worker::_debug_state(0) }

sub wait_until ($label, $condition) {
    my $end = Time::HiRes::time() + 5;
    until ($condition->()) {
        die "$label did not happen" if Time::HiRes::time() > $end;
        Time::HiRes::sleep(.001);
    }
}

# A hold blocks one of the lookup service's pool threads in read until its
# pipe is written, standing in for a resolver that does not answer.
sub hold () {
    pipe(my $reader, my $writer) or die $!;
    my $id = XPerl::Async::IO::Worker::_submit_fd(20, fileno($reader), 0, 1, undef, -1, 1)
        // die $!;
    return {reader => $reader, writer => $writer, id => $id};
}

sub drain_raw ($wanted) {
    open my $notification, '<&', XPerl::Async::IO::Worker::_notification_fd(1) or die $!;
    my @rows;
    my $end = Time::HiRes::time() + 5;
    while (@rows < $wanted) {
        die 'lookup results did not arrive' if Time::HiRes::time() > $end;
        my $poll = IO::Poll->new;
        $poll->mask($notification, POLLIN);
        $poll->poll(.1);
        push @rows, @{XPerl::Async::IO::Worker::_take(1)};
    }
    return \@rows;
}

my $answers = run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints));
ok(@$answers, 'lookups complete on the libuv pool');
is(lookup_state()->{mode}, 'libuv', 'the lookup service uses the libuv pool when the backend is loaded');
my $limit = lookup_state()->{limit};

{
    my @cases = ([8, 2], [4, 1], [1, 1], [1024, 256]);
    for my $case (@cases) {
        my ($threads, $expected) = @$case;
        local $ENV{UV_THREADPOOL_SIZE} = $threads;
        fresh_perl_is(<<'CHILD', "$expected:" . ($threads >= 2 ? $threads >> 1 : 1), {},
use XPerl::Async::IO::DNS;
XPerl::Async::IO::WorkerService->get(0);
XPerl::Async::IO::WorkerService->get(1);
XPerl::Async::IO::Worker::_notification_fd($_) for 0, 1;
print XPerl::Async::IO::Worker::_debug_state(1)->{limit}, ':',
    XPerl::Async::IO::Worker::_debug_state(0)->{limit};
CHILD
            "UV_THREADPOOL_SIZE=$threads gives lookups a quarter of the pool and disk half");
    }
}

{
    # Fill the interpreter's lookup share with unanswered lookups. Disk
    # work keeps its own share, and a further lookup waits in the queue.
    my @holds = map { hold() } 1 .. $limit;
    wait_until('holds start', sub { lookup_state()->{holding} == $limit });
    is(run(XPerl::Async::IO::Disk->read_at($source, 0, 8)), '#!./perl',
        'hung lookups do not hold back disk work');

    my $queued = XPerl::Async::IO::Worker::_submit_resolve('127.0.0.1', '443', 0, SOCK_STREAM, 0,
        AI_NUMERICHOST | AI_NUMERICSERV) // die $!;
    wait_until('queueing', sub { lookup_state()->{queued} == 1 });
    is(lookup_state()->{running}, $limit, 'a lookup beyond the share waits in the queue');

    XPerl::Async::IO::Worker::_cancel($queued, 1);
    syswrite($holds[0]{writer}, 'x') == 1 or die $!;
    my %rows = map { $_->[0] => $_ } @{drain_raw(2)};
    is($rows{$holds[0]{id}}[1], 1, 'the released lookup completes');
    is($rows{$queued}[2], ECANCELED, 'a cancelled queued lookup finishes without running');
    is(lookup_state()->{running}, $limit - 1, 'the cancelled lookup takes no pool thread');

    my $task = XPerl::Async::IO::DNS->resolve('127.0.0.1', '80', \%hints, 5);
    ok(scalar @{run($task)}, 'a new lookup runs in the freed slot while others still hang');

    syswrite($_->{writer}, 'x') == 1 or die $! for @holds[1 .. $#holds];
    my $rows = drain_raw($limit - 1);
    is(scalar @$rows, $limit - 1, 'every held lookup completes');
    is(lookup_state()->{outstanding}, 0, 'completed lookups release their credits');
    is(lookup_state()->{running}, 0, 'no lookup is left running');
}

{
    # A queued lookup whose task times out is cancelled. The timeout must
    # not wait for the hung lookups ahead of it.
    my @holds = map { hold() } 1 .. $limit;
    wait_until('holds start', sub { lookup_state()->{holding} == $limit });
    my $start = Time::HiRes::time();
    my $ok = eval { run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints, .05)); 1 };
    my $error = $@;
    ok(!$ok && "$error" =~ /timed out/, 'a queued lookup times out while the share is full');
    cmp_ok(Time::HiRes::time() - $start, '<', 3, 'the timeout does not wait for hung lookups');
    syswrite($_->{writer}, 'x') == 1 or die $! for @holds;
    ok(scalar @{run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints, 5))},
        'lookups resume once the hung ones return');
    wait_until('retirement', sub { lookup_state()->{outstanding} == 0 });
    is(lookup_state()->{running}, 0, 'the timed out lookup left nothing running');
}

{
    my $program = <<'CHILD';
use async;
use XPerl::Async::IO::DNS;
no warnings 'experimental::builtin';
XPerl::Async::IO::Worker::_prefer_thread(1) or die 'too late';
my $rows = run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443'));
print XPerl::Async::IO::Worker::_debug_state(1)->{mode}, ':', scalar(@$rows) ? 'found' : 'none';
CHILD
    fresh_perl_is($program, 'thread:found', {}, 'the lookup service can still use its own thread');
}

SKIP: {
    skip 'requires ithreads', 2 unless $Config::Config{useithreads};
    skip 'requires threads extension', 2 unless eval { require threads; 1 };
    # Another interpreter fills its own lookup share and keeps it. This
    # interpreter's lookups use its own share and still complete.
    pipe(my $reader, my $writer) or die $!;
    pipe(my $ready_reader, my $ready_writer) or die $!;
    my $sibling = threads->create(sub {
        XPerl::Async::IO::Worker::_notification_fd(1);
        my $own = XPerl::Async::IO::Worker::_debug_state(1)->{limit};
        for (1 .. $own) {
            XPerl::Async::IO::Worker::_submit_fd(20, fileno($reader), 0, 1, undef, -1, 1) // die $!;
        }
        wait_until('sibling holds',
            sub { XPerl::Async::IO::Worker::_debug_state(1)->{holding} == $own });
        syswrite($ready_writer, 'r');
        # Leave with the holds still running. They free themselves later.
        return 'held';
    });
    sysread($ready_reader, my $byte, 1) == 1 or die 'sibling did not report';
    ok(scalar @{run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints, 5))},
        'a sibling interpreter with hung lookups does not block this one');
    is($sibling->join, 'held', 'the sibling exits while its lookups hang');
    syswrite($writer, 'x' x $limit);
}

SKIP: {
    skip 'requires fork', 2 unless $Config::Config{d_fork};
    skip 'requires ithreads', 2 unless $Config::Config{useithreads};
    skip 'requires threads extension', 2 unless eval { require threads; 1 };
    pipe(my $reader, my $writer) or die $!;
    my $pid = fork // die $!;
    if (!$pid) {
        close $reader;
        my $inherited = eval {
            run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints, 5)); 1
        } ? 'used' : 'rejected';
        my $fresh = threads->create(sub {
            scalar @{run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints, 5))}
                ? 'found' : 'none';
        })->join;
        syswrite($writer, "$inherited:$fresh");
        close $writer;
        POSIX::_exit(0);
    }
    close $writer;
    my $report = do { local $/; <$reader> };
    waitpid($pid, 0);
    my ($inherited, $fresh) = split /:/, $report // '', 2;
    is($inherited, 'rejected', 'a forked child cannot use the lookup service it inherited');
    is($fresh, 'found', 'a new interpreter in a forked child looks up on a fresh pool');
}

alarm 0;
done_testing();
