#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('B');
}
use v5.40;
use async;
use XPerl::Async::IO;
no warnings qw(experimental::builtin redefine);

{
    package SliceBackend;
    sub new ($class) { bless {events => [], releases => [], waits => 0, live => {}}, $class }
    sub submit ($self, $token, $operation) {
        $self->{live}{$token} = 1;
        push @{$self->{events}}, [$token, @$operation];
    }
    sub watch ($self, $token, $handle, $interest) {
        $self->{live}{$token} = 1;
        push @{$self->{events}}, [$token, 'ready'];
    }
    sub wait ($self, $timeout) {
        ++$self->{waits};
        my $events = $self->{events};
        $self->{events} = [];
        $self->{after_wait}->() if $self->{after_wait};
        return $events;
    }
    sub release ($self, $token, $reason) {
        return unless exists $self->{live}{$token};
        $self->{before_release}->($token) if $self->{before_release};
        return unless delete $self->{live}{$token};
        push @{$self->{releases}}, [$token, $reason];
        $self->{on_release}->($token) if $self->{on_release};
    }
    sub close ($self) {
        die 'backend closed with live registrations' if keys %{$self->{live}};
        ++$self->{closed};
    }
}

local *XPerl::Task::_existing_backend = sub { undef };

for my $action (qw(cancel timeout)) {
    my $backend = SliceBackend->new;
    local *XPerl::Task::_new_backend = sub { $backend };
    my $now = 100;
    local *XPerl::Task::_now = sub () { $now };
    my $failure = XPerl::Async::IO::_timeout_error('read');
    my ($target, $token);
    my $root = async sub () {
        my @requests = map {
            XPerl::Task::_io_submit(['done', $_], 101, $failure)->detach
        } 1..129;
        $target = $requests[64];
        $token = XPerl::Task::_get_token($target);
        my $contender = (async sub () {
            is(scalar(grep { $_->completed } @requests), 64,
                'the first delivery slice lets another task run');
            ok($requests[63]->completed && !$target->completed,
                'the delivery boundary separates adjacent observations');
            is($backend->{waits}, 1, 'queued observations drain before another wait');
            if ($action eq 'cancel') { $target->cancel($failure) }
            else { $now = 102 }
        })->();
        await $contender;
        my $value = eval { await $target };
        is(builtin::refaddr(${^ERROR_OBJ}), builtin::refaddr($failure),
            "$action wins over a queued observation");
        return $action eq 'cancel' ? await $requests[-1] : $requests[-1]->failed;
    };
    is(run($root->()), $action eq 'cancel' ? 129 : 1,
        'later observations either complete or expire under the same policy');
    is(join(',', map { $_->[1] } grep { $_->[0] == $token } @{$backend->{releases}}),
        'cancelled', 'the withdrawn token is released once');
}

for my $mode (qw(stale duplicate)) {
    my $backend = SliceBackend->new;
    local *XPerl::Task::_new_backend = sub { $backend };
    my $root = async sub () {
        my @requests = map { XPerl::Task::_io_submit(['done', $_]) } 1..129;
        if ($mode eq 'stale') { $_->cancel for @requests[0..127] }
        else {
            my $first = $backend->{events}[0];
            $backend->{events} = [($first) x 128, $backend->{events}[-1]];
        }
        my $contender = (async sub () {
            ok(!$requests[-1]->completed, "$mode observations count against the slice limit");
            is($backend->{waits}, 1, 'queued observations are examined before polling again');
        })->();
        my $value = await $requests[-1];
        await $contender;
        return $value;
    };
    is(run($root->()), 129, 'a stale-only slice cannot strand the live suffix');
    my %counts;
    ++$counts{$_->[0]} for @{$backend->{releases}};
    ok(!grep({ $_ != 1 } values %counts), 'duplicate observations cannot release a token twice');
}

