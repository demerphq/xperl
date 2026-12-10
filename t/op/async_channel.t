#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}

use v5.40;
use async;
use builtin qw(refaddr);
use Config ();
use feature 'try';
use XPerl::Exception ();
use XPerl::Task ();
use XPerl::Task::Channel;
no warnings qw(experimental::builtin experimental::try redefine);

$SIG{ALRM} = sub { die "async channel test timed out\n" };
alarm 30;

{
    my $max_capacity = sprintf('%u', -1);
    my $largest = XPerl::Task::Channel->new($max_capacity);
    is("$largest->{capacity}", $max_capacity,
        'the largest representable channel capacity is retained exactly');

    for my $capacity (0, 'not a number', '9' x (3 * $Config::Config{uvsize})) {
        my $caught;
        try { XPerl::Task::Channel->new($capacity) }
        catch ($cause, $exception) { $caught = $exception }
        isa_ok($caught, 'XPerl::Exception', 'invalid capacity throws a canonical exception');
        ok($caught->find_diagnostic('ERROR_ASYNC_CHANNEL_CAPACITY'),
            'invalid capacity uses the channel diagnostic');
    }
}

{
    local $ENV{ASYNC_CHANNEL_CAPACITY} = '1';
    local $ENV{ASYNC_CHANNEL_PAYLOAD} = 'tainted item';
    my $program = q{
        use v5.40;
        use async;
        no warnings qw(experimental::builtin experimental::try);
        use Scalar::Util qw(tainted);
        use XPerl::Task::Channel;
        my $channel = XPerl::Task::Channel->new($ENV{ASYNC_CHANNEL_CAPACITY});
        my $payload = $ENV{ASYNC_CHANNEL_PAYLOAD};
        my $main = async sub () {
            await $channel->send($payload);
            my $result = await $channel->receive;
            die 'channel lost payload taint or identity' unless
                $result->[0] && $result->[1] eq $payload && tainted($result->[1]);
            return 1;
        };
        die 'channel task failed' unless run($main->());
    };
    is(system($^X, '-T', '-I../lib', '-e', $program), 0,
        'tainted capacity and payload values pass through the channel');
}

{
    my $main = async sub () {
        my $channel = XPerl::Task::Channel->new(2);
        my $value = 'before';
        my $first = $channel->send($value);
        isa_ok($first, 'XPerl::Task', 'channel send returns a task');
        $value = 'after';
        my $reference = {};
        my $second = $channel->send($reference);
        await $first;
        await $second;

        my $a = await $channel->receive;
        my $b = await $channel->receive;
        ok($a->[0] && $a->[1] eq 'before',
            'send snapshots the scalar value at call time');
        ok($b->[0] && refaddr($b->[1]) == refaddr($reference),
            'send preserves reference identity');

        my $undefined = $channel->send(undef);
        await $undefined;
        my $undef_item = await $channel->receive;
        ok($undef_item->[0] && !defined $undef_item->[1],
            'receive distinguishes an undefined item from end of channel');

        return $channel->close;
    };
    ok(run($main->()), 'close reports its first transition');
}

{
    my $main = async sub () {
        my $channel = XPerl::Task::Channel->new(1);
        my $first = $channel->receive;
        my $second = $channel->receive;
        await XPerl::Task->delay(0);
        is($first->state, 'pending', 'first receiver remains pending on an empty channel');
        is($second->state, 'pending', 'second receiver remains pending in FIFO order');

        $first->cancel;
        my $send = $channel->send('kept');
        ok(await $send, 'send admits an item for the surviving receiver');
        my $received = await $second;
        ok($received->[0] && $received->[1] eq 'kept',
            'cancelling one receiver leaves the item for the next receiver');
        ok($first->failed, 'cancelled receive stays failed');
        return $channel->close;
    };
    ok(run($main->()), 'receiver cancellation does not consume a later item');
}

{
    my $main = async sub () {
        my $channel = XPerl::Task::Channel->new(1);
        ok(await $channel->send('A'), 'first send fills the buffer');
        my $cancelled = $channel->send('B');
        my $survivor = $channel->send('C');
        await XPerl::Task->delay(0);
        is(scalar @{$channel->{items}}, 1, 'the item buffer stays within capacity');
        is($cancelled->state, 'pending', 'second sender remains pending for buffer space');
        is($survivor->state, 'pending', 'third sender remains pending behind it');

        $cancelled->cancel;
        my $first_item = await $channel->receive;
        ok($first_item->[0] && $first_item->[1] eq 'A', 'receiver drains the queued item');
        ok(await $survivor, 'the next live sender takes the released slot');
        my $next_item = await $channel->receive;
        ok($next_item->[0] && $next_item->[1] eq 'C',
            'a cancelled sender never publishes its value');
        ok($cancelled->failed, 'cancelled send stays failed');
        return $channel->close;
    };
    ok(run($main->()), 'sender cancellation preserves FIFO admission');
}

