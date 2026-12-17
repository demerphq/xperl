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

sub fixture_array {
    my ( $source, $name ) = @_;
    my ($body) = $source =~ /^static const \w+ \Q$name\E\[\] = \{\n(.*?)^\};/ms;
    die "Missing generated array $name" unless defined $body;
    return $body;
}

# New diagnostic numbers append even when their codes sort before older ones.
my $first  = fixture_diagnostic( 'Z_OLD', 10, 'first' );
my $second = fixture_diagnostic( 'M_OLD', 20, 'second' );
my $added  = fixture_diagnostic( 'A_NEW', 30, 'third' );
my $before = fixture_data( $first, $second );
my $after  = fixture_data( $first, $second, $added );

my $before_pairs = fixture_array( $before, 'perl_diag_param_metadata' );
my $after_pairs  = fixture_array( $after,  'perl_diag_param_metadata' );
like( $before_pairs, qr/"first".*"second"/s, 'parameter definitions follow diagnostic numbers' );
is( substr( $after_pairs, 0, length $before_pairs ),
    $before_pairs, 'a new alphabetically earlier code preserves existing parameter definitions' );

my @before_ids = fixture_array( $before, 'perl_diag_param_ids' ) =~ /\b(\d+)\s*,/g;
my @after_ids  = fixture_array( $after,  'perl_diag_param_ids' ) =~ /\b(\d+)\s*,/g;
is(
    join( ',', @after_ids[ 0 .. $#before_ids ] ),
    join( ',', @before_ids ),
    'a new diagnostic preserves existing parameter-ID lists'
);
is( scalar @after_ids, scalar(@before_ids) + 1, 'the new parameter ID is appended' );

my @packed_input = (
    { diagnostic => { code => 'LONG', number => 10 },      ids => [ 1, 2, 3, 4 ] },
    { diagnostic => { code => 'TIE_LATE', number => 30 },  ids => [ 7, 8, 9, 10 ] },
    { diagnostic => { code => 'TIE_EARLY', number => 20 }, ids => [ 5, 6, 7, 8 ] },
    { diagnostic => { code => 'DUP', number => 40 },       ids => [ 1, 2, 3, 4 ] },
    { diagnostic => { code => 'MIDDLE', number => 50 },    ids => [ 2, 3 ] },
    { diagnostic => { code => 'PREFIX', number => 60 },    ids => [ 1, 2 ] },
    { diagnostic => { code => 'APPEND', number => 70 },    ids => [ 11, 12 ] },
    { diagnostic => { code => 'EMPTY', number => 80 },     ids => [] },
);
my ( $packed_ids, $packed_offsets ) = pack_metadata_id_sequences( \@packed_input );
is(
    join( ',', @$packed_ids ),
    '0,1,2,3,4,5,6,7,8,7,8,9,10,11,12',
    'longest parameter lists pack first with number-ordered ties'
);
is( $packed_offsets->{LONG}{offset},      1,  'a new list starts after reserved zero' );
is( $packed_offsets->{DUP}{offset},       1,  'duplicate lists reuse the existing span' );
is( $packed_offsets->{MIDDLE}{offset},    2,  'contained lists reuse an interior span' );
is( $packed_offsets->{PREFIX}{offset},    1,  'contained prefixes reuse their span' );
is( $packed_offsets->{TIE_EARLY}{offset}, 5,  'equal length lists order by diagnostic number' );
is( $packed_offsets->{TIE_LATE}{offset},  9,  'later equal length lists follow earlier ones' );
is( $packed_offsets->{APPEND}{offset},    13, 'unmatched lists append to the shared stream' );
is( $packed_offsets->{EMPTY}{offset},     0,  'empty lists use reserved offset zero' );
is( $packed_offsets->{EMPTY}{count},      0,  'empty lists have zero parameters' );
my ( $packed_ids_again, $packed_offsets_again ) = pack_metadata_id_sequences( \@packed_input );
is( join( ',', @$packed_ids_again ), join( ',', @$packed_ids ), 'packing is deterministic' );
is(
    join( ';', map { join ',', $_, @{ $packed_offsets->{$_} }{qw(offset count)} } sort keys %$packed_offsets ),
    join( ';',
        map { join ',', $_, @{ $packed_offsets_again->{$_} }{qw(offset count)} } sort keys %$packed_offsets_again ),
    'packed offsets are deterministic'
);

my @input_diags = (
    { code => 'INPUT_LONG',   number => 9106 },
    { code => 'INPUT_REUSE',  number => 9107 },
    { code => 'INPUT_SUFFIX', number => 9108 },
    { code => 'INPUT_EMPTY',  number => 9109 },
);
my $input_analysis = {
    INPUT_LONG => {
        parameters => {
            captured_params => [
                {
                    name   => 'joined',
                    type   => 'text',
                    inputs => [ { name => 'length', type => 'iv' }, { name => 'text', type => 'text' } ],
                },
                { name => 'suffix', type => 'text', inputs => [ { name => 'text', type => 'text' } ] },
            ],
        },
    },
    INPUT_REUSE => {
        parameters => {
            captured_params => [
                {
                    name   => 'joined',
                    type   => 'text',
                    inputs => [ { name => 'length', type => 'iv' }, { name => 'text', type => 'text' } ],
                },
                { name => 'suffix', type => 'text', inputs => [ { name => 'text', type => 'text' } ] },
            ],
        },
    },
    INPUT_SUFFIX => {
        parameters => {
            captured_params =>
              [ { name => 'suffix', type => 'text', inputs => [ { name => 'text', type => 'text' } ] }, ],
        },
    },
    INPUT_EMPTY => { parameters => { captured_params => [] } },
};
my ( $input_metadata, $input_ranges, $input_offsets ) = collect_input_metadata( \@input_diags, $input_analysis );
is( scalar @$input_metadata,                3, 'repeated compound raw-input rows share direct metadata spans' );
is( join( ',', @{ $input_metadata->[1] } ), 'length,iv', 'compound input order starts with its length' );
is( join( ',', @{ $input_metadata->[2] } ), 'text,text', 'compound input order retains its text value' );
is( scalar @$input_ranges,                  3,     'repeated parameter-range sequences share direct metadata spans' );
is( join( ',', @{ $input_ranges->[1] } ),   '1,2', 'compound input range points to both raw inputs' );
is( join( ',', @{ $input_ranges->[2] } ),   '2,1', 'contained raw-input sequence points to its shared row' );
is(
    $input_offsets->{INPUT_LONG}{offset},
    $input_offsets->{INPUT_REUSE}{offset},
    'diagnostics with the same parameter layout share their input-range span'
);
is( $input_offsets->{INPUT_SUFFIX}{offset}, 2, 'a contained diagnostic range reuses the suffix of a packed span' );
is( $input_offsets->{INPUT_EMPTY}{offset},  0, 'a diagnostic with no parameters uses the reserved zero offset' );
is( $input_offsets->{INPUT_EMPTY}{count},   0, 'a diagnostic with no parameters adds no range rows' );

like( fixture_array( $after, 'perl_diag_param_ids' ),
    qr/^ {7}0,/m, 'the reserved parameter ID uses a four-character field' );
like(
    fixture_array( $after, 'perl_diag_param_ids' ),
    qr/^ {7}1, {4}2, {4}3,/m,
    'parameter IDs are left padded to four characters'
);
my $literal = fixture_diagnostic( 'LITERAL', 40, 'unused' );
$literal->{message} = { templates => { en => 'Literal' }, args => [] };
my $literal_ids = fixture_array( fixture_data($literal), 'perl_diag_param_ids' );
like(
    $literal_ids,
    qr/\A    \/\* index 0 means no parameter metadata \*\/\n {7}0,\n\z/,
    'a parameter-free catalog emits only the reserved ID'
);

for my $code (qw(Z_OLD M_OLD)) {
    my ($old_row) = $before =~ /^(\s*\{ "\Q$code\E", .*),$/m;
    my ($new_row) = $after  =~ /^(\s*\{ "\Q$code\E", .*),$/m;
    ok( defined($old_row) && defined($new_row), "$code has metadata in both fixtures" );
    is( $new_row, $old_row, "$code retains its parameter offset and count" );
}

my $metadata = fixture_array( $after, 'perl_diag_metadata' );
like( $metadata, qr/"A_NEW".*"M_OLD".*"Z_OLD"/s, 'metadata keeps its code-sorted lookup order' );

my $before_header = fixture_header( $first, $second );
my $after_header  = fixture_header( $first, $second, $added );
like( $before_header, qr/enum perl_diag_index \{\n    perl_diag_index_none\s+=\s+0,/, 'the index enum reserves zero' );
unlike( $after_header, qr/^#define perl_diag_\w+_idx/m, 'diagnostic indexes are enum constants' );
like(
    $after_header,
    qr/perl_diag_a_new_idx,\n    perl_diag_m_old_idx,\n    perl_diag_z_old_idx,/,
    'implicit enum indexes retain metadata code order'
);

for my $code (qw(M_OLD Z_OLD)) {
    my $lower_code = lc $code;
    my ($old_line) = $before_header =~ /^(\s*perl_diag_\Q$lower_code\E_idx,)$/m;
    my ($new_line) = $after_header  =~ /^(\s*perl_diag_\Q$lower_code\E_idx,)$/m;
    is( $new_line, $old_line, "$code index declaration has no renumbering churn" );
}

my $before_cases = fixture_array( $before, 'perl_diag_template_cases_en' );
my $after_cases  = fixture_array( $after,  'perl_diag_template_cases_en' );
like(
    $after,
    qr/enum \{\n\s+perl_diag_template_no_template\s+=\s+0,\n\};/,
    'the reserved template offset has a shared name'
);
like(
    $after_cases,
    qr/\A    \/\* offset 0 means no template \*\/\n    \{\s+0,\s+UINT64_C\(\s*0\),\s+NULL,\s+0,\s+0\s+\},/,
    'template offset zero contains null data'
);
like(
    $after,
qr/perl_diag_template_start_en_10\s+=\s+1,\n    perl_diag_template_start_en_20,\n    perl_diag_template_start_en_30,\n    perl_diag_template_end_en,\n/,
    'single-row templates use implicit enum increments after reserved zero'
);
$before_cases =~ s/^.*terminates the last diagnostic's rows.*\n//m;
is( substr( $after_cases, 0, length $before_cases ),
    $before_cases, 'a new alphabetically earlier code preserves existing translation rows' );
like(
    $after_cases,
    qr/\{\s+perl_diag_z_old_number,.*\{\s+perl_diag_m_old_number,.*\{\s+perl_diag_a_new_number,/s,
    'translation rows use stable diagnostic numbers in number order'
);

my $large_number = fixture_data( fixture_diagnostic( 'WIDE_NUMBER', 70000, 'wide' ) );
like(
    $large_number,
    qr/\{\s+perl_diag_wide_number_number,\s+UINT64_C/,
    'translation row identity is not limited to a U16 metadata index'
);
like(
    fixture_header( fixture_diagnostic( 'WIDE_NUMBER', 70000, 'wide' ) ),
    qr/perl_diag_wide_number_number\s+=\s+70000,/,
    'symbolic diagnostic numbers preserve the stable catalog number'
);

for my $code (qw(M_OLD Z_OLD)) {
    my $lower_code = lc $code;
    my ($old_line) = $before_header =~ /^(\s*perl_diag_\Q$lower_code\E_number\s+=\s+\d+,)$/m;
    my ($new_line) = $after_header  =~ /^(\s*perl_diag_\Q$lower_code\E_number\s+=\s+\d+,)$/m;
    ok( defined($old_line), "$code has a symbolic catalog number" );
    is( $new_line, $old_line, "$code catalog number is stable after an insertion" );
}

my $selected = fixture_diagnostic( 'Z_SELECTED', 10, 'value' );
unshift @{ $selected->{message}{args} },
  {
    name            => 'mode',
    type            => 'text',
    format_str      => 's',
    selector_values => [qw(one two)],
  };
$selected->{message}{templates}{en} = { '*' => 'Mode %{value}' };
my $selected_before = fixture_data( $selected, $second, $added );
my $selected_more   = {
    %$selected,
    message => {
        %{ $selected->{message} }, templates => { en => { one => 'One %{value}', '*' => 'Mode %{value}' } },
    },
};
my $selected_after = fixture_data( $selected_more, $second, $added );
is(
    fixture_array( $selected_after,  'perl_diag_templates_en' ),
    fixture_array( $selected_before, 'perl_diag_templates_en' ),
    'adding an earlier translation case preserves all symbolic lookup rows'
);
like(
    $selected_after,
    qr/perl_diag_template_start_en_20\s+=\s+perl_diag_template_start_en_10 \+ 2,/,
    'multiple template rows require an explicit offset increment'
);
my ($old_offset) = $selected_before =~ /^(\s*perl_diag_template_start_en_30(?:\s+= [^\n]+)?,)$/m;
my ($new_offset) = $selected_after  =~ /^(\s*perl_diag_template_start_en_30(?:\s+= [^\n]+)?,)$/m;
is( $new_offset, $old_offset, 'a changed case count does not renumber offsets beyond its immediate successor' );

my $another_selector = fixture_diagnostic( 'A_SELECTED', 40, 'other' );
unshift @{ $another_selector->{message}{args} },
  {
    name            => 'mode',
    type            => 'text',
    format_str      => 's',
    selector_values => [qw(alpha beta)],
  };
$another_selector->{message}{templates}{en} = { '*' => 'Other %{other}' };
$another_selector->{message}{templates}{de} = { '*' => 'Other %{other}' };
my $new_domain = fixture_data( $selected, $second, $added, $another_selector );
like(
    $new_domain,
    qr/perl_diag_selector_values_[a-z]+_10_0\[\]\s+= \{\s+"one",\s+"two",\s+\};/,
    'selector value arrays contain strings in their configured order'
);
unlike( $new_domain, qr/diag_selector_one/, 'selector strings need no symbolic aliases' );
