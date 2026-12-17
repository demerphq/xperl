#!./perl

BEGIN {
    @INC = -f './TestInit.pm' ? ('.') : ('..');
}
use TestInit qw(T);
use strict;
use warnings;
require './t/test.pl';
require './t/porting/diag_fixture.pl';
our $CONF;

plan('no_plan');

# Class assignments are computed from shipped inputs, including new codes.
# The planning workbooks are derived review reports, not regeneration inputs.
{
    my $fixture = fixture_diagnostic( 'CLASS_MODEL_NEW_CODE', 65003, 'value' );
    my ($diagnostics) = fixture_catalog($fixture);
    my $model = Diag::Classes::build_model(
        $diagnostics, $CONF->{diagnostic_classes},
        Perl::Regen::Warnings::tree(), Diag::Migration::read_source('warnings.h')
    );
    is( $model->{by_code}{CLASS_MODEL_NEW_CODE}{proposed_class}, 'XPerl::Diagnostic::Error',
        'new catalog codes receive a class without a workbook edit' );
    is( $model->{classes}{'XPerl::Diagnostic::Warning::IO::Pipe'}{parent},
        'XPerl::Diagnostic::Warning::IO', 'warning classes honor the warning hierarchy' );
    is( $model->{classes}{'XPerl::Diagnostic::Warning::IO::Pipe'}{warning_symbol}, 'WARN_PIPE',
        'dynamic warning lookup preserves the canonical category-to-class mapping' );
    is( $model->{classes}{'XPerl::Diagnostic::Warning'}{warning_symbol}, 'WARN_ALL',
        'category zero explicitly maps to the Warning root' );

    my $classes = {
        'XPerl::DiagGroup' => {},
        'XPerl::Diagnostic' => { parent => 'XPerl::DiagGroup' },
        'XPerl::Diagnostic::Leaf' => { parent => 'XPerl::Diagnostic', leaf_only => 1 },
        'XPerl::Diagnostic::Leaf::Child' => { parent => 'XPerl::Diagnostic::Leaf' },
    };
    Diag::Classes::validate_classes($classes);
    is( $classes->{'XPerl::Diagnostic::Leaf::Child'}{leaf_only}, 1,
        'leaf-only restrictions are inherited outside the Note family' );
    $classes->{'XPerl::Diagnostic::Leaf::Child'}{leaf_only} = 0;
    eval { Diag::Classes::validate_classes($classes); 1 };
    like( $@, qr/weakens an inherited leaf restriction/, 'subclasses cannot weaken leaf-only restrictions' );
    $classes->{'XPerl::Diagnostic::Leaf::Child'}{leaf_only} = 1;
    $classes->{'XPerl::Diagnostic::Leaf::Child'}{parent} = 'XPerl::Diagnostic::Missing';
    eval { Diag::Classes::validate_classes($classes); 1 };
    like( $@, qr/Unknown diagnostic class/, 'unknown class parents are rejected' );
    $classes->{'XPerl::Diagnostic::Leaf::Child'}{parent} = 'XPerl::Diagnostic::Leaf::Child';
    eval { Diag::Classes::validate_classes($classes); 1 };
    like( $@, qr/Diagnostic class cycle/, 'class inheritance cycles are rejected' );
    $diagnostics->[0]{class} = 'XPerl::Diagnostic::Missing';
    eval {
        Diag::Classes::build_model( $diagnostics, $CONF->{diagnostic_classes},
            Perl::Regen::Warnings::tree(), Diag::Migration::read_source('warnings.h') );
        1;
    };
    like( $@, qr/Unknown class .* for CLASS_MODEL_NEW_CODE/, 'unknown explicit classes do not autovivify' );
}
