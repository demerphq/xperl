use strict;
use warnings;
use Config;
use Test::More;
use File::Spec;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use File::Copy qw(copy);
use FindBin;
use XPerl::Async::IO::UV;

plan skip_all => 'requires the native Linux backend' unless XPerl::Async::IO::UV::_available();
# The harness reaches libuv's Unix internals and injects faults through
# POSIX descriptors and the GNU linker.
plan skip_all => 'requires the Unix libuv backend and a POSIX harness' if $^O eq 'MSWin32';
my $extension = File::Spec->rel2abs("$FindBin::Bin/..");
my $core = File::Spec->rel2abs("$extension/../..");
my @native = glob "$extension/uv_src_*$Config{obj_ext}";
plan skip_all => 'requires bundled libuv build objects' unless @native;
require ExtUtils::CBuilder;
my $builder = ExtUtils::CBuilder->new(quiet => 1);
plan skip_all => 'requires a C compiler' unless $builder->have_compiler;
my $directory = File::Spec->rel2abs(tempdir(DIR => '.', CLEANUP => 1));
make_path("$directory/lib/auto/XPerl/Async/IO/UV", "$directory/lib/XPerl/Async/IO");
copy("$extension/lib/XPerl/Async/IO/UV.pm", "$directory/lib/XPerl/Async/IO/UV.pm") or die $!;
my $object = $builder->compile(
    source => "$FindBin::Bin/adopt_fault.c", include_dirs => ["$extension/libuv/include"],
    object_file => "$directory/adopt_fault$Config{obj_ext}",
    extra_compiler_flags => '-D_GNU_SOURCE -DUV_STATIC',
);
$builder->link(
    objects => [$object, "$extension/UV$Config{obj_ext}", @native],
    module_name => 'XPerl::Async::IO::UV',
    lib_file => "$directory/lib/auto/XPerl/Async/IO/UV/UV.$Config{dlext}",
    extra_linker_flags => [qw(-lpthread -ldl -lrt -lm), '-Wl,-z,nodelete',
        map { "-Wl,--wrap=$_" } qw(calloc malloc uv_pipe_init uv_pipe_open uv_tcp_init uv_tcp_open uv_shutdown uv_cancel)],
);

