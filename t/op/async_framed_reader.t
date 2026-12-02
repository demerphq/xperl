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
use XPerl::Async::IO ();
use XPerl::Async::IO::BufferedReader;
use XPerl::Exception ();
no warnings qw(experimental::builtin experimental::defer);

sub pipe_pair () {
    pipe(my $reader, my $writer) or die $!;
    return ($reader, $writer);
}

sub caught ($code) {
    my $failure;
    try { $code->() }
    catch ($cause, $exception) { $failure = $exception }
    return $failure;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, "head\r\nbodytail") == 14 or die $!;
    close $output;
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 64);

    my $root = async sub () {
        my $header = await $reader->read_until("\r\n");
        my $body = await $reader->read_exactly(4);
        my $tail = await $reader->read_until("\n");
        is($header, "head\r\n", 'delimiter reads include their delimiter');
        is($body, 'body', 'exact reads consume the requested byte count');
        is($tail, 'tail', 'EOF returns the remaining unterminated bytes');
        is(await $reader->read_until("\n"), '', 'EOF with no remaining bytes returns empty');
        return 1;
    };

    ok(run($root->()), 'delimiter and exact reads share retained surplus');
}

{
    my ($input, $output) = pipe_pair();
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 32);
    my $conflict = caught(sub {
        XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 32);
    });
    ok($conflict->has_diagnostic('ERROR_ASYNC_READER_OWNER'),
        'a stream has one buffered reader owner');

    my $root = async sub () {
        my $first = $reader->read_exactly(1);
        cede;
        my $second_failure;
        try { await $reader->read_until("\n") }
        catch ($cause, $exception) { $second_failure = $exception }
        ok($second_failure->has_diagnostic('ERROR_ASYNC_READER_ACTIVE'),
            'overlapping reads through one owner are rejected');
        my $third_failure;
        try { await $reader->read_exactly(1) }
        catch ($cause, $exception) { $third_failure = $exception }
        ok($third_failure->has_diagnostic('ERROR_ASYNC_READER_ACTIVE'),
            'rejecting a competing read preserves the original owner claim');
        $first->cancel;
        return 1;
    };

    ok(run($root->()), 'the reader lock clears after cancellation');
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, 'xy') == 2 or die $!;
    close $output;
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 16);
    my $failure = caught(sub { run($reader->read_exactly(3)) });
    ok($failure->has_diagnostic('ERROR_ASYNC_READER_EOF'),
        'exact reads fail when EOF arrives before the requested length');
    my $diagnostic = $failure->find_diagnostic('ERROR_ASYNC_READER_EOF');
    is($diagnostic->transferred, 2, 'the EOF diagnostic records retained input progress');
    is(run($reader->read_until("\n")), 'xy',
        'an incomplete exact read does not consume its partial bytes');
    close $input;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, 'ab') == 2 or die $!;
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 8);
    my $failure = caught(sub { run($reader->read_until("\n", 0.02)) });
    ok($failure && $failure->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'),
        'delimiter reads use one operation deadline');
    my ($progress) = grep { $_->{name} eq 'transferred' }
        @{$failure->find_diagnostic('NOTE_ASYNC_IO_OPERATION')->params};
    is($progress->{value}, 2,
        'timeout context includes bytes retained by the reader');

    syswrite($output, "\ncd") == 3 or die $!;
    is(run($reader->read_until("\n")), "ab\n",
        'a timeout preserves the delimiter prefix for a later read');
    is(run($reader->read_exactly(2)), 'cd', 'surplus remains available after retry');
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, 'a') == 1 or die $!;
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 8);

    my $root = async sub () {
        my $pending = $reader->read_exactly(2);
        my $cancel = async sub () {
            cede;
            $pending->cancel;
            syswrite($output, 'b') == 1 or die $!;
            return $pending->failed;
        };
        ok(await $cancel->(), 'cancelling an exact read releases its owned child read');
        is(await $reader->read_exactly(2), 'ab',
            'cancellation retains input already read into the buffer');
        return 1;
    };

    ok(run($root->()), 'a cancelled raw read can be retried');
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, 'abcde') == 5 or die $!;
    close $output;
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 4);
    my $failure = caught(sub { run($reader->read_until("\n")) });
    ok($failure->has_diagnostic('ERROR_ASYNC_IO_LIMIT'),
        'delimiter searches stop at their configured byte limit');
    my $limit = $failure->find_diagnostic('ERROR_ASYNC_IO_LIMIT');
    is($limit->operation, 'read_until', 'limit failure identifies the read operation');
    like($limit->message, qr/buffer_bytes limit 4 exceeded/,
        'limit failure identifies the configured bound');
    is($limit->transferred, 4, 'limit failure reports retained input progress');
    close $input;
}

