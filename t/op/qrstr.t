#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;

sub qrstr { return "bare $_[0]" }
sub Other::qrstr { return 'other package' }
sub re::qrstr_extra { return 'longer name' }
sub re::qrstr::helper { return 'nested package' }
is(qrstr('word'), 'bare word', 'bare qrstr is an ordinary subroutine name');
is(Other::qrstr(), 'other package', 'another package can have a qrstr subroutine');
is(re::qrstr_extra(), 'longer name', 'a longer identifier is an ordinary name');
is(re::qrstr::helper(), 'nested package', 're::qrstr can qualify another name');
{
    use feature 'apostrophe_as_package_separator';
    no warnings 'deprecated';
    is(re::qrstr'helper(), 'nested package', 'a legacy package separator still works');
}

my $name = 'world';
my $quoted = re::qrstr/^hello[ ]+$name$/im;
ok(!ref $quoted, 'a pattern string quote returns a string');
is($quoted, '' . qr/^hello[ ]+$name$/im, 'same wrapper as a stringified qr');
like("before\nHELLO world\nafter", qr/$quoted/, 'interpolated modifiers are scoped');
ok('OUTHELLO world' !~ qr/out$quoted/, 'the enclosing literal stays case sensitive');
is(re::qrstr(cat|dog)i, '' . qr(cat|dog)i, 'paired delimiters with modifiers');
my $plain = re::qrstr/ab/;
ok('xxAB' !~ qr/xx$plain/i, 'a plain quote resets enclosing modifiers');

{
    use re 'qrstr';
    my $raw = qrstr/ab|$name/r;
    is($raw, 'ab|world', '/r returns interpolated text without a group');
    ok('AB' =~ qr/\A(?:$raw)\z/i, 'raw text inherits the enclosing flags');
    ok('ab!' =~ qr/\A$raw\z/, 'raw alternation has no implicit grouping');
    is(re::qrstr(\Q$name.\E\d+)r, 'world\.\d+', 'quoting still works under /r');
    is(qrstr//r, '', 'empty raw pattern');
    my $wide = "\x{100}";
    is(qrstr/$wide/r, $wide, 'preserve wide interpolated text');
    for my $mods (qw(ri ir rx rr)) {
        eval "re::qrstr/a/$mods";
        like($@, qr{The /r modifier on re::qrstr must be used alone},
             "reject /$mods");
    }
    eval 'qr/a/r';
    like($@, qr{Unknown regexp modifier}, 'qr still rejects /r');
    my $code = '(?{ 1 })';
    eval { qrstr/$code/r };
    like($@, qr/Code blocks are not allowed/, 'check interpolated raw text');
    {
        use re '/x';
        is(qrstr/a # b/r, 'a # b', 'raw text does not carry lexical /x');
        eval 're::qrstr/a # (?{ 1 })/r';
        like($@, qr/(?-x:Code blocks are not allowed)/,
             'lexical /x cannot hide a code block in raw text');
    }
}

{
    use re '/in';
    $quoted = re::qrstr/(a)(?<word>b)/;
}
ok('AB' =~ qr/\A$quoted\z/ && $1 eq 'B' && $+{word} eq 'B',
   'lexical re modifiers remain in effect after interpolation');

my $chars = 'a+b';
$quoted = re::qrstr{\Q$chars\E};
is($quoted, '' . qr{\Q$chars\E}, 'quotemeta interpolation');
like('a+b', qr/\A$quoted\z/, 'quotemeta preserves the literal plus');
$quoted = re::qrstr '$name';
is($quoted, '' . qr'$name', 'single-quoted patterns keep dollar signs');

{
    local $" = ':';
    my @parts = qw(aa bb);
    is(re::qrstr/x@parts!/i, '' . qr/x@parts!/i, 'arrays use the regexp separator');
    @parts = ();
    is(re::qrstr/@parts/, '' . qr/@parts/, 'a sole empty array interpolates as empty text');

    @parts = qw(aa bb cc);
    my %part = (k => 'kk', j => 'jj');
    is(re::qrstr/x@parts[0, 2]!@part{qw(k j)}/, '' . qr/x@parts[0, 2]!@part{qw(k j)}/,
       'slices are joined like arrays');
    is(re::qrstr/@part{qw(k j)}/, '' . qr/@part{qw(k j)}/, 'a sole slice is joined too');
}

my $unicode = chr(0x100);
$quoted = re::qrstr/\w+$unicode/;
is($quoted, '' . qr/\w+$unicode/, 'Unicode interpolation sets the character rules');
like("abc$unicode", qr/\A$quoted\z/, 'Unicode pattern survives later compilation');

my $invalid = re::qrstr/[/;
ok(length($invalid), 'a syntactically invalid regexp still produces a string');
my $rx = eval { qr/$invalid/ };
like($@, qr/Unmatched \[/, 'the regexp compiler reports the syntax error later');

$quoted = re::qrstr{ a # ignored (?{ die }) }x;
like('a', qr/\A$quoted\z/, 'a trailing x comment ends before the wrapper closes');
$quoted = re::qrstr/(?x:a # (?{ ignored })
    )b/;
like('ab', qr/\A$quoted\z/, 'a scoped x comment can contain a code lookalike');
$quoted = re::qrstr/(?#ignore (?{)a/;
like('a', qr/\A$quoted\z/, 'an inline comment can contain a code lookalike');
$quoted = re::qrstr/[](?{]/;
like('{', qr/\A$quoted\z/, 'a class can contain a code lookalike after a literal ]');
$quoted = re::qrstr/\Q(?{\E/;
like('(?{', qr/\A$quoted\z/, 'source quotemeta escapes a code lookalike');
$quoted = re::qrstr/\(\?\{/;
like('(?{', qr/\A$quoted\z/, 'escapes prevent recognition of the code opener');
$quoted = re::qrstr/[ ^ ](?{]/xx;
like('a', qr/\A$quoted\z/, 'xx whitespace can precede a class complement');

sub pattern_text { re::qrstr/$_[0]/o }
is(pattern_text('first'), '(?^:first)', 'o accepts the first interpolation');
is(pattern_text('second'), '(?^:second)', 'o has no effect on a pattern string');

our $ran;
for my $opener ('(?{', '(??{', '(*{', '(**{') {
    $ran = 0;
    eval 're::qrstr!' . $opener . 'BEGIN { $main::ran++ } })!; 1';
    like($@, qr/Code blocks are not allowed in re::qrstr/, "literal $opener is rejected");
    is($ran, 0, 'Perl does not parse the block');

    my $tail = substr($opener, 1) . '$main::ran++ })';
    eval { re::qrstr/($tail/ };
    like($@, qr/Code blocks are not allowed in re::qrstr/, "interpolated $opener is rejected");
    is($ran, 0, 'interpolated code did not run');
}

$ran = 0;
eval <<'PERL';
    re::qrstr!${\do { my $ignored = '['; q{x} }}(?{ ${\do { BEGIN { $main::ran++ } q{x} }} })!;
PERL
like($@, qr/Code blocks are not allowed in re::qrstr/, 'ignore regexp punctuation in Perl interpolation');
is($ran, 0, 'the lexer rejected the literal opener before parsing its body');

$quoted = re::qrstr!${\do { my $ignored = '(?{'; q{x} }}!;
like('x', qr/\A$quoted\z/, 'a code lookalike in a Perl expression is outside the pattern');

$ran = 0;
my $with_code = qr/a(?{ $ran++ })/;
eval { re::qrstr/$with_code/ };
like($@, qr/Code blocks are not allowed in re::qrstr/, 'reject code from an interpolated qr object');
is($ran, 0, 'the interpolated regexp was never executed');

is(runperl(prog => q{
    use re Debug => q{PARSE};
    my $name = q{word};
    my $string = re::qrstr/^$name$/i;
    print $string;
}, stderr => 1), '(?^i:^word$)', 're::qrstr produces no regex compiler trace');

my $deparsed = runperl(switches => ['-MO=Deparse'], stderr => 1, prog => q{
    my $name = q{word};
    print re::qrstr(^$name$)i;
    print re::qrstr(^$name$)r;
});
like($deparsed, qr/print re::qrstr\W/, 'deparsing keeps the namespace qualifier');
like($deparsed, qr/print re::qrstr\W.*\Wr;/, 'deparsing keeps the raw modifier');
unlike($deparsed, qr/While deparsing/, 'the qualified quote needs no CORE lookup');

done_testing();
