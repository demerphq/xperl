#!./perl
BEGIN {
    chdir q{t} if -d q{t};
    require q{./test.pl};
    set_up_inc(q{../lib});
    skip_all_without_dynamic_extension(q{XPerl/Async/IO/UV});
    skip_all_without_dynamic_extension(q{XPerl/Async/IO/Worker});
    require XPerl::Async::IO::UV;
    skip_all(q{native libuv backend unavailable in this build}) unless XPerl::Async::IO::UV::_available();
    require XPerl::Async::IO::Worker;
    skip_all(q{native SIGPIPE protection required}) unless XPerl::Async::IO::Worker::_sigpipe_available();
}
use v5.40;
use async;
use XPerl::Task::Backend::Libuv;
use IO::Socket::IP;
use Socket qw(SOCK_STREAM SOL_SOCKET SO_SNDBUF);
use Errno qw(EAGAIN EWOULDBLOCK EBADF);
use Time::HiRes ();
no warnings qw(experimental::builtin redefine);

alarm 30;
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
local *XPerl::Task::_existing_backend = sub {
    return XPerl::Task::Backend::Libuv::_has_service() ? XPerl::Task::Backend::Libuv->new : undef;
};

sub tcp_pair () {
    my $listener = IO::Socket::IP->new(
        LocalHost => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1, Type => SOCK_STREAM,
    ) or die "listen: $!";
    my $client = IO::Socket::IP->new(
        PeerHost => '127.0.0.1', PeerPort => $listener->sockport, Type => SOCK_STREAM,
    ) or die "connect: $!";
    my $server = $listener->accept or die "accept: $!";
    return ($client, $server);
}

SKIP: {
    skip('requires Hash::Util storage inspection', 1)
        unless eval { require Hash::Util; Hash::Util->can('hash_storage_info') };
    local $ENV{PERL_HASH_LINEAR_MAX} = 4;
    fresh_perl_is(<<'PERL', 'ab', {}, 'native read prepares compact maps before accepting input');
use async;
no warnings 'experimental::builtin';
use Hash::Util qw(hash_storage_info);
use XPerl::Task::Backend::Libuv;
my $main = async sub () {
    my (@reads, @writers);
    for (1 .. 2) {
        pipe(my $reader, my $writer) or die $!;
        push @writers, $writer;
        my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
        push @reads, XPerl::Task::Backend::Libuv::read_task($stream, 1, 60);
    }
    my $run = $XPerl::Task::SCHEDULER;
    my $backend = XPerl::Task::_sched_get_backend($run);
    my @maps = (XPerl::Task::_sched_get_io($run), XPerl::Task::_sched_get_timers($run),
        @{$backend}{qw(tokens requests)});
    for my $map (@maps) {
        die "expected two compact entries\n"
            unless keys(%$map) == 2 && hash_storage_info($map)->{linear};
    }
    syswrite($writers[0], 'a') == 1 or die $!;
    # Windows reads pipes on a libuv helper thread, so the result can
    # arrive after a nonblocking pump.
    my $row;
    for (1 .. ($^O eq 'MSWin32' ? 100 : 1)) {
        XPerl::Task::Backend::Libuv::_pump($^O eq 'MSWin32' ? 0.01 : 0);
        ($row) = @{XPerl::Task::Backend::Libuv::_events()};
        last if $row;
    }
    die "expected the first read observation\n" unless $row && $row->[2] eq 'a';
    my $accepted = eval {
        XPerl::Task::Backend::Libuv::_publish_read($backend, $reads[0], XPerl::Task::_get_token($reads[0]), $row->[0], 'x');
        1;
    };
    die "invalid observation was accepted\n" if $accepted || $reads[0]->completed;
    for my $map (@maps) {
        die "map was not prepared before retirement\n"
            unless keys(%$map) == 2 && hash_storage_info($map)->{index_capacity};
    }
    my $first = await $reads[0];
    syswrite($writers[1], 'b') == 1 or die $!;
    my $second = await $reads[1];
    return $first . $second;
};
print run($main->());
PERL
}

{
    package ReadPublicationInput;
    sub TIESCALAR ($class, $fetch) { bless $fetch, $class }
    sub FETCH ($self) { $self->() }
}

