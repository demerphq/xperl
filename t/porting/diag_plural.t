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

my $missing_plural_rule = fixture_diagnostic( 'MISSING_PLURAL_RULE', 9002, 'value' );
$missing_plural_rule->{message}{templates}{zz} = 'Unknown language %{value}';
eval { fixture_pack_data( 'zz', $missing_plural_rule ) };
like(
    $@,
    qr/language zz has no CARDINAL plural rule/,
    'new catalog languages require explicit configured plural rules'
);
my $plural_dispatch = fixture_data( fixture_diagnostic( 'PLURAL_DISPATCH', 9001, 'value' ) );
like(
    $plural_dispatch,
    qr/\(language\) == perl_diag_lang_en \? PERL_DIAG_PLURAL_CARDINAL_en\(n\) :/,
    'cardinal dispatch is generated from the catalog language registry'
);
like(
    $plural_dispatch,
    qr/\(language\) == perl_diag_lang_en \? PERL_DIAG_PLURAL_ORDINAL_en\(n\) :/,
    'ordinal dispatch uses the same language registry'
);

my $automatic_plural = fixture_diagnostic( 'AUTOMATIC_PLURAL', 9004, 'value' );
push @{ $automatic_plural->{message}{args} },
  { name => 'n',        type => 'uv', format_str => 'UVuf' },
  { name => 'position', type => 'uv', format_str => 'UVuf' };
$automatic_plural->{message}{selectors} = [
    { name => 'quantity', source => 'n',        plural => 'cardinal' },
    { name => 'rank',     source => 'position', plural => 'ordinal' },
];
$automatic_plural->{message}{templates} = {
    en => {
        '0' => { any => 'No %{value}' },
        one => { one => 'First %{value}', '*' => 'One %{value}' },
        any => 'Several %{value}',
    },
    fr => { '21' => { '3' => 'Exact %{value}' }, other => 'Autres %{value}', '*' => 'Valeurs %{value}' },
};
my ($automatic_diag) = @{ ( fixture_catalog($automatic_plural) )[0] };
is( scalar Diag::Migration::format_error($automatic_diag),
    undef, 'cardinal and ordinal selectors can share a diagnostic with language-specific cases' );
is(
    join( ',', @{ Diag::Migration::selector_values_for( $automatic_diag, 0, [] ) } ),
    'zero,one,two,few,many,other,0,21',
    'plural domain combines all standard forms with exact counts from every language'
);
is(
    join( ',', @{ Diag::Migration::selector_values_for( $automatic_diag, 1, [] ) } ),
    'zero,one,two,few,many,other,3',
    'each plural selector collects its own exact numbers across nested branches'
);
my $automatic_layout = Diag::Migration::template_parameter_layout($automatic_diag);
my ($automatic_display_params) = Diag::Migration::template_case_parameter_layout(
    $automatic_diag, 'Several %{value}' );
is( join( ',', map { $_->{name} } @$automatic_display_params ),
    'value', 'plural source counts need not be display parameters' );
is( join( ',', map { $_->{name} } @{ $automatic_layout->{canonical_params} } ),
    'value,n,position', 'plural sources stay in declared capture order' );
is( $automatic_layout->{stored_count}, 3, 'undisplayed plural sources remain available for later rendering' );
my $automatic_canonical = Diag::Migration::canonical_diagnostic_schema($automatic_diag);
is( $automatic_canonical->{message}{selectors}[1]{plural},
    'ordinal', 'normalization preserves the plural kind and source' );
