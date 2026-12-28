#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;

{
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{print re::_is_nurex(qr/x/) ? q{Nu} : q{old}}), 'Nu',
       'the programs run here use Nu-regex');
    my $choices = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?:a|b)*x/, qr/(a|b)*x/);
    }, stderr => 1);
    like($choices, qr/STAR.*ANYOF.*CURLYN.*ANYOF/s,
         'single-character choices use simple loops with and without a capture');
    is(runperl(prog => q{
        my $n = 0;
        q{a} =~ /\A(?:a|[ab])(?{ $n++ })(?!)/;
        print qq{$n };
        print qq{$+{last} } if q{abbx} =~ /(?<last>a|b)*x/;
        print $1 if q{bb} =~ /(?:a|(b))\1/;
    }, stderr => 1), '2 b b', 'keep duplicate retries and captures in and around arms');

    # Under /i an ASCII letter is the class of its two cases, plus
    # the Kelvin sign or the long s outside /aa. A character that
    # can match two, such as the sharp s, keeps the choice.
    my $folded = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?:a|b|c)+x/i, qr/k|s/i, qr/k|s/iaa, qr/a|1/i, qr/a|b|\xdf/i);
    }, stderr => 1);
    like($folded, qr/PLUS.*ANYOF\[ABCabc\].*ANYOF\[KSks\]\[017F 212A\].*ANYOF\[KSks\] .*ANYOF\[1Aa\].*BRANCH/s,
         'single-character choices under /i become classes of both cases');
    unlike($folded, qr/TRIE.*TRIE/s, 'only the choice with a sharp s is left as a choice');

    is(runperl(prog => q{
        for my $s (q{xAbCx}, qq{\x{212a}}, qq{\x{17f}}, q{1}, q{SS}, q{B}) {
            for my $rx (qr/\A(?:a|b|c)+x/i, qr/\A(?:k|s)\z/i, qr/\A(?:k|s)\z/iaa,
                        qr/\A(?:a|1)\z/i, qr/\A(?:a|b|\xdf)\z/i) {
                print $s =~ $rx ? 1 : 0;
            }
            print q{ };
        }
    }, stderr => 1), '00000 01000 01000 00010 00000 00001 ',
       'matches are unchanged for single-character choices under /i');

    is(runperl(prog => q{
        # The root and sequence add two nodes. Fill a slab exactly,
        # then check the first node allocated in the next one.
        for my $n (1, 61, 62, 63) {
            my $p = q{.} x $n;
            my $rx = qr/$p/;
            print qq{$n } if (q{x} x $n) =~ $rx && $+[0] == $n
                         && (q{x} x ($n - 1)) !~ $rx;
        }
    }, stderr => 1), '1 61 62 63 ', 'short patterns and both sides of a slab boundary');

    my $joined = runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/(?i:abc)(?iu:---)(?i:def)/;
        print q{matched} if q{ABC---def} =~ $rx;
    }, stderr => 1);
    like($joined, qr/EXACTFU <abc---def>.*matched/s,
         'non-folding text joins words across scoped modifiers');
    unlike($joined, qr/NOTHING/, 'absorbed groups need no empty instructions');

    is(runperl(prog => q{
        my $rx = qr/^a(?:b)(?|c(?:d)(?<x>e)|f(?:g)(?<x>h))(?<y>i(?:j))(?(<x>)\k<x>|!)\g{-1}$/;
        for (qw(abcdeijeij abfghijhij abfghijeij)) {
            print join(q{/}, $1, $2, $+{x}, $+{y}, $-[1], $-[2]), q{ } if /$rx/;
        }
    }, stderr => 1), 'e/ij/e/ij/4/5 h/ij/h/ij/4/5 ',
       'joining inside branch reset arms preserves names and relative numbering');

    is(runperl(prog => q{
        my $forward = qr/^a(?:b)(?&pair)(?(DEFINE)(?<pair>c(?:d)))$/;
        my $relative = qr/^a(?:b)(c(?:d))(?-1)$/;
        print q{forward} if q{abcd} =~ $forward;
        print q{ relative} if q{abcdcd} =~ $relative && $1 eq q{cd};
    }, stderr => 1), 'forward relative',
       'calls find the capture body after earlier nodes disappear');

    is(runperl(prog => q{
        my $prefix = q{a(?:b)} x 300;
        my $text = q{ab} x 300;
        my $rx = qr/^$prefix(?<last>c(?:d))(?&last)$/;
        print qq{$+{last} $-[1]-$+[1]} if ($text . q{cdcd}) =~ $rx;
    }, stderr => 1), 'cd 600-602',
       'growing and refreshing the index preserves a late capture and its call');

    my $rewrite = runperl(prog => q{
        use re Debug => qw(PARSE OPTIMISE OPTIMISEM);
        my $rx = qr/^a(?:b)(?<z>c(?:d))(?&z)$/;
    }, stderr => 1);
    like($rewrite, qr/Nu-regex literal rewrite.*parse #7 -> node #4 \[7,19\) capture/s,
         'the rewritten capture points back to its original node and source span');

    my $plans = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my $rx = qr/^a(?:b)(?<x>cd){2}(?:foo|bar|fox)(?<=dfoo|bar)!$/;
        for (qw(abcdcdfoo! abcdcdbar! abcdcdfox!)) {
            print /$rx/ ? qq{hit $+{x} $-[1]-$+[1] } : q{miss };
        }
    }, stderr => 1);
    like($plans, qr/literal rewrite.*Final program.*CURLYM.*TRIE-EXACT.*IFMATCH\[-4\.\.-3\]/s,
         'repeat, trie and lookbehind plans follow the rewritten tree');
    like($plans, qr/hit cd 4-6 hit cd 4-6 miss /,
         'both lookbehind widths preserve the final capture and reject the third arm');

    like(runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/.*?b+[bc]{2,5}/;
    }, stderr => 1), qr/MINMOD.*STAR.*PLUS.*CURLY/s,
       'simple unbounded repeats omit the explicit bounds');

    my $repeats = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my @rx = (qr/(a)+b/, qr/(ab|cd)+ab/, qr/(a|bc)+d/, qr/(a(b))+c/);
    }, stderr => 1);
    like($repeats, qr/repeat #\d+ at byte 0 -> CURLYN.*Final program.*CURLYN.*repeat #\d+ at byte 0 -> CURLYM.*Final program.*CURLYM.*CURLYX.*CURLYX/s,
         'fixed repeats specialize while variable widths and inner captures keep loop state');

    my $closing = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my @rx = (qr/(ab)+/, qr/(*clear_capture_mode:(ab))+/);
    }, stderr => 1);
    is(scalar(() = $closing =~ /CURLYM \(close capture at tail\)/g), 2,
       'both capture modes can defer closing until the tail');
    unlike(runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my @rx = (qr/(ab)+\1/, qr/(ab)+(?(1)x|y)/, qr/(ab)+(?{ $1 })/,
                  qr/(ab)+(?1)/, qr/(?:ab)+/);
    }, stderr => 1), qr/close capture at tail/,
       'capture readers and noncapturing loops do not request delayed closing');

    my $wide_loops = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/\x{100}+/, qr/(?:\x{1f600}{3}){4}/, qr/(?:.{3}){5}/);
    }, stderr => 1);
    like($wide_loops, qr/PLUS.*CURLY\{12,12\}.*CURLY\{15,15\}/s,
         'one wide character or dot can use a simple repeat loop');
    unlike($wide_loops, qr/CURLY[MX]/, 'wide characters need no extra loop');

    # A folded wide character is one character on both sides. One that
    # folds to several, like the ff ligature, still needs the general loop.
    my $folded_loops = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/\x{391}+/i, qr/\x{391}{2,5}/i, qr/\x{fb00}+/i);
        print q{matched} if qq{\x{3b1}\x{391}\x{3b1}} =~ /^$rx[1]$/
                         && qq{\x{fb00}fF\x{fb00}} =~ /^$rx[2]$/;
    }, stderr => 1);
    like($folded_loops, qr/PLUS.*EXACTFU_REQ8.*CURLY\{2,5\}.*EXACTFU_REQ8.*CURLYX.*EXACTFU <ff>.*matched/s,
         'one folded wide character can use a simple repeat loop');

    is(runperl(prog => q{
        use re ();
        for my $rx (qr/\x{391}+/i, qr/k+x/i, qr/\x{fb00}+/i) {
            print re::optimization($rx)->{skip} ? 1 : 0;
        }
    }, stderr => 1), '110',
       'a leading run of one folded character skips redundant starts');

    # Text spelled as an extended class of one character, or as a named
    # sequence of wide characters, is still text to join and search for.
    my $spelled = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/^(?[ [a-c] & [b-d] - [c] ])z/, qr/\N{U+BEEF.BEAD}/);
        print q{matched} if q{bz} =~ $rx[0] && qq{\x{beef}\x{bead}} =~ $rx[1]
                         && q{cz} !~ $rx[0];
    }, stderr => 1);
    like($spelled, qr/EXACT <bz>.*anchored "bz".*EXACT_REQ8 <\\x\{beef\}\\x\{bead\}>.*anchored utf8.*matched/s,
         'a one-character set and a named sequence compile to literals');

    is(runperl(prog => q{
        for my $char (chr(233), chr(256), chr(0x20ac), chr(0x1f600)) {
            my $pat = $char;
            utf8::upgrade($pat);
            my $rx = qr/^($pat)+$pat$/;
            my $s = $char x 4;
            print q{hit } if $s =~ $rx && $1 eq $char && $-[1] == 2 && $+[1] == 3;
        }
        print q{bad} if q{aaaa} =~ /\x{100}+/;
        print q{dot} if qq{a\nbc} =~ /(?:.{2}){2}/s && qq{a\nbc} !~ /(?:.{2}){2}/;
    }, stderr => 1), 'hit hit hit hit dot',
       'wide repeats give back one character and dot keeps its newline rules');

    my $wrappers = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my @rx = (qr/(?:a)+/, qr/(?:[ab])*?/, qr/(?:\d){3,5}+/);
    }, stderr => 1);
    like($wrappers, qr/moves quantifier to parse #\d+.*PLUS.*MINMOD.*STAR.*CURLY\{3,5\}<possessive>/s,
         'transfer the group quantifier and its mode to a single atom');
    unlike($wrappers, qr/CURLY[MX]/, 'simple grouped atoms use simple loops');

    is(runperl(prog => q{
        print $1 if q{aaaa} =~ /^((?:a)+)a$/;
        print $1 if q{bbb} =~ /^((?:[ab])*?)b/;
        print q{bad} if q{1234} =~ /^(?:\d){3,5}+\d$/;
        print q{pair} if q{abab} =~ /^(?:ab)+$/ && q{abb} !~ /^(?:ab)+$/;
    }, stderr => 1), 'aaapair', 'group elimination keeps backtracking and atom boundaries');

    my $patterns = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my @rx = (qr/^(?:a{1,3}){2,4}[ab]+[ba]+$/,
                  qr/\A(?:(?:a{2,})+)*b/,
                  qr/(?i:a)+?b/, qr/(?s:.{2,})+./,
                  qr/(?<name>x)(?:a{2}){3}(?{ 1 })\k<name>/,
                  qr/\x{100}(?:a{2}){3}/, qr/\A(?:\.)++[a-z]/,
                  qr/(a)\1(?:2)+/, qr/\x1(?:2)+%/);
    }, stderr => 1);
    my @printed = $patterns =~ /^  Optimized:  (.*)$/mg;
    is(join("\n", @printed), join("\n",
        q{^a{2,12}[ab]{2,}+$}, q{\A(?:a{2,}+)?b},
        q{(?i:a++)b}, q{(?s:.{2,}).},
        q{(?<name>x)a{6}(?{ 1 })\k<name>},
        q{\x{100}a{6}}, q{\A\.++[a-z]},
        q{(a)\g{1}(?:2+)}, q{\x01(?:2++)%}),
       'show rewritten bounds in context with scopes, escapes and code intact');

    my $edges = runperl(prog => q{
        use re Debug => qw(TEST);
        my @rx = (qr/\x{100}ab\x{20AC}/, qr/(?:a|b)?/, qr/(x)y/, qr/x(?=y)/);
    }, stderr => 1);
    like($edges, qr/first character: U\+0100.*last character: U\+20AC/s,
         'decode both ends of a joined UTF-8 literal');
    like($edges, qr/first character: set .*may be empty.*last character: set .*may be empty/s,
         'an optional choice can start and end on either arm or match empty');
    like($edges, qr/first character: effect.*last character: U\+0079/s,
         'a leading capture blocks only the leading edge');
    like($edges, qr/first character: U\+0078.*last character: unknown/s,
         'an assertion can hide the trailing edge');

    like(runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my $rx = qr/(?:x[ab]+?)+[cd]/;
    }, stderr => 1), qr/checking both repeat entry and exit.*lazy loop becomes possessive/s,
       'the loop proof checks the next iteration and the exit');

    like(runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/^(?:([a-z]+) ?)+;/;
    }, stderr => 1), qr/CURLY\{0,1\}<possessive>/,
       'a returned space starts neither the next captured word nor the exit');

    my $capture_restarts = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?:([a-z]+) ?)+ /, qr/(?:([ a-z]+) ?)+;/,
                  qr/(?:([a-z]*) ?)+;/, qr/(?:(([a-z]+)) ?)+;/,
                  qr/(?:([a-z]+)\1 ?)+;/, qr/(?:([a-z]+)(?(1)x|y) ?)+;/,
                  qr/(?:([a-z]+) ?)+;(?1)/, qr/(?:(?<w>[a-z]+) ?)+;(?&w)/,
                  qr/(?:([s]+) ?)+;/ii);
    }, stderr => 1);
    unlike($capture_restarts, qr/CURLY\{0,1\}<possessive>/,
           'overlap, unknown entries and capture references keep the retry');

    is(runperl(prog => q{
        my @seen;
        q{xaaac} =~ /\A(?:(?{ push @seen, pos() })x[ab]+?)+[cd]/;
        print qq{@seen};
        print q{ committed} unless q{xaac} =~ /(?:x[ab]+?)++[cd]/;
        print q{ split} if q{xaac} =~ /(?:x[ab]+?|a){2}[cd]/;
    }, stderr => 1), '0 2 3 4 committed split',
       'a retry can run code, cross a commit or feed the next arm');

    my $disjoint = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my $rx = qr/[ab]+[cd]/;
    }, stderr => 1);
    like($disjoint, qr/^  Optimized: +\[ab\]\+\+\[cd\]$/m,
         'a greedy class repeat becomes possessive before a required disjoint class');

    like($disjoint, qr/disjoint from required.*first character of each class run.*PLUS<possessive>/s,
         'discarding retries preserves the search shortcut for a leading run');

    is(runperl(prog => q{
        my $rx = qr/([ab]+[cd])/;
        my @seen;
        q{aabc} =~ /\A(??{$rx})(?{push @seen, pos()})(?!)/;
        print qq{@seen };
        for my $p (qr/[^cd]+[cd]/, qr/[ab]*[cd]/, qr/[ab]{2,}[cd]/) {
            print qq{$& } if q{aabc} =~ $p;
        }
    }, stderr => 1), '4 aabc aabc aabc ',
       'the caller sees the same endpoint for a disjoint run');

    my $arms = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/[ab]+(?:ca|cat)/, qr/[ab]+(?:c[xy]|[de])/,
                  qr/[^cd]+(?:cat|dog)/, qr/[ab]+(?:c(?:at)|dog)/,
                  qr/[\x{100}-\x{102}]+(?:\x{103}x|y)/);
    }, stderr => 1);
    my @arms = $arms =~ /^  Optimized:  (.*)$/mg;
    is(join(" ", @arms), join(" ", q{[ab]++(?:ca|cat)}, q{[ab]++(?:c[xy]|[de])},
       q{[^cd]++(?:cat|dog)}, q{[ab]++(?:cat|dog)},
       q{[\x{100}-\x{102}]++(?:\x{103}x|y)}),
       'each arm must reject every character the loop can give back');

    # A repeated group around a single starred atom is that star. A
    # lazy or capturing group, or a possessive inner star, is kept.
    my $stars = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?:a*)+=/, qr/(?:(?:.*)+)=/, qr/(?:[ab]*){0,3}c/, qr/(?:a*)+?=/,
                  qr/(a*)+=/, qr/(?:a*+)+=/);
    }, stderr => 1);
    my @stars = map { /CURLYX/ ? q{loop} : /^\s+1: STAR/m ? q{star} : q{other} }
                split /^Final program:/m, $stars;
    shift @stars;
    is("@stars", 'star star star loop loop loop',
       'a group repeating one starred atom collapses to the star');

    # Captures, backreferences, assertions and folded text elsewhere
    # in the pattern do not observe a retry, so they do not block the
    # repeat rewrites. A code block, a verb, \K and \G do.
    my $pure = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(x)(?:a+)+=\1/, qr/(?=x)(?:a*)+=/, qr/(?i:b)(?:a{2}){3}=/, qr/(?:\d+)*=/a,
                  qr/(?:a?)+=/, qr/(?:a+)+=(?{1})/, qr/(?:a+)+=(*PRUNE)b/, qr/x\K(?:a+)+=/,
                  qr/(?:\w+)*=/d);
    }, stderr => 1);
    my @pure = map { /CURLYX/ ? q{loop} : q{flat} } split /^Final program:/m, $pure;
    shift @pure;
    is("@pure", 'flat flat flat flat flat loop loop loop loop',
       'only attempts that can be observed keep a nested repeat');

    # A repeated capture around a run needs one pass: the first
    # iteration takes the whole run, and no other division of it ends
    # anywhere new. A backreference can tell the divisions apart, and
    # so the loop stays, as it does for a lazy or bounded repeat.
    my $runs = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(a+)+b/, qr/^([ab]{2,})+$/, qr/x(?:(a+)+|c)d/, qr/(a+)+(?(1)b|c)/, qr/(a+)*b/,
                  qr/(a+)+\1/, qr/(a+){2,}b/, qr/(a+?)+b/, qr/(a+)+?b/, qr/(a{1,3})+b/, qr/(a+)+(?{1})b/,
                  qr/(?<n>a+)+\k<n>/);
    }, stderr => 1);
    my @runs = map { /CURLYX\S*INFTY/ ? q{loop} : /CURLYX/ ? q{once} : q{flat} } split /^Final program:/m, $runs;
    shift @runs;
    is("@runs", 'flat flat flat flat once loop loop loop loop loop loop loop',
       'a repeated capture around a run makes one pass over it');

    is(runperl(prog => q{
        for my $t ([q{(a+)+b}, q{xaaab}], [q{(a+)+ab}, q{aaab}], [q{(a+)*b}, q{b}], [q{(a+)*b}, q{aab}],
                   [q{^([ab]{2,})+$}, q{abab}], [q{^([ab]{2,})+$}, q{a}], [q{(a+)+(?(1)b|c)}, q{aac}],
                   [q{(a+)+\1}, q{aaa}], [q{x(?:(a+)+|c)d}, q{xcd}], [q{(a+)+}, q{baaa}]) {
            my ($p, $s) = @$t;
            print $s =~ /$p/ ? qq{$-[0]$+[0]} . (defined $1 ? qq{:$1} : q{:-}) : q{miss}, q{ };
        }
    }, stderr => 1), q{15:aaa 04:aa 01:- 03:aa 04:abab miss miss 03:a 03:- 14:aaa },
       'one pass over the run captures what the repeated group did');

    is(runperl(prog => q{
        for my $s (q{xaaa=x}, q{xaa=y}, q{baaaaaa=}, q{12=}, q{=}, q{xaaa=}) {
            for my $rx (qr/(x)(?:a+)+=\1/, qr/(?=x)x(?:a*)+=/, qr/(?i:b)(?:a{2}){3}=/, qr/(?:\d+)*=/a) {
                print $s =~ $rx ? qq{$-[0]-$+[0]} : q{-};
                print q{ };
            }
        }
    }, stderr => 1), '0-6 0-5 - 4-5 - 0-4 - 3-4 - - 0-8 7-8 - - - 0-3 - - - 0-1 - 0-5 - 4-5 ',
       'matches around captures and assertions are unchanged');

    is(runperl(prog => q{
        for my $s (q{aaa=}, q{=}, q{aab}, qq{aa\n=}, q{abac}) {
            for my $rx (qr/(?:a*)+=/, qr/(?:(?:.*)+)=/, qr/(?:[ab]*){0,3}c/) {
                print $s =~ $rx ? qq{$-[0]-$+[0]} : q{-};
                print q{ };
            }
        }
    }, stderr => 1), '0-4 0-4 - 0-1 0-1 - - - - 3-4 3-4 - - - 0-4 ',
       'the collapsed star matches as the nested repeat did');

    # Text after a choice of short words moves into the words, so the
    # start-class trie has more to go on.
    my $spread = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?:foo|bar)baz/, qr/(?:foo|bar)bazquux12345/, qr/(?:fo|b)\x{100}\x{101}z/,
                  qr/(foo|bar)baz/, qr/(?:foo|bar)+baz/, qr/(?i)(?:foo|bar)baz/,
                  qr/(?:abcdefgh|bar)baz/);
    }, stderr => 1);
    my @spread = map { join q{ }, /<([^>]*)>/g } split /^Final program:/m, $spread;
    shift @spread;
    is(join(q{, }, @spread), join(q{, }, q{foobaz barbaz}, q{foobazqu barbazqu ux12345},
       q{fo\x{100}\x{101}z b\x{100}\x{101}z}, q{foo bar baz}, q{foo bar baz},
       q{foo bar baz}, q{abcdefghbaz barbaz}),
       'following text fills the words of a choice up to a machine word');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/(?:a|bc)de\d/, qr/(?:abcX|bcX)\d/, qr/\d(?:xfoo|yyfoo)+\d/,
                    qr/(?:foo|bar)baz/) {
            my $plan = optimization($rx);
            print join q{/}, $plan->{anchored} // q{-}, $plan->{floating} // q{-},
                             $plan->{q{floating min offset}};
            print q{ };
        }
    }, stderr => 1), '-/de/1 -/bcX/0 -/foo/2 baz/-/0 ',
       'the common ending of a choice is required text');

    # Both arms of \d(?:xfoo|yyfoo) have an "o" four characters in, and
    # "foo" can start at two. The matcher cannot use a floating word
    # that starts before the fixed one, so only the longer is kept.

    is(runperl(prog => q{
        for my $s (q{foobaz}, q{barbaz}, q{fooba}, q{xbcde1}, q{ade}, q{bcX9}, q{abX9}, q{1yyfooxfoo2},
                   q{1xfoo2}, q{1yyfoo2}) {
            for my $rx (qr/(?:foo|bar)baz/, qr/(?:a|bc)de\d/, qr/(?:abcX|bcX)\d/,
                        qr/\d(?:xfoo|yyfoo)+\d/) {
                print $s =~ $rx ? $+[0] : q{-};
            }
            print q{ };
        }
    }, stderr => 1), '6--- 6--- ---- -6-- ---- --4- ---- ---11 ---6 ---7 ',
       'matches are unchanged around a spread choice');

    # Before an optional class run and the absolute end, only the
    # greedy split of the first run can succeed, even when the classes
    # overlap.
    my $terminal = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/\A[ab]+[ac]*\z/, qr/[ab]+[ac]{0,4}\z/, qr/x[ab]*[ac]?\z/,
                  qr/([ab]+[ac]*\z)/);
    }, stderr => 1);
    my @terminal = $terminal =~ /^  Optimized:  (.*)$/mg;
    is(join(" ", @terminal), join(" ", q{\A[ab]++[ac]*+\z}, q{[ab]++[ac]{0,4}+\z},
       q{x[ab]*+[ac]?+\z}, q{([ab]++[ac]*+\z)}),
       'a run keeps what it takes before an optional run and the end');

    my $kept = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/[ab]+[ac]{2,}\z/, qr/[ab]+?[ac]*\z/, qr/[ab]+[ac]*$/,
                  qr/[ab]+[ac]*\Z/, qr/[ab]+[ac]*a\z/, qr/[ab]+(?:ab)*\z/);
    }, stderr => 1);
    my @kept = $kept =~ /^  Optimized:  (.*)$/mg;
    is(join(" ", @kept), join(" ", q{[ab]+[ac]{2,}+\z}, q{[ab]+?[ac]*+\z},
       q{[ab]+[ac]*+$}, q{[ab]+[ac]*+\Z}),
       'a reserved tail, lazy run or soft end anchor cannot print as possessive');
    unlike($kept, qr/Optimized: .*(?:a\\z|\(\?:ab\))/,
           'nor does a first run commit before text that it could give back');

    my $reserve = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/\A[ab]+[ac]{2,}\z/, qr/[ab]*[ac]+\z/,
                  qr/[ab]{2,}[ac]{2,3}\z/);
    }, stderr => 1);
    like($reserve, qr/PLUS<reserve-tail>.*STAR<reserve-tail>.*CURLY\{2,INFTY\}<reserve-tail>/s,
         'simple loops can reserve a required terminal run');
    my $no_reserve = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/[ab]++[ac]{2,}\z/, qr/[ab]+?[ac]{2,}\z/,
                  qr/[ab]+[ac]{2,}$/, qr/[ab]+[ac]{2,}\Z/);
    }, stderr => 1);
    unlike($no_reserve, qr/<reserve-tail>/,
           'respect explicit possession, lazy splits and soft end anchors');
    {
        use re 'nurex';
        my $wide = "\x{100}" x 3;
        ok($wide =~ /\A[a\x{100}]+[c\x{100}]{2,}\z/,
           'reserve characters on a wide subject');
        ok(("\x{100}" x 34) =~ /\A[a\x{100}]+[c\x{100}]{33,}\z/,
           'a long UTF-8 tail can still ask for characters back');
        ok('aa' =~ /\A[ab]*[ac]{2}\z/, 'the tail can take the entire subject');
        ok('aaa' !~ /\A[ab]{2,}[ac]{2,}\z/, 'both minima must fit');
        ok('aaa' !~ /\A[ab]++[ac]{2,}\z/, 'explicit possession takes all three');
        ok('aaaaadaa' !~ /\A[ab]+[ac]{2,}\z/, 'a bad character before a legal tail');
    }

    is(runperl(prog => q{
        for my $s (q{aaa}, q{aac}, q{aacb}, q{ab}, qq{aa\n}, q{c}) {
            for my $rx (qr/\A[ab]+[ac]*\z/, qr/\A[ab]+[ac]{2,}\z/, qr/\A([ab]+?)([ac]*)\z/,
                        qr/\A[ab]+[ac]*b\z/, qr/\A[ab]+[ac]*$/) {
                print $s =~ $rx ? defined $1 ? length $1 : q{y} : q{-};
            }
            print q{ };
        }
    }, stderr => 1), 'yy1-y yy1-y ---y- y-2yy ----y ----- ',
       'matches are unchanged around the terminal run');

    my $blocked = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/[ab]+(?:c|ba)/, qr/[ab]+(?:c|)/, qr/[ab]+(?:c|d)?b/,
                  qr/[ab]+(?:c|d?b)/, qr/[ab]+(?:c|(?i:A))/,
                  qr/[ab]+(?:c|[bd])/, qr/[^cd]+(?:cat|bat)/,
                  qr/[\x{100}-\x{102}]+(?:y|\x{101}x)/);
    }, stderr => 1);
    unlike($blocked, qr/parse #2 (?:lazy loop )?becomes possessive/,
           'one overlapping, empty, optional or unknown path blocks the rewrite');

    is(runperl(prog => q{
        my $rx = qr/[ab]+(?:ca|cat)/;
        my @seen;
        q{abcat} =~ /\A(??{$rx})(?{push @seen, pos()})(?!)/;
        print join(q{,}, @seen);
        my $n = 0;
        q{aaaa} =~ /\A[ab]+(?:(?{ ++$n })c|d)\z/;
        print qq{ $n };
        print 1 if q{abba} =~ /\A[ab]+(?:c|ba)\z/;
        print 2 if q{ab} =~ /\A[ab]+(?:c|)b\z/;
        print 3 if q{ab} =~ /\A[ab]+(?:c|d)?b\z/;
        print 4 if qq{\x{100}\x{101}x} =~ /\A[\x{100}-\x{102}]+(?:y|\x{101}x)\z/;
    }, stderr => 1), '4,5 4 1234',
       'arm retries, code before a test and necessary givebacks remain visible');

    my $lazy = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my $rx = qr/[ab]+?[cd]/;
    }, stderr => 1);
    like($lazy, qr/lazy loop becomes possessive.*Optimized:\s+\[ab\]\+\+\[cd\].*PLUS<possessive>/s,
         'only the longest run can reach a disjoint required class');
    unlike($lazy, qr/MINMOD/, 'the possessive loop must commit the maximum');

    is(runperl(prog => q{
        print qq{$& } if q{aaac} =~ /[ab]+?[cd]/;
        print qq{$& } if q{aaac} =~ /[ab]+?[cd]?/;
        print qq{$& } if q{aaac} =~ /[ab]+?(?:[cd]|a)/;
        print qq{$& } if q{aaae} =~ /[ab]*?(?:[cd]|e)/;
        my @seen;
        q{aaac} =~ /\A[ab]+?(?{push @seen, pos()})[cd]/;
        print qq{@seen};
    }, stderr => 1), 'aaac a aa aaae 1 2 3',
       'optional and overlapping paths or code can observe shorter lazy splits');

    my $optional = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my @rx = (qr/[ab]+[cd]?[ef]/, qr/[ab]+?[cd]*[ef]?x/,
                  qr/[ab]+(?:c?e|[df]*g)/);
    }, stderr => 1);
    my @optional = $optional =~ /^  Optimized:  (.*)$/mg;
    is(join(" ", @optional), join(" ", q{[ab]++[cd]?+[ef]}, q{[ab]++[cd]*+[ef]?+x},
        q{[ab]++(?:c?+e|[df]*+g)}), 'check both taking and skipping each optional test');

    is(runperl(prog => q{
        my @seen;
        print qq{$& } if q{aaa} =~ /[ab]+[cd]?[ae]/;
        print qq{$& } if q{aaa} =~ /[ab]+?[cd]?[ae]/;
        print qq{$& } if q{aaae} =~ /[ab]+?[cd]?[ef]/;
        q{aaae} =~ /\A[ab]+?[cd]?(?{push @seen, pos()})[ef]/;
        print qq{@seen};
    }, stderr => 1), 'aaa aa aaae 1 2 3',
       'a skipped test can expose either an overlap or a code block');

    my $giveback = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my @rx = (qr/[ab]+[bc]/, qr/[ab]+[cd]?[ab]/, qr/[ab]+?[cd]?/,
                  qr/[ab]+[^cd]/, qr/[ab]+[AB]/i);
    }, stderr => 1);
    unlike($giveback, qr/^  Optimized: .*\[ab\]\+\+/m,
           'overlap and optional followers prevent possessification');

    is(runperl(prog => q{
        my $s = q{xabad!bbbc};
        print qq{$-[0]..$+[0] $&\n} while $s =~ /[ab]+[cd]/g;
        print q{bad} if q{ababx} =~ /\A[ab]+[cd]\z/;
        for my $rx (qr/\A[ab]+[bc]\z/, qr/\A[ab]+[cd]?[ab]\z/,
                    qr/\A[ab]+?[cd]\z/, qr/\A[ab]+[^cd]\z/,
                    qr/\A[ab]+[AB]\z/i) {
            print /$rx/ ? 1 : 0 for qw(ab ac);
        }
    }, stderr => 1), "1..5 abad\n6..10 bbbc\n1110011010",
       'disjoint loops find each match and overlapping paths still give back a character');

    my $products = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my @rx = (qr/(?:a{3}){4}/, qr/(?:(?:b{2}){3}){4}/,
                  qr/(?:[ab]{3}){5}/);
    }, stderr => 1);
    like($products, qr/CURLY\{12,12\}.*CURLY\{24,24\}/s,
         'multiply fixed counts through nested noncapturing groups');
    unlike($products, qr/CURLY[MX]/, 'fixed products need no enclosing loop');
    like($products, qr/repeats parse #\d+ \{15\}.*CURLY\{15,15\}/s,
         'the trace identifies the class that inherited the product');

    my $ranges = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my $rx = qr/^(?:a{2,3}){20}[bc]$/;
        my $nested = qr/(?:(?:[ab]{1,3}){2}){3}/;
    }, stderr => 1);
    like($ranges, qr/repeats parse #\d+ \{40,60\}.*CURLY\{40,60\}.*CURLY\{6,18\}/s,
         'fixed outer counts multiply the endpoints of a greedy range');

    my $sums = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my @rx = (qr/a{1,2}a{2,4}a{3}/, qr/[ab]+[ba]+/, qr/.*.*/,
                  qr/\x{100}{2}\x{100}{3}/);
    }, stderr => 1);
    like($sums, qr/combine 3 adjacent repeats.*CURLY\{6,9\}.*CURLY\{2,INFTY\}.*STAR.*CURLY\{5,5\}/s,
         'add adjacent greedy bounds for identical literals, classes and dots');

    unlike(runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my $rx = qr/a+b+/;
    }, stderr => 1), qr/Nu-regex (?:literal|quantifier) rewrite/,
       'unrelated repeats do not report a rewrite');

    my $words = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DEPARSE PRETTY DUMP);
        my $rx = qr/(?:ab){2,4}(?:ab){3,5}/;
    }, stderr => 1);
    like($words, qr/combine 2 adjacent word repeats.*CURLYM\[0\]\{5,9\}/s,
         'count whole copies of the repeated word in one loop');
    like($words, qr/Deparsed:\s+\(\?:ab\)\{5,9\}.*Pretty:.*\(\?:\s+ab\s+\)\{5,9\}/s,
         'the surviving word keeps its group in both displays');

    like(runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DEPARSE);
        my $rx = qr/(?:[ab]cd){2,4}(?:[ba]cd){3,5}/;
    }, stderr => 1), qr/combine 2 adjacent word repeats.*Deparsed:\s+\(\?:\[ab\]cd\)\{5,9\}/s,
       'sum copies of the same sequence of character tests');
    is(runperl(prog => q{
        my @seen;
        q{acbcacbc} =~ /\A(?:[ab]c){1,2}(?:[ba]c){1,2}(?{push @seen, pos()})(?!)/;
        print qq{@seen};
        print qq{ $1} if q{acbcac} =~ /\A(?:[ab]c)+(?:[ba]c)+([ab]c)\z/;
    }, stderr => 1), '8 6 6 4 ac', 'preserve duplicate retries and back off by a whole copy');

    unlike(runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/(ab)+(ab)+/, qr/(?:ab)+(?:ac)+/, qr/(?:ab|cd)+(?:ab|cd)+/,
                  qr/(?:[ab]c)+(?:[ab]cd)+/, qr/(?:[ab]c)+(?:[^ab]c)+/,
                  qr/(?:[ab]c?)+(?:[ab]c?)+/, qr/(?:[ab]c)+(?:[ab]c[ab])+/,
                  qr/(?:ab)+?(?:ab)+/, qr/(?:ab)++(?:ab)+/, qr/(?:ab)+(?:ab)+/i,
                  qr/(?:ab){0,1200000000}(?:ab){0,1200000000}/);
    }, stderr => 1), qr/adjacent word repeats/,
       'keep captures, unequal words, choices, mode changes and large totals');

    is(runperl(prog => q{
        my @seen;
        q{abababab} =~ /\A(?:ab){1,2}(?:ab){1,2}(?{push @seen, pos()})(?!)/;
        print qq{@seen};
    }, stderr => 1), '8 6 6 4', 'both partitions of three words reach a code block');

    my $gaps = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DEPARSE PRETTY);
        my @rx = (qr/(?:a{2})+a?/, qr/(?:[ab]{3}){2,4}[ba]{0,2}/,
                  qr/(?:a{3})*a{0,2}/);
    }, stderr => 1);
    like($gaps, qr/fills gaps of size 1.*Deparsed:\s+a\{2,\}.*Pretty:\s+\(\?x:\s+a\{2,\}/s,
         'a final optional copy fills the odd lengths in both displays');
    like($gaps, qr/Deparsed:\s+\[ab\]\{6,14\}.*Deparsed:\s+a\*/s,
         'bounded blocks and zero or more blocks allow a single repeat');

    unlike(runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/(?:a{3})+a?/, qr/(?:a{2})+a{0,2}/, qr/(?:a{2})+b?/,
                  qr/(?:a{2})+?a?/, qr/(?:a{2})+a?+/, qr/(a{2})+a?/,
                  qr/a?(?:a{2})+/, qr/(?:a{2})+a?(*PRUNE)/);
    }, stderr => 1), qr/fills gaps/,
       'keep holes, overlaps, different atoms, observable groups and retry order');

    is(runperl(prog => q{
        for my $rx (qr/(?:a{3}){1,2}a{0,2}/, qr/a?(?:a{2}){1,2}a?/,
                     qr/(?:a{3}){1,2}a{2,4}/) {
            my @seen;
            q{aaaaaaa} =~ /\A(??{$rx})(?{push @seen, pos()})(?!)/;
            print qq{@seen!};
        }
    }, stderr => 1), '7 6 5 4 3!6 5 4 3 5 4 3 2!7 6 5!',
       'a short final block and an independent prefix preserve every retry');

    my $promoted = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my $body = q{(?:a{2,3}){4}} x 50;
        my $rx = qr/\Ax(?:$body)y\z/;
        my $mixed = qr/\A[ab]{2}(?:[ba])+(?:[ab]{2}){3}\z/;
    }, stderr => 1);
    like($promoted, qr/combine 50 adjacent repeats.*CURLY\{400,600\}/s,
         'the sum pass sees neighbouring products after promotion');
    like($promoted, qr/combine 3 adjacent repeats.*CURLY\{9,INFTY\}/s,
         'a run can mix an original leaf, a moved quantifier and a product');

    is(runperl(prog => q{
        my @seen;
        q{aaaa} =~ /\A(?:a){1,2}(?:a){1,2}(?{ push @seen, pos() })(?!)/;
        print qq{@seen};
        print q{ atomic} unless q{aaa} =~ /\A(?:a)++a+\z/;
        print q{ lazy} if q{aaaa} =~ /\A(?:a)+?(?:a)+?/ && $& eq q{aa};
    }, stderr => 1), '4 3 3 2 atomic lazy',
       'moving quantifiers preserves duplicate retries and non-greedy boundaries');

    is(runperl(prog => q{
        print $& if q{aaaaXY} =~ /\Aa+a+(?:aaX|aXY)/;
        print q{ lazy} if q{aaaa} =~ /\Aa+?a+?/ && $& eq q{aa};
        print q{ possessive} unless q{aaaa} =~ /\Aa++a+/;
        print q{ different} if q{aac} =~ /\A[ab]+[^ab]+\z/;
        print q{ dot} if qq{a\n} =~ /\A.+(?s:.+)\z/;
        my @tries;
        q{aaaax} =~ /\Aa{1,2}a{1,2}(?{ push @tries, pos() })[bc]\z/;
        print qq{ @tries};
    }, stderr => 1), 'aaaaXY lazy possessive different dot 4 3 3 2',
       'sum only equivalent atoms when order and duplicate retries are unobservable');

    my $partition = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my @seen;
        my $rx = qr/\A(a{2}a{1,2}a{3}a{1,2}a{2})(?{push @seen, pos()})(?!)/;
        q{aaaaaaaaaaa} =~ $rx;
        print qq{visits @seen\n};
    }, stderr => 1);
    like($partition, qr/Optimized:.*a\{6,7\}a\{3,4\}/,
         'each variable count can absorb its fixed neighbours');
    like($partition, qr/^visits 11 10 10 9$/m,
         'the continuation still sees both ways to reach ten');

    my $minima = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my $run = qr/(a{1,2}a{2,3})/;
        my @seen;
        q{aaaaa} =~ /\A(??{$run})(?{push @seen, pos()})(?!)/;
        print qq{visits @seen\n};
        my $mixed = qr/(a{2}a{1,2}a{3}a{1,2}a{2})/;
    }, stderr => 1);
    # A capture around the run does not observe a retry. The code block
    # of an enclosing pattern does, but perlre leaves the number of
    # times a block runs unspecified, and the run without a capture
    # merges the same way.
    like($minima, qr/Optimized:\s+\(a\{3,5\}\)/,
         'adjacent counts in a capture add up');
    like($minima, qr/^visits 5 4 3$/m,
         'the caller sees each endpoint once, longest first');
    like($minima, qr/Optimized:\s+\(a\{9,11\}\)/,
         'fixed counts before, between and after choices contribute once');

    is(runperl(prog => q{
        my $pat = q{\A} . (q{a{1,2}a{2,3}} x 4)
                . q{(?|(?<w>b)|(?<w>c))(?-1)(?&w)(?(<w>)\k<w>|!)\z};
        my $rx = qr/$pat/;
        for (qw(bbbb cbbc bcbb ccbc bcba)) {
            print qq{$1 $+{w} $-[1] } if (q{a} x 12 . $_) =~ $rx;
        }
    }, stderr => 1), 'b b 12 c c 12 ',
       'a minimum-length run leaves both branch-reset arms and calls intact');

    my $guarded = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my $i = 0;
        my @rx = (qr/(?{++$i})a{0,2}a{3,4}(?(?{$i==3})|(?!))/,
                  qr/(*MARK:X)a{1,2}a{2,3}/, qr/\G(a{1,2}a{2,3})/);
    }, stderr => 1);
    like($guarded, qr/Nu-regex plan/, 'compiled guarded runs with Nu-regex');
    unlike($guarded, qr/Optimized:/,
           'leave minima in place for code, verbs and \G');

    is(runperl(prog => q{
        my $rx = qr/\A(?<run>[ab]{2}[ba]+[ab]{2})([ab])\z/;
        for (qw(ababb ababba babbaab)) {
            print qq{$+{run}-$2 } if /$rx/;
        }
    }, stderr => 1), 'ababb-a babbaa-b ',
       'a combined open repeat gives one character back to the next capture');

    my $open_ranges = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my @rx = (qr/(?:a+)+b/, qr/(?:a{2,}){3}b/,
                  qr/(?:a{2,3}){2,}[bc]\z/, qr/(?:a{3,}){2,4}\z/);
    }, stderr => 1);
    like($open_ranges, qr/\{1,\} \(inner minimum one\).*PLUS.*CURLY\{6,INFTY\}.*CURLY\{4,INFTY\}.*CURLY\{6,INFTY\}/s,
         'unbounded products retain a finite minimum and an open maximum');
    unlike($open_ranges, qr/CURLYX/, 'unbounded products use a single loop');

    is(runperl(prog => q{
        print $& if q{aaaaXY} =~ /\A(?:a+)+(?:aaX|aXY)/;
        for my $n (5..8) {
            my $s = q{a} x $n;
            print $s =~ /\A(?:a{2,}){3}\z/ ? 1 : 0;
            print $s =~ /\A(?:a{2}){2,}\z/ ? 1 : 0;
        }
    }, stderr => 1), 'aaaaXY00111011',
       'nested plus gives back one character and an unbounded outer count can leave gaps');

    my $unit_ranges = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my @rx = (qr/(?:a{1,3}){2,4}b?/, qr/(?:[ab]+){2,4}c/,
                  qr/(?:.{1,3}){2,}d/);
    }, stderr => 1);
    like($unit_ranges, qr/\{2,12\} \(inner minimum one\).*CURLY\{2,12\}/s,
         'an inner minimum of one preserves greedy order without an end anchor');
    is(scalar(() = $unit_ranges =~ /CURLY\{2,INFTY\}/g), 2,
       'either bound can be open when the inner minimum is one');
    unlike($unit_ranges, qr/CURLYX/, 'the outer loop disappears in all three cases');

    is(runperl(prog => q{
        print $& if q{aaaaXY} =~ /\A(?:a{1,3}){2,4}(?:aaX|aXY)/;
        print q{ }, $& if q{aaaa} =~ /\A(?:a{2,3}){1,2}/;
    }, stderr => 1), 'aaaaXY aaa',
       'a larger inner minimum can reach a shorter match first');

    my $zero_outer = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my @rx = (qr/(?:a+)*/, qr/(?:[ab]{1,3}){0,4}c/);
    }, stderr => 1);
    like($zero_outer, qr/\{0,\} \(inner minimum one\).*STAR.*CURLY\{0,12\}/s,
         'zero outer iterations give a zero minimum with the full product maximum');
    unlike($zero_outer, qr/CURLYX/, 'zero minimum products use a single loop');

    is(runperl(prog => q{
        my $s = q{xbaa};
        pos($s) = 1;
        print $-[0], q{..}, $+[0], q{ } while $s =~ /(?:a+)*/g;
        print q{empty} if q{} =~ /\A(?:a{2,})*\z/;
        print q{gap} if q{a} !~ /\A(?:a{2,})*\z/;
        print q{pair} if q{aa} =~ /\A(?:a{2,})*\z/;
    }, stderr => 1), '1..1 2..4 4..4 emptygappair',
       'global empty matches advance and a larger inner minimum leaves a gap');

    my $open_inner = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my @rx = (qr/(?:a{2,})*/, qr/(?:[ab]{3,}){2,4}c/,
                  qr/(?:(?:a{2,})+)*b/);
    }, stderr => 1);
    like($open_inner, qr/keeps \{0,1\} .*gap after zero.*CURLYX\[0\]\{0,1\}.*CURLY\{2,INFTY\}/s,
         'one optional iteration preserves the gap below the inner minimum');
    like($open_inner, qr/\{6,\} \(unbounded inner\).*CURLY\{6,INFTY\}/s,
         'required iterations of an open range need no end anchor');
    is(scalar(() = $open_inner =~ /CURLYX\[0\]\{0,1\}/g), 2,
       'an optional wrapper can retain a simplified child');

    is(runperl(prog => q{
        print $& if q{aaaaXY} =~ /\A(?:a{2,})*(?:aaX|aXY)/;
        print q{ }, $& if q{aaaaXY} =~ /\A(?:a{2,})*aaaaX/;
        my $n = 0;
        q{aaaa} =~ /\A(?:a{2,})*(?{ ++$n })(*FAIL)/;
        print q{ }, $n;
    }, stderr => 1), 'aaaaXY aaaaX 5',
       'try longer matches first, then zero, and retain observable retries');

    my $end_ranges = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my @rx = (qr/(?:a{5,6}){4,5}\z/, qr/(?:[ab]{2,3}){2,4}cd\z/,
                  qr/(?:a{2,3}){10,16}[bc]\z/);
    }, stderr => 1);
    like($end_ranges, qr/CURLY\{20,30\}.*CURLY\{4,12\}.*CURLY\{20,48\}/s,
         'touching or overlapping ranges with a fixed suffix before strict end');
    like($end_ranges, qr/repeats parse #\d+ \{20,48\} \(fixed suffix to \\z\)/,
         'the trace explains why the retry order can change');

    my $keep_ranges = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?:a{5,6}){3,5}\z/, qr/(?:a{2,3}){1,2}b?\z/,
                  qr/(?:a{2,3}){1,2}$/, qr/(?:a{2,3}){1,2}\Z/,
                  qr/(?:a{2,3}){1,2}\z?/, qr/(?:a{2,3}){1,2}?\z/,
                  qr/(?:a{2,3}){1,2}|b\z/);
    }, stderr => 1);
    is(scalar(() = $keep_ranges =~ /CURLYX[^\n]*\{(?:3,5|1,2)\}/g), 7,
       'keep loops without a contiguous range, a unique endpoint and safe retries');

    is(runperl(prog => q{
        for my $n (15..30) {
            print ((q{a} x $n) =~ /\A(?:a{5,6}){3,5}\z/ ? 1 : 0);
        }
        my $rx = qr/(?:a{5,6}){4,5}[bc]{2}\z/;
        print qq{ $-[0]} if ((q{a} x 31) . q{bc}) =~ $rx;
    }, stderr => 1), '1111011111111111 1',
       '19 is unreachable with three to five copies, and search finds the earliest start');

    is(runperl(prog => q{
        for my $n (7..13) {
            print (((q{a} x $n) . q{ab}) =~ /^(?:a{2,3}){4}ab$/ ? 1 : 0);
        }
        print q{ }, $& if q{aaaaaXY} =~ /\A(?:a{2,3}){1,2}(?:aaX|aXY)/;
    }, stderr => 1), '0111110 aaaaaX',
       'give back one character at a time and preserve order for variable outer counts');

    is(runperl(prog => q{
        my @tries;
        q{aaaaaax} =~ /\A(?:a{2,3}){2}(?{ push @tries, pos() })[bc]\z/;
        q{aaaaaax} =~ /\A(?:a{2,3}){2}(*{ push @tries, pos() })[bc]\z/;
        print qq{@tries};
    }, stderr => 1), '6 5 5 4 6 5 4',
       'an ordinary code block sees duplicate retries, an optimistic one need not');

    my $bounds = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?:a{50000}){50000}/, qr/(?:a{2}){2,3}/);
    }, stderr => 1);
    like($bounds, qr/\{50000,50000\}.*\{50000,50000\}.*\{2,3\}.*\{2,2\}/s,
         'keep counts separate for overflow and for nonconsecutive lengths');

    is(runperl(prog => q{
        my $rx = qr/^a(?:b)(?|(c)(?:d{2}){3}|(e)(?:f{3}){2})(g)(?-1)\1$/;
        for (qw(abcddddddggc abeffffffgge)) {
            print qq{$1$2 $-[1]-$+[2] } if /$rx/;
        }
        print $1 if q{aaaaaa} =~ /^(?:(a){2}){3}$/;
        print q{odd} if q{aaaaa} =~ /^(?:a{2}){2,3}$/;
    }, stderr => 1), 'cg 2-10 eg 2-10 a',
       'rewritten counts preserve branch reset captures, calls and backreferences');

    # Flattening the leading repeat moves both captures. The relative
    # and named calls both target the first definition (b), whichever
    # arm supplied logical capture 1.
    my $moved = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my $rx = qr/\A(?:a{2}){3}(?|(?<w>b)|(?<w>c))(?-1)(?&w)\z/;
        for (qw(aaaaaabcb aaaaaabbb aaaaaacbb aaaaaaccb aaaaaaccc aaaaaacbc)) {
            print qq{hit $1 $+{w} $-[1]-$+[1]\n} if /$rx/;
        }
    }, stderr => 1);
    like($moved, qr/parse #8 -> node #6 .*? capture.*parse #12 -> node #10 .*? capture/s,
         'both branch reset captures move after the repeat product');
    is(join(',', $moved =~ /^hit (.*)$/mg), 'b b 6-7,c c 6-7',
       'relative and named calls keep their physical targets in both arms');

    my $bodies = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(ab{2}c)+/, qr/(?:a(?=b)b)+/, qr/(a\b)+/,
                  qr/(a\Kbc)+/, qr/(a(?=(b)))+/);
    }, stderr => 1);
    like($bodies, qr/CURLYM.*CURLYM.*CURLYM.*CURLYX.*CURLYX/s,
         'fixed bodies allow assertions but preserve match reset and captures');

    my $lookarounds = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/\G((?:[a-z]|\s(?!\s*>{2,}))+)aa\z/,
                  qr/\G((?:[a-z]|\s(?=\s*>))+)a>/,
                  qr/((?<=x{1,2})a)+/, qr/(a(?=(b+)))+/);
    }, stderr => 1);
    is(join(' ', $lookarounds =~ /^\s*\d+:\s*(CURLY[MX])\b/mg),
       'CURLYM CURLYM CURLYM CURLYX',
       'variable counts inside lookarounds allow fixed loops without inner captures');

    is(runperl(prog => q{
        my $subject = q{!b aaaa};
        pos($subject) = 1;
        print qq{$-[1]-$+[1] $1} if $subject =~ /\G((?:[a-z]|\s(?!\s*>{2,}))+)aa\z/g;
    }), '1-5 b aa',
       'a fixed loop with an inner repeat gives back iterations at a later start');

    is(runperl(prog => q{
        print $1 if q{abbcabbc} =~ /^(ab{2}c)+abbc$/;
        print $1 if q{abab} =~ /^(a(?=b)b)+ab$/;
        print $1 if q{ababcababc} =~ /^((?:ab){2}c)+ababc$/;
    }, stderr => 1), 'abbcabababc',
       'giving back a fixed body restores the preceding capture');

    is(runperl(prog => q{
        for my $s (qw(abcdab cdabab)) {
            print $1, q{/} if $s =~ /^(ab|cd)+ab$/;
        }
        print $+{x} if q{abcb} =~ /(?|(?<x>[abc])+|(?<x>zz))b$/;
    }, stderr => 1), 'cd/ab/c',
       'specialized repeats restore the last capture after giving back a word');

    is(runperl(prog => q{
        my $rx = qr/^(ab|cd)+?ab$/;
        print $1 if q{cdabab} =~ $rx;
        print $1 if q{ababab} =~ /^(ab)+\1$/;
    }, stderr => 1), 'abab', 'lazy repeats and backreferences see the last iteration');

    my $links = runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/(?=ab)(?>ab)(?:cd)+ef/;
        print q{matched} if q{abcdcdef} =~ $rx;
    }, stderr => 1);
    like($links, qr/IFMATCH.*SUSPEND.*CURLYM.*EXACT <ef>.*matched/s,
         'assertions, atomic groups and fixed repeats resume at their successors');
    unlike($links, qr/\b(?:TAIL|NOTHING)\b/, 'direct links avoid empty jump targets');

    my $exit = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?:[ab]+XYZ[cd]|[ef]+XYZ[gh])/,
                  qr/^(?:cat|car|dog)/, qr/(a)?(?(1)b|c)/);
        my @subjects = (q{eeXYZg}, q{dog}, q{ab});
        for my $i (0..2) {
            print qq{hit $i\n} if $subjects[$i] =~ $rx[$i];
        }
    }, stderr => 1);
    unlike($exit, qr/\bTAIL\b/, 'a final choice uses END as its common exit');
    like($exit, qr/hit 0.*hit 1.*hit 2/s,
         'branches, tries and conditionals reach the shared end');

    is(runperl(prog => q{
        my $s = chr(0xdf);
        my $rx = qr/^(?&pair)(?<pair>(?:s)s)$/ui;
        print $+{pair} eq $s ? q{ok} : q{bad}
            if re::_is_nurex($rx) && ($s x 2) =~ $rx;
    }, stderr => 1), 'ok', 'a forward call can match a fold across a plain group');

    is(runperl(prog => q{
        use re qw(optimization);
        my $s = chr(0xdf);
        for my $rx (qr/(?iu)(?1)((?:s)s)/, qr/(?iu)((?:s)s)(?1)/) {
            my $plan = optimization($rx);
            print $plan->{minlen}, $plan->{minlenret}
                if $s !~ $rx && ($s x 2) =~ $rx;
        }
    }, stderr => 1), '2222', 'forward and backward calls measure the joined fold once per use');

    is(runperl(prog => q{
        use re qw(regmust);
        my $rx = qr/a(b)c/;
        my ($fixed) = regmust($rx);
        print $fixed, $1 if q{abc} =~ $rx;
        print q{ok} if q{abbc} =~ /a(b)+c/ && q{abcbcde} =~ /a(b(c))+de/;
    }, stderr => 1), 'abcbok', 'required text can span captures but not a repeated group exit');

    my $arena = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        # In both patterns the a and (?:b) straddle the initial index limit.
        my $prefix = q{\A} . (q{.} x 1020);
        my $text = (q{x} x 1020) . q{ab};
        my $with_call = $prefix . q{a(?:b)(?:c{2}){3}(?:d){2,3}(?&unit)(?<unit>e(?:f))\k<unit>\z};
        my $rx = qr/$with_call/;
        print qq{capture $+{unit} $-[1]-$+[1]\n}
            if ($text . q{ccccccddefefef}) =~ $rx;

        my $with_sum = $prefix . q{a(?:b)c+c{2,3}\z};
        $rx = qr/$with_sum/;
        print q{counts };
        print 0 + (($text . (q{c} x $_)) =~ $rx) for 0..4;
    }, stderr => 1);
    like($arena, qr/parse #1024 .*choice removed.*repeats parse #\d+ \{6\}.*moves quantifier to parse #\d+.*EXACT <ab>/s,
         'joining and repeat rewrites cross the initial node index limit');
    like($arena, qr/combine 2 adjacent repeats.*EXACT <ab>.*CURLY\{3,INFTY\}/s,
         'adjacent repeats still combine after the node index grows');
    like($arena, qr/capture ef 1032-1034\ncounts 00011/,
         'after index growth the call, capture and summed loop preserve their results');

    is(runperl(prog => q{
        sub compile { qr/$_[0]/ }
        my $prefix = q{\A} . (q{.} x 1020) . q{a(?:b)};
        my $text = (q{x} x 1020) . q{ab};
        for my $case ([q{(}, q{Unmatched (}, q{x}],
                      [q{\k<missing>}, q{Reference to nonexistent named group}, q{y}]) {
            my ($bad, $message, $end) = @$case;
            eval { compile($prefix . $bad) };
            print q{error } if index($@, $message) >= 0;
            my $rx = compile($prefix . q{(?<unit>c(?:d))(?&unit)} . $end . q{\z});
            print qq{$+{unit} } if ($text . q{cdcd} . $end) =~ $rx;
        }
    }, stderr => 1), 'error cd error cd ',
       'parse and binding failures after index growth leave the next compilation intact');

    # A count of exactly one is no repeat. Only the possessive form
    # still does something, by making its operand atomic.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $re (qr/xa{1}y/, qr/x(?:ab){1}y/, qr/xa{1}?y/, qr/x(?:ab){1,1}y/, qr/x(ab){1}y/) {
            my $o = optimization($re);
            print $o->{anchored}, $o->{isall} ? q{!} : q{}, q{ };
        }
        print q{possessive } if q{abc} !~ /(?:a|ab){1}+c/;
        print $1 if q{xaby} =~ /x(ab){1}y/;
    }, stderr => 1), 'xay! xaby! xay! xaby! xaby possessive ab',
       'a count of one joins the text around it');

    # A possessive loop over one character keeps the longest run it can
    # take and is never asked to give any of it back.
    is(runperl(prog => q{
        print q{plus } if q{aab} =~ /\Aa++b/ && q{aaa} !~ /a++a/;
        print q{star } if q{b} =~ /\Aa*+b/ && q{aa} !~ /a*+a/;
        print q{curly } if q{ababb} =~ /\A[ab]{2,4}+b/ && q{abab} !~ /[ab]{2,4}+b/
                        && q{aa} !~ /a{3,}+/;

        # A greedy loop before \Z gives back a final newline.
        print q{eol } if qq{\n\n} =~ /\n+\Z\n/ && qq{\n\n} !~ /\n++\Z\n/
                      && q{aaa} =~ /\Aa*+$/;

        my $wide = qq{\x{100}\x{100}b};
        print q{wide } if $wide =~ /\A\x{100}++b/ && $wide !~ /[\x{100}b]++b/;
        print q{fold } if q{aAab} =~ /\Aa++B/i && q{aAa} !~ /a++A/i;
    }, stderr => 1), 'plus star curly eol wide fold ',
       'a possessive simple loop takes the longest run or fails');

    is(runperl(prog => q{
        my ($greedy, $possessive) = (0, 0);
        q{aaa} =~ /\Aa+(?{ $greedy++ })\d/;
        q{aaa} =~ /\Aa++(?{ $possessive++ })\d/;
        print qq{$greedy $possessive };

        print qq{$1/$2 } if q{xabc} =~ /([ab]++)(c)/;
        print q{inner } if q{ab,ba,} =~ /\A(?:[ab]++,)+\z/;
        print q{call } if q{abcba} =~ /\A([ab]++)c(?1)\z/
                       && q{abab} !~ /\A([ab]++)(?1)/;
        print $-[0] if q{aac aab} =~ /a++b/;
    }, stderr => 1), '3 1 ab/c inner call 4',
       'what follows a possessive simple loop runs once for each attempt');

    # The greedy loop looks ahead for the text that must follow it and
    # fails early when the subject cannot hold that text, without
    # running code that stands in between. A possessive loop written
    # as an atomic group never did that.
    is(runperl(prog => q{
        my $count = 0;
        print q{matched } if q{ab} =~ /\Aa++(?{ $count++ })\x{100}|\Aab/;
        print $count;
    }, stderr => 1), 'matched 1', 'code after a possessive loop runs before a literal that cannot match');

    my $loops = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/a++b/, qr/[ab]*+c/, qr/[ab]{2,4}+b/, qr/[ab]+?[cd]/);
    }, stderr => 1);
    like($loops, qr/PLUS<possessive>.*STAR<possessive>.*CURLY\{2,4\}<possessive>.*PLUS<possessive>/s,
         'the loop itself records that it is possessive');
    unlike($loops, qr/SUSPEND/, 'a possessive simple loop needs no atomic group');

    my $skip = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/a*cd/, qr/([ab]*+)cd/, qr/a*+cd/);
    }, stderr => 1);
    is(scalar(() = $skip =~ /STAR<possessive><skip-run>/g), 3,
       'a leading committed star can report its endpoint');
    my $classes = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/\w*:/d, qr/\s*=/d, qr/(?i)a*c/, qr/[ab]*c/i,
                  qr/\w*+:/d, qr/(?i)a*+c/);
    }, stderr => 1);
    is(scalar(() = $classes =~ /STAR<possessive><skip-run>/g), 6,
       'skip the run under dependent character rules and simple folds');
    my $keep = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/a*ab/, qr/(a*+)b\1/, qr/(?:a*+b)+c/,
                  qr/a*+(*MARK:x)b/, qr/a*+(?{ 1 })b/, qr/a*+\G/,
                  qr/\w*+:/l, qr/\x{df}*c/i);
    }, stderr => 1);
    unlike($keep, qr/<skip-run>/, 'keep starts when the run or a retry can differ');
    {
        use re 'nurex';
        ok('accd' =~ /a*cd/ && $-[0] == 2, 'keep the second possible empty run');
        my $word = "a!\xe9:";
        ok($word =~ /\w*:/d && $-[0] == 3, 'byte rules exclude the accented letter');
        utf8::upgrade($word);
        ok($word =~ /\w*:/d && $-[0] == 2, 'Unicode rules include the accented letter');
        ok("k\x{212a}!Kc" =~ /k*c/iu && $-[0] == 3,
           'skip a failed run of mixed-width folds');
        ok('aaabaaaac' =~ /(a*)c/ && $-[0] == 4 && $1 eq 'aaaa',
           'resume at the next run and capture all of it');
        my $wide = "\x{100}" x 20 . "bccd";
        ok($wide =~ /\x{100}*cd/ && $-[0] == 22,
           'restart on a character boundary after a wide run');
        my $inner = qr/a*+c/;
        ok('aaab' =~ /(??{ $inner })|ab/ && $-[0] == 2,
           'a dynamic pattern cannot skip a start of its caller');
    }

    my $capture = runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/([ab])++c/;
    }, stderr => 1);
    like($capture, qr/CURLYN\S*<possessive>/,
         'a one-character capture has a possessive repeat');
    unlike($capture, qr/SUSPEND/, 'the capture repeat needs no atomic wrapper');

    my $wrapped = runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/(?:ab)++c/;
    }, stderr => 1);
    like($wrapped, qr/SUSPEND.*CURLYM/s,
         'a possessive repeat over two characters keeps the atomic group');

    # A loop over \w, \d and the like is possessive before a class it
    # shares no character with. Under /d the two must be disjoint both
    # for a UTF-8 subject and for one that is not.
    my $shorthand = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/\w+\s/, qr/\d+\D/, qr/\s*\S/, qr/\w+\W/, qr/\w+[ ,]/, qr/[a-z]+\d/,
                  qr/\w+\xe9?\s/a, qr/\w+(?:\s|,)/, qr/\S+\s/u);
    }, stderr => 1);
    # In the seventh the optional literal commits as well.
    is(scalar(() = $shorthand =~ /becomes possessive/g), 10,
       'a shorthand class loop becomes possessive before a disjoint class');

    # A class compiled under /i holds the folds of its members, so it
    # can be compared like any other. Kelvin sign folds to k, and a
    # ligature or a sharp s can match two characters.
    my @folded = ([q{(?i)[a-z]+\d}, q{(?i)[a-z]++\d}], [q{(?i)[a-j]+[kl]}, q{(?i)[a-j]++[kl]}],
                  [q{(?i)[a-f0-9]+[g-z]}, q{(?i)[a-f0-9]++[g-z]}],
                  [q{(?i)[a-z_]+[^a-z_]}, q{(?i)[a-z_]++[^a-z_]}],
                  [q{(?i)\w+[,;]}, q{(?i)\w++[,;]}], [q{(?iu)[a-z]+\s}, q{(?iu)[a-z]++\s}],
                  [q{(?i)[\xe0-\xe5]+[a-z]}, q{(?i)[\xE0-\xE5]++[a-z]}]);
    my @unfolded = (q{(?i)[a-z]+[\x{212a}]}, q{(?i)[a-z]+[\x{17f}]}, q{(?i)[a-z]+[\x{fb05}]},
                    q{(?i)[st]+[\x{fb05}]}, q{(?i)[a-r]+[K]});
    # Only the loop proof reads these sets. Two pieces that fold match
    # one at a time, so f(?=[i])[i] does not match the ligature U+FB01,
    # and f[i] would. A lookahead or an arm between them has to stay.
    push @unfolded, q{(?i)(?![a-z])[0-9]}, q{(?i)(?=[a-z])[a-f]},
                    q{(?i:(?:(?![a-z])[a-z]|x))}, q{(?i:(?:(?=[a-z])[0-9]|x))},
                    q{(?iu)f(?=[i])[i]}, q{(?iu)s(?=[t])[t]}, q{(?iu)f(?![a-e])[f]};
    for my $case (@folded, map { [$_, $_] } @unfolded) {
        my ($pattern, $expected) = @$case;
        my $got = runperl(prog => qq{
            use re qw(optimize);
            print optimize(q{$pattern});
        }, stderr => 1);
        is($got, $expected, "folded class loop in $pattern");
    }

    is(runperl(prog => q{
        my @got;
        push @got, qq{abK} =~ /\A[a-z]+[kl]\z/i ? q{hit} : q{miss};
        push @got, qq{ab\x{212a}} =~ /\A[a-j]+[kl]\z/i ? q{hit} : q{miss};
        push @got, qq{ab\x{212a}} =~ /\A[a-z]+[\x{212a}]\z/i ? q{hit} : q{miss};
        push @got, qq{ast} =~ /\A[a-z]+[\x{fb05}]\z/i ? q{hit} : q{miss};
        push @got, qq{ABC1} =~ /\A[a-z]+\d\z/i ? q{hit} : q{miss};
        push @got, qq{ABC} =~ /\A[a-z]+\d\z/i ? q{hit} : q{miss};
        print qq{@got};
    }, stderr => 1), 'hit hit hit hit hit miss',
       'matches are unchanged when a folded class loop commits');

    # A literal under /i starts with an ASCII character in either case,
    # unless a character that folds to several can match its start. A
    # k also stands for Kelvin sign and an s for long s. Text with
    # nothing to fold is compared as written.
    my @literal = ([q{(?i)\w+ foo}, q{(?i)\w++ foo}], [q{(?i)\d+px}, q{(?i)\d++px}],
                   [q{(?i)[a-c]+D}, q{(?i)[a-c]++D}], [q{(?i)a+b}, q{(?i)a++b}],
                   [q{(?i)a+1}, q{(?i)a++1}], [q{(?i)1+a}, q{(?i)1++a}],
                   [q{(?i)[a-z]+: }, q{(?i)[a-z]++: }], [q{(?i)[^f]+fx}, q{(?i)[^f]++fx}],
                   [q{(?i)(\w+)=(\w+);}, q{(?i)(\w++)=(\w++);}],
                   [q{(?i)(\d+)(?:px|em)}, q{(?i)(\d++)(?:px|em)}],
                   [q{(?i)\d+kb}, q{(?i)\d++kb}], [q{(?i)\d+s}, q{(?i)\d++s}],
                   [q{(?i)[a-j]+k}, q{(?i)[a-j]++k}], [q{(?i)k+t}, q{(?i)k++t}],
                   [q{(?i)\w+\s+is}, q{(?i)\w++\s++is}],
                   [q{(?i)[^\x{17f}]+s}, q{(?i)[^\x{17f}]++s}],
                   # A ligature can match the start of these, so the
                   # loop must hold no character that folds to several.
                   [q{(?i)\d+st}, q{(?i)\d++st}], [q{(?i)\d+ss}, q{(?i)\d++ss}],
                   [q{(?i)\s+file}, q{(?i)\s++file}], [q{(?i)[a-r]+st}, q{(?i)[a-r]++st}],
                   [q{(?i)\d+(?:st|nd|rd|th)}, q{(?i)\d++(?:st|nd|rd|th)}]);
    my @fixed = (q{(?i)[A-C]+c}, q{(?i)x+X}, q{(?i)[^s]+st}, q{(?i)[\x{fb06}]+st},
                 q{(?i)[\xDF]+ss}, q{(?i)[\x{1e9e}]+ss}, q{(?i)s+st},
                 q{(?i)[\x{212a}]+k}, q{(?i)[\x{17f}]+s}, q{(?i)[a-z]+k},
                 q{(?i)[^f]+ff}, q{(?i)[\x{fb00}g]+fa}, q{(?il)\d+a},
                 q{(?i)(?=k)k}, q{(?i)(?=ab)a}, q{(?i)(?=(?-i:a))a},
                 # Removing one of these would let the printed pattern
                 # match a ligature that the pieces cannot.
                 q{(?i)(?=a)a}, q{(?i)(?:(?!a)b|x)}, q{(?iu)f(?=f)f}, q{(?iu)f(?=i)i},
                 q{(?iu)f(?!x)f}, q{(?iu)f(?=i)(?:i)}, q{(?iu)(?:f)(?=i)i},
                 q{(?iu)ff(?=i)i}, q{(?iu)f(?=f)f(?=i)i}, q{(?iu)(?:f(?=i)i|xy|z)},
                 q{(?iu:f(?:(?!i)i|i))},
                 # An s put before one of these can be in a sharp s with
                 # the letter, which a possessive loop would not allow.
                 q{(?i)s+t}, q{(?i)b?s});
    for my $case (@literal, map { [$_, $_] } @fixed) {
        my ($pattern, $expected) = @$case;
        my $got = runperl(prog => qq{
            use re qw(optimize);
            print optimize(q{$pattern});
        }, stderr => 1);
        is($got, $expected, "folded literal in $pattern");
    }

    is(runperl(prog => q{
        my @got;
        push @got, qq{12PX} =~ /\A\d+px\z/i ? q{hit} : q{miss};
        push @got, qq{1\x{fb06}} =~ /\A\d+st\z/i ? q{hit} : q{miss};
        push @got, qq{g\x{fb00}a} =~ /\A[\x{fb00}g]+fa\z/i ? q{hit} : q{miss};
        push @got, qq{1\x{212a}} =~ /\A\d+k\z/i ? q{hit} : q{miss};
        push @got, qq{aaA} =~ /\A[a-c]+A\z/i ? q{hit} : q{miss};
        push @got, qq{AAb} =~ /\Aa+b\z/i ? q{hit} : q{miss};
        push @got, qq{\x{212a}\x{212a}k} =~ /\A[\x{212a}]+k\z/i ? q{hit} : q{miss};
        push @got, qq{1\x{17f}} =~ /\A\d+s\z/i ? q{hit} : q{miss};
        push @got, qq{21\x{fb06}} =~ /\A\d+st\z/i ? q{hit} : q{miss};
        push @got, qq{\x{fb06}\x{fb06}} =~ /\A[^s]+st\z/i ? q{hit} : q{miss};
        push @got, qq{1\x{1e9e}} =~ /\A\d+ss\z/i ? q{hit} : q{miss};
        push @got, qq{\x{fb01}} =~ /f(?=i)i/i ? q{hit} : q{miss};
        push @got, qq{\x{fb00}} =~ /f(?:(?!i)f|x)/i ? q{hit} : q{miss};
        print qq{@got};
    }, stderr => 1), 'hit hit miss hit hit hit hit hit hit hit hit miss miss',
       'matches are unchanged around folded literals');

    # A subject that is not UTF-8 holds nothing above 255, so under /d
    # the byte reading is compared only that far. The word characters
    # above Latin-1 in [\w] do not meet \W there.
    my @bytes = ([q{[\w]+\W}, q{[\w]++\W}], [q{[\s]+\S}, q{[\s]++\S}],
                 [q{[^\W_]+\W}, q{[^\W_]++\W}], [q{[\w\x{100}]+\W}, q{[\w\x{100}]++\W}]);
    my @shared = (q{[\w.]+\W}, q{[\w]+\S}, q{[\w\xaa]+\W}, q{[\d\s]+\W}, q{[\w]+\xaa});
    for my $case (@bytes, map { [$_, $_] } @shared) {
        my ($pattern, $expected) = @$case;
        my $got = runperl(prog => qq{
            use re qw(optimize);
            print optimize(q{$pattern});
        }, stderr => 1);
        $got =~ s/\\xAA/\\xaa/g;
        is($got, $expected, "bracketed shorthand loop in $pattern");
    }

    is(runperl(prog => q{
        my @got;
        for my $subject (qq{ab\xaa!}, qq{ab\xe9 }, qq{ab }) {
            my $wide = $subject;
            utf8::upgrade($wide);
            push @got, map { /\A[\w]+\W/ ? $+[0] : q{-} } $subject, $wide;
            push @got, map { /\A[\w\xaa]+\W\z/ ? $+[0] : q{-} } $subject, $wide;
        }
        print qq{@got};
    }, stderr => 1), '3 4 4 4 3 4 - 4 3 3 3 3',
       'bracketed shorthand loops match the same in both encodings');

    my $overlap = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/\w+\d/, qr/\w+[\xe9]/, qr/\w+(?:\xe9\xe9)?\s/, qr/\s+\W/, qr/\w+_/);
        { use locale; push @rx, qr/\w+\s/; }
    }, stderr => 1);
    unlike($overlap, qr/becomes possessive/,
           'overlapping, subject-dependent and locale classes stay greedy');

    # A loop over one exact character or over a dot commits the same
    # way as a loop over a class.
    my @single = ([q{a+b}, q{a++b}], [q{-+>}, q{-++>}], [q{x*y*z}, q{x*+y*+z}],
                  [q{a+?b}, q{a++b}], [q{a{1,3}b}, q{a{1,3}+b}], [q{(a+)b}, q{(a++)b}],
                  [q{\x{100}+a}, q{\x{100}++a}], [q{a+\d}, q{a++\d}], [q{a+$}, q{a++$}],
                  [q{.*\n}, q{.*+\n}], [q{(.*)\n}, q{(.*+)\n}], [q{.*?\n}, q{.*+\n}],
                  [q{.+$}, q{.++$}], [q{(?m)^.*$}, q{(?m)^.*+$}], [q{.+\z}, q{.++\z}],
                  [q{(?s).+\z}, q{(?s).++\z}], [q{.*\r?\n}, q{.*\r?+\n}],
                  # A character given back must pass a positive lookahead.
                  [q{a+(?=b)}, q{a++(?=b)}], [q{\d+(?=px)}, q{\d++(?=px)}],
                  [q{\d+?(?=px)}, q{\d++(?=px)}], [q{(\d+)(?=(a))}, q{(\d++)(?=(a))}],
                  [q{\w+(?=\s*=)}, q{\w++(?=\s*+=)}], [q{\d+(?=$)}, q{\d++(?=$)}],
                  [q{\d+(?=a)(?=\w)}, q{\d++(?=a)(?=\w)}],
                  # What is consumed after the lookahead still counts.
                  [q{\d+(?=\w)\D}, q{\d++(?=\w)\D}], [q{\d+(?=1)a}, q{\d++(?=1)a}],
                  [q{\d+\b(?=a)}, q{\d++\b(?=a)}], [q{(\d+|x)(?=a)}, q{(\d++|x)(?=a)}],
                  [q{\d+x?(?=a)}, q{\d+x?+(?=a)}],
                  # A negative lookahead on one character test passes
                  # only what is outside it.
                  [q{\d+(?!\d)}, q{\d++(?!\d)}], [q{\w+(?!\w)}, q{\w++(?!\w)}],
                  [q{a+(?!a)}, q{a++(?!a)}], [q{[a-z]+(?![a-z0-9])}, q{[a-z]++(?![a-z0-9])}],
                  [q{(\d+)(?!\d)\w}, q{(\d++)(?!\d)\w}], [q{\d+?(?!\d)}, q{\d++(?!\d)}],
                  [q{[\w]+(?![\w])}, q{[\w]++(?![\w])}],
                  # Two lookaheads in a row both count.
                  [q{\s*(?!\d)(?=\w)}, q{\s*+(?!\d)(?=\w)}],
                  [q{\d+(?=\w)(?=a)}, q{\d++(?=\w)(?=a)}],
                  [q{\d+(?!a)(?!b)(?=c)}, q{\d++(?!a)(?!b)(?=c)}],
                  # A loop that ends a lookahead is not returned to. The
                  # loop in front of the lookahead is another matter.
                  [q{a+(?=b?)}, q{a+(?=b?+)}], [q{\d+(?!\d?)}, q{\d+(?!\d?+)}],
                  [q{\x{e9}+(?!\x{e9})}, q{\x{e9}++(?!\x{e9})}]);
    my @unchanged_loops = (q{a+a}, q{a+ab}, q{.*x}, q{(?s).+x}, q{(?s).*\n}, q{.+}, q{a+},
                q{(?i)f+fi}, q{(?i)k+\x{212a}}, q{a+\w}, q{.*[^\n]}, q{.*[\n,]}, q{a+\b}, q{a+(?=a)}, q{a+(?!b)}, q{a+(?=b)*},
                q{[a-z0-9]+(?![a-z])}, q{\d+(?!\d\d)}, q{\d+(?!\d|a)},
                q{\d+(?!(\d))}, q{(?i)a+(?!a)}, q{\w+(?!\d)},
                q{\w+(?=\w)(?=b)}, q{\d+(?=(*ACCEPT)a)},
                q{(\d+){2}(?=a)}, q{\d+(?=(?=a))});
    for my $case (@single, map { [$_, $_] } @unchanged_loops) {
        my ($pattern, $expected) = @$case;
        my $got = runperl(prog => qq{
            use re qw(optimize);
            print optimize(q{$pattern});
        }, stderr => 1);
        is($got, $expected, "single character loop in $pattern");
    }

    is(runperl(prog => q{
        my @got;
        push @got, qq{aaab} =~ /a+b/ ? qq{$-[0]-$+[0]} : q{miss};
        push @got, qq{aaa} =~ /a+b/ ? q{hit} : q{miss};
        push @got, qq{one\ntwo\n} =~ /(.*)\n(.*)\n/ ? qq{$1,$2} : q{miss};
        push @got, qq{one\ntwo} =~ /^(.+)$/m ? $1 : q{miss};
        push @got, qq{one\ntwo} =~ /(.+)\z/ ? $1 : q{miss};
        push @got, qq{ab\n} =~ /(.+)$/ ? $1 : q{miss};
        push @got, qq{--->} =~ /^-+?>/ ? q{hit} : q{miss};
        push @got, scalar(() = qq{a\nbb\nccc} =~ /.+$/mg);
        print qq{@got};
    }, stderr => 1), '0-4 miss one,two one two ab hit 3',
       'matches are unchanged when a single character loop commits');

    is(runperl(prog => q{
        my $wide = qq{ab\xe9};
        utf8::upgrade($wide);
        print q{bytes } if qq{ab\xe9} =~ /\A\w+\W\z/ && qq{ab\xe9} =~ /\A\w+[\xe9]/;
        print q{wide } if $wide !~ /\w+\W/ && $wide =~ /\A\w+[\xe9]\z/;
        print q{back } if q{ab12} =~ /\A\w+\d\z/ && q{ab  c} =~ /\A\w+\s+\S\z/;
        print qq{$1|$2} if q{key = value} =~ /(\w+)\s*=\s*(\w+)/;
    }, stderr => 1), 'bytes wide back key|value',
       'shorthand class loops match the same with either kind of subject');

    # A required literal after the loop proves the same thing as a
    # class does, and the loop then leaves no state behind to retry.
    my $literal = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/[^,]+,/, qr/\w+=/, qr/<[^>]*>/, qr/[ab]+?c[de]/, qr/\d+\.\d+x/);
    }, stderr => 1);
    is(scalar(() = $literal =~ /becomes possessive/g), 6,
       'a class loop becomes possessive before a required literal outside it');
    is(runperl(prog => q{
        print qq{$1|$2 } if q{a,b=<c d>} =~ /([^,]+),\w+=<([^>]*)>/;
        print q{back} if q{aaa} =~ /\Aa+a\z/ && q{a,,} =~ /\A[a,]+,\z/;
    }, stderr => 1), 'a|c d back', 'loops before a literal match as before');
}