SKIP: {
    require Config;
    skip('requires taint support', 1)
        if exists($Config::Config{taint_support}) && !$Config::Config{taint_support};
    fresh_perl_is(<<'PERL', 'abc', {switches => ['-T']}, 'native read preserves result taint without tainting bookkeeping');
use async;
use XPerl::Task::Backend::Libuv;
no warnings qw(experimental::builtin redefine);
{
    package TaintedNativeReadInput;
    sub TIESCALAR { bless $_[1], $_[0] }
    sub FETCH { $_[0]->() }
}
pipe(my $reader, my $writer) or die $!;
my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
syswrite($writer, 'abc') == 3 or die $!;
my $publish = \&XPerl::Task::Backend::Libuv::_publish_read;
local *XPerl::Task::Backend::Libuv::_publish_read = sub ($backend, $task, $token, $id, $bytes) {
    die "native input arrived untainted\n" unless builtin::is_tainted($bytes);
    tie my $input, 'TaintedNativeReadInput', sub { $bytes };
    my $accepted = $publish->($backend, $task, $token, $id, $input);
    die "result lost taint\n" unless builtin::is_tainted($task->result);
    die "state inherited input taint\n" if builtin::is_tainted(XPerl::Task::_get_state($task));
    die "epoch inherited input taint\n" if builtin::is_tainted(XPerl::Task::_sched_get_epoch($XPerl::Task::SCHEDULER));
    return $accepted;
};
print run(XPerl::Task::Backend::Libuv::read_task($stream, 3));
my $empty = run(XPerl::Task::Backend::Libuv::read_task($stream, 0));
die "empty read lost taint\n" unless builtin::is_tainted($empty);
close $writer or die $!;
my $eof = run(XPerl::Task::Backend::Libuv::read_task($stream, 1));
die "EOF read lost taint\n" unless builtin::is_tainted($eof);
XPerl::Task::Backend::Libuv::_reset();
PERL
}

# The before and after cases interrupt publication with a signal sent to
# this process. Windows has no SIGUSR1, and kill on its own process ID
# terminates it rather than raising a Perl signal.
require Config;
my @signal_phases = $Config::Config{sig_name} =~ /\bUSR1\b/ ? qw(before after) : ();
for my $phase (@signal_phases, qw(cancel fetch_throw)) {
    pipe(my $reader, my $writer) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    my $exception = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $publish = \&XPerl::Task::Backend::Libuv::_publish_read;
    my $main = async sub () {
        my $read = XPerl::Task::Backend::Libuv::read_task($stream, 3, 10);
        my $observer = async sub () {
            my $value = eval { await $read };
            return defined $value ? $value : ${^ERROR_OBJ} // $@;
        };
        my ($a, $b) = ($observer->(), $observer->());
        await XPerl::Task->delay(0);
        ok($a->state eq 'waiting' && $b->state eq 'waiting',
            "both observers have suspended during the $phase case");
        syswrite($writer, 'abcdef') == 6 or die $!;
        close $writer or die $!;

        # The scheduler holds signals while it publishes, so a signal raised
        # before the commit is delivered after it, like one raised after.
        my $commits = $phase eq 'after' || $phase eq 'before';
        my ($boundary, $interrupt);
        {
            local $SIG{USR1} = sub { die $exception };
            local *XPerl::Task::Backend::Libuv::_publish_read = sub ($backend, $task, $token, $id, $bytes) {
                if ($phase eq 'cancel' || $phase eq 'fetch_throw') {
                    tie my $input, 'ReadPublicationInput', sub {
                        $boundary = $task->state;
                        die $exception if $phase eq 'fetch_throw';
                        $task->cancel($exception);
                        return $bytes;
                    };
                    return $publish->($backend, $task, $token, $id, $input);
                }
                if ($phase eq 'before') {
                    $boundary = $task->state;
                    kill 'USR1', $$ or die $!;
                }
                my $result = $publish->($backend, $task, $token, $id, $bytes);
                $boundary = $task->state;
                kill 'USR1', $$ or die $!;
                return $result;
            };
            eval { XPerl::Task::_poll_io(1); 1 } or $interrupt = ${^ERROR_OBJ} // $@;
        }
        is($boundary, $commits ? 'completed' : 'pending',
            "$phase interruption observes the corresponding task state");
        if ($commits) {
            is(builtin::refaddr($interrupt), builtin::refaddr($exception),
                'a caught signal after commit retains its exception');
            is(await $a, 'abc', 'committed input reaches the first suspended observer');
            is(await $b, 'abc', 'committed input reaches the second suspended observer');
        }
        else {
            ok(!defined($interrupt) && $read->failed, "$phase interruption fails the read");
            is(builtin::refaddr(await $a), builtin::refaddr($exception),
                "$phase failure reaches the first observer unchanged");
            is(builtin::refaddr(await $b), builtin::refaddr($exception),
                "$phase failure reaches the second observer unchanged");
        }
        my $facade = XPerl::Task::_sched_get_backend($XPerl::Task::SCHEDULER);
        is(scalar(keys %{$facade->{tokens}}) + scalar(keys %{$facade->{requests}}), 0,
            "$phase publication retires both facade registrations");
        is(scalar(keys %{XPerl::Task::_sched_get_io($XPerl::Task::SCHEDULER)}), 0,
            "$phase publication retires the run's read token");
        ok(!exists XPerl::Task::_sched_get_timers($XPerl::Task::SCHEDULER)->{builtin::refaddr($read)},
            "$phase publication retires the read deadline");
    };
    run($main->());
    unless ($phase eq 'after' || $phase eq 'before') {
        is(run(XPerl::Task::Backend::Libuv::read_task($stream, 3)), 'abc',
            "$phase interruption leaves the prefix for a later run");
    }
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 3)), 'def', "$phase successor receives the suffix");
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 3)), '', "$phase successor reaches EOF");
    XPerl::Task::Backend::Libuv::_reset();
}

