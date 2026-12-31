#!./perl -w

$|=1;   # outherwise things get mixed up in output

BEGIN {
	chdir 't' if -d 't';
	require './test.pl';
    set_up_inc( qw '../lib ../ext/re' );
	eval 'require Config'; # assume defaults if this fails
}

skip_all_without_unicode_tables();

use strict;
use open qw(:utf8 :std);

# Show that it works when all warnings are enabled upon invocation.  This file
# includes tests that the default warnings are enabled by default, and the
# non-default ones aren't.
use warnings;
BEGIN { ${^WARNING_BITS} = undef }  # Kludge to restore default warnings

# NOTE:
# This file uses display_rx() from t/test.pl, which escapes
# non-printable codepoints and percentage symbols as non-standard
# "%x{01+aa+bc+02}" style sequences.  We do this as we may be testing
# malformed utf8 sequences or other non-printable characters which we
# want to distinguish from any actual regex pattern escape sequences,
# while at the same time we don't want to emit any non-printable
# sequences to a terminal as literals where they may cause problems.
# Thus "\x{01}" means the string contained six codepoints making up a
# normal "\x{...}" style escape sequence whereas "%x{01}" means the string
# contained a single codepoint and "%x{01+02}" means it contained two
# codepoints, etc. - Yves

# Kind of a kludge to mark warnings to be expected only if we are testing
# under "use re 'strict'"
my $only_strict_marker = ':expected_only_under_strict';

## If the markers used are changed (search for "MARKER1" in regcomp.c),
## update only these two regexs, and leave the {#} in the @death/@warning
## arrays below. The {#} is a meta-marker -- it marks where the marker should
## go.

