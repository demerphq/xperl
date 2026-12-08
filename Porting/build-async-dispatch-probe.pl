use v5.40;
use Config;

my $output = shift // die "Usage: ./perl -Ilib Porting/build-async-dispatch-probe.pl DIRECTORY\n";
die "Run from a built Linux source tree with a GNU-compatible linker\n"
    unless !@ARGV && $^O eq 'linux' && -f 'ext/XPerl-Async-IO-UV/UV.o';

require Text::ParseWords;
require File::Spec;
require File::Path;
require File::Copy;
require XPerl::JSON;
require Digest::SHA;

my $directory = File::Spec->rel2abs($output);
mkdir($directory) or die "Cannot create fresh probe directory $directory: $!\n";
File::Path::make_path("$directory/lib/auto/XPerl/Async/IO/UV", "$directory/lib/XPerl/Async/IO");
my @compiler = Text::ParseWords::shellwords($Config{cc});
my @flags = Text::ParseWords::shellwords(
    "$Config{ccflags} $Config{cccdlflags} $Config{optimize}");
my @compile = (@compiler, @flags, '-std=gnu11', '-I.',
    '-Iext/XPerl-Async-IO-UV/libuv/include', '-c', 'Porting/async-dispatch-probe.c',
    '-o', "$directory/probe.o");
system(@compile) == 0 or die "Cannot compile dispatch probe: $?\n";

open my $makefile, '<', 'ext/XPerl-Async-IO-UV/Makefile' or die "Makefile: $!";
my ($objects) = map { /^OBJECT = (.*)$/ ? $1 : () } <$makefile>;
close $makefile or die $!;
die "Cannot find native object list\n" unless defined $objects;
$objects =~ s/\$\(OBJ_EXT\)/$Config{obj_ext}/g;
my @objects = map { "ext/XPerl-Async-IO-UV/$_" } split /\s+/, $objects;
die "Missing native object $_; run make first\n" for grep { !-f } @objects;
my $library = "$directory/lib/auto/XPerl/Async/IO/UV/UV.$Config{dlext}";
my @link = (Text::ParseWords::shellwords("$Config{ld} $Config{lddlflags}"),
    '-Wl,-z,nodelete', '-Wl,--wrap=uv_run', '-o', $library,
    @objects, "$directory/probe.o", qw(-lpthread -ldl -lrt -lm));
system(@link) == 0 or die "Cannot link dispatch probe: $?\n";
File::Copy::copy('ext/XPerl-Async-IO-UV/lib/XPerl/Async/IO/UV.pm', "$directory/lib/XPerl/Async/IO/UV.pm")
    or die "Cannot copy native module: $!";

sub digest ($path) {
    open my $file, '<', $path or die "$path: $!";
    binmode $file;
    return Digest::SHA->new(256)->addfile($file)->hexdigest;
}
open my $metadata, '>', "$directory/build.json" or die "build.json: $!";
print {$metadata} XPerl::JSON->new->canonical->pretty->encode({
    compile => \@compile, link => \@link,
    probe_sha256 => digest('Porting/async-dispatch-probe.c'),
    library_sha256 => digest($library),
    objects => {map { $_ => digest($_) } @objects},
});
close $metadata or die $!;
say "Built benchmark-only library in $directory/lib";