# A lookahead that the text after it already guarantees is dropped.

{
    local $ENV{PERL_NUREX} = 1;

    my $implied = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/(?=[a-z])[a-f]x/, qr/q(?=a)abc/, qr/(?=\w)\d+/a, qr/(?=\w)\d+/,
                  qr/(?![abc])[de]x/, qr/(?!foo)bar/, qr/(?!\d)[a-z]+/,
                  qr/((?=a)a)+/, qr/(?!\w)\s+/a);
    }, stderr => 1);
    is(scalar(() = $implied =~ /lookahead removed/g), 9,
       'a lookahead implied by the next character is removed');

    my $twice = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my $rx = qr/(?=\w)(?=[a-z])a/;
    }, stderr => 1);
    is(scalar(() = $twice =~ /lookahead removed/g), 2,
       'each of two implied lookaheads is removed');

    # A group only wraps the next character, and a test of the
    # position stands in front of it without consuming anything.
    is(runperl(prog => q{
        use re qw(optimize qrstr);
        print join q{ }, map { optimize($_) }
            qrstr/(?!\d)(a)/, qrstr/(?=[a-z])(a|b)/, qrstr/(?=a)(?>ab|a)/,
            qrstr/(?=\w)\ba/, qrstr/(?!\d)^[a-z]/, qrstr/(?!x)(?<=y)z/,
            qrstr/(?=\w)(a)?b/;
    }, stderr => 1),
       join(q{ }, map { "(?^:$_)" } '(a)', '([ab])', '(?>ab|a)', '\ba',
            '^[a-z]', '(?<=y)z', '(a)?b'),
       'the next character is found inside groups and past tests of the position');

    is(runperl(prog => q{
        print q{capture } if q{xa} =~ /x(?!\d)(a)/ && $1 eq q{a} && q{x1} !~ /x(?!\d)(a|b)/;
        print q{anchor } if qq{x\na} =~ /(?!\d)^a/m && q{ba} !~ /(?=\w)\ba\z/ && q{-a} =~ /(?=\w)\ba\z/;
        print q{atomic} if q{ab} =~ /\A(?=a)(?>a|ab)b\z/ && q{yz} =~ /(?!x)(?<=y)z/;
    }, stderr => 1), 'capture anchor atomic',
       'patterns match the same without lookaheads implied through a group or a test');

    # The lookahead must test the same character as what follows, on
    # every path, and removing it must not remove anything else.
    my $needed = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my @rx = (qr/(?=[a-f])[a-z]/, qr/(?![abc])[ab]/, qr/(?=a)a?b/,
                  qr/(?=ab)a/, qr/(?!ab)a/, qr/(?!a(b))c\1?/,
                  qr/(?<=a)b/, qr/(?:(?=a))a/, qr/(?=a)?a/, qr/(?=a)(a)*/,
                  qr/(?=a)a/i, qr/(?=k)k/i, qr/(?=ab)a/i, qr/(?!\d)\w/, qr/(?=a)a(?{ 1 })/);
        { use locale; push @rx, qr/(?=\w)[a-z]/; }
    }, stderr => 1);
    unlike($needed, qr/lookahead removed/,
           'a lookahead that can change the match stays');

    is(runperl(prog => q{
        my $wide = qq{\xe9};
        utf8::upgrade($wide);
        print q{pos } if q{ax} =~ /\A(?=[a-z])[a-f]x\z/ && q{qabc} =~ /q(?=a)abc/;
        print q{neg } if q{dx} =~ /(?![abc])[de]x/ && q{foobar} =~ /(?!foo)bar/
                         && $+[0] == 6;
        print q{miss } if q{gx} !~ /(?=[a-z])[a-f]x/ && q{ax} !~ /(?![abc])[de]x/;
        print q{loop } if q{aaab} =~ /\A((?=a)a)+b\z/ && $1 eq q{a};
        print q{wide} if $wide =~ /(?!\d)\w/ && qq{\xe9} !~ /(?!\d)\w/;
    }, stderr => 1), 'pos neg miss loop wide',
       'patterns match the same without their implied lookaheads');

    # Under /d a class such as \w accepts one set of characters in a
    # UTF-8 subject and another in one that is not. A lookahead goes
    # only when it says nothing in both. The bytes above ASCII are the
    # ones that tell the two apart. There \xE0 is a word character only
    # in UTF-8, and which letters those are differs on EBCDIC.
    is(runperl(prog => q{
        use re qw(optimize qrstr);
        print join q{ }, map { optimize($_) }
            qrstr/(?=\w)\d+/, qrstr/(?!\W)\d+/, qrstr/(?:(?!\w)\d+|t)/,
            qrstr/(?=\d)\w+/, qrstr/(?!\d)\d+/, qrstr/(?=\w)[\d.]+/;
    }, stderr => 1),
       join(q{ }, map { "(?^:$_)" } '\d+', '\d+', '(?:t)',
            '(?=\d)\w+', '(?!\d)\d+', '(?=\w)[\d.]+'),
       'a lookahead under /d is removed when it says nothing in either kind of subject');

    SKIP: {
        skip('the letters above ASCII have other codes on EBCDIC', 2)
            if $::IS_EBCDIC;
        is(runperl(prog => q{
            use re qw(optimize qrstr);
            print join q{ }, map { optimize($_) }
                qrstr/(?=\w)[\xE0-\xFF]+/, qrstr/(?=\W)[\xE0-\xFF]+/,
                qrstr/(?!\w)[\xE0-\xFF]+/, qrstr/(?:(?!\w)[\xE0-\xFF]+|t)/;
        }, stderr => 1),
           join(q{ }, map { "(?^:$_)" } '(?=\w)[\xE0-\xFF]+',
                '(?=\W)[\xE0-\xFF]+', '(?!\w)[\xE0-\xFF]+',
                '(?:(?!\w)[\xE0-\xFF]+|t)'),
           'a lookahead under /d that only one kind of subject passes stays');

        is(runperl(prog => q{
            for my $text (qq{\xE9}, q{7}, qq{\xE9} . q{7}, q{-}) {
                my $wide = $text;
                utf8::upgrade($wide);
                for my $subject ($text, $wide) {
                    print $subject =~ $_ ? $+[0] : q{-}
                        for qr/(?=\w)[\xE0-\xFF]+/, qr/(?!\w)[\xE0-\xFF]+/,
                            qr/(?=\w)\d+/, qr/(?:(?!\w)\d+|-)/;
                    print q{ };
                }
            }
            print qq{\x{663}} =~ /\A(?=\w)\d+\z/ ? q{wide} : q{none};
        }, stderr => 1),
           '-1-- 1--- --1- --1- -12- 1-2- ---1 ---1 wide',
           'and a byte subject and a UTF-8 one each match by their own rule');
    }

    # The body of a removed lookahead leaves a gap in the literal pool
    # between the text before it and the text after.
    is(runperl(prog => q{
        print q{neg } if q{ab} =~ /a(?!X)b/ && q{aX} !~ /a(?!X)b/;
        print q{pos } if q{abc} =~ /a(?=b)bc/ && q{abd} !~ /a(?=b)bc/;
        print q{group } if q{ab} =~ /(?:a(?!X)b)+/ && q{fooab} =~ /(?:foo|bar)(?!X)ab/;
        print q{twice} if q{abcdef} =~ /ab(?=c)cd(?=e)ef/ && $+[0] == 6;
    }, stderr => 1), 'neg pos group twice',
       'text on either side of a removed lookahead still matches');

    is(runperl(prog => q{
        use re ();
        print join q{ }, map { re::optimize($_) }
            q{a(?!X)b}, q{(?=[a-z])[a-f]x}, q{(?=\w)(?=[a-z])a}, q{a(?=b)c};
    }, stderr => 1), 'ab [a-f]x a a(?=b)c',
       'the optimized pattern is shown without the removed lookaheads');

    # A lookahead that contradicts the next character makes its arm
    # impossible, and an arm like that is removed from a choice.
    is(runperl(prog => q{
        use re ();
        print join q{ }, map { re::optimize($_) }
            q{(?:(?=\d)[a-z]+|\w+)}, q{(?:x|(?![abc])[ab]y)z}, q{(?:a|(?=b)c|d)},
            q{((?=a)b|c)}, q{x(?:(?=a)b|(?=c)d|e)};
    }, stderr => 1), '(?:\w+) (?:x)z (?:a|d) (c) x(?:e)',
       'an arm whose lookahead cannot succeed is removed');

    # The last arm stays, and so does an arm with a capture in it,
    # since the groups after it are numbered from there.
    for my $pattern (q{(?:(?=a)b)}, q{(?:(?=a)(b)|c)}, q{(?:(?=a)b|c)(*PRUNE)d},
                     q{(?:(?=ab)b|c)}, q{(?:(?!ab)a|c)}, q{(?:(?=a)b?|c)}) {
        is(runperl(prog => qq{use re (); print re::optimize(q{$pattern})},
                   stderr => 1),
           $pattern, "keep every arm of $pattern");
    }

    is(runperl(prog => q{
        print q{other } if q{ab1} =~ /\A(?:(?=\d)[a-z]+|\w+)\z/ && q{xz} =~ /(?:x|(?![abc])[ab]y)z/;
        print q{miss } if q{ay} !~ /\A(?:x|(?![abc])[ab]y)\z/ && q{c} !~ /\A(?:a|(?=b)c|d)\z/;
        print q{capture } if q{c} =~ /((?=a)b|c)/ && $1 eq q{c};
        print q{loop} if q{dad} =~ /\A(?:a|(?=b)c|d)+\z/;
    }, stderr => 1), 'other miss capture loop',
       'a choice matches the same without its impossible arm');

    # A flag change written in an arm also governs the arms after it,
    # so the printed pattern cannot do without that arm.
    is(runperl(prog => q{
        use re qw(optimize qrstr);
        my @kept = grep { optimize($_) eq $_ }
            qrstr/(?:(?=a)b(?i)|c)/, qrstr/(?:(?=a)b(?s)|.)/,
            qrstr/(?:(?=a)b(?x)|c d)/, qrstr/(?:(?=a)b(?n)|(c))/;
        print scalar @kept;
        print q{ fold} if q{C} =~ optimize(qrstr/\A(?:(?=a)b(?i)|c)\z/);
    }, stderr => 1), '4 fold',
       'an arm with a flag change in it is kept');

    # Arms that begin with named classes give the choice a first
    # character set without a union of their lists. The same class
    # twice is that class, and \d lies within \w. The other text in the
    # arms keeps the choice from becoming a class itself.
    is(runperl(prog => q{
        use re qw(optimize qrstr);
        print join q{ }, map { optimize($_) }
            qrstr/\s*(?:\wy|\wz)x/, qrstr/\s*(?:\dy|\wz)x/, qrstr/\s*(?:\wy|\dz)x/,
            qrstr/\d+(?:\Wy|\Wz)/, qrstr/\s*(?:\dy|\wz)x/u, qrstr/\s*(?:\dy|\wz)x/a,
            qrstr/\w+(?:\dy|\wz)/, qrstr/\d+(?:\Wy|\dz)/;
    }, stderr => 1),
       join(q{ }, '(?^:\s*+(?:\wy|\wz)x)', '(?^:\s*+(?:\dy|\wz)x)',
            '(?^:\s*+(?:\wy|\dz)x)', '(?^:\d++(?:\Wy|\Wz))',
            '(?^u:\s*+(?:\dy|\wz)x)', '(?^a:\s*+(?:\dy|\wz)x)',
            '(?^:\w+(?:\dy|\wz))', '(?^:\d+(?:\Wy|\dz))'),
       'a choice of named classes keeps the larger class as its first set');

    is(runperl(prog => q{
        print q{d } if q{ 7x} =~ /\A\s*(?:\d|\w)x\z/ && q{ _x} =~ /\A\s*(?:\d|\w)x\z/;
        print q{wide } if qq{ \x{e9}x} =~ /\A\s*(?:\d|\w)x\z/u && qq{ \x{e9}x} !~ /\A\s*(?:\d|\w)x\z/a;
        print q{nbsp } if qq{\xa0\xa0x} !~ /\A\s*(?:\d|\w)x\z/ && qq{\x{a0}\x{e9}x\x{100}} =~ /\A\s*(?:\d|\w)x/;
        print q{back} if q{12} =~ /\A\d+(?:\W|\d)\z/ && q{ab} =~ /\A\w+(?:\d|\w)\z/;
    }, stderr => 1), 'd wide nbsp back',
       'and matches as it did');
}

