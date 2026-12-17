#!./perl

BEGIN {
    @INC = -f './TestInit.pm' ? ('.') : ('..');
}
use TestInit qw(T);
use strict;
use warnings;
require './t/test.pl';
require './t/porting/diag_fixture.pl';

plan('no_plan');

{
    open my $perl_h, '<', 'perl.h' or die "Cannot read perl.h: $!";
    local $/;
    my $perl_h_source = <$perl_h>;
    close $perl_h or die "Cannot close perl.h: $!";
    like( $perl_h_source,
        qr/#define PERL_K_UNRELIABLE_READERS\s+\\\n\s+"Reader count sampled without its mutex; it may have changed: "/,
        'lock diagnostics describe the sampled reader count uncertainty in words' );
    unlike( $perl_h_source,
        qr/aTHX, mutex, "\?", \(mutex\)->readers_count/,
        'lock panic calls do not use a bare question mark for reader count uncertainty' );
    open my $perldiag_h, '<', 'perldiag.h'
      or die "Cannot read perldiag.h: $!";
    my $perldiag_h_source = <$perldiag_h>;
    close $perldiag_h or die "Cannot close perldiag.h: $!";
    like( $perldiag_h_source,
        qr/#define PERL_DIAG_FORMAT_ERROR_SYSTEM_PLATFORM_VMS_IDENTITY_RIGHTS_LIST_LENGTH_INCONSISTENT .*RIGHTSLIST byte lengths \(required=.*buffer=/,
        'VMS startup panic keeps an allocation-free labeled length format' );
}

my $default_hvname = {
    name       => 'role',
    type       => 'text',
    format_str => 'PERL_HvNAMEf_DEFAULT',
    pass       => 'PERL_HvNAMEfARG_DEFAULT',
    default    => '"(unknown)"',
};
ok( helper_parameter_eligible($default_hvname),
    'prefixed HvNAME default format remains eligible for a shared helper' );
my ( $default_format, $default_value ) = parameter_formatting(
    $default_hvname, ['ma_role'], { shared_helper => 1, default_argument => 'ma_default' }
);
is( $default_value, '&ma_default',
    'prefixed HvNAME default pass selects the helper fallback argument' );
like( $default_format, qr/PERL_HvNAMEf_DEFAULT/,
    'prefixed HvNAME default format reaches the family formatter' );

my $render_format = fixture_diagnostic( 'BOOTSTRAP_FORMAT', 9001, 'value' );
$render_format->{emit} =
  { api => 'RENDER', format_macro => 'PERL_DIAG_FORMAT_BOOTSTRAP_FORMAT', format_macro_chunks => 1 };
my $render_header = fixture_header($render_format);
like(
    $render_header,
    qr/^#define PERL_DIAG_FORMAT_BOOTSTRAP_FORMAT "Value %" "s"$/m,
    'render-only entries expose a catalog-derived static format for constrained output'
);
like(
    $render_header,
    qr/^#define PERL_DIAG_FORMAT_BOOTSTRAP_FORMAT_TEXT_0 "Value "$/m,
    'allocation-free output derives literal pieces from the complete template'
);
like(
    $render_header,
    qr/^#define PERL_DIAG_FORMAT_BOOTSTRAP_FORMAT_TEXT_1 ""$/m,
    'literal pieces retain an empty trailing segment'
);
$render_format->{message}{templates}{en} = '%%{literal} %{value} %%';
my $escaped_render_header = fixture_header($render_format);
like(
    $escaped_render_header,
    qr/^#define PERL_DIAG_FORMAT_BOOTSTRAP_FORMAT_TEXT_0 "%\{literal\} "$/m,
    'literal chunks preserve escaped placeholder-shaped text'
);
like(
    $escaped_render_header,
    qr/^#define PERL_DIAG_FORMAT_BOOTSTRAP_FORMAT_TEXT_1 " %"$/m,
    'allocation-free literal chunks contain single percent characters'
);
like(
    $render_header,
    qr/^#define PERL_FORMAT_BOOTSTRAP_FORMAT\(language, values\)/m,
    'the static format retains the ordinary render-only interface'
);

my $aligned_rows  = render_struct_rows( [ [ 1, 'x' ], [ 1234, 'abcd' ] ] );
my @aligned_lines = split /\n/, $aligned_rows;
is( index( $aligned_lines[0], 'x' ), index( $aligned_lines[1], 'abcd' ), 'text columns start at the same position' );
is(
    index( $aligned_lines[0], '1,' ) + 2,
    index( $aligned_lines[1], '1234,' ) + 5,
    'numeric columns align to the right edge of the longest cell'
);
like( $aligned_lines[0], qr/1, {2}x/, 'numeric commas retain two trailing spaces' );
is( render_struct_rows( [] ), '', 'an empty initializer list renders no rows' );
my $compact_rows = render_struct_rows( [ [ 1, 'x' ] ] );
is( index( $compact_rows, 'x' ), 10, 'the formatter uses only the cell width and separator spacing' );
my $enum_rows = render_enum_rows(
    [ [ 'FIRST', 0 ], [ 'SECOND_WITH_A_LONG_IMPLICIT_NAME', '' ], [ 'THIRD', 'FIRST + 2' ], [ 'FOURTH', 12345 ] ] );
