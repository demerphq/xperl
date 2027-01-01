#!./perl
#
# This is a home for regular expression tests that don't fit into
# the format supported by re/regexp.t.  If you want to add a test
# that does fit that format, add it to re/re_tests, not here.

use strict;
use warnings;
no warnings 'experimental::vlb';
use 5.010;

sub run_tests;

$| = 1;


BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib', '.', '../ext/re');
    require './charset_tools.pl';
    require './loc_tools.pl';
}
use Config;

skip_all_without_unicode_tables();

my $has_locales = locales_enabled('LC_CTYPE');
my $utf8_locale = find_utf8_ctype_locale();

run_tests() unless caller;

#
# Tests start here.
#
sub run_tests {
    {
        'aba' =~ /^(?|(a)(b)?|(c))+$/;
        is($+, 'b', 'last defined capture retains the higher group');
        is(scalar(@-), 3, 'capture starts include the retained group');
        is(scalar(@{^CAPTURE}), 2, 'capture array includes the retained group');
        'aba' =~ /^(*clear_capture_mode:(?|(a)(b)?|(c))+)$/;
        is($+, 'a', 'last defined capture skips an unset higher group');
        is(scalar(@-), 2, 'capture-start array ends at the defined logical group');
        is(scalar(@{^CAPTURE}), 1, 'capture array skips trailing unset groups');
        'a' =~ /a/;
        is(scalar(@-), 1, 'capture-start array retains the complete match');
        is(scalar(@{^CAPTURE}), 0, 'capture-free match has an empty capture array');
        ok(!defined($+), 'capture-free match leaves the last capture undefined');
    }

    # Convert the fixture characters before composing patterns and subjects.
    # Numeric escapes below 0x100 otherwise select native codepoints.
    my $e_acute = uni_to_native("\x{e9}");
    my $n_tilde = uni_to_native("\x{f1}");
    my $sharp_s_native = uni_to_native("\x{df}");
    my $micro_sign_native = uni_to_native("\x{b5}");

    {
        # These alternatives need the starts of multi-character folds, not
        # just the single-character fold closure of the sharp-s literal.
        my $target = "\x{17f}\x{17f}";
        ok($target =~ /$sharp_s_native|q/id && $& eq $target,
           'unfolded multi-character alternative keeps long-s starts under /d');
        ok($target =~ /(?aa:[${sharp_s_native}_])/i && $& eq $target,
           'unfolded multi-character alternative keeps long-s starts under /aa');
    }

    {
        # Under /l, classes such as \w use Unicode rules above Latin-1, so
        # a start class built from them must keep those code points.  The
        # wide subjects warn under a non-UTF-8 locale.
        no warnings 'locale';
        my $mark  = "\x{30c}";      # a combining mark; matches \w
        my $digit = "\x{661}";      # ARABIC-INDIC DIGIT ONE
        my $lig   = "\x{fb00}";     # LATIN SMALL LIGATURE FF

        ok("${mark}${digit}x" =~ /(?l)\w?\dx/ && $-[0] == 0,
           'optional locale class keeps wide starts');
        ok("${mark}x" =~ /(?l)\d?\wx/ && $-[0] == 0,
           'locale class after an optional class keeps wide starts');
        ok("${digit}x" =~ /(?l)\D?\dx/ && $-[0] == 0,
           'complemented locale class keeps wide starts');
        ok("${mark}_" =~ /(?l)\w|\d/ && $-[0] == 0,
           'locale class alternatives find the earliest wide start');
        ok("${mark}a" =~ /(?l)\wa|\db/ && $-[0] == 0,
           'locale class alternatives with continuations keep wide starts');
        ok("${lig}a" =~ /(?il)\x{2bc}|()[[:alpha:]]{2}/ && $-[0] == 0,
           'literal and locale class alternatives keep wide starts');
        ok("-${digit}" =~ /(?l)\s|\d/ && $-[0] == 1,
           'locale class alternatives still skip other characters');
    }

    {
        # Vary the offsets of rejected windows and their lengths around the
        # machine-word boundary, including truncated windows near the end.
        my $pattern = 'aaaa|bbbbbb|ccccccccccc';
        my ( $plain, $trie );
        { local ${^RE_TRIE_MAXBUF} = -1;    $plain = qr/$pattern/; }
        { local ${^RE_TRIE_MAXBUF} = 65536; $trie  = qr/$pattern/; }
        for my $encoding (qw(native utf8-latin1 utf8-wide)) {
            for my $lead ( 0 .. 2 * $Config{uvsize} - 1 ) {
                my ( @expected, @actual );
                for my $gap ( 0 .. 3 * $Config{uvsize} ) {
                    my $noise = $gap % 2 ? ' ' : "\t${e_acute}";
                    $noise .= "\x{100}" if $encoding eq 'utf8-wide';
                    my $text =
                        ( '!' x $lead ) . 'aaaa'
                      . ( $noise x $gap )
                      . 'bbbbbb'
                      . ( $noise x ( 2 * $Config{uvsize} + $gap ) )
                      . 'cccccccccccccc';
                    utf8::upgrade($text) if $encoding ne 'native';
                    my @results;
                    for my $re ( $plain, $trie ) {
                        pos($text) = 0;
                        my @spans;
                        push @spans,   "$-[0]:$+[0]" while $text =~ /$re/g;
                        push @results, join( ',', @spans );
                    }
                    push @expected, "$gap=$results[0]";
                    push @actual,   "$gap=$results[1]";
                }
                is(
                    join( ';', @actual ),
                    join( ';', @expected ),
                    "AC rejected windows: $encoding, leading offset $lead"
                );
            }
        }
    }
    {
        my @cases = (
            [ 'failure links',  'abac|bac',        'ababacbac' ],
            [ 'Latin-1 octets', "${e_acute}x|${n_tilde}y",
                "${e_acute}${e_acute}x${n_tilde}y" ],
            [ 'wide octets', "\x{100}x|\x{200}y",  "\x{100}\x{100}x\x{200}y" ],
            [ 'fold expansions',  'ssx|ffiy',      "${sharp_s_native}${sharp_s_native}x\x{fb03}y" ],
            [ 'accepting states', 'ab|bcd',        'xabcdab' ],
            [
                'extracted prefix', "\x{100}x|\x{100}y",
                "\x{100}z\x{100}x\x{100}y"
            ],
            [ 'empty alternative',      "\x{100}x|",         'abc' ],
            [ 'wide-only alternatives', "\x{100}x|\x{200}y", 'plain' ],
            [ 'mixed alternatives',     "\x{100}x|cat",      'catcat' ],
            [ 'UTF-8 failure suffix', "\x{100}ab|b\x{1f600}",
                "\x{100}ab\x{100}acb\x{1f600}" ],
            [ 'UTF-8 unequal byte lengths', "${e_acute}x|\x{100}x|\x{1f600}x",
                "\x{1f600}x${e_acute}x\x{100}x" ],
            [ 'UTF-8 accepting suffix', "\x{100}x|x\x{1f600}|\x{1f600}",
                "\x{100}x\x{1f600}\x{1f600}" ],
            [ 'UTF-8 duplicate paths', "\x{100}x(?=A)|\x{100}x(?=B)|\x{200}y",
                "\x{100}xZ\x{100}xB\x{200}y" ],
            [ 'UTF-8 heap length',
                ("\x{100}" x 40) . 'b|b' . ("\x{1f600}" x 39) . 'c',
                ("\x{100}" x 160) . 'b' . ("\x{1f600}" x 39) . 'c' ],
            [ 'UTF-8 embedded NUL', "\x{100}\0x|\x{200}\0y",
                "\x{100}\0Z\x{200}\0y\x{100}\0x" ],
            [ 'UTF-8 invariant target suffix', "\x{100}abc|bc|cat", 'zzabccat' ],
            [ 'ring wraps', 'aaaaab|baaaac', ( 'a' x 100 ) . 'baaaac' ],
            [ 'short word after wraps', 'abababx|babc', ( 'ab' x 100 ) . 'c' ],
            [
                'Latin-1 ring wraps',
                ( "${e_acute}" x 5 ) . 'x|' . ( "${n_tilde}" x 4 ) . 'y',
                ( "${e_acute}" x 100 ) . 'x'
            ],
            [
                'folded ring wraps', 'ssssssX|ffiffiY',
                ( "${sharp_s_native}" x 100 ) . 'X'
            ],
            [
                'heap ring wraps',
                ( 'a' x 40 ) . 'b|b' . ( 'a' x 39 ) . 'c',
                ( 'a' x 160 ) . 'b' . ( 'a' x 39 ) . 'c'
            ],
            [
                'heap ring short word',
                'aaaaab|b' . ( 'a' x 39 ) . 'c',
                ( 'a' x 160 ) . 'b' . ( 'a' x 39 ) . 'c'
            ],
            [
                'rejected candidate',
                'aaaaab(?=X)|baaaac(?=Y)',
                ( 'a' x 100 ) . 'bZbaaaacY'
            ],
            [ 'accepting prefix continuation', 'ab(?=X)|abcd', 'abcdabX' ],
            [
                'Latin-1 continuation', "${e_acute}x(?=A)|${n_tilde}y(?=B)",
                "${e_acute}xZ${n_tilde}yB"
            ],
        );

        for my $case (@cases) {
            my ( $name, $pattern, $input ) = @$case;
            for my $mods ( 'u', 'iu' ) {
                my ( $trie_re, $plain_re );
                {
                    local ${^RE_TRIE_MAXBUF} = 65536;
                    $trie_re = qr/(?$mods:$pattern)(?#AC positions)/;
                }
                {
                    local ${^RE_TRIE_MAXBUF} = -1;
                    $plain_re = qr/(?$mods:$pattern)(?#branch positions)/;
                }
                for my $upgrade ( 0, 1 ) {
                    my $target = $input;
                    utf8::upgrade($target) if $upgrade;
                    my ( @expected, @got );
                    while ( $target =~ /$plain_re/g ) {
                        push @expected, "$-[0]:$+[0]";
                    }
                    while ( $target =~ /$trie_re/g ) {
                        push @got, "$-[0]:$+[0]";
                    }
                    is(
                        join( ',', @got ),
                        join( ',', @expected ),
"AC match positions agree with branches: $name, /$mods, upgrade=$upgrade"
                    );
                }
            }
        }
    }

    {
        my @cases = (
            ['ssx|sy', "${sharp_s_native}x!"],
            ['sssx|ssy', "s${sharp_s_native}x!"],
            ['ffix|fy', "\x{fb03}x!"],
            ['ffix|ffy', "\x{fb03}x!"],
            ["\x{3b9}\x{308}\x{301}x|\x{3b9}y", "\x{390}x!"],
            ["\x{565}\x{582}x|\x{565}y", "\x{587}x!"],
        );
        for my $case (@cases) {
            for my $charset ('u', 'a', 'aa', 'd') {
                for my $jump (0, 1) {
                    my $pattern = join '|', map {
                        $_ . ($jump ? '([!]?)' : '')
                    } split /\|/, $case->[0];
                    for my $pattern_utf8 (0, 1) {
                        my $source = "(?i$charset:$pattern)";
                        utf8::upgrade($source) if $pattern_utf8;
                        my ($plain, $trie);
                        { local ${^RE_TRIE_MAXBUF} = -1;
                          $plain = qr/$source(?#whole fold branches)/; }
                        { local ${^RE_TRIE_MAXBUF} = 65536;
                          $trie = qr/$source(?#whole fold trie)/; }
                        for my $target_utf8 (0, 1) {
                            my $target = '??' . $case->[1];
                            utf8::upgrade($target) if $target_utf8;
                            my @result;
                            for my $re ($plain, $trie) {
                                push @result, $target =~ $re
                                    ? join(':', map { defined $_ ? $_ : '-' } @-, @+)
                                    : 'no match';
                            }
                            is($result[1], $result[0],
                               "trie prefix preserves folds: /$charset, jump=$jump, pattern_utf8=$pattern_utf8, target_utf8=$target_utf8");
                        }
                    }
                }
            }
        }
    }

    {
        my @cases = (
            ['s|zoo', "${sharp_s_native}!"],
            ['s([!]?)|ss([!]?)', "${sharp_s_native}!"],
            ['f([!]?)|ffi([!]?)', "\x{fb03}!"],
            ['ff([!]?)|ffi([!]?)', "\x{fb03}!"],
            ['ss([!]?)|s([!]?)', "${sharp_s_native}!"],
            ["\x{3b9}\x{308}([!]?)|\x{3b9}\x{308}\x{301}([!]?)",
             "\x{390}!"],
        );
        for my $case (@cases) {
            for my $charset ('u', 'a', 'aa', 'd') {
                for my $pattern_utf8 (0, 1) {
                    my $source = "\\A(?i$charset:$case->[0])";
                    utf8::upgrade($source) if $pattern_utf8;
                    my ($plain, $trie);
                    { local ${^RE_TRIE_MAXBUF} = -1;
                      $plain = qr/$source(?#fold endpoints branches)/; }
                    { local ${^RE_TRIE_MAXBUF} = 65536;
                      $trie = qr/$source(?#fold endpoints trie)/; }
                    for my $target_utf8 (0, 1) {
                        my $target = $case->[1];
                        utf8::upgrade($target) if $target_utf8;
                        my @result;
                        for my $re ($plain, $trie) {
                            push @result, $target =~ $re
                                ? join(':', map { defined $_ ? $_ : '-' } @-, @+)
                                : 'no match';
                        }
                        is($result[1], $result[0],
                           "trie acceptance ends at a complete fold: /$charset, pattern_utf8=$pattern_utf8, target_utf8=$target_utf8");
                    }
                }
            }
        }
    }

    {
        for my $c (0 .. 255) {
            my $d = $c ^ 128;
            my $pattern = quotemeta(chr($c)) . 'X|'
                        . quotemeta(chr($d)) . 'Y';
            for my $pattern_utf8 (0, 1) {
                my $source = $pattern;
                utf8::upgrade($source) if $pattern_utf8;
                my ($plain, $trie);
                { local ${^RE_TRIE_MAXBUF} = -1;
                  $plain = qr/$source(?#native octet branches)/; }
                { local ${^RE_TRIE_MAXBUF} = 65536;
                  $trie = qr/$source(?#native octet trie)/; }
                for my $target_utf8 (0, 1) {
                    for my $body (chr($c).'X', chr($d).'Y', chr($c).'Y', 'ZZ') {
                        my $target = '??' . $body . '!';
                        utf8::upgrade($target) if $target_utf8;
                        my $expected = $target =~ $plain
                            ? "$-[0]:$+[0]" : 'no match';
                        my $got = $target =~ $trie
                            ? "$-[0]:$+[0]" : 'no match';
                        is($got, $expected,
                           "trie native octet $c: pattern_utf8=$pattern_utf8, target_utf8=$target_utf8");
                    }
                }
            }
        }
    }

    {
        my @folded_backtracks = (
            ['ss', "${sharp_s_native}"],
            ['ffi', "\x{fb03}"],
            ["\x{3b9}\x{308}\x{301}", "\x{390}"],
            ["\x{565}\x{582}", "\x{587}"],
            ["\x{3b9}\x{308}\x{301}\x{565}\x{582}", "\x{390}\x{587}"],
        );
        for my $case (@folded_backtracks) {
            my ($literal, $input) = @$case;
            my $pattern = "${literal}x(?=NO)|${literal}xy(?=YES)|${literal}xyz|zoo";
            for my $charset ('u', 'a', 'aa', 'd') {
                my ($trie_re, $plain_re);
                {
                    local ${^RE_TRIE_MAXBUF} = 65536;
                    $trie_re = qr/\A(?i$charset:$pattern)(?#folded backtracking trie)/;
                }
                {
                    local ${^RE_TRIE_MAXBUF} = -1;
                    $plain_re = qr/\A(?i$charset:$pattern)(?#folded backtracking branches)/;
                }
                for my $upgrade (0, 1) {
                    my $target = "${input}xyYES";
                    utf8::upgrade($target) if $upgrade;
                    my $expected = $target =~ $plain_re ? "$-[0]:$+[0]" : 'no match';
                    my $got = $target =~ $trie_re ? "$-[0]:$+[0]" : 'no match';
                    is($got, $expected,
                       "folded trie backtracking agrees with branches: /$charset, upgrade=$upgrade");
                }
            }
        }
    }

    {
        my @folded_starts = (
            ['ssx', "sSx"],
            ['ssx', "${sharp_s_native}x"],
            ['ssx', "\x{17f}sx"],
            ['ssx', "\x{1e9e}x"],
            ['ssx', "\x{1df95}x"],
            ['kx', "\x{212a}x"],
            ["${micro_sign_native}x", "\x{39c}x"],
            ['ffx', "\x{fb00}x"],
            ['ffix', "\x{fb03}x"],
            ["\x{3b9}\x{308}\x{301}x", "\x{390}x"],
            ['sx', "${sharp_s_native}x"],
            ['ssx', "s${sharp_s_native}x"],
            ["\x{17f}\x{17f}tail", "${sharp_s_native}tail"],
            ["\x{565}\x{582}tail", "\x{587}tail"],
            ["\x{10428}tail", "\x{10400}tail"],
            ["\x{565}\x{582}\x{10428}tail", "\x{587}\x{10400}tail"],
            ["\x{3b9}\x{308}\x{301}\x{565}\x{582}tail",
             "\x{390}\x{587}tail"],
        );

        for my $case (@folded_starts) {
            my ($literal, $input) = @$case;
            my $case_name = join(' ', map { sprintf '%X', ord $_ }
                                      split //, "$literal:$input");

            for my $charset ('u', 'a', 'aa', 'd') {
                my ($trie_re, $plain_re);

                {
                    local ${^RE_TRIE_MAXBUF} = 65536;
                    $trie_re = qr/(?i$charset:$literal|zoo)(?#with trie)/;
                }

                {
                    local ${^RE_TRIE_MAXBUF} = -1;
                    $plain_re = qr/(?i$charset:$literal|zoo)(?#without trie)/;
                }

                for my $upgrade (0, 1) {
                    my $target = ('Q' x 31) . $input;
                    utf8::upgrade($target) if $upgrade;
                    my @expected;
                    my @got;

                    while ($target =~ /$plain_re/g) {
                        push @expected, "$-[0]:$+[0]";
                    }

                    while ($target =~ /$trie_re/g) {
                        push @got, "$-[0]:$+[0]";
                    }

                    is(join(',', @got), join(',', @expected),
                       "folded start map agrees with branches under /i$charset, upgrade=$upgrade, case=$case_name");

                    my $miss = 'Q' x 77;
                    utf8::upgrade($miss) if $upgrade;
                    ok($miss !~ /$trie_re/,
                       "folded start map rejects a repeated run under /i$charset, upgrade=$upgrade, case=$case_name");
                }
            }
        }
    }

    {
        for my $trie_limit (65536, -1) {
            local ${^RE_TRIE_MAXBUF} = $trie_limit;
            my $pattern = "${sharp_s_native}\\x{10000}\\x{100}|${sharp_s_native}${e_acute}a"
                        . "(?#trie limit $trie_limit)";
            my $re = qr/$pattern/i;
            my $target = ("${sharp_s_native}" x 3) . "\x{10000}\x{100}";
            my @matches;

            while ($target =~ /$re/g) {
                push @matches, "$-[0]:$+[0]";
            }

            is(join(',', @matches), '2:5',
               "folded global match terminates at UTF-8 end, trie limit $trie_limit");

            pos($target) = length($target);
            ok($target !~ /$re/g,
               "folded start class rejects UTF-8 end, trie limit $trie_limit");

            my $empty = '';
            utf8::upgrade($empty);
            ok($empty !~ /$re/,
               "folded start class rejects empty UTF-8 target, trie limit $trie_limit");
        }
    }

    {
        my $haystack = ("A" x 5000) . "cat";
        ok($haystack =~ /walrus|cat/, 'AC finds a literal after a long rejected run');

        $haystack = ("A" x 5000) . "dog";
        ok($haystack !~ /walrus|cat/, 'AC rejects a long run with no literal');

        my $zero_shift_match = "cacc" . ("c" x 5000);
        ok($zero_shift_match =~ /acc|zdd/ && $-[0] == 1,
           'AC zero-shift rejection does not skip a later match');

        my $zero_shift_run = ("c" x 5000) . "acc";
        ok($zero_shift_run =~ /acc|zdd/ && $-[0] == 5000,
           'AC zero-shift map rejection skips a repeated octet run');

        utf8::upgrade($zero_shift_run);
        ok($zero_shift_run =~ /acc|zdd/ && $-[0] == 5000,
           'AC zero-shift map rejection skips an ASCII run in UTF-8');

        $zero_shift_run = "c" x 5000;
        ok($zero_shift_run !~ /acc|zdd/,
           'AC zero-shift map rejection handles a run ending at string end');

        my $shift_one_run = ("e" x 5000) . "fghijY";
        ok($shift_one_run =~ /abcdeX|fghijY/ && $-[0] == 5000,
           'AC repeated-sequence scan handles rejected starts with shift one');

        utf8::upgrade($shift_one_run);
        ok($shift_one_run =~ /abcdeX|fghijY/ && $-[0] == 5000,
           'AC shift-one repeated-sequence scan handles UTF-8 targets');

        $shift_one_run = "e" x 5000;
        ok($shift_one_run !~ /abcdeX|fghijY/,
           'AC shift-one repeated-sequence scan rejects a long non-match');

        my $alternating_run = ("AB" x 5001) . "barB";
        ok($alternating_run =~ /fooA|barB/ && $-[0] == 10002,
           'AC skips repeated UV blocks with rejected alternating starts');

        for my $offset (0 .. 7) {
            my $aligned_run = ("X" x $offset) . ("AB" x 5000) . "barB";
            ok($aligned_run =~ /fooA|barB/ && $-[0] == $offset + 10000,
               "AC repeated-block scan finds the match at offset $offset");
        }

        utf8::upgrade($alternating_run);
        ok($alternating_run =~ /fooA|barB/ && $-[0] == 10002,
           'AC skips repeated UV blocks in a UTF-8 target');

        for my $offset (0 .. 7) {
            my $aligned_run = ("X" x $offset) . ("AB" x 5000) . "barB";
            utf8::upgrade($aligned_run);
            ok($aligned_run =~ /fooA|barB/ && $-[0] == $offset + 10000,
               "AC UTF-8 repeated-block scan finds offset $offset");
        }

        my $wide_alternating_run = ("\x{100}" x 5001) . "ba\x{200}";
        ok($wide_alternating_run =~ /fo\x{100}|ba\x{200}/
           && $-[0] == 5001,
           'AC skips repeated UTF-8 character blocks at character boundaries');

        $wide_alternating_run = "\x{100}" x 5001;
        ok($wide_alternating_run !~ /fo\x{100}|ba\x{200}/,
           'AC rejects repeated UTF-8 character blocks without a match');

        $haystack = ("A" x 5000) . "cat";
        ok($haystack =~ /(?:|walrus|cat)/ && $-[0] == 0 && $+[0] == 0,
           'AC with an empty alternative keeps the earliest empty match');

        my $six_octet_haystack = ("A" x 5000) . "catcat";
        ok($six_octet_haystack =~ /walruswalrus|catcat/,
           'AC combined prefilter handles six-octet literals');

        $six_octet_haystack = ("A" x 5000) . "dogdog";
        ok($six_octet_haystack !~ /walruswalrus|catcat/,
           'AC combined prefilter rejects a six-octet near miss');

        my $seven_octet_haystack = ("A" x 5000) . "catcatx";
        ok($seven_octet_haystack =~ /walrusx|catcatx/,
           'AC combined prefilter handles seven-octet literals');

        $seven_octet_haystack = ("x" x 5000);
        ok($seven_octet_haystack !~ /walrusx|catcatx/,
           'AC BMH prefilter handles frequent anchor-octet candidates');

        my $long_haystack = ("A" x 5000) . "catcatcatcat";
        ok($long_haystack =~ /walruswalruswalruswalrus|catcatcatcat/,
           'AC BMH prefilter finds a long literal after rejected input');

        $long_haystack = ("A" x 5000) . "dogdogdogdog";
        ok($long_haystack !~ /walruswalruswalruswalrus|catcatcatcat/,
           'AC BMH prefilter rejects a long run with no literal');

        my $very_long_a = "walrus" x 50;
        my $very_long_b = "cat" x 100;
        my $very_long_re = qr/\Q$very_long_a\E|\Q$very_long_b\E/;
        my $very_long_haystack = ("A" x 5000) . $very_long_b;
        ok($very_long_haystack =~ $very_long_re,
           'AC BMH prefilter finds a 300-octet literal with capped shifts');

        $very_long_haystack = ("A" x 5000) . ("dog" x 100);
        ok($very_long_haystack !~ $very_long_re,
           'AC BMH prefilter rejects a 300-octet near miss');

        my @letters = 'a' .. 'z';
        my @many_literals = map {
            $letters[$_ % @letters] . sprintf('%06d', $_)
        } 0 .. 255;
        my $many_pattern = join '|', map { quotemeta($_) } @many_literals;
        my $many_re = qr/(?:$many_pattern)/;
        my $many_haystack = ("Z" x 5000) . $many_literals[-1];
        ok($many_haystack =~ $many_re && $-[0] == 5000,
           'AC high-alternative-count prefilter finds a late match');

        $many_haystack = "Z" x 5000;
        ok($many_haystack !~ $many_re,
           'AC high-alternative-count prefilter rejects a non-match');

        my $overlap_haystack = ("A" x 5000) . "abcdefghijk";
        ok($overlap_haystack =~ /abcdefghij|defghijk/ && $-[0] == 5000
           && $+[0] == 5010,
           'AC BMH preserves the leftmost overlapping match');

        my $utf8_ascii_haystack = ("A" x 5000) . "cat";
        utf8::upgrade($utf8_ascii_haystack);
        ok($utf8_ascii_haystack =~ /walrus|cat/ && $-[0] == 5000,
           'AC start-octet table works for UTF-8 invariant literals');

        my $latin1_ascii_haystack = ("A" x 5000) . "cat";
        utf8::downgrade($latin1_ascii_haystack, 1);
        ok($latin1_ascii_haystack =~ /walrus|cat/ && $-[0] == 5000,
           'AC start-octet table works for Latin-1 invariant literals');

        my $wide_only_re = qr/\x{400}foo|\x{800}bar/;
        my $latin1_wide_haystack = "A" x 5000;
        ok($latin1_wide_haystack !~ $wide_only_re,
           'AC with only wide literals rejects a Latin-1 target');

        my $utf8_wide_haystack = ("A" x 5000) . "\x{800}bar";
        utf8::upgrade($utf8_wide_haystack);
        ok($utf8_wide_haystack =~ $wide_only_re && $-[0] == 5000,
           'AC with only wide literals still matches a UTF-8 target');

        my $mixed_wide_re = qr/\x{400}foo|cat/;
        $latin1_wide_haystack .= "cat";
        ok($latin1_wide_haystack =~ $mixed_wide_re && $-[0] == 5000,
           'AC wide-literal shortcut preserves Latin-1 alternatives');

        ok("abc" =~ /(?:|\x{400}foo)/ && $-[0] == 0 && $+[0] == 0,
           'AC wide-literal shortcut preserves an empty alternative');

        my $trie_wide_re = qr/common\x{400}foo|common\x{800}bar/;
        my $latin1_trie_haystack = ("X" x 5000) . "common";
        ok($latin1_trie_haystack !~ $trie_wide_re,
           'Trie with only wide suffixes rejects a Latin-1 target');

        my $utf8_trie_haystack = ("X" x 5000) . "common\x{800}bar";
        utf8::upgrade($utf8_trie_haystack);
        ok($utf8_trie_haystack =~ $trie_wide_re && $-[0] == 5000,
           'Trie with only wide suffixes still matches a UTF-8 target');
        my $mixed_trie_re = qr/common\x{400}foo|commoncat/;
        $latin1_trie_haystack .= "cat";
        ok($latin1_trie_haystack =~ $mixed_trie_re && $-[0] == 5000,
           'Trie wide-literal shortcut preserves Latin-1 alternatives');

        my $utf8_haystack = ("${e_acute}" x 5000) . "${e_acute}cat";
        utf8::upgrade($utf8_haystack);
        ok($utf8_haystack =~ /${e_acute}cat|zebra/,
           'UTF-8 AC finds a multi-byte literal after rejected input');

        my $latin1_haystack = ("${e_acute}" x 5000) . "${e_acute}cat";
        ok($latin1_haystack =~ /${e_acute}cat|zebra/,
           'Latin-1 AC preserves matching for an awkward code point');

        for my $encoding ('Latin-1', 'UTF-8') {
            # The shortest word occupies two Latin-1 octets or three UTF-8
            # octets.  Check both alternatives with each target encoding.
            my $different_lengths_re = qr/${e_acute}a|zbc/;

            for my $suffix ("${e_acute}a", 'zbc') {
                my $target = ('Q' x 17) . $suffix;
                utf8::upgrade($target) if $encoding eq 'UTF-8';

                ok($target =~ $different_lengths_re && $-[0] == 17
                   && $+[0] == length($target),
                   "AC uses the effective literal length for $encoding");
            }

            # Excluding the wide word gives a nine-octet Latin-1 minimum.
            # Including it gives a three-octet UTF-8 minimum.
            my $mixed_lengths_re = qr/\x{100}x|abcdefghi/;
            my $mixed_target = ('x' x 17) . 'abcdefghi';
            utf8::upgrade($mixed_target) if $encoding eq 'UTF-8';

            ok($mixed_target =~ $mixed_lengths_re && $-[0] == 17,
               "AC mixed wide alternatives find a narrow word in $encoding");

            $mixed_target = 'x' x 17;
            utf8::upgrade($mixed_target) if $encoding eq 'UTF-8';

            ok($mixed_target !~ $mixed_lengths_re,
               "AC mixed wide alternatives reject a short miss in $encoding");

            my $root_restart = ('a' x 17) . 'de';
            utf8::upgrade($root_restart) if $encoding eq 'UTF-8';

            ok($root_restart =~ /abc|de/ && $-[0] == 17 && $+[0] == 19,
               "AC resets the point ring on repeated root transitions in $encoding");

            my $fallback_target = 'abcdgu';
            utf8::upgrade($fallback_target) if $encoding eq 'UTF-8';

            ok($fallback_target =~ /abcdefg|cdgu/
               && $-[0] == 2 && $+[0] == 6,
               "AC keeps the point ring across a suffix failure transition in $encoding");

            my $retry_target = 'abcdX';
            utf8::upgrade($retry_target) if $encoding eq 'UTF-8';

            ok($retry_target =~ /(?:abc|bcd)X/ && $-[0] == 1 && $+[0] == 5,
               "AC retries an overlapping start after full-match rejection in $encoding");

            # Folded tries use only the start map.  One sharp s contributes
            # two folded characters, so ring offsets count original input.
            for my $case (["${sharp_s_native}x", 0, 2],
                          ["s${sharp_s_native}x", 1, 3],
                          ["s${sharp_s_native}ssx", 2, 5])
            {
                my ($target, $start, $end) = @$case;
                utf8::upgrade($target) if $encoding eq 'UTF-8';

                ok($target =~ /ssx|ab/iu && $-[0] == $start && $+[0] == $end,
                   "AC keeps folded character offsets after root restarts in $encoding");
            }

            my $partial_fold = "${sharp_s_native}x";
            utf8::upgrade($partial_fold) if $encoding eq 'UTF-8';

            ok($partial_fold !~ /sx|ab/iu,
               "AC rejects a match starting inside a multi-character fold in $encoding");

            # Each unit's octets are rejected by the start map, but occur at
            # BMH anchors.  Vary the alignment and the repeated word content.
            for my $unit ('A', 'AB', 'AABB', 'AAAABBBB') {
                for my $offset (0 .. 7) {
                    my $run = ('X' x $offset) . ($unit x 8);
                    my $late_match = $run . 'barB';
                    utf8::upgrade($late_match) if $encoding eq 'UTF-8';

                    ok($late_match =~ /fooA|barB/
                       && $-[0] == length($run)
                       && $+[0] == length($late_match),
                       "AC $encoding repeated '$unit' finds a match at alignment $offset");

                    utf8::upgrade($run) if $encoding eq 'UTF-8';

                    ok($run !~ /fooA|barB/,
                       "AC $encoding repeated '$unit' rejects a miss at alignment $offset");
                }
            }

            # These rejected octets have the maximum BMH shift.  The start
            # map independently permits repeated-window scanning, including
            # when the shift reaches the 255-octet cap.
            my $long_first = 'a' . ('Z' x 254);
            my $long_second = 'b' . ('Y' x 254);
            my $long_re = qr/\Q$long_first\E|\Q$long_second\E/;

            for my $case ([3, qr/walrus|cat/, 'cat'],
                          [8, qr/abcdefgh|ijklmnop/, 'ijklmnop'],
                          [255, $long_re, $long_second])
            {
                my ($shift, $re, $word) = @$case;

                for my $unit ('Q', 'QR', 'QQRR', 'QQQQRRRR') {
                    for my $offset (0 .. 7) {
                        my $run = ('X' x $offset) . ($unit x 320);
                        my $target = $run . $word;
                        utf8::upgrade($target) if $encoding eq 'UTF-8';

                        ok($target =~ /$re/ && $-[0] == length($run)
                           && $+[0] == length($target),
                           "AC $encoding shift $shift repeated '$unit' finds the match at alignment $offset");

                        utf8::upgrade($run) if $encoding eq 'UTF-8';

                        ok($run !~ /$re/,
                           "AC $encoding shift $shift repeated '$unit' rejects a miss at alignment $offset");
                    }
                }

                # Differing windows must return to ordinary scanning without
                # losing a viable start inside the next window.
                for my $offset (0 .. 7) {
                    my $run = ('Q' x 320) . ('R' x $offset);
                    my $target = $run . $word;
                    utf8::upgrade($target) if $encoding eq 'UTF-8';

                    ok($target =~ /$re/ && $-[0] == length($run),
                       "AC $encoding shift $shift finds a start in a differing window at offset $offset");
                }
            }

            # Include runs shorter than a UV and tails shorter than a UV.
            # The helper must not read beyond the buffer or miss its last start.
            for my $run_length (0 .. 15) {
                my $short_run = 'A' x $run_length;
                my $last_match = $short_run . 'barB';
                utf8::upgrade($last_match) if $encoding eq 'UTF-8';

                ok($last_match =~ /fooA|barB/ && $-[0] == $run_length,
                   "AC $encoding short repeated run of length $run_length finds the last start");

                utf8::upgrade($short_run) if $encoding eq 'UTF-8';

                ok($short_run !~ /fooA|barB/,
                   "AC $encoding short repeated run of length $run_length rejects a miss");
            }
        }

        my $wide_minimum_target = ('x' x 17) . "\x{100}x";
        ok($wide_minimum_target =~ /\x{100}x|abcdefghi/ && $-[0] == 17,
           'AC uses the wide alternative that sets the UTF-8 minimum');

        my $wide_fallback_target = "${e_acute}abc\x{100}du";
        ok($wide_fallback_target =~ /${e_acute}abcdefg|c\x{100}du/
           && $-[0] == 3 && $+[0] == 7,
           'AC retains character offsets across a wide suffix failure transition');

        # The UTF-8 prefixes exceed the 255-octet cap.  Their capped anchor
        # lies on a continuation octet, which is valid for a BMH lookup.
        my $long_latin1_word = 'a' . ("${e_acute}" x 150);
        my $long_wide_word = 'b' . ("\x{100}" x 150);
        my $long_encoded_re = qr/\Q$long_latin1_word\E|\Q$long_wide_word\E/;

        for my $encoding ('Latin-1', 'UTF-8') {
            my $target = ('Q' x 17) . $long_latin1_word;
            utf8::upgrade($target) if $encoding eq 'UTF-8';

            ok($target =~ $long_encoded_re && $-[0] == 17
               && $+[0] == length($target),
               "AC long encoded literals match a Latin-1 word in $encoding");

            $target = ('Q' x 17) . 'a' . ("${e_acute}" x 149) . 'z';
            utf8::upgrade($target) if $encoding eq 'UTF-8';

            ok($target !~ $long_encoded_re,
               "AC long encoded literals reject a near miss in $encoding");
        }

        my $long_wide_target = ('Q' x 17) . $long_wide_word;
        ok($long_wide_target =~ $long_encoded_re && $-[0] == 17,
           'AC capped shifts find a long wide word through continuation anchors');
    }

    {
        # see https://github.com/Perl/perl5/issues/12948
        my $string="ABCDEFGHIJKL";
        my $pat= "(.)" x length($string);
        my $ok= $string=~/^$pat\z/;
        foreach my $n (1 .. length($string)) {
            $ok= eval sprintf 'is $%d, "%s", q($%d = %s); 1', ($n, substr($string,$n-1,1))x2;
            ok($ok, "eval for \$$n test");
            $ok= eval sprintf 'is ${%d}, "%s", q(${%d} = %s); 1', ($n, substr($string,$n-1,1))x2;
            ok($ok, "eval for \${$n} test");

            $ok= eval sprintf 'is $0%d, "%s", q($0%d = %s); 1', ($n, substr($string,$n-1,1))x2;
            ok(!$ok, "eval failed as expected for \$0$n test");
            $ok= eval sprintf 'is ${0%d}, "%s", q(${0%d} = %s); 1', ($n, substr($string,$n-1,1))x2;
            ok(!$ok, "eval failed as expected for \${0$n} test");

            no strict 'refs';
            $ok= eval sprintf 'is ${0b%b}, "%s", q(${0b%b} = %s); 1', ($n, substr($string,$n-1,1))x2;
            ok($ok, sprintf "eval for \${0b%b} test", $n);
            $ok= eval sprintf 'is ${0x%x}, "%s", q(${0x%x} = %s); 1', ($n, substr($string,$n-1,1))x2;
            ok($ok, sprintf "eval for \${0x%x} test", $n);
            $ok= eval sprintf 'is ${0b%08b}, "%s", q(${0b%08b} = %s); 1', ($n, substr($string,$n-1,1))x2;
            ok($ok, sprintf "eval for \${0b%b} test", $n);
            $ok= eval sprintf 'is ${0x%04x}, "%s", q(${0x%04x} = %s); 1', ($n, substr($string,$n-1,1))x2;
            ok($ok, sprintf "eval for \${0x%04x} test", $n);
        }
    }

    my $sharp_s = uni_to_native("\xdf");

    {
        my $x = "abc\ndef\n";
	(my $x_pretty = $x) =~ s/\n/\\n/g;

        ok $x =~ /^abc/,  qq ["$x_pretty" =~ /^abc/];
        ok $x !~ /^def/,  qq ["$x_pretty" !~ /^def/];

        # used to be a test for $*
        ok $x =~ /^def/m, qq ["$x_pretty" =~ /^def/m];

        ok(!($x =~ /^xxx/), qq ["$x_pretty" =~ /^xxx/]);
        ok(!($x !~ /^abc/), qq ["$x_pretty" !~ /^abc/]);

         ok $x =~ /def/, qq ["$x_pretty" =~ /def/];
        ok(!($x !~ /def/), qq ["$x_pretty" !~ /def/]);

         ok $x !~ /.def/, qq ["$x_pretty" !~ /.def/];
        ok(!($x =~ /.def/), qq ["$x_pretty" =~ /.def/]);

         ok $x =~ /\ndef/, qq ["$x_pretty" =~ /\\ndef/];
        ok(!($x !~ /\ndef/), qq ["$x_pretty" !~ /\\ndef/]);
    }

    {
        $_ = '123';
        ok /^([0-9][0-9]*)/, qq [\$_ = '$_'; /^([0-9][0-9]*)/];
    }

    {
        $_ = 'aaabbbccc';
         ok /(a*b*)(c*)/ && $1 eq 'aaabbb' && $2 eq 'ccc',
                                             qq [\$_ = '$_'; /(a*b*)(c*)/];
         ok /(a+b+c+)/ && $1 eq 'aaabbbccc', qq [\$_ = '$_'; /(a+b+c+)/];
        unlike($_, qr/a+b?c+/, qq [\$_ = '$_'; /a+b?c+/]);

        $_ = 'aaabccc';
         ok /a+b?c+/, qq [\$_ = '$_'; /a+b?c+/];
         ok /a*b?c*/, qq [\$_ = '$_'; /a*b?c*/];

        $_ = 'aaaccc';
         ok /a*b?c*/, qq [\$_ = '$_'; /a*b?c*/];
        unlike($_, qr/a*b+c*/, qq [\$_ = '$_'; /a*b+c*/]);

        $_ = 'abcdef';
         ok /bcd|xyz/, qq [\$_ = '$_'; /bcd|xyz/];
         ok /xyz|bcd/, qq [\$_ = '$_'; /xyz|bcd/];
         ok m|bc/*d|,  qq [\$_ = '$_'; m|bc/*d|];
         ok /^$_$/,    qq [\$_ = '$_'; /^\$_\$/];
    }

    {
        # used to be a test for $*
        ok "ab\ncd\n" =~ /^cd/m, q ["ab\ncd\n" =~ /^cd/m];
    }

    {
        our %XXX = map {($_ => $_)} 123, 234, 345;

        our @XXX = ('ok 1','not ok 1', 'ok 2','not ok 2','not ok 3');
        while ($_ = shift(@XXX)) {
            my $e = index ($_, 'not') >= 0 ? '' : 1;
            my $r = m?(.*)?;
            is($r, $e, "?(.*)?");
            /not/ && reset;
            if (/not ok 2/) {
                if ($^O eq 'VMS') {
                    $_ = shift(@XXX);
                }
                else {
                    reset 'X';
                }
            }
        }

        SKIP: {
            if ($^O eq 'VMS') {
                skip "Reset 'X'", 1;
            }
            ok !keys %XXX, "%XXX is empty";
        }

    }

    {
        my $message = "Test empty pattern";
        my $xyz = 'xyz';
        my $cde = 'cde';

        $cde =~ /[^ab]*/;
        $xyz =~ //;
        is($&, $xyz, $message);

        my $foo = '[^ab]*';
        $cde =~ /$foo/;
        $xyz =~ //;
        is($&, $xyz, $message);

        $cde =~ /$foo/;
        my $null;
        no warnings 'uninitialized';
        $xyz =~ /$null/;
        is($&, $xyz, $message);

        $null = "";
        $xyz =~ /$null/;
        is($&, $xyz, $message);

        # each entry: regexp, match string, $&, //o match success
        my @tests =
          (
           [ "", "xy", "x", 1 ],
           [ "y", "yz", "y", !1 ],
          );
        for my $test (@tests) {
            my ($re, $str, $matched, $omatch) = @$test;
            $xyz =~ /x/o;
            ok($str =~ /$re/, "$str matches /$re/");
            is($&, $matched, "on $matched");
            $xyz =~ /x/o;
            is($str =~ /$re/o, $omatch, "$str matches /$re/o (or not)");
        }
    }

    {
        my $message = q !Check $`, $&, $'!;
        $_ = 'abcdefghi';
        /def/;        # optimized up to cmd
        is("$`:$&:$'", 'abc:def:ghi', $message);

        no warnings 'void';
        /cde/ + 0;    # optimized only to spat
        is("$`:$&:$'", 'ab:cde:fghi', $message);

        /[d][e][f]/;    # not optimized
        is("$`:$&:$'", 'abc:def:ghi', $message);
    }

    {
        $_ = 'now is the {time for all} good men to come to.';
        / \{([^}]*)}/;
        is($1, 'time for all', "Match braces");
    }

    {
        my $message = "{N,M} quantifier";
        $_ = 'xxx {3,4}  yyy   zzz';
        ok(/( {3,4})/, $message);
        is($1, '   ', $message);
        unlike($_, qr/( {4,})/, $message);
        ok(/( {2,3}.)/, $message);
        is($1, '  y', $message);
        ok(/(y{2,3}.)/, $message);
        is($1, 'yyy ', $message);
        unlike($_, qr/x {3,4}/, $message);
        unlike($_, qr/^xxx {3,4}/, $message);
    }

    {
        my $message = "Test /g";
        local $" = ":";
        $_ = "now is the time for all good men to come to.";
        my @words = /(\w+)/g;
        my $exp   = "now:is:the:time:for:all:good:men:to:come:to";

        is("@words", $exp, $message);

        @words = ();
        while (/\w+/g) {
            push (@words, $&);
        }
        is("@words", $exp, $message);

        @words = ();
        pos = 0;
        while (/to/g) {
            push(@words, $&);
        }
        is("@words", "to:to", $message);

        pos $_ = 0;
        @words = /to/g;
        is("@words", "to:to", $message);
    }

    {
        $_ = "abcdefghi";

        my $pat1 = 'def';
        my $pat2 = '^def';
        my $pat3 = '.def.';
        my $pat4 = 'abc';
        my $pat5 = '^abc';
        my $pat6 = 'abc$';
        my $pat7 = 'ghi';
        my $pat8 = '\w*ghi';
        my $pat9 = 'ghi$';

        my $t1 = my $t2 = my $t3 = my $t4 = my $t5 =
        my $t6 = my $t7 = my $t8 = my $t9 = 0;

        for my $iter (1 .. 5) {
            $t1++ if /$pat1/o;
            $t2++ if /$pat2/o;
            $t3++ if /$pat3/o;
            $t4++ if /$pat4/o;
            $t5++ if /$pat5/o;
            $t6++ if /$pat6/o;
            $t7++ if /$pat7/o;
            $t8++ if /$pat8/o;
            $t9++ if /$pat9/o;
        }
        my $x = "$t1$t2$t3$t4$t5$t6$t7$t8$t9";
        is($x, '505550555', "Test /o");
    }

    {
        my $xyz = 'xyz';
        ok "abc" =~ /^abc$|$xyz/, "| after \$";

        # perl 4.009 says "unmatched ()"
        my $message = '$ inside ()';

        my $result;
        eval '"abc" =~ /a(bc$)|$xyz/; $result = "$&:$1"';
        is($@, "", $message);
        is($result, "abc:bc", $message);
    }

    {
        my $message = "Scalar /g";
        $_ = "abcfooabcbar";

        ok( /abc/g && $` eq "", $message);
        ok( /abc/g && $` eq "abcfoo", $message);
        ok(!/abc/g, $message);

        $message = "Scalar /gi";
        pos = 0;
        ok( /ABC/gi && $` eq "", $message);
        ok( /ABC/gi && $` eq "abcfoo", $message);
        ok(!/ABC/gi, $message);

        $message = "Scalar /g";
        pos = 0;
        ok( /abc/g && $' eq "fooabcbar", $message);
        ok( /abc/g && $' eq "bar", $message);

        $_ .= '';
        my @x = /abc/g;
        is(@x, 2, "/g reset after assignment");
    }

    {
        my $message = '/g, \G and pos';
        $_ = "abdc";
        pos $_ = 2;
        /\Gc/gc;
        is(pos $_, 2, $message);
        /\Gc/g;
        is(pos $_, undef, $message);
    }

    {
        my $message = '(?{ })';
        our $out = 1;
        'abc' =~ m'a(?{ $out = 2 })b';
        is($out, 2, $message);

        $out = 1;
        'abc' =~ m'a(?{ $out = 3 })c';
        is($out, 1, $message);
    }

    {
        $_ = 'foobar1 bar2 foobar3 barfoobar5 foobar6';
        my @out = /(?<!foo)bar./g;
        is("@out", 'bar2 barf', "Negative lookbehind");
    }

    {
        # GH #25081: an atomic group inside a lookbehind must restore the
        # lookbehind's end, not a value left in the reused state slot by
        # an earlier match. A fresh process gives a known earlier match.
        fresh_perl_is(<<'PROG', "match\n", {},
my $s = "ab";
$s =~ /(?<=a(?=b))b/;
print(($s =~ /(?<=(?>b))/) ? "match\n" : "no match\n");
PROG
            'GH #25081: atomic group in a lookbehind after an earlier match');
    }

    {
        # A lookbehind of 0 to 255 characters has 256 places to start from,
        # one more than the widths on either side of it.
        for my $case ([0, 254], [0, 255], [1, 255]) {
            my ($min, $max) = @$case;
            my $width = "{$min,$max}";

            ok("ab" =~ /(?<=a$width)b/, "(?<=a$width) near its end");
            ok("ab" !~ /(?<!a$width)b/, "(?<!a$width) near its end");

            # Only the first start position reaches the start of the string.
            my $longest = "a" x $max . "b";
            ok($longest =~ /(?<=^a$width)b/, "(?<=^a$width) at full width");
            ok($longest !~ /(?<!^a$width)b/, "(?<!^a$width) at full width");
        }
    }

    {
        my $message = "REG_INFTY tests";
        # Tests which depend on REG_INFTY

	#  Defaults assumed if this fails
	eval { require Config; };
        $::reg_infty   = $Config::Config{reg_infty} // ((1<<31)-1);
        $::reg_infty_m = $::reg_infty - 1;
        $::reg_infty_p = $::reg_infty + 1;
        $::reg_infty_m = $::reg_infty_m;   # Suppress warning.

        # As well as failing if the pattern matches do unexpected things, the
        # next three tests will fail if you should have picked up a lower-than-
        # default value for $reg_infty from Config.pm, but have not.
        SKIP: {
            skip "REG_INFTY too big to test ($::reg_infty)", 7
                if $::reg_infty > (1<<16);

            is(eval q{('aaa' =~ /(a{1,$::reg_infty_m})/)[0]}, 'aaa', $message);
            is($@, '', $message);
            is(eval q{('a' x $::reg_infty_m) =~ /a{$::reg_infty_m}/}, 1, $message);
            is($@, '', $message);
            isnt(q{('a' x ($::reg_infty_m - 1)) !~ /a{$::reg_infty_m}/}, 1, $message);
            is($@, '', $message);

            # It should be 'a' x 2147483647, but that exhausts memory on
            # reasonably sized modern machines
            like('a' x $::reg_infty_m, qr/a{1,}/,
                 "{1,} matches more times than REG_INFTY");
        }

        eval "'aaa' =~ /a{1,$::reg_infty}/";
        like($@, qr/^\QQuantifier in {,} bigger than/, $message);
        eval "'aaa' =~ /a{1,$::reg_infty_p}/";
        like($@, qr/^\QQuantifier in {,} bigger than/, $message);

    }

    {
        # Poke a couple more parse failures
        my $context = 'x' x 256;
        eval qq("${context}y" =~ /(?<=$context)y/);
        ok $@ =~ /^\QLookbehind longer than 255 not/, "Lookbehind limit";
    }

  SKIP:
    {   # Long Monsters

        my @trials = (125, 140, 250, 270, 300000, 30);

        skip('limited memory', @trials * 4) if $ENV{'PERL_SKIP_BIG_MEM_TESTS'};

        for my $l (@trials) { # Ordered to free memory
            my $a = 'a' x $l;
            # we do not use like() or unlike() here as the string
            # is very long and is not useful if the match fails,
            # the useful part
	    ok("ba$a=" =~ m/a$a=/, sprintf
                'Long monster: ("ba".("a" x %d)."=") =~ m/aa...a=/', $l);
            ok("b$a="  !~ m/a$a=/, sprintf
                'Long monster: ("b" .("a" x %d)."=") !~ m/aa...a=/', $l);
            ok("b$a="  =~ m/ba+=/, sprintf
                'Long monster: ("b" .("a" x %d)."=") =~ m/ba+=/', $l);
	    ok("ba$a=" =~ m/b(?:a|b)+=/, sprintf
                'Long monster: ("ba".("a" x %d)."=") =~ m/b(?:a|b)+=/', $l);
        }
    }

  SKIP:
    {   # 20000 nodes, each taking 3 words per string, and 1 per branch

        my %ans = ( 'ax13876y25677lbc' => 1,
                    'ax13876y25677mcb' => 0, # not b.
                    'ax13876y35677nbc' => 0, # Num too big
                    'ax13876y25677y21378obc' => 1,
                    'ax13876y25677y21378zbc' => 0,    # Not followed by [k-o]
                    'ax13876y25677y21378y21378kbc' => 1,
                    'ax13876y25677y21378y21378kcb' => 0, # Not b.
                    'ax13876y25677y21378y21378y21378kbc' => 0, # 5 runs
                  );

        skip('limited memory', 2 * scalar keys %ans) if $ENV{'PERL_SKIP_BIG_MEM_TESTS'};

        my $long_constant_len = join '|', 12120 .. 32645;
        my $long_var_len = join '|', 8120 .. 28645;

        for (keys %ans) {
	    my $message = "20000 nodes, const-len '$_'";
            ok !($ans{$_} xor /a(?=([yx]($long_constant_len)){2,4}[k-o]).*b./o), $message;

	    $message = "20000 nodes, var-len '$_'";
            ok !($ans{$_} xor /a(?=([yx]($long_var_len)){2,4}[k-o]).*b./o,), $message;
        }
    }

    {
        my $message = "Complicated backtracking";
        $_ = " a (bla()) and x(y b((l)u((e))) and b(l(e)e)e";
        my $expect = "(bla()) ((l)u((e))) (l(e)e)";

        our $c;
        sub matchit {
          m/
             (
               \(
               (?{ $c = 1 })    # Initialize
               (?:
                 (?(?{ $c == 0 })   # PREVIOUS iteration was OK, stop the loop
                   (?!
                   )        # Fail: will unwind one iteration back
                 )
                 (?:
                   [^()]+        # Match a big chunk
                   (?=
                     [()]
                   )        # Do not try to match subchunks
                 |
                   \(
                   (?{ ++$c })
                 |
                   \)
                   (?{ --$c })
                 )
               )+        # This may not match with different subblocks
             )
             (?(?{ $c != 0 })
               (?!
               )        # Fail
             )            # Otherwise the chunk 1 may succeed with $c>0
           /xg;
        }

        my @ans = ();
        my $res;
        push @ans, $res while $res = matchit;
        is("@ans", "1 1 1", $message);

        @ans = matchit;
        is("@ans", $expect, $message);

        $message = "Recursion with (??{ })";
        our $matched;
        $matched = qr/\((?:(?>[^()]+)|(??{$matched}))*\)/;

        @ans = my @ans1 = ();
        push (@ans, $res), push (@ans1, $&) while $res = m/$matched/g;

        is("@ans", "1 1 1", $message);
        is("@ans1", $expect, $message);

        @ans = m/$matched/g;
        is("@ans", $expect, $message);

    }

    {
        ok "abc" =~ /^(??{"a"})b/, '"abc" =~ /^(??{"a"})b/';
    }

    {
        my @ans = ('a/b' =~ m%(.*/)?(.*)%);    # Stack may be bad
        is("@ans", 'a/ b', "Stack may be bad");
    }

    {
        my $message = "Eval-group not allowed at runtime";
        my $code = '{$blah = 45}';
        our $blah = 12;
        eval { /(?$code)/ };
        ok($@ && $@ =~ /not allowed at runtime/ && $blah == 12, $message);

	$blah = 12;
	my $res = eval { "xx" =~ /(?$code)/o };
	{
	    no warnings 'uninitialized';
	    chomp $@; my $message = "$message '$@', '$res', '$blah'";
	    ok($@ && $@ =~ /not allowed at runtime/ && $blah == 12, $message);
	}

        $code = '=xx';
	$blah = 12;
	$res = eval { "xx" =~ /(?$code)/o };
	{
	    no warnings 'uninitialized';
	    my $message = "$message '$@', '$res', '$blah'";
	    ok(!$@ && $res, $message);
	}

        $code = '{$blah = 45}';
        $blah = 12;
        eval "/(?$code)/";
        is($blah, 45, $message);

        $blah = 12;
        /(?{$blah = 45})/;
        is($blah, 45, $message);
    }

    {
        my $message = "Pos checks";
        my $x = 'banana';
        $x =~ /.a/g;
        is(pos $x, 2, $message);

        $x =~ /.z/gc;
        is(pos $x, 2, $message);

        sub f {
            my $p = $_[0];
            return $p;
        }

        $x =~ /.a/g;
        is(f (pos $x), 4, $message);
    }

    {
        my $message = 'Checking $^R';
        our $x = $^R = 67;
        'foot' =~ /foo(?{$x = 12; 75})[t]/;
        is($^R, 75, $message);

        $x = $^R = 67;
        'foot' =~ /foo(?{$x = 12; 75})[xy]/;
        ok($^R eq '67' && $x eq '12', $message);

        $x = $^R = 67;
        'foot' =~ /foo(?{ $^R + 12 })((?{ $x = 12; $^R + 17 })[xy])?/;
        ok($^R eq '79' && $x eq '12', $message);
    }

    {
        is(qr/\b\v$/i,    '(?^i:\b\v$)', 'qr/\b\v$/i');
        is(qr/\b\v$/s,    '(?^s:\b\v$)', 'qr/\b\v$/s');
        is(qr/\b\v$/m,    '(?^m:\b\v$)', 'qr/\b\v$/m');
        is(qr/\b\v$/x,    '(?^x:\b\v$)', 'qr/\b\v$/x');
        is(qr/\b\v$/xism, '(?^msix:\b\v$)',  'qr/\b\v$/xism');
        is(qr/\b\v$/,     '(?^:\b\v$)', 'qr/\b\v$/');
    }

    {   # Test that charset modifier work, and are interpolated
        is(qr/\b\v$/, '(?^:\b\v$)', 'Verify no locale, no unicode_strings gives default modifier');
        is(qr/(?l:\b\v$)/, '(?^:(?l:\b\v$))', 'Verify infix l modifier compiles');
        is(qr/(?u:\b\v$)/, '(?^:(?u:\b\v$))', 'Verify infix u modifier compiles');
        is(qr/(?l)\b\v$/, '(?^:(?l)\b\v$)', 'Verify (?l) compiles');
        is(qr/(?u)\b\v$/, '(?^:(?u)\b\v$)', 'Verify (?u) compiles');

        my $dual = qr/\b\v$/;
        my $locale;

      SKIP: {
            skip 'Locales not available', 1 unless $has_locales;

            use locale;
            $locale = qr/\b\v$/;
            is($locale,    '(?^l:\b\v$)', 'Verify has l modifier when compiled under use locale');
            no locale;
        }

        use feature 'unicode_strings';
        my $unicode = qr/\b\v$/;
        is($unicode,    '(?^u:\b\v$)', 'Verify has u modifier when compiled under unicode_strings');
        is(qr/abc$dual/,    '(?^u:abc(?^:\b\v$))', 'Verify retains d meaning when interpolated under locale');

      SKIP: {
            skip 'Locales not available', 1 unless $has_locales;

            is(qr/abc$locale/,    '(?^u:abc(?^l:\b\v$))', 'Verify retains l when interpolated under unicode_strings');
        }

        no feature 'unicode_strings';
      SKIP: {
            skip 'Locales not available', 1 unless $has_locales;
            is(qr/abc$locale/,    '(?^:abc(?^l:\b\v$))', 'Verify retains l when interpolated outside locale and unicode strings');
        }

        is(qr/def$unicode/,    '(?^:def(?^u:\b\v$))', 'Verify retains u when interpolated outside locale and unicode strings');

      SKIP: {
            skip 'Locales not available', 2 unless $has_locales;

             use locale;
            is(qr/abc$dual/,    '(?^l:abc(?^:\b\v$))', 'Verify retains d meaning when interpolated under locale');
            is(qr/abc$unicode/,    '(?^l:abc(?^u:\b\v$))', 'Verify retains u when interpolated under locale');
        }
    }

    {
        my $message = "Look around";
        $_ = 'xabcx';
        foreach my $ans ('', 'c') {
            ok(/(?<=(?=a)..)((?=c)|.)/g, $message);
            is($1, $ans, $message);
        }
    }

    {
        my $message = "Empty clause";
        $_ = 'a';
        foreach my $ans ('', 'a', '') {
            ok(/^|a|$/g, $message);
            is($&, $ans, $message);
        }
    }

    {
        sub prefixify {
        my $message = "Prefixify";
            {
                my ($v, $a, $b, $res) = @_;
                ok($v =~ s/\Q$a\E/$b/, $message);
                is($v, $res, $message);
            }
        }

        prefixify ('/a/b/lib/arch', "/a/b/lib", 'X/lib', 'X/lib/arch');
        prefixify ('/a/b/man/arch', "/a/b/man", 'X/man', 'X/man/arch');
    }

    {
        $_ = 'var="foo"';
        /(\")/;
        ok $1 && /$1/, "Capture a quote";
    }

    {
        no warnings 'closure';
        my $message = '(?{ $var } refers to package vars';
        package aa;
        our $c = 2;
        $::c = 3;
        '' =~ /(?{ $c = 4 })/;
        main::is($c, 4, $message);
        main::is($::c, 3, $message);
    }

    {
        is(eval 'q(a:[b]:) =~ /[x[:foo:]]/', undef);
	like ($@, qr/POSIX class \[:[^:]+:\] unknown in regex/,
	      'POSIX class [: :] must have valid name');

        for my $d (qw [= .]) {
            is(eval "/[[${d}foo${d}]]/", undef);
	    like ($@, qr/\QPOSIX syntax [$d $d] is reserved for future extensions/,
		  "POSIX syntax [[$d $d]] is an error");
        }
    }

    {
        # test if failure of patterns returns empty list
        my $message = "Failed pattern returns empty list";
        $_ = 'aaa';
        @_ = /bbb/;
        is("@_", "", $message);

        @_ = /bbb/g;
        is("@_", "", $message);

        @_ = /(bbb)/;
        is("@_", "", $message);

        @_ = /(bbb)/g;
        is("@_", "", $message);
    }
    {
        my $message = 'ACCEPT and CLOSE - ';
        $_ = "aced";
        #12           3  4  5
        /((a?(*ACCEPT)())())()/
            or die "Failed to match";
        is($1,"a",$message . "buffer 1 is defined with expected value");
        is($2,"a",$message . "buffer 2 is defined with expected value");
        ok(!defined($3),$message . "buffer 3 is not defined");
        ok(!defined($4),$message . "buffer 4 is not defined");
        ok(!defined($5),$message . "buffer 5 is not defined");
        ok(!defined($6),$message . "buffer 6 is not defined");
        $message= 'NO ACCEPT and CLOSE - ';
        /((a?())())()/
            or die "Failed to match";
        is($1,"a",$message . "buffer 1 is defined with expected value");
        is($2,"a",$message . "buffer 2 is defined with expected value");
        is($3,"", $message . "buffer 3 is defined with expected value");
        is($4,"", $message . "buffer 4 is defined with expected value");
        is($5,"",$message . "buffer 5 is defined with expected value");
        ok(!defined($6),$message . "buffer 6 is not defined");
        #12           3  4  5
        $message = 'ACCEPT and CLOSE - ';
        /((a?(*ACCEPT)(c))(e))(d)/
            or die "Failed to match";
        is($1,"a",$message . "buffer 1 is defined with expected value");
        is($2,"a",$message . "buffer 2 is defined with expected value");
        ok(!defined($3),$message . "buffer 3 is not defined");
        ok(!defined($4),$message . "buffer 4 is not defined");
        ok(!defined($5),$message . "buffer 5 is not defined");
        ok(!defined($6),$message . "buffer 6 is not defined");
        $message= 'NO ACCEPT and CLOSE - ';
        /((a?(c))(e))(d)/
            or die "Failed to match";
        is($1,"ace", $message . "buffer 1 is defined with expected value");
        is($2,"ac", $message . "buffer 2 is defined with expected value");
        is($3,"c", $message . "buffer 3 is defined with expected value");
        is($4,"e", $message . "buffer 4 is defined with expected value");
        is($5,"d", $message . "buffer 5 is defined with expected value");
        ok(!defined($6),$message . "buffer 6 is not defined");
    }
    {
        my $message = '@- and @+ and @{^CAPTURE} tests';

        $_= "ace";
        /c(?=.$)/;
        is($#{^CAPTURE}, -1, $message);
        is($#+, 0, $message);
        is($#-, 0, $message);
        is($+ [0], 2, $message);
        is($- [0], 1, $message);
        ok(!defined $+ [1] && !defined $- [1] &&
           !defined $+ [2] && !defined $- [2], $message);

        /a(c)(e)/;
        is($#{^CAPTURE}, 1, $message); # one less than $#-
        is($#+, 2, $message);
        is($#-, 2, $message);
        is($+ [0], 3, $message);
        is($- [0], 0, $message);
        is(${^CAPTURE}[0], "c", $message);
        is($+ [1], 2, $message);
        is($- [1], 1, $message);
        is(${^CAPTURE}[1], "e", $message);
        is($+ [2], 3, $message);
        is($- [2], 2, $message);
        ok(!defined $+ [3] && !defined $- [3] &&
           !defined ${^CAPTURE}[2] && !defined ${^CAPTURE}[3] &&
           !defined $+ [4] && !defined $- [4], $message);

        # Exists has a special check for @-/@+ - bug 45147
        ok(exists $-[0], $message);
        ok(exists $+[0], $message);
        ok(exists ${^CAPTURE}[0], $message);
        ok(exists ${^CAPTURE}[1], $message);
        ok(exists $-[2], $message);
        ok(exists $+[2], $message);
        ok(!exists ${^CAPTURE}[2], $message);
        ok(!exists $-[3], $message);
        ok(!exists $+[3], $message);
        ok(exists ${^CAPTURE}[-1], $message);
        ok(exists ${^CAPTURE}[-2], $message);
        ok(exists $-[-1], $message);
        ok(exists $+[-1], $message);
        ok(exists $-[-3], $message);
        ok(exists $+[-3], $message);
        ok(!exists $-[-4], $message);
        ok(!exists $+[-4], $message);
        ok(!exists ${^CAPTURE}[-3], $message);


        /.(c)(b)?(e)/;
        is($#{^CAPTURE}, 2, $message); # one less than $#-
        is($#+, 3, $message);
        is($#-, 3, $message);
        is(${^CAPTURE}[0], "c", $message);
        is(${^CAPTURE}[2], "e", $message . "[$1 $3]");
        is($+ [1], 2, $message);
        is($- [1], 1, $message);
        is($+ [3], 3, $message);
        is($- [3], 2, $message);
        ok(!defined $+ [2] && !defined $- [2] &&
           !defined $+ [4] && !defined $- [4] &&
           !defined ${^CAPTURE}[1], $message);

        /.(c)/;
        is($#{^CAPTURE}, 0, $message); # one less than $#-
        is($#+, 1, $message);
        is($#-, 1, $message);
        is(${^CAPTURE}[0], "c", $message);
        is($+ [0], 2, $message);
        is($- [0], 0, $message);
        is($+ [1], 2, $message);
        is($- [1], 1, $message);
        ok(!defined $+ [2] && !defined $- [2] &&
           !defined $+ [3] && !defined $- [3] &&
           !defined ${^CAPTURE}[1], $message);

        /.(c)(ba*)?/;
        is($#{^CAPTURE}, 0, $message); # one less than $#-
        is($#+, 2, $message);
        is($#-, 1, $message);

        # Check that values don't stick
        "     "=~/()()()(.)(..)/;
        my($m,$p,$q) = (\$-[5], \$+[5], \${^CAPTURE}[4]);
        () = "$$_" for $m, $p, $q; # FETCH (or eqv.)
        " " =~ /()/;
        is $$m, undef, 'values do not stick to @- elements';
        is $$p, undef, 'values do not stick to @+ elements';
        is $$q, undef, 'values do not stick to @{^CAPTURE} elements';
    }

    foreach ('$+[0] = 13', '$-[0] = 13', '@+ = (7, 6, 5)',
             '${^CAPTURE}[0] = 13',
	     '@- = qw (foo bar)', '$^N = 42') {
	is(eval $_, undef);
        like($@, qr/^Modification of a read-only value attempted/,
	     '$^N, @- and @+ are read-only');
    }

    {
        my $message = '\G testing';
        $_ = 'aaa';
        pos = 1;
        my @a = /\Ga/g;
        is("@a", "a a", $message);

        my $str = 'abcde';
        pos $str = 2;
        unlike($str, qr/^\G/, $message);
        unlike($str, qr/^.\G/, $message);
        like($str, qr/^..\G/, $message);
        unlike($str, qr/^...\G/, $message);
        ok($str =~ /\G../ && $& eq 'cd', $message);
        ok($str =~ /.\G./ && $& eq 'bc', $message);

    }

    {
        my $message = '\G and intuit and anchoring';
	$_ = "abcdef";
	pos = 0;
	ok($_ =~ /\Gabc/, $message);
	ok($_ =~ /^\Gabc/, $message);

	pos = 3;
	ok($_ =~ /\Gdef/, $message);
	pos = 3;
	ok($_ =~ /\Gdef$/, $message);
	pos = 3;
	ok($_ =~ /abc\Gdef$/, $message);
	pos = 3;
	ok($_ =~ /^abc\Gdef$/, $message);
	pos = 3;
	ok($_ =~ /c\Gd/, $message);
	pos = 3;
	ok($_ =~ /..\GX?def/, $message);
    }


    {
        my $message = 'pos inside (?{ })';
        my $str = 'abcde';
        our ($foo, $bar);
        like($str, qr/b(?{$foo = $_; $bar = pos})c/, $message);
        is($foo, $str, $message);
        is($bar, 2, $message);
        is(pos $str, undef, $message);

        undef $foo;
        undef $bar;
        pos $str = undef;
        ok($str =~ /b(?{$foo = $_; $bar = pos})c/g, $message);
        is($foo, $str, $message);
        is($bar, 2, $message);
        is(pos $str, 3, $message);

        $_ = $str;
        undef $foo;
        undef $bar;
        like($_, qr/b(?{$foo = $_; $bar = pos})c/, $message);
        is($foo, $str, $message);
        is($bar, 2, $message);

        undef $foo;
        undef $bar;
        ok(/b(?{$foo = $_; $bar = pos})c/g, $message);
        is($foo, $str, $message);
        is($bar, 2, $message);
        is(pos, 3, $message);

        undef $foo;
        undef $bar;
        pos = undef;
        1 while /b(?{$foo = $_; $bar = pos})c/g;
        is($foo, $str, $message);
        is($bar, 2, $message);
        is(pos, undef, $message);

        undef $foo;
        undef $bar;
        $_ = 'abcde|abcde';
        ok(s/b(?{$foo = $_; $bar = pos})c/x/g, $message);
        is($foo, 'abcde|abcde', $message);
        is($bar, 8, $message);
        is($_, 'axde|axde', $message);

        # List context:
        $_ = 'abcde|abcde';
        our @res;
        () = /([ace]).(?{push @res, $1,$2})([ce])(?{push @res, $1,$2})/g;
        @res = map {defined $_ ? "'$_'" : 'undef'} @res;
        is("@res", "'a' undef 'a' 'c' 'e' undef 'a' undef 'a' 'c'", $message);

        @res = ();
        () = /([ace]).(?{push @res, $`,$&,$'})([ce])(?{push @res, $`,$&,$'})/g;
        @res = map {defined $_ ? "'$_'" : 'undef'} @res;
        is("@res", "'' 'ab' 'cde|abcde' " .
                     "'' 'abc' 'de|abcde' " .
                     "'abcd' 'e|' 'abcde' " .
                     "'abcde|' 'ab' 'cde' " .
                     "'abcde|' 'abc' 'de'", $message);
    }

    {
        my $message = '\G anchor checks';
        my $foo = 'aabbccddeeffgg';
        pos ($foo) = 1;

	ok($foo =~ /.\G(..)/g, $message);
	is($1, 'ab', $message);

	pos ($foo) += 1;
	ok($foo =~ /.\G(..)/g, $message);
	is($1, 'cc', $message);

	pos ($foo) += 1;
	ok($foo =~ /.\G(..)/g, $message);
	is($1, 'de', $message);

	ok($foo =~ /\Gef/g, $message);

        undef pos $foo;
        ok($foo =~ /\G(..)/g, $message);
        is($1, 'aa', $message);

        ok($foo =~ /\G(..)/g, $message);
        is($1, 'bb', $message);

        pos ($foo) = 5;
        ok($foo =~ /\G(..)/g, $message);
        is($1, 'cd', $message);
    }

    {
        my $message = 'basic \G floating checks';
        my $foo = 'aabbccddeeffgg';
        pos ($foo) = 1;

	ok($foo =~ /a+\G(..)/g, "$message: a+\\G");
	is($1, 'ab', "$message: ab");

	pos ($foo) += 1;
	ok($foo =~ /b+\G(..)/g, "$message: b+\\G");
	is($1, 'cc', "$message: cc");

	pos ($foo) += 1;
	ok($foo =~ /d+\G(..)/g, "$message: d+\\G");
	is($1, 'de', "$message: de");

	ok($foo =~ /\Gef/g, "$message: \\Gef");

        pos ($foo) = 1;

	ok($foo =~ /(?=a+\G)(..)/g, "$message: (?a+\\G)");
	is($1, 'aa', "$message: aa");

        pos ($foo) = 2;

	ok($foo =~ /a(?=a+\G)(..)/g, "$message: a(?=a+\\G)");
	is($1, 'ab', "$message: ab");

    }

    {
        $_ = '123x123';
        my @res = /(\d*|x)/g;
        local $" = '|';
        is("@res", "123||x|123|", "0 match in alternation");
    }

    {
        my $message = "Match against temporaries (created via pp_helem())" .
                         " is safe";
        ok({foo => "bar\n" . $^X} -> {foo} =~ /^(.*)\n/g, $message);
        is($1, "bar", $message);
    }

    {
        my $message = 'package $i inside (?{ }), ' .
                         'saved substrings and changing $_';
        our @a = qw [foo bar];
        our @b = ();
        s/(\w)(?{push @b, $1})/,$1,/g for @a;
        is("@b", "f o o b a r", $message);
        is("@a", ",f,,o,,o, ,b,,a,,r,", $message);

        $message = 'lexical $i inside (?{ }), ' .
                         'saved substrings and changing $_';
        no warnings 'closure';
        my @c = qw [foo bar];
        my @d = ();
        s/(\w)(?{push @d, $1})/,$1,/g for @c;
        is("@d", "f o o b a r", $message);
        is("@c", ",f,,o,,o, ,b,,a,,r,", $message);
    }

    {
        my $message = 'Brackets';
        our $brackets;
        $brackets = qr {
            {  (?> [^{}]+ | (??{ $brackets }) )* }
        }x;

        ok("{{}" =~ $brackets, $message);
        is($&, "{}", $message);
        ok("something { long { and } hairy" =~ $brackets, $message);
        is($&, "{ and }", $message);
        ok("something { long { and } hairy" =~ m/((??{ $brackets }))/, $message);
        is($&, "{ and }", $message);
    }

    {
        $_ = "a-a\nxbb";
        pos = 1;
        ok(!m/^-.*bb/mg, '$_ = "a-a\nxbb"; m/^-.*bb/mg');
    }

    {
        my $message = '\G anchor checks';
        my $text = "aaXbXcc";
        pos ($text) = 0;
        ok($text !~ /\GXb*X/g, $message);
    }

    {
        $_ = "xA\n" x 500;
        unlike($_, qr/^\s*A/m, '$_ = "xA\n" x 500; /^\s*A/m"');

        my $text = "abc dbf";
        my @res = ($text =~ /.*?(b).*?\b/g);
        is("@res", "b b", '\b is not special');
    }

    {
        my $message = '\S, [\S], \s, [\s]';
        my @a = map chr, 0 .. 255;
        my @b = grep m/\S/, @a;
        my @c = grep m/[^\s]/, @a;
        is("@b", "@c", $message);

        @b = grep /\S/, @a;
        @c = grep /[\S]/, @a;
        is("@b", "@c", $message);

        @b = grep /\s/, @a;
        @c = grep /[^\S]/, @a;
        is("@b", "@c", $message);

        @b = grep /\s/, @a;
        @c = grep /[\s]/, @a;
        is("@b", "@c", $message);

        # Test an inverted posix class with a char also in the class.
        my $nbsp = chr utf8::unicode_to_native(0xA0);
        my $non_s = chr utf8::unicode_to_native(0xA1);
        my $pat_string = "[^\\S ]";
        unlike(" ", qr/$pat_string/, "Verify ' ' !~ /$pat_string/");
        like("\t", qr/$pat_string/, "Verify '\\t =~ /$pat_string/");
        unlike($nbsp, qr/$pat_string/, "Verify non-utf8-NBSP !~ /$pat_string/");
        utf8::upgrade($nbsp);
        like($nbsp, qr/$pat_string/, "Verify utf8-NBSP =~ /$pat_string/");
        unlike($non_s, qr/$pat_string/, "Verify non-utf8-inverted-bang !~ /$pat_string/");
        utf8::upgrade($non_s);
        unlike($non_s, qr/$pat_string/, "Verify utf8-inverted-bang !~ /$pat_string/");
    }
    {
        my $message = '\D, [\D], \d, [\d]';
        my @a = map chr, 0 .. 255;
        my @b = grep /\D/, @a;
        my @c = grep /[^\d]/, @a;
        is("@b", "@c", $message);

        @b = grep /\D/, @a;
        @c = grep /[\D]/, @a;
        is("@b", "@c", $message);

        @b = grep /\d/, @a;
        @c = grep /[^\D]/, @a;
        is("@b", "@c", $message);

        @b = grep /\d/, @a;
        @c = grep /[\d]/, @a;
        is("@b", "@c", $message);
    }
    {
        my $message = '\W, [\W], \w, [\w]';
        my @a = map chr, 0 .. 255;
        my @b = grep /\W/, @a;
        my @c = grep /[^\w]/, @a;
        is("@b", "@c", $message);

        @b = grep /\W/, @a;
        @c = grep /[\W]/, @a;
        is("@b", "@c", $message);

        @b = grep /\w/, @a;
        @c = grep /[^\W]/, @a;
        is("@b", "@c", $message);

        @b = grep /\w/, @a;
        @c = grep /[\w]/, @a;
        is("@b", "@c", $message);
    }

    {
        # see if backtracking optimization works correctly
        my $message = 'Backtrack optimization';
        like("\n\n", qr/\n   $ \n/x, $message);
        like("\n\n", qr/\n*  $ \n/x, $message);
        like("\n\n", qr/\n+  $ \n/x, $message);
        like("\n\n", qr/\n?  $ \n/x, $message);
        like("\n\n", qr/\n*? $ \n/x, $message);
        like("\n\n", qr/\n+? $ \n/x, $message);
        like("\n\n", qr/\n?? $ \n/x, $message);
        unlike("\n\n", qr/\n*+ $ \n/x, $message);
        unlike("\n\n", qr/\n++ $ \n/x, $message);
        like("\n\n", qr/\n?+ $ \n/x, $message);
    }

    {
        package S;
        use overload '""' => sub {'Object S'};
        sub new {bless []}

        my $message  = "Ref stringification";
      ::ok(do { \my $v} =~ /^SCALAR/,   "Scalar ref stringification") or diag($message);
      ::ok(do {\\my $v} =~ /^REF/,      "Ref ref stringification") or diag($message);
      ::ok([]           =~ /^ARRAY/,    "Array ref stringification") or diag($message);
      ::ok({}           =~ /^HASH/,     "Hash ref stringification") or diag($message);
      ::ok('S' -> new   =~ /^Object S/, "Object stringification") or diag($message);
    }

    {
        my $message = "Test result of match used as match";
        ok('a1b' =~ ('xyz' =~ /y/), $message);
        is($`, 'a', $message);
        ok('a1b' =~ ('xyz' =~ /t/), $message);
        is($`, 'a', $message);
    }

    {
        my $message = '"1" is not \s';
        warning_is(sub {unlike("1\n" x 102, qr/^\s*\n/m, $message)},
		   undef, "$message (did not warn)");
    }

    {
        my $message = '\s, [[:space:]] and [[:blank:]]';
        my %space = (spc   => " ",
                     tab   => "\t",
                     cr    => "\r",
                     lf    => "\n",
                     ff    => "\f",
        # There's no \v but the vertical tabulator seems miraculously
        # be 11 both in ASCII and EBCDIC.
                     vt    => chr(11),
                     false => "space");

        my @space0 = sort grep {$space {$_} =~ /\s/         } keys %space;
        my @space1 = sort grep {$space {$_} =~ /[[:space:]]/} keys %space;
        my @space2 = sort grep {$space {$_} =~ /[[:blank:]]/} keys %space;

        is("@space0", "cr ff lf spc tab vt", $message);
        is("@space1", "cr ff lf spc tab vt", $message);
        is("@space2", "spc tab", $message);
    }

    {
        my $n= 50;
        # this must be a high number and go from 0 to N, as the bug we are looking for doesn't
        # seem to be predictable. Slight changes to the test make it fail earlier or later.
        foreach my $i (0 .. $n)
        {
            my $str= "\n" x $i;
            ok $str=~/.*\z/, "implicit MBOL check string disable does not break things length=$i";
        }
    }
    {
        # we are actually testing that we dont die when executing these patterns
        use utf8;
        my $e = "Böck";
        ok(utf8::is_utf8($e),"got a unicode string - rt75680");

        ok($e !~ m/.*?[x]$/, "unicode string against /.*?[x]\$/ - rt75680");
        ok($e !~ m/.*?\p{Space}$/i, "unicode string against /.*?\\p{space}\$/i - rt75680");
        ok($e !~ m/.*?[xyz]$/, "unicode string against /.*?[xyz]\$/ - rt75680");
        ok($e !~ m/(.*?)[,\p{isSpace}]+((?:\p{isAlpha}[\p{isSpace}\.]{1,2})+)\p{isSpace}*$/, "unicode string against big pattern - rt75680");
    }
    {
        # we are actually testing that we dont die when executing these patterns
        my $e = "B" . uni_to_native("\x{f6}") . "ck";
        ok(!utf8::is_utf8($e), "got a latin string - rt75680");

        ok($e !~ m/.*?[x]$/, "latin string against /.*?[x]\$/ - rt75680");
        ok($e !~ m/.*?\p{Space}$/i, "latin string against /.*?\\p{space}\$/i - rt75680");
        ok($e !~ m/.*?[xyz]$/,"latin string against /.*?[xyz]\$/ - rt75680");
        ok($e !~ m/(.*?)[,\p{isSpace}]+((?:\p{isAlpha}[\p{isSpace}\.]{1,2})+)\p{isSpace}*$/,"latin string against big pattern - rt75680");
    }

    {
        #
        # Tests for bug 77414.
        #

        my $message = '\p property after empty * match';
        {
            like("1", qr/\s*\pN/, $message);
            like("-", qr/\s*\p{Dash}/, $message);
            like(" ", qr/\w*\p{Blank}/, $message);
        }

        like("1", qr/\s*\pN+/, $message);
        like("-", qr/\s*\p{Dash}{1}/, $message);
        like(" ", qr/\w*\p{Blank}{1,4}/, $message);

    }

    {   # Some constructs with Latin1 characters cause a utf8 string not
        # to match itself in non-utf8
        my $c = uni_to_native("\xc0");
        my $pattern = my $utf8_pattern = qr/(($c)+,?)/;
        utf8::upgrade($utf8_pattern);
        ok $c =~ $pattern, "\\xc0 =~ $pattern; Neither pattern nor target utf8";
        ok $c =~ /$pattern/i, "\\xc0 =~ /$pattern/i; Neither pattern nor target utf8";
        ok $c =~ $utf8_pattern, "\\xc0 =~ $pattern; pattern utf8, target not";
        ok $c =~ /$utf8_pattern/i, "\\xc0 =~ /$pattern/i; pattern utf8, target not";
        utf8::upgrade($c);
        ok $c =~ $pattern, "\\xc0 =~ $pattern; target utf8, pattern not";
        ok $c =~ /$pattern/i, "\\xc0 =~ /$pattern/i; target utf8, pattern not";
        ok $c =~ $utf8_pattern, "\\xc0 =~ $pattern; Both target and pattern utf8";
        ok $c =~ /$utf8_pattern/i, "\\xc0 =~ /$pattern/i; Both target and pattern utf8";
    }

    {   # Make sure can override the formatting
        use feature 'unicode_strings';
        ok uni_to_native("\xc0") =~ /\w/, 'Under unicode_strings: "\xc0" =~ /\w/';
        ok uni_to_native("\xc0") !~ /(?d:\w)/, 'Under unicode_strings: "\xc0" !~ /(?d:\w)/';
    }

    {
        my $str= "\x{100}";
        chop $str;
        my $qr= qr/$str/;
        is("$qr", "(?^:)", "Empty pattern qr// stringifies to (?^:) with unicode flag enabled - Bug #80212");
        $str= "";
        $qr= qr/$str/;
        is("$qr", "(?^:)", "Empty pattern qr// stringifies to (?^:) with unicode flag disabled - Bug #80212");

    }

    {
        "A" =~ /(((?:A))?)+/;
        my $first = $2;

        "A" =~ /(((A))?)+/;
        my $second = $2;

        is($first, $second,
           "GH #8267: zero repetitions clear nested captures consistently");
    }

    {
	# RT #3516: \G in a m//g expression causes problems
	my $count = 0;
	while ("abc" =~ m/(\G[ac])?/g) {
	    last if $count++ > 10;
	}
	ok($count < 10, 'RT #3516 A');

	$count = 0;
	while ("abc" =~ m/(\G|.)[ac]/g) {
	    last if $count++ > 10;
	}
	ok($count < 10, 'RT #3516 B');

	$count = 0;
	while ("abc" =~ m/(\G?[ac])?/g) {
	    last if $count++ > 10;
	}
	ok($count < 10, 'RT #3516 C');
    }
    {
        # RT #84294: Is this a bug in the simple Perl regex?
        #          : Nested buffers and (?{...}) dont play nicely on partial matches
        our @got= ();
        ok("ab" =~ /((\w+)(?{ push @got, $2 })){2}/,"RT #84294: Pattern should match");
        my $want= "'ab', 'a', 'b'";
        my $got= join(", ", map { defined($_) ? "'$_'" : "undef" } @got);
        is($got,$want,'RT #84294: check that "ab" =~ /((\w+)(?{ push @got, $2 })){2}/ leaves @got in the correct state');
    }

    {
        # Suppress warnings, as the non-unicode one comes out even if turn off
        # warnings here (because the execution is done in another scope).
        local $SIG{__WARN__} = sub {};
        my $str = "\x{110000}";

        unlike($str, qr/\p{ASCII_Hex_Digit=True}/, "Non-Unicode doesn't match \\p{AHEX=True}");
        like($str, qr/\p{ASCII_Hex_Digit=False}/, "Non-Unicode matches \\p{AHEX=False}");
        like($str, qr/\P{ASCII_Hex_Digit=True}/, "Non-Unicode matches \\P{AHEX=True}");
        unlike($str, qr/\P{ASCII_Hex_Digit=False}/, "Non-Unicode matches \\P{AHEX=FALSE}");
    }

    {
        # Test that IDstart works, but because the author (khw) knows
        # regexes much better than the rest of the core, it is being done here
        # in the context of a regex which relies on buffer names beginng with
        # IDStarts.
        use utf8;
        my $str = "abc";
        like($str, qr/(?<a>abc)/, "'a' is legal IDStart");
        like($str, qr/(?<_>abc)/, "'_' is legal IDStart");
        like($str, qr/(?<ß>abc)/, "U+00DF is legal IDStart");
        like($str, qr/(?<ℕ>abc)/, "U+2115' is legal IDStart");

        # This test works on Unicode 6.0 in which U+2118 and U+212E are legal
        # IDStarts there, but are not Word characters, and therefore Perl
        # doesn't allow them to be IDStarts.  But there is no guarantee that
        # Unicode won't change things around in the future so that at some
        # future Unicode revision these tests would need to be revised.
        foreach my $char ("%", "×", chr(0x2118), chr(0x212E)) {
            my $prog = <<"EOP";
use utf8;;
"abc" =~ qr/(?<$char>abc)/;
EOP
            utf8::encode($prog);
            fresh_perl_like($prog, qr!Group name must start with a non-digit word character!, {},
                        sprintf("'U+%04X not legal IDFirst'", ord($char)));
        }

        foreach my $char (chr(0x2115), chr(0x24B7)) {
            my $prog = <<"EOP";
use utf8;;
no warnings 'utf8';
print 0 + "abc" =~ qr/(?<a${char}b>abc)/;
EOP
            utf8::encode($prog);
            if ($char =~ /\p{XID_Continue}/) {
                fresh_perl_is($prog, 1,
                                {},
                                sprintf("U+%04X is legal IDCont",
                                        ord($char)));
            }
            else {
                my $code_point = sprintf "%04X", ord $char;
                fresh_perl_like($prog,
                                qr/\\x\{$code_point} is a \\w char that isn't valid in a name; marked by <-- HERE after /,
                                {},
                                $code_point);
            }
        }
    }

    { # [perl #101710]
        my $pat = "b";
        utf8::upgrade($pat);
        like("\xffb", qr/$pat/i, "/i: utf8 pattern, non-utf8 string, latin1-char preceding matching char in string");
    }

    { # Crash with @a =~ // warning
	local $SIG{__WARN__} = sub {
             pass 'no crash for @a =~ // warning'
        };
	eval ' sub { my @a =~ // } ';
    }

    { # Concat overloading and qr// thingies
	my @refs;
	my $qr = qr//;
        package Cat {
            require overload;
            overload->import(
		'""' => sub { ${$_[0]} },
		'.' => sub {
		    push @refs, ref $_[1] if ref $_[1];
		    bless $_[2] ? \"$_[1]${$_[0]}" : \"${$_[0]}$_[1]"
		}
            );
	}
	my $s = "foo";
	my $o = bless \$s, Cat::;
	/$o$qr/;
	is "@refs", "Regexp", '/$o$qr/ passes qr ref to cat overload meth';
    }

    {
        my $count=0;
        my $str="\n";
        $count++ while $str=~/.*/g;
        is $count, 2, 'test that ANCH_MBOL works properly. We should get 2 from $count++ while "\n"=~/.*/g';
        my $class_count= 0;
        $class_count++ while $str=~/[^\n]*/g;
        is $class_count, $count, 'while "\n"=~/.*/g and while "\n"=~/[^\n]*/g should behave the same';
        my $anch_count= 0;
        $anch_count++ while $str=~/^.*/mg;
        is $anch_count, 1, 'while "\n"=~/^.*/mg should match only once';
    }

    { # [perl #111174]
        use re '/u';
        my $A_grave = uni_to_native("\xc0");
        like uni_to_native("\xe0"), qr/(?i:$A_grave)/, "(?i: shouldn't lose the passed in /u";
        use re '/a';
        unlike "\x{100}", qr/(?i:\w)/, "(?i: shouldn't lose the passed in /a";
        use re '/aa';
        unlike 'k', qr/(?i:\N{KELVIN SIGN})/, "(?i: shouldn't lose the passed in /aa";
        unlike 'k', qr'(?i:\N{KELVIN SIGN})', "(?i: shouldn't lose the passed in /aa";
    }

    {
	# the test for whether the pattern should be re-compiled should
	# consider the UTF8ness of the previous and current pattern
	# string, as well as the physical bytes of the pattern string

	for my $s (byte_utf8a_to_utf8n("\xc4\x80"), "\x{100}") {
	    ok($s =~ /^$s$/, "re-compile check is UTF8-aware");
	}
    }

    #  #113682 more overloading and qr//
    # when doing /foo$overloaded/, if $overloaded returns
    # a qr/(?{})/ via qr or "" overloading, then 'use re 'eval'
    # shouldn't be required. Via '.', it still is.
    {
        package Qr0;
	use overload 'qr' => sub { qr/(??{50})/ };

        package Qr1;
	use overload '""' => sub { qr/(??{51})/ };

        package Qr2;
	use overload '.'  => sub { $_[1] . qr/(??{52})/ };

        package Qr3;
	use overload '""' => sub { qr/(??{7})/ },
		     '.'  => sub { $_[1] . qr/(??{53})/ };

        package Qr_indirect;
	use overload '""'  => sub { $_[0][0] };

	package main;

	for my $i (0..3) {
	    my $o = bless [], "Qr$i";
	    if ((0,0,1,1)[$i]) {
		eval { "A5$i" =~ /^A$o$/ };
		like($@, qr/Eval-group not allowed/, "Qr$i");
		eval { "5$i" =~ /$o/ };
		like($@, ($i == 3 ? qr/^$/ : qr/no method found,/),
			"Qr$i bare");
		{
		    use re 'eval';
		    ok("A5$i" =~ /^A$o$/, "Qr$i - with use re eval");
		    eval { "5$i" =~ /$o/ };
		    like($@, ($i == 3 ? qr/^$/ : qr/no method found,/),
			    "Qr$i bare - with use re eval");
		}
	    }
	    else {
		ok("A5$i" =~ /^A$o$/, "Qr$i");
		ok("5$i" =~ /$o/, "Qr$i bare");
	    }
	}

	my $o = bless [ bless [], "Qr1" ], 'Qr_indirect';
	ok("A51" =~ /^A$o/, "Qr_indirect");
	ok("51" =~ /$o/, "Qr_indirect bare");
    }

    {   # Various flags weren't being set when a [] is optimized into an
        # EXACTish node
        ok("\x{017F}\x{017F}" =~ qr/^[$sharp_s]?$/i, "[] to EXACTish optimization");
    }

    {
        my $repeat = qr/\A($sharp_s){2}\z/id;
        my $subject = 'ssss';
        unlike($subject, $repeat, 'GH #25127: /d byte subject does not fold sharp s to ss');
        utf8::upgrade($subject);
        my ($capture) = $subject =~ $repeat;
        is($capture, 'ss', 'GH #25127: capture the complete sharp-s fold under /d');

        my $long_s = "\x{17F}";
        ($capture) = ($long_s x 4) =~ /\A($sharp_s){2}\z/iaa;
        is($capture, $long_s x 2, 'GH #25127: capture the complete sharp-s fold under /aa');

        my $mixed = "${sharp_s}xssx";
        utf8::upgrade($mixed);
        ($capture) = $mixed =~ /\A((?:$sharp_s){1}x){2}\z/id;
        is($capture, 'ssx', 'GH #25127: folding in a nested repeat can widen the outer repeat');

        (undef, $capture) = $mixed =~ /\A(?(DEFINE)(?<sharp>$sharp_s))((?&sharp)x){2}\z/id;
        is($capture, 'ssx', 'GH #25127: folding in a subpattern call can widen the repeat');

        my $alternatives = "startfoo${sharp_s}barss";
        utf8::upgrade($alternatives);
        ($capture) = $alternatives =~ /(?:start(
            (?-i:foo)(?=.)$sharp_s | (?-i:bar)(?=.)$sharp_s
        ){2}|stop)\z/idx;
        is($capture, 'barss', 'GH #25127: folding in a trie branch can widen the repeat');

        ($capture) = ('foo' . $long_s x 4) =~ /(?:foo($sharp_s){2}|bar)\z/iaa;
        is($capture, $long_s x 2, 'GH #25127: restudy preserves the /aa fold width');

        ($capture) = "\x{100}\x{100}" =~ /\A(\x{100})+?\z/;
        is($capture, "\x{100}", 'a lazy repeat captures one multibyte character');

        SKIP: {
            skip 'No UTF-8 locale', 1 unless defined $utf8_locale;
            skip "Can't test in miniperl", 1 if is_miniperl();
            fresh_perl_is(<<~"PROG", 'ss', {}, 'GH #25127: capture the complete sharp-s fold under /l');
                use POSIX;
                POSIX::setlocale(LC_CTYPE, '$utf8_locale');
                my \$sharp_s = chr utf8::unicode_to_native(0xDF);
                print \$1 if 'ssss' =~ /\\A(\$sharp_s){2}\\z/il;
                PROG
        }
    }

    {
        # A sharp s whose fold is decided at match time can match two
        # characters.  A lookbehind has to go back far enough for both, and
        # a search that ends in \G has to start early enough.
        my $long_s = "\x{17F}";
        my @cases = (
            # modifiers, the two characters that sharp s can match
            [ 'id',  'ss' ],
            [ 'iaa', $long_s x 2 ],
        );

        for my $case (@cases) {
            my ($mods, $pair) = @$case;
            my $subject = "-${pair}a";
            utf8::upgrade($subject);

            for my $behind ($sharp_s, "[$sharp_s]", "(?:$sharp_s|b)",
                            "-$sharp_s")
            {
                (my $name = $behind) =~ s/$sharp_s/<sharp s>/g;
                like($subject, qr/(?$mods)(?<=$behind)a/,
                     "/$mods lookbehind $name goes back over both characters");
                unlike($subject, qr/(?$mods)(?<!$behind)a/,
                       "/$mods negative lookbehind $name does the same");
            }

            my $double = $pair x 2 . 'a';
            utf8::upgrade($double);
            like($double, qr/(?$mods)(?<=\A$sharp_s$sharp_s)a/,
                 "/$mods lookbehind allows for each sharp s");

            pos($subject) = 3;
            ok($subject =~ /(?$mods)$sharp_s\Ga/g && $-[0] == 1,
               "/$mods search before \\G starts early enough");

            my $single = "-${sharp_s}a";
            like($single, qr/(?$mods)(?<=-$sharp_s)a/,
                 "/$mods lookbehind still matches one sharp s");
        }

        my $bytes = 'ssa';
        unlike($bytes, qr/(?id)(?<=$sharp_s)a/,
               '/d byte subject does not fold sharp s to ss in a lookbehind');

        # The characters a match can start with have to include those that
        # an unfolded sharp s matches.
        @cases = (
            # modifiers, start of the pattern, string that it matches
            [ 'id',  $sharp_s,   'ss' ],
            [ 'id',  $sharp_s,   'Ss' ],
            [ 'id',  $sharp_s,   "${long_s}s" ],
            [ 'id',  "s$sharp_s", "${sharp_s}s" ],
            [ 'id',  "s$sharp_s", "\x{1E9E}s" ],
            [ 'id',  "${sharp_s}s", "s$sharp_s" ],
            [ 'iaa', $sharp_s,   $long_s x 2 ],
        );
        for my $case (@cases) {
            my ($mods, $start, $match) = @$case;
            my $subject = "-${match}a";
            utf8::upgrade($subject);

            for my $pattern ("(?>$start)a", "q?${start}a",
                             "(?1)a(?(DEFINE)($start))")
            {
                my $name = display("/$pattern/$mods matches $match");
                like($subject, qr/(?$mods)$pattern/, $name);
            }
        }
        for my $pattern ("(?>$sharp_s)a", "q?${sharp_s}a") {
            my $subject = 'ssa';
            utf8::upgrade($subject);
            unlike($subject, qr/(?iaa)$pattern/,
                   display("/$pattern/iaa does not match ss"));
        }

        SKIP: {
            skip 'No UTF-8 locale', 1 unless defined $utf8_locale;
            skip "Can't test in miniperl", 1 if is_miniperl();
            fresh_perl_is(<<~"PROG", "ok\n" x 3, {}, 'lookbehind allows for folds decided by the locale');
                use POSIX;
                POSIX::setlocale(LC_CTYPE, '$utf8_locale');
                my \$sharp_s = chr utf8::unicode_to_native(0xDF);
                print "ok\\n" if 'ssa'  =~ /(?<=\$sharp_s)a/il;
                print "ok\\n" if 'ffa'  =~ /(?<=\\x{FB00})a/il;
                print "ok\\n" if 'ffia' =~ /(?<=\\A\\x{FB03})a/il;
                PROG
        }

        # "s\xDFs" folds to "ssss", which two sharp s match, so the shortest
        # match has two characters and not three
        my $two = $sharp_s x 2;
        utf8::upgrade($two);
        like($two, qr/m?s${sharp_s}s/i,
             '/i text around a sharp s can match fewer characters');

        SKIP: {
            skip 'No UTF-8 locale', 1 unless defined $utf8_locale;
            skip "Can't test in miniperl", 1 if is_miniperl();
            fresh_perl_is(<<~"PROG", "ok\n" x 2, {}, 'same when the locale decides the fold');
                use POSIX;
                POSIX::setlocale(LC_CTYPE, '$utf8_locale');
                my \$sharp_s = chr utf8::unicode_to_native(0xDF);
                my \$bytes = "\\\\As\${sharp_s}s\\\\z";
                my \$utf8  = \$bytes;
                utf8::upgrade(\$utf8);
                print "ok\\n" if "\$sharp_s\$sharp_s" =~ /\$bytes/il;
                print "ok\\n" if "\$sharp_s\$sharp_s" =~ /\$utf8/il;
                PROG
        }

        SKIP: {
            # A repeat looks at what can start the text after it, and gives
            # up at once if the next character is not one of those.  Under
            # /l that text is folded only at match time, and all of a sharp s
            # or a ligature has to be taken into account, even when it comes
            # after an "s" or an "f".
            skip 'No UTF-8 locale', 1 unless defined $utf8_locale;
            skip "Can't test in miniperl", 1 if is_miniperl();
            fresh_perl_is(<<~"PROG", "done\n", {}, 'a repeat before a fold decided by the locale');
                use POSIX;
                POSIX::setlocale(LC_CTYPE, '$utf8_locale');
                my \$sharp_s = chr utf8::unicode_to_native(0xDF);
                my \@cases = (
                    # text in the pattern, strings that it matches
                    [ "\${sharp_s}t",  "sst", "SSt", "\${sharp_s}t", "s\\x{17F}t" ],
                    [ "s\${sharp_s}t", "ssst", "\${sharp_s}st", "s\${sharp_s}t" ],
                    [ "f\\x{FB00}t",   "ffft", "\\x{FB00}ft", "f\\x{FB00}t" ],
                    [ "f\\x{FB01}t",   "ffit", "\\x{FB00}it", "\\x{FB03}t" ],
                );
                for my \$case (\@cases) {
                    my (\$text, \@strings) = \@\$case;
                    for my \$repeat ('m?', 'm??', 'm*', 'm*?', 'm{0,2}',
                                    '(?:m)?', '(m)?', '(?:mn)?')
                    {
                        my \$bytes = "\\\\A\$repeat\$text\\\\z";
                        my \$utf8  = \$bytes;
                        utf8::upgrade(\$utf8);
                        my \$count = 0;
                        for my \$pattern (\$bytes, \$utf8) {
                            \$count++;
                            for my \$string (\@strings) {
                                for my \$before ('', \$repeat =~ /mn/ ? 'mn' : 'm') {
                                    next if "\$before\$string" =~ /\$pattern/il;
                                    printf "%s, %s: %vx does not match %vx\\n",
                                        \$repeat, \$count == 1 ? 'bytes' : 'utf8',
                                        "\$before\$string", \$text;
                                }
                            }
                        }
                    }
                }
                print "done\\n";
                PROG
        }
    }

    SKIP: {
        skip "Can't test in miniperl", 1 if is_miniperl();
        skip 'No locales', 1 unless $has_locales;
        my $saved = POSIX::setlocale(&POSIX::LC_CTYPE);
        my @candidates = grep { POSIX::setlocale(&POSIX::LC_CTYPE, $_) }
                             qw(tr_TR.UTF-8 tr_TR.utf8);
        POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";
        my $turkic = find_utf8_turkic_locale(\@candidates)
                  // find_utf8_turkic_locale();
        skip 'No Turkic UTF-8 locale', 1 unless defined $turkic;
        fresh_perl_is(<<~"PROG", "ok\n" x 4, {}, 'Turkic folds can match a ligature');
            use POSIX;
            BEGIN { POSIX::setlocale(LC_CTYPE, 'C') or die "C locale unavailable" }
            my \$fi  = qr/\\Af\\x{130}\\z/il;
            my \$ffi = qr/\\Aff\\x{130}\\z/il;
            my \$behind = qr/(?<=\\Aff\\x{130})!/il;
            print "ok\\n" unless "\\x{FB01}" =~ \$fi;
            POSIX::setlocale(LC_CTYPE, '$turkic') or die "Turkic locale unavailable";
            print "ok\\n" if "\\x{FB01}" =~ \$fi;
            print "ok\\n" if "\\x{FB03}" =~ \$ffi;
            print "ok\\n" if "\\x{FB03}!" =~ \$behind;
            PROG
    }

    {   # Test that it avoids splitting a multi-char fold across nodes.
        # These all fold to things that are like 'ss', which, if split across
        # nodes could fail to match a single character that folds to the
        # combination.  1F0 byte expands when folded;
        for my $char('F', $sharp_s, "\x{1F0}", "\x{FB00}") {
            my $length = 260;    # Long enough to overflow an EXACTFish regnode
            my $p = $char x $length;
            my $s = ($char eq $sharp_s) ? 'ss'
                                        : $char eq "\x{1F0}"
                                          ? "j\x{30c}"
                                          : 'ff';
            $s = $s x $length;
            for my $charset (qw(u d l aa)) {
                for my $utf8 (0..1) {
                    for my $locale ('C', $utf8_locale) {
                      SKIP:
                        {
                            skip "test skipped for non-C locales", 2
                                    if $charset ne 'l'
                                    && (! defined $locale || $locale ne 'C');
                            if ($charset eq 'l') {
                                skip 'Locales not available', 2
                                                            unless $has_locales;
                                if (! defined $locale) {
                                    skip "No UTF-8 locale", 2;
                                }
                                skip "Can't test in miniperl",2
                                  if is_miniperl();

                                require POSIX;
                                POSIX::setlocale(&LC_CTYPE, $locale);
                            }

                            my $pat = $p;
                            utf8::upgrade($pat) if $utf8;
                            my $should_pass =
                              (    $charset eq 'u'
                               || ($charset eq 'd' && $utf8)
                               || ($charset eq 'd' && (   $char =~ /[[:ascii:]]/
                                                       || ord $char > 255))
                               || ($charset eq 'aa' && $char =~ /[[:ascii:]]/)
                               || ($charset eq 'l' && $locale ne 'C')
                               || ($charset eq 'l' && $char =~ /[[:ascii:]]/)
                              );
                            my $name = "(?i$charset), utf8=$utf8, locale=$locale,"
                              . " char=" . sprintf "%x", ord $char;
                            no warnings 'locale';
                            is (eval " '$s' =~ qr/(?i$charset)$pat/;",
                                $should_pass, $name);
                            fail "$name: $@" if $@;
                            is (eval " 'a$s' =~ qr/(?i$charset)a$pat/;",
                                $should_pass, "extra a, $name");
                            fail "$name: $@" if $@;
                        }
                    }
                }
            }
        }
    }

    SKIP:
    {
        skip "no re debug", 5 if is_miniperl;
        my $s = ("0123456789" x 26214) x 2; # Should fill 2 LEXACTS, plus
                                            # small change
        my $pattern_prefix = "use utf8; use re qw(Debug COMPILE)";
        my $pattern = "$pattern_prefix; qr/$s/;";
        my $result = fresh_perl($pattern);
        if ($? != 0) {  # Re-run so as to display STDERR.
            fail($pattern);
            fresh_perl($pattern, { stderr => 0, verbose => 1 });
        }
        like($result, qr/Final program[^X]*\bLEXACT\b[^X]*\bLEXACT\b[^X]*\bEXACT\b[^X]*\bEND\b/s,
             "Check that LEXACT nodes are generated");
        like($s, qr/$s/, "Check that LEXACT nodes match");
        like("a$s", qr/a$s/, "Previous test preceded by an 'a'");
        substr($s, 260000, 1) = "\x{100}";
        $pattern = "$pattern_prefix; qr/$s/;";
        $result = fresh_perl($pattern, { 'wide_chars' => 1 } );
        if ($? != 0) {  # Re-run so as to display STDERR.
            fail($pattern);
            fresh_perl($pattern, { stderr => 0, verbose => 1 });
        }
        like($result, qr/Final program[^X]*\bLEXACT_REQ8\b[^X]*\bLEXACT\b[^X]*\bEXACT\b[^X]*\bEND\b/s,
             "Check that an LEXACT_ONLY node is generated with a \\x{100}");
        like($s, qr/$s/, "Check that LEXACT_REQ8 nodes match");
    }

    {
        for my $char (":", uni_to_native("\x{f7}"), "\x{2010}") {
            my $utf8_char = $char;
            utf8::upgrade($utf8_char);
            my $display = $char;
            $display = display($display);
            my $utf8_display = "utf8::upgrade(\"$display\")";

            like($char, qr/^$char?$/, "\"$display\" =~ /^$display?\$/");
            like($char, qr/^$utf8_char?$/, "my \$p = \"$display\"; utf8::upgrade(\$p); \"$display\" =~ /^\$p?\$/");
            like($utf8_char, qr/^$char?$/, "my \$c = \"$display\"; utf8::upgrade(\$c); \"\$c\" =~ /^$display?\$/");
            like($utf8_char, qr/^$utf8_char?$/, "my \$c = \"$display\"; utf8::upgrade(\$c); my \$p = \"$display\"; utf8::upgrade(\$p); \"\$c\" =~ /^\$p?\$/");
        }
    }

    {
	# #116148: Pattern utf8ness sticks around globally
	# the utf8 in the first match was sticking around for the second
	# match

	use feature 'unicode_strings';

	my $x = "\x{263a}";
	$x =~ /$x/;

	my $text = "Perl";
	ok("Perl" =~ /P.*$/i, '#116148');
    }

    { # 118297: Mixing up- and down-graded strings in regex
        utf8::upgrade(my $u = "\x{e5}");
        utf8::downgrade(my $d = "\x{e5}");
        my $warned;
        local $SIG{__WARN__} = sub { $warned++ if $_[0] =~ /\AMalformed UTF-8/ };
        my $re = qr/$u$d/;
        ok(!$warned, "no warnings when interpolating mixed up-/downgraded strings in pattern");
        my $c = "\x{e5}\x{e5}";
        utf8::downgrade($c);
        like($c, $re, "mixed up-/downgraded pattern matches downgraded string");
        utf8::upgrade($c);
        like($c, $re, "mixed up-/downgraded pattern matches upgraded string");
    }

    {
        # if we have 87 capture buffers defined then \87 should refer to the 87th.
        # test that this is true for 1..100
        # Note that this test causes the engine to recurse at runtime, and
        # hence use a lot of C stack.

        # Compiling for all 100 nested captures blows the stack under
        # clang and ASan; reduce.
        my $max_captures = $Config{ccflags} =~ /sanitize/ ? 20 : 100;

        for my $i (1..100) {
            if ($i > $max_captures) {
                pass("skipping $i buffers under ASan aa");
                pass("skipping $i buffers under ASan aba");
                next;
            }
            my $capture= "a";
            $capture= "($capture)" for 1 .. $i;
            for my $mid ("","b") {
                my $str= "a${mid}a";
                my $backref= "\\$i";
                eval {
                    ok($str=~/$capture$mid$backref/,"\\$i works with $i buffers '$str'=~/...$mid$backref/");
                    1;
                } or do {
                    is("$@","","\\$i works with $i buffers works with $i buffers '$str'=~/...$mid$backref/");
                };
            }
        }
    }

    # this mixture of readonly (not COWable) and COWable strings
    # messed up the capture buffers under COW. The actual test results
    # are incidental; the issue is was an AddressSanitizer failure
    {
	my $c ='AB';
	my $res = '';
	for ($c, 'C', $c, 'DE') {
	    ok(/(.)/, "COWable match");
	    $res .= $1;
	}
	is($res, "ACAD");
    }


    {
	# RT #45667
	# /[#$x]/x didn't interpolate the var $x.
	my $b = 'cd';
	my $s = 'abcd$%#&';
	$s =~ s/[a#$b%]/X/g;
	is ($s, 'XbXX$XX&', 'RT #45667 without /x');
	$s = 'abcd$%#&';
	$s =~ s/[a#$b%]/X/gx;
	is ($s, 'XbXX$XX&', 'RT #45667 with /x');
    }

    {
	no warnings "uninitialized";
	my @a;
	$a[1]++;
	/@a/;
	pass('no crash with /@a/ when array has nonexistent elems');
    }

    {
	is runperl(prog => 'delete $::{qq-\cR-}; //; print qq-ok\n-'),
	   "ok\n",
	   'deleting *^R does not result in crashes';
	no warnings 'once';
	*^R = *caretRglobwithnoscalar;
	"" =~ /(?{42})/;
	is $^R, 42, 'assigning to *^R does not result in a crash';
	is runperl(
	     stderr => 1,
	     prog => 'eval q|'
	            .' q-..- =~ /(??{undef *^R;q--})(?{42})/; '
                    .' print qq-$^R\n-'
	            .'|'
	   ),
	   "42\n",
	   'undefining *^R within (??{}) does not result in a crash';
    }

    SKIP: {   # Test literal range end point special handling
        unless ($::IS_EBCDIC) {
            skip "Valid only for EBCDIC", 24;
        }

        like("\x89", qr/[i-j]/, '"\x89" should match [i-j]');
        unlike("\x8A", qr/[i-j]/, '"\x8A" shouldnt match [i-j]');
        unlike("\x90", qr/[i-j]/, '"\x90" shouldnt match [i-j]');
        like("\x91", qr/[i-j]/, '"\x91" should match [i-j]');

        like("\x89", qr/[i-\N{LATIN SMALL LETTER J}]/, '"\x89" should match [i-\N{LATIN SMALL LETTER J}]');
        unlike("\x8A", qr/[i-\N{LATIN SMALL LETTER J}]/, '"\x8A" shouldnt match [i-\N{LATIN SMALL LETTER J}]');
        unlike("\x90", qr/[i-\N{LATIN SMALL LETTER J}]/, '"\x90" shouldnt match [i-\N{LATIN SMALL LETTER J}]');
        like("\x91", qr/[i-\N{LATIN SMALL LETTER J}]/, '"\x91" should match [i-\N{LATIN SMALL LETTER J}]');

        like("\x89", qr/[i-\N{U+6A}]/, '"\x89" should match [i-\N{U+6A}]');
        unlike("\x8A", qr/[i-\N{U+6A}]/, '"\x8A" shouldnt match [i-\N{U+6A}]');
        unlike("\x90", qr/[i-\N{U+6A}]/, '"\x90" shouldnt match [i-\N{U+6A}]');
        like("\x91", qr/[i-\N{U+6A}]/, '"\x91" should match [i-\N{U+6A}]');

        like("\x89", qr/[\N{U+69}-\N{U+6A}]/, '"\x89" should match [\N{U+69}-\N{U+6A}]');
        unlike("\x8A", qr/[\N{U+69}-\N{U+6A}]/, '"\x8A" shouldnt match [\N{U+69}-\N{U+6A}]');
        unlike("\x90", qr/[\N{U+69}-\N{U+6A}]/, '"\x90" shouldnt match [\N{U+69}-\N{U+6A}]');
        like("\x91", qr/[\N{U+69}-\N{U+6A}]/, '"\x91" should match [\N{U+69}-\N{U+6A}]');

        like("\x89", qr/[i-\x{91}]/, '"\x89" should match [i-\x{91}]');
        like("\x8A", qr/[i-\x{91}]/, '"\x8A" should match [i-\x{91}]');
        like("\x90", qr/[i-\x{91}]/, '"\x90" should match [i-\x{91}]');
        like("\x91", qr/[i-\x{91}]/, '"\x91" should match [i-\x{91}]');

        # Need to use eval, because tries to compile on ASCII platforms even
        # though the tests are skipped, and fails because 0x89-j is an illegal
        # range there.
        like("\x89", eval 'qr/[\x{89}-j]/', '"\x89" should match [\x{89}-j]');
        like("\x8A", eval 'qr/[\x{89}-j]/', '"\x8A" should match [\x{89}-j]');
        like("\x90", eval 'qr/[\x{89}-j]/', '"\x90" should match [\x{89}-j]');
        like("\x91", eval 'qr/[\x{89}-j]/', '"\x91" should match [\x{89}-j]');
    }

    # These are based on looking at the code in regcomp.c
    # We don't look for specific code, just the existence of an SSC
    foreach my $re (qw(     qr/a?c/
                            qr/a?c/i
                            qr/[ab]?c/
                            qr/\R?c/
                            qr/\d?c/d
                            qr/\w?c/l
                            qr/\s?c/a
                            qr/[[:lower:]]?c/u
    )) {
      SKIP: {
        skip "no re-debug under miniperl" if is_miniperl;
        my $prog = <<"EOP";
use re qw(Debug COMPILE);
$re;
EOP
        fresh_perl_like($prog, qr/synthetic stclass/, { stderr=>1 }, "$re generates a synthetic start class");
      }
    }

    {
        like "\x{AA}", qr/a?[\W_]/d, "\\W with /d synthetic start class works";
    }

    SKIP: {
        skip("Tests are ASCII-centric, some would fail on EBCDIC", 12) if $::IS_EBCDIC;

        # Verify that the very last Latin-1 U+00FF
        # (LATIN SMALL LETTER Y WITH DIAERESIS)
        # and its UPPER counterpart (U+0178 which is pure Unicode),
        # and likewise for the very first pure Unicode
        # (LATIN CAPITAL LETTER A WITH MACRON) fold-match properly,
        # and there are no off-by-one logic errors in the transition zone.

        ok("\xFF" =~ /\xFF/i, "Y WITH DIAERESIS l =~ l");
        ok("\xFF" =~ /\x{178}/i, "Y WITH DIAERESIS l =~ u");
        ok("\x{178}" =~ /\xFF/i, "Y WITH DIAERESIS u =~ l");
        ok("\x{178}" =~ /\x{178}/i, "Y WITH DIAERESIS u =~ u");

        # U+00FF with U+05D0 (non-casing Hebrew letter).
        ok("\xFF\x{5D0}" =~ /\xFF\x{5D0}/i, "Y WITH DIAERESIS l =~ l");
        ok("\xFF\x{5D0}" =~ /\x{178}\x{5D0}/i, "Y WITH DIAERESIS l =~ u");
        ok("\x{178}\x{5D0}" =~ /\xFF\x{5D0}/i, "Y WITH DIAERESIS u =~ l");
        ok("\x{178}\x{5D0}" =~ /\x{178}\x{5D0}/i, "Y WITH DIAERESIS u =~ u");

        # U+0100.
        ok("\x{100}" =~ /\x{100}/i, "A WITH MACRON u =~ u");
        ok("\x{100}" =~ /\x{101}/i, "A WITH MACRON u =~ l");
        ok("\x{101}" =~ /\x{100}/i, "A WITH MACRON l =~ u");
        ok("\x{101}" =~ /\x{101}/i, "A WITH MACRON l =~ l");
    }

    {
        use utf8;
        ok("abc" =~ /abc/x, "NEL is white-space under /x");
    }

    {
        ok('a(b)c' =~ qr(a\(b\)c), "'\\(' is a literal in qr(...)");
        ok('a[b]c' =~ qr[a\[b\]c], "'\\[' is a literal in qr[...]");
        ok('a{3}c' =~ qr{a\{3\}c},  # Only failed when { could be a meta
              "'\\{' is a literal in qr{...}, where it could be a quantifier");

        # This one is for completeness
        ok('a<b>c' =~ qr<a\<b\>c>, "'\\<' is a literal in qr<...>)");
    }

    {   # Was getting optimized into EXACT (non-folding node)
        my $x = qr/[x]/i;
        utf8::upgrade($x);
        like("X", qr/$x/, "UTF-8 of /[x]/i matches upper case");
    }

    {   # Special handling of literal-ended ranges in [...] was breaking this
        use utf8;
        like("ÿ", qr/[ÿ-ÿ]/, "\"ÿ\" should match [ÿ-ÿ]");
    }

    {	# [perl #123539]
        like("TffffffffffffTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTT5TTTTTTTTTTTTTTTTTTTTTTTTT3TTgTTTTTTTTTTTTTTTTTTTTT2TTTTTTTTTTTTTTTTTTTTTTTHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHiHHHHHHHfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff&ffff", qr/TffffffffffffTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTT5TTTTTTTTTTTTTTTTTTTTTTTTT3TTgTTTTTTTTTTTTTTTTTTTTT2TTTTTTTTTTTTTTTTTTTTTTTHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHiHHHHHHHfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff&ffff/il, "");
        like("TffffffffffffT\x{100}TTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTT5TTTTTTTTTTTTTTTTTTTTTTTTT3TTgTTTTTTTTTTTTTTTTTTTTT2TTTTTTTTTTTTTTTTTTTTTTTHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHiHHHHHHHfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff&ffff", qr/TffffffffffffT\x{100}TTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTT5TTTTTTTTTTTTTTTTTTTTTTTTT3TTgTTTTTTTTTTTTTTTTTTTTT2TTTTTTTTTTTTTTTTTTTTTTTHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHiHHHHHHHfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff&ffff/il, "");
    }

	{	# [perl #123604]
		my($s, $x, @x) = ('abc', 'a', 'd');
		my $long = 'b' x 2000;
		my $eval = q{$s =~ m{$x[bbb]c} ? 1 : 0};
		$eval =~ s{bbb}{$long};
		my $match = eval $eval;
		ok(1, "did not crash");
		ok($match, "[bbb...] resolved as character class, not subscript");
	}

	{	# [perl #123755]
		for my $pat ('(??', '(?P', '(?i-') {
			eval qq{ qr/$pat/ };
			ok(1, "qr/$pat/ did not crash");
			eval qq{ qr/${pat}\x{123}/ };
			my $e = $@;
			like($e, qr{\x{123}},
				"qr/${pat}x/ shows x in error even if it's a wide character");
		}
	}

	{
		# Expect one of these sizes to cause overflow and wrap to negative
		for my $bits (32, 64) {
			my $wrapneg = 2 ** ($bits - 2) * 3;
			for my $sign ('', '-') {
				my $pat = sprintf "qr/(?%s%u)/", $sign, $wrapneg;
				eval $pat;
				ok(1, "big backref $pat did not crash");
			}
		}
	}
        {
            # Test that we handle qr/\8888888/ and variants without an infinite loop,
            # we use a test within a test so we can todo it, and make sure we don't
            # infinite loop our tests.
            # NOTE - Do not put quotes in the code!
            # NOTE - We have to triple escape the backref in the pattern below.
            my $code='
                BEGIN{require q(./test.pl);}
                watchdog(3);
                for my $len (1 .. 20) {
                    my $eights= q(8) x $len;
                    eval qq{ qr/\\\\$eights/ };
                }
                print q(No infinite loop here!);
            ';
            fresh_perl_is($code, "No infinite loop here!", {},
                "test that we handle things like m/\\888888888/ without infinite loops" );
        }

        SKIP:
        {   # Test that we handle some malformed UTF-8 without looping [perl
            # #123562]
            skip "no Encode", 1 if is_miniperl;
            my $code='
                BEGIN{require q(./test.pl);}
                use Encode qw(_utf8_on);
                # \x80 and \x41 are continuation bytes in their respective
                # character sets
                my $malformed = (ord("A") == 65) ? "a\x80\n" : "a\x41\n";
                utf8::downgrade($malformed);
                _utf8_on($malformed);
                watchdog(3);
                $malformed =~ /(\n\r|\r)$/;
                print q(No infinite loop here!);
            ';
            # A compiler that requires the final \r rejects the subject
            # before reading the malformed character, and never warns.
            fresh_perl_like($code,
                qr/Malformed UTF-8 character|\ANo infinite loop here!\z/, {},
                "test that we handle some UTF-8 malformations without looping" );
        }

	{
		# [perl #123843] hits SEGV trying to compile this pattern
		my $match;
		eval q{ ($match) = ("xxyxxyxy" =~ m{(x+(y(?1))*)}) };
		ok(1, "compiled GOSUB in CURLYM ok");
		is($match, 'xxyxxyx', "matched GOSUB in CURLYM");
	}

	{
		# [perl #123852] doesn't avoid all the capture-related work with
		# //n, leading to possible memory corruption
		eval q{ qr{()(?1)}n };
		my $error = $@;
		ok(1, "qr{()(?1)}n didn't crash");
		like($error, qr{Reference to nonexistent group},
				'gave appropriate error for qr{()(?1)}n');
	}

	{
            # [perl #126406] panic with unmatchable quantifier
            my $code='
                no warnings "regexp";
                "" =~ m/(.0\N{6,0}0\N{6,0}000000000000000000000000000000000)/;
            ';
            fresh_perl_is($code, "", {},
                            "perl [#126406] panic");
	}
        {
            my $bug="[perl #126182]"; # test for infinite pattern recursion
            for my $tuple (
                    [ 'q(a)=~/(.(?2))((?<=(?=(?1)).))/', "died", "look ahead left recursion fails fast" ],
                    [ 'q(aa)=~/(?R)a/', "died", "left-recursion fails fast", ],
                    [ 'q(bbaa)=~/(?&x)(?(DEFINE)(?<x>(?&y)*a)(?<y>(?&x)*b))/',
                        "died", "inter-cyclic optional left recursion dies" ],
                    [ 'q(abc) =~ /a((?1)?)c/', "died", "optional left recursion dies" ],
                    [ 'q(abc) =~ /a((?1)??)c/', "died", "min mod left recursion dies" ],
                    [ 'q(abc) =~ /a((?1)*)c/', "died", "* left recursion dies" ],
                    [ 'q(abc) =~ /a((?1)+)c/', "died", "+ left recursion dies" ],
                    [ 'q(abc) =~ /a((?1){0,3})c/', "died", "{0,3} left recursion fails fast" ],
                    [ 'q(bba) =~ /^(?1)$(?(DEFINE)((?(3)b|(?2)a))(|()(?1)b))/',
                        "died", "left recursion dies in a call that is tried again" ],
                    [ 'q(bb) =~ /^(c(b|(?1)b)|(?:|(?2)))$/', "died",
                        "left recursion through another group dies on bb" ],
                    [ 'q(bbb) =~ /^(c(b|(?1)b)|(?:|(?2)))$/', "died",
                        "left recursion through another group dies on bbb" ],
                    [ 'q(ba) =~ /^(c(b|(?1)b)|(?:|(?2)))$/', "died",
                        "left recursion through another group dies on ba" ],

                    # Every call that has not returned counts, not only the
                    # last one. A lookbehind can move the position back
                    # between two calls from the same place.
                    [ 'q(bbaa) =~ /(?<=(?=(?R))b)|.(?R)/', "died",
                        "recursion back and forth through a lookbehind dies" ],
                    [ 'q(ab) =~ /^a(?1)b(?(DEFINE)((?(2)|(?(3).()(?1)|()(?<=(?=(?1)).)))))/',
                        "died", "a call dies at the position of the last open call but one" ],

                    # A new position between those of the open calls, here 3
                    # and 1 and then 2, is no error.
                    [ 'q(abc) =~ /^abc(?1)$(?(DEFINE)((?<=(?=(?1))..)|b(?1)|(?<=ab)))/',
                        "matched", "recursion back and then forward to a new position works" ],
                    [ 'q(aaaaa) =~ /^a*+(?1)$(?(DEFINE)(^|(?<=(?=(?1)).)))/', "matched",
                        "recursion that only goes back works" ],

                    # A call that has returned no longer counts.
                    [ 'q(ab) =~ /^a(?1)(?1)b(?(DEFINE)((?<=a)))/', "matched",
                        "two calls in a row from the same place work" ],
                    [ 'q(aab) =~ /^(a(?=(?1))(?1)|b)$/', "matched",
                        "a call after a lookahead that made the same call works" ],

                    # A repeat does not pass over a call that dies because
                    # of the text after it, or because it has already
                    # matched the same width another way.
                    [ 'q(cabc) =~ /^.*(?<=(?=(?1)).)a(?(DEFINE)((?=b)(?1)|))/',
                        "died", "a repeat tries a lookbehind whose call dies" ],
                    [ 'q(cabc) =~ /^(?:.|c)*(?<=(?=(?1)).)a(?(DEFINE)((?=b)(?1)|))/',
                        "died", "a repeated group tries a lookbehind whose call dies" ],
                    [ 'q(abb) =~ /^(?2)(?1)$(?(DEFINE)(b(?R)|(?<=a(?=(?2)))|.b)'
                      . '((?:(?:a|.)*(?<=.(?=(?1))b)|(?<=(?=(?1)).)|(?<=(?=(?1))aa))aa|a))/',
                        "died", "a call goes on to a repeat whose tail calls it again" ],
                    [ 'q(aab) =~ /(?:a|(?=(?R))a){2}c|/', "died",
                        "a repeat goes back to an alternative whose call dies" ],
                    [ 'q(bcd) =~ /^(?:[^a]*(?<=(?=(?1)).)a|)(?(DEFINE)((?=b)(?1)|))/',
                        "died", "a repeat gives back characters before a call that dies" ],

                    # A lookahead can be there to keep a call from being
                    # made, even if the text after the call implies it.
                    [ 'q(a) =~ /(?!a)(?!(?R))b|/', "matched",
                        "a negative lookahead guards a call" ],
                    [ 'q(b) =~ /(?=a)(?=(?R))a|/', "matched",
                        "a positive lookahead guards a call" ],
                    [ 'q(ab) =~ /(?!a)(?:(?=(?R))c|b)|/', "matched",
                        "a lookahead guards a call in a group" ],

                    # The body is always 3 wide, so it cannot be tried at 1,
                    # where it would make a call that dies.
                    [ 'q(baa) =~ /(?<=(?:b(?!a(?R))a|bb)a)(?(DEFINE)((?=(?R)))((?:)))/',
                        "matched", "a lookbehind is not tried where it cannot fit" ],

                    [ 'q(aaabbb)=~/a(?R)?b/', "matched", "optional self recursion works" ],
                    [ '"((5maa-maa)(maa-3maa))" =~ /(\\\\((?:[^()]++|(?0))*+\\\\))/', "matched",
                        "recursion and possessive captures", "((5maa-maa)(maa-3maa))"],
                    [ '"((5maa-maa)(maa-3maa))" =~ /(\\\\((?:[^()]++|(?1))*+\\\\))/', "matched",
                        "recursion and possessive captures", "((5maa-maa)(maa-3maa))"],
                    [ '"((5maa-maa)(maa-3maa))" =~ /(\\\\((?:[^()]+|(?0))*\\\\))/', "matched",
                        "recursion and possessive captures", "((5maa-maa)(maa-3maa))"],
                    [ '"((5maa-maa)(maa-3maa))" =~ /(\\\\((?:[^()]+|(?1))*\\\\))/', "matched",
                        "recursion and possessive captures", "((5maa-maa)(maa-3maa))"],
            ) {
                my ($expr, $expect, $test_name, $cap1)= @$tuple;
                # avoid quotes in this code!
                my $code='
                    BEGIN{require q(./test.pl);}
                    watchdog(3);
                    my $status= eval(q{ !(' . $expr . ') ? q(failed) : ' .
                        ($cap1 ? '($1 ne q['.$cap1.']) ? qq(badmatch:$1) : ' : '') .
                        ' q(matched) })
                                || ( ( $@ =~ /Infinite recursion/ ) ? qq(died) : q(strange-death) );
                    print $status;
                ';
                fresh_perl_is($code, $expect, {}, "$bug - $test_name" );
            }
        }
        {
            # The call makes the compiler measure the lookbehind again
            # after its alternation has become a trie.
            my $tries = 0;
            ok("bac" !~ /((?<=(?{ $tries++ })(?:b[ax]|bb)a))c(?1)?/,
                "a lookbehind of width 3 does not match after 2 characters");
            is($tries, 0, "... and its body is not tried there");
        }
        {
            my $is_cygwin = $^O eq "cygwin";
            local $::TODO = "this flaps on github cygwin vm, but not on cygwin iron #18129"
              if $is_cygwin;
            my $expected = "Timeout";
            my $code = '
                BEGIN{require q(test.pl);}
                watchdog(3);
                $SIG{ALRM} = sub {print "'.$expected.'\n"; exit(1)};
                alarm 1;
                $_ = "a" x 1000 . "b" x 1000 . "c" x 1000;
                /.*a.*b.*c.*[de]/;
                print "increase the multipliers in the regex above to run the regex longer";
            ';
            # this flaps on github cygwin vm, but not on cygwin iron #18129
            # so on cygwin it's run for 50 seconds to see if it fails eventually
            my $max = $is_cygwin ? 50 : 1;
            my ($iter, $result, $status);
            for my $i (1..$max) {
                $iter = $i;
                $result = fresh_perl($code,{});
                $status = $?;
                last if $result ne $expected;
            }
            is($result, $expected, "Test Perl 73464")
              or diag "PROG:", $code, "STATUS:", $status, "failed on iteration: $iter";
        }

        {   # [perl #128686], crashed the the interpreter
            my $AE = chr utf8::unicode_to_native(0xC6);
            my $ae = chr utf8::unicode_to_native(0xE6);
            my $re = qr/[$ae\s]/i;
            ok($AE !~ $re, '/[\xE6\s]/i doesn\'t match \xC6 when not in UTF-8');
            utf8::upgrade $AE;
            ok($AE =~ $re, '/[\xE6\s]/i matches \xC6 when in UTF-8');
        }

        {
            is(0+("\n" =~ m'\n'), 1, q|m'\n' should interpolate escapes|);
        }

        {
            my $str = "a\xB6";
            ok( $str =~ m{^(a|a\x{b6})$}, "fix [perl #129950] - latin1 case" );
            utf8::upgrade($str);
            ok( $str =~ m{^(a|a\x{b6})$}, "fix [perl #129950] - utf8 case" );
        }
        {
            my $got= run_perl( switches => [ '-l' ], prog => <<'EOF_CODE' );
            my $died= !eval {
                $_=qq(ab);
                print;
                my $p=qr/(?{ s!!x! })/;
                /$p/;
                print;
                /a/;
                /$p/;
                print;
                /b/;
                /$p/;
                print;
                //;
                1;
            };
            $error = $died ? ($@ || qq(Zombie)) : qq(none);
            print $died ? qq(died) : qq(lived);
            print qq(Error: $@);
EOF_CODE
            my @got= split /\n/, $got;
            is($got[0],"ab","empty pattern in regex codeblock: got expected start string");
            is($got[1],"xab",
                "empty pattern in regex codeblock: first subst with no last-match worked right");
            is($got[2],"xxb","empty pattern in regex codeblock: second subst worked right");
            is($got[3],"xxx","empty pattern in regex codeblock: third subst worked right");
            is($got[4],"died","empty pattern in regex codeblock: died as expected");
            like($got[5],
                qr/Error: Can't use the empty pattern to rerun a pattern that is still running/,
           "empty pattern in regex codeblock: produced the right exception message" );
        }

    # This test is based on the one directly above, which happened to
    # leak. Repeat the test, but stripped down to the bare essentials
    # of the leak, which is to die while executing a regex which is
    # already the current regex, thus causing the saved outer set of
    # capture offsets to leak. The test itself doesn't do anything
    # except sit around hoping not to be triggered by ASan
    {
        eval {
            my $s = "abcd";
            $s =~ m{([abcd]) (?{ die if $1 eq 'd'; })}gx;
            $s =~ //g;
            $s =~ //g;
            $s =~ //g;
        };
        pass("call to current regex doesn't leak");
    }



    {
        # [perl #130495] /x comment skipping stopped a byte short, leading
        # to assertion failure or 'malformed utf-8 character" warning
        fresh_perl_is(
            "use utf8; m{a#\x{124}}x", '', {wide_chars => 1},
            '[perl #130495] utf-8 character at end of /x comment should not misparse',
        );
    }
    {
        # [perl #130522] causes out-of-bounds read detected by clang with
        # address=sanitized when length of the STCLASS string is greater than
        # length of target string.
        my $re = qr{(?=\0z)\0?z?$}i;
        my($yes, $no) = (1, "");
        for my $test (
            [ $no,  undef,   '<undef>' ],
            [ $no,  '',      '' ],
            [ $no,  "\0",    '\0' ],
            [ $yes, "\0z",   '\0z' ],
            [ $no,  "\0z\0", '\0z\0' ],
            [ $yes, "\0z\n", '\0z\n' ],
        ) {
            my($result, $target, $disp) = @$test;
            no warnings qw/uninitialized/;
            is($target =~ $re, $result, "[perl #130522] with target '$disp'");
        }
    }
    {
	# [perl #129377] backref to an unmatched capture should not cause
	# reading before start of string.
	SKIP: {
	    skip "no re-debug under miniperl" if is_miniperl;
	    my $prog = <<'EOP';
use re qw(Debug EXECUTE);
"x" =~ m{ () y | () \1 }x;
EOP
	    fresh_perl_like($prog, qr{
		\A (?! .* ^ \s+ - )
	    }msx, { stderr => 1 }, "Offsets in debug output are not negative");
	}
    }
    {
        # buffer overflow

        # This test also used to leak - fixed by the commit which added
        # this line.

        fresh_perl_is("BEGIN{\$^H=0x200000}\ns/[(?{//xx",
                      "Unmatched [ in regex; marked by <-- HERE in m/[ <-- HERE (?{/ at (eval 1) line 1.\n",
                      {}, "buffer overflow for regexp component");
    }
    {
        # [perl #129281] buffer write overflow, detected by ASAN, valgrind
        fresh_perl_is('/0(?0)|^*0(?0)|^*(^*())0|/', '', {},
            "don't bump slc_whilem_seen too much");
    }
    {
        # RT #131893 - fails with ASAN -fsanitize=undefined
        fresh_perl_is('qr/0(0?(0||00*))|/', '', {}, "integer overflow during compilation");
    }

    {
        # RT #131575 intuit skipping back from the end to find the highest
        # possible start point, was potentially hopping back beyond pos()
        # and crashing by calling fbm_instr with a negative length

        my $text = "=t=\x{5000}";
        pos($text) = 3;
        ok(scalar($text !~ m{(~*=[a-z]=)}g), "RT #131575");
    }
    {
        fresh_perl_is('"AA" =~ m/AA{1,0}/','',{},"handle OPFAIL insert properly");
    }
    {
        fresh_perl_is('$_="0\x{1000000}";/^000?\0000/','',{},"dont throw assert errors trying to fbm past end of string");
    }
    {   # [perl $132227]
        fresh_perl_is("('0ba' . ('ss' x 300)) =~ m/0B\\N{U+41}" . $sharp_s x 150 . '/i and print "1\n"',  1,{},"Use of sharp s under /di that changes to /ui");

        # A variation, but as far as khw knows not part of 132227
        fresh_perl_is("'0bssa' =~ m/0B" . $sharp_s . "\\N{U+41}" . '/i and print "1\n"',  1,{},"Use of sharp s under /di that changes to /ui");
    }
    {   # [perl $132164]
        fresh_perl_is('m m0*0+\Rm', "",{},"Undefined behavior in address sanitizer");
    }
    {   # [perl #133642]
        fresh_perl_is('no warnings "experimental::vlb";
                      m/((?<=(0?)))/', "",{},"Was getting 'Double free'");
    }
    {   # [perl #133782]
        # this would panic on DEBUGGING builds
        fresh_perl_is(<<'CODE', "ok\nok\n",{}, 'Bad length magic was left on $^R');
while( "\N{U+100}bc" =~ /(..?)(?{$^N})/g ) {
  print "ok\n" if length($^R)==length("$^R");
}
CODE
    }
    {   # [perl #133871], ASAN/valgrind out-of-bounds access
        fresh_perl_like('qr/(?|(())|())|//', qr/syntax error/, {}, "[perl #133871]");
    }
    {   # [perl #133871], ASAN/valgrind out-of-bounds access
        fresh_perl_like('qr/\p{nv:NAnq}/', qr/Can't find Unicode property definition/, {}, "GH #17367");
    }
    {   # GH #17370, ASAN/valgrind out-of-bounds access
        fresh_perl_like('qr/\p{nv:qnan}/', qr/Can't find Unicode property definition/, {}, "GH #17370");
    }
    {   # GH #17371, segfault
        fresh_perl_like('qr/\p{nv=\\\\\}(?0)|\337ss|\337ss//', qr/Unicode property wildcard not terminated/, {}, "GH #17371");
    }
    {   # GH #17384, ASAN/valgrind out-of-bounds access
        fresh_perl_like('"q0" =~ /\p{__::Is0}/', qr/Unknown user-defined property name \\p\{__::Is0}/, {}, "GH #17384");
    }

  SKIP:
    {   # [perl #133921], segfault
        skip "Not valid for EBCDIC", 5 if $::IS_EBCDIC;

        fresh_perl_is('qr0||ß+p00000F00000ù\Q00000ÿ00000x00000x0c0e0\Qx0\Qx0\x{0c!}\;\;î0\x ÿÿÿþ   ù\Q`\Qx` {0c!}e;   ù\ò`\Qm`\x{0c!}\;\;îçÿ  ç   ! F  /;îçÿù\Q   xÿÿÿÿ   ù   `x{0c!}e;   ù\Q`\Qx`\x{c!}\;\;îç!}\;îçÿù\Q \x ÿÿÿÿ  >=\Qx`\Qx`  ù\ò`\Qx`\x{0c!};\;îçÿ  F n0t0 c  d;t    ù  ç  !00000000000000000000000m/0000000000000000000000000000000m/\x{){} )|i', "", {}, "[perl #133921]");
        fresh_perl_is('|ß+W0ü0r0\Qx0\Qx0x0c0G00000000000000000O000000000x0x0x0c!}\;îçÿù\Q0 \x ÿÿÿÿ   ù\Q`\Qx` {0d ;   ù\ò`\Qm`\x{0c!}\;\;îçÿ  ç   ! F  /;îçÿù\Q   xÿÿÿÿ   ù   `x{0c!};   ù\Q`\Qq`\x{c!}\;\;îç!}\;îçÿù\Q \x ÿÿÿÿ  >=\Qx`\Qx`  ù\ò`\Qx`\x{0c!};\;îçÿ  0000000F m0t0 c  d;t    ù  ç  !00000000000000000000000m/0000000000000000000000000000000m/\x{){} )|i', "", {}, "[perl #133921]");

fresh_perl_is('s|ß+W0ü0f0\Qx0\Qx0x0c0G0xgive0000000000000O0h000x0 \xòÿÿÿ  ù\Q`\Q




	ç















x{0c!}\;\;çÿ  q0/i0/! F  /;îçÿù\Q   xÿÿÿÿ   ù   `x{0c!}e;   ù\Q`\Qx`\x{0c!}\;ÿÿÿÿ!}\;îçÿù\Q\x ÿÿÿÿ  >=\Qx`\Qx`  ù\ò`ÿ  >=\Qx`\Qx`  ù\ò`\Qx`\x{0c!};\;îçÿ  u00000F 000t0 p  d?    ù  ç  !00000000000000000000000m/0000000000000000000000000000000m/0 \   } )|i', "", {}, "[perl #133921]");

        fresh_perl_is('a aú  úv sWtrt \ó||ß+Wüef ù\Qx`\Qx`\x{1c!gGnuc given1111111111111O1111each111\jx` \x òÿÿÿ   ù\Qx`\Q





	ç















x{1c!}\;\;îçÿp  qr/elsif/! eF  /;îçÿù\Q   xÿÿÿÿ   ùHQx   `Lx{1c!}e;   ù\Qx`\Qx`\x{1c!}\;ÿÿÿÿc!}\;îçÿù\Qx\x ÿÿÿÿ  >=\Qx`\Qx`  ù\òx`ÿ  >=\Qx`\Qx`  ù\òx`\Qx`\x{1c!}8;\;îçÿp  unshifteF normat0 cmp  d?not    ùp  ç  !0000000000000000000000000m/00000000000000000000000000000000m/0R \   } )|\aï||K??p¿ÿÿfúd{\{gri{\x{1x/}  ð¹NuntiÀh', "", {}, "[perl #133921]");

    fresh_perl_is('s|ß+W0ü0f0\Qx0\Qx0x0c0g0c 000n0000000000000O0h000x0 \xòÿÿÿ  ù\Q`\Q





	ç















x{0c!}\;\;îçÿ  /0f/! F  /;îçÿù\Q   xÿÿÿÿ   ù   `x{0c!};   ù\Q`\Qx`\x{0c!}\;ÿÿÿÿ!}\;îçÿù\Q\x ÿÿÿÿ  >=\Qx`\Qx`  ù\ò`ÿ  >=\Qx`\Qx`  ù\ò`\Qx`\x{0c!};\;îçÿ  000t0F 000t0 p  d?n    ù  ç  !00000000000000000000000m/0000000000000000000000000000000m/ \   } )|i', "", {}, "[perl #133933]");
    }

    {   # perl #133998]
        fresh_perl_is('print "\x{110000}" =~ qr/(?l)|[^\S\pC\s]/', 1, {},
        '/[\S\s]/l works');
    }

    {   # perl #133995]
        use utf8;
        fresh_perl_is('"έδωσαν ελληνικήვე" =~ m/[^0](?=0)0?/', "",
                      {wide_chars => 1},
                      '[^0] doesnt crash on UTF-8 target string');
    }

    {   # [perl #133992]  This is a tokenizer bug of parsing a pattern
        fresh_perl_is(q:$z = do {
                                use utf8;
                                "q!ÑÐµÑÑ! =~ m'"
                        };
                        $z .= 'è(?#';
                        $z .= "'";
                        eval $z;:, "", {}, 'foo');
    }

    {   # [perl #134325]
        my $quote="\\Q";
        my $back="\\\\";
        my $ff="\xff";
        my $s = sprintf "/\\1|(|%s)%s%s   /i",
                        $quote x 8 . $back x 69,
                        $quote x 5 . $back x 4,
                        $ff x 48;
        like(fresh_perl("$s", { stderr => 1, }), qr/Unmatched \(/);
   }

   {    # GitHub #17196, caused assertion failure
        fresh_perl_like('("0" x 258) =~ /(?l)0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000/',
                        qr/^$/,
                        {},
                        "Assertion failure with /l exact string longer than a single node");
    }

SKIP:
    {   # [perl #134334], Assertion failure
        skip "no UTF-8 locale available" unless $utf8_locale;
        fresh_perl_like("use POSIX; POSIX::setlocale(&LC_CTYPE, '$utf8_locale'); 'ssss' =~ /\xDF+?sX/il;",
                        qr/^$/,
                        {},
                        "Assertion failure matching /il on single char folding to multi");
    }

    {   # Test ANYOFHs
        my $pat = qr/[\x{4000001}\x{4000003}\x{4000005}]+/;
        unlike("\x{4000000}", $pat, "4000000 isn't in pattern");
        like("\x{4000001}", $pat, "4000001 is in pattern");
        unlike("\x{4000002}", $pat, "4000002 isn't in pattern");
        like("\x{4000003}", $pat, "4000003 is in pattern");
        unlike("\x{4000004}", $pat, "4000004 isn't in pattern");
        like("\x{4000005}", $pat, "4000005 is in pattern");
        unlike("\x{4000006}", $pat, "4000006 isn't in pattern");

        # gh #17319
        $pat = qr/[\N{U+200D}\N{U+2000}]()/;
        unlike("\x{1FFF}", $pat, "1FFF isn't in pattern");
        like("\x{2000}", $pat, "2000 is in pattern");
        unlike("\x{2001}", $pat, "2001 isn't in pattern");
        unlike("\x{200C}", $pat, "200C isn't in pattern");
        like("\x{200D}", $pat, "200 is in pattern");
        unlike("\x{200E}", $pat, "200E isn't in pattern");
    }

    # gh17490: test recursion check
    {
        my $eval = '(?{1})';
        my $re = sprintf '(?&FOO)(?(DEFINE)(?<FOO>%sfoo))', $eval x 20;
        my $result = eval qq{"foo" =~ /$re/};
        is($@ // '', '', "many evals did not die");
        ok($result, "regexp correctly matched");
    }

    # gh16947: test regexp corruption (GOSUB)
    {
        fresh_perl_is(q{
            'xy' =~ /x(?0)|x(?|y|y)/ && print 'ok'
        }, 'ok', {}, 'gh16947: test regexp corruption (GOSUB)');
    }
    # gh16947: test fix doesn't break SUSPEND
    {
        fresh_perl_is(q{ 'sx' =~ m{ss++}i; print 'ok' },
                'ok', {}, "gh16947: test fix doesn't break SUSPEND");
    }

    # gh17730: should not crash
    {
        fresh_perl_is(q{
            "q00" =~ m{(((*ACCEPT)0)*00)?0(?1)}; print "ok"
        }, 'ok', {}, 'gh17730: should not crash');
    }

    # gh17743: more regexp corruption via GOSUB
    {
        fresh_perl_is(q{
            "0" =~ /((0(?0)|000(?|0000|0000)(?0))|)/; print "ok"
        }, 'ok', {}, 'gh17743: test regexp corruption (1)');

        fresh_perl_is(q{
            "000000000000" =~ /(0(())(0((?0)())|000(?|\x{ef}\x{bf}\x{bd}|\x{ef}\x{bf}\x{bd}))|)/;
            print "ok"
        }, 'ok', {}, 'gh17743: test regexp corruption (2)');
    }

    {
        # Test branch reset (?|...|...) in list context. This was reported
        # in GH Issue #20710, in relation to breaking App::pl. See
        # https://github.com/Perl/perl5/issues/20710#issuecomment-1404549785
        my $ok = 0;
        my ($w,$x,$y,$z);
        $ok = ($x,$y) = "ab"=~/(?|(p)(q)|(x)(y)|(a)(b))/;
        ok($ok,"Branch reset pattern 1 matched as expected");
        is($x,"a","Branch reset in list context check 1 (a)");
        is($y,"b","Branch reset in list context check 2 (b)");

        $ok = ($x,$y,$z) = "xyz"=~/(?|(p)(q)|(x)(y)|(a)(b))(z)/;
        ok($ok,"Branch reset pattern 2 matched as expected");
        is($x,"x","Branch reset in list context check 3 (x)");
        is($y,"y","Branch reset in list context check 4 (y)");
        is($z,"z","Branch reset in list context check 5 (z)");

        $ok = ($w,$x,$y) = "wpq"=~/(w)(?|(p)(q)|(x)(y)|(a)(b))/;
        ok($ok,"Branch reset pattern 3 matched as expected");
        is($w,"w","Branch reset in list context check 6 (w)");
        is($x,"p","Branch reset in list context check 7 (p)");
        is($y,"q","Branch reset in list context check 8 (q)");

        $ok = ($w,$x,$y,$z) = "wabz"=~/(w)(?|(p)(q)|(x)(y)|(a)(b))(z)/;
        ok($ok,"Branch reset pattern 4 matched as expected");
        is($w,"w","Branch reset in list context check 9  (w)");
        is($x,"a","Branch reset in list context check 10 (a)");
        is($y,"b","Branch reset in list context check 11 (b)");
        is($z,"z","Branch reset in list context check 12 (z)");
    }
    {
        # Test for GH Issue #20826. Save stack overflow introduced in
        # 92373dea9d7bcc0a017f20cb37192c1d8400767f PR #20530.
        # Note this test depends on an assert so it will only fail
        # under DEBUGGING.
        fresh_perl_is(q{
            $_ = "x" x 1000;
            my $pat = '(.)' x 200;
            $pat = qr/($pat)+/;
            m/$pat/;
            print "ok";
        }, 'ok', {}, 'gh20826: test regex save stack overflow');
    }
    {
        my ($x, $y);
        ok( "aaa" =~ /(?:(a)?\1)+/,
            "GH Issue #18865 'aaa' - pattern matches");
        $x = "($-[0],$+[0])";
        ok( "aaa" =~ /(?:((?{})a)?\1)+/,
            "GH Issue #18865 'aaa' - deoptimized pattern matches");
        $y = "($-[0],$+[0])";
        is( $y, $x,
            "GH Issue #18865 'aaa' - test optimization");
        ok( "ababab" =~ /(?:(?:(ab))?\1)+/,
            "GH Issue #18865 'ababab' - pattern matches");
        $x = "($-[0],$+[0])";
        ok( "ababab" =~ /(?:(?:((?{})ab))?\1)+/,
            "GH Issue #18865 'ababab' - deoptimized pattern matches");
        $y = "($-[0],$+[0])";
        is( $y, $x,
            "GH Issue #18865 'ababab' - test optimization");
        ok( "XaaXbbXb" =~ /(?:X([ab])?\1)+/,
            "GH Issue #18865 'XaaXbbXb' - pattern matches");
        $x = "($-[0],$+[0])";
        ok( "XaaXbbXb" =~ /(?:X((?{})[ab])?\1)+/,
            "GH Issue #18865 'XaaXbbXb' - deoptimized pattern matches");
        $y = "($-[0],$+[0])";
        is( $y, $x,
            "GH Issue #18865 'XaaXbbXb' - test optimization");
    }
    {
        # Test that ${^LAST_SUCCESSFUL_PATTERN} works as expected.
        # It should match like the empty pattern does, and it should be dynamic
        # in the same was as $1 is dynamic.
        my ($str,$pat);
        $str = "ABCD";
        $str =~/(D)/;
        is("$1", "D", '$1 is "D"');
        $pat = "${^LAST_SUCCESSFUL_PATTERN}";
        is($pat, "(?^:(D))", 'Outer ${^LAST_SUCCESSFUL_PATTERN} is as expected');
        {
            if ($str=~/BX/ || $str=~/(BC)/) {
                is("$1", "BC",'$1 is now "BC"');
                $pat = "${^LAST_SUCCESSFUL_PATTERN}";
                ok($str =~ s//ZZ/, "Empty pattern matched as expected");
                is($str, "AZZD", "Empty pattern in s/// has result we expected");
            }
        }
        is("$1", "D", '$1 should now be "D" again');
        is($pat, "(?^:(BC))", 'inner ${^LAST_SUCCESSFUL_PATTERN} is as expected');
        ok($str=~s//Q/, 'Empty pattern to "Q" was successful');
        is($str, "AZZQ", "Empty pattern in s/// has result we expected (try2)");
        $pat = "${^LAST_SUCCESSFUL_PATTERN}";
        is($pat, "(?^:(D))", 'Outer ${^LAST_SUCCESSFUL_PATTERN} restored to its previous value as expected');

        $str = "ABCD";
        {
            if ($str=~/BX/ || $str=~/(BC)/) {
                is("$1", "BC",'$1 is now "BC"');
                $pat = "${^LAST_SUCCESSFUL_PATTERN}";
                ok($str=~s/${^LAST_SUCCESSFUL_PATTERN}/ZZ/, '${^LAST_SUCCESSFUL_PATTERN} matched as expected');
                is($str, "AZZD", '${^LAST_SUCCESSFUL_PATTERN} in s/// has result we expected');
            }
        }
        is("$1", "D", '$1 should now be "D" again');
        is($pat, "(?^:(BC))", 'inner ${^LAST_SUCCESSFUL_PATTERN} is as expected');
        is($str, "AZZD", 'Using ${^LAST_SUCCESSFUL_PATTERN} as a pattern has same result as empty pattern');
        ok($str=~s/${^LAST_SUCCESSFUL_PATTERN}/Q/, '${^LAST_SUCCESSFUL_PATTERN} to "Q" was successful');
        is($str, "AZZQ", '${^LAST_SUCCESSFUL_PATTERN} in s/// has result we expected');
        ok($str=~/ZQ/, "/ZQ/ matched as expected");
        $pat = "${^LAST_SUCCESSFUL_PATTERN}";
        is($pat, "(?^:ZQ)", '${^LAST_SUCCESSFUL_PATTERN} changed as expected');

        $str = "foobarfoo";
        ok($str =~ s/foo//, "matched foo");
        my $copy= ${^LAST_SUCCESSFUL_PATTERN};
        ok(defined($copy), '$copy is defined');
        ok($str =~ s/bar//,"matched bar");
        ok($str =~ s/$copy/PQR/, 'replaced $copy with PQR');
        is($str, "PQR", 'final string should be PQR');
    }

    {
        "x" =~ /(x)/;
        {
            "h" =~ /(h)/;
            {
                "z" =~ /(z)/;
                goto OUT_OF_INNER;
            }
          OUT_OF_INNER:
            is($1, "h", 'GH #21605: goto keeps the match in the target block');
            ok("h" =~ //, 'GH #21605: // uses the pattern in the target block');
        }
    }

    {
        # A goto out of the replacement of s///e comes after the match of the
        # substitution, so that is the last one in the block with the label.
        "x" =~ /(x)/;
        {
            my $s = "q";
            $s =~ s/q/do { "z" =~ m{(z)}; goto OUT_OF_SUBST }/e;
          OUT_OF_SUBST:
            is($1, undef, 'goto out of s///e keeps the match of the substitution');
            is($&, "q", '... and not the one in the replacement');
        }
        is($1, "x", '... which is gone after the block');

        # After another match in the same block
        {
            "a" =~ /(a)/;
            my $s = "q";
            $s =~ s/q/goto AFTER_MATCH; 1/e;
          AFTER_MATCH:
            is($1, undef, 'goto out of s///e after another match');
            is($&, "q", '... leaves the substitution as the last match');
            ok("q" =~ // && "a" !~ //, '... and // uses its pattern');
            is($s, "q", '... and the string has not changed');
        }

        # With a capture in the pattern
        {
            "a" =~ /(a)/;
            my $s = "pqr";
            $s =~ s/(q)/goto WITH_CAPTURE; 1/e;
          WITH_CAPTURE:
            is("$`<$1>$'", "p<q>r", 'goto out of s///e with a capture');
            $s =~ tr/q/z/;
            is($1, "q", '... which does not follow the string');
        }

        # In a block of its own, which ends the scope of its match
        {
            "a" =~ /(a)/;
            my $s = "q";
            {
                $s =~ s/(q)/goto OWN_BLOCK; 1/e;
            }
          OWN_BLOCK:
            is($1, "a", 'goto out of a block that has the s///e');
        }

        # In a sub, with the label there or in the caller
        my $in_sub = sub {
            "a" =~ /(a)/;
            my $s = "q";
            $s =~ s/(q)/goto IN_SUB; 1/e;
          IN_SUB:
            return $1;
        };
        is($in_sub->(), "q", 'goto out of s///e in a sub');
        {
            my $leave = sub {
                my $s = "q";
                $s =~ s/(q)/goto IN_CALLER; 1/e;
            };
            "a" =~ /(a)/;
            $leave->();
          IN_CALLER:
            is($1, "a", '... and out of the sub');
        }

        # On a later match of s///ge
        {
            "a" =~ /(a)/;
            my $s = "q1q2q3";
            $s =~ s/q(\d)/goto LATER_MATCH if $1 == 2; "-"/ge;
          LATER_MATCH:
            is("$1 $& @-", "2 q2 2 3", 'goto out of a later match of s///ge');
            is($s, "q1q2q3", '... and the string has not changed');
        }

        # The same s///e again, while its last match is still in use
        {
            my @got;
            for my $n (1, 2, 3) {
                my $s = "q$n";
                $s =~ s/q(\d)/goto SAME_AGAIN; 1/e;
              SAME_AGAIN:
                push @got, $1 // "undef";
            }
            is("@got", "1 2 3", 'goto out of the same s///e several times');
        }
    }

    {
        # The match of a substitution which is not finished can still be the
        # last one, and must not depend on what happens to the string later.
        my ($string, @got);
        {
            package AtSubstEnd;
            sub DESTROY { ${ $_[0][0] } =~ tr/q/z/; push @{ $_[0][1] }, $1 }
        }
        "o" =~ /(o)/;
        for (1) {
            no warnings 'exiting';
            my $obj = bless [\$string, \@got], "AtSubstEnd";
            $string = "q" x 5;
            $string =~ s/(q+)/last/e;
        }
        eval {
            my $obj = bless [\$string, \@got], "AtSubstEnd";
            $string = "q" x 5;
            $string =~ s/(q+)/die/e;
        };
        for (1) {
            my $obj = bless [\$string, \@got], "AtSubstEnd";
            $string = "q" x 5;
            $string =~ s/(q+)/goto SUBST_LEFT/e;
        }
      SUBST_LEFT:
        is($1, "o", 'the outer capture is back after leaving s///e');
        is("@got", "qqqqq qqqqq qqqqq",
            'a destructor run by leaving s///e sees its captures');

        # One that is run in the replacement, and one by the end of the block
        # with the label
        @got = ();
        {
            my $obj = bless [\$string, \@got], "AtSubstEnd";
            "a" =~ /(a)/;
            $string = "q" x 5;
            $string =~ s{(q+)}{
                my $inner = bless [\$string, \@got], "AtSubstEnd";
                "w" =~ /(w)/;
                goto DESTRUCTOR_RUN;
            }e;
          DESTRUCTOR_RUN:
            push @got, $string;
        }
        is("@got", "w zzzzz qqqqq", 'destructors run in and after s///e');
    }

    {
        "h" =~ /(h)/;
        for (1) {
            "z" =~ /(z)/;
            goto OUT_OF_LOOP;
        }
      OUT_OF_LOOP:
        is($1, "h", 'goto out of a loop keeps the match in the target block');
    }

    # The scoping of match results and of the empty pattern. A bug that is
    # still open is marked TODO.

    {
        "a" =~ /(?<letter>a|b)/;
        {
            "b" =~ //;
            is("$1:$+{letter}", "b:b", 'empty match supplies the inner captures');
        }
        is("$1:$+{letter}", "a:a", 'empty match preserves the outer captures');
    }

    {
        "a" =~ /(?<letter>a|b)/;
        {
            my $str = "b";
            $str =~ s//uc($1)/e;
            is("$1:$+{letter}:$str", "b:b:B",
               'empty substitution supplies the inner captures');
        }
        is("$1:$+{letter}", "a:a", 'empty substitution preserves the outer captures');
    }

    {
        # A recursive call that matches with the same op must not change
        # the caller's $1. A call to a different op already restores it.
        my @got;
        my $r;
        $r = sub {
            my ($str, $recurse) = @_;
            $str =~ /(.*)/;
            if ($recurse) {
                $r->("bar", 0);
                push @got, $1;
            }
        };
        $r->("foo", 1);
        undef $r;
        is("@got", "foo", 'GH #6543: recursion through the same match op keeps the caller\'s $1');
    }

    {
        # Each way out of the recursive call must leave the caller's
        # captures alone, at every depth.
        my (@got, $r);
        my %leave = (
            return => sub { $r->(@_); return },
            die    => sub { eval { $r->(@_); 1 } },
            last   => sub { for (1) { $r->(@_); last } },
        );
        for my $how (sort keys %leave) {
            @got = ();
            $r = sub {
                my ($n) = @_;
                "<$n>" =~ /(?<open><)(?<n>\d)/;
                my $before = $2;
                $leave{$how}->($n - 1) if $n;
                push @got, "$before:$2:$+{n}:$-{n}[0]:$-[2]-$+[2]:$^N:$&:$'";
                die "leave\n" if $how eq "die";
            };
            eval { $r->(3) };
            is("@got", join(" ", map "$_:$_:$_:$_:1-2:$_:<$_:>", 0 .. 3),
               "three nested calls each keep their captures, leaving by $how");
        }
        undef $r;
    }

    {
        # The same, when the call matches another string or fails, and
        # when something else matched last in the caller's block.
        my $r;
        my $inner = "8";
        $r = sub {
            my ($str, $recurse) = @_;
            $str =~ /(\d)/;
            { "x" =~ /(x)/; $r->($inner) if $recurse }
            my $block = $1;
            my @l = map { "x" =~ /(x)/; $r->($inner) if $recurse; $1 } 1;
            my @s = sort { "x" =~ /(x)/; $r->($inner) if $recurse; 0 } 1, 2;
            return "$block @l $1";
        };
        {
            is($r->("7", 1), "7 x 7",
               'recursion under another match in a block, map or sort');
        }
        $inner = "none";
        is($r->("7", 1), "7 x 7", 'the same when the inner match fails');
        undef $r;
    }

    {
        # A loop condition matches again after each recursive call.
        my $r;
        $r = sub {
            my ($str, $recurse) = @_;
            my $got = "";
            while ($str =~ /(\d)/g) {
                my $before = $1;
                $r->("89") if $recurse;
                $got .= "$before$1 ";
            }
            return $got;
        };
        is($r->("123", 1), "11 22 33 ", 'recursion inside a while //g loop');
        undef $r;
    }

    {
        # A pattern that is computed at run time can differ in each call.
        my $r;
        $r = sub {
            my ($recurse, $str, @pat) = @_;
            my $got = "";
            for my $pat (@pat) {
                $str =~ /$pat/;
                my $before = $1 // "undef";
                $r->(0, "xyz", "(z)", qr/(y)/, "(x)") if $recurse;
                $got .= "$before" . ($1 // "undef") . " ";
            }
            return $got;
        };
        is($r->(1, "abc", "(a)", qr/(b)/, "(c)", "(d)", qr/(e)/),
           "aa bb cc cc cc ",
           'recursion with other patterns, and then patterns that fail');
        undef $r;
    }

    {
        # split and qr// compute their patterns in the same way, but do
        # not set the captures.
        my $r;
        $r = sub {
            my ($pat, $recurse) = @_;
            my @got = split /$pat/, "a,b;c";
            my $qr = qr/$pat/;
            push @got, map { $recurse ? $r->(";") : $qr } 1;
            return "@got";
        };
        is($r->(",", 1), "a b;c a,b c (?^:;)", "split and qr// in a recursive call, run $_")
            for 1, 2;
        undef $r;
    }

    for my $use ("a string", "a qr//") {
        # The match op gets a new regexp for each pattern.
        my @got;
        for my $pat ("(a)", "(z)", "(b)", "(y)") {
            "ab" =~ ($use eq "a string" ? $pat : qr/$pat/);
            push @got, ($1 // "undef") . ($-[1] // "");
        }
        is("@got", "a0 a0 b1 b1",
           "a failed match with a new pattern from $use keeps the captures");
    }

    {
        # Each match with an empty pattern moves the inner captures on.
        my $str = "ab";
        $str =~ m/(a|b)/;
        my @inner;
        {
            $str =~ //gc;
            push @inner, "$1$-[0]$+[0]";
            $str =~ //gc;
            push @inner, "$1$-[0]$+[0]";
            "z" =~ //;
            push @inner, "$1$-[0]$+[0]";
        }
        is("@inner", "a01 b12 b12", 'empty //gc in a block');
        is(pos($str), 2, 'and pos() is not scoped');
        is("$&$1 @- @+", "aa 0 0 1 1", 'empty //gc in a block leaves the outer captures');
    }

    {
        # Nested blocks, and the blocks of grep and map.
        my @got;
        "a" =~ /(a|b)/;
        {
            "b" =~ //;
            {
                "a" =~ //;
                { "b" =~ //; push @got, $1 }
                push @got, $1;
            }
            push @got, $1;
        }
        push @got, $1;
        {
            is("@got", "b a b a", 'empty patterns in nested blocks');
        }

        @got = map { "b" =~ //; $1 } 1, 2;
        push @got, grep { "b" =~ // && $1 eq "b" } "grep";
        is("@got $1", "b b grep a", 'empty patterns in map and grep');
    }

    {
        # /p, and a target in the other encoding
        "x\x{100}ay" =~ /(a|b)/p;
        { "q\x{e9}bz" =~ // }
        is(join(" ", length ${^PREMATCH}, ${^MATCH}, ${^POSTMATCH}, $-[1]),
           "2 a y 2", 'an empty pattern in a block keeps the outer string');
    }

    {
        # A code block that runs the op whose pattern it is part of
        my $r;
        $r = sub {
            my ($n) = @_;
            my $str = "<$n>";
            $str =~ /(\d)(?{ $r->($n - 1) if $n })>/;
            return "$1$'";
        };
        is($r->(3), "3", 'a code block that reruns its own match');
        undef $r;
    }

    {
        # The same patterns in another order, first outside and then in
        # a code block. Each call needs the pattern it asked for.
        my $r;
        $r = sub {
            my $pat = shift;
            "abc" =~ /$pat/;
            { "x" =~ /(x)/ }
            my $inner = @_ ? $r->(@_) : "";
            return "$1$inner";
        };
        my $got = $r->("(a)", "(b)", "(c)");
        "y" =~ /y(?{ $got .= " " . $r->("(b)", "(c)", "(a)", "(b)") })/;
        is($got, "abc bcab", 'recursion with other patterns in a code block');
        undef $r;
    }

    {
        # Looking for captures to keep must not read the target again.
        package Counter {
            sub TIESCALAR { my $count = 0; bless \$count }
            sub FETCH { ${$_[0]}++ . "x" }
        }
        tie my $target, "Counter";
        my $r;
        $r = sub {
            my ($n) = @_;
            $target =~ /(\d)/;
            return ($n ? $r->($n - 1) : "") . $1;
        };
        is($r->(3), "3210", 'a tied target is read once for each match');
        undef $r;
    }

    {
        # The match in a statement with a "while" modifier belongs to
        # the block around the statement.
        my $r;
        $r = sub {
            my ($str, $recurse) = @_;
            my $n = 0;
            ($str =~ /(\d)/) while $n++ < 2;
            my $before = $1;
            $r->("8") if $recurse;
            return "$before$1";
        };
        is($r->("7", 1), "77", 'recursion after a match with a while modifier');
        undef $r;
    }

    # A statement with a "while", "until" or "for" modifier is part of the
    # block around it. A match in it is in that block too, however the
    # statement is left.

    {
        # The same op matches in one pass of a loop, and then again in the
        # pass that leaves the statement with goto.
        my @got;

        for my $n (7, 8, 9) {
            my $done = 0;
            ("q$n" =~ /(\d)/ and $n > 7 and goto SAME_WHILE), $done++
                while !$done;
          SAME_WHILE:
            push @got, $1;
        }
        is("@got", "7 8 9", 'goto from the body of a "while" statement');

        @got = ();
        for my $n (7, 8, 9) {
            my $done = 0;
            ("q$n" =~ /(\d)/ and $n > 7 and goto SAME_UNTIL), $done++
                until $done;
          SAME_UNTIL:
            push @got, $1;
        }
        is("@got", "7 8 9", 'goto from the body of an "until" statement');

        @got = ();
        for my $n (7, 8, 9) {
            my $done = 0;
            $done++ while "q$n" =~ /(\d)/ && ($n > 7 ? goto SAME_COND : !$done);
          SAME_COND:
            push @got, $1;
        }
        is("@got", "7 8 9", 'goto from the condition of a "while" statement');
    }

    {
        # The same in a bare block, which runs the statement twice
        my ($n, $done) = (7, 0);
        my $got;
        {
          SAME_AGAIN:
            ("q$n" =~ /(\d)/ and $n == 8 and goto SAME_BARE), $done++
                while !$done;
            if ($n == 7) {
                $n    = 8;
                $done = 0;
                goto SAME_AGAIN;
            }

          SAME_BARE:
            $got = $1;
        }

        is($got, 8, 'goto from a "while" statement in a bare block');
    }

    {
        # Falling off the end instead
        my @got;
        for my $n (7, 8, 9) {
            my $done = 0;
            "q$n" =~ /(\d)/, $done++ while !$done;
            push @got, $1;
        }
        is("@got", "7 8 9", 'the end of a "while" statement keeps its match');
    }

    {
        # When another op matched in the block before the statement, the match
        # in the statement is still the later one.
        my @got;

        for my $n (1, 2) {
            "x$n" =~ /(x\d)/;
            ("y$n" =~ /(y\d)/ and goto OTHER_WHILE) while 1;
          OTHER_WHILE:
            push @got, $1;
        }
        is("@got", "y1 y2", 'goto from "while", after another match');

        @got = ();
        {
            "x" =~ /(x)/;
            ("y" =~ /(y)/ and goto OTHER_UNTIL) until 0;
          OTHER_UNTIL:
            push @got, $1;
        }
        is("@got", "y", 'goto from "until", after another match');

        # The same when no match came before it in the block, or at all
        @got = ();
        {
            ("y" =~ /(y)/ and goto FIRST_WHILE) while 1;
          FIRST_WHILE:
            push @got, $1 // "undef";
        }
        "o" =~ /(?<letter>o)/;
        for my $n (1, 2) {
            ("y$n" =~ /(?<letter>y)(\d)/ and goto FIRST_UNTIL) until 0;
          FIRST_UNTIL:
            push @got, "$1$+{letter}$&@-";
        }
        is("@got", "y yyy10 0 1 yyy20 0 1",
           'goto with the first match of a block in the statement');
        is($1, "o", 'and the match from before the block is restored');

        # Out of the replacement of s///e, whose match has captures to keep
        {
            my $string = "q" x 5;
            "x" =~ /(x)/;
            $string =~ s/(q+)/goto SUBST_STATEMENT/e while 1;
          SUBST_STATEMENT:
            $string =~ tr/q/z/;
            is($1, "qqqqq", 'goto out of s///e in a statement');

            "x" =~ /(x)/;
            $string =~ s/z/goto NO_CAPTURE/e while 1;
          NO_CAPTURE:
            is($1, undef, "... when it has no captures either");
            is($&, "z", "... and is the last match");
        }

        # Through two statements, and a block inside the outer one
        @got = ();
        for my $n (1, 2) {
            "x$n" =~ /(x\d)/;
            (
                "y$n" =~ /(y\d)/,
                do {
                    my $lexical = "w$n" =~ /(w\d)/;
                    ("z$n" =~ /(z\d)/ and goto OUT_OF_BOTH) while 1;
                }
            ) while 1;
          OUT_OF_BOTH:
            push @got, $1;
        }
        is("@got", "y1 y2", 'goto out of a statement in the block of another');

        # A "for" modifier makes a loop that restores the match when it ends.
        @got = ();
        {
            "x" =~ /(x)/;
            ("y" =~ /(y)/ and goto OTHER_FOR) for 1;
          OTHER_FOR:
            push @got, $1;
            "z" =~ /(z)/ for 1;
            push @got, $1;
        }
        {
            local $::TODO = 'a "for" modifier has a scope of its own';
            is("@got", "y z", 'goto from "for", and its end, after another match');
        }
    }

    {
        # A pattern that is computed at run time gives the op a new regexp
        # in each pass. When that fails to match, the last match is still the
        # one of the pass before.
        my @got;
        for my $pat (qr/(\d)/, qr/(z)/, qr/(q)/) {
            my $done = 0;
            ("q7" =~ $pat, @got == 1 and goto NEW_PATTERN), $done++
                while !$done;
          NEW_PATTERN:
            push @got, $1 // "undef";
        }
        is("@got", "7 7 q", 'goto after a new pattern has failed to match');
    }

    {
        # The statement calls the sub again after its match. The match before
        # the statement is also run again there.
        my $r;
        $r = sub {
            my ($n) = @_;
            my ($got, $done) = ("", 0);
            "x$n" =~ /(x\d)/;
            (
                "y$n" =~ /(y\d)/ && $n && ($got .= $r->($n - 1)),
                $done++ && goto AFTER_CALL
            ) while 1;
          AFTER_CALL:
            return "$got$1 ";
        };
        is($r->(1), "y0 y0 y1 ", 'goto out of a statement that recursed');
        undef $r;
    }

    {
        # The empty pattern goes with the captures.
        my $got;
        {
            "x" =~ /(.)\z/;
            ("y" =~ /\A(.)/ and goto EMPTY_PATTERN) while 1;
          EMPTY_PATTERN:
            "uv" =~ //;
            $got = $1;
        }
        is($got, "u", 'an empty pattern after goto out of a statement');
    }

    for my $kind (qw(while until for)) {
        # The other ways out leave the block as well, so the match before the
        # block or loop is current again.
        my @got;
        my $sub = sub {
            my ($n) = @_;
            ("r$n" =~ /(r\d)/ and return $1) while $kind eq "while";
            ("r$n" =~ /(r\d)/ and return $1) until $kind ne "until";
            ("r$n" =~ /(r\d)/ and return $1) for 1;
        };

        for my $n (1 .. 3) {
            "x$n" =~ /(x\d)/;
            push @got, $sub->($n), $1;
        }
        is("@got", "r1 x1 r2 x2 r3 x3", qq{return from a "$kind" statement});

        @got = ();
        for my $n (1 .. 3) {
            "x$n" =~ /(x\d)/;
            eval {
                ("d$n" =~ /(d\d)/ and die) while $kind eq "while";
                ("d$n" =~ /(d\d)/ and die) until $kind ne "until";
                ("d$n" =~ /(d\d)/ and die) for 1;
            };
            push @got, $1;
        }
        is("@got", "x1 x2 x3", qq{die in a "$kind" statement});

        @got = ();
        for my $n (1 .. 4) {
            "x$n" =~ /(x\d)/;
          LEFT: {
                ("l$n" =~ /(l\d)/ and $n & 1 ? next LEFT : last LEFT)
                    while $kind eq "while";
                ("l$n" =~ /(l\d)/ and $n & 1 ? next LEFT : last LEFT)
                    until $kind ne "until";
                ("l$n" =~ /(l\d)/ and $n & 1 ? next LEFT : last LEFT) for 1;
            }
            push @got, $1;
        }
        is("@got", "x1 x2 x3 x4",
           qq{next and last out of a bare block in a "$kind" statement});

        @got = ();
        "o" =~ /(o)/;
      LOOP:
        for my $n (1 .. 3) {
            push @got, $1;
            "x$n" =~ /(x\d)/;
            ("l$n" =~ /(l\d)/ and $n < 3 ? next LOOP : last LOOP)
                while $kind eq "while";
            ("l$n" =~ /(l\d)/ and $n < 3 ? next LOOP : last LOOP)
                until $kind ne "until";
            ("l$n" =~ /(l\d)/ and $n < 3 ? next LOOP : last LOOP) for 1;
        }
        is("@got $1", "o o o o",
           qq{next and last out of a loop in a "$kind" statement});
    }

    {
        # An object that goes away as the block is left should see the last
        # match of the block, which is the one in the statement.
        package AtBlockEnd {
            sub DESTROY { push @{ $_[0][0] }, $1 }
        }
        my @got;
        "o" =~ /(o)/;

        for (1) {
            my $obj = bless [\@got], "AtBlockEnd";
            "x" =~ /(x)/;
            ("y" =~ /(y)/ and last) while 1;
        }
        eval {
            my $obj = bless [\@got], "AtBlockEnd";
            "x" =~ /(x)/;
            ("y" =~ /(y)/ and die) while 1;
        };
        sub {
            my $obj = bless [\@got], "AtBlockEnd";
            "x" =~ /(x)/;
            ("y" =~ /(y)/ and return) while 1;
        }->();
        is($1, "o", 'each way out restores the match from before the block');

        is("@got", "y y y", 'a destructor run by last, die and return');

        # Each object sees the last match of its own block.
        @got = ();
        sub {
            my $outer = bless [\@got], "AtBlockEnd";
            "x" =~ /(x)/;
            {
                my $inner = bless [\@got], "AtBlockEnd";
                "w" =~ /(w)/;
                {
                    my $innermost = bless [\@got], "AtBlockEnd";
                    ("y" =~ /(y)/ and return) while 1;
                }
            }
        }->();
        is("@got", "y w x", 'destructors of nested blocks run by return');
    }

    {
        # The body calls the sub that is running, at each match.
        my ($body, $cond);

        $body = sub {
            my ($n) = @_;
            my $str = "a${n}b$n";
            my $got = "";
            $got .= $1 . ($n ? "[" . $body->($n - 1) . "]" : "") . $1
                while $str =~ /([a-z]\d)/g;
            return $got;
        };

        # So does the condition.
        $cond = sub {
            my ($n) = @_;
            my $str = "a${n}b$n";
            my ($got, $inner) = ("", "");
            $got .= "$inner$1"
                while $str =~ /([a-z]\d)/g
                      && ($inner = $n ? "[" . $cond->($n - 1) . "]" : "", 1);
            return $got . $1;
        };

        "o" =~ /(o)/;
        for my $pass (1, 2) {
            is($body->(2),
               "a2[a1[a0a0b0b0]a1b1[a0a0b0b0]b1]a2"
                   . "b2[a1[a0a0b0b0]a1b1[a0a0b0b0]b1]b2",
               "recursion from the body of a statement, run $pass");
            is($cond->(2),
               "[[a0b0b0]a1[a0b0b0]b1b1]a2[[a0b0b0]a1[a0b0b0]b1b1]b2b2",
               "recursion from the condition of a statement, run $pass");
        }
        is($1, "o", 'and the match of the caller is still there');
        undef $body;
        undef $cond;
    }

    {
        # Each way out of a statement, when it has called the sub again
        my ($r, %want);

        $r = sub {
            my ($n, $how) = @_;
            my $got = "";
            for my $pass (1, 2) {
                my $done = 0;
                "m$n$pass" =~ /(m\d\d)/;
                (
                    "k$n$pass" =~ /(k\d\d)/,
                    $got .= $1 . ($n ? "[" . $r->($n - 1, $how) . "]" : "") . $1,
                    $done++,
                    $how eq "last"   ? last
                    : $how eq "next" ? next
                    : $how eq "return" ? return($got)
                    : 0
                ) while !$done;
                $got .= $1;
            }
            return $got;
        };

        my $inner = "k01k01k02k02";
        $want{next} = "k11[$inner]k11k12[$inner]k12";
        $want{last} = $want{return} = "k11[k01k01]k11";
        $inner = "k01k01k01k02k02k02";
        $want{end} = "k11[$inner]k11k11k12[$inner]k12k12";

        "o" =~ /(o)/;
        for my $how (sort keys %want) {
            is($r->(1, $how) . $1, "$want{$how}o",
               "recursion from a statement that is left by $how");
        }
        undef $r;
    }

    {
        # One statement inside another, which is one more in the same block
        my @got;
        for my $n (1, 2) {
            my $i = 0;
            "x$n" =~ /(x\d)/;
            (
                "y$n$i" =~ /(y\d\d)/,
                (
                    do {
                        my $j = 0;
                        "z$n$j" =~ /(z\d\d)/, $j++ while $j < 2;
                        push @got, $1;
                    }
                ),
                push @got, $1
            ) while $i++ < 2;
            push @got, $1;
        }
        is("@got", "z11 y11 z11 y12 y12 z21 y21 z21 y22 y22",
           'a statement in a do block of another');

        # A label inside the outer statement
        @got = ();
        my $i = 0;
        "x" =~ /(x)/;
        (
            "y$i" =~ /(y\d)/,
            do {
                my $lexical;
                ("y$i" =~ /(y\d)/ and goto IN_OUTER) while 1;
              IN_OUTER:
                push @got, $1;
            },
            push @got, $1
        ) while $i++ < 2;
        is("@got $1", "y1 y1 y2 y2 y2", 'goto from the inner to the outer one');
    }

    {
        # A do block is a real one, and its captures end with it. The
        # condition is outside it.
        my @got;
        for my $n (1 .. 3) {
            my $i = 0;
            "x$n" =~ /(x\d)/;
            do {
                "y$n" =~ /(y\d)/;
                push @got, $1;
            } while $i++ < 1;
            push @got, $1;

            $i = 0;
            do {
                "w$n" =~ /(w\d)/;
            } until $i++;
            push @got, $1;
        }
        is("@got", "y1 y1 x1 x1 y2 y2 x2 x2 y3 y3 x3 x3",
           'do {} while and do {} until');

        @got = ();
        for my $n (1 .. 3) {
            my $i = 0;
            "x$n" =~ /(x\d)/;
            do { push @got, $1 } while "c$n$i" =~ /(c\d\d)/ && $i++ < 1;
            push @got, $1;
        }
        is("@got", "x1 c10 c11 x2 c20 c21 x3 c30 c31",
           'a match in the condition of do {} while');

        @got = ();
        for my $n (1 .. 3) {
            "x$n" =~ /(x\d)/;
            do { "y$n" =~ /(y\d)/ and goto LEAVE_DO } while 1;
          LEAVE_DO:
            push @got, $1;
        }
        is("@got", "x1 x2 x3", 'goto out of the block of do {} while');

        @got = ();
        for my $n (7, 8, 9) {
            my $i = 0;
            do { $i++ }
                while "q$n" =~ /(\d)/ && ($n > 7 ? goto LEAVE_COND : $i < 2);
          LEAVE_COND:
            push @got, $1;
        }
        is("@got", "7 8 9", 'goto from the condition of do {} while');
    }

    {
        # The replacement of s///e is a block, and runs other matches.
        my @got;
        for my $n (1, 2) {
            my $i   = 0;
            my $str = "ab";
            "x$n" =~ /(x\d)/;
            (
                $str =~ s/(\w)/my $c = $1; "w$c" =~ m{(w.)}; "$1$c"/ge,
                push @got, "$str:$1"
            ) while $i++ < 1;
            push @got, $1;
        }
        is("@got", "waawbb:b b waawbb:b b", 's///e in a statement');
    }

    {
        # Code blocks that match, and one that runs the statement again
        my @got;
        for my $n (7, 8, 9) {
            my $done = 0;
            ("q$n" =~ /(\d)(?{ "in" =~ m{(i)} })/ and $n > 7 and goto LEAVE_CODE),
                $done++
                    while !$done;
          LEAVE_CODE:
            push @got, $1;
        }
        is("@got", "7 8 9", 'goto after a pattern with a code block');

        my ($depth, @inner, $r) = (0);
        $r = sub {
            my ($str) = @_;
            my @found;
            push @found, $1
                while $str =~ /(\w)(?{
                    if (!$depth) { $depth++; push @inner, $r->("uv"); $depth-- }
                })/g;
            return "@found";
        };
        "o" =~ /(o)/;
        for my $pass (1, 2) {
            @inner = ();
            is(join("|", $r->("ab"), @inner, $1), "a b|u v|u v|o",
               "a code block that runs the statement again, run $pass");
        }
        undef $r;
    }

    {
        # s//.../ must use the last successful pattern each time it runs,
        # not the one it used on its first run.
        my @got;
        for (my @list = ("ab", "cd")) {
            /a/ || /c/;
            s//($&)/;
            push @got, $_;
        }
        is("@got", "(a)b (c)d", 'GH #19907: s//.../ follows the last successful pattern');
    }

    {
        # Falling off the end of a loop body must undo the body's match
        # as next does, so ${^LAST_SUCCESSFUL_PATTERN} and $& revert.
        local $::TODO = "GH #21605";
        my @got;
        "x" =~ /x/;
        for (0, 1) {
            push @got, "${^LAST_SUCCESSFUL_PATTERN}";
            /0/;
            push @got, $&;
        }
        is("@got", "(?^:x) 0 (?^:x) x",
           'GH #21605: a loop iteration restores the outer match when it ends');
    }

    # Parsing of \c\ in an interpolating pattern.

    {
        # In a pattern, \c\ takes the backslash as its character, so a
        # following @a is literal, as it is in "\c\\@a".
        my @a = ("a");
        my $want = "\c\\@a";
        is($want, chr(utf8::unicode_to_native(28)) . '@a',
           'GH #14331: "\\c\\\\@a" in a string is the control character and a literal @a');
        ok($want =~ /^\c\\@a\z/, 'GH #14331: \\c\\ followed by @a in a pattern does not interpolate @a');
    }


    # Various tests for regexes with code blocks interpolated from an
    # array, related to fixing GH #16627.
    #
    # Prior to the fix, some of these tests would wrongly need 'use re
    # "eval"', or would assert fail, or crash, or produce unpredictable
    # results.

    {
        local $" = '-'; # separator when interpolating arrays

        my $pat;

        my $A = 'A';
        my $B = 'B';
        my $C = 'C';
        my $D = 'D';
        my $E = 'E';

        my $a = 'aa';
        my $b = 'bb';
        my $c = 'cc';
        my $d = 'dd';
        my $e = 'ee';

        my @r = (qr/(??{$B})/);

        # array with single element, usually following a literal code block

        like "B",   qr/^@r$/,                   "code in array 1";
        like "AB" , qr/^(??{$A})@r$/,           "code in array 2";
        like "XAB", qr/^X(??{$A})@r$/,          "code in array 3";
        $pat =   qr/^X(??{$A})@r(??{$C})$/;
        like "XABC",    $pat,                    "code in array 4";
        unlike "",      $pat,                    "code in array 4 not 1";
        unlike "XAC",   $pat,                    "code in array 4 not 2";
        unlike "XAbbC", $pat,                    "code in array 4 not 3";

        {
            my $B = 'Q';
            push  @r, qr/(??{$B})/;
        }

        # array with two elements, usually following a literal code block
        #
        like "B-Q",    qr/^@r$/,                  "code in array 5";
        like "AB-Q",   qr/^(??{$A})@r$/,          "code in array 6";
        like "XAB-Q",  qr/^X(??{$A})@r$/,         "code in array 7";
        $pat =   qr/^X(??{$A})@r(??{$C})$/;
        like "XAB-QC",   $pat,                    "code in array 8";
        unlike "",       $pat,                    "code in array 8 not 1";
        unlike "XAC",    $pat,                    "code in array 8 not 2";
        unlike "XAB-BC", $pat,                    "code in array 8 not 3";

        # Simple overload package which returns a lower-cased version
        # of a concatenated string, with a '=' used to join

        package LcConcat {
            use overload
                '""' => sub { ${$_[0]} },
                '.' =>  sub {
                                my ($x, $y) = @_[ $_[2] ? (1,0) : (0,1) ];
                                my ($xx, $yy) = ("$x", "$y");
                                lc("$xx=$yy");
                            }
                ;
        }

        my $r = qr/(??{$E})/;
        bless $r, 'LcConcat';

        # Overloading concatenation converts literal compile-time code
        # blocks into run-time recompiled affairs, so need to enable eval
        use re 'eval';

        # First, use an overloaded *scalar* to establish baseline
        # behaviour (i.e. not yet using an array of scalars).
        # Note that the overloaded concatenation converts everything in
        # the pattern to its left to lowercase, so (??{$B}) becomes
        # (??{$b}) etc.

        like "=ee",     qr/^$r$/,                  "code in array 9";
        {
            no re 'eval';
            eval q{my $x = qr/^$r$/; 1};
            like $@, qr/Eval-group not allowed/,   "code in array 9 - err";
        }
        like "aa=ee",   qr/^(??{$A})$r$/,          "code in array 10";
        like "xaa=ee",  qr/^X(??{$A})$r$/,         "code in array 11";
        $pat = qr/^X(??{$A})$r(??{$C})$/;
        like "xaa=eeC",  $pat,                     "code in array 12";
        unlike "",       $pat,                     "code in array 12 not 1";
        unlike "XA=EC",  $pat,                     "code in array 12 not 2";

        # Then add an overloaded scalar to an *array* to see if it's
        # still handled ok by the array interpolation code

        push @r, $r;

        like "bb-bb-=ee",     qr/^@r$/,            "code in array 13";
        {
            no re 'eval';
            eval q{my $x = qr/^@r$/; 1};
            like $@, qr/Eval-group not allowed/,   "code in array 13 - err";
        }
        like "aabb-bb-=ee",   qr/^(??{$A})@r$/,    "code in array 14";
        like "xaabb-bb-=ee",  qr/^X(??{$A})@r$/,   "code in array 15";
        $pat = qr/^X(??{$A})@r(??{$C})$/;
        like "xaabb-bb-=eeC",  $pat,               "code in array 16";
        unlike "",             $pat,               "code in array 16 not 1";
        unlike "XAB-B-=EC",    $pat,               "code in array 16 not 2";

    }

    {
        # GH #24614
        # On an anchored patten with utf8 fixed substring, where there is
        # no equivalent non-utf8 substring which can be compared to a
        # non-utf8 pattern, abandon intuit rather than trying to use a
        # non-existent substr. It was necessary to run the match twice to
        # trigger the bug, as the sub-optimal way intuit works meant that
        # wasn't trying on the first iteration.

        for my $i (1..2) {
            ok("pqrs" !~ m{^\x{100}.+?AB}, "GH #24614 iter $i");
        }
    }


    {
        # Test the super-linear cache (SLC)

        # Use the minimum countdown before enabling the cache, to ensure
        # the cache is being exercised wherever possible:
        local ${^RE_SUPERLINEAR_CACHE_DELAY} = 1;

        for my $rx (qr/^.*((?|(a)|(b))+a)*\1/,
                    qr/^.*(?<cap>(?:a|b)+a)*\k<cap>/)
        {
            # The first visit can fail to find an active capture, while
            # backtracking can return to the same offset with one set.
            for my $delay (-1, 0, 1) {
                local ${^RE_SUPERLINEAR_CACHE_DELAY} = $delay;
                my @got = "aaaabc" =~ $rx ? ($&, $1) : ();
                is("@got", "aaaa aa", "SLC delay $delay with $rx");
            }
        }

        {
            # The lazy star first leaves group 1 unset. On retry it
            # captures the empty string, so the backreference can match.
            no warnings 'regexp';
            for my $case (
                [qr/()*?(a()*)+(?|(b)|(\1))/, "ax",  "a"],
                [qr/(?<x>)*?(a+)+\k<x>/,     "aaa", "aaa"],
            ) {
                my ($rx, $subject, $expected) = @$case;
                for my $delay (-1, 0, 1) {
                    local ${^RE_SUPERLINEAR_CACHE_DELAY} = $delay;
                    my $got = $subject =~ $rx ? "$& $-[1]..$+[1]" : "no match";
                    is($got, "$expected 0..0", "SLC delay $delay with $rx");
                }
            }
        }

        # RT #79152
        # Test the super-linear cache against nested quantifiers.
        # See perlreguts for an explanation of why outer quantifiers
        # with a minimum of 2 or more should disable the cache.

        ok("xayxay" =~ /^.*(x(a|bc)*y){2,}/,  'SLC RT #79152 1');
        is($&, "xayxay",                      'SLC RT #79152 1 $&');

        ok("xayxay" =~ /^.*(x(a|bc)*y){2,3}/, 'SLC RT #79152 2');
        is($&, "xayxay",                      'SLC RT #79152 2 $&');

        ok("xayxayxayxayZ"
          =~ /^.*?(x(a|bc)*y){2,3}Z/,         'SLC RT #79152 3');
        is($&, "xayxayxayxayZ",               'SLC RT #79152 3 $&');

        # This tested a bug in the positive part of the SLC, which
        # no longer exists; but might as well keep the test.
        ok("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            =~ /^(a*?)(?!(a{6}|a{5})*$)/,     'SLC +ve');
        is($+[1], "12",                       'SLC +ve $+[1]');

        # Test running a nested external sub-pattern: the inner pattern
        # should run with any caches disabled.

        my $inner_qr = qr/(x(a|bc)*y)/;
        ok("xayxay" =~ /^.*(??{ $inner_qr }){2,3}/, 'SLC nested qr');
        is($&, "xayxay",                            'SLC nested qr $&');

        # The presence of non-regular items such as back-references should
        # disable setting the cache for any WHILEMs to the left of the
        # non-regular item.

        ok( "aaabbbaa"
          =~ /^
                (a+)       # a
                ([ab]+)*   # aabbb
                (
                    \g{1}  # a
                    |
                    cccc
                )
                [az]       # a
            $/x,
            "SLC backref"
        );

        # Multiple quantifiers. Only the middle one goes super-linear:
        # check that having a cache per quantifier works ok when not
        # all caches gets enabled.

        ok("aa;bbbbbbbbbbbbbbbbbbbb;cc"
            =~ /^(aa?)*;(bb?)*bbbbbbbbbbbbbbbbbb;(cc?)*$/, "SLC multi");

        # (?(cond)yes|no)
        # The first cond at position 4 will try to match "xyz". This
        # failure should *not* be cached, to allow a later cond to match
        # "bcd" at that position.

        my $count = 0;
        ok("aaaabcd" =~ /^(aa?)*(?(?{$count++})bcd|xyz)/, "SLC cond");
        is($&, "aaaabcd",                                 'SLC cond $&');
    }

    {
        # github #21661
        fresh_perl_is(<<'PROG', <<'EXPECT', {}, "double-free on fatal warn with existing error");
use warnings FATAL => qw(all);
/() {}/X;
PROG
Unknown regexp modifier "/X" at - line 2, at end of line
Unescaped left brace in regex is passed through in regex; marked by <-- HERE in m/() { <-- HERE }/ at - line 2.
Execution of - aborted due to compilation errors.
EXPECT
        fresh_perl_is(<<'PROG', "", {}, "leak if __WARN__ handler dies");
use warnings;
local $SIG{__WARN__} = sub { die; };
eval "qr/()x{/;" for 1..10;
PROG
    }

    {   # GH 16894 Fixed by acababb42be12ff2986b73c1bfa963b70bb5d54e
        "abab" =~ /(?:[^b]*(?=(b)|(a))ab)*/;
        is($1, undef, "GH #16894");
    }

    {   # GH #24336
        fresh_perl_is(<<~'PROG', "", {}, "Parses ambiguous array vs subscript correctly");
            my $foo = "whatever";
            $foo =~ s{^$foo[/\\]?}{};
            print $foo, "\n";
            PROG
    }

    {   # GH 24339
        fresh_perl_is(<<~'PROG', "", {}, "intuit_more bug compiles");
        use strict;
        my ($prevDecade, $decade, $year) = (0, 1, 2);
        qr/\A(?:1[0-9][0-9]{2}|20[0-$prevDecade][0-9]|20$decade[0-$year])\Z/o;
        PROG
    }

    {
        my @got = "ababc" =~ /(?:(*ACCEPT)|(?:ab){1,3}c)/g;
        is("@got", " ababc ", "(*ACCEPT) that matches too little does not end a later CURLYM");
    }

    {   # GH 16250
        fresh_perl_is(<<~'PROG', "undef:de567\nundef:de567", {}, "content in capture buffer");
        "abcde5678" =~ / b (*pla:.*(*plb:(*plb:(.{4}))? (.{5})).$)/x;
        print $1 // "undef", ":", $2 // "undef", "\n";
        "abcde5678" =~ / b .* (*plb:(*plb:(.{4}))? (.{5}) ) .$ /x;
        print $1 // "undef", ":", $2 // "undef", "\n";
        PROG
    }

    {   # GH #14331: \c\ is a single unit, control-backslash, so the
        # character after it starts something new.  Each pattern below
        # should match the string written the same way.
        my $fs = chr utf8::unicode_to_native(28);
        my @a = ("A");
        my $x = "X";
        my $r;

        # In a string the lexer already treats \c\ as one unit.

        is("\c\@a", "${fs}A", 'GH #14331: "\\c\\@a" interpolates @a');
        is("\c\$x", "${fs}X", 'GH #14331: "\\c\\$x" interpolates $x');
        is("\c\\$x", "$fs\$x", 'GH #14331: "\\c\\\\$x" has a literal $x');
        is("\c\Ufoo", "${fs}Ufoo", 'GH #14331: "\\c\\Ufoo" has no case change');
        is("\c\\", "$fs\\", 'GH #14331: "\\c\\\\" ends in a backslash');
        is("\c\\\\", "$fs\\\\", 'GH #14331: "\\c\\\\\\\\" ends in two backslashes');

        (my $tr = "$fs\@") =~ tr/\c\@/xy/;
        is($tr, "xy", 'GH #14331: tr/\\c\\@/xy/ has a literal @');

        (my $rhs = "z") =~ s/z/\c\@a/;
        is($rhs, "${fs}A", 'GH #14331: \\c\\@a in a replacement interpolates @a');
        ($rhs = "z") =~ s/z/\c\\@a/;
        is($rhs, "$fs\@a", 'GH #14331: \\c\\\\@a in a replacement has a literal @a');

        # Pattern cases that come out the same either way.

        like($fs, qr/^\c\$/, 'GH #14331: \\c\\ then $ at the end is an anchor');
        like("$fs]", qr/^[\c\]]\z/, 'GH #14331: [\\c\\] is a class');
        $r = 0;
        ok(eval q{ "\c]]" =~ /^[\c]](?{ $r = 1 })]\z/ } && $r,
           'GH #14331: [\\c]] ends the class at the second bracket') or diag $@;
        like("x{a})", qr/^x\(?{a}\)\z/, 'an escaped paren in m// does not start a code block');

        # A pattern should agree with the string for each of these.

        like("\c\@a", qr/^\c\@a\z/, 'GH #14331: \\c\\@a in a pattern interpolates @a');
        like("\c\\@a", qr/^\c\\@a\z/, 'GH #14331: \\c\\\\@a in a pattern has a literal @a');
        like("\c\$x", qr/^\c\$x\z/, 'GH #14331: \\c\\$x in a pattern interpolates $x');
        like("\c\\$x", qr/^\c\\$x\z/, 'GH #14331: \\c\\\\$x in a pattern has a literal $x');
        like("\c\@a", qr/^\c\@a\z/x, 'GH #14331: \\c\\@a under /x interpolates @a');
        like("\c\Ufoo", qr/^\c\Ufoo\z/, 'GH #14331: \\c\\Ufoo in a pattern has no case change');

        (my $lhs = "\c\\@a") =~ s/^\c\\@a\z/R/;
        is($lhs, "R", 'GH #14331: s/\\c\\\\@a/.../ has a literal @a');

        # The lexer tracks [...] to find code blocks, so it has to see where
        # a class starts and ends.  A wrong guess hides the code block or
        # parses text inside a class as code.

        $r = 0;
        ok(eval q{ $fs =~ /^\c\(?{ $r = 1 })/ } && $r,
           'GH #14331: \\c\\ then a code block runs the code block') or diag $@;
        $r = 0;
        ok(eval q{ "$fs]" =~ /^[\c\](?{ $r = 1 })]\z/ } && $r,
           'GH #14331: [\\c\\] ends the class before a code block') or diag $@;
        $r = 0;
        ok(eval q{ "$fs]" =~ m'^[\c\](?{ $r = 1 })]\z' } && $r,
           "GH #14331: m'[\\c\\]' ends the class before a code block") or diag $@;
        ok(eval q! "$fs(" =~ /^\c\[(?{]\z/ !,
           'GH #14331: \\c\\[ starts a class') or diag $@;

        # In m'' too an escape is one unit, so an escaped # under /x does
        # not start a comment for the lexer.

        $r = 0;
        ok(eval q{ "#" =~ m'^\#(?{ $r = 1 })'x } && $r,
           "an escaped hash in m'' under /x does not hide a code block") or diag $@;

        # Likewise an escaped ( in m'' does not start a code block, so
        # \(?{a}\) is an optional ( followed by literal text, as in m//.

        ok(eval q{ "x({a})" =~ m'^x\(?{a}\)\z' },
           "an escaped paren in m'' does not start a code block") or diag $@;

        # The character after any \c is its operand, never interpolation,
        # case-change, bracket or comment syntax, as in a string.
        # \c$ and \c# warn that a plain letter is clearer.

        no warnings 'syntax';

        like("\c@a", qr/^\c@a\z/, 'GH #14331: \\c@a in a pattern is NUL then "a"');
        like("\c$x", qr/^\c$x\z/, 'GH #14331: \\c$x in a pattern does not interpolate');

        $r = 0;
        ok(eval q{ "\c[" =~ /^\c[(?{ $r = 1 })/ } && $r,
           'GH #14331: \\c[ does not start a class') or diag $@;
        $r = 0;
        ok(eval q{ "\c#" =~ /^\c#(?{ $r = 1 })/x } && $r,
           'GH #14331: \\c# under /x does not start a comment') or diag $@;
        $r = 0;
        ok(eval q{ "\c#" =~ m'^\c#(?{ $r = 1 })'x } && $r,
           "GH #14331: \\c# in m'' under /x does not start a comment") or diag $@;

        # A case-change escape after \c is its operand too.  Inside \Q the
        # pattern text is quoted as written, so \c\E there is literal and
        # does not end \Q, as in "\Qa.b\c\E.c".

        like("a\c\Qxb", qr/^a\c\Q.b/, 'GH #14331: \\c\\Q in a pattern is not a quote escape');
        like('a.b\c\E.c', qr/^\Qa.b\c\E.c/, 'GH #14331: \\c\\E inside \\Q does not end it');
        unlike('a.b\cXc', qr/^\Qa.b\c\E.c/, 'GH #14331: text after \\c\\E inside \\Q stays quoted');
    }

    {
        fresh_perl_is(<<~'PROG', "ok", {}, "flattened branches don't overflow U16_MAX offset");
        my $b = "b" x 150000;
        my $c = "c" x 150000;
        print "ok" if "1a" =~ /^(?:(?:\da|$b)|$c)/;
        PROG
    }

    {
        my $spans = sub {
            my ($subject, $re, $start) = @_;
            pos($subject) = $start;
            my @got;
            while ($subject =~ /$re/g) {
                push @got, "$-[0]-$+[0]";
                last if @got == 6;
            }
            return "@got";
        };
        is($spans->('xxx', qr/x|cc\G/, 1), '1-2 2-3',
           'a branch without \G starts at pos or later');
        is($spans->('xxx', qr/.\Gz|x/, 1), '1-2 2-3',
           'a failed branch does not let a later branch start before pos');
        is($spans->('xxx', qr/x(*ACCEPT)|cc\G/, 1), '1-2 2-3',
           'ACCEPT cannot return an earlier match without \G');
        is($spans->('xxx', qr/(?=.\G)z|x/, 1), '1-2 2-3',
           'a failed branch does not retain \G from a successful lookahead');
        is($spans->("\x{100}aa", qr/.|c\G/, 1), '1-2 2-3',
           'a branch without \G starts at pos in a UTF-8 string');
    }

    {
        ok("aaa" =~ /^(a+)+$(?(?{ length($1) == 1 })|(*FAIL))/,
           "code after the end anchor can require a shorter last iteration");
        is($1, "a", "the condition saw the last iteration");
    }

    {
        # A //g match that fails keeps the captures of the previous match
        # of the same pattern, including $+ and $^N. The postfix loop
        # keeps that match in scope.
        my $s = "bbz";
        1 while $s =~ /(?:(?<x>a)|(?<x>b))(?!z)/g;
        is(join("/", map { $_ // "-" } $&, $2, $+, $^N, $+{x}, $-[2]),
           "b/b/b/b/b/0", 'failed //g match keeps the previous captures');
    }

    {
        # Cross several slabs of backtracking states. On each fooxybc
        # the first branch captures x and y before failing. The second
        # branch needs both values from the preceding foobca.
        my $subject = 'foobcafooxybc' x 256;
        for my $limit (65536, -1) {
            local ${^RE_TRIE_MAXBUF} = $limit;
            my $rx = qr/\A(?:foo(.)(.)a|foo..\1\2|bar)+\z(?#trie limit $limit)/;
            is($subject =~ $rx ? "$1$2" : 'no match', 'bc',
               "restore repeated captures across slabs, trie limit $limit");
        }
    }

    {
        # The suffix records which of A, B and C have a value. A semicolon
        # ends the middle iteration and a colon ends the outer one. X skips
        # the inner repeat altogether, so only an enclosing clear capture
        # mode can clear the previous values there.
        my @modes = ('?:', '*retain_capture_mode:', '*clear_capture_mode:');
        my @suffix = qw(DFH DFI DGH DGI EFH EFI EGH EGI);
        my $check = '(?(1)D|E)(?(2)F|G)(?(3)H|I)';
        for my $outer (@modes) {
            for my $middle (@modes) {
                for my $inner (@modes) {
                    my $rx = qr/\A
                        ($outer
                            ($middle (?: ($inner (?:(A)|(B)|(C)) )+ | X )
                                $check ;
                            )+ :
                        )+
                        \z/x;

                    my $clear_outer = $outer eq '*clear_capture_mode:';
                    my $clear_middle = $middle eq '?:' ? $clear_outer
                                       : $middle eq '*clear_capture_mode:';
                    my $clear_inner = $inner eq '?:' ? $clear_middle
                                      : $inner eq '*clear_capture_mode:';
                    my $new_block = $clear_outer || $clear_middle;

                    for my $case (
                        ['AB',       $clear_inner ? 'EFI' : 'DFI'],
                        ['ABC',      $clear_inner ? 'EGH' : 'DFH'],
                        ['CBA',      $clear_inner ? 'DGI' : 'DFH'],
                        ['ADGI;X',   $clear_middle ? 'EGI' : 'DGI'],
                        ['ADGI;:X',  $new_block ? 'EGI' : 'DGI'],
                        ['ADGI;B',   $clear_middle || $clear_inner ? 'EFI' : 'DFI'],
                        ['ADGI;:B',  $new_block || $clear_inner ? 'EFI' : 'DFI'],
                    ) {
                        my ($prefix, $want) = @$case;
                        my @got = grep { "$prefix$_;:" =~ $rx } @suffix;
                        is("@got", $want, "$outer $middle $inner after $prefix");
                    }
                }
            }
        }

        # A subpattern call uses the mode at the definition. The repeat
        # after the call still uses the caller's mode.
        for my $def (@modes) {
            for my $call (@modes) {
                my $rx = qr/\A
                    (?(DEFINE) ($def (?<target> (?:x(1)|b(?(2)Y|N))+ )))
                    ($call (?&target) (?:z(2)|c(?(3)Y|N))+ )
                    \z/x;
                my $first = $def eq '*clear_capture_mode:' ? 'N' : 'Y';
                my $last = $call eq '*clear_capture_mode:' ? 'N' : 'Y';
                my @got = grep { /$rx/ } qw(x1bYz2cY x1bYz2cN x1bNz2cY x1bNz2cN);
                is("@got", "x1b${first}z2c$last", "definition $def called from $call");
            }
        }
    }

    SKIP: {
        skip "no re-debug under miniperl" if is_miniperl;
        # The debug dump marks a CURLYN or CURLYM in clear capture mode.
        my $dump = qr/ CURLYN\[1\]<clear>\{1,INFTY\} .*
                       CURLYM\[1\]\{1,INFTY\} .*
                       CURLYM\[1\]<clear>\{1,INFTY\} /sx;
        fresh_perl_like(<<'PROG', $dump,
use re qw(Debug DUMP);
qr/\A(*clear_capture_mode:(a))+\z/;
qr/\A(ab)+\z/;
qr/\A(*clear_capture_mode:(ab))+\z/;
PROG
            {}, 'debug dump marks CURLYN and CURLYM in clear capture mode');
    }

    {
        # In clear capture mode an iteration starts with its capture
        # unset, so $^N falls back to the capture closed before it.
        my @seen;
        "xaabb" =~ m{\A(x)(*clear_capture_mode:((*{push @seen, $^N // "-"})..){2})\z};
        is("@seen", "x x", '$^N in a clear capture mode CURLYM');
        @seen = ();
        "xaabb" =~ m{\A(x)(*clear_capture_mode:((?{push @seen, $^N // "-"})..){2})\z};
        is("@seen", "x x", '... and in the general loop');
    }

    {
        # A CURLYM sets its capture once, before the rest of the pattern,
        # unless something in the pattern can read it while the body
        # repeats. These bodies read the previous iteration's value.
        my $seen = '';
        ok("aaa" =~ m{^(a(*{ $seen .= defined $1 ? $1 : "u" }))+}
               && $seen eq "uaa",
           'a code block in a fixed-width repeat sees the last iteration');
        ok("aabb" =~ /^((?(1)b|a)[ab])+$/ && $1 eq "bb",
           'a conditional in a fixed-width repeat sees the last iteration');
        ok("abb" !~ /^((?!\1)[ab])+$/ && "aba" =~ /^((?!\1)[ab])+$/,
           'a backreference in a lookahead in the repeat sees it too');
        ok("ababab" =~ /^(ab)+$/ && $1 eq "ab" && $-[1] == 4,
           'a fixed-width repeat sets its capture from the last iteration');
        ok("abab" =~ /^(ab)+ab$/ && $-[1] == 0,
           'same after backtracking an iteration');
    }

    {
        # Undoing captures across a deferred pattern and nested matches
        my $spans = sub {
            my ($subject, $rx) = @_;
            return 'no match' unless $subject =~ $rx;
            return join ' ', map { defined $-[$_] ? "$-[$_]..$+[$_]" : '-' }
                             0 .. $#+;
        };

        # A deferred pattern in an assertion must give back its captures
        # the same way as the same pattern written inline.
        for my $subject (qw(ab abab aabab abba bab abcab)) {
            is($spans->($subject, qr/\A(?:(?!(??{ '(b)(a)' }))([ab]))+\z/),
               $spans->($subject, qr/\A(?:(?!(?:b)(?:a))([ab]))+\z/),
               "deferred pattern in a negative lookahead on $subject");
            is($spans->($subject, qr/\A(?:(?=(??{ '(a)(b)' }))([ab])|(b))+\z/),
               $spans->($subject, qr/\A(?:(?=(?:a)(?:b))([ab])|(b))+\z/),
               "deferred pattern in a positive lookahead on $subject");
            is($spans->($subject, qr/\A(?:(?>(??{ '(a)(b)?' }))(a)|(a)|(b))+\z/),
               $spans->($subject, qr/\A(?:(?>(?:a)(?:b)?)(a)|(a)|(b))+\z/),
               "deferred pattern in an atomic group on $subject");
        }

        # Matches run from code blocks keep their captures apart from
        # those of the outer match.
        for my $subject (qw(ab abab aabb abcab), 'ab' x 50) {
            is($spans->($subject, qr/\A(?:(a)(?{ "xy" =~ m{(.)(?:(.)|z)+} })
                                      |(b)(?{ ("pq" x 30) =~ m{\A(?:(p)|(q))+\z} })
                                      |ab)+\z/x),
               $spans->($subject, qr/\A(?:(a)|(b)|ab)+\z/),
               "nested matches inside a repeat on $subject");
        }

        # Die from a nested match after the outer match has written more
        # captures than fit on the C stack, then match again.
        my $subject = 'ab' x 100;
        my $seen = 0;
        my $ok = eval {
            $subject =~ /\A(?:(a)|(b)(?{
                "x" =~ m{(x)(?{ die "boom\n" if ++$seen > 40 })}
            }))+\z/x;
            1;
        };
        is($ok ? 'lived' : $@, "boom\n", 'die inside a nested match');
        is($spans->($subject, qr/\A(?:(a)|(b))+\z/), '0..200 198..199 199..200',
           'the next match after the die is unaffected');
    }

    {
        # A repeated branch reset leaves several of a number's captures
        # set. The number refers to the one set last.
        my @list = "ab" =~ /\A(?|(a)|(b))+\z/;
        is("@list", "b", 'list context returns the alias set last');

        "ab" =~ /\A(?|(a)|(b))+\z/;
        is("@{^CAPTURE}", "b", '@{^CAPTURE} gives the alias set last');

        "ab" =~ /\A(?|(?<x>a)|(?<x>b))+\z/;
        is(join(",", @{$-{x}}), "b", '%- lists a shared number once');

        "b" =~ /(?|(?<x>a)|(b))/;
        is(join(",", @{$-{x}}), "b", '%- includes an unnamed alternative');

        "b" =~ /(?|(?<x>a)|(?<y>b))/;
        is(join(",", sort keys %+), "x,y", 'both aliases appear in %+');
        is(join(",", @{$-{x}}, @{$-{y}}), "b,b", 'both aliases appear in %-');

        "ac" =~ /(?|(a)(?<x>b)|(?<x>a)(c))/;
        is($+{x}, "c", '%+ follows the first occurrence of the name');
        is(join(",", @{$-{x}}), "c,a", '%- lists logical numbers in pattern order');

        "cd" =~ /(?|(?<x>a)(?<x>b)|(?<x>c)(?<x>d))/;
        is(join(",", @{$-{x}}), "c,d", '%- skips nonadjacent aliases');

        "b" =~ /(?<x>a)?(?|(?<x>b)|(?<x>c))/;
        is(join(",", map { $_ // "undef" } @{$-{x}}), "undef,b",
           '%- keeps a slot for each unset number');

        # A read-only subject that cannot be shared is matched in place,
        # and %+ then checks a name without fetching its text.
        my $ro = "b" x 12;
        substr($ro, 0, 1) = "b";
        Internals::SvREADONLY($ro, 1);
        $ro =~ /(?|(?<x>a)|(b))/g;
        is(join("/", $+{x} // "-", 0 + exists $+{x}, keys %+), "b/1/x",
           'exists in %+ follows a name to a capture without one');

        (my $subst = "ab ba") =~ s/(?|(a)|(b))+/<$1>/g;
        is($subst, "<b> <a>", 's///g sees the alias set last');
    }

    {
        # A deferred pattern starts with none of its captures set, even
        # when the pattern was matched before, so a capture that a repeat
        # skips is unset.
        my $qr = qr{(a)?(b)(?(1)Y|N)};
        "abY" =~ $qr;
        for my $rx (qr/\A(??{ $qr })\z/,
                    qr/\A(??{ '(a)?(b)(?(1)Y|N)' })\z/,
                    qr/\A(??{ qr{(?<n>a)?(b)(?(<n>)Y|N)} })\z/)
        {
            ok("bN" =~ $rx, "skipped capture of a deferred pattern is unset");
            ok("bY" !~ $rx, "... so the condition on it is false");
            ok("abY" =~ $rx, "... and a set one is true");
        }
        ok("b" !~ /\A(??{ qr{(a)?(b)\1} })\z/,
           'backreference to a skipped capture of a deferred pattern fails');
    }

    {
        # A substitution whose replacement runs the same substitution
        # again keeps the captures of its own match.
        my $subst;
        $subst = sub {
            my ($s, $rx) = @_;
            $s =~ s{$rx}{$subst->("a", $rx) if $& eq "b"; "x"}ge;
            return join "/", map { $_ // "-" } $1, $+, $^N, $-[1], $+[1];
        };
        for my $rx (qr/(?:(a)|(b))+/, qr/(?|(a)|(b))+/) {
            is($subst->("b", $rx), $rx =~ /\?\|/ ? "b/b/b/0/1" : "-/b/b/-/-",
               "recursive s///e keeps its own captures: $rx");
        }
    }

    {
        # The second half reuses the first half's wide characters in
        # reverse order. Each node still has its own bitmap.
        my @wide = map { 0x1000 + 2 * $_ } 0 .. 127;
        my $left  = join "", map { sprintf '[a\x{500}\x{%X}]', $_ } @wide;
        my $right = join "", map { sprintf '[b\x{500}\x{%X}]', $_ } reverse @wide;
        my $text = join "", map chr, @wide, reverse @wide;
        my $rx = qr/\A$left$right\z/;
        ok($text =~ $rx, "wide characters survive class index growth");
        ok(("a" x 128 . "b" x 128) =~ $rx, "each class keeps its bitmap");
        ok(("b" x 128 . "a" x 128) !~ $rx, "bitmaps are not interchangeable");
        for my $i (0, 15, 16, 31, 32, 63, 64, 127, 128, 255) {
            my $wrong = $text;
            substr($wrong, $i, 1) = chr(ord(substr($text, $i, 1)) ^ 2);
            ok($wrong !~ $rx, "distinct class at position $i");
        }

        # Match a large property twice, then change one of its members.
        my $letters = qr/\A${left}[\p{L}@][\p{L}#][\p{L}\x{2603}]\z/;
        my $prefix = substr($text, 0, 128);
        ok(($prefix . "\@#\x{2603}") =~ $letters,
           "repeated property with different bitmaps and a wider last class");
        ok(($prefix . "\@\x{2603}\x{2603}") !~ $letters,
           "the preceding class does not gain the extra character");

        # A forward call can make the compiler restart after the classes.
        ok(($text . "xx") =~ /\A$left$right(?+1)(x)\z/,
           "a reparse uses the new program's class slots");
    }

    {   # A multi-character fold must not be cut in two by the length limit
        # of a node.  A run of one letter has no place where it could be
        # divided without that risk.  See also t/re/fold_long.t.
        my $sharp_s = uni_to_native("\x{DF}");
        for my $run ([ 's', $sharp_s ], [ 'f', "\x{FB00}" ]) {
            my ($letter, $pair) = @$run;
            for my $length (254 .. 258, 508 .. 512, 1000) {
                my $subject = $pair x ($length / 2)
                            . $letter x ($length % 2);
                utf8::upgrade($subject);
                for my $upgrade (0, 1) {
                    my $literal = $letter x $length;
                    utf8::upgrade($literal) if $upgrade;
                    my $name = "$length times '$letter' as pairs"
                             . ($upgrade ? ", UTF-8 pattern" : "");
                    ok($subject =~ /^$literal$/i, "$name, /i");
                    ok($subject =~ /^$literal$/iu, "$name, /iu");
                }
            }
        }
    }

    {   # Adjacent groups are one literal, and a multi-character fold can
        # match anywhere in it.
        my $sharp_s = uni_to_native("\x{DF}");
        for my $pat ('sss', '(?:ss)s', 's(?:ss)', '(?:s)(?:s)(?:s)',
                     "(?:$sharp_s)s", "s(?:$sharp_s)")
        {
            for my $subject ("s$sharp_s", "${sharp_s}s") {
                for my $upgrade (0 .. 3) {
                    my ($p, $s) = ($pat, $subject);
                    utf8::upgrade($p) if $upgrade & 1;
                    utf8::upgrade($s) if $upgrade & 2;
                    my $name = "/^$pat\$/iu matches $subject";
                    $name =~ s/$sharp_s/<sharp s>/g;
                    ok($s =~ /^$p$/iu, "$name, encodings $upgrade");
                }
            }
        }
    }

    {   # What all alternatives begin with can be taken out of them, but must
        # not then form a fold with the literal before the group.  With the
        # new compiler the literal joins each alternative on purpose, and
        # so the fold matches. If all arms are the same literal, both
        # compilers can join it. Test both pattern encodings.
        my $is_iirex = re::_is_iirex(qr/x/);
        my $sharp_s = uni_to_native("\x{DF}");
        for my $fold ([ 's', 's', $sharp_s ],   [ 's', 't', "\x{FB06}" ],
                      [ 'f', 'i', "\x{FB01}" ], [ 'ff', 'i', "\x{FB03}" ],
                      [ 'f', 'fi', "\x{FB03}" ])
        {
            my ($first, $second, $composed) = @$fold;
            my $subject = "x${composed}a";
            utf8::upgrade($subject);
            my $duplicate = "x$first(?:$second|$second)a";
            for my $pat ("x$first(?:${second}a|${second}b)",
                         "x$first(?:$second|${second}b)a",
                         $duplicate,
                         "x$first(?:(?:${second}a|${second}b))",
                         "x$first(?:)(?:${second}a|${second}b)",
                         "x(?:$first(?:${second}a|${second}b))+")
            {
                my $joins = $is_iirex || $pat eq $duplicate;
                for my $upgrade (0, 1) {
                    my $p = $pat;
                    utf8::upgrade($p) if $upgrade;
                    my $name = "/^$pat/iu" . ($upgrade ? ", UTF-8 pattern" : "");
                    is($subject =~ /^$p/iu ? 1 : 0, $joins ? 1 : 0,
                       "$name " . ($joins ? "matches" : "does not match")
                       . " a fold across the group");
                    ok("X\U$first${second}\EA" =~ /^$p/iu,
                       "$name matches the separate characters");
                }
            }
        }
    }

    SKIP: {
        skip 'No UTF-8 locale', 1 unless defined $utf8_locale;

        fresh_perl_is(<<"SETUP" . <<'PROG', "done", {}, "a long or grouped literal under /il is not cut inside a fold");
            use POSIX qw(LC_CTYPE);
            POSIX::setlocale(LC_CTYPE, '$utf8_locale');
SETUP
            my $sharp_s = chr utf8::unicode_to_native(0xDF);
            for my $fold ([ "ss", $sharp_s ],
                          [ "st", "\x{FB06}" ], [ "ffi", "\x{FB03}" ])
            {
                my ($text, $composed) = @$fold;
                for my $before (246 .. 256) {
                    my $subject = "a" x $before . $composed . "b";
                    utf8::upgrade($subject);
                    my $escaped = join " ",
                                  map { sprintf "\\x{%x}", ord } split //, $text;
                    for my $pat ("a" x $before . $text . "b",
                                 "(?x:" . "a" x $before . " $escaped b)")
                    {
                        $subject =~ /^$pat$/il
                            or print "$before before $text: ",
                                     $pat =~ /x/ ? "escaped" : "plain", "\n";
                    }
                }
                for my $length (254 .. 258, 508 .. 512) {
                    my $run = substr($text, 0, 1);
                    my $pair = $run eq "s" ? $sharp_s : "\x{FB00}";
                    my $subject = $pair x ($length / 2) . $run x ($length % 2);
                    utf8::upgrade($subject);
                    my $literal = $run x $length;
                    $subject =~ /^$literal$/il or print "$length of $run\n";
                }
            }
            for my $literal ("\x{2BC}n", "(?:\x{2BC})n", "\x{2BC}(?:n)") {
                "\x{149}" =~ /^$literal$/il
                    or print "U+149: ", $literal =~ /^\(/ ? "first" : "second",
                             "\n";
            }
            print "done";
PROG
    }

    SKIP: {
        skip "no threads", 1 unless $Config{useithreads} && !is_miniperl();
        fresh_perl_is(<<'PROG', "ab:ab:ab", {},
use threads;
sub capture {
    # Grow the trail past the stack buffer so the next match reuses it.
    ("ab" x 100) =~ /\A(?:(a)|(b))+\z/ or die "match failed";
    return "$1$2";
}
my $before = capture();
my $child = threads->create(\&capture)->join;
print join ":", $before, $child, capture();
PROG
            'each thread keeps its own capture trail');
    }

    {
        my $e = uni_to_native("\x{e9}");
        my $wide = "\x{100}";
        my $allowed;
        my @block_seen;
        my @cases = (
            [ q{/\A(=.)/}, "=$e", "x$wide", "=$e", 1, 'intuition' ],
            [ q{/\A(.) (?{push @block_seen, $1}) (?(?{$allowed})|(?!) )\z/x},
              $wide, 'x', $wide, 1, 'code block' ],
            [ q{/a/p}, "$e" . 'a', "$wide!", $e, 0, 'start class' ],
            [ q{/a+/p}, "$e" . 'a', "$wide!", $e, 0, 'start class run' ],
            [ q{/\r\n?/p}, "$e\r\n", "$wide!", $e, 0, 'optional byte' ],
            [ q{/(?<=a)/p}, "$e" . 'a', "$wide!", "$e" . 'a', 0,
              'literal lookbehind' ],
            [ q{/\A(\s*)\z/u}, "\x{2003}", 'x', "\x{2003}", 1, 'whole whitespace' ],
        );
        for my $case (@cases) {
            my ($pattern, $good, $bad, $expected, $capture, $desc) = @$case;
            my @got;
            # Use one match operator with a literal pattern on both subjects.
            my $program = <<'PROG';
                for my $subject ($good, $bad) {
                    $allowed = !@got;
                    my $matched = $subject =~ PATTERN;
                    push @got, [$matched ? 1 : 0, $capture ? $1 : ${^PREMATCH}];
                }
                1;
PROG
            $program =~ s/PATTERN/$pattern/;
            eval $program or die $@;
            is($got[0][0], 1, "$desc matches the first subject");
            is($got[1][0], 0, "$desc rejects the second subject");
            my $previous = $got[1][1];
            is(utf8::valid($previous) ? $previous : undef, $expected,
               "$desc preserves capture encoding");
        }
        is($block_seen[0], $wide, 'code block sees the current UTF-8 capture');
        is($block_seen[1], 'x', 'code block sees the current byte capture');
    }

    {
        # The captures on each side of a scope belong to the string that
        # was matched there, whatever becomes of the other one.
        my %str = (
            "a byte string"       => "-\xe9b-",
            "a long byte string"  => "-\xe9b-" . "z" x 3000,
            "a UTF-8 string"      => "\x{100}cd\x{e9}",
            "a long UTF-8 string" => "\x{100}cd" . "\x{101}" x 2000,
        );
        my $captures = sub {
            join "|", map { utf8::is_utf8($_) . ":$_" }
                $1, $+{second}, $&, $`, $', ${^PREMATCH}, ${^MATCH}, ${^POSTMATCH};
        };
        my $code = 'sub {
            my ($next) = $_[1];
            $_[0] =~ /([\xe9c])(?<second>\w)/p;
            my $before = $captures->();
            my $inner = $next ? $next->() : "";
            return $before, $captures->(), $inner;
        }';
        my ($same, $other) = map eval($code) || die($@), 1, 2;
        for my $outer (sort keys %str) {
            for my $inner (sort keys %str) {
                my ($expect_inner) = $other->($str{$inner});
                my ($expect_outer) = $other->($str{$outer});
                my @got;

                # the inner string is modified, and then goes away
                my $str = $str{$outer};
                push @got, $same->($str, sub {
                    my $temp = $str{$inner};
                    my @inner = $same->($temp);
                    substr($temp, 0, 3) = "changed";
                    return "@inner[0, 1]";
                });

                # so does the outer one, before the inner match and after
                push @got, $same->($str, sub {
                    $str = $str{$inner};
                    my @inner = $same->($str, sub { substr($str, 0, 3) = "x"; undef $str });
                    return "@inner[0, 1]";
                });

                # both are temporary
                push @got, $same->("$str{$outer}", sub {
                    join " ", ($same->("$str{$inner}"))[0, 1];
                });
                my @expect = ($expect_outer, $expect_outer,
                              "$expect_inner $expect_inner") x 3;
                ok(eq_array(\@got, \@expect),
                   "captures of $outer, with $inner in a recursive call");
            }
        }
    }

    SKIP:
    {
        # Only a tainted pattern makes the captures tainted.
        skip "no taint support", 1 unless $Config{taint_support};
        fresh_perl_is(<<'EOP', <<'EXPECT', { switches => ["-T"] },
use Scalar::Util "tainted";
my $empty = substr $^X, 0, 0;
my $r;
$r = sub {
    my ($pat, $str, @next) = @_;
    $str =~ /$pat/;
    my @got = tainted($1) ? "tainted" : "clean";
    push @got, $r->(@next) if @next;
    push @got, tainted($1) ? "tainted" : "clean";
    return @got;
};
my $pat = "(a)";
print join(" ", $r->($pat, "a", $pat, "a$empty")), "\n";
print join(" ", $r->($pat, "a$empty", $pat, "a")), "\n";
print join(" ", $r->($pat, "a", $pat, "a$empty", $pat, "a")), "\n";
print join(" ", $r->($pat, "a", "(b|a)$empty", "a")), "\n";
print join(" ", $r->("(b|a)$empty", "a", $pat, "a")), "\n";
EOP
clean clean clean clean
clean clean clean clean
clean clean clean clean clean clean
clean tainted tainted clean
tainted clean clean tainted
EXPECT
            "each scope has the taintedness of its own match");
    }

    {
        # Reading the target or the pattern can run the same op with
        # another pattern.
        my $setup = <<'EOP';
use strict; use warnings;
{
    package Value;
    use overload '""' => \&FETCH, fallback => 1;
    sub TIESCALAR { my ($class, @self) = @_; bless \@self, $class }
    sub FETCH {
        my ($self) = @_;
        my $code = @$self > 1 ? pop @$self : undef;
        $code->() if $code;
        return $self->[0];
    }
}
my @compiled;
my %run = (
    'm//'   => sub { $_[0] =~ /$_[1]/ ? "<$1>" : "none" },
    's///'  => sub { $_[0] =~ s/$_[1]/X/r },
    'split' => sub { join ",", split /$_[1]/, $_[0] },
);
sub try {
    my ($name, $pat, $inner, $kind, $first, $read_pat) = @_;
    my $run = $run{$name};
    $run->("abc", "(b)") if $first;
    my @args = ($read_pat ? $pat : "abc", sub {
        $run->("abc", $inner);
        # with the same text as the pattern of the outer run
        push @compiled, map qr/$pat/, 1 .. 5 if $read_pat;
    });
    my $value = bless [@args], "Value";
    tie $value, "Value", @args if $kind eq "tied";
    my $got = $read_pat ? $run->("abc", $value) : $run->($value, $pat);
    print $got eq $run->("abc", $pat) ? "ok" : "not ok: $got", "\n";
}
EOP
        for my $name ('m//', 's///', 'split') {
            for my $kind ("tied", "overloaded") {
                for my $pats ('"(b)", "(c)"', 'qr/(b)/, "(c)"',
                              '"(b)", qr/(z)/', 'qr/(b)/, qr/(c)/')
                {
                    fresh_perl_is("$setup try('$name', $pats, '$kind', \$_) for 0, 1;",
                                  "ok\nok\n", {},
                                  "$name with $pats ($kind target)");
                }
                for my $inner ('"(c)"', 'qr/(z)/') {
                    fresh_perl_is("$setup try('$name', '(b)', $inner, '$kind', \$_, 1) for 0, 1;",
                                  "ok\nok\n", {},
                                  "$name with $inner run by the $kind pattern");
                }
            }
        }
    }

    {
        # Each match has to fetch a tied target once, whether or not the
        # op got a new pattern for this run.
        package FetchCounter {
            sub TIESCALAR { my $count = 0; bless \$count }
            sub FETCH { ${$_[0]}++ }
        }
        my $qr = qr/\d+/;
        my $try = sub {
            tie my $target, 'FetchCounter';
            join ' ', map { $target =~ /$_/ ? $& : 'none' } @_;
        };
        is($try->(('\d+') x 4), '0 1 2 3', 'a tied target and a string');
        is($try->(($qr) x 4),   '0 1 2 3', 'a tied target and a qr//');
        is($try->($qr, ('\d+') x 3), '0 1 2 3',
           'a tied target and a qr//, then a string with the same pattern');
        is($try->('\d+', $qr, $qr, '\d+', '(\d)', $qr), '0 1 2 3 4 5',
           'a tied target and changing patterns');

        tie my $target, 'FetchCounter';
        my @got;
        push @got, $target =~ /$qr/o ? $& : 'none' for 1 .. 4;
        is("@got", '0 1 2 3', 'a tied target and a qr// with /o');
    }

    {
        my @bad;
        for my $offset (0 .. 17) {
            my $line = 'a' x $offset . "\x{3b1}" . 'b' x 35;
            my $text = "$line\n$line";
            my @got = $text =~ /(.{1,32})/g;
            my @want = (substr($line, 0, 32), substr($line, 32)) x 2;
            push @bad, $offset unless "@got" eq "@want";
        }
        is("@bad", '', 'a bounded dot repeat counts a wide character once and stops at newline');
    }

    {
        my $word = "x\N{LATIN SMALL LETTER E WITH ACUTE}";
        utf8::downgrade($word);
        my $rx = qr/$word/;
        my $text = "\x{100}$word$word\n";
        my @spans;
        push @spans, "$-[0]-$+[0]" while $text =~ /$rx/g;
        is("@spans", "1-3 3-5", 'a byte literal finds both UTF-8 match ends');

        ok($text =~ /$word$/, 'the final literal matches before the newline');
        is($+[0], 5, 'the end of a literal with a tail check excludes the newline');

        my @fields = split /$word$/, $text, -1;
        is(join('|', @fields), "\x{100}$word|\n",
           'split uses only the last occurrence of an end-anchored literal');
        ok("x$word\ny" !~ /$word$/, 'an internal newline is not the final anchor');
        ok("x$word\n" !~ /$word\z/, 'a final newline still matters to strict end');
        my $two = "ab\n\n";
        $two =~ s/b\n$/!/;
        is($two, "a!\n", 'the literal can include a newline before the final anchor');
        local $main::REGMARK = 'previous';
        my $marked = qr/(?:x(*MARK:never)){0}word$/;
        ok('word' =~ $marked, 'a zero-repeat mark leaves the literal match intact');
        is($main::REGMARK, 1, 'the successful unmarked path sets the match mark');
    }

    done_testing();
} # End of sub run_tests

1;

#
# ex: set ts=8 sts=4 sw=4 et:
#