{
    pipe(my $reader, my $writer) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    syswrite($writer, 'aa') == 2 or die $!;
    close $writer or die $!;
    my $publish = \&XPerl::Task::Backend::Libuv::_publish_read;
    my ($old_token, $old_id);
    local *XPerl::Task::Backend::Libuv::_publish_read = sub ($backend, $task, $token, $id, $bytes) {
        if (defined $old_id) {
            is($token, $old_token, 'another run reuses the same logical token');
            isnt($id, $old_id, 'the native request has a fresh identity');
            my $ok = eval { $publish->($backend, $task, $token, $old_id, $bytes); 1 };
            ok(!$ok && $task->state eq 'pending', 'a stale ID cannot acknowledge this read');
        }
        ($old_token, $old_id) = ($token, $id);
        return $publish->($backend, $task, $token, $id, $bytes);
    };
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1)), 'a', 'the first run receives its byte');
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1)), 'a', 'the next run can still claim its own byte');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    pipe(my $reader, my $writer) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    syswrite($writer, 'error') == 5 or die $!;
    close $writer or die $!;
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $publish = \&XPerl::Task::Backend::Libuv::_publish_read;
    my $task = XPerl::Task::Backend::Libuv::read_task($stream, 5);
    {
        local *XPerl::Task::Backend::Libuv::_publish_read = sub {
            use feature q(defer);
            no warnings q(experimental::defer);
            XPerl::Task::_sched_set_backend_error($XPerl::Task::SCHEDULER, $failure);
            defer { XPerl::Task::_sched_delete_backend_error($XPerl::Task::SCHEDULER) }
            return $publish->(@_);
        };
        my $ok = eval { run($task); 1 };
        my $error = ${^ERROR_OBJ} // $@;
        ok(!$ok && $task->failed, 'a backend failure takes precedence during publication');
        is(builtin::refaddr($error), builtin::refaddr($failure),
            'the task retains the original backend failure');
    }
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 5)), 'error',
        'a backend failure leaves the prefix for the next read');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    syswrite($peer, 'hello') == 5 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 3)), 'hel', 'native TCP read returns actual bytes');
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 5)), 'lo', 'short successor read preserves the suffix');
    is(run(XPerl::Task::Backend::Libuv::write_task($stream, 'reply')), 5, 'native TCP write reports callback progress');
    sysread($peer, my $reply, 5) == 5 or die $!;
    is($reply, 'reply', 'peer receives the write');
    close $peer;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 3)), '', 'native read observes EOF');
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 3)), '', 'EOF remains visible to another read');
    is(join(',', @{XPerl::Task::Backend::Libuv::_stats()}[0..3]), '0,0,0,0', 'completed operations release their storage');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    syswrite($peer, 'saved') == 5 or die $!;
    my $now = 100;
    local *XPerl::Task::_now = sub { $now };
    my $wait = \&XPerl::Task::Backend::Libuv::wait;
    local *XPerl::Task::Backend::Libuv::wait = sub ($self, $seconds) {
        my $events = $wait->($self, $seconds);
        $now = 200 if @$events;
        return $events;
    };
    my $request = XPerl::Task::Backend::Libuv::read_task($stream, 5, 1);
    my $ok = eval { run($request); 1 };
    ok(!$ok && $@ =~ /timeout/, 'deadline wins after a real native read callback');
    is(XPerl::Task::Backend::Libuv::_stats()->[3], 5, 'cancelled delivery retains the received bytes');
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 2)), 'sa', 'later run receives the retained prefix');
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 5)), 'ved', 'later read receives the remaining suffix');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $root = async sub () {
        my $read = XPerl::Task::Backend::Libuv::read_task($stream, 5);
        $read->cancel;
        syswrite($peer, 'after') == 5 or die $!;
        return await XPerl::Task::Backend::Libuv::read_task($stream, 5);
    };
    is(run($root->()), 'after', 'cancelled active read leaves a successor usable');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    setsockopt($handle, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $reader = XPerl::Task::Backend::Libuv::adopt_duplicate($peer);
    my $bytes = 'A' x (4 * 1024 * 1024);
    my $root = async sub () {
        my $old = XPerl::Task::Backend::Libuv::write_task($stream, $bytes);
        $old->cancel;
        my $charged = XPerl::Task::Backend::Libuv::_stats()->[2];
        my $next = XPerl::Task::Backend::Libuv::write_task($stream, 'END');
        my $drain = async sub () {
            my $received = '';
            while (substr($received, -3) ne 'END') {
                $received .= await XPerl::Task::Backend::Libuv::read_task($reader, 65536, 5);
            }
            return $received;
        };
        my $reader_task = $drain->();
        my $written = await $next;
        return [$charged, $written, await $reader_task];
    };
    my $results = run($root->());
    is($results->[0], length($bytes), 'cancelled write remains charged until its callback');
    is($results->[1], 3, 'successor write is accepted before old physical retirement');
    like($results->[2], qr/\AA*END\z/, 'peer sees an old prefix followed by the successor without interleaving');
    is(length($results->[2]) - 3, XPerl::Task::Backend::Libuv::_stats()->[5],
        'callback-time cancelled progress agrees with actual peer bytes');
    is(join(',', @{XPerl::Task::Backend::Libuv::_stats()}[0..2]), '0,0,0', 'physical retirement releases charges');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    pipe(my $reader, my $writer) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    syswrite($writer, 'pipe') == 4 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 4)), 'pipe', 'native pipe read uses the same completion contract');
    close $writer;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 4)), '', 'pipe EOF is delivered');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    close $handle;
    syswrite($peer, 'alive') == 5 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 5)), 'alive', 'explicit duplicate keeps the native endpoint alive');
    XPerl::Task::Backend::Libuv::close_stream($stream);
    XPerl::Task::Backend::Libuv::_pump(0);
    is(sysread($peer, my $eof, 1), 0, 'closing the native duplicate releases the endpoint');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $duplicate = eval { XPerl::Task::Backend::Libuv::adopt_duplicate($handle); 1 };
    ok(!$duplicate && $@ =~ /already adopted/, 'alias adoption cannot create two native consumers');
    syswrite($peer, 'ab') == 2 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1)), 'a', 'prepare a buffered result');
    my @waits;
    my $pump = \&XPerl::Task::Backend::Libuv::_pump;
    local *XPerl::Task::Backend::Libuv::_pump = sub ($seconds) {
        push @waits, $seconds;
        $pump->($seconds);
    };
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1, 1)), 'b', 'buffered result completes under a deadline');
    ok(!(grep { $_ > 0 } @waits), 'a ready native result never causes a blocking pump');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    for (1..32) {
        my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
        XPerl::Task::Backend::Libuv::close_stream($stream);
        XPerl::Task::Backend::Libuv::_pump(0);
    }
    pass('sequential closes return stream admission slots');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    setsockopt($handle, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $root = async sub () {
        XPerl::Task::Backend::Libuv::write_task($stream, 'L' x (4 * 1024 * 1024));
        return 'root finished';
    };
    is(run($root->()), 'root finished', 'a run can end before physical write completion');
    ok(XPerl::Task::Backend::Libuv::_stats()->[2] > 0, 'native write storage outlives its run');
    run(XPerl::Task->delay(.01));
    is(XPerl::Task::Backend::Libuv::_stats()->[2], 0, 'a later timer-only run retires earlier native work');
    is(XPerl::Task::Backend::Libuv::_stats()->[0], 0, 'late retirement leaves no logical request in the later run');
    XPerl::Task::Backend::Libuv::_reset();
}

