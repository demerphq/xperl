#!./perl
# Async files on libuv's shared thread pool: no thread per file, the disk
# share shared with Disk requests, hung operations, destruction while jobs
# run, other interpreters and fork.
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension($_) for qw(IO Time::HiRes);
    skip_all('requires async files on the libuv pool') unless eval {
        require XPerl::Async::IO;
        require XPerl::Async::IO::Worker;
        require XPerl::Async::IO::UV;
        XPerl::Async::IO::_perlio_available() && XPerl::Async::IO::Worker::_available()
            && XPerl::Async::IO::UV::_available();
    };
}
use xperl;
use XPerl::Async::IO;
use XPerl::Async::IO::Disk;
use File::Temp ();
use File::Spec ();
use Time::HiRes ();
use POSIX ();
$SIG{ALRM} = sub { die "async file pool test timed out\n" };
alarm 120;

my $directory = File::Spec->rel2abs(File::Temp::tempdir(DIR => '.', CLEANUP => 1));
my $source = "$directory/source";
{
    CORE::open(my $fh, '>:raw', $source) or die $!;
    CORE::print {$fh} 'pooled' or die $!;
    CORE::close($fh) or die $!;
}

sub service_state () { XPerl::Async::IO::Worker::_debug_state(0) }

sub wait_until ($label, $condition) {
    my $end = Time::HiRes::time() + 5;
    until ($condition->()) {
        die "$label did not happen" if Time::HiRes::time() > $end;
        Time::HiRes::sleep(.001);
    }
}

sub threads_now () {
    opendir(my $tasks, '/proc/self/task') or return undef;
    return scalar grep { !/^\./ } readdir $tasks;
}

sub descriptors_now () {
    opendir(my $fds, '/proc/self/fd') or return undef;
    return scalar grep { !/^\./ } readdir $fds;
}

# A disk hold blocks one of the service's pool threads in read until its
# pipe is written.
sub disk_hold () {
    pipe(my $reader, my $writer) or die $!;
    my $id = XPerl::Async::IO::Worker::_submit_fd(20, fileno($reader), 0, 1) // die $!;
    return {reader => $reader, writer => $writer, id => $id};
}

# A file hold makes the file's next operation block the same way, as an
# operation on a hung file system would.
sub file_hold ($handle) {
    pipe(my $reader, my $writer) or die $!;
    XPerl::Async::IO::Worker::_file_hold($handle, fileno($reader)) or die 'no file hold';
    return {reader => $reader, writer => $writer};
}

sub release ($hold) { syswrite($hold->{writer}, 'x') == 1 or die $! }

sub fails ($task) {
    return undef if eval { run($task); 1 };
    return $@ // 'failed';
}

my $file = run(XPerl::Async::IO->open('<', $source, 5));
is(XPerl::Async::IO::Worker::_file_info($file)->{mode}, 'libuv', 'an async file uses the libuv pool');
is(run(XPerl::Async::IO->read($file, 6, 5)), 'pooled', 'its reads complete');
run(XPerl::Async::IO->close($file, 5));
my $limit = service_state()->{limit};

SKIP: {
    my $before = threads_now();
    skip 'requires /proc/self/task', 3 unless defined $before;
    # Open many files and read them all at once. Each keeps its own pipe
    # for the PerlIO contract, but none starts a thread.
    my @files = map { XPerl::Async::IO->open('<', $source, 10) } 1 .. 200;
    @files = map { run($_) } @files;
    my @reads = map { XPerl::Async::IO->read($_, 6, 10) } @files;
    my $same = 1;
    $same &&= run($_) eq 'pooled' for @reads;
    ok($same, 'many files read concurrently');
    is(threads_now(), $before, 'open async files start no threads');
    ok(service_state()->{running} <= $limit, 'their operations stay within the disk share');
    run(XPerl::Async::IO->close($_, 5)) for @files;
}

