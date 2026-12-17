#!./perl

BEGIN {
    @INC = -f './TestInit.pm' ? ('.') : ('..');
}
use TestInit qw(T);
use strict;
use warnings;
require './t/test.pl';
require './t/porting/diag_fixture.pl';
require './regen/diag_translate.pm';

plan('no_plan');

for my $wide_position ( 0 .. 2 ) {
    my @names = qw(first second third);
    splice @names, $wide_position, 1, 'wide';
    my $layout_fixture = {
        code                => "WIDE_POSITION_$wide_position",
        message_selectors   => \@names,
        selector_definitions => [
            map { { name => $_, wide => $_ eq 'wide' ? 1 : undef } } @names
        ],
    };
    my $layout = Diag::Migration::selector_packed_layout($layout_fixture);
    is( $layout->{shifts}[$wide_position], 48,
        "wide selector at position $wide_position uses the top two packed bytes" );
}

my $two_wide = {
    code => 'TWO_WIDE_FIXTURE',
    message_selectors => [qw(first second)],
    selector_definitions => [ { name => 'first', wide => 1 }, { name => 'second', wide => 1 } ],
};
eval { Diag::Migration::selector_packed_layout($two_wide) };
like( $@, qr/more than one wide selector/, 'two wide selector fields are rejected' );
my $wide_plus_seven = {
    code => 'TOO_MANY_WIDE_FIXTURE',
    message_selectors => [qw(wide one two three four five six seven)],
    selector_definitions => [
        { name => 'wide', wide => 1 },
        map { { name => $_ } } qw(one two three four five six seven),
    ],
};
eval { Diag::Migration::selector_packed_layout($wide_plus_seven) };
like( $@, qr/more than seven selectors/, 'a wide selector cannot be combined with seven narrow fields' );
my $eight_narrow = {
    code => 'EIGHT_NARROW_FIXTURE',
    message_selectors => [qw(one two three four five six seven eight)],
    selector_definitions => [ map { { name => $_ } } qw(one two three four five six seven eight) ],
};
eval { Diag::Migration::selector_packed_layout($eight_narrow) };
like( $@, qr/more than seven selectors/, 'eight narrow selector fields are rejected' );
my $seven_narrow = {
    code => 'SEVEN_NARROW_FIXTURE',
    message_selectors => [qw(one two three four five six seven)],
    selector_definitions => [ map { { name => $_ } } qw(one two three four five six seven) ],
};
my $seven_layout = Diag::Migration::selector_packed_layout($seven_narrow);
is( join( ',', @{ $seven_layout->{shifts} } ), '0,8,16,24,32,40,48',
    'narrow-only diagnostics keep the seven-byte layout' );
my @six_narrow_names = qw(one two three four five six);
my $max_wide_layout = Diag::Migration::selector_packed_layout(
    {
        code => 'MAXIMUM_WIDE_FIXTURE',
        message_selectors => [ 'wide', @six_narrow_names ],
        selector_definitions => [
            { name => 'wide', wide => 1 }, map { { name => $_ } } @six_narrow_names,
        ],
    }
);
is( join( ',', @{ $max_wide_layout->{shifts} } ), '48,0,8,16,24,32,40',
    'six narrow selectors fit beside one wide selector' );
my $wide_plural_layout = Diag::Migration::selector_packed_layout(
    {
        code => 'WIDE_PLURAL_FIXTURE',
        message_selectors => [ 'wide', 'count' ],
        selector_definitions => [
            { name => 'wide', wide => 1 }, { name => 'count', plural => 'cardinal' },
        ],
    }
);
is( join( ',', @{ $wide_plural_layout->{shifts} } ), '48,0',
    'a plural selector can remain adjacent to a wide selector' );