{
    my ($input, $output) = pipe_pair();
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 8);
    my $failure = caught(sub { $reader->read_exactly(9) });
    ok($failure->has_diagnostic('ERROR_ASYNC_IO_LIMIT'),
        'an exact request larger than the buffer limit is rejected');
    my $wide_delimiter = chr 0x100;
    $failure = caught(sub { $reader->read_until($wide_delimiter) });
    ok($failure->has_diagnostic('ERROR_ASYNC_READER_DELIMITER'),
        'delimiter strings must fit the byte boundary');
    my $flagged_byte_delimiter = chr 0xe9;
    utf8::upgrade($flagged_byte_delimiter);
    my $task;
    $failure = caught(sub { $task = $reader->read_until($flagged_byte_delimiter) });
    ok(!$failure && $task,
        'representable delimiters use the same byte downgrade as raw I/O');
    $task->cancel;
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, pack('N', 5) . 'hello' . pack('N', 0)) == 13 or die $!;
    close $output;
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 16);
    is(run($reader->read_frame), 'hello', 'length-prefixed reads remove the network-order header');
    is(run($reader->read_frame), '', 'a zero-length frame is a real empty payload');
    is(run($reader->read_frame), undef, 'EOF between frames is distinct from an empty frame');
    is(run($reader->read_exactly(0)), '', 'zero-byte exact reads succeed after EOF');
    close $input;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, pack('N', 5) . 'ab') == 6 or die $!;
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 8);
    my $failure = caught(sub { run($reader->read_frame(0.02)) });
    ok($failure->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'),
        'one frame deadline covers its header and incomplete body');
    my $interleaved = caught(sub { run($reader->read_until("\n")) });
    ok($interleaved->has_diagnostic('ERROR_ASYNC_READER_FRAME_PENDING'),
        'other read methods cannot consume an unfinished frame body');
    syswrite($output, 'cde') == 3 or die $!;
    close $output;
    is(run($reader->read_frame), 'abcde', 'retry retains the parsed header and partial body');
    is(run($reader->read_frame), undef, 'retry leaves the next frame boundary intact');
    close $input;
}

{
    my ($input, $output) = pipe_pair();
    my $reader = XPerl::Async::IO::BufferedReader->new($input, max_buffer_bytes => 8);
    my $main = async sub () {
        my $producer = async sub () {
            my $header = pack('N', 5);
            await XPerl::Async::IO->write_all($output, substr($header, 0, 2));
            cede;
            await XPerl::Async::IO->write_all($output, substr($header, 2) . 'ab');
            cede;
            await XPerl::Async::IO->write_all($output, 'cde');
        };
        my $writing = $producer->();
        is(await $reader->read_frame, 'abcde', 'frame reads join split headers and bodies');
        await $writing;
    };
    run($main->());
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, pack('N', 9)) == 4 or die $!;
    my $reader = XPerl::Async::IO::BufferedReader->new($input,
        max_buffer_bytes => 8, max_frame_bytes => 4);
    my $failure = caught(sub { run($reader->read_frame) });
    ok($failure->has_diagnostic('ERROR_ASYNC_IO_LIMIT',
        resource => 'frame_bytes', limit => 4, requested => 9),
        'the frame limit rejects an oversized header before reading its body');
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, "\0\0") == 2 or die $!;
    close $output;
    my $reader = XPerl::Async::IO::BufferedReader->new($input);
    my $failure = caught(sub { run($reader->read_frame) });
    ok($failure->has_diagnostic('ERROR_ASYNC_READER_EOF',
        expected => 4, transferred => 2), 'a truncated frame header retains typed EOF progress');
    close $input;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, 'ab') == 2 or die $!;
    close $output;
    my $reader = XPerl::Async::IO::BufferedReader->new($input);
    my $original = \&XPerl::Async::IO::BufferedReader::_append_input;
    my $injected;
    no warnings 'redefine';
    local *XPerl::Async::IO::BufferedReader::_append_input = sub (@args) {
        $original->(@args);
        die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED') unless $injected++;
        return;
    };
    my $failure = caught(sub { run($reader->read_exactly(2)) });
    ok($failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
        'interruption after retaining input preserves the original failure');
    is(run($reader->read_exactly(2)), 'ab', 'retained input remains available after interruption');
    is(run($reader->read_until("\n")), '', 'retrying retention during cleanup does not duplicate bytes');
    close $input;
}

{
    my ($input, $output) = pipe_pair();
    syswrite($output, 'abc') == 3 or die $!;
    my $reader = XPerl::Async::IO::BufferedReader->new($input);
    my $original = \&XPerl::Async::IO::_read;
    my ($injected, $owned_read);
    no warnings 'redefine';
    local *XPerl::Async::IO::_read = sub (@args) {
        my $task = $original->(@args);
        unless ($injected++) {
            $owned_read = $task;
            die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
        }
        return $task;
    };
    my $main = async sub () {
        my $failure;
        try { await $reader->read_exactly(3) }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
            'an interrupted source factory preserves its failure');
        ok($owned_read && $owned_read->failed,
            'an interrupted factory cannot leave an owned raw read pending');
        is(await $reader->read_exactly(3), 'abc',
            'a later read in the same run keeps input from the interrupted factory');
    };
    run($main->());
    close $input;
    close $output;
}

{
    my ($input, $output) = pipe_pair();
    for my $options ([unknown => 1], [max_buffer_bytes => 0],
            [max_buffer_bytes => 4, max_frame_bytes => 8], ['max_frame_bytes']) {
        my $failure = caught(sub { XPerl::Async::IO::BufferedReader->new($input, @$options) });
        ok($failure->has_diagnostic('ERROR_ASYNC_READER_OPTION'),
            'invalid reader options have canonical typed diagnostics');
    }
    close $input;
    close $output;
}

done_testing();
