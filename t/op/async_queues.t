#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all('requires POSIX pipes') if $^O eq 'MSWin32' || !$Config::Config{d_pipe};
}
use v5.40;
use async;
use feature 'defer';
use XPerl::Async::IO;
use Fcntl qw(F_GETFL F_SETFL O_NONBLOCK);
use Errno qw(EAGAIN EWOULDBLOCK);
no warnings qw(experimental::builtin experimental::defer);

$SIG{ALRM} = sub { die "async queue test timed out\n" };
alarm 30;

# This is a library fixture, not a queue API. Ordinary helpers await in
# their caller's task, so cancelling a put or get cannot leave a child
# operation behind to claim an item later.
package QueueFixture {
    sub new ($class, $limit) {
        return bless {
            limit => $limit, items => [], high_water => 0,
            readable => [XPerl::Task->deferred],
            writable => [XPerl::Task->deferred],
        }, $class;
    }

    sub notify ($self, $which) {
        my $old = $self->{$which};
        $self->{$which} = [XPerl::Task->deferred];
        $old->[1]->resolve;
    }

    sub put ($self, $item) {
        while (!$self->{closed} && @{$self->{items}} >= $self->{limit}) {
            await $self->{writable}[0];
        }
        die "queue is closed\n" if $self->{closed};
        push @{$self->{items}}, $item;
        $self->{high_water} = @{$self->{items}}
            if @{$self->{items}} > $self->{high_water};
        $self->notify('readable');
    }

    sub get ($self) {
        while (!@{$self->{items}}) {
            return undef if $self->{closed};
            await $self->{readable}[0];
        }
        my $item = shift @{$self->{items}};
        $self->notify('writable');
        return $item;
    }

    sub close ($self) {
        $self->{closed} = 1;
        $self->{readable}[1]->resolve;
        $self->{writable}[1]->resolve;
    }
}

{
    my $main = async sub () {
        my $queue = QueueFixture->new(1);
        my $receive = async sub () { return $queue->get };
        my $first = $receive->();
        my $second = $receive->();
        await XPerl::Task->delay(0);
        is($first->state, 'waiting', 'the first receiver waits for notification');
        is($second->state, 'waiting', 'its sibling waits on the same empty queue');
        $queue->put('event');
        $first->cancel;
        is(await $second, 'event', 'a waiting sibling claims the cancelled receiver\'s event');
        is(scalar @{$queue->{items}}, 0, 'the item is claimed exactly once');
        $queue->close;
        return $first->failed;
    };
    ok(run($main->()), 'notification does not commit a receive');
}