like( $enum_rows, qr/^    FIRST\s+=\s+0,/m, 'enum assignments use aligned columns' );
like(
    $enum_rows,
    qr/^    SECOND_WITH_A_LONG_IMPLICIT_NAME,$/m,
    'implicit enum values remain unpadded despite their longer names'
);
like( $enum_rows, qr/^    THIRD\s+=\s+FIRST \+ 2,/m, 'enum expressions use the same formatter' );
like( $enum_rows, qr/^    FOURTH\s+=\s+12345,/m,     'enum numeric values use the same formatter' );
my @enum_lines = split /\n/, $enum_rows;
is(
    index( $enum_lines[0], '=' ),
    index( $enum_lines[2], '=' ),
    'only explicit enum assignments set the left-column width'
);
my $column_error;
eval { numeric_columns( [ ['value'], [ 'another', 'cell' ] ] ); 1 } or $column_error = $@;
like( $column_error, qr/inconsistent generated column count/, 'the formatter rejects inconsistent row column counts' );
my $constant_rows = render_constant_definitions(
    [
        [ 'static const char short_name[]',  '"short"' ],
        [ 'static const char longer_name[]', '"a much longer literal"' ],
    ]
);
my @constant_lines = split /\n/, $constant_rows;
is(
    index( $constant_lines[0], '=' ),
    index( $constant_lines[1], '=' ),
    'constant definitions align their assignment operators'
);
like( $constant_lines[0], qr/"short";$/, 'constant literals are not padded before the semicolon' );
my @wrap_values    = map { "diag_selector_value$_" } 1 .. 12;
my $wrapped_values = wrap_initializer_values( \@wrap_values );
my @wrapped_names  = $wrapped_values =~ /diag_selector_value[0-9]+/g;
is( join( ' ', @wrapped_names ), join( ' ', @wrap_values ), 'wrapped initializers preserve value order' );
ok( !grep( { length($_) > 100 } split /\n/, $wrapped_values ), 'initializer lines fit within 100 columns' );
is( wrap_initializer_values( [] ), '', 'an empty value list emits no initializer text' );

my $shared = fixture_diagnostic( 'SHARED_TEXT', 50, 'value' );
$shared->{message}{templates} = { en => 'Shared %{value}', fr => 'Shared %{value}' };
my $duplicate = fixture_diagnostic( 'DUPLICATE_TEXT', 60, 'other' );
$duplicate->{message}{templates}{en} = 'Shared %{other}';
my $shared_data = fixture_data( $shared, $duplicate );
my @texts       = $shared_data =~ /^static const char (perl_diag_template_text_[0-9a-f]+)\[\]\s+= "Shared %1\$s";$/gm;
is( scalar @texts, 1, 'identical English positional text is shared across diagnostics' );
my @references = $shared_data =~
  /\{\s+perl_diag_(?:shared_text|duplicate_text)_number,\s+UINT64_C\(\s*0\),\s+(perl_diag_template_text_[0-9a-f]+),\s+1,\s+\d+\s+\}/g;
is( scalar @references,       2,                              'English template cases reference the shared text' );
is( join( ',', @references ), join( ',', ( $texts[0] ) x 2 ), 'English cases use the same constant' );
my $shared_fr_data = fixture_pack_data( 'fr', $shared, $duplicate );
my @french_references = $shared_fr_data =~
  /\{\s+perl_diag_(?:shared_text|duplicate_text)_number,\s+UINT64_C\(\s*0\),\s+(perl_diag_template_text_[0-9a-f]+),\s+1,\s+\d+\s+\}/g;
is( scalar @french_references, 1, 'the French pack emits its own translated case' );
is( $french_references[0], $texts[0], 'identical English and French pack text shares its digest name' );
is( $texts[0],                'perl_diag_template_text_' . substr( sha256_hex('Shared %1$s'), 0, 8 ), 'names use SHA-256 prefixes' );

my $collisions = template_text_names(
    {
        first  => '12345678aa' . ( '0' x 54 ),
        second => '12345678ab' . ( '0' x 54 ),
        third  => '12345678b' . ( '0' x 55 ),
    }
);
is( $collisions->{first},  'perl_diag_template_text_12345678aa', 'hash prefixes extend repeatedly until distinct' );
is( $collisions->{second}, 'perl_diag_template_text_12345678ab', 'both colliding prefixes extend' );
is( $collisions->{third},  'perl_diag_template_text_12345678b',  'a resolved prefix needs no further digits' );
my $collision_error;
eval { template_text_names( { first => '0' x 64, second => '0' x 64 } ); 1 }
  or $collision_error = $@;
like( $collision_error, qr/same SHA-256 digest/, 'a full SHA-256 collision stops generation' );

my @sort_templates =
  ( 'zebra %{value}', '(Apple %{value})', 'a-B %{value}', '%{value} Banana', 'apple %{value}', 'Apple %{value}' );
my @sort_diagnostics;

for my $index ( 0 .. $#sort_templates ) {
    my $diag = fixture_diagnostic( "SORT_$index", 70 + $index, 'value' );
    $diag->{message}{templates}{en} = $sort_templates[$index];
    push @sort_diagnostics, $diag;
}
my $sorted_data  = fixture_data(@sort_diagnostics);
my @sorted_texts = $sorted_data =~ /^static const char perl_diag_template_text_[0-9a-f]+\[\]\s+= "([^"\n]*)";$/gm;
is(
    join( '\n', @sorted_texts ),
    join( '\n', '%1$s Banana', '(Apple %1$s)', 'a-B %1$s', 'Apple %1$s', 'apple %1$s', 'zebra %1$s' ),
    'templates use case-insensitive text order with original text breaking ties'
);
