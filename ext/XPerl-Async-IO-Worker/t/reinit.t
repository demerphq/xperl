use strict;
use warnings;
use Config;
use Test::More;
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;
use Text::ParseWords qw(shellwords);

plan skip_all => 'the static context regression requires a non-multiplicity build'
    if $Config{usemultiplicity};
plan skip_all => 'requires native workers' unless eval {
    require XPerl::Async::IO::Worker;
    XPerl::Async::IO::Worker::_available();
};
my $core = File::Spec->rel2abs("$FindBin::Bin/../../..");
my $library = "$core/$Config{libperl}";
plan skip_all => 'requires a static libperl in the core build tree'
    unless $Config{libperl} =~ /\.a\z/ && -f $library && -f "$core/perl.h";
require ExtUtils::CBuilder;
my $builder = ExtUtils::CBuilder->new(quiet => 1);
plan skip_all => 'requires a C compiler' unless $builder->have_compiler;

my $directory = tempdir(DIR => '.', CLEANUP => 1);
my $object = $builder->compile(
    source => "$FindBin::Bin/reinit.c", include_dirs => [$core],
    object_file => "$directory/reinit$Config{obj_ext}",
);
my $executable = $builder->link_executable(
    objects => [$object, $library], exe_file => "$directory/reinit$Config{exe_ext}",
    extra_linker_flags => [shellwords($Config{libs}), shellwords($Config{ccdlflags})],
);
open my $run, '-|', $executable, "-I$core/lib" or die $!;
my $output = do {local $/; <$run>};
close $run;
is($?, 0, 'both embedded interpreters complete their teardown');
is($output, "open\nopen\n", 'a later interpreter reopens the native service');
done_testing();
