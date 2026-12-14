#!./perl
# Disk work on libuv's shared thread pool: per-interpreter admission,
# abandonment by an exiting interpreter, process exit and fork.
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all('requires native disk work on the libuv pool') unless eval {
        require XPerl::Async::IO::Worker;
        require XPerl::Async::IO::UV;
        XPerl::Async::IO::Worker::_available() && XPerl::Async::IO::UV::_available();
    };
}
use strict;
use warnings;
use async;
use XPerl::Async::IO::Disk;
use File::Temp ();
use File::Spec ();
use IO::Poll qw(POLLIN);
use Time::HiRes ();
use POSIX ();
use Errno ();
no warnings 'experimental::builtin';
$SIG{ALRM} = sub { die "async disk pool test timed out\n" };
alarm 90;

my $directory = File::Spec->rel2abs(File::Temp::tempdir(DIR => '.', CLEANUP => 1));
my $file = "$directory/data";
{
    open my $fh, '>:raw', $file or die $!;
    print {$fh} 'pooled';
    close $fh or die $!;
}

sub service_state () { XPerl::Async::IO::Worker::_debug_state() }

sub wait_until ($label, $condition) {
    my $end = Time::HiRes::time() + 5;
    until ($condition->()) {
        die "$label did not happen" if Time::HiRes::time() > $end;
        Time::HiRes::sleep(.001);
    }
}

# A hold blocks one pool thread in read until its pipe is written. Unlike
# the barrier the older tests use, it does not hold back other jobs.
sub hold () {
    pipe(my $reader, my $writer) or die $!;
    my $id = XPerl::Async::IO::Worker::_submit_fd(20, fileno($reader), 0, 1) // die $!;
    return {reader => $reader, writer => $writer, id => $id};
}

sub drain_raw ($wanted) {
    open my $notification, '<&', XPerl::Async::IO::Worker::_notification_fd() or die $!;
    my @rows;
    my $end = Time::HiRes::time() + 5;
    while (@rows < $wanted) {
        die 'pool results did not arrive' if Time::HiRes::time() > $end;
        my $poll = IO::Poll->new;
        $poll->mask($notification, POLLIN);
        $poll->poll(.1);
        push @rows, @{XPerl::Async::IO::Worker::_take()};
    }
    return \@rows;
}

is(run(XPerl::Async::IO::Disk->read_file($file)), 'pooled', 'disk requests complete on the libuv pool');
is(service_state()->{mode}, 'libuv', 'the disk service uses the libuv pool when the backend is loaded');
my $limit = service_state()->{limit};
ok($limit >= 1, 'the service has a running-job limit');

{
    my @cases = ([6, 3], [1, 1], [0, 1], [5000, 512]);
    for my $case (@cases) {
        my ($threads, $expected) = @$case;
        local $ENV{UV_THREADPOOL_SIZE} = $threads;
        fresh_perl_is(<<'CHILD', $expected, {}, "UV_THREADPOOL_SIZE=$threads lets an interpreter run $expected jobs");
use XPerl::Async::IO::Disk;
XPerl::Async::IO::WorkerService->get(0);
XPerl::Async::IO::Worker::_notification_fd();
print XPerl::Async::IO::Worker::_debug_state()->{limit};
CHILD
    }
}

