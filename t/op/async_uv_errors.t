#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('XPerl/Async/IO/UV');
    skip_all_without_dynamic_extension('XPerl/Async/IO/Worker');
}
use v5.40;
use async;
use XPerl::Async::IO;
use POSIX ();
use Errno qw(EBADF EPERM ENOTCONN);
use Socket qw(AF_INET SOCK_STREAM pack_sockaddr_in inet_aton);
no warnings 'experimental::builtin';

skip_all('native readiness backend unavailable') unless XPerl::Task::_native_backend();
require Fcntl;
require XPerl::Task::Backend::Libuv;
alarm 60;

{
    pipe(my $reader, my $writer) or die $!;
    close $reader or die $!;
    eval { XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1) };
    my $diagnostic = ${^ERROR_OBJ}->find_diagnostic('ERROR_ASYNC_IO_FAILURE');
    ok($diagnostic && $diagnostic->operation eq 'adopt',
        'adopting a closed handle returns an I/O diagnostic');
    is($diagnostic ? $diagnostic->transferred : undef, 0,
        'closed-handle adoption has not transferred bytes');
    ok(!XPerl::Async::IO::UV::_has_service(), 'rejecting a closed handle does not create a native loop');
}

{
    my $id = XPerl::Async::IO::UV::_next_id();
    pipe(my $reader, my $writer) or die $!;
    my $closed = POSIX::dup(fileno($reader));
    die $! unless defined $closed && $closed >= 0;
    POSIX::close($closed) == 0 or die $!;
    eval { XPerl::Async::IO::UV::_adopt($id, $closed, 1) };
    my $diagnostic = ${^ERROR_OBJ}->find_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE');
    is($diagnostic ? $diagnostic->errno : undef, EBADF,
        'native adoption preserves descriptor identification errno');
    is($diagnostic ? $diagnostic->transferred : undef, 0,
        'failed descriptor identification has known zero transfer');
}

{
    socket(my $socket, AF_INET, SOCK_STREAM, 0) or die $!;
    eval { XPerl::Task::Backend::Libuv::adopt_duplicate($socket) };
    my $diagnostic = ${^ERROR_OBJ}->find_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE');
    is($diagnostic ? $diagnostic->errno : undef, ENOTCONN,
        'unconnected TCP adoption preserves getpeername errno');
    is($diagnostic ? $diagnostic->transferred : undef, 0,
        'unconnected TCP adoption has known zero transfer');
    ok(bind($socket, pack_sockaddr_in(0, inet_aton('127.0.0.1'))),
        'the original socket remains usable after adoption fails');
}

{
    package AdoptionTiedHandle;
    use overload 'bool' => sub { 0 }, fallback => 1;
    our $calls = 0;
    sub TIEHANDLE { bless {}, shift }
    sub FILENO { ++$calls; die 'tied FILENO must not run' }
}

{
    local *TIED_ADOPTION;
    tie *TIED_ADOPTION, 'AdoptionTiedHandle';
    for my $handle (\*TIED_ADOPTION, *TIED_ADOPTION{IO}) {
        eval { XPerl::Task::Backend::Libuv::adopt_duplicate($handle, 1) };
        my $diagnostic = ${^ERROR_OBJ}->find_diagnostic('ERROR_ASYNC_IO_FAILURE');
        ok($diagnostic && $diagnostic->operation eq 'adopt',
            'tied handles with false tie objects are rejected through the exception framework');
    }
    is($AdoptionTiedHandle::calls, 0, 'rejecting a tied handle does not call FILENO');
}

