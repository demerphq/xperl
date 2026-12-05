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
use feature 'defer';
use XPerl::Task::Backend::Libuv;
use XPerl::Async::IO;
use IO::Socket::IP;
use IO::Select;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC SOL_SOCKET SO_SNDBUF);
use POSIX ();
use Errno qw(EPIPE);
no warnings qw(experimental::builtin experimental::defer redefine);
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
alarm 45;

sub endpoints ($kind) {
    if ($kind eq 'local') {
        socketpair(my $handle, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
        return ($handle, $peer);
    }
    my $listener = IO::Socket::IP->new(LocalHost => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1, Type => SOCK_STREAM) or die $!;
    my $handle = IO::Socket::IP->new(PeerHost => '127.0.0.1', PeerPort => $listener->sockport,
        Type => SOCK_STREAM) or die $!;
    return ($handle, $listener->accept // die $!);
}

for my $kind (qw(tcp local)) {
    {
        my ($handle, $peer) = endpoints($kind);
        my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
        my $root = async sub () {
            my $first = XPerl::Task::Backend::Libuv::shutdown_task($stream);
            my $second = XPerl::Task::Backend::Libuv::shutdown_task($stream);
            my $ok = eval { await $second; 1 };
            my $error = ${^ERROR_OBJ};
            ok(!$ok && $error->has_diagnostic('ERROR_ASYNC_IO_LIBUV',
                operation => 'shutdown', uv_name => 'EALREADY', transferred => 0),
                "$kind overlapping shutdown reports its reservation");
            is(await $first, 1, "$kind overlap leaves the first shutdown intact");
        };
        run($root->());
        my @ready = IO::Select->new($peer)->can_read(1);
        is(@ready ? sysread($peer, my $byte, 1) : -1, 0,
            "$kind the original overlapping shutdown produces EOF");
        undef $stream;
        XPerl::Async::IO::UV::_reset();
    }
    for my $case (qw(normal cancelled expired closed)) {
        my ($handle, $peer) = endpoints($kind);
        my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
        my $now = 100;
        local *XPerl::Task::_now = sub () { $now };
        my $shutdown;
        my $root = async sub () {
            $shutdown = XPerl::Task::Backend::Libuv::shutdown_task($stream, 1);
            if ($case eq 'cancelled') { $shutdown->cancel }
            elsif ($case eq 'expired') { $now = 102 }
            elsif ($case eq 'closed') { XPerl::Task::Backend::Libuv::close_stream($stream) }
            return await $shutdown;
        };
        my $result;
        my $ok = eval { $result = run($root->()); 1 };
        my $error = ${^ERROR_OBJ};
        if ($case eq 'normal') {
            ok($ok && $result == 1, "$kind outgoing shutdown completes successfully");
        }
        else {
            my $code = $case eq 'cancelled' ? 'ERROR_ASYNC_TASK_CANCELLED'
                : $case eq 'expired' ? 'ERROR_ASYNC_IO_TIMEOUT' : 'ERROR_ASYNC_IO_LIBUV';
            ok(!$ok && builtin::blessed($error) && $error->has_diagnostic($code),
                "$kind $case shutdown preserves its logical result");
            if ($case eq 'closed') {
                ok($error->has_diagnostic($code, operation => 'shutdown', uv_name => 'ECANCELED'),
                    "$kind close reports the native shutdown callback outcome");
            }
        }
        if ($case ne 'closed') {
            run((async sub () { return })->());
            my @ready = IO::Select->new($peer)->can_read(1);
            is(@ready ? sysread($peer, my $eof, 1) : -1, 0,
                "$kind the first accepted shutdown produces peer EOF");
            is(run(XPerl::Task::Backend::Libuv::shutdown_task($stream)), 1,
                "$kind a completed shutdown can be repeated");
            if ($case eq 'normal') {
                local $SIG{PIPE} = 'IGNORE';
                my $count = syswrite($handle, 'x');
                # Winsock reports a write after shutdown as WSAESHUTDOWN.
                my $expected = $^O eq 'MSWin32' ? $!{ESHUTDOWN} : $! == EPIPE;
                ok(!defined($count) && $expected,
                    "$kind outgoing shutdown affects the original descriptor alias");
            }
            syswrite($peer, 'r') == 1 or die $!;
            is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1)), 'r',
                "$kind outgoing shutdown leaves input usable");
            my $wrote = eval { run(XPerl::Task::Backend::Libuv::write_task($stream, 'x')); 1 };
            my $failure = ${^ERROR_OBJ};
            ok(!$wrote && $failure->has_diagnostic('ERROR_ASYNC_IO_LIBUV',
                operation => 'write', uv_name => 'EPIPE', transferred => 0, progress_known => 1),
                "$kind writes after shutdown report a structured known-zero failure");
        }
        is(XPerl::Async::IO::UV::_stats()->[0], 0, "$kind shutdown requests retire completely");
        undef $stream;
        XPerl::Async::IO::UV::_reset();
    }
    {
        my ($handle, $peer) = endpoints($kind);
        my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
        my $shutdown = XPerl::Task::Backend::Libuv::shutdown_task($stream);
        $shutdown->cancel;
        is(run(XPerl::Task::Backend::Libuv::write_task($stream, 'x')), 1,
            "$kind cancelling before submission leaves output open");
        sysread($peer, my $byte, 1) == 1 or die $!;
        is($byte, 'x', "$kind an unstarted shutdown has no native side effect");
        undef $stream;
        XPerl::Async::IO::UV::_reset();
    }
}

