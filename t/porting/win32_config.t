#!./perl -w

use strict;
use warnings;
use Cwd qw(getcwd);
use File::Copy qw(copy);
use File::Spec::Functions qw(catdir catfile rel2abs);
use File::Temp qw(tempdir);

BEGIN {
    chdir '..' if -e './test.pl';
}

require './t/test.pl';
plan(4);

my $source = getcwd();
my $perl = rel2abs($^X);
my $win32 = catdir($source, 'win32');
my $scratch = tempdir(CLEANUP => 1);
for my $name (qw(cpan dist ext win32)) {
    my $directory = catdir($scratch, $name);
    mkdir $directory or die "Can't create $directory: $!";
}
copy('patchlevel.h', catfile($scratch, 'patchlevel.h'))
    or die "Can't copy patchlevel.h: $!";

sub win32_u64uf {
    my ($template) = @_;
    my $format;

    my $workdir = catdir($scratch, 'win32');
    chdir $workdir or die "Can't chdir to $workdir: $!";
    open my $fh, '-|', $perl, "-I$win32", '-I' . catdir($source, 'lib'),
        catfile($win32, 'config_sh.PL'), '--prebuilt',
        'SKIP_CCHOME_CHECK=1', 'cc=cc', 'static_ext=',
        'd_mymalloc=undef', 'cf_by=nobody', 'cf_email=nobody@example.invalid',
        'WIN64=undef', 'use64bitint=undef', 'uselongdouble=undef',
        'usequadmath=undef', 'useithreads=undef', 'usecplusplus=undef',
        catfile($win32, $template)
        or die "Can't run win32/config_sh.PL";

    while (<$fh>) {
        $format = $1 if /^sPRIu64='(.+)'$/;
    }
    close $fh or die "win32/config_sh.PL failed";
    chdir $source or die "Can't chdir to $source: $!";

    return $format;
}

is(win32_u64uf('config.vc'), '"I64u"',
   'the MSVC 32-bit configuration formats U64 with I64u');
is(win32_u64uf('config.gc'), '"I64u"',
   'the MinGW 32-bit configuration formats U64 with I64u');

for my $header (qw(config_H.vc config_H.gc)) {
    open my $fh, '<', "win32/$header"
        or die "Can't open win32/$header: $!";
    my $found = grep /^#define U64uf\s+"I64u"/, <$fh>;
    close $fh or die "Can't close win32/$header: $!";
    ok($found, "$header exports the Win32 U64 format");
}

# ex: set ts=8 sts=4 sw=4 et:
