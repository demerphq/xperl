#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('XPerl/Async/IO/UV');
    skip_all_without_dynamic_extension('XPerl/Async/IO/Worker');
    require XPerl::Async::IO::UV;
    require XPerl::Async::IO::Worker;
    skip_all('native backend unavailable') unless XPerl::Async::IO::UV::_available();
    skip_all('native SIGPIPE guard unavailable') unless XPerl::Async::IO::Worker::_sigpipe_available();
}
use v5.40;
use async;
use XPerl::Async::IO;
use XPerl::Task::Backend::Libuv;
no warnings qw(experimental::builtin redefine);
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
local *XPerl::Task::_existing_backend = sub {
    return XPerl::Async::IO::UV::_has_service() ? XPerl::Task::Backend::Libuv->new : undef;
};
alarm 60;

sub check_limit ($error, $operation, $resource, $limit, $used, $requested) {
    my $diagnostic = $error->find_diagnostic('ERROR_ASYNC_IO_LIMIT');
    isa_ok($diagnostic, 'XPerl::Diagnostic::Error::IO::Async::Limit');
    is(join(':', map { $diagnostic->$_() } qw(operation resource limit used requested)),
        join(':', $operation, $resource, $limit, $used, $requested),
        'capacity failure retains admission details');
    is($diagnostic->transferred, 0, 'the rejected operation has known zero transfer');
    is($diagnostic->errno, 0, 'capacity policy does not invent an OS errno');
    like($diagnostic->message, qr/limit \Q$limit\E exceeded/,
        'capacity failures render through the diagnostic catalog');
}

{
    my @streams;
    for (1 .. 16) {
        pipe(my $reader, my $writer) or die $!;
        push @streams, XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    }
    pipe(my $reader, my $writer) or die $!;
    eval { XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1) };
    check_limit(${^ERROR_OBJ}, 'adopt', 'streams', 16, 16, 1);
    XPerl::Task::Backend::Libuv::close_stream(pop @streams);
    XPerl::Task::Backend::Libuv::_pump_ready();
    my $retry = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    syswrite($writer, 's') == 1 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($retry, 1)), 's',
        'stream admission recovers after physical close');
    pipe(my $later_reader, my $later_writer) or die $!;
    {
        local $SIG{__EXCEPT__} = sub {
            XPerl::Async::IO::UV::_reset() if $_[0]->has_diagnostic('ERROR_ASYNC_IO_LIMIT');
        };
        eval { XPerl::Task::Backend::Libuv::adopt_duplicate($later_reader, 1) };
        check_limit(${^ERROR_OBJ}, 'adopt', 'streams', 16, 16, 1);
    }
    my $later = XPerl::Task::Backend::Libuv::adopt_duplicate($later_reader, 1);
    syswrite($later_writer, 'h') == 1 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($later, 1)), 'h',
        'an exception hook can reset a full service and retry adoption');
    XPerl::Async::IO::UV::_reset();
}

{
    pipe(my $reader, my $writer) or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    my $root = async sub () {
        # Immediate EPIPE leaves each request registered until the driver
        # delivers the failure, without occupying the stream's writer slot.
        my @writes = map { XPerl::Task::Backend::Libuv::write_task($stream, 'x') } 1 .. 128;
        my $extra = XPerl::Task::Backend::Libuv::write_task($stream, 'x');
        eval { await $extra };
        check_limit(${^ERROR_OBJ}, 'write', 'requests', 128, 128, 1);
        my $failed = 0;
        for my $write (@writes) {
            my $ok = eval { await $write; 1 };
            ++$failed if !$ok
                && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_LIBUV', uv_name => 'EPIPE');
        }
        is($failed, 128, 'request exhaustion preserves earlier completion failures');
        syswrite($writer, 'r') == 1 or die $!;
        return await XPerl::Task::Backend::Libuv::read_task($stream, 1);
    };
    is(run($root->()), 'r', 'request capacity is released when earlier failures settle');
    is(XPerl::Async::IO::UV::_stats()->[0], 0, 'all admitted requests retire');
    XPerl::Async::IO::UV::_reset();
}

{
    pipe(my $bad_reader, my $bad_writer) or die $!;
    my $bad = XPerl::Task::Backend::Libuv::adopt_duplicate($bad_reader, 1);
    pipe(my $reader, my $writer) or die $!;
    my $good = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, 1);
    my $id = XPerl::Async::IO::UV::_next_id();
    my $limit = 16 * 1024 * 1024;
    XPerl::Async::IO::UV::_submit($id, $bad->{id}, 2, 'x' x $limit);
    is(XPerl::Async::IO::UV::_stats()->[2], $limit, 'an exact-fit write retains its full byte charge');
    eval { XPerl::Async::IO::UV::_submit(XPerl::Async::IO::UV::_next_id(), $good->{id}, 2, 'x') };
    check_limit(${^ERROR_OBJ}, 'write', 'write bytes', $limit, $limit, 1);
    is(XPerl::Async::IO::UV::_stats()->[2], $limit, 'rejection does not alter an older write charge');
    XPerl::Async::IO::UV::_release($id, 0);
    is(XPerl::Async::IO::UV::_stats()->[2], 0, 'physical retirement releases write storage');
    is(run(XPerl::Task::Backend::Libuv::write_task($good, 'b')), 1,
        'write admission recovers after storage retirement');
    my $byte;
    sysread($reader, $byte, 1) == 1 or die $!;
    is($byte, 'b', 'only the accepted retry reaches the peer');
    XPerl::Async::IO::UV::_reset();
}

alarm 0;
done_testing();
