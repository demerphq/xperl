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
use Socket qw(AF_UNIX SOCK_STREAM SOCK_DGRAM PF_UNSPEC SHUT_WR);
use IO::Socket::UNIX;
use File::Temp qw(tempdir);
use Errno qw(EPROTOTYPE);
no warnings 'experimental::builtin';

require XPerl::Task::Backend::Libuv;
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
alarm 30;

sub local_pair ($named) {
    if (!$named) {
        socketpair(my $handle, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
        return ($handle, $peer);
    }
    my $directory = tempdir('uv-local-XXXXXX', DIR => '.', CLEANUP => 1);
    my $path = "$directory/socket";
    my $listener = IO::Socket::UNIX->new(Type => SOCK_STREAM, Local => $path, Listen => 1) or die $!;
    my $peer = IO::Socket::UNIX->new(Type => SOCK_STREAM, Peer => $path) or die $!;
    my $handle = $listener->accept or die $!;
    return ($handle, $peer);
}

# Perl's Windows socketpair returns a loopback TCP pair. Native adoption on
# Windows does not accept real Unix-domain sockets.
for my $named (0, $^O eq 'MSWin32' ? () : 1) {
    my ($handle, $peer) = local_pair($named);
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
    close $handle or die $!;
    syswrite($peer, 'hello') == 5 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 3)), 'hel',
        'an owned local stream reads after the original handle closes');
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 3)), 'lo',
        'a later read preserves the local stream suffix');
    syswrite($peer, 'inbound') == 7 or die $!;
    my $root = async sub () {
        my $read = XPerl::Task::Backend::Libuv::read_task($stream, 7);
        my $write = XPerl::Task::Backend::Libuv::write_task($stream, 'outbound');
        return [await $read, await $write];
    };
    my $result = run($root->());
    is($result->[0], 'inbound', 'local read and write operations coexist');
    is($result->[1], 8, 'local write reports its completed byte count');
    sysread($peer, my $reply, 8) == 8 or die $!;
    is($reply, 'outbound', 'the peer receives the completed local write');
    shutdown($peer, SHUT_WR) or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1)), '',
        'peer half-close produces input EOF');
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1)), '',
        'input EOF remains visible in a later run');
    is(run(XPerl::Task::Backend::Libuv::write_task($stream, 'reply')), 5,
        'a local stream can write after input EOF');
    sysread($peer, $reply, 5) == 5 or die $!;
    is($reply, 'reply', 'half-close preserves the reverse direction');
    undef $stream;
    XPerl::Async::IO::UV::_reset();
}

SKIP: {
    skip(q{Windows has no datagram socketpair}, 2) if $^O eq q{MSWin32};
    socketpair(my $handle, my $peer, AF_UNIX, SOCK_DGRAM, PF_UNSPEC) or die $!;
    my $ok = eval { XPerl::Task::Backend::Libuv::adopt_duplicate($handle); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && builtin::blessed($error)
        && $error->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE', operation => 'adopt',
            errno => EPROTOTYPE, progress_known => 1, transferred => 0),
        'datagram adoption fails through the structured exception framework');
    syswrite($peer, 'x') == 1 or die $!;
    sysread($handle, my $byte, 1) == 1 or die $!;
    is($byte, 'x', 'rejected adoption leaves the original datagram socket usable');
    XPerl::Async::IO::UV::_reset();
}

alarm 0;
done_testing;