{
    my $channel = XPerl::Task::Channel->new(1);
    my $send = $channel->send('published atomically');
    my $original_pump = \&XPerl::Task::_channel_pump_one;
    my ($caught, $injected);
    {
        no warnings 'redefine';
        local *XPerl::Task::_channel_pump_one = sub ($current) {
            my $published = $original_pump->($current);
            if ($published && !$injected) {
                $injected = 1;
                die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
            }
            return $published;
        };
        try { run($send) }
        catch ($cause, $exception) { $caught = $exception }
    }
    ok($injected && $send->completed,
        'a driver interruption after publication leaves the send complete');
    ok($caught->find_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
        'the injected driver failure remains structured');
    my $received = run($channel->receive);
    ok($received->[0] && $received->[1] eq 'published atomically',
        'the atomically published message remains available');
    $channel->close;
    my $end = run($channel->receive);
    ok(!$end->[0], 'the interrupted pump does not duplicate its message');
}

{
    my $main = async sub () {
        my $channel = XPerl::Task::Channel->new(1);
        ok(await $channel->send('buffered'), 'send fills the channel before close');
        my $blocked = $channel->send('discarded');
        await XPerl::Task->delay(0);
        is($blocked->state, 'pending', 'a full channel leaves another sender pending');
        my $receiver = $channel->receive;

        ok($channel->close, 'close wakes blocked operations');
        ok(!await $blocked, 'close resolves a blocked send as not admitted');
        my $buffered = await $receiver;
        ok($buffered->[0] && $buffered->[1] eq 'buffered', 'close preserves buffered items');
        my $end = await $channel->receive;
        ok(!$end->[0] && !defined $end->[1],
            'receive reports end only after buffered items drain');
        ok(!$channel->close, 'repeated close has no effect');
    };
    run($main->());
}

{
    my $channel = XPerl::Task::Channel->new(1);
    my $root = async sub () {
        my $orphaned = $channel->send('discarded at run end');
        return 'root completed';
    };
    is(run($root->()), 'root completed',
        'a run can finish before a queued channel pump is driven');
    my $next_send = $channel->send('next run');
    ok(run($next_send), 'a later scheduler rearms an old channel');
    my $received = run($channel->receive);
    ok($received->[0] && $received->[1] eq 'next run',
        'a stale pump marker cannot suppress a later run');
    $channel->close;
}

{
    my ($channel, $receiver);
    $channel = XPerl::Task::Channel->new(1);
    my $root = async sub () {
        $receiver = $channel->receive;
        await XPerl::Task->delay(0);
        return 'root completed';
    };
    my $original_cancel = \&XPerl::Task::cancel;
    my ($caught, $injected);
    {
        no warnings 'redefine';
        local *XPerl::Task::cancel = sub ($task, @args) {
            if (XPerl::Task::_get_channel_op($task) && !$injected) {
                $injected = 1;
                die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
            }
            return $original_cancel->($task, @args);
        };
        try { run($root->()) }
        catch ($cause, $exception) { $caught = $exception }
    }
    ok($injected && $receiver->failed,
        'run teardown retires a channel task if cancel is interrupted');
    ok($caught->find_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
        'run teardown preserves the original cleanup exception');
    my $followup = async sub () {
        await $channel->send('second-run item');
        return await $channel->receive;
    };
    my $received;
    try { $received = run($followup->()) }
    catch ($cause, $exception) { $received = undef }
    ok($received && $received->[0] && $received->[1] eq 'second-run item',
        'a retired receiver cannot steal an item from a later run');
    $channel->close;
}

{
    my $main = async sub () {
        my $channel = XPerl::Task::Channel->new(1);
        my $receiver = $channel->receive;
        await XPerl::Task->delay(0);
        is($receiver->state, 'pending', 'an empty channel leaves a receiver pending');

        ok($channel->close, 'close wakes an empty-channel receiver');
        my $end = await $receiver;
        ok(!$end->[0] && !defined $end->[1],
            'a receiver awakened by close sees end of channel');
    };
    run($main->());
}

