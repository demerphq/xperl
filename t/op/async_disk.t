#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('B');
    skip_all('requires native disk workers') unless eval {
        require XPerl::Async::IO::Worker;
        XPerl::Async::IO::Worker::_available();
    };
}
use strict;
use warnings;
use async;
use XPerl::Async::IO::Disk;
use File::Temp ();
use File::Spec ();
use IO::Poll qw(POLLIN);
use Fcntl qw(O_WRONLY O_APPEND);
use Time::HiRes ();
no warnings 'experimental::builtin';
$SIG{ALRM} = sub { die "async disk test timed out\n" };
alarm 90;

my $directory = File::Spec->rel2abs(File::Temp::tempdir(DIR => '.', CLEANUP => 1));
my $file = "$directory/data";
my $other = "$directory/other";

sub read_sync ($path) {
    open my $fh, '<:raw', $path or die $!;
    local $/;
    return <$fh>;
}
sub write_sync ($path, $bytes) {
    open my $fh, '>:raw', $path or die $!;
    print {$fh} $bytes;
    close $fh or die $!;
}
sub task_error ($task) {
    my $ok = eval { run($task); 1 };
    die 'expected failure' if $ok;
    return $@;
}
sub wait_active ($id) {
    my $end = Time::HiRes::time() + 3;
    while (XPerl::Async::IO::Worker::_debug_state()->{active} != $id) {
        die 'worker barrier did not start' if Time::HiRes::time() > $end;
        Time::HiRes::sleep(.001);
    }
}
sub barrier () {
    pipe(my $r, my $w) or die $!;
    my $id = XPerl::Async::IO::Worker::_submit_fd(10, fileno($r), 0, 1) // die $!;
    wait_active($id);
    return ($r, $w, $id);
}
sub drain_raw ($wanted) {
    open my $notification, '<&', XPerl::Async::IO::Worker::_notification_fd() or die $!;
    my @rows;
    my $end = Time::HiRes::time() + 3;
    while (@rows < $wanted) {
        die 'worker results did not arrive' if Time::HiRes::time() > $end;
        my $poll = IO::Poll->new;
        $poll->mask($notification, POLLIN);
        $poll->poll(.1);
        push @rows, @{XPerl::Async::IO::Worker::_take()};
    }
    return \@rows;
}

{
    my $task = XPerl::Async::IO::Disk->write_file($file, "abc\0def");
    ok(!-e $file, 'an unstarted disk task has no filesystem side effects');
    is(run($task), 7, 'write_file returns the byte count after close');
    is(run(XPerl::Async::IO::Disk->read_file($file)), "abc\0def", 'whole-file operations preserve binary bytes');
    is(run(XPerl::Async::IO::Disk->read_at($file, 2, 3)), "c\0d", 'positional read uses its explicit offset');
    is(run(XPerl::Async::IO::Disk->write_at($file, 1, 'XY')), 2, 'positional write returns its count');
    is(run(XPerl::Async::IO::Disk->read_file($file)), "aXY\0def", 'positional write preserves the other bytes');
    ok(run(XPerl::Async::IO::Disk->sync($file)), 'sync completes through the worker');
    my $metadata = run(XPerl::Async::IO::Disk->stat($file));
    my @ordinary = stat($file);
    is("@$metadata", "@ordinary", 'metadata follows the normal stat field order');
    is(run(XPerl::Async::IO::Disk->read_at($file, 1000, 10)), '', 'read_at returns EOF beyond the file');
    is(run(XPerl::Async::IO::Disk->read_at($file, 0, 0)), '', 'zero-length read is supported');
    is(run(XPerl::Async::IO::Disk->write_file($other, '')), 0, 'an empty write creates an empty file');
    is(run(XPerl::Async::IO::Disk->read_file($other, 0)), '', 'a zero-size limit accepts an empty file');
}

