#!./perl

# Tasks bound to an owning object with owned_by. A pending task must not
# keep its owner alive, and freeing the owner cancels the task.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('Time::HiRes');
}

use v5.40;
use async;
use feature qw(class defer);
no warnings qw(experimental::class experimental::builtin experimental::defer);
use XPerl::Async::IO;
use XPerl::Task::Group;

our (@log, $destroyed, $started);

class Conn {
    field $fh :param;
    field $reader;

    method start () {
        $reader = $self->read_loop->owned_by($self);
        return $reader;
    }

    async method read_loop () {
        defer { push @main::log, 'loop cleanup' }
        while (defined(my $line = await XPerl::Async::IO->readline($fh, 5))) {
            chomp $line;
            push @main::log, "line $line";
        }
        push @main::log, 'loop finished';
    }

    method DESTROY { ++$main::destroyed }
}

sub reset_log () { @log = (); $destroyed = 0; $started = 0 }

sub io_count () { scalar keys %{XPerl::Task::_sched_get_io($XPerl::Task::SCHEDULER)} }

SKIP: {
    skip('requires POSIX pipes', 4) if $^O eq 'MSWin32' || !$Config::Config{d_pipe};
    reset_log();
    pipe(my $r, my $w) or die $!;
    my $reader;
    my $root = async sub () {
        {
            my $conn = Conn->new(fh => $r);
            $reader = $conn->start;
            await XPerl::Task->delay(0.01);
        }
        is($destroyed, 1, 'dropping the last outside reference frees the owner');
        await XPerl::Task->delay(0);
        ok($reader->failed, 'freeing the owner cancels its pending task');
        return 1;
    };
    ok(run($root->()), 'the run completes without waiting for the orphaned read');
    is("@log", 'loop cleanup', 'the cancelled task unwinds without resuming');
}

SKIP: {
    skip('requires POSIX pipes', 3) if $^O eq 'MSWin32' || !$Config::Config{d_pipe};
    reset_log();
    pipe(my $r, my $w) or die $!;
    $w->autoflush(1);
    my $root = async sub () {
        my $conn = Conn->new(fh => $r);
        my $reader = $conn->start;
        print {$w} "first\n";
        await XPerl::Task->delay(0.02);
        print {$w} "second\n";
        await XPerl::Task->delay(0.02);
        close $w;
        await $reader;
        is($destroyed, 0, 'a live owner is not freed early');
        return 1;
    };
    ok(run($root->()), 'an owned task with a live owner runs normally');
    is("@log", 'line first line second loop finished loop cleanup',
        'the owner is usable each time the task resumes');
}

class Nested {
    field $fh :param;
    field $loop;

    method start () { $loop = $self->outer->owned_by($self) }

    async method outer () {
        my $copy = $self;
        while (1) {
            my $line = await $self->inner;
            last unless defined $line;
        }
    }

    async method inner () {
        return await XPerl::Async::IO->readline($fh, 5);
    }

    method DESTROY { ++$main::destroyed }
}

SKIP: {
    skip('requires POSIX pipes', 3) if $^O eq 'MSWin32' || !$Config::Config{d_pipe};
    reset_log();
    pipe(my $r, my $w) or die $!;
    my $root = async sub () {
        my $pending_io;
        my $io_before = io_count();
        {
            my $nested = Nested->new(fh => $r);
            $nested->start;
            # The nested read registers its I/O only once the scheduler has
            # run it, which a fixed delay does not guarantee under load.
            my $waiting = time;
            await XPerl::Task->delay(0.001)
                until io_count() > $io_before || time - $waiting > 4;
            $pending_io = io_count();
        }
        is($destroyed, 1, 'copies of $self and awaited method calls do not keep the owner');
        await XPerl::Task->delay(0);
        is(scalar(keys %{XPerl::Task::_sched_get_io($XPerl::Task::SCHEDULER)}), $pending_io - 1,
            'I/O started on behalf of the owner is cancelled with it');
        return 1;
    };
    ok(run($root->()), 'a nested owned task is cancelled');
}

package HashOwner {
    sub new ($class) { return bless {}, $class }
    sub DESTROY { ++$main::destroyed }
}

{
    reset_log();
    my ($task, $resumed) = (undef, 0);
    async sub hash_wait ($owner) {
        await XPerl::Task->delay(10);
        $resumed = 1;
    }
    my $root = async sub () {
        {
            my $owner = HashOwner->new;
            $task = hash_wait($owner)->owned_by($owner);
            await XPerl::Task->delay(0.01);
        }
        is($destroyed, 1, 'a blessed hash can own a task');
        await XPerl::Task->delay(0);
        ok($task->failed && !$resumed, 'its timer wait is cancelled, not resumed');
        return 1;
    };
    ok(run($root->()), 'the run does not wait for the cancelled timer');
}

