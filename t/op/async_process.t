#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('B');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all('requires native process support') unless eval {
        require XPerl::Async::IO::UV;
        require XPerl::Async::IO::Worker;
        XPerl::Async::IO::UV::_available() && XPerl::Async::IO::UV::_process_available()
            && XPerl::Async::IO::Worker::_sigpipe_available();
    };
}
use v5.40;
use async;
use Config ();
use XPerl::Async::IO::Process;
use XPerl::Async::IO ();
use File::Temp ();
use File::Spec ();
use Errno qw(EAGAIN ECHILD ENOENT);
use POSIX qw(WNOHANG);
no warnings 'experimental::builtin';

$SIG{ALRM} = sub { die "async process test timed out\n" };
alarm 60;
my $directory = File::Spec->rel2abs(File::Temp::tempdir(DIR => '.', CLEANUP => 1));

sub command ($program, @arguments) { return [$^X, '-e', $program, @arguments] }
sub error_of ($task) {
    my $ok = eval { run($task); 1 };
    die 'expected failure' if $ok;
    return $@;
}
async sub retire () {
    my $end = XPerl::Task::_now() + 3;
    while (XPerl::Async::IO::UV::_process_count()) {
        die 'native process did not retire' if XPerl::Task::_now() > $end;
        await XPerl::Task->delay(.001);
    }
}

