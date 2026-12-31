#!./perl

# Under /ii one character can match text of two pieces of the pattern, as in
# s(?:s|t) on a sharp s. The search for required text has to know where that
# can happen. These look at the plans, and at matches in which a character
# goes over the edge of a piece.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl has no re.pm for optimization()');
}

use strict;
use warnings;
use utf8;
use re qw(nurex eval optimization);

binmode $_, ':utf8' for *STDOUT, *STDERR;

our ($REGMARK, $REGERROR, $runs);

# The longer of the texts that the search looks for
sub required {
    my %plan = %{ optimization($_[0]) };
    my @texts = sort { length $b <=> length $a } map { $_ // '' } @plan{qw(floating anchored)};
    return $texts[0] =~ s/\n\z//r;    # A text at the end can have one
}

# Whether a character can go over an edge, as far as the compiler knows
sub crosses { return optimization($_[0])->{pending_fold} ? 1 : 0 }

sub define { return '(?(DEFINE)' . join('', @_) . ')' }

# No character can go over the edge of a call if the group and what is around
# the call have no letters for that. Each case has the pattern, the text that
# it requires, and subjects that match.
{
    my @cases = (
        [ '\A(?ii:[ac])(?:a|aa)*(?&r)c' . define('(?<r>[^z])'), 'c', ['aabc', 'Cac'],
          'a class in the rule' ],
        [ '\A(?ii:[ac])(?:a|aa)*(?&q)' . define('(?<q>[^z]c)'), 'c', ['aabc', 'Cac'],
          'text in the rule' ],
        [ '(?ii:\A(?:(a)|aa)*\1(?&q)11' . define('(?<q>s)') . ')', '11',
          ['aas11', 'AAS11', 'aaſ11'], 'a letter in the rule and none around the call' ],
        [ '(?ii:(?&q)x(?&r)-' . define('(?<q>as)', '(?<r>ba)') . ')', '-', ['asxba-', 'ASXBA-'],
          'letters at both ends of the rules' ],
        [ '(?ii:(?&q){2}-' . define('(?<q>xs)') . ')', '-', ['xsxs-'], 'a call in a repeat' ],
        [ '(?ii:x(s-)?(?1))', '-', ['xs-', 'xs-s-'], 'a group that stands in the pattern' ],
        [ '(?ii:x(?1)-(as){0})', '-', ['xas-'], 'a group that is repeated {0}' ],
        [ '(?ii:x(?&p)-' . define('(?<p>x(?&q))', '(?<q>s?x)') . ')', '-', ['xxsx-', 'xxx-'],
          'a rule that calls another' ],
        [ '(?ii:x(?&p)--' . define('(?<p>a(?&p)?x)') . ')', '--', ['xax--', 'xaaxx--'],
          'a rule that calls itself' ],
        [ '(?ii:x(?&p)-' . define('(?<p>(?&q)(?&p)?)', '(?<q>c|k)') . ')', '-', ['xckC-', 'xk-'],
          'a rule that calls itself behind another' ],
        [ '(?ii:-a(?R)?x)', '-', ['-ax', '-a-axx'], 'a call of the whole pattern' ],
    );
    for my $case (@cases) {
        my ($pattern, $text, $match, $name) = @$case;
        my $rx = qr/$pattern/;
        is(crosses($rx), 0, "$name: nothing goes over an edge");
        is(required($rx), $text, "$name: the text");
        like($_, $rx, "$name: $_ matches") for @$match;
    }
}

# A character that goes over the edge of a call. Each case has the pattern and
# a subject that has to match as a whole. The first subject has a character
# for each piece.
{
    my @cases = (
        [ 's(?&q)',  ['(?<q>s)'],                  ['ss', 'ß', 'ẞ'], 'into a rule' ],
        [ '(?&q)s',  ['(?<q>s)'],                  ['ss', 'ß'],      'out of a rule' ],
        [ '(?&q)(?&q)', ['(?<q>s)'],               ['ss', 'ß'],      'from one call to the next' ],
        [ '(?&q){2}', ['(?<q>s)'],                 ['ss', 'ß'],      'from one iteration to the next' ],
        [ '(?&q)(?&r)', ['(?<q>f)', '(?<r>i)'],    ['fi', 'ﬁ'],      'between two rules' ],
        [ 'f(?&q)i', ['(?<q>f)'],                  ['ffi', 'ﬃ', 'fﬁ', 'ﬀi'], 'over a rule' ],
        [ 'f(?&q)i', ['(?<q>f?)'],                 ['ffi', 'ﬃ', 'fi', 'ﬁ'], 'over an empty rule' ],
        [ 'f(?&p)', ['(?<p>(?&q)i)', '(?<q>f)'],   ['ffi', 'ﬃ'],     'into a rule of a rule' ],
        [ 'x(?&p)s', ['(?<p>x?(?&q))', '(?<q>s)'], ['xss', 'xß', 'xxß'], 'out of a rule of a rule' ],
        [ '(?&p)', ['(?<p>s(?&p)?)'],              ['ss', 'ß', 'ßß', 'sßs'], 'through a recursion' ],
        [ '(?&p)', ['(?<p>(?&q)|t(?&p)?)', '(?<q>s(?&p)?)'], ['ss', 'ß', 'ﬆ', 'sﬆ'],
          'through two rules that call each other' ],
        [ '(?1)(s){0}s', [],                       ['ss', 'ß'],      'out of a group with {0}' ],
        [ '(?1)(?:(ss?)){0}t', [],                 ['st', 'ﬆ', 'ßt'], 'out of a group in one with {0}' ],
        [ '(?1)x(?:(f(?:f|i))){0}', [],            ['ffx', 'ﬀx', 'ﬁx'],
          'inside a group in one with {0}' ],
        [ '(?1)(?1)(x|s){0}', [],                  ['ss', 'ß', 'xs'], 'between two calls of a group with {0}' ],
        [ '(?&q)s', ['(?<q>s(*ACCEPT)x)'],         ['ss', 'ß'],      'out of a rule with an ACCEPT' ],
        [ '(?&q)t', ['(?<q>s(?:x|(*ACCEPT))x)'],   ['st', 'ﬆ'],      'out of a rule with an ACCEPT in one branch' ],
        [ 's(?&q)s', ['(?<q>(*ACCEPT)x)'],         ['ss', 'ß'],      'over a rule that is only an ACCEPT' ],
        [ 'a(?&q)', ['(?<q>\x{2be})'],             ["a\x{2be}", 'ẚ'], 'a modifier letter in a rule' ],
        [ '(?&q)\x{331}', ['(?<q>xh)'],            ["xh\x{331}", 'xẖ', 'Xẖ'], 'a mark behind a rule' ],
        [ '(?>(?&q)x|s(?&q))', ['(?<q>s)'],        ['ss', 'ß'],      'in an atomic group' ],
    );
    for my $case (@cases) {
        my ($pattern, $rules, $match, $name) = @$case;
        my $rx = qr/(?ii)\A(?:$pattern)\z@{[ @$rules ? define(@$rules) : '' ]}/;
        is(crosses($rx), 1, "$name: a character can go over an edge");
        for my $subject (@$match) {
            like($subject, $rx, "$name: $subject matches");
            my $longer = "--$subject--";
            my $inside = qr/(?ii)-(?:$pattern)-@{[ @$rules ? define(@$rules) : '' ]}/;
            like($longer, $inside, "$name: $longer matches");
        }
    }

    # Under /d a byte string has no sharp s that is an ss, but the same text in
    # UTF-8 has. Under /aa no ASCII letter is part of such a character, but two
    # long s's are.
    my $rx = qr/(?ii)\A(?&q)s\z(?(DEFINE)(?<q>s))/u;
    like("\xdf", $rx, 'a byte string under /u');
    my $under_d = do { no utf8; no feature 'unicode_strings'; '(?^ii:\A(?&q)s\z(?(DEFINE)(?<q>s)))' };
    utf8::downgrade($under_d);
    $rx = qr/$under_d/;
    my $sharp = "\xdf";
    utf8::downgrade($sharp);
    unlike($sharp, $rx, 'a byte string under /d');
    utf8::upgrade($sharp);
    like($sharp, $rx, 'a UTF-8 string under /d');
    unlike("\xdf", qr/(?iiaa)\A(?&q)s\z(?(DEFINE)(?<q>s))/, 'two letters s under /aa');
    like("\x{fb05}", qr/(?iiaa)\A(?&q)\x{17f}t\z(?(DEFINE)(?<q>\x{17f}?))|\A(?&r)\z(?(DEFINE)(?<r>\x{fb05}))/,
         'a ligature under /aa');
}

# If a character can go over an edge, text outside /ii still stands in the
# subject as it is, and so do the characters of a folded literal that are in no
# fold. How far it is from the start is not known, since a character can match
# three letters. Each case has the pattern, the text, and subjects that match.
{
    my @cases = (
        [ '\A(?ii:(?:s|ss)*)(?:a|aa)*[^z]c', 'c', ['ßc', 'ssaabc', 'ßßac'], 'behind a loop' ],
        [ '\A(?ii:s?s?)(?:a|aa)*(?&r)c' . define('(?<r>[^z])'), 'c', ['ßbc', 'ßaabc', 'bc'],
          'behind a call' ],
        [ '\A(?ii:[as]?s?)(?:a|aa)*(?&q)' . define('(?<q>[^z]c)'), 'c', ['ßbc', 'ßaabc'],
          'in a rule' ],
        [ '(?ii:s)(?ii:s|t)+needle', 'needle', ['ßneedle', 'ﬆneedle', 'ẞßneedle'],
          'longer than the least length' ],
        [ '(?ii:(?:s|ss)+-11-)', '-11-', ['ß-11-', 'S-11-'], 'signs and digits of a folded literal' ],
        [ '(?ii:f(?:f|i)+)xc(?ii:s[st])', 'xc', ['ﬀxcß', 'ffixcst', 'ﬃxcﬆ'], 'between two such pieces' ],
        [ '(?ii:s(?:s|t))(?:ab|(?:abc|abd))', 'ab', ['ßab', 'ßabd'], 'what the arms share' ],
        [ '(?ii:s[st])ab(*PRUNE)(?:x|y)long', 'ab', ['ßabxlong'], 'in front of a verb' ],
        [ '(?ii:s[st])b\z', 'b', ['ßb', 'ssb'], 'at the end' ],
        [ '(?ii:(?:s|ss)*)(?:x(?ii:s*)cb|cb(?ii:s))', 'cb', ['ßxßcb', 'ßcbS', 'xcb'], 'at different places of two arms' ],
        [ '(?ii:s[st])(?:c|cc)+(?:cb|cba)', 'ccb', ['ßccb', 'ﬆcccba'], 'of a loop and the arms behind it' ],
        [ '(?ii:s[st])(?:a|aa)+(?&q)' . define('(?<q>[^z]c)'), 'c', ['ßabc', 'ﬆaaac'],
          'behind a loop with text' ],
        [ '(?ii:s[st](x)\1)needle', 'needle', ['ßxXneedle', 'ﬆxxneedle'], 'behind a backreference' ],
    );
    for my $case (@cases) {
        my ($pattern, $text, $match, $name) = @$case;
        my $rx = qr/$pattern/;
        is(crosses($rx), 1, "$name: a character can go over an edge");
        {
            local our $TODO = 'no text is required if a character can go over an edge';
            is(required($rx), $text, "$name: the text");
        }
        for my $subject (@$match) {
            like($subject, $rx, "$name: $subject matches");
            like("$subject$subject", $rx, "$name: $subject$subject matches");
        }
    }

    # The last place of the text can be the end of the only match
    my $rx = qr/(?ii:s[st])b/;
    is(join('|', 'ßbxssbßb' =~ /$rx/g), 'ßb|ssb|ßb', 'every match, up to the end');
    (my $new = 'ßbxssbßb') =~ s/$rx/-/g;
    is($new, '-x--', 'every match is replaced');
    my $subject = 'ßbßb';
    pos($subject) = 2;
    ok($subject =~ /\G(?ii:s[st])b/g, 'from \G');

    # Letters that a longer fold can take are not looked for, nor text that
    # only some matches have or that comes behind a verb
    for my $case (
        [ '(?ii:s[st]t)', 'ßt', 'a letter of a longer fold' ],
        [ '(?ii:a[\x{2be}s])', 'ẚ', 'a letter with a modifier letter' ],
        [ '(?ii:s[st])(?:b|c)', 'ßc', 'one of two texts' ],
        [ '(?ii:s[st])b?', 'ß', 'text that can be left out' ],
        [ '(?ii:s[st])(*ACCEPT)b', 'ß', 'text behind an ACCEPT' ],
        [ '(?ii:s[st])(?&q)b' . define('(?<q>(*ACCEPT))') . '|x', 'x', 'text behind a rule in one arm' ],
        [ '(?ii:s[st])(?!b)', 'ß', 'text of a negative lookahead' ],
        [ '(?<=needle)(?ii:s[st])', 'needleß', 'text in front of the start' ],
    ) {
        my ($pattern, $subject, $name) = @$case;
        my $rx = qr/$pattern/;
        is(required($rx), '', "$name: no text");
        like($subject, $rx, "$name: $subject matches");
    }
}

# What an attempt does has to stay, also if the match cannot succeed.
{
    for my $case (
        [ '\A(?ii:[ac])(?:a|aa)*(?{ $runs++ })(?&q)' . define('(?<q>[^z]c)'), 'a block in front of the call' ],
        [ '\A(?ii:[ac])(?:a|aa)*(?&q)' . define('(?<q>[^z](?{ $runs++ })c)'), 'a block in the rule' ],
        [ '(?ii:s[st])(?:a|aa)*(?{ $runs++ })[^z]c', 'a block where a character can go over an edge' ],
        [ '(?ii:(?&q){2}(?&q)?\z' . define('(?<q>a?c(?{ $runs++ }))') . ')', 'a block and too little room' ],
    ) {
        my ($pattern, $name) = @$case;
        local $runs = 0;
        my $rx = qr/$pattern/;
        my $subject = $name =~ /room/ ? 'bbbac' : $name =~ /edge/ ? 'ssaaa' : 'aaaaa';
        unlike($subject, $rx, "$name: no match");
        cmp_ok($runs, '>', 0, "$name: it runs");
    }

    for my $case (
        [ '(?ii:x(?&q)c' . define('(?<q>[^z](*THEN:t)a)') . ')', 'xab', 't', 'a name in the rule' ],
        [ '(?ii:s[st])(*THEN:e)[^z]c', 'ssab', 'e', 'a name where a character can go over an edge' ],
        [ '(?ii:x(*PRUNE:p)(?&q)' . define('(?<q>[^z]c)') . ')', 'xab', 'p', 'a name in front of the call' ],
    ) {
        my ($pattern, $subject, $error, $name) = @$case;
        local ($REGMARK, $REGERROR);
        my $rx = qr/$pattern/;
        unlike($subject, $rx, "$name: no match");
        $subject =~ $rx;
        is($REGERROR, $error, "$name: \$REGERROR");
    }

    # A call that comes back to itself inside a character dies as it does
    # anywhere else, although nothing can match the rest there.
    my $loop = define('(?<p>(?&p)x|c)');
    for my $case (
        [ '\As(?&p)' . $loop, 'ß', 'behind a letter' ],
        [ '\A[fs](?:(?&p)|c)' . $loop, 'ß', 'behind a class' ],
        [ '\A(s(?&p)|xc)' . $loop, 'ß', 'in a group' ],
        [ '\Af(?&p)' . $loop, 'ﬃ', 'behind a third of a character' ],
        [ '\Af(?&p)' . define('(?<p>f(?&q))', '(?<q>(?&q)x|c)'), 'ﬃ', 'behind two thirds' ],
        [ '\As(?&p)' . define('(?<p>(?:x|)(?&q))', '(?<q>(?&r))', '(?<r>(?&q)x|c)'), 'ß', 'through other rules' ],
        [ '\As(?&p)' . define('(?<p>(?&e)(?&p)x|c)', '(?<e>x?)'), 'ß', 'behind a rule that can be empty' ],
        [ '\As(?&p)' . define('(?<p>(?>(?&p)x)|c)'), 'ß', 'in an atomic group' ],
        [ '\As(?&p)' . define('(?<p>(?:(?&p)x){0,2}c)'), 'ß', 'in a repeat' ],
        [ '\As(?&p)' . define('(?<p>(?(R)(?&p)x|c))'), 'ß', 'in a condition' ],
        [ '\As(?&p)((?<p>(?&p)x|c)){0}', 'ß', 'in a group with {0}' ],
    ) {
        my ($pattern, $subject, $name) = @$case;
        my $rx = qr/(?ii)$pattern/;
        is(eval { $subject =~ $rx; 1 }, undef, "a recursion $name: the match dies");
        like($@, qr/^Infinite recursion/, "a recursion $name: the error");
    }
    # No way inside a character goes on to these
    for my $case (
        [ '\As(?&p)' . define('(?<p>\b(?&p)x|c)'), 'behind a boundary' ],
        [ '\As(?&p)' . define('(?<p>((?&p)x)|c)'), 'in a group of the rule' ],
        [ '\As(?&p)' . define('(?<p>(?=(?&p))x|c)'), 'in a lookahead' ],
        [ '\As(?&p)' . define('(?<p>a(?&p)x|c)'), 'behind another letter' ],
    ) {
        my ($pattern, $name) = @$case;
        my $rx = qr/(?ii)$pattern/;
        is(eval { 'ß' =~ $rx ? 'match' : 'none' }, 'none', "a recursion $name: not reached");
    }

    my $rx = qr/(?ii:[ab]\p{IsNeverDefined}(?&q)@{[ define('(?<q>[^z]c)') ]})/;
    is(eval { 'aab' =~ $rx; 1 }, undef, 'a property that is not defined: the match dies');
    like($@, qr/IsNeverDefined/, 'a property that is not defined: the error');

    $rx = qr/(?ii:s[st])\p{IsNeverDefined}b/;
    is(eval { 'ssa' =~ $rx; 1 }, undef, 'a property that is not defined, in front of text: the match dies');
}

done_testing();