for my $nested (0, 1) {
    my $backend = SliceBackend->new;
    local *XPerl::Task::_new_backend = sub { $backend };
    open my $handle, '<', 'op/async_event_slices.t' or die $!;
    my ($probed, @requests);
    my $probe = sub {
        my $fresh = XPerl::Task::_io_submit(['done', 'fresh']);
        ok(XPerl::Task::_io_probe($handle, XPerl::Task::_READ),
            'a probe takes a fresh snapshot after draining the backlog');
        is(scalar(grep { $_->completed } @requests[1..$#requests]), 128,
            'a synchronous probe drains unrelated queued observations');
        is($fresh->result, 'fresh', 'the fresh snapshot delivers newly registered work');
    };
    my $root = async sub () {
        @requests = map { XPerl::Task::_io_submit(['done', $_]) } 1..129;
        if ($nested) {
            $backend->{on_release} = sub ($token) {
                return if $probed++;
                $probe->();
            };
        }
        else {
            (async sub () { $probe->() })->();
        }
        return await $requests[-1];
    };
    is(run($root->()), 129, 'delivery survives a probe during an outstanding snapshot');
    my %counts;
    ++$counts{$_->[0]} for @{$backend->{releases}};
    ok(!grep({ $_ != 1 } values %counts), 'a reentrant probe cannot replay the current observation');
    is($backend->{waits}, 2, 'the backlog and fresh probe each use one snapshot');
}

{
    my $backend = SliceBackend->new;
    local *XPerl::Task::_new_backend = sub { $backend };
    my $abandoned;
    my $root = async sub () {
        my @requests = map { XPerl::Task::_io_submit(['done', $_]) } 1..129;
        $abandoned = $requests[-1];
        return await $requests[0];
    };
    is(run($root->()), 1, 'root completion stops ordinary snapshot delivery');
    ok($abandoned->failed, 'run teardown cancels the undelivered suffix');
    my $later = XPerl::Task::_io_submit(['done', 'later run']);
    is(run($later), 'later run', 'queued observations cannot leak into another run');
}

{
    my $backend = SliceBackend->new;
    local *XPerl::Task::_new_backend = sub { $backend };
    open my $handle, '<', 'op/async_event_slices.t' or die $!;
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $throw;
    my $validate = \&XPerl::Task::_io_valid;
    local *XPerl::Task::_io_valid = sub ($io) {
        die $failure if $throw && $io->{handle} == $handle;
        return $validate->($io);
    };
    $backend->{after_wait} = sub { $throw = 1 };
    my $root = async sub () {
        my $sibling = XPerl::Task::_io_wait($handle, XPerl::Task::_READ, undef, $failure, undef);
        my $ok = eval { XPerl::Task::_io_probe($handle, XPerl::Task::_READ); 1 };
        is(builtin::refaddr(${^ERROR_OBJ}), builtin::refaddr($failure),
            'a caught probe interruption retains its original exception');
        ok(!$ok, 'validation throws after the sibling observation is claimed');
        $throw = 0;
        return 'caught';
    };
    my $ok = eval { run($root->()); 1 };
    ok(!$ok && builtin::refaddr(${^ERROR_OBJ}) == builtin::refaddr($failure),
        'catching the probe error cannot resume a run with a lost completion');
    is($backend->{waits}, 1, 'the failed run does not wait for a completion it already claimed');
}

{
    package DeliverySlot;
    sub TIESCALAR ($class, $callback) { bless [$callback], $class }
    sub STORE ($self, $value) { $self->[0]->() }
    sub FETCH ($self) { $self->[0]->() }
}

for my $field (qw(value dependency)) {
    my $backend = SliceBackend->new;
    local *XPerl::Task::_new_backend = sub { $backend };
    open my $handle, '<', 'op/async_event_slices.t' or die $!;
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $token;
    my $root = async sub () {
        my $sibling = XPerl::Task::_io_submit(['done', 42]);
        $token = XPerl::Task::_get_token($sibling);
        my ($has, $set, $get) = map { \&{"XPerl::Task::_${_}_$field"} } qw(has set get);
        $has->($sibling) or $set->($sibling, undef);
        tie ${\ $get->($sibling)}, 'DeliverySlot', sub { die $failure };
        my $ok = eval { XPerl::Task::_io_probe($handle, XPerl::Task::_READ); 1 };
        ok(!$ok && builtin::refaddr(${^ERROR_OBJ}) == builtin::refaddr($failure),
            'an interruption after release reaches the probe caller');
        is(XPerl::Task::_get_state($sibling), $field eq 'value' ? 0 : 2,
            'the fault covers both sides of terminal publication');
        untie ${\ $get->($sibling)};
        return 'caught';
    };
    my $ok = eval { run($root->()); 1 };
    ok(!$ok && builtin::refaddr(${^ERROR_OBJ}) == builtin::refaddr($failure),
        'an interrupted ordinary settlement remains fatal after deregistration');
    is(scalar(grep { $_->[0] == $token } @{$backend->{releases}}), 1,
        'cleanup retries retirement without releasing native interest twice');
    is(scalar(keys %{$backend->{live}}), 0, 'interrupted settlement leaves no logical registrations');
}

{
    my $backend = SliceBackend->new;
    local *XPerl::Task::_new_backend = sub { $backend };
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $attempts = 0;
    $backend->{before_release} = sub ($token) { die $failure unless $attempts++ };
    my $task = XPerl::Task::_io_submit(['done', 42]);
    my $ok = eval { run($task); 1 };
    ok(!$ok && builtin::refaddr(${^ERROR_OBJ}) == builtin::refaddr($failure),
        'failure before retirement preserves the original operation exception');
    is($attempts, 2, 'run cleanup retries a release that failed before retirement');
    is(scalar(keys %{$backend->{live}}), 0, 'the retry retires the native registration');
    is(scalar @{$backend->{releases}}, 1, 'the registration is physically retired once');
}

SKIP: {
    skip('native completion backend unavailable', 4) unless XPerl::Task::_native_backend();
    require XPerl::Task::Backend::Libuv;
    local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
    pipe(my $reader, my $writer) or die $!;
    syswrite($writer, 'x') == 1 or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    my ($read, $queued);
    my $now = 100;
    local *XPerl::Task::_now = sub () { $now };
    my $wait = \&XPerl::Task::Backend::Libuv::wait;
    local *XPerl::Task::Backend::Libuv::wait = sub ($self, $seconds) {
        my $events = $wait->($self, $seconds);
        if (!$queued && grep { $_->[0] == XPerl::Task::_get_token($read) && $_->[1] eq 'publish' } @$events) {
            $queued = 1;
            return [(map { [-$_, 'done', undef] } 1..64), @$events];
        }
        return $events;
    };
    my $root = async sub () {
        $read = XPerl::Task::Backend::Libuv::read_task($stream, 1, 1);
        my $contender = (async sub () {
            await XPerl::Task->delay(0) until $queued;
            ok(!$read->completed, 'a queued native read has not committed its bytes');
            $now = 102;
        })->();
        await $contender;
        return await $read;
    };
    my $ok = eval { run($root->()); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && builtin::blessed($error) && $error->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'),
        'a native read can expire while its observation is queued');
    my $buffered = XPerl::Async::IO::UV::_stats()->[3];
    is($buffered, 1, 'expiry leaves queued native input unconsumed');
    SKIP: {
        skip('input was not retained', 1) unless $buffered;
        is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1, 1)), 'x',
            'a later read receives the uncommitted byte');
    }
    undef $stream;
    XPerl::Async::IO::UV::_reset();
}

done_testing;