{
    my $result = run(XPerl::Async::IO::Process->capture(command(
        'binmode STDOUT; print "out\0put"; print STDERR "error\n"; exit 7')));
    is($result->{stdout}, "out\0put", 'capture preserves binary stdout');
    is($result->{stderr}, "error\n", 'capture keeps stderr separate');
    is($result->{exit_status}, 7, 'a nonzero program exit is returned as status');
    is($result->{signal}, 0, 'ordinary exit has no terminating signal');
}
{
    my $input = 'i' x (256 * 1024);
    my $task = XPerl::Async::IO::Process->capture(command(q{
        binmode STDIN; binmode STDOUT; binmode STDERR;
        print STDOUT 'o' x (128 * 1024);
        print STDERR 'e' x (128 * 1024);
        my $input = do { local $/; <STDIN> };
        print STDOUT length($input);
    }), input => $input);
    $input = 'changed';
    my $result = run($task);
    is($result->{stdout}, ('o' x (128 * 1024)) . (256 * 1024),
        'stdin feeds concurrently with output draining and snapshots its bytes');
    is($result->{stderr}, 'e' x (128 * 1024), 'large stderr cannot deadlock behind stdout or input');
}
{
    my $argv = command('print $ARGV[0]', 'original');
    my $task = XPerl::Async::IO::Process->capture($argv);
    $argv->[-1] = 'changed';
    is(run($task)->{stdout}, 'original', 'capture snapshots command arguments before execution');
    my $result = run(XPerl::Async::IO::Process->capture(command('my $n = sysread STDIN, my $b, 1; print $n')));
    is($result->{stdout}, '0', 'omitted input closes stdin and supplies EOF');
    $result = run(XPerl::Async::IO::Process->capture(command(''), max_stdout => 0, max_stderr => 0));
    is($result->{stdout}, '', 'zero output limits accept empty streams');
    is($result->{stderr}, '', 'zero stderr limit accepts EOF');
    $result = run(XPerl::Async::IO::Process->capture(command('close STDIN; print "done"; select undef, undef, undef, .01'),
        input => 'x' x (1024 * 1024)));
    is($result->{stdout}, 'done', 'a child can close stdin without accepting all input');
}
for my $stream ('STDOUT', 'STDERR') {
    my $task = XPerl::Async::IO::Process->capture(command("print $stream 'x' x 10000"),
        max_stdout => 10, max_stderr => 10);
    my $error = error_of($task);
    isa_ok($error, 'XPerl::Exception');
    ok($error->has_diagnostic('ERROR_ASYNC_IO_LIMIT',
        resource => lc($stream) . '_bytes', limit => 10),
        'output overflow retains the stream and configured limit');
}
{
    my $error = error_of(XPerl::Async::IO::Process->capture(["$directory/missing"]));
    is(XPerl::Async::IO::_details($error)->{errno}, ENOENT, 'spawn failures preserve the system error');
    for my $arguments ([], [''], ["bad\0command"], ['x', "\x{100}"], ['x', undef]) {
        my $ok = eval { XPerl::Async::IO::Process->capture($arguments); 1 };
        ok(!$ok, 'invalid command arguments fail before spawning');
    }
    for my $options ({unknown => 1}, {max_stdout => -1}, {max_stderr => 17 * 1024 * 1024},
            {input => 'x' x (16 * 1024 * 1024)}) {
        my $ok = eval { XPerl::Async::IO::Process->capture(command(''), %$options); 1 };
        ok(!$ok, 'invalid or oversized process options are rejected');
    }
    $error = error_of(XPerl::Async::IO::Process->capture(command('sleep 10'), timeout => .01));
    like("$error", qr/timed out/, 'process deadlines interrupt waiting for exit');
    run(retire());
    is(XPerl::Async::IO::UV::_process_count(), 0, 'timed-out children are reaped and native owners retire');
}
{
    my $result = run(XPerl::Async::IO::Process->capture(command('kill 15, $$; sleep 1')));
    is($result->{signal}, 15, 'signal termination is returned separately from exit status');
    my $path = "$directory/not-started";
    my $task = XPerl::Async::IO::Process->capture(command('open my $f, ">", $ARGV[0] or die $!', $path));
    $task->cancel;
    ok(!-e $path, 'cancelling an unstarted capture creates no child');
    $task = XPerl::Async::IO::Process->capture(command('open my $f, ">", $ARGV[0] or die $!', $path), timeout => 0);
    my $error = error_of($task);
    is(XPerl::Async::IO::_details($error)->{operation}, 'process', 'process timeouts identify the public operation');
    ok(!-e $path, 'an expired capture never runs its command');
}
{
    my $program = q{
        open my $f, '>', $ARGV[0] or die $!;
        close $f;
        while (!-e $ARGV[1]) { select undef, undef, undef, .005 }
        print 'paired';
    };
    my $root = async sub () {
        my $a = XPerl::Async::IO::Process->capture(command($program, "$directory/a", "$directory/b"), timeout => 3);
        my $b = XPerl::Async::IO::Process->capture(command($program, "$directory/b", "$directory/a"), timeout => 3);
        return (await $a)->{stdout} . (await $b)->{stdout};
    };
    is(run($root->()), 'pairedpaired', 'independent processes execute concurrently');
}
for my $cancel (0, 1) {
    my $pidfile = "$directory/pid-$cancel";
    my $root = async sub () {
        my $task = XPerl::Async::IO::Process->capture(command(q{
            open my $f, '>', $ARGV[0] or die $!;
            print {$f} $$; close $f;
            sleep 20;
        }, $pidfile));
        my $end = XPerl::Task::_now() + 3;
        while (!-s $pidfile) {
            die 'child did not start' if XPerl::Task::_now() > $end;
            await XPerl::Task->delay(.001);
        }
        $task->cancel if $cancel;
        return 'left';
    };
    is(run($root->()), 'left', $cancel ? 'explicit cancellation releases a capture task'
        : 'run teardown cancels an unawaited capture task');
    run(retire());
    open my $f, '<', $pidfile or die $!;
    my $pid = <$f>;
    is(waitpid($pid, WNOHANG), -1, 'the native service reaps the owned child');
    is(0 + $!, ECHILD, 'no zombie remains for the caller to reap');
}
{
    my $root = async sub () {
        my $source = XPerl::Async::IO::Process->capture(command('select undef, undef, undef, .03; print "kept"'));
        my $observer = $source->with_timeout(.001);
        my $ok = eval { await $observer; 1 };
        ok(!$ok, 'a capture observer can time out independently');
        return (await $source)->{stdout};
    };
    is(run($root->()), 'kept', 'observer expiry leaves the capture and child alive');
}
{
    my $root = async sub () {
        my @tasks = map {
            XPerl::Async::IO::Process->capture(command('sleep 20'), max_stdout => 0, max_stderr => 0)
        } 1..17;
        await XPerl::Task->delay(0);
        my $ok = eval { await $tasks[-1]; 1 };
        my $error = $@;
        $_->cancel for @tasks;
        die 'expected process admission failure' if $ok;
        return $error;
    };
    my $error = run($root->());
    is(XPerl::Async::IO::_details($error)->{errno}, EAGAIN,
        'native process admission bounds concurrent children');
    run(retire());
    is(XPerl::Async::IO::UV::_process_count(), 0, 'admission failure and cancelled siblings retire');
}
SKIP: {
    skip 'requires ithreads and threads extension', 1 unless $Config::Config{useithreads}
        && eval { require threads; 1 };
    my $thread = threads->create(sub {
        run(XPerl::Async::IO::Process->capture(command('print "thread"')))->{stdout};
    });
    is($thread->join, 'thread', 'a child interpreter owns its process service');
}
{
    my $pidfile = "$directory/shutdown-pid";
    fresh_perl_is(<<"CHILD", 'left', {}, 'interpreter shutdown retires an outstanding owned child');
use async;
use XPerl::Async::IO::Process;
no warnings 'experimental::builtin';
my \$root = async sub () {
    my \$task = XPerl::Async::IO::Process->capture([
        \$^X, '-e', 'open my \$f, ">", \$ARGV[0] or die \$!; print {\$f} \$\$; close \$f; sleep 20',
        '$pidfile',
    ]);
    while (!-s '$pidfile') { await XPerl::Task->delay(.001) }
    return 'left';
};
print run(\$root->());
CHILD
    open my $f, '<', $pidfile or die $!;
    my $pid = <$f>;
    # Shutdown kills the supervisor, and the kernel then kills the program
    # through its parent-death signal. Init reaps it after that, so it can
    # outlive our child interpreter briefly. Allow up to five seconds.
    my $gone;
    for (1 .. 500) {
        last if $gone = !kill(0, $pid);
        select(undef, undef, undef, 0.01);
    }
    ok($gone, 'interpreter shutdown leaves no live child or zombie');
}
run(retire());

