#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('XPerl/Async/IO/Worker');
    skip_all('requires POSIX socketpair') if $^O eq 'MSWin32' || !$Config::Config{d_sockpair};

    # Load XPerl::Async::IO as a build without native PerlIO support does,
    # with plain hash states. Windows loads the worker extension afterwards
    # for its other services, so lift the hiding before the test does that.
    our $hide = 1;
    unshift @INC, sub {
        die "hidden for this test\n" if $hide && $_[1] eq 'XPerl/Async/IO/Worker.pm';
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

*XPerl::Task::_native_backend = sub () { undef };

ok(!XPerl::Async::IO::_perlio_available(), 'states are plain hashes');

$main::hide = 0;
require XPerl::Async::IO::Worker;
ok($INC{'XPerl/Async/IO/Worker.pm'}, 'the worker extension loads later');

socketpair(my $left, my $right, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
my $result = run(async sub () {
    await XPerl::Async::IO->write_all_bytes($left, 'ping', 5);
    return await XPerl::Async::IO->read_bytes($right, 4, 5);
}->());
is($result, 'ping', 'a hash state still works after the extension loads');

my $state = XPerl::Async::IO::_state($left);
is(reftype($state), 'HASH', '... and is still a hash');
is($state->fd, fileno($left), '... with its hash accessors');

ok(XPerl::Async::IO->close_now($left), 'closing a hash state succeeds');
ok(XPerl::Async::IO->close_now($right), '... for both ends');

done_testing();
