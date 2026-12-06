use strict;
use warnings;
use Config;
use ExtUtils::MakeMaker;

my %options = map { /\A(\w+)=(.*)\z/ ? ($1 => $2) : () } @ARGV;
my $dynamic = ($options{LINKTYPE} // 'dynamic') ne 'static';

# Each supported target is a platform and toolchain we have run the
# native suites on. Everything else builds the unavailable stub, including
# Windows toolchains other than 64-bit MSVC 2022 or later in C mode.
my $linux = $Config{osname} eq 'linux' && $dynamic;
my $windows = $^O eq 'MSWin32' && $dynamic
    && $Config{cc} =~ /(?:\A|[\\\/])cl(?:\.exe)?\z/i
    && ($Config{ccversion} // '') =~ /\A(\d+)\.(\d+)/ && ($1 > 19 || ($1 == 19 && $2 >= 30))
    && $Config{ptrsize} == 8
    && $Config{ccflags} !~ /(?:\A|\s)[-\/]TP\b/;

my $available = $linux || $windows;
if ($linux) {
    open my $probe, '>', 'uv_build_probe.c' or die $!;
    print {$probe} <<'PROBE';
#if !defined(__linux__) || defined(__ANDROID__)
#error Unsupported native backend target
#endif
#include <stdatomic.h>
#include <linux/futex.h>
#include <sys/syscall.h>
#if !defined(SYS_futex) && !defined(SYS_futex_time64)
#error Missing Linux futex syscall
#endif
_Static_assert(sizeof(void *) >= 4, "unsupported pointer size");
_Static_assert(ATOMIC_INT_LOCK_FREE == 2 && sizeof(_Atomic int) == 4
               && _Alignof(_Atomic int) >= 4, "unsupported signal lock");
__attribute__((visibility("hidden"))) int xperl_uv_probe(void) { return 0; }
PROBE
    close $probe or die $!;
    my $command = "$Config{cc} $Config{ccflags} -std=gnu11 -fvisibility=hidden "
        . "-c uv_build_probe.c -o uv_build_probe$Config{obj_ext} >uv_build_probe.log 2>&1";
    $available = system($Config{sh}, '-c', $command) == 0;
    unlink 'uv_build_probe.c', "uv_build_probe$Config{obj_ext}";
}

my @common_sources = qw(
    src/fs-poll.c src/idna.c src/inet.c src/random.c src/strscpy.c
    src/strtok.c src/thread-common.c src/threadpool.c src/timer.c
    src/uv-common.c src/uv-data-getter-setters.c src/version.c
);
my @linux_sources = qw(
    src/unix/async.c src/unix/core.c src/unix/dl.c src/unix/fs.c
    src/unix/getaddrinfo.c src/unix/getnameinfo.c src/unix/loop-watcher.c
    src/unix/loop.c src/unix/pipe.c src/unix/poll.c src/unix/process.c
    src/unix/random-devurandom.c src/unix/signal.c src/unix/stream.c
    src/unix/tcp.c src/unix/thread.c src/unix/tty.c src/unix/udp.c
    src/unix/proctitle.c src/unix/linux.c src/unix/procfs-exepath.c
    src/unix/random-getrandom.c src/unix/random-sysctl-linux.c
);
# Upstream's CMakeLists.txt lists the same Windows sources.
my @windows_sources = qw(
    src/win/async.c src/win/core.c src/win/detect-wakeup.c src/win/dl.c
    src/win/error.c src/win/fs.c src/win/fs-event.c src/win/getaddrinfo.c
    src/win/getnameinfo.c src/win/handle.c src/win/loop-watcher.c
    src/win/pipe.c src/win/thread.c src/win/poll.c src/win/process.c
    src/win/process-stdio.c src/win/signal.c src/win/snprintf.c
    src/win/stream.c src/win/tcp.c src/win/tty.c src/win/udp.c
    src/win/util.c src/win/winapi.c src/win/winsock.c
);
my @sources = (@common_sources, $windows ? @windows_sources : @linux_sources);

my $xs_base = $available ? 'UV' : 'UV_unavailable';
my @objects = "$xs_base\$(OBJ_EXT)";
our @vendor_rules;
our ($vendor_flags, $vendor_output);
if ($windows) {
    # Use the core's flags so libuv shares Perl's C runtime and therefore
    # its descriptor table. Upstream's MSVC build adds the defines, UTF-8
    # source handling and the error for undeclared functions.
    $vendor_flags = $Config{ccflags}
        . ' -DWIN32_LEAN_AND_MEAN -D_WIN32_WINNT=0x0A00'
        . ' -D_CRT_DECLARE_NONSTDC_NAMES=0 -D_CRT_SECURE_NO_WARNINGS'
        . ' -utf-8 -we4013 -wd4100 -wd4127 -wd4201 -wd4206 -wd4210'
        . ' -wd4232 -wd4456 -wd4457 -wd4459 -wd4706 -wd4996';
    $vendor_output = '-Fo';
}
else {
    # UV_NO_LIBRARY_DESTRUCTOR: see the pool exit fix in README.vendor.
    $vendor_flags = $Config{ccflags} . ' -std=gnu11 -fno-strict-aliasing'
        . ' -fvisibility=hidden -DUV_EXTERN=extern -DUV_STATIC -D_GNU_SOURCE'
        . ' -U_POSIX_C_SOURCE -D_POSIX_C_SOURCE=200112L'
        . ' -U_FILE_OFFSET_BITS -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE'
        . ' -Wall -Wextra -Wstrict-prototypes -Wno-unused-parameter'
        . ' -DUV_NO_LIBRARY_DESTRUCTOR';
    $vendor_flags .= ' -D__ASAN__=1 -fno-omit-frame-pointer'
        if $Config{ccflags} =~ /-fsanitize=address/;
    $vendor_output = '-o ';
}
open my $list, '<', 'libuv/FILES' or die $!;
my @headers = map { chomp; "libuv/$_" } grep { /\.(?:h|inc|inl)\s*\z/ } <$list>;
close $list or die $!;
if ($available) {
    for my $source (@sources) {
        (my $object = $source) =~ s/[^A-Za-z0-9]/_/g;
        $object = "uv_$object\$(OBJ_EXT)";
        push @objects, $object;
        push @vendor_rules, [$object, "libuv/$source", @headers];
    }
}

# The Windows DLL exports only the symbols in MakeMaker's generated
# definition file, which names the boot function. libuv's own functions
# carry no export decoration unless BUILDING_UV_SHARED is defined.
my ($define, $libs, $lddlflags) = ('', [], $Config{lddlflags});
if ($linux && $available) {
    $define = '-D_GNU_SOURCE -DUV_STATIC';
    $libs = ['-lpthread -ldl -lrt -lm'];
    # Owner-thread cleanup can outlive the interpreter that loaded us.
    # Its pthread destructor must remain callable until that thread exits.
    # UV.xs pins the Windows DLL for the same reason.
    $lddlflags .= ' -Wl,-z,nodelete';
}
elsif ($windows) {
    $define = '-DUV_STATIC -D_WIN32_WINNT=0x0A00';
    $libs = ['-lws2_32 -liphlpapi -lpsapi -luserenv -ldbghelp -lole32'
        . ' -lshell32 -ladvapi32 -luser32 -lsynchronization'];
}

WriteMakefile(
    NAME => 'XPerl::Async::IO::UV',
    VERSION_FROM => 'lib/XPerl/Async/IO/UV.pm',
    XS => {"$xs_base.xs" => "$xs_base.c"},
    OBJECT => join(' ', @objects),
    INC => $available ? '-Ilibuv/include -Ilibuv/src -I../..' : '-I../..',
    DEFINE => $define,
    LIBS => $libs,
    LDDLFLAGS => $lddlflags,
    MAN3PODS => {},
    depend => {"$xs_base\$(OBJ_EXT)" => 'Makefile ' . join(' ', @headers,
        $available ? ('../../xperl_task_publish.h', 'process_native.h', 'xperl_uv_pool.h') : ())},
    clean => {FILES => 'UV.c UV_unavailable.c uv_build_probe.log uv_build_probe* uv_*$(OBJ_EXT)'},
);

sub MY::postamble {
    my $rules = "\nUV_VENDOR_FLAGS = $vendor_flags\n\n";
    for my $entry (@vendor_rules) {
        my ($object, $source, @dependencies) = @$entry;
        $rules .= "$object: Makefile $source @dependencies\n";
        $rules .= "\t\$(CC) \$(INC) \$(UV_VENDOR_FLAGS) \$(CCCDLFLAGS) \$(OPTIMIZE)"
            . " -c $source $vendor_output$object\n\n";
    }
    return $rules;
}
