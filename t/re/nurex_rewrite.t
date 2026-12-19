#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
    skip_all('requires -DPERL_NUREX') unless defined &re::_is_nurex;
}

use strict;
use warnings;

{
    local $ENV{PERL_NUREX} = 1;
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
        my $rx = qr/a*?b+[cd]{2,5}/;
    }, stderr => 1), qr/MINMOD.*STAR.*PLUS.*CURLY/s,
       'simple unbounded repeats omit the explicit bounds');

    my $repeats = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my @rx = (qr/(a)+b/, qr/(ab|cd)+ab/, qr/(a|bc)+d/, qr/(a(b))+c/);
    }, stderr => 1);
    like($repeats, qr/repeat #\d+ at byte 0 -> CURLYN.*Final program.*CURLYN.*repeat #\d+ at byte 0 -> CURLYM.*Final program.*CURLYM.*CURLYX.*CURLYX/s,
         'fixed repeats specialize while variable widths and inner captures keep loop state');

    my $wide_loops = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/\x{100}+/, qr/(?:\x{1f600}{3}){4}/, qr/(?:.{3}){5}/);
    }, stderr => 1);
    like($wide_loops, qr/PLUS.*CURLY\{12,12\}.*CURLY\{15,15\}/s,
         'one wide character or dot can use a simple repeat loop');
    unlike($wide_loops, qr/CURLY[MX]/, 'wide characters need no extra loop');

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
    like($wrappers, qr/moves quantifier to parse #\d+.*PLUS.*MINMOD.*STAR.*SUSPEND.*CURLY\{3,5\}/s,
         'transfer the group quantifier and its mode to a single atom');
    unlike($wrappers, qr/CURLY[MX]/, 'simple grouped atoms use simple loops');

    is(runperl(prog => q{
        print $1 if q{aaaa} =~ /^((?:a)+)a$/;
        print $1 if q{bbb} =~ /^((?:[ab])*?)b/;
        print q{bad} if q{1234} =~ /^(?:\d){3,5}+\d$/;
        print q{pair} if q{abab} =~ /^(?:ab)+$/ && q{abb} !~ /^(?:ab)+$/;
    }, stderr => 1), 'aaapair', 'group elimination keeps backtracking and atom boundaries');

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

    my $bodies = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(ab{2}c)+/, qr/(?:a(?=b)b)+/, qr/(a\b)+/,
                  qr/(a\Kbc)+/, qr/(a(?=(b)))+/);
    }, stderr => 1);
    like($bodies, qr/CURLYM.*CURLYM.*CURLYM.*CURLYX.*CURLYX/s,
         'fixed bodies allow assertions but preserve match reset and captures');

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
}

done_testing();
