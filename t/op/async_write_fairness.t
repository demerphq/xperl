#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('B');
    skip_all('requires POSIX socketpair') if $^O eq 'MSWin32' || !$Config::Config{d_sockpair};
}
use v5.40;
use async;
use XPerl::Async::IO;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use Errno qw(EINTR EAGAIN EWOULDBLOCK);
no warnings qw(experimental::builtin redefine);
alarm 60;

{
    package AsyncWriteProbeTimeout;
    use overload '""' => sub { '0' },
        '==' => sub { die 'timeout compared through overload' }, fallback => 1;
}

# Drain each successful syscall before returning to the writer. This makes
# the peer continuously writable without depending on process scheduling.
# The write itself and the bytes checked below still go through a socket.
sub exercise ($mode, $length = 2 * 1024 * 1024) {
    # This fixture injects syscall results into the raw transport path.
    local *XPerl::Async::IO::_perlio_available = sub () { 0 };
    socketpair(my $reader, my $writer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    defined IO::Handle::blocking($_, 0) or die $! for ($reader, $writer);
    my $payload = substr("a\0b\xff" x (($length + 3) / 4), 0, $length);
    my ($received, $observed, $calls, $interrupts, $now) = ('', undef, 0, 0, 100);
    my ($write_task, $claimed, $contender_error, $observer_saw_complete);
    my @delays;
    my $raw_write = \&XPerl::Async::IO::_write_once;
    my $delay = \&XPerl::Task::delay;
    local *XPerl::Task::_now = sub () { $now };
    local *XPerl::Task::delay = sub ($class, $seconds) {
        push @delays, $seconds;
        return $delay->($class, $seconds);
    };
    local *XPerl::Async::IO::_write_once = sub ($state, $bytes, $offset) {
        ++$calls;
        if ($mode eq 'interrupted' && $interrupts++ < 16) {
            return (undef, EINTR);
        }
        return (undef, EAGAIN) if $mode eq 'would block' && $calls > 1;
        # Deliberately short writes exercise progress accounting across
        # checkpoints rather than only whole-chunk successes.
        my $end = $mode eq 'partial' ? $offset + 10001
            : $mode eq 'quota completion' ? $offset + 1 : length($bytes);
        $end = length($bytes) if $end > length($bytes);
        my ($count, $errno) = $raw_write->($state, substr($bytes, 0, $end), $offset);
        if (defined $count) {
            my $left = $count;
            while ($left) {
                my $n = CORE::sysread($reader, my $part, $left);
                die "Peer read failed: $!" unless defined($n) && $n > 0;
                $received .= $part;
                $left -= $n;
            }
        }
        $now += 0.25 if $mode eq 'deadline before checkpoint';
        return ($count, $errno);
    };

    my $root = async sub () {
        my $timeout = $mode eq 'probe' || $mode eq 'would block' ? 0
            : $mode eq 'overloaded probe' ? bless({}, 'AsyncWriteProbeTimeout')
            : $mode eq 'maximum finite timeout' ? 1.7976931348623157e308
            : $mode =~ /^deadline/ ? 1 : undef;
        $write_task = $mode eq 'interrupted'
            ? XPerl::Async::IO->write($writer, $payload, $timeout)
            : XPerl::Async::IO->write_all($writer, $payload, $timeout);
        my $observer = (async sub () {
            $observed = length($received);
            $observer_saw_complete = $write_task->completed
                if $mode eq 'quota completion';
            if ($mode eq 'deadline after checkpoint') {
                $now = 102;
            }
            elsif ($mode eq 'cancel') {
                $write_task->cancel;
            }
            elsif ($mode eq 'claim') {
                $claimed = XPerl::Async::IO::_state($writer)->{writer};
                my $ok = eval { await XPerl::Async::IO->write($writer, 'other'); 1 };
                $contender_error = ${^ERROR_OBJ} unless $ok;
            }
        })->();
        my $value = eval { await $write_task };
        my $exception = ${^ERROR_OBJ};
        await $observer;
        return [$value, $exception];
    };
    my ($value, $exception) = @{run($root->())};
    ok($received eq substr($payload, 0, length($received)), "$mode: exact bytes reach the peer");
    is(scalar @delays, 0, "$mode: no scheduling timer is created");
    ok(!XPerl::Async::IO::_state($writer)->{writer}, "$mode: the writer claim is released");
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
    return {value => $value, exception => $exception, observed => $observed,
        transferred => length($received), calls => $calls,
        claimed => $claimed, contender_error => $contender_error,
        observer_saw_complete => $observer_saw_complete};
}

for my $mode ('complete', 'partial') {
    my $row = exercise($mode);
    is($row->{value}, 2 * 1024 * 1024, "$mode: write_all completes the payload");
    cmp_ok($row->{observed}, '>', 0, "$mode: the writer makes progress before yielding");
    cmp_ok($row->{observed}, '<', $row->{value}, "$mode: another task runs before completion");
    cmp_ok($row->{observed}, '<=', 512 * 1024, "$mode: one turn has bounded byte progress");
}

{
    my $row = exercise('quota completion', 8);
    is($row->{calls}, 8, 'the quota-completion fixture uses eight successful writes');
    is($row->{value}, 8, 'a payload ending at the quota completes');
    is($row->{observed}, $row->{value}, 'finishing at the quota needs no extra turn');
    ok($row->{observer_saw_complete}, 'the write completes before the observer runs');
}

for my $mode ('probe', 'overloaded probe') {
    my $row = exercise($mode);
    is($row->{value}, 2 * 1024 * 1024, "$mode: a zero-time write_all can finish immediately");
    is($row->{observed}, $row->{value}, "$mode: a zero-time probe does not voluntarily suspend");
}

{
    my $row = exercise('maximum finite timeout', 1);
    is($row->{value}, 1, 'a maximum-finite numeric timeout retains its numeric value');
}

{
    my $row = exercise('would block');
    ok($row->{exception}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'),
        'a zero-time write stops at would-block');
    my $diagnostic = $row->{exception}->find_diagnostic('ERROR_ASYNC_IO_TIMEOUT');
    is($diagnostic->transferred, $row->{transferred}, 'the probe timeout reports its exact prefix');
}

for my $mode ('deadline before checkpoint', 'deadline after checkpoint') {
    my $row = exercise($mode);
    my $diagnostic = $row->{exception} && $row->{exception}->find_diagnostic('ERROR_ASYNC_IO_TIMEOUT');
    ok($diagnostic, "$mode: a continuously writable stream still times out");
    is($diagnostic && $diagnostic->transferred, $row->{transferred},
        "$mode: the timeout reports the exact prefix on the wire");
    cmp_ok($row->{transferred}, '<', 2 * 1024 * 1024, "$mode: no suffix is written after expiry");
    is($row->{observed}, $row->{transferred}, "$mode: resumption writes no additional bytes");
}

{
    my $row = exercise('cancel');
    ok($row->{exception} && $row->{exception}->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
        'a continuously writable write_all can be cancelled');
    cmp_ok($row->{transferred}, '<', 2 * 1024 * 1024, 'cancellation leaves an unwritten suffix');
    is($row->{observed}, $row->{transferred}, 'cancellation sends no further bytes');
}

{
    my $row = exercise('claim');
    ok($row->{claimed}, 'the writer retains its claim across a voluntary suspension');
    ok($row->{contender_error} && $row->{contender_error}->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
        'another writer cannot interleave output at a checkpoint');
    is($row->{value}, 2 * 1024 * 1024, 'the owning writer still completes');
}

{
    my $row = exercise('interrupted');
    cmp_ok($row->{calls}, '>', 8, 'the interrupted-write fixture retries');
    is($row->{observed}, 0, 'repeated interrupts yield before transferring bytes');
    cmp_ok($row->{value}, '>', 0, 'ordinary write succeeds after interrupted attempts');
}

alarm 0;
done_testing;
