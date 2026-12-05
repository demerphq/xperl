#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('List::Util');
}
use xperl;
use XPerl::Task ();

# The scheduler orders plain deadlines in a heap beside its timers hash.
# These tests check the order timers fire in, the heap's lazy deletion,
# and the scan that a deadline object or an unexpected state falls back to.

sub heap_size () {
    my $heap = XPerl::Task::_sched_get_timer_heap($XPerl::Task::SCHEDULER);
    return $heap ? scalar @$heap : 0;
}

sub timer_count () {
    return scalar keys %{XPerl::Task::_sched_get_timers($XPerl::Task::SCHEDULER)};
}

# Records the order in which tasks finish. A waiter runs in the order its
# source finished.
async sub watch ($task, $label, $order) {
    await $task;
    push @$order, $label;
}

{
    my @order;
    my $root = async sub () {
        # An async sub's body starts only when the scheduler first runs it,
        # and a watcher whose timer has already fired resumes in the order
        # the watchers were made. So every watcher reaches its await before
        # any timer is set. The deadlines are all past, so one poll takes
        # them together and their order comes from the heap alone.
        my @delays = map { (($_ * 37) % 50) / 1000 } 1 .. 50;
        my @timers = map { XPerl::Task::_pending() } @delays;
        my @watchers = map { watch($timers[$_], $delays[$_], \@order) } 0 .. $#delays;
        await XPerl::Task->delay(0);
        my $base = XPerl::Task::_now() - 1;
        for my $index (0 .. $#timers) {
            XPerl::Task::_set_deadline($timers[$index], $base + $delays[$index]);
            XPerl::Task::_timer_add($timers[$index]);
        }
        await $_ for @watchers;
        return 1;
    };
    run($root->());
    is("@order", join(" ", sort { $a <=> $b } @order),
        'timers with different deadlines fire in deadline order');
    is(scalar @order, 50, '... and every one fires');
}

{
    my @order;
    my $root = async sub () {
        my $deadline = XPerl::Task::_now() + 0.02;
        my @watchers = map {
            watch(XPerl::Task::_pending($deadline), $_, \@order)
        } 1 .. 20;
        await $_ for @watchers;
        return 1;
    };
    run($root->());
    is("@order", join(" ", 1 .. 20),
        'timers with the same deadline fire in the order they were set');
}

{
    my ($peak, $after, $live);
    my $root = async sub () {
        # Cancelled timers stay in the heap until they reach its top or
        # outnumber the live ones.
        my @long = map { XPerl::Task->delay(3600) } 1 .. 500;
        await XPerl::Task->delay(0);
        $_->cancel for @long;
        is(timer_count(), 0, 'cancelling timers removes them from the hash');
        $peak = heap_size();
        my @short = map { XPerl::Task->delay(0.01) } 1 .. 10;
        $after = heap_size();
        $live = timer_count();
        await $_ for @short;
        return 1;
    };
    run($root->());
    ok($peak >= 500, 'cancelled timers are left in the heap');
    ok($after <= 2 * $live + 64, 'adding a timer rebuilds a mostly stale heap');
}

{
    my $fired = 0;
    my $root = async sub () {
        # A stale entry at the top must not hide a later live timer.
        my $early = XPerl::Task->delay(0.01);
        my $late = XPerl::Task->delay(0.03);
        $early->cancel;
        await $late;
        $fired = 1;
        return 1;
    };
    run($root->());
    ok($fired, 'a cancelled earliest timer does not block a later one');
}

{
    package Local::Deadline {
        use overload
            '<=>' => sub ($l, $r, $swap) {
                my $c = $l->{at} <=> (ref $r ? $r->{at} : $r);
                $swap ? -$c : $c;
            },
            '-' => sub ($l, $r, $swap) {
                my $d = $l->{at} - (ref $r ? $r->{at} : $r);
                $swap ? -$d : $d;
            },
            '0+' => sub ($self, @) { $self->{at} },
            fallback => 1;
    }

    my @order;
    my ($scanning, $resumed);
    my $root = async sub () {
        my $object = bless { at => XPerl::Task::_now() + 0.02 }, 'Local::Deadline';
        my $plain = XPerl::Task->delay(0.01);
        my $by_object = XPerl::Task::_pending($object);
        $scanning = XPerl::Task::_sched_get_timer_scan($XPerl::Task::SCHEDULER);
        my @w = (watch($plain, 'plain', \@order), watch($by_object, 'object', \@order));
        await $_ for @w;

        # Once the hash is empty, plain timers use the heap again.
        my $next = XPerl::Task->delay(0.01);
        $resumed = !XPerl::Task::_sched_get_timer_scan($XPerl::Task::SCHEDULER)
            && heap_size() == 1;
        await $next;
        return 1;
    };
    run($root->());
    ok($scanning, 'a deadline object switches the scheduler to scanning');
    is("@order", "plain object",
        'timers fire in deadline order while scanning');
    ok($resumed, 'the heap is used again once no timers are pending');
}

{
    my $count = 0;
    my $root = async sub () {
        # Timers set while others fire land in the same heap.
        my @tasks;
        for my $round (1 .. 5) {
            push @tasks, map { XPerl::Task->delay(0.001 * $_) } 1 .. 20;
            await XPerl::Task->delay(0.002);
        }
        for my $task (@tasks) {
            await $task;
            ++$count;
        }
        return 1;
    };
    run($root->());
    is($count, 100, 'timers added between polls all fire');
}

done_testing();
