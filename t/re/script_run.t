BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;

$|=1;

# The Script_Extension property has only recently become reasonably stable, so
# later Unicode releases may change things.   Some of these tests were
# designed to provide more code covereage in regexec.c, so changes in it or
# later Standards could cause them to not test what they originally were aimed
# to do.

# Since there's so few tests currently, we can afford to try each syntax on
# all of them
foreach my $type ('script_run', 'sr', 'atomic_script_run', 'asr') {
    my $script_run;
    eval '$script_run = qr/ ^ (*$type: .* ) $ /x;';

    unlike("\N{CYRILLIC SMALL LETTER ER}\N{CYRILLIC SMALL LETTER A}\N{CYRILLIC SMALL LETTER U}}\N{CYRILLIC SMALL LETTER ER}\N{CYRILLIC SMALL LETTER A}l", $script_run, "Cyrillic 'paypal' with a Latin 'l' is not a script run");
    unlike("A\N{GREEK CAPITAL LETTER GAMMA}", $script_run, "Latin followed by Greek isn't a script run");

    like("\N{CYRILLIC THOUSANDS SIGN}\N{COMBINING CYRILLIC TITLO}", $script_run, "Cyrillic followed by Permic-Arabic is Arabic");
    like("\N{OLD PERMIC LETTER AN}\N{COMBINING CYRILLIC TITLO}", $script_run, "Permic followed by Permic-Arabic is Permic");
    unlike("\N{GLAGOLITIC CAPITAL LETTER AZU}\N{COMBINING CYRILLIC TITLO}", $script_run, "Glagolithic followed by Permic-Arabic isn't a script run");

    like("\N{CYRILLIC THOUSANDS SIGN}\N{COMBINING CYRILLIC PALATALIZATION}", $script_run, "Cyrillic followed by Glagolithic-Arabic is Arabic");
    like("\N{GLAGOLITIC CAPITAL LETTER AZU}\N{COMBINING CYRILLIC PALATALIZATION}", $script_run, "Glagolithic followed by Glagolithic-Arabic is Glagolithic");
    unlike("\N{OLD PERMIC LETTER AN}\N{COMBINING CYRILLIC PALATALIZATION}", $script_run, "Permic followed by Glagolithic-Arabic isn't a script run");

    like("\N{ARABIC-INDIC DIGIT ZERO}\N{ARABIC-INDIC DIGIT ONE}\N{ARABIC-INDIC DIGIT TWO}\N{ARABIC-INDIC DIGIT THREE}\N{ARABIC COMMA}\N{ARABIC-INDIC DIGIT FOUR}\N{THAANA LETTER HAA}", $script_run, "Arabic-Thaana chars followed by Thaana is Thaana");
    unlike("\N{ARABIC-INDIC DIGIT ZERO}\N{ARABIC-INDIC DIGIT ONE}A", $script_run, "Arabic-Thaana chars followed by Latin isn't a script run");
    like("\N{ARABIC-INDIC DIGIT ZERO}\N{ARABIC-INDIC DIGIT ONE}\N{ARABIC-INDIC DIGIT TWO}\N{ARABIC-INDIC DIGIT THREE}\N{ARABIC COMMA}\N{ARABIC-INDIC DIGIT FOUR}\N{ARABIC NUMBER SIGN}", $script_run, "Arabic-Thaana chars followed by Arabic is Arabic");
    unlike("\N{ARABIC-INDIC DIGIT ZERO}\N{ARABIC-INDIC DIGIT ONE}\N{ARABIC-INDIC DIGIT TWO}\N{ARABIC-INDIC DIGIT THREE}\N{EXTENDED ARABIC-INDIC DIGIT NINE}", $script_run, "Arabic-Thaana digits followed by an Arabic digit from a different sequence isn't a script run");
    like("\N{ARABIC-INDIC DIGIT ZERO}\N{ARABIC-INDIC DIGIT ONE}\N{ARABIC-INDIC DIGIT TWO}\N{ARABIC-INDIC DIGIT THREE}\N{THAANA LETTER HAA}", $script_run, "Arabic-Thaana digits followed by a Thaana leter is a script run");

    # The next tests are at a hard-coded boundary in regexec.c at the time of this
    # writing (U+02B9/02BA).
    like("abc\N{MODIFIER LETTER SMALL Y}", $script_run, "All Latin is a script run");
    like("abc\N{MODIFIER LETTER PRIME}", $script_run, "Latin then Common is a script run");
    like(":a", $script_run, "Common then Latin is a script run");
    like("-\N{SINHALA LETTER RAYANNA}", $script_run, "Common then Sinhala (which has its own 0) is a script run");

    like("\N{HEBREW LETTER ALEF}\N{HEBREW LETTER TAV}\N{MODIFIER LETTER PRIME}", $script_run, "Hebrew then Common is a script run");
    unlike("\N{HEBREW LETTER ALEF}\N{HEBREW LETTER TAV}\N{MODIFIER LETTER SMALL Y}", $script_run, "Hebrew then Latin isn't a script run");
    like("9876543210\N{DESERET SMALL LETTER WU}", $script_run, "0-9 are the digits for Deseret");
    like("\N{DESERET SMALL LETTER WU}9876543210", $script_run, "Also when they aren't in the initial position");
    like("\N{DESERET SMALL LETTER WU}\N{FULLWIDTH DIGIT FIVE}", $script_run, "Fullwidth digits may be digits for Deseret");
    like("\N{FULLWIDTH DIGIT SIX}\N{DESERET SMALL LETTER LONG I}", $script_run, "... likewise if the digits come first");

    like("1234567890\N{ARABIC LETTER ALEF}", $script_run, "[0-9] work for Arabic");
    unlike("1234567890\N{ARABIC LETTER ALEF}\N{ARABIC-INDIC DIGIT FOUR}\N{ARABIC-INDIC DIGIT FIVE}", $script_run, "... but not in combination with real ARABIC digits");
    unlike("\N{ARABIC LETTER ALEF}\N{ARABIC-INDIC DIGIT SIX}\N{ARABIC-INDIC DIGIT SEVEN}1", $script_run, "... nor when the ARABIC digits come before them");

    # This exercises the case where the script zero but not the script is
    # ambiguous until a non-ambiguous digit is found.
    like("\N{ARABIC LETTER ALEF}\N{EXTENDED ARABIC-INDIC DIGIT EIGHT}", $script_run, "ARABIC with a Shia digit is a script run");

    like("\N{U+03A2}", $script_run, "A single unassigned code point is a script run");
    unlike("\N{U+03A2}\N{U+03A2}", $script_run, "But not more than one");
    unlike("A\N{U+03A2}", $script_run, "... and not in combination with an assigned one");
    unlike("\N{U+03A2}A", $script_run, "... in either order");
    unlike("\N{U+03A2}0", $script_run, "... nor with a digit following");

    like("A\N{COMBINING GRAVE ACCENT}", $script_run, "An inherited script matches others");
    like("\N{COMBINING GRAVE ACCENT}A", $script_run, "... even if first in the sequence");

    like("\N{COMBINING TILDE}\N{COMBINING GRAVE ACCENT}", $script_run, "A script containing only inherited characters matches");

    like("\N{DEVANAGARI DOUBLE DANDA}\N{DEVANAGARI DANDA}\N{DEVANAGARI STRESS SIGN UDATTA}\N{DEVANAGARI STRESS SIGN ANUDATTA}\N{NORTH INDIC FRACTION ONE QUARTER}\N{NORTH INDIC QUANTITY MARK}", $script_run, "A bunch of narrowing down of multiple possible scripts");

    unlike("\N{JAVANESE PANGRANGKEP}\N{GEORGIAN PARAGRAPH SEPARATOR}", $script_run, "Two code points each in multiple scripts that don't intersect aren't a script run");
    like("\N{DEVANAGARI SIGN CANDRABINDU VIRAMA}\N{VEDIC TONE YAJURVEDIC KATHAKA INDEPENDENT SVARITA}", $script_run, "Two code points each in multiple scripts that 't intersect singly are a script run");

    like("", $script_run, "An empty string is a script run");

    use utf8;

    # From UTS 39
    like("写真だけの結婚式", $script_run, "Mixed Hiragana and Han");

    unlike "\N{THAI DIGIT FIVE}1", $script_run, "Thai digit followed by '1'";
    unlike "1\N{THAI DIGIT FIVE}", $script_run, "'1' followed by Thai digit ";
    unlike "\N{BENGALI DIGIT ZERO}\N{CHAKMA DIGIT SEVEN}", $script_run,
           "Two digits in same extended script but from different sets of 10";
}

    # Until fixed, this was skipping the '['
    unlike("abc]c", qr/^ (*sr:a(*sr:[bc]*)c) $/x,
           "Doesn't skip parts of exact matches");

    like("abc", qr/(*asr:a[bc]*c)/, "Outer asr works on a run");
    unlike("abc", qr/(*asr:a(*asr:[bc]*)c)/,
           "Nested asr works to exclude some things");

    # Run each test as [ subject, pattern, expected $& or undef for no
    # match, description, TODO reason ]
    sub script_run_match_tests {
        use re 'eval';

        for my $test (@_) {
            my ($subject, $pattern, $want, $desc, $todo) = @$test;
            local $::TODO = $todo;
            my $got = $subject =~ qr/$pattern/ ? $& : undef;
            is($got, $want, "$desc: /$pattern/");
        }
    }

    # A subpattern call with a script run of its own, made from inside
    # another script run, must not cut short the check of the outer run.
    {
        script_run_match_tests(
            [ "\x{3b1}ab", '^(*sr:\w(?&g)\w)(?(DEFINE)(?<g>(*sr:\w)))', undef,
              "Script run in a called group in a script run" ],
            [ "abc", '^(*sr:\w(?&g)\w)(?(DEFINE)(?<g>(*sr:\w)))', "abc",
              "... one script" ],
            [ "\x{3b1}ab", '^(*sr:\w(??{"(*sr:\\\\w)"})\w)', undef,
              "Script run in (??{}) in a script run" ],
            [ "\x{3b1}ab",
              '^(*sr:\w(?&g)\w)(?(DEFINE)(?<g>(*sr:\w(*ACCEPT))))', undef,
              "(*ACCEPT) in a script run in a call in a script run" ],
        );
    }

    # (*ACCEPT) can end the match inside a script run, before the end where
    # the run is checked.  What the run has matched up to the (*ACCEPT) must
    # still be a script run.  In a lookaround, an atomic group or a
    # subpattern call, (*ACCEPT) ends only that, and leaves the check of any
    # run outside it to the end of that run.
    {
        script_run_match_tests(
            [ "a\x{3b1}", '^(*sr:\w\w(*ACCEPT))', undef,
              "(*ACCEPT) in a script run" ],
            [ "ab", '^(*sr:\w\w(*ACCEPT))', "ab",
              "(*ACCEPT) in a script run, one script" ],
            [ "\x{3b1}\x{3b2}", '^(*sr:\w\w(*ACCEPT))', "\x{3b1}\x{3b2}",
              "(*ACCEPT) in a script run, one script above Latin-1" ],
            [ "a\x{3b1}", '^(*sr:\w\w(*ACCEPT:mark))', undef,
              "(*ACCEPT:arg) in a script run" ],
            [ "a\x{3b1}", '^(*sr:\w\w?(*ACCEPT))', "a",
              "(*ACCEPT) in a script run backtracks to a shorter run" ],
            [ "a\x{3b1}", '^(*sr:(\w\w(*ACCEPT)))', undef,
              "(*ACCEPT) in a capture group in a script run" ],
            [ "a\x{3b1}", '^(*sr:\w(*sr:\w(*ACCEPT)))', undef,
              "(*ACCEPT) in a nested script run" ],
            [ "a\x{3b1}", '^(*sr:(?:\w\w(*ACCEPT)){2})', undef,
              "(*ACCEPT) in a repeat in a script run" ],
            [ "a\x{3b1}", '^(*asr:\w\w(*ACCEPT))', undef,
              "(*ACCEPT) in an atomic script run" ],
            [ "a\x{3b1}", '^(*sr:\w)(*ACCEPT)', "a",
              "(*ACCEPT) after a script run" ],
            [ "a\x{3b1}", '^(*sr:\w(*ACCEPT)\w)', "a",
              "(*ACCEPT) ends a script run before another script" ],

            # Lookarounds
            [ "a\x{3b1}", '^(*sr:(?=\w\w(*ACCEPT))\w)', "a",
              "(*ACCEPT) in a lookahead in a script run ends only that" ],
            [ "a\x{3b1}", '^(?=(*sr:\w\w(*ACCEPT)))', undef,
              "(*ACCEPT) in a script run in a lookahead" ],
            [ "ab", '^(?=(*sr:\w\w(*ACCEPT)))', "",
              "(*ACCEPT) in a script run in a lookahead, one script" ],

            # Subpattern calls
            [ "a\x{3b1}", '^(?&g)(?(DEFINE)(?<g>(*sr:\w\w(*ACCEPT))))', undef,
              "(*ACCEPT) in a script run in a called group" ],
            [ "ab\x{3b1}", '^(*sr:\w(?&g))\x{3b1}(?(DEFINE)(?<g>\w(*ACCEPT)))',
              "ab\x{3b1}",
              "(*ACCEPT) in a call in a script run ends only the call" ],
            [ "a\x{3b1}", '^(*sr:\w(?&g))(?(DEFINE)(?<g>\w(*ACCEPT)))', undef,
              "... and the script run is still checked" ],
            [ "a\x{3b1}", '^(??{"(*sr:\\\\w\\\\w(*ACCEPT))"})', undef,
              "(*ACCEPT) in a script run in (??{})" ],
            [ "ab", '^(??{"(*sr:\\\\w\\\\w(*ACCEPT))"})', "ab",
              "(*ACCEPT) in a script run in (??{}), one script" ],
            [ "a\x{3b1}", '^(*sr:\w(??{"\\\\w(*ACCEPT)"}))', undef,
              "(*ACCEPT) in (??{}) in a script run" ],
        );
    }

    # A quantifier applies to an atomic script run as to any other group
    {
        script_run_match_tests(
            [ "ab", '^(*asr:\w){2}$', "ab", "Counted atomic script run" ],
            [ "a", '^(*asr:\w){2}', undef, "... with too little to match" ],
            [ "ab", '^(?:(*asr:\w))+$', "ab",
              "Atomic script run in a repeated group" ],
            [ "a\x{430}b", '^(*asr:\w)*$', "a\x{430}b",
              "Each iteration is a script run of its own" ],
            [ "ab\x{430}b", '^(*asr:\w\w)+', "ab",
              "... and ends the loop if it is not one" ],
        );
    }

    # A script run inside another is checked on the text that it matched
    # itself.  In "ab\x{430}" the first two characters are Latin and the last
    # is Cyrillic.
    {
        my $mixed = "ab\x{430}";

        # The inner run can match text that is not in the outer one
        script_run_match_tests(
            [ $mixed, '^(*sr:.(?=(*sr:..)))', undef,
              "Script run in a lookahead in a script run" ],
            [ "abc", '^(*sr:.(?=(*sr:..)))', "a", "... one script" ],
            [ $mixed, '^(*sr:.(?=(*asr:..)))', undef,
              "Atomic script run in a lookahead in a script run" ],
            [ $mixed, '^(*sr:.(?!(*sr:..)).)', "ab",
              "Script run in a negative lookahead in a script run" ],
            [ "abc", '^(*sr:.(?!(*sr:..)).)', undef, "... one script" ],
            [ $mixed, '^..(*sr:.(?<=(*sr:..)))', undef,
              "Script run in a lookbehind, starting before the outer one" ],
            [ "abc", '^..(*sr:.(?<=(*sr:..)))', "abc", "... one script" ],
            [ $mixed, '^..(*sr:.(?<!(*sr:..)))', $mixed,
              "Script run in a negative lookbehind in a script run" ],
            [ $mixed, '^(*sr:.(?(?=(*sr:..))x|b))', "ab",
              "Script run in the condition of a conditional" ],
            [ "abc", '^(*sr:.(?(?=(*sr:..))x|b))', undef, "... one script" ],
            [ $mixed, '^(*sr:(?|.(?=(*sr:(.).))|(?=(*sr:(.)(.)))))', "",
              "Script run in a branch reset group in a script run" ],
            [ $mixed . "a", '^(*sr:(?=(?:(*sr:..)){2}).)', undef,
              "Repeated script run in a lookahead, one iteration mixed" ],
            [ $mixed . "\x{431}", '^(*sr:(?=(?:(*sr:..)){2}).)', "a",
              "... each iteration in one script" ],
        );

        # Calls and recursion
        script_run_match_tests(
            [ $mixed, '^(*sr:.(?&g))(?(DEFINE)(?<g>(?=(*sr:..)).))', undef,
              "Script run in a lookahead in a called group" ],
            [ "\x{430}abc", '^(*sr:.(?&g)..)(?(DEFINE)(?<g>(*sr:.)))', undef,
              "Script run in a called group leaves the outer one alone" ],
            [ "ab$mixed", '^(*sr:(.(?=(*sr:..))(?1)?))', "ab",
              "Script run in a lookahead in a recursed group" ],
        );

        # Once the inner run has ended, what follows must not be given text
        # that failed its check
        script_run_match_tests(
            [ $mixed, '^(*sr:(*sr:.+)(*COMMIT))', "ab",
              "Script run in a script run before (*COMMIT)" ],
            [ $mixed, '^(*sr:(?>(*sr:.+)))', "ab",
              "Script run in an atomic group in a script run" ],
            [ $mixed, '^(*asr:(*sr:.+))', "ab",
              "Script run in an atomic script run" ],
        );

        # The outer run is still checked as a whole
        script_run_match_tests(
            [ $mixed, '^(*sr:.(*sr:.).)', undef,
              "Script run around a script run" ],
            [ "\x{430}ab", '^(*sr:.(*sr:.).)', undef,
              "... that differs in what comes before the inner one" ],
            [ $mixed, '^(*sr:(?:(*sr:.))+)', "ab",
              "Script run around a repeated script run" ],
            [ $mixed, '^(*sr:.(*sr:.(*sr:.)))', undef,
              "Script runs three deep" ],
            [ "abc", '^(*sr:.(*sr:.(*sr:.)))$', "abc", "... one script" ],
            [ $mixed, '^(*sr:..(*sr:.(*ACCEPT)))', undef,
              "(*ACCEPT) ends both an inner and an outer script run" ],
            [ $mixed, '^(*sr:(*sr:..)(*sr:.(*ACCEPT)))', undef,
              "... after another inner one" ],
        );
    }

    # A loop remembers the positions from which the rest of the pattern
    # failed.  In a script run that can be because of where the run began, and
    # then the rest can still match in a run that begins elsewhere.
    {
        my $mixed = "\x{430}ab";

        # The shortest delay has the loop start remembering at once
        for my $delay (0, 1) {
            local ${^RE_SUPERLINEAR_CACHE_DELAY} = $delay;

            script_run_match_tests(
                [ $mixed, '^.*?(*sr:(?:.|..)*)$', $mixed,
                  "Loop in a script run that starts later on retry" ],
                [ $mixed, '^.*?(*sr:(?:.|..)*?)$', $mixed, "... lazy loop" ],
                [ "ab\x{430}", '^.*(*sr:(?:.|..)+)$', "ab\x{430}",
                  "... starting at the end" ],
                [ $mixed, '(*sr:(?:\w*.)+)\z', "ab",
                  "Loop in a script run at each start of the match" ],
                [ $mixed, '(*sr:(?:(?:\w|\w\w)*.)+)\z', "ab",
                  "... two loops deep" ],
                [ $mixed, '^(*sr:(?=.*?(*sr:(?:.|..)*)$).)', "\x{430}",
                  "Loop in a script run in a lookahead in a script run" ],
                [ $mixed, '^(?=.*?(*sr:(?:.|..)*)$).', "\x{430}",
                  "... with no script run outside" ],
                [ $mixed, '^.*?(*asr:(?:.|..)*)$', $mixed,
                  "Loop in an atomic script run" ],
                [ $mixed, '^(?:\w*?(*sr:(?:\w|\w\w)+))+$', $mixed,
                  "Script run in a loop, with a loop in it" ],
                [ $mixed, '^.*?(*sr:.??(*sr:(?:.|..)*))$', $mixed,
                  "Loop in a script run in a script run" ],
                [ "$mixed$mixed", '^(?:.*?(*sr:(?:.|..)*)){2}\z',
                  "$mixed$mixed", "Loop in a repeated script run" ],
            );
        }
    }

    like("\x{0980}12\x{0993}", qr/^(*sr:.{4})/,
         "Script with own zero works with ASCII digits"); # perl #133547
    like("\x{3041}12\x{3041}", qr/^(*sr:.{4})/,
         "Script without own zero works with ASCII digits");

    like("A\x{ff10}\x{ff19}B", qr/^(*sr:.{4})/,
         "Non-ASCII Common digits work with Latin"); # perl #133547
    like("A\x{ff10}BC", qr/^(*sr:.{4})/,
         "Non-ASCII Common digits work with Latin"); # perl #133547
    like("A\x{1d7ce}\x{1d7cf}B", qr/^(*sr:.{4})/,
         "Non-ASCII Common digits work with Latin"); # perl #133547
    like("A\x{1d7ce}BC", qr/^(*sr:.{4})/,
         "Non-ASCII Common digits work with Latin"); # perl #133547
    like("\x{1d7ce}\x{1d7cf}AB", qr/^(*sr:.{4})/,
         "Non-ASCII Common digits work with Latin"); # perl #133547
    like("α\x{1d7ce}βγ", qr/^(*sr:.{4})/,
         "Non-ASCII Common digits work with Greek"); # perl #133547
    like("\x{1d7ce}αβγ", qr/^(*sr:.{4})/,
         "Non-ASCII Common digits work with Greek"); # perl #133547

    # GH #22535
    unlike("A\x{1d7f5}\x{1d7ff}B", qr/^(*sr:.{4})/,
           "Verify works when Unicode has multiple adjacent \\d runs,"
         . " in different runs");
    like("A\x{1d7f6}\x{1d7ff}B", qr/^(*sr:.{4})/,
         "Verify works when Unicode has multiple adjacent \\d runs, same run");

    # An unassigned code point can only be a script run alone, wherever in the
    # string it comes and whatever is around it.  The same goes for one that
    # is private use or above Unicode.
    {
        no warnings 'non_unicode';

        my %others = (
            "an ASCII digit"      => "1",
            "a fullwidth digit"   => "\x{FF11}",
            "a Latin letter"      => "a",
            "a Cyrillic letter"   => "\x{430}",
            "a Common character"  => ".",
            "a combining mark"    => "\x{20D0}",
            "an unassigned one"   => "\x{379}",
        );

        for my $unknown ("\x{378}", "\x{E000}", "\x{110000}") {
            my $name = sprintf "U+%04X", ord $unknown;

            like($unknown, qr/^(*sr:.)$/, "$name alone is a script run");
            unlike("1${unknown}2", qr/^(*sr:.+)$/,
                   "$name between ASCII digits is not a script run");

            for my $what (sort keys %others) {
                unlike("$unknown$others{$what}", qr/^(*sr:..)$/,
                       "$name then $what is not a script run");
                unlike("$others{$what}$unknown", qr/^(*sr:..)$/,
                       "$what then $name is not a script run");
            }
        }
    }

    # Some characters that look like they are common to all scripts are used
    # with only some, which their Script_Extensions list.
    {
        my @tests = (
            # character         a script it goes with    one it doesn't
            [ "\N{U+B7}",       "\x{3B1}", "Greek",      "\x{430}", "Cyrillic" ],
            [ "\N{U+B7}",       "a",       "Latin",      "\x{628}", "Arabic" ],
            [ "\x{30FB}",       "\x{30A2}", "Katakana",  "a",       "Latin" ],
            [ "\x{3001}",       "\x{3042}", "Hiragana",  "\x{430}", "Cyrillic" ],
            [ "\x{640}",        "\x{628}", "Arabic",     "a",       "Latin" ],
            [ "\x{1CD0}",       "\x{905}", "Devanagari", "a",       "Latin" ],
            [ "\x{951}",        "\x{905}", "Devanagari", "\x{430}", "Cyrillic" ],
        );

        for my $test (@tests) {
            my ($char, $in, $in_name, $out, $out_name) = @$test;
            my $name = sprintf "U+%04X", utf8::native_to_unicode(ord $char);

            like("$char$in", qr/^(*sr:..)$/, "$name then $in_name");
            like("$in$char", qr/^(*sr:..)$/, "$in_name then $name");
            unlike("$char$out", qr/^(*sr:..)$/, "$name then $out_name");
            unlike("$out$char", qr/^(*sr:..)$/, "$out_name then $name");
        }

        # A middle dot goes with Greek, and with Latin, but not with both
        unlike("\x{3B1}\N{U+B7}a", qr/^(*sr:.+)$/,
               "U+00B7 does not join two scripts that both use it");
        like("1\N{U+B7}2", qr/^(*sr:.+)$/, "U+00B7 between digits");
    }

    # isSCRIPT_RUN() has the scripts of the code points below U+02B9 written
    # into it.  Check them against the property, in case a new version of
    # Unicode changes one.
    {
        my %scripts = (
            Latin    => [ "\x{1E01}", qr/[\p{Scx=Latin}\p{Scx=Zyyy}\p{Scx=Zinh}]/ ],
            Greek    => [ "\x{3B1}",  qr/[\p{Scx=Greek}\p{Scx=Zyyy}\p{Scx=Zinh}]/ ],
            Cyrillic => [ "\x{430}",  qr/[\p{Scx=Cyrl}\p{Scx=Zyyy}\p{Scx=Zinh}]/ ],
        );

        for my $script (sort keys %scripts) {
            my ($letter, $property) = $scripts{$script}->@*;
            my @wrong = grep {
                my $is_run = "$letter$_" =~ /^(*sr:..)\z/s;
                $is_run != /$property/;
            } map { chr } 0 .. 0x2B8;

            is(join(" ", map { sprintf "%02X", ord } @wrong), "",
               "Code points below U+02B9 with $script follow scx");
        }
    }

    # A script run whose body is a single literal string.  The optimizer can
    # decide such a match from the literal alone, which must not bypass the
    # script run check.  "a\x{430}" is Latin 'a' followed by Cyrillic 'a'.
    {
        my $mixed = "a\x{430}";     # Interpolating it makes the pattern UTF-8
        my $cyril = "\x{430}\x{431}";

        foreach my $type ('script_run', 'sr', 'atomic_script_run', 'asr') {
            # A literal written under "use utf8" also makes the pattern
            # UTF-8 before compilation starts.
            my $src = "qr/^(*${type}:a\x{430})/";
            utf8::encode($src);
            my $utf8_re = eval "use utf8; $src" or die $@;

            unlike($mixed, qr/^(*${type}:$mixed)/,
                   "(*$type:) anchored literal rejects mixed scripts");
            unlike($mixed, qr/(*${type}:$mixed)/,
                   "(*$type:) floating literal rejects mixed scripts");
            unlike("x$mixed", qr/(*${type}:$mixed)/,
                   "(*$type:) literal rejects mixed scripts at offset 1");
            unlike($mixed, $utf8_re,
                   "(*$type:) literal under use utf8 rejects mixed scripts");

            unlike($mixed, qr/^(*${type}:$mixed)$/,
                   "(*$type:) literal with \$ rejects mixed scripts");
            # A /i literal never gets RXf_CHECK_ALL, so this covers the usual path
            unlike("A\x{430}", qr/^(*${type}:$mixed)/i,
                   "(*$type:) /i literal rejects mixed scripts");

            like($cyril, qr/^(*${type}:$cyril)/,
                 "(*$type:) single-script non-ASCII literal matches");
            like("abc", qr/^(*${type}:abc)/,
                 "(*$type:) anchored ASCII literal matches");
            ok("xabcy" =~ /(*${type}:abc)/,
               "(*$type:) floating ASCII literal matches");
            is("$`|$&|$'", "x|abc|y",
               "(*$type:) floating ASCII literal sets \$`, \$& and \$'");

            my @fields = split /(*${type}:$mixed)/, "x${mixed}y";
            is(scalar @fields, 1,
               "(*$type:) split ignores a mixed-script literal");
            is($fields[0], "x${mixed}y",
               "(*$type:) ... and leaves the string whole");
            is(join("|", split /(*${type}:bc)/, "abcd"), "a|d",
               "(*$type:) split on a single-script literal script run");
        }
    }

    fresh_perl_is('print scalar "0" =~ m!(((*sr:()|)0)(*sr:)0|)!;',
                  1, {}, '[perl #133997]');

    # A code point above 0xFF makes us restart parsing the pattern
    unlike("a\x{44f}x", qr/^(*sr:\w\w\x{100}?)x/,
           "Script run works when parsing restarts inside it");
    unlike("a\x{44f}x", qr/^(*asr:\w\w\x{100}?)x/,
           "Atomic script run works when parsing restarts inside it");

done_testing();