SKIP: {
    # Windows has no native disk or DNS worker yet.
    require XPerl::Async::IO::Worker;
    skip(q{requires the native disk worker}, 2) unless XPerl::Async::IO::Worker::_available(0);
    require XPerl::Async::IO::Disk;
    require Cwd;
    my $path = Cwd::abs_path(q{op/async_uv.t});
    is(run(XPerl::Async::IO::Disk->read_at($path, 0, 3)), '#!.',
        'existing disk worker completion wakes through a libuv pipe watch');
    run(XPerl::Task->delay(.001));
    is(XPerl::Task::Backend::Libuv::_stats()->[6], 0, 'retired worker watches release their duplicate descriptors');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    require Config;
    if ($Config::Config{useithreads}) {
        require threads;
        my ($peer, $handle) = tcp_pair();
        my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
        my $result = threads->create(sub {
            my $ok = eval { XPerl::Task::Backend::Libuv::read_task($stream, 1); 1 };
            my $rejected = !$ok;
            my ($child_peer, $child_handle) = tcp_pair();
            my $child_stream = XPerl::Task::Backend::Libuv::adopt_duplicate($child_handle);
            syswrite($child_peer, 'child') == 5 or die $!;
            my $value = run(XPerl::Task::Backend::Libuv::read_task($child_stream, 5));
            XPerl::Task::Backend::Libuv::_reset();
            return [$rejected, $value];
        })->join;
        ok($result->[0], 'an ithread cannot use its parent stream wrapper');
        is($result->[1], 'child', 'an ithread creates its own native loop and stream');
        XPerl::Task::Backend::Libuv::_reset();

        SKIP: {
            skip(q{requires the native disk worker}, 2) unless XPerl::Async::IO::Worker::_available(0);
            pipe(my $reader, my $writer) or die $!;
            my $left = threads->create(sub {
                my $id = XPerl::Async::IO::Worker::_submit_fd(10, fileno($reader), 0, 1) // die $!;
                my $limit = Time::HiRes::time() + 3;
                until (XPerl::Async::IO::Worker::_debug_state()->{active} == $id) {
                    die 'worker did not start' if Time::HiRes::time() > $limit;
                    Time::HiRes::sleep(.001);
                }
                open my $notice, '<&', XPerl::Async::IO::Worker::_notification_fd() or die $!;
                my $root = async sub () {
                    XPerl::Task::_io_wait($notice, XPerl::Task::_READ(), undef, 'closed', 'timeout');
                    await XPerl::Task->delay(.001);
                    return 'left';
                };
                return run($root->());
            })->join;
            is($left, 'left', 'child interpreter closes its native loop while its disk worker is blocked');
            is(syswrite($writer, 'x'), 1, 'blocked worker can finish after its interpreter has gone');
            Time::HiRes::sleep(.05);
        }

        for my $order (qw(interpreter_first owner_first)) {
            my $thread = threads->create(sub {
                my ($child_peer, $child_handle) = tcp_pair();
                XPerl::Task::Backend::Libuv::adopt_duplicate($child_handle);
                XPerl::Task::Backend::Libuv::_test_pause_owner_exit();
                return;
            });
            my $limit = Time::HiRes::time() + 3;
            until (XPerl::Task::Backend::Libuv::_test_owner_exit_state() == 1) {
                die 'owner did not reach exit barrier' if Time::HiRes::time() > $limit;
                Time::HiRes::sleep(.001);
            }
            $thread->detach if $order eq 'interpreter_first';
            XPerl::Task::Backend::Libuv::_test_release_owner_exit();
            until (XPerl::Task::Backend::Libuv::_test_owner_exit_state() == 2) {
                die 'owner did not complete native shutdown' if Time::HiRes::time() > $limit;
                Time::HiRes::sleep(.001);
            }
            $thread->detach if $order eq 'owner_first';
            pass("finished-thread detach safely releases $order");
        }
    }
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $submit = \&XPerl::Task::Backend::Libuv::_submit;
    my $failure = bless {}, 'AfterNativeAcceptance';
    {
        local *XPerl::Task::Backend::Libuv::_submit = sub (@args) {
            $submit->(@args);
            die $failure;
        };
        my $ok = eval { run(XPerl::Task::Backend::Libuv::read_task($stream, 5)); 1 };
        ok(!$ok && $@ == $failure, 'failure after native acceptance preserves the exception');
        is(XPerl::Task::Backend::Libuv::_stats()->[0], 0, 'accepted read is withdrawn after submission throws');
    }
    syswrite($peer, 'later') == 5 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 5)), 'later', 'submission failure leaves the stream usable');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $request = XPerl::Task::Backend::Libuv::read_task($stream, 5);
    my $submit = \&XPerl::Task::Backend::Libuv::_submit;
    {
        local *XPerl::Task::Backend::Libuv::_submit = sub (@args) {
            $request->cancel;
            $submit->(@args);
        };
        my $ok = eval { run($request); 1 };
        ok(!$ok && $request->failed, 'cancellation can withdraw a request during submission');
        is(join(',', @{XPerl::Task::Backend::Libuv::_stats()}[0, 1]), '0,0',
            'work installed after withdrawal is disarmed by its native identity');
    }
    syswrite($peer, 'again') == 5 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 5)), 'again', 'withdrawal during admission leaves the reader slot usable');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    syswrite($peer, 'saved') == 5 or die $!;
    my $events = \&XPerl::Task::Backend::Libuv::_events;
    my $failure = bless {}, 'AfterEventConversion';
    {
        local *XPerl::Task::Backend::Libuv::_events = sub () {
            my $rows = $events->();
            die $failure if @$rows;
            return $rows;
        };
        my $ok = eval { run(XPerl::Task::Backend::Libuv::read_task($stream, 5)); 1 };
        ok(!$ok && $@ == $failure, 'failure after event conversion preserves the exception');
    }
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 5)), 'saved', 'event conversion failure leaves received bytes available');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    setsockopt($handle, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $now = 100;
    local *XPerl::Task::_now = sub { $now };
    my $root = async sub () {
        my $old = XPerl::Task::Backend::Libuv::write_task($stream, 'A' x (4 * 1024 * 1024));
        $old->cancel;
        my $next = XPerl::Task::Backend::Libuv::write_task($stream, 'MUST NOT SEND', 1);
        $now = 200;
        my $ok = eval { await $next; 1 };
        return !$ok && $@ =~ /timeout/;
    };
    ok(run($root->()), 'queued successor can expire before native submission');
    close $handle;
    XPerl::Task::Backend::Libuv::close_stream($stream);
    XPerl::Task::Backend::Libuv::_pump(0);
    my $received = '';
    while (sysread($peer, my $part, 65536)) { $received .= $part }
    like($received, qr/\AA*\z/, 'expired successor contributes no bytes at the peer');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my $root = async sub () {
        my $ok = eval { XPerl::Task::Backend::Libuv::_reset(); 1 };
        return !$ok && $@ =~ /during a run/;
    };
    ok(run($root->()), 'reset cannot discard the current run native registrations');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    package ResetDuringNumberConversion;
    use overload '0+' => sub { XPerl::Task::Backend::Libuv::_reset(); return 1 }, fallback => 1;
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $length = bless {}, 'ResetDuringNumberConversion';
    my $ok = eval {
        XPerl::Task::Backend::Libuv::_submit(XPerl::Task::Backend::Libuv::_next_id(), $stream->{id}, 1, $length, -1);
        1;
    };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && $error->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE',
        operation => 'read', errno => EBADF, transferred => 0, progress_known => 1),
        'argument conversion may retire a service before native pointers are borrowed');
    XPerl::Task::Backend::Libuv::_reset();
}

