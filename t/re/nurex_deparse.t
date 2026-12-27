#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;

local $ENV{PERL_NUREX} = 1;

# Pass Unicode strings through runperl's command line without relying on
# the shell's encoding.
sub codepoints {
    return join ',', unpack 'W*', $_[0];
}

sub deparse {
    my ($source, $label) = @_;
    my $trace = runperl(prog => <<'PROG', args => [codepoints($source)], stderr => 1);
my $pattern = pack q{W*}, split q{,}, $ARGV[0];
use re Debug => qw(DEPARSE);
my $rx = qr/$pattern/;
die q{wrong compiler} unless re::_is_nurex($rx);
PROG
    my @patterns = $trace =~ /\A  Deparsed:   (.*)\n\z/s;
    is(scalar @patterns, 1, "$label emits a deparsed pattern") or diag($trace);
    return unless @patterns == 1;
    utf8::decode($patterns[0]);
    return $patterns[0];
}

is(deparse('abc', 'an unchanged tree'), 'abc', 'print unchanged literal text');
is(deparse(q{a(?:b)c(?:x{2}){3}}, 'literal joining and a fixed product'),
   'abcx{6}', 'print the joined and flattened tree');
is(deparse(q{(?:a{2,})*}, 'an open inner repeat with a gap'),
   q{(?:a{2,})?}, 'retain the gap between the empty and nonempty matches');
is(deparse(q{a{1,2}a{2,3}}, 'adjacent repeats'),
   'a{3,5}', 'print the sum of the repeat bounds');

is(runperl(prog => <<'PROG', stderr => 1),
use re Debug => qw(DEPARSE);
my $rx = qr/(?<name>x)(?:a{2}){3}(?{ 1 })\k<name>/;
PROG
   q{  Deparsed:   (?<name>x)a{6}(?{ 1 })\k<name>} . "\n",
   'keep embedded Perl as source text');

is(runperl(prog => <<'PROG', stderr => 1),
use re Debug => qw(DEPARSE);
my $rx = qr/(?# regex)(?:a{2}){3}(?{ # Perl
 1 })/;
PROG
   "  Deparsed:   a{6}(?{ # Perl\n 1 })\n",
   'discard the regex comment and leave the Perl block alone');

my $comments = deparse("(?x:a{2} # two\n a{3} (?# three) [#] \\#)",
                       'comments between repeated atoms');