{
    pipe(my $reader, my $writer) or die $!;
    fcntl($writer, F_SETFL, fcntl($writer, F_GETFL, 0) | O_NONBLOCK) or die $!;
    my $prefix = '';
    while (1) {
        my $count = syswrite($writer, 'p' x 8192);
        if (!defined $count) {
            die $! unless $! == EAGAIN || $! == EWOULDBLOCK;
            last;
        }
        $prefix .= 'p' x $count;
        die 'unexpected pipe capacity' if length($prefix) > 16 * 1024 * 1024;
    }

    my $main = async sub () {
        my $queue = QueueFixture->new(2);
        my (@admitted, @written);
        my ($active, $physical);
        my $chunk = 256 * 1024;
        my ($writing, $publish_writing) = XPerl::Task->deferred;
        my %admission = map { $_ => [XPerl::Task->deferred] } qw(B C);
        my ($read_gate, $start_reading) = XPerl::Task->deferred;
        my ($drained, $publish_drained) = XPerl::Task->deferred;
        my ($tail_gate, $read_tail) = XPerl::Task->deferred;
        my $tail_seen = 0;
        # Send cancellation revokes its receipt. The connection writer owns
        # an active physical write and finishes it before taking a successor.
        my $sender = async sub ($id, $bytes) {
            my ($receipt, $publish) = XPerl::Task->deferred;
            defer { $receipt->cancel unless $receipt->completed || $receipt->failed }
            $queue->put({id => $id, bytes => $bytes, receipt => $receipt, publish => $publish});
            push @admitted, $id;
            $admission{$id}[1]->resolve if exists $admission{$id};
            return await $receipt;
        };
        my $output = (async sub () {
            for (1..5) {
                my $request = $queue->get;
                next if $request->{receipt}->failed;
                $active = $request->{id};
                $physical = XPerl::Async::IO->write_all($writer, $request->{bytes}, 10);
                $publish_writing->resolve if $active eq 'A';
                my $count = await $physical;
                push @written, $request->{id};
                my $accepted = $request->{publish}->resolve($count);
                if ($active eq 'A') {
                    ok(!$accepted, 'physical completion cannot settle a cancelled active receipt');
                    ok($request->{receipt}->failed, 'the active send receipt stays failed');
                }
                undef $active;
            }
            $queue->close;
            XPerl::Async::IO->close_now($writer);
        })->();
        my $input = (async sub () {
            await $read_gate;
            my $bytes = '';
            my $initial_length = length($prefix) + 3 * $chunk;
            while (length($bytes) < $initial_length) {
                my $remaining = $initial_length - length($bytes);
                my $part = await XPerl::Async::IO->read($reader, $remaining < 8192 ? $remaining : 8192, 10);
                die 'unexpected early EOF' unless length $part;
                $bytes .= $part;
                await XPerl::Task->delay(0);
            }
            $publish_drained->resolve;
            await $tail_gate;
            while (1) {
                my $part = await XPerl::Async::IO->read($reader, 8192, 10);
                last unless length $part;
                $tail_seen = 1;
                $bytes .= $part;
            }
            XPerl::Async::IO->close_now($reader);
            return $bytes;
        })->();

        my $a = $sender->('A', 'a' x $chunk);
        await $writing;
        is($physical->state, 'waiting', 'the full pipe suspends the actual write task');
        my $b = $sender->('B', 'b' x $chunk);
        await $admission{B}[0];
        my $original_c = 'c' x $chunk;
        my $c = $sender->('C', $original_c);
        await $admission{C}[0];
        my $d = $sender->('D', 'd' x $chunk);
        my $e = $sender->('E', 'e' x $chunk);
        await XPerl::Task->delay(0);
        is($active, 'A', 'the full pipe blocks the active physical write');
        is($output->state, 'waiting', 'the connection writer has suspended');
        is(join(',', @admitted), 'A,B,C', 'only the active write and bounded queue are admitted');
        is($d->state, 'waiting', 'another producer waits outside the full queue');
        is($e->state, 'waiting', 'backpressure reaches another producer');
        $original_c = 'changed';
        $b->cancel;
        $d->cancel;
        $a->cancel;
        is(scalar @{$queue->{items}}, 2, 'a cancelled queued entry occupies its slot until dequeued');
        $start_reading->resolve;
        is(await $c, $chunk, 'the successor send completes with its exact byte count');
        is(await $e, $chunk, 'a waiting producer completes after space becomes available');
        await $drained;
        my $tail = $sender->('F', "tail\n");
        is(await $tail, 5, 'a small final write completes while its peer is gated');
        ok(!$tail_seen, 'write completion does not mean the peer consumed its bytes');
        $read_tail->resolve;
        await $output;
        my $bytes = await $input;
        ok($bytes eq $prefix . ('a' x $chunk) . ('c' x $chunk) . ('e' x $chunk) . "tail\n",
            'the peer receives the full active buffer and surviving sends in order');
        is(join(',', @admitted), 'A,B,C,E,F', 'a cancelled blocked producer never enters the queue');
        is(join(',', @written), 'A,C,E,F', 'a cancelled queued send is skipped without stalling output');
        is($queue->{high_water}, 2, 'admission remains bounded with a slow peer');
        ok($a->failed && $b->failed && $d->failed, 'cancelled sender tasks remain terminal after physical completion');
    };
    run($main->());
}

alarm 0;
done_testing();
