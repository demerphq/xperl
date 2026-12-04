#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('IO');
    skip_all('requires POSIX socketpair') if $^O eq 'MSWin32' || !$Config::Config{d_sockpair};

    # XPerl::Async::IO picks its handle-state accessors when it loads. Hide
    # the worker extension first, so the module uses the accessors it keeps
    # for builds without the extension.
    unshift @INC, sub {
        die "hidden for this test\n" if $_[1] eq 'XPerl/Async/IO/Worker.pm';
        return;
    };
}
use v5.40;
use async;
use XPerl::Async::IO;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use Scalar::Util qw(reftype);
no warnings qw(experimental::builtin redefine);
alarm 60;

# The libuv backend needs the worker extension too. A build without the
# worker selects the Poll backend, so use that here as well.
*XPerl::Task::_native_backend = sub () { undef };

ok(!XPerl::Async::IO::_perlio_available(), 'the worker extension is hidden');
ok(!$INC{'XPerl/Async/IO/Worker.pm'}, '... and not loaded');

sub pair () {
    socketpair(my $left, my $right, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    return ($left, $right);
}

async sub read_exactly ($handle, $length) {
    my $buffer = '';
    while (length $buffer < $length) {
        my $got = await XPerl::Async::IO->read_bytes($handle, $length - length $buffer);
        last unless defined $got && length $got;
        $buffer .= $got;
    }
    return $buffer;
}

# Raw byte operations work without the extension, and their handle state
# is a plain hash.
{
    my ($left, $right) = pair();
    my $got = run((async sub () {
        my $reader = read_exactly($right, 6);
        await XPerl::Async::IO->write_all_bytes($left, "hello\n");
        return await $reader;
    })->());
    is($got, "hello\n", 'bytes written are read back');

    my $state = XPerl::Async::IO::_state($right, Socket::SOCK_STREAM(), undef);
    is(reftype($state), 'HASH', 'the handle state keeps its fields in a hash');
    ok(!$state->reader && !$state->writer, 'finished operations release their claims');
}

# Only one reader at a time. A finished or cancelled reader releases its
# claim for the next one.
{
    my ($left, $right) = pair();
    my ($second, $after_cancel, $after_finish) = @{ run((async sub () {
        my $first = XPerl::Async::IO->read_bytes($right, 4);
        await XPerl::Task->delay(0);
        my $second = eval { await XPerl::Async::IO->read_bytes($right, 4); 1 }
            ? undef : ${^ERROR_OBJ};
        $first->cancel;
        await XPerl::Task->delay(0);

        my $reader = XPerl::Async::IO->read_bytes($right, 4);
        await XPerl::Async::IO->write_all_bytes($left, 'abcd');
        my $after_cancel = await $reader;
        await XPerl::Async::IO->write_all_bytes($left, 'efgh');
        return [$second, $after_cancel, await XPerl::Async::IO->read_bytes($right, 4)];
    })->()) };
    ok($second && $second->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
        'a second reader is refused while the first waits');
    like($second // '', qr/Another reader operation is active/, '... naming the active reader');
    is($after_cancel, 'abcd', 'a cancelled reader releases its claim');
    is($after_finish, 'efgh', 'a finished reader releases its claim');
}

# Operations through PerlIO buffers need the extension, and say so.
{
    my ($left, $right) = pair();
    for my $call (
        [readline => sub { XPerl::Async::IO->readline($right) }],
        [close => sub { XPerl::Async::IO->close($right) }],
    ) {
        my ($name, $code) = @$call;
        my $failure = eval { $code->(); 1 } ? undef : ${^ERROR_OBJ};
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
            "$name without the extension fails with an IO diagnostic");
        like($failure // '', qr/Nonblocking PerlIO support is unavailable/,
            "... saying that PerlIO support is unavailable");
    }
}

# Without the extension, read takes the raw path on a byte handle and
# refuses a handle whose layers would transform the data.
{
    my ($left, $right) = pair();
    my $got = run((async sub () {
        await XPerl::Async::IO->write_all_bytes($left, 'wxyz');
        return await XPerl::Async::IO->read($right, 4);
    })->());
    is($got, 'wxyz', 'read on a byte handle reads raw bytes');

    binmode($right, ':encoding(UTF-8)') or die $!;
    my $failure = eval { run(XPerl::Async::IO->read($right, 4)); 1 } ? undef : ${^ERROR_OBJ};
    ok($failure && $failure->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
        'read on a text handle fails with an IO diagnostic');
    like($failure // '', qr/Use a byte-oriented handle/, '... asking for a byte-oriented handle');
}

done_testing();