{
    my $main = async sub () {
        my $channel = XPerl::Task::Channel->new(1);
        await $channel->send('must remain queued');
        my $original_register = \&XPerl::Task::_register;
        my $caught;
        {
            no warnings 'redefine';
            local *XPerl::Task::_register = sub ($task) {
                my $registered = $original_register->($task);
                die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED')
                    if XPerl::Task::_get_channel_op($task)
                        && XPerl::Task::_get_channel_op($task)->{direction} eq 'receive';
                return $registered;
            };
            try { $channel->receive }
            catch ($cause, $exception) { $caught = $exception }
        }
        ok($caught->find_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'an interrupted channel factory preserves its structured failure');
        my $received = await $channel->receive;
        ok($received->[0] && $received->[1] eq 'must remain queued',
            'an operation whose factory throws is retired before it can consume');
        $channel->close;
    };
    run($main->());
}

{
    my $main = async sub () {
        my $channel = XPerl::Task::Channel->new(3);
        my $producer = async sub () {
            for my $value (1 .. 200) {
                die 'channel closed before production finished'
                    unless await $channel->send($value);
            }
            $channel->close;
            return 'produced';
        };
        my $consumer = async sub () {
            my @received;
            while (1) {
                my $item = await $channel->receive;
                last unless $item->[0];
                push @received, $item->[1];
            }
            return \@received;
        };
        return await XPerl::Task->all($producer->(), $consumer->());
    };
    my $result = run($main->());
    is($result->[0], 'produced', 'a bounded producer finishes and closes its channel');
    ok(eq_array($result->[1], [1 .. 200]),
        'a concurrent consumer drains every item in order across backpressure');
}

{
    for my $options (
        [unknown => 1], [max_buffer_bytes => 0], [max_pending_bytes => -1],
        [max_pending_sends => 'x'], [max_pending_sends => '9' x 30],
        ['max_buffer_bytes'],
    ) {
        my $caught;
        try { XPerl::Task::Channel->new(2, @$options) }
        catch ($cause, $exception) { $caught = $exception }
        ok($caught && $caught->has_diagnostic('ERROR_ASYNC_CHANNEL_OPTION'),
            'invalid resource options use a structured diagnostic');
    }
}

{
    my $channel = XPerl::Task::Channel->new(2, max_pending_sends => 1);
    my $first = $channel->send({});
    my $caught;
    try { $channel->send({}) }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_CHANNEL_LIMIT',
        limit_name => 'max_pending_sends', limit => 1),
        'dormant sends reserve producer slots and retain the configured limit');
    $first->cancel;
    my $replacement = $channel->send('replacement');
    ok(run($replacement), 'cancellation releases a pending producer slot');
    is(run($channel->receive)->[1], 'replacement', 'the replacement message is delivered');
    {
        my $dropped = $channel->send('abandoned');
    }
    ok(run($channel->send('after drop')), 'dropping a dormant send releases its slot');
    is(run($channel->receive)->[1], 'after drop', 'an abandoned reservation cannot publish');
    $channel->close;
}

{
    my $channel = XPerl::Task::Channel->new(3,
        max_pending_bytes => 4, max_pending_sends => 4);
    my $first = $channel->send('abc');
    my $caught;
    try { $channel->send('de') }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_CHANNEL_LIMIT',
        limit_name => 'max_pending_bytes', limit => 4),
        'pending payloads share a byte budget before a run starts');
    $first->cancel;
    ok(run($channel->send('de')), 'cancellation releases reserved payload bytes');
    ok(run($channel->send('xyz')), 'admission releases the pending byte budget');
    is(run($channel->receive)->[1], 'de', 'byte-budget recovery preserves the first item');
    is(run($channel->receive)->[1], 'xyz', 'byte-budget recovery preserves FIFO order');
    $channel->close;
}

{
    my $main = async sub () {
        my $channel = XPerl::Task::Channel->new(3,
            max_buffer_bytes => 4, max_pending_bytes => 8);
        await $channel->send('abc');
        my $second = $channel->send('de');
        my $third = $channel->send('');
        cede;
        is($second->state, 'pending', 'the byte limit blocks admission despite free item slots');
        is($third->state, 'pending', 'a smaller send cannot bypass a blocked FIFO head');
        is((await $channel->receive)->[1], 'abc', 'a receiver releases buffered bytes');
        ok(await $second, 'the blocked producer resumes when its whole item fits');
        is((await $channel->receive)->[1], 'de', 'resumed byte-limited sends keep their payload');
        ok(await $third, 'a zero-length item is admitted in order');
        is((await $channel->receive)->[1], '', 'zero-length items remain distinct from close');
        $channel->close;
    };
    run($main->());
}