{
    my $error = task_error(XPerl::Async::IO::Disk->read_file("$directory/missing"));
    isa_ok($error, 'XPerl::Exception');
    is(XPerl::Async::IO::_details($error)->{operation}, 'read_file', 'file errors identify their operation');
    ok(XPerl::Async::IO::_details($error)->{errno}, 'file errors retain numeric errno');
    $error = task_error(XPerl::Async::IO::Disk->read_file($file, 2));
    ok(XPerl::Async::IO::_details($error)->{errno}, 'read_file rejects input beyond its explicit size limit');
    my $ok = eval { XPerl::Async::IO::Disk->read_file('relative-name'); 1 };
    ok(!$ok, 'relative paths cannot drift with later chdir');
    $ok = eval { XPerl::Async::IO::Disk->read_file("$directory/a\0b"); 1 };
    ok(!$ok, 'NUL bytes in paths are rejected');
    $ok = eval { XPerl::Async::IO::Disk->read_at($file, 0, 65 * 1024 * 1024); 1 };
    ok(!$ok, 'oversized requests are rejected before native allocation');
}

{
    my $path = $file;
    my $bytes = 'captured';
    my $task = XPerl::Async::IO::Disk->write_file($path, $bytes);
    $path = $other;
    $bytes = 'changed';
    is(run($task), 8, 'write captures its payload before execution');
    is(read_sync($file), 'captured', 'write captures its original pathname');
    is(read_sync($other), '', 'later variable assignment cannot redirect the write');
    my $expired = XPerl::Async::IO::Disk->write_file($file, 'wrong', .001);
    Time::HiRes::sleep(.01);
    like('' . task_error($expired), qr/timed out/, 'a task can expire before it starts');
    is(read_sync($file), 'captured', 'an already expired task does not truncate');
}

{
    my ($r, $w, $block) = barrier();
    write_sync($file, 'original');
    open my $input, '<:raw', $file or die $!;
    my $id = XPerl::Async::IO::Worker::_submit_fd(1, fileno($input), 0, 8) // die $!;
    close $input;
    open($input, '<:raw', $other) or die $!;
    syswrite($w, 'x');
    my $rows = drain_raw(2);
    my ($result) = grep { $_->[0] == $id } @$rows;
    is($result->[4], 'original', 'a submitted native read retains its descriptor through close and reuse');
}

{
    my ($r, $w, $block) = barrier();
    write_sync($file, 'not truncated');
    my $absent = "$directory/not-created";
    my $a = XPerl::Async::IO::Worker::_submit_path(7, $file, 0, 3, 'bad', 0666, .01) // die $!;
    my $b = XPerl::Async::IO::Worker::_submit_path(7, $absent, 0, 3, 'bad', 0666, .01) // die $!;
    # No Perl driver runs during this interval. Native deadlines must stop
    # both operations even when Perl has not delivered a timeout or cancel.
    Time::HiRes::sleep(.03);
    syswrite($w, 'x');
    my $rows = drain_raw(3);
    my @expired = grep { $_->[0] == $a || $_->[0] == $b } @$rows;
    ok(@expired == 2 && $expired[0][2] && $expired[1][2], 'native workers reject jobs which expire in their queue');
    is(read_sync($file), 'not truncated', 'native expiry prevents late truncation');
    ok(!-e $absent, 'native expiry prevents late creation');
}

{
    my ($r, $w, $block) = barrier();
    write_sync($file, 'kept');
    my $root = async sub () {
        my $writer = XPerl::Async::IO::Disk->write_file($file, 'bad');
        await XPerl::Task->delay(0);
        $writer->cancel;
        syswrite($w, 'x');
        return await XPerl::Async::IO::Disk->read_file($file);
    };
    is(run($root->()), 'kept', 'cancelling queued work skips its filesystem operation');
}

{
    my ($r, $w, $block) = barrier();
    my $root = async sub () {
        my $task = XPerl::Async::IO::Disk->read_file($file, 64, .005);
        my $ok = eval { await $task; 1 };
        ok(!$ok, 'a disk deadline wakes its task while the worker is blocked');
        return 1;
    };
    ok(run($root->()), 'a run can end before physical completion');
    syswrite($w, 'x');
    is(run(XPerl::Async::IO::Disk->read_file($file)), 'kept', 'another run drains abandoned native completions');
}