SKIP: {
    # Perl cannot make a Windows anonymous pipe nonblocking, so the reader
    # below could not stop once it had drained the pipe.
    skip('Windows pipes have no nonblocking reads', 10) if $^O eq 'MSWin32';
    pipe(my $reader, my $writer) or die $!;
    $reader->blocking(0);
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, 1);
    local $SIG{PIPE} = 'DEFAULT';
    my $root = async sub () {
        my $write = XPerl::Task::Backend::Libuv::write_task($stream, 'P' x (4 * 1024 * 1024));
        ok(XPerl::Task::Backend::Libuv::_stats()->[1] > 0, 'pipe write is still physically pending');
        XPerl::Task::Backend::Libuv::_pump_ready();
        my $prefix = '';
        while (1) {
            my $count = sysread($reader, my $bytes, 65536);
            last if !defined($count) && ($! == EAGAIN || $! == EWOULDBLOCK);
            die "read prefix: $!" unless defined($count) && $count > 0;
            $prefix .= $bytes;
        }
        ok(length($prefix) > 0, 'native write makes progress before peer close');
        close $reader;
        my $ok = eval { await $write; 1 };
        my $error = ${^ERROR_OBJ};
        my $diagnostic = $error && $error->find_diagnostic('ERROR_ASYNC_IO_LIBUV');
        ok(!$ok && $diagnostic && $diagnostic->code eq 'ERROR_ASYNC_IO_LIBUV',
            'broken pipe returns a canonical native failure');
        is($diagnostic ? $diagnostic->uv_name : undef, 'EPIPE', 'native failure retains its libuv name');
        cmp_ok($diagnostic ? $diagnostic->uv_status : 0, '<', 0, 'native status remains signed');
        is($diagnostic ? $diagnostic->errno : undef, 0, 'libuv status is not reported as an OS errno');
        is($diagnostic ? $diagnostic->operation : undef, 'write', 'native failure identifies the operation');
        is($diagnostic ? $diagnostic->transferred : undef, length($prefix),
            'failed native write reports the prefix read before peer close');
        return !$ok && $diagnostic;
    };
    ok(run($root->()), 'queued native retry reports broken pipe without a fatal SIGPIPE');
    is(XPerl::Task::Backend::Libuv::_stats()->[2], 0, 'failed queued write releases its buffer');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    pipe(my $reader, my $writer) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    my $root = async sub () {
        my $read = XPerl::Task::Backend::Libuv::read_task($stream, 1);
        await XPerl::Task->delay(0);
        XPerl::Task::Backend::Libuv::close_stream($stream);
        eval { await $read };
        return ${^ERROR_OBJ};
    };
    my $error = run($root->());
    my $diagnostic = $error->find_diagnostic('ERROR_ASYNC_IO_LIBUV');
    is($diagnostic ? $diagnostic->uv_name : undef, 'ECANCELED',
        'closing a stream retains native read cancellation');
    is($diagnostic ? $diagnostic->operation : undef, 'read', 'cancelled native read identifies its operation');
    is($diagnostic ? $diagnostic->transferred : undef, 0, 'cancelled native read delivers no bytes');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    pipe(my $reader, my $writer) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    syswrite($writer, 'kept') == 4 or die $!;
    my $events = \&XPerl::Task::Backend::Libuv::_events;
    my $error;
    {
        local *XPerl::Task::Backend::Libuv::_events = sub () {
            return [map { [$_->[0], -123, 0] } @{$events->()}];
        };
        eval { run(XPerl::Task::Backend::Libuv::read_task($stream, 4)) };
        $error = ${^ERROR_OBJ};
    }
    ok(builtin::blessed($error) && $error->isa('XPerl::Exception')
        && $error->has_diagnostic('ERROR_ASYNC_IO_LIBUV_PROTOCOL'),
        'an older native failure row cannot become a successful result');
    like("$error", qr/-123.*rebuild XPerl::Async::IO::UV/,
        'an incompatible native row reports its status and the required rebuild');
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 4)), 'kept',
        'rejecting an incompatible row leaves native input available');
    XPerl::Task::Backend::Libuv::_reset();
}