SKIP: {
    skip 'PerlIO::via is unavailable', 5 unless eval { require PerlIO::via; 1 };
    {
        package PerlIO::via::AdoptionReset;
        our $calls = 0;
        sub PUSHED { bless {}, shift }
        sub FILENO {
            XPerl::Async::IO::UV::_reset() if ++$calls == 2;
            return fileno($_[-1]);
        }
    }
    pipe(my $reader, my $writer) or die $!;
    binmode($reader, ':via(AdoptionReset)') or die $!;
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1);
    is($PerlIO::via::AdoptionReset::calls, 2,
        'adoption resolves the handle after the facade checks it');
    syswrite($writer, 'v') == 1 or die $!;
    is(run(XPerl::Task::Backend::Libuv::read_task($stream, 1)), 'v',
        'a FILENO callback can reset the service before native adoption');
    XPerl::Task::Backend::Libuv::close_stream($stream);
    my $fd = fileno($reader);
    ok(defined($fd) && $fd >= 0, 'adoption leaves the original layered handle open');

    {
        package PerlIO::via::AdoptionTie;
        our ($target, $calls);
        sub PUSHED { bless {}, shift }
        sub FILENO {
            my $fd = fileno($_[-1]);
            tie *$target, 'AdoptionTiedHandle' if ++$calls == 2;
            return $fd;
        }
    }
    pipe(my $tied_reader, my $tied_writer) or die $!;
    local $PerlIO::via::AdoptionTie::target = $tied_reader;
    local $PerlIO::via::AdoptionTie::calls = 0;
    binmode($tied_reader, ':via(AdoptionTie)') or die $!;
    eval { XPerl::Task::Backend::Libuv::adopt_duplicate($tied_reader, 1) };
    my $diagnostic = ${^ERROR_OBJ}->find_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE');
    is($diagnostic ? $diagnostic->errno : undef, EBADF,
        'adoption rejects a handle tied by its FILENO callback');
    is($AdoptionTiedHandle::calls, 0, 'layer conversion does not invoke the newly tied handle');
    untie *$tied_reader;
}

for my $phase (qw(next_id conversion)) {
    pipe(my $reader, my $writer) or die $!;
    my $fd = fileno($reader);
    my ($replacement_reader, $replacement_writer);
    my $replace = sub {
        close $reader or die $!;
        pipe($replacement_reader, $replacement_writer) or die $!;
        die 'replacement did not reuse the descriptor' unless fileno($replacement_reader) == $fd;
        return 1;
    };
    my $error;
    if ($phase eq 'next_id') {
        my $next = \&XPerl::Task::Backend::Libuv::_next_id;
        no warnings 'redefine';
        local *XPerl::Task::Backend::Libuv::_next_id = sub { $replace->(); $next->() };
        eval { XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1) };
        $error = ${^ERROR_OBJ};
    }
    else {
        {
            package AdoptionNumber;
            use overload '0+' => sub { $_[0]->() }, fallback => 1;
        }
        my $flag = bless $replace, 'AdoptionNumber';
        eval { XPerl::Task::Backend::Libuv::adopt_duplicate($reader, $flag) };
        $error = ${^ERROR_OBJ};
    }
    my $diagnostic = $error && $error->find_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE');
    is($diagnostic ? $diagnostic->errno : undef, EBADF,
        "$phase cannot redirect adoption to a reused descriptor");
    syswrite($replacement_writer, 'r') == 1 or die $!;
    my $byte;
    is(sysread($replacement_reader, $byte, 1), 1, "$phase leaves the replacement descriptor open");
    is($byte, 'r', "$phase leaves replacement input intact");
}

{
    pipe(my $reader, my $writer) or die $!;
    my $flag = bless sub { tie *$reader, 'AdoptionTiedHandle'; 1 }, 'AdoptionNumber';
    eval { XPerl::Task::Backend::Libuv::adopt_duplicate($reader, $flag) };
    my $error = ${^ERROR_OBJ};
    ok(defined tied(*$reader), 'argument conversion installs the tie');
    like("$error", qr/untied filehandle/,
        'native adoption rejects a handle tied during argument conversion');
    is($AdoptionTiedHandle::calls, 0, 'argument conversion cannot introduce a tied FILENO callback');
    untie *$reader;
}

