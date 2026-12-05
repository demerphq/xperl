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
use Socket qw(SOCK_STREAM);
no warnings qw(experimental::builtin);
require XPerl::Task::Backend::Libuv;
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
alarm 60;

# Native reads that start before their input arrives must wait for it.
# The other native read tests mostly write first, so a read that never
# completes after waiting would show up there only as a hang.

sub tcp_pair () {
    my $listener = IO::Socket::IP->new(LocalHost => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1, Type => SOCK_STREAM) or die "listen: $!";
    my $client = IO::Socket::IP->new(PeerHost => '127.0.0.1',
        PeerPort => $listener->sockport, Type => SOCK_STREAM) or die "connect: $!";
    my $server = $listener->accept or die "accept: $!";
    return ($client, $server);
}

sub write_later ($peer, $bytes) {
    return (async sub () {
        await XPerl::Task->delay(0.1);
        syswrite($peer, $bytes) == length $bytes or die $!;
        return;
    })->();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $root = async sub () {
        my $writer = write_later($peer, 'later');
        my $read = await XPerl::Task::Backend::Libuv::read_task($stream, 5);
        await $writer;
        return $read;
    };
    is(run($root->()), 'later', 'a TCP read waits for input that arrives later');
    undef $stream;
    XPerl::Async::IO::UV::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $root = async sub () {
        my $writer = (async sub () {
            await XPerl::Task->delay(0.1);
            close $peer or die $!;
            return;
        })->();
        my $read = await XPerl::Task::Backend::Libuv::read_task($stream, 5);
        await $writer;
        return $read;
    };
    is(run($root->()), '', 'a waiting TCP read observes a later EOF');
    undef $stream;
    XPerl::Async::IO::UV::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $root = async sub () {
        my $read = XPerl::Task::Backend::Libuv::read_task($stream, 5);
        await XPerl::Task->delay(0.05);
        $read->cancel;
        syswrite($peer, 'after') == 5 or die $!;
        return await XPerl::Task::Backend::Libuv::read_task($stream, 5);
    };
    is(run($root->()), 'after', 'a successor reads input that arrives after a waiting read is cancelled');
    undef $stream;
    XPerl::Async::IO::UV::_reset();
}

{
    my ($peer, $handle) = tcp_pair();
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    my $root = async sub () {
        my $read = XPerl::Task::Backend::Libuv::read_task($stream, 5);
        await XPerl::Task->delay(0.05);
        $read->cancel;
        return 1;
    };
    run($root->());
    undef $stream;
    XPerl::Async::IO::UV::_reset();
    pass('reset closes a stream whose cancelled read was waiting for input');
    syswrite($peer, 'x') == 1 or die $!;
    sysread($handle, my $byte, 1) == 1 or die $!;
    is($byte, 'x', 'the original socket still reads after the native stream closes');
}

alarm 0;
done_testing;