{
    # File operations wait in the disk service's queue behind its share.
    my $reader = run(XPerl::Async::IO->open('<', $source, 5));
    my @holds = map { disk_hold() } 1 .. $limit;
    wait_until('holds start', sub { service_state()->{holding} == $limit });
    ok(fails(XPerl::Async::IO->read($reader, 6, .05)),
        'a file read waits while the disk share is full');
    is(service_state()->{queued}, 1, 'the read waits in the disk service queue');
    release($holds[0]);
    is(run(XPerl::Async::IO->read($reader, 6, 5)), 'pooled', 'the read runs when a slot frees');
    release($_) for @holds[1 .. $#holds];
    run(XPerl::Async::IO->close($reader, 5));
}

{
    # A hung file operation holds one slot. Disk requests use the rest.
    my $reader = run(XPerl::Async::IO->open('<', $source, 5));
    my $other = run(XPerl::Async::IO->open('<', $source, 5));
    my $hung = file_hold($reader);
    ok(fails(XPerl::Async::IO->read($reader, 6, .05)), 'a hung file read times out');
    wait_until('file hold', sub { XPerl::Async::IO::Worker::_file_info($reader)->{holding} == 1 });
    SKIP: {
        skip 'requires at least two pool threads per interpreter', 1 if $limit < 2;
        is(run(XPerl::Async::IO::Disk->read_file($source, 1024, 5)), 'pooled',
            'a hung file operation does not hold back disk requests');
    }

    # With every slot taken, a read whose task gave up and a Disk request
    # queue behind the hung read. When it returns nobody collects it, nor
    # the abandoned read, but the queue still advances.
    my @holds = map { disk_hold() } 2 .. $limit;
    wait_until('holds start', sub { service_state()->{holding} == $limit - 1 });
    ok(fails(XPerl::Async::IO->read($other, 6, .05)), 'a read behind the hung one gives up');
    my $request = XPerl::Async::IO::Disk->read_file($source, 1024, 5);
    release($hung);
    is(run($request), 'pooled', 'uncollected results do not hold back later work');
    release($_) for @holds;
    is(run(XPerl::Async::IO->read($other, 6, 5)), 'pooled', 'the abandoned read ran meanwhile');
    run(XPerl::Async::IO->close($other, 5));
    is(run(XPerl::Async::IO->read($reader, 6, 5)), 'pooled', 'the file recovers after the hang');
    run(XPerl::Async::IO->close($reader, 5));
}

SKIP: {
    my $baseline = descriptors_now();
    skip 'requires /proc/self/fd', 2 unless defined $baseline;
    # Freeing a file while its job runs leaves the job to free itself and
    # the file. The last one closes its descriptor and pipe.
    my $hold;
    {
        my $reader = run(XPerl::Async::IO->open('<', $source, 5));
        $hold = file_hold($reader);
        fails(XPerl::Async::IO->read($reader, 6, .05));
        wait_until('file hold', sub { XPerl::Async::IO::Worker::_file_info($reader)->{holding} == 1 });
        undef $reader;
    }
    pass('a file can be freed while its operation runs');
    # The hold pipe itself is still open here.
    release($hold);
    undef $hold;
    wait_until('file retirement', sub { descriptors_now() == $baseline });
    pass('the abandoned job freed the file and its descriptors');
}

SKIP: {
    skip 'requires ithreads', 3 unless $Config::Config{useithreads};
    skip 'requires threads extension', 3 unless eval { require threads; 1 };
    # A sibling interpreter fills its own disk share with hung file reads
    # and leaves. This interpreter's files and Disk requests keep working,
    # and the abandoned jobs free themselves when they return.
    pipe(my $reader, my $writer) or die $!;
    pipe(my $ready_reader, my $ready_writer) or die $!;
    my $sibling = threads->create(sub {
        my $share = do {
            XPerl::Async::IO::Worker::_notification_fd(0);
            XPerl::Async::IO::Worker::_debug_state(0)->{limit};
        };
        my @files = map { run(XPerl::Async::IO->open('<', $source, 5)) } 1 .. $share + 1;
        for my $handle (@files) {
            XPerl::Async::IO::Worker::_file_hold($handle, fileno($reader)) or die 'no hold';
            fails(XPerl::Async::IO->read($handle, 6, .01));
        }
        wait_until('sibling holds', sub {
            XPerl::Async::IO::Worker::_debug_state(0)->{running} == $share
                && XPerl::Async::IO::Worker::_debug_state(0)->{queued} == 1;
        });
        syswrite($ready_writer, 'r');
        # Leave with the reads still running and one still queued.
        return 'left';
    });
    sysread($ready_reader, my $byte, 1) == 1 or die 'sibling did not report';
    my $mine = run(XPerl::Async::IO->open('<', $source, 5));
    is(run(XPerl::Async::IO->read($mine, 6, 5)), 'pooled',
        'a sibling with hung file reads does not block this interpreter');
    is($sibling->join, 'left', 'the sibling exits while its file reads hang');
    syswrite($writer, 'x' x ($limit + 1));
    run(XPerl::Async::IO->close($mine, 5));
    is(run(XPerl::Async::IO::Disk->read_file($source, 1024, 5)), 'pooled',
        'disk work continues after the abandoned reads return');
}

{
    # Process exit does not wait for a hung file operation. The grandchild
    # keeps the hold's writer open until its parent has gone.
    my $start = Time::HiRes::time();
    fresh_perl_is(<<"CHILD", 'exiting', {}, 'process exit does not wait for a hung file operation');
use xperl;
use XPerl::Async::IO;
use Time::HiRes ();
pipe(my \$reader, my \$writer) or die \$!;
my \$parent = \$\$;
my \$pid = fork // die \$!;
if (!\$pid) {
    close \$reader;
    open STDOUT, '>', '/dev/null' or die \$!;
    open STDERR, '>', '/dev/null' or die \$!;
    my \$end = Time::HiRes::time() + 10;
    Time::HiRes::sleep(.05) while getppid() == \$parent && Time::HiRes::time() < \$end;
    exit 0;
}
close \$writer;
my \$file = run(XPerl::Async::IO->open('<', '$source', 5));
XPerl::Async::IO::Worker::_file_hold(\$file, fileno(\$reader)) or die 'no hold';
eval { run(XPerl::Async::IO->read(\$file, 6, .01)) };
my \$end = Time::HiRes::time() + 5;
until (XPerl::Async::IO::Worker::_file_info(\$file)->{holding} == 1) {
    die 'hold did not block' if Time::HiRes::time() > \$end;
    Time::HiRes::sleep(.001);
}
print 'exiting';
CHILD
    cmp_ok(Time::HiRes::time() - $start, '<', 5, 'exit does not wait for the hung read');
}

SKIP: {
    skip 'requires /proc/self/task', 1 unless defined threads_now();
    # Loading the Worker extension loads the pool, so files, Disk requests
    # and lookups together use only the pool's threads.
    local $ENV{UV_THREADPOOL_SIZE} = 2;
    fresh_perl_is(<<"CHILD", '3:libuv:libuv', {}, 'native I/O starts no threads beyond the pool');
use xperl;
use XPerl::Async::IO::Worker;
use XPerl::Async::IO;
use XPerl::Async::IO::Disk;
use XPerl::Async::IO::DNS;
my \@files = map { run(XPerl::Async::IO->open('<', '$source', 5)) } 1 .. 20;
run(XPerl::Async::IO->read(\$_, 6, 5)) for \@files;
run(XPerl::Async::IO::Disk->read_at('$source', 0, 6, 5));
run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '80', {}, 5));
opendir(my \$tasks, '/proc/self/task') or die \$!;
print scalar(grep { !/^\\./ } readdir \$tasks), ':',
    join ':', map { XPerl::Async::IO::Worker::_debug_state(\$_)->{mode} } 0, 1;