{
    my $id = XPerl::Async::IO::UV::_next_id();
    pipe(my $reader, my $writer) or die $!;
    my $closed = POSIX::dup(fileno($reader));
    die $! unless defined $closed && $closed >= 0;
    POSIX::close($closed) == 0 or die $!;
    eval { XPerl::Async::IO::UV::_watch($id, $closed, 1) };
    my $diagnostic = XPerl::Async::IO::_diagnostic($@);
    ok($diagnostic && $diagnostic->code eq 'ERROR_ASYNC_IO_SYSTEM_FAILURE',
        'watch identification returns a structured system failure');
    is($diagnostic ? $diagnostic->errno : undef, EBADF,
        'identification retains the syscall errno');
    ok($diagnostic && !defined $diagnostic->transferred,
        'a native registration failure does not invent public byte progress');
}

SKIP: {
    # Windows Fcntl has no F_DUPFD, and Windows watches accept sockets only.
    skip(q{requires F_DUPFD and regular-file poll rejection}, 3) if $^O eq q{MSWin32};
    open my $file, '<', 'op/async_uv_errors.t' or die $!;
    my $spare = fcntl($file, Fcntl::F_DUPFD(), 3);
    die $! unless defined $spare;
    POSIX::close($spare) == 0 or die $!;
    eval { XPerl::Async::IO::UV::_watch(XPerl::Async::IO::UV::_next_id(), fileno($file), 1) };
    my $diagnostic = XPerl::Async::IO::_diagnostic($@);
    is($diagnostic ? $diagnostic->errno : undef, EPERM,
        'poll initialization retains the regular-file rejection errno');
    is(join(',', @{XPerl::Async::IO::UV::_stats()}[6, 7]), '0,0',
        'failed registration leaves no native watch or subscription');
    my $after = fcntl($file, Fcntl::F_DUPFD(), 3);
    die $! unless defined $after;
    is(0 + $after, 0 + $spare, 'poll initialization failure closes its duplicate');
    POSIX::close($after) == 0 or die $!;
}
XPerl::Async::IO::UV::_reset();

SKIP: {
    # Windows POSIX has no _SC_OPEN_MAX to bound the exhaustion loop.
    skip(q{requires POSIX _SC_OPEN_MAX}, 1) if $^O eq q{MSWin32};
    skip 'descriptor exhaustion requires a modest inherited limit', 1
        if POSIX::sysconf(POSIX::_SC_OPEN_MAX()) > 4096;
    my $description = 'failed stream duplication preserves the original handle and permits retry';
    fresh_perl_is(<<'PERL', 'adopt:typed:zero:reuse:retry', {}, $description);
use v5.40;
use async;
use XPerl::Async::IO;
use XPerl::Task::Backend::Libuv;
use POSIX ();
use Errno qw(EMFILE);
no warnings 'experimental::builtin';
alarm 20;
pipe(my $warm_reader, my $warm_writer) or die $!;
my $warm = XPerl::Task::Backend::Libuv::adopt_duplicate($warm_reader, 1);
XPerl::Task::Backend::Libuv::close_stream($warm);
XPerl::Task::Backend::Libuv::_pump_ready();
close $warm_reader or die $!;
close $warm_writer or die $!;
pipe(my $reader, my $writer) or die $!;
my @duplicates;
while (1) {
    my $fd = POSIX::dup(fileno($writer));
    last unless defined $fd && $fd >= 0;
    push @duplicates, $fd;
}
die 'expected descriptor exhaustion' unless $! == EMFILE;
eval { XPerl::Task::Backend::Libuv::adopt_duplicate($writer, 1) };
my $error = ${^ERROR_OBJ};
my $diagnostic = $error->find_diagnostic('ERROR_ASYNC_IO_SYSTEM_FAILURE');
die 'lost adoption errno or progress' unless $diagnostic
    && $diagnostic->errno == EMFILE && $diagnostic->operation eq 'adopt'
    && defined($diagnostic->transferred) && $diagnostic->transferred == 0;
syswrite($writer, 'o') == 1 or die $!;
my $byte;
sysread($reader, $byte, 1) == 1 && $byte eq 'o' or die 'original handle failed';
POSIX::close(pop @duplicates) == 0 or die $!;
my $retry = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, 1);
XPerl::Task::Backend::Libuv::close_stream($retry);
XPerl::Task::Backend::Libuv::_pump_ready();
POSIX::close($_) for @duplicates;
XPerl::Async::IO::UV::_reset();
print 'adopt:typed:zero:reuse:retry';
PERL
}