{
    my @holds = map { hold() } 1 .. $limit + 2;
    wait_until('admission', sub {
        my $state = service_state();
        $state->{running} == $limit && $state->{queued} == 2;
    });
    pass('an interpreter runs at most its share of the pool and queues the rest');

    syswrite($holds[0]{writer}, 'x') == 1 or die $!;
    my $rows = drain_raw(1);
    is($rows->[0][0], $holds[0]{id}, 'the released job completes');
    wait_until('refill', sub {
        my $state = service_state();
        $state->{running} == $limit && $state->{queued} == 1;
    });
    pass('collecting a result starts the next queued job');

    syswrite($_->{writer}, 'x') == 1 or die $! for @holds[1 .. $#holds];
    $rows = drain_raw($limit + 1);
    is(scalar @$rows, $limit + 1, 'every held job completes');
    is(service_state()->{outstanding}, 0, 'completed holds release their credits');
    is(service_state()->{running}, 0, 'no job is left running');
}

{
    # A finished job starts the next queued one itself, so the queue
    # advances even when nobody collects results.
    my @holds = map { hold() } 1 .. $limit + 1;
    wait_until('admission', sub { service_state()->{queued} == 1 });
    syswrite($holds[0]{writer}, 'x') == 1 or die $!;
    wait_until('refill on completion', sub {
        my $state = service_state();
        $state->{queued} == 0 && $state->{holding} == $limit;
    });
    pass('a finished job starts the next queued job without collection');

    # A cancelled job leaves the queue at once, not when it reaches the head.
    pipe(my $reader, my $writer) or die $!;
    my $queued = XPerl::Async::IO::Worker::_submit_fd(20, fileno($reader), 0, 1) // die $!;
    wait_until('queueing', sub { service_state()->{queued} == 1 });
    XPerl::Async::IO::Worker::_cancel($queued);
    is(service_state()->{queued}, 0, 'cancelling a queued job removes it from the queue');
    my %rows = map { $_->[0] => $_ } @{drain_raw(2)};
    is($rows{$queued}[2], Errno::ECANCELED(), 'the cancelled job finishes without running');
    is(service_state()->{holding}, $limit, 'the cancelled job took no pool thread');

    syswrite($_->{writer}, 'x') == 1 or die $! for @holds[1 .. $#holds];
    drain_raw($limit);
    is(service_state()->{outstanding}, 0, 'every job is collected');
}

SKIP: {
    skip 'requires at least two pool threads per interpreter', 2 if $limit < 2;
    my $blocked = hold();
    wait_until('hold start', sub { service_state()->{holding} == 1 });
    is(run(XPerl::Async::IO::Disk->read_file($file)), 'pooled',
        'a blocked job does not hold back later disk requests');
    syswrite($blocked->{writer}, 'x') == 1 or die $!;
    my $rows = drain_raw(1);
    is($rows->[0][0], $blocked->{id}, 'the blocked job completes when released');
}

{
    my $program = <<"CHILD";
use async;
use XPerl::Async::IO::Disk;
no warnings 'experimental::builtin';
XPerl::Async::IO::Worker::_prefer_thread(1) or die 'too late';
my \$value = run(XPerl::Async::IO::Disk->read_file('$file'));
print XPerl::Async::IO::Worker::_debug_state()->{mode}, ':', \$value;
CHILD
    fresh_perl_is($program, 'thread:pooled', {}, 'a service can still use its own thread');
}

SKIP: {
    skip 'requires ithreads', 1 unless $Config::Config{useithreads};
    skip 'requires threads extension', 1 unless eval { require threads; 1 };
    fresh_perl_is(<<"CHILD", 'left:pooled:drained', {}, 'an exiting interpreter abandons its running and queued jobs');
use async;
use XPerl::Async::IO::Disk;
use threads ();
use Time::HiRes ();
no warnings 'experimental::builtin';
alarm 20;
XPerl::Async::IO::WorkerService->get(0);
XPerl::Async::IO::Worker::_notification_fd();
my \$limit = XPerl::Async::IO::Worker::_debug_state()->{limit};
pipe(my \$reader, my \$writer) or die \$!;
my \$child = threads->create(sub {
    XPerl::Async::IO::WorkerService->get(0);
    for (1 .. \$limit + 2) {
        XPerl::Async::IO::Worker::_submit_fd(20, fileno(\$reader), 0, 1) // die \$!;
    }
    my \$end = Time::HiRes::time() + 5;
    until (XPerl::Async::IO::Worker::_debug_state()->{holding} == \$limit) {
        die 'holds did not start' if Time::HiRes::time() > \$end;
        Time::HiRes::sleep(.001);
    }
    return 'left';
});
my \$value = \$child->join;
# The child's holds still occupy pool threads. The parent has its own share.
my \$read = run(XPerl::Async::IO::Disk->read_file('$file'));
# Released jobs find their interpreter gone and free what they own.
syswrite(\$writer, 'x' x \$limit);
Time::HiRes::sleep(.05);
run(XPerl::Async::IO::Disk->read_file('$file'));
print "\$value:\$read:drained";
CHILD
}

{
    # The grandchild keeps the write end open until its parent exits, or
    # for ten seconds, so the hold cannot finish while the process is
    # alive. The program exits only once the hold has passed the stop
    # check and is blocked in read on a pool thread, so a build that joins
    # pool threads at exit waits for the writer.
    my $start = Time::HiRes::time();
    fresh_perl_is(<<'CHILD', 'exiting', {}, 'process exit does not wait for a blocked pool job');
use XPerl::Async::IO::Disk;
use Time::HiRes ();
pipe(my $reader, my $writer) or die $!;
my $parent = $$;
my $pid = fork // die $!;
if (!$pid) {
    close $reader;
    open STDOUT, '>', '/dev/null' or die $!;
    open STDERR, '>', '/dev/null' or die $!;
    my $end = Time::HiRes::time() + 10;
    Time::HiRes::sleep(.05) while getppid() == $parent && Time::HiRes::time() < $end;
    exit 0;
}
close $writer;
XPerl::Async::IO::WorkerService->get(0);
XPerl::Async::IO::Worker::_submit_fd(20, fileno($reader), 0, 1) // die $!;
my $end = Time::HiRes::time() + 5;
until (XPerl::Async::IO::Worker::_debug_state()->{holding} == 1) {
    die 'hold did not block' if Time::HiRes::time() > $end;
    Time::HiRes::sleep(.001);
}
print 'exiting';
CHILD
    cmp_ok(Time::HiRes::time() - $start, '<', 5, 'exit does not wait for the open writer');
}

SKIP: {
    skip 'requires fork', 2 unless $Config::Config{d_fork};
    skip 'requires ithreads', 2 unless $Config::Config{useithreads};
    skip 'requires threads extension', 2 unless eval { require threads; 1 };
    pipe(my $reader, my $writer) or die $!;
    my $pid = fork // die $!;
    if (!$pid) {
        close $reader;
        my $inherited = eval { run(XPerl::Async::IO::Disk->read_file($file)); 1 } ? 'used' : 'rejected';
        # A new interpreter in the child gets its own service, and libuv
        # starts a new pool for this process.
        my $fresh = threads->create(sub { run(XPerl::Async::IO::Disk->read_file($file)) })->join;
        syswrite($writer, "$inherited:$fresh");
        close $writer;
        POSIX::_exit(0);
    }
    close $writer;
    my $report = do { local $/; <$reader> };
    waitpid($pid, 0);
    my ($inherited, $fresh) = split /:/, $report // '', 2;
    is($inherited, 'rejected', 'a forked child cannot use the service it inherited');
    is($fresh, 'pooled', 'a new interpreter in a forked child uses a fresh pool');
}

done_testing();
