#!./perl
# Awaiting a child the program forked itself, from async code.
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all('no fork')
        unless $Config::Config{d_fork} || $Config::Config{d_pseudofork};
    skip_all_without_dynamic_extension('Time::HiRes');
}
use v5.40;
use async;
use XPerl::Fork ();
use XPerl::Async::IO::Process;
use POSIX ();
no warnings 'experimental::builtin';

$SIG{ALRM} = sub { die "fork async test timed out\n" };
alarm 60;

# A child that sleeps for $seconds and exits with $code.
sub spawn ($seconds, $code) {
    my $pid = fork;
    die "fork: $!" unless defined $pid;
    unless ($pid) {
        select undef, undef, undef, $seconds if $seconds;
        exit $code;
    }
    return XPerl::Fork::child($pid);
}

sub await_child (@args) {
    return run(XPerl::Async::IO::Process->wait(@args));
}

sub failure_of ($code) {
    my $ok = eval { $code->(); 1 };
    return $ok ? undef : $@;
}

# Other tasks run while one waits.
{
    my $child = spawn(0.3, 7);
    my $ticks = 0;
    async sub ticker () {
        while (1) { await XPerl::Task->delay(0.02); $ticks++ }
    }
    async sub waiter ($child) {
        my $ticking = ticker();
        my $done = await XPerl::Async::IO::Process->wait($child);
        $ticking->cancel;
        return $done;
    }
    my $done = run(waiter($child));
    is($done, $child, 'the task returns the process object');
    is($done->exit_code, 7, 'with the exit code');
    ok($done->delivered, 'and the status counted as delivered');
    cmp_ok($ticks, '>', 2, 'other tasks ran during the wait');
}

# A PID names this interpreter's newest record for it.
{
    my $child = spawn(0, 3);
    my $done = await_child($child->pid);
    is($done, $child, 'a PID finds its record');
    is($done->exit_code, 3, 'and waits for it');
}

# A child that has already ended is collected at once.
{
    my $child = spawn(0, 4);
    # Give it time to end; it stays a zombie until something waits for it.
    select undef, undef, undef, 0.3;
    is(await_child($child)->exit_code, 4, 'an ended child is collected');
    is(await_child($child)->exit_code, 4, 'and awaiting it again returns it');
}

# The wait fires the exit callbacks, as a blocking wait does.
{
    my $child = spawn(0.1, 5);
    my @seen;
    $child->on_exit(sub ($c) { push @seen, $c->exit_code });
    await_child($child);
    is("@seen", '5', 'the on_exit callback ran once');
}

# Only the awaited child is collected.
{
    my $other = spawn(0, 1);
    my $child = spawn(0.3, 2);
    await_child($child);
    ok(!$other->delivered, 'another child is not delivered');
    is($other->wait->exit_code, 1, 'and is left for its own wait');
}

# A timeout fails the wait and leaves the child running.
{
    my $child = spawn(30, 0);
    my $error = failure_of(sub { await_child($child, 0.2) });
    isa_ok($error, 'XPerl::Exception', 'a timed-out wait');
    like("$error", qr/timed out/, 'says it timed out');
    ok(!$child->exited, 'the child is still running');
    $child->kill('KILL');
    my $done = await_child($child, 10);
    ok($done->exited, 'it can be awaited again after a kill');
}

# Cancelling the waiting task leaves the child alone.
{
    my $child = spawn(30, 0);
    async sub cancel_soon ($child) {
        my $wait = XPerl::Async::IO::Process->wait($child);
        await XPerl::Task->delay(0.1);
        $wait->cancel;
        return eval { await $wait; 1 } ? 'finished' : 'cancelled';
    }
    is(run(cancel_soon($child)), 'cancelled', 'the wait can be cancelled');
    ok(!$child->exited, 'the child is still running after it');
    $child->kill('KILL');
    $child->wait;
}

# Without a pidfd the wait polls, and still collects the child.
{
    my $child = spawn(0.2, 6);
    no warnings 'redefine';
    local *XPerl::Fork::Process::_pidfd_dup = sub { return undef };
    is(await_child($child)->exit_code, 6, 'polling collects the child');
}

# Where records hold pidfds, the wait watches one rather than polling.
SKIP: {
    my $child = spawn(0.2, 8);
    skip('no pidfd for children here', 2) unless $child->has_pidfd;
    my $original = \&XPerl::Fork::Process::_pidfd_dup;
    my @fds;
    no warnings 'redefine';
    local *XPerl::Fork::Process::_pidfd_dup = sub {
        my $fd = $original->(@_);
        push @fds, $fd;
        return $fd;
    };
    is(await_child($child)->exit_code, 8, 'the pidfd wait collects the child');
    ok(@fds == 1 && defined $fds[0], 'through one duplicated pidfd');
}

# Something that is not a child of this interpreter is refused.
{
    my $error = failure_of(sub { await_child($$) });
    isa_ok($error, 'XPerl::Exception', 'awaiting our own PID');
    local $! = POSIX::ECHILD();
    my $echild = "$!";
    like("$error", qr/\Q$echild/, 'fails with ECHILD');

    $error = failure_of(sub { await_child('not a pid') });
    isa_ok($error, 'XPerl::Exception', 'awaiting a string');
    $error = failure_of(sub { await_child(undef) });
    isa_ok($error, 'XPerl::Exception', 'awaiting undef');
}

done_testing();