my $program = <<'PERL';
use v5.40;
use async;
use XPerl::Task::Backend::Libuv;
use IO::Socket::IP;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use POSIX ();
use Errno qw(ENOMEM);
no warnings 'experimental::builtin';
alarm 20;
my ($kind, $mode, $optional) = @ARGV;
die 'fixture preloaded I/O accessors' if exists $INC{'XPerl/Async/IO.pm'};
pipe(my $warm_reader, my $warm_writer) or die $!;
my $warm = XPerl::Task::Backend::Libuv::adopt_duplicate($warm_reader, 1);
my ($target, $peer);
if ($kind eq 'pipe') {
    pipe($peer, $target) or die $!;
}
elsif ($kind eq 'local') {
    socketpair($peer, $target, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
}
else {
    my $listener = IO::Socket::IP->new(LocalHost => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1, Type => SOCK_STREAM) or die $!;
    $target = IO::Socket::IP->new(PeerHost => '127.0.0.1', PeerPort => $listener->sockport,
        Type => SOCK_STREAM) or die $!;
    $peer = $listener->accept or die $!;
}
my $spare = POSIX::dup(fileno($target));
die $! unless defined($spare) && $spare >= 0;
POSIX::close($spare) == 0 or die $!;
my ($captured, $replacement);
{
    local $SIG{__EXCEPT__} = sub {
        my ($exception) = @_;
        my $code = $mode eq 'allocation' ? 'ERROR_ASYNC_IO_SYSTEM_FAILURE' : 'ERROR_ASYNC_IO_LIBUV';
        return unless $exception->has_diagnostic($code);
        $captured = $exception;
        delete $ENV{XPERL_UV_ADOPT_FAULT};
        $replacement = POSIX::dup(fileno($target));
        die 'failed adoption did not close its duplicate before delivery'
            unless defined($replacement) && $replacement == $spare;
        XPerl::Async::IO::UV::_reset();
    };
    local $ENV{XPERL_UV_ADOPT_FAULT} = $mode;
    my $adopt = $optional ? \&XPerl::Task::Backend::Libuv::try_adopt_duplicate
        : \&XPerl::Task::Backend::Libuv::adopt_duplicate;
    eval { $adopt->($target, $kind eq 'pipe') };
    my $error = ${^ERROR_OBJ};
    die 'exception hook did not receive the canonical failure' unless $captured
        && builtin::refaddr($error) == builtin::refaddr($captured);
    my $code = $mode eq 'allocation' ? 'ERROR_ASYNC_IO_SYSTEM_FAILURE' : 'ERROR_ASYNC_IO_LIBUV';
    my $diagnostic = $error->find_diagnostic($code);
    die 'missing adoption context' unless $diagnostic && $diagnostic->operation eq 'adopt'
        && defined($diagnostic->transferred) && $diagnostic->transferred == 0;
    if ($mode eq 'allocation') {
        die 'lost allocation errno' unless $diagnostic->errno == ENOMEM;
    }
    else {
        die 'lost native status' unless $diagnostic->uv_status < 0 && $diagnostic->errno == 0
            && $diagnostic->uv_name eq ($mode eq 'init' ? 'ENOMEM' : 'EINVAL');
    }
}
die 'cleanup closed a reused descriptor' unless POSIX::write($replacement, 'x', 1) == 1;
my $byte;
sysread($peer, $byte, 1) == 1 && $byte eq 'x' or die 'original stream failed';
POSIX::close($replacement) == 0 or die $!;
my $retry = XPerl::Task::Backend::Libuv::adopt_duplicate($target, $kind eq 'pipe');
run(XPerl::Task::Backend::Libuv::write_task($retry, 'r')) == 1 or die 'retry write failed';
sysread($peer, $byte, 1) == 1 && $byte eq 'r' or die 'retry input failed';
XPerl::Task::Backend::Libuv::_reset();
print "$kind:$mode:typed:zero:reuse:retry\n";
PERL

for my $kind (qw(pipe tcp local)) {
    for my $mode (qw(allocation init open)) {
        open my $run, '-|', $^X, "-I$directory/lib", "-I$core/lib", '-e', $program, $kind, $mode
            or die $!;
        my $output = do { local $/; <$run> };
        close $run;
        is($?, 0, "$kind adoption recovers after $mode failure and reentrant cleanup");
        is($output, "$kind:$mode:typed:zero:reuse:retry\n",
            "$kind $mode failure preserves descriptors, diagnostics and retry");
    }
}
for my $mode (qw(allocation init open)) {
    open my $run, '-|', $^X, "-I$directory/lib", "-I$core/lib", '-e', $program, 'tcp', $mode, 1
        or die $!;
    my $output = do { local $/; <$run> };
    close $run;
    is($?, 0, "optional TCP adoption preserves $mode failure");
    is($output, "tcp:$mode:typed:zero:reuse:retry\n", 'capacity selection does not hide native failures');
}
my $submit_program = <<'PERL';
use v5.40;
use async;
use XPerl::Async::IO;
use XPerl::Task::Backend::Libuv;
use Errno qw(ENOMEM);
no warnings 'experimental::builtin';
alarm 20;
my ($kind, $mode) = @ARGV;
pipe(my $reader, my $writer) or die $!;
my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($kind eq 'read' ? $reader : $writer, 1);
my $id = XPerl::Async::IO::UV::_next_id();
my $captured;
{
    local $SIG{__EXCEPT__} = sub {
        my ($exception) = @_;
        return unless $exception->has_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE');
        $captured = $exception;
        delete $ENV{XPERL_UV_SUBMIT_FAULT};
        die 'failed submission changed native accounting'
            if XPerl::Async::IO::UV::_stats()->[0] || XPerl::Async::IO::UV::_stats()->[2];
        XPerl::Async::IO::UV::_reset();
    };
    local $ENV{XPERL_UV_SUBMIT_FAULT} = $mode;
    eval { XPerl::Async::IO::UV::_submit($id, $stream->{id}, $kind eq 'read' ? 1 : 2,
        $kind eq 'read' ? 1 : 'x') };
    my $error = ${^ERROR_OBJ};
    die 'lost canonical submission exception' unless $captured
        && builtin::refaddr($error) == builtin::refaddr($captured);
    my $diagnostic = $error->find_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE');
    die 'lost submission errno or progress' unless $diagnostic->operation eq $kind
        && $diagnostic->errno == ENOMEM && defined($diagnostic->transferred)
        && $diagnostic->transferred == 0;
}
my $retry = XPerl::Task::Backend::Libuv::adopt_duplicate($kind eq 'read' ? $reader : $writer, 1);
if ($kind eq 'read') {
    syswrite($writer, 'r') == 1 or die $!;
    die 'retry read failed' unless run(XPerl::Task::Backend::Libuv::read_task($retry, 1)) eq 'r';
}
else {
    run(XPerl::Task::Backend::Libuv::write_task($retry, 'w')) == 1 or die 'retry write failed';
    my $byte;
    sysread($reader, $byte, 1) == 1 && $byte eq 'w' or die 'rejection wrote data';
}
XPerl::Async::IO::UV::_reset();
print "$kind:$mode:typed:zero:retry\n";
PERL

for my $case (['read', 'allocation'], ['write', 'allocation'], ['write', 'buffer']) {
    my ($kind, $mode) = @$case;
    open my $run, '-|', $^X, "-I$directory/lib", "-I$core/lib", '-e', $submit_program, $kind, $mode
        or die $!;
    my $output = do { local $/; <$run> };
    close $run;
    is($?, 0, "$kind submission recovers after $mode failure and reentrant cleanup");
    is($output, "$kind:$mode:typed:zero:retry\n", 'failed submission preserves accounting and the peer');
}
my $shutdown_program = <<'PERL';
use v5.40;
use async;
use XPerl::Task::Backend::Libuv;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
no warnings qw(experimental::builtin redefine);
alarm 20;
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
my $mode = shift;
socketpair(my $handle, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($handle);
my $root = async sub () {
    my $shutdown;
    {
        local $ENV{XPERL_UV_SHUTDOWN_FAULT} = $mode;
        $shutdown = XPerl::Task::Backend::Libuv::shutdown_task($stream);
    }
    if ($mode eq 'submit') {
        # A synchronous rejection has no native effect, even before its
        # result is delivered to the task waiting for shutdown.
        await XPerl::Task::Backend::Libuv::write_task($stream, 'x');
        my $byte;
        sysread($peer, $byte, 1) == 1 && $byte eq 'x' or die 'output stayed reserved';
    }
    eval { await $shutdown };
    my $error = ${^ERROR_OBJ};
    die 'lost shutdown error' unless $error->has_diagnostic('ERROR_ASYNC_IO_LIBUV',
        operation => 'shutdown', uv_name => $mode eq 'submit' ? 'ENOMEM' : 'EIO',
        transferred => 0, progress_known => 1);
    if ($mode eq 'callback') {
        eval { await XPerl::Task::Backend::Libuv::shutdown_task($stream) };
        die 'repeat hid callback failure' unless ${^ERROR_OBJ}->has_diagnostic(
            'ERROR_ASYNC_IO_LIBUV', operation => 'shutdown', uv_name => 'EIO');
        eval { await XPerl::Task::Backend::Libuv::write_task($stream, 'x') };
        die 'accepted shutdown reopened output' unless ${^ERROR_OBJ}->has_diagnostic(
            'ERROR_ASYNC_IO_LIBUV', operation => 'write', uv_name => 'EPIPE');
    }
    else {
        await XPerl::Task::Backend::Libuv::shutdown_task($stream);
    }
    sysread($peer, my $byte, 1) == 0 or die 'shutdown did not produce EOF';
    syswrite($peer, 'r') == 1 or die $!;
    die 'shutdown lost input' unless await XPerl::Task::Backend::Libuv::read_task($stream, 1) eq 'r';
};
run($root->());
die 'shutdown retained requests' if XPerl::Async::IO::UV::_stats()->[0];
XPerl::Task::Backend::Libuv::_reset();
print "$mode:typed:retired:input\n";
PERL
for my $mode (qw(submit callback)) {
    open my $run, '-|', $^X, "-I$directory/lib", "-I$core/lib", '-e', $shutdown_program, $mode
        or die $!;
    my $output = do { local $/; <$run> };
    close $run;
    is($?, 0, "shutdown recovers after $mode failure");
    is($output, "$mode:typed:retired:input\n", 'shutdown failure preserves ownership and input');
}
my $withdraw_program = <<'PERL';
use v5.40;
use async;
use XPerl::Task::Backend::Libuv;
no warnings qw(experimental::builtin redefine);
alarm 20;
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
my $now = 100;
local *XPerl::Task::_now = sub { $now };
pipe(my $reader, my $writer) or die $!;
my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, 1);
my $write;
my $source_error;
local $SIG{__EXCEPT__} = sub ($error) {
    $source_error //= $error if $error->has_diagnostic('ERROR_ASYNC_IO_LIBUV');
};
my $root = async sub () {
    $write = XPerl::Task::Backend::Libuv::timeout_write_task($stream, 'x' x (1024 * 1024), 1);
    $now = 102;
    $ENV{XPERL_UV_WITHDRAW_FAULT} = 1;
    return await $write;
};
my $ok = eval { run($root->()); 1 };
my $error = ${^ERROR_OBJ};
delete $ENV{XPERL_UV_WITHDRAW_FAULT};
die 'lost withdrawal context' if $ok || !$error->has_diagnostic('ERROR_ASYNC_IO_LIBUV',
    operation => 'write', uv_name => 'EIO', progress_known => 0, errno => 0);
die 'replaced preparation failure' unless builtin::refaddr($source_error) == builtin::refaddr($error);
eval { $write->result };
die 'published unfinished timeout' unless ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED');
XPerl::Task::Backend::Libuv::close_stream($stream);
XPerl::Task::Backend::Libuv::_pump(0);
die 'withdrawal retained native work' if XPerl::Async::IO::UV::_stats()->[0];
XPerl::Task::Backend::Libuv::_reset();
print "withdraw:typed:unknown:retired\n";
PERL
open my $withdraw, '-|', $^X, "-I$directory/lib", "-I$core/lib", '-e', $withdraw_program or die $!;
my $withdraw_output = do { local $/; <$withdraw> };
close $withdraw;
is($?, 0, 'failed native withdrawal keeps the preparation exception');
is($withdraw_output, "withdraw:typed:unknown:retired\n", 'withdrawal failure preserves unknown progress');
done_testing();
