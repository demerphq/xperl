use strict;
use warnings;
use Config;
use ExtUtils::MakeMaker;

my $available = 0;
my $resolver = 0;
my $sigpipe = 0;
my $executable = 'worker_probe' . ($Config{_exe} // '');
if ($^O ne 'MSWin32' && $^O ne 'VMS') {
    # This runs under miniperl during a fresh core build. Keep the probe
    # independent of XS-backed build helpers such as IO::File.
    my $command = "$Config{cc} $Config{ccflags} $Config{ldflags} "
        . "worker_probe.c -o $executable -lpthread >worker_probe.log 2>&1";
    $available = system($Config{sh}, '-c', $command) == 0;
    if ($available) {
        $command = "$Config{cc} $Config{ccflags} $Config{ldflags} "
            . "-DXPERL_PROBE_RESOLVER worker_probe.c -o $executable -lpthread >>worker_probe.log 2>&1";
        $resolver = system($Config{sh}, '-c', $command) == 0;
        $command = "$Config{cc} $Config{ccflags} $Config{ldflags} "
            . "-DXPERL_PROBE_SIGPIPE worker_probe.c -o $executable -lpthread >>worker_probe.log 2>&1";
        $sigpipe = system($Config{sh}, '-c', $command) == 0;
    }
    unlink $executable;
}
WriteMakefile(
    NAME => 'XPerl::Async::IO::Worker',
    VERSION_FROM => 'lib/XPerl/Async/IO/Worker.pm',
    LIBS => $available ? ['-lpthread'] : [],
    DEFINE => ($available ? '-DXPERL_HAVE_NATIVE_WORKER ' : '')
        . ($resolver ? '-DXPERL_HAVE_NATIVE_RESOLVER ' : '')
        . ($sigpipe ? '-DXPERL_HAVE_SIGPIPE_GUARD' : ''),
    INC => '-I../..',
    OBJECT => 'Worker$(OBJ_EXT)',
    MAN3PODS => {},
    depend => {
        'Makefile' => 'worker_probe.c',
        'Worker$(OBJ_EXT)' => 'worker_native.h record_layer.h file_layer.h'
            . ' ../XPerl-Async-IO-UV/xperl_uv_pool.h',
    },
    clean => {FILES => "worker_probe.log $executable"},
);