{
    my $root = async sub () {
        my @tasks = map { XPerl::Async::IO::Disk->read_at($file, 0, 1) } 1..240;
        my $value = '';
        for my $task (@tasks) { $value .= await $task }
        return $value;
    };
    is(run($root->()), 'k' x 240, 'bounded submission queues provide backpressure instead of rejecting excess tasks');
    is(XPerl::Async::IO::Worker::_debug_state()->{outstanding}, 0, 'collected results release every request credit');
    is(XPerl::Async::IO::Worker::_debug_state()->{bytes}, 0, 'collected results release their buffer budget');
}

{
    my ($r, $w, $block) = barrier();
    open my $input, '<:raw', $file or die $!;
    my @ids;
    for (1..2) {
        my $id = XPerl::Async::IO::Worker::_submit_fd(1, fileno($input), 0, 64 * 1024 * 1024);
        if (defined $id) { push @ids, $id }
    }
    is(scalar @ids, 1, 'the byte budget includes active and queued work');
    XPerl::Async::IO::Worker::_cancel($_) for @ids;
    syswrite($w, 'x');
    my $rows = drain_raw(1 + @ids);
    my ($cancelled) = grep { $_->[0] == $ids[0] } @$rows;
    ok($cancelled->[3] && !defined $cancelled->[4], 'cancelled read buffers are not copied back into Perl');
}

{
    sysopen my $append, $file, O_WRONLY | O_APPEND or die $!;
    my $id = XPerl::Async::IO::Worker::_submit_fd(2, fileno($append), 0, 1, 'x') // die $!;
    my $rows = drain_raw(1);
    ok($rows->[0][2], 'positional writes reject append-mode descriptors');
    is(read_sync($file), 'kept', 'append-mode rejection leaves the file intact');
}

SKIP: {
    skip 'requires ithreads', 3 unless $Config::Config{useithreads};
    skip 'requires threads extension', 3 unless eval { require threads; 1 };
    my @workers = map {
        threads->create(sub { run(XPerl::Async::IO::Disk->read_file($file)) })
    } 1..2;
    is($workers[0]->join, 'kept', 'a child interpreter completes its own disk request');
    is($workers[1]->join, 'kept', 'a concurrent child owns an independent service');
    is(run(XPerl::Async::IO::Disk->read_file($file)), 'kept', 'the parent service remains usable');
}

SKIP: {
    skip 'requires ithreads', 2 unless $Config::Config{useithreads};
    skip 'requires threads extension', 2 unless eval { require threads; 1 };
    fresh_perl_is(<<'CHILD', '0:owned', {}, 'clone hooks cannot collect the parent interpreter results');
use async;
use XPerl::Async::IO;
use XPerl::Async::IO::Worker;
use threads ();
no warnings 'experimental::builtin';
our $stolen = 0;
sub CloneObserver::CLONE {
    my $rows = XPerl::Async::IO::Worker::_take();
    $stolen = defined $rows ? scalar @$rows : 0;
}
open my $input, '<:raw', 'op/async_disk.t' or die $!;
my $id = XPerl::Async::IO::Worker::_submit_fd(1, fileno($input), 0, 3) // die $!;
open my $notice, '<&', XPerl::Async::IO::Worker::_notification_fd() or die $!;
run(XPerl::Async::IO->_readable($notice, 2));
my $seen = threads->create(sub { $stolen })->join;
my $rows = XPerl::Async::IO::Worker::_take();
print $seen, ':', @$rows == 1 && $rows->[0][0] == $id ? 'owned' : 'missing';
CHILD

    fresh_perl_is(<<'CHILD', 'left:released', {}, 'interpreter destruction does not join an active native syscall');
use XPerl::Async::IO::Worker;
use threads ();
use Time::HiRes ();
alarm 10;
pipe(my $reader, my $writer) or die $!;
my $child = threads->create(sub {
    my $id = XPerl::Async::IO::Worker::_submit_fd(10, fileno($reader), 0, 1) // die $!;
    my $end = Time::HiRes::time() + 3;
    while (XPerl::Async::IO::Worker::_debug_state()->{active} != $id) {
        die 'worker did not start' if Time::HiRes::time() > $end;
        Time::HiRes::sleep(.001);
    }
    return 'left';
});
my $value = $child->join;
# The native thread is still inside read after its Perl interpreter is gone.
# Releasing it must only touch the C allocations that survived that owner.
syswrite($writer, 'x');
Time::HiRes::sleep(.01);
print $value, ':released';
alarm 0;
CHILD
}