# Under full folding [s\xDF] matches "ss" as one member. A repeat of the
# class can do without that word when its letters are members as well.
{
    delete local $ENV{PERL_FOLD_II};

    # Both compilers run this. The old one always keeps the word, so it
    # gives the matches that the plain repeat has to have.
    my $spans = q{
        my @class = (
            # The letters of each fold are members.
            q{[a-z\N{U+DF} ]}, q{[s\N{U+DF}]}, q{[fi\x{fb00}\x{fb01}\x{fb03}]},
            q{[n\x{2bc}\x{149}]}, q{[j\x{30c}\x{1f0}]},
            q{[\x{3b9}\x{308}\x{301}\x{390}]},

            # A letter of the fold is missing.
            q{[a-r\N{U+DF}]}, q{[f\x{fb03}]}, q{[a-z\x{149}]},
            q{[a-z\x{1f0}]}, q{[\x{3b9}\x{308}\x{390}]},

            # The letters are there, but not U+FB00, which with an i is
            # another way to write U+FB03, nor U+1F50 for U+1F52.
            q{[fi\x{fb03}]}, q{[\x{3c5}\x{313}\x{300}\x{1f52}]},
        );
        my @form = (
            q{%s+}, q{%s*}, q{%s{3,}}, q{%s++}, q{%s+?}, q{%s{1,3}},
            q{\A%s+}, q{\A%s+\z}, q{\A%s{2,}[0-9]}, q{%s+[0-9]},
            q{(?>%s+)}, q{(?>%s+)s}, q{(%s+)\1}, q{(%s+)-\1},
            q{%s+(*COMMIT)}, q{%s+(*COMMIT)1}, q{%s+s},
        );
        my @subject = map { ($_, $_ . 1, qq{$_-$_}, qq{1$_$_}) } (
            qq{s}, qq{ss}, qq{Ss sS}, qq{\N{U+DF}}, qq{s\N{U+DF}s}, qq{gro\N{U+DF} ss},
            qq{\x{17f}s\x{1e9e}}, qq{ff}, qq{ffi}, qq{FFI}, qq{\x{fb03}f},
            qq{\x{fb00}i}, qq{f\x{fb01}}, qq{\x{149}\x{2bc}n}, qq{\x{2bc}N},
            qq{\x{1f0}j\x{30c}}, qq{J\x{30c}}, qq{\x{390}\x{1fd3}},
            qq{\x{399}\x{308}\x{301}}, qq{\x{3b9}\x{308}},
            qq{\x{1f50}\x{300}}, qq{\x{3c5}\x{313}\x{300}\x{1f52}},
        );
        for my $class (@class) {
            for my $form (@form) {
                my $text = sprintf $form, $class;
                my $rx = qr/$text/iu;
                print $text;
                for my $subject (@subject) {
                    for my $utf8 (0, 1) {
                        my $s = $subject;
                        $utf8 ? utf8::upgrade($s) : utf8::downgrade($s, 1);
                        print q{ };
                        print qq{$-[0]-$+[0],} while $s =~ /$rx/g;
                    }
                }
                print qq{\n};
            }
        }
    };
    my %got;
    for my $nurex (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        $got{$nurex} = [split /\n/, runperl(prog => $spans, stderr => 1)];
    }
    is(scalar @{$got{1}}, 13 * 17, 'a line of matches for each repeated class');
    my @differ = grep { $got{0}[$_] ne $got{1}[$_] } 0 .. $#{$got{0}};
    is(join("\n", map { "$got{0}[$_]\n$got{1}[$_]" } @differ), '',
       'both compilers find the same matches for a repeated class with folds');

    # This also checks that the comparison has something to compare.
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{
        print join(q{-}, $-[0], $+[0]), q{ }
            if qq{\x{fb00}i} =~ /\A[fi\x{fb03}]+\z/i;
        print join(q{-}, $-[0], $+[0]), q{ }
            if qq{1Gro\N{U+DF} \x{1e9e}ss2} =~ /[a-z\N{U+DF} ]+[0-9]/iu;
        print q{lazy }, $+[0] if q{ss} =~ /[s\N{U+DF}]+?/iu;
        print q{ limit } if q{ssss} =~ /\A[s\N{U+DF}]{2}\z/iu;
    }, stderr => 1), '0-2 1-10 lazy 2 limit ',
       'parts of a fold, a lazy repeat and a limit count the word');

    SKIP: {
        skip 'the nodes for a class depend on the character set', 14
            if $::IS_EBCDIC;

        # The dump has a CURLYX around the choice where the word is kept.
        for my $case (
            [q{[a-z\N{U+DF} ]+[0-9]},             'plain', 'no limit'],
            [q{[a-z\N{U+DF}]*},                   'plain', 'no minimum'],
            [q{[a-z\N{U+DF}]{3,}},                'plain', 'a minimum'],
            [q{[a-z\N{U+DF}]++},                  'plain', 'a possessive repeat'],
            [q{[fi\x{fb00}\x{fb01}\x{fb03}]+},  'plain', 'all parts of a ligature'],
            [q{[n\x{2bc}\x{149}]+},             'plain', 'letters above Latin-1'],
            [q{[a-z\N{U+DF}]+?},                  'choice', 'a lazy repeat'],
            [q{[a-z\N{U+DF}]{1,9}},               'choice', 'a limit'],
            [q{(?:([a-z\N{U+DF}]))+},             'choice', 'a capture in the repeat'],
            [q{[a-r\N{U+DF}]+},                   'choice', 'no letter s'],
            [q{[a-z\x{149}]+},                  'choice', 'no modifier apostrophe'],
            [q{[fi\x{fb03}]+},                  'choice', 'no U+FB00'],
            [q{[a-z\N{U+DF}]+(?{ 1 })},           'choice', 'a block that sees each attempt'],
            [q{[a-z\N{U+DF}]+(*COMMIT)x},         'choice', 'a verb'],
        ) {
            my ($pattern, $want, $name) = @$case;
            my $dump = runperl(prog => qq{
                use re Debug => qw(DUMP);
                my \$rx = qr/$pattern/iu;
            }, stderr => 1);
            my $got = $dump !~ /Final program/ ? 'no program'
                    : $dump =~ /CURLYX.*BRANCH/s ? 'choice'
                    : $dump =~ /(?:PLUS|STAR|CURLY).*ANYOF/s ? 'plain' : 'other';
            is($got, $want, "repeated class with folds: $name");
        }
    }
}