unlike($comments, qr/two|three|\(\?\#/, 'discard comments after summing repeats');
like($comments, qr/a\{5\}.*\[\#\].*\\\#/s, 'retain hashes that match');

is(deparse(q{a(?# old explanation)(?:b{2}){3}}, 'an inline comment'),
   'ab{6}', 'drop an inline comment outside extended mode');

my $set = deparse("(?[ [a] # set comment\n + [b] ])",
                  'comment in a regex set');
unlike($set, qr/set comment/, 'omit comments in the shared set reader');

my $compare = <<'PROG';
sub packed_text { return pack q{W*}, split q{,}, $_[0] }

sub capture_text {
    return defined $_[0] ? q{[} . join(q{,}, unpack(q{W*}, $_[0])) . q{]} : q{-};
}

sub match_result {
    my ($rx, $text) = @_;
    return q{miss} unless $text =~ /$rx/;
    my @result = (map { defined $_ ? $_ : q{-} } @-, q{/}, @+);
    push @result, map { capture_text($_) } ($&, $+, $^N);
    for my $name (sort keys %-) {
        push @result, $name, map { capture_text($_) } @{$-{$name}};
    }
    return join q{ }, @result;
}

my ($original, $deparsed) = map { packed_text($_) } splice @ARGV, 0, 2;
my $before = qr/$original/;
my $after = qr/$deparsed/;
die q{wrong compiler} unless re::_is_nurex($before) && re::_is_nurex($after);
for my $encoded (@ARGV) {
    my $text = packed_text($encoded);
    my $want = match_result($before, $text);
    my $got = match_result($after, $text);
    die qq{subject $encoded: expected $want, got $got\n} unless $want eq $got;
    print $got eq q{miss} ? 0 : 1;
}
PROG

my @cases = (
    ['literal brace under extended mode',
     q{(?x:\Aa{ (?#gap) 2}\z)}, '100', 'a{2}', 'aa', 'a'],
    ['comment inside literal braces',
     q{\Aa{(?#gap)2}\z}, '100', 'a{2}', 'aa', 'a'],
    ['comment after a literal comma',
     q{\Aa{2,(?#gap)3}\z}, '100', 'a{2,3}', 'aa', 'aaa'],
    ['comment before a closing brace',
     q{\Aa{2(?#gap)}\z}, '100', 'a{2}', 'aa', 'a'],
    ['comment in a set',
     "\\A(?[ [a] # set comment\n + [b] ])+\\z", '110', 'a', 'bab', 'c'],
    ['literal hash in a negated class under extended mode',
     q{(?x:\A[^#]+\z)}, '10', 'abc', 'a#b'],
    ['comment after a numeric reference',
     q{\A(a)\1(?# separator)2+\z}, '1100', qw(aa2 aa22 a2 aa)],
    ['comment after an octal escape',
     q{\A\12(?# separator)3\z}, '100', "\0123", "\123", "\012"],
    ['a literal hash outside extended mode',
     q{\A(?:a{2}){3}#b\z}, '10', 'aaaaaa#b', 'aaaaaab'],
    ['comment after a scoped flag change',
     "(?x:\\A a (?-x:#) # ignore\n b \\z)", '10', 'a#b', 'ab'],
    ['literal newline and indentation',
     "\\Aa\n  (?:b{2}){2}\\z", '100', "a\n  bbbb", "a\nbbbb", 'a  bbbb'],
    ['comment and tab under extended mode',
     "(?x:\\A a # ignore this\n\t(?:b{2}){2} \\z)", '100', 'abbbb', 'a', "a\tbbbb"],
    ['scoped whitespace and a named capture',
     "(?x:\\A (?<x>a)\n (?-x:\n ) \\k<x> \\z)", '100', "a\n a", 'aa', "a\na"],
    ['multiline class',
     "\\A[a\nb]+\\z", '110', "a\nb", 'ba', 'c'],
    ['line separator in extended mode',
     "(?x:\\A a\x{2028} b \\z)", '10', 'ab', "a\x{2028}b"],
    ['named captures in branch reset arms',
     q{\A(?|(?<word>a)(b)|(?<word>c)(d))\k<word>\z}, '1100', qw(aba cdc abd zxaba)],
    ['relative capture condition',
     q{\A(?:(a)|b)(?(-1)c|d)\z}, '1100', qw(ac bd ad bc)],
    ['capture condition',
     q{\A(?:(?<start>a)|b)(?(<start>)c|d)\z}, '1100', qw(ac bd ad bc)],
    ['lookbehind and lookahead',
     q{(?<!x)(?=(?<look>ab))a(?:b)(?!x)}, '1100', qw(yab abz xab abx)],
    ['scoped repeat and a bare flag change',
     q{\A(?i:a){2}(?-i)b(?:c)d\z}, '1100', qw(AAbcd aabcd AABcd AAbCd)],
    ['conditional assertion with a product in the yes arm',
     q{\A(?(?=a)(?:a{2}){2}|b)\z}, '1100', qw(aaaa b aa ab)],
    ['relative reference before a repeated digit',
     q{\A(a)\g{-1}(?:2)+\z}, '1100', qw(aa2 aa22 a2 aa)],
    ['numeric reference next to a digit',
     q{\A(a)\1(?:2)+\z}, '1100', qw(aa2 aa22 a2 aa)],
    ['scoped flags',
     q{\A(?i:ab)(?-i:cd)(?s:.)\z}, '100', "ABcd\n", "ABCd\n", 'ABcd'],
    ['POSIX, negated and range classes',
     q{\A[[:alpha:]_][^0-9][a-c]{2}\z}, '1100', qw(_zaa azbc a1aa --ab)],
    ['Unicode literals, classes and captures',
     q{\A(?<base>} . chr(0x100) . q{)[\x{101}-\x{103}]\k<base>\z}, '10',
     "\x{100}\x{101}\x{100}", "\x{100}\x{104}\x{100}"],
    ['escaped punctuation and space under /x',
     q{(?x:\A\+\(\[\.\?\]\)\|\#\ \z)}, '10', '+([.?])|# ', '+([.?])|#'],
    ['lazy quantifier',
     q{\A(a+?)(a+)b\z}, '110', qw(aaab aab aabx)],
    ['possessive quantifier',
     q{\A(a++)(a|b)\z}, '10', qw(aaab aaaa)],
);

for my $case (@cases) {
    my ($label, $source, $expected, @subjects) = @$case;
    my $pattern = deparse($source, $label);
    next unless defined $pattern;
    my $results = runperl(prog => $compare,
                          args => [map { codepoints($_) } $source, $pattern, @subjects],
                          stderr => 1);
    is($results, $expected, "$label round-trips with the same spans and captures");
}

done_testing();