# A closure the task body keeps to itself shares the body's $self. Nothing
# else can call it while the task waits, so it must not keep the owner
# alive either. A closure handed to other code still does.
class Ticker {
    field $shared :param = undef;
    field $interval :param = 10;
    field $task;
    field $ticks = 0;

    method start () { $task = $self->run_loop->owned_by($self); return $task }
    method tick () { ++$ticks }
    method ticks () { $ticks }

    async method run_loop () {
        my $on_tick = sub () { $self->tick };
        $$shared = $on_tick if $shared;
        while (1) {
            await XPerl::Task->delay($interval);
            $on_tick->();
        }
    }

    method DESTROY { ++$main::destroyed }
}

for my $case ('private', 'shared') {
    reset_log();
    my ($task, $callback);
    my $root = async sub () {
        {
            my $ticker = Ticker->new($case eq 'shared' ? (shared => \$callback) : ());
            $task = $ticker->start;
            await XPerl::Task->delay(0.01);
        }
        if ($case eq 'private') {
            is($destroyed, 1, 'a closure kept by the task body does not keep its owner alive');
            await XPerl::Task->delay(0);
            ok($task->failed, 'the owner is freed and the task cancelled');
        }
        else {
            is($destroyed, 0, 'a closure held by other code keeps the owner alive');
            undef $callback;
            # The idle driver checks owned tasks at most once a second.
            for (1..30) {
                last if $destroyed;
                await XPerl::Task->delay(0.1);
            }
            is($destroyed, 1, 'the owner is freed once the other code drops the closure');
            await XPerl::Task->delay(0);
            ok($task->failed, 'and its waiting task is cancelled');
        }
        return 1;
    };
    ok(run($root->()), "$case closure: the run completes");
}

{
    reset_log();
    my $ticker = Ticker->new(interval => 0.001);
    my $root = async sub () {
        my $task = $ticker->start;
        await XPerl::Task->delay(0.001) until $ticker->ticks >= 3;
        $task->cancel;
        return $ticker->ticks;
    };
    cmp_ok(run($root->()), ">=", 3, "a private closure still reaches a live owner after each resume");
    is($destroyed, 0, "the owner held by the caller survives");
}

{
    reset_log();
    my $callback;
    my $ticker = Ticker->new(interval => 0.02, shared => \$callback);
    my $root = async sub () {
        my $task = $ticker->start;
        await XPerl::Task->delay(0.01);
        undef $callback;
        # Outlast the once-a-second idle check, which weakens the shared
        # variable between ticks.
        my $until = $ticker->ticks + 60;
        await XPerl::Task->delay(0.02) until $ticker->ticks >= $until;
        $task->cancel;
        return 1;
    };
    ok(run($root->()), "a live owner keeps ticking after its shared variable becomes private");
    is($destroyed, 0, "the idle check does not free an owner the caller holds");
}

# A driver that always has a task ready never goes idle, so the check must
# also happen between turns. Otherwise an owner would outlive the code
# that dropped it for as long as the program stays busy.
{
    reset_log();
    my ($task, $callback);
    my $root = async sub () {
        {
            my $ticker = Ticker->new(shared => \$callback);
            $task = $ticker->start;
            await XPerl::Task->delay(0.01);
        }
        undef $callback;
        my $start = time;
        await XPerl::Task->delay(0) until $destroyed || time - $start > 4;
        is($destroyed, 1, 'the owner is freed while the driver stays busy');
        await XPerl::Task->delay(0);
        ok($task->failed, 'and its waiting task is cancelled');
        return 1;
    };
    ok(run($root->()), 'a busy run completes');
}

# A task group owned by an object. Its members, including ones spawned
# later from unrelated tasks and those of subgroups, follow the group's
# owner, so a server's workers do not keep the server alive.
class Server {
    field $group;
    field $extra;

    method start (%opt) {
        $group = XPerl::Task::Group->start(sub ($g) {
            $g->spawn(sub {
                defer { push @main::log, 'worker cleanup' }
                ++$main::started;
                await XPerl::Task->delay($opt{work} // 10);
                push @main::log, "worker done " . ref $self;
            });
            $g->subgroup(sub ($sub) {
                $sub->spawn(sub {
                    defer { push @main::log, 'nested cleanup' }
                    ++$main::started;
                    await XPerl::Task->delay($opt{work} // 10);
                });
                return 1;
            }) if $opt{nested};
            return 1;
        });
        $group->owned_by($self) unless $opt{inherit};
        return $group;
    }

    method spawn_later () {
        $extra = $group->spawn(sub {
            defer { push @main::log, 'late cleanup' }
            ++$main::started;
            await XPerl::Task->delay(10);
            push @main::log, "late done " . ref $self;
        });
        return $extra;
    }

    method DESTROY { ++$main::destroyed }
}

{
    reset_log();
    my ($group, $late);
    my $root = async sub () {
        {
            my $server = Server->new;
            $group = $server->start(nested => 1);
            # Spawned by the root, which has no owner: the member still
            # belongs to the group's owner.
            $late = $server->spawn_later;
            # Members start only when the scheduler first runs them. Drop the
            # owner once all of them are running, or a member cancelled before
            # its body starts has no cleanup to run.
            my $waiting = time;
            await XPerl::Task->delay(0.001) until $started >= 3 || time - $waiting > 4;
        }
        my $start = time;
        await XPerl::Task->delay(0.01) until $destroyed || time - $start > 4;
        is($destroyed, 1, 'dropping the owner of a group frees it');
        await XPerl::Task->delay(0) until $group->failed || time - $start > 4;
        ok($group->failed, 'and cancels the group');
        ok($late->failed, 'including a member spawned later by an unowned task');
        return 1;
    };
    ok(run($root->()), 'a run with an orphaned group completes');
    is(join(',', sort @log), 'late cleanup,nested cleanup,worker cleanup',
        'every member unwinds, subgroups included, without resuming');
}

{
    reset_log();
    my $root = async sub () {
        my $server = Server->new;
        my $group = $server->start(work => 0.01);
        await $group->join;
        is($destroyed, 0, 'a live owner is not freed early');
        return 1;
    };
    ok(run($root->()), 'an owned group with a live owner completes');
    is("@log", 'worker done Server worker cleanup', 'and its members finish normally');
}

{
    reset_log();
    my $group;
    my $root = async sub () {
        my $owned = async sub ($server) {
            $group = $server->start(inherit => 1);
            await XPerl::Task->delay(10);
        };
        {
            my $server = Server->new;
            $owned->($server)->owned_by($server);
            await XPerl::Task->delay(0.01);
        }
        my $start = time;
        await XPerl::Task->delay(0.01) until $group->failed || time - $start > 4;
        is($destroyed, 1, 'a group started by an owned task does not keep the owner alive');
        ok($group->failed, 'and is cancelled with it');
        return 1;
    };
    ok(run($root->()), 'a group inheriting its owner completes');
}

{
    reset_log();
    my $root = async sub () {
        my $first = Server->new;
        my $group = $first->start(work => 0.01);
        is($group->owned_by(Server->new), $group, 'owned_by returns the group');
        is($destroyed, 1, 'a second owner is not retained');
        await $group->join;
        ok($group->completed, 'a group keeps its first owner');
        my $ok = eval { $group->owned_by('not a reference'); 1 };
        ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_TASK_OWNER'),
            'a group owner must be a reference');
        return 1;
    };
    ok(run($root->()), 'group owner rules');
}

{
    my $ok = eval { XPerl::Task->delay(0)->owned_by('not a reference'); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_TASK_OWNER'),
        'an owner must be a reference');
}

# A task started inside "for (@owners)" or "map { ... } @owners" inherits
# $_, an alias to the owner's array element. Once the array is gone, that
# alias must not keep the owner alive.
for my $shape ('for', 'map') {
    reset_log();
    my @tasks;
    my $root = async sub () {
        {
            my @owners = map { HashOwner->new } 1 .. 3;
            @tasks = $shape eq 'for'
                ? do { my @t; push @t, hash_wait($_)->owned_by($_) for @owners; @t }
                : map { hash_wait($_)->owned_by($_) } @owners;
            await XPerl::Task->delay(0.01);
        }
        # The driver re-checks shared references at most once a second.
        my $start = time;
        await XPerl::Task->delay(0.05) until $destroyed == 3 || time - $start > 4;
        is($destroyed, 3, "owners aliased by \$_ in $shape are freed");
        await XPerl::Task->delay(0);
        is(scalar(grep { $_->failed } @tasks), 3, "and their tasks are cancelled");
        return 1;
    };
    ok(run($root->()), "$shape over owners completes");
}

# Suspending weakens the task's references to its owner. A task which then
# turns out not to be suspendable carries on running, and needs them strong
# again: nothing else may be holding the owner.
{
    require Scalar::Util;
    my $refused_weak;
    my $body = async sub ($self) {
        await XPerl::Task->delay(0);    # owned_by takes effect while suspended
        my $refused = !eval { local %SIG; await XPerl::Task->delay(0); 1 };
        $refused_weak = [$refused, Scalar::Util::isweak($self)];
        return 1;
    };
    my $root = async sub () {
        my $owner = HashOwner->new;
        return await $body->($owner)->owned_by($owner);
    };
    ok(run($root->()), 'an owned task survives a suspension which was refused');
    ok($refused_weak->[0], 'the suspension was refused');
    ok(!$refused_weak->[1], 'and its reference to the owner is strong again');
}

done_testing();
