use strict;
use warnings;
use Config;
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;
use Test::More;

plan skip_all => 'requires Linux with per-thread POSIX locales'
    unless $^O eq 'linux' && $Config{useithreads} && ${^SAFE_LOCALES}
        && $Config{d_duplocale} && $Config{usedl}
        && $Config{ccflags} !~ /-DNO_(?:POSIX_2008_LOCALE|LOCALE)\b/;
plan skip_all => 'requires an ordinary dynamic loader environment'
    if $ENV{LD_PRELOAD} || $Config{ccflags} =~ /-fsanitize=/;

require ExtUtils::CBuilder;
my $builder = ExtUtils::CBuilder->new(quiet => 1);
plan skip_all => 'requires a C compiler' unless $builder->have_compiler;
my $dir = File::Spec->rel2abs(tempdir(CLEANUP => 1));
my $object = $builder->compile(
    source => "$FindBin::Bin/locale_dup_failure.c",
    object_file => "$dir/dup$Config{obj_ext}",
);
my $library = $builder->link(objects => $object, lib_file => "$dir/dup.so",
                             extra_linker_flags => '-ldl');

local $ENV{LD_PRELOAD} = $library;
local $ENV{PERL_TEST_FAIL_DUPLOCALE};
delete $ENV{PERL_TEST_FAIL_DUPLOCALE};
my $status = system $^X, (map { "-I$_" } grep { !ref } @INC), '-e', <<'CHILD';
use POSIX qw(LC_ALL);
use XS::APItest ();
XS::APItest::global_locale::switch_to_global_and_setlocale(LC_ALL, "C.UTF-8")
    or exit 77;
{
    local $ENV{PERL_TEST_FAIL_DUPLOCALE} = 1;
    eval { XS::APItest::global_locale::sync_locale() };
    die "expected locale duplication to fail\n" unless $@;
}
# sync_locale reports whether libc was using the global locale on entry.
exit(XS::APItest::global_locale::sync_locale() ? 0 : 1);
CHILD
plan skip_all => 'requires the C.UTF-8 locale' if $status == 77 << 8;
is($status, 0, 'failed locale duplication leaves the thread in its entry locale');
done_testing();
