use strict;
use warnings;
use Config;
use Test::More;
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;
use XPerl::Async::IO::UV;

plan skip_all => 'requires the native Linux backend' unless XPerl::Async::IO::UV::_available();
# The harness reaches libuv's Unix internals and injects faults through
# POSIX descriptors and the GNU linker.
plan skip_all => 'requires the Unix libuv backend and a POSIX harness' if $^O eq 'MSWin32';
my $extension = File::Spec->rel2abs("$FindBin::Bin/..");
my @objects = glob "$extension/uv_src_*$Config{obj_ext}";
plan skip_all => 'requires bundled libuv build objects' unless @objects;
require ExtUtils::CBuilder;
my $builder = ExtUtils::CBuilder->new(quiet => 1);
plan skip_all => 'requires a C compiler' unless $builder->have_compiler;
my $directory = tempdir(DIR => '.', CLEANUP => 1);
my $object = $builder->compile(
    source => "$FindBin::Bin/loop_init.c", include_dirs => ["$extension/libuv/include"],
    object_file => "$directory/loop_init$Config{obj_ext}",
    extra_compiler_flags => '-D_GNU_SOURCE -DUV_STATIC',
);
my $executable = $builder->link_executable(
    objects => [$object, @objects], exe_file => "$directory/loop_init$Config{exe_ext}",
    extra_linker_flags => ['-lpthread', '-ldl', '-lrt', '-lm'],
);
open my $run, '-|', $executable or die $!;
my $output = do {local $/; <$run>};
close $run;
plan skip_all => 'requires a usable descriptor limit' if $? == 77 << 8;
is($?, 0, 'native loop initialization recovers from descriptor exhaustion');
is($output, "loop initialization recovers and signal delivery survives fork\n",
    'retry and both fork states preserve signal delivery');

$object = $builder->compile(
    source => "$FindBin::Bin/signal_lock.c", include_dirs => ["$extension/libuv/include"],
    object_file => "$directory/signal_lock$Config{obj_ext}",
    extra_compiler_flags => '-D_GNU_SOURCE -DUV_STATIC',
);
$executable = $builder->link_executable(
    objects => [$object, @objects], exe_file => "$directory/signal_lock$Config{exe_ext}",
    extra_linker_flags => ['-lpthread', '-ldl', '-lrt', '-lm', '-Wl,--wrap=sigaction'],
);
for my $mode (qw(warm late contended)) {
    SKIP: {
        open $run, '-|', $executable, $mode or die $!;
        $output = do {local $/; <$run>};
        close $run;
        skip 'requires glibc with bounded atfork handler iteration', 2 if $? == 77 << 8;
        is($?, 0, "$mode signal locking survives concurrency and fork");
        like($output, qr/completed\n\z/, "$mode signal probe reaches completion");
    }
}
done_testing();
