#!./perl

# XPerl::Async::IO on handles opened on a scalar. They never wait, so each
# operation completes at once with the result the matching builtin gives.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension($_) for qw(IO Encode PerlIO/encoding PerlIO/scalar);
}
use v5.40;
use async;
use XPerl::Async::IO;
use Fcntl qw(SEEK_SET SEEK_END);
no warnings 'experimental::builtin';

my $io = 'XPerl::Async::IO';

# Argument and handle checks throw at the call; IO failures reject the task.
sub fails_with ($code, $call) {
    return !eval { run($call->()); 1 } && ${^ERROR_OBJ}->has_diagnostic($code);
}

{
    my $text = "one\ntwo\n\nthree\n\nfour";
    open my $in, '<', \$text or die $!;
    my $task = $io->read($in, 3);
    ok($task->completed, 'an in-memory read completes without running the driver');
    is(run($task), 'one', 'read returns the requested bytes');
    is(run($io->getc($in)), "\n", 'getc returns one character');
    is(run($io->readline($in)), "two\n", 'readline uses the separator');
    is($., 1, 'readline counts input lines');
    is(run($io->tell($in)), 8, 'tell reports the position');
    {
        local $/ = '';
        is(run($io->readline($in)), "three\n\n", 'an empty separator selects paragraph mode');
    }
    {
        local $/ = \2;
        is(run($io->readline($in)), 'fo', 'a scalar reference reads a fixed record');
    }
    ok(!run($io->eof($in)), 'eof is false while input remains');
    is(run($io->slurp($in)), 'ur', 'slurp returns the rest');
    ok(run($io->eof($in)), 'eof is true at the end');
    is(run($io->read($in, 5)), '', 'read returns an empty string at EOF');
    is(run($io->getc($in)), undef, 'getc returns undef at EOF');
    is(run($io->readline($in)), undef, 'readline returns undef at EOF');
    ok(run($io->seek($in, 4, SEEK_SET)), 'seek moves the position');
    is(run($io->readline($in)), "two\n", 'reads resume at the new position');
    is($io->fileno($in), -1, 'fileno follows the builtin');
    ok(run($io->close($in)), 'close succeeds');
}

{
    my $bytes = '';
    open my $out, '>', \$bytes or die $!;
    is(run($io->write($out, 'ab')), 2, 'write returns the accepted length');
    is(run($io->write_all($out, 'cd')), 2, 'write_all returns the length');
    is(run($io->write_bytes($out, 'ef')), 2, 'byte writes work on binary handles');
    {
        local ($,, $\) = ('-', "!\n");
        ok(run($io->print($out, ['g', 'h'])), 'print returns true');
    }
    ok(run($io->say($out, ['i'])), 'say returns true');
    ok(run($io->printf($out, '%03d', [7])), 'printf returns true');
    is(run($io->flush($out)), undef, 'flush has nothing to drain');
    is(run($io->finish($out)), undef, 'finish has nothing to finalize');
    is($bytes, "abcdefg-h!\ni\n007", 'output honours the print separators');
    ok(fails_with('ERROR_ASYNC_IO_FAILURE', sub { $io->write($out, "\x{100}") }),
        'a binary handle rejects characters');
    ok($io->close_now($out), 'close_now closes at once');
}

{
    my $encoded = "caf\xc3\xa9\n";
    open my $in, '<:encoding(UTF-8)', \$encoded or die $!;
    is(run($io->readline($in)), "caf\x{e9}\n", 'text handles decode');
    ok(fails_with('ERROR_ASYNC_IO_FAILURE', sub { $io->read_bytes($in, 1) }),
        'byte reads need a binary handle');
    my $output = '';
    open my $out, '>:encoding(UTF-8)', \$output or die $!;
    is(run($io->write_all($out, "\x{263a}")), 1, 'text writes count characters');
    CORE::close($out);
    is($output, "\xe2\x98\xba", 'text writes encode');
    my $binary = "x";
    open my $raw, '<', \$binary or die $!;
    ok(run($io->binmode($raw, ':encoding(UTF-8)')), 'binmode applies layers');
}

{
    my $text = 'abc';
    open my $in, '<', \$text or die $!;
    my $consumer = async sub ($handle) {
        my $first = await $io->read($handle, 1);
        my $rest = await $io->slurp($handle);
        return "$first|$rest";
    };
    is(run($consumer->($in)), 'a|bc', 'async code can await in-memory handles');
    ok(fails_with('ERROR_ASYNC_IO_FAILURE', sub { $io->accept($in) }),
        'operations without an in-memory form are rejected');
    like(${^ERROR_OBJ}, qr/in-memory handles/, 'the rejection names in-memory handles');
}

done_testing();
