#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('XPerl/Async/IO/UV');
    skip_all_without_dynamic_extension('XPerl/Async/IO/Worker');
    require XPerl::Task;
    skip_all('native completion backend unavailable') unless XPerl::Task::_native_backend();
}
use v5.40;
use async;
use IO::Socket::IP;
use Socket qw(SOCK_STREAM SOL_SOCKET SO_SNDBUF SO_LINGER);
use Time::HiRes ();
no warnings qw(experimental::builtin);
require XPerl::Task::Backend::Libuv;
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
alarm 60;

# Edge cases of native socket streams. On Windows these streams poll for
# readiness and transfer data themselves, so their wakeups and teardown
# need the checks that libuv's own streams get from its tests.

sub tcp_pair () {
    my $listener = IO::Socket::IP->new(LocalHost => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1, Type => SOCK_STREAM) or die "listen: $!";
    my $client = IO::Socket::IP->new(PeerHost => '127.0.0.1',
        PeerPort => $listener->sockport, Type => SOCK_STREAM) or die "connect: $!";
    my $server = $listener->accept or die "accept: $!";
    setsockopt($server, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    return ($client, $server);
}

my $payload = 'P' x (16 * 1024 * 1024 - 1);

# A write blocked on a peer that stopped reading must fail when the peer
# resets the connection, rather than wait for its deadline.
{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $root = async sub () {
        my $write = XPerl::Task::Backend::Libuv::write_task($stream, $payload, 20);
        await XPerl::Task->delay(0.1);
        ok(!$write->completed && !$write->failed, 'the write blocks while the peer does not read');
        # A zero linger time makes close send a reset.
        setsockopt($peer, SOL_SOCKET, SO_LINGER, pack('ii', 1, 0)) or die $!;
        close $peer or die $!;
        my $start = Time::HiRes::time();
        my $ok = eval { await $write; 1 };
        return [$ok, ${^ERROR_OBJ}, Time::HiRes::time() - $start];
    };
    my ($ok, $error, $seconds) = @{run($root->())};
    ok(!$ok && builtin::blessed($error) && $error->has_diagnostic('ERROR_ASYNC_IO_LIBUV',
        operation => 'write'), 'a reset fails the blocked write with a native error');
    ok($seconds < 10, 'the reset wakes the write before its deadline')
        or diag("the write ended after $seconds seconds");
    undef $stream;
    XPerl::Async::IO::UV::_reset();
}

# Unread input must not keep waking a blocked write.
{
    my ($peer, $handle) = tcp_pair();
    syswrite($peer, 'unread') == 6 or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $root = async sub () {
        my $write = XPerl::Task::Backend::Libuv::write_task($stream, $payload, 20);
        my @before = times;
        await XPerl::Task->delay(0.5);
        my @after = times;
        $write->cancel;
        return ($after[0] + $after[1]) - ($before[0] + $before[1]);
    };
    my $cpu = run($root->());
    ok($cpu < 0.25, 'a write blocked beside unread input waits without spinning')
        or diag("the wait used $cpu CPU seconds");
    undef $stream;
    XPerl::Async::IO::UV::_reset();
}

# Withdrawing a write after its stream starts closing must still find an
# exact count after one pump.
{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $now = 100;
    no warnings 'redefine';
    local *XPerl::Task::_now = sub () { $now };
    my $root = async sub () {
        my $write = XPerl::Task::Backend::Libuv::timeout_write_task($stream, $payload, 1);
        await XPerl::Task->delay(0);
        XPerl::Task::Backend::Libuv::close_stream($stream);
        $now = 200;
        my $ok = eval { await $write; 1 };
        return [$ok, ${^ERROR_OBJ}];
    };
    my ($ok, $error) = @{run($root->())};
    ok(!$ok && builtin::blessed($error)
        && !$error->has_diagnostic('ERROR_ASYNC_IO_FAILURE', progress_known => 0),
        'a write withdrawn while its stream closes has a known result');
    ok($error->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT')
        || $error->has_diagnostic('ERROR_ASYNC_IO_LIBUV', uv_name => 'ECANCELED'),
        'the closing write reports its timeout or the close');
    undef $stream;
    XPerl::Async::IO::UV::_reset();
}

alarm 0;
done_testing;