# Children the service owns must not be visible to the program's own child
# handling. wait() and waitpid(-1, ...) could otherwise reap them first, and
# SIGCHLD handlers or SIGCHLD set to IGNORE would hide their exits.
SKIP: {
    skip 'owned children are not isolated without clone3()', 10
        unless XPerl::Async::IO::UV::_process_isolated();
    my $slow = command('select undef, undef, undef, .2; print "slow"; exit 4');

    my $task = XPerl::Async::IO::Process->capture($slow);
    is(wait(), -1, 'wait() does not see an owned child');
    my $result = run($task);
    is("$result->{stdout}:$result->{exit_status}", 'slow:4',
        'the capture still collects its exit after wait()');

    my $pid = fork() // die "fork: $!";
    if (!$pid) { POSIX::_exit(3) }
    $task = XPerl::Async::IO::Process->capture($slow);
    is(waitpid(-1, 0), $pid, 'waitpid(-1, ...) returns only the program\'s own child');
    is($? >> 8, 3, 'with that child\'s status');
    is(waitpid(-1, WNOHANG), -1, 'and then finds no other child');
    is(run($task)->{exit_status}, 4, 'the owned child is still collected');

    {
        local $SIG{CHLD} = 'IGNORE';
        is(run(XPerl::Async::IO::Process->capture($slow))->{exit_status}, 4,
            'ignoring SIGCHLD does not discard an owned child\'s status');
    }

    my $signals = 0;
    {
        local $SIG{CHLD} = sub { ++$signals };
        is(run(XPerl::Async::IO::Process->capture($slow))->{exit_status}, 4,
            'a SIGCHLD handler does not take over owned children');
        is($signals, 0, 'an owned child does not raise SIGCHLD');
        $pid = fork() // die "fork: $!";
        if (!$pid) { POSIX::_exit(0) }
        waitpid($pid, 0);
        select undef, undef, undef, .05 until $signals;
        ok($signals, 'the handler still sees the program\'s own children');
    }
}
run(retire());

SKIP: {
    skip 'requires /proc descriptor listing', 1 unless -d "/proc/$$/fd";
    my @before = glob "/proc/$$/fd/*";
    for (1..10) {
        run(XPerl::Async::IO::Process->capture(command('print "ok"')));
        error_of(XPerl::Async::IO::Process->capture(["$directory/missing"]));
        run(retire());
    }
    my @after = glob "/proc/$$/fd/*";
    is(scalar @after, scalar @before, 'success and spawn failure close all process descriptors');
}
alarm 0;
done_testing();
