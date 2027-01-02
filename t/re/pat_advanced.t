#!./perl
#
# This is a home for regular expression tests that do not fit into
# the format supported by re/regexp.t.  If you want to add a test
# that does fit that format, add it to re/re_tests, not here.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc(qw '../lib .');
    require './charset_tools.pl';
    skip_all_if_miniperl("miniperl can't load Tie::Hash::NamedCapture, need for %+ and %-");
}

use strict;
use warnings;
use 5.010;
our ($REGMARK, $REGERROR);

sub run_tests;
sub boundaries_are;

$| = 1;

run_tests() unless caller;

#
# Tests start here.
#
sub run_tests {

    {
        my $subject = 'a';
        my @spans;
        push @spans, "$-[0]:$+[0]" while $subject =~ /(*EMPTY)/g;
        is(join(' ', @spans), '0:0 1:1', '(*EMPTY) makes progress with /g');

        local ($REGMARK, $REGERROR) = ('previous mark', 'previous error');
        ok($subject =~ /(*EMPTY)a/, '(*EMPTY) can precede a literal');
        ok($subject !~ /(*E)b/, '(*E) does not make a failing literal match');
        is($REGMARK, 'previous mark', 'empty symbols leave $REGMARK alone');
        is($REGERROR, 'previous error', 'empty symbols leave $REGERROR alone');

        no warnings 'regexp';
        ok($subject =~ /\A(*E)*(*EMPTY){3}(a)\z/, 'empty symbols can repeat');
        is($1, 'a', 'captures after repeated empty symbols are unchanged');
    }

    {
        # Japhy -- added 03/03/2001
        () = (my $str = "abc") =~ /(...)/;
        $str = "def";
        is($1, "abc", 'Changing subject does not modify $1');
    }

  SKIP:
    {
        # The trick is that in EBCDIC the explicit numeric range should
        # match (as also in non-EBCDIC) but the explicit alphabetic range
        # should not match.
        like "\x8e", qr/[\x89-\x91]/, '"\x8e" =~ /[\x89-\x91]/';
        like "\xce", qr/[\xc9-\xd1]/, '"\xce" =~ /[\xc9-\xd1]/';
        like "\xd0", qr/[\xc9-\xd1]/, '"\xd0" =~ /[\xc9-\xd1]/';

        skip "Not an EBCDIC platform", 2 unless ord ('i') == 0x89 &&
                                                ord ('J') == 0xd1;

        # In most places these tests would succeed since \x8e does not
        # in most character sets match 'i' or 'j' nor would \xce match
        # 'I' or 'J', but strictly speaking these tests are here for
        # the good of EBCDIC, so let's test these only there.
        unlike("\x8e", qr/[i-j]/, '"\x8e" !~ /[i-j]/');
        unlike("\xce", qr/[I-J]/, '"\xce" !~ /[I-J]/');
        unlike("\xd0", qr/[I-J]/, '"\xd0" !~ /[I-J]/');
    }

    {
        like "\x{ab}", qr/\x{ab}/,   '"\x{ab}"   =~ /\x{ab}/  ';
        like "\x{abcd}", qr/\x{abcd}/, '"\x{abcd}" =~ /\x{abcd}/';
    }

    {
        my $message = 'bug id 20001008.001 (#4407)';

        my $strasse = "stra" . uni_to_native("\337") . "e";
        my @x = ("$strasse 138", "$strasse 138");
        for (@x) {
            ok(s/(\d+)\s*([\w\-]+)/$1 . uc $2/e, $message);
            ok(my ($latin) = /^(.+)(?:\s+\d)/, $message);
            is($latin, $strasse, $message);
	    ok($latin =~ s/$strasse/straße/, $message);
            #
            # Previous code follows, but outcommented - there were no tests.
            #
            # $latin =~ s/stra\337e/straße/; # \303\237 after the 2nd a
            # use utf8; # needed for the raw UTF-8
            # $latin =~ s!(s)tr(?:aß|s+e)!$1tr.!; # \303\237 after the a
        }
    }

    {
        my $message = 'Test \x escapes';
        ok("ba\xd4c" =~ /([a\xd4]+)/ && $1 eq "a\xd4", $message);
        ok("ba\xd4c" =~ /([a\xd4]+)/ && $1 eq "a\x{d4}", $message);
        ok("ba\x{d4}c" =~ /([a\xd4]+)/ && $1 eq "a\x{d4}", $message);
        ok("ba\x{d4}c" =~ /([a\xd4]+)/ && $1 eq "a\xd4", $message);
        ok("ba\xd4c" =~ /([a\x{d4}]+)/ && $1 eq "a\xd4", $message);
        ok("ba\xd4c" =~ /([a\x{d4}]+)/ && $1 eq "a\x{d4}", $message);
        ok("ba\x{d4}c" =~ /([a\x{d4}]+)/ && $1 eq "a\x{d4}", $message);
        ok("ba\x{d4}c" =~ /([a\x{d4}]+)/ && $1 eq "a\xd4", $message);
    }

    {
        my $message = 'Match code points > 255';
        $_ = "abc\x{100}\x{200}\x{300}\x{380}\x{400}defg";
        ok(/(.\x{300})./, $message);
        ok($` eq "abc\x{100}"            && length ($`) == 4, $message);
        ok($& eq "\x{200}\x{300}\x{380}" && length ($&) == 3, $message);
        ok($' eq "\x{400}defg"           && length ($') == 5, $message);
        ok($1 eq "\x{200}\x{300}"        && length ($1) == 2, $message);
    }

    {
        my $x = "\x{10FFFD}";
        $x =~ s/(.)/$1/g;
        ok ord($x) == 0x10FFFD && length($x) == 1, "From Robin Houston";
    }

    {
        my %d = (
            "7f" => [0, 0, 0],
            "80" => [1, 1, 0],
            "ff" => [1, 1, 0],
           "100" => [0, 1, 1],
        );

        while (my ($code, $match) = each %d) {
            my $message = "Properties of \\x$code";
            my $char = eval qq ["\\x{$code}"];

            is(0 + ($char =~ /[\x80-\xff]/),    $$match[0], $message);
            is(0 + ($char =~ /[\x80-\x{100}]/), $$match[1], $message);
            is(0 + ($char =~ /[\x{100}]/),      $$match[2], $message);
        }
    }

    {
        # From Japhy
	foreach (qw(c g o)) {
	    warning_like(sub {'' =~ "(?$_)"},    qr/^Useless \(\?$_\)/);
	    warning_like(sub {'' =~ "(?-$_)"},   qr/^Useless \(\?-$_\)/);
	}

        # Now test multi-error regexes
	foreach (['(?g-o)', qr/^Useless \(\?g\)/, qr/^Useless \(\?-o\)/],
		 ['(?g-c)', qr/^Useless \(\?g\)/, qr/^Useless \(\?-c\)/],
		 # (?c) means (?g) error won't be thrown
		 ['(?o-cg)', qr/^Useless \(\?o\)/, qr/^Useless \(\?-c\)/],
		 ['(?ogc)', qr/^Useless \(\?o\)/, qr/^Useless \(\?g\)/,
		  qr/^Useless \(\?c\)/],
		) {
	    my ($re, @warnings) = @$_;
	    warnings_like(sub {eval "qr/$re/"}, \@warnings, "qr/$re/ warns");
	}
    }

    {
        my $message = "/x tests";
        $_ = "foo";
        foreach my $pat (<<"        --", <<"        --") {
          /f
           o\r
           o
           \$
          /x
        --
          /f
           o
           o
           \$\r
          /x
        --
	    is(eval $pat, 1, $message);
	    is($@, '', $message);
	}
    }

    {
        my $message = "/o feature";
        sub test_o {$_ [0] =~ /$_[1]/o; return $1}
        is(test_o ('abc', '(.)..'), 'a', $message);
        is(test_o ('abc', '..(.)'), 'a', $message);
    }

    {
        # Test basic $^N usage outside of a regex
        my $message = '$^N usage outside of a regex';
        my $x = "abcdef";
        ok(($x =~ /cde/                  and !defined $^N), $message);
        ok(($x =~ /(cde)/                and $^N eq "cde"), $message);
        ok(($x =~ /(c)(d)(e)/            and $^N eq   "e"), $message);
        ok(($x =~ /(c(d)e)/              and $^N eq "cde"), $message);
        ok(($x =~ /(foo)|(c(d)e)/        and $^N eq "cde"), $message);
        ok(($x =~ /(c(d)e)|(foo)/        and $^N eq "cde"), $message);
        ok(($x =~ /(c(d)e)|(abc)/        and $^N eq "abc"), $message);
        ok(($x =~ /(c(d)e)|(abc)x/       and $^N eq "cde"), $message);
        ok(($x =~ /(c(d)e)(abc)?/        and $^N eq "cde"), $message);
        ok(($x =~ /(?:c(d)e)/            and $^N eq   "d"), $message);
        ok(($x =~ /(?:c(d)e)(?:f)/       and $^N eq   "d"), $message);
        ok(($x =~ /(?:([abc])|([def]))*/ and $^N eq   "f"), $message);
        ok(($x =~ /(?:([ace])|([bdf]))*/ and $^N eq   "f"), $message);
        ok(($x =~ /(([ace])|([bd]))*/    and $^N eq   "e"), $message);
       {ok(($x =~ /(([ace])|([bdf]))*/   and $^N eq   "f"), $message);}
        ## Test to see if $^N is automatically localized -- it should now
        ## have the value set in the previous test.
        is($^N, "e", '$^N is automatically localized');

        # Now test inside (?{ ... })
        $message = '$^N usage inside (?{ ... })';
        our ($y, $z);
        ok(($x =~ /a([abc])(?{$y=$^N})c/                    and $y eq  "b"), $message);
        ok(($x =~ /a([abc]+)(?{$y=$^N})d/                   and $y eq  "bc"), $message);
        ok(($x =~ /a([abcdefg]+)(?{$y=$^N})d/               and $y eq  "bc"), $message);
        ok(($x =~ /(a([abcdefg]+)(?{$y=$^N})d)(?{$z=$^N})e/ and $y eq  "bc"
                                                            and $z eq "abcd"), $message);
        ok(($x =~ /(a([abcdefg]+)(?{$y=$^N})de)(?{$z=$^N})/ and $y eq  "bc"
                                                            and $z eq "abcde"), $message);

    }

  SKIP:
    {
        ## Should probably put in tests for all the POSIX stuff,
        ## but not sure how to guarantee a specific locale......

        my $message = 'Test [[:cntrl:]]';
        my $AllBytes = join "" => map {chr} 0 .. 255;
        (my $x = $AllBytes) =~ s/[[:cntrl:]]//g;
        $x = join "", sort { $a cmp $b }
                      map { chr utf8::native_to_unicode(ord $_) } split "", $x;
        is($x, join("", map {chr} 0x20 .. 0x7E, 0x80 .. 0xFF), $message);

        ($x = $AllBytes) =~ s/[^[:cntrl:]]//g;
        $x = join "", sort { $a cmp $b }
                       map { chr utf8::native_to_unicode(ord $_) } split "", $x;
        is($x, (join "", map {chr} 0x00 .. 0x1F, 0x7F), $message);
    }

    {
        # With /s modifier UTF8 chars were interpreted as bytes
        my $message = "UTF-8 chars aren't bytes";
        my $a = "Hello \x{263A} World";
        my @a = ($a =~ /./gs);
        is($#a, 12, $message);
    }

    {
        no warnings 'digit';
        # Check that \x## works. 5.6.1 and 5.005_03 fail some of these.
        my $x;
        $x = "\x4e" . "E";
        like ($x, qr/^\x4EE$/, "Check only 2 bytes of hex are matched.");

        $x = "\x4e" . "i";
        like ($x, qr/^\x4Ei$/, "Check that invalid hex digit stops it (2)");

        $x = "\x4" . "j";
        like ($x, qr/^\x4j$/,  "Check that invalid hex digit stops it (1)");

        $x = "\x0" . "k";
        like ($x, qr/^\xk$/,   "Check that invalid hex digit stops it (0)");

        $x = "\x0" . "x";
        like ($x, qr/^\xx$/, "\\xx isn't to be treated as \\0");

        $x = "\x0" . "xa";
        like ($x, qr/^\xxa$/, "\\xxa isn't to be treated as \\xa");

        $x = "\x9" . "_b";
        like ($x, qr/^\x9_b$/, "\\x9_b isn't to be treated as \\x9b");

        # and now again in [] ranges

        $x = "\x4e" . "E";
        like ($x, qr/^[\x4EE]{2}$/, "Check only 2 bytes of hex are matched.");

        $x = "\x4e" . "i";
        like ($x, qr/^[\x4Ei]{2}$/, "Check that invalid hex digit stops it (2)");

        $x = "\x4" . "j";
        like ($x, qr/^[\x4j]{2}$/,  "Check that invalid hex digit stops it (1)");

        $x = "\x0" . "k";
        like ($x, qr/^[\xk]{2}$/,   "Check that invalid hex digit stops it (0)");

        $x = "\x0" . "x";
        like ($x, qr/^[\xx]{2}$/, "\\xx isn't to be treated as \\0");

        $x = "\x0" . "xa";
        like ($x, qr/^[\xxa]{3}$/, "\\xxa isn't to be treated as \\xa");

        $x = "\x9" . "_b";
        like ($x, qr/^[\x9_b]{3}$/, "\\x9_b isn't to be treated as \\x9b");

        # Check that \x{##} works. 5.6.1 fails quite a few of these.

        $x = "\x9b";
        like ($x, qr/^\x{9_b}$/, "\\x{9_b} is to be treated as \\x9b");

        $x = "\x9b" . "y";
        like ($x, qr/^\x{9_b}y$/, "\\x{9_b} is to be treated as \\x9b (again)");

        $x = "\x9b" . "y";
        like ($x, qr/^\x{9b_}y$/, "\\x{9b_} is to be treated as \\x9b");

        $x = "\x9b" . "y";
        like ($x, qr/^\x{09b}y$/, "\\x{09b} is to be treated as \\x9b");

        $x = "\x9b";
        like ($x, qr/^[\x{9_b}]$/, "\\x{9_b} is to be treated as \\x9b");

        $x = "\x9b" . "y";
        like ($x, qr/^[\x{9_b}y]{2}$/,
                                 "\\x{9_b} is to be treated as \\x9b (again)");

        $x = "\x9b" . "y";
        like ($x, qr/^[\x{9b_}y]{2}$/, "\\x{9b_} is to be treated as \\x9b");

        $x = "\x9b" . "y";
        like ($x, qr/^[\x{09b}y]{2}$/, "\\x{09b} is to be treated as \\x9b");

    }

    {
        # Between braces an underscore is not part of the number
        no warnings 'digit';
        for my $escape ('\x{4_1}', '\x{_41}', '\x{41_}', '\o{10_1}') {
            ok(chr(0x41) =~ /\A$escape\z/, "/$escape/ is chr(0x41)");
            ok(chr(0x41) =~ /\A[$escape]\z/, "/[$escape]/ is chr(0x41)");
        }
    }

    {
        # ... and that is so for more than one in a row as well
        no warnings 'digit';
        for my $escape ('\x{4__1}', '\x{__4_1__}', '\x{ 4__1 }', '\o{10__1}') {
            ok(chr(0x41) =~ /\A$escape\z/, "/$escape/ is chr(0x41)");
            ok(chr(0x41) =~ /\A[$escape]\z/, "/[$escape]/ is chr(0x41)");
        }
    }

    {
        # Any other character that is not a digit is an error
        for my $case (['\x{6z}',   'hex'], ['\x{z}',   'hex'],
                      ['\x{4 1}',  'hex'], ['\x{0x41}', 'hex'],
                      ['\x{4__z}', 'hex'], ['\o{18}',  'octal'],
                      ['\o{8}',    'octal'], ['\o{1 1}', 'octal'])
        {
            my ($escape, $base) = @$case;
            for my $pattern ($escape, "[$escape]") {
                no warnings 'digit';
                ok(!eval { qr/$pattern/x }, "/$pattern/x does not compile");
                like($@, qr/^Non-$base character in regex/, "... and says why");
            }
        }
    }

    {
        # An underscore that is not between two digits gives a warning, under
        # "use re 'strict'" too
        for my $strict ("", "no warnings 'experimental::re_strict';"
                            . " use re 'strict';")
        {
            for my $escape ('\x{4__1}', '\x{_41}', '\x{41_}', '\o{10__1}') {
                my $type = substr $escape, 1, 1;
                my $matched;
                my @got = capture_warnings(sub {
                    $matched = eval "$strict chr(0x41) =~ /\\A$escape\\z/";
                });
                s{ in regex.*}{}s for @got;
                is(join("; ", $matched ? "matched" : "failed", @got),
                   "matched; Misplaced _ in \\$type\{\}",
                   "$strict /$escape/ is chr(0x41), with a warning");
            }
        }
    }

    {
        # The same in a (?[ ]), which has the rules of "use re 'strict'"
        for my $pattern ('(?[ \x{4__1} ])', '(?[ [\x{41_}] ])') {
            no warnings;
            ok(eval { chr(0x41) =~ /\A$pattern\z/ }, "/$pattern/ is chr(0x41)");
        }
    }

    {
        # With no digits at all \x{} is a NUL, and \o{} an error
        no warnings 'digit';
        my ($set, $octal) = ('(?[ \x{_} ])', '\o{_}');

        ok("\0" =~ /\A\x{_}\z/, '/\x{_}/ is a NUL');
        ok(!eval { qr/$set/ }, '/(?[ \x{_} ])/ does not compile');
        ok(!eval { qr/$octal/ }, '/\o{_}/ does not compile');
        like($@, qr/^Empty \\o\{\} in regex/, "... and says why");
    }

    {
        # High bit bug -- japhy
        my $x = "ab\200d";
        like $x, qr/.*?\200/, "High bit fine";
    }

    {
        # The basic character classes and Unicode
        like "\x{0100}", qr/\w/, 'LATIN CAPITAL LETTER A WITH MACRON in /\w/';
        like "\x{0660}", qr/\d/, 'ARABIC-INDIC DIGIT ZERO in /\d/';
        like "\x{1680}", qr/\s/, 'OGHAM SPACE MARK in /\s/';
    }

    {
        my $message = "Folding matches and Unicode";
        like("a\x{100}", qr/A/i, $message);
        like("A\x{100}", qr/a/i, $message);
        like("a\x{100}", qr/a/i, $message);
        like("A\x{100}", qr/A/i, $message);
        like("\x{101}a", qr/\x{100}/i, $message);
        like("\x{100}a", qr/\x{100}/i, $message);
        like("\x{101}a", qr/\x{101}/i, $message);
        like("\x{100}a", qr/\x{101}/i, $message);
        like("a\x{100}", qr/A\x{100}/i, $message);
        like("A\x{100}", qr/a\x{100}/i, $message);
        like("a\x{100}", qr/a\x{100}/i, $message);
        like("A\x{100}", qr/A\x{100}/i, $message);
        like("a\x{100}", qr/[A]/i, $message);
        like("A\x{100}", qr/[a]/i, $message);
        like("a\x{100}", qr/[a]/i, $message);
        like("A\x{100}", qr/[A]/i, $message);
        like("\x{101}a", qr/[\x{100}]/i, $message);
        like("\x{100}a", qr/[\x{100}]/i, $message);
        like("\x{101}a", qr/[\x{101}]/i, $message);
        like("\x{100}a", qr/[\x{101}]/i, $message);
    }

    {
        use charnames ':full';
        my $message = "Folding 'LATIN LETTER A WITH GRAVE'";

        my $lower = "\N{LATIN SMALL LETTER A WITH GRAVE}";
        my $UPPER = "\N{LATIN CAPITAL LETTER A WITH GRAVE}";

        like($lower, qr/$UPPER/i, $message);
        like($UPPER, qr/$lower/i, $message);
        like($lower, qr/[$UPPER]/i, $message);
        like($UPPER, qr/[$lower]/i, $message);

        $message = "Folding 'GREEK LETTER ALPHA WITH VRACHY'";

        $lower = "\N{GREEK CAPITAL LETTER ALPHA WITH VRACHY}";
        $UPPER = "\N{GREEK SMALL LETTER ALPHA WITH VRACHY}";

        like($lower, qr/$UPPER/i, $message);
        like($UPPER, qr/$lower/i, $message);
        like($lower, qr/[$UPPER]/i, $message);
        like($UPPER, qr/[$lower]/i, $message);

        $message = "Folding 'LATIN LETTER Y WITH DIAERESIS'";

        $lower = "\N{LATIN SMALL LETTER Y WITH DIAERESIS}";
        $UPPER = "\N{LATIN CAPITAL LETTER Y WITH DIAERESIS}";

        like($lower, qr/$UPPER/i, $message);
        like($UPPER, qr/$lower/i, $message);
        like($lower, qr/[$UPPER]/i, $message);
        like($UPPER, qr/[$lower]/i, $message);
    }

    {
        use charnames ':full';
        my $message = "GREEK CAPITAL LETTER SIGMA vs " .
                         "COMBINING GREEK PERISPOMENI";

        my $SIGMA = "\N{GREEK CAPITAL LETTER SIGMA}";
        my $char  = "\N{COMBINING GREEK PERISPOMENI}";

        warning_is(sub {unlike("_:$char:_", qr/_:$SIGMA:_/i, $message)}, undef,
		   'Did not warn [change a5961de5f4215b5c]');
    }

    {
        my $message = '\X';
        use charnames ':full';

        ok("a!"                          =~ /^(\X)!/ && $1 eq "a", $message);
        ok("\xDF!"                       =~ /^(\X)!/ && $1 eq "\xDF", $message);
        ok("\x{100}!"                    =~ /^(\X)!/ && $1 eq "\x{100}", $message);
        ok("\x{100}\x{300}!"             =~ /^(\X)!/ && $1 eq "\x{100}\x{300}", $message);
        ok("\N{LATIN CAPITAL LETTER E}!" =~ /^(\X)!/ &&
               $1 eq "\N{LATIN CAPITAL LETTER E}", $message);
        ok("\N{LATIN CAPITAL LETTER E}\N{COMBINING GRAVE ACCENT}!"
                                         =~ /^(\X)!/ &&
               $1 eq "\N{LATIN CAPITAL LETTER E}\N{COMBINING GRAVE ACCENT}", $message);

    }

    {
        my $message = "Final Sigma";

        my $SIGMA = "\x{03A3}"; # CAPITAL
        my $Sigma = "\x{03C2}"; # SMALL FINAL
        my $sigma = "\x{03C3}"; # SMALL

        like($SIGMA, qr/$SIGMA/i, $message);
        like($SIGMA, qr/$Sigma/i, $message);
        like($SIGMA, qr/$sigma/i, $message);

        like($Sigma, qr/$SIGMA/i, $message);
        like($Sigma, qr/$Sigma/i, $message);
        like($Sigma, qr/$sigma/i, $message);

        like($sigma, qr/$SIGMA/i, $message);
        like($sigma, qr/$Sigma/i, $message);
        like($sigma, qr/$sigma/i, $message);

        like($SIGMA, qr/[$SIGMA]/i, $message);
        like($SIGMA, qr/[$Sigma]/i, $message);
        like($SIGMA, qr/[$sigma]/i, $message);

        like($Sigma, qr/[$SIGMA]/i, $message);
        like($Sigma, qr/[$Sigma]/i, $message);
        like($Sigma, qr/[$sigma]/i, $message);

        like($sigma, qr/[$SIGMA]/i, $message);
        like($sigma, qr/[$Sigma]/i, $message);
        like($sigma, qr/[$sigma]/i, $message);

        $message = "More final Sigma";

        my $S3 = "$SIGMA$Sigma$sigma";

        ok(":$S3:" =~ /:(($SIGMA)+):/i   && $1 eq $S3 && $2 eq $sigma, $message);
        ok(":$S3:" =~ /:(($Sigma)+):/i   && $1 eq $S3 && $2 eq $sigma, $message);
        ok(":$S3:" =~ /:(($sigma)+):/i   && $1 eq $S3 && $2 eq $sigma, $message);

        ok(":$S3:" =~ /:(([$SIGMA])+):/i && $1 eq $S3 && $2 eq $sigma, $message);
        ok(":$S3:" =~ /:(([$Sigma])+):/i && $1 eq $S3 && $2 eq $sigma, $message);
        ok(":$S3:" =~ /:(([$sigma])+):/i && $1 eq $S3 && $2 eq $sigma, $message);
    }

    {
        use charnames ':full';
        my $message = "Parlez-Vous " .
                         "Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais?";

        ok("Fran\N{LATIN SMALL LETTER C}ais" =~ /Fran.ais/ &&
            $& eq "Francais", $message);
        ok("Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais" =~ /Fran.ais/ &&
            $& eq "Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais", $message);
        ok("Fran\N{LATIN SMALL LETTER C}ais" =~ /Fran\Xais/ &&
            $& eq "Francais", $message);
        ok("Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais" =~ /Fran\Xais/  &&
            $& eq "Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais", $message);
        ok("Franc\N{COMBINING CEDILLA}ais" =~ /Fran\Xais/ &&
            $& eq "Franc\N{COMBINING CEDILLA}ais", $message);
        ok("Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais" =~
           /Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais/  &&
            $& eq "Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais", $message);
        ok("Franc\N{COMBINING CEDILLA}ais" =~ /Franc\N{COMBINING CEDILLA}ais/ &&
            $& eq "Franc\N{COMBINING CEDILLA}ais", $message);

        my @f = (
            ["Fran\N{LATIN SMALL LETTER C}ais",                    "Francais"],
            ["Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais",
                               "Fran\N{LATIN SMALL LETTER C WITH CEDILLA}ais"],
            ["Franc\N{COMBINING CEDILLA}ais", "Franc\N{COMBINING CEDILLA}ais"],
        );
        foreach my $entry (@f) {
            my ($subject, $match) = @$entry;
            ok($subject =~ /Fran(?:c\N{COMBINING CEDILLA}?|
                    \N{LATIN SMALL LETTER C WITH CEDILLA})ais/x &&
               $& eq $match, $message);
        }
    }

    {
        my $message = "Lingering (and useless) UTF8 flag doesn't mess up /i";
        my $pat = "ABcde";
        my $str = "abcDE\x{100}";
        chop $str;
        like($str, qr/$pat/i, $message);

        $pat = "ABcde\x{100}";
        $str = "abcDE";
        chop $pat;
        like($str, qr/$pat/i, $message);

        $pat = "ABcde\x{100}";
        $str = "abcDE\x{100}";
        chop $pat;
        chop $str;
        like($str, qr/$pat/i, $message);
    }

    {
        use charnames ':full';
        my $message = "LATIN SMALL LETTER SHARP S " .
                         "(\N{LATIN SMALL LETTER SHARP S})";

        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr/\N{LATIN SMALL LETTER SHARP S}/, $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr'\N{LATIN SMALL LETTER SHARP S}', $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr/\N{LATIN SMALL LETTER SHARP S}/i, $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr'\N{LATIN SMALL LETTER SHARP S}'i, $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr/[\N{LATIN SMALL LETTER SHARP S}]/, $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr'[\N{LATIN SMALL LETTER SHARP S}]', $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr/[\N{LATIN SMALL LETTER SHARP S}]/i, $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr'[\N{LATIN SMALL LETTER SHARP S}]'i, $message);

        like("ss", qr /\N{LATIN SMALL LETTER SHARP S}/i, $message);
        like("ss", qr '\N{LATIN SMALL LETTER SHARP S}'i, $message);
        like("SS", qr /\N{LATIN SMALL LETTER SHARP S}/i, $message);
        like("SS", qr '\N{LATIN SMALL LETTER SHARP S}'i, $message);
        like("ss", qr/[\N{LATIN SMALL LETTER SHARP S}]/i, $message);
        like("ss", qr'[\N{LATIN SMALL LETTER SHARP S}]'i, $message);
        like("SS", qr/[\N{LATIN SMALL LETTER SHARP S}]/i, $message);
        like("SS", qr'[\N{LATIN SMALL LETTER SHARP S}]'i, $message);

        like("\N{LATIN SMALL LETTER SHARP S}", qr/ss/i, $message);
        like("\N{LATIN SMALL LETTER SHARP S}", qr/SS/i, $message);

         $message = "Unoptimized named sequence in class";
        like("ss", qr/[\N{LATIN SMALL LETTER SHARP S}x]/i, $message);
        like("ss", qr'[\N{LATIN SMALL LETTER SHARP S}x]'i, $message);
        like("SS", qr/[\N{LATIN SMALL LETTER SHARP S}x]/i, $message);
        like("SS", qr'[\N{LATIN SMALL LETTER SHARP S}x]'i, $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr/[\N{LATIN SMALL LETTER SHARP S}x]/, $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr'[\N{LATIN SMALL LETTER SHARP S}x]', $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr/[\N{LATIN SMALL LETTER SHARP S}x]/i, $message);
        like("\N{LATIN SMALL LETTER SHARP S}",
	     qr'[\N{LATIN SMALL LETTER SHARP S}x]'i, $message);
    }

    {
        # More whitespace: U+0085, U+2028, U+2029\n";

        # U+0085, U+00A0 need to be forced to be Unicode, the \x{100} does that.
        like "<\x{100}" . uni_to_native("\x{0085}") . ">", qr/<\x{100}\s>/, '\x{0085} in \s';
        like        "<" . uni_to_native("\x{0085}") . ">", qr/<\v>/, '\x{0085} in \v';
        like "<\x{100}" . uni_to_native("\x{00A0}") . ">", qr/<\x{100}\s>/, '\x{00A0} in \s';
        like        "<" . uni_to_native("\x{00A0}") . ">", qr/<\h>/, '\x{00A0} in \h';
        my @h = map {sprintf "%05x" => $_} 0x01680, 0x02000 .. 0x0200A,
                                           0x0202F, 0x0205F, 0x03000;
        my @v = map {sprintf "%05x" => $_} 0x02028, 0x02029;

        my @H = map {sprintf "%05x" => $_} 0x01361,   0x0200B, 0x02408, 0x02420,
                                           0x0303F,   0xE0020, 0x180E;
        my @V = map {sprintf "%05x" => $_} 0x0008A .. 0x0008D, 0x00348, 0x10100,
                                           0xE005F,   0xE007C, 0x180E;

        for my $hex (@h) {
            my $str = eval qq ["<\\x{$hex}>"];
            like $str, qr/<\s>/, "\\x{$hex} in \\s";
            like $str, qr/<\h>/, "\\x{$hex} in \\h";
            unlike $str, qr/<\v>/, "\\x{$hex} not in \\v";
        }

        for my $hex (@v) {
            my $str = eval qq ["<\\x{$hex}>"];
            like $str, qr/<\s>/, "\\x{$hex} in \\s";
            like $str, qr/<\v>/, "\\x{$hex} in \\v";
            unlike $str, qr/<\h>/, "\\x{$hex} not in \\h";
        }

        for my $hex (@H) {
            my $str = eval qq ["<\\x{$hex}>"];
            like $str, qr/<\S>/, "\\x{$hex} in \\S";
            like $str, qr/<\H>/, "\\x{$hex} in \\H";
        }

        for my $hex (@V) {
            my $str = eval qq ["<\\x{$hex}>"];
            like $str, qr/<\S>/, "\\x{$hex} in \\S";
            like $str, qr/<\V>/, "\\x{$hex} in \\V";
        }
    }

    {
        # . with /s should work on characters, as opposed to bytes
        my $message = ". with /s works on characters, not bytes";

        my $s = "\x{e4}\x{100}";
        # This is not expected to match: the point is that
        # neither should we get "Malformed UTF-8" warnings.
        warning_is(sub {$s =~ /\G(.+?)\n/gcs}, undef,
		   "No 'Malformed UTF-8' warning");

        my @c;
        push @c => $1 while $s =~ /\G(.)/gs;

        local $" = "";
        is("@c", $s, $message);

        # Test only chars < 256
        my $t1 = "Q003\n\n\x{e4}\x{f6}\n\nQ004\n\n\x{e7}";
        my $r1 = "";
        while ($t1 =~ / \G ( .+? ) \n\s+ ( .+? ) ( $ | \n\s+ ) /xgcs) {
        $r1 .= $1 . $2;
        }

        my $t2 = $t1 . "\x{100}"; # Repeat with a larger char
        my $r2 = "";
        while ($t2 =~ / \G ( .+? ) \n\s+ ( .+? ) ( $ | \n\s+ ) /xgcs) {
        $r2 .= $1 . $2;
        }
        $r2 =~ s/\x{100}//;

        is($r1, $r2, $message);
    }

    {
        my $message = "Unicode lookbehind";
        like("A\x{100}B",        qr/(?<=A.)B/, $message);
        like("A\x{200}\x{300}B", qr/(?<=A..)B/, $message);
        like("\x{400}AB",       qr/(?<=\x{400}.)B/, $message);
        like("\x{500}\x{600}B", qr/(?<=\x{500}.)B/, $message);

        # Original code also contained:
        # ok "\x{500\x{600}}B"  =~ /(?<=\x{500}.)B/;
        # but that looks like a typo.
    }

    {
        my $message = 'UTF-8 hash keys and /$/';
        # http://www.xray.mpe.mpg.de/mailing-lists/perl5-porters
        #                                         /2002-01/msg01327.html

        my $u = "a\x{100}";
        my $v = substr ($u, 0, 1);
        my $w = substr ($u, 1, 1);
        my %u = ($u => $u, $v => $v, $w => $w);
        for (keys %u) {
            my $m1 =            /^\w*$/ ? 1 : 0;
            my $m2 = $u {$_} =~ /^\w*$/ ? 1 : 0;
            is($m1, $m2, $message);
        }
    }

    {
        my $message = "No SEGV in s/// and UTF-8";
        my $s = "s#\x{100}" x 4;
        ok($s =~ s/[^\w]/ /g, $message);
        if ( 1 or $ENV{PERL_TEST_LEGACY_POSIX_CC} ) {
            is($s, "s \x{100}" x 4, $message);
        }
        else {
            is($s, "s  " x 4, $message);
        }
    }

    {
        my $message = "UTF-8 bug (maybe already known?)";
        my $u = "foo";
        $u =~ s/./\x{100}/g;
        is($u, "\x{100}\x{100}\x{100}", $message);

        $u = "foobar";
        $u =~ s/[ao]/\x{100}/g;
        is($u, "f\x{100}\x{100}b\x{100}r", $message);

        $u =~ s/\x{100}/e/g;
        is($u, "feeber", $message);
    }

    {
        my $message = "UTF-8 bug with s///";
        # check utf8/non-utf8 mixtures
        # try to force all float/anchored check combinations

        my $c = "\x{100}";
        my $subst;
        for my $re ("xx.*$c", "x.*$c$c", "$c.*xx", "$c$c.*x",
                    "xx.*(?=$c)", "(?=$c).*xx",) {
            unlike("xxx", qr/$re/, $message);
            ok(+($subst = "xxx") !~ s/$re//, $message);
        }
        for my $re ("xx.*$c*", "$c*.*xx") {
            like("xxx", qr/$re/, $message);
            ok(+($subst = "xxx") =~ s/$re//, $message);
            is($subst, "", $message);
        }
        for my $re ("xxy*", "y*xx") {
            like("xx$c", qr/$re/, $message);
            ok(+($subst = "xx$c") =~ s/$re//, $message);
            is($subst, $c, $message);
            unlike("xy$c", qr/$re/, $message);
            ok(+($subst = "xy$c") !~ s/$re//, $message);
        }
        for my $re ("xy$c*z", "x$c*yz") {
            like("xyz", qr/$re/, $message);
            ok(+($subst = "xyz") =~ s/$re//, $message);
            is($subst, "", $message);
        }
    }

    {
        # The second half of RT #114808
        warning_is(sub {'aa' =~ /.+\x{100}/}, undef,
                   'utf8-only floating substr, non-utf8 target, no warning');
    }

    {
        my $message = "qr /.../x";
        my $R = qr / A B C # D E/x;
        ok("ABCDE" =~    $R   && $& eq "ABC", $message);
        ok("ABCDE" =~   /$R/  && $& eq "ABC", $message);
        ok("ABCDE" =~  m/$R/  && $& eq "ABC", $message);
        ok("ABCDE" =~  /($R)/ && $1 eq "ABC", $message);
        ok("ABCDE" =~ m/($R)/ && $1 eq "ABC", $message);
    }

    {
        local $\;
        $_ = 'aaaaaaaaaa';
        utf8::upgrade($_); chop $_; $\="\n";
        ok /[^\s]+/, 'm/[^\s]/ utf8';
        ok /[^\d]+/, 'm/[^\d]/ utf8';
        ok +($a = $_, $_ =~ s/[^\s]+/./g), 's/[^\s]/ utf8';
        ok +($a = $_, $a =~ s/[^\d]+/./g), 's/[^\s]/ utf8';
    }

    {
        # Subject: Odd regexp behavior
        # From: Markus Kuhn <Markus.Kuhn@cl.cam.ac.uk>
        # Date: Wed, 26 Feb 2003 16:53:12 +0000
        # Message-Id: <E18o4nw-0008Ly-00@wisbech.cl.cam.ac.uk>
        # To: perl-unicode@perl.org

        my $message = 'Markus Kuhn 2003-02-26';

        my $x = "\x{2019}\nk";
        ok($x =~ s/(\S)\n(\S)/$1 $2/sg, $message);
        is($x, "\x{2019} k", $message);

        $x = "b\nk";
        ok($x =~ s/(\S)\n(\S)/$1 $2/sg, $message);
        is($x, "b k", $message);

        like("\x{2019}", qr/\S/, $message);
    }

    {
        like "\x{100}\n", qr/\x{100}\n$/, "UTF-8 length cache and fbm_compile";
    }

    {
        package Str;
        use overload q /""/ => sub {${$_ [0]};};
        sub new {my ($c, $v) = @_; bless \$v, $c;}

        package main;
        $_ = Str -> new ("a\x{100}/\x{100}b");
        ok join (":", /\b(.)\x{100}/g) eq "a:/", "re_intuit_start and PL_bostr";
    }

    {
        my $re = qq /^([^X]*)X/;
        utf8::upgrade ($re);
        like "\x{100}X", qr/$re/, "S_cl_and ANYOF_UNICODE & ANYOF_INVERTED";
        my $loc_re = qq /(?l:^([^X]*)X)/;
        utf8::upgrade ($loc_re);
        no warnings 'locale';
        like "\x{100}X", qr/$loc_re/, "locale, S_cl_and ANYOF_UNICODE & ANYOF_INVERTED";
    }

    {
        like "123\x{100}", qr/^.*1.*23\x{100}$/,
           'UTF-8 + multiple floating substr';
    }

    {
        my $message = '<20030808193656.5109.1@llama.ni-s.u-net.com>';

        # LATIN SMALL/CAPITAL LETTER A WITH MACRON
        like("  \x{101}", qr/\x{100}/i, $message);

        # LATIN SMALL/CAPITAL LETTER A WITH RING BELOW
        like("  \x{1E01}", qr/\x{1E00}/i, $message);

        # DESERET SMALL/CAPITAL LETTER LONG I
        like("  \x{10428}", qr/\x{10400}/i, $message);

        # LATIN SMALL/CAPITAL LETTER A WITH RING BELOW + 'X'
        like("  \x{1E01}x", qr/\x{1E00}X/i, $message);
    }

    {
        for (120 .. 130, 240 .. 260) {
            my $head = 'x' x $_;
            my $message = q [Don't misparse \x{...} in regexp ] .
                             q [near EXACT char count limit];
            for my $tail ('\x{0061}', '\x{1234}', '\x61') {
                eval qq{like("$head$tail", qr/$head$tail/, \$message)};
		is($@, '', $message);
            }
            $message = q [Don't misparse \N{...} in regexp ] .
                             q [near EXACT char count limit];
            for my $tail ('\N{SNOWFLAKE}') {
                eval qq {use charnames ':full';
                         like("$head$tail", qr/$head$tail/, \$message)};
                eval qq {use charnames ':full';
                         like("$head$tail", qr'$head$tail', \$message)};
		is($@, '', $message);
            }
        }
    }

    {   # TRIE related
        our @got = ();
        "words" =~ /(word|word|word)(?{push @got, $1})s$/;
        is(@got, 1, "TRIE optimisation");

        @got = ();
        "words" =~ /(word|word|word)(?{push @got,$1})s$/i;
        is(@got, 1,"TRIEF optimisation");

        my @nums = map {int rand 1000} 1 .. 100;
        my $re = "(" . (join "|", @nums) . ")";
        $re = qr/\b$re\b/;

        foreach (@nums) {
            like $_, qr/$re/, "Trie nums";
        }

        $_ = join " ", @nums;
        @got = ();
        push @got, $1 while /$re/g;

        my %count;
        $count {$_} ++ for @got;
        my $ok = 1;
        for (@nums) {
            $ok = 0 if --$count {$_} < 0;
        }
        ok $ok, "Trie min count matches";
    }

    {
        # TRIE related
        # LATIN SMALL/CAPITAL LETTER A WITH MACRON
        ok "foba  \x{101}foo" =~ qr/(foo|\x{100}foo|bar)/i &&
           $1 eq "\x{101}foo",
           "TRIEF + LATIN SMALL/CAPITAL LETTER A WITH MACRON";

        # LATIN SMALL/CAPITAL LETTER A WITH RING BELOW
        ok "foba  \x{1E01}foo" =~ qr/(foo|\x{1E00}foo|bar)/i &&
           $1 eq "\x{1E01}foo",
           "TRIEF + LATIN SMALL/CAPITAL LETTER A WITH RING BELOW";

        # DESERET SMALL/CAPITAL LETTER LONG I
        ok "foba  \x{10428}foo" =~ qr/(foo|\x{10400}foo|bar)/i &&
           $1 eq "\x{10428}foo",
           "TRIEF + DESERET SMALL/CAPITAL LETTER LONG I";

        # LATIN SMALL/CAPITAL LETTER A WITH RING BELOW + 'X'
        ok "foba  \x{1E01}xfoo" =~ qr/(foo|\x{1E00}Xfoo|bar)/i &&
           $1 eq "\x{1E01}xfoo",
           "TRIEF + LATIN SMALL/CAPITAL LETTER A WITH RING BELOW + 'X'";

        use charnames ':full';

        my $s = "\N{LATIN SMALL LETTER SHARP S}";
        ok "foba  ba$s" =~ qr/(foo|Ba$s|bar)/i &&  $1 eq "ba$s",
           "TRIEF + LATIN SMALL LETTER SHARP S =~ ss";
        ok "foba  ba$s" =~ qr/(Ba$s|foo|bar)/i &&  $1 eq "ba$s",
           "TRIEF + LATIN SMALL LETTER SHARP S =~ ss";
        ok "foba  ba$s" =~ qr/(foo|bar|Ba$s)/i &&  $1 eq "ba$s",
           "TRIEF + LATIN SMALL LETTER SHARP S =~ ss";

        ok "foba  ba$s" =~ qr/(foo|Bass|bar)/i &&  $1 eq "ba$s",
           "TRIEF + LATIN SMALL LETTER SHARP S =~ ss";

        ok "foba  ba$s" =~ qr/(foo|BaSS|bar)/i &&  $1 eq "ba$s",
           "TRIEF + LATIN SMALL LETTER SHARP S =~ SS";

        ok "foba  ba${s}pxySS$s$s" =~ qr/(b(?:a${s}t|a${s}f|a${s}p)[xy]+$s*)/i
            &&  $1 eq "ba${s}pxySS$s$s",
           "COMMON PREFIX TRIEF + LATIN SMALL LETTER SHARP S";
    }

    {
	BEGIN {
	    unshift @INC, 'lib';
	}
        use Cname;  # Our custom charname plugin, currently found in
                    # t/lib/Cname.pm

        like 'fooB', qr/\N{foo}[\N{B}\N{b}]/, "Passthrough charname";
        my $name = "foo\xDF";
        my $result = eval "'A${name}B'  =~ /^A\\N{$name}B\$/";
        ok !$@ && $result,  "Passthrough charname of non-ASCII, Latin1";
        eval "qr/\\p{name=foo}/";
        like($@, qr/Can't find Unicode property definition "name=foo"/,
                '\p{name=} doesn\'t see a cumstom charnames translator');
        #
        # Why doesn't must_warn work here?
        #
        my $w;
        local $SIG {__WARN__} = sub {$w .= "@_"};
        $result = eval 'q(WARN) =~ /^[\N{WARN}]$/';
        ok !$@ && $result && ! $w,  '\N{} returning multi-char works';

        undef $w;
        eval q [unlike "\0", qr/[\N{EMPTY-STR}XY]/,
                   "Zerolength charname in charclass doesn't match \\\\0"];
        ok $w && $w =~ /Ignoring zero length/,
                 'Ignoring zero length \N{} in character class warning';
        undef $w;
        eval q [like 'xy', qr/x[\N{EMPTY-STR} y]/x,
                    'Empty string charname in [] is ignored; finds a following character'];
        ok $w && $w =~ /Ignoring zero length/,
                 'Ignoring zero length \N{} in character class warning';
        undef $w;
        eval q [like 'x ', qr/x[\N{EMPTY-STR} y]/,
                    'Empty string charname in [] is ignored; finds a following blank under /x'];
        like $w, qr/Ignoring zero length/,
                 'Ignoring zero length \N{} in character class warning';

        # EVIL keeps track of its calls, and appends a new character each
        # time: A AB ABC ABCD ...
        ok 'AB'  =~ /(\N{EVIL})/ && $1 eq 'A', 'Charname caching $1';
        like 'ABC', qr/(\N{EVIL})/,              'Charname caching $1';
        ok 'ABCD'  =~ m'(\N{EVIL})' && $1 eq 'ABC', 'Charname caching $1';
        ok 'ABCDE'  =~ m'(\N{EVIL})',          'Charname caching $1';
        like 'xy',  qr/x\N{EMPTY-STR}y/,
                    'Empty string charname produces NOTHING node';
        ok 'xy'  =~ 'x\N{EMPTY-STR}y',
                    'Empty string charname produces NOTHING node';
        like '', qr/\N{EMPTY-STR}/,
                    'Empty string charname produces NOTHING node';
        like "\N{LONG-STR}", qr/^\N{LONG-STR}$/, 'Verify that long string works';
        like "\N{LONG-STR}", qr/^\N{LONG-STR}$/i, 'Verify under folding that long string works';

        # perlhacktips points out that these work on both ASCII and EBCDIC
        like "\xfc", qr/\N{EMPTY-STR}\xdc/i, 'Empty \N{} should change /d to /u';
        like "\xfc", qr'\N{EMPTY-STR}\xdc'i, 'Empty \N{} should change /d to /u';

        ok eval q[no warnings; 'xy' !~ /(?[[\N{EMPTY-STR}]])/],
           'Zero-length return from \N{} is no member of a (?[ ])';
        ok "\N{LONG-STR}" =~ /^\N{LONG-STR}$/, 'Verify that long string works';
        ok "\N{LONG-STR}" =~ '^\N{LONG-STR}$', 'Verify that long string works';
        ok "\N{LONG-STR}" =~ /^\N{LONG-STR}$/i, 'Verify under folding that long string works';
        ok "\N{LONG-STR}" =~ m'^\N{LONG-STR}$'i, 'Verify under folding that long string works';

        undef $w;
        {
            () = eval q ["\N{TOO  MANY SPACES}"];
            like ($@, qr/charnames alias definitions may not contain a sequence of multiple spaces/, "Multiple spaces in a row in a charnames alias is fatal");
            eval q [use utf8; () = "\N{TOO  MANY SPACES}"];
            like ($@, qr/charnames alias definitions may not contain a sequence of multiple spaces/,  "... same under utf8");
        }

        undef $w;
        my $Cedilla_Latin1 = "GAR"
                           . uni_to_native("\xC7")
                           . "ON";
        my $Cedilla_utf8 = $Cedilla_Latin1;
        utf8::upgrade($Cedilla_utf8);
        eval qq[is("\\N{$Cedilla_Latin1}", "$Cedilla_Latin1", "A cedilla in character name works")];
        undef $w;
            {
            use feature 'unicode_eval';
            eval qq[use utf8; is("\\N{$Cedilla_utf8}", "$Cedilla_utf8", "... same under 'use utf8': they work")];
        }

        undef $w;
        my $NBSP_Latin1 = "NBSP"
                        . uni_to_native("\xA0")
                        . "SEPARATED"
                        . uni_to_native("\xA0")
                        . "SPACE";
        my $NBSP_utf8 = $NBSP_Latin1;
        utf8::upgrade($NBSP_utf8);
        () = eval qq[is("\\N{$NBSP_Latin1}", "$NBSP_Latin1"];
        like ($@, qr/Invalid character in \\N\{...}/, "A NO-BREAK SPACE in a charnames alias is fatal");
        undef $w;
            {
            use feature 'unicode_eval';
            eval qq[use utf8; is("\\N{$NBSP_utf8}"];
            like ($@, qr/Invalid character in \\N\{...}/, "A NO-BREAK SPACE in a charnames alias is fatal");
        }

        {
            BEGIN { no strict; *CnameTest:: = *{"_charnames\0A::" } }
            package CnameTest { sub translator { pop } }
            BEGIN { $^H{charnames} = \&CnameTest::translator }
            undef $w;
            () = eval q ["\N{TOO  MANY SPACES}"];
            like ($@, qr/charnames alias definitions may not contain a sequence of multiple spaces/,
                 'translators in _charnames\0* packages get validated');
        }

        # If remove the limitation in regcomp code these should work
        # differently
        undef $w;
        eval q [like "\N{TOO-LONG-STR}" =~ /^\N{TOO-LONG-STR}$/, 'Verify that what once was too long a string works'];
        eval 'q() =~ /\N{4F}/';
        ok $@ && $@ =~ /Invalid character/, 'Verify that leading digit in name gives error';
        eval 'q() =~ /\N{COM,MA}/';
        ok $@ && $@ =~ /Invalid character/, 'Verify that comma in name gives error';
        $name = "A" . uni_to_native("\x{D7}") . "O";
        eval "q(W) =~ /\\N{$name}/";
        ok $@ && $@ =~ /Invalid character/, 'Verify that latin1 symbol in name gives error';
        my $utf8_name = "7 CITIES OF GOLD";
        utf8::upgrade($utf8_name);
        eval "use utf8; q(W) =~ /\\N{$utf8_name}/";
        ok $@ && $@ =~ /Invalid character/, 'Verify that leading digit in utf8 name gives error';
        $utf8_name = "SHARP #";
        utf8::upgrade($utf8_name);
        eval "use utf8; q(W) =~ /\\N{$utf8_name}/";
        ok $@ && $@ =~ /Invalid character/, 'Verify that ASCII symbol in utf8 name gives error';
        $utf8_name = "A HOUSE " . uni_to_native("\xF7") . " AGAINST ITSELF";
        utf8::upgrade($utf8_name);
        eval "use utf8; q(W) =~ /\\N{$utf8_name}/";
        ok $@ && $@ =~ /Invalid character/, 'Verify that latin1 symbol in utf8 name gives error';
        $utf8_name = "\x{664} HORSEMEN}";
        eval "use utf8; q(W) =~ /\\N{$utf8_name}/";
        ok $@ && $@ =~ /Invalid character/, 'Verify that leading above Latin1 digit in utf8 name gives error';
        $utf8_name = "A \x{1F4A9} WOULD SMELL AS SWEET}";
        eval "use utf8; q(W) =~ /\\N{$utf8_name}/";
        ok $@ && $@ =~ /Invalid character/, 'Verify that above Latin1 symbol in utf8 name gives error';

        undef $w;
        $name = "A" . uni_to_native("\x{D1}") . "O";
        eval "q(W) =~ /\\N{$name}/";
        ok ! $w, 'Verify that latin1 letter in name doesnt give warning';

        # This tests the code path that restarts the parse when the recursive
        # call to S_reg() from within S_grok_bslash_N() discovers that the
        # pattern needs to be recalculated as UTF-8.  use eval to avoid
        # needing literal Unicode in this source file:
        my $r = eval "qr/\\N{\x{100}\x{100}}/";
        isnt $r, undef, "Generated regex for multi-char UTF-8 charname"
	    or diag($@);
        like "\x{100}\x{100}", $r, "which matches";
    }

    {
        use charnames ':full';

        unlike 'aabc', qr/a\N{PLUS SIGN}b/, '/a\N{PLUS SIGN}b/ against aabc';
        like 'a+bc', qr/a\N{PLUS SIGN}b/, '/a\N{PLUS SIGN}b/ against a+bc';

        like ' A B', qr/\N{SPACE}\N{U+0041}\N{SPACE}\N{U+0042}/,
            'Intermixed named and unicode escapes';
        like "\N{SPACE}\N{U+0041}\N{SPACE}\N{U+0042}",
             qr/\N{SPACE}\N{U+0041}\N{SPACE}\N{U+0042}/,
            'Intermixed named and unicode escapes';
        like "\N{SPACE}\N{U+0041}\N{SPACE}\N{U+0042}",
            qr/[\N{SPACE}\N{U+0041}][\N{SPACE}\N{U+0042}]/,
            'Intermixed named and unicode escapes';
        like "\0", qr/^\N{NULL}$/, 'Verify that \N{NULL} works; is not confused with an error';
    }

    {
        our $brackets;
        $brackets = qr{
            {  (?> [^{}]+ | (??{ $brackets }) )* }
        }x;

        unlike "{b{c}d", qr/^((??{ $brackets }))/, "Bracket mismatch";

        SKIP: {
            our @stack = ();
            my @expect = qw(
                stuff1
                stuff2
                <stuff1>and<stuff2>
                right
                <right>
                <<right>>
                <<<right>>>
                <<stuff1>and<stuff2>><<<<right>>>>
            );

            local $_ = '<<<stuff1>and<stuff2>><<<<right>>>>>';
            ok /^(<((?:(?>[^<>]+)|(?1))*)>(?{push @stack, $2 }))$/,
                "Recursion matches";
            is(@stack, @expect, "Right amount of matches")
                 or skip "Won't test individual results as count isn't equal",
                          0 + @expect;
            my $idx = 0;
            foreach my $expect (@expect) {
                is($stack [$idx], $expect,
		   "Expecting '$expect' at stack pos #$idx");
                $idx ++;
            }
        }
    }

    {
        my $s = '123453456';
        $s =~ s/(?<digits>\d+)\k<digits>/$+{digits}/;
        ok $s eq '123456', 'Named capture (angle brackets) s///';
        $s = '123453456';
        $s =~ s/(?'digits'\d+)\k'digits'/$+{digits}/;
        ok $s eq '123456', 'Named capture (single quotes) s///';
    }

    {
        my @ary = (
            pack('U', utf8::unicode_to_native(0x00F1)), # n-tilde
            '_'.pack('U', utf8::unicode_to_native(0x00F1)), # _ + n-tilde
            'c'.pack('U', 0x0327),        # c + cedilla
            pack('U*', utf8::unicode_to_native(0x00F1), 0x0327),# n-tilde + cedilla
            pack('U', 0x0391),            # ALPHA
            pack('U', 0x0391).'2',        # ALPHA + 2
            pack('U', 0x0391).'_',        # ALPHA + _
        );

        for my $uni (@ary) {
            my ($r1, $c1, $r2, $c2) = eval qq {
                use utf8;
                scalar ("..foo foo.." =~ /(?'${uni}'foo) \\k'${uni}'/),
                        \$+{${uni}},
                scalar ("..bar bar.." =~ /(?<${uni}>bar) \\k<${uni}>/),
                        \$+{${uni}};
            };
            ok $r1,                         "Named capture UTF (?'')";
            ok defined $c1 && $c1 eq 'foo', "Named capture UTF \%+";
            ok $r2,                         "Named capture UTF (?<>)";
            ok defined $c2 && $c2 eq 'bar', "Named capture UTF \%+";
        }
    }

    {
        # A group name is judged as characters, so a Latin-1 letter in a
        # pattern that is a byte string can be part of it.
        my $e_acute = uni_to_native("\xe9");
        my $micro   = uni_to_native("\xb5");
        my $times   = uni_to_native("\xd7");
        my $nbsp    = uni_to_native("\xa0");
        my %shown   = ($e_acute => 'E9', "a$micro" => 'a B5');

        # Every form that names a group.
        for my $name (sort keys %shown) {
            for my $form ('(?<NAME>a)\k<NAME>', q{(?'NAME'a)\k'NAME'},
                          '(?P<NAME>a)\k{NAME}', '(?<NAME>a)\g{NAME}',
                          '(?<NAME>a)(?P=NAME)', '(?<NAME>a)(?&NAME)',
                          '(?<NAME>a)(?P>NAME)', '(?<NAME>a)(?(<NAME>)a|b)',
                          q{(?<NAME>a)(?('NAME')a|b)},
                          '(?<NAME>(?(R&NAME)a|a))(?&NAME)')
            {
                my $pattern = $form =~ s/NAME/$name/gr;
                my $test = "$form in a byte pattern, name $shown{$name}";
                ok(eval { "aa" =~ /^$pattern$/ }, "$test: match");
                ok(defined eval { "ab" =~ /^$pattern$/ }
                   && "ab" !~ /^$pattern$/, "$test: no match");
            }
        }

        # The name is one key, whichever way it is looked up.
        my $pattern = "(?<$e_acute>a)";
        utf8::upgrade(my $upgraded = $e_acute);
        if (ok(eval { "a" =~ /$pattern/ }, 'match a Latin-1 group name')) {
            "a" =~ /$pattern/;
            is($+{$e_acute}, 'a', '%+ with a byte string key');
            is($+{$upgraded}, 'a', '%+ with a UTF-8 key');
            is($-{$e_acute}[0], 'a', '%- with a byte string key');
            is(re::regname($e_acute), 'a', 're::regname with a Latin-1 name');
            is(join(',', re::regnames()), $e_acute,
               're::regnames with a Latin-1 name');

            my ($key) = keys %+;
            is($key, $e_acute, 'the key of %+ is the name');
            ok(utf8::is_utf8($key), 'the key of a Latin-1 name is UTF-8');
        }

        "a" =~ /(?<ab>a)/;
        ok(!utf8::is_utf8((keys %+)[0]), 'the key of an ASCII name is not UTF-8');

        # The name does not select Unicode rules for the rest of the pattern.
        unlike($e_acute, qr/(?<$e_acute>\w)/,
               'a Latin-1 group name leaves \w with /d rules');
        like($e_acute, qr/(?<$e_acute>\w)/u,
             'a Latin-1 group name and \w with /u rules');

        # What is not a name is the same error as in a UTF-8 pattern.
        for my $case ([$times, 'D7 first'], [$nbsp, 'A0 first'],
                      ["$e_acute$times", 'D7 after a letter'],
                      ["a$nbsp", 'A0 after a letter'],
                      ["1$e_acute", 'digit first'],
                      [$e_acute x 1024, 'too long'])
        {
            my ($name, $what) = @$case;
            my $bytes = "(?<$name>a)";
            utf8::upgrade(my $chars = $bytes);
            my ($got, $expect) = map { eval { qr/$_/ }; $@ } $bytes, $chars;
            isnt($got, '', "invalid group name in a byte pattern, $what");
            is($got, $expect, "same error as in a UTF-8 pattern, $what");
        }
    }

    {
        my $s = 'foo bar baz';
        my @res;
        if ('1234' =~ /(?<A>1)(?<B>2)(?<A>3)(?<B>4)/) {
            foreach my $name (sort keys(%-)) {
                my $ary = $- {$name};
                foreach my $idx (0 .. $#$ary) {
                    push @res, "$name:$idx:$ary->[$idx]";
                }
            }
        }
        my @expect = qw (A:0:1 A:1:3 B:0:2 B:1:4);
        is("@res", "@expect", "Check %-");
        eval'
            no warnings "uninitialized";
            print for $- {this_key_doesnt_exist};
        ';
        ok !$@,'lvalue $- {...} should not throw an exception';
    }

    {
        # \c\ followed by _
        unlike "x\c_y", qr/x\c\_y/,    '\_ in a pattern';
        like "x\c\_y", qr/x\c\_y/,    '\_ in a pattern';

        # \c\ followed by other characters
        for my $c ("z", "\0", "!", chr(254), chr(256)) {
            my $targ = "a" . uni_to_native("\034") . "$c";
            my $reg  = "a\\c\\$c";
            ok eval ("qq/$targ/ =~ /$reg/"), "\\c\\ in pattern";
        }
    }

    {   # Test the (*PRUNE) pattern
        our $count = 0;
        'aaab' =~ /a+b?(?{$count++})(*FAIL)/;
        is($count, 9, "Expect 9 for no (*PRUNE)");
        $count = 0;
        'aaab' =~ /a+b?(*PRUNE)(?{$count++})(*FAIL)/;
        is($count, 3, "Expect 3 with (*PRUNE)");
        local $_ = 'aaab';
        $count = 0;
        1 while /.(*PRUNE)(?{$count++})(*FAIL)/g;
        is($count, 4, "/.(*PRUNE)/");
        $count = 0;
        'aaab' =~ /a+b?(??{'(*PRUNE)'})(?{$count++})(*FAIL)/;
        is($count, 3, "Expect 3 with (*PRUNE)");
        local $_ = 'aaab';
        $count = 0;
        1 while /.(??{'(*PRUNE)'})(?{$count++})(*FAIL)/g;
        is($count, 4, "/.(*PRUNE)/");
    }

    {   # Test the (*SKIP) pattern
        our $count = 0;
        'aaab' =~ /a+b?(*SKIP)(?{$count++})(*FAIL)/;
        is($count, 1, "Expect 1 with (*SKIP)");
        local $_ = 'aaab';
        $count = 0;
        1 while /.(*SKIP)(?{$count++})(*FAIL)/g;
        is($count, 4, "/.(*SKIP)/");
        $_ = 'aaabaaab';
        $count = 0;
        our @res = ();
        1 while /(a+b?)(*SKIP)(?{$count++; push @res,$1})(*FAIL)/g;
        is($count, 2, "Expect 2 with (*SKIP)");
        is("@res", "aaab aaab", "Adjacent (*SKIP) works as expected");

        $_ = "dir/file.mp3";
        my $got = m{ ( ([^/]+) (?: / (*SKIP)(*FAIL) | \z ) ) }x ? $1 : undef;
        is($got, "file.mp3", "(*SKIP) and find_byclass() work together");
    }

    {   # Test the (*SKIP) pattern
        our $count = 0;
        'aaab' =~ /a+b?(*MARK:foo)(*SKIP)(?{$count++})(*FAIL)/;
        is($count, 1, "Expect 1 with (*SKIP)");
        local $_ = 'aaab';
        $count = 0;
        1 while /.(*MARK:foo)(*SKIP)(?{$count++})(*FAIL)/g;
        is($count, 4, "/.(*SKIP)/");
        $_ = 'aaabaaab';
        $count = 0;
        our @res = ();
        1 while /(a+b?)(*MARK:foo)(*SKIP)(?{$count++; push @res,$1})(*FAIL)/g;
        is($count, 2, "Expect 2 with (*SKIP)");
        is("@res", "aaab aaab", "Adjacent (*SKIP) works as expected");
    }

    {   # Test the (*SKIP) pattern
        our $count = 0;
        'aaab' =~ /a*(*MARK:a)b?(*MARK:b)(*SKIP:a)(?{$count++})(*FAIL)/;
        is($count, 3, "Expect 3 with *MARK:a)b?(*MARK:b)(*SKIP:a)");
        local $_ = 'aaabaaab';
        $count = 0;
        our @res = ();
        1 while
        /(a*(*MARK:a)b?)(*MARK:x)(*SKIP:a)(?{$count++; push @res,$1})(*FAIL)/g;
        is($count, 5, "Expect 5 with (*MARK:a)b?)(*MARK:x)(*SKIP:a)");
        is("@res", "aaab b aaab b ",
	   "Adjacent (*MARK:a)b?)(*MARK:x)(*SKIP:a) works as expected");
    }

    {   # Test the (*COMMIT) pattern
        our $count = 0;
        'aaabaaab' =~ /a+b?(*COMMIT)(?{$count++})(*FAIL)/;
        is($count, 1, "Expect 1 with (*COMMIT)");
        local $_ = 'aaab';
        $count = 0;
        1 while /.(*COMMIT)(?{$count++})(*FAIL)/g;
        is($count, 1, "/.(*COMMIT)/");
        $_ = 'aaabaaab';
        $count = 0;
        our @res = ();
        1 while /(a+b?)(*COMMIT)(?{$count++; push @res,$1})(*FAIL)/g;
        is($count, 1, "Expect 1 with (*COMMIT)");
        is("@res", "aaab", "Adjacent (*COMMIT) works as expected");

	unlike("1\n2a\n", qr/^\d+(*COMMIT)\w+/m, "COMMIT and anchors");
    }

    {
        # Once a (*COMMIT) has been backtracked into, no later position
        # may be tried, including the end of the string, which the
        # boundary searches try last.  A UTF-8 target used to try it.

        for my $test (
            [ '\b(*COMMIT)',      "a",   0 ],
            [ '\B(*COMMIT)',      "\n",  0 ],
            [ '(?a)\b(*COMMIT)',  "a b", 0 ],
            [ '(?a)\B(*COMMIT)',  "\n",  0 ],
            [ '\b{lb}(*COMMIT)',  "a b", 2 ],
            [ '\b{gcb}(*COMMIT)', "a b", 0 ],
            [ '\b{sb}(*COMMIT)',  "a b", 0 ],
            [ '\b{wb}(*COMMIT)',  "a b", 0 ],
        ) {
            my ($pat, $subject, $start) = @$test;
            my (@bytes, @utf8);

            my $str = $subject;
            push @bytes, $-[0] while $str =~ /$pat/g;

            $str = $subject;
            utf8::upgrade($str);
            push @utf8, $-[0] while $str =~ /$pat/g;

            is("@bytes", $start, "/$pat/g on a byte string matches once at $start");
            is("@utf8", $start, "/$pat/g on a UTF-8 string matches once at $start");
        }
    }

    {   # A ZWJ after the character between two letters or digits is ignored,
        # as Extend and Format characters are (rule WB4 of UAX #29)
        my $soft_hyphen = "\N{U+AD}";

        boundaries_are('wb', "a.\x{301}b", "0 4", 'Extend after a full stop');
        boundaries_are('wb', "a.${soft_hyphen}\x{301}b", "0 5",
                       'Format and Extend after a full stop');

        boundaries_are('wb', "a.\x{200D}b", "0 4", 'ZWJ after a full stop');
        boundaries_are('wb', "a.\x{301}\x{200D}b", "0 5",
                       'Extend and ZWJ after a full stop');
        boundaries_are('wb', "1.\x{200D}2", "0 4", 'ZWJ between digits');
        boundaries_are('wb', "\x{5D0}\"\x{200D}\x{5D0}", "0 4",
                       'ZWJ after a double quote in Hebrew');

        # With nothing for the full stop to join, there is still a boundary
        boundaries_are('wb', "a.\x{200D}", "0 1 3", 'ZWJ at the end');
        boundaries_are('wb', "a.\x{200D} b", "0 1 3 4 5", 'ZWJ before a space');
    }

    {   # In a span of white space, the last character is separate if it is a
        # horizontal space with an Extend, Format or ZWJ after it
        my $soft_hyphen = "\N{U+AD}";

        boundaries_are('wb', "  \x{301}", "0 1 3", 'two spaces and Extend');
        boundaries_are('wb', "\n \t\x{301}", "0 2 4",
                       'newline, space, tab and Extend');

        boundaries_are('wb', "\n \x{301}", "0 1 3",
                       'newline, space and Extend');
        boundaries_are('wb', "a\r\n\t\x{200D}b", "0 1 3 5 6",
                       'CR, LF, tab and ZWJ');
        boundaries_are('wb', "\x{2028} \x{301}", "0 1 3",
                       'line separator, space and Extend');
        boundaries_are('wb', " \n ${soft_hyphen}a", "0 2 4 5",
                       'space, newline, space and Format');

        # Not so without such a character, or if the last is a vertical space
        boundaries_are('wb', "\n a", "0 2 3", 'newline and space');
        boundaries_are('wb', " \n\x{301}", "0 2 3", 'space, newline and Extend');
    }

    {   # U+202F NARROW NO-BREAK SPACE is white space, but its Word_Break value
        # is the one of "_".  It does not break up a span of white space.
        boundaries_are('wb', " \x{202F}", "0 2", 'space and U+202F');
        boundaries_are('wb', "\x{202F} ", "0 2", 'U+202F and space');
        boundaries_are('wb', "a\t\x{202F}\n.", "0 1 4 5",
                       'U+202F between other white space');
        boundaries_are('wb', "\x{202F}\x{202F}\x{301}", "0 1 3",
                       'two U+202F and Extend');

        boundaries_are('wb', "\n\x{202F}\x{301}", "0 1 3",
                       'newline, U+202F and Extend');
        boundaries_are('wb', "\x{202F} \x{301}", "0 1 3",
                       'U+202F, space and Extend');

        # It is not next to other white space here
        boundaries_are('wb', "1\x{202F}000", "0 5", 'U+202F in a number');
        boundaries_are('wb', "a\x{202F}\x{202F}b", "0 4", 'two U+202F in a word');
        boundaries_are('wb', " \x{301}\x{202F}", "0 2 3",
                       'Extend between a space and U+202F');
        boundaries_are('wb', "\x{202F}\x{301}\x{202F}", "0 3",
                       'Extend between two U+202F');

        # A "_" is not white space
        boundaries_are('wb', " _ \n", "0 1 2 4", '"_" between white space');
        boundaries_are('wb', "__\x{301}", "0 3", 'two "_" and Extend');
        boundaries_are('wb', "\x{202F}_\x{301}", "0 3", 'U+202F, "_" and Extend');
    }

    {   # A combining mark with nothing before it is treated as a letter (rule
        # LB10 of UAX #14), so a hyphen after it is not word-initial (LB20a)
        boundaries_are('lb', "a-\x{5D0}", "2 3", 'letter and hyphen');
        boundaries_are('lb', "-\x{5D0}", "2", 'hyphen at the start');
        boundaries_are('lb', " \x{301}-a", "1 3 4", 'space, mark and hyphen');

        boundaries_are('lb', "\x{301}-a", "2 3", 'mark and hyphen');
        boundaries_are('lb', "\x{301}\x{2010}\x{5D0}", "2 3",
                       'mark and U+2010 before Hebrew');
        boundaries_are('lb', "\x{200D}\x{301}-a", "3 4",
                       'ZWJ, mark and hyphen');
        boundaries_are('lb', "\x{301}\x{AB} \x{4E00}", "3 4",
                       'mark and opening quotation mark');
    }

    {   # A combining mark after a quotation mark is a part of it (rule LB9 of
        # UAX #14) when looking for what comes next
        boundaries_are('lb', "% \x{201D} a", "4 5", 'closing quote and space');
        boundaries_are('lb', "\x{4E00}\x{201C}a", "3",
                       'opening quote between ideograph and letter');
        boundaries_are('lb', "\x{4E00}\x{201C}\x{4E00}", "1 3",
                       'opening quote between ideographs');

        boundaries_are('lb', "% \x{201D}\x{301} a", "5 6",
                       'closing quote, mark and space');
        boundaries_are('lb', "% \x{201D}\x{301}\x{200D}", "5",
                       'closing quote, mark and ZWJ at the end');
        boundaries_are('lb', "\x{4E00}\x{201C}\x{301}\x{4E00}", "1 4",
                       'opening quote and mark between ideographs');
    }

    {   # No break after an opening quotation mark and any number of spaces
        # (rule LB15a), if there is white space or such before it
        boundaries_are('lb', "\x{AB} \x{AB}", "3", 'opening quote and a space');

        boundaries_are('lb', "\x{AB}  \x{AB}", "4",
                       'opening quote and two spaces');
        boundaries_are('lb', "a \x{201C}\x{301}   a", "2 8",
                       'opening quote, mark and three spaces');

        boundaries_are('lb', "a\x{201C}  a", "4 5",
                       'opening quote after a letter');
        boundaries_are('lb', "\x{AB} \x{301} a", "4 5",
                       'mark between the spaces');
    }

    {   # A combining mark after a hyphen is a part of it (rule LB9), so there
        # is still no break between a Hebrew letter, a hyphen and a letter
        # that is not Hebrew (LB21a)
        boundaries_are('lb', "\x{5D0}-a", "3", 'Hebrew letter and hyphen');
        boundaries_are('lb', "a-\x{301}a", "3 4", 'letter, hyphen and mark');

        boundaries_are('lb', "\x{5D0}-\x{301}a", "4",
                       'Hebrew letter, hyphen and mark');
        boundaries_are('lb', "\x{5D0}\x{301}\x{2010}\x{301}\x{200D}\x{301}a",
                       "7", 'Hebrew letter and U+2010 with marks');
    }

    {   # A combining mark after a space is treated as a letter (LB10). The
        # rules that look at what is before the spaces do not go past it.
        boundaries_are('lb', "( a a", "4 5", 'opening bracket (LB14)');
        boundaries_are('lb', ") a \x{3005}", "2 4 5",
                       'closing bracket and nonstarter (LB16)');
        boundaries_are('lb', "\x{2014} a \x{2014}", "2 4 5", 'dashes (LB17)');

        boundaries_are('lb', "( \x{301} a", "4 5",
                       'opening bracket, space and mark');
        boundaries_are('lb', "(  \x{200D}\x{301}  a", "7 8",
                       'opening bracket, spaces, ZWJ and mark');
        boundaries_are('lb', ") \x{301} \x{3005}", "2 4 5",
                       'closing bracket, space, mark and nonstarter');
        boundaries_are('lb', "\x{2014} \x{301} \x{2014}", "2 4 5",
                       'dash, space, mark and dash');

        # A mark on the character itself makes no difference to the rules
        boundaries_are('lb', "(\x{301}  a", "5", 'opening bracket and mark');
        boundaries_are('lb', ")\x{301} \x{3005}", "4",
                       'closing bracket, mark and nonstarter');
        boundaries_are('lb', "\x{2014}\x{301} \x{2014}", "4",
                       'dash, mark and dash');
    }

    {
        # Test named commits and the $REGERROR var
        local $REGERROR;
        for my $name ('', ':foo') {
            for my $pat ("(*PRUNE$name)",
                         ($name ? "(*MARK$name)" : "") . "(*SKIP$name)",
                         "(*COMMIT$name)") {
                for my $suffix ('(*FAIL)', '') {
                    'aaaab' =~ /a+b$pat$suffix/;
                    is($REGERROR,
                         ($suffix ? ($name ? 'foo' : "1") : ""),
                        "Test $pat and \$REGERROR $suffix");
                }
            }
        }
    }

    {
        # A failure that the optimizer decides without running the
        # program still sets the two variables.
        for my $test (['A(*:m)B',         'zzzz', 'required text'],
                      ['A(*:m)B|X(*:n)Y', 'zzzz', 'start class'],
                      ['\w(*:m)b',        '    ', 'start class of a single test'],
                      ['abc(*:m)d',       'ab',   'minimum length'],
                      ['^a(*:m)b',        "z\nab", 'start anchor'])
        {
            my ($pat, $subject, $what) = @$test;
            our ($REGMARK, $REGERROR) = ('stale', 'stale');
            $subject =~ /$pat/;

            is($REGERROR, 1,  "\$REGERROR after /$pat/ fails on its $what");
            is($REGMARK,  '', "\$REGMARK after /$pat/ fails on its $what");
        }
    }

    {
        # Test named commits and the $REGERROR var
        package Fnorble;
        our $REGERROR;
        local $REGERROR;
        for my $name ('', ':foo') {
            for my $pat ("(*PRUNE$name)",
                         ($name ? "(*MARK$name)" : "") . "(*SKIP$name)",
                         "(*COMMIT$name)") {
                for my $suffix ('(*FAIL)','') {
                    'aaaab' =~ /a+b$pat$suffix/;
		    ::is($REGERROR,
                         ($suffix ? ($name ? 'foo' : "1") : ""),
			 "Test $pat and \$REGERROR $suffix");
                }
            }
        }
    }

    {
        # Test named commits and the $REGERROR var
	my $message = '$REGERROR';
        local $REGERROR;
        for my $word (qw (bar baz bop)) {
            $REGERROR = "";
            "aaaaa$word" =~
              /a+(?:bar(*COMMIT:bar)|baz(*COMMIT:baz)|bop(*COMMIT:bop))(*FAIL)/;
            is($REGERROR, $word, $message);
        }
    }

    {
        # The optimizer tries only the start positions where 'a' or 'q'
        # can begin, while (??{""}) disables that and every position is
        # tried. Skipping start positions that cannot match must not
        # change the $REGERROR left by the failed match.
        local $REGERROR;
        "axy" =~ /a(*PRUNE:X)bc|qq/;
        my $optimized = $REGERROR;
        "axy" =~ /(??{""})a(*PRUNE:X)bc|qq/;
        my $unoptimized = $REGERROR;

        is($optimized, $unoptimized,
           'GH #16630: $REGERROR after a failed match does not depend on optimization');
    }

    {
        #Mindnumbingly simple test of (*THEN)
        for ("ABC","BAX") {
            ok /A (*THEN) X | B (*THEN) C/x, "Simple (*THEN) test";
        }
    }

    {
        # A verb backtracked into in a variable-length lookbehind stops
        # the body from being tried again from the next start position,
        # which would run the code block in the other alternative.  PCRE2
        # does not reach it either.  The match result does not show this,
        # so count the runs.
        for my $verb (qw(PRUNE SKIP COMMIT)) {
            for my $neg (1, 0) {
                my $kind = $neg ? "negative" : "positive";
                my $runs = 0;
                my $re = eval "qr/xay(?<" . ($neg ? "!" : "=")
                              . "x(*$verb)qy|a(?{ \$runs++ })y)/"
                    or die $@;
                is("xay" =~ $re ? $& : "no match", $neg ? "xay" : "no match",
                   "(*$verb) in a variable-length $kind lookbehind");
                is($runs, 0,
                   "(*$verb) ends a variable-length $kind lookbehind");
            }
        }
    }

    {
        # Backtracking into (*PRUNE) ends the attempt at this start
        # position, even when a (*THEN) elsewhere in the pattern gives
        # the alternations something to stop at.  GH #21755

        my @seen;
        my $then_prune = qr/
            ^
            (?: a++ (?{ push @seen, 'a++' }) (*THEN) | aaa (?{ push @seen, 'aaa' }) )
            (?: A++ (?{ push @seen, 'A++' }) (*PRUNE) | AAA (?{ push @seen, 'AAA' }) )
            $ (*FAIL)
        /x;
        "aaaAAA" =~ $then_prune;
        is("@seen", "a++ A++", "(*PRUNE) after (*THEN) ends the attempt");

        @seen = ();
        my $prune_then = qr/
            ^
            (?: a++ (?{ push @seen, 'a++' }) (*PRUNE) | aaa (?{ push @seen, 'aaa' }) )
            (?: A++ (?{ push @seen, 'A++' }) (*THEN) | AAA (?{ push @seen, 'AAA' }) )
            $ (*FAIL)
        /x;
        "aaaAAA" =~ $prune_then;
        is("@seen", "a++ A++ AAA", "(*PRUNE) before (*THEN) ends the attempt");

        my $seen_b = 0;
        "abx" =~ /(?:a(*PRUNE)x|.b(?{ $seen_b++ }))(*THEN)/;
        is($seen_b, 0, "(*PRUNE) does not let the next alternative run");
    }

    {
        # A (*THEN) that follows an alternation does not backtrack into
        # it.  It moves on to the next alternative of an alternation
        # around it, or ends the attempt if there is none.  GH #22193

        my @seen;
        "abcde" =~ m{
                \A (?{ push @seen, '1.1' })
                a ( b (?{ push @seen, '2.1' }) | . (?{ push @seen, '2.2' }) )
                (*THEN) (*FAIL)
            |
                \A (?{ push @seen, '1.2' }) a
        }x;
        is("@seen", "1.1 2.1 1.2", "(*THEN) goes to the enclosing alternation");

        @seen = ();
        "abcde" =~ m{
            \A (?{ push @seen, 'start' })
            a ( b (?{ push @seen, '2.1' }) | . (?{ push @seen, '2.2' }) )
            (*THEN) (*FAIL)
        }x;
        is("@seen", "start 2.1", "(*THEN) outside any alternation acts like (*PRUNE)");
    }

    {
        # A (*THEN) in a negative lookahead after a trie stays inside the
        # lookahead.  When it fails there, the lookahead succeeds, and
        # neither the trie nor the alternation around it is retried.
        for my $no_trie (0, 1) {
            local ${^RE_TRIE_MAXBUF} = $no_trie ? -1 : ${^RE_TRIE_MAXBUF};
            my $how = $no_trie ? "without tries" : "with tries";

            # compile at run time, so the setting above applies
            my $re = eval 'qr/(?:ab|cd)(?!e(*THEN)f)eg/' or die $@;
            is("abeg" =~ $re ? $& : "no match", "abeg",
               "(*THEN) in a negative lookahead after a trie, $how");
        }
    }

    {
        # A (*THEN) after a trie that has already matched belongs to the
        # alternation around the trie, so the trie must not move on to its
        # next word.  An ordinary alternation behaves the same way.
        for my $no_trie (0, 1) {
            local ${^RE_TRIE_MAXBUF} = $no_trie ? -1 : ${^RE_TRIE_MAXBUF};
            my $how = $no_trie ? "without tries" : "with tries";

            # compile at run time, so the setting above applies
            my $tail_then = eval 'qr/(?:ab|abc)(*THEN)d/' or die $@;
            is("abcd" =~ $tail_then ? $& : "no match", "no match",
               "(*THEN) after a trie does not retry the trie, $how");

            # the outer alternation is an ordinary one, as its second
            # branch starts with a capture group
            my $nested = eval 'qr/(?:a(?:b|bb)(*THEN)c|(abb))/' or die $@;
            is("abbc" =~ $nested ? "$&/" . ($1 // "") : "no match", "abb/abb",
               "(*THEN) after an inner trie reaches the outer alternation, $how");

            # ... and here it is a trie as well
            my $outer = eval 'qr/(?:a(?:b|bb)(*THEN)c|abb)/' or die $@;
            is("abbc" =~ $outer ? $& : "no match", "abb",
               "(*THEN) after an inner trie reaches the outer trie, $how");
        }
    }

    {
        # The attempt is over once a (*PRUNE) after a lazy repeat has been
        # backtracked into, so the repeat must not run its body again.
        my $runs = 0;
        ok("cca" !~ /^(?:c(?{ $runs++ })|zz)+?(*PRUNE)a/,
           "(*PRUNE) after a lazy repeat ends the attempt");
        is($runs, 1, "... without another iteration of the repeat");
    }

    {
        ok("ab" =~ /.*?(**{ qr{(*PRUNE)b} })/ && $-[0] == 1,
           "(*PRUNE) from an optimistic block after a leading .*?"
           . " leaves later starts alone");
    }

    {
        # A (*THEN) that fails in one iteration must not be taken by an
        # alternation left over from an earlier one.  That kept the count
        # of the repeat too high, so it went on matching empty iterations
        # until memory ran out.  The code block stops it long before that.
        for my $pattern ('((*THEN)(?{ $n++ > 50 and die "runaway" })(?:a|))*a',
                         '((*THEN)(?{ $n++ > 50 and die "runaway" })(?:[a]|))*a',
                         '((*THEN)(?{ $n++ > 50 and die "runaway" })){0}(?:(?1)(?:a|))*a',
                         # here the called group is itself in the alternation
                         '(?:(?1)(?{ $n++ > 50 and die "runaway" })(?:b((*THEN))|a|))*a',
                         '(?:(?1)(?{ $n++ > 50 and die "runaway" })(?:[b]((*THEN))|a|))*a')
        {
            for my $string ("a", "ba") {
                our $n = 0;
                use re 'eval';
                my $got = eval { $string =~ /$pattern/ ? "match" : "no match" };
                is($got // $@, "no match",
                   "(*THEN) before an empty alternative in a repeat: '$string' =~ /$pattern/");
            }
        }
    }

    {
        # With a (*THEN) in the pattern the trie is a yes state.  A
        # (*PRUNE), (*SKIP) or (*COMMIT) in one of its words must still end
        # the attempt without running the tail of the next word.  The match
        # fails either way, so count the runs of the code block in that
        # tail.  PCRE2 does not reach the tail either.  An ordinary
        # alternation behaves the same way.
        for my $no_trie (0, 1) {
            local ${^RE_TRIE_MAXBUF} = $no_trie ? -1 : ${^RE_TRIE_MAXBUF};
            my $how = $no_trie ? "without tries" : "with tries";
            for my $verb (qw(PRUNE SKIP COMMIT)) {
                my $tail_runs = 0;
                my $re = eval "qr/(?:a(*$verb)b|ac(?{ \$tail_runs++ }))(*THEN)/"
                    or die $@;
                is("ac" =~ $re ? $& : "no match", "no match",
                   "(*$verb) in a trie word ends the attempt, $how");
                is($tail_runs, 0,
                   "(*$verb) in a trie word does not try the next word, $how");
            }
        }
    }

    {
        # The pattern that (??{ ... }) returns is a separate one.  A
        # (*THEN) in one of the two patterns is not inside any alternative
        # of the other, so it must not move an alternation there on to its
        # next alternative.  The pattern below it in each pair has the
        # inner pattern written in place, and gives the same result.
        for my $no_trie (0, 1) {
            local ${^RE_TRIE_MAXBUF} = $no_trie ? -1 : ${^RE_TRIE_MAXBUF};
            my $how = $no_trie ? "without tries" : "with tries";

            # compile at run time, so the setting above applies
            my $after = eval 'qr/^a(??{ "(?:b|bx)" })(*THEN)y/' or die $@;
            is("abxy" =~ $after ? $& : "no match", "no match",
               "(*THEN) after (??{}) does not retry its alternation, $how");
            my $after_inline = eval 'qr/^a(?:b|bx)(*THEN)y/' or die $@;
            is("abxy" =~ $after_inline ? $& : "no match", "no match",
               "(*THEN) after the same alternation in place, $how");

            my $outer = eval 'qr/^(?:a(??{ "(?:b|bx)" })(*THEN)y|abxz)/'
                or die $@;
            is("abxz" =~ $outer ? $& : "no match", "abxz",
               "(*THEN) after (??{}) reaches the alternation around it, $how");

            # the (*THEN) in the last alternative makes the alternations
            # of the outer pattern stop the unwinding
            my $inside = eval 'qr/^(?:ab(??{ "x(*THEN)y" })|abxz)|q(*THEN)r/'
                or die $@;
            is("abxz" =~ $inside ? $& : "no match", "no match",
               "(*THEN) in (??{}) does not reach an outer alternation, $how");
            my $inside_alone = eval 'qr/^(?:ab(??{ "x(*THEN)y" })|abxz)/'
                or die $@;
            is("abxz" =~ $inside_alone ? $& : "no match", "no match",
               "(*THEN) in (??{}), no (*THEN) in the outer pattern, $how");
        }
    }

    {
        my $message = "Relative Recursion";
        my $parens = qr/(\((?:[^()]++|(?-1))*+\))/;
        local $_ = 'foo((2*3)+4-3) + bar(2*(3+4)-1*(2-3))';
        my ($all, $one, $two) = ('', '', '');
        ok(m/foo $parens \s* \+ \s* bar $parens/x, $message);
        is($1, '((2*3)+4-3)', $message);
        is($2, '(2*(3+4)-1*(2-3))', $message);
        is($&, 'foo((2*3)+4-3) + bar(2*(3+4)-1*(2-3))', $message);
        is($&, $_, $message);
    }

    {
        my $spaces="      ";
        local $_ = join 'bar', $spaces, $spaces;
        our $count = 0;
        s/(?>\s+bar)(?{$count++})//g;
        is($_, $spaces, "SUSPEND final string");
        is($count, 1, "Optimiser should have prevented more than one match");
    }

    {
        # From Message-ID: <877ixs6oa6.fsf@k75.linux.bogus>
        my $dow_name = "nada";
        my $parser = "(\$dow_name) = \$time_string =~ /(D\x{e9}\\ " .
                     "C\x{e9}adaoin|D\x{e9}\\ Sathairn|\\w+|\x{100})/";
        my $time_string = "D\x{e9} C\x{e9}adaoin";
        eval $parser;
        ok !$@, "Test Eval worked";
        is($dow_name, $time_string, "UTF-8 trie common prefix extraction");
    }

    {
        my $v;
        ($v = 'bar') =~ /(\w+)/g;
        $v = 'foo';
        is("$1", 'bar',
	   '$1 is safe after /g - may fail due to specialized config in pp_hot.c');
    }

    {
        my $message = "http://nntp.perl.org/group/perl.perl5.porters/118663";
        my $qr_barR1 = qr/(bar)\g-1/;
        like("foobarbarxyz", $qr_barR1, $message);
        like("foobarbarxyz", qr/foo${qr_barR1}xyz/, $message);
        like("foobarbarxyz", qr/(foo)${qr_barR1}xyz/, $message);
        like("foobarbarxyz", qr/(foo)(bar)\g{-1}xyz/, $message);
        like("foobarbarxyz", qr/(foo${qr_barR1})xyz/, $message);
        like("foobarbarxyz", qr/(foo(bar)\g{-1})xyz/, $message);
    }

    {
        my $message = '$REGMARK';
        our @r = ();
        local $REGMARK;
        local $REGERROR;
        like('foofoo', qr/foo (*MARK:foo) (?{push @r,$REGMARK}) /x, $message);
        is("@r","foo", $message);
        is($REGMARK, "foo", $message);
        unlike('foofoo', qr/foo (*MARK:foo) (*FAIL) /x, $message);
        is($REGMARK, '', $message);
        is($REGERROR, 'foo', $message);
    }

    {
        local $REGMARK;
        local $REGERROR;
        my $rx = qr/a(*:x)|b(*:y)/;
        my $visits = 0;
        my @matches = 'abzz' =~ /a(*:x)|b(*:y)|z(*:failed)(?{++$visits})q/g;
        is(join('', @matches), 'ab', 'list match returns both successes');
        ok($visits, 'the final failing search entered the pattern');

        is($REGMARK, 'y', 'list match keeps its last successful mark');
        is($REGERROR, '', 'list match keeps its last successful error value');

        for my $case (
            ['substitution', sub { my $s = 'ab'; $s =~ s/$rx//g }],
            ['evaluated substitution', sub { my $s = 'ab'; $s =~ s/$rx/''/eg }],
            ['non-destructive substitution', sub { my $s = 'ab'; $s =~ s/$rx//gr }],
            ['split', sub { my @parts = split $rx, 'xaybz' }],
        ) {
            my ($what, $run) = @$case;
            $run->();
            is($REGMARK, 'y', "$what keeps its last successful mark");
            is($REGERROR, '', "$what keeps its last successful error value");
        }

        my $fail = qr/^z(*:first_fail)q/;
        my @none = 'z' =~ /$fail/g;
        is(scalar(@none), 0, 'a list match may have no successes');
        is($REGMARK, '', 'a list match with no successes clears the mark');
        is($REGERROR, re::_is_iirex($fail) ? 'first_fail' : 1,
           'a list match with no successes reports the failure');

        my $s = 'a';
        ok(scalar($s =~ /$rx/g), 'first scalar match succeeds');
        ok(!scalar($s =~ /$rx/g), 'the next scalar match fails');
        is($REGMARK, '', 'an independent scalar failure clears the mark');
        is($REGERROR, 1, 'an independent scalar failure reports the failure');

        fresh_perl_is(<<'PROG', "a z\n", {}, 'a code-only retry leaves weak marks alone');
use builtin qw(weaken);
our $REGMARK;
my $obj = {};
$REGMARK = $obj;
weaken($REGMARK);
my @matches = 'az' =~ /a|z(?{undef $obj})(?(?{defined $REGMARK})x|)/g;
print "@matches\n";
PROG

        my @localized = 'az' =~ /a(*:A)|z(?{local $REGMARK = 'local'})(*:fail)(?{1})q/g;
        is(join('', @localized), 'a', 'the retry with a localized mark fails');
        is($REGMARK, 'A', 'a localized mark cannot replace the last successful mark');
        is($REGERROR, '', 'the failed retry leaves the successful error value');

        my $description = 'a destructor re-enters the substitution after the replacements';
        fresh_perl_is(<<'PROG', "[ab][cd][ef]\n[ab][cd][ef]\n", {}, $description);
our ($REGMARK, $REGERROR, $slot);
our $top = 1;

sub Local::Mark::DESTROY {
    local $top = 0;
    replace('mmnn');
}

sub replace {
    my $s = shift;
    my $i = 0;
    $s =~ s{(\w)(\w)(*:m)}{
        $$slot = bless [], 'Local::Mark' if $top && !$i++;
        "[$1$2]";
    }ge;
    return $s;
}

for my $variable (\$REGMARK, \$REGERROR) {
    local $slot = $variable;
    print replace('abcdef'), "\n";
}
PROG
    }

    {
        # GH #16630: a failed match sets $REGERROR from the last verb
        # executed in any attempt. A leading (??{""}) stops the optimizer
        # from skipping start positions, so later attempts run no verb at
        # all and must not reset $REGERROR to 1.
        use re 'eval';
        local $REGMARK;
        local $REGERROR;
        my @tests = (
            # pattern, expected $REGERROR
            [ 'a(*PRUNE:X)bc|qq',           'X' ],
            [ '(??{""})a(*PRUNE:X)bc|qq',   'X' ],
            [ 'a(*THEN:X)bc|qq',            'X' ],
            [ '(??{""})a(*THEN:X)bc|qq',    'X' ],
            [ 'a(*:M)bc|qq',                'M' ],
            [ '(??{""})a(*:M)bc|qq',        'M' ],
            [ 'a(*:M)(*SKIP)bc|qq',         'M' ],
            [ '(??{""})a(*:M)(*SKIP)bc|qq', 'M' ],
            [ 'a(*FAIL:F)|qq',              'F' ],
            [ '(??{""})a(*FAIL:F)|qq',      'F' ],
            [ '(??{""})a(*COMMIT:C)bc|qq',  'C' ],

            # the last verb executed wins, given room for its arm; a
            # postponed pattern is promised every attempt
            [ '(?:a(*PRUNE:X)bc|y(*PRUNE:Y)z)',         'Y', 'axyq' ],
            [ '(??{""})(?:a(*PRUNE:X)bc|y(*PRUNE:Y)z)', 'Y' ],
        );
        for my $test (@tests) {
            my ($pat, $want, $subject) = @$test;
            $subject //= "axy";
            $REGERROR = "unset";
            ok(!($subject =~ /$pat/), "/$pat/ does not match '$subject'");
            is($REGERROR, $want, "\$REGERROR after /$pat/ fails");
            is($REGMARK, '', "\$REGMARK after /$pat/ fails");
        }

        # The trie can reach a named verb even if its arm cannot finish.
        my $iirex = re::_is_iirex(qr/x/);
        {
            for my $test ([ '(?:ab(*PRUNE:X)cdef|gh(*PRUNE:Y)ijkl)',
                            'ghzzzzab', 'X' ],
                          [ '(?:a(*PRUNE:X)bc|y(*PRUNE:Y)z)',
                            'axy', 'Y' ],
                          [ '(*{ 1 })(?:a(*PRUNE:X)bc|y(*PRUNE:Y)z)',
                            'axy', $iirex ? 'Y' : 'X' ])
            {
                my ($pat, $subject, $want) = @$test;
                $REGERROR = "unset";
                my $matched = $subject =~ /$pat/;
                is($REGERROR, $want,
                   "\$REGERROR after /$pat/ fails on '$subject'");
            }
        }

        # On "ab" the word search starts looking for "aw" and finds "b".
        # There is no room for the dot, but reaching the mark still counts.
        for my $subject (qw(xb ab abx)) {
            $REGERROR = "unset";
            my $matched = $subject =~ /(?:b(*:m)|aw)./;
            if ($subject eq "abx") {
                is($REGMARK, "m", "the last viable word still runs its mark");
            }
            else {
                is($REGERROR, 'm', "mark after b in '$subject'");
            }
        }

        # The same rule seen through a code block. An optimistic block
        # runs once for each start that reaches it, and never at a start
        # without room for the rest. An ordinary block is promised every
        # attempt, so it also runs at the starts near the end. The
        # subjects with a wide character check that the limit is not
        # taken too early in a UTF-8 string.
        {
            our $ran;
            my @tests = (
                # pattern, subject, runs
                [ '(?:ab|cd)(*{ $ran++ })\d\d\d', 'abcdzz',          1 ],
                [ '(?:ab|cd)(*{ $ran++ })\d\d\d', 'zzabcd',          0 ],
                [ '(?:ab|cd)(*{ $ran++ })\d\d\d', "\x{100}zabcd",    0 ],
                [ '(*{ $ran++ })\w\w[xyz]',       'abcd',            2 ],
                [ '(*{ $ran++ })\w\w[xyz]',       "\x{100}bcd",      2 ],
                [ '(*{ $ran++ })\w\w[xyz]',       'ab',              0 ],
                [ '(.*)(*{ $ran++ })[bc]',         'aaaa',            5 ],
                [ '(*{ $ran++ })[xyz]*\z(?!)',     'abc',             4 ],

                [ '(?:ab|cd)(?{ $ran++ })\d\d\d', 'abcdzz',          2 ],
                [ '(?:ab|cd)(?{ $ran++ })\d\d\d', 'zzabcd',          2 ],
                [ '(?:ab|cd)(?{ $ran++ })\d\d\d', "\x{100}zabcd",    2 ],
                [ '(.*)(?{ $ran++ })[bc]',         'aaaa',            15 ],
                [ '(?{ $ran++ })[xyz]*\z(?!)',     'abc',             4 ],
            );
            for my $test (@tests) {
                my ($pat, $subject, $want) = @$test;
                $ran = 0;
                my $matched = $subject =~ /$pat/;
                is($ran, $want, "code block runs for /$pat/ on " . display($subject));
            }

            # The last start with room is still tried.
            my @last = (
                # pattern, subject, match span
                [ '(?:ab|cd)c',          'zzabc',                '2-5' ],
                [ '(?:ab|cd)c',          "\x{100}\x{100}cdc",   '2-5' ],
                [ '(?:ab|cd)\z',         'zzcd',                 '2-4' ],
                [ '(?:ab|cd)$',          "zcd\n",                 '1-3' ],
                [ '(?:ab|cd)(?=e)',      'abcde',                '2-4' ],
                [ '(??{""})ab',          'xxab',                 '2-4' ],
                [ '(??{""})ab.',         "\x{100}ab\x{100}",    '1-4' ],
                [ '(??{""})b$',         "ab\n",                  '1-2' ],
                [ '(??{""})c(?=de)',     'abcde',                '2-3' ],
                [ '(?<=abc)(??{""})d',   'abcd',                 '3-4' ],
                [ '(??{""})\z',         'abc',                  '3-3' ],
                [ '(??{""})',           '',                     '0-0' ],
            );
            for my $test (@last) {
                my ($pat, $subject, $want) = @$test;
                my $got = $subject =~ /$pat/ ? "$-[0]-$+[0]" : "no match";
                is($got, $want, "/$pat/ matches at the last start on " . display($subject));
            }
        }

        # Nothing carries over from an earlier match, and a later
        # successful attempt clears $REGERROR.
        ok(!("zzz" =~ /(??{""})a(*PRUNE:X)bc|qq/),
           "no verb runs against 'zzz'");
        is($REGERROR, 1, '$REGERROR is true when no verb ran');
        ok("axy" =~ /(??{""})a(*PRUNE:X)bc|y/,
           "match after a pruned attempt");
        is($REGERROR, '', '$REGERROR is false after a match');
        is($REGMARK, 1, '$REGMARK is true when no mark is on the path');

        # A mark in a (??{}) pattern stays on the successful path.
        ok("ab" =~ /\A(??{"(*:A)a"})((*:B)x|)/, "mark in (??{})");
        is($REGMARK, 'A', '$REGMARK from a mark in (??{})');
    }

    {
        local $REGMARK;
        my $s = 'ab';
        my $rx = qr/(*:M)(?:(*ACCEPT:A))?a/;
        ok($s =~ /$rx/g, 'the first acceptance can match an empty string');
        is($REGMARK, 'A', 'the empty match records the acceptance name');
        ok($s =~ /$rx/g, 'the next match must advance');
        is($&, 'a', 'the next match takes the ordinary path');
        is($REGMARK, 'M', 'the advancing match records its own mark');
    }

    {
        my $seen;
        my @cases = (
            [ qr/\A(?:(??{'a(*ACCEPT:n)c'})x)?a(?{$seen = $REGMARK})ab\z/,
              'previous', 1, 'abandoned returned pattern' ],
            [ qr/\A(?(DEFINE)(a(*ACCEPT:n)c))(?:(?1)x)?a(?{$seen = $REGMARK})ab\z/,
              'previous', 1, 'abandoned subpattern call' ],
            [ qr/\A(*:o)(?:(??{'a(*ACCEPT:n1)'})x)?
                         (?:(*:p)(??{'a(*ACCEPT:n2)'})x)?
                         a(?{$seen = $REGMARK})ab\z/x,
              'o', 'o', 'two abandoned returned patterns' ],
            [ qr/\A(??{'a(?:a(*ACCEPT:n))?'})ab(?{$seen = $REGMARK})\z/,
              'previous', 1, 'retried returned pattern' ],
            [ qr/\A(??{'a(*ACCEPT:n)c'})ab(?{$seen = $REGMARK})\z/,
              'n', 'n', 'successful returned pattern' ],
        );
        for my $case (@cases) {
            my ($pattern, $during, $after, $description) = @$case;
            local $REGMARK = 'previous';
            $seen = undef;
            ok('aab' =~ $pattern, "$description still matches");
            is($seen, $during, "mark in the block after $description");
            is($REGMARK, $after, "published mark after $description");
        }
    }

    {
        local $REGMARK = 'old mark';
        local $REGERROR = 'old error';
        my @seen;
        ok('a' =~ /\A(?:a(*:M)(?{push @seen, $REGMARK})x
                       |a(?{push @seen, $REGMARK}))/x,
           'a later alternative succeeds without the mark');
        is(join('|', @seen), 'M|old mark', 'each block sees its own path');

        ok('aa' =~ /\Aa(*:a)(??{$REGMARK})\z/,
           'a returned pattern can use the current mark as its source');
    }

    {
        local $REGMARK = 'old mark';
        local $REGERROR = 'old error';
        my @seen;
        ok('ab' =~ /a(*:M)(?{push @seen, $REGMARK, $REGERROR})[xz]
                    |b(?{push @seen, $REGMARK, $REGERROR})/x,
           'a later start succeeds without the mark');
        is(join('|', @seen), 'M|old error|old mark|old error',
           'the earlier attempt does not change the later block view');
    }

    {
        my $inner = qr/(*:M)b/;
        my @cases = (
            [ qr/a(??{$inner})/,             1, 'M', '', 'a returned mark' ],
            [ qr/a(??{$inner})(?{1})/,       1, 'M', '', 'a following code block' ],
            [ qr/a(??{$inner})(?{local $REGMARK = 'temporary'})/,
              1, 'M', '', 'a code block with a localized mark' ],
            [ qr/\Aa(??{$inner})x/,         0, '', 'M', 'failure after a returned mark' ],
            [ qr/\A(?:a(??{$inner})x|ab)/,  1, 1, '', 'a returned mark on an abandoned path' ],
            [ qr/a(??{'(*FAIL:F)'})/,        0, '', 'F', 'a returned failing verb' ],
        );
        for my $case (@cases) {
            my ($pattern, $matches, $mark, $error, $description) = @$case;
            local $REGMARK = 'old mark';
            local $REGERROR = 'old error';
            is('ab' =~ $pattern ? 1 : 0, $matches, "$description still decides the match");
            is($REGMARK, $mark, "$description sets the mark");
            is($REGERROR, $error, "$description sets the error value");
        }

        {
            my $calls = 0;
            my $seen_error;
            local $REGMARK = 'old mark';
            local $REGERROR = 'old error';
            ok('ab' =~ /(??{++$calls == 1 ? '(*:M)x' : 'b'})(?{$seen_error = $REGERROR})/,
               'match after a returned pattern fails at an earlier start');
            is($seen_error, 'old error',
               'a later code block does not see the error value of an earlier start');
            is($REGMARK, 1, 'a verb at an earlier start counts but its name does not');
            is($REGERROR, '', 'success at a later start clears the error value');
        }

        {
            my $s = 'ab';
            my @marks;
            my $calls = 0;
            local $REGMARK = 'old mark';
            local $REGERROR = 'old error';
            $s =~ s/(??{++$calls == 1 ? 'a(*:A)' : 'b'})/
                push(@marks, $REGMARK, $REGERROR);
                ($REGMARK, $REGERROR) = ('replacement mark', 'replacement error');
                ''/eg;
            is(join('|', @marks), 'A||replacement mark|replacement error',
               'a returned verb counts only in the search that entered it');
        }
    }

    {
        # A match leaves $REGMARK and $REGERROR alone until it ends. A code
        # block sees the values from before it, except for a name on its own
        # path. How often it runs depends on the start positions that the
        # optimizer skips, so list the values without repeats.
        my ($calls, @seen);
        my $see = sub {
            my $now = join '/', map { $_ // 'undef' } $REGMARK, $REGERROR;
            push @seen, $now unless @seen && $seen[-1] eq $now;
        };

        my $check = sub {
            for my $case (@_) {
                my ($what, $code, $seen, $after) = @$case;
                local ($REGMARK, $REGERROR);
                'a' =~ /a(*:x)/ or die;
                $calls = 0;
                @seen  = ();
                $code->();

                my $got = "$REGMARK/$REGERROR";
                is("@seen", $seen, "$what: what a block sees");
                is($got, $after, "$what: values afterwards");
            }
        };

        my @cases = (
            # description, code, values seen, values afterwards
            [ 'a verb, several starts',
              sub { 'zzab' =~ /(?{$see->()})(?:a|z)[bc](*:y)/ },
              'x/', 'y/' ],
            [ 'a verb, one start',
              sub { 'zzab' =~ /(?{$see->()})ab(*:y)/ },
              'x/', 'y/' ],
            [ 'after a verb without a name',
              sub { 'zzab' =~ /a(*PRUNE)(?{$see->()})/ },
              'x/', '1/' ],
            [ 'no verb',
              sub { 'zzab' =~ /(?{$see->()})(?:a|z)[bc]/ },
              'x/', 'x/' ],
            [ 'a failed match',
              sub { 'zza' =~ /(?{$see->()})z(*:y)[qr]/ },
              'x/', '/y' ],
            [ 'a name on a failed path',
              sub { 'zab' =~ /(?{$see->()})(?:z(*:y)q|a)/ },
              'x/', '1/' ],
            [ 'list m//g',
              sub { my @got = 'abzz' =~ /(?{$see->()})(?:a(*:A)|b(*:B)|z(*:Z)q)/g },
              'x/ A/ B/', 'B/' ],
            [ 'scalar m//g',
              sub { my $s = 'abzz'; 1 while $s =~ /(?{$see->()})(?:a(*:A)|b(*:B))/g },
              'x/ A/ B/', '/1' ],
            [ 's///g',
              sub { (my $s = 'abzz') =~ s/(?{$see->()})(?:a(*:A)|b(*:B))/-/g },
              'x/ A/ B/', 'B/' ],
            [ 's///ge',
              sub { (my $s = 'abzz') =~ s/(?{$see->()})(?:a(*:A)|b(*:B))/lc $&/ge },
              'x/ A/ B/', 'B/' ],
            [ 's/// on a number',
              sub { (my $s = 12) =~ s/(?{$see->()})1(*:y)/3/ },
              'x/', 'y/' ],
            [ 'split',
              sub { my @got = split /(?{$see->()})(?:a(*:A)|b(*:B))/, 'xaybzz' },
              'x/ A/ B/', 'B/' ],
        );

        $check->(@cases);

        # A pattern returned by (??{ }) can have a verb when the pattern
        # around it has none. Entering it does not change the variables.
        @cases = (
            [ 'an abandoned pattern',
              sub { 'ab' =~ /\A(?:(??{'a(*:M)q'})|(?{$see->()})ab)/ },
              'x/', '1/' ],
            [ 'a failed match',
              sub { 'ab' =~ /\A(?:(??{'a(*:M)q'})|(?{$see->()})a[qr])/ },
              'x/', '/M' ],
            [ 'a returned verb without a name',
              sub { 'ab' =~ /\A(??{'a(*PRUNE)'})(?{$see->()})b/ },
              'x/', '1/' ],
            [ 'no verb in the returned pattern',
              sub { 'ab' =~ /\A(?:(??{'aq'})|(?{$see->()})ab)/ },
              'x/', 'x/' ],
            [ 'list m//g, verbs in both searches',
              sub { my @got = 'ab' =~ /(??{$calls++ ? '(*:B)q' : 'a(*:A)'})
                                      |(?{$see->()})[q]/gx },
              'A/', 'A/' ],
            [ 'list m//g, a verb in the second search',
              sub { my @got = 'ab' =~ /(??{$calls++ ? '(*:B)q' : 'a'})
                                      |(?{$see->()})[q]/gx },
              'x/', 'x/' ],
            [ 's///g, verbs in both searches',
              sub { (my $s = 'ab') =~ s/(??{$calls++ ? '(*:B)q' : 'a(*:A)'})
                                       |(?{$see->()})[q]/-/gx },
              'A/', 'A/' ],
            [ 's///ge, verbs in both searches',
              sub { (my $s = 'ab') =~ s/(??{$calls++ ? '(*:B)q' : 'a(*:A)'})
                                       |(?{$see->()})[q]/lc $&/gex },
              'A/', 'A/' ],
            [ 's///ge, a verb in the second search',
              sub { (my $s = 'ab') =~ s/(??{$calls++ ? '(*:B)q' : 'a'})
                                       |(?{$see->()})[q]/lc $&/gex },
              'x/', 'x/' ],
            [ 's///ge, a verb in the first and third searches',
              sub { (my $s = 'abc')
                        =~ s/(??{('a(*:A)', 'b', '(*:C)q')[$calls++] || 'q'})
                            |(?{$see->()})[q]/lc $&/gex },
              'A/', 'A/' ],
            [ 'split, verbs in both searches',
              sub { my @got = split /(??{$calls++ ? '(*:B)q' : 'a(*:A)'})
                                    |(?{$see->()})[q]/x, 'abc' },
              'A/', 'A/' ],
        );

        $check->(@cases);
    }

    {
        # A failed match leaves the name of a verb in $REGERROR. A code
        # block in a later match can read it until that match ends, even
        # on a path that has passed a name of its own.
        my @seen;
        my $see = sub {
            my $now = join '/', map { $_ // 'undef' } $REGMARK, $REGERROR;
            push @seen, $now unless @seen && $seen[-1] eq $now;
        };

        my @cases = (
            # description, code, values seen, values afterwards
            [ 'before a name',
              sub { 'ac' =~ /a(?{$see->()})(*:y)/ },
              '/x', 'y/' ],
            [ 'after a name',
              sub { 'ac' =~ /a(*:y)(?{$see->()})/ },
              'y/x', 'y/' ],
            [ 'after a name on a path that failed',
              sub { 'ac' =~ /a(?:(*:y)b|(?{$see->()})c)(*:z)/ },
              '/x', 'z/' ],
            [ 'no verb',
              sub { 'ac' =~ /a(?{$see->()})/ },
              '/x', '/x' ],

            [ 'a returned name',
              sub { 'ac' =~ /(??{'a(*:y)'})(?{$see->()})/ },
              'y/x', 'y/' ],
            [ 'a returned name on a path that failed',
              sub { 'ac' =~ /a(?:(??{'(*:y)b'})|(?{$see->()})c)/ },
              '/x', '1/' ],

            [ 'a match that fails',
              sub { 'ac' =~ /a(*:y)(?{$see->()})[bd]/ },
              'y/x', '/y' ],
            [ 's///g',
              sub { (my $s = 'ac') =~ s/(?{$see->()})(?:a(*:A)|c(*:C))/-/g },
              '/x A/', 'C/' ],
            [ 'list m//g',
              sub { my @got = 'ac' =~ /(?{$see->()})(?:a(*:A)|c(*:C))/g },
              '/x A/', 'C/' ],
        );

        for my $case (@cases) {
            my ($what, $code, $seen, $after) = @$case;
            local ($REGMARK, $REGERROR);
            'ac' !~ /^a(*:x)[bd]/ or die;
            @seen = ();
            $code->();

            my $got = "$REGMARK/$REGERROR";
            is("@seen", $seen, "$what: what a block sees after a failed match");
            is($got, $after, "$what: values afterwards");
        }

        # An m?? that has matched makes no search until it is reset, so it
        # leaves the values of the match before.
        {
            local ($REGMARK, $REGERROR);
            my @got;
            my $cond = qr<a(*:x)(?(?{$REGERROR})b|c)>;
            for my $turn (1 .. 4) {
                my $ok = 'ab' =~ m?\b$cond?;
                push @got, ($ok ? 'yes' : 'no') . " $REGMARK/$REGERROR";
            }
            is(join(', ', @got), 'no /x, yes x/, no x/, no x/',
               'm?? with a condition on $REGERROR');
        }
    }

    {
        # $REGMARK can itself be the string that is matched. The operator
        # works on the value from before the match, and the variable gets
        # its new value as it does for any other string. A name longer
        # than the string needs more room than the string has.
        package StringObject {
            use overload '""' => sub { $_[0][0] };
        }
        package TiedString {
            sub TIESCALAR { my ($class, $value) = @_; bless [ $value ], $class }
            sub FETCH { $_[0][0] }
            sub STORE { $_[0][0] = $_[1] }
        }

        my $value = join 'X', 'a' .. 'c';
        my $cut   = sub { $_[0] = "zz$value"; substr($_[0], 0, 2, '') };
        my $sub   = sub { my $code = shift; $code->($_[0]) };

        my @kinds = (
            # description, how to run the code on the variable
            [ 'the variable',  sub { $REGMARK = $value; $_[0]->($REGMARK) } ],
            [ 'a constant',    sub { $REGMARK = 'aXbXc'; $_[0]->($REGMARK) } ],
            [ 'a loop alias',  sub { $REGMARK = $value; my @got;
                                     @got = $_[0]->($_) for $REGMARK; @got } ],
            [ 'an argument',   sub { $REGMARK = $value; $sub->($_[0], $REGMARK) } ],
            [ 'a reference',   sub { $REGMARK = $value; my $ref = \$REGMARK;
                                     $_[0]->($$ref) } ],
            [ 'a cut string',  sub { $cut->($REGMARK); $_[0]->($REGMARK) } ],
            [ 'an object',     sub { $REGMARK = bless [ $value ], 'StringObject';
                                     $_[0]->($REGMARK) } ],
        );

        for my $name ('Q', 'N' x 200) {
            my $letter = qr/(\w)(*:$name)/;
            my $x      = qr/X(*:$name)/;
            my $none   = qr/X(*:$name)z/;

            my @ops = (
                # description, code, result, $REGMARK afterwards
                [ 'm//',          sub { $_[0] =~ $x; "$`<$&>$'" }, 'a<X>bXc', $name ],
                [ 'list m//',     sub { $_[0] =~ /(.)$x(.)/ }, 'a b', $name ],
                [ 'list m//g',    sub { $_[0] =~ /$letter/g }, 'a X b X c', $name ],
                [ 'counting m//g', sub { my $n = () = $_[0] =~ /$letter/g; $n }, 5, $name ],
                [ 'scalar m//g',  sub { $_[0] =~ /$x/g; "$& " . (pos($_[0]) // 'undef') },
                  'X undef', $name ],
                [ 's///',         sub { $_[0] =~ s/$x/-/ }, 1, 'a-bXc' ],
                [ 's///g',        sub { $_[0] =~ s/$x/-/g }, 2, 'a-b-c' ],
                [ 's///ge',       sub { $_[0] =~ s/$x/lc $&/ge }, 2, 'axbxc' ],
                [ 's///r',        sub { $_[0] =~ s/$x/-/r }, 'a-bXc', $name ],
                [ 's///gr',       sub { $_[0] =~ s/$x/-/gr }, 'a-b-c', $name ],
                [ 's///ger',      sub { $_[0] =~ s/$x/lc $&/ger }, 'axbxc', $name ],
                [ 's///r with no match', sub { my $s = $_[0] =~ s/$none/-/r; $s },
                  'aXbXc', '' ],
                [ 'split',        sub { split /$x/, $_[0] }, 'a b c', $name ],
                [ 'split with a capture', sub { split /(X)(*:$name)/, $_[0] },
                  'a X b X c', $name ],
            );

            my $length = length $name;
            for my $op (@ops) {
                my ($what, $code, $want, $after) = @$op;
                my (@got, @want);
                for my $kind (@kinds) {
                    my ($string, $run) = @$kind;
                    local ($REGMARK, $REGERROR);
                    push @got,  "$string: @{[ $run->($code) ]}, $REGMARK";
                    push @want, "$string: $want, $after";
                }
                s/N{200}/NAME/g for @got, @want;

                is(join("\n", @got), join("\n", @want),
                   "$what on \$REGMARK, name of length $length");
            }

            # The variable keeps the tied object and reads from it.
            for my $op (@ops) {
                my ($what, $code, $want) = @$op;
                local $REGMARK;
                tie $REGMARK, 'TiedString', $value;
                my $got = join ' ', $code->($REGMARK);
                untie $REGMARK;

                is($got, $want, "$what on a tied \$REGMARK, name of length $length");
            }
        }

        {
            # the variable is the only one that has this regexp
            local $REGMARK = ${ eval "qr/$value/" };
            my $name = 'N' x 200;
            my @got  = split /X(*:$name)/, $REGMARK;
            is("@got", '(?^:a b c)', 'split on a regexp in $REGMARK');
        }

        {
            local $REGMARK = 10203.5;
            $REGMARK =~ s/0(*:Q)/-/g;
            is($REGMARK, '1-2-3.5', 's///g on a number in $REGMARK');
        }

        {
            local ($REGMARK, $REGERROR) = ('old mark', $value);
            my @got = $REGERROR =~ /(\w)(*:Q)/g;
            is("@got", 'a X b X c', 'list m//g on $REGERROR');
            is("$REGMARK/$REGERROR", 'Q/', 'values after list m//g on $REGERROR');
        }

        {
            local ($REGMARK, $REGERROR) = ($value, $value);
            my @got = split /X(*:Q)/, $REGERROR;
            is("@got", 'a b c', 'split on $REGERROR when $REGMARK has the same string');
        }
    }

    {
        # (??{ }) keeps what it compiled on the variable that had the
        # string. A new value from the matcher has to drop that, and
        # everything else that is kept about the old value.
        local ($REGMARK, $REGERROR);

        $REGMARK = '(*:M)b';
        ok('ab' =~ /a(??{ $REGMARK })/, 'a pattern in $REGMARK sets $REGMARK');
        is($REGMARK, 'M', '... to its own mark');
        ok('aM' =~ /a(??{ $REGMARK })/, '... which is then used as a pattern');

        $REGERROR = '(*:M)b';
        ok('ac' !~ /a(??{ $REGERROR })/, 'a pattern in $REGERROR sets $REGERROR');
        is($REGERROR, 'M', '... to its own mark');
        ok('aM' =~ /a(??{ $REGERROR })/, '... which is then used as a pattern');

        $REGMARK = 'b';
        ok('ab' =~ /a(??{ $REGMARK })(*:M)/, 'a mark after a pattern in $REGMARK');
        ok('aM' =~ /a(??{ $REGMARK })/, '... is then used as a pattern');

        for my $case ([ 'ab', 1 ], [ 'aa', 0 ]) {
            my ($string, $want) = @$case;
            my $got = $string =~ /^(?{ $REGMARK = 'a' })(??{ $REGMARK })
                                   (*:b)(??{ $REGMARK })$/x;
            is($got ? 1 : 0, $want, "\$REGMARK is two patterns in one match on $string");
        }

        $REGMARK = 'b';
        ok('ab' =~ /a(??{ $REGMARK })/, 'a pattern in $REGMARK');
        ok('x' =~ /x(*:M)/, '... and another match that sets a mark');
        ok('aM' =~ /a(??{ $REGMARK })/, '... which is then used as a pattern');

        $REGMARK = 'abc';
        pos($REGMARK) = 2;
        ok('x' =~ /x(*:long)/, 'a match sets $REGMARK when it has a position');
        is(pos $REGMARK, undef, '... and the position is gone');

        my $length;
        ok('ab' =~ /(?{ $REGMARK = "\x{100}" })a
                    (?: (*:M)(?{ $REGMARK = "\x{100}\x{100}\x{100}";
                                 $length = length $REGMARK })x
                      | (?{ $length = length $REGMARK })b)/x,
           'a block changes $REGMARK while it shows a mark');
        is($length, 1, 'a later block sees the length of the earlier value');
    }

    {
        # A block can make a pattern with a verb from the old mark. Entering
        # that pattern does not change the variable, so the block returns the
        # same pattern at every start.
        our ($REGMARK, $REGERROR);
        local ($REGMARK, $REGERROR) = 'b(*:Q)';
        my @seen;
        ok('aab' =~ /(??{ push @seen, $REGMARK; $REGMARK })/, 'a pattern with a verb in $REGMARK');
        is("$-[0]-$+[0]", '2-3', '... is the same at each start');
        is(join('|', @seen), join('|', ('b(*:Q)') x 3), '... as the block sees');
        is($REGMARK, 'Q', '... and has the new name after the match');
    }

    {
        # Showing a mark to a code block resets pos() of $REGMARK. When that
        # is the string being matched, the block still sees its own position.
        # After the match the variable has a new value, and no position.
        our ($REGMARK, $REGERROR);
        my $inner = qr/(*:M)b/;
        my @cases = (
            [ 'a mark',             qr/a(*:M)b(?{ push @::seen, pos })
                                       c(?{ push @::seen, pos })/x ],
            [ 'a returned pattern', qr/a(??{ $inner })(?{ push @::seen, pos })
                                       c(?{ push @::seen, pos })/x ],
        );

        for my $case (@cases) {
            my ($what, $re) = @$case;
            for my $name ('REGMARK', 'REGERROR') {
                for my $tail ('', '[yz]') {
                    local ($REGMARK, $REGERROR);
                    local @::seen;
                    my $slot   = $name eq 'REGMARK' ? \$REGMARK : \$REGERROR;
                    my $result = $tail ? 'fails' : 'matches';

                    $$slot = 'xabcd';
                    pos($$slot) = 1;
                    my $got = $$slot =~ /$re$tail/ ? 'matches' : 'fails';
                    is($got, $result, "$what $result on \$$name");
                    is("@::seen", '3 4', '... with pos() in each block');
                    is(pos $$slot, undef, '... and none afterwards');
                }
            }
        }

        # The match gives the variable another value, so m//g and s///ge have
        # no position to set in it, and the next match looks at all of it.
        for my $name ('Q', 'N' x 200) {
            local ($REGMARK, $REGERROR);

            for my $slot (\($REGMARK, $REGERROR)) {
                my $what = $slot == \$REGMARK ? 'REGMARK' : 'REGERROR';

                $$slot = 'xyzab';
                ok($$slot =~ /ab(*:$name)/g, "m//g on \$$what");
                is(pos $$slot, undef, '... leaves no pos()');

                local @::seen;
                $$slot = 'xyzab';
                $$slot =~ s/[xa](*:$name)/push @::seen, pos $$slot; '-'/ge;
                is($$slot, '-yz-b', "s///ge on \$$what");
                is(join(' ', map { $_ // 'undef' } @::seen), 'undef undef',
                   '... has no pos() in the replacement');
            }
        }

        # The position counts characters of the string, not of the name.
        for my $case ([ "\x{e9}\x{e9}b", "\x{101}\x{102}", 'a wide name' ],
                      [ "\x{101}\x{e9}b", 'M', 'a wide string' ])
        {
            my ($string, $name, $what) = @$case;
            for my $tied (0, 1) {
                local $REGMARK = $string;
                tie $REGMARK, 'TiedString', $string if $tied;
                local @::seen;
                my $got = $REGMARK =~ /..(*:$name)(?{ push @::seen, pos })
                                       b(?{ push @::seen, pos })/x;
                untie $REGMARK if $tied;
                ok($got, "match with $what" . ($tied ? ', tied' : ''));
                is("@::seen", '2 3', '... and pos() in each block');
            }
        }
    }

    {
        # The name of a verb is part of the text of the pattern, so it has
        # the characters of a UTF-8 pattern and the bytes of any other.
        our ($REGMARK, $REGERROR);
        my $wide  = "\x{101}\x{e9}\x{102}";
        my $bytes = "\x{e9}\x{e8}";

        # name, pattern text after the verb, description
        my @names = (
            [ $wide,  '',          'a wide name' ],
            [ $bytes, '',          'a name with high bytes' ],
            [ $bytes, '\x{100}?',  'the same before a wide escape' ],
            [ $bytes, "\x{100}?",  'the same in a UTF-8 pattern' ],
            [ 'name', "\x{100}?",  'an ASCII name in a UTF-8 pattern' ],
        );

        for my $case (@names) {
            my ($name, $rest, $what) = @$case;

            for my $verb ('', qw(MARK PRUNE SKIP THEN COMMIT ACCEPT)) {
                local ($REGMARK, $REGERROR);
                my $pattern = "a(*$verb:$name)$rest";
                # a (*SKIP:NAME) needs its mark, which gives the name
                $pattern = "(*:$name)$pattern" if $verb eq 'SKIP';

                ok('a' =~ /$pattern/, "(*$verb:NAME) matches with $what");
                is($REGMARK, $name, '... and sets $REGMARK');
                ok('a' =~ /(??{ $pattern })/, '... also in a returned pattern');
                is($REGMARK, $name, '... and sets $REGMARK');

                next if $verb eq 'ACCEPT';      # nothing after it can fail
                ok('ab' !~ /$pattern[xy]/, '... and fails before a class');
                is($REGERROR, $name, '... and sets $REGERROR');
                ok('ab' !~ /(??{ $pattern })[xy]/, '... also when returned');
                is($REGERROR, $name, '... and sets $REGERROR');
            }

            ok('a' !~ /a(*FAIL:$name)$rest/, "(*FAIL:NAME) with $what");
            is($REGERROR, $name, '... sets $REGERROR');

            # The search goes on at the mark, not one character further on.
            # The mark can be in a pattern of the other encoding.
            my $mark = qr/aa(*MARK:$name)/;
            for my $pattern ("aa(*MARK:$name)", q[(??{ $mark })]) {
                use re "eval";
                local @::starts;
                ok("aaaaaaab" !~ /(?{ push @::starts, pos })$pattern
                                  a(*SKIP:$name)$rest[xy]/x, "(*SKIP:NAME) with $what");
                is("@::starts[0, 1]", "0 2", "... goes on at the mark");
            }
        }
    }

    {
        # A pattern built at run time by (??{}) is freed when matching
        # backtracks out of it, but $REGERROR and $REGMARK may still need
        # the names of the verbs it ran. Each case runs in its own perl
        # because reading a freed name panics.
        my @tests = (
            [ '"a" =~ /\A(?:(??{"a(*PRUNE:$n)bc"})|q(*:Q)q)/; print $REGERROR',
              'X' ],
            [ '"a" =~ /(??{"a(*COMMIT:$n)x"})|q(*:Q)q/; print $REGERROR',
              'X' ],
            [ '"a" =~ /\A(?:(??{"a(*:$n)x"})|q(*:Q)q)/; print $REGERROR',
              'X' ],
            [ '"ab" =~ /\A(?:(??{"a(*THEN:$n)x"})|q(*:Q)q)/; print $REGERROR',
              'X' ],
            [ '"ab" =~ /\A(??{"a(*:$n)"})b|(*:Q)q/; print $REGMARK',
              'X' ],

            # the name from the first start position outlives its pattern
            [ '"axy" =~ /(??{"a(*PRUNE:$n)bc"})|q(*:Q)q/; print $REGERROR',
              'X' ],
            [ '"axy" =~ /(??{"a(*:$n)bc"})|q(*:Q)q/; print $REGERROR',
              'X' ],
            [ '"axy" =~ /(?>(??{"a(*:$n)"}))bc|q(*:Q)q/; print $REGERROR',
              'X' ],
            [ '"axy" =~ /(?=(??{"a(*:$n)"}))ab|q(*:Q)q/; print $REGERROR',
              'X' ],

            # (*COMMIT) fails the body of the negative lookahead, so the
            # assertion holds and its name is not on the successful path
            [ '"ab" =~ /\A(?:(?!(??{"a(*COMMIT:$n)x"}))a|(*:Q)z)/; print $REGMARK',
              '1' ],

            # the (??{}) body matches, then an atomic group or lookaround
            # around it finishes and later backtracking frees it
            [ '"axy" =~ /\A(?:(?>(??{"a(*:$n)"}))bc|q(*:Q)q)/; print $REGERROR',
              'X' ],
            [ '"axy" =~ /\A(?:(?=(??{"a(*:$n)"}))ab|q(*:Q)q)/; print $REGERROR',
              'X' ],
            [ '"ab" =~ /\A(?:(?!(??{"a(*:$n)"}))|q(*:Q)q)/; print $REGERROR',
              'X' ],
            [ '"ab" =~ /\A(?!(??{"a(*:$n)"}))|ab|(*:Q)z/; print $REGMARK',
              '1' ],
            [ '"axy" =~ /\A(?:(?>(??{"a(?<=(*:$n)a)"}))bc|q(*:Q)q)/; print $REGERROR',
              'X' ],

            # a qr// built at run time, and a (*SKIP:NAME) from (??{})
            # that finds an outer mark
            [ '"a" =~ /\A(?:(??{qr{a(*PRUNE:$n)bc}})|q(*:Q)q)/; print $REGERROR',
              'X' ],
            [ '"axy" =~ /\A(?:(?>(??{qr{a(*:$n)}}))bc|q(*:Q)q)/; print $REGERROR',
              'X' ],
            [ '"aab" =~ /\A(?:(*:X)a(??{"a(*SKIP:$n)"})c|(*:Q)z)/; print $REGERROR',
              'X' ],

            # the pattern is cached on $p until the code block assigns to it
            [ 'my $p = "a(*:$n)"; "axy" =~ /\A(?:(?>(??{$p}))(?{$p=""})bc|q(*:Q)q)/; print $REGERROR',
              'X' ],

            # ... or assigns to it only after matching has backtracked
            # out of the pattern, which then frees it
            [ 'my $p = "a(*:$n)"; "axy" =~ /\A(?:(?>(??{$p}))bc|(?{$p=""})q(*:Q)q)/; print $REGERROR',
              'X' ],

            # a code block sets $REGMARK before it runs, here from a
            # pattern that has been freed
            [ 'my $p = "a(*:$n)"; "axy" =~ /\A(?:(?>(??{$p}))bc|(?{$p=""})(?{print "ok"})q)/',
              'ok' ],
            [ '"axy" =~ /\A(?:(?>(??{"a(*:$n)"}))bc|(?{1})(?{print "ok"})q)/',
              'ok' ],

            # $REGMARK is copied when the match ends, so freeing the
            # pattern afterwards does not matter
            [ 'my $p = "a(*:$n)"; "ab" =~ /\A(??{$p})b|(*:Q)q/; $p = ""; print $REGMARK',
              'X' ],

            # (*FAIL:NAME) sets $REGERROR too
            [ '"a" =~ /\A(?:(??{"a(*FAIL:$n)"})|q(*:Q)q)/; print $REGERROR',
              'X' ],

            # a code block dies, either after matching has backtracked out
            # of the pattern and freed it, or while the pattern is still on
            # the savestack, which then frees it while unwinding the die
            [ 'eval { "axy" =~ /\A(?:(?>(??{"a(*:$n)"}))bc|(?{die "died\n"})q)/ };'
              . ' print $@ eq "died\n" ? "ok" : $@',
              'ok' ],
            [ 'eval { "axy" =~ /\A(??{"a(*:$n)"})(?{die "died\n"})/ };'
              . ' print $@ eq "died\n" ? "ok" : $@',
              'ok' ],

            # an (*ACCEPT:NAME) in the pattern is backtracked past
            [ '"ab" =~ /\A(*:A)(?:(??{"a(*ACCEPT:$n)"})c|ab)/; print $REGMARK',
              'A' ],
            [ '"abd" =~ /\A(*:A)(?:(??{"a(*ACCEPT:$n)"})c|(??{"a(*ACCEPT:$n$n)"})x|abd)/; print $REGMARK',
              'A' ],
        );
        for my $test (@tests) {
            my ($code, $want) = @$test;
            fresh_perl_is('our ($REGMARK, $REGERROR); my $n = "X"; ' . $code,
                          $want, {}, "verb name from (??{}): $code");
        }
    }

    {
        my $message = '\K test';
        my $x;
        $x = "abc.def.ghi.jkl";
        $x =~ s/.*\K\..*//;
        is($x, "abc.def.ghi", $message);

        $x = "one two three four";
        $x =~ s/o+ \Kthree//g;
        is($x, "one two  four", $message);

        $x = "abcde";
        $x =~ s/(.)\K/$1/g;
        is($x, "aabbccddee", $message);
    }

    {
        sub kt {
            return '4' if $_[0] eq '09028623';
        }
        # Nested EVAL using PL_curpm (via $1 or friends)
        my $re;
        our $grabit = qr/ ([0-6][0-9]{7}) (??{ kt $1 }) [890] /x;
        $re = qr/^ ( (??{ $grabit }) ) $ /x;
        my @res = '0902862349' =~ $re;
        is(join ("-", @res), "0902862349",
	   'PL_curpm is set properly on nested eval');

        our $qr = qr/ (o) (??{ $1 }) /x;
        ok 'boob'=~/( b (??{ $qr }) b )/x && 1, "PL_curpm, nested eval";
    }

    {
        use charnames ":full";
        like "\N{ROMAN NUMERAL ONE}", qr/\p{Alphabetic}/, "I =~ Alphabetic";
        like "\N{ROMAN NUMERAL ONE}", qr/\p{Uppercase}/,  "I =~ Uppercase";
        unlike "\N{ROMAN NUMERAL ONE}", qr/\p{Lowercase}/,  "I !~ Lowercase";
        like "\N{ROMAN NUMERAL ONE}", qr/\p{IDStart}/,    "I =~ ID_Start";
        like "\N{ROMAN NUMERAL ONE}", qr/\p{IDContinue}/, "I =~ ID_Continue";
        like "\N{SMALL ROMAN NUMERAL ONE}", qr/\p{Alphabetic}/, "i =~ Alphabetic";
        unlike "\N{SMALL ROMAN NUMERAL ONE}", qr/\p{Uppercase}/,  "i !~ Uppercase";
        like "\N{SMALL ROMAN NUMERAL ONE}", qr/\p{Uppercase}/i,  "i =~ Uppercase under /i";
        unlike "\N{SMALL ROMAN NUMERAL ONE}", qr/\p{Titlecase}/,  "i !~ Titlecase";
        like "\N{SMALL ROMAN NUMERAL ONE}", qr/\p{Titlecase}/i,  "i =~ Titlecase under /i";
        like "\N{ROMAN NUMERAL ONE}", qr/\p{Lowercase}/i,  "I =~ Lowercase under /i";

        like "\N{SMALL ROMAN NUMERAL ONE}", qr/\p{Lowercase}/,  "i =~ Lowercase";
        like "\N{SMALL ROMAN NUMERAL ONE}", qr/\p{IDStart}/,    "i =~ ID_Start";
        like "\N{SMALL ROMAN NUMERAL ONE}", qr/\p{IDContinue}/, "i =~ ID_Continue"
    }

    {   # More checking that /i works on the few properties that it makes a
        # difference.  Uppercase, Lowercase, and Titlecase were done in the
        # block above
        like "A", qr/\p{PosixUpper}/,  "A =~ PosixUpper";
        like "A", qr/\p{PosixUpper}/i,  "A =~ PosixUpper under /i";
        unlike "A", qr/\p{PosixLower}/,  "A !~ PosixLower";
        like "A", qr/\p{PosixLower}/i,  "A =~ PosixLower under /i";
        unlike "a", qr/\p{PosixUpper}/,  "a !~ PosixUpper";
        like "a", qr/\p{PosixUpper}/i,  "a =~ PosixUpper under /i";
        like "a", qr/\p{PosixLower}/,  "a =~ PosixLower";
        like "a", qr/\p{PosixLower}/i,  "a =~ PosixLower under /i";

        like uni_to_native("\xC0"), qr/\p{XPosixUpper}/,  "\\xC0 =~ XPosixUpper";
        like uni_to_native("\xC0"), qr/\p{XPosixUpper}/i,  "\\xC0 =~ XPosixUpper under /i";
        unlike uni_to_native("\xC0"), qr/\p{XPosixLower}/,  "\\xC0 !~ XPosixLower";
        like uni_to_native("\xC0"), qr/\p{XPosixLower}/i,  "\\xC0 =~ XPosixLower under /i";
        unlike uni_to_native("\xE0"), qr/\p{XPosixUpper}/,  "\\xE0 !~ XPosixUpper";
        like uni_to_native("\xE0"), qr/\p{XPosixUpper}/i,  "\\xE0 =~ XPosixUpper under /i";
        like uni_to_native("\xE0"), qr/\p{XPosixLower}/,  "\\xE0 =~ XPosixLower";
        like uni_to_native("\xE0"), qr/\p{XPosixLower}/i,  "\\xE0 =~ XPosixLower under /i";

        like uni_to_native("\xC0"), qr/\p{UppercaseLetter}/,  "\\xC0 =~ UppercaseLetter";
        like uni_to_native("\xC0"), qr/\p{UppercaseLetter}/i,  "\\xC0 =~ UppercaseLetter under /i";
        unlike uni_to_native("\xC0"), qr/\p{LowercaseLetter}/,  "\\xC0 !~ LowercaseLetter";
        like uni_to_native("\xC0"), qr/\p{LowercaseLetter}/i,  "\\xC0 =~ LowercaseLetter under /i";
        unlike uni_to_native("\xC0"), qr/\p{TitlecaseLetter}/,  "\\xC0 !~ TitlecaseLetter";
        like uni_to_native("\xC0"), qr/\p{TitlecaseLetter}/i,  "\\xC0 =~ TitlecaseLetter under /i";
        unlike uni_to_native("\xE0"), qr/\p{UppercaseLetter}/,  "\\xE0 !~ UppercaseLetter";
        like uni_to_native("\xE0"), qr/\p{UppercaseLetter}/i,  "\\xE0 =~ UppercaseLetter under /i";
        like uni_to_native("\xE0"), qr/\p{LowercaseLetter}/,  "\\xE0 =~ LowercaseLetter";
        like uni_to_native("\xE0"), qr/\p{LowercaseLetter}/i,  "\\xE0 =~ LowercaseLetter under /i";
        unlike uni_to_native("\xE0"), qr/\p{TitlecaseLetter}/,  "\\xE0 !~ TitlecaseLetter";
        like uni_to_native("\xE0"), qr/\p{TitlecaseLetter}/i,  "\\xE0 =~ TitlecaseLetter under /i";
        unlike "\x{1C5}", qr/\p{UppercaseLetter}/,  "\\x{1C5} !~ UppercaseLetter";
        like "\x{1C5}", qr/\p{UppercaseLetter}/i,  "\\x{1C5} =~ UppercaseLetter under /i";
        unlike "\x{1C5}", qr/\p{LowercaseLetter}/,  "\\x{1C5} !~ LowercaseLetter";
        like "\x{1C5}", qr/\p{LowercaseLetter}/i,  "\\x{1C5} =~ LowercaseLetter under /i";
        like "\x{1C5}", qr/\p{TitlecaseLetter}/,  "\\x{1C5} =~ TitlecaseLetter";
        like "\x{1C5}", qr/\p{TitlecaseLetter}/i,  "\\x{1C5} =~ TitlecaseLetter under /i";

        # The three categories become Cased_Letter under /i.  Uppercase,
        # Lowercase and Titlecase become Cased, which has more in it, such as
        # this letter number.
        for my $prop (qw(Lu Ll Lt IsLt Uppercase_Letter Lowercase_Letter
                         Titlecase_Letter Is_Titlecase_Letter gc=Lt Is_gc=Lt
                         General_Category=Titlecase_Letter utf8::IsLt))
        {
            unlike "\x{2160}", qr/\p{$prop}/i, "U+2160 !~ $prop under /i";
            like "\x{2160}", qr/\P{$prop}/i, "... and =~ its complement";
            like "\x{1C5}", qr/\p{$prop}/i, "U+01C5 =~ $prop under /i";
        }
        for my $prop (qw(Upper Lower Title IsTitle Titlecase Is_Title_case
                         utf8::Title))
        {
            like "\x{2160}", qr/\p{$prop}/i, "U+2160 =~ $prop under /i";
        }
    }

    {
        # requirement of Unicode Technical Standard #18, 1.7 Code Points
        # cf. http://www.unicode.org/reports/tr18/#Supplementary_Characters
        for my $u (0x7FF, 0x800, 0xFFFF, 0x10000) {
            no warnings 'utf8'; # oops
            my $c = chr $u;
            my $x = sprintf '%04X', $u;
            like "A${c}B", qr/A[\0-\x{10000}]B/, "Unicode range - $x";
        }
    }

    {
        no warnings 'uninitialized';
        my $res = "";

        if ('1' =~ /(?|(?<digit>1)|(?<digit>2))/) {
            $res = "@{$- {digit}}";
        }
        is($res, "1",
	   "Check that repeated named captures in branch reset (?|...) work as expected");
        if ('2' =~ /(?|(?<digit>1)|(?<digit>2))/) {
            $res = "@{$- {digit}}";
        }
        is($res, "2",
	   "Check that repeated named captures in branch reset (?|...) work as expected");

        $res = "";
        if ('11' =~ /(?|(?<digit>1)|(?<digit>2))(?&digit)/) {
            $res = "@{$- {digit}}";
        }
        is($res, "1",
	   "Check that (?&..) to a buffer inside a (?|...) goes to the leftmost");
    }

    {
        my $s = "abb";
        $s =~ s{^(?|(a)|(b)) (?|(a)|(b)) ((\2)*)}{${&}z}x;
        is($s, "abbz", "numeric backrefs find the matching branch-reset capture");
    }

    {
        my @tests = (
            [qr/^(?|(a)|(b)) (?|(a)|(b)) ((\2)*)$/x, "aaa", "first physical capture"],
            [qr/^(?|(a)|(b)) (?|(a)|(b)) ((\2)*)$/x, "bbb", "second physical capture"],
            [qr/^(?|(a)|(b)) (?|(a)|(b)) ((\g{2})*)$/x, "abbb", "\\g{N} backreference"],
            [qr/^(?|(a)|(b)|(c)) (?|(a)|(b)|(c)) ((\2)*)$/x, "accc", "three-way branch reset"],
            [qr/^(?|(a)|(b)) (?|(a)|(b))\2$/x, "aaa", "backreference after branch reset"],
            [qr/^(?|(a)|(b)) (?|(a)|(b))\1\2$/x, "aaaa", "multiple branch-reset backreferences"],
        );
        for my $test (@tests) {
            like($test->[1], $test->[0], "branch reset: $test->[2]");
        }
    }

    {
        use warnings;
        my $message = "ASCII pattern that really is UTF-8";
        my @w;
        local $SIG {__WARN__} = sub {push @w, "@_"};
        my $c = qq (\x{DF});
        like($c, qr/${c}|\x{100}/, $message);
        is("@w", '', $message);
    }

    {
        my $message = "Corruption of match results of qr// across scopes";
        my $qr = qr/(fo+)(ba+r)/;
        'foobar' =~ /$qr/;
        is("$1$2", "foobar", $message);
        {
            'foooooobaaaaar' =~ /$qr/;
            is("$1$2", 'foooooobaaaaar', $message);
        }
        is("$1$2", "foobar", $message);
    }

    {
        my $message = "HORIZWS";
        local $_ = "\t \r\n \n \t".chr(11)."\n";
        s/\H/H/g;
        s/\h/h/g;
        is($_, "hhHHhHhhHH", $message);
        $_ = "\t \r\n \n \t" . chr (11) . "\n";
        utf8::upgrade ($_);
        s/\H/H/g;
        s/\h/h/g;
        is($_, "hhHHhHhhHH", $message);
    }

    {
        # Various whitespace special patterns
        my @h = map {chr utf8::unicode_to_native($_) }
                             0x09,   0x20,   0xa0,   0x1680, 0x2000,
                             0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006,
                             0x2007, 0x2008, 0x2009, 0x200a, 0x202f, 0x205f,
                             0x3000;
        my @v = map {chr utf8::unicode_to_native($_) }
                             0x0a,   0x0b,   0x0c,   0x0d,   0x85, 0x2028,
                             0x2029;
        my @lb = (uni_to_native("\x0D\x0A"),
                             map {chr utf8::unicode_to_native($_) }
                                  0x0A .. 0x0D, 0x85, 0x2028, 0x2029);
        foreach my $t ([\@h,  qr/\h/, qr/\h+/],
                       [\@v,  qr/\v/, qr/\v+/],
                       [\@lb, qr/\R/, qr/\R+/],) {
            my $ary = shift @$t;
            foreach my $pat (@$t) {
                foreach my $str (@$ary) {
                    my $temp_str = $str;
                    $temp_str = display($temp_str);
                    ok $str =~ /($pat)/, $temp_str . " =~ /($pat)";
                    my $temp_1 = $1;
                    is($1, $str, "\$1='" . display($temp_1) . "' eq '" . $temp_str . "' after ($pat)");
                    utf8::upgrade ($str);
                    ok $str =~ /($pat)/, "Upgraded " . $temp_str . " =~ /($pat)/";
                    is($1, $str, "\$1='" . display($temp_1) . "' eq '" . $temp_str . "'(upgraded) after ($pat)");
                }
            }
        }
    }

    {
        # Check that \\xDF match properly in its various forms
        # Test that \xDF matches properly. this is pretty hacky stuff,
        # but its actually needed. The malarky with '-' is to prevent
        # compilation caching from playing any role in the test.
        my @df = (chr utf8::unicode_to_native(0xDF), '-', chr utf8::unicode_to_native(0xDF));
        utf8::upgrade ($df [2]);
        my @strs = ('ss', 'sS', 'Ss', 'SS', chr utf8::unicode_to_native(0xDF));
        my @ss = map {("$_", "$_")} @strs;
        utf8::upgrade ($ss [$_ * 2 + 1]) for 0 .. $#strs;

        for my $ssi (0 .. $#ss) {
            for my $dfi (0 .. $#df) {
                my $pat = $df [$dfi];
                my $str = $ss [$ssi];
                my $utf_df = ($dfi > 1) ? 'utf8' : '';
                my $utf_ss = ($ssi % 2) ? 'utf8' : '';
                my $sstr;   # We hard-code the ebcdic value below to avoid
                            # perturbing the test
                ($sstr = $str) =~ s/\xDF/\\xDF/ if $::IS_ASCII;
                ($sstr = $str) =~ s/\x59/\\x59/ if $::IS_EBCDIC;

                if ($utf_df || $utf_ss || length ($ss [$ssi]) == 1) {
                    my $ret = $str =~ /$pat/i;
                    next if $pat eq '-';
                    if ($::IS_ASCII) {
                        ok $ret, "\"$sstr\" =~ /\\xDF/i " .
                             "(str is @{[$utf_ss||'latin']}, pat is " .
                             "@{[$utf_df||'latin']})";
                    }
                    else {
                        ok $ret, "\"$sstr\" =~ /\\x59/i " .
                             "(str is @{[$utf_ss||'latin']}, pat is " .
                             "@{[$utf_df||'latin']})";
                    }
                }
                else {
                    my $ret = $str !~ /$pat/i;
                    next if $pat eq '-';
                    if ($::IS_EBCDIC) {
                        ok $ret, "\"$sstr\" !~ /\\x59/i " .
                             "(str is @{[$utf_ss||'latin']}, pat is " .
                             "@{[$utf_df||'latin']})";
                    }
                    else {
                        ok $ret, "\"$sstr\" !~ /\\xDF/i " .
                             "(str is @{[$utf_ss||'latin']}, pat is " .
                             "@{[$utf_df||'latin']})";
                    }
                }
            }
        }
    }

    {
        my $message = "BBC(Bleadperl Breaks CPAN) Today: String::Multibyte";
        my $re  = qr/(?:[\x00-\xFF]{4})/;
        my $hyp = "\0\0\0-";
        my $esc = "\0\0\0\\";

        my $str = "$esc$hyp$hyp$esc$esc";
        my @a = ($str =~ /\G(?:\Q$esc$esc\E|\Q$esc$hyp\E|$re)/g);

        is(@a,3, $message);
        local $" = "=";
        is("@a","$esc$hyp=$hyp=$esc$esc", $message);
    }

    {
        # Test for keys in %+ and %-
        my $message = 'Test keys in %+ and %-';
        no warnings 'uninitialized';
        local $_ = "abcdef";
        /(?<foo>a)|(?<foo>b)/;
        is((join ",", sort keys %+), "foo", $message);
        is((join ",", sort keys %-), "foo", $message);
        is((join ",", sort values %+), "a", $message);
        is((join ",", sort map "@$_", values %-), "a ", $message);
        /(?<bar>a)(?<bar>b)(?<quux>.)/;
        is((join ",", sort keys %+), "bar,quux", $message);
        is((join ",", sort keys %-), "bar,quux", $message);
        is((join ",", sort values %+), "a,c", $message); # leftmost
        is((join ",", sort map "@$_", values %-), "a b,c", $message);
        /(?<un>a)(?<deux>c)?/; # second buffer won't capture
        is((join ",", sort keys %+), "un", $message);
        is((join ",", sort keys %-), "deux,un", $message);
        is((join ",", sort values %+), "a", $message);
        is((join ",", sort map "@$_", values %-), ",a", $message);
    }

    {
        # length() on captures, the numbered ones end up in Perl_magic_len
        local $_ = "aoeu " . uni_to_native("\xe6") . "var ook";
        /^ \w+ \s (?<eek>\S+)/x;

        is(length $`,      0, q[length $`]);
        is(length $',      4, q[length $']);
        is(length $&,      9, q[length $&]);
        is(length $1,      4, q[length $1]);
        is(length $+{eek}, 4, q[length $+{eek} == length $1]);
    }

    {
        my $ok = -1;

        $ok = exists ($-{x}) ? 1 : 0 if 'bar' =~ /(?<x>foo)|bar/;
        is($ok, 1, '$-{x} exists after "bar"=~/(?<x>foo)|bar/');
        is(scalar (%+), 0, 'scalar %+ == 0 after "bar"=~/(?<x>foo)|bar/');
        is(scalar (%-), 1, 'scalar %- == 1 after "bar"=~/(?<x>foo)|bar/');

        $ok = -1;
        $ok = exists ($+{x}) ? 1 : 0 if 'bar' =~ /(?<x>foo)|bar/;
        is($ok, 0, '$+{x} not exists after "bar"=~/(?<x>foo)|bar/');
        is(scalar (%+), 0, 'scalar %+ == 0 after "bar"=~/(?<x>foo)|bar/');
        is(scalar (%-), 1, 'scalar %- == 1 after "bar"=~/(?<x>foo)|bar/');

        $ok = -1;
        $ok = exists ($-{x}) ? 1 : 0 if 'foo' =~ /(?<x>foo)|bar/;
        is($ok, 1, '$-{x} exists after "foo"=~/(?<x>foo)|bar/');
        is(scalar (%+), 1, 'scalar %+ == 1 after "foo"=~/(?<x>foo)|bar/');
        is(scalar (%-), 1, 'scalar %- == 1 after "foo"=~/(?<x>foo)|bar/');

        $ok = -1;
        $ok = exists ($+{x}) ? 1 : 0 if 'foo'=~/(?<x>foo)|bar/;
        is($ok, 1, '$+{x} exists after "foo"=~/(?<x>foo)|bar/');
    }

    {
        local $_;
        ($_ = 'abc') =~ /(abc)/g;
        $_ = '123';
        is("$1", 'abc', "/g leads to unsafe match vars: $1");

        fresh_perl_is(<<'EOP', ">abc<\n", {}, 'mention $&');
$&;
my $x; 
($x='abc')=~/(abc)/g; 
$x='123'; 
print ">$1<\n";
EOP

        fresh_perl_is(<<'EOP', ">abc<\n", {}, 'no mention of $&');
my $x; 
($x='abc')=~/(abc)/g; 
$x='123'; 
print ">$1<\n";
EOP
    }

    {
        # Message-ID: <20070818091501.7eff4831@r2d2>
        my $str = "";
        for (0 .. 5) {
            my @x;
            $str .= "@x"; # this should ALWAYS be the empty string
            'a' =~ /(a|)/;
            push @x, 1;
        }
        is(length $str, 0, "Trie scope error, string should be empty");
        $str = "";
        my @foo = ('a') x 5;
        for (@foo) {
            my @bar;
            $str .= "@bar";
            s/a|/push @bar, 1/e;
        }
        is(length $str, 0, "Trie scope error, string should be empty");
    }

    {
# more TRIE/AHOCORASICK problems with mixed utf8 / latin-1 and case folding
    for my $ord (160 .. 255) {
        my $chr = utf8::unicode_to_native($ord);
        my $chr_byte = chr($chr);
        my $chr_utf8 = chr($chr); utf8::upgrade($chr_utf8);
        my $rx = qr{$chr_byte|X}i;
        like($chr_utf8, $rx, "utf8/latin, codepoint $chr");
    }
    }

    {
        our $a = 3; "" =~ /(??{ $a })/;
        our $b = $a;
        is($b, $a, "Copy of scalar used for postponed subexpression");
    }

    {
        our @ctl_n = ();
        our @plus = ();
        our $nested_tags;
        $nested_tags = qr{
            <
               (\w+)
               (?{
                       push @ctl_n,$^N;
                       push @plus,$+;
               })
            >
            (??{$nested_tags})*
            </\s* \w+ \s*>
        }x;

        my $match = '<bla><blubb></blubb></bla>' =~ m/^$nested_tags$/;
        ok $match, 'nested construct matches';
        is("@ctl_n", "bla blubb", '$^N inside of (?{}) works as expected');
        is("@plus",  "bla blubb", '$+  inside of (?{}) works as expected');
    }

    SKIP: {
        # XXX: This set of tests is essentially broken, POSIX character classes
        # should not have differing definitions under Unicode.
        # There are property names for that.
        skip "Tests assume ASCII", 4 unless $::IS_ASCII;

        my @notIsPunct = grep {/[[:punct:]]/ and not /\p{IsPunct}/}
                                map {chr} 0x20 .. 0x7f;
        is(join ('', @notIsPunct), '$+<=>^`|~',
	   '[:punct:] disagrees with IsPunct on Symbols');

        my @isPrint = grep {not /[[:print:]]/ and /\p{IsPrint}/}
                            map {chr} 0 .. 0x1f, 0x7f .. 0x9f;
        is(join ('', @isPrint), "",
	   'IsPrint agrees with [:print:] on control characters');

        my @isPunct = grep {/[[:punct:]]/ != /\p{IsPunct}/}
                            map {chr} 0x80 .. 0xff;
        is(join ('', @isPunct), "\xa1\xa7\xab\xb6\xb7\xbb\xbf",    # ¡ « · » ¿
	   'IsPunct disagrees with [:punct:] outside ASCII');

        my @isPunctLatin1 = eval q {
            grep {/[[:punct:]]/u != /\p{IsPunct}/} map {chr} 0x80 .. 0xff;
        };
        skip "Eval failed ($@)", 1 if $@;
        skip "PERL_LEGACY_UNICODE_CHARCLASS_MAPPINGS set to 0", 1
              if !$ENV{PERL_TEST_LEGACY_POSIX_CC};
        is(join ('', @isPunctLatin1), '',
	   'IsPunct agrees with [:punct:] with explicit Latin1');
    }

    {
	# Tests for [#perl 71942]
        our $count_a;
        our $count_b;

        my $c = 0;
        for my $re (
#            [
#                should match?,
#                input string,
#                re 1,
#                re 2,
#                expected values of count_a and count_b,
#            ]
            [
                0,
                "xababz",
                qr/a+(?{$count_a++})b?(*COMMIT)(*FAIL)/,
                qr/a+(?{$count_b++})b?(*COMMIT)z/,
                1,
            ],
            [
                0,
                "xababz",
                qr/a+(?{$count_a++})b?(*COMMIT)\s*(*FAIL)/,
                qr/a+(?{$count_b++})b?(*COMMIT)\s*z/,
                1,
            ],
            [
                0,
                "xababz",
                qr/a+(?{$count_a++})(?:b|)?(*COMMIT)(*FAIL)/,
                qr/a+(?{$count_b++})(?:b|)?(*COMMIT)z/,
                1,
            ],
            [
                0,
                "xababz",
                qr/a+(?{$count_a++})b{0,6}(*COMMIT)(*FAIL)/,
                qr/a+(?{$count_b++})b{0,6}(*COMMIT)z/,
                1,
            ],
            [
                0,
                "xabcabcz",
                qr/a+(?{$count_a++})(bc){0,6}(*COMMIT)(*FAIL)/,
                qr/a+(?{$count_b++})(bc){0,6}(*COMMIT)z/,
                1,
            ],
            [
                0,
                "xabcabcz",
                qr/a+(?{$count_a++})(bc*){0,6}(*COMMIT)(*FAIL)/,
                qr/a+(?{$count_b++})(bc*){0,6}(*COMMIT)z/,
                1,
            ],


            [
                0,
                "aaaabtz",
                qr/a+(?{$count_a++})b?(*PRUNE)(*FAIL)/,
                qr/a+(?{$count_b++})b?(*PRUNE)z/,
                4,
            ],
            [
                0,
                "aaaabtz",
                qr/a+(?{$count_a++})b?(*PRUNE)\s*(*FAIL)/,
                qr/a+(?{$count_b++})b?(*PRUNE)\s*z/,
                4,
            ],
            [
                0,
                "aaaabtz",
                qr/a+(?{$count_a++})(?:b|)(*PRUNE)(*FAIL)/,
                qr/a+(?{$count_b++})(?:b|)(*PRUNE)z/,
                4,
            ],
            [
                0,
                "aaaabtz",
                qr/a+(?{$count_a++})b{0,6}(*PRUNE)(*FAIL)/,
                qr/a+(?{$count_b++})b{0,6}(*PRUNE)z/,
                4,
            ],
            [
                0,
                "aaaabctz",
                qr/a+(?{$count_a++})(bc){0,6}(*PRUNE)(*FAIL)/,
                qr/a+(?{$count_b++})(bc){0,6}(*PRUNE)z/,
                4,
            ],
            [
                0,
                "aaaabctz",
                qr/a+(?{$count_a++})(bc*){0,6}(*PRUNE)(*FAIL)/,
                qr/a+(?{$count_b++})(bc*){0,6}(*PRUNE)z/,
                4,
            ],

            [
                0,
                "aaabaaab",
                qr/a+(?{$count_a++;})b?(*SKIP)(*FAIL)/,
                qr/a+(?{$count_b++;})b?(*SKIP)z/,
                2,
            ],
            [
                0,
                "aaabaaab",
                qr/a+(?{$count_a++;})b?(*SKIP)\s*(*FAIL)/,
                qr/a+(?{$count_b++;})b?(*SKIP)\s*z/,
                2,
            ],
            [
                0,
                "aaabaaab",
                qr/a+(?{$count_a++;})(?:b|)(*SKIP)(*FAIL)/,
                qr/a+(?{$count_b++;})(?:b|)(*SKIP)z/,
                2,
            ],
            [
                0,
                "aaabaaab",
                qr/a+(?{$count_a++;})b{0,6}(*SKIP)(*FAIL)/,
                qr/a+(?{$count_b++;})b{0,6}(*SKIP)z/,
                2,
            ],
            [
                0,
                "aaabcaaabc",
                qr/a+(?{$count_a++;})(bc){0,6}(*SKIP)(*FAIL)/,
                qr/a+(?{$count_b++;})(bc){0,6}(*SKIP)z/,
                2,
            ],
            [
                0,
                "aaabcaaabc",
                qr/a+(?{$count_a++;})(bc*){0,6}(*SKIP)(*FAIL)/,
                qr/a+(?{$count_b++;})(bc*){0,6}(*SKIP)z/,
                2,
            ],


            [
                0,
                "aaddbdaabyzc",
                qr/a (?{$count_a++;}) (*MARK:T1) (a*) .*? b?  (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;}) (*MARK:T1) (a*) .*? b?  (*SKIP:T1) z \s* c \1 /x,
                4,
            ],
            [
                0,
                "aaddbdaabyzc",
                qr/a (?{$count_a++;}) (*MARK:T1) (a*) .*? b?  (*SKIP:T1) \s* (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;}) (*MARK:T1) (a*) .*? b?  (*SKIP:T1) \s* z \s* c \1 /x,
                4,
            ],
            [
                0,
                "aaddbdaabyzc",
                qr/a (?{$count_a++;}) (*MARK:T1) (a*) .*? (?:b|)  (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;}) (*MARK:T1) (a*) .*? (?:b|)  (*SKIP:T1) z \s* c \1 /x,
                4,
            ],
            [
                0,
                "aaddbdaabyzc",
                qr/a (?{$count_a++;}) (*MARK:T1) (a*) .*? b{0,6}  (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;}) (*MARK:T1) (a*) .*? b{0,6}  (*SKIP:T1) z \s* c \1 /x,
                4,
            ],
            [
                0,
                "aaddbcdaabcyzc",
                qr/a (?{$count_a++;}) (*MARK:T1) (a*) .*? (bc){0,6}  (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;}) (*MARK:T1) (a*) .*? (bc){0,6}  (*SKIP:T1) z \s* c \1 /x,
                4,
            ],
            [
                0,
                "aaddbcdaabcyzc",
                qr/a (?{$count_a++;}) (*MARK:T1) (a*) .*? (bc*){0,6}  (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;}) (*MARK:T1) (a*) .*? (bc*){0,6}  (*SKIP:T1) z \s* c \1 /x,
                4,
            ],


            [
                0,
                "aaaaddbdaabyzc",
                qr/a (?{$count_a++;})  (a?) (*MARK:T1) (a*) .*? b?   (*MARK:T1) (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;})  (a?) (*MARK:T1) (a*) .*? b?   (*MARK:T1) (*SKIP:T1) z \s* c \1 /x,
                2,
            ],
            [
                0,
                "aaaaddbdaabyzc",
                qr/a (?{$count_a++;})  (a?) (*MARK:T1) (a*) .*? b?   (*MARK:T1) (*SKIP:T1) \s* (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;})  (a?) (*MARK:T1) (a*) .*? b?   (*MARK:T1) (*SKIP:T1) \s* z \s* c \1 /x,
                2,
            ],
            [
                0,
                "aaaaddbdaabyzc",
                qr/a (?{$count_a++;})  (a?) (*MARK:T1) (a*) .*? (?:b|)   (*MARK:T1) (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;})  (a?) (*MARK:T1) (a*) .*? (?:b|)   (*MARK:T1) (*SKIP:T1) z \s* c \1 /x,
                2,
            ],
            [
                0,
                "aaaaddbdaabyzc",
                qr/a (?{$count_a++;})  (a?) (*MARK:T1) (a*) .*? b{0,6}   (*MARK:T1) (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;})  (a?) (*MARK:T1) (a*) .*? b{0,6}   (*MARK:T1) (*SKIP:T1) z \s* c \1 /x,
                2,
            ],
            [
                0,
                "aaaaddbcdaabcyzc",
                qr/a (?{$count_a++;})  (a?) (*MARK:T1) (a*) .*? (bc){0,6}   (*MARK:T1) (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;})  (a?) (*MARK:T1) (a*) .*? (bc){0,6}   (*MARK:T1) (*SKIP:T1) z \s* c \1 /x,
                2,
            ],
            [
                0,
                "aaaaddbcdaabcyzc",
                qr/a (?{$count_a++;})  (a?) (*MARK:T1) (a*) .*? (bc*){0,6}   (*MARK:T1) (*SKIP:T1) (*FAIL) \s* c \1 /x,
                qr/a (?{$count_b++;})  (a?) (*MARK:T1) (a*) .*? (bc*){0,6}   (*MARK:T1) (*SKIP:T1) z \s* c \1 /x,
                2,
            ],


            [
                0,
                "AbcdCBefgBhiBqz",
                qr/(A (.*)  (?{ $count_a++ }) C? (*THEN)  | A D) (*FAIL)/x,
                qr/(A (.*)  (?{ $count_b++ }) C? (*THEN)  | A D) z/x,
                1,
            ],
            [
                0,
                "AbcdCBefgBhiBqz",
                qr/(A (.*)  (?{ $count_a++ }) C? (*THEN)  | A D) \s* (*FAIL)/x,
                qr/(A (.*)  (?{ $count_b++ }) C? (*THEN)  | A D) \s* z/x,
                1,
            ],
            [
                0,
                "AbcdCBefgBhiBqz",
                qr/(A (.*)  (?{ $count_a++ }) (?:C|) (*THEN)  | A D) (*FAIL)/x,
                qr/(A (.*)  (?{ $count_b++ }) (?:C|) (*THEN)  | A D) z/x,
                1,
            ],
            [
                0,
                "AbcdCBefgBhiBqz",
                qr/(A (.*)  (?{ $count_a++ }) C{0,6} (*THEN)  | A D) (*FAIL)/x,
                qr/(A (.*)  (?{ $count_b++ }) C{0,6} (*THEN)  | A D) z/x,
                1,
            ],
            [
                0,
                "AbcdCEBefgBhiBqz",
                qr/(A (.*)  (?{ $count_a++ }) (CE){0,6} (*THEN)  | A D) (*FAIL)/x,
                qr/(A (.*)  (?{ $count_b++ }) (CE){0,6} (*THEN)  | A D) z/x,
                1,
            ],
            [
                0,
                "AbcdCBefgBhiBqz",
                qr/(A (.*)  (?{ $count_a++ }) (CE*){0,6} (*THEN)  | A D) (*FAIL)/x,
                qr/(A (.*)  (?{ $count_b++ }) (CE*){0,6} (*THEN)  | A D) z/x,
                1,
            ],
        ) {
            $c++;
            $count_a = 0;
            $count_b = 0;

            my $match_a = ($re->[1] =~ $re->[2]) || 0;
            my $match_b = ($re->[1] =~ $re->[3]) || 0;

            is($match_a, $re->[0], "match a " . ($re->[0] ? "succeeded" : "failed") . " ($c)");
            is($match_b, $re->[0], "match b " . ($re->[0] ? "succeeded" : "failed") . " ($c)");
            is($count_a, $re->[4], "count a ($c)");
            is($count_b, $re->[4], "count b ($c)");
        }
    }

    {   # Bleadperl v5.13.8-292-gf56b639 breaks NEZUMI/Unicode-LineBreak-1.011
        # \xdf in lookbehind failed to compile as is multi-char fold
        my $message = "Lookbehind with \\xdf matchable compiles";
        my $r = eval 'qr{
            (?u: (?<=^url:) |
                 (?<=[/]) (?=[^/]) |
                 (?<=[^-.]) (?=[-~.,_?\#%=&]) |
                 (?<=[=&]) (?=.)
            )}iox';
	is($@, '', $message);
	object_ok($r, 'Regexp', $message);
    }

    {
        # Whether a lookbehind matches must not depend on which pattern
        # ran before it. Earlier tests in this file already disturb it,
        # so run it in a fresh perl.
        fresh_perl_is(<<~'PROG', "[b]\n[b]", {}, 'GH #21787: possessive lookbehind matches after another lookbehind');
            my $m = "";
            $m .= "[$&]" while "abba" =~ /(?<=b{1}+)b/g;
            print "$m\n";

            1 while "abba" =~ /(?<=)a{1}+/g;

            $m = "";
            $m .= "[$&]" while "abba" =~ /(?<=b{1}+)b/g;
            print "$m\n";
            PROG
    }

    # RT #82610
    like 'foo/file.fob', qr,^(?=[^\.])[^/]*/(?=[^\.])[^/]*\.fo[^/]$,;

    {   # This was failing unless an explicit /d was added
        my $E0 = uni_to_native("\xE0");
        utf8::upgrade($E0);
        my $p = qr/[_$E0]/i;
        like(uni_to_native("\xC0"), qr/$p/, "Verify \"\\xC0\" =~ /[\\xE0_]/i; pattern in utf8");
    }

    like "x", qr/\A(?>(?:(?:)A|B|C?x))\z/,
        "Check TRIE does not overwrite EXACT following NOTHING at start - RT #111842";

    {
        my $single = "z";
        my $upper = "\x{390}";  # Fold is 3 chars.
        my $multi = CORE::fc($upper);

        my $failed = 0;

        # Try forcing a node to be split, with a multi-char fold at the
        # boundary
        for my $repeat (1 .. 300) {
            my $string = $single x $repeat;
            my $lhs = $string . $upper;
            if ($lhs !~ m/$string$multi/i) {
                $failed = $repeat;
                last;
            }
        }
        ok(! $failed, "Matched multi-char fold across EXACTFish node boundaries; if failed, was at count $failed");

        $failed = 0;
        for my $repeat (1 .. 300) {
            my $string = $single x $repeat;
            my $lhs = $string . "\N{LATIN SMALL LIGATURE FFI}";
            if ($lhs !~ m/${string}ff\N{LATIN SMALL LETTER I}/i) {
                $failed = $repeat;
                last;
            }
        }
        ok(! $failed, "Matched multi-char fold across EXACTFish node boundaries; if failed, was at count $failed");

        $failed = 0;
        for my $repeat (1 .. 300) {
            my $string = $single x $repeat;
            my $lhs = $string . "\N{LATIN SMALL LIGATURE FFL}";
            if ($lhs !~ m/${string}ff\N{U+6c}/i) {
                $failed = $repeat;
                last;
            }
        }
        ok(! $failed, "Matched multi-char fold across EXACTFish node boundaries; if failed, was at count $failed");

        # This tests that under /d matching that an 'ss' split across two
        # parts of a node doesn't end up turning into something that matches
        # \xDF unless it is in utf8.
        $failed = 0;
        $single = 'a';  # Is non-terminal multi-char fold char
        for my $repeat (1 .. 300) {
            my $string = $single x $repeat;
            my $lhs = "$string\N{LATIN SMALL LETTER SHARP S}";
            utf8::downgrade($lhs);
            $string .= "s";
            if ($lhs =~ m/${string}s/di) {
                $failed = $repeat;
                last;
            }
        }
        ok(! $failed, "Matched multi-char fold 'ss' across EXACTF node boundaries; if failed, was at count $failed");

        for my $non_finals ("t", "ft", "ift", "sift") {
            my $base_pat = $non_finals . "enKalt";   # (The tail is taken from
                                                     # the trouble ticket, is
                                                     # arbitrary)
            for my $utf8 ("non-UTF-8", "UTF-8") {

                # Try at different lengths to be sure to get a node boundary
                for my $repeat (120 .. 270) {   # [perl #133756]
                    my $head = ("b" x $repeat) . "\xDC";
                    my $pat = $base_pat;
                    utf8::upgrade($pat) if $utf8 eq "UTF-8";
                    $pat     = $head . $pat;
                    my $text = $head . $base_pat;

                    if ($text !~ /$pat/i) {
                        $failed = $repeat;
                        last;
                    }
                }

                ok(! $failed, "A non-final fold character "
                            . (length($non_finals) - 1)
                            . " characters from the end of an EXACTFish"
                            . " $utf8 pattern works; if failed, was at count $failed");
            }
        }
    }

    {
        fresh_perl_is('print eval "\"\x{101}\" =~ /[[:lower:]]/", "\n"; print eval "\"\x{100}\" =~ /[[:lower:]]/i", "\n";',
                      "1\n1",   # Both re's should match
                      {},
                      "get [:lower:] swash in first eval; test under /i in second");
    }

    {
        fresh_perl_is(<<'EOF',
                my $s = "\x{41c}";
                $s =~ /(.*)/ or die;
                $ls = lc $1;
                print $ls eq lc $s ? "good\n" : "bad: [$ls]\n";
EOF
            "good\n",
            {},
            "swash triggered by lc() doesn't corrupt \$1"
        );
    }

    {
        #' RT #119075
        no warnings 'regexp';   # Silence "has useless greediness modifier"
        local $@;
        eval { /a{0}?/; };
        ok(! $@,
            "PCRE regression test: No 'Quantifier follows nothing in regex' warning");

    }

    {
        unlike("\xB5", qr/^_?\p{IsMyRuntimeProperty}\z/, "yadayada");
        like("\xB6", qr/^_?\p{IsMyRuntimeProperty}\z/, "yadayada");
        unlike("\xB7", qr/^_?\p{IsMyRuntimeProperty}\z/, "yadayada");
        like("\xB5", qr/^_?\P{IsMyRuntimeProperty}\z/, "yadayada");
        unlike("\xB6", qr/^_?\P{IsMyRuntimeProperty}\z/, "yadayada");
        like("\xB7", qr/^_?\P{IsMyRuntimeProperty}\z/, "yadayada");

        unlike("_\xB5", qr/^_?\p{IsMyRuntimeProperty}\z/, "yadayada");
        like("_\xB6", qr/^_?\p{IsMyRuntimeProperty}\z/, "yadayada");
        unlike("_\xB7", qr/^_?\p{IsMyRuntimeProperty}\z/, "yadayada");
        like("_\xB5", qr/^_?\P{IsMyRuntimeProperty}\z/, "yadayada");
        unlike("_\xB6", qr/^_?\P{IsMyRuntimeProperty}\z/, "yadayada");
        like("_\xB7", qr/^_?\P{IsMyRuntimeProperty}\z/, "yadayada");
    }

    # These are defined later, so won't be known at regex compile time above
    sub IsMyRuntimeProperty {
        return "B6\n";
    }

    sub IsntMyRuntimeProperty {
        return "!B6\n";
    }

    {   # [perl 121777]
        my $regex;
        { package Some;
            # define a Unicode propertyIs_q
            sub Is_q
            {
                sprintf '%x', ord 'q'
            }
            $regex = qr/\p{Is_q}/;

            # If we uncomment the following line, prior to the patch that
            # fixed this, everything would work because we would have expanded
            # the property by the time the regex in the 'like' below got
            # compiled.
            #'q' =~ $regex;
        }

        like('q', $regex, 'User-defined property matches outside package');

        package Some {
            main::like('abcq', qr/abc$regex/, 'Run-time compiled in-package user-defined property matches');
        }
    }

    {   # From Lingua::Stem::UniNE; no ticket filed but related to #121778
        use utf8;
        my $word = 'рабта';
        $word =~ s{ (?:
                          ия  # definite articles for nouns:
                        | ът  # ∙ masculine
                        | та  # ∙ feminine
                        | то  # ∙ neutral
                        | те  # ∙ plural
                    ) $ }{}x;
        is($word, 'раб', "Handles UTF8 trie correctly");
    }

    { # [perl #122460]
        my $a = "rdvark";
        $a =~ /(?{})(?=[A-Za-z0-9_])a*?/g;
        is (pos $a, 0, "optimizer correctly thinks (?=...) is 0-length");
    }

    {   # [perl #123417] multi-char \N{...} tripping roundly
        use Cname;
        my $qr = qr$(\N{foo})$;
        "afoot" =~ eval "qr/$qr/";
        is "$1" || $@, "foo", 'multichar \N{...} stringified and retoked';
    }

    {   # GH #25251: a named sequence compiled at run time from a pattern
        # string that isn't UTF-8 must still match its characters.
        my $seq = "\x{100}\x{300}";
        my $p = '\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}';
        my $pu = $p;
        utf8::upgrade($pu);

        # Cname returns these two characters as a sequence, once without
        # and once with the UTF-8 flag.  \x{100}? makes the pattern UTF-8.
        my $l1 = "\xE0\xE1";

        ok($seq =~ /^$pu\z/, 'run-time named sequence, pattern UTF-8');
        ok(eval q{use Cname; $l1 =~ m'^\N{LATIN1-SEQ}\z'},
           'non-UTF-8 sequence from a translator, pattern not UTF-8');
        ok(eval q{use Cname; $l1 =~ m'^\N{LATIN1-SEQ-UTF8}\x{100}?\z'},
           'UTF-8 sequence from a translator, pattern UTF-8');

        ok($seq =~ /^$p\z/, 'run-time named sequence, pattern not UTF-8');
        ok("\x{101}\x{300}" =~ /^$p\z/i, 'run-time named sequence under /i');
        ok("a${seq}b" =~ /^a${p}b\z/,
           'run-time named sequence between literal characters');
        ok("$seq$seq" =~ /^$p+\z/, 'quantified run-time named sequence');
        ok("$seq\xE0" =~ /^$p\xE0\z/,
           'run-time named sequence followed by a Latin-1 character');

        my $qr = qr/$p/;
        ok("x$seq" =~ /^x$qr\z/, 'run-time named sequence in a qr//');
        ok($seq =~ m'^\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}\z',
           'named sequence in a single-quoted pattern');

        ok(eval q{use Cname; $l1 =~ m'^\N{LATIN1-SEQ-UTF8}\z'},
           'UTF-8 sequence from a translator, pattern not UTF-8');

        # A failure here also warns about malformed UTF-8
        local $SIG{__WARN__} = sub {};
        ok(eval q{use Cname; $l1 =~ m'^\N{LATIN1-SEQ}\x{100}?\z'},
           'non-UTF-8 sequence from a translator, pattern UTF-8');
    }

    {   # A named sequence is a member of a class like any other. At an end of
        # a range it makes no range, and the '-' is a member too.
        no warnings 'regexp';
        my $seq = "\x{100}\x{300}";
        my $name = '\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}';
        my $u = '\N{U+100.300}';
        for my $class (map +("[^$_]", "[^x$_]", "[$_-\\x{200}]",
                             "[a-$_]", "[$_-$_]", "[$_-]"),
                       $name, $u, '\N{U+100.300 }')
        {
            my $inverted = $class =~ /^\[\^/;
            for my $how ('literal', 'run-time') {
                my $qr = $how eq 'literal' ? eval "qr/^$class/"
                                           : eval { qr/^$class/ };
                if ($inverted) {
                    ok($qr && $seq !~ $qr && "\x{100}" =~ $qr && "N" =~ $qr,
                       "$how $class matches where the sequence does not")
                        or diag($@);
                }
                else {
                    ok($qr && $seq =~ /$qr\z/ && "-" =~ $qr
                       && "\x{100}" !~ $qr && "\x{150}" !~ $qr,
                       "$how $class matches the sequence or the '-'")
                        or diag($@);
                }
            }
        }

        my $blanks = eval q{qr/^[\N{U+100.300} - \x{200}]\z/xx};
        ok($blanks && $seq =~ $blanks && "-" =~ $blanks && "\x{200}" =~ $blanks
           && " " !~ $blanks && "\x{150}" !~ $blanks,
           'a sequence before a "-" with blanks under /xx starts no range')
            or diag($@);

        ok(eval q{"\x{100}\x{300}" =~ /^[\N{U+100.300 }]\z/},
           'class holding \N{U+...} with a blank before the }')
            or diag($@);
    }

    {   # What follows a \N{...} in a class is an ordinary member of it.
        # Only blanks and tabs are skipped, and only under /xx.
        my $name = '\N{LATIN CAPITAL LETTER A}';
        for my $n ('\N{U+41}', $name) {
            for my $how ('literal', 'run-time') {
                my $qr = sub {
                    my ($pat, $mods) = @_;
                    return $how eq 'literal'
                         ? eval "qr/^$pat\\z/$mods"
                         : eval { qr/(?$mods:^$pat\z)/ };
                };
                my $matches = sub {
                    my ($char, $pat, $mods) = @_;
                    my $re = $qr->($pat, $mods);
                    is($@, "", "$how /$pat/$mods compiles");
                    return $re && $char =~ $re;
                };

                ok($matches->($_, "[$n b]", 'x'),
                   "$how /[$n b]/x matches '$_'") for 'A', ' ', 'b';
                ok($matches->($_, "[$n#b]", 'x'),
                   "$how /[$n#b]/x matches '$_'") for 'A', '#', 'b';
                ok($matches->($_, "[$n(?#b)]", 'x'),
                   "$how /[$n(?#b)]/x matches '$_'") for 'A', '(', '#', 'b';
                ok($matches->($_, "[$n(?#b)]", 'i'),
                   "$how /[$n(?#b)]/i matches '$_'") for 'a', '(', '#', 'b';

                ok(! $matches->(' ', "[$n b]", 'xx'),
                   "$how /[$n b]/xx does not match a space");
                ok($matches->('b', "[$n b]", 'xx'),
                   "$how /[$n b]/xx matches 'b'");

                # Outside a class /x applies as usual
                ok($matches->('AAAb', "$n {3} (?#c) b", 'x'),
                   "$how /$n {3} (?#c) b/x skips the blanks");
            }
        }

        use Cname;
        no warnings 'regexp';
        ok(" " =~ /^[\N{EMPTY-STR} b]\z/x,
           'a blank after an empty \N{} in a class is a member under /x');
    }

    {   # GH #25262: a named sequence in a bracketed character class, in a
        # pattern compiled at run time or written with m''.
        my $seq = "\x{100}\x{300}";
        my $name = '\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}';

        for my $upgrade (0, 1) {
            my $how = $upgrade ? 'UTF-8 pattern' : 'non-UTF-8 pattern';
            my $class = "[$name]";
            my $with_x = "[x$name]";
            my $inverted = "[^$name]";
            if ($upgrade) {
                utf8::upgrade($_) for $class, $with_x, $inverted;
            }

            ok(eval { $seq =~ /^$class\z/ },
               "run-time class with a named sequence, $how")
                or diag($@);
            ok(eval { "x" =~ /^$with_x\z/ && $seq =~ /^$with_x\z/
                      && "\x{100}" !~ /^$with_x\z/ },
               "run-time class with a named sequence and a character, $how")
                or diag($@);
            ok(eval { "X" =~ /^$with_x\z/i && "\x{101}\x{300}" =~ /^$with_x\z/i },
               "run-time class with a named sequence under /i, $how")
                or diag($@);

            ok(eval { my $qr = qr/$class/; "a$seq" =~ /^a$qr\z/ },
               "run-time class with a named sequence in a qr//, $how")
                or diag($@);

            # As in the literal form, an inverted class matches a character
            # where the sequence does not match
            my $qr = eval { qr/^$inverted/ };
            ok($qr && $seq !~ $qr && "\x{100}x" =~ $qr,
               "run-time inverted class with a named sequence, $how")
                or diag($@);
        }

        ok(eval q{$seq =~ m'^[\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}]\z'},
           'named sequence in a class in a single-quoted pattern')
            or diag($@);
        ok(eval q{"x" =~ m'^[x\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}]\z'
              && $seq =~ m'^[x\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}]\z'},
           'named sequence and a character in a class in a single-quoted pattern')
            or diag($@);

        # In an inverted class or beside a "-" the sequence is a member too, as
        # in other patterns
        my $inverted = eval
            q{qr'^[^\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}]'};
        ok($inverted && $seq !~ $inverted && "\x{100}x" =~ $inverted,
           'inverted class with a sequence in a single-quoted pattern')
            or diag($@);

        for my $class ('[\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}-\x{200}]',
                       '[a-\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}]')
        {
            no warnings 'regexp';
            my $qr = eval "qr'^$class\\z'";
            ok($qr && $seq =~ $qr && "-" =~ $qr && "\x{150}" !~ $qr,
               "$class in a single-quoted pattern is no range")
                or diag($@);
        }

        # A name that a translator maps to nothing is skipped as a whole
        {
            my $empty;
            my @warnings = capture_warnings(sub {
                $empty = eval q{use Cname; qr'^[\N{EMPTY-STR}b]\z'};
            });
            ok($empty && "b" =~ $empty && "E" !~ $empty,
               'zero-length name in a class in a single-quoted pattern')
                or diag($@);
            ok(@warnings == 1 && $warnings[0] =~
                   /^Ignoring zero length \\N\{\} in character class.*\{EMPTY-STR\} <-- HERE b/,
               '... warns once after the name')
                or diag("Got: @warnings");
        }
    }

    {   # \N{PERL_EMPTY_STRING} is a name that only patterns have. It matches
        # the empty string, and does what a name does that a translator maps to
        # nothing: it asks for Unicode rules where /d is in force.
        no warnings 'experimental::re_strict';
        my $e_acute = uni_to_native("\xE9");
        my $ignored = qr/^Ignoring zero length \\N\{\} in character class/;
        my $false_range = qr/^False \[\] range/;
        my @tests = (
            # pattern with E for the name, modifiers, matches, warning, and
            # the error under strict, if it is one there
            [ '\wE',            '',   1 ],
            [ 'E\w',            '',   1 ],
            [ '^\w$|(?!)E',     '',   1 ],
            [ '\w(?=E)',        '',   1 ],
            [ '(?<=E)\w',       '',   1 ],
            [ '\w E # E )',     'x',  1 ],
            [ '\wE',            'a',  0 ],
            [ '(?a:\w)E',       '',   0 ],
            [ '\w(?a:E)',       '',   0 ],
            [ '\w(?u:E)',       '',   0 ],
            [ '\w(?a:[Ex])?',   '',   0, $ignored ],
            [ '\wE{3}',         '',   1, qr/^Quantifier unexpected on zero-length/ ],
            [ '\w[Ex]?',        '',   1, $ignored ],
            [ '\w[E]?',         '',   1, $ignored ],
            [ '[^E]',           '',   1, $ignored ],
            [ '\w [ E x ]?',    'xx', 1, $ignored ],
            [ '[]Ex]?\w',       '',   1, $ignored ],
            [ '[[:alpha:]Ex]',  '',   1, $ignored ],
            [ '[\]E\w]',        '',   1, $ignored ],
            [ '\w[a-E]?',       '',   1, $ignored, $false_range ],
            [ '\w[E-z]?',       '',   1, $ignored, $false_range ],
            [ '\w(?[ E ])?',            '', 1, $ignored ],
            [ '\w(?[ [E] ])?',          '', 1, $ignored ],
            [ '(?[ [a] + E + \w ])',    '', 1, $ignored ],
            [ '(?[ [a] + ! E ])',       '', 1, $ignored ],
        );

        for my $name ('PERL_EMPTY_STRING', 'EMPTY-STR') {
            for my $strict ('', "use re 'strict';") {
                for my $test (@tests) {
                    my ($pattern, $modifiers, $matches, $warning, $refused) = @$test;
                    $pattern =~ s/E/\\N{$name}/g;

                    for my $quote ('"', "'") {
                        my $code = "qr$quote$pattern$quote$modifiers";
                        my $scope = $name eq 'EMPTY-STR' ? 'use Cname;' : '';
                        my $qr;
                        my @warnings = capture_warnings(sub {
                            $qr = eval "use warnings; no warnings 'experimental';"
                                     . "$scope $strict $code";
                        });
                        my $error = $@;

                        my $good = $strict && $refused
                                   ? ! $qr && $error =~ $refused
                                   : $qr
                                   && $matches == ($e_acute =~ $qr)
                                   && ! utf8::is_utf8("$qr")
                                   && ($warning
                                       ? scalar(grep { $_ =~ $warning } @warnings)
                                       : ! @warnings);
                        ok($good, $code . ($strict && ' under strict'))
                            or diag("error: $error warnings: @warnings");
                    }
                }
            }
        }
    }

    {   # As with a sequence, there is no range next to one, and the "-" is a
        # member
        no warnings qw(regexp experimental::re_strict);
        for my $test ([ '[b-E]',  'b-'  ], [ '[E-y]',   '-y'  ],
                      [ '[b-Ey]', 'b-y' ], [ '[^b-Ey]', 'EPc' ])
        {
            my ($class, $members) = @$test;
            $class =~ s/E/\\N{PERL_EMPTY_STRING}/;
            for my $strict ('', "use re 'strict';") {
                my $re = eval "$strict no warnings; qr/$class/";
                if ($strict) {
                    like($@, qr/^False \[\] range/, "$class is refused under strict");
                    next;
                }
                is($re && join("", grep /$re/, qw(b - E P c y)),
                   $members, "the members of $class");
            }
        }
    }

    {   # ... and that draws the warning for a false range, on either side
        for my $class ('[b-\N{PERL_EMPTY_STRING}]', '[\N{PERL_EMPTY_STRING}-y]') {
            my @warnings;
            local $SIG{__WARN__} = sub { push @warnings, @_ };
            ok(eval "use warnings; qr/$class/", "$class compiles");
            is(scalar(grep /^False \[\] range/, @warnings), 1,
               '... with a warning for the false range');
            is(scalar(grep /^Ignoring zero length/, @warnings), 1,
               '... and one for the name');
        }
    }

    {   # (?[ ]) has no false ranges
        no warnings qw(regexp experimental::regex_sets);
        for my $set ('(?[ [b-\N{PERL_EMPTY_STRING}] ])',
                     '(?[ [\N{PERL_EMPTY_STRING}-y] ])')
        {
            ok(! defined eval "qr/$set/", "$set is refused");
            like($@, qr/^\\N\{\} here is restricted to one character/,
                 '... as a range with a sequence is');
        }
        ok(eval 'qr/(?[ [b\N{PERL_EMPTY_STRING}-] ])/',
           'a "-" before the "]" is no range');
    }

    {   # The pattern shows the name that was written, outside a class
        for my $test ([ 'a\N{EMPTY-STR}b',
                        'a(?:\N{PERL_EMPTY_STRING}(?#empty-charname: EMPTY-STR))b' ],
                      [ 'a[b\N{EMPTY-STR}]', 'a[b\N{PERL_EMPTY_STRING}]' ],
                      [ '[[:alpha:]\N{EMPTY-STR}]',
                        '[[:alpha:]\N{PERL_EMPTY_STRING}]' ],
                      [ '[]\N{EMPTY-STR}]', '[]\N{PERL_EMPTY_STRING}]' ],
                      [ '[a][\]\N{EMPTY-STR}]', '[a][\]\N{PERL_EMPTY_STRING}]' ],
                      [ '[a]\N{EMPTY-STR}',
                        '[a](?:\N{PERL_EMPTY_STRING}(?#empty-charname: EMPTY-STR))' ],
                      [ 'a\N{PERL_EMPTY_STRING}', 'a\N{PERL_EMPTY_STRING}' ])
        {
            no warnings 'regexp';
            my ($pattern, $shown) = @$test;
            my $qr = eval "use Cname; qr/$pattern/";
            is($qr && "$qr", "(?^u:$shown)", "what qr/$pattern/ shows");
        }

        # A ")" would end the comment, and a character that isn't ASCII could
        # need the pattern to be UTF-8
        my $name = "NO (REAL) NAME" . uni_to_native("\xE9");
        my $qr = eval "BEGIN { \$^H{charnames} = sub { '' } } qr/\\N{$name}/";
        my $shown = sprintf '(?:\N{PERL_EMPTY_STRING}(?#empty-charname: NO (REAL NAME\x{%X}))',
                            utf8::unicode_to_native(0xE9);
        is($qr && "$qr", "(?^u:$shown)", 'what cannot be in the comment is left out');

        # What is shown can be compiled again, where no translator is in scope
        my $again = eval { my $qr = eval 'use Cname; qr/^a\N{EMPTY-STR}b/'; qr/$qr\z/ };
        ok($again && "ab" =~ $again, 'a qr// with an empty name in a pattern');
    }

    {   # A pattern does not look \N{PERL_EMPTY_STRING} up, but a string does,
        # and so do properties
        my $run_time = '^a\N{PERL_EMPTY_STRING}b\z';
        ok(eval { "ab" =~ $run_time }, 'the name in a run-time pattern');
        ok(eval q{"ab" =~ /^a\N{ PERL_EMPTY_STRING }b\z/}, 'blanks in the braces');
        ok(eval q{use Cname; "ab" =~ /^a\N{PERL_EMPTY_STRING}b\z/},
           'a translator that knows the name does not change a pattern');
        ok(eval q{use Cname; "ab" =~ m'^a\N{PERL_EMPTY_STRING}b\z'},
           '... or a single-quoted one');
        is(eval q{use Cname; "a\N{PERL_EMPTY_STRING}b"}, 'aPERL_EMPTY_STRINGb',
           '... but it does change a string');

        ok(! defined eval q{"\N{PERL_EMPTY_STRING}"}, 'a string does not have the name');
        like($@, qr/^Unknown charname 'PERL_EMPTY_STRING'/, '... and says so');
        ok(! defined eval q{qr/(?{ "\N{PERL_EMPTY_STRING}" })/},
           '... nor does a string in a code block');
        ok(! defined eval q{qr/\p{name=PERL_EMPTY_STRING}/}, '... nor a property');
        ok(! defined eval q{qr/\N{perl_empty_string}/}, '... nor another spelling');
    }

    {   # \N{_} is no name
        my $run_time = 'a\N{_}b';
        ok(! eval { "ab" =~ $run_time; 1 }, '\N{_} in a run-time pattern');
        like($@, qr/^Unknown charname '_'/, '... is an unknown name');
        ok(! eval q{qr'a\N{_}b'}, '\N{_} in a single-quoted pattern');
        like($@, qr/^Unknown charname '_'/, '... is an unknown name');
    }

    is (scalar split(/\b{sb}/, "Don't think twice.  It's all right."),
        2, '\b{wb} splits sentences correctly');

    ok "my/dir/audio_07.mp3" =~
     qr/(.*)\/(.*)\/(.*)\.(?<=(?=(?:\.(?!\d+\b)\w{1,4}$)$)\.)(.*)$()/,
     "[perl #133948]";

    {   # On EBCDIC platforms the \x{} escapes that a \N{} sequence becomes
        # are converted from Unicode, but a later \x{} in the pattern is
        # native.  On ASCII platforms the two are the same.
        ok("AB\x{C1}" =~ /^\N{U+41.42}\x{C1}\z/,
           '\x{} after a \N{U+...} sequence is a native code point');
        ok("AB\x{C1}" =~ /^[\N{U+41.42}]\x{C1}\z/,
           '... and after one in a bracketed class');
    }

    {   # A pattern this long is compiled with BRANCHJ and LONGJMP.  Empty
        # alternations in it must still match the empty string.
        my $big = 'x' x 300000;

        ok "${big}y" =~ /^$big(?:|)y\z/, 'empty alternation, long pattern';
        ok "${big}z" !~ /^$big(?:|)y\z/,
            'empty alternation, long pattern, no match';
        ok "${big}y" =~ /^$big(?>|)y\z/,
            'empty atomic alternation, long pattern';
        ok "${big}y" =~ /^$big(?:(?:|)|)y\z/,
            'nested empty alternation, long pattern';
        {
            no warnings 'regexp';
            ok "${big}y" =~ /^$big(?:|)*y\z/,
                'quantified empty alternation, long pattern';
        }

        ok "${big}y" =~ /^$big(|)y\z/, 'empty capture alternation, long pattern';
        is $1, "", '... captures the empty string';
        is "@-", "0 300000", '... at the right offset';

        ok "${big}ay" =~ /^$big(?:|a)y\z/,
            'alternation with an empty branch, long pattern';

        # Too many empty branches for the 16-bit link of the NOTHING that
        # would replace them, so the capture keeps them.
        my $alt = '|' x 20000;
        ok "${big}y" =~ /^$big($alt)y\z/,
            'many empty branches in a capture, long pattern';
        is "@-", "0 300000", '... capturing the empty string';
        ok "${big}z" !~ /^$big($alt)y\z/,
            'many empty branches in a capture, long pattern, no match';
        ok "${big}y" =~ /^$big(?:$alt)y\z/,
            'many empty branches, long pattern';
    }


    {   # (*atomic:...) is an atomic group, like (?>...), not a lookaround

        my $re = eval q{ qr/(*atomic:a\K)b/ };
        ok(defined $re, '\K is allowed in (*atomic:...)') or diag($@);
        ok(defined $re && "ab" =~ $re && $& eq "b",
           '\K in (*atomic:...) sets the start of the match');

        require re;
        ok(re::optimization(qr/a(*atomic:b)c/)->{isall},
           'a(*atomic:b)c can be matched by its anchored substring alone');

        my %plain = %{ re::optimization(qr/a(?>b)c/) };
        my %alpha = %{ re::optimization(qr/a(*atomic:b)c/) };
        my @differ = grep { ($plain{$_} // "") ne ($alpha{$_} // "") }
                     sort keys %{{ %plain, %alpha }};
        is("@differ", "",
           "a(*atomic:b)c has the same optimiser data as a(?>b)c");
    }
    {   # GH #21787: an atomic group or possessive quantifier inside a
        # lookbehind must not let the result of one match depend on
        # patterns that ran before it.
        my $target = 'abba';
        my %expect = (
            '(?<=)a{1}+'       => '[a][a]',
            '(?<=)(?>a)'       => '[a][a]',
            '(?<=)(?>a{1})'    => '[a][a]',
            '(?<=)(?>a|ab)'    => '[a][a]',
            '(?<=)a?'          => '[a][][][a][]',
            '(?>a|)'           => '[a][][][a][]',
            '(?<=b{1}+)b'      => '[b]',
            '(?<=a(?>b))b{1}+' => '[b]',
        );
        my $gmatch = sub {
            my $re = shift;
            my $got = '';
            $got .= "[$&]" while $target =~ m/$re/g;
            return $got;
        };

        # Only patterns with an atomic group or possessive quantifier
        # inside a lookbehind were affected.
        my @lookbehind = ('(?<=b{1}+)b', '(?<=a(?>b))b{1}+');
        my $check = sub {
            my ($loop, $re, $prev) = @_;
            is($gmatch->($re), $expect{$re},
               "GH #21787 $loop: /$re/g on '$target' after /$prev/g");
        };

        # The sequence from the ticket, each pattern checked after the
        # one before it has run.
        my @sequence = (
            '(?<=)a{1}+',    '(?<=b{1}+)b',      '(?<=)a{1}+',
            '(?<=)(?>a|ab)', '(?<=b{1}+)b',      '(?<=)a{1}+',
            '(?<=)(?>a)',    '(?<=b{1}+)b',      '(?<=)a{1}+',
            '(?<=)a?',       '(?<=b{1}+)b',      '(?<=)(?>a|ab)',
            '(?<=b{1}+)b',   '(?<=)(?>a)',       '(?<=b{1}+)b',
            '(?<=)(?>a{1})', '(?<=b{1}+)b',      '(?>a|)',
            '(?<=a(?>b))b{1}+', '(?<=a(?>b))b{1}+',
        );
        # Numbered as in the ticket, since some pairs occur more than once.
        my $prev = '(none)';
        for my $i (0 .. $#sequence) {
            my $re = $sequence[$i];
            $check->('sequence line ' . ($i + 1), $re, $prev);
            $prev = $re;
        }

        # Each lookbehind pattern after each other pattern, in both
        # orders.  Two lookbehind patterns are paired only once.
        my %paired;
        for my $lb (@lookbehind) {
            $paired{$lb} = 1;
            for my $other (sort keys %expect) {
                next if $paired{$other};

                $gmatch->($other);
                $check->('pairwise', $lb, $other);

                $gmatch->($lb);
                $check->('pairwise', $other, $lb);
            }
        }

        # An atomic group in a variable length lookbehind still has to
        # end where the lookbehind does, and it cannot backtrack into
        # a longer alternative to get there.  The same lost end
        # position let this one match.
        ok("abc" !~ /(?<=(?>a|ab))c/,
           "Atomic group in a lookbehind must end at the lookbehind end");
        ok("abc" =~ /(?<=(?>ab|a))c/,
           "Atomic group in a lookbehind matching up to its end");
        ok("bac" =~ /(?<=(?>ab|a))c/,
           "Atomic group in a lookbehind, shorter start position");
        ok("abc" !~ /(?<!(?>ab|a))c/,
           "Atomic group in a negative lookbehind");
        ok("xbc" =~ /(?<!(?>ab|a))c/,
           "Atomic group in a negative lookbehind that fails to match");
        ok("abbc" =~ /(?<=a(?>b{1,2}))c/,
           "Atomic quantifier in a lookbehind");
        ok("aac" !~ /(?<=a(?>b{1,2}))c/,
           "Atomic quantifier in a lookbehind that cannot match");
    }

    {   # GH #25081: the same lost end position, after a match of an
        # unrelated pattern.
        "" =~ /x?y?/;
        ok("a" =~ /(?<=(?>a))/,
           "GH #25081: atomic group in a lookbehind after an unrelated match");
    }

    {   # An empty property value, with or without space after the '=',
        # names no property.  It is not the start of a wildcard, and the
        # lookup table's entries for "gc=" and the like are for wildcards,
        # not sets of code points.
        for my $prop ('\p{gc=}', '\p{gc= }', '\p{lb= }',
                      '\p{nv=}', '\p{age= }', '\p{Isgc= }') {
            my $re = eval { qr/$prop/ };
            like($@, qr/^Can't find Unicode property definition/,
                 "$prop is an unknown property");
        }
    }


    {
        # A recursive call makes the greatest length unbounded even when the
        # group's other alternative cannot match.
        my $group = '(?(DEFINE)(\b(?=x)(?1)|(?!a)a))';
        for my $assertion ('(?<=(?1))', '(?<!(?1))') {
            eval { qr/b$assertion$group/ };
            like($@, qr/^Lookbehind longer than 255 not implemented/,
                 "$assertion refuses an unbounded recursive alternative");
        }
    }

    {
        my @pairs = (
            ['(a)(?(-1)b|c)', '(a)(?(1)b|c)', qw(ab ac)],
            ['(?(+1)b|c)(a)?', '(?(1)b|c)(a)?', qw(b c ca)],
            ['(?:(?(+2)x|y)(a)(b)?){2}', '(?:(?(2)x|y)(a)(b)?){2}',
             qw(yabxab yayab yabyab)],
            ['(a)|(b)(?(-2)x|y)', '(a)|(b)(?(1)x|y)', qw(a bx by)],
            ['(a)(?(+1)b|c)', '(a)(?(2)b|c)', qw(ab ac)],
            ['(?|(a)|(b)(?(-1)c|d))', '(?|(a)|(b)(?(1)c|d))', qw(a bc bd)],
            ['(?|(a)|(b))(?(-1)c|d)', '(?|(a)|(b))(?(1)c|d)', qw(ac bc bd)],
            ['(?|(a)|(b)(?(+1)c|d)(e))', '(?|(a)|(b)(?(2)c|d)(e))',
             qw(a bce bde)],
            ['(?1)(?(DEFINE)((a)?(?(-1)b|c)))', '(?1)(?(DEFINE)((a)?(?(2)b|c)))',
             qw(ab c b)],
            ['(?x: (a) (?(-1) b | c) )', '(?x: (a) (?(1) b | c) )', qw(ab ac)],
        );
        my %pragma = (
            default => '',
            strict  => q{no warnings 'experimental::re_strict'; use re 'strict';},
            lint    => q{use re 'lint';},
        );
        for my $mode (qw(default strict lint)) {
            for my $case (@pairs) {
                my ($relative, $absolute, @subjects) = @$case;
                my @results;
                for my $pattern ($absolute, $relative) {
                    my $rx = eval $pragma{$mode} . 'qr/\A(?:$pattern)\z/';
                    if ($rx) {
                        push @results, join '', map { 0 + ($_ =~ $rx) } @subjects;
                    } else {
                        push @results, $@ =~ s/ in regex.*//sr;
                    }
                }
                is($results[1], $results[0], "$relative agrees with $absolute under $mode");
            }
        }
        {
            use re 'lint';
            for my $number ('1', '-1') {
                my $pattern = "(a)(?($number)b^|c)";
                eval { qr/$pattern/ };
                like($@, qr/Anchor cannot match here/,
                     "lint checks the yes arm of condition $number");
            }
        }
        for my $number ('1', '-1') {
            my $pattern = "(?x:(a)(?( $number)b|c))";
            eval { qr/$pattern/ };
            like($@, qr/Unknown switch condition/, "no space before $number under /x");
        }
        for my $case (['-0', 'invalid group 0'], ['+0', 'invalid group 0'],
                      ['-2', 'nonexistent or unclosed group']) {
            my ($offset, $error) = @$case;
            my $pattern = "(a)(?($offset)b|c)";
            eval { qr/$pattern/ };
            like($@, qr/Reference to \Q$error\E/, "$pattern is refused");
        }
        my $rx = eval 'qr/(a)(?(-1)b|c)/';
        like($rx // '', qr/\Q(?(-1)b|c)\E/, 'qr// keeps the relative condition');
        require B::Deparse;
        my $code = eval 'sub { qr/(a)(?(-1)b|c)/ }';
        my $again = $code && eval 'sub ' . B::Deparse->new->coderef2text($code);
        ok($again && 'ab' =~ $again->() && 'ac' !~ $again->(),
           'a deparsed relative condition matches the same branch');
    }

    # !!! NOTE!  Keep the following tests last -- they may crash perl

    print "# Tests that follow may crash perl\n";
    {
        eval '/\k/';
        like $@, qr/\QSequence \k... not terminated in regex;\E/,
           'Lone \k not allowed';
    }

    {
        my $message = "Substitution with lookahead (possible segv)";
        $_ = "ns1ns1ns1";
        s/ns(?=\d)/ns_/g;
        is($_, "ns_1ns_1ns_1", $message);
        $_ = "ns1";
        s/ns(?=\d)/ns_/;
        is($_, "ns_1", $message);
        $_ = "123";
        s/(?=\d+)|(?<=\d)/!Bang!/g;
        is($_, "!Bang!1!Bang!2!Bang!3!Bang!", $message);
    }

    { 
        # Earlier versions of Perl said this was fatal.
        my $message = "U+0FFFF shouldn't crash the regex engine";
        no warnings 'utf8';
        my $a = eval "chr(65535)";
        use warnings;
        my $warning_message;
        local $SIG{__WARN__} = sub { $warning_message = $_[0] };
        eval $a =~ /[a-z]/;
        ok(1, $message);  # If it didn't crash, it worked.
    }

    {   # Was looping
        watchdog(10);
        like("\x{00DF}", qr/[\x{1E9E}_]*/i, "\"\\x{00DF}\" =~ /[\\x{1E9E}_]*/i was looping");
        watchdog(0);
    }

    {   # Bug #90536, caused failed assertion
        unlike("s\N{U+DF}", qr/^\x{00DF}/i, "\"s\\N{U+DF}\", qr/^\\x{00DF}/i");
    }

    # User-defined Unicode properties to match above-Unicode code points
    sub Is_31_Bit_Super { return "110000\t7FFFFFFF\n" }
    sub Is_Portable_Super { return '!utf8::Any' }   # Matches beyond 32 bits

    {   # Assertion was failing on on 64-bit platforms; just didn't work on 32.
        no warnings qw(non_unicode portable);
        use Config;

        # We use 'ok' instead of 'like' because the warnings are lexically
        # scoped, and want to turn them off, so have to do the match in this
        # scope.
        if ($Config{uvsize} < 8) {
            like(chr(0x7FFF_FFFE), qr/\p{Is_31_Bit_Super}/,
                            "chr(0x7FFF_FFFE) can match a Unicode property");
            like(chr(0x7FFF_FFFF), qr/\p{Is_31_Bit_Super}/,
                            "chr(0x7FFF_FFFF) can match a Unicode property");
            my $p = qr/^[\x{7FFF_FFFF}]$/;
            like(chr(0x7FFF_FFFF), qr/$p/,
                    "chr(0x7FFF_FFFF) can match itself in a [class]");
            like(chr(0x7FFF_FFFF), qr/$p/, # Tests any caching
                    "chr(0x7FFF_FFFF) can match itself in a [class] subsequently");
        }
        else {
            no warnings 'overflow';
            like(chr(0x7FFF_FFFF_FFFF_FFFE), qr/\p{Is_Portable_Super}/,
                    "chr(0x7FFF_FFFF_FFFF_FFFE) can match a Unicode property");
            like(chr(0x7FFF_FFFF_FFFF_FFFF), qr/^\p{Is_Portable_Super}$/,
                    "chr(0x7FFF_FFFF_FFFF_FFFF) can match a Unicode property");

            my $p = eval 'qr/^\x{7FFF_FFFF_FFFF_FFFF}$/';
            like(chr(0x7FFF_FFFF_FFFF_FFFF), qr/$p/,
                    "chr(0x7FFF_FFFF_FFFF_FFFF) can match itself in a [class]");
            like(chr(0x7FFF_FFFF_FFFF_FFFF), qr/$p/, # Tests any caching
                    "chr(0x7FFF_FFFF_FFFF_FFFF) can match itself in a [class] subsequently");

            # This test is because something was declared as 32 bits, but
            # should have been cast to 64; only a problem where
            # sizeof(STRLEN) != sizeof(UV)
            unlike(chr(0x7FFF_FFFF_FFFF_FFFE), qr/\p{Is_31_Bit_Super}/,
                   "chr(0x7FFF_FFFF_FFFF_FFFE) shouldn't match a range ending in 0x7FFF_FFFF");
        }
    }

    { # [perl #112530], the code below caused a panic
        sub InFoo { "a\tb\n9\ta\n" }
        like(chr(0xA), qr/\p{InFoo}/,
                            "Overlapping ranges in user-defined properties");
    }

    { # [perl #125990], the final 2 tests below each caused a panic.
        # The \0's are not necessary; it could be a printable character
        # instead, but were in the ticket, so using them.
        my $sharp_s = chr utf8::unicode_to_native(0xdf);
        my $string        = ("\0" x 8)
                          . ($sharp_s x 3)
                          . ("\0" x 42)
                          .  "ý";
        my $folded_string = ("\0" x 8)
                          . ("ss" x 3)
                          . ("\0" x 42)
                          .  "ý";
        utf8::downgrade($string);
        utf8::downgrade($folded_string);

        use Cname;
        like($string, qr/$string/i, "LATIN SMALL SHARP S matches itself under /id");
        unlike($folded_string, qr/$string/i, "LATIN SMALL SHARP S doesn't match 'ss' under /di");
        like($folded_string, qr/\N{EMPTY-STR}$string/i, "\\N{} earlier than LATIN SMALL SHARP S transforms /di into /ui, matches 'ss'");
        like($folded_string, qr/$string\N{EMPTY-STR}/i, "\\N{} after LATIN SMALL SHARP S transforms /di into /ui, matches 'ss'");
    }

    {   # [perl #126606 crashed the interpreter
        use Cname;
        like("sS", qr/\N{EMPTY-STR}Ss|/i, '\N{} with empty branch alternation works');
        like("sS", qr'\N{EMPTY-STR}Ss|'i, '\N{} with empty branch alternation works');
    }

    { # Regexp:Grammars was broken:
  # http://www.xray.mpe.mpg.de/mailing-lists/perl5-porters/2013-06/msg01290.html
        fresh_perl_like('use warnings; no re "iirex"; "abc" =~ qr{(?&foo){0}abc(?<foo>)}',
                        qr/Quantifier unexpected on zero-length expression/,
                        {},
                        'No segfault on qr{(?&foo){0}abc(?<foo>)}');
        # iiRex doesn't look at what a repeated call matches
        fresh_perl_is('use warnings; use re "iirex"; "abc" =~ qr{(?&foo){0}abc(?<foo>)}',
                      '',
                      {},
                      'No segfault on qr{(?&foo){0}abc(?<foo>)} with iirex');
    }

    SKIP:
    {   # [perl #125826] buffer overflow in TRIE_STORE_REVCHAR
        # (during compilation, so use a fresh perl)
        $Config{uvsize} == 8
	  or skip("need large code-points for this test", 1);

	fresh_perl_is('/\x{E000000000}|/ and print qq(ok\n)', "ok\n", {},
		      "buffer overflow in TRIE_STORE_REVCHAR");
    }

    {
        fresh_perl_like('use warnings; s 0(?(?!00000000000000000000000000·000000)\500000000 0000000000000000000000000000000000000000000000000000·00000000000000000000000000000000 0',
                        qr/Switch \(\?\(condition\)\.\.\. not terminated/,
                        {},
                        'No segfault [perl #126886]');
    }

    {
        # [perl 130010]  Downstream application texinfo started to report panics
        # as of commit a5540cf.

        runperl( prog => 'A::xx(); package A; sub InFullwidth{ return qq|\n| } sub xx { split /[^\s\p{InFullwidth}]/, q|x| }' );
        ok(! $?, "User-defined pattern did not cause panic [perl 130010]");
    }

    {   # [perl #133999]    Previously assertion failure
	fresh_perl_like('0 =~ /\p{nv:(\B(*COMMIT)C+)}/',
                        qr/No Unicode property value wildcard matches/,
                        {},
                        "Assertion failure with *COMMIT and wildcard property");
    }

    {   # [perl #134029]    Previously assertion failure
        fresh_perl_like('qr/\p{upper:]}|\337(?|ss)|)(?0/',
                        qr/Unicode property wildcard not terminated/,
                        {},
                        "Assertion failure with single character wildcard");
    }

    {   # [perl #134034]    Previously assertion failure
        fresh_perl_is('use utf8; q!Ȧिम한글💣΢ყაოსაა!=~/(?li)\b{wb}\B(*COMMIT)0/;',
                      "", {}, "*COMMIT caused positioning beyond EOS");
    }

    {
        # When fewer characters than the minimum match length are left,
        # the start class search must not be given an end before its
        # start.  A UTF-8 string can pass the length check in bytes and
        # still be too short in characters.  This failed an assertion in
        # DEBUGGING builds.

        fresh_perl_is(<<'EOP', "F", {}, 'too few UTF-8 characters left for a start class search');
my $s = "x\x{212a}b";
pos($s) = 1;
print $s =~ /[ac].../g ? "M" : "F";
EOP
    }

    {   # [GH #17486]    Previously assertion failure
        fresh_perl_is('0=~/(?iaa)ss\337(?0)|/',
                      "", {}, "EXACTFUP node isn't changed into something else");
    }

    {   # [GH #17593]
        fresh_perl_is('qr/((?+2147483647))/',
                      "Invalid reference to group in regex; marked by <--"
                    . " HERE in m/((?+2147483647) <-- HERE )/ at - line 1.",
                      {}, "integer overflow, undefined behavior in ASAN");
        fresh_perl_is('qr/((?-2147483647))/',
                      "Reference to nonexistent group in regex; marked by <--"
                    . " HERE in m/((?-2147483647) <-- HERE )/ at - line 1.",
                      {}, "Large negative relative capture group");
        fresh_perl_is('qr/((?+18446744073709551615))/',
                      "Invalid reference to group in regex; marked by <--"
                    . " HERE in m/((?+18446744073709551615 <-- HERE ))/ at -"
                    . " line 1.",
                      {}, "Too large relative group number");
        fresh_perl_is('qr/((?-18446744073709551615))/',
                      "Invalid reference to group in regex; marked by <--"
                    . " HERE in m/((?-18446744073709551615 <-- HERE ))/ at -"
                    . " line 1.",
                      {}, "Too large negative relative group number");
    }

    {   # GH #17734, ASAN use after free
        fresh_perl_like('no warnings "experimental::uniprop_wildcards";
                         my $re = q<[[\p{name=/[Y-]+Z/}]]>;
                         eval { "\N{BYZANTINE MUSICAL SYMBOL PSILI}"
                                =~ /$re/ }; print $@ if $@; print "Done\n";',
                         qr/Done/,
                         {}, "GH #17734");
    }

    {   # A wildcard on the Name property is matched against one name at a time,
        # so it cannot see the line ends that separate the stored names.
        no warnings 'experimental::uniprop_wildcards';

        # The name of ":" is COLON, with nothing before or after it
        for my $wild ('\s', '\W', '[^COLN]', 'COLON\s', 'COLON(?=\s)') {
            unlike(":", qr/\p{na=\/$wild\/}/, "COLON does not match /$wild/");
        }
        like(":", qr/\p{na=\/(?<!\s)COLON\/}/, "nothing precedes COLON");

        # No name has vertical space, so this matches nothing at all
        ok(! eval q{qr/\p{na=\/\v\/}/}, "no name matches /\\v/");
        like($@, qr/^Can't find Unicode property definition/,
             "... which is an error");
    }

    {
        no warnings 'experimental::uniprop_wildcards';

        # The same subpatterns do match a name that has such a character
        like("A", qr/\p{na=\/\s\/}/, 'LATIN CAPITAL LETTER A has a blank');
        like("\x{20A1}", qr/\p{na=\/COLON\s\/}/,
             'COLON SIGN has a blank after COLON');

        # The first, a repeated and the last name in the list, and a sequence
        like("\0", qr/\p{na=\/^NULL\z\/}/, 'the first name is found');
        like("\0", qr/\p{na=\/^NUL\z\/}/, '... and an alias for it');
        like("\x{2E9}\x{2E5}",
             qr/^\p{na=\/EXTRA-LOW EXTRA-HIGH CONTOUR TONE BAR\/}$/,
             'the last sequence is found');

        # Digits belong to a name, not to the code point stored before it
        like("\x{FE0F}", qr/\p{na=\/SELECTOR-1\d\z\/}/, 'digits in a name match');
        unlike(":", qr/\p{na=\/\d\/}/, 'the digits of a code point do not');
    }

    {   # A subpattern that can only match the empty string can still match
        # inside a name
        no warnings 'experimental::uniprop_wildcards';

        # LATIN CAPITAL LETTER A, a Hangul syllable and an ideograph are found
        # in three different ways.  U+E000 has no name.
        my @named = ("A", "\x{AC00}", "\x{4E00}");

        for my $wild ('^', '(?:)', '\z') {
            my $re = qr/\p{na=\/$wild\/}/;
            like($_, $re, sprintf "/$wild/ matches in the name of U+%04X", ord)
                for @named;
            like("\x{E000}", $re, "/$wild/ matches an empty name");
        }

        my $empty = qr/\p{na=\/^\z\/}/;
        unlike($_, $empty, sprintf "/^\\z/ does not match the name of U+%04X", ord)
            for @named;
        like("\x{E000}", $empty, '/^\z/ matches an empty name');

        # A lookaround has no width either, but not every name matches
        for my $wild ('^(?=L)', '(?=TIN)', '(?<=LATIN)', '(?=LETTER A$)') {
            my $re = qr/\p{na=\/$wild\/}/;
            like("A", $re, "/$wild/ matches in LATIN CAPITAL LETTER A");
            unlike($_, $re, sprintf "/$wild/ does not match U+%04X", ord)
                for "+", "\x{AC00}", "\x{4E00}", "\x{E000}";
        }
    }

    {   # A wildcard subpattern can use "*", like any other quantifier
        no warnings 'experimental::uniprop_wildcards';

        # These are the characters in "aA1" that should match. Their General
        # Categories are Ll, Lu and Nd. The subpattern is matched under /i.
        my @tests = (
            ['^L*$',         'aA'],
            ['^(?:L)*$',     'aA'],
            ['^(L*)$',       'aA'],
            ['^L\R*$',       'aA'],
            ['^L(?:\R)*$',   'aA'],

            # Other forms of the quantifier, and one after a blank
            ['^L*?$',        'aA'],
            ['^L*+u$',       'A'],
            ['^(?x) L * u$', 'A'],

            # Groups that match more than one character
            ['^(?:Lu)*$',    'A'],
            ['^(?:L|Lu)*$',  'aA'],
            ['^L(?:\RA)*$',  'aA'],

            # These can match nothing, so every value matches
            ['L*',           'aA1'],
            ['(?:Lu)*',      'aA1'],
        );

        for my $test (@tests) {
            my ($wild, $expect) = @$test;
            for my $delimiter ('/', ':') {
                my $property = "\\p{gc=$delimiter$wild$delimiter}";
                my $re = eval { qr/^$property$/ };
                my $got = $re ? join("", grep { $_ =~ $re } qw(a A 1)) : $@;
                is($got, $expect, "$property matches the right characters");
            }
        }

        # The Name property has its own code for wildcards
        my $name = q[\p{na=/^LATIN SMALL.*LETTER A\z/}];
        my $re = eval { qr/$name/ } // qr/(?!)/;
        like("a", $re, '"*" in a wildcard for a name matches');
        unlike("b", $re, '... and not for another name');
    }

    {   # An escaped "[" before a wildcard that matches a sequence as well as
        # single characters does not start a class
        no warnings 'experimental::uniprop_wildcards';
        my $macron = '\p{na=/^LATIN CAPITAL LETTER A WITH MACRON/}';

        for (["\\[$macron", '['], ["\\\\\\[$macron", '\\['],
             ["(?x) \\[$macron", '['])
        {
            my ($pattern, $prefix) = @$_;
            for my $string ("\x{100}", "\x{100}\x{300}") {
                my $result = eval { "$prefix$string" =~ /^$pattern/ ? $& : "" };
                is($result, "$prefix$string",
                   "/$pattern/ matches " . display("$prefix$string"));
            }
        }

        # Here it does, after an escaped backslash or a control character
        for (["\\\\[$macron]", '\\'], ["\\c\\[$macron]", "\N{U+1C}"]) {
            my ($pattern, $prefix) = @$_;
            for my $string ("\x{100}", "\x{100}\x{300}") {
                like("$prefix$string", qr/^$pattern\z/,
                     "/$pattern/ matches " . display("$prefix$string"));
            }
            ok(! eval { my $re = substr $pattern, 0, -1; qr/$re/ },
               "/$pattern/ needs its closing bracket");
        }
    }

    {   # A negated class with the complement of a named sequence matches where
        # the sequence does.  iiRex takes one character there, as any negated
        # class does.  In the original compiler the two negations cancel out,
        # and that takes the sequence.
        my $one = "1\x{FE0F}\x{20E3}";
        my $is_iirex = defined(&re::_is_iirex) && re::_is_iirex(qr/x/);
        for my $class ('[^\P{na=KEYCAP DIGIT ONE}]', '[^\p{^na=KEYCAP DIGIT ONE}]',
                       '[^ \P{na=KEYCAP DIGIT ONE} ]', '[^\P{na=KEYCAP DIGIT ONE}a]')
        {
            my $re = qr/\A(?xx:$class)/;
            is($one =~ $re ? $& : undef, $is_iirex ? "1" : $one,
               "$class matches at the sequence");
            unlike($_, qr/$re\z/, "... and not at part of it, or something else")
                for "1", "2\x{FE0F}\x{20E3}", "a";
        }

        # This wildcard has both a character and sequences
        no warnings 'experimental::uniprop_wildcards';
        my $re = qr/\A[^\P{na=\/^LATIN CAPITAL LETTER A WITH MACRON\/}]/;
        like("\x{100}", qr/$re\z/, 'a character in an inverted \P{} wildcard');
        is("\x{100}\x{300}" =~ $re ? $& : undef,
           $is_iirex ? "\x{100}" : "\x{100}\x{300}", '... and a sequence');
        unlike("\x{101}", $re, '... and one that is not in it');
    }

    {   # A \P{name=...} wildcard can be the complement of a sequence and of
        # single characters.  It matches a character that is none of those,
        # where the sequence does not match.
        no warnings 'experimental::uniprop_wildcards';
        my $not = '\P{na=/^LATIN CAPITAL LETTER A WITH MACRON/}';
        my $is = '\p{na=/^LATIN CAPITAL LETTER A WITH MACRON/}';

        for my $class ($not, "[$not]", "[b$not]", "[^$is]") {
            my $re = eval { qr/^$class/ };
            ok($re && "\x{100}" !~ $re, "$class does not match the character");
            ok($re && "\x{100}\x{300}" !~ $re, '... or at the sequence');
            ok($re && "\x{101}\x{300}" =~ $re, '... but matches another one');
        }

        # The character is excluded.  In the original compiler that leaves the
        # sequence.  In iirex the class takes one character, and there is none
        # left.
        my $re = eval { qr/^[^\x{100}$not]/ };
        my $is_iirex = defined(&re::_is_iirex) && re::_is_iirex(qr/x/);
        is($re && "\x{100}\x{300}" =~ $re ? $& : undef,
           $is_iirex ? undef : "\x{100}\x{300}",
           'a sequence that is inverted twice');
        ok($re && "\x{100}" !~ $re, '... in a class that has the character too');
    }

    {   # Under /i the sequences in an inverted class are compared by their
        # folds, and in a pattern that is not UTF-8 too
        my $re = eval q{qr/^[^\N{U+E9.100}x]/i};
        ok($re && "\x{C9}\x{101}" !~ $re, 'an inverted class with a sequence under /i');
        ok($re && "\x{C9}\x{102}" =~ $re, '... matches where the sequence does not');

        # The two are one sequence, and so nothing is left
        my $none = eval q{qr/[^\N{KATAKANA LETTER AINU P}\P{na=KATAKANA LETTER AINU P}]/i};
        ok($none && "\x{31F7}\x{309A}" !~ $none,
           'an inverted class with a sequence and its complement');
    }

    {   # use re 'strict' allows a sequence in an inverted class
        no warnings 'experimental::re_strict';
        use re 'strict';
        my $re = eval q{qr/^[^\N{U+61.62}c]/};
        ok($re && "ab" !~ $re, 'an inverted class with a sequence under strict');
        ok($re && "ad" =~ $re, '... matches where the sequence does not');
    }

    {   # The characters of a named sequence are literals, also when the name
        # is only looked up when the pattern is compiled at run time.
        my $keycap = "\x{FE0F}\x{20E3}";

        for (['*', 'ASTERISK'], ['#', 'NUMBER SIGN']) {
            my ($char, $name) = @$_;
            my $string = $char . $keycap;

            for my $pattern ("^\\N{KEYCAP $name}\$",
                             "^(?x: \\N{KEYCAP $name} )\$",
                             "^[\\N{KEYCAP $name}a]\$",
                             "^(?x:\\N{KEYCAP $name}{1})\$")
            {
                my $upgraded = $pattern;
                utf8::upgrade($upgraded);
                ok(eval { $string =~ /$pattern/ }, "$pattern matches")
                    or diag($@);
                ok(eval { $string =~ /$upgraded/ }, "... and as UTF-8")
                    or diag($@);
            }
        }
    }

    {   # GH $17278 assertion fails
        fresh_perl_is('use locale;
                       my $A_grave = "\N{LATIN CAPITAL LETTER A WITH GRAVE}";
                       my $a_grave = "\N{LATIN SMALL LETTER A WITH GRAVE}";

                       my $z="q!$a_grave! =~ m!(?^i)[$A_grave]!";
                       print eval $z, "\n";',
                       1,
                       {}, "GH #17278");
    }
    
    my $nu_debug = defined(&re::_is_iirex) && re::_is_iirex(qr/x/);
    my $check_debug = $nu_debug ? \&fresh_perl_like : \&fresh_perl_is;
    for my $try ( 1 .. 10 ) {
        # GH $19350 assertion fails - run 10 times as this bug is a heisenbug
        # and does not always fail, but should fail at least once in 10 tries.
        $check_debug->('use re Debug=>"ALL";qr{(?{a})(?<b>\g{c}})',
                      $nu_debug ? qr/iirex parser.*expected \).*Unmatched \( in regex; marked by <-- HERE .*Freeing REx:/s
                                : <<'EOF_DEBUG_OUT',
Assembling pattern from 2 elements
Compiling REx "(?{a})(?<b>\g{c}"
Starting parse and generation
<(?{a})(?<b>>...|   1|  reg    
                |    |    brnc   
                |    |      piec   
                |    |        atom   
<?{a})(?<b>\>...|    |          reg    
<(?<b>\g{c}>    |   4|      piec   
                |    |        atom   
<?<b>\g{c}>     |    |          reg    
                |    |            Setting open paren #1 to 4
<\g{c}>         |   6|            brnc   
                |    |              piec   
                |    |                atom   
<>              |   8|            tail~ OPEN1 'b' (4) -> REFN
                |    |            Setting close paren #1 to 8
                |  10|          lsbr~ tying lastbr REFN (6) to ender CLOSE1 'b' (8) offset 2
                |    |            tail~ REFN (6) -> CLOSE
Unmatched ( in regex; marked by <-- HERE in m/(?{a})( <-- HERE ?<b>\g{c}/ at - line 1.
Freeing REx: "(?{a})(?<b>\g{c}"
EOF_DEBUG_OUT
                      {rtrim_result=>1},
                      "Github Issue #19350, assert fail in "
                          . "Debug => 'ALL' from malformed qr// (heisenbug try $try)");
    }
    {   # Related to GH $19350 but segfaults instead of asserts, and does so reliably, not randomly.
        # use re Debug => "PARSE" is similar to "ALL", but does not include the optimize info, so we
        # do not need to deal with normlazing memory addresses in the output.
        $check_debug->(
                      'use re Debug=>"PARSE";qr{(?<b>\g{c})(?<c>x)(?&b)}',
                      $nu_debug ? qr/iirex AST.*backref name=c physical=2.*capture physical=2 logical=2 name=c.*call target=1.*Freeing REx:/s
                                : <<'EOF_DEBUG_OUT',
Assembling pattern from 1 elements
Compiling REx "(?<b>\g{c})(?<c>x)(?&b)"
Starting parse and generation
<(?<b>\g{c})>...|   1|  reg    
                |    |    brnc   
                |    |      piec   
                |    |        atom   
<?<b>\g{c})(>...|    |          reg    
<\g{c})(?<c>>...|   3|            brnc   
                |    |              piec   
                |    |                atom   
<)(?<c>x)(?&b)> |   5|            tail~ OPEN1 'b' (1) -> REFN
                |   7|          lsbr~ tying lastbr REFN (3) to ender CLOSE1 'b' (5) offset 2
                |    |            tail~ REFN (3) -> CLOSE
<(?<c>x)(?&b)>  |    |      piec   
                |    |        atom   
<?<c>x)(?&b)>   |    |          reg    
<x)(?&b)>       |   9|            brnc
                |    |              piec   
                |    |                atom   
<)(?&b)>        |  11|            tail~ OPEN2 'c' (7) -> EXACT
                |  13|          lsbr~ tying lastbr EXACT <x> (9) to ender CLOSE2 'c' (11) offset 2
                |    |            tail~ EXACT <x> (9) -> CLOSE
<(?&b)>         |    |      tail~ OPEN1 'b' (1)  
                |    |          ~ REFN (3)
                |    |          ~ CLOSE1 'b' (5) -> OPEN
                |    |      piec   
                |    |        atom   
<?&b)>          |    |          reg    
<>              |  16|      tail~ OPEN2 'c' (7)
                |    |          ~ EXACT <x> (9)
                |    |          ~ CLOSE2 'c' (11) -> GOSUB
                |  17|  lsbr~ tying lastbr OPEN1 'b' (1) to ender END (16) offset 15
                |    |    tail~ OPEN1 'b' (1)  
                |    |        ~ REFN (3)
                |    |        ~ CLOSE1 'b' (5)
                |    |        ~ OPEN2 'c' (7)
                |    |        ~ EXACT <x> (9)
                |    |        ~ CLOSE2 'c' (11)
                |    |        ~ GOSUB1[+0:13] 'b' (13) -> END
Need to redo parse
Freeing REx: "(?<b>\g{c})(?<c>x)(?&b)"
Starting parse and generation
<(?<b>\g{c})>...|   1|  reg    
                |    |    brnc   
                |    |      piec   
                |    |        atom   
<?<b>\g{c})(>...|    |          reg    
<\g{c})(?<c>>...|   3|            brnc   
                |    |              piec   
                |    |                atom   
<)(?<c>x)(?&b)> |   5|            tail~ OPEN1 'b' (1) -> REFN
                |   7|          lsbr~ tying lastbr REFN2 'c' (3) to ender CLOSE1 'b' (5) offset 2
                |    |            tail~ REFN2 'c' (3) -> CLOSE
<(?<c>x)(?&b)>  |    |      piec   
                |    |        atom   
<?<c>x)(?&b)>   |    |          reg    
<x)(?&b)>       |   9|            brnc
                |    |              piec   
                |    |                atom   
<)(?&b)>        |  11|            tail~ OPEN2 'c' (7) -> EXACT
                |  13|          lsbr~ tying lastbr EXACT <x> (9) to ender CLOSE2 'c' (11) offset 2
                |    |            tail~ EXACT <x> (9) -> CLOSE
<(?&b)>         |    |      tail~ OPEN1 'b' (1)  
                |    |          ~ REFN2 'c' (3)
                |    |          ~ CLOSE1 'b' (5) -> OPEN
                |    |      piec   
                |    |        atom   
<?&b)>          |    |          reg    
<>              |  16|      tail~ OPEN2 'c' (7)
                |    |          ~ EXACT <x> (9)
                |    |          ~ CLOSE2 'c' (11) -> GOSUB
                |  17|  lsbr~ tying lastbr OPEN1 'b' (1) to ender END (16) offset 15
                |    |    tail~ OPEN1 'b' (1)  
                |    |        ~ REFN2 'c' (3)
                |    |        ~ CLOSE1 'b' (5)
                |    |        ~ OPEN2 'c' (7)
                |    |        ~ EXACT <x> (9)
                |    |        ~ CLOSE2 'c' (11)
                |    |        ~ GOSUB1[+0:13] 'b' (13) -> END
Required size 16 nodes
first at 3
Freeing REx: "(?<b>\g{c})(?<c>x)(?&b)"
EOF_DEBUG_OUT
                      {rtrim_result=>1},
                      "Related to Github Issue #19350, forward \\g{x} pattern segv under use re Debug => 'PARSE'");
    }

    {   # perl-security#140, read/write past buffer end
        fresh_perl_like('qr/\p{utf8::perl x}/',
                        qr/Illegal user-defined property name "utf8::perl x" in regex/,
                        {}, "perl-security#140");
        fresh_perl_is('qr/\p{utf8::_perl_surrogate}/', "",
                        {}, "perl-security#140");
    }

    {   # GH 20009
        my $x = "awesome quotes";
        utf8::upgrade($x);
        $x =~ s/^[\x{0301}\x{030C}]+//;
    }

    {   # GH 16627
        fresh_perl('use re "eval";
                    my @r;
                    for $0 (qw(0 0)) {
                        push @r, qr/@r(?{})/;
                    }',
                   { stderr => 'devnull' });
        is($?, 0, "No segfault; [GH 16627]");
    }

    {   # A named sequence in a pattern built at run time, after another
        # sequence.  The pattern is UTF-8, as the sequence is above 0xFF.
        fresh_perl_is(<<~'PROG', "ok", {},
            my $pat = '^\N{U+41.42}\N{LATIN CAPITAL LETTER A WITH MACRON AND GRAVE}\z';
            utf8::upgrade($pat);
            print "AB\x{100}\x{300}" =~ /$pat/ ? "ok" : "not ok";
            PROG
            'a run-time \N{NAME} sequence after a \N{U+...} sequence');
    }

    { # GH #23388
        fresh_perl_is(<<~'PROG', , "", {}, "Avoid trie overflow");
            my $x = join "|", "aaa".."mzz";
            my $y = join "|", "naa".."zzz";
            "fnord" =~ m/(?:$x)|(?:$y)/;
            PROG
    }


    # !!! NOTE that tests that aren't at all likely to crash perl should go
    # a ways above, above these last ones.  There's a comment there that, like
    # this comment, contains the word 'NOTE'

    done_testing();
} # End of sub run_tests

# Test that \b{TYPE} matches in the string at exactly the given positions, and
# \B{TYPE} at all the others.
sub boundaries_are {
    my ($type, $string, $expected, $name) = @_;

    my %other = map { $_ => 1 } 0 .. length $string;
    delete @other{split " ", $expected};
    my $others = join " ", sort { $a <=> $b } keys %other;

    my (@b, @B);
    push @b, $-[0] while $string =~ /\b{$type}/g;
    push @B, $-[0] while $string =~ /\B{$type}/g;

    local $::Level = $::Level + 1;
    is("@b", $expected, "\\b{$type}: $name");
    is("@B", $others, "\\B{$type}: $name");
}

1;