for my $mode (qw(cold warm)) {
    SKIP: {
        # The case writes through the public API, which needs a nonblocking pipe.
        skip(q{requires nonblocking pipes}, 1) if $^O eq q{MSWin32};
        skip 'descriptor exhaustion requires a modest inherited limit', 1
            if POSIX::sysconf(POSIX::_SC_OPEN_MAX()) > 4096;
        local $ENV{XPERL_UV_ERROR_CASE} = $mode;
        my $description = "$mode service exhaustion preserves progress and permits recovery";
        fresh_perl_is(<<'PERL', "$mode:typed:progress:continued:retry", {}, $description);
use v5.40;
use async;
use XPerl::Async::IO;
use XPerl::Task::Backend::Libuv;
use POSIX ();
use Errno qw(EMFILE);
no warnings 'experimental::builtin';
alarm 20;

my $warm = $ENV{XPERL_UV_ERROR_CASE} eq 'warm';
my $captured;
local $SIG{__EXCEPT__} = sub {
    my ($exception) = @_;
    $captured //= $exception if XPerl::Async::IO::_diagnostic($exception);
};
XPerl::Task::_native_backend();
XPerl::Task::_now();
XPerl::Async::IO::UV::_stats() if $warm;
pipe(my $reader, my $writer) or die $!;
binmode($writer, ':raw:pop') or die $!;
my @duplicates;
while (1) {
    my $fd = POSIX::dup(fileno($reader));
    last unless defined $fd && $fd >= 0;
    push @duplicates, $fd;
}
die "expected descriptor exhaustion: $!" unless $! == EMFILE;
my $payload = 'x' x (4 * 1024 * 1024);
my $root = async sub () {
    my $write = XPerl::Async::IO->write_all($writer, $payload);
    eval { await $write };
    return $@;
};
my $error = run($root->());
POSIX::close($_) for @duplicates;
my $diagnostic = XPerl::Async::IO::_diagnostic($error);
die 'missing typed errno' unless $diagnostic
    && $diagnostic->code eq 'ERROR_ASYNC_IO_SYSTEM_FAILURE'
    && $diagnostic->errno == EMFILE;
die 'native progress should be unknown' if defined $diagnostic->transferred;
die 'canonical hook lost the native cause' unless $captured
    && builtin::refaddr($captured->contents->[0]) == builtin::refaddr($diagnostic);
die 'native failure has no captured stack' unless @{$error->stack_trace};
my $expected = $warm ? 'libuv watch duplication' : 'libuv loop initialization';
die 'wrong failure stage' unless $diagnostic->operation eq $expected;
my $details = XPerl::Async::IO::_details($error);
die 'missing public operation' unless $details->{operation} eq 'write';
close $writer or die $!;
my $received = '';
while (1) {
    my $count = sysread($reader, my $bytes, 65536);
    die $! unless defined $count;
    last unless $count;
    $received .= $bytes;
}
die 'wrong write progress' unless length($received)
    && $details->{transferred} == length($received)
    && $received eq substr($payload, 0, length($received));
pipe(my $retry_reader, my $retry_writer) or die $!;
my $retry = async sub () {
    my $read = XPerl::Async::IO->read($retry_reader, 1);
    await XPerl::Task->delay(0);
    syswrite($retry_writer, 'r') == 1 or die $!;
    return await $read;
};
die 'registration did not recover' unless run($retry->()) eq 'r';
print "$ENV{XPERL_UV_ERROR_CASE}:typed:progress:continued:retry";
PERL
    }
}

alarm 0;
done_testing();