# Arms that each match one character become one class. These are the arms
# whose set is not written out: a shorthand, a dot, a class whose members
# depend on the encoding of the subject, and arms that belong directly to
# a lookaround or an atomic group.
{
    # The instructions of each pattern, in the order they are printed.
    # Every pattern is Perl source, so it can hold its own pragma.
    my $programs = sub {
        my $file = tempfile();
        open my $out, '>', $file or die "Can't write $file: $!";
        print $out "use re qw(Debug DUMP);\n";
        # The literals compile before the program runs, so the marks have to.
        print $out "BEGIN { print STDERR qq{\\nPATTERN $_\\n} } { my \$n; $_[$_] }\n"
            for 0 .. $#_;
        close $out or die "Can't close $file: $!";

        local $ENV{PERL_NUREX} = 1;
        my @programs;
        for (split /^/, runperl(progfile => $file, stderr => 1)) {
            if (/^PATTERN/) {
                push @programs, [];
            }
            elsif (/^\s*\d+:\s+([A-Z]\w*)/) {
                push @{$programs[-1]}, $1;
            }
        }
        return map { "@$_" } @programs;
    };

    our $TODO;
    my $one_class = qr/ANYOF\w*/;
    my @forms = (
        # A shorthand with one set for every subject, or a dot.
        [q{qr/(?:a|[bc]|\d)+/},            qr/^PLUS $one_class END$/],
        [q{qr/(?:\w|-)+/a},                qr/^PLUS $one_class END$/],
        [q{qr/(?:\w|-)+/u},                qr/^PLUS $one_class END$/],
        [q{qr/(\d|-)+/},                   qr/^CURLYN NOTHING $one_class END$/],
        [q{qr/(?:\D|5)x/a},                qr/^$one_class EXACT END$/],
        [q{qr/(?:\s|\S)x/u},               qr/^SANY EXACT END$/],
        [q{qr/(?:.|\n)x/},                 qr/^SANY EXACT END$/],
        [q{qr/(?:a|.)x/},                  qr/^REG_ANY EXACT END$/],
        [q{qr/(?:[a-f]|\d)+/i},            qr/^PLUS $one_class END$/],
        [qq{qr/(?:a # one\n | [bc] # two\n | \\d # three\n )+/x},
                                           qr/^PLUS $one_class END$/],

        # Under /d the members differ between the two kinds of subject.
        [q{qr/(?:\w|-)+/},                 qr/^PLUS ANYOFD END$/],
        [q{qr/(\w|-)+/},                   qr/^CURLYN NOTHING ANYOFD END$/],
        [q{qr/(?:[\w.]|-)x/},              qr/^ANYOFD EXACT END$/],
        [q{qr/(?:\W|_)x/},                 qr/^ANYOFD EXACT END$/],
        [q{qr/(?:[^\w.]|_)x/},             qr/^ANYOFD EXACT END$/],
        [q{qr/(?:\w|\W)x/},                qr/^SANY EXACT END$/],
        [q{qr/(["\$\@\\\\[:cntrl:]]|[^\x00-\x7f])x/},
                                           qr/^OPEN1 ANYOF CLOSE1 EXACT END$/],

        # The arms are those of a lookaround or an atomic group.
        [q{qr/(?!\\\\|\/)./},              qr/^UNLESSM $one_class SUCCEED REG_ANY END$/, 'group'],
        [q{qr/(?=a|\d)./},                 qr/^IFMATCH $one_class SUCCEED REG_ANY END$/, 'group'],
        [q{qr/(?=\w|-)./},                 qr/^IFMATCH ANYOFD SUCCEED REG_ANY END$/, 'group'],
        [q{qr/.(?<=a|b)/},                 qr/^REG_ANY IFMATCH $one_class LOOKBEHIND_END END$/, 'group'],
        [q{qr/.(?<!a|b)/},                 qr/^REG_ANY UNLESSM $one_class LOOKBEHIND_END END$/, 'group'],
        [q{qr/(?>a|b)c/},                  qr/^SUSPEND $one_class SUCCEED EXACT END$/, 'group'],

        # Whoever counts the attempts sees one for each arm that matches.
        [q{qr/(?:a|\w)(?{ $n++ })x/a},     qr/BRANCH.*BRANCH/],
        [q{qr/(?:a|\w)(?{ $n++ })x/},      qr/BRANCH.*BRANCH/],
        [q{qr/(?>a|[ab])(?{ $n++ })x/},    qr/BRANCH.*BRANCH/],
        [q{qr/(?:a|\d)(?{ $n++ })x/},      qr/^$one_class EVAL EXACT END$/],
        [q{qr/(?:a|\w)(*{ $n++ })x/a},     qr/^POSIXA EVAL EXACT END$/],
        [q{qr/(?:a|\w)(*{ $n++ })x/},      qr/^POSIXD EVAL EXACT END$/],
        [q{qr/(?>a|[ab])(*{ $n++ })x/},    qr/^SUSPEND $one_class SUCCEED EVAL EXACT END$/, 'group'],

        # The arm that matched can be seen, or its set is not known yet,
        # or it matches more than one character.
        [q{qr/(?:(a)|\d)x/},               qr/BRANCH.*OPEN1.*BRANCH/],
        [q{qr/(?>(a)|\d)x/},               qr/BRANCH.*OPEN1.*BRANCH/],
        [q{qr/(?:\d{1,2}|a)x/},            qr/BRANCH.*BRANCH/],
        # All of the characters above Latin-1 match, and of those below it
        # one needs UTF-8.
        [q{qr/(?:[^\w\xe9]|\w)x/},         qr/BRANCH.*BRANCH/],
        [q{use locale; qr/(?:\w|-)x/},     qr/BRANCH.*POSIXL.*BRANCH/],
        [q{use locale; qr/(?:[\w.]|-)x/},  qr/BRANCH.*BRANCH/],
        [q{qr/(?:\p{IsNotDefinedYet}|a)x/}, qr/BRANCH.*BRANCH/],
        [q{qr/(?:\N{U+DF}|\d)x/iiu},       qr/BRANCH.*BRANCH/],
        [q{qr/(?:[-\N{U+DF}]|\d)x/iiu},    qr/BRANCH.*BRANCH/],

        # Some of the bytes above ASCII match and some do not, and none
        # of the first are members for a UTF-8 subject.
        [q{qr/(?:[^\w\xe9]|a)x/},          qr/BRANCH.*BRANCH/],
    );

    SKIP: {
        skip 'the nodes for a class depend on the character set', 1 + @forms
            if $::IS_EBCDIC;
        my @got = $programs->(map { $_->[0] } @forms);
        is(scalar @got, scalar @forms, 'a program for each alternation of one character');
        for my $i (0 .. $#forms) {
            my ($source, $want, $todo) = @{$forms[$i]};
            local $TODO = "$todo arms are not combined" if $todo;
            like($got[$i], $want, "program for $source" =~ s/\n/\\n/gr);
        }
    }

    # Every arrangement has to accept the same characters as the choice.
    # The other compiler keeps the arms apart, which makes it the
    # reference. Try each character by itself, as a byte and as UTF-8.
    my $file = tempfile();
    open my $out, '>', $file or die "Can't write $file: $!";
    print $out <<'EOP';
no warnings;
my @arms = (
    'a|[bc]|\d', '\w|-', '-|\w', '[\w.]|-', '\W|_', '[^\w.]|_', '\w|\W', '\s|\S',
    '\s|x', '\S|\n', '\D|5', '.|\n', 'a|.', '[^\w\xe9]|a', '[^\w\xe9]|\xe9',
    '[^\w\xe9]|\w', '[^\xe9]|\W', '\w|\xe9', '\W|\xe9', '\xe9|\s', '[\xe0-\xef]|\w', '[^\xe9]|\w',
    '["$@\\\\[:cntrl:]]|[^\x00-\x7f]', '[[:upper:]]|\d', '[[:^alpha:]]|[k-s]',
    '[[:punct:]]|\w', '\h|\w', '\v|[a-f]', '[a-f]|\d|[\xc0-\xc5]', 'k|\d', 's|\W',
    '(?:\w|-)|\s', '(?a:\w)|\s', '(?u:\w)|\s', '(?a:\W)|(?u:\d)', '(?i:k)|\d',
    '[\xc0]|[^\W]', '\p{Lu}|\d', '\x{100}|\w', '[^\x{100}]|a', '[^\x{17f}k]|\w',
);
my @points = (0 .. 0x2ff, 0x1e9e, 0x212a, 0xfb00, 0x10000, 0x10ffff);
for my $flags (qw(d u a aa di ui ai aai)) {
    my $on = $flags =~ s{d}{}r;     # (?^:...) has /d already
    for my $arms (@arms) {
        for my $group ("\\A(?:$arms)\\z", "\\A(?:$arms)+\\z", "\\A($arms)+\\z", "\\A(?=$arms)",
                       "\\A(?!$arms)", "(?<=$arms)\\z", "(?<!$arms)\\z", "\\A(?>$arms)\\z")
        {
            my $rx = eval { qr/(?^$on:$group)/ };
            print "$flags $group ", $rx ? '' : 'error';
            for my $wide ($rx ? (0, 1) : ()) {
                my $bits = '';
                for my $cp (@points) {
                    next if !$wide && $cp > 255;
                    my $subject = chr $cp;
                    utf8::upgrade($subject) if $wide;
                    $bits .= $subject =~ $rx ? 1 : 0;
                }
                print unpack('H*', pack 'B*', $bits), ' ';
            }
            print "\n";
        }
    }
}
EOP
    close $out or die "Can't close $file: $!";
    my %got;
    for my $nurex (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        $got{$nurex} = [split /\n/, runperl(progfile => $file, stderr => 1)];
    }
    is(scalar @{$got{1}}, 8 * 41 * 8, 'a line for each arrangement of one-character arms');
    unlike(join("\n", @{$got{1}}), qr/error/, 'all of them compile');
    my @differ = grep { $got{0}[$_] ne $got{1}[$_] } 0 .. $#{$got{0}};
    is(join("\n", map { "$got{0}[$_]\n$got{1}[$_]" } @differ), '',
       'the arms and their class accept the same characters in both encodings');

    # An ordinary code block runs once for each arm that matches. An
    # optimistic one leaves that open.
    my $count = q{
        no warnings;
        for my $rx (qr/\A(?:a|\w)(?{ $n++ })(?!)/, qr/\A(?:a|\w)(?{ $n++ })(?!)/a,
                    qr/\A(?:a|\w|[ab]|.)(?{ $n++ })(?!)/, qr/\A(?:a|\d)(?{ $n++ })(?!)/,
                    qr/\A(?>a|[ab])(?{ $n++ })(?!)/, qr/\A(?=a|\w)(?{ $n++ })(?!)/) {
            $n = 0;
            q{a} =~ $rx;
            print qq{$n };
        }
    };
    for my $nurex (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        is(runperl(prog => $count, stderr => 1), '2 2 4 1 1 1 ',
           "a code block runs for each arm that matches with PERL_NUREX=$nurex");
    }
}

done_testing();