ok( exists $automatic_canonical->{message}{templates}{en}{'*'}, 'any normalizes to the wildcard spelling' );
my $automatic_data = fixture_pack_data( 'fr', $automatic_plural );
like(
    $automatic_data,
    qr/\(n\) == UINT64_C\(21\) \? \(IV\)7 :/,
    'per-language plural callbacks map exact counts to local selector IDs'
);
like(
    $automatic_data,
    qr/PERL_STATIC_INLINE IV\nPerl_diag_plural_selector_fr_9004_0[\s\S]*?return PERL_DIAG_PLURAL_SELECTOR_fr_9004_0\(n\);/,
    'plural callback resolves exact counts in its language-local domain'
);
like(
    $automatic_data,
    qr/PERL_DIAG_PLURAL_ORDINAL_fr\(n\)/,
    'ordinal selector macros fall back to the language ordinal rule'
);
unlike( $automatic_data, qr/^#define (?:PLURAL_|DIAG_PLURAL_)/m, 'plural macro names use the PERL namespace' );
like(
    $automatic_data,
    qr/"quantity",\s+1,.*Perl_diag_plural_selector_fr_9004_0/,
    'cardinal metadata refers to the retained count slot'
);
like(
    $automatic_data,
    qr/"rank",\s+2,.*Perl_diag_plural_selector_fr_9004_1/,
    'ordinal metadata refers to its independent count slot'
);
{
    is(
        Diag::Migration::apply_translation_sets(
            [$automatic_diag],
            {
                target_language => 'fr',
                template_sets   => [
                    {
                        code         => 'AUTOMATIC_PLURAL',
                        number       => 9004,
                        source_cases => Diag::Migration::template_cases( $automatic_diag, 'en' ),
                        cases        => [
                            { selectors => [ '42',  'any' ], template => 'Exact %{value}' },
                            { selectors => [ 'any', 'any' ], template => 'Autres %{value}' },
                        ],
                    }
                ],
            }
        ),
        1,
        'translation import accepts a new exact count and the any fallback'
    );
    is(
        join( ',', @{ Diag::Migration::selector_values_for( $automatic_diag, 0, [] ) } ),
        'zero,one,two,few,many,other,0,42',
        'the shared domain reflects imported exact cases and removes obsolete ones'
    );
    ok( Diag::Migration::template_cases( $automatic_diag, 'fr' ),
        'selector ID caching does not retain a stale plural domain after import' );
}
eval { Diag::Migration::normalize_template_wildcards( { any => 'A', '*' => 'B' } ) };
like( $@, qr/both any and \* fallbacks/, 'duplicate fallback spellings are rejected' );
{
    local $automatic_diag->{selector_definitions}[0]{plural} = 'fractional';
    like(
        scalar Diag::Migration::format_error($automatic_diag),
        qr/invalid plural kind/,
        'unknown plural kinds are rejected'
    );
}
{
    local $automatic_diag->{params}[1]{type}       = 'iv';
    local $automatic_diag->{params}[1]{format_str} = 'IVdf';
    like(
        scalar Diag::Migration::format_error($automatic_diag),
        qr/simple unsigned integer/,
        'signed plural sources are rejected rather than silently converted'
    );
}

# Numeric labels use the existing selector matcher. They are plain strings,
# distinct from grammatical categories and the wildcard fallback.
my $plural_cases = fixture_diagnostic( 'PLURAL_CASES', 9003, 'value' );
unshift @{ $plural_cases->{message}{args} },
  {
    name            => 'form',
    type            => 'text',
    format_str      => 's',
    selector_values => [qw(0 21 zero one two few many other)],
  };
$plural_cases->{message}{templates} = {
    en => { '0'  => 'No values',      one => 'One %{value}',      '*' => 'Values %{value}' },
    fr => { '21' => 'Exact %{value}', one => 'Singular %{value}', '*' => 'Plural %{value}' },
};
my ($plural_diag) = @{ ( fixture_catalog($plural_cases) )[0] };
my $english_cases = Diag::Migration::template_cases( $plural_diag, 'en' );
my $french_cases  = Diag::Migration::template_cases( $plural_diag, 'fr' );
is( Diag::Migration::_matching_template_case( $plural_diag, $english_cases, ['0'] )->{template},
    'No values', 'bare numeric zero matches an exact selector case' );
is(
    Diag::Migration::_matching_template_case( $plural_diag, $french_cases, ['21'] )->{template},
    'Exact %{value}',
    'bare numeric 21 matches an exact selector case'
);
is(
    Diag::Migration::_matching_template_case( $plural_diag, $english_cases, ['other'] )->{template},
    'Values %{value}',
    'other falls through to a wildcard where no category case exists'
);
is(
    Diag::Migration::_matching_template_case( $plural_diag, $french_cases, ['one'] )->{template},
    'Singular %{value}',
    'languages use different cases from the shared selector domain'
);
like(
    fixture_data($plural_cases),
    qr/"0", "21", "few", "many", "one", "other", "two", "zero"/,
    'ordinary selector labels remain strings independent of local plural domains'
);

{
    my $rules         = { cardinal_rule_1 => '"one"', ordinal_rule_1 => '"other"' };
    my $configuration = { en              => { cardinal => 'cardinal_rule_1', ordinal => 'ordinal_rule_1' } };
    is( language_plural_rule( $configuration, $rules, 'en', 'CARDINAL' ),
        'cardinal_rule_1', 'language resolves its shared rule reference' );
    $configuration->{en}{cardinal} = 'cardinal_rule_99';
    eval { language_plural_rule( $configuration, $rules, 'en', 'CARDINAL' ) };
    like( $@, qr/references unknown CARDINAL plural rule/, 'unknown rule references are rejected' );
    $configuration->{en}{cardinal} = 'ordinal_rule_1';
    eval { language_plural_rule( $configuration, $rules, 'en', 'CARDINAL' ) };
    like( $@, qr/wrong plural rule kind/, 'cardinal and ordinal references cannot be interchanged' );
    eval { validate_plural_expression( 'cardinal_rule_1', '"invalid"' ) };
    like( $@, qr/invalid plural expression/, 'unknown plural categories are rejected' );
    eval { validate_plural_rule( 'cardinal_rule_1', { forms => ['one'], expression => '"other"' } ) };
    like( $@, qr/invalid plural form declaration/, 'rule forms must describe their expression' );
    eval { validate_plural_rule( 'cardinal_rule_1', { forms => ['*'], expression => '"other"' } ) };
    like( $@, qr/invalid plural form declaration/, 'a wildcard is not a grammatical form' );
    eval { validate_plural_rule( 'cardinal_rule_1', { forms => ['0'], expression => '"other"' } ) };
    like( $@, qr/invalid plural form declaration/, 'an exact numeric case is not a grammatical form' );
}