{
    pipe(my $reader, my $writer) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, 1);
    my $ok = eval { run(XPerl::Task::Backend::Libuv::shutdown_task($stream)); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && $error->has_diagnostic('ERROR_ASYNC_IO_LIBUV', operation => 'shutdown',
        uv_name => 'ENOTSUP', transferred => 0, progress_known => 1),
        'FIFO half-close is rejected before libuv disables writes');
    is(run(XPerl::Task::Backend::Libuv::write_task($stream, 'x')), 1,
        'a rejected FIFO shutdown leaves the writer usable');
    sysread($reader, my $byte, 1) == 1 or die $!;
    is($byte, 'x', 'the FIFO retains its normal output');
    undef $stream;
    XPerl::Async::IO::UV::_reset();
}

# The peer runs in a forked child that leaves with POSIX::_exit. Windows
# emulates fork with a thread, where _exit would end the whole test.
for my $kind ($^O eq 'MSWin32' ? () : qw(tcp local)) {
    for my $case (qw(order cancel timeout)) {
        my ($handle, $peer) = endpoints($kind);
        setsockopt($handle, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
        pipe(my $gate_reader, my $gate_writer) or die $!;
        pipe(my $report_reader, my $report_writer) or die $!;
        my $child = fork() // die $!;
        if (!$child) {
            close $handle;
            close $gate_writer;
            close $report_reader;
            sysread($gate_reader, my $go, 1) == 1 or POSIX::_exit(2);
            my $received = '';
            while (1) {
                my $count = sysread($peer, my $part, 65536);
                POSIX::_exit(3) unless defined $count;
                last unless $count;
                $received .= $part;
            }
            syswrite($peer, 'r') == 1 or POSIX::_exit(4);
            my $offset = 0;
            while ($offset < length $received) {
                my $count = syswrite($report_writer, $received, length($received) - $offset, $offset);
                POSIX::_exit(5) unless defined $count && $count;
                $offset += $count;
            }
            POSIX::_exit(0);
        }
        my $reaped;
        defer { unless ($reaped) { kill 'TERM', $child; waitpid($child, 0) } }
        close $peer;
        close $gate_reader;
        close $report_writer;
        my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
        close $handle or die $!;
        my $payload = pack('C*', map { $_ % 251 } 0..65535) x 16;
        my $suffix = 'successor' x 4096;
        my $marker = $case eq 'order' ? '' : 'still open';
        my $old_id;
        my $submit = \&XPerl::Task::Backend::Libuv::_submit;
        local *XPerl::Task::Backend::Libuv::_submit = sub ($id, @args) {
            $old_id = $id if !defined($old_id) && $args[1] == 2;
            return $submit->($id, @args);
        };
        my $now = 100;
        local *XPerl::Task::_now = sub () { $now };
        my $root = async sub () {
            my $old = XPerl::Task::Backend::Libuv::write_task($stream, $payload);
            $old->cancel;
            my $next = XPerl::Task::Backend::Libuv::write_task($stream, $suffix);
            my $shutdown = XPerl::Task::Backend::Libuv::shutdown_task($stream,
                $case eq 'timeout' ? 1 : undef);
            ok(!XPerl::Task::Backend::Libuv::_observe_write($old_id)->[0],
                "$kind $case starts with a physically pending old write");
            if ($case eq 'cancel') { $shutdown->cancel }
            elsif ($case eq 'timeout') {
                $now = 102;
                my $ok = eval { await $shutdown; 1 };
                ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT', operation => 'shutdown'),
                    "$kind a deferred shutdown can expire before native submission");
            }
            syswrite($gate_writer, 'g') == 1 or die $!;
            if ($case eq 'order') {
                is(await $shutdown, 1, "$kind shutdown drains the previously admitted successor");
                is(await $next, length $suffix, "$kind the successor keeps its own write result");
            }
            else {
                is(await $next, length $suffix, "$kind a withdrawn shutdown preserves the successor");
                is(await XPerl::Task::Backend::Libuv::write_task($stream, $marker), length $marker,
                    "$kind output stays open after pre-submission withdrawal");
                await XPerl::Task::Backend::Libuv::shutdown_task($stream);
            }
            return await XPerl::Task::Backend::Libuv::read_task($stream, 1);
        };
        is(run($root->()), 'r', "$kind $case reads a reply after outgoing EOF");
        my $received = '';
        while (1) {
            my $count = sysread($report_reader, my $part, 65536);
            die $! unless defined $count;
            last unless $count;
            $received .= $part;
        }
        $reaped = waitpid($child, 0) == $child;
        ok($reaped && !$?, "$kind $case peer completed normally");
        my $progress = XPerl::Task::Backend::Libuv::_observe_write($old_id);
        ok($progress->[0], "$kind cancelled-write progress is final after shutdown");
        is($received, substr($payload, 0, $progress->[1]) . $suffix . $marker,
            "$kind $case peer receives the exact old prefix and successor through EOF");
        is(XPerl::Async::IO::UV::_stats()->[0], 0, "$kind $case releases every native request");
        undef $stream;
        XPerl::Async::IO::UV::_reset();
    }
}

alarm 0;
done_testing;
