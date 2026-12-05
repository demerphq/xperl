use strict;
use warnings;
use Config;
use Test::More;
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;
use XPerl::Async::IO::UV;

plan skip_all => 'requires the native backend' unless XPerl::Async::IO::UV::_available();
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
    source => "$FindBin::Bin/poll_oom.c", include_dirs => ["$extension/libuv/include"],
    object_file => "$directory/poll_oom$Config{obj_ext}",
    extra_compiler_flags => '-D_GNU_SOURCE -DUV_STATIC',
);
my $executable = $builder->link_executable(
    objects => [$object, @objects], exe_file => "$directory/poll_oom$Config{exe_ext}",
    extra_linker_flags => ['-lpthread', '-ldl', '-lrt', '-lm'],
);
open my $run, '-|', $executable or die $!;
my $output = do {local $/; <$run>};
close $run;
is($?, 0, 'native watch registration recovers from allocation failure');
is($output, "poll allocation failure preserves watches and permits retry\n",
    'both the existing and retried watches remain usable');
done_testing();
