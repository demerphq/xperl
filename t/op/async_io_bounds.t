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
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC SOL_SOCKET SO_SNDBUF);
no warnings 'experimental::builtin';
alarm 30;

sub endpoints () {
    socketpair(my $reader, my $writer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    defined IO::Handle::blocking($writer, 0) or die $!;
    # A larger buffer makes the short-read check useful. Platforms which
    # refuse it can exercise the other cases with their default buffer.
    setsockopt($writer, SOL_SOCKET, SO_SNDBUF, pack('i', 256 * 1024));
    return ($reader, $writer);
}

my $payload = ("a\0" x 32768) . ("b\xff" x 32768);
{
    my ($reader, $writer) = endpoints();
    my $count = CORE::syswrite($writer, $payload);
    die $! unless defined $count && $count > 0;
    SKIP: {
        skip('socket buffer cannot hold more than one read chunk', 4) unless $count > 65536;
        my $first = run(XPerl::Async::IO->read($reader, 16 * 1024 * 1024, 0));
        ok(length($first) > 0, 'the short read makes progress');
        cmp_ok(length($first), '<=', 65536, 'a large request uses a bounded short read');
        is($first, substr($payload, 0, length($first)), 'the short read returns the exact prefix');
        my $bytes = $first;
        while (length($bytes) < $count) {
            my $part = run(XPerl::Async::IO->read($reader, $count - length($bytes), 1));
            die 'unexpected EOF' unless length $part;
            $bytes .= $part;
        }
        is($bytes, substr($payload, 0, $count), 'later reads retain the complete suffix');
    }
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

SKIP: {
    skip('native SIGPIPE guard is unavailable', 2) unless XPerl::Async::IO::_signal_guard_available();
    my ($reader, $writer) = endpoints();
    my $state = XPerl::Async::IO::_state($writer);
    my ($count, $errno) = XPerl::Async::IO::_guarded_write($state, $payload, 0);
    ok(defined($count) && $count > 0 && $count <= 65536 && !$errno,
        'guarded syswrite uses the same bounded chunk as socket send');
    my $bytes = '';
    if (defined($count) && $count > 0) {
        while (length($bytes) < $count) {
            my $part = run(XPerl::Async::IO->read($reader, $count - length($bytes), 1));
            die 'unexpected EOF' unless length $part;
            $bytes .= $part;
        }
        is($bytes, substr($payload, 0, $count), 'the guarded write reports its exact prefix');
    }
    else { fail('the guarded write reports its exact prefix') }
    XPerl::Async::IO->close_now($_) for ($reader, $writer);
}

{
    my ($reader, $writer) = endpoints();
    CORE::syswrite($writer, 'x') == 1 or die $!;
    is(run(XPerl::Async::IO->read($reader, 16 * 1024 * 1024, 0)), 'x',
        'a large request can return one immediately available byte');
    my $ok = eval { run(XPerl::Async::IO->read($reader, 16 * 1024 * 1024, 0)); 1 };
    ok(!$ok && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_TIMEOUT'),
        'a large request preserves zero-time would-block behavior');
    XPerl::Async::IO->close_now($writer);
    is(run(XPerl::Async::IO->read($reader, 16 * 1024 * 1024, 1)), '',
        'a large request preserves EOF');
    XPerl::Async::IO->close_now($reader);
}

alarm 0;
done_testing;
