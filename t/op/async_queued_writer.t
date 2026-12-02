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

use xperl;
use builtin qw(weaken);
use XPerl::Async::IO ();
use XPerl::Async::IO::QueuedWriter;

$SIG{ALRM} = sub { die "queued writer test timed out\n" };
alarm 30;

sub pipe_pair () {
    pipe(my $input, my $output) or die $!;
    return ($input, $output);
}

{
    my ($input, $output) = pipe_pair();
    my $caught;
    try { XPerl::Async::IO::QueuedWriter->new($output) }
    catch ($cause, $exception) { $caught = $exception }
    ok($caught->has_diagnostic('ERROR_ASYNC_WRITER_CONTEXT'),
        'creating a queued writer requires an active run');
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    my $expected = join '', map { "message $_\n" } 1 .. 200;
    my $main = async sub () {
        my $writer = XPerl::Async::IO::QueuedWriter->new($output,
            capacity => 2, max_buffer_bytes => 32);
        my $consumer = async sub () {
            my $received = '';
            while (length($received) < length($expected)) {
                $received .= await XPerl::Async::IO->read($input, 31);
            }
            return $received;
        };
        my $reading = $consumer->();
        for my $number (1 .. 200) {
            die 'unexpected closed queue' unless await $writer->enqueue("message $number\n");
        }
        is(await $writer->finish, length($expected),
            'finish waits for all admitted bytes to reach the transport');
        is(await $reading, $expected, 'concurrent output preserves queued byte order');
        ok(defined fileno($output), 'normal completion leaves the borrowed stream open');
        ok(!await $writer->enqueue('late'), 'finish closes further queue admission');
    };
    run($main->());
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    my $main = async sub () {
        my $writer = XPerl::Async::IO::QueuedWriter->new($output);
        my $caught;
        try { XPerl::Async::IO::QueuedWriter->new($output) }
        catch ($cause, $exception) { $caught = $exception }
        ok($caught->has_diagnostic('ERROR_ASYNC_WRITER_IN_USE'),
            'a stream cannot have overlapping queued writers');
        await $writer->enqueue('abc');
        my $withdrawn = $writer->finish;
        my $survivor = $writer->finish;
        $withdrawn->cancel;
        is(await $survivor, 3, 'withdrawing one finish observer preserves another');
        ok($withdrawn->failed, 'the withdrawn finish observer remains cancelled');
        my $next = XPerl::Async::IO::QueuedWriter->new($output);
        await $next->enqueue('def');
        is(await $next->finish, 3, 'a completed writer releases the stream');
    };
    run($main->());
    my $bytes = '';
    is(sysread($input, $bytes, 6), 6, 'all admitted bytes are available after finishing');
    is($bytes, 'abcdef', 'writer reuse does not interleave output');
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    my $main = async sub () {
        my $writer = XPerl::Async::IO::QueuedWriter->new($output);
        close $output;
        await $writer->enqueue('unwritable');
        my $failure;
        try { await $writer->finish }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
            'finish propagates the original transport diagnostic');
        ok($failure->has_diagnostic('NOTE_ASYNC_IO_OPERATION',
            operation => 'queued write', transferred => 0),
            'queued failure context records progress before the failing item');
        my $next_failure;
        try { $writer->enqueue('later') }
        catch ($cause, $exception) { $next_failure = $exception }
        ok($next_failure && $next_failure->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
            'later enqueue calls report the failed transport');
    };
    run($main->());
    close $input;
}

{
    my ($input, $output) = pipe_pair();
    my $main = async sub () {
        my $writer = XPerl::Async::IO::QueuedWriter->new($output,
            capacity => 1, max_buffer_bytes => 65536);
        await $writer->enqueue('x' x 65536);
        cede;
        $writer->cancel;
        my $failure;
        try { await $writer->finish }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'explicit writer cancellation fails its finish result');
        ok(defined fileno($output), 'cancelling raw output leaves the borrowed handle open');
        my $replacement = XPerl::Async::IO::QueuedWriter->new($output);
        $replacement->cancel;
        ok(1, 'cancellation releases the logical writer claim');
    };
    run($main->());
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    my $weak;
    my $main = async sub () {
        my $writer = XPerl::Async::IO::QueuedWriter->new($output);
        $weak = $writer;
        weaken($weak);
        await $writer->finish;
    };
    run($main->());
    ok(!defined $weak, 'a completed worker does not retain its writer');
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    my $original = \&XPerl::Async::IO::write_all_bytes;
    my ($owned_write, $injected);
    no warnings 'redefine';
    local *XPerl::Async::IO::write_all_bytes = sub (@args) {
        my $task = $original->(@args);
        unless ($injected++) {
            $owned_write = $task;
            die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
        }
        return $task;
    };
    my $main = async sub () {
        my $writer = XPerl::Async::IO::QueuedWriter->new($output);
        my $failure;
        await $writer->enqueue('must not escape');
        try { await $writer->finish }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'a factory interruption remains the writer failure');
        ok($owned_write && $owned_write->failed,
            'the writer retires an I/O task even when its factory throws before returning');
        await XPerl::Async::IO->write_all($output, 'kept');
        is(await XPerl::Async::IO->read($input, 4), 'kept',
            'an interrupted factory cannot leave a later orphaned write');
    };
    run($main->());
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    my $original = \&XPerl::Async::IO::QueuedWriter::_cleanup;
    my $injected;
    no warnings 'redefine';
    local *XPerl::Async::IO::QueuedWriter::_cleanup = sub (@args) {
        die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED') unless $injected++;
        return $original->(@args);
    };
    my $main = async sub () {
        my $writer = XPerl::Async::IO::QueuedWriter->new($output);
        my $failure;
        try { await $writer->finish }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'an interrupted cleanup reports its failure');
        my $replacement = XPerl::Async::IO::QueuedWriter->new($output);
        is(await $replacement->finish, 0,
            'the backup cleanup releases the logical stream claim');
    };
    run($main->());
    close $input;
    close $output;
}

alarm 0;
done_testing();
