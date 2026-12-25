#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;
use re 'nurex';

# The variable is read at startup, so it selects the compiler only in
# the interpreters started here.
local $ENV{PERL_NUREX} = 1;

ok(re::_is_nurex(qr/x/), 'patterns in this file are compiled by Nu-regex');

sub pretty {
    my ($source, $label) = @_;
    # Keep the pattern's whitespace and punctuation out of the command line.
    my $trace = runperl(prog => <<'PROG', args => [unpack('H*', $source)], stderr => 1);
my $source = pack q{H*}, $ARGV[0];
use re Debug => qw(PRETTY);
use re qw(eval);
my $rx = qr/$source/;
die q{wrong compiler} unless re::_is_nurex($rx);
PROG
    # A run-time pattern with code can be compiled once to locate the
    # blocks and again with the resulting Perl ops.
    my ($pattern) = reverse($trace =~ /^  Pretty:     (\(\?x:.*?)\n(?=^  Pretty:     |\z)/msg);
    ok(defined $pattern, "$label produces a multiline extended-mode pattern")
        or diag($trace);
    return $pattern;
}

my $compare = <<'PROG';
use re qw(eval);
sub match_result {
    my ($rx, $text) = @_;
    return q{miss} unless $text =~ /$rx/;
    my @spans = map { defined $_ ? $_ : q{-} } @-, q{/}, @+;
    for my $name (sort keys %-) {
        push @spans, $name,
            map { defined $_ ? q{[} . unpack(q{H*}, $_) . q{]} : q{-} } @{$-{$name}};
    }
    return join q{ }, @spans;
}

my ($original, $pretty) = map { pack q{H*}, $_ } splice @ARGV, 0, 2;
my $before = qr/$original/;
my $after = qr/$pretty/;
die q{wrong compiler} unless re::_is_nurex($before) && re::_is_nurex($after);
for my $encoded (@ARGV) {
    my $text = pack q{H*}, $encoded;
    my $want = match_result($before, $text);
    my $got = match_result($after, $text);
    die qq{subject $encoded: expected $want, got $got\n} unless $want eq $got;
    print $got eq q{miss} ? 0 : 1;
}
PROG

my @cases = (
    ['extended flags on both sides of the dash',
     q{\A(?xx-x:[ ])(?ix-msx:a b)\z}, '100', ' A b', 'A b', ' Ab'],
    ['short whitespace escapes',
     "a\nb\tc\rd\fe", '100', "a\nb\tc\rd\fe", 'abcde', 'a b c d e'],
    ['literal spaces in a nested scope under /xx',
     q{(?xx:\A(?-x:[ a] #)\z)}, '110', 'a #', '  #', 'a#'],
    ['reset and mixed modifiers',
     q{\A(?i-mx:a b)(?^:# c)\z}, '100', 'A b# c', 'Ab# c', 'A b# C'],
    ['escaped spaces and hashes in a class-sensitive scope',
     q{(?xx:\Aa\ b\#c\z)}, '100', 'a b#c', 'ab#c', 'a bc'],
    ['literal brace under extended mode',
     q{(?x:\Aa{ (?#gap) 2}\z)}, '100', 'a{2}', 'aa', 'a'],
    ['comment inside literal braces',
     q{\Aa{(?#gap)2}\z}, '100', 'a{2}', 'aa', 'a'],
    ['comment after a literal comma',
     q{\Aa{2,(?#gap)3}\z}, '100', 'a{2,3}', 'aa', 'aaa'],
    ['comment before a closing brace',
     q{\Aa{2(?#gap)}\z}, '100', 'a{2}', 'aa', 'a'],
    ['literal spaces and hash', q{\Aa b#c\z}, '100', 'a b#c', 'ab#c', 'a b'],
    ['literal newline and space', "\\Aa\n b\\z", '100', "a\n b", 'ab', 'a b'],
    ['bare modifier before a choice', q{\Aa(?-x)(b|c)d\z}, '110',
     qw(abd acd), "a\n    bd"],
    ['extended choice inside a literal scope', q{\A(?-x:a(?x:b|c)d)\z}, '110',
     qw(abd acd), "a\n    bd"],
    ['branch reset and named reference',
     q{\A(?|cat(?<w>s)|dog(?<w>y))\k<w>(?:!{2}){3}\z}, '1100',
     qw(catss!!!!!! dogyy!!!!!! catsy!!!!!! dogyy!!!!!)],
    ['assertion condition', q{\A(?(?=a)ab|cd)\z}, '1100', qw(ab cd ad cb)],
    ['joined literals, promoted repeat and alternation',
     q{\Aa(?:b)c(?:x{2}){3}(?:bird|fish)\z}, '1100',
     qw(abcxxxxxxbird abcxxxxxxfish abcxxxxxbird abxxxxxxfish)],
    ['literal hashes and spaces under extended mode',
     "(?x:\\A a \\# \\  [# ] # discard this regex comment\n b \\z)", '1100',
     q{a# #b}, q{a#  b}, q{a# b}, q{a#b}],
    ['inline case, whitespace and dot scopes',
     q{\A(?i:ab)(?-x: #)(?s:.)cd\z}, '100', "AB #\ncd", "AB#\ncd", "AB #\nCD"],
    ['nested captures and a named condition',
     q{\A(?:(?<left>a)((b))|c)(?(<left>)\k<left>|d)\z}, '1100', qw(aba cd abb ca)],
);

for my $case (@cases) {
    my ($label, $source, $expected, @subjects) = @$case;
    my $pattern = pretty($source, $label);
    next unless defined $pattern;
    my $result = runperl(prog => $compare,
                         args => [map { unpack 'H*', $_ } $source, $pattern, @subjects],
                         stderr => 1);
    is($result, $expected, "$label retains the same match and capture spans");
    if ($label eq 'joined literals, promoted repeat and alternation') {
        like($pattern, qr/abc.*x\{6\}.*bird.*\|.*fish/s,
             'pretty output shows joined text and the reduced repeat before the arms');
    }
}

is(pretty("(?x: aa # drop this\n | b)", 'comment before bar'), <<'EXPECTED' =~ s/\n\z//r,
(?x:
    (?x:
        aa
      | b
    )
)
EXPECTED
   'align the arms and discard ignored text before the bar');

is(pretty(q{(?<word>[ab]+[cd])}, 'terms in a named capture'),
   "(?x:\n    (?<word> [ab]++ [cd] )\n)",
   'separate complete terms and keep the possessive suffix attached');

for my $pattern (q{a b c}, q{a\ b\ c}) {
    is(pretty($pattern, 'a word with two spaces'),
       "(?x:\n    a [ ] b [ ] c\n)", 'distinguish literal spaces from layout');
}
is(pretty(q{(?-x:a b#)}, 'translate a literal scope'),
   "(?x:\n    (?x: a [ ] b [#] )\n)", 'enable layout inside a literal scope');

is(pretty("a\nb\tc\rd\fe", 'control characters'),
   "(?x:\n    a \\n b \\t c \\r d \\f e\n)",
   'use familiar short escapes for line breaks and tabs');

my $literal = runperl(prog => q{
    use re Debug => qw(DUMP);
    my $rx = qr/a [ ] b [ ] c/x;
}, stderr => 1);
like($literal, qr/EXACT <a b c>/, 'singleton classes join into one literal word');

my $xx = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(PRETTY);
my $rx = qr/\A[ ^ a b ](?x:[a b])\z/xx;
PROG
my ($display) = $xx =~ /\A  Pretty:     (\(\?xx:.*\))\n\z/s;
ok(defined $display, 'keep outer /xx when indenting a class') or diag($xx);
if (defined $display) {
    my $copy = qr/$display/;
    ok("A " =~ $copy && "aa" !~ $copy && "b " !~ $copy,
       'only the inner /x class treats the space as a member');
}

my $block = q{(?{ # keep this Perl comment
    my $value = 1;
    $value + 1;
})};
my $program = q{use re Debug => qw(PRETTY); my $rx = qr/(?:a{2}){3}} . $block . q{/;};
my $trace = runperl(prog => $program, stderr => 1);
like($trace, qr/\A  Pretty:     \(\?x:.*a\{6\}.*\Q$block\E/s,
     'pretty output keeps the original Perl block and its formatting');

my $eval_source = q{\Aa(?{ 42 })(??{ q{b} })c\z};
my $eval_pretty = pretty($eval_source, 'adjacent eval groups');
like($eval_pretty, qr/^    \Q(?{ 42 })\E\n    \Q(??{ q{b} })\E\n    c/m,
     'consecutive eval groups each occupy one line');
is(runperl(prog => $compare, stderr => 1,
           args => [map { unpack 'H*', $_ } $eval_source, $eval_pretty, 'abc', 'ac']),
   '10', 'eval line breaks preserve the match');

my $group_pretty = pretty(q{\A(a(?{ 42 }))b\z}, 'eval at the end of one arm');
like($group_pretty, qr/^        \Q(?{ 42 })\E\n    \)/m,
     'a closing group delimiter stays off the eval line');

done_testing();
