use strict;
use warnings;
use Config;
use ExtUtils::MakeMaker;

my %options = map { /\A(\w+)=(.*)\z/ ? ($1 => $2) : () } @ARGV;
my $available = $Config{osname} eq 'linux' && ($options{LINKTYPE} // 'dynamic') ne 'static';
if ($available) {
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

my @sources = qw(
    src/fs-poll.c src/idna.c src/inet.c src/random.c src/strscpy.c
    src/strtok.c src/thread-common.c src/threadpool.c src/timer.c
    src/uv-common.c src/uv-data-getter-setters.c src/version.c
    src/unix/async.c src/unix/core.c src/unix/dl.c src/unix/fs.c
    src/unix/getaddrinfo.c src/unix/getnameinfo.c src/unix/loop-watcher.c
    src/unix/loop.c src/unix/pipe.c src/unix/poll.c src/unix/process.c
    src/unix/random-devurandom.c src/unix/signal.c src/unix/stream.c
    src/unix/tcp.c src/unix/thread.c src/unix/tty.c src/unix/udp.c
    src/unix/proctitle.c src/unix/linux.c src/unix/procfs-exepath.c
    src/unix/random-getrandom.c src/unix/random-sysctl-linux.c
);
my $xs_base = $available ? 'UV' : 'UV_unavailable';
my @objects = "$xs_base\$(OBJ_EXT)";
our @vendor_rules;
our $vendor_flags = $Config{ccflags} . ' -std=gnu11 -fno-strict-aliasing'
    . ' -fvisibility=hidden -DUV_EXTERN=extern -DUV_STATIC -D_GNU_SOURCE'
    . ' -U_POSIX_C_SOURCE -D_POSIX_C_SOURCE=200112L'
    . ' -U_FILE_OFFSET_BITS -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE'
    . ' -Wall -Wextra -Wstrict-prototypes -Wno-unused-parameter';
$vendor_flags .= ' -D__ASAN__=1 -fno-omit-frame-pointer' if $Config{ccflags} =~ /-fsanitize=address/;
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
WriteMakefile(
    NAME => 'XPerl::Async::IO::UV',
    VERSION_FROM => 'lib/XPerl/Async/IO/UV.pm',
    XS => {"$xs_base.xs" => "$xs_base.c"},
    OBJECT => join(' ', @objects),
    INC => $available ? '-Ilibuv/include -Ilibuv/src -I../..' : '-I../..',
    DEFINE => $available ? '-D_GNU_SOURCE -DUV_STATIC' : '',
    LIBS => $available ? ['-lpthread -ldl -lrt -lm'] : [],
    # Owner-thread cleanup can outlive the interpreter that loaded us.
    # Its pthread destructor must remain callable until that thread exits.
    LDDLFLAGS => $Config{lddlflags} . ($available ? ' -Wl,-z,nodelete' : ''),
    MAN3PODS => {},
    depend => {"$xs_base\$(OBJ_EXT)" => 'Makefile ' . join(' ', @headers,
        $available ? ('../../xperl_task_publish.h', 'process_native.h') : ())},
    clean => {FILES => 'UV.c UV_unavailable.c uv_build_probe.log uv_build_probe* uv_*$(OBJ_EXT)'},
);

sub MY::postamble {
    my $rules = "\nUV_VENDOR_FLAGS = $vendor_flags\n\n";
    for my $entry (@vendor_rules) {
        my ($object, $source, @dependencies) = @$entry;
        $rules .= "$object: Makefile $source @dependencies\n";
        $rules .= "\t\$(CC) \$(INC) \$(UV_VENDOR_FLAGS) \$(CCCDLFLAGS) \$(OPTIMIZE) -c $source -o $object\n\n";
    }
    return $rules;
}