CHILD
}

{
    my $program = <<"CHILD";
use xperl;
use XPerl::Async::IO;
XPerl::Async::IO::Worker::_prefer_thread(1) or die 'too late';
my \$file = run(XPerl::Async::IO->open('<', '$source', 5));
print XPerl::Async::IO::Worker::_file_info(\$file)->{mode}, ':', run(XPerl::Async::IO->read(\$file, 6, 5));
CHILD
    fresh_perl_is($program, 'thread:pooled', {}, 'a file still gets its own thread without the pool');
}

SKIP: {
    skip 'requires fork', 2 unless $Config::Config{d_fork};
    skip 'requires ithreads', 2 unless $Config::Config{useithreads};
    skip 'requires threads extension', 2 unless eval { require threads; 1 };
    my $inherited = run(XPerl::Async::IO->open('<', $source, 5));
    pipe(my $reader, my $writer) or die $!;
    my $pid = fork // die $!;
    if (!$pid) {
        close $reader;
        my $used = eval { run(XPerl::Async::IO->read($inherited, 6, 5)); 1 } ? 'used' : 'rejected';
        # A new interpreter in the child opens files on a fresh pool.
        my $fresh = threads->create(sub {
            my $handle = run(XPerl::Async::IO->open('<', $source, 5));
            run(XPerl::Async::IO->read($handle, 6, 5));
        })->join;
        syswrite($writer, "$used:$fresh");
        close $writer;
        POSIX::_exit(0);
    }
    close $writer;
    my $report = do { local $/; <$reader> };
    waitpid($pid, 0);
    is($report, 'rejected:pooled', 'a forked child refuses inherited files and opens fresh ones');
    is(run(XPerl::Async::IO->read($inherited, 6, 5)), 'pooled', 'the parent keeps its file');
    run(XPerl::Async::IO->close($inherited, 5));
}

alarm 0;
done_testing();