my $wide_plural_diag = fixture_diagnostic( 'WIDE_WITH_PLURAL_FIXTURE', 9104, 'value' );
$wide_plural_diag->{message}{args} = [
    { name => 'wide_kind', type => 'text', format_str => 's' },
    { name => 'count', type => 'uv', format_str => 'UVuf' },
    { name => 'value', type => 'text', format_str => 's' },
];
$wide_plural_diag->{message}{selectors} = [
    { name => 'wide_kind', source => 'wide_kind', values => ['large'], wide => 1 },
    { name => 'count', source => 'count', plural => 'cardinal' },
];
$wide_plural_diag->{message}{templates}{en} = {
    '*' => { one => 'One %{value}', '*' => '%{count} values %{value}' },
};
my $wide_plural_data = fixture_data($wide_plural_diag);
like( $wide_plural_data,
    qr/\{\s+"wide_kind",\s+\d+,\s+perl_diag_selector_domain_9104_0_id,[^\n]*1,\s+16,\s+48,/,
    'generated wide descriptor uses the top U16 field beside a plural selector' );
like( $wide_plural_data,
    qr/\{\s+"count",\s+1,\s+0,[^\n]*6,\s+8,\s+0,\s+"cardinal"/,
    'generated plural descriptor uses a local domain at shift zero' );
like( $wide_plural_data,
    qr/Perl_diag_plural_selector_en_9104_1\(pTHX_ U16 language, UV n\)/,
    'plural resolution remains generated when a wide selector is present' );

my @wide_values = map { sprintf 'v%05d', $_ } 1 .. 65535;
my $wide_diag = fixture_diagnostic( 'WIDE_SELECTOR_FIXTURE', 9102, 'value' );
$wide_diag->{message}{args} = [
    { name => 'selector', type => 'text', format_str => 's' },
    { name => 'value', type => 'text', format_str => 's' },
];
$wide_diag->{message}{selectors} = [
    { name => 'selector', source => 'selector', values => [qw(alpha beta)], wide => 1 },
];
Diag::Migration::normalize_diagnostic_schema($wide_diag);
my $wide_canonical = Diag::Migration::canonical_diagnostic_schema($wide_diag);
is( $wide_canonical->{message}{selectors}[0]{wide}, 1,
    'canonical translation schema preserves the wide selector declaration' );

my $nested_wide = fixture_diagnostic( 'NESTED_WIDE_SELECTOR_FIXTURE', 9105, 'value' );
$nested_wide->{message}{args} = [
    { name => 'context', type => 'text', format_str => 's', selector_values => [qw(none operation)] },
    { name => 'operation_selector', type => 'text', format_str => 's', internal => 1 },
    { name => 'value', type => 'text', format_str => 's' },
];
$nested_wide->{message}{selectors} = [
    { name => 'context', source => 'context', values => [qw(none operation)] },
    { name => 'operation', source => 'operation_selector', values => [qw(add)], wide => 1 },
];
Diag::Migration::normalize_diagnostic_schema($nested_wide);
my $nested_canonical = Diag::Migration::canonical_diagnostic_schema($nested_wide);
is( join( ',', map { $_->{name} } @{ $nested_canonical->{message}{selectors} } ),
    'context,operation', 'canonical schema retains selector order before a nested wide selector' );
my $nested_reload = fixture_diagnostic( 'NESTED_WIDE_SELECTOR_FIXTURE', 9105, 'value' );
$nested_reload->{message} = $nested_canonical->{message};
Diag::Migration::normalize_diagnostic_schema($nested_reload);
is( join( ',', @{ $nested_reload->{message_selectors} } ), 'context,operation',
    'wide selector nesting round-trips through the canonical catalog schema' );

my $wide_fingerprint = Diag::Translation::source_fingerprint(
    { languages => {}, plural_rules => {} }, $wide_diag, 'fr'
);
{
    local $wide_diag->{selector_definitions}[0]{wide} = 0;
    isnt( Diag::Translation::source_fingerprint(
            { languages => {}, plural_rules => {} }, $wide_diag, 'fr'
        ), $wide_fingerprint,
        'translation provenance fingerprints the selector field width' );
}
$wide_diag = fixture_diagnostic( 'WIDE_SELECTOR_FIXTURE', 9102, 'value' );
$wide_diag->{message}{args} = [
    { name => 'selector', type => 'text', format_str => 's' },
    { name => 'narrow', type => 'text', format_str => 's' },
    { name => 'value', type => 'text', format_str => 's' },
];
$wide_diag->{message}{selectors} = [
    { name => 'selector', source => 'selector', values => \@wide_values, wide => 1 },
    { name => 'narrow', source => 'narrow', values => [qw(n0 n1)] },
];
$wide_diag->{message}{templates}{en} = {
    '*' => { '*' => 'Wildcard %{selector} %{value}' },
    v00255 => { '*' => 'Value 255 %{selector} %{value}' },
    v00256 => {
        '*'  => 'Value 256 %{selector} %{value}',
        n0   => 'Value 256 n0 %{selector} %{value}',
    },
    v00257 => { '*' => 'Value 257 %{selector} %{value}' },
    v00511 => { '*' => 'Value 511 %{selector} %{value}' },
    v00512 => { '*' => 'Value 512 %{selector} %{value}' },
    v65535 => { '*' => 'Value 65535 %{selector} %{value}' },
};
my $wide_data = fixture_data($wide_diag);
like( $wide_data, qr/UINT64_C\(\s*0x00ff000000000000\)/,
    'wide value ID 255 occupies the low octet of the top U16 field' );
like( $wide_data, qr/UINT64_C\(\s*0x0100000000000000\)/,
    'wide value ID 256 is packed as the exact 0x0100 top field' );
like( $wide_data, qr/UINT64_C\(\s*0x0100000000000001\)/,
    'wide values combine with a narrow selector in its mapped low byte' );
like( $wide_data, qr/UINT64_C\(\s*0x0101000000000000\)/,
    'wide value ID 257 differs from exact ID 256 in the second octet' );
like( $wide_data, qr/UINT64_C\(\s*0x01ff000000000000\)/,
    'wide value ID 511 preserves both packed octets' );
like( $wide_data, qr/UINT64_C\(\s*0x0200000000000000\)/,
    'wide value ID 512 carries into the high packed octet' );
like( $wide_data, qr/UINT64_C\(\s*0xffff000000000000\)/,
    'wide value ID 65535 uses the maximum U16 value without truncation' );
like( $wide_data, qr/\{\s+"selector",\s+0,\s+perl_diag_selector_domain_9102_0_id,[^\n]*65535,\s+16,\s+48,/,
    'generated wide descriptor records its full domain count, width, and packed shift' );
like( $wide_data, qr/\{\s+"narrow",\s+1,\s+perl_diag_selector_domain_9102_1_id,[^\n]*2,\s+8,\s+0,/,
    'generated narrow descriptor keeps its relative order and mapped shift' );
my $expected_wide_key_order =
  '0x0100000000000001,0x00ff000000000000,0x0100000000000000,0x0101000000000000,'
  . '0x01ff000000000000,0x0200000000000000,0xffff000000000000,0x0000000000000000';
my @wide_key_order = $wide_data =~
  /^\s*\{\s+perl_diag_wide_selector_fixture_number,\s+UINT64_C\(\s*(0x[0-9a-f]+|0)\),/mg;
is( join( ',', @wide_key_order ), $expected_wide_key_order,
    'case order uses logical specificity then the full packed numeric key' );

my @too_many_wide_values = ( @wide_values, 'v99999' );
my $overflow_layout = {
    code => 'WIDE_OVERFLOW_FIXTURE',
    number => 9103,
    message_selectors => ['selector'],
    selector_definitions => [
        { name => 'selector', source => 'selector', values => \@too_many_wide_values, wide => 1 },
    ],
    params => [ { name => 'selector' } ],
};
eval { build_selector_layouts( [$overflow_layout] ) };
like( $@, qr/more than 65535 values/, 'a wide selector with 65,536 values is rejected' );

my $conditional_selector = {
    message_selectors => [ 'mode', 'kind' ],
    params            => [
        { name => 'mode', selector_values => [ 'alpha', 'zeta' ] },
        { name => 'kind', selector_values => { zeta => ['zulu'], alpha => ['beta'] } },
    ],
};
is( join( ' ', @{ Diag::Migration::selector_values_for( $conditional_selector, 1, ['*'] ) } ),
    'beta zulu', 'wildcard selector domains traverse branches in sorted key order' );
