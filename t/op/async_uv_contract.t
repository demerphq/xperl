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
use XPerl::Task::Backend::Libuv;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
no warnings qw(experimental::builtin redefine);
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
alarm 30;

sub rejected ($code, $operation, $label) {
    my $ok = eval { $code->(); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && builtin::blessed($error) && $error->has_diagnostic('ERROR_ASYNC_IO_FAILURE',
        operation => $operation, transferred => 0, progress_known => 1), $label);
}

socketpair(my $handle, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
for my $identity ([4294967295, 0, 0], [0, '18446744073709551616', 0],
        [0, 0, '18446744073709551616'], [0, -1, 0], [0, 0], {}) {
    rejected(sub { XPerl::Task::Backend::Libuv::try_adopt_duplicate($handle, 0, $identity) },
        'adopt', 'invalid saved identity is rejected before native conversion');
}
my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
for my $length (undef, -1, '1.5', [], 0x80000000) {
    rejected(sub { XPerl::Task::Backend::Libuv::read_task($stream, $length) }, 'read',
        'invalid read length has a known-zero diagnostic');
}
for my $bytes (undef, [], {}, "\x{100}") {
    rejected(sub { XPerl::Task::Backend::Libuv::write_task($stream, $bytes) }, 'write',
        'invalid output has a known-zero diagnostic');
    rejected(sub { XPerl::Task::Backend::Libuv::timeout_write_task($stream, $bytes, 1) }, 'write',
        'exact-progress writes use the same byte validation');
}
for my $timeout (-1, 'tomorrow', 'Inf', 'NaN') {
    rejected(sub { XPerl::Task::Backend::Libuv::read_task($stream, 1, $timeout) }, 'timeout',
        'invalid read timeout is rejected before submission');
    rejected(sub { XPerl::Task::Backend::Libuv::write_task($stream, 'x', $timeout) }, 'timeout',
        'invalid write timeout is rejected before submission');
    rejected(sub { XPerl::Task::Backend::Libuv::shutdown_task($stream, $timeout) }, 'timeout',
        'invalid shutdown timeout is rejected before submission');
}
rejected(sub { XPerl::Task::Backend::Libuv::timeout_write_task($stream, 'x', undef) }, 'timeout',
    'exact progress requires an explicit timeout');
for my $operation (qw(read write shutdown close)) {
    my $code = $operation eq 'read' ? sub { XPerl::Task::Backend::Libuv::read_task(undef, 1) }
        : $operation eq 'write' ? sub { XPerl::Task::Backend::Libuv::write_task(undef, 'x') }
        : $operation eq 'shutdown' ? sub { XPerl::Task::Backend::Libuv::shutdown_task(undef) }
        : sub { XPerl::Task::Backend::Libuv::close_stream(undef) };
    rejected($code, $operation, 'invalid stream retains the requested operation');
}
rejected(sub { XPerl::Task::Backend::Libuv::adopt_duplicate($handle) }, 'adopt',
    'duplicate adoption preserves the existing owner');
rejected(sub { XPerl::Task::Backend::Libuv::adopt_duplicate($peer, 1) }, 'adopt',
    'a socket cannot be adopted as a FIFO');
is(XPerl::Async::IO::UV::_stats()->[0], 0, 'rejected arguments admit no native requests');

{
    package StreamReadLength;
    use overload '""' => sub { ++$_[0]{calls}; '100000' },
        '0+' => sub { die 'read length converted twice' }, fallback => 1;
}
my $length = bless {calls => 0}, 'StreamReadLength';
my $maximum = 1.7976931348623157e308;
ok(defined XPerl::Async::IO::UV::_wait_events($maximum, 0, XPerl::Task::_now() - 1),
    'the largest finite double is accepted by an already-expired wait');

my $root = async sub () {
    my $first = XPerl::Task::Backend::Libuv::read_task($stream, $length, 1e30);
    is($length->{calls}, 1, 'read length conversion uses one immutable snapshot');
    ok(XPerl::Task::_get_deadline($first) > 1e29, 'large finite timeouts retain their scheduler deadline');
    my $second = XPerl::Task::Backend::Libuv::read_task($stream, 1);
    rejected(sub { $second->result }, 'read', 'a busy read direction reports known zero');
    syswrite($peer, 'abc') == 3 or die $!;
    is(await $first, 'abc', 'a large read request can complete with a short native read');
    my $write = XPerl::Task::Backend::Libuv::write_task($stream, 'reply', 1e30);
    my $extra = XPerl::Task::Backend::Libuv::write_task($stream, 'wrong');
    rejected(sub { $extra->result }, 'write', 'a busy write direction reports known zero');
    is(await $write, 5, 'rejected overlap preserves the admitted write');
    my $byte;
    sysread($peer, $byte, 5) == 5 && $byte eq 'reply' or die 'overlap changed output';
    is(await XPerl::Task::Backend::Libuv::shutdown_task($stream, 1e30), 1,
        'large shutdown timeouts do not overflow native arithmetic');
};
run($root->());
undef $stream;
XPerl::Async::IO::UV::_reset();
alarm 0;
done_testing;
