# Test the /a, /d, etc regex modifiers
# For comprehensive tests, set $ENV{PERL_DEBUG_FULL_TEST} to some true value

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib', '../dist/if');
    require './loc_tools.pl';
}

use strict;
use warnings;
no warnings 'locale';   # Some /l tests use above-latin1 chars to make sure
                        # they work, even though they warn.
use Config;

plan('no_plan');

# Traditional /i can match a sharp s as two letters. Simple /i cannot.
my $simple_i = ($ENV{PERL_FOLD_II} // '') eq '1';

# Each case is a valid element of its hash key.  Choose, where available, at
# least one of each type: ASCII-range, non-ASCII range Latin-1, and above
# Latin1 range code point.
my %testcases = (
    '\w' => [ 0x16B ],
    '\d' => [ ord("0"), ord("1"), ord("2"), ord("3"), ord("4"), ord("5"),
              ord("6"), ord("7"), ord("8"), ord("9"),
              0x0662,
            ],
    '[:blank:]' => [ ord("\t"), ord(" "),
                     0x1680
                   ],
    '\s' => [ ord("\t"), ord("\n"), ord("\cK"), ord("\f"), ord("\r"),
              ord(" "),
              utf8::unicode_to_native(0x85),
              utf8::unicode_to_native(0xA0),
              0x2029,
            ],
    '[:graph:]' => [ 0x02C7 ],
    '[:lower:]' => [ ord("a"), ord("b"), ord("c"), ord("d"), ord("e"),
                     ord("f"), ord("g"), ord("h"), ord("i"), ord("j"),
                     ord("k"), ord("l"), ord("m"), ord("n"), ord("o"),
                     ord("p"), ord("q"), ord("r"), ord("s"), ord("t"),
                     ord("u"), ord("v"), ord("w"), ord("x"), ord("y"),
                     ord("z"),
                     0x0127 ],
    '[:punct:]' => [ ord('`'), ord('^'), ord('~'), ord('<'), ord('='),
                     ord('>'), ord('|'), ord('-'), ord(','), ord(';'),
                     ord(':'), ord('!'), ord('?'), ord('/'), ord('.'),
                     ord('"'), ord('('), ord(')'), ord('['), ord(']'),
                     ord('{'), ord('}'), ord('@'), ord('$'), ord('*'),
                     ord('\\'), ord('&'), ord('#'), ord('%'), ord('+'),
                     ord("'"),
                     0x055C
                   ],
    '[:upper:]' => [ ord("A"), ord("B"), ord("C"), ord("D"), ord("E"),
                     ord("F"), ord("G"), ord("H"), ord("I"), ord("J"),
                     ord("K"), ord("L"), ord("M"), ord("N"), ord("O"),
                     ord("P"), ord("Q"), ord("R"), ord("S"), ord("T"),
                     ord("U"), ord("V"), ord("W"), ord("X"), ord("Y"),
                     ord("Z"),
                     0x0126
                   ],
    '[:xdigit:]' => [ ord("0"), ord("1"), ord("2"), ord("3"), ord("4"),
                      ord("5"), ord("6"), ord("7"), ord("8"), ord("9"),
                      ord("A"), ord("B"), ord("C"), ord("D"), ord("E"),
                      ord("F"), ord("a"), ord("b"), ord("c"), ord("d"),
                      ord("e"), ord("f"),
                      0xFF15,
                    ],
);

if ($ENV{PERL_DEBUG_FULL_TEST}) {
    push @{$testcases{'[:cntrl:]'}}, utf8::unicode_to_native($_)
                                               for (0x00 .. 0x1F, 0x7F .. 0x9F);
    push @{$testcases{'[:blank:]'}}, utf8::unicode_to_native(0xA0);
    push @{$testcases{'[:punct:]'}}, utf8::unicode_to_native(0xA1);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native($_)
                                                            for (0xA2 .. 0xA6);
    push @{$testcases{'[:punct:]'}}, utf8::unicode_to_native(0xA7);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native(0xA8);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native(0xA9);
    push @{$testcases{'[:lower:]'}}, utf8::unicode_to_native(0xAA);
    push @{$testcases{'[:punct:]'}}, utf8::unicode_to_native(0xAB);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native($_)
                                                            for (0xAC .. 0xB4);
    push @{$testcases{'[:lower:]'}}, utf8::unicode_to_native(0xB5);
    push @{$testcases{'[:punct:]'}}, utf8::unicode_to_native(0xB6);
    push @{$testcases{'[:punct:]'}}, utf8::unicode_to_native(0xB7);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native(0xB8);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native(0xB9);
    push @{$testcases{'[:lower:]'}}, utf8::unicode_to_native(0xBA);
    push @{$testcases{'[:punct:]'}}, utf8::unicode_to_native(0xBB);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native(0xBC);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native(0xBD);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native(0xBE);
    push @{$testcases{'[:punct:]'}}, utf8::unicode_to_native(0xBF);
    push @{$testcases{'[:upper:]'}}, utf8::unicode_to_native($_)
                                                            for (0xC0 .. 0xD6);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native(0xD7);
    push @{$testcases{'[:upper:]'}}, utf8::unicode_to_native($_)
                                                            for (0xD8 .. 0xDE);
    push @{$testcases{'[:lower:]'}}, utf8::unicode_to_native($_)
                                                            for (0xDF .. 0xF6);
    push @{$testcases{'[:graph:]'}}, utf8::unicode_to_native(0xF7);
    push @{$testcases{'[:lower:]'}}, utf8::unicode_to_native($_)
                                                            for (0xF8 .. 0xF8);

    push @{$testcases{'[:alpha:]'}}, @{$testcases{'[:lower:]'}},
                                 @{$testcases{'[:upper:]'}};
    push @{$testcases{'[:alnum:]'}}, @{$testcases{'[:alpha:]'}},
                                 @{$testcases{'\d'}};
    push @{$testcases{'\w'}}, @{$testcases{'[:alnum:]'}}, ord("_");
    push @{$testcases{'[:print:]'}}, @{$testcases{'[:graph:]'}},
                                ord(" "),
                                utf8::unicode_to_native(0xA0);
}

@{$testcases{'[:digit:]'}} = @{$testcases{'\d'}};
@{$testcases{'[:space:]'}} = @{$testcases{'\s'}};
@{$testcases{'[:word:]'}}  = @{$testcases{'\w'}};

#use Data::Dumper;
#$Data::Dumper::Sortkeys = 1;
#print STDERR Dumper \%testcases;

my $utf8_locale;

my @charsets = qw(a d u aa);
my $locales_ok = locales_enabled([ 'LC_CTYPE', 'LC_ALL' ]);
if (! is_miniperl() && $locales_ok) {
    require POSIX;
    my $current_locale = POSIX::setlocale( &POSIX::LC_ALL, "C") // "";
    if ($current_locale eq 'C') {

        # test for d_setlocale is repeated here because this one is compile
        # time, and the one above is run time
        use if $Config{d_setlocale}, 'locale';

        # Some implementations don't have the 128-255 range characters all
        # mean nothing under the C locale (an example being VMS).  This is
        # legal, but since we don't know what the right answers should be,
        # skip the locale tests in that situation.
        for my $i (128 .. 255) {
            goto skip_adding_C_locale
                              if chr(utf8::unicode_to_native($i)) =~ /[[:print:]]/;
        }
        push @charsets, 'l';

    skip_adding_C_locale:

        # Use a pseudo-modifier 'L' to indicate to use /l with a UTF-8 locale
        $utf8_locale = find_utf8_ctype_locale();
        push @charsets, 'L' if defined $utf8_locale;
    }
}

# For each possible character set...
foreach my $charset (@charsets) {
    my $locale;
    my $charset_mod = lc $charset;
    my $charset_display;
    if ($charset_mod eq 'l') {
        $locale = POSIX::setlocale(&POSIX::LC_ALL, ($charset eq 'l')
                                            ? "C"
                                            : $utf8_locale
                           );
        die "Couldn't change to locale " . (($charset eq 'l') ? "C" : $utf8_locale) unless $locale;
        $charset_display = $charset_mod . " ($locale)";
    }
    else {
        $charset_display = $charset_mod;
    }

    # And in utf8 or not
    foreach my $upgrade ("", 'utf8::upgrade($a); ') {

        # reverse gets the, \w, \s, \d first.
        for my $class (reverse sort keys %testcases) {

            # The complement of \w is \W; of [:posix:] is [:^posix:]
            my $complement = $class;
            if ($complement !~ s/ ( \[: ) /$1^/x) {
                $complement = uc($class);
            }

            # For each test case
            foreach my $ord (@{$testcases{$class}}) {
                my $char = chr($ord);
                $char = ($char eq '$') ? '\$' : display($char);

                # > 255 already implies upgraded.  Skip the ones that don't
                # have an explicit upgrade.  This shows more clearly in the
                # output which tests are in utf8, or not.
                next if $ord > 255 && ! $upgrade;

                my $reason = "";    # Explanation output with each test
                my $neg_reason = "";
                my $match = 1;      # Calculated whether test regex should
                                    # match or not

                # Everything always matches in ASCII, or under /u, or under /l
                # with a UTF-8 locale
                if (utf8::native_to_unicode($ord) < 128
                    || $charset eq 'u'
                    || $charset eq 'L')
                {
                    $reason = "\"$char\" is a $class under /$charset_display";
                    $neg_reason = "\"$char\" is not a $complement under /$charset_display";
                }
                elsif ($charset eq "a" || $charset eq "aa") {
                    $match = 0;
                    $reason = "\"$char\" is non-ASCII, which can't be a $class under /$charset_display";
                    $neg_reason = "\"$char\" is non-ASCII, which is a $complement under /$charset_display";
                }
                elsif ($ord > 255) {
                    $reason = "\"$char\" is a $class under /$charset_display";
                    $neg_reason = "\"$char\" is not a $complement under /$charset_display";
                }
                elsif ($charset eq 'l') {

                    # We are using the C locale, which is essentially ASCII,
                    # but under utf8, the above-latin1 chars are treated as
                    # Unicode)
                    $reason = "\"$char\" is not a $class in the C locale under /$charset_mod";
                    $neg_reason = "\"$char\" is a $complement in the C locale under /$charset_mod";
                    $match = 0;
                }
                elsif ($upgrade) {
                    $reason = "\"$char\" is a $class in utf8 under /$charset_display";
                    $neg_reason = "\"$char\" is not a $complement in utf8 under /$charset_display";
                }
                else {
                    $reason = "\"$char\" is above-ASCII latin1, which requires utf8 to be a $class under /$charset_display";
                    $neg_reason = "\"$char\" is above-ASCII latin1, which is a $complement under /$charset_display (unless in utf8)";
                    $match = 0;
                }
                $reason = "; $reason" if $reason;
                $neg_reason = "; $neg_reason" if $neg_reason;

                my $op;
                my $neg_op;
                if ($match) {
                    $op = '=~';
                    $neg_op = '!~';
                }
                else {
                    $op = '!~';
                    $neg_op = '=~';
                }

                # In [...] or not
                foreach my $bracketed (0, 1) {
                    my $lb = "";
                    my $rb = "";
                    if ($bracketed) {

                        # Adds an extra char to the character class to make sure
                        # that the class doesn't get optimized away.  (Make
                        # sure to not use the character being tested.)
                        my $extra = ($char eq "_") ? ":" : "_";
                        $lb = ($bracketed) ? "[$extra" : "";
                        $rb = ($bracketed) ? ']' : "";
                    }
                    else {  # [:posix:] must be inside outer [ ]
                        next if $class =~ /\[/;
                    }

                    my $length = 10;    # For regexec.c regrepeat() cases by
                                        # matching more than one item
                    # Test both class and its complement, and with one or more
                    # than one item to match.
                    foreach my $eval (
                        qq[my \$a = "$char"; $upgrade\$a $op qr/ (?$charset_mod: $lb$class$rb ) /x],
                        qq[my \$a = "$char" x $length; $upgrade\$a $op qr/ (?$charset_mod: $lb$class$rb\{$length} ) /x],
                    ) {
                        ok (eval $eval, $eval . $reason);
                    }
                    foreach my $eval (
                        qq[my \$a = "$char"; $upgrade\$a $neg_op qr/ (?$charset_mod: $lb$complement$rb ) /x],
                        qq[my \$a = "$char" x $length; $upgrade\$a $neg_op qr/ (?$charset_mod: $lb$complement$rb\{$length} ) /x],
                    ) {
                        ok (eval $eval, $eval . $neg_reason);
                    }
                }

                next if $class ne '\w';

                # Test \b, \B at beginning and end of string
                foreach my $eval (
                    qq[my \$a = "$char"; $upgrade\$a $op qr/ (?$charset_mod: ^ \\b . ) /x],
                    qq[my \$a = "$char"; $upgrade\$a $op qr/ (?$charset_mod: . \\b \$) /x],
                ) {
                    ok (eval $eval, $eval . $reason);
                }
                foreach my $eval (
                    qq[my \$a = "$char"; $upgrade\$a $neg_op qr/(?$charset_mod: ^ \\B . ) /x],
                    qq[my \$a = "$char"; $upgrade\$a $neg_op qr/(?$charset_mod: . \\B \$ ) /x],
                ) {
                    ok (eval $eval, $eval . $neg_reason);
                }

                # Test \b, \B adjacent to a non-word char, both before it and
                # after.  We test with ASCII, Latin1 and Unicode non-word chars
                foreach my $space_ord (@{$testcases{'\s'}}) {

                    # This is an anomalous character, so skip.
                    next if $space_ord == ord("\n");

                    # Useless to try to test non-utf8 when the ord itself
                    # forces utf8
                    next if $space_ord > 255 && ! $upgrade;

                    my $space = display(chr $space_ord);

                    foreach my $eval (
                        qq[my \$a = "$space$char"; $upgrade\$a $op qr/ (?$charset_mod: . \\b . ) /x],
                        qq[my \$a = "$char$space"; $upgrade\$a $op qr/ (?$charset_mod: . \\b . ) /x],
                    ) {
                        ok (eval $eval, $eval . $reason . "; \"$space\" is not a \\w");
                    }
                    foreach my $eval (
                        qq[my \$a = "$space$char"; $upgrade\$a $neg_op qr/ (?$charset_mod: . \\B . ) /x],
                        qq[my \$a = "$char$space"; $upgrade\$a $neg_op qr/ (?$charset_mod: . \\B . ) /x],
                    ) {
                        ok (eval $eval, $eval . $neg_reason . "; \"$space\" is not a \\w");
                    }
                }

                # Test \b, \B in the middle of two nominally word chars, but
                # one or both may be considered non-word depending on range
                # and charset.
                foreach my $other_ord (@{$testcases{'\w'}}) {
                    next if $other_ord > 255 && ! $upgrade;
                    my $other = display(chr $other_ord);

                    # Determine if the other char is a word char in current
                    # circumstances
                    my $other_is_word = 1;
                    my $other_reason = "\"$other\" is a $class under /$charset_display";
                    my $other_neg_reason = "\"$other\" is not a $complement under /$charset_display";
                    if (utf8::native_to_unicode($other_ord) > 127
                        && $charset ne 'u' && $charset ne 'L'
                        && (($charset eq "a" || $charset eq "aa")
                            || ($other_ord < 256 && ($charset eq 'l' || ! $upgrade))))
                    {
                        $other_is_word = 0;
                        $other_reason = "\"$other\" is not a $class under /$charset_display";
                        $other_neg_reason = "\"$other\" is a $complement under /$charset_display";
                    }
                    my $both_reason = $reason;
                    $both_reason .= "; $other_reason" if $other_ord != $ord;
                    my $both_neg_reason = $neg_reason;
                    $both_neg_reason .= "; $other_neg_reason" if $other_ord != $ord;

                    # If both are the same wordness, then \b will fail; \B
                    # succeed
                    if ($match == $other_is_word) {
                        $op = '!~';
                        $neg_op = '=~';
                    }
                    else {
                        $op = '=~';
                        $neg_op = '!~';
                    }

                    foreach my $eval (
                        qq[my \$a = "$other$char"; $upgrade\$a $op qr/ (?$charset_mod: $other \\b $char ) /x],
                        qq[my \$a = "$char$other"; $upgrade\$a $op qr/ (?$charset_mod: $char \\b $other ) /x],
                    ) {
                        ok (eval $eval, $eval . $both_reason);
                    }
                    foreach my $eval (
                        qq[my \$a = "$other$char"; $upgrade\$a $neg_op qr/ (?$charset_mod: $other \\B $char ) /x],
                        qq[my \$a = "$char$other"; $upgrade\$a $neg_op qr/ (?$charset_mod: $char \\B $other ) /x],
                    ) {
                        ok (eval $eval, $eval . $both_neg_reason);
                    }

                    next if $other_ord == $ord;

                    # These start with the \b or \B.  They are included, based
                    # on source code analysis, to force the testing of the FBC
                    # (find_by_class) portions of regexec.c.
                    foreach my $eval (
                        qq[my \$a = "$other$char"; $upgrade\$a $op qr/ (?$charset_mod: \\b $char ) /x],
                        qq[my \$a = "$char$other"; $upgrade\$a $op qr/ (?$charset_mod: \\b $other ) /x],
                    ) {
                        ok (eval $eval, $eval . $both_reason);
                    }
                    foreach my $eval (
                        qq[my \$a = "$other$char"; $upgrade\$a $neg_op qr/ (?$charset_mod: \\B $char ) /x],
                        qq[my \$a = "$char$other"; $upgrade\$a $neg_op qr/ (?$charset_mod: \\B $other ) /x],
                    ) {
                        ok (eval $eval, $eval . $both_neg_reason);
                    }
                }
            } # End of each test case in a class
        } # End of \w, \s, ...
    } # End of utf8 upgraded or not
}

{
    # GH #25314.  The literal preceding the name also needs Unicode folding.
    my $lower = chr utf8::unicode_to_native(0xe9);
    my $upper = chr utf8::unicode_to_native(0xc9);
    my $pattern = $lower . '\N{U+41.42}*';
    my $bare = $lower . '\N*';
    ok($upper !~ /$bare/id, 'bare \N leaves /d in effect');

    ok($upper =~ /$pattern/id, 'named sequence selects Unicode folding');

    my $required = "x$lower" . '\N{U+41.42}';
    ok("X${upper}ab" =~ /$required/id, 'fold the whole literal and the sequence');

    my $named = $lower . '\N{KEYCAP DIGIT ONE}*';
    ok($upper =~ /$named/id, 'a sequence given by name also selects Unicode folding');

    utf8::upgrade($upper);
    ok($upper =~ /$pattern/id, 'same match on an upgraded subject');
}

{
    # A later property forces Unicode rules even for an earlier /d escape.
    my $word = chr utf8::unicode_to_native(0xe9);
    my $space = chr utf8::unicode_to_native(0xa0);
    ok($word =~ /^\W$/d, 'byte e acute is not a word character under /d');
    ok($word =~ /^\w\p{L}?$/d, 'a later property makes \w use Unicode rules');
    ok($word !~ /^\W\p{L}?$/d, 'a later property makes \W use Unicode rules');
    ok($space =~ /^\S$/d, 'byte no-break space is not whitespace under /d');
    ok($space =~ /^\s\p{L}?$/d, 'a later property makes \s use Unicode rules');
    ok($space !~ /^\S\p{L}?$/d, 'a later property makes \S use Unicode rules');

    my $two = chr utf8::unicode_to_native(0xb2);
    ok($two !~ /^\d\p{L}?$/d, 'superscript two is not a decimal digit');
    ok($two =~ /^\D\p{L}?$/d, 'superscript two still matches \D');
}

{
    # A property under /d or a wide code point anywhere switches every /d
    # part. The arm with the construct never matches, so the result shows
    # which rules the other arm uses.
    my $word = chr utf8::unicode_to_native(0xe9);
    my $upper = chr utf8::unicode_to_native(0xc9);

    my @asks = (
        '\p{L}', '\P{L}', '\pL', '[\p{L}]', '[^\p{L}]',
        '\N{U+41}', '[\N{U+41}]', '\N{U+41.42}', '\N{PERL_EMPTY_STRING}', '\p{IsWord}',
        '\b{gcb}', '\B{gcb}', '\b{wb}',
        '(?[ \p{L} ])', '(?[ \p{L} & [z] ])',
        '(*sr:a)', '(*asr:a)',
    );
    my @wide = ('\N{U+100}', '\x{100}', '\o{400}', '[\x{100}]', '[^\x{100}]',
                '[a\x{100}]', '[a-\x{100}]');
    my @depends = ('%s', '(?:%s)', '(?i:%s)', '(?d:%s)', '(?^:%s)', '(?a:(?d:%s))');
    my @other = (
        '(?a:%s)', '(?aa:%s)', '(?u:%s)', '(?l:%s)', '(?^a:%s)', '(?^u:%s)',

        # Nested groups, and modifiers that last to the end of the group
        '(?a:(?u:%s))', '(?u:(?a:%s))', '(?a:(?i:%s))',
        '(?a)%s', '(?:(?a)%s)', '((?u:%s))',

        # Lookaround
        '(?=(?a:%s))', '(?!(?a:%s))', '(?<=(?a:%s))', '(?a:(?=%s))',
    );

    my %wide    = map { $_ => 1 } @wide;
    my %depends = map { $_ => 1 } @depends;
    for my $asks (@asks, @wide) {
        for my $group (@depends, @other) {
            my $promotes = $wide{$asks} || $depends{$group} || 0;
            my $construct = sprintf $group, $asks;

            # Some warn that they use /u rather than /a
            no warnings 'regexp';
            my $after = qr/^\w$|(?!)$construct/;
            my $before = qr/(?:(?!)$construct)|^\w$/;

            is(0 + ($word =~ $after), $promotes, "\\w before $construct");
            is(0 + ($word =~ $before), $promotes, "\\w after $construct");
            my $wrapper = $promotes ? '(?^u:' : '(?^:';
            is(substr("$after", 0, length $wrapper), $wrapper, "text of $after");
        }
    }

    # The same for everything else that differs between /d and /u
    for my $group ('(?a:\p{L})', '(?u:\p{L})', '(?l:\p{L})') {
        like($word, qr/^\W$|(?!)$group/, "\\W before $group");
        unlike($word, qr/^[\w]$|(?!)$group/, "[\\w] before $group");
        unlike($word, qr/^[[:alpha:]]$|(?!)$group/, "[[:alpha:]] before $group");
        unlike($word, qr/^\b.|(?!)$group/, "\\b before $group");
        unlike($word, qr/^$upper$|(?!)$group/i, "/i before $group");
        unlike("$word$upper", qr/^(.)(?i:\1)$|(?!)$group/, "/i backref before $group");
    }

    # An optional construct that is tried
    unlike($word, qr/^\w(?u:\p{L})?$/, 'optional property in (?u:...)');
    unlike($word, qr/^\w(?^u:\p{L})?$/, 'optional property in (?^u:...)');
    unlike($word, qr/^\w(?:x(?a:\xE9))?$/, 'a Latin-1 escape under /a');
    unlike($word, qr/^(?a:\w)\x{100}?$/, 'a wide escape leaves /a alone');
    unlike($word, qr/^(?a:\w)\p{L}?$/, 'a property leaves /a alone');
}

{
    # A group with rules of its own keeps them
    my $word = chr utf8::unicode_to_native(0xe9);

    unlike($word, qr/^(?a:\w)$|(?!)(?u:\p{L})/, '(?a:\w) before a property in (?u:...)');
    unlike($word, qr/^(?a:\w|(?!)\p{L})$/, '(?a:\w) in the same group as a property');
    unlike($word, qr/^(?aa:\w|(?!)\p{L})$/, '(?aa:\w) in the same group as a property');
    unlike($word, qr/^(?a:(?d:\w)|(?!)\p{L})$/, '(?d:\w) within (?a:...) stays /d');

    # A group on its own asks for nothing
    for my $group ('(?u:x)', '(?u:\w)', "(?u:$word)", "(?iu:$word)", '(?a:x)',
                   '(?a:\w)', '(?^u:[[:alpha:]])', '(?l:x)')
    {
        my $re = qr/^\w$|(?!)$group/;
        unlike($word, $re, "$group doesn't ask for Unicode rules");
        like("$re", qr/^\(\?\^:/, "... and the pattern's text says so");
    }
}

{
    # The rules asked for only replace /d, so nothing changes in a pattern with
    # no part under /d.
    my $word = chr utf8::unicode_to_native(0xe9);

    for my $group ('\p{L}', '(?a:\p{L})', '(?u:\p{L})', '(?d:\p{L})') {
        my %re = (
            a  => qr/^\w$|(?!)$group/a,
            aa => qr/^\w$|(?!)$group/aa,
            u  => qr/^\w$|(?!)$group/u,
            l  => qr/^\w$|(?!)$group/l,
        );
        unlike($word, $re{a}, "/a stays in effect with $group");
        unlike($word, $re{aa}, "/aa stays in effect with $group");
        like($word, $re{u}, "/u stays in effect with $group");
        like("$re{$_}", qr/^\(\?\^$_:/, "the text of a /$_ pattern with $group")
            for sort keys %re;

        {
            use re '/a';
            unlike($word, qr/^\w$|(?!)$group/, "use re '/a' with $group");
        }
        {
            use re '/aa';
            unlike($word, qr/^\w$|(?!)$group/, "use re '/aa' with $group");
        }
        {
            use feature 'unicode_strings';
            like($word, qr/^\w$|(?!)$group/, "unicode_strings with $group");
        }
        SKIP: {
            skip('no locales', 1) unless $Config{d_setlocale};
            use locale;
            my $re = qr/^\w$|(?!)$group/;
            like("$re", qr/^\(\?\^l:/, "use locale with $group");
        }

        my $utf8 = "^\\w\$|(?!)$group";
        utf8::upgrade($utf8);
        like($word, qr/$utf8/, "UTF-8 pattern with $group");
    }

}

{
    # A (?[ ]) is itself always under Unicode rules, but it asks for them for
    # the rest of a /d pattern only if something in it does.
    my $word = chr utf8::unicode_to_native(0xe9);
    my $wide = $word;
    utf8::upgrade($wide);

    # A set that is interpolated has the modifiers of its qr// around it
    my $plain = qr/(?[ \w ])/;
    my $property = qr/(?[ \p{L} ])/;

    my @groups = ('%s', '(?:%s)', '(?i:%s)', '(?d:%s)', '(?^:%s)', '(?a:%s)',
                  '(?aa:%s)', '(?u:%s)', '(?l:%s)', '(?a:(?d:%s))');

    for my $case (
        # Whether it asks, and the set
        [0, '(?[ [a] ])'],
        [0, '(?[ \w ])'],
        [0, '(?[ \d ])'],
        [0, '(?[ ! \w ])'],
        [0, "(?[ [$word] ])"],
        [0, '(?[ [:alpha:] ])'],
        [0, '(?[ [[:alpha:]] - [:lower:] ])'],
        [0, '(?[ ( \w + ( [a] & \d ) ) ])'],
        [0, "$plain"],
        [0, "(?[ $plain ])"],
        [0, "(?[ [a] + $plain ])"],
        [1, '(?[ \p{L} ])'],
        [1, '(?[ \PL ])'],
        [1, '(?[ [\p{L}] ])'],
        [1, '(?[ \N{U+E9} ])'],
        [1, '(?[ [\N{U+41}] ])'],
        [1, '(?[ [\x{100}] ])'],
        [1, '(?[ [^\x{100}] ])'],
        [1, '(?[ [\x{FE}-\x{100}] ])'],
        [1, '(?[ ( \w + ( [a] & \p{L} ) ) ])'],

        # It counts even if it makes no difference to the result
        [1, '(?[ [a] - [\x{100}] ])'],
        [0, "$property"],
        [0, "(?[ $property ])"],
        [0, "(?[ [a] + $property ])"],
    ) {
        my ($asks, $set) = @$case;
        my $show = $set =~ s/([^ -~])/sprintf '\\x{%X}', ord $1/ger;
        for my $group (@groups) {
            my $construct = sprintf $group, $set;
            my $wide_cp = $set =~ /x\{100/;
            my $under_d = $group !~ /\(\?[alu]/ || $group eq '(?a:(?d:%s))';
            my $explicit_d = $group =~ /\(\?(?:d|\^):/;
            my $switch = $asks && ($wide_cp || $under_d) ? 1 : 0;
            my $switch_a = $asks && ($wide_cp || $explicit_d) ? 1 : 0;
            my $name = sprintf "$group %s", $show, $switch ? 'asks' : 'does not ask';
            is(0 + ($word =~ /^\w$|(?!)$construct/), $switch, "$name, after \\w");
            is(0 + ($word =~ /(?!)$construct|^\w$/), $switch, "$name, before \\w");
            is(0 + ($word =~ /^(?d:\w)$|(?!)$construct/a), $switch_a,
               "$name, after (?d:\\w) under /a");
            like($wide, qr/^\w$|(?!)$construct/, "$name, UTF-8 target");
        }

        my $re = qr/$set/;
        is("$re", $asks ? "(?^u:$set)" : "(?^:$set)", "text of qr/$show/");
        is((re::regexp_pattern($re))[1], $asks ? "u" : "", "modifiers of qr/$show/");

        use bytes;
        is(0 + ($word =~ /^\w$|(?!)$set/), $asks, "$show under use bytes")
            unless $set =~ /x\{100/;    # an error there
    }

    # What the set matches is the same as ever, wherever it is
    like($word, qr/^(?[ \w ])$/, '\w in a set has Unicode rules');
    like($word, qr/^(?[ [:alpha:] ])$/, '[:alpha:] in a set has Unicode rules');
    unlike($word, qr/^(?[ ! \w ])$/, '! \w in a set has Unicode rules');
    unlike($word, qr/^(?a:(?[ \w ]))$/, '\w in a set under /a');
    like($word, qr/^$plain$/, 'interpolated set');
    like($word, qr/^(?[ $plain & [:alpha:] ])$/, 'set interpolated in a set');
    like(chr utf8::unicode_to_native(0xc9), qr/^(?[ [$word] ])$/i, 'set under /i');
    like($word, qr/^(?[ \w ])\W?$/, 'set before \W');
    like("$word$word", qr/^\W(?[ \w ])$/, 'set after \W');
    like("$word$word$word", qr/^\W(?[ \w ])\W$/, 'set between two \W');
    unlike("$word$word", qr/^\w(?[ \w ])$/, 'set after \w');
    unlike("$word$word", qr/^(?[ \w ])\w$/, 'set before \w');
    unlike($word, qr/^\w$plain?$/, 'interpolated set after \w');
    unlike($word, qr/^\w$property?$/, 'interpolated set with a property after \w');

    # Under /i the [k] has the KELVIN SIGN too, which is not written here, and
    # is all that is left in the set.
    my $kelvin = qr/^(?:\w|(?[ [k] - [:ascii:] ]))$/i;
    like("\x{212a}", $kelvin, 'set that comes to one code point above 255');
    unlike($word, $kelvin, '... which does not ask for Unicode rules');
    unlike("k", qr/^(?[ [k] - [:ascii:] ])$/i, '... and has only that one');
    like("$kelvin", qr/^\(\?\^i:/, '... and the text of the pattern');
}

{
    # A part under /d in a pattern compiled under other rules switches too.
    my $word = chr utf8::unicode_to_native(0xe9);

    for my $asks ('\p{L}', '\N{U+41}', '\x{100}', '[\x{100}]', '[^\x{100}]',
                  '[a\x{100}]', '\b{gcb}', '(?[ \p{L} ])', '(*sr:a)',
                  '(?a:\p{L})', '(?u:\p{L})', '(?d:\p{L})')
    {
        for my $part ('(?d:\w)', '(?^:\w)', '(?a:(?d:\w))', '(?u:(?:(?d:\w)))',
                      '(?d:(?i:\w))', '(?:(?d)\w)')
        {
            no warnings 'regexp';   # "Using /u for '\b{gcb}' instead of /a"
            my $after = "^$part\$|(?!)$asks";
            my $before = "(?!)$asks|^$part\$";
            for my $pattern ($after, $before) {
                my $switch = $asks =~ /x\{100|\(\?d:/ ? 1 : 0;
                is(0 + ($word =~ qr/$pattern/a), $switch, "/$pattern/a");
                is(0 + ($word =~ qr/$pattern/aa), $switch, "/$pattern/aa");
                is(0 + ($word =~ qr/$pattern/u), $switch, "/$pattern/u");
                is(0 + ($word =~ qr/$pattern/l), $switch, "/$pattern/l");
                use re '/a';
                is(0 + ($word =~ qr/$pattern/), $switch, "/$pattern/ under use re '/a'");
            }
        }
    }

    like($word, qr/^(?d:\w|(?!)\p{L})$/a, 'property within the part');
    like("$word$word", qr/^(?d:\w)(?d:\w)$|(?!)(?d:\p{L})/a, 'every such part switches');
    unlike("$word$word", qr/^(?d:\w)\w$|(?!)\p{L}/a, '... and the /a around it does not');
    unlike($word, qr/^(?d:\w)$/a, 'no construct that asks');
    unlike($word, qr/^(?d:\w)$|(?!)(?u:x)/a, '(?u:x) does not ask');
    unlike($word, qr/^(?d:\w)$|(?!)\w/u, '/u on the pattern does not ask');

    my $re = qr/^(?d:\w)$|(?!)\p{L}/a;
    like("$re", qr/^\(\?\^a:/, 'the text keeps the modifier of the pattern');
}

{
    # Interpolating a qr// puts its modifiers in a group. A property
    # inside its /u or /a wrapper does not switch the outer pattern.
    my $word = chr utf8::unicode_to_native(0xe9);

    my %qr = (
        'plain'           => qr/\p{L}/,
        '/a'              => qr/\p{L}/a,
        '/u'              => qr/\p{L}/u,
        'unicode_strings' => do { use feature 'unicode_strings'; qr/\p{L}/ },
    );
    for my $kind (sort keys %qr) {
        my $qr = $qr{$kind};
        unlike($word, qr/^\w$qr?$/, "$kind qr// with a property after \\w");
        unlike($word, qr/^(?:$qr){0}\w$/, "$kind qr// with a property before \\w");
    }

    my $x = do { use feature 'unicode_strings'; qr/x/ };
    unlike($word, qr/^\w$x?$/, "a /u qr// without such a construct doesn't count");
    my $high = qr/\x{100}/;
    like($word, qr/^\w$high?$/, 'a wide escape in an interpolated qr//');
    {
        use utf8;
        like($word, qr/^\w(?:x(?a:Ā))?$/, 'a wide literal in an ASCII scope');
        like($word, qr/^\w(?#Ā)$/, 'a wide character in a comment');
    }
}

{
    # Under 'use bytes' too, the charset at the escape matters.
    my $word = chr utf8::unicode_to_native(0xe9);
    use bytes;
    unlike($word, qr/^\w$|(?!)(?a:\p{L})/, 'property in (?a:...) under use bytes');
    unlike($word, qr/^\w$|(?!)(?u:\N{U+41})/, '\N{} in (?u:...) under use bytes');
}

{
    # The text of a qr// has the rules that its pattern was compiled under, so
    # that it means the same in another pattern.
    my $word = chr utf8::unicode_to_native(0xe9);
    my $wide = "$word";
    utf8::upgrade($wide);

    my %scoped = map { $_ => 1 }
        '(?a:\p{L})', '(?u:\p{L})', '(?a:\p{L})|\w', '\w|(?a:\p{L})';
    for my $source ('\p{L}', '\pL', '[\p{L}]', '\N{U+41}', '[a\x{100}]',
                    '[^\x{100}]', '\x{100}', '\b{gcb}', '(?[ \p{L} ])', '(*sr:a)',
                    (sort keys %scoped),

                    # Whether something that differs under /d comes before the
                    # construct, after it, or both
                    '\w|\p{L}', '\p{L}|\w',
                    '(?a:\p{L})|\w|\p{L}', '(?a:\p{Lu})\b|[^\w]|(*sr:\w)')
    {
        no warnings 'regexp';   # "Using /u for '\b{gcb}' instead of /a"
        my $re = qr/$source/;
        my $u = $scoped{$source} ? '' : 'u';
        is("$re", "(?^${u}:$source)", "text of qr/$source/");
        is((re::regexp_pattern($re))[1], $u, "modifiers of qr/$source/");
        is(qr/$source/ix, "(?^${u}ix:$source)", "text of qr/$source/ix");
        is(qr/$source/a, "(?^a:$source)", "text of qr/$source/a");

        my $again = eval "qr/$re/";
        for my $subject ($word, $wide, 'a', 'A', ' ', '') {
            my $got = $subject =~ $again ? "$-[0]-$+[0]" : 'no match';
            my $want = $subject =~ $re ? "$-[0]-$+[0]" : 'no match';
            is($got, $want, "$re matches as its text does");
        }
    }

    is(qr/$_/, "(?^:$_)", "text of qr/$_/")
        for '\w', $word, '(?u:\w)', '(?a:x)', '[^a]', '\X';
}

{
    # A pattern that (??{ }) returns as a string is compiled under the rules in
    # force where the block is.  Under /d those depend on the whole pattern.
    my $word = chr utf8::unicode_to_native(0xe9);
    my $string = '\w';

    for my $asks ('\p{L}', '(?a:(?d:\p{L}))', '[^\x{100}]', '\N{U+41}') {
        use re 'eval';
        like($word, qr/^(??{ $string })$|(?!)$asks/, "$asks after a returned string");
        like($word, qr/(?!)$asks|^(??{ $string })$/, "$asks before a returned string");
        like($word, qr/^(?d:(??{ $string }))$|(?!)(?d:$asks)/a,
             "$asks after a returned string in (?d:...) under /a");
        unlike($word, qr/^(?a:(??{ $string }))$|(?!)$asks/,
               "$asks after a returned string in (?a:...)");
        unlike($word, qr/(?!)$asks|^(?a:(??{ $string }))$/,
               "$asks before a returned string in (?a:...)");
    }
    unlike($word, qr/^(??{ $string })$/, 'nothing asks for Unicode rules');

    # A returned qr// has rules of its own.
    my $byte_rules = qr/\w/;
    my $unicode_rules = qr/\w/u;
    unlike($word, qr/^(??{ $byte_rules })$|(?!)\p{L}/, 'returned /d qr// before \p{}');
    unlike($word, qr/(?!)\p{L}|^(??{ $byte_rules })$/, 'returned /d qr// after \p{}');
    like($word, qr/^(??{ $unicode_rules })$/, 'returned /u qr//');

    # What the returned pattern contains does not count for the one around it.
    my $property = '\p{L}';
    unlike("$word$word", qr/^\w(??{ $property })$/, 'returned property after \w');
    unlike("$word$word", qr/^(??{ $property })\w$/, 'returned property before \w');
    like($word, qr/^(??{ $property })$/, 'the returned property itself matches');
}

{
    # Each of these differs between /d and /u, so finding a construct that
    # asks for Unicode rules after it has to change what was already parsed.
    my $lower = chr utf8::unicode_to_native(0xe9);
    my $upper = chr utf8::unicode_to_native(0xc9);
    my $sharp_s = chr utf8::unicode_to_native(0xdf);

    for my $asks ('\p{L}', '(?a:(?d:\p{L}))', '(?u:(?d:\N{U+41}))', '[^\x{100}]') {

        # Backreferences by name, in each spelling
        for my $ref ('\k<x>', '\k{x}', "\\k'x'", '\g{x}', '(?P=x)', '\1') {
            like("$lower$upper", qr/^(?<x>.)$ref$|(?!)$asks/i,
                 "$ref before $asks");
            like("$lower$upper", qr/(?!)$asks|^(?<x>.)$ref$/i,
                 "$ref after $asks");
            like("$lower$upper", qr/^(?<x>.)(?d:$ref)$|(?!)(?d:$asks)/ia,
                 "(?d:$ref) before $asks under /a");
        }

        # An 's' at the edge of a literal, which can be joined to another
        for my $ss ('ss', 's(?:)s', 'S(?:)s', '[s]s', 's[s]', '[sS]s',
                    '[s][s]', '(?:s)s')
        {
            like_yn($simple_i, $sharp_s, qr/^$ss$|(?!)$asks/i, "$ss before $asks");
            like_yn($simple_i, $sharp_s, qr/(?!)$asks|^$ss$/i, "$ss after $asks");
        }
    }

    # Without such a construct they stay under /d
    unlike("$lower$upper", qr/^(?<x>.)\k<x>$/i, '\k<x> under /di');
    unlike($sharp_s, qr/^s(?:)s$/i, 's(?:)s under /di');
    unlike($sharp_s, qr/^[s]s$/i, '[s]s under /di');
}

{
    # A literal whose fold is not one byte, before and after a construct that
    # asks for Unicode rules
    my $sharp_s = chr utf8::unicode_to_native(0xdf);
    my $micro = chr utf8::unicode_to_native(0xb5);
    my $y_diaeresis = chr utf8::unicode_to_native(0xff);
    my $a_ring = chr utf8::unicode_to_native(0xe5);

    for my $case (
        ["1ss",               "\\w+$sharp_s", $simple_i],
        ["ss",                "(?:x)?$sharp_s", $simple_i],
        ["ss",                "x?$sharp_s", $simple_i],
        ["1ss",               "\\w{1,2}[$sharp_s]", $simple_i],
        ["$sharp_s$sharp_s",  "s${sharp_s}s", $simple_i],
        ["${sharp_s}s",       "s$sharp_s", $simple_i],
        ["ssss",              "$sharp_s+", $simple_i],
        ["\x{1e9e}",          $sharp_s],
        ["ss",                "(?d:x?$sharp_s)", $simple_i],
        ["\x{3bc}",           "x?$micro"],
        ["\x{39c}s",          "[$micro]s"],
        ["\x{178}",           "x?$y_diaeresis"],
        ["\x{212b}",          "x?$a_ring"],
        ["\x{212a}\x{17f}",   "x?ks"],
        [chr utf8::unicode_to_native(0xc5), "x?$a_ring"],
    ) {
        my ($subject, $literal, $miss) = @$case;
        for my $asks ('\p{L}', '(?a:(?d:\p{L}))') {
            my $name = sprintf "%vX against /%s/i, with %s", $subject,
                               $literal =~ s/([^ -~])/sprintf '\\x{%X}', ord $1/ger,
                               $asks;
            my $before = qr/^$literal$|(?!)$asks/i;
            like_yn($miss, $subject, $before, "$name after it");
            # Interpolation puts the property inside the /u wrapper.
            # An explicit (?d:...) then keeps byte rules unless another
            # construct inside the wrapper asks under /d.
            if ($literal eq "(?d:x?$sharp_s)" && $asks eq '\p{L}') {
                unlike($subject, qr/^$before$/, "$name after it, interpolated");
            }
            else {
                like_yn($miss, $subject, qr/^$before$/, "$name after it, interpolated");
            }
            like_yn($miss, $subject, qr/(?!)$asks|^$literal$/i, "$name before it");
        }
    }

    like_yn($simple_i, "$sharp_s$sharp_s", qr/s${sharp_s}s(?(DEFINE)\p{L})/i,
         'sharp s between other letters, and a (?(DEFINE)...)');
}

{
    # A construct that can't be reached, or need not be, still counts.
    my $word = chr utf8::unicode_to_native(0xe9);

    like($word, qr/^\w$(?:\p{L}){0}/, 'under {0}, after \w');
    like($word, qr/^(?:\p{L}){0}\w$/, 'under {0}, before \w');
    like($word, qr/^\w$(?(DEFINE)\p{L})/, 'in (?(DEFINE)...), after \w');
    unlike($word, qr/(?(DEFINE)(?<l>(?a:\p{L})))^\w$/, 'in (?(DEFINE)...), before \w');
    like($word, qr/^\w$(?(?=x)\p{L})/, 'in the yes branch of a conditional');
    unlike($word, qr/^\w$(?(?!x)|(?a:\p{L}))/, 'in the no branch of a conditional');
    like($word, qr/^(?(?=\p{L})\w|x)$/, 'in the condition itself');

    {
        no warnings 'experimental::uniprop_wildcards';
        like($word, qr{^\w$|(?a:(?!)\p{name=LATIN CAPITAL LETTER A WITH MACRON})},
             'an exact wide name under /a requests Unicode');
        unlike($word, qr{^\w$|(?a:(?!)\p{name=/^LATIN CAPITAL LETTER A WITH MACRON\z/})},
               'a wildcard under /a only computes its wide member');
        like($word, qr{^\w$|(?d:(?!)\p{name=/^LATIN CAPITAL LETTER A WITH MACRON\z/})},
             'a wildcard under /d requests Unicode');
        like($word, qr{^\w$|(?a:(?!)\p{name=KEYCAP DIGIT ONE})},
             'an exact name under /a writes its whole sequence');
        my $keycap = "1\x{fe0f}\x{20e3}";
        my $name = 'name=/^KEYCAP DIGIT ONE\z/';
        for my $written ('\p{name=KEYCAP DIGIT ONE}', '\N{KEYCAP DIGIT ONE}',
                         '\N{U+100.61}', '\x{100}') {
            for my $members ("\\p{$name}$written", "$written\\p{$name}") {
                like($word, qr{^\w$|(?a:(?!)[$members])},
                     "a written wide member in [$members] requests Unicode");
            }
        }
        for my $member ("\\p{$name}", "[\\p{$name}]", "(?[ \\p{$name} ])") {
            my $rx = qr{^\w$|(?a:^$member$)};
            unlike($word, $rx, "a computed sequence in $member leaves /d in force");
            like("$rx", qr/^\(\?\^:/, 'the wrapper retains /d');
            like($keycap, $rx, 'the complete sequence matches');
            unlike('1', qr{^(?a:$member)$}, 'the first character alone does not match');
            like($word, qr{^\w$|(?d:^$member$)}, 'the property under /d requests Unicode');
        }
        for my $member ("\\P{$name}", "[^\\p{$name}]", "(?[ ! \\p{$name} ])") {
            my $rx = qr{^\w$|(?a:(?!)$member)};
            unlike($word, $rx, "excluding a computed sequence in $member leaves /d in force");
            unlike($keycap, qr{^(?a:$member)}, 'the excluded sequence cannot start here');
            like('1', qr{^(?a:$member)$}, 'its first character alone is still in the complement');
        }
        my $dotted = '\p{name=/^LATIN SMALL LETTER I WITH DOT ABOVE AND ACUTE\z/}';
        my @subjects = ("i\x{307}\x{301}", "\x{130}\x{301}", "I\x{307}\x{301}");
        for my $case (['a', '100'], ['ia', $simple_i ? '101' : '111'],
                      ['iia', '111'], ['iaa', '101']) {
            my ($flags, $expected) = @$case;
            my $pattern = "(?$flags:^$dotted\$)";
            my $rx = qr{^\w$|$pattern};
            unlike($word, $rx, "the computed sequence under /$flags leaves /d in force");
            is(join('', map { 0 + ($_ =~ $rx) } @subjects), $expected,
               "the sequence matches under /$flags");
        }
        my $set = qr{^\w$|(?iia:^(?[ $dotted ])$)};
        unlike($word, $set, 'the full-fold letters of a set leave /d in force');
        like($subjects[1], $set, 'two letters in the set can match one folded character');
        my $behind = qr{(?a:(?<=\p{$name})!)};
        like("$keycap!", $behind, 'lookbehind measures the characters of the sequence');
        unlike('1!', $behind, 'lookbehind needs the complete keycap');

    }

    # A user-defined property that isn't defined until the match.  It is a
    # property whatever it turns out to have.
    my $later = qr/^\w$|(?!)(?a:\p{IsDefinedLater})/;
    eval 'sub IsDefinedLater { "61\t62\n" }';
    unlike($word, $later, 'a user-defined property that is defined later');
    like("$later", qr/^\(\?\^:/, '... and the text of the pattern');

    # Under 'use bytes' a character above 0xFF stands for its octets, and
    # these do not ask for Unicode rules, however it is written.
    {
        use bytes;
        for my $wide ('\N{U+101}', '\x{101}',
                      '\p{Name=LATIN SMALL LETTER A WITH MACRON}',
                      '(?a:\p{Name=LATIN SMALL LETTER A WITH MACRON})')
        {
            unlike($word, qr/^\w$|(?!)$wide/, "$wide under use bytes, after \\w");
            unlike($word, qr/(?!)$wide|^\w$/, "$wide under use bytes, before \\w");
        }
        like($word, qr/^\w$|(?!)\p{Name=LATIN SMALL LETTER A}/,
             '\p{Name=...} within Latin-1 under use bytes');
    }
}

{
    # Code in a pattern that is parsed again when it switches to /u
    my $word = chr utf8::unicode_to_native(0xe9);
    my $string = '\w';

    like($word, qr/^(**{ $string })$|(?!)\p{L}/, 'property after (**{ })');
    like($word, qr/(?!)\p{L}|^(**{ $string })$/, 'property before (**{ })');

    my $ran = 0;
    like($word, qr/^\w$(?{ $ran++ })|(?!)\p{L}/, 'code block before a property');
    is($ran, 1, '... runs once');

    # The BEGIN block runs each time that the code is compiled.
    our $compiled = 0;
    my $literal = eval q[
        qr/^\w$(?{ BEGIN { $compiled++ } $ran++ })|(?!)\p{L}/
    ];
    like($word, $literal, 'code block in a literal pattern');
    is($compiled, 1, '... is compiled once');
    is($ran, 2, '... and runs once');

    # The returned string is compiled anew where other modifiers apply, even
    # if the same scalar was compiled just before.
    for my $case (['(?a:', '(?d:'], ['(?d:', '(?a:']) {
        my ($first, $second) = @$case;
        use re 'eval';
        my $block = '(??{ $string }))';
        my $re = qr/^(?:$first$block-|$second$block\+)|(?!)\p{L}/;
        my ($d, $a) = $first eq '(?d:' ? ('-', '+') : ('+', '-');
        like("$word$d", $re, "$first...) then $second...), under /d");
        unlike("$word$a", $re, "$first...) then $second...), under /a");
        like("b$_", $re, "$first...) then $second...), ASCII") for $d, $a;
    }
}

SKIP: {
    # A pattern under /l that starts with a \b{...} or \B{...}
    my @cases = (
        [ '\b{gcb}\w+', " cd",   "1-3" ],
        [ '\b{lb}\w+',  " cd",   "1-3" ],
        [ '\b{sb}\w+',  "? Cd", "2-4" ],
        [ '\b{wb}\w+',  " cd",   "1-3" ],
        [ '\B{gcb}\n',  "a\r\n", "2-3" ],
        [ '\B{lb}\w+',  " cd",   "2-3" ],
        [ '\B{sb}\w+',  "? Cd", "3-4" ],
        [ '\B{wb}\w+',  " cd",   "2-3" ],
    );

    skip('no locales', 1) if is_miniperl() || ! $locales_ok;

    my $original = POSIX::setlocale(&POSIX::LC_CTYPE);
    for my $locale ("C", $utf8_locale) {
        SKIP: {
            skip('no UTF-8 locale', 2 * @cases) unless defined $locale;
            skip("can't set the locale to $locale", 2 * @cases)
                unless POSIX::setlocale(&POSIX::LC_CTYPE, $locale);

            for my $case (@cases) {
                my ($pattern, $string, $expected) = @$case;
                my $result = $string =~ /$pattern/l ? "$-[0]-$+[0]" : "no match";
                is($result, $expected, "/$pattern/l in locale $locale");

                utf8::upgrade($string);
                $result = $string =~ /$pattern/l ? "$-[0]-$+[0]" : "no match";
                is($result, $expected, "... on a UTF-8 string");
            }
        }
    }
    POSIX::setlocale(&POSIX::LC_CTYPE, $original);
}

SKIP: {
    # A thread gets a copy of the compiled pattern.
    skip('no threads', 4) unless $Config{useithreads};

    require threads;
    my $word = chr utf8::unicode_to_native(0xe9);
    my $sharp_s = chr utf8::unicode_to_native(0xdf);
    my $re = qr/^\w$|(?!)(?a:(?d:\p{L}))/;
    my $fold = qr/^x?$sharp_s$|(?!)(?a:(?d:\p{L}))/i;

    my ($matches, $text, $folds, $part) = threads->create({ context => 'list' }, sub {
        my $part_re = qr/^(?d:\w)$re?$|(?!)(?d:\p{L})/a;
        return (0 + ($word =~ $re), "$re", 0 + ("ss" =~ $fold),
                0 + ($word =~ $part_re));
    })->join;

    is($matches, 1, 'a pattern cloned into a thread matches');
    is($text, "$re", '... and has the same text');
    is($folds, $simple_i ? 0 : 1, 'a cloned /i pattern keeps its folding rules');
    is($part, 1, 'the cloned pattern can be used in another');
}

plan(curr_test() - 1);