SKIP: {
    skip 'requires /proc descriptor listing', 1 unless -d "/proc/$$/fd";
    my @before = glob "/proc/$$/fd/*";
    for (1..20) {
        run(XPerl::Async::IO::Disk->read_file($file));
        task_error(XPerl::Async::IO::Disk->read_file($file, 1));
    }
    my @after = glob "/proc/$$/fd/*";
    is(scalar @after, scalar @before, 'success and failure both close the worker-owned file descriptors');
}

for my $failure (0, 1, 2) {
    my $finish = \&XPerl::Task::_finish;
    my $now = \&XPerl::Task::_now;
    my $submit = \&XPerl::Async::IO::Worker::_submit_path;
    my ($middle, $handed_off, $clock_offset) = (undef, 0, 0);
    no warnings 'redefine';
    local *XPerl::Async::IO::Worker::_submit_path = sub {
        if ($failure == 2 && $handed_off == 1) {
            $handed_off = 2;
            $! = Errno::ENOMEM();
            return undef;
        }
        return $submit->(@_);
    };
    local *XPerl::Task::_now = sub { $now->() + $clock_offset };
    local *XPerl::Task::_finish = sub {
        my ($task, $state, $value) = @_;
        $finish->(@_);
        # Capacity futures complete without a result. Intercept the first
        # wakeup before its producer can submit another native request.
        if (!$handed_off && $state == 2 && XPerl::Task::_get_external($task) && !defined $value) {
            $handed_off = 1;
            if ($failure == 1) { $clock_offset = 20 }
            elsif ($failure == 0) { $middle->cancel }
        }
    };
    my $handoff = async sub () {
        # Two reservations cannot fit in the native byte budget. The final
        # completion wakes B, which must pass its retry to C if it stops.
        my $first = XPerl::Async::IO::Disk->read_at($file, 0, 64 * 1024 * 1024);
        $middle = XPerl::Async::IO::Disk->read_at($file, 0, 64 * 1024 * 1024, $failure == 1 ? 10 : undef);
        my $last = XPerl::Async::IO::Disk->read_at($file, 0, 64 * 1024 * 1024);
        XPerl::Task::_enqueue($_) for ($first, $middle, $last);
        await $first;
        eval { await $middle };
        return await $last;
    };
    my $description = ('cancellation', 'expiry', 'submission failure')[$failure];
    is(run($handoff->()), 'kept', "$description of a woken producer passes its retry to the next waiter");
    ok($handed_off, "$description occurs after capacity becomes available");
}