{
    my $channel = XPerl::Task::Channel->new(2, max_buffer_bytes => 4);
    for my $value (undef, {}, chr(0x100)) {
        my $caught;
        try { $channel->send($value) }
        catch ($cause, $exception) { $caught = $exception }
        ok($caught && $caught->has_diagnostic('ERROR_ASYNC_CHANNEL_VALUE'),
            'byte-limited channels reject values without a byte-string representation');
    }
    my $caught;
    try { $channel->send('abcde') }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_CHANNEL_LIMIT',
        limit_name => 'max_buffer_bytes', limit => 4),
        'an item larger than the buffer budget fails without waiting');
    my $pending = $channel->send('abcd');
    $channel->close;
    my $closed_send = $channel->send('abcd');
    ok($closed_send->completed && !$closed_send->result,
        'a closed channel rejects a send without reserving pending bytes');
    ok(!run($pending), 'close releases an existing dormant byte reservation');
    is(run($channel->receive)->[0], 0, 'close does not admit a reserved payload');
}

alarm 0;
# iter($channel) gives the items sent to a channel to a for loop, a map or
# a grep, until the channel has been closed and emptied.
{
    use builtin qw(iter);
    no warnings 'experimental::builtin';

    my $produce = sub ($channel, @items) {
        return (async sub () {
            await $channel->send($_) for @items;
            $channel->close;
            return 'sent';
        })->();
    };

    my $main = async sub () {
        my $channel = XPerl::Task::Channel->new(2);
        my $producer = $produce->($channel, 10, 20, 30, 40);
        my @received;
        for my $item (iter($channel)) { push @received, $item }
        is("@received", '10 20 30 40', 'a for loop receives until the channel is closed');
        is(await($producer), 'sent', 'and the producer ran alongside it');

        $channel = XPerl::Task::Channel->new(1);
        $producer = $produce->($channel, 1 .. 6);
        is(join(',', map { $_ * 2 } iter($channel)), '2,4,6,8,10,12', 'map over a channel');
        $channel = XPerl::Task::Channel->new(1);
        $producer = $produce->($channel, 1 .. 6);
        is(join(',', grep { $_ % 2 } iter($channel)), '1,3,5', 'grep over a channel');

        $channel = XPerl::Task::Channel->new(4);
        $producer = $produce->($channel, undef, 0, '', 'x');
        @received = ();
        for my $item (iter($channel)) { push @received, defined $item ? "[$item]" : 'undef' }
        is("@received", 'undef [0] [] [x]', 'undef and false values are items');

        $channel = XPerl::Task::Channel->new(1);
        $channel->close;
        @received = ('none');
        for my $item (iter($channel)) { push @received, $item }
        is("@received", 'none', 'a channel which is already closed gives no items');

        # A loop which stops early leaves the rest for another.
        $channel = XPerl::Task::Channel->new(1);
        $producer = $produce->($channel, 1 .. 5);
        @received = ();
        for my $item (iter($channel)) { push @received, $item; last if $item == 2 }
        for my $item (iter($channel)) { push @received, "later $item" }
        is("@received", '1 2 later 3 later 4 later 5', 'a second loop carries on after an early last');

        # Each item goes to one consumer.
        $channel = XPerl::Task::Channel->new(1);
        $producer = $produce->($channel, 1 .. 6);
        my $consume = sub () {
            return (async sub () {
                my @mine;
                for my $item (iter($channel)) { push @mine, $item; cede }
                return \@mine;
            })->();
        };
        my ($first, $second) = ($consume->(), $consume->());
        my @all = sort { $a <=> $b } @{ await $first }, @{ await $second };
        is("@all", '1 2 3 4 5 6', 'two loops share a channel without losing or repeating an item');

        # A consumer cancelled while it waits withdraws its request.
        $channel = XPerl::Task::Channel->new(1);
        my $cancelled = (async sub () { for my $item (iter($channel)) { } })->();
        cede;
        $cancelled->cancel;
        cede;
        $producer = $produce->($channel, 1, 2, 3);
        @received = ();
        for my $item (iter($channel)) { push @received, $item }
        is("@received", '1 2 3', 'a cancelled consumer does not swallow the next item');
    };
    run($main->());

    my $outside = XPerl::Task::Channel->new(1);
    my $failure;
    try { for my $item (iter($outside)) { } }
    catch ($cause, $exception) { $failure = $exception }
    ok($failure && $failure->has_diagnostic('ERROR_ASYNC_NATIVE_SUSPENSION_UNSUPPORTED'),
        'a channel cannot be waited on outside a task');
    like("$failure", qr/not being run by a task/, 'and the error says what is missing');
}

done_testing();