sub fixup_expect ($$) {

    # Fixes up the expected results by inserting the boiler plate text.
    # Returns empty string if that is what is expected.  Otherwise, handles
    # either a scalar, turning it into a single element array; or a ref to an
    # array, adjusting each element.  If called in array context, returns an
    # array, otherwise the join of all elements.

    # The string $only_strict_marker will be removed from any expect line it
    # begins, and if $strict is not true, that expect line will be removed
    # from the output (hence won't be expected)

    my ($expect_ref, $strict) = @_;
    return "" if $expect_ref eq "";

    my @expect;
    if (ref $expect_ref) {
        @expect = @$expect_ref;
    }
    else {
        @expect = $expect_ref;
    }

    my @new_expect;
    foreach my $element (@expect) {
        $element =~ s/\{\#\}/in regex; marked by <-- HERE in/;
        $element =~ s/\{\#\}/ <-- HERE /;
        $element .= " at ";
        next if $element =~ s/ ^ $only_strict_marker \s* //x && ! $strict;
        push @new_expect, $element;
    }
    return wantarray ? @new_expect : join "", @new_expect;
}

sub add_markers {
    my ($element)= @_;
    $element =~ s/ at .* line \d+\.?\n$//;
    $element =~ s/in regex; marked by <-- HERE in/{#}/;
    $element =~ s/ <-- HERE /{#}/;
    return $element;
}

## Because we don't "use utf8" in this file, we need to do some extra legwork
## for the utf8 tests: Prepend 'use utf8' to the pattern, and mark the strings
## to check against as UTF-8, but for this all to work properly, the character
## 'ネ' (U+30CD) is required in each pattern somewhere as a marker.
##
## This also creates a second variant of the tests to check if the
## latin1 error messages are working correctly.  Because we don't 'use utf8',
## we can't tell if something is UTF-8 or Latin1, so you need the suffix
## '; no latin1' to not have the second variant.
my $l1   = "\x{ef}";
my $utf8 = "\x{30cd}";
utf8::encode($utf8);

sub mark_as_utf8 {
    my @ret;
    for (my $i = 0; $i < @_; $i += 2) {
        my $pat = $_[$i];
        my $msg = $_[$i+1];
        my $l1_pat = $pat =~ s/$utf8/$l1/gr;
        my $l1_msg;
        $pat = "use utf8; $pat";

        if (ref $msg) {
            $l1_msg = [ map { s/$utf8/$l1/gr } @$msg ];
            @$msg   = map { my $c = $_; utf8::decode($c); $c } @$msg;
        }
        else {
            $l1_msg = $msg =~ s/$utf8/$l1/gr;
            utf8::decode($msg);
        }
        push @ret, $pat => $msg;

        push @ret, $l1_pat => $l1_msg unless $l1_pat =~ /#no latin1/;
    }
    return @ret;
}

my $inf_m1 = ($Config::Config{reg_infty} || ((1<<31)-1)) - 1;
my $inf_p1 = $inf_m1 + 2;

my $B_hex = sprintf("\\x%02X", ord "B");
my $low_mixed_alpha = ('A' lt 'a') ? 'A' : 'a';
my $high_mixed_alpha = ('A' lt 'a') ? 'a' : 'A';
my $low_mixed_digit = ('A' lt '0') ? 'A' : '0';
my $high_mixed_digit = ('A' lt '0') ? '0' : 'A';

my $colon_hex = sprintf "%02X", ord(":");
my $tab_hex = sprintf "%02X", ord("\t");

# Key-value pairs of strings eval'd as patterns => warn/error messages that
# they should generate.  In some cases, the value is an array of multiple
# messages.  Some groups have the message(s) be default on; others, default
# off.  This can be overridden on an individual key basis by preceding the
# pattern string with either 'default_on' or 'default_off'
#
# The first set are those that should be fatal errors.

my $bug133423 = "(?[(?^:(?[\\\x00]))\\]\x00|2[^^]\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80])R.\\670";

my @death =
(
 '/[[=foo=]]/' => 'POSIX syntax [= =] is reserved for future extensions {#} m/[[=foo=]{#}]/',

 '/(?<= .*)/' =>  'Lookbehind longer than 255 not implemented in regex m/(?<= .*)/',

 '/(?<= a+)/' =>  'Lookbehind longer than 255 not implemented in regex m/(?<= a+)/',
 '/(?<= a{255})/' =>  'Lookbehind longer than 255 not implemented in regex m/(?<= a{255})/',
 '/(?<= a{0,255})/' =>  'Lookbehind longer than 255 not implemented in regex m/(?<= a{0,255})/',
 '/(?<= a{200}b{55})/' =>  'Lookbehind longer than 255 not implemented in regex m/(?<= a{200}b{55})/',

 '/(?<= x{1000})/' => 'Lookbehind longer than 255 not implemented in regex m/(?<= x{1000})/',
 '/(?<= (?&x))(?<x>x+)/' => 'Lookbehind longer than 255 not implemented in regex m/(?<= (?&x))(?<x>x+)/',

 '/(?@)/' => 'Sequence (?@...) not implemented {#} m/(?@{#})/',

 '/(?{ 1/' => 'Missing right curly or square bracket',

 '/(?(1x))/' => 'Switch condition not recognized {#} m/(?(1x{#}))/',
 '/(?(1x(?#)))/'=> 'Switch condition not recognized {#} m/(?(1x{#}(?#)))/',

 '/(?(1)/'    => 'Switch (?(condition)... not terminated {#} m/(?(1){#}/',
 '/(?(1)x/'    => 'Switch (?(condition)... not terminated {#} m/(?(1)x{#}/',
 '/(?(1)x|y/'    => 'Switch (?(condition)... not terminated {#} m/(?(1)x|y{#}/',
 '/(?(1)x|y|z)/' => 'Switch (?(condition)... contains too many branches {#} m/(?(1)x|y|{#}z)/',

 '/(?(x)y|x)/' => 'Unknown switch condition (?(...)) {#} m/(?(x{#})y|x)/',
 '/(?(??{}))/' => 'Unknown switch condition (?(...)) {#} m/(?(?{#}?{}))/',
 '/(?(?[]))/' => 'Unknown switch condition (?(...)) {#} m/(?(?{#}[]))/',
 '/(?(?<n>a)b|c)/' => 'Unknown switch condition (?(...)) {#} m/(?(?{#}<n>a)b|c)/',
 '/(?(?<n>)b|c)/' => 'Unknown switch condition (?(...)) {#} m/(?(?{#}<n>)b|c)/',
 '/(?(?\'n\'a)b|c)/' => 'Unknown switch condition (?(...)) {#} m/(?(?{#}\'n\'a)b|c)/',
 '/(?(?P<n>a)b|c)/' => 'Unknown switch condition (?(...)) {#} m/(?(?{#}P<n>a)b|c)/',

 '/(?/' => 'Sequence (? incomplete {#} m/(?{#}/',

 '/(?;x/' => 'Sequence (?;...) not recognized {#} m/(?;{#}x/',
 '/(?<;name>match)/' => 'Group name must start with a non-digit word character {#} m/(?<;{#}name>match)/',
 '/(?\ix/' => 'Sequence (?\...) not recognized {#} m/(?\{#}ix/',
 '/(?\mx/' => 'Sequence (?\...) not recognized {#} m/(?\{#}mx/',
 '/(?\:x/' => 'Sequence (?\...) not recognized {#} m/(?\{#}:x/',
 '/(?\=x/' => 'Sequence (?\...) not recognized {#} m/(?\{#}=x/',
 '/(?\!x/' => 'Sequence (?\...) not recognized {#} m/(?\{#}!x/',
 '/(?\<=x/' => 'Sequence (?\...) not recognized {#} m/(?\{#}<=x/',
 '/(?\<!x/' => 'Sequence (?\...) not recognized {#} m/(?\{#}<!x/',
 '/(?\>x/' => 'Sequence (?\...) not recognized {#} m/(?\{#}>x/',
 '/(?^-i:foo)/' => 'Sequence (?^-...) not recognized {#} m/(?^-{#}i:foo)/',
 '/(?^-i)foo/' => 'Sequence (?^-...) not recognized {#} m/(?^-{#}i)foo/',
 '/(?^d:foo)/' => 'Sequence (?^d...) not recognized {#} m/(?^d{#}:foo)/',
 '/(?^d)foo/' => 'Sequence (?^d...) not recognized {#} m/(?^d{#})foo/',
 '/(?^lu:foo)/' => 'Regexp modifiers "l" and "u" are mutually exclusive {#} m/(?^lu{#}:foo)/',
 '/(?^lu)foo/' => 'Regexp modifiers "l" and "u" are mutually exclusive {#} m/(?^lu{#})foo/',
'/(?da:foo)/' => 'Regexp modifiers "d" and "a" are mutually exclusive {#} m/(?da{#}:foo)/',
'/(?au)foo/' => 'Regexp modifiers "a" and "u" are mutually exclusive {#} m/(?au{#})foo/',
'/(?ad)foo/' => 'Regexp modifiers "a" and "d" are mutually exclusive {#} m/(?ad{#})foo/',
'/(?al)foo/' => 'Regexp modifiers "a" and "l" are mutually exclusive {#} m/(?al{#})foo/',
'/(?aau:foo)/' => 'Regexp modifiers "a" and "u" are mutually exclusive {#} m/(?aau{#}:foo)/',
'/(?aiad:foo)/' => 'Regexp modifiers "a" and "d" are mutually exclusive {#} m/(?aiad{#}:foo)/',
'/(?^aal:foo)/' => 'Regexp modifiers "a" and "l" are mutually exclusive {#} m/(?^aal{#}:foo)/',
'/(?ua)foo/' => 'Regexp modifiers "u" and "a" are mutually exclusive {#} m/(?ua{#})foo/',
'/(?laa)foo/' => 'Regexp modifiers "l" and "a" are mutually exclusive {#} m/(?la{#}a)foo/',
'/(?ud)foo/' => 'Regexp modifiers "u" and "d" are mutually exclusive {#} m/(?ud{#})foo/',
'/(?ul)foo/' => 'Regexp modifiers "u" and "l" are mutually exclusive {#} m/(?ul{#})foo/',
'/(?du)foo/' => 'Regexp modifiers "d" and "u" are mutually exclusive {#} m/(?du{#})foo/',
'/(?dl)foo/' => 'Regexp modifiers "d" and "l" are mutually exclusive {#} m/(?dl{#})foo/',
'/(?ld)foo/' => 'Regexp modifiers "l" and "d" are mutually exclusive {#} m/(?ld{#})foo/',
'/(?uu)foo/' => 'Regexp modifier "u" may not appear twice {#} m/(?uu{#})foo/',
'/(?dd)foo/' => 'Regexp modifier "d" may not appear twice {#} m/(?dd{#})foo/',
'/(?lil:foo)/' => 'Regexp modifier "l" may not appear twice {#} m/(?lil{#}:foo)/',
'/(?aaia:foo)/' => 'Regexp modifier "a" may appear a maximum of twice {#} m/(?aaia{#}:foo)/',
'/(?i-l:foo)/' => 'Regexp modifier "l" may not appear after the "-" {#} m/(?i-l{#}:foo)/',

 '/((x)/' => 'Unmatched ( {#} m/({#}(x)/',
 '/{(}/' => 'Unmatched ( {#} m/{({#}}/',    # [perl #127599]

 "/x{$inf_p1}/" => "Quantifier in {,} bigger than $inf_m1 {#} m/x{$inf_p1\{#}}/",
 "/x{$inf_p1,}/" => "Quantifier in {,} bigger than $inf_m1 {#} m/x{$inf_p1\{#},}/",
 "/x{01,2}/" => "Invalid quantifier in {,} {#} m/x{01{#},2}/",
 "/x{1,02}/" => "Invalid quantifier in {,} {#} m/x{1,02{#}}/",


 '/x**/' => 'Nested quantifiers {#} m/x**{#}/',

 '/x[/' => 'Unmatched [ {#} m/x[{#}/',

 '/*/', => 'Quantifier follows nothing {#} m/*{#}/',

 '/\p{x/' => 'Missing right brace on \p{} {#} m/\p{{#}x/',

 '/[\p{x]/' => 'Missing right brace on \p{} {#} m/[\p{{#}x]/',

 '/(x)\2/' => 'Reference to nonexistent group {#} m/(x)\2{#}/',

 '/\g/' => 'Unterminated \g... pattern {#} m/\g{#}/',
 '/\g{1/' => 'Unterminated \g{...} pattern {#} m/\g{1{#}/',
 '/\g{-abc}/' => 'Group name must start with a non-digit word character {#} m/\g{-{#}abc}/',
 '/\g{1-1}/'  => 'Sequence \g{... not terminated {#} m/\g{1{#}-1}/',
 '/\g{ -1 foo }/'  => 'Sequence \g{... not terminated {#} m/\g{ -1 {#}foo }/',
 '/(?<;name>match)/' => 'Group name must start with a non-digit word character {#} m/(?<;{#}name>match)/',

 'my $m = "\\\"; $m =~ $m', => 'Trailing \ in regex m/\/',

 '/\x{ 1 /' => 'Missing right brace on \x{} {#} m/\x{ 1{#} /',
 '/\x{X/' => 'Missing right brace on \x{} {#} m/\x{{#}X/',

 '/[\x{X]/' => 'Missing right brace on \x{} {#} m/[\x{{#}X]/',
 '/[\x{ A ]/' => 'Missing right brace on \x{} {#} m/[\x{ A{#} ]/',

 '/\o{ 1 /' => 'Missing right brace on \o{} {#} m/\o{ 1{#} /',
 '/\o{X/'   => 'Missing right brace on \o{} {#} m/\o{{#}X/',

 '/[\o{X]/' => 'Missing right brace on \o{} {#} m/[\o{{#}X]/',
 '/[\o{ 7 ]/' => 'Missing right brace on \o{} {#} m/[\o{ 7{#} ]/',

 '/[[:barf:]]/' => 'POSIX class [:barf:] unknown {#} m/[[:barf:]{#}]/',
 '/[[:Alpha:]]/' => 'POSIX class [:Alpha:] unknown {#} m/[[:Alpha:]{#}]/',
 '/[[:a:]]/' => 'POSIX class [:a:] unknown {#} m/[[:a:]{#}]/',
 '/[[::]]/' => 'POSIX class [::] unknown {#} m/[[::]{#}]/',
 '/[[:^:]]/' => 'POSIX class [:^:] unknown {#} m/[[:^:]{#}]/',
 '/[[: alpha:]]/' => 'POSIX class [: alpha:] unknown {#} m/[[: alpha:]{#}]/',
 '/[[:alpha :]]/' => 'POSIX class [:alpha :] unknown {#} m/[[:alpha :]{#}]/',
 '/[[:foo bar:]]/' => 'POSIX class [:foo bar:] unknown {#} m/[[:foo bar:]{#}]/',
 '/[[:abcdefghijklmnopqrst:]]/' => 'POSIX class [:abcdefghijklmnopqrst:] unknown {#} m/[[:abcdefghijklmnopqrst:]{#}]/',
 '/[a-[:Alpha:]]/' => 'POSIX class [:Alpha:] unknown {#} m/[a-[:Alpha:]{#}]/',
 '/(?[ [:Alpha:] ])/' => 'POSIX class [:Alpha:] unknown {#} m/(?[ [:Alpha:]{#} ])/',
 '/[[.a b.]]/' => 'POSIX syntax [. .] is reserved for future extensions {#} m/[[.a b.]{#}]/',
 '/[[.].]]/' => 'POSIX syntax [. .] is reserved for future extensions {#} m/[[.].]{#}]/',
 '/[[=a,b=]]/' => 'POSIX syntax [= =] is reserved for future extensions {#} m/[[=a,b=]{#}]/',
 '/(?[ [:barf:] ])/' => 'POSIX class [:barf:] unknown {#} m/(?[ [:barf:]{#} ])/',
 '/(?[ [:^barf:] ])/' => 'POSIX class [:^barf:] unknown {#} m/(?[ [:^barf:]{#} ])/',
 '/(?[ [a] + ( ! [:barf:] ) ])/' => 'POSIX class [:barf:] unknown {#} m/(?[ [a] + ( ! [:barf:]{#} ) ])/',
 '/(?[ [.barf.] ])/' => 'POSIX syntax [. .] is reserved for future extensions {#} m/(?[ [.barf.]{#} ])/',
 '/(?[ [=barf=] ])/' => 'POSIX syntax [= =] is reserved for future extensions {#} m/(?[ [=barf=]{#} ])/',

 '/[[=barf=]]/' => 'POSIX syntax [= =] is reserved for future extensions {#} m/[[=barf=]{#}]/',

 '/[[.barf.]]/' => 'POSIX syntax [. .] is reserved for future extensions {#} m/[[.barf.]{#}]/',

 '/[z-a]/' => 'Invalid [] range "z-a" {#} m/[z-a{#}]/',

 '/\p/' => 'Empty \p {#} m/\p{#}/',
 '/\P/' => 'Empty \P {#} m/\P{#}/',
 '/\p{}/' => 'Empty \p{} {#} m/\p{{#}}/',
 '/\P{}/' => 'Empty \P{} {#} m/\P{{#}}/',

'/a\b{cde/' => 'Missing right brace on \b{} {#} m/a\b{{#}cde/',
'/a\B{cde/' => 'Missing right brace on \B{} {#} m/a\B{{#}cde/',

 '/\b{}/' => 'Empty \b{} {#} m/\b{}{#}/',
 '/\B{}/' => 'Empty \B{} {#} m/\B{}{#}/',

 '/\b{gc}/' => "'gc' is an unknown bound type {#} m/\\b{gc{#}}/",
 '/\B{gc}/' => "'gc' is an unknown bound type {#} m/\\B{gc{#}}/",

 '/(?[[[::]]])/' => 'POSIX class [::] unknown {#} m/(?[[[::]{#}]])/',
 '/(?[[[:w:]]])/' => 'POSIX class [:w:] unknown {#} m/(?[[[:w:]{#}]])/',
 '/(?[[:w:]])/' => 'POSIX class [:w:] unknown {#} m/(?[[:w:]{#}])/',
 '/(?[a])/' =>  'Unexpected character {#} m/(?[a{#}])/',
 '/(?[ + \t ])/' => 'Unexpected binary operator \'+\' with no preceding operand {#} m/(?[ +{#} \t ])/',
 '/(?[ \cK - ( + \t ) ])/' => 'Unexpected binary operator \'+\' with no preceding operand {#} m/(?[ \cK - ( +{#} \t ) ])/',
 '/(?[ \cK ( \t ) ])/' => 'Unexpected \'(\' with no preceding operator {#} m/(?[ \cK ({#} \t ) ])/',
 '/(?[ \cK \t ])/' => 'Operand with no preceding operator {#} m/(?[ \cK \t{#} ])/',
 '/(?[ \0004 ])/' => 'Need exactly 3 octal digits {#} m/(?[ \0004 {#}])/',
 '/(?[ \05 ])/' => 'Need exactly 3 octal digits {#} m/(?[ \05 {#}])/',
 '/(?[ \o{1038} ])/' => 'Non-octal character {#} m/(?[ \o{1038{#}} ])/',
 '/(?[ \o{} ])/' => 'Empty \o{} {#} m/(?[ \o{}{#} ])/',
 '/(?[ \x{defg} ])/' => 'Non-hex character {#} m/(?[ \x{defg{#}} ])/',
 '/(?[ \xabcdef ])/' => 'Use \\x{...} for more than two hex characters {#} m/(?[ \xabc{#}def ])/',
 '/(?[ \x{} ])/' => 'Empty \x{} {#} m/(?[ \x{}{#} ])/',
 '/(?[ \cK + ) ])/' => 'Unexpected \')\' {#} m/(?[ \cK + ){#} ])/',
 '/(?[ [a])/' => 'Syntax error in (?[...]) {#} m/(?[ [a]){#}/',
 '/(?[ [a]) ])/' => 'Unexpected \')\' {#} m/(?[ [a]){#} ])/',
 '/(?[ [a] ) ])/' => 'Unexpected \')\' {#} m/(?[ [a] ){#} ])/',
 '/(?[ [a]) + [b] ])/' => 'Unexpected \')\' {#} m/(?[ [a]){#} + [b] ])/',
 '/(?[ [:word:]) ])/' => 'Unexpected \')\' {#} m/(?[ [:word:]){#} ])/',
 '/(?[ \]) ])/' => 'Unexpected \')\' {#} m/(?[ \]){#} ])/',
 '/(?[ \cK + ])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[ \cK + {#}])/',
 '/(?[ ( ) ])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[ ( ){#} ])/',
 '/(?[[0]+()+])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[[0]+(){#}+])/',
 '/(?[ \p{foo} ])/' => 'Can\'t find Unicode property definition "foo" {#} m/(?[ \p{foo}{#} ])/',
 '/(?[ \p{ foo = bar } ])/' => 'Can\'t find Unicode property definition "foo = bar" {#} m/(?[ \p{ foo = bar }{#} ])/',
 '/(?[ \8 ])/' => 'Unrecognized escape \8 in character class {#} m/(?[ \8{#} ])/',
 '/(?[ \t ]/' => "Unexpected ']' with no following ')' in (?[... {#} m/(?[ \\t ]{#}/",
 '/(?[ [ \t ]/' => "Syntax error in (?[...]) {#} m/(?[ [ \\t ]{#}/",
 '/(?[ \t ] ]/' => "Unexpected ']' with no following ')' in (?[... {#} m/(?[ \\t ]{#} ]/",
 '/(?[ [ ] ]/' => "Syntax error in (?[...]) {#} m/(?[ [ ] ]{#}/",
 '/(?[ \t + \e # This was supposed to be a comment ])/' =>
    "Syntax error in (?[...]) {#} m/(?[ \\t + \\e # This was supposed to be a comment ]){#}/",
 '/(?[ ])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[ {#}])/',
 'm/(?[[a-\d]])/' => 'False [] range "a-\d" {#} m/(?[[a-\d{#}]])/',
 'm/(?[[\w-x]])/' => 'False [] range "\w-" {#} m/(?[[\w-{#}x]])/',
 'm/(?[[a-\pM]])/' => 'False [] range "a-\pM" {#} m/(?[[a-\pM{#}]])/',
 'm/(?[[\pM-x]])/' => 'False [] range "\pM-" {#} m/(?[[\pM-{#}x]])/',
 'm/(?[[\x03-\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}]])/' => '\N{} here is restricted to one character {#} m/(?[[\x03-\N{U+100.300{#}}]])/',
 'm/(?[ \p{Digit} & (?^(?[ \p{Thai} | \p{Lao} ]))])/' => 'Sequence (?^(...) not recognized {#} m/(?[ \p{Digit} & (?^({#}?[ \p{Thai} | \p{Lao} ]))])/',
 'm/(?[ \p{Digit} & (?(?[ \p{Thai} | \p{Lao} ]))])/' => 'Unexpected character {#} m/(?[ \p{Digit} & (?{#}(?[ \p{Thai} | \p{Lao} ]))])/',
 'm/\p{Is_Is_Any}/' => 'Unknown user-defined property name \p{main::Is_Is_Any}',
 'm/\o{/' => 'Missing right brace on \o{} {#} m/\o{{#}/',
 'm/\o/' => 'Missing braces on \o{} {#} m/\o{#}/',
 'm/\o{}/' => 'Empty \o{} {#} m/\o{}{#}/',
 'm/[\o{]/' => 'Missing right brace on \o{} {#} m/[\o{{#}]/',
 'm/[\o]/' => 'Missing braces on \o{} {#} m/[\o{#}]/',
 'm/[\o{}]/' => 'Empty \o{} {#} m/[\o{}{#}]/',
 'm/\o{789}/' => 'Non-octal character {#} m/\o{78{#}9}/',
 'm/[\o{789}]/' => 'Non-octal character {#} m/[\o{78{#}9}]/',
 'm/\x{ABCDEFG}/' => 'Non-hex character {#} m/\x{ABCDEFG{#}}/',
 'm/[\x{ABCDEFG}]/' => 'Non-hex character {#} m/[\x{ABCDEFG{#}}]/',
 '/\o{ 1 20 }/' => 'Non-octal character {#} m/\\o{ 1 {#}20 }/',
 '/\x{ 5 0 }/' => 'Non-hex character {#} m/\\x{ 5 {#}0 }/',
 'm/(?^-i:foo)/' => 'Sequence (?^-...) not recognized {#} m/(?^-{#}i:foo)/',
 'm/\87/' => 'Reference to nonexistent group {#} m/\87{#}/',
 'm/a\87/' => 'Reference to nonexistent group {#} m/a\87{#}/',
 'm/a\97/' => 'Reference to nonexistent group {#} m/a\97{#}/',
 'm/(*DOOF)/' => 'Unknown verb pattern \'DOOF\' {#} m/(*DOOF){#}/',
 'm/(?&a/'  => 'Sequence (?&... not terminated {#} m/(?&a{#}/',
 'm/(?P=/' => 'Sequence ?P=... not terminated {#} m/(?P={#}/',
 "m/(?'/"  => "Sequence (?'... not terminated {#} m/(?'{#}/",
 "m/(?<name)/"  => "Sequence (?<... not terminated {#} m/(?<name{#})/",
 'm/(?&/'  => 'Sequence (?&... not terminated {#} m/(?&{#}/',
 'm/(?(</' => 'Sequence (?(<... not terminated {#} m/(?(<{#}/',
 "m/(?('/" => "Sequence (?('... not terminated {#} m/(?('{#}/",
 'm/\g{/'  => 'Sequence \g{... not terminated {#} m/\g{{#}/',
 'm/\k</'  => 'Sequence \k<... not terminated {#} m/\k<{#}/',
 '/((?# This is a comment in the middle of a token)?:foo)/' => 'In \'(?...)\', the \'(\' and \'?\' must be adjacent {#} m/((?# This is a comment in the middle of a token)?{#}:foo)/',
 '/((?# This is a comment in the middle of a token)*FAIL)/' => 'In \'(*VERB...)\', the \'(\' and \'*\' must be adjacent {#} m/((?# This is a comment in the middle of a token)*{#}FAIL)/',
 '/((?# This is a comment in the middle of a token)*script_run:foo)/' => 'In \'(*...)\', the \'(\' and \'*\' must be adjacent {#} m/((?# This is a comment in the middle of a token)*{#}script_run:foo)/',

 '/(*script_runfoo)/' => 'Unknown \'(*...)\' construct \'script_runfoo\' {#} m/(*script_runfoo){#}/',
 '/(*srfoo)/' => 'Unknown \'(*...)\' construct \'srfoo\' {#} m/(*srfoo){#}/',
 '/(*script_run)/' => '\'(*script_run\' requires a terminating \':\' {#} m/(*script_run{#})/',
 '/(*sr)/' => '\'(*sr\' requires a terminating \':\' {#} m/(*sr{#})/',
 '/(*pla)/' => '\'(*pla\' requires a terminating \':\' {#} m/(*pla{#})/',
 '/(*script_run/' => 'Unterminated \'(*...\' construct {#} m/(*script_run{#}/',
 '/(*sr/' => 'Unterminated \'(*...\' construct {#} m/(*sr{#}/',
 '/(*script_run:foo/' => 'Unterminated \'(*...\' argument {#} m/(*script_run:foo{#}/',
 '/(*sr:foo/' => 'Unterminated \'(*...\' argument {#} m/(*sr:foo{#}/',
 '/(*clear_capture_mode)/' => '\'(*clear_capture_mode\' requires a terminating \':\' {#} m/(*clear_capture_mode{#})/',
 '/(*retain_capture_mode)/' => '\'(*retain_capture_mode\' requires a terminating \':\' {#} m/(*retain_capture_mode{#})/',
 '/(*clear_capture_mode:a/' => 'Unterminated \'(*...\' argument {#} m/(*clear_capture_mode:a{#}/',
 '/(*clear_capture:a)/' => q<Unknown '(*...)' construct 'clear_capture' {#} m/(*clear_capture:a){#}/>,
 '/(?|c(x)|b(*clear_capture_mode:(a))?)/' => 'Capture mode cannot change inside a branch reset group {#} m/(?|c(x)|b(*clear_capture_mode:{#}(a))?)/',
 '/(*clear_capture_mode:(?|a(?:(*retain_capture_mode:b))|c))/' => 'Capture mode cannot change inside a branch reset group {#} m/(*clear_capture_mode:(?|a(?:(*retain_capture_mode:{#}b))|c))/',
 '/(?[\ &!])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[\ &!{#}])/',    # [perl #126180]
 '/(?[\ +!])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[\ +!{#}])/',    # [perl #126180]
 '/(?[\ -!])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[\ -!{#}])/',    # [perl #126180]
 '/(?[\ ^!])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[\ ^!{#}])/',    # [perl #126180]
 '/(?[\ |!])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[\ |!{#}])/',    # [perl #126180]
 '/(?[()-!])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[(){#}-!])/',    # [perl #126204]
 '/(?[!()])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[!(){#}])/',      # [perl #126404]
 '/\w{/' => 'Unescaped left brace in regex is illegal here {#} m/\w{{#}/',
 '/\q{/' => 'Unescaped left brace in regex is illegal here {#} m/\q{{#}/',
 '/\\\\\\a{/' => 'Unescaped left brace in regex is illegal here {#} m/\\\\\\a{{#}/',
 '/\A{/' => 'Unescaped left brace in regex is illegal here {#} m/\A{{#}/',
 '/(?<=/' => 'Sequence (?<=... not terminated {#} m/(?<={#}/',                        # [perl #128170]
 '/(?<!/' => 'Sequence (?<!... not terminated {#} m/(?<!{#}/',
 '/(?!/' => 'Sequence (?!... not terminated {#} m/(?!{#}/',
 '/(?=/' => 'Sequence (?=... not terminated {#} m/(?={#}/',
 '/\p{vertical  tab}/' => 'Can\'t find Unicode property definition "vertical  tab" {#} m/\\p{vertical  tab}{#}/', # [perl #132055]
 "/$bug133423/" => "Operand with no preceding operator {#} m/(?[(?^:(?[\\ ]))\\{#}] |2[^^]\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80])R.\\670/",
 '/[^/' => 'Unmatched [ {#} m/[{#}^/', # [perl #133767]
 '/\p{Is_Other_Alphabetic=F}/ ' => 'Can\'t find Unicode property definition "Is_Other_Alphabetic=F" {#} m/\p{Is_Other_Alphabetic=F}{#}/',
 '/\p{Is_Other_Alphabetic=F}/ ' => 'Can\'t find Unicode property definition "Is_Other_Alphabetic=F" {#} m/\p{Is_Other_Alphabetic=F}{#}/',
 '/(?+x)/' => 'Illegal pattern {#} m/(?+x{#})/',
 '/(a)(?+0)/' => 'Illegal pattern {#} m/(a)(?+0{#})/',
 '/(a)(?+01)/' => 'Illegal pattern {#} m/(a)(?+0{#}1)/',
 '/\x{100}(?(/' => 'Unknown switch condition (?(...)) {#} m/\\x{100}(?({#}/', # [perl #133896]
 '/(?[\N{KEYCAP DIGIT NINE}/' => 'Syntax error in (?[...]) {#} m/(?[\N{U+39.FE0F.20E3}{#}/', # [perl #133988]
 '/0000000000000000[\N{U+0.00}0000/' => 'Unmatched [ {#} m/0000000000000000[{#}\N{U+0.00}0000/', # [perl #134059]
 '/\p{nv=\b5\b}/' => 'Can\'t find Unicode property definition "nv=\\b5\\b" {#} m/\\p{nv=\\b5\\b}{#}/',
 '/\p{name=}/' => 'Can\'t find Unicode property definition "name=" {#} m/\\p{name=}{#}/',
 '/\p{name=\}/' => 'Can\'t find Unicode property definition "name=\\" {#} m/\\p{name=\\}{#}/',
 '/\p{name= }/' => 'Can\'t find Unicode property definition "name=" {#} m/\\p{name= }{#}/',
 '/\p{gc=\}/' => 'Can\'t find Unicode property definition "gc=\\" {#} m/\\p{gc=\\}{#}/',
 '/\p{nv=:(?g)10:}/' => 'Use of modifier \'g\' is not allowed in Unicode property wildcard subpatterns {#} m/(?g{#})10/',
 '/\p{gc=:L\G:}/' => 'Use of \'\G\' is not allowed in Unicode property wildcard subpatterns {#} m/L\G{#}/',
 '/\p{gc=:(?a)L:}/' => 'Use of modifier \'a\' is not allowed in Unicode property wildcard subpatterns {#} m/(?a){#}L/',
 '/\p{gc=:(?u)L:}/' => 'Use of modifier \'u\' is not allowed in Unicode property wildcard subpatterns {#} m/(?u){#}L/',
 '/\p{gc=:(?d)L:}/' => 'Use of modifier \'d\' is not allowed in Unicode property wildcard subpatterns {#} m/(?d){#}L/',
 '/\p{gc=:(?l)L:}/' => 'Use of modifier \'l\' is not allowed in Unicode property wildcard subpatterns {#} m/(?l){#}L/',
 '/\p{gc=:(?-m)L:}/' => 'Use of modifier \'-m\' is not allowed in Unicode property wildcard subpatterns {#} m/(?-m{#})L/',
 '/\p{gc=:\pS:}/' => 'Use of \'\\pS\' is not allowed in Unicode property wildcard subpatterns {#} m/\\pS{#}/',
 '/\p{gc=:\PS:}/' => 'Use of \'\\PS\' is not allowed in Unicode property wildcard subpatterns {#} m/\\PS{#}/',
 '/\p{gc=:[\pS]:}/' => 'Use of \'\\pS\' is not allowed in Unicode property wildcard subpatterns {#} m/[\\pS{#}]/',
 '/\p{gc=:[\PS]:}/' => 'Use of \'\\PS\' is not allowed in Unicode property wildcard subpatterns {#} m/[\\PS{#}]/',
 '/(?[ (?^x:(?[ ])) ])/' => 'Incomplete expression within \'(?[ ])\' {#} m/(?[ (?^x:(?[ {#}])) ])/',
 '/(?[ (?x:(?[ ])) ])/'  => 'Incomplete expression within \'(?[ ])\' {#} m/(?[ (?x:(?[ {#}])) ])/', # GH #16779
);

# These are messages that are death under 'use re "strict"', and may or may
# not warn otherwise.  See comment before @warning as to why some have a
# \x{100} in them.  This array has 3 elements per construct.  [0] is the regex
# to use; [1] is the message under no strict (empty to not warn), and [2] is
# under strict.
my @death_only_under_strict = (
    # some messages below aren't all category 'regexp'.  (Hence we have to
    # turn off 'digit' messages as well below)
    'm/\x{}/' => 'Empty \x{}.  Resolved as "\x{00}" {#} m/\x{}{#}/',
              => 'Empty \x{} {#} m/\x{}{#}/',
    'm/[\x{}]/' => 'Empty \x{}.  Resolved as "\x{00}" {#} m/[\x{}{#}]/',
                => 'Empty \x{} {#} m/[\x{}{#}]/',
    "m'[\\y]\\x{100}'" => 'Unrecognized escape \y in character class passed through {#} m/[\y{#}]\x{100}/',
                       => 'Unrecognized escape \y in character class {#} m/[\y{#}]\x{100}/',
    'm/[a-\d]\x{100}/' => 'False [] range "a-\d" {#} m/[a-\d{#}]\x{100}/',
                       => 'False [] range "a-\d" {#} m/[a-\d{#}]\x{100}/',
    'm/[\w-x]\x{100}/' => 'False [] range "\w-" {#} m/[\w-{#}x]\x{100}/',
                       => 'False [] range "\w-" {#} m/[\w-{#}x]\x{100}/',
    'm/[a-\pM]\x{100}/' => 'False [] range "a-\pM" {#} m/[a-\pM{#}]\x{100}/',
                        => 'False [] range "a-\pM" {#} m/[a-\pM{#}]\x{100}/',
    'm/[\pM-x]\x{100}/' => 'False [] range "\pM-" {#} m/[\pM-{#}x]\x{100}/',
                        => 'False [] range "\pM-" {#} m/[\pM-{#}x]\x{100}/',
    'm/[\x03-\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}]/' => 'False [] range "\x03-\N{U+100.300}" {#} m/[\x03-\N{U+100.300}{#}]/',
                                            => '\N{} here is restricted to one character {#} m/[\x03-\N{U+100.300{#}}]/',
    'm/[\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}-\x{10FFFF}]/' => 'False [] range "\N{U+100.300}-" {#} m/[\N{U+100.300}-{#}\x{10FFFF}]/',
                                                  => '\N{} here is restricted to one character {#} m/[\N{U+100.300{#}}-\x{10FFFF}]/',
    '/[\8\9]\x{100}/' => ['Unrecognized escape \8 in character class passed through {#} m/[\8{#}\9]\x{100}/',
                          'Unrecognized escape \9 in character class passed through {#} m/[\8\9{#}]\x{100}/',
                         ],
                      => 'Unrecognized escape \8 in character class {#} m/[\8{#}\9]\x{100}/',
    '/[a-\d]\x{100}/' => 'False [] range "a-\d" {#} m/[a-\d{#}]\x{100}/',
                      => 'False [] range "a-\d" {#} m/[a-\d{#}]\x{100}/',
    '/[\d-b]\x{100}/' => 'False [] range "\d-" {#} m/[\d-{#}b]\x{100}/',
                      => 'False [] range "\d-" {#} m/[\d-{#}b]\x{100}/',
    '/[\s-\d]\x{100}/' => 'False [] range "\s-" {#} m/[\s-{#}\d]\x{100}/',
                       => 'False [] range "\s-" {#} m/[\s-{#}\d]\x{100}/',
    '/[\d-\s]\x{100}/' => 'False [] range "\d-" {#} m/[\d-{#}\s]\x{100}/',
                       => 'False [] range "\d-" {#} m/[\d-{#}\s]\x{100}/',
    '/[a-[:digit:]]\x{100}/' => 'False [] range "a-[:digit:]" {#} m/[a-[:digit:]{#}]\x{100}/',
                             => 'False [] range "a-[:digit:]" {#} m/[a-[:digit:]{#}]\x{100}/',
    '/[[:digit:]-b]\x{100}/' => 'False [] range "[:digit:]-" {#} m/[[:digit:]-{#}b]\x{100}/',
                             => 'False [] range "[:digit:]-" {#} m/[[:digit:]-{#}b]\x{100}/',
    '/[[:alpha:]-[:digit:]]\x{100}/' => 'False [] range "[:alpha:]-" {#} m/[[:alpha:]-{#}[:digit:]]\x{100}/',
                                     => 'False [] range "[:alpha:]-" {#} m/[[:alpha:]-{#}[:digit:]]\x{100}/',
    '/[[:digit:]-[:alpha:]]\x{100}/' => 'False [] range "[:digit:]-" {#} m/[[:digit:]-{#}[:alpha:]]\x{100}/',
                                     => 'False [] range "[:digit:]-" {#} m/[[:digit:]-{#}[:alpha:]]\x{100}/',
    '/[a\zb]\x{100}/' => 'Unrecognized escape \z in character class passed through {#} m/[a\z{#}b]\x{100}/',
                      => 'Unrecognized escape \z in character class {#} m/[a\z{#}b]\x{100}/',
    '/[ab]/'          => "",
                        => 'Literal vertical space in [] is illegal except under /x {#} m/[a{#}b]/',
    '/:{4,a}/'     => 'Unescaped left brace in regex is passed through {#} m/:{{#}4,a}/',
                   => 'Unescaped left brace in regex is illegal here {#} m/:{{#}4,a}/',
    '/\\\\a{b/'    => 'Unescaped left brace in regex is passed through {#} m/\\\\a{{#}b/',
                   => 'Unescaped left brace in regex is illegal here {#} m/\\\\a{{#}b/',
    '/x\\\\x{b/'   => 'Unescaped left brace in regex is passed through {#} m/x\\\\x{{#}b/',
                   => 'Unescaped left brace in regex is illegal here {#} m/x\\\\x{{#}b/',
    '/xa{3\,4}y/'  => 'Unescaped left brace in regex is passed through {#} m/xa{{#}3\,4}y/',
                   => 'Unescaped left brace in regex is illegal here {#} m/xa{{#}3\,4}y/',
    '/\\${[^\\}]*}/' => 'Unescaped left brace in regex is passed through {#} m/\\${{#}[^\\}]*}/',
                     => 'Unescaped left brace in regex is illegal here {#} m/\\${{#}[^\\}]*}/',
    '/.{/'         => 'Unescaped left brace in regex is passed through {#} m/.{{#}/',
                   => 'Unescaped left brace in regex is illegal here {#} m/.{{#}/',
    '/[x]{/'       => 'Unescaped left brace in regex is passed through {#} m/[x]{{#}/',
                   => 'Unescaped left brace in regex is illegal here {#} m/[x]{{#}/',
    '/\p{Latin}{/' => 'Unescaped left brace in regex is passed through {#} m/\p{Latin}{{#}/',
                   => 'Unescaped left brace in regex is illegal here {#} m/\p{Latin}{{#}/',
    '/\x{ }\x{100}/' => 'Empty \x{}.  Resolved as "\x{00}" {#} m/\x{ }{#}\x{100}/',
                     => 'Empty \x{} {#} m/\x{ }{#}\x{100}/',
    '/\x{100}\x/'  => 'Empty \x.  Resolved as "\x00" {#} m/\x{100}\x{#}/',
                   => "Empty \\x {#} m/\\x{100}\\x{#}/",

    # What cannot mean what was written
    'm/[:blank:]\x{100}/' => 'POSIX syntax [: :] belongs inside character classes {#} m/[:blank:]{#}\x{100}/',
                          => 'POSIX syntax [: :] belongs inside character classes {#} m/[:blank:]{#}\x{100}/',
    'm/[[:cntrl:]][:^ascii:]\x{100}/' => 'POSIX syntax [: :] belongs inside character classes {#} m/[[:cntrl:]][:^ascii:]{#}\x{100}/',
                                      => 'POSIX syntax [: :] belongs inside character classes {#} m/[[:cntrl:]][:^ascii:]{#}\x{100}/',
    'm/[[:ascii]]\x{100}/' => "Assuming NOT a POSIX class since there is no terminating ':' {#} m/[[:ascii{#}]]\\x{100}/",
                           => "Assuming NOT a POSIX class since there is no terminating ':' {#} m/[[:ascii{#}]]\\x{100}/",
    q{no re "nurex"; m/(?[[:word]])\x{100}/} => "Assuming NOT a POSIX class since there is no terminating ':' {#} m/(?[[:word{#}]])\\x{100}/",
                             => "Assuming NOT a POSIX class since there is no terminating ':' {#} m/(?[[:word{#}]])\\x{100}/",
    "m'\\y\\x{100}'" => 'Unrecognized escape \y passed through {#} m/\y{#}\x{100}/',
                     => 'Unrecognized escape \y {#} m/\y{#}\x{100}/',
    '/x{3,1}/' => 'Quantifier {n,m} with n > m can\'t match {#} m/x{3,1}{#}/',
               => 'Quantifier {n,m} with n > m can\'t match {#} m/x{3,1}{#}/',
    '/x{3,1}?/' => 'Quantifier {n,m} with n > m can\'t match {#} m/x{3,1}{#}?/',
                => 'Quantifier {n,m} with n > m can\'t match {#} m/x{3,1}{#}?/',
    '/x{3,1}+/' => 'Quantifier {n,m} with n > m can\'t match {#} m/x{3,1}{#}+/',
                => 'Quantifier {n,m} with n > m can\'t match {#} m/x{3,1}{#}+/',
    '/(?:x|(y)){3,1}?/' => 'Quantifier {n,m} with n > m can\'t match {#} m/(?:x|(y)){3,1}{#}?/',
                        => 'Quantifier {n,m} with n > m can\'t match {#} m/(?:x|(y)){3,1}{#}?/',
    'my $x = \'\m\'; qr/a$x/' => 'Unrecognized escape \m passed through {#} m/a\m{#}/',
                              => 'Unrecognized escape \m {#} m/a\m{#}/',
    '/\q/' => 'Unrecognized escape \q passed through {#} m/\q{#}/',
           => 'Unrecognized escape \q {#} m/\q{#}/',
    '/\q\p{Any}/' => 'Unrecognized escape \q passed through {#} m/\q{#}\p{Any}/',
                  => 'Unrecognized escape \q {#} m/\q{#}\p{Any}/',
    '/(?=(?1))(\x{100}\K)\q/' => [ 'Unrecognized escape \q passed through {#} m/(?=(?1))(\x{100}\K)\q{#}/',
                                   '\K is ignored in a group called from lookahead/lookbehind {#} m/(?=(?1){#})(\x{100}\K)\q/',
                                 ],
                              => 'Unrecognized escape \q {#} m/(?=(?1))(\x{100}\K)\q{#}/',
    '/[:alpha:]\x{100}/' => 'POSIX syntax [: :] belongs inside character classes {#} m/[:alpha:]{#}\x{100}/',
                         => 'POSIX syntax [: :] belongs inside character classes {#} m/[:alpha:]{#}\x{100}/',
    '/[:zog:]\x{100}/' => 'POSIX syntax [: :] belongs inside character classes (but this one isn\'t fully valid) {#} m/[:zog:]{#}\x{100}/',
                       => 'POSIX syntax [: :] belongs inside character classes (but this one isn\'t fully valid) {#} m/[:zog:]{#}\x{100}/',
    '/[.zog.]\x{100}/' => 'POSIX syntax [. .] belongs inside character classes (but this one isn\'t implemented) {#} m/[.zog.]{#}\x{100}/',
                       => 'POSIX syntax [. .] belongs inside character classes (but this one isn\'t implemented) {#} m/[.zog.]{#}\x{100}/',
    '/(?c)\x{100}/' => 'Useless (?c) - use /gc modifier {#} m/(?c{#})\x{100}/',
                    => 'Useless (?c) - use /gc modifier {#} m/(?c{#})\x{100}/',
    '/(?-c)\x{100}/' => 'Useless (?-c) - don\'t use /gc modifier {#} m/(?-c{#})\x{100}/',
                     => 'Useless (?-c) - don\'t use /gc modifier {#} m/(?-c{#})\x{100}/',
    '/(?g)\x{100}/' => 'Useless (?g) - use /g modifier {#} m/(?g{#})\x{100}/',
                    => 'Useless (?g) - use /g modifier {#} m/(?g{#})\x{100}/',
    '/(?-g)\x{100}/' => 'Useless (?-g) - don\'t use /g modifier {#} m/(?-g{#})\x{100}/',
                     => 'Useless (?-g) - don\'t use /g modifier {#} m/(?-g{#})\x{100}/',
    '/(?o)\x{100}/' => 'Useless (?o) - use /o modifier {#} m/(?o{#})\x{100}/',
                    => 'Useless (?o) - use /o modifier {#} m/(?o{#})\x{100}/',
    '/(?-o)\x{100}/' => 'Useless (?-o) - don\'t use /o modifier {#} m/(?-o{#})\x{100}/',
                     => 'Useless (?-o) - don\'t use /o modifier {#} m/(?-o{#})\x{100}/',
    '/(?g-o)\x{100}/' => [ 'Useless (?g) - use /g modifier {#} m/(?g{#}-o)\x{100}/',
                    'Useless (?-o) - don\'t use /o modifier {#} m/(?g-o{#})\x{100}/',
                  ],
                      => 'Useless (?g) - use /g modifier {#} m/(?g{#}-o)\x{100}/',
    '/(?g-c)\x{100}/' => [ 'Useless (?g) - use /g modifier {#} m/(?g{#}-c)\x{100}/',
                    'Useless (?-c) - don\'t use /gc modifier {#} m/(?g-c{#})\x{100}/',
                  ],
                      => 'Useless (?g) - use /g modifier {#} m/(?g{#}-c)\x{100}/',
    # (?c) means (?g) error won't be thrown
    '/(?o-cg)\x{100}/' => [ 'Useless (?o) - use /o modifier {#} m/(?o{#}-cg)\x{100}/',
                      'Useless (?-c) - don\'t use /gc modifier {#} m/(?o-c{#}g)\x{100}/',
                    ],
                        => 'Useless (?o) - use /o modifier {#} m/(?o{#}-cg)\x{100}/',
    '/(?ogc)\x{100}/' => [ 'Useless (?o) - use /o modifier {#} m/(?o{#}gc)\x{100}/',
                    'Useless (?g) - use /g modifier {#} m/(?og{#}c)\x{100}/',
                    'Useless (?c) - use /gc modifier {#} m/(?ogc{#})\x{100}/',
                  ],
                      => 'Useless (?o) - use /o modifier {#} m/(?o{#}gc)\x{100}/',
    'no re "nurex"; /[:blank]\x{100}/' => 'POSIX syntax [: :] belongs inside character classes (but this one isn\'t fully valid) {#} m/[:blank{#}]\x{100}/',
                        => 'POSIX syntax [: :] belongs inside character classes (but this one isn\'t fully valid) {#} m/[:blank{#}]\x{100}/',
    # [perl # 8904]
    '/[[:digit]]\x{100}/' => 'Assuming NOT a POSIX class since there is no terminating \':\' {#} m/[[:digit{#}]]\x{100}/',
                          => 'Assuming NOT a POSIX class since there is no terminating \':\' {#} m/[[:digit{#}]]\x{100}/',
    '/[[:digit:foo]\x{100}/' => 'Assuming NOT a POSIX class since there is no terminating \']\' {#} m/[[:digit:{#}foo]\x{100}/',
                             => 'Assuming NOT a POSIX class since there is no terminating \']\' {#} m/[[:digit:{#}foo]\x{100}/',
    'no re "nurex"; /[[:DIGIT]]\x{100}/' => [ 'Assuming NOT a POSIX class since the name must be all lowercase letters {#} m/[[:DIGIT{#}]]\x{100}/',
                               'Assuming NOT a POSIX class since there is no terminating \':\' {#} m/[[:DIGIT{#}]]\x{100}/',
                           ],
                          => 'Assuming NOT a POSIX class since the name must be all lowercase letters {#} m/[[:DIGIT{#}]]\x{100}/',
);

# These die with a different message under 'use re "strict"'.  The elements are
# as in the array above, but [1] is fatal too.
my @death_other_under_strict = (
    'no warnings "regexp"; /x{3,1}*/' => 'Nested quantifiers {#} m/x{3,1}*{#}/',
                                      => 'Quantifier {n,m} with n > m can\'t match {#} m/x{3,1}{#}*/',
    'no warnings "regexp"; /x{3,1}{2}/' => 'Nested quantifiers {#} m/x{3,1}{{#}2}/',
                                        => 'Quantifier {n,m} with n > m can\'t match {#} m/x{3,1}{#}{2}/',
    'no warnings "regexp"; /x{3,1}?+/' => 'Nested quantifiers {#} m/x{3,1}?+{#}/',
                                       => 'Quantifier {n,m} with n > m can\'t match {#} m/x{3,1}{#}?+/',
);

# These need the character 'ネ' as a marker for mark_as_utf8()
my @death_utf8 = mark_as_utf8(
 '/ネ(?<= .*)/' =>  'Lookbehind longer than 255 not implemented in regex m/ネ(?<= .*)/',

 '/(?<= ネ{1000})/' => 'Lookbehind longer than 255 not implemented in regex m/(?<= ネ{1000})/',

 '/ネ(?ネ)ネ/' => 'Sequence (?ネ...) not recognized {#} m/ネ(?ネ{#})ネ/',

 '/ネ(?(1ネ))ネ/' => 'Switch condition not recognized {#} m/ネ(?(1ネ{#}))ネ/',

 '/(?(1)ネ|y|ヌ)/' => 'Switch (?(condition)... contains too many branches {#} m/(?(1)ネ|y|{#}ヌ)/',

 '/(?(ネ)y|ネ)/' => 'Unknown switch condition (?(...)) {#} m/(?(ネ{#})y|ネ)/',

 '/ネ(?/' => 'Sequence (? incomplete {#} m/ネ(?{#}/',

 '/ネ(?;ネ/' => 'Sequence (?;...) not recognized {#} m/ネ(?;{#}ネ/',
 '/ネ(?<;name>match)ネ/' => 'Group name must start with a non-digit word character {#} m/ネ(?<;{#}name>match)ネ/',
 '/ネ(?\ixネ/' => 'Sequence (?\...) not recognized {#} m/ネ(?\{#}ixネ/',
 '/ネ(?^lu:ネ)/' => 'Regexp modifiers "l" and "u" are mutually exclusive {#} m/ネ(?^lu{#}:ネ)/',
'/ネ(?lil:ネ)/' => 'Regexp modifier "l" may not appear twice {#} m/ネ(?lil{#}:ネ)/',
'/ネ(?aaia:ネ)/' => 'Regexp modifier "a" may appear a maximum of twice {#} m/ネ(?aaia{#}:ネ)/',
'/ネ(?i-l:ネ)/' => 'Regexp modifier "l" may not appear after the "-" {#} m/ネ(?i-l{#}:ネ)/',

 '/ネ((ネ)/' => 'Unmatched ( {#} m/ネ({#}(ネ)/',

 "/ネ{$inf_p1}ネ/" => "Quantifier in {,} bigger than $inf_m1 {#} m/ネ{$inf_p1\{#}}ネ/",
 "/ネ{$inf_p1,}ネ/" => "Quantifier in {,} bigger than $inf_m1 {#} m/ネ{$inf_p1\{#},}ネ/",
 "/ネ{01}ネ/" => "Invalid quantifier in {,} {#} m/ネ{01{#}}ネ/",
 "/ネ{1,02}ネ/" => "Invalid quantifier in {,} {#} m/ネ{1,02{#}}ネ/",


 '/ネ**ネ/' => 'Nested quantifiers {#} m/ネ**{#}ネ/',

 '/ネ[ネ/' => 'Unmatched [ {#} m/ネ[{#}ネ/',

 '/*ネ/', => 'Quantifier follows nothing {#} m/*{#}ネ/',

 '/ネ\p{ネ/' => 'Missing right brace on \p{} {#} m/ネ\p{{#}ネ/',

 '/(ネ)\2ネ/' => 'Reference to nonexistent group {#} m/(ネ)\2{#}ネ/',

 '/\g{ネ/; #no latin1' => 'Sequence \g{... not terminated {#} m/\g{ネ{#}/',

 'my $m = "ネ\\\"; $m =~ $m', => 'Trailing \ in regex m/ネ\/',

 '/\x{ネ/' => 'Missing right brace on \x{} {#} m/\x{{#}ネ/',
 '/ネ[\x{ネ]ネ/' => 'Missing right brace on \x{} {#} m/ネ[\x{{#}ネ]ネ/',
 '/ネ[\x{ネ]/' => 'Missing right brace on \x{} {#} m/ネ[\x{{#}ネ]/',

 '/ネ\o{ネ/' => 'Missing right brace on \o{} {#} m/ネ\o{{#}ネ/',

 '/[ネ-a]ネ/' => 'Invalid [] range "ネ-a" {#} m/[ネ-a{#}]ネ/',

 '/ネ\p{}ネ/' => 'Empty \p{} {#} m/ネ\p{{#}}ネ/',

 '/ネ(?[[[:ネ]]])ネ/' => "Unexpected ']' with no following ')' in (?[... {#} m/ネ(?[[[:ネ]]{#}])ネ/",
 '/ネ(?[[[:ネ: ])ネ/' => "Syntax error in (?[...]) {#} m/ネ(?[[[:ネ: ])ネ{#}/",
 '/ネ(?[[[::]]])ネ/' => 'POSIX class [::] unknown {#} m/ネ(?[[[::]{#}]])ネ/',
 '/ネ(?[[[:ネ:]]])ネ/' => 'POSIX class [:ネ:] unknown {#} m/ネ(?[[[:ネ:]{#}]])ネ/',
 '/ネ(?[[:ネ:]])ネ/' => 'POSIX class [:ネ:] unknown {#} m/ネ(?[[:ネ:]{#}])ネ/',
 '/ネ[[:ネ:]]ネ/' => 'POSIX class [:ネ:] unknown {#} m/ネ[[:ネ:]{#}]ネ/',
 '/ネ[[.ネ ネ.]]ネ/' => 'POSIX syntax [. .] is reserved for future extensions {#} m/ネ[[.ネ ネ.]{#}]ネ/',
 '/ネ(?[ネ])ネ/' =>  'Unexpected character {#} m/ネ(?[ネ{#}])ネ/',
 '/ネ(?[ + [ネ] ])/' => 'Unexpected binary operator \'+\' with no preceding operand {#} m/ネ(?[ +{#} [ネ] ])/',
 '/ネ(?[ \cK - ( + [ネ] ) ])/' => 'Unexpected binary operator \'+\' with no preceding operand {#} m/ネ(?[ \cK - ( +{#} [ネ] ) ])/',
 '/ネ(?[ \cK ( [ネ] ) ])/' => 'Unexpected \'(\' with no preceding operator {#} m/ネ(?[ \cK ({#} [ネ] ) ])/',
 '/ネ(?[ \cK [ネ] ])ネ/' => 'Operand with no preceding operator {#} m/ネ(?[ \cK [ネ{#}] ])ネ/',
 '/ネ(?[ \0004 ])ネ/' => 'Need exactly 3 octal digits {#} m/ネ(?[ \0004 {#}])ネ/',
 '/(?[ \o{ネ} ])ネ/' => 'Non-octal character {#} m/(?[ \o{ネ{#}} ])ネ/',
 '/ネ(?[ \o{} ])ネ/' => 'Empty \o{} {#} m/ネ(?[ \o{}{#} ])ネ/',
 '/(?[ \x{ネ} ])ネ/' => 'Non-hex character {#} m/(?[ \x{ネ{#}} ])ネ/',
 '/(?[ \p{ネ} ])/' => 'Can\'t find Unicode property definition "ネ" {#} m/(?[ \p{ネ}{#} ])/',
 '/(?[ \p{ ネ = bar } ])/' => 'Can\'t find Unicode property definition "ネ = bar" {#} m/(?[ \p{ ネ = bar }{#} ])/',
 '/ネ(?[ \t ]/' => "Unexpected ']' with no following ')' in (?[... {#} m/ネ(?[ \\t ]{#}/",
 '/(?[ \t + \e # ネ This was supposed to be a comment ])/' =>
    "Syntax error in (?[...]) {#} m/(?[ \\t + \\e # ネ This was supposed to be a comment ]){#}/",
 'm/(*ネ)ネ/' => q<Unknown '(*...)' construct 'ネ' {#} m/(*ネ){#}ネ/>,
 '/\cネ/' => "Character following \"\\c\" must be printable ASCII {#} m/\\cネ{#}/",
 '/[\cネ]/' => "Character following \"\\c\" must be printable ASCII {#} m/[\\cネ{#}]/",
 '/\b{ネ}/' => "'ネ' is an unknown bound type {#} m/\\b{ネ{#}}/",
 '/\B{ネ}/' => "'ネ' is an unknown bound type {#} m/\\B{ネ{#}}/",
 '/ネ(?<‿name>match)ネ/; #no latin1' => 'Group name must start with a non-digit word character {#} m/ネ(?<‿{#}name>match)ネ/',
);
push @death, @death_utf8;

my @death_utf8_only_under_strict = (
    "m'ネ[\\y]ネ'" => 'Unrecognized escape \y in character class passed through {#} m/ネ[\y{#}]ネ/',
                   => 'Unrecognized escape \y in character class {#} m/ネ[\y{#}]ネ/',
    'm/ネ[ネ-\d]ネ/' => 'False [] range "ネ-\d" {#} m/ネ[ネ-\d{#}]ネ/',
                     => 'False [] range "ネ-\d" {#} m/ネ[ネ-\d{#}]ネ/',
    'm/ネ[\w-ネ]ネ/' => 'False [] range "\w-" {#} m/ネ[\w-{#}ネ]ネ/',
                     => 'False [] range "\w-" {#} m/ネ[\w-{#}ネ]ネ/',
    'm/ネ[ネ-\pM]ネ/' => 'False [] range "ネ-\pM" {#} m/ネ[ネ-\pM{#}]ネ/',
                      => 'False [] range "ネ-\pM" {#} m/ネ[ネ-\pM{#}]ネ/',
    '/ネ[ネ-[:digit:]]ネ/' => 'False [] range "ネ-[:digit:]" {#} m/ネ[ネ-[:digit:]{#}]ネ/',
                           => 'False [] range "ネ-[:digit:]" {#} m/ネ[ネ-[:digit:]{#}]ネ/',
    '/ネ[\d-\s]ネ/' => 'False [] range "\d-" {#} m/ネ[\d-{#}\s]ネ/',
                    => 'False [] range "\d-" {#} m/ネ[\d-{#}\s]ネ/',
    '/ネ[a\zb]ネ/' => 'Unrecognized escape \z in character class passed through {#} m/ネ[a\z{#}b]ネ/',
                   => 'Unrecognized escape \z in character class {#} m/ネ[a\z{#}b]ネ/',
    'm/ネ[:foo:]ネ/' => 'POSIX syntax [: :] belongs inside character classes (but this one isn\'t fully valid) {#} m/ネ[:foo:]{#}ネ/',
                       => 'POSIX syntax [: :] belongs inside character classes (but this one isn\'t fully valid) {#} m/ネ[:foo:]{#}ネ/',
    '/ネ(?c)ネ/' => 'Useless (?c) - use /gc modifier {#} m/ネ(?c{#})ネ/',
                   => 'Useless (?c) - use /gc modifier {#} m/ネ(?c{#})ネ/',
    '/utf8 ネ (?ogc) ネ/' => [
        'Useless (?o) - use /o modifier {#} m/utf8 ネ (?o{#}gc) ネ/',
        'Useless (?g) - use /g modifier {#} m/utf8 ネ (?og{#}c) ネ/',
        'Useless (?c) - use /gc modifier {#} m/utf8 ネ (?ogc{#}) ネ/',
    ],
                            => 'Useless (?o) - use /o modifier {#} m/utf8 ネ (?o{#}gc) ネ/',
);
# Tests involving a user-defined charnames translator are in pat_advanced.t

# In the following arrays of warnings, the value can be an array of things to
# expect.  If the empty string, it means no warning should be raised.


# Key-value pairs of code/error of code that should have non-fatal regexp
# warnings.  Most currently have \x{100} appended to them to force them to be
# upgraded to UTF-8, and the first pass restarted.  Previously this would
# cause some warnings to be output twice.  This tests that that behavior has
# been fixed.

my @warning = (
    'm/\xAG/' => 'Non-hex character \'G\' terminates \x early.  Resolved as "\x0AG" {#} m/\xA{#}G/',
    'm/[\xAG]/' => 'Non-hex character \'G\' terminates \x early.  Resolved as "\x0AG" {#} m/[\xA{#}G]/',
    'm/\x{4__1}\x{100}/' => 'Misplaced _ in \x{} {#} m/\x{4__1}{#}\x{100}/',
    'm/[\x{_41}]\x{100}/' => 'Misplaced _ in \x{} {#} m/[\x{_41}{#}]\x{100}/',
    'm/\o{101_}\x{100}/' => 'Misplaced _ in \o{} {#} m/\o{101_}{#}\x{100}/',
    'm/[\o{1__01}]\x{100}/' => 'Misplaced _ in \o{} {#} m/[\o{1__01}{#}]\x{100}/',
    'm/\b*\x{100}/' => '\b* matches null string many times {#} m/\b*{#}\x{100}/',
    '/\b{g}/a' => "Using /u for '\\b{g}' instead of /a {#} m/\\b{g}{#}/",
    '/\B{gcb}/a' => "Using /u for '\\B{gcb}' instead of /a {#} m/\\B{gcb}{#}/",
    '/\B{ sb }/a' => "Using /u for '\\B{ sb }' instead of /a {#} m/\\B{ sb }{#}/",
    '/[\08]/' => 'Non-octal character \'8\' terminates \0 early.  Resolved as "\0008" {#} m/[\08{#}]/',
    '/[\018]/' => 'Non-octal character \'8\' terminates \0 early.  Resolved as "\0018" {#} m/[\018{#}]/',
    '/\08/' => 'Non-octal character \'8\' terminates \0 early.  Resolved as "\0008" {#} m/\08{#}/',

    '/\018/' => 'Non-octal character \'8\' terminates \0 early.  Resolved as "\0018" {#} m/\018{#}/',
    '/(?=a)*/' => '(?=a)* matches null string many times {#} m/(?=a)*{#}/',

    # These two tests do not include the marker, because regcomp.c no
    # longer knows where it goes by the time this warning is emitted.
    # See [perl #122680] regcomp warning gives wrong position of
    # problem.
    '/(?=a){1,3}\x{100}/' => 'Quantifier unexpected on zero-length expression in regex m/(?=a){1,3}\x{100}/',
    '/(a|b)(?=a){3}\x{100}/' => 'Quantifier unexpected on zero-length expression in regex m/(a|b)(?=a){3}\x{100}/',

    # The same warnings for other empty expressions, some with code
    '/(?:(?=a))+\x{100}/' => [ '(?:(?=a))+ matches null string many times {#} m/(?:(?=a))+{#}\x{100}/',
                               'Quantifier unexpected on zero-length expression in regex m/(?:(?=a))+\x{100}/',
                             ],
    '/(?:\b)*\x{100}/' => '(?:\b)* matches null string many times {#} m/(?:\b)*{#}\x{100}/',
    '/(?:\b){0}\x{100}/' => 'Quantifier unexpected on zero-length expression in regex m/(?:\b){0}\x{100}/',
    '/(?:\b){0,3}\x{100}/' => "",
    '/(?:\b)?\x{100}/' => "",
    '/((?=a)){2,}\x{100}/' => '((?=a)){2,} matches null string many times {#} m/((?=a)){2,}{#}\x{100}/',
    '/((?=a)){2}\x{100}/' => "",
    '/(?{1})+\x{100}/' => [ '(?{1})+ matches null string many times {#} m/(?{1})+{#}\x{100}/',
                            'Quantifier unexpected on zero-length expression in regex m/(?{1})+\x{100}/',
                          ],
    '/(?{1}){3}\x{100}/' => 'Quantifier unexpected on zero-length expression in regex m/(?{1}){3}\x{100}/',
    '/(?{1}){1}\x{100}/' => 'Quantifier unexpected on zero-length expression in regex m/(?{1}){1}\x{100}/',
    # Only the old compiler warns about an optional block
    'no re "nurex"; m/(?:(?{1}))?\x{100}/' => 'Quantifier unexpected on zero-length expression in regex m/(?:(?{1}))?\x{100}/',
    '/(?:(?=a)(?{1})){3}\x{100}/' => 'Quantifier unexpected on zero-length expression in regex m/(?:(?=a)(?{1})){3}\x{100}/',
    '/(?:(?=a)(?{1}))*\x{100}/' => '(?:(?=a)(?{1}))* matches null string many times {#} m/(?:(?=a)(?{1}))*{#}\x{100}/',
    '/(?:(?=a)(?{1}))?\x{100}/' => "",
    '/((?{1})){3}\x{100}/' => "",
    '/(?:(?{1})|x)+\x{100}/' => "",
    '/(?=(?1))+\x{100}(a)/' => [ '(?=(?1))+ matches null string many times {#} m/(?=(?1))+{#}\x{100}(a)/',
                                 'Quantifier unexpected on zero-length expression in regex m/(?=(?1))+\x{100}(a)/',
                               ],

    '/(?=(?1))ab\x{100}(?(DEFINE)(a\K))/' => '\K is ignored in a group called from lookahead/lookbehind {#} m/(?=(?1){#})ab\x{100}(?(DEFINE)(a\K))/',
    '/(?<!(?&x))(?<x>\x{100}\K)/' => '\K is ignored in a group called from lookahead/lookbehind {#} m/(?<!(?&x){#})(?<x>\x{100}\K)/',
    '/(?=(?1))(?=(?1))((?2))((?3))(\x{100}\K)/' => '\K is ignored in a group called from lookahead/lookbehind {#} m/(?=(?1){#})(?=(?1))((?2))((?3))(\x{100}\K)/',
    '/(\x{100}\K)((?1))(?=a(?-1))/' => '\K is ignored in a group called from lookahead/lookbehind {#} m/(\x{100}\K)((?1))(?=a(?-1){#})/',
    '/\x{100}\K(?=(?R)?)/' => '\K is ignored in a group called from lookahead/lookbehind {#} m/\x{100}\K(?=(?R){#}?)/',
    '/(?>(?1))(\x{100}\K)/' => "",
    '/(?=(?1))(\x{100})\K/' => "",
    '/(?=(?1))(\x{100}(?(DEFINE)(\K)))/' => "",
    '/\_/' => "",
    '/[\006]/' => "",
    '/[a-b]/' => "",
    '/a{1,1}?\x{100}/' => 'Useless use of greediness modifier \'?\' {#} m/a{1,1}?{#}\x{100}/',
    "/(?[ [ % - % ] ])/" => "",
    "/(?[ [ : - \\x$colon_hex ] ])\\x{100}/" => "\": - \\x$colon_hex \" is more clearly written simply as \":\" {#} m/(?[ [ : - \\x$colon_hex {#}] ])\\x{100}/",
    "/(?[ [ \\x$colon_hex - : ] ])\\x{100}/" => "\"\\x$colon_hex\ - : \" is more clearly written simply as \":\" {#} m/(?[ [ \\x$colon_hex - : {#}] ])\\x{100}/",
    "/(?[ [ \\t - \\x$tab_hex ] ])\\x{100}/" => "\"\\t - \\x$tab_hex \" is more clearly written simply as \"\\t\" {#} m/(?[ [ \\t - \\x$tab_hex {#}] ])\\x{100}/",
    "/(?[ [ \\x$tab_hex - \\t ] ])\\x{100}/" => "\"\\x$tab_hex\ - \\t \" is more clearly written simply as \"\\t\" {#} m/(?[ [ \\x$tab_hex - \\t {#}] ])\\x{100}/",
    "/(?[ [ $B_hex - C ] ])/" => "Ranges of ASCII printables should be some subset of \"0-9\", \"A-Z\", or \"a-z\" {#} m/(?[ [ $B_hex - C {#}] ])/",
    "/(?[ [ A - $B_hex ] ])/" => "Ranges of ASCII printables should be some subset of \"0-9\", \"A-Z\", or \"a-z\" {#} m/(?[ [ A - $B_hex {#}] ])/",
    "/(?[ [ $low_mixed_alpha - $high_mixed_alpha ] ])/" => "Ranges of ASCII printables should be some subset of \"0-9\", \"A-Z\", or \"a-z\" {#} m/(?[ [ $low_mixed_alpha - $high_mixed_alpha {#}] ])/",
    "/(?[ [ $low_mixed_digit - $high_mixed_digit ] ])/" => "Ranges of ASCII printables should be some subset of \"0-9\", \"A-Z\", or \"a-z\" {#} m/(?[ [ $low_mixed_digit - $high_mixed_digit {#}] ])/",
    "/[alnum]/" => "",
    "/[^alnum]/" => "",
    # The old compiler takes these for a POSIX class with a few mistakes. What
    # nurex says of such texts is tested near the end of this file.
    'no re "nurex"; /[[:di#it:foo]\x{100}/x' => 'Assuming NOT a POSIX class since there is no terminating \']\' {#} m/[[:di#it:{#}foo]\x{100}/',
    'no re "nurex"; /[[:dgit]]\x{100}/' => [ 'Assuming NOT a POSIX class since there is no terminating \':\' {#} m/[[:dgit{#}]]\x{100}/',
                              $only_strict_marker . 'Unescaped literal \']\' {#} m/[[:dgit]]{#}\x{100}/',
                            ],
    'no re "nurex"; /[[:dgit:foo]\x{100}/' => 'Assuming NOT a POSIX class since there is no terminating \']\' {#} m/[[:dgit:{#}foo]\x{100}/',
    '/[[:dgt]]\x{100}/' => $only_strict_marker . 'Unescaped literal \']\' {#} m/[[:dgt]]{#}\x{100}/',      # Far enough away from a real class to not be recognized as one
    '/[[:dgt:foo]\x{100}/' => "",
    'no re "nurex"; /[[digit]\x{100}/' => [ 'Assuming NOT a POSIX class since there must be a starting \':\' {#} m/[[{#}digit]\x{100}/',
                             'Assuming NOT a POSIX class since there is no terminating \':\' {#} m/[[digit{#}]\x{100}/',
                           ],
    'no re "nurex"; /[[alpha]]\x{100}/' => [ 'Assuming NOT a POSIX class since there must be a starting \':\' {#} m/[[{#}alpha]]\x{100}/',
                              'Assuming NOT a POSIX class since there is no terminating \':\' {#} m/[[alpha{#}]]\x{100}/',
                              $only_strict_marker . 'Unescaped literal \']\' {#} m/[[alpha]]{#}\x{100}/',
                           ],
    'no re "nurex"; /[[^word]\x{100}/' => [ 'Assuming NOT a POSIX class since the \'^\' must come after the colon {#} m/[[^{#}word]\x{100}/',
                              'Assuming NOT a POSIX class since there must be a starting \':\' {#} m/[[^{#}word]\x{100}/',
                              'Assuming NOT a POSIX class since there is no terminating \':\' {#} m/[[^word{#}]\x{100}/',
                            ],
    'no re "nurex"; /[[   ^   :   x d i g i t   :   ]   ]\x{100}/' => [ 'Assuming NOT a POSIX class since no blanks are allowed in one {#} m/[[   {#}^   :   x d i g i t   :   ]   ]\x{100}/',
                                               'Assuming NOT a POSIX class since the \'^\' must come after the colon {#} m/[[   ^{#}   :   x d i g i t   :   ]   ]\x{100}/',
                                               'Assuming NOT a POSIX class since no blanks are allowed in one {#} m/[[   ^   {#}:   x d i g i t   :   ]   ]\x{100}/',
                                               'Assuming NOT a POSIX class since no blanks are allowed in one {#} m/[[   ^   :   {#}x d i g i t   :   ]   ]\x{100}/',
                                               'Assuming NOT a POSIX class since no blanks are allowed in one {#} m/[[   ^   :   x d i g i t   :   ]{#}   ]\x{100}/',
                                               $only_strict_marker . 'Unescaped literal \']\' {#} m/[[   ^   :   x d i g i t   :   ]   ]{#}\x{100}/',
                            ],
    'no re "nurex"; /[foo:lower:]]\x{100}/' => [ 'Assuming NOT a POSIX class since it doesn\'t start with a \'[\' {#} m/[foo{#}:lower:]]\x{100}/',
                                  $only_strict_marker . 'Unescaped literal \']\' {#} m/[foo:lower:]]{#}\x{100}/',
                                ],
    'no re "nurex"; /[[;upper;]]\x{100}/' => [ 'Assuming NOT a POSIX class since a semi-colon was found instead of a colon {#} m/[[;{#}upper;]]\x{100}/',
                                'Assuming NOT a POSIX class since a semi-colon was found instead of a colon {#} m/[[;upper;]{#}]\x{100}/',
                                $only_strict_marker . 'Unescaped literal \']\' {#} m/[[;upper;]]{#}\x{100}/',
                              ],
    'no re "nurex"; /[foo;punct;]]\x{100}/' => [ 'Assuming NOT a POSIX class since it doesn\'t start with a \'[\' {#} m/[foo{#};punct;]]\x{100}/',
                                  'Assuming NOT a POSIX class since a semi-colon was found instead of a colon {#} m/[foo;{#}punct;]]\x{100}/',
                                  'Assuming NOT a POSIX class since a semi-colon was found instead of a colon {#} m/[foo;punct;]{#}]\x{100}/',
                                  $only_strict_marker . 'Unescaped literal \']\' {#} m/[foo;punct;]]{#}\x{100}/',
                                ],
   '/[][[:alpha:]]/' => "",        # [perl #127581]
   '/[][[:alpha:]\\@\\\\^_?]/' => "", # [perl #131522]
    '/([.].*)[.]/'   => "",    # [perl #127582]
    '/[.].*[.]/'     => "",    # [perl #127604]
    '/abc/xix' => "",
    '/(?xmsixp:abc)/' => $only_strict_marker . '(?p) in the pattern - use the /p modifier {#} m/(?xmsixp{#}:abc)/',
    '/(?xmsixp)abc/' => $only_strict_marker . '(?p) in the pattern - use the /p modifier {#} m/(?xmsixp{#})abc/',
    '/(?xxxx:abc)/' => "",

); # See comments before this for why '\x{100}' is generally needed

# These need the character 'ネ' as a marker for mark_as_utf8()
my @warnings_utf8 = mark_as_utf8(
    'm/ネ\b*ネ/' => '\b* matches null string many times {#} m/ネ\b*{#}ネ/',
    '/(?=ネ)*/' => '(?=ネ)* matches null string many times {#} m/(?=ネ)*{#}/',

);

push @warning, @warnings_utf8;

my @warning_only_under_strict = (
    '/[\N{U+00}-\x01]\x{100}/' => 'Both or neither range ends should be Unicode {#} m/[\N{U+00}-\x01{#}]\x{100}/',
    '/[\x00-\N{SOH}]\x{100}/' => 'Both or neither range ends should be Unicode {#} m/[\x00-\N{U+01}{#}]\x{100}/',
    '/[\N{DEL}-\o{377}]\x{100}/' => 'Both or neither range ends should be Unicode {#} m/[\N{U+7F}-\o{377}{#}]\x{100}/',
    '/[\o{0}-\N{U+01}]\x{100}/' => 'Both or neither range ends should be Unicode {#} m/[\o{0}-\N{U+01}{#}]\x{100}/',
    '/[\000-\N{U+01}]\x{100}/' => 'Both or neither range ends should be Unicode {#} m/[\000-\N{U+01}{#}]\x{100}/',
    '/[\N{DEL}-\377]\x{100}/' => 'Both or neither range ends should be Unicode {#} m/[\N{U+7F}-\377{#}]\x{100}/',
    '/[\N{U+00}-A]\x{100}/' => 'Ranges of ASCII printables should be some subset of "0-9", "A-Z", or "a-z" {#} m/[\N{U+00}-A{#}]\x{100}/',
    '/[a-\N{U+FF}]\x{100}/' => 'Ranges of ASCII printables should be some subset of "0-9", "A-Z", or "a-z" {#} m/[a-\N{U+FF}{#}]\x{100}/',
    '/[\N{U+00}-\a]\x{100}/' => "",
    '/[\a-\N{U+FF}]\x{100}/' => "",
    '/[\N{U+100}-\x{101}]/' => "",
    "/[%-%]/" => "",
    "/[:-\\x$colon_hex]\\x{100}/" => "\":-\\x$colon_hex\" is more clearly written simply as \":\" {#} m/[:-\\x$colon_hex\{#}]\\x{100}/",
    "/[\\x$colon_hex-:]\\x{100}/" => "\"\\x$colon_hex-:\" is more clearly written simply as \":\" {#} m/[\\x$colon_hex\-:{#}]\\x{100}/",
    "/[\\t-\\x$tab_hex]\\x{100}/" => "\"\\t-\\x$tab_hex\" is more clearly written simply as \"\\t\" {#} m/[\\t-\\x$tab_hex\{#}]\\x{100}/",
    "/[\\x$tab_hex-\\t]\\x{100}/" => "\"\\x$tab_hex-\\t\" is more clearly written simply as \"\\t\" {#} m/[\\x$tab_hex\-\\t{#}]\\x{100}/",
    "/[$B_hex-C]/" => "Ranges of ASCII printables should be some subset of \"0-9\", \"A-Z\", or \"a-z\" {#} m/[$B_hex-C{#}]/",
    "/[A-$B_hex]/" => "Ranges of ASCII printables should be some subset of \"0-9\", \"A-Z\", or \"a-z\" {#} m/[A-$B_hex\{#}]/",
    "/[$low_mixed_alpha-$high_mixed_alpha]/" => "Ranges of ASCII printables should be some subset of \"0-9\", \"A-Z\", or \"a-z\" {#} m/[$low_mixed_alpha-$high_mixed_alpha\{#}]/",
    "/[$low_mixed_digit-$high_mixed_digit]/" => "Ranges of ASCII printables should be some subset of \"0-9\", \"A-Z\", or \"a-z\" {#} m/[$low_mixed_digit-$high_mixed_digit\{#}]/",
    '/\b<GCB}/' => 'Unescaped literal \'}\' {#} m/\b<GCB}{#}/',
    '/[ ]def]/' => 'Unescaped literal \']\' {#} m/[ ]def]{#}/',
    '/a]+/' => 'Unescaped literal \']\' {#} m/a]{#}+/',

    # A stray ']' or '}' that begins a run of literal characters [GH #23336]
    '/]/'      => 'Unescaped literal \']\' {#} m/]{#}/',
    '/a|]/'    => 'Unescaped literal \']\' {#} m/a|]{#}/',
    '/(?:x)]/' => 'Unescaped literal \']\' {#} m/(?:x)]{#}/',
    '/[a]]/'   => 'Unescaped literal \']\' {#} m/[a]]{#}/',
    '/}/'      => 'Unescaped literal \'}\' {#} m/}{#}/',
    '/a|}/'    => 'Unescaped literal \'}\' {#} m/a|}{#}/',

    # Next to a quantifier, after a group or class, and under /x
    '/]{2}/'     => 'Unescaped literal \']\' {#} m/]{#}{2}/',
    '/(?:x)}*/'  => 'Unescaped literal \'}\' {#} m/(?:x)}{#}*/',
    '/(?:x)}/'   => 'Unescaped literal \'}\' {#} m/(?:x)}{#}/',
    '/[a]}/'     => 'Unescaped literal \'}\' {#} m/[a]}{#}/',
    '/a{2}}/'    => 'Unescaped literal \'}\' {#} m/a{2}}{#}/',
    '/a | ]/x'   => 'Unescaped literal \']\' {#} m/a | ]{#}/',

    '/(?)/' => 'Empty (?) without any modifiers {#} m/(?){#}/', # [perl #132851]

    # Nothing is before the brace that it could quantify
    '/^{/'            => 'Unescaped left brace in regex is passed through {#} m/^{{#}/',
    '/foo|{/'         => 'Unescaped left brace in regex is passed through {#} m/foo|{{#}/',
    '/foo|^{/'        => 'Unescaped left brace in regex is passed through {#} m/foo|^{{#}/',
    '/foo(:?{bar)/'   => 'Unescaped left brace in regex is passed through {#} m/foo(:?{{#}bar)/',
    '/\s*{/'          => 'Unescaped left brace in regex is passed through {#} m/\s*{{#}/',
    '/a{3,4}{/'       => 'Unescaped left brace in regex is passed through {#} m/a{3,4}{{#}/',
);

my @warning_utf8_only_under_strict = mark_as_utf8(
 '/ネ|]/' => 'Unescaped literal \']\' {#} m/ネ|]{#}/', # [GH #23336]
 '/ネ|}/' => 'Unescaped literal \'}\' {#} m/ネ|}{#}/', # [GH #23336]
 '/ネ[᪉-᪐]/; #no latin1' => "Ranges of digits should be from the same group of 10 {#} m/ネ[᪉-᪐{#}]/",
 '/ネ(?[ [ ᪉ - ᪐ ] ])/; #no latin1' => "Ranges of digits should be from the same group of 10 {#} m/ネ(?[ [ ᪉ - ᪐ {#}] ])/",
 '/ネ[᧙-᧚]/; #no latin1' => "Ranges of digits should be from the same group of 10 {#} m/ネ[᧙-᧚{#}]/",
 '/ネ(?[ [ ᧙ - ᧚ ] ])/; #no latin1' => "Ranges of digits should be from the same group of 10 {#} m/ネ(?[ [ ᧙ - ᧚ {#}] ])/",
 '/ネ(?[ [ 𝟘 - 𝟡 ] ])/; #no latin1' => "",
 '/ネ(?[ [ 𝟧 - 𝟱 ] ])/; #no latin1' => "Ranges of digits should be from the same group of 10 {#} m/ネ(?[ [ 𝟧 - 𝟱 {#}] ])/",
 '/ネ(?[ [ 𝟧 - 𝟰 ] ])/; #no latin1' => "Ranges of digits should be from the same group of 10 {#} m/ネ(?[ [ 𝟧 - 𝟰 {#}] ])/",
);

push @warning_only_under_strict, @warning_utf8_only_under_strict;

my @experimental_vlb = (
    '/(?<=(p|qq|rrr))/' => 'Variable length positive lookbehind with capturing' .
                           ' is experimental {#} m/(?<=(p|qq|rrr)){#}/',
    '/(?<!(p|qq|rrr))/' => 'Variable length negative lookbehind with capturing' .
                           ' is experimental {#} m/(?<!(p|qq|rrr)){#}/',
    '/(?| (?=(foo)) | (?<=(foo)|p) )/'
            => 'Variable length positive lookbehind with capturing' .
               ' is experimental {#} m/(?| (?=(foo)) | (?<=(foo)|p) ){#}/',
    '/(?| (?=(foo)) | (?<=(foo)|p) )/x'
            => 'Variable length positive lookbehind with capturing' .
               ' is experimental {#} m/(?| (?=(foo)) | (?<=(foo)|p) ){#}/',
    '/(?| (?=(foo)) | (?<!(foo)|p) )/'
            => 'Variable length negative lookbehind with capturing' .
               ' is experimental {#} m/(?| (?=(foo)) | (?<!(foo)|p) ){#}/',
    '/(?| (?=(foo)) | (?<!(foo)|p) )/x'
            => 'Variable length negative lookbehind with capturing' .
               ' is experimental {#} m/(?| (?=(foo)) | (?<!(foo)|p) ){#}/',
    '/(?<!(foo|bop(*ACCEPT)|bar)baz)/'
            => 'Variable length negative lookbehind with capturing' .
               ' is experimental {#} m/(?<!(foo|bop(*ACCEPT)|bar)baz){#}/',
    '/(?<=(foo|bop(*ACCEPT)|bar)baz)/'
            => 'Variable length positive lookbehind with capturing' .
               ' is experimental {#} m/(?<=(foo|bop(*ACCEPT)|bar)baz){#}/',
);

my @wildcard = (
    # The \x{100} is so that the pattern is UTF-8 when it gets to the property
    'm!\x{100}?(?[\p{name=/KATAKANA/}])$!' =>
        'The Unicode property wildcards feature is experimental', # [GH #17732] Null pointer deref
);

my @deprecated = (
 '/a[b#c]/xx'    => "Use of unescaped '#' in [] is deprecated under /xx"
                  . " {#} m/a[b#{#}c]/",
 '/a[b\#c]/xx'    => "",
 '/a[b
 c]/xx'    => "Use of literal vertical space in [] is deprecated under /xx {#} m/a[b
{#} c]/",
);

# Fatal patterns that also contain a literal '{' or a stray ']' or '}', which
# "use re 'strict'" warns about before the error is found
my %death_strict_warning = (
    '/{(}/' => [ 'Unescaped left brace in regex is passed through {#} m/{{#}(}/',
                 'Unescaped literal \'}\' {#} m/{(}{#}/',
               ],
);
my %death_strict_warning_used;

for my $strict ("", "use re 'strict';") {

    # First time just use @death; but under strict we add the things that fail
    # there.  Doing it this way makes sure that 'strict' doesnt change the
    # things that are already fatal when not under strict.
    if ($strict) {
        for (my $i = 0; $i < @death_only_under_strict; $i += 3) {
            push @death, $death_only_under_strict[$i],    # The regex
                         $death_only_under_strict[$i+2];  # The fatal msg
        }
        for (my $i = 0; $i < @death_utf8_only_under_strict; $i += 3) {

            # Same with the utf8 versions
            push @death, mark_as_utf8($death_utf8_only_under_strict[$i],
                                      $death_utf8_only_under_strict[$i+2]);
        }
    }
    my @death_tests = @death;
    for (my $i = 0; $i < @death_other_under_strict; $i += 3) {
        push @death_tests, $death_other_under_strict[$i],
                           $death_other_under_strict[$i + ($strict ? 2 : 1)];
    }
    for (my $i = 0; $i < @death_tests; $i += 2) {
        my $regex = $death_tests[$i] =~ s/ default_ (on | off) //rx;
        my $expect = fixup_expect($death_tests[$i+1], $strict);
        if ($expect eq "") {
            fail("$0: Internal error: '$death_tests[$i]' should have an error message");
        }
        else {
            no warnings 'experimental::re_strict';
            no warnings 'experimental::uniprop_wildcards';

            my $warnings = $strict && $death_strict_warning{$regex};
            $death_strict_warning_used{$regex}++ if $warnings;

            my $check = sub {
                    my $meaning_of_life;
                    my $eval_string = "$strict $regex";
                    $_ = "x";
                    eval "$eval_string; \$meaning_of_life = 42";
                    ok(! defined $meaning_of_life, display_rx("$eval_string died"));
                    my $error= $@;
                    if ($error =~ qr/\Q$expect/) {
                        ok(1, "... and gave expected message");
                    } else {
                        ok(0, display_rx($eval_string));
                        diag("Have: " . display_rx(add_markers($error)));
                        diag("Want: " . display_rx($death_tests[$i+1]));
                    }
                };

            if ($warnings) {
                my @want = fixup_expect($warnings, $strict);
                my @got = capture_warnings($check);
                is(scalar @got, scalar @want, "... and gave the expected warnings");
                like($got[$_], qr/^\Q$want[$_]/, "... of which this is one")
                    for 0 .. $#want;
            }
            else {
                warning_is($check, undef, "... and no other warnings");
            }
        }
    }
}

# A %death_strict_warning key that matches no pattern in @death would
# silently drop the warning it expects
is(join(", ", grep { ! $death_strict_warning_used{$_} }
                   sort keys %death_strict_warning),
   "", "every %death_strict_warning entry matches a fatal pattern");

for my $strict ("",  "no warnings 'experimental::re_strict'; use re 'strict';") {
    my @warning_tests = @warning;

    # Build the tests for @warning.  Use the strict/non-strict versions
    # appropriately.
    if ($strict) {
        push @warning_tests, @warning_only_under_strict;
    }
    else {
        for (my $i = 0; $i < @warning_only_under_strict; $i += 2) {

            # (?[ ]) are always under strict
            if ($warning_only_under_strict[$i] =~ /\Q(?[/) {
                push @warning_tests, $warning_only_under_strict[$i],  # The regex
                                    $warning_only_under_strict[$i+1];
            }
            else {
                push @warning_tests, $warning_only_under_strict[$i],  # The regex
                                    "";    # No warning because not strict
            }
        }
        for (my $i = 0; $i < @death_only_under_strict; $i += 3) {
            push @warning_tests, $death_only_under_strict[$i],    # The regex
                                 $death_only_under_strict[$i+1];  # The warning
        }
        for (my $i = 0; $i < @death_utf8_only_under_strict; $i += 3) {
            push @warning_tests, mark_as_utf8($death_utf8_only_under_strict[$i],
                                        $death_utf8_only_under_strict[$i+1]);
        }
    }

    foreach my $ref (
        \@warning_tests,
        \@wildcard,
        \@deprecated,
        \@experimental_vlb,
    ){
        my $warning_type;
        my $default_on;
        if ($ref == \@warning_tests) {
            $warning_type = 'regexp, digit';
            $default_on = $strict;
        }
        elsif ($ref == \@deprecated) {
            $warning_type = 'regexp, deprecated';
            $default_on = 1;
        }
        elsif ($ref == \@wildcard) {
            $warning_type = 'experimental::uniprop_wildcards';
            $default_on = 1;
        }
        elsif ($ref == \@experimental_vlb) {
            $warning_type = 'experimental::vlb';
            $default_on = 1;
        }
        else {
            fail("$0: Internal error: Unexpected loop variable");
        }

        for (my $i = 0; $i < @$ref; $i += 2) {
            my $this_default_on = $default_on;
            my $regex = $ref->[$i];
            if ($regex =~ s/ default_ (on | off) //x) {
                $this_default_on = $1 eq 'on';
            }
            my @expect = fixup_expect($ref->[$i+1], $strict);

            # A length-1 array with an empty warning means no warning gets
            # generated at all.
            undef @expect if @expect == 1 && $expect[0] eq "";

            {
                $_ = "x";
                #use feature 'unicode_eval';
                #print STDERR __LINE__, ": ", "eval '$strict no warnings; $regex'", "\n";
                eval "$strict no warnings; $regex";
            }
            my $display = display_rx($regex); # used in the test names.
            if (is($@, "", "$strict $display did not die")) {
                my @got = capture_warnings(sub {
                                        $_ = "x";
                                        eval "$strict $regex" });
                my $count = @expect;
                if (! is(scalar @got, scalar @expect,
                            "... and gave expected number ($count) of warnings"))
                {
                    if (@got < @expect) {
                        $count = @got;
                        note display_rx("Expected warnings not gotten:\n\t"
                                        . join("\n\t", @expect[$count .. $#expect]));
                    }
                    else {
                        note display_rx("Unexpected warnings gotten:\n\t"
                                        . join("\n\t", @got[$count .. $#got]));
                    }
                }
                foreach my $i (0 .. $count - 1) {
                    if (! like($got[$i], qr/\Q$expect[$i]/,
                                               "... and gave expected warning"))
                    {
                        chomp($got[$i]);
                        chomp($expect[$i]);
                        diag(display_rx("GOT\n'$got[$i]'\nEXPECT\n'$expect[$i]'"));
                    }
                    else {
                            # Turning off this type of warning should make the
                            # count go down by at least 1.
                        ok ($count - 1 >= capture_warnings(sub {
                            $_ = "x";
                            eval "$strict no warnings '$warning_type'; $regex;" }
                           ),
                           "... and turning off '$warning_type' warnings suppressed it");

                        # Test that whether the warning is on by default is
                        # correct.  This test relies on the fact that we
                        # are outside the scope of any ‘use warnings’.
                        local $^W;
                        my @warns = capture_warnings(sub {
                                            $_ = "x";
                                            eval "$strict $regex"
                                            });
                        # Warning should be on as well if is testing
                        # '(?[...])' which turns on strict
                        if (   $this_default_on
                            || (    grep { $_ =~ /\Q(?[/ } @expect
                                and $ref != \@warning_tests))
                        {
                           ok @warns > 0, "... and the warning is on by default";
                        }
                        elsif (! (ok @warns == 0,
                                     "... and the warning is off by default"))
                        {
                               diag(display_rx("GOT\n" . join "\n", @warns));
                        }
                    }
                }
            }
        }
    }
}

{
    # Some messages cut a long pattern short, and must not cut it inside a
    # character. Move the characters along so that some offset would. The
    # others show where the error is, and have the whole pattern.
    my $many = "\x{2028}" x 300;
    my %long = (
        'Lookbehind longer' => sub { "(?<=$_[0])x" },
        'Sequence (?#...'   => sub { "$_[0](?#" },
        'Trailing \\'       => sub { "$_[0]\\" },
    );
    my %marked = (
        "'foo' is an"          => ['\b{foo', '}'],
        "Unknown verb pattern" => ['(*FOO)', ''],
    );
    for my $start (sort keys %long) {
        for my $n (30 .. 35) {
            my $re = $long{$start}->("a" x $n . $many);
            my $matched = eval { "x" =~ /$re/i; 1 };
            my $error = $@;
            ok(!$matched && $error =~ /^\Q$start\E/, "$start after $n: error");
            my $valid = utf8::valid($error);
            ok($valid, "... which is well-formed UTF-8");
            ok($valid && $error =~ tr/\x{2028}// < 300, "... and is cut short");
        }
    }

    for my $start (sort keys %marked) {
        my ($before, $after) = @{$marked{$start}};
        for my $n (30 .. 35) {
            my $long = "a" x $n . $many;
            my $re = "$long$before$after";
            my $matched = eval { "x" =~ /$re/i; 1 };
            my $error = $@;
            ok(!$matched && $error =~ /^\Q$start\E/, "$start after $n: error");
            my $valid = utf8::valid($error);
            ok($valid, "... which is well-formed UTF-8");
            ok($valid && $error =~ m{ in m/\Q$long$before <-- HERE $after\E/ at },
               "... and shows the whole pattern");
        }
    }
}

{
    # However long the pattern is, the message shows all of it, with the
    # marker where the error is.
    my @long = (
        '\p{foo}{#}'   => q(Can't find Unicode property definition "foo"),
        '\b{foo{#}}'   => q('foo' is an unknown bound type),
        '\N{{#}U+'     => q(Missing right brace on \N{}),
        '\k{x{#}'      => q(Sequence \k{... not terminated),
        '(?z{#})'      => "Sequence (?z...) not recognized",
        '(?<n{#}'      => "Sequence (?<... not terminated",
        '(*foo:x){#}'  => "Unknown '(*...)' construct 'foo'",
        '[z-a{#}]'     => q(Invalid [] range "z-a"),
        '[[:foo:]{#}]' => "POSIX class [:foo:] unknown",

        # This message has no arguments
        '[{#}b'        => "Unmatched [",
    );

    for my $fill (["a", "a byte"], ["\x{2028}", "a UTF-8"]) {
        my ($char, $kind) = @$fill;
        my $before = $char x 600;
        my $after  = "|" . $char x 600;

        for (my $i = 0; $i < @long; $i += 2) {
            my ($marked, $text) = @long[$i, $i + 1];
            (my $end = $marked) =~ s/\Q{#}//;
            my $expect = "$text in regex; marked by <-- HERE in m/"
                       . "$before$marked$after/";
            $expect =~ s/\Q{#}/ <-- HERE /;

            my $pattern = "$before$end$after";
            eval { qr/$pattern/ };
            is(substr($@, 0, length $expect), $expect,
               "$end is marked in a long pattern, in $kind string");
        }
    }
}

{
    # A quantifier in braces does not hide the warning for the escape. The
    # wide character makes the compiler start again, which must not repeat it.
    use warnings 'regexp';
    for my $pattern ('a\y{2}', 'a\y{2,3}', 'a\y{,3}', 'a\y{ 2 }', 'a\y{2}\x{100}') {
        my $warnings = join "", capture_warnings(sub { eval "qr'$pattern'" });

        like($warnings,
             qr/^Unrecognized escape \\y passed through in regex; marked by <-- HERE in m\/a\\y <-- HERE \{.*\n\z/,
             "$pattern warns once about the escape");
    }

    # Here the brace itself is an error
    for my $pattern ('a\y{', 'a\y{x}') {
        my $died;
        warning_is(sub { $died = ! eval "qr'$pattern'" }, undef,
                   "$pattern gives no warning");
        ok($died, "... and dies");
    }
}

{
    # The number in a call of a group cannot start with a zero
    for my $number ('01', '00', '010') {
        ok(! eval "qr/(a)(?$number)/", "(?$number) dies");

        my $marked = "(a)(?0 <-- HERE " . substr($number, 1) . ")";
        like($@, qr/^\QIllegal pattern in regex; marked by <-- HERE in m\/$marked\//,
             "... and the message points at the zero");
    }
    ok(! eval 'qr/(a)(?0/', "(?0 dies");
    like($@, qr/^\QSequence (?R) not terminated in regex/,
         "... as an unterminated (?R)");
}

{
    # A bare caret asks for the default character set
    no warnings 'experimental::uniprop_wildcards';
    for my $group ('(?^:L)', '(?^i:L)', '(?^)L', '(?^x)L') {
        ok(! eval "qr'\\p{gc=:$group:}'", "$group in a property wildcard dies");
        like($@, qr/^Use of modifier '\^' is not allowed in Unicode property wildcard/,
             "... and the message names the '^'");
    }
}

{
    # \P{} of a named sequence can be in an inverted class with anything else
    my $not_seq = '\P{na=KEYCAP DIGIT ONE}';

    for my $class ((map "[^$not_seq$_]", 'a', '\w', '-',
                                         '\P{na=KEYCAP DIGIT TWO}', '\P{Lu}'),
                   (map "[^$_$not_seq]", 'a', '\w', '-', '\P{Lu}'),
                   $not_seq, "[$not_seq]", "[^\\p{na=KEYCAP DIGIT ONE}]")
    {
        use warnings;
        my $died = 0;
        warning_is(sub { $died = ! eval "qr/$class/" }, undef,
                   "$class gives no warning");
        ok(! $died, '... and no error') or diag($@);
    }

    # The class is parsed again after a warning, which is given only once
    use warnings;
    for my $class ('[^\N{U+61.62}\d-z]', '[\d-z\P{na=KEYCAP DIGIT ONE}]') {
        warning_like(sub { eval "qr/$class/" },
                     qr/^False \[\] range "\\d-"/,
                     "$class warns once");
    }
}

{
    # A \N{} before a range or after it is not one of its ends
    use warnings 'regexp';
    my $mixed = qr/^Both or neither range ends should be Unicode in regex/;

    for my $class ('[\N{U+61}\x00-\x01]', '[\N{U+61}\N{U+62}\x00-\x01]',
                   '[\N{U+61}-\N{U+63}\x00-\x01]', '[\N{U+61}b\x00-\x01]')
    {
        warning_is(sub { eval "qr'(?[ $class ])'" }, undef,
                   "(?[ $class ]) gives no warning");
    }
    warning_is(sub { eval "qr'(?[ [\\x00-\\x01\\N{U+61}] ])'" }, undef,
               '... nor does a \N{} after the range');

    for my $class ('[\N{U+61}\N{U+00}-\x01]', '[\N{U+61}\x00-\N{U+01}]') {
        warning_like(sub { eval "qr'(?[ $class ])'" }, $mixed,
                     "(?[ $class ]) warns");
    }
}

{
    # A class that ends after a hyphen is not terminated, also when the
    # character before the hyphen has a multi-character fold
    my $utf8 = "\x{100}";

    for my $class ('\N{U+DF}-', 'a\N{U+DF}-', '\x{1E9E}-', '\N{U+DF}\N{U+DF}-',
                   '\N{U+DF}\x{1E9E}-')
    {
        for my $before ("", $utf8) {
            my $pattern = "$before\[$class";
            eval { qr/$pattern/i };
            my $error = "Unmatched [ in regex; marked by <-- HERE in m/"
                      . $before . "[ <-- HERE $class/";
            like($@, qr/^\Q$error\E/,
                 "[$class under /i is an unmatched '['"
                 . ($before && ", in a UTF-8 pattern"));
        }
    }
}

{
    # The name of a group has the limit of any identifier, in bytes of UTF-8
    my $longest = $::IS_EBCDIC ? 1279 : 1023;
    my $eacute  = "\N{U+E9}";
    utf8::downgrade($eacute);

    my %name = (
        'ASCII'  => [ "a" x $longest,         "a" x ($longest + 1) ],
        'Latin1' => [ "a" . $eacute x ($longest / 2),
                      "a" . $eacute x ($longest / 2) . "a" ],
        'UTF-8'  => [ "\x{100}" . "a" x ($longest - 2),
                      "\x{100}" . "a" x ($longest - 1) ],
    );

    for my $kind (sort keys %name) {
        my ($fits, $too_long) = @{ $name{$kind} };
        ok(eval { qr/(?<$fits>a)\k<$fits>/ },
           "the longest $kind group name is accepted");

        for ([ '(?<', '>a)' ], [ '(?P<', '>a)' ], [ "(?'", "'a)" ],
             [ '\k<', '>'   ], [ '(?&',  ')'   ], [ '(?(<', '>)a)' ])
        {
            my ($before, $after) = @$_;
            eval { qr/$before$too_long$after/ };

            # Keep the name itself out of the test output
            my $got = $@ =~ s/\Q$too_long\E/NAME/gr;
            like($got, qr{^\QIdentifier too long in regex; marked by <-- HERE in m/${before}NAME <-- HERE $after/ at \E},
                 "a longer $kind name in ${before}NAME$after is an error");
        }
    }
}

{
    # The message for too many capture groups gives the number that is allowed
    my $limit = 65533;
    my $pattern = "()" x $limit;
    ok(eval { qr/$pattern/ }, "$limit capture groups are accepted");

    eval { qr/$pattern()/ };
    my $got = substr $@, 0, 60;     # Keep the pattern out of the test output
    like($got, qr/^\QToo many capture groups (limit is $limit) in regex m\//,
         "one more is an error, which gives the limit");
}

{
    # A few word characters cannot be in a name
    my $circled = "\N{CIRCLED LATIN CAPITAL LETTER B}";
    my $error   = "\\x{24B7} is a \\w char that isn't valid in a name; marked"
                . " by <-- HERE after a$circled<-- HERE b";

    # The message shows the name with a marker, so it does not get another
    eval { qr/x(?<a${circled}b>a)/ };
    like($@, qr{^\Q$error at \E},
         'a character that a group name cannot have is an error, marked once');
}

{
    # An upper case letter in the name tells a verb from the forms with lower
    # case names.  That must not depend on how the pattern is encoded.
    my $wide = "\x{100}";

    my @tests = (
        [ "(*FOO)",        "Unknown verb pattern 'FOO'" ],
        [ "(*fooB:x)",     "Unknown verb pattern 'fooB'" ],
        [ "(*FOO",         "Unterminated verb pattern" ],
        [ "(*FOO:x",       "Unterminated verb pattern argument" ],

        [ "(*foo)",        "Unknown '(*...)' construct 'foo'" ],
        [ "(*foo",         "Unterminated '(*...' construct" ],
        [ "(*foo:X",       "Unterminated '(*...' argument" ],

        # Only A to Z count as upper case here
        [ "(*FOO$wide)",   "Unknown verb pattern 'FOO$wide'" ],
        [ "(*${wide}FOO)", "Unknown verb pattern '${wide}FOO'" ],
        [ "(*foo$wide)",   "Unknown '(*...)' construct 'foo$wide'" ],
    );

    for my $test (@tests) {
        my ($verb, $message) = @$test;
        my $name = display_rx($verb);

        for my $text ("a", $wide) {
            eval { qr/$text$verb/ };
            like($@, qr/^\Q$message\E in regex; marked by/,
                 "the error for $name after " . display_rx($text));
        }
    }
}

{
    # A branch reset group refuses any capture mode inside it, also the one
    # that is in effect already
    my $error = qr/^Capture mode cannot change inside a branch reset group in regex/;

    for my $regex ('(?|(a)|(*retain_capture_mode:b))',
                   '(?|(a)|b(?:c|(*retain_capture_mode:(d))))',
                   '(*clear_capture_mode:(?|(a)|(*clear_capture_mode:b)))')
    {
        my $qr = eval { qr/$regex/ };
        like($@, $error, "m/$regex/ is refused");
    }

    # Before the group and after it either is fine
    for my $regex ('(*retain_capture_mode:a)(?|(a)|(b))(*retain_capture_mode:b)',
                   '(?|(a)|(b))(*clear_capture_mode:b)')
    {
        my $qr = eval { qr/$regex/ };
        is($@, "", "m/$regex/ is accepted");
    }
}

{
    # A whole class that looks like a POSIX one warns whatever the name is
    use warnings 'regexp';

    for my $class ('[:x:]', '[::]', '[:^a:]', '[: :]') {
        warning_like(sub { eval "qr/$class/" },
                     qr/^POSIX syntax \[: :\] belongs inside character classes \(but this one isn't fully valid\) in regex/,
                     "$class warns");
    }
    warning_like(sub { eval "qr/a[..]/" },
                 qr/^POSIX syntax \[\. \.\] belongs inside character classes \(but this one isn't implemented\) in regex/,
                 '[..] warns');
    warning_like(sub { eval "qr/[=+-=]/" },
                 qr/^POSIX syntax \[= =\] belongs inside character classes \(but this one isn't implemented\) in regex/,
                 '[=+-=] warns');

    # These have one of the two only, or something else in the class
    for my $class ('[:]', '[.]', '[=]', '[:x]', '[x:]', '[:x:y]', '[x::]',
                   '[^:x:]', '[:x.]', '[\:x:]', '[.\]x.]')
    {
        warning_is(sub { eval "qr/$class/" }, undef, "$class does not warn");
    }

    # A class with a proper [:name:] in it can have a ":" at both ends too
    for my $class ('[:[:^ascii:]]', '[:[:alpha:]]', '[:a[:digit:]b:]') {
        warning_is(sub { eval "qr/$class/" }, undef, "$class does not warn");
    }

    # A ';' does not end a POSIX class, so the class here ends at the first ']'
    # and the old compiler says that it was meant to.
    for (['[[:alpha;]]', "a"], ['[[:^alpha;]]', "1"]) {
        my ($class, $member) = @$_;
        my @got = capture_warnings(sub {
            no re 'nurex';
            my $qr = eval "qr/^$class\$/";
            like("a]", $qr, "$class is a class and a ']'");
            like(":]", $qr, "... with the ':' in the class");
            unlike($member, $qr, "... and it needs the ']'");
        });
        like($got[0] // "",
             qr/^Assuming NOT a POSIX class since a semi-colon was found instead of a colon/,
             "... and it warns");
    }

    # The same goes for a name that is misspelt as well
    for my $class ('[[:alhpa;]]', '[[:^alhpa;]]') {
        my @got = capture_warnings(sub {
            no re 'nurex';
            my $qr = eval "qr/^$class\$/";
            like("a]", $qr, "$class is a class and a ']'");
            unlike("a", $qr, "... and it needs the ']'");
        });
        like($got[0] // "",
             qr/^Assuming NOT a POSIX class since a semi-colon was found instead of a colon/,
             "... and it warns");
    }
}

{
    # A "{" with nothing before it that it could quantify is a literal. Only
    # under "use re 'strict'" is there a warning, and that needs no "use
    # warnings". Each brace that is marked with # gets one.
    no warnings;
    my $message = 'Unescaped left brace in regex is passed through in regex;'
                . ' marked by <-- HERE in m/%s <-- HERE %s/';

    for my $marked ('#{b', '#{a', '#{2}', 'a|#{b', 'a|#{2}', '^#{b', '(?:#{b)',
                    '(#{b)', '(?i)#{b', '(?=#{b)', 'a++#{b', 'a{3,4}#{b',
                    '\s*#{b', 'a|^#{b', '#{b|#{c')
    {
        my $regex = $marked =~ s/#//gr;
        my @want;
        while ($marked =~ /#\{/g) {
            my ($before, $after) = map s/#//gr, "$`#{", $';
            push @want, sprintf $message, $before, $after;
        }

        my @got = capture_warnings(sub { eval "qr/$regex/" });
        is("@got", "", "m/$regex/ does not warn");

        @got = capture_warnings(sub {
            eval "no warnings 'experimental::re_strict'; use re 'strict'; qr/$regex/";
        });
        @got = grep !/^Unescaped literal/, @got;   # Is for a "}"
        s/ at \(eval .*//s for @got;
        is(join("\n", @got), join("\n", @want), "... but it does under strict");
    }

    # A "^" is no operand, with or without /m. It is still none when it is
    # alone in groups that do nothing but group.
    for my $marked ('(?:^)#{b', '(?:\A)#{b', '(?:(?:\A))#{b', '(?i:^)#{b',
                    '(?:(?i)^)#{b', '(?:^(?i))#{b', '(?n)(^)#{b',
                    '(?:^)+#{b', '(?x)\A #{b', '(?x)(?: ^ ) #{b',
                    'x(?:^)#{b', '(?m)^#{b', '(?m:^)#{b', '(?m)(?:^)#{b',
                    '(?|^)#{b', '(?|\A)#{b', '(?|(?:^))#{b', '(?:(?|^))#{b',
                    '(?:(?|(?:^)))#{b', '(?m)(?|^)#{b')
    {
        my $regex = $marked =~ s/#//gr;
        my ($before, $after) = split /#\{/, $marked;

        my @got = capture_warnings(sub { eval "use warnings; qr/$regex/" });
        @got = grep !/matches null string|zero-length/, @got;
        is("@got", "", "m/$regex/ does not warn");

        @got = capture_warnings(sub {
            eval "no warnings 'experimental::re_strict'; use re 'strict'; qr/$regex/";
        });
        @got = grep !/matches null string|zero-length/, @got;
        s/ at \(eval .*//s for @got;
        is("@got", sprintf($message, "$before\{", $after),
           "... but it does under strict");
    }

    # Here there is something before the brace, even if it is empty
    for my $marked ('a#{b', '$#{b', '(?:$)#{b', '(?=a)#{b', '(?=)#{b',
                    '(?=^)#{b', '(*PRUNE)#{b', '(^)#{b', '(?>^)#{b',
                    '(?:)#{b', '(?:(?:))#{b', '(?:(?i))#{b', '(?:|)#{b',
                    '(?>)#{b', '(?n)()#{b', '(?x)(?: ) #{b', '(?:^)(?:)#{b',
                    '(?:\b)#{b', '(?:\G)#{b', '(?:^|x)#{b', '(?:x^)#{b',
                    '(?:^+)#{b', '(?:^x)#{b', '(?:^$)#{b', '(?:^^)#{b',
                    '(?|^|x)#{b', '(?|(^))#{b')
    {
        my $regex = $marked =~ s/#//gr;
        my ($before, $after) = split /#\{/, $marked;
        my $want = sprintf $message, "$before\{", $after;

        my @got = capture_warnings(sub { eval "use warnings; qr/\$regex/" });
        @got = grep !/matches null string|zero-length/, @got;
        s/ at \(eval .*//s for @got;
        is("@got", $want, "m/$regex/ warns");

        capture_warnings(sub {
            eval "no warnings 'experimental::re_strict'; use re 'strict'; qr/\$regex/";
        });
        like($@, qr/^Unescaped left brace in regex is illegal here/,
             "... and is an error under strict");
    }

    # To the old compiler the ^ is not alone here. t/re/nurex_syntax.t has this
    # for nurex.
    {
        my @got = capture_warnings(sub {
            use warnings;
            no re 'nurex';
            my $regex = '(?:^(?:)){b';
            qr/$regex/;
        });
        is(scalar @got, 1, 'm/(?:^(?:)){b/ warns');
        like($got[0], qr/^Unescaped left brace in regex is passed through/,
             '... about the brace');
    }

    # These are not literals, or are escaped
    for my $regex ('a{2}', '\{b', '[{]b', '(?:a){1,2}') {
        my @got = capture_warnings(sub {
            eval "no warnings 'experimental::re_strict'; use re 'strict'; qr/$regex/";
        });
        is("@got", "", "m/$regex/ does not warn under strict");
    }
}

{
    for my $pattern ('[;upper;]', '[;;]', '[;a;]', '[[;upper;][;upper;]x]') {
        my $error;
        capture_warnings(sub {
            eval q{no warnings 'experimental::re_strict'; use re 'strict';
                   use re 'nurex'; qr/$pattern/};
            $error = $@;
        });
        is($error, '', "nurex accepts $pattern under strict");
        capture_warnings(sub {
            eval q{no warnings 'experimental::re_strict'; use re 'strict';
                   no re 'nurex'; qr/$pattern/};
            $error = $@;
        });
        isnt($error, '', "the old compiler refuses $pattern under strict");
    }
    for my $pattern ('[:alpha;]', '[^:alpha:]') {
        my $error;
        capture_warnings(sub {
            eval q{no warnings 'experimental::re_strict'; use re 'strict';
                   use re 'nurex'; qr/$pattern/};
            $error = $@;
        });
        isnt($error, '', "nurex refuses $pattern under strict");
    }
}

{
    # What only looks like a POSIX class gets its warning when it is certain
    # that it isn't one. Another warning about something later in the bracketed
    # class can come before that, and must not hide it. The marks are where the
    # messages point to, and the number is for the kind of the message there.
    use warnings 'regexp';
    my %message = (
        1 => "Assuming NOT a POSIX class since there is no terminating ':'",
        2 => "Assuming NOT a POSIX class since there is no terminating ']'",
        3 => "Assuming NOT a POSIX class since a semi-colon was found instead"
             . " of a colon",
        4 => 'False [] range "\d-"',
        5 => 'Unrecognized escape \8 in character class passed through',
        6 => 'Non-octal character \'8\' terminates \0 early.  Resolved as'
             . ' "\0018"',
        7 => 'POSIX syntax [: :] belongs inside character classes (but this'
             . " one isn't fully valid)",
        8 => "Assuming NOT a POSIX class since there must be a starting ':'",
        9 => "Assuming NOT a POSIX class since no blanks are allowed in one",
        a => "Assuming NOT a POSIX class since the '^' must come after the colon",
        b => 'POSIX syntax [: :] belongs inside character classes',
        c => 'POSIX syntax [. .] belongs inside character classes (but this'
             . " one isn't implemented)",
        d => 'POSIX syntax [= =] belongs inside character classes (but this'
             . " one isn't implemented)",
    );

    my @both = (
        '[[:alpha:#2\d-#4z]',
        '[[:alpha:#2\8#5]',
        '[[:alpha:#2\8#5\d-#4z]',
        '[:-[#8alpha:]#7\n]]',

        # The pattern is parsed again as UTF-8, and gives each warning once
        '[[:alpha:#2\8#5]\x{100}',
        "[\xe9[:alpha:#2\\8#5]\\x{100}",

        # The other one comes first
        '[\8#5[:alpha:#2x]',
        '[\8#5[:alpha#1]',

        # There is nothing wrong with the POSIX class
        '[[:alpha:]\8#5]',
        '[[:alpha:]\d-#4z]',
    );

    # Nurex gives one message for each place, about what has to be there
    my @nurex = (
        '[[:alpha#1\d-#4z]',
        '[[:alpha#1\8#5]',
        '[[:alpha#1\18#6]',
        '[[:alpha#1\d]',
        '[^[:alpha#1\8#5]',
        '[[:alpha#1\8#5[:digit#1\d-#4z]',
        '[[:alpha#1\8#5]\x{100}',
        'TODO [[:alpha#1;\8#5]',
        'TODO [[:ALPHA#1]]',

        # It is the same for the class itself. The message can come after one
        # for something in the class.
        'TODO [:alpha#1]',
        'TODO [:alpha#142]',
        'TODO [:ALpha#1]',
        'TODO [:blank#1]\x{100}',
        'TODO [[:DIGIT#1]]\x{100}',
        'TODO [:alpha#1\8#5]',
        'TODO [:alpha#1\8#5]\x{100}',
        "TODO [\xe9][:alpha#1\\8#5]\\x{100}",
        'TODO [:alpha:#2x\d-#4z]',
        'TODO [:alpha#1[:digit:]]',
        'TODO [:alpha#1[:digit:]\8#5]',
        'TODO [:alpha#1][[:digit#1]][;;][:alpha:]#b',

        # The marker is where the missing ':' belongs, or at the one that has
        # something before it
        'TODO [#8alpha:]',
        'TODO [^#8ALpha:]',
        'TODO [[ ^#8alpha:]]',
        'TODO [ #9:alpha:]',
        'TODO [^#a:alpha:]',
        'TODO [[^ #a:alpha:]]',
        '[[ #9:^alpha:]]',
        'TODO (?xx)[ #9:alpha:]',
        '[\d-#4[:alpha#1]',

        # [: :], [. .] and [= =] as the whole class
        '[:alpha:]#b',
        '[:^alpha:]#b\x{100}',
        '[:foo:]#7',
        '[: alpha:]#7',
        'TODO [:\8#5:]#7',
        '[:[x:]#7',
        '[:[#8alpha:]#7',
        '[.a.]#c',
        '[=a=]#d',
        'TODO [.].]',
        'TODO [=]=]',
        'TODO [;upper;]',

        # Another '[' is no reason to drop it either
        'TODO [[:digit#1[:x]',
        'TODO [[:digit#1 [:x]',
        'TODO [[:digit#1 [x]]',
        'TODO [[:digit#1 x[:x]',
        'TODO [[:digit#1 [:alpha#1]]',
        'TODO [[:digit#1 [:\8#5]',
        'TODO [[:digit#1[;upper;]]',
    );

    # How the old compiler sees some of them
    my @old = (
        '[[:alpha;#3#2\8#5]',
        '[\[:alpha#1]',
        '[.].]#c',
        '[:[x:]',
    );

    for my $nurex (0, 1) {
        for my $case (@both, $nurex ? @nurex : @old) {
            my $marked = $case;
            local $::TODO = "nurex still has the rule of the old compiler"
                if $marked =~ s/^TODO //;

            my $regex = $marked =~ s/#[1-9a-d]//gr;
            my @want;
            while ($marked =~ /#([1-9a-d])/g) {
                my ($before, $after) = map s/#[1-9a-d]//gr, $`, $';
                push @want, "$message{$1} in regex; marked by <-- HERE in"
                            . " m/$before <-- HERE $after/";
            }

            my @got = capture_warnings(sub {
                $nurex ? eval { use re 'nurex'; qr/$regex/ }
                       : eval { no re 'nurex'; qr/$regex/ };
            });
            s/ at \S+ line \d+\.\n\z// for @got;
            is(join("\n", sort @got), join("\n", sort @want),
               ($nurex ? "nurex" : "the old compiler")
               . " gives each warning for m/$regex/");
        }
    }
}

done_testing();