{
    my $path = "$directory/listing";
    mkdir $path or die $!;
    ok(eq_array(run(XPerl::Async::IO::Disk->read_dir($path, 0, 0)), []),
        'zero limits accept an empty directory without dot entries');
    my @names = ('a', 'long name', "line\nbreak", "byte\xf0\x9f\x98\x80");
    write_sync("$path/$_", '') for @names;
    my $bytes = 0;
    $bytes += length($_) + 1 for @names;
    my $listing = run(XPerl::Async::IO::Disk->read_dir($path, scalar @names, $bytes));
    ok(eq_array([sort @$listing], [sort @names]),
        'directory entries preserve byte names and fit exact entry and byte limits');
    ok(!(grep { utf8::is_utf8($_) } @$listing),
        'directory results do not decode or tag filenames as Unicode');

    for my $limits ([0, $bytes], [@names - 1, $bytes], [scalar @names, $bytes - 1]) {
        my $error = task_error(XPerl::Async::IO::Disk->read_dir($path, @$limits));
        isa_ok($error, 'XPerl::Exception');
        my $details = XPerl::Async::IO::_details($error);
        is($details->{operation}, 'read_dir', 'directory limit failures name the operation');
        is($details->{errno}, Errno::EFBIG(), 'directory limits fail without a partial listing');
    }
    for my $bad ("$path/missing", "$path/a") {
        my $error = task_error(XPerl::Async::IO::Disk->read_dir($bad));
        ok(XPerl::Async::IO::_details($error)->{errno}, 'invalid directory paths retain the system error');
    }
    for my $arguments (['relative'], [$path, 65537], [$path, -1],
            [$path, 1, 65 * 1024 * 1024], [$path, 1, -1]) {
        my $ok = eval { XPerl::Async::IO::Disk->read_dir(@$arguments); 1 };
        ok(!$ok, 'invalid directory requests are rejected before submission');
    }
    my $source = $path;
    my $captured = XPerl::Async::IO::Disk->read_dir($source);
    $source = "$path/missing";
    ok(eq_array([sort @{run($captured)}], [sort @names]),
        'directory tasks capture their pathname before execution');
    my $expired = XPerl::Async::IO::Disk->read_dir($path, 4096, 1024, .001);
    Time::HiRes::sleep(.01);
    like('' . task_error($expired), qr/timed out/,
        'directory deadlines include time before task execution');

    {
        my ($r, $w, $block) = barrier();
        my $id = XPerl::Async::IO::Worker::_submit_path(13, $path, 4096, 1024, undef, 0, .005)
            // die $!;
        Time::HiRes::sleep(.02);
        syswrite($w, 'x');
        my ($row) = grep { $_->[0] == $id } @{drain_raw(2)};
        is($row->[2], Errno::ETIMEDOUT(),
            'native directory deadlines expire in the worker queue');
        ok(!defined $row->[4], 'expired directory work publishes no listing');
    }
    {
        my ($r, $w, $block) = barrier();
        my $root = async sub () {
            my $task = XPerl::Async::IO::Disk->read_dir($path);
            await XPerl::Task->delay(0);
            $task->cancel;
            syswrite($w, 'x');
            return await XPerl::Async::IO::Disk->read_dir($path);
        };
        ok(eq_array([sort @{run($root->())}], [sort @names]),
            'cancelling queued enumeration leaves the worker available to a replacement');
    }
    {
        my ($r, $w, $block) = barrier();
        my $task = XPerl::Async::IO::Disk->read_dir($path, 4096, 1024, .005);
        like('' . task_error($task), qr/timed out/,
            'directory timeout finishes its task before physical worker completion');
        syswrite($w, 'x');
        ok(eq_array([sort @{run(XPerl::Async::IO::Disk->read_dir($path))}], [sort @names]),
            'a later run collects abandoned directory completions');
    }
    SKIP: {
        skip 'requires /proc descriptor listing', 1 unless -d "/proc/$$/fd";
        my @before = glob "/proc/$$/fd/*";
        for (1..20) {
            run(XPerl::Async::IO::Disk->read_dir($path));
            task_error(XPerl::Async::IO::Disk->read_dir($path, 1));
        }
        my @after = glob "/proc/$$/fd/*";
        is(scalar @after, scalar @before,
            'directory success and limit failure both close their native handles');
    }
    is(XPerl::Async::IO::Worker::_debug_state()->{outstanding}, 0,
        'directory completions release their native request reservations');
    is(XPerl::Async::IO::Worker::_debug_state()->{bytes}, 0,
        'directory completions release their native byte reservations');
}

alarm 0;
done_testing();
