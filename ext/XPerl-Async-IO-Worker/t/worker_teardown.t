use strict;
use warnings;
use Config;
use Test::More;
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;
use Text::ParseWords qw(shellwords);

plan skip_all => 'requires Linux dynamic interposition' unless $^O eq 'linux';
plan skip_all => 'requires native resolver and event services' unless eval {
    require XPerl::Async::IO::Worker;
    require XPerl::Async::IO::UV;
    XPerl::Async::IO::Worker::_available(1) && XPerl::Async::IO::Worker::_sigpipe_available()
        && XPerl::Async::IO::UV::_available();
};
my $core = File::Spec->rel2abs("$FindBin::Bin/../../..");
my $library = "$core/$Config{libperl}";
plan skip_all => 'requires static libperl in the core build tree'
    unless $Config{libperl} =~ /\.a\z/ && -f $library && -f "$core/perl.h";
require ExtUtils::CBuilder;
my $builder = ExtUtils::CBuilder->new(quiet => 1);
plan skip_all => 'requires a C compiler' unless $builder->have_compiler;
my $directory = File::Spec->rel2abs(tempdir(DIR => '.', CLEANUP => 1));
my $shim = $builder->compile(
    source => "$FindBin::Bin/delayed_resolver.c",
    object_file => "$directory/delayed_resolver$Config{obj_ext}",
);
$shim = $builder->link(
    objects => $shim, module_name => 'ResolverProbe',
    lib_file => "$directory/delayed_resolver.$Config{dlext}",
    extra_linker_flags => ['-ldl'],
);
my $object = $builder->compile(
    source => "$FindBin::Bin/worker_teardown.c", include_dirs => [$core],
    object_file => "$directory/worker_teardown$Config{obj_ext}",
);
my $executable = $builder->link_executable(
    objects => [$object, $library], exe_file => "$directory/worker_teardown$Config{exe_ext}",
    extra_linker_flags => [shellwords($Config{libs}), shellwords($Config{ccdlflags}), '-ldl'],
);
my @preload;
if ($Config{ccflags} =~ /-fsanitize=address/) {
    # Match this executable's runtime. Clang may link ASan statically even
    # when its compiler finds an unrelated GCC libasan on the system.
    open my $dependencies, '-|', 'ldd', $executable or die $!;
    while (<$dependencies>) {
        my $runtime;
        if (/^\s*(?:libasan\.so\S*|libclang_rt\.asan\S*)\s+=>\s+(\S+)/) {
            $runtime = $1;
        }
        elsif (m{^\s*(/\S*/(?:libasan\.so\S*|libclang_rt\.asan\S*))\s+\(}) {
            $runtime = $1;
        }
        else { next }
        die "Cannot load sanitizer runtime $runtime" unless -f $runtime;
        push @preload, $runtime;
    }
    close $dependencies or die 'Cannot inspect the sanitizer runtime';
}
push @preload, $shim;
push @preload, $ENV{LD_PRELOAD} if length($ENV{LD_PRELOAD} // '');
local $ENV{LD_PRELOAD} = join ':', @preload;
local $ENV{XPERL_REPLACEMENT_FILE} = "$core/t/op/async_disk.t";
for my $mode (qw(disk dns)) {
    open my $run, '-|', $executable, "-I$core/lib", $mode or die $!;
    my $output = do {local $/; <$run>};
    close $run;
    is($?, 0, "a blocked $mode worker can outlive its interpreter and a replacement");
    my $name = $mode eq 'dns' ? 'DNS' : 'disk';
    is($output, "late $name completion survives interpreter replacement\n",
        "late $mode retirement leaves the replacement interpreter usable");
}
done_testing();