for my $operation (qw(read write)) {
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $task = $operation eq 'read' ? XPerl::Task::Backend::Libuv::read_task($stream, 1, 0)
        : XPerl::Task::Backend::Libuv::write_task($stream, 'x', 0);
    eval { run($task) };
    my $diagnostic = ${^ERROR_OBJ}->find_diagnostic('ERROR_ASYNC_IO_TIMEOUT');
    is($diagnostic ? $diagnostic->code : undef, 'ERROR_ASYNC_IO_TIMEOUT',
        "$operation expiry uses the scheduler timeout diagnostic");
    is($diagnostic ? $diagnostic->transferred : -1, $operation eq 'read' ? 0 : undef,
        "$operation expiry distinguishes zero delivery from unknown write progress");
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    close $handle or die $!;
    $peer->blocking(0);
    local $! = 2;
    undef $stream;
    is(0 + $!, 2, 'dropping a stream owner preserves errno');
    my $bytes;
    is(sysread($peer, $bytes, 1), 0, 'the final owner closes its duplicate without a pump');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $weak = $stream;
    builtin::weaken($weak);
    my $read = XPerl::Task::Backend::Libuv::read_task($stream, 3);
    close $handle or die $!;
    undef $stream;
    ok(defined $weak, 'an unsubmitted read retains its stream owner');
    syswrite($peer, 'abc') == 3 or die $!;
    is(run($read), 'abc', 'a retained owner supports submission in a later run');
    ok(!defined $weak, 'settling the read releases its owner');
    $peer->blocking(0);
    my $bytes;
    is(sysread($peer, $bytes, 1), 0, 'read settlement closes the last owned duplicate');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $weak = $stream;
    builtin::weaken($weak);
    my $read = XPerl::Task::Backend::Libuv::read_task($stream, 1);
    close $handle or die $!;
    undef $stream;
    undef $read;
    ok(!defined $weak, 'abandoning an unsubmitted request releases its owner');
    $peer->blocking(0);
    my $bytes;
    is(sysread($peer, $bytes, 1), 0, 'abandonment closes the duplicate without starting a run');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $weak = $stream;
    builtin::weaken($weak);
    my $write = XPerl::Task::Backend::Libuv::write_task($stream, 'abc');
    close $handle or die $!;
    undef $stream;
    ok(defined $weak, 'an unsubmitted write retains its owner');
    is(run($write), 3, 'a retained owner supports a completion write');
    ok(!defined $weak, 'write settlement releases its owner');
    my $bytes;
    is(sysread($peer, $bytes, 3), 3, 'the peer receives the completed write');
    is($bytes, 'abc', 'owner release does not change completed output');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $old = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    XPerl::Task::Backend::Libuv::_reset();
    undef $old;
    ok(!XPerl::Task::Backend::Libuv::_has_service(), 'a stale owner does not recreate the native service');
    $old = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    XPerl::Task::Backend::Libuv::_reset();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    undef $old;
    syswrite($peer, 'x') == 1 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1)), 'x',
        'an old owner cannot close a stream in the replacement service');
    XPerl::Task::Backend::Libuv::close_stream($stream);
    my @warnings;
    {
        local $SIG{__WARN__} = sub { push @warnings, @_ };
        undef $stream;
    }
    is(scalar @warnings, 0, 'destroying an explicitly closed owner does not warn');
    XPerl::Task::Backend::Libuv::_reset();
}

SKIP: {
    require Config;
    skip('requires SIGUSR1', 2) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
    my ($peer, $handle) = tcp_pair();
    my $adopt = \&XPerl::Task::Backend::Libuv::_adopt;
    my $error = bless {}, 'InterruptedAdoption';
    {
        local $SIG{USR1} = sub { die $error };
        local *XPerl::Task::Backend::Libuv::_adopt = sub (@args) {
            $adopt->(@args);
            kill 'USR1', $$ or die $!;
        };
        my $ok = eval { XPerl::Task::Backend::Libuv::adopt_duplicate($handle); 1 };
        ok(!$ok && builtin::refaddr($@) == builtin::refaddr($error),
            'a signal can throw just after native adoption');
    }
    close $handle or die $!;
    $peer->blocking(0);
    my $bytes;
    is(sysread($peer, $bytes, 1), 0, 'interrupted adoption closes the otherwise orphaned duplicate');
    XPerl::Task::Backend::Libuv::_reset();
}

alarm 0;
done_testing;
