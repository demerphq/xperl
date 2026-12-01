use 5.008001;
use strict;
use warnings;
use utf8;
use Config;
use ExtUtils::MakeMaker;

# The core keeps the Perl modules and native sources in one distribution.
# Include the generated XS source once, including when reconfiguring a build.
my %sources = map { $_ => 1 } glob('*.c');
$sources{'LibYAML.c'} = 1;
my $objects = join ' ', map {
    my $object = $_;
    $object =~ s/\.c$/$Config::Config{_o}/;
    $object;
} sort keys %sources;

WriteMakefile(
    NAME => 'YAML::XS::LibYAML',
    DISTNAME => 'YAML-LibYAML',
    VERSION_FROM => 'lib/YAML/XS/LibYAML.pm',
    ABSTRACT => 'Perl YAML Serialization using XS and libyaml',
    AUTHOR => 'Ingy döt Net <ingy@cpan.org>',
    LICENSE => 'perl',
    MIN_PERL_VERSION => '5.008001',
    CONFIGURE_REQUIRES => {'ExtUtils::MakeMaker' => 0},
    PREREQ_PM => {
        'B::Deparse' => 0, Exporter => 0, 'Scalar::Util' => 0,
        base => 0, constant => 0, strict => 0, warnings => 0,
    },
    TEST_REQUIRES => {
        'Devel::Peek' => 0, Encode => 0, 'File::Find' => 0,
        'File::Path' => 0, FindBin => 0, 'IO::File' => 0, 'IO::Pipe' => 0,
        'JSON::PP' => 0, 'Test::More' => '0.9', 'Test::Warnings' => 0,
        'Tie::Array' => 0, 'Tie::Hash' => 0, blib => 0, if => 0,
        lib => 0, utf8 => 0,
    },
    test => {TESTS => 't/*.t t/oop/*.t'},
    DEFINE => $^O eq 'MSWin32' ? '-DHAVE_CONFIG_H -DYAML_DECLARE_EXPORT' : '-DHAVE_CONFIG_H',
    LIBS => [''],
    INC => '-I.',
    OBJECT => $objects,
);
