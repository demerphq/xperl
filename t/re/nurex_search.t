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
    is(runperl(prog => q{print re::_is_nurex(qr/x/) ? q{nurex} : q{old}}), 'nurex',
       'the programs run here use nurex');
    my $ends = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/[ab]+[xy]\z/, qr/.*[aeiou]\Z/, qr/[a-z]+[0-9]$/,
                  qr/.*[xy]$/m, qr/.*[xy]?$/, qr/a|b[xy]$/,
                  qr/(*ACCEPT)[xy]$/, qr/.*[xy](?m:$)/);
    }, stderr => 1);
    is(scalar(() = $ends =~ /\bendclass /g), 3,
       'only a mandatory final class at a subject end can reject the search');
    like($ends, qr/endclass .*? EOS .*endclass .*? SEOL .*endclass .*? SEOL /s,
         'the end class records which anchors allow a final newline');
    is(runperl(prog => q{
        for my $s (q{ax}, qq{ax\n}, qq{a\n}, qq{ax\n\n}, qq{ax\nz}, q{a}, q{}) {
            for my $rx (qr/a[xy]\z/, qr/a[xy]\Z/, qr/a[xy]$/,
                        qr/a[x\n]$/, qr/a[xy]$/m) {
                print $s =~ $rx ? 1 : 0;
            }
            print q{ };
        }
        print qq{a\x{100}} =~ /a[a\x{100}]$/ ? 1 : 0;
        print qq{a\x{ff}\n} =~ /a[\x{80}-\x{ff}]\Z/ ? 1 : 0;
    }, stderr => 1), '11111 01111 00010 00001 00001 00000 00000 11',
       'test both possible ends, including a class matching the newline itself');

    my $tails = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/^\s+|\s+$/, qr/\s+\z/, qr/^foo|ba?r$/, qr/x[ab]*\Z/,
                  qr/bar$/, qr/^\s+|X|\s+$/, qr/\s+$/m, qr/a+$|b+$/,
                  qr/^a|\s+(*PRUNE)$/, qr/\w+b$/, qr/^a|\G\s+$/);
    }, stderr => 1);
    is(scalar(() = $tails =~ /\btail /g), 6,
       'a tail floor needs every arm to open with \A or stop at a subject end');

    # A check string fixed at the end already gives the one start that
    # a floor counting back from the end would.
    my $covered = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/bar$/, qr/\.cpp\z/, qr/[ab]x\Z/);
        for my $s (q{foo.cpp}, qq{foo.cpp\n}, q{bar}, qq{bar\n}, qq{bar\n\n}, q{barx}, qq{ax\n}, q{axb}) {
            print join(q{}, map { $s =~ $_ ? 1 : 0 } @rx), q{ };
        }
    }, stderr => 1);
    is(scalar(() = $covered =~ /"\$ at \d+\.\.\d+ \(checking anchored\)/g), 3,
       'a literal before the end anchor is a check string fixed at the end');
    unlike($covered, qr/\btail /, 'which leaves no tail floor to work out');
    like($covered, qr/010 000 100 100 000 000 001 000 /,
         'and the matches are those of the pattern');
    is(scalar(() = $tails =~ /\btail .*? row \d/g), 2,
       'tail arms with two runs between them are laid out as a row');
    like($tails, qr/\btail\ head\ SEOL\ back\ 0\ run\ POSIXD\[\\s\] .*
                    \btail\ EOS\ back\ 0\ run\ POSIXD\[\\s\] .*
                    \btail\ head\ SEOL\ back\ 3\ minlen .*
                    \btail\ SEOL\ back\ 1\ run\ ANYOFR\[ab\]/xs,
         'the floor records the final run and the most text before it');
    is(runperl(prog => q{
        for my $s (q{  a b  }, qq{a \n}, qq{a\n }, qq{ \n\n}, q{ab}, q{},
                   qq{  \x{100} \x{2003}\n})
        {
            for my $rx (qr/^\s+|\s+$/, qr/\s+\z/, qr/^a|b$/, qr/x?[ ]+$/) {
                my $t = $s;
                my @at;
                push @at, qq{$-[0]-$+[0]} while $t =~ /$rx/g;
                print join(q{,}, @at), q{;};
            }
            print q{ };
        }
        my $s = q{ab  };
        pos($s) = 3;
        print $s =~ /^\s+|\s+$/g ? $-[0] : q{no};
    }, stderr => 1),
       '0-2,5-7;5-7;;5-7; 1-3;1-3;0-1;1-2; 1-3;1-3;0-1;2-3; 0-3;0-3;;; '
       . ';;0-1,1-2;; ;;;; 0-2,3-6;3-6;;; 3',
       'matches found from the floor agree with a search of every start');

    # The search for the required string may skip its first scan only
    # while the position that the earlier check found still stands.
    # The debugging matcher asserts that the string is there.
    is(runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/x[ab]*\Z/;
        print q{found=}, join q{,}, map { $_ =~ $rx ? $-[0] : q{no} } q{x1 yab}, q{x1 xab}, q{y xa};
        print qq{\n};
    }, stderr => 1) =~ /found=(\S+)/ ? $1 : q{died},
       'no,3,2', 'a floor past the first occurrence of the required string');

    # One arm of bounded width can only start within that width of
    # the end, wherever its literal occurs earlier in the subject.
    my $bounded = runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/x[0-9a-f]{2}$/;
        for my $s (q{x12 xab}, qq{x12 xab\n}, qq{xab\nx1}, q{x12 }, qq{x1\n\n}, q{xa}, q{x1 yab}) {
            print $s =~ $rx ? qq{$-[0]-$+[0] } : q{no };
        }
    }, stderr => 1);
    like($bounded, qr/\btail SEOL back 3 minlen 3\b/, 'a single arm of bounded width has a floor');
    like($bounded, qr/4-7 4-7 no no no no no /, 'and matches only where it reaches an end');

    # A run that ends a group taken once ends where the group does.
    my $grouped = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(\s+)$/, qr/x(?:y\d+)\z/, qr/(\s+)+$/, qr/(a|\s+)$/, qr/(\s+)?$/);
        for my $s (q{a  b  }, q{ a   }, q{xy1 xy22}, q{xy1 y22}) {
            print join(q{,}, map { $s =~ $_ ? qq{$-[0]-$+[0]:$1} : q{no} } @rx[0, 1]), q{;};
        }
        print qq{\n};
    }, stderr => 1);
    is(scalar(() = $grouped =~ /\btail .*? run /g), 2,
       'a run is measured when its group is taken once and both are last in the arm');
    is(scalar(() = $grouped =~ /\btail .*? row \d/g), 3,
       'a repeated or optional group, or a choice, is laid out as a row');
    like($grouped, qr/\btail\ SEOL\ back\ 0\ run\ POSIXD\[\\s\] .*
                      \btail\ EOS\ back\ 2\ run\ POSIXU\[\\d\]/xs,
         'the floor uses the run inside a capture or a plain group');
    like($grouped, qr/^4-6:  ,no;2-5:   ,no;no,4-8:;no,no;$/m, 'captures of a run found from the floor');

    my $literal_tail = runperl(prog => q{
        use re Debug => qw(DUMP);
        my $byte = qr/(0+)\Z/;
        my $wide = qr/(\x{100}+)\Z/;
        my $fold = qr/(k+)\z/iu;
        for my $s (q{0 00}, qq{0 00\n}, q{000x}, q{x}.(q{0} x 200).qq{\n}) {
            print $s =~ $byte ? qq{$-[1]-$+[1] } : q{no };
        }
        print qq{\x{100} \x{100}\x{100}\n} =~ $wide ? qq{$-[1]-$+[1] } : q{no };
        print qq{x\x{212a}k} =~ $fold ? qq{$-[1]-$+[1]\n} : qq{no\n};
    }, stderr => 1);
    like($literal_tail, qr/^2-4 2-4 no 1-201 2-4 1-3$/m,
         'literal tails preserve captures at either end and beyond the scan limit');
    is(scalar(() = $literal_tail =~ /\btail SEOL back 0 run EXACT(?:_REQ8)?\b/g), 2,
       'a single exact character can mark the floor, including a wide character');
    unlike($literal_tail, qr/\btail EOS\b/, 'a folded literal does not get the exact floor');

    # A tail with more than one run, an optional group or a choice is
    # laid out as a row of positions, and the subject is read backwards
    # through it to find where an arm can start.
    my $row = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(\d+)\.(\d+)$/, qr/(\w+)\s*\z/, qr/([\w:]+::)?(\w+)$/,
                  qr/(?:ab|c\d)+(x*)\Z/, qr/^q|b*([a\n])$/, qr/[ab]+b([ab]+)$/);
        for my $s (q{v 1.25}, qq{a.b 12.5\n}, q{say  hi  }, q{A::B::cd}, q{zabc1abxx},
                   qq{bba\n}, q{x aabab}, q{q a.}, q{})
        {
            print join(q{,}, map { $s =~ $_ ? qq{$-[0]-$+[0]:$-[-1]} : q{no} } @rx), q{;};
        }
        print qq{\n};
        utf8::upgrade(my $wide = qq{1.5 \x{e9}t\x{e9} \x{100}\x{2003}});
        print $wide =~ $rx[1] ? qq{$-[0]-$+[0]\n} : qq{no\n};

        print STDERR qq{no rows below\n};
        @rx = (qr/\s*#.*$/, qr/a+b*$/i, qr/\w+(?!x)\w+$/, qr/(a+)\1*$/, qr/a+\b\s*$/,
               qr/\w+\s*$/m, qr/\w+\s*$|x/, qr/(?>a+b)c*$/);
    }, stderr => 1);
    is(scalar(() = $row =~ /\btail .*? row \d+ /g), 6,
       'tail arms with several runs, optional groups or choices get a row');
    unlike($row, qr/no rows below.*\brow \d/s,
           'no row for a folded literal, an assertion, a reference, a run of any character or an arm that can end elsewhere');
    like($row, qr/^\Q2-6:4,4-6:4,4-6:4,no,no,no;4-8:7,7-9:7,7-8:7,no,8-9:8,no;\E
                  \Qno,5-9:5,no,no,no,no;no,6-8:6,0-8:6,no,no,no;\E
                  \Qno,0-9:0,0-9:0,1-9:7,no,no;no,0-4:0,0-3:0,no,0-3:2,0-3:2;\E
                  \Qno,2-7:2,2-7:2,3-7:7,no,2-7:5;no,no,no,no,0-1:0,no;\E
                  \Qno,no,no,no,no,no;\E$/mx,
         'matches and captures found from the floor of a row');
    like($row, qr/^8-10$/m, 'a row reads a UTF-8 subject by characters');

    # What a class says of a character above ASCII can depend on the
    # encoding of the subject, so one regex is asked about both in turn.
    is(runperl(prog => q{
        my $rx = qr/(\d+)\s*\z/d;
        my $raw = qq{1 2\N{U+0085}};
        utf8::downgrade($raw);
        utf8::upgrade(my $wide = $raw);
        for my $s ($raw, $wide, $raw, $wide) {
            print $s =~ $rx ? qq{$-[1]-$+[1] } : q{no };
        }
    }), 'no 2-3 no 2-3 ',
       'a row keeps subjects of bytes and of UTF-8 apart');

    # A property warns when it is tested against a code point above
    # Unicode. Starting at the floor must not skip the attempt that
    # would have tested it.
    is(runperl(prog => q{
        use warnings FATAL => qw(non_unicode);
        my $s = q{x} . chr(0x110000) . q{a};
        print eval { $s =~ /.\p{Unassigned}+\z/ ? q{match} : q{miss} } // q{died};
    }, stderr => 1), 'died',
       'no floor for a run of a class that warns above Unicode');

    is(runperl(prog => q{
        use warnings FATAL => qw(non_unicode);
        my $s = q{x} . chr(0x110000) . q{xa};
        print eval { $s =~ /.\p{Unassigned}[ab]+\z/ ? q{match} : q{miss} } // q{died};
    }, stderr => 1), 'died',
       'nor when that class stands before the run');

    # The backward scan over a class run asks about each byte value
    # once, however long the run is.
    is(runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/([ \t]+)\z/;
        for my $n (255, 256, 257, 600) {
            for my $s (q{x} . (qq{ \t} x $n), (q{ } x $n) . q{x}, q{ } x $n) {
                print $s =~ $rx ? qq{$-[1]-$+[1] } : q{no };
            }
        }
        my $wide = qq{ \x{100}} . (q{ } x 300);
        print $wide =~ $rx ? qq{$-[1]-$+[1]\n} : qq{no\n};
    }, stderr => 1) =~ s/^(?![0-9]|no\b).*\n//mgr,
       "1-511 no 0-255 1-513 no 0-256 1-515 no 0-257 1-1201 no 0-600 2-302\n",
       'a long class run is measured from the end, in either encoding');

    # The checks for required strings start at the floor as well, so
    # an occurrence before it is neither found nor taken for a start.
    is(runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/\.tar\.(?:gz|xz)$/, qr/\.(?:jpe?g|png)$/, qr/x\d\d\z/);
        for my $s (q{a.tar.gz b.tar.xz}, q{a.tar.gz b.tar}, qq{a.png b.jpeg\n}, q{a.jpg b.pn},
                   q{x12 x3}, qq{x12\x{100} x34})
        {
            print join(q{,}, map { $s =~ $_ ? $-[0] : q{no} } @rx), q{;};
        }
        my $s = q{a.png b.png};
        pos($s) = 8;
        print $s =~ /\.(?:jpe?g|png)$/g ? q{no} : q{end}, qq{\n};
    }, stderr => 1) =~ /^(\S+;end)$/m ? $1 : q{died},
       '10,no,no;no,no,no;no,7,no;no,no,no;no,no,no;no,no,5;end',
       'required strings are looked for from the floor');

    # A user-defined property is looked up when its class first tests
    # a character. A head arm that matches must not make the floor
    # test the run of a tail arm first: the property may not exist.
    is(runperl(prog => q{
        my $rx = qr/^a|[\p{IsLater}]+$/;
        print q{ax} =~ $rx ? q{head } : q{no };
        print eval { q{xx} =~ $rx; 1 } ? q{quiet} : $@ =~ /^Unknown user-defined property/ ? q{dies} : $@;
    }, stderr => 1), 'head dies',
       'a run of a property not yet defined is not tested ahead of a head arm');

    # The same holds for a property in the text before the run. An
    # attempt from an earlier start would have looked it up.
    is(runperl(prog => q{
        for my $rx (qr/.\p{IsLater}[ab]{2,}$/, qr/.\p{IsLater}([ab]{2,})$/) {
            print eval { q{qqqqa} =~ $rx; 1 } ? q{quiet }
                : $@ =~ /^Unknown user-defined property/ ? q{dies } : $@;
        }
    }, stderr => 1), 'dies dies ',
       'a property not yet defined before the run is still looked up');

    my $locale_text = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/x[a]y/l, qr/x+(?:foo|bar)/l);
    }, stderr => 1);
    like($locale_text, qr/EXACTL <xay>.*checking anchored isall.*plus minlen 4/s,
         'join exact locale text and skip a leading run of one character');
    is(runperl(prog => q{
        for my $wide (0, 1) {
            my $s = q{Xayxayxxbxxbar};
            utf8::upgrade($s) if $wide;
            print qq{$-[0]-$+[0] } if $s =~ /x[a]y/l;
            print qq{$-[0]-$+[0] } if $s =~ /x+(?:foo|bar)/l;
        }
    }, stderr => 1), '3-6 9-14 3-6 9-14 ',
       'exact locale searches keep offsets on byte and upgraded subjects');
    my $folded = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/x+(?:[fF]oo|[bB]ar)/, qr/(?i:\xe0bc)/, qr/(?iaa:a\xdfb)/);
    }, stderr => 1);
    like($folded, qr/ANYOFM.*ANYOFM.*stclass EXACTF <[^>]+bc>.*stclass EXACTFAA_NO_TRIE/s,
         'unused trie prefixes use masks and folded words supply complete starters');
    {
        use re qw(nurex qrstr optimization);
        my $pattern = qrstr/abc\xdfxyz/di;
        my $rx = qr/$pattern/;
        my $plan = optimization($rx);
        like($plan->{stclass}, qr/^EXACTF <abc[^>]+xyz>$/,
             'scan the whole /di word including the ASCII prefix');
        ok($plan->{stclass_match}, 'the start check covers the entire match');
        my $accent = qrstr/abc\xe9xyz/di;
        like(optimization(qr/$accent/)->{stclass}, qr/^EXACTF <abc[^>]+xyz>$/,
             'a Latin-1 fold without an expansion also keeps the whole word');
        my $choice = qrstr/abc\xdfxyz|def\xe0/di;
        like(optimization(qr/$choice/)->{stclass}, qr/EXACTFU/,
             'keep the ASCII prefixes available to the trie');
        for my $p (qrstr/(abc\xdfxyz)/di, qrstr/abc\xdfxyz\d/di) {
            is(optimization(qr/$p/)->{stclass}, 'EXACTFU <abc>',
               "retain the ASCII start check for $p");
        }
        my $text = "!ABCssXYZ";
        ok($text !~ $rx, 'sharp s cannot expand on a byte subject under /di');
        utf8::upgrade($text);
        ok($text =~ $rx && $-[0] == 1 && $+[0] == 9,
           'the same word expands on a UTF-8 subject and reaches its end');
        $text = "!ABC\xdfXYZ";
        ok($text =~ $rx && $+[0] == 8, 'the shorter byte spelling still matches');
        utf8::upgrade($text);
        ok($text =~ $rx && $+[0] == 8,
           'the shorter spelling also fits at the end of a UTF-8 subject');
    }
    is(runperl(prog => q{
        for my $s (qq{xFoo}, qq{xbar}, qq{xBAR}, qq{\xc0BC}, qq{a\xdfb},
                   qq{A\x{17f}\x{17f}B}, q{assb}) {
            print 0 + ($s =~ /x+(?:[fF]oo|[bB]ar)/ || $s =~ /(?i:\xe0bc)/
                        || $s =~ /(?iaa:a\xdfb)/);
        }
    }, stderr => 1), '1100110', 'folded starts respect byte /d and the /aa boundary');
    my $initials = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?=[az])(?=[ab])/, qr/(?=(\w))(?<!^)/,
                  qr/(?i:(?=\xd0\xaf))/, qr/(?:[\x{100}\x{101}]|\x{102})./);
    }, stderr => 1);
    is(scalar(() = $initials =~ /^stclass /gm), 4,
       'positive lookaheads and Unicode fold partners supply start classes');
    is(runperl(prog => q{
        for my $wide (0, 1) {
            my $s = q{zaba};
            utf8::upgrade($s) if $wide;
            for my $re (qr/(?=[az])(?=[ab])/, qr/(?=a?)/, qr/(?=a)b?/) {
                pos($s) = 0;
                print $-[0] while $s =~ /$re/g;
                print q{;};
            }
        }
        for my $c (0x100..0x103) {
            print 0 + ((chr($c) . q{x}) =~ /(?:[\x{100}\x{101}]|\x{102})./);
        }
    }, stderr => 1), '13;01234;13;13;01234;13;1110',
       'zero-width filters keep optional paths, end positions and fold partners');
    my $nested_tail = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM INTUIT EXECUTE);
        my $subject = (q{a} x 100) . q{c};
        print $subject =~ /^(a+){2,}b$/ ? q{hit} : q{miss};
    }, stderr => 1);
    like($nested_tail, qr/prefer tail #\d+ over fixed #\d+ inside nested repeats.*Match rejected by optimizer.*miss/s,
         'the required tail takes priority over the first repeated character');
    unlike($nested_tail, qr/regmatch start/,
           'a missing tail rejects the subject before the nested loops');

    is(runperl(prog => q{
        my $rx = qr/^(a+)+b$/;
        for my $s (qq{aaab}, qq{aaab\n}, qq{aacab}, qq{ab\n\n}) {
            utf8::upgrade($s);
            print $s =~ $rx ? qq{[$1]} : qq{[]};
        }
        print $1 if qq{aaa\x{100}} =~ /\A(a+)+\x{100}\z/;
        # A count of two keeps the nested loops, and so every retry.
        my $twice = qr/^(a+){2,}b$/;
        my @seen;
        qq{aaab} =~ /\A(??{$twice})(?{ push @seen, pos() })(?!)/;
        print qq{ @seen};
    }, stderr => 1), '[aaa][aaa][][]aaa 4 4 4',
       'tail selection preserves the last capture, final newline and caller retries');

    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/^(a+)b$/, qr/^(a+)+b$/m, qr/^(a+)+b/,
                    qr/^(a+)+(?{1})b$/) {
            my ($fixed) = regmust($rx);
            print $fixed;
        }
    }, stderr => 1), 'aaaa',
       'keep fixed checks for single loops, loose anchors and embedded code');

    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/abc(*COMMIT)longer/, qr/(a(*ACCEPT)){2}longer/,
                    qr/(?:a(*SKIP))?longer/, qr/aa(*THEN)longer/) {
            print q{[}, join(q{|}, regmust($rx)), q{]};
        }
    }, stderr => 1), '[abc|][a|][|][aa|]',
       'only required text before a cut or early success can filter starts');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/(?:AB|CD(*ACCEPT))*E/, qr/(?:AB|CD(*ACCEPT))*EFG/,
                    qr/(?:A|BCD(*ACCEPT))+E/) {
            print optimization($rx)->{minlen};
        }
    }, stderr => 1), '122', 'GH #19613 measures an early exit separately from loop completion');

    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/(?(DEFINE)(?<x>z(*ACCEPT)))needle/,
                    qr/(?:a(*SKIP)){0}needle/, qr/(?:a(*ACCEPT)){0}needle/,
                    qr/(?(DEFINE)(?<x>z(*ACCEPT)))(?&x)needle/,
                    qr/(?<x>z(*ACCEPT)){0}(?&x)needle/) {
            print q{[}, join(q{|}, regmust($rx)), q{]};
        }
    }, stderr => 1), '[needle|][needle|][needle|][z|][z|]',
       'only reachable verbs and calls into their bodies limit search checks');

    # The text before an end anchor may close a group, and the anchor
    # may open one. A repeat or a second arm between them rules it out.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/^([ab]*?)(b)?(c)$/, qr/\A(?>(a))\z/, qr/x(a(b))(d)$/, qr/a($)/,
                    qr/a(($)|b)/, qr/(a(?:b|c))$/, qr/x(ab)?$/) {
            my $plan = optimization($rx);
            my $key = $plan->{checking};
            print $key eq q{none} ? q{-} : length $plan->{$key};
        }
    }, stderr => 1), '2252111',
       'a group boundary between text and an end anchor keeps the newline form');

    is(runperl(prog => q{
        for my $s (qq{xabd}, qq{xabd\n}, qq{xabd\n\n}, qq{a}, qq{a\n}, qq{ab}, qq{bc\n}) {
            for my $rx (qr/x(a(b))(d)$/, qr/a($)/, qr/^([ab]*?)(b)?(c)$/, qr/\A(?>(a))\z/) {
                print $s =~ $rx ? $+[0] : q{-};
            }
            print q{ };
        }
    }, stderr => 1), '4--- 4--- ---- -1-1 -1-- ---- --2- ',
       'matches at the end and before a final newline are unchanged');

    # Text that every path matches before reaching a verb is in every
    # match, and no verb fires at a start that lacks it.
    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/A(*PRUNE)B|A(*PRUNE)C/, qr/ab(*ACCEPT)cd|abx/, qr/(?:ab(*SKIP)x)cd/,
                    qr/(*MARK:x)abc/, qr/ab(*COMMIT)c|xy/, qr/(*COMMIT)ab|ac/) {
            print q{[}, join(q{|}, regmust($rx)), q{]};
        }
    }, stderr => 1), '[A|][ab|][ab|][|][|][|]',
       'the text before the first verb of every arm is required');

    is(runperl(prog => q{
        for my $rx (qr/a+(*PRUNE:first)bcd/, qr/x(?:a(*PRUNE:inner)b)*y/,
                    qr/a+(*MARK:last)bcd/, qr/(*FAIL)abc/) {
            local $REGERROR;
            print $REGERROR, q{ } if q{xaaabbbb} !~ $rx;
        }
    }, stderr => 1), 'first inner last 1 ',
       'a missing suffix must not suppress a verb that sets $REGERROR');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/\A(?:.(*COMMIT))*c/, qr/^(?=a(*SKIP)b|ac)/, qr/(?m)^a(*COMMIT)b/,
                    qr/(*COMMIT)^a/, qr/(?=b)(*ACCEPT)^a/) {
            my $plan = optimization($rx);
            print $plan->{q{anchor SBOL}} ? q{S} : $plan->{q{anchor MBOL}} ? q{M} : q{-};
        }
        print q{ }, join q{,}, map { $_ =~ /(?=b)(*ACCEPT)^a/ ? $-[0] : q{-} } q{ab}, q{b}, q{a};
    }, stderr => 1), 'SSM-- 1,0,-', 'an anchor before the first verb still limits the search');

    # A start class skips a start only if nothing with an effect of its
    # own could have run there: every verb, code block and call must
    # come after the first character. The last two get none because the call
    # gives them a fixed text at the start.
    is(runperl(prog => q{
        use re qw(optimization eval);
        for my $rx (qr/A(*:A)B|XX(*:B)Y/, qr/x(*PRUNE)y|[ab](*SKIP)c/, qr/a(?{1})b|c(?{2})d/,
                    qr/(?:a|c)(*COMMIT)b/, qr/(*COMMIT)a|b/, qr/a(*:m)b|(*:n)c/,
                    qr/(?=[ax](*COMMIT))abc/, qr/(?{1})ab|cd/, qr/(?1)x|y((*:m)ab)/,
                    qr/(?!a(*COMMIT)c)ab|cd/, qr/(?1)x|y(a(*:m)b)/,
                    qr/(?(DEFINE)(a(*COMMIT:X)))(?1)b/, qr/(?1)b((?2))(a(*:m))/) {
            print optimization($rx)->{stclass} ? q{c} : q{-};
        }
    }, stderr => 1), 'cccc------c--',
       'a start class is planned when no verb can run before the first character');

    is(runperl(prog => q{
        for my $t ([qr/(?=[ax](*COMMIT))abc/, q{x abc}], [qr/A(*:A)B|XX(*:B)Y/, q{zzAC XXY}],
                   [qr/A(*:A)B|XX(*:B)Y/, q{zzAC}], [qr/x(*PRUNE)y|[ab](*SKIP)c/, q{xz ab bc}],
                   [qr/(?:a|c)(*COMMIT)b/, q{zzcx ab}], [qr/a(*:m)b|(*:n)c/, q{zza}]) {
            my ($rx, $s) = @$t;
            print $s =~ $rx ? qq{$-[0]-$+[0]} : q{-}, q{/}, $::REGERROR, q{ };
        }
    }, stderr => 1), '2-5/ 5-8/ -/A 6-8/ -/1 -/n ',
       'matches and $REGERROR are the same with the start class');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/(?=^)abc/, qr/(?=^)abc/m, qr/(?=^a)\w+/, qr/(?:(?=\A))abc/,
                    qr/(?=^a|^b)\w/, qr/(?=^a|b)\w/, qr/(?=^){0}abc/, qr/(?=^)?abc/,
                    qr/(?!^)abc/, qr/(?<=^)abc/, qr/(?=a^)abc/, qr/x?(?=^)abc/) {
            my $plan = optimization($rx);
            print $plan->{q{anchor SBOL}} ? q{S} : $plan->{q{anchor MBOL}} ? q{M} : q{-};
        }
        print q{ }, join q{,}, map { $_ =~ /(?=^)abc/m ? $-[0] : q{-} } q{abc}, qq{x\nabc}, q{xabc};
    }, stderr => 1), 'SMSSS------- 0,2,-',
       'an anchor that opens a positive lookahead at the start anchors the pattern');

    is(runperl(prog => q{
        for my $s (q{xAC}, q{AxAB}, q{xxabx}, q{ab}, q{aab}) {
            for my $rx (qr/A(*PRUNE)B|A(*PRUNE)C/, qr/ab(*ACCEPT)cd|abx/, qr/a(*COMMIT)b|ab/) {
                print $s =~ $rx ? qq{$-[0]-$+[0]} : q{-};
                print q{ };
            }
        }
    }, stderr => 1), '- - - 2-4 - - - 2-4 2-4 - 0-2 0-2 - 1-3 - ',
       'matches are unchanged by the check before a verb');

    {
        is(runperl(prog => q{
            for my $s (q{ax abc}, q{ac abc}, q{xabc}, q{ax xabd}, q{abc}, q{ab abc}) {
                for my $rx (qr/(?=a(*COMMIT)b)abc/, qr/(?=a(*COMMIT)b)abc|abd/,
                            qr/(?<=(a(*COMMIT)b))c/, qr/x(?=a(*COMMIT)b)abc/,
                            qr/(?<=a(*SKIP)b)c/, qr/(?!a(*COMMIT)c)abc/,
                            qr/(?=a(*PRUNE)b)abc/, qr/(?=(?:a(*COMMIT)b))abc/) {
                    print $s =~ $rx ? qq{$-[0]-$+[0]} : q{-};
                    print q{ };
                }
            }
        }, stderr => 1),
           '- - - - 5-6 3-6 3-6 - - - - - 5-6 3-6 3-6 - '
           . '1-4 1-4 3-4 0-4 3-4 1-4 1-4 1-4 - - - - - - - - '
           . '0-3 0-3 2-3 - 2-3 0-3 0-3 0-3 3-6 3-6 5-6 - 5-6 3-6 3-6 3-6 ',
           'a verb inside a lookaround fires at starts a check would skip');

        {
            is(runperl(prog => q{
                use re qw(optimization);
                for my $rx (qr/(?=a(*COMMIT)b)abc/, qr/xy(?=a(*COMMIT)b)abc/, qr/(?=a)abc(*COMMIT)d/,
                            qr/(?<=(a(*SKIP)b))c/, qr/(?=a(*ACCEPT)b)abc/, qr/(?<!a(*FAIL)b)c/,
                            qr/(?=a(*ACCEPT:q)b)abc/, qr/(?=a(*FAIL:q)b)abc/) {
                    my $plan = optimization($rx);
                    print $plan->{anchored} // q{-}, q{ };
                }
            }, stderr => 1), '- xy abc - abc c - - ',
               'only text before such a lookaround is required');
        }

        {
            is(runperl(prog => q{
                use re qw(eval);
                our ($REGERROR, $REGMARK);
                for my $case (
                    [qr/(?=a(*ACCEPT:q)b)abc/, q{abc}],
                    [qr/(?=a(*ACCEPT:q)b)abc/, q{xab}],
                    [qr/(?=a(*ACCEPT:q)b)abc/, q{zzzz}],
                    [qr/(?=a(*ACCEPT:q)b)abc/, q{abxabc}],
                    [qr/^(?=a(*ACCEPT:q)b)b/, q{abx}],
                    [qr/\A(?&g)z(?(DEFINE)(?<g>a(*ACCEPT:q)b))/, q{a}],
                    [qr/\A(??{ q{a(*ACCEPT:q)b} })z/, q{axz}],
                    [qr/(?=a(*ACCEPT:q)b)abc|x(*:m)ab/, q{abxxab}],
                ) {
                    my ($rx, $s) = @$case;
                    ($REGERROR, $REGMARK) = (q{u}, q{u});
                    print $s =~ $rx ? qq{$-[0]-$+[0]} : q{-};
                    print qq{/$REGERROR/$REGMARK };
                }
            }, stderr => 1), '0-3//q -/q/ -/1/ 3-6//q -/q/ -/q/ -/q/ 3-6//m ',
               'a named ACCEPT belongs to the failed search or the successful way');
        }

        is(runperl(prog => q{
            no warnings qw(experimental::vlb);
            use re qw(optimization);
            my $rx = qr/((?<=((*ACCEPT))X)\1?Y)\1/;
            print optimization($rx)->{floating} // q{-};
            print qq{ $-[0]-$+[0] $1} if q{zzzYY} =~ $rx;
        }, stderr => 1), 'Y 3-5 Y',
           'require a literal after an optional backreference following the lookbehind');

        is(runperl(prog => q{
            no warnings qw(experimental::vlb);
            my $rx = qr/(?<=([\p{IsNurexMissing}])(*ACCEPT))\1?Y/;
            eval { q{xxxx} =~ $rx };
            print q{unknown} if $@ =~ /^Unknown user-defined property/;
        }, stderr => 1), 'unknown',
           'required text after the lookbehind cannot hide an unresolved property');
    }

    is(runperl(prog => q{
        print $-[0], q{..}, $+[0] if q{aaabc} =~ /.?a(*SKIP)b/;
    }, stderr => 1), '2..4', 'a floating search cannot back up past SKIP');

    {
        is(runperl(prog => q{
            for my $t ([q{zx}, qr/(?!^a|^b)x/], [q{ac}, qr/(?<=^a|^b)c/],
                       [q{xac}, qr/(?<!^a|^b)c/], [qq{q\nab}, qr/(?<=^a|^q)b/m],
                       [q{zx}, qr/(?:(?!^a|^b))x/], [q{zzx}, qr/(?!^z|^b)\wx/],
                       [q{za}, qr/(?=^a|^b)\w/], [q{bz}, qr/(?=^a|^b)\w/]) {
                print $t->[0] =~ $t->[1] ? $-[0] : q{-};
            }
        }, stderr => 1), '112311-0',
           'only a positive lookahead passes on the anchors of its arms');
    }

    like(runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my $rx = qr/abc(*COMMIT)longer/;
    }, stderr => 1), qr/restrict search checks to the prefix before verb #\d+.*fixed #\d+ "abc"/s,
       'the optimizer identifies the verb limiting the search');

    is(runperl(prog => q{
        my $rx = qr/a(*MARK:cut)a(*SKIP:cut)bc/;
        print $-[0], q{ }, $REGMARK if q{aaabc} =~ $rx;
    }, stderr => 1), '1 cut', 'named skip resumes at the matching mark');

    is(runperl(prog => q{
        my $rx = qr/a(*:here)b(*COMMIT)(*FAIL)/;
        print $REGERROR if q{ab} !~ $rx;
    }, stderr => 1), 'here', 'a committed failure reports the last mark');

    is(runperl(prog => q{
        my $rx = qr/a(*:here)b(*FAIL)/;
        print $REGERROR if q{ab} !~ $rx;
    }, stderr => 1), 'here', 'a failed match reports the last mark');

    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/.*foo/, qr/..foo/, qr/foo\d+bar/, qr/^(bar)+/,
                    qr/^(a|b)foo/, qr/(foo)?/, qr/(foo|bar)/, qr/(*ACCEPT)foo/) {
            print q{[}, join(q{|}, regmust($rx)), q{]};
        }
    }, stderr => 1), '[|foo][foo|][foo|bar][bar|][foo|][|][|][|]',
       'fixed and floating checks come from required paths only');

    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/a(b){2,3}c/, qr/a(b|bb){2}c/, qr/a(abab|ab)c/) {
            print q{[}, join(q{|}, regmust($rx)), q{]};
        }
    }, stderr => 1), '[abb|bbc][abb|bbc][aab|abc]',
       'first and last required iterations extend both search strings');

    is(runperl(prog => q{
        for my $s (qw(abbc abbbc abbbbc)) {
            print $1, q{/} if $s =~ /a(b|bb){2}c/;
        }
        print $1 if q{abcc} =~ /a(b|bc)c$/;
    }, stderr => 1), 'b/bb/bb/bc',
       'search text preserves retries and rejects incompatible word units');

    like(runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my $rx = qr/a(b){2,3}c/;
    }, stderr => 1), qr/fixed #\d+ "abb" offset=0.*floating #\d+ "bbc" offset=1\.\.2 assembled/s,
       'the plan shows both placements of the required iterations');

    is(runperl(prog => q{
        my $s = chr(0x100) . q{foo77bar};
        print $-[0], q{ }, $1, q{ }, $2
            if $s =~ /.(?|(foo)|(xyz))(\d+)bar/;
    }, stderr => 1), '0 foo 77',
       'a floating check preserves branch reset captures on a wide string');

    is(runperl(prog => q{
        my $s = chr(0x100) . q{ababc};
        print $-[0], q{ }, $1 if $s =~ /.(?:(ab)){2}c/;
    }, stderr => 1), '0 ab', 'the first required repeat starts at a character offset');

    is(runperl(prog => q{
        my $count = 0;
        my $rx = qr/^a(?{++$count})b(?{++$count})$/;
        print $count if q{abc} !~ $rx;
        print $count if (q{ab} . chr(10)) =~ $rx;
    }, stderr => 1), '02', 'a tail check skips code on a miss and allows a final newline');

    my $tail = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my $rx = qr/(a|bc)$/;
    }, stderr => 1);
    like($tail, qr/floating #\d+ "" offset=1\.\.2 tail/,
         'the end anchor supplies a search bound without a required literal');

    is(runperl(prog => q{
        my $s = qq{xbc\n};
        print $1 if $s =~ /(a|bc)\Z/;
        print q{bad} if $s =~ /(a|bc)\z/;
        print q{line} if qq{a\nx} =~ /(a|bc)$/m;
    }, stderr => 1), 'bcline', 'a tail check leaves the final newline rule to the anchor');

    # GH #14539: without this check a pattern such as \s$ is tried at
    # every position of the subject.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/\s$/, qr/[ab]\z/, qr/(?:a|b)\Z/, qr/(.)$/, qr/\w.$/,
                    qr/\d+$/, qr/\s$|x/, qr/\s(*ACCEPT)$/) {
            my $plan = optimization($rx);
            my $fixed = $plan->{anchored};
            # The compiled tail check holds the newline it allows.
            print defined $fixed && $fixed eq chr(10)
                ? $plan->{q{anchored min offset}} : q{-},
                  substr($plan->{checking}, 0, 1);
        }
    }, stderr => 1), '1n1n1n1n2n-f-n-n',
       'a fixed-width prefix gives the end anchor a fixed offset');

    is(runperl(prog => q{
        my $nl = chr(10);
        for my $s (q{a b }, qq{a b $nl}, qq{a b $nl$nl}, qq{a $nl b}, q{ }, q{},
                   chr(0x100) . q{ }, q{ } . chr(0x100)) {
            for my $rx (qr/\s$/, qr/\s\z/, qr/.\s\Z/) {
                print $s =~ $rx ? $-[0] : q{-};
            }
            print q{ };
        }
    }, stderr => 1), '332 342 453 --- 00- --- 110 --- ',
       'a fixed end check keeps the final newline rules');

    # Required text can straddle the end of a group. The last iteration
    # of a repeated group ends with the text that ends its body.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/(?>a+)b/, qr/^(?:.,){2}c/, qr/(?:.b)+c/,
                    qr/^(a{2,3})++a/, qr/x(?:.b?)+c/) {
            my $plan = optimization($rx);
            print join q{/}, $plan->{anchored} // q{-}, $plan->{q{anchored min offset}},
                             $plan->{floating} // q{-}, $plan->{q{floating min offset}};
            print q{ };
        }
    }, stderr => 1), 'a/0/ab/0 ,c/3/-/0 b/1/bc/1 aa/0/aaa/0 x/0/c/2 ',
       'text at the end of a group joins the text after it');

    is(runperl(prog => q{
        for my $s (q{aab}, q{aa}, q{x,y,c}, q{x,yc}, q{ab.bc}, q{abc.b}, q{aaa}, q{aaaaa}) {
            for my $rx (qr/(?>a+)b/, qr/^(?:.,){2}c/, qr/(?:.b)+c/, qr/^(a{2,3})++a/) {
                print $s =~ $rx ? $+[0] : q{-};
            }
            print q{ };
        }
    }, stderr => 1), '3--- ---- -5-- ---- 2-5- 2-3- ---- ---- ',
       'matches agree with the text required across group ends');

    my $called = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(\d)(?:x(?1))+y/, qr/(\x{E9})((?1)x){2}/i,
                  qr/(a)+((?1)x){2}/, qr/(\xdf)((?1)x){2}/di);
    }, stderr => 1);
    is(join(' ', $called =~ /\d+: (CURLY[MNX])/g),
       'CURLYM CURLYM CURLYN CURLYM CURLYX',
       'a callable single test can use CURLYN and a variable fold keeps CURLYX');
    is(runperl(prog => q{
        print qq{$1 } if q{12x3} =~ /\A(\d){2}x(?1)\z/;
        print qq{$1 } if q{12x3} =~ /\A(?<n>\d)++x(?&n)\z/;
        print qq{$1} if q{3x12} =~ /\A(?1)x(\d)+?\z/;
    }, stderr => 1), '2 2 2',
       'a call tests one character and leaves the capture to the repeat');
    is(runperl(prog => q{
        print qq{$1 $2} if q{12x3x4x} =~ /(\d)((?1)x)+4x/;
    }, stderr => 1), '1 3x', 'giving back a call restores the last retained capture');

    # A call only consumes text. What follows it is still required.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/a(?R)?b/, qr/(a(?1)?b)c/, qr/((?2)*)([fF]o+)/,
                    qr/a(?R)?(*ACCEPT)b/) {
            my $plan = optimization($rx);
            print join q{/}, $plan->{anchored} // q{-}, $plan->{floating} // q{-},
                             $plan->{q{floating min offset}}, $plan->{q{anchor SBOL}} || 0;
            print q{ };
        }
    }, stderr => 1), 'a/b/1/0 a/bc/1/0 -/o/1/0 a/-/0/0 ',
       'required text after a recursive call is found');

    is(runperl(prog => q{
        for my $s (q{aabb}, q{aab}, q{ab}, q{aabbc}, q{abc}, q{Foofo}, q{xx}) {
            for my $rx (qr/^a(?R)?b$/, qr/(a(?1)?b)c/, qr/((?2)*)([fF]o+)/, qr/^(.\1?)(?1)$/) {
                print $s =~ $rx ? $+[0] : q{-};
            }
            print q{ };
        }
    }, stderr => 1), '---- ---- 2--2 -5-- -3-- --5- ---2 ',
       'matches agree with the text required after a call');

    # The shortest match through a recursive call is its shortest
    # path that returns. A group that cannot return counts as empty. The
    # fifth pattern calls itself again before it takes any text. That is an
    # error wherever it is tried, so nothing can be required of the subject.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/x(?R)y|zzz/, qr/a(?:x|(?R))b/, qr/(a(?:xx|(?1))b)/,
                    qr/(?<A>a(?&B)|x)(?<B>b(?&A)c)/, qr/((?2)|a)((?1)b)c/,
                    qr/(a(?1))xy/, qr/a(?R)?b/) {
            print optimization($rx)->{minlen}, q{ };
        }
    }, stderr => 1), '3 3 4 4 0 3 2 ',
       'minimum lengths follow recursive calls');

    is(runperl(prog => q{
        for my $s (q{zzz}, q{xzzzy}, q{xy}, q{axb}, q{aaxbb}, q{ab}, q{xbxc}, q{abc}) {
            for my $rx (qr/^(?:x(?R)y|zzz)$/, qr/^a(?:x|(?R))b$/,
                        qr/(?<A>a(?&B)|x)(?<B>b(?&A)c)/, qr/((?2)|a)((?1)b)c/) {
                print eval { $s =~ $rx ? $+[0] : q{-} }
                      // ($@ =~ /^Infinite recursion/ ? q{R} : q{?});
            }
            print q{ };
        }
    }, stderr => 1), '3--R ---R ---R -3-R ---R ---R --4R ---R ',
       'matches agree with minimum lengths through calls');

    # A plain backreference is as long as its group and repeats a
    # group that is one word.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/(ab)\1/, qr/x(ab)\1+c/, qr/(a|bc)\1x/, qr/(a+)b\1/,
                    qr/(?i)(ab)\1/, qr/(?<n>ab)\k<n>/, qr/(?|(a)|(bb))\1/) {
            my $plan = optimization($rx);
            print join q{/}, $plan->{minlen}, $plan->{anchored} // q{-},
                             $plan->{floating} // q{-};
            print q{ };
        }
    }, stderr => 1), '4/abab/ab 6/xabab/abc 3/-/x 3/a/ab 2/-/- 2/ab/- 1/-/- ',
       'a backreference contributes the length and text of its group');

    is(runperl(prog => q{
        for my $s (q{abab}, q{aba}, q{xababababc}, q{xabc}, q{bcbcx}, q{abx}, q{aaba}, q{ab}) {
            for my $rx (qr/(ab)\1/, qr/x(ab)\1+c/, qr/(a|bc)\1x/, qr/(a+)b\1/, qr/(a)?\1b/) {
                print $s =~ $rx ? $+[0] : q{-};
            }
            print q{ };
        }
    }, stderr => 1), '4--3- ---3- 510-4- ----- --5-- ----- ---43 ----- ',
       'matches agree with the widths of backreferences');

    # The executor's tail check is multiline only when the whole
    # pattern is.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/\s$/m, qr/\s+$/m, qr/\sfoo$/m, qr/(?m)\s$/,
                    qr/\s(?m:$)/, qr/\sfoo(?m:$)/) {
            my $plan = optimization($rx);
            my $check = $plan->{anchored} // $plan->{floating};
            print !defined $check ? q{-}
                : substr($check, -1) eq chr(10) ? q{t} : q{n};
        }
    }, stderr => 1), 'tttt-n',
       'a multiline end anchor bounds the search of a multiline pattern');

    is(runperl(prog => q{
        my $nl = chr(10);
        for my $s (qq{a ${nl}b }, qq{a b${nl}}, qq{ foo${nl}x foo}, q{ foo }) {
            for my $rx (qr/\s$/m, qr/\s+$/m, qr/\sfoo$/m, qr/\s(?m:$)/,
                        qr/\sfoo(?m:$)/) {
                print $s =~ $rx ? $-[0] : q{-};
            }
            print q{ };
        }
    }, stderr => 1), '11-1- 33-3- --0-0 44-4- ',
       'a multiline tail check accepts every line end');

    is(runperl(prog => q{
        our @at;
        my $rx = qr/a(?{push @at, pos})c/;
        for (qw(abc zac)) {
            /$rx/;
        }
        print join q{,}, @at;
    }, stderr => 1), '2', 'search across code but execute it between the literals');

    is(runperl(prog => q{
        our ($ordinary, $optimistic) = (0, 0);
        q{aaaa} =~ /(.*)(?{ $ordinary++ })[bc]/;
        q{aaaa} =~ /(.*)(*{ $optimistic++ })[bc]/;
        print qq{$ordinary $optimistic};
    }, stderr => 1), '15 5', 'only optimistic code permits skipping starts after a dot-star capture');

    my $search = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my $rx = qr/a(?{1})c/;
    }, stderr => 1);
    like($search, qr/fixed #\d+ "ac" offset=0/,
         'the search trace shows the required text spanning the code block');

    is(runperl(prog => q{
        print q{a} if q{aaa} =~ /^a+$/;
        print q{b} if (q{ab} . chr(10) . q{c}) =~ /^ab$/m;
        print q{c} if q{abc} =~ /^ab(?:$)?/;
    }, stderr => 1), 'abc', 'a repeat, multiline end or optional end can leave a suffix');

    is(runperl(prog => q{
        print $REGERROR if q{aaaab} !~ /a+b(*PRUNE:here)(*FAIL)/;
    }, stderr => 1), 'here', 'a failed prune retains its label at the last possible start');

    is(runperl(prog => q{
        my $rx = qr/(?:.+)*(*PRUNE)b/;
        for my $delay (1, 1_000_000) {
            local ${^RE_SUPERLINEAR_CACHE_DELAY} = $delay;
            print q{aab} =~ $rx ? q{match} : q{miss};
        }
    }, stderr => 1), 'missmiss', 'a cached failure cannot bypass PRUNE at a later start');

    # (*FAIL) alone does nothing but fail, so a loop beside it can remember
    # where it failed. Without that the time of the first two grows
    # exponentially with a run of 'a'. With an argument it sets $REGERROR, and
    # the other verbs have effects of their own, so they take the cache from a
    # loop that can reach them.
    my $fails = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/\A(?:(*FAIL)|(?:a|aa)*[^a])/, qr/\A(?:x(*F)|(?:a|aa)*[^a])/,
                  qr/\A(?:a(*FAIL)|a|aa)*[^a]/, qr/\A(?:a|aa)*b(*FAIL)/,
                  qr/\A(?:(?(?!)x|y)|(?:a|aa)*[^a])/,
                  qr/\A(?:a(*FAIL:n)|a|aa)*[^a]/,
                  qr/\A(?:a(*FAIL)|a(*PRUNE)z|a|aa)*[^a]/,
                  qr/\A(?:a(*FAIL)|a|aa)*(?:y(*ACCEPT)z|[^a])/);
    }, stderr => 1);
    is(join(' ', $fails =~ /(WHILEM(?:\[\d+\/\d+\])?)/g),
       join(' ', ('WHILEM[1/1]') x 5, ('WHILEM') x 3),
       'a (*FAIL) without an argument leaves the cache to a loop');

    is(runperl(prog => q{
        for my $delay (1, 1_000_000) {
            local ${^RE_SUPERLINEAR_CACHE_DELAY} = $delay;
            print q{aa} =~ /(*:Y)(?:a?)*(*FAIL:X)/ ? q{match} : $REGERROR;
            print q{aaaab} =~ /\A(?:a(*FAIL)|a|aa)*b\z/ ? $+[0] : q{miss};
            print q{aaaac} =~ /\A(?:a(*FAIL)|a|aa)*b/ ? q{match} : q{miss};
            print q{aaaab} =~ /\A(?:(a)(a)(*FAIL)|(a)|(aa))*b/
                ? join(q{,}, map { defined $_ ? $_ : q{-} } $1, $2, $3, $4)
                : q{miss};
            print q{;};
        }
    }, stderr => 1), 'X5miss-,-,a,-;' x 2, 'the cache changes no answer beside (*FAIL)');

    my $loops = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/((?>b)|ab)+c/, qr/((?=a)a|ab)+c/,
                  qr/(?>(a|ab)+)c/, qr/(?:(a|ab)+b)*+c/,
                  qr/(?>(a|ab)+b){2,5}c/, qr/(?:(a|ab)+b){2,5}+c/);
    }, stderr => 1);
    is(join(' ', $loops =~ /(WHILEM(?:\[\d+\/\d+\])?)/g),
       'WHILEM[1/1] WHILEM[1/1] WHILEM[1/1] WHILEM[1/1] WHILEM'
       . ' WHILEM[1/1] WHILEM WHILEM WHILEM',
       'a loop inside an atomic group or a possessive repeat can cache its failures');

    # The body of a lookahead is complete in itself, so a loop in one
    # can remember where it failed. Without that the second pattern
    # tries every way of splitting the run after each 'a'.
    my $ahead = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?=(a|ab)+)c/, qr/^(a*?)(?!(aa|aaaa)*$)/,
                  qr/(?=(?:(?:a|aa)*b){2,})a/, qr/(?=(?:(?:a|aa)*b){2})a/);
    }, stderr => 1);
    is(join(' ', $ahead =~ /(WHILEM(?:\[\d+\/\d+\])?)/g),
       'WHILEM[1/1] WHILEM[1/1] WHILEM WHILEM[1/1] WHILEM WHILEM',
       'a loop inside a lookahead can cache its failures');

    is(runperl(prog => q{
        my $odd = q{a} x 201;
        print $odd =~ /^(a*?)(?!(aa|aaaa)*$)/ ? length $1 : q{miss};
        print q{ }, $odd =~ /^(a*?)(?=(aa|aaaa)*$)/ ? length $1 : q{miss};
    }, stderr => 1), '0 1', 'a cached loop in a lookahead gives the same answers');

    my $atomic = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr/(?>a|)*\d/, qr/(?>a|)*+\d/, qr/((?>a?)*)*c/);
    }, stderr => 1);
    is(join(' ', $atomic =~ /(WHILEM(?:\[\d+\/\d+\])?)/g),
       'WHILEM[1/1] WHILEM WHILEM[1/2] WHILEM[2/2]',
       'repeating an atomic group leaves the repeat outside the atomic region');

    my $runs = runperl(prog => q{
        use re qw(qrstr optimize);
        my $source = qrstr/(?:[ab]|cd)+\s/;
        my @patterns = ($source, optimize($source), qrstr/(?:\d++,)+\s/,
                        qrstr/(?:\d+,)+\s(?:ab)++/, qrstr/(?:\d+,)++\s/,
                        qrstr/(\d++,)+\1/);
        use re Debug => qw(DUMP);
        my @rx = map { qr/$_/ } @patterns;
    }, stderr => 1);
    is(join(' ', $runs =~ /(WHILEM(?:\[\d+\/\d+\])?)/g),
       'WHILEM[1/1] WHILEM[1/1] WHILEM[1/1] WHILEM[1/1] WHILEM WHILEM',
       'a possessive repeat leaves loops outside it eligible for caching');

    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/(?1)(abc)/, qr/((ab)c)(?1)/,
                    qr/(?(DEFINE)(?<x>abc))(?&x)end/, qr/(a){0}(?1)b/,
                    qr/a(?=bc)bc/) {
            print q{[}, join(q{|}, regmust($rx)), q{]};
        }
    }, stderr => 1), '[abcabc|][abcabc|][abcend|][ab|][abc|]',
       'required text crosses calls, definitions and zero-width assertions');

    is(runperl(prog => q{
        use re qw(optimization);
        print optimization(qr/\Gabc/)->{noscan};
        print optimization(qr/a+bc/)->{skip};
        print optimization(qr/a{2}(?>bc)/)->{isall};
        print optimization(qr/a\Kbc/)->{anchored};
    }, stderr => 1), '111abc',
       'leading GPOS, literal runs, fixed repeats and KEEPS retain search checks');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/\d+\Gabc/, qr/([ab]+)\Gx/, qr/\d+\G?abc/,
                    qr/\d+(?=\G)abc/, qr/\d{1,3}\Gabc/) {
            print optimization($rx)->{skip} ? 1 : 0;
        }
        my $s = qq{11!\x{966}23abc};
        pos($s) = 6;
        print qq{ $-[1]..$+[1]} if $s =~ /(\d+)\Gabc/ug;
        pos($s) = 5;
        print q{ unexpected} if $s =~ /(\d+)\Gabc/ug;
    }, stderr => 1), '11000 3..6',
       'a mandatory GPOS lets the start class skip earlier failed runs');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/a+a+[bc]/, qr/[ab]+[ba]+[cd]/, qr/a{3,5}b/,
                    qr/(a{2,})\1/, qr/a{2,}+b/) {
            print optimization($rx)->{skip} ? 1 : 0;
        }
        my $s = q{aaaaaxbaaac};
        pos($s) = 2;
        print qq{ $-[0]..$+[0]} if $s =~ /[ab]{3,}[cd]/g;
    }, stderr => 1), '11000 6..11',
       'skip failed runs for open sums and resume at the next class run');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/a+(*PRUNE)bc/, qr/(\w+)b(*COMMIT)\w{2}/,
                    qr/(a+X(*SKIP)j)/, qr/a+(*THEN)bc/, qr/a+b?c+(*FAIL)/,
                    qr/a+(*PRUNE:m)b/, qr/a+(*ACCEPT)b/, qr/(a+)+(*PRUNE)b/,
                    qr/a+?(*PRUNE)b/, qr/(a+)\1(*FAIL)/) {
            print optimization($rx)->{skip} ? 1 : 0;
        }
    }, stderr => 1), '1111100000',
       'a greedy run can skip starts before an unlabelled cut');

    is(runperl(prog => q{
        my $s = q{aaaXaaXj};
        pos($s) = 1;
        print qq{$-[0]-$+[0] $1} if $s =~ /(a+X(*SKIP)j)/g;
        print q{ commit} if $s !~ /a+X(*COMMIT)j/;
    }, stderr => 1), '4-8 aaXj commit',
       'run skipping respects the restart from SKIP and the stop from COMMIT');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/(\w+:)+/, qr/(a+)+b/, qr/(a+){2}z/, qr/((a+)+)+x/,
                    qr/(a+)?b/, qr/(a+|b)+c/, qr/(a+)++b/, qr/(a+)+\1/,
                    qr/(a+)+(*PRUNE)b/, qr/(a+)+(?{1})/) {
            print optimization($rx)->{skip} ? 1 : 0;
        }
        for my $rx (qr/(.+b)+/, qr/(.*a)+b/, qr/(.+)?b/, qr/(.+b)++/) {
            print optimization($rx)->{implicit} ? 1 : 0;
        }
    }, stderr => 1), '11110000001100',
       'skip starts through mandatory groups only when the run can absorb them');

    is(runperl(prog => q{
        my $s = q{aaaa!aa:a:b};
        pos($s) = 2;
        print qq{$-[0]-$+[0] $1} if $s =~ /(\w+:)+b/g;
        print qq{ $-[0]-$+[0] $1} if qq{bad\nxxbxb} =~ /(.+b){2}/;
    }, stderr => 1), '5-11 a: 4-9 xb',
       'resume at the next run or line and retain the last capture');

    is(runperl(prog => q{
        use re qw(optimization);
        my $rx = qr/(?i)[:][\x{b6}]/;
        my $text = qq{x:\xb6};
        print optimization($rx)->{anchored} eq qq{:\xb6} ? q{required} : q{missing};
        print q{ }, $-[0] if $text =~ $rx;
        print q{ sharp} if qq{\xdf} =~ /[s]s/iu;
        print q{ bad} if qq{\xdf} =~ /[s]s/id;
        print q{ wide} if qq{\x{149}} =~ /[\x{2bc}]n/iu;
    }, stderr => 1), 'required 1 sharp wide',
       'non-folding classes supply search text and folds can span classes');

    is(runperl(prog => q{
        for my $rx (qr/s\xdf/di, qr/S[\xdf]/di, qr/[s](?:\xdf)/di) {
            my $text = qq{q\xdfs!};
            print q{byte} if $text =~ $rx;
            utf8::upgrade($text);
            print qq{$-[0]-$+[0] } if $text =~ $rx;
        }
        my $text = qq{q\xdfs!};
        utf8::upgrade($text);
        print $-[0] if $text =~ /(?<=s\xdf)!/di;
    }, stderr => 1), '1-3 1-3 1-3 3',
       'a UTF-8 subject can split the fold of s and sharp s differently under /di');

    is(runperl(prog => q{
        my $prefix = q{x} x 254;
        my $text = $prefix . qq{\xdfs};
        utf8::upgrade($text);
        print $+[0] if $text =~ /${prefix}s(?:\xdf)/di;
    }, stderr => 1), '256',
       'keep the fold together across the 255-byte literal limit');

    is(runperl(prog => q{
        use re qw(optimization);
        my $fixed = optimization(qr/abc---def/i);
        my $rx = qr/ss---def/iu;
        my $range = optimization($rx);
        print join q{ }, $fixed->{anchored}, $fixed->{q{anchored min offset}},
             $range->{floating}, $range->{q{floating min offset}},
             $range->{q{floating max offset}};
        for (qq{x\xdf---DEF}, q{xss---def}) {
            print q{ }, $-[0] if /$rx/;
        }
    }, stderr => 1), '--- 3 --- 1 2 1 1',
       'a fold before required text can change its search offset');

    is(runperl(prog => q{
        print q{ st} if qq{s\x{fb06}} =~ /s[s]t/id;
        print q{ ffi} if qq{\x{fb03}\xe0} =~ /f[f]i\xe0/id;
        print q{ ss} if q{0bssa} =~ /0B\xdf\N{U+41}/i;
        print q{ long} if qq{_\x{17f}\x{17f}} =~ /_\xdf/iaa;
    }, stderr => 1), ' st ffi ss long',
       'word boundaries and start probes preserve expanding folds');

    is(runperl(prog => q{
        use warnings FATAL => q{uninitialized};
        my $pattern = q{(?:a{3}){4}};
        print q{ok} if (q{a} x 12) =~ /$pattern/;
    }, stderr => 1), 'ok', 'expanding a leading repeat starts with an empty word');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $char (q{a}, chr(256)) {
            my $rx = qr/${char}{5000}b\z/;
            my $plan = optimization($rx);
            my $check = $plan->{anchored} // $plan->{q{anchored utf8}};
            print q{prefix } if length($check) > 100 && length($check) < 5000
                && $check eq $char x length($check);
            print q{hit } if (($char x 5000) . q{b}) =~ $rx;
        }
    }, stderr => 1), 'prefix hit prefix hit ',
       'a bounded repeat prefix ends between characters and excludes the suffix');

    is(runperl(prog => q{
        my $s = q{xabc};
        pos($s) = 1;
        print $& if $s =~ /\Ga\Kbc/g;
        print $& if q{aaabc} =~ /a+bc/;
        print q{bad} if qq{abc\n} =~ /abc\z/;
        print $& if q{xaabc} =~ /a{2}(?>bc)/;
    }, stderr => 1), 'bcaaabcaabc',
       'optimized literal searches respect pos, match reset and absolute end');

    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/a{2}(?:ab|ac)/, qr/(ab)+(?:ab|ac)/,
                    qr/abc(?:x12|x34)/, qr/xy(?:aab|aba)/) {
            print q{[}, join(q{|}, regmust($rx)), q{]};
        }
    }, stderr => 1), '[aaa|][ab|aba][abcx|][xya|]',
       'required runs extend only through the common prefix of a choice');

    is(runperl(prog => q{
        my $rx = qr/^a{2}(?>bc)/;
        for (qw(aabc xaabc)) {
            print $& if /$rx/;
        }
        print $& if q{zb} =~ /(?=a)b*c|b/;
        print $& if q{zabc} =~ /(?(DEFINE)(?<x>abc))(?&x)|cd/;
    }, stderr => 1), 'aabcbabc', 'search checks respect anchors and calls in separate arms');

    is(runperl(prog => q{
        use re qw(optimization);
        my @rx = (qr/foo/, qr/(foo)/, qr/foo(?=x)/, qr/[ab]+/, qr/[ab]+?/,
                  qr/[ab]+(?{1})/, qr/.*foo/, qr/.*foo|bar/);
        for my $key (qw(isall isall isall skip skip skip implicit implicit)) {
            my $rx = shift @rx;
            print optimization($rx)->{$key} ? 1 : 0;
        }
    }, stderr => 1), '10010010', 'search shortcuts require an unconditional prefix without side effects');

    is(runperl(prog => q{
        my $s = qq{a\nbfoo};
        print $& if $s =~ /.*foo/;
        print q{|}, $& if $s =~ /.*foo/s;
    }, stderr => 1), qq{bfoo|a\nbfoo}, 'implicit dot-star anchors respect newlines');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/.+a/, qr/.{2,}?a/s, qr/.{2,5}a/, qr/.++a/,
                    qr/(.+)\1/, qr/.+(*PRUNE)b/, qr/.+(?{1})/, qr/.+a|b/,
                    qr/.+\G/) {
            print optimization($rx)->{implicit} ? 1 : 0;
        }
    }, stderr => 1), '110000000',
       'only an unconditional unbounded dot prefix can subsume later starts');

    is(runperl(prog => q{
        my $s = qq{x\n\x{100}ababa};
        for my $rx (qr/(.+)a/, qr/(.{2,}?)a/, qr/(.{2,}?)a/s) {
            for my $start (0, 3) {
                pos($s) = $start;
                print qq{$-[1]-$+[1] } if $s =~ /$rx/g;
            }
        }
    }, stderr => 1), '2-7 3-7 2-5 3-5 0-3 3-5 ',
       'dot prefixes preserve greedy and lazy captures from pos and after newlines');

    is(runperl(prog => q{
        use re qw(regmust);
        my ($fixed) = regmust(qr/.foo\x{100}/);
        print q{ok} if $fixed eq qq{foo\x{100}};
    }, stderr => 1), 'ok', 'wide escapes join the preceding fixed literal');

    for my $disabled (0, 1) {
        local $ENV{NUREX_TEST_NO_TRIE} = $disabled;
        my $shared = runperl(prog => q{
            BEGIN { ${^RE_TRIE_MAXBUF} = -1 if $ENV{NUREX_TEST_NO_TRIE} }
            use re Debug => qw(OPTIMISE);
            my @rx = (qr/acde|bcde/, qr/.?(?:acdef|bcdeg)/);
        }, stderr => 1);
        like($shared, qr/fixed #\d+ "cde" offset=1 shared by all arms of #0/,
             "fixed shared text with disabled tries = $disabled");
        like($shared, qr/floating #\d+ "cde" offset=1\.\.2 shared by all arms/,
             "floating shared text with disabled tries = $disabled");
    }

    is(runperl(prog => q{
        use re qw(optimization);
        my $nul = optimization(qr/(?:a\d\0xy|b.\0xy)/);
        my $wide = optimization(qr/(?:a.\x{100}xy|b\w\x{100}xy)/);
        my $float = optimization(qr/.?(?:a[12]xyz|b.xyz)/);
        print join q{ }, unpack(q{H*}, $nul->{anchored}),
              ord($wide->{q{anchored utf8}}), $wide->{q{anchored min offset}},
              $float->{floating}, $float->{q{floating min offset}},
              $float->{q{floating max offset}};
    }, stderr => 1), '007879 256 2 xyz 2 3',
       'shared text after classes preserves NUL, wide characters and floating offsets');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/(?>[xy]a)b|b+[bc]/, qr/b+[bc]|(?>[xy]a)b/) {
            my $plan = optimization($rx);
            print join(q{ }, $plan->{floating}, $plan->{q{floating end shift}});
            for my $s (q{xab}, q{bc}, chr(0x100) . q{xab}) {
                print qq{ $-[0]..$+[0]} if $s =~ $rx;
            }
            print qq{\n};
        }
    }, stderr => 1), "b 0 0..3 0..2 1..4\n" x 2,
       'a word at different offsets can end the match in either arm order');

    my $variable_arms = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my $rx = qr/(?:[ab]+XYZ[cd]|[ef]+XYZ[gh])/;
    }, stderr => 1);
    like($variable_arms, qr/floating #\d+ "XYZ" offset=1\.\.inf/,
         'a literal shared by variable-width arms has an open offset range');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/(?:[ab]{2}XYZ[cd]|[ef]{4}XYZ[gh])/,
                    qr/.(?:[ab]{1,2}XYZ[cd]|[ef]{3,4}XYZ[gh])/) {
            my $plan = optimization($rx);
            print join(q{ }, $plan->{floating} // q{missing},
                       $plan->{q{floating min offset}},
                       $plan->{q{floating max offset}}), qq{\n};
        }
    }, stderr => 1), "XYZ 2 4\nXYZ 2 5\n",
       'a floating check covers the offset bounds of every arm');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/[ab]+AA.(XYZ)[cd]|[ef]+BB.(XYZ)[gh]/,
                    qr/[ab]+XYZ.XX|[ef]+XYZ.XX|[gh]+XX/) {
            my $plan = optimization($rx);
            print $plan->{floating}, q{ }, $plan->{q{floating min offset}}, qq{\n};
        }
    }, stderr => 1), "XYZ 4\nXX 1\n",
       'keep later required words through captures and intersect every arm');

    is(runperl(prog => q{
        my $rx = qr/(?:[ab]+XYZ[cd]|[ef]+XYZ[gh])/;
        my $s = q{bXYZx--abXYZc--feeXYZh};
        print qq{$-[0]..$+[0] $&\n} while $s =~ /$rx/g;
        print q{bad} if q{abXYc--feeXYZx} =~ $rx;
    }, stderr => 1), "7..13 abXYZc\n15..22 feeXYZh\n",
       'a common floating check still tests each arm and skips a decoy');

    is(runperl(prog => q{
        my $rx = qr/.(?:(?<left>[ab]{1,2})XYZ[cd]|(?<right>[ef]{3,4})XYZ[gh])/;
        my $s = q{--} . chr(0x100) . q{abXYZc!} . chr(0x100) . q{eeeeXYZg};
        while ($s =~ /$rx/g) {
            print qq{$-[0]..$+[0] }, $+{left} // $+{right}, qq{\n};
        }
    }, stderr => 1), "2..9 ab\n10..19 eeee\n",
       'a shared floating check preserves character offsets and captures');

    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/(?:[ab]+XYZ[cd]|[ef]+[gh])/,
                    qr/(?:[ab]+XYZ[cd]|[ef]+(?:XYZ)?[gh])/,
                    qr/(?:[ab]+XYZ[cd]|[ef]+(?!XYZ)[gh])/,
                    qr/(?:[ab]+(*ACCEPT)XYZ[cd]|[ef]+XYZ[gh])/) {
            print q{bad check } if grep { defined && length } regmust($rx);
            my $s = q{aa feg};
            print qq{$&\n} if $s =~ $rx;
        }
    }, stderr => 1), "feg\nfeg\nfeg\naa\n",
       'every successful arm must consume the shared literal');

    is(runperl(prog => q{
        my $rx = qr/(?:a(?:x|y){0}abc|babc)/;
        print $& if q{aabc} =~ $rx;
        print $& if q{babc} =~ $rx;
        print $& if q{axyz} =~ /(?:a.*xyz|b.xyz)/;
        print $& if q{bxyz} =~ /(?:a.xyz|b(?=x)xyz)/;
    }, stderr => 1), 'aabcbabcaxyzbxyz',
       'zero counts, variable widths and lookahead do not move a required word');

    is(runperl(prog => q{
        use re qw(optimization);
        my $rx = qr/\x{100}bc|abc/;
        my $plan = optimization($rx);
        print $plan->{q{anchored min offset}};
        for (chr(0x100).q{bc}, q{abc}, q{xbc}) {
            print /$rx/ ? 1 : 0;
        }
    }, stderr => 1), '1110', 'compare columns by character even when the first bytes differ');

    is(runperl(prog => q{
        use re qw(optimization);
        my $rx = qr/(?|ac(d)|bc(d))/;
        print $1 if q{bcd} =~ $rx;
        print q{empty} if q{x} =~ /(?:ac|bc|)/;
        print q{short} if q{ab} =~ /abc|ab/;
        print q{long} if q{abc} =~ /\A(?:ab|abc)\z/;
        print q{bad} if optimization(qr/ab|abc/)->{isall};
    }, stderr => 1), 'demptyshortlong', 'a shared check preserves captures, empty arms and retries');

    is(runperl(prog => q{
        my $s = q{XXaXaX};
        pos($s) = 3;
        my $rx = qr/\GX.*X/;
        print $-[0], q{ }, pos($s) if $s =~ /$rx/g;
    }, stderr => 1), '3 6', 'a leading G anchor starts at pos');

    is(runperl(prog => q{
        use re qw(optimization);
        my $rx = qr/(?|(.)(.)|(..))\G./;
        my $plan = optimization($rx);
        my $s = chr(0x100).q{xyz};
        pos($s) = 2;
        print join q{ }, $plan->{gofs}, $-[0], pos($s) if $s =~ /$rx/g;
    }, stderr => 1), '2 0 3', 'fixed G offsets count characters across reset arms');

    is(runperl(prog => q{
        my $s = q{abcde};
        pos($s) = 3;
        print $& if $s =~ /b\G|e/g;
        pos($s) = 3;
        print $& if $s =~ /.+\Gd/g;
    }, stderr => 1), 'eabcd', 'an optional G permits later starts and a variable prefix can back up');

    my $gpos = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my @rx = (qr/..\G/, qr/a|bc\G/, qr/.+\G/);
    }, stderr => 1);
    like($gpos, qr/fixes start at pos\(\) - 2.*up to 2 characters before pos.*variable offset/s,
         'the search plan explains how G constrains the match start');

    # Only the last copy of a repeated group's text meets the anchor, so
    # the end check floats and starts at the last copy's least offset.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $p (q{x(?:ab)+$}, q{ab(?:a*b){2,}$}, q{a+$}, q{((?:ab)+)\z},
                   q{(?:ab){1,3}c*$}, q{(?:ab|cd)+$}, q{(?:a.b)+$}) {
            my $plan = optimization(qr/$p/);
            my $float = $plan->{floating} // q{-};
            $float =~ s/\n/!/;
            print $float, q{@}, $plan->{q{floating min offset}} // q{-}, q{ };
        }
    }, stderr => 1), 'ab!@1 b!@3 a!@0 ab!@0 -@0 !@2 b@2 ',
       'the last copy of a repeated group carries the end anchor');

    is(runperl(prog => q{
        use re qw(optimization);
        for my $p (q{\A(?:(a)?b)+\z}, q{^(.{3,6}!)+$}, q{(?:(a)?b){1,2}$}) {
            my $plan = optimization(qr/$p/);
            my $word = $plan->{floating};
            $word =~ s/\n/<end>/;
            print $word, q{@}, $plan->{q{floating min offset}}, q{ };
        }
        for my $s (qw(abab ababx abbb b)) {
            print $s =~ /\A(?:(a)?b)+\z/ ? q{Y} : q{N};
        }
    }, stderr => 1), 'b<end>@0 !<end>@3 b@0 YNYY',
       'only the first copy has a bounded offset in an unbounded loop');

    is(runperl(prog => q{
        for my $s (qq{xabab}, qq{xabab\n}, qq{xababc}, qq{ababbbab}, qq{\nabab}, qq{abb}) {
            print $s =~ /x(?:ab)+$/ ? qq{$-[0]-$+[0]} : q{-}, q{,};
            print $s =~ /ab(?:a*b){2,}$/ ? qq{$-[0]-$+[0]} : q{-}, q{ };
        }
    }, stderr => 1), '0-5,- 0-5,- -,- -,0-8 -,- -,- ',
       'matches before a repeated end anchor are unchanged');
}

# A call to a group that is one word matches that word again, whether
# the group comes before the call or after it.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        use re qw(optimization);
        for my $p (q{(a)+((?1))(fox)}, q{(ab)*((?1))(fox)}, q{(A)((?-2)B)},
                   q{((?2))x(b)}, q{(a(?1)?)z}, q{(a|b)((?1))c}) {
            my $plan = optimization(qr/$p/);
            print join q{/}, $plan->{anchored} // q{-}, $plan->{floating} // q{-},
                             $plan->{minlen};
            print q{ };
        }
    }, stderr => 1), q{a/aafox/5 -/abfox/5 AAB/-/3 bxb/-/3 a/z/2 c/-/3 },
       q{the word of a called group joins the text around the call});

    is(runperl(prog => q{
        for my $s (qw(aafox afox aaafoxx abfox ababfox AAB AB bxb xb az aaz abc bc)) {
            for my $rx (qr/(a)+((?1))(fox)/, qr/(ab)*((?1))(fox)/, qr/(A)((?-2)B)/,
                        qr/((?2))x(b)/, qr/(a(?1)?)z/, qr/(a|b)((?1))c/) {
                print $s =~ $rx ? qq{$-[0]$+[0]$+[2]} : q{-};
            }
            print q{ };
        }
    }, stderr => 1), q{052----- ------ 063----- -052---- -074---- --033--- ------ ---033-- ------ ----02- ----03- -----032 ------ },
       q{matches and captures are unchanged around a call});
}

# A class that matches every character, or every character but a
# newline, is a dot written out, and is planned as one.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        use re qw(optimization);
        for my $p (q{[\s\S]*x}, q{[^\n]*x}, q{([\w\W]+x)+}, q{[^\n\r]*x}, q{[\s\S]?x}) {
            my $plan = optimization(qr/$p/);
            print $plan->{implicit} ? q{I} : q{-},
                  $plan->{q{anchor SBOL}} ? q{S} : $plan->{q{anchor MBOL}} ? q{M} : q{-}, q{ };
        }
    }, stderr => 1), q{IS IM IS -- -- },
       q{a class equivalent to dot gets the implicit anchor});

    is(runperl(prog => q{
        for my $s (qq{ab\ncx}, qq{x}, qq{\n\nx\nx}, qq{abc}) {
            for my $rx (qr/[\s\S]*x/, qr/[^\n]*x/, qr/([\w\W]+x)+/, qr/[^\n]*?x/) {
                print $s =~ $rx ? qq{$-[0]$+[0]} : q{-}, q{,};
            }
            print q{ };
        }
    }, stderr => 1), q{05,35,05,35, 01,01,-,01, 05,23,05,23, -,-,-,-, },
       q{matches are unchanged for a class equivalent to dot});
}

# Text that every path needs before the first verb is a check like any
# other, floating or not. That holds beside (*SKIP) too: the search
# for a floating word backs up from where it finds the word, but never
# to a start before the one that (*SKIP) asked for.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        use re qw(optimization eval);
        for my $p (q{(\w+)b(*COMMIT)\w{2}}, q{^.*?(a(*THEN)b)c}, q{a+X(*COMMIT)j}, q{.?ab(*PRUNE)c},
                   q{x?ab(*ACCEPT)zz}, q{a+X(*SKIP)j}, q{.?ab(*SKIP)c}, q{.?ab(*PRUNE)c(?(DEFINE)(*SKIP))},
                   q{.?a(*MARK:m)(?1)b(?(DEFINE)((??{q{(*SKIP)}})))}) {
            my $plan = optimization(qr/$p/);
            print $plan->{anchored} // q{-}, q{/}, $plan->{floating} // q{-}, q{ };
        }
    }, stderr => 1), q{-/b -/a a/X -/ab -/ab a/X -/ab -/ab -/a },
       q{a floating check before a verb, with or without a SKIP});

    is(runperl(prog => q{
        use re qw(eval);
        for my $t ([q{.?a(*SKIP)b}, q{aaabc}], [q{.?ab(*SKIP)c}, q{ababc}], [q{.{0,3}ab(*SKIP)c}, q{abaabxabc}],
                   [q{.?a(*COMMIT)b}, q{aaabc}], [q{.?a(*PRUNE)b}, q{aaabc}], [q{(\w+)b(*COMMIT)\w{2}}, q{abbbbb}],
                   [q{(\w+)b(*COMMIT)\w{2}}, q{aabcd}], [q{^.*?(a(*THEN)b)c}, q{xabc}], [q{x?ab(*ACCEPT)zz}, q{yxabq}],
                   [q{a+X(*COMMIT)j}, q{aXaaXj}],
                   [q{.?a(*MARK:m)(?1)b(?(DEFINE)((??{q{(*SKIP)}})))}, q{aaabc}]) {
            my ($p, $s) = @$t;
            print $s =~ /$p/ ? qq{$-[0]$+[0]} : q{-}, q{ };
        }
    }, stderr => 1), q{24 25 59 - 14 - 05 04 14 - 24 },
       q{matches with a floating check before a verb});
}

# The text before a (??{...}) is required like the text before a
# verb. The text after it is required too, whatever it returns, but only
# somewhere behind it. nurex_behind_block.t has more of these.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        use re qw(optimization eval);
        for my $p (q{abc(??{q{x}})def}, q{\d+foo(??{q{x}})}, q{.?a(??{q{(*SKIP)}})b}, q{(??{q{a}})bc}) {
            my $plan = optimization(qr/$p/);
            print join(q{/}, map { $plan->{$_} // q{-} } qw(anchored floating stclass)), q{ };
        }
    }, stderr => 1), q{abc/def/- -/foo/POSIXU[\d] -/a/- -/bc/- },
       q{text beside a run-time pattern gives a check and a start class});

    is(runperl(prog => q{
        use re qw(eval);
        my $ran = 0;
        for my $t ([q{abc(??{ $ran++; q{x} })def}, q{zabcxdef}], [q{abc(??{ $ran++; q{x} })def}, q{abdabcydef}],
                   [q{abc(??{ $ran++; q{x(*ACCEPT)} })def}, q{abcx}], [q{.?a(??{ $ran++; q{(*SKIP)} })b}, q{aaabc}],
                   [q{\d+foo(??{ $ran++; q{!} })}, q{12foo 3foo!}]) {
            my ($p, $s) = @$t;
            print $s =~ /$p/ ? qq{$-[0]$+[0]} : q{-}, q{ };
        }
        print $ran;
    }, stderr => 1), q{18 - - 24 611 7},
       q{matches and code runs with a check before a run-time pattern});
}

# Plans that differ from the old compiler, from the search plan audit.
# Each field list is the fixed word and offset, the floating word and
# offset, the check, the minimum length and the flags: M multiline
# anchor, I implicit, S skip, A whole pattern, N no scan, W the start
# class is the whole match.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        use re qw(optimization);
        for my $p (q{.+abc}, q{a{2,}b}, q{\Aabc}, q{(a+)b\1}, q{\X{2}abc}, q{xabc|yabc}, q{(?:xabc|yabc)\d},
                   q{(?:ab)+$}, q{x(?:abc|\d+abc)$}, q{(?:ab|cde)xyz}) {
            my $o = optimization(qr/$p/);
            my $flags = join q{}, map { $o->{$_->[0]} ? $_->[1] : q{} }
                [q{anchor MBOL}, q{M}], [q{implicit}, q{I}], [q{skip}, q{S}], [q{isall}, q{A}],
                [q{noscan}, q{N}], [q{stclass_match}, q{W}];
            my $plan = join q{,}, (map { $o->{$_} // q{-} } q{anchored}, q{anchored min offset}, q{floating},
                                    q{floating min offset}, q{checking}, q{minlen}), $flags;
            $plan =~ s/\n/!/g;
            print $plan, q{ };
        }
    }, stderr => 1),
       q{-,0,abc,1,floating,4,MI aa,0,aab,0,floating,3,S abc,0,-,0,anchored,3,AN a,0,ab,0,floating,3, }
     . q{-,0,abc,2,floating,5, abc,1,-,0,anchored,4,W abc,1,-,0,anchored,5, ab,0,ab!,0,floating,2, }
     . q{x,0,abc,1,floating,4, -,0,xyz,2,floating,5,W },
       q{plans stronger than the old compiler gives});

    # The same patterns against subjects. Both compilers agree here.
    for my $mode (0, 1) {
        local $ENV{PERL_NUREX} = $mode;
        is(runperl(prog => q{
            for my $t ([q{.+abc}, qq{abc\nxabc}], [q{.+abc}, qq{\nabc\n\nzzabcabc}], [q{.+abc}, q{abc}], [q{.+abc}, qq{ab\nc}],
                       [q{(.+)abc\1}, q{zxabcx}], [q{.+?abc}, q{zzabcabc}], [q{(?:ab|cde)xyz}, q{zcdexyzabxyz}],
                       [q{(?:ab|cde)xyz}, q{abxycdexy}], [q{xabc|yabc}, q{zzyabc}], [q{(a+)b\1}, q{ab}], [q{(a+)b\1}, q{aaba}],
                       [q{\X{2}abc}, q{zabc}], [q{\X{2}abc}, q{zzabc}], [q{a{2,}b}, q{abaaab}], [q{(?:ab)+$}, qq{abxabab\n}],
                       [q{x(?:abc|\d+abc)$}, q{xabcx12abc}], [q{\Aabc}, q{zabc}], [q{\Aabc}, q{abcz}]) {
                print $t->[1] =~ /$t->[0]/ ? qq{$-[0]$+[0]} : q{-}, q{ };
            }
        }, stderr => 1), q{48 614 - - 16 05 17 - 26 - 14 - 05 26 37 410 - 03 },
           qq{matches with those plans, PERL_NUREX=$mode});
    }
}

{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/(a+)/, qr/(y{3,5})/, qr/a.*a/, qr/^(a+)$/) {
            my $o = optimization($rx);
            print join(q{/}, $o->{anchored}, $o->{checking},
                       defined $o->{floating} ? q{both} : q{one}), q{ };
        }
    }, stderr => 1), q{a/anchored/one yyy/anchored/one a/floating/both a/floating/both },
       q{drop a duplicate floating word but keep a later or end-anchored occurrence});

    is(runperl(prog => q{
        use re qw(optimization);
        for my $rx (qr/^abc/m, qr/^(abc)/m, qr/^abc(?=!)/m) {
            print optimization($rx)->{isall} ? 1 : 0;
        }
        my $s = qq{xabc\nabc\nxabc\nabc};
        print qq{ $-[0]..$+[0]} while $s =~ /^abc/mg;
    }, stderr => 1), q{100 5..8 14..17},
       q{a whole literal at line start skips decoys and preserves global match offsets});
}

# A group counted zero times leaves a pattern that is still one word,
# so the string search alone can answer the match. A capture inside
# has to be reported, which rules that out.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        use re qw(optimization);
        for my $p (q{(?:x|y){0}z}, q{(?:x|\d+){0}abc}, q{a(?:x|y){0}b}, q{z(?:x|y){0}}, q{x{0}z},
                   q{(x){0}z}, q{(?:(x)|y){0}z}) {
            my $o = optimization(qr/$p/);
            print $o->{anchored} // q{-}, $o->{isall} ? q{!} : q{}, q{ };
        }
    }, stderr => 1), q{z! abc! ab! z! z! z z }, q{a zero-count group does not stop the whole-pattern check});

    is(runperl(prog => q{
        for my $t ([q{(?:x|y){0}z}, q{xz}], [q{(?:x|\d+){0}abc}, q{1abcabc}], [q{a(?:x|y){0}b}, q{axbab}],
                   [q{z(?:x|y){0}}, q{yzx}], [q{(x){0}z}, q{xz}], [q{a(?:x|y){0}b}, q{axb}]) {
            my @m = $t->[1] =~ /$t->[0]/g;
            print $t->[1] =~ /$t->[0]/ ? qq{$-[0]$+[0]} . (defined $1 ? q{d} : q{}) : q{-}, scalar(@m), q{ };
        }
    }, stderr => 1), q{121 142 351 121 121 -0 }, q{matches past a zero-count group});
}

# An optimistic code block gives up any say in how often it runs, so
# it must not stop an optimization. The same pattern with an ordinary
# block keeps every retry.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        our $n;
        my $s = q{a} x 12;
        for my $re (qr/^(?:a+)+(*{ $n++ })[bc]$/, qr/^(a+)+(*{ $n++ })[bc]$/, qr/^(?:a+)+(?{ $n++ })[bc]$/,
                    qr/^(?:a+(*{ $n++ }))+[bc]$/) {
            $n = 0;
            print $s =~ $re ? q{match} : $n, q{ };
        }
    }, stderr => 1), q{12 12 4095 4095 },
       q{a nested quantifier is rewritten past an optimistic block});

    is(runperl(prog => q{
        use re qw(optimization);
        our $n;
        for my $re (qr/(*{ $n++ })\w\w[xyz]/, qr/(?{ $n++ })\w\w[xyz]/, qr/(?:foo|bar)(*{ $n++ })\d+baz/,
                    qr/a+(*{ $n++ })\d/, qr/a+(?{ $n++ })\d/) {
            my $o = optimization($re);
            print join(q{,}, $o->{stclass} // q{-}, $o->{floating} // q{-}, $o->{skip} ? q{skip} : q{-}), q{ };
        }
    }, stderr => 1), q{POSIXD[\w],-,- -,-,- AHOCORASICK-EXACT,baz,- -,-,skip -,-,- },
       q{an optimistic block does not stop the start class or skip});

    is(runperl(prog => q{
        our $n;
        for my $t ([qr/^(?:a+)+(*{ $n++ })[bc]$/, q{aaab}], [qr/^(a+)+(*{ $n++ })[bc]$/, q{aaac}],
                   [qr/(*{ $n++ })\w\w[xyz]/, q{..abz}], [qr/(?:foo|bar)(*{ $n++ })\d+baz/, q{foo1 bar22baz}],
                   [qr/a+(*{ $n++ })\d/, q{aab aa7}]) {
            print $t->[1] =~ $t->[0] ? qq{$-[0]$+[0]} . (defined $1 ? $1 : q{}) : q{-}, q{ };
        }
    }, stderr => 1), q{04 04aaa 25 513 47 }, q{matches with an optimistic block in the pattern});
}

# An optimistic postponed pattern keeps the optimizations that only
# change how often its code runs. What it returns is as unknown as for
# (??{ ... }), so the text after it only has to be somewhere behind it.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        our $n;
        my $s = q{a} x 12;
        for my $re (qr/^(?:a+)+(**{ $n++; q{} })[bc]$/, qr/^(?:a+)+(??{ $n++; q{} })[bc]$/,
                    qr/a+(**{ $n++; q{} })\d/, qr/a+(??{ $n++; q{} })\d/) {
            $n = 0;
            print $s =~ $re ? q{match} : $n, q{ };
        }
    }, stderr => 1), q{12 4095 12 78 },
       q{rewrites and skip apply past an optimistic postponed pattern});

    is(runperl(prog => q{
        use re qw(optimization);
        for my $re (qr/abc(**{ q{x} })def/, qr/\d+foo(**{ q{x} })/, qr/.?a(**{ q{(*SKIP)} })b/, qr/(**{ q{a} })bc/,
                    qr/a+(**{ q{} })b/, qr/.*abc(**{ q{} })/) {
            my $o = optimization($re);
            print join(q{,}, (map { $o->{$_} // q{-} } qw(anchored floating)), $o->{stclass} ? q{class} : q{-},
                       (grep { $o->{$_} } qw(skip implicit))), q{ };
        }
    }, stderr => 1), q{abc,def,- -,foo,class,skip -,a,- -,bc,- a,b,-,skip -,abc,- },
       q{plans have the text beside an optimistic postponed pattern});

    is(runperl(prog => q{
        for my $t ([qr/abc(**{ q{x} })def/, q{zabcxdef}], [qr/.?a(**{ q{(*SKIP)} })b/, q{aaabc}],
                   [qr/a+(**{ q{} })\d/, q{aab aa7}], [qr/.*abc(**{ q{d} })/, qq{abc\nxabcd}],
                   [qr/^(?:a+)+(**{ q{} })[bc]$/, q{aaab}]) {
            print $t->[1] =~ $t->[0] ? qq{$-[0]$+[0]} : q{-}, q{ };
        }
    }, stderr => 1), q{18 24 47 49 04 }, q{matches with an optimistic postponed pattern});
}

# A pattern that a (**{ ... }) returns can have a verb. A start at which the
# verb would end the search must not be skipped, so the match is the one
# that (??{ ... }) gives.
{
    local $ENV{PERL_NUREX} = 1;

    my $verb_match = sub {
        my ($pattern, $string, $returned) = @_;
        s/'/\\x27/g for $pattern, $string, $returned;
        return runperl(prog => qq{
            use re qw(eval);
            our \$verb = q{$returned};
            print q{$string} =~ q{$pattern} ? qq{\$-[0]-\$+[0]} : q{none};
        }, stderr => 1);
    };

    my @cases = (
        # pattern with B for the block, string, returned pattern, result

        # in a lookahead that fails
        [ 'b|(?=Bc)c',          'xc',   '(*COMMIT)',  'none' ],
        [ '(?=Bc)c',            'xc',   '(*COMMIT)',  'none' ],
        [ '(?=[xc]Bc)c',        'xbcc', '(*COMMIT)',  'none' ],
        [ '(?:(?=aBb)ab|b)',    'acb',  '(*COMMIT)',  'none' ],
        [ '(?=B)(?=Bc)c',       'xc',   '(*COMMIT)',  'none' ],

        # a lookahead that has matched hides the verb
        [ '(?=B)c',             'xc',   '(*COMMIT)',  '1-2' ],
        [ '(?=[xc]B)c',         'xc',   '(*COMMIT)',  '1-2' ],

        # in a negative lookahead no verb acts on the search
        [ '(?!Bx)c',            'xc',   '(*COMMIT)',  '1-2' ],

        # the start alone is given up
        [ '(?=Bc)c',            'xc',   '(*PRUNE)',   '1-2' ],
        [ '(?=B)c',             'xc',   '',           '1-2' ],

        # in a group that is called
        [ '(?&g)(?(DEFINE)(?<g>(?=[xa]B)a))',
                                'xa',   '(*COMMIT)',  '1-2' ],
        [ '(?&g)(?(DEFINE)(?<g>(?=Ba)a))',
                                'xa',   '(*COMMIT)',  'none' ],
        [ '(?&g)b(?(DEFINE)(?<g>(?=Bb)))',
                                'xb',   '(*COMMIT)',  'none' ],
        [ '(?&g)b(?(DEFINE)(?<g>aB))',
                                'acab', '(*COMMIT)',  'none' ],

        # where a run gives characters back and the lookahead then fails
        [ 'b*(?=B1)a|^',        'b1',   '(*PRUNE)',   'none' ],
        [ 'b+(?=B1)a|^',        'bb1',  '(*COMMIT)',  'none' ],
        [ 'b{0,3}(?=B1)a|^',    'b1',   '(*PRUNE)',   'none' ],
        [ '(?:b2)*(?=B1)a|^',   'b21',  '(*PRUNE)',   'none' ],
        [ 'b*(?=B)(?=1)a|^',    'b1',   '(*PRUNE)',   '0-0' ],
        [ 'b*(?=Bb*1)(?=1)a|^', 'b1',   '(*PRUNE)',   '0-0' ],
        [ 'b*(?=B1)(?=1)a|^',   'b1',   '(*PRUNE)',   'none' ],
        [ 'b*(?=1B)a|^',        'b1',   '(*PRUNE)',   '0-0' ],
        [ 'b*(?=1)(?=B1)a|^',   'b1',   '(*PRUNE)',   '0-0' ],
        [ 'b*(?!B1)a|^',        'b1',   '(*PRUNE)',   '0-0' ],
        [ 'b*(?&g)a|^(?(DEFINE)(?<g>(?=B1)))',
                                'b1',   '(*PRUNE)',   'none' ],
    );

    for my $case (@cases) {
        my ($pattern, $string, $returned, $want) = @$case;
        (my $optimistic = $pattern) =~ s{B}{(**{ \$verb })}g;
        (my $strict     = $pattern) =~ s{B}{(??{ \$verb })}g;

        is($verb_match->($optimistic, $string, $returned), $want,
           "$optimistic on '$string' with '$returned'");
        is($verb_match->($strict, $string, $returned), $want,
           "$strict on '$string' with '$returned'");
    }

    # The same where a class can take a part of a fold. List the starts at
    # which the block runs before the match too.
    for my $string ('xssss', 'x\xDF\xDF') {
        for my $block ('(**{ push @at, pos; $verb })', '(??{ push @at, pos; $verb })') {
            my $prog = <<'PROG' =~ s/BLOCK/$block/r =~ s/STRING/$string/r;
my @at;
our $verb = '(*COMMIT)';
my $matched = "STRING" =~ /(*fc:b|(?=BLOCKs)s\w+s)/iiu;
print $matched ? "$-[0]-$+[0]" : "none", " @at";
PROG
            fresh_perl_is($prog, 'none 0', {},
                          "$block in (*fold_classes:...) on \"$string\"");
        }
    }

    is(runperl(prog => q{
        use re qw(optimization);
        for my $re (qr/(*fc:s\w+s)/iiu, qr/(*fc:s(*COMMIT)\w+s)/iiu, qr/(*fc:s(**{ 1 })\w+s)/iiu,
                    qr/(*fc:(*COMMIT)s\w+s)/iiu, qr/(*fc:b|(?=(*COMMIT)a)s\w+s)/iiu,
                    qr/(*fc:(**{ 1 })s\w+s)/iiu) {
            print optimization($re)->{stclass} ? 1 : 0;
        }
    }, stderr => 1), '111000',
       'only an effect before the first character rules out a start class there');

    # Only a run in front of such a lookahead has to give back. The two runs
    # are listed in the order of the pattern.
    for my $case (
        [ 'a*(?=.)(?=b)[ab]z|y(?=(**{ q(q) }))q',        'a run in another alternative' ],
        [ 'a*(?=(**{ q(.) }))(?=b)[ab]z|yq',             'a run in front of it', 1 ],
        [ 'a*(?=(?!(**{ q(q) }))b)(?=b)[ab]z|yq',        'a run in front of one inside another', 1 ],
        [ 'a*(?=b(?!(**{ q(q) })))(?=b)[ab]z|yq',        'a block behind a test in the lookahead' ],
        [ 'a*(?=b)(?=(**{ q(.) }))[ab]z|yq',             'a test in front of it' ],
        [ '(a)?+a*(?=.)(?=b)[ab]z|y(?=(?1))q',           'a call in another alternative' ],
        [ '(a)?+a*(?=(?1)|.)(?=b)[ab]z|yq',              'a call in the lookahead', 1 ],
    ) {
        my ($pattern, $name, $gives_back) = @$case;
        my $dump = runperl(prog => "use re qw(Debug DUMP); qr/$pattern/",
                           stderr => 1);
        my ($run) = $dump =~ /\bSTAR(<possessive>)?/ or diag($dump);
        is($run ? 'keeps' : 'gives back', $gives_back ? 'gives back' : 'keeps',
           "$name: $pattern");
    }
}

# A \G that every path passes does not stop the search plan. One in an
# arm or under a lookaround still does.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        use re qw(optimization);
        for my $re (qr/ab\Gcd/, qr/\d+\Gabc/, qr/a\Gbc\d+foo/, qr/\w\Gcd$/, qr/(?:ab\G|x)cd/, qr/\w+(?:a\G|b)/) {
            my $o = optimization($re);
            print join(q{,}, (map { $o->{$_} // q{-} } qw(anchored floating gofs)), $o->{stclass} ? q{class} : q{-}), q{ };
        }
    }, stderr => 1), qq{abcd,-,2,- -,abc,0,class abc,foo,1,- cd\n,-,1,class -,-,2,- -,-,0,- },
       q{check strings and start classes with a later \G});

    is(runperl(prog => q{
        for my $t ([q{ab\Gcd}, q{abcdabcd}], [q{\d+\Gabc}, q{12abc 3abc}], [q{a\Gbc\d+foo}, q{abc1foo abc22foo}],
                   [q{\w\Gcd$}, q{xcd}], [q{x*\Gfoo}, q{xxfoofoo}]) {
            my ($p, $subject) = @$t;
            for my $start (0 .. length $subject) {
                my $s = $subject;
                pos($s) = $start;
                print $s =~ /$p/g ? qq{$-[0]-$+[0]} : q{.};
            }
            print q{ };
        }
    }, stderr => 1), q{..0-4...4-8.. ..0-5....6-10... .0-7.......8-16....... .0-3.. ..0-5..5-8... },
       q{matches with a later \G from each pos()});
}

# An anchor that opens every arm of a leading alternation anchors the
# pattern, although no single arm is on every path.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        use re qw(optimization);
        for my $re (qr/(?:^abc|^def)/, qr/^abc|^def/, qr/(^abc|^def)+x/, qr/^abc|^def/m, qr/\Aabc|\Adef|\A/,
                    qr/^abc|def/, qr/^abc|(?m:^)def/, qr/x?(?:^a|^b)/, qr/(?:^a|^b)?c/, qr/^?a|^b/) {
            my $o = optimization($re);
            print $o->{q{anchor SBOL}} ? q{S} : $o->{q{anchor MBOL}} ? q{M} : q{-};
        }
    }, stderr => 1), q{SSSMS-----}, q{start anchors shared by every arm});

    is(runperl(prog => q{
        for my $t ([qr/(?:^abc|^def)/, qq{xabc\ndef}], [qr/^abc|^def/m, qq{xabc\ndef}], [qr/(^ab|^cd)+x/, q{abx}],
                   [qr/^a|^b/, q{ba}], [qr/\Aabc|\Adef|\A/, q{zabc}]) {
            print $t->[1] =~ $t->[0] ? qq{$-[0]$+[0]} : q{-}, q{ };
        }
    }, stderr => 1), q{- 58 03 01 00 }, q{matches with a start anchor in every arm});
}

# The last copy of a repeated word before an end anchor is checked
# against the end of the subject. A newline can still be matched after
# the anchor, so the word need not end the shortest match.
{
    local $ENV{PERL_NUREX} = 1;

    is(runperl(prog => q{
        for my $t ([qr/b+\Z\s+/, qq{ab\n}], [qr/xb+\Z\s/, qq{xb\n}], [qr/b+\Z(?s:.)/, qq{ab\n}],
                   [qr/b+(?:$)\s\w\w/m, qq{ab\ncd}], [qr/(?:ab)+\Z\s/, qq{abab\n}], [qr/b+$/, qq{abb\n}]) {
            print $t->[1] =~ $t->[0] ? qq{$-[0]$+[0]} : q{-}, q{ };
        }
    }, stderr => 1), q{13 03 13 15 05 13 }, q{text after an end anchor moves a repeated word away from the end});
}

{
    use re qw(nurex qrstr optimization);
    my @points = map { 0x1000 + 2 * $_ } reverse 1 .. 1600;
    my $prefix = join '', map { sprintf '\x{%X}?', $_ } @points;
    my $pattern = qrstr/${prefix}[pq]/;
    my $rx = qr/$pattern/;
    like(optimization($rx)->{stclass}, qr/^ANYOF/,
         'retain a fragmented start class');
    my @missed = grep {
        my $text = '!' . chr($_) . 'p';
        $text !~ $rx || $-[0] != 1 || $+[0] != 3;
    } @points;
    is(scalar @missed, 0, 'descending literals all contribute possible starts');
    ok('!q' =~ $rx && $-[0] == 1, 'the required final class can start the match');

    # Each class contributes two disjoint ranges. Six batches of 129
    # classes and a tail exercise merges of differently sized lists.
    my $sets = join '', map { sprintf '[\x{%X}\x{%X}]?', $_, $_ + 0x4000 }
                          @points[0 .. 779];
    my $mixed = qrstr/$prefix${sets}[pq]/;
    my $both_sets = qr/$mixed/;
    @missed = grep {
        my $text = '!' . chr($_ + 0x4000) . 'p';
        $text !~ $both_sets || $-[0] != 1 || $+[0] != 3;
    } @points[0 .. 779];
    is(scalar @missed, 0, 'each batch contributes starts outside the literals');

    # Exercise ties, adjacent points and the open-ended final range.
    my $scattered = q{\x{105}?\x{FE}?\x{100}?\x{FF}?\x{105}?} x 16;
    my $inverted = qrstr/${scattered}[^\x{0}-\x{FF}\x{104}-\x{108}]/;
    my $inv = qr/$inverted/;
    for my $cp (0xFE, 0xFF, 0x100, 0x105, 0x109, 0xFFFF) {
        my $text = '!' . chr($cp) . "\x{200}";
        ok($text =~ $inv && $-[0] == 1, sprintf 'start at U+%04X', $cp);
    }

    # A failed attempt at '!' has to test every optional literal.
    # The word class is broad, but can reject that start in one step.
    my $run = join '', map { sprintf '\x{%X}?', $_ } @points[0 .. 31];
    my $word_end = qrstr/\x{2603}?$run\w/;
    my $word_rx = qr/$word_end/;
    like(optimization($word_rx)->{stclass}, qr/^ANYOF/,
         'keep a broad start class for a long optional prefix');
    my $late = ('!' x 32) . "\x{2603}z";
    ok($late =~ $word_rx && $-[0] == 32 && $+[0] == 34,
       'skip punctuation but keep an optional literal before a word');
    ok(('!' x 32) !~ $word_rx, 'the prefix cannot supply the required word');
    my $all = qrstr/${run}[\s\S]/;
    ok(!optimization(qr/$all/)->{stclass},
       'even a long prefix cannot justify a universal start class');
    my $late_run = qrstr/\x{2603}?\w$run/;
    ok(!optimization(qr/$late_run/)->{stclass},
       'optional literals after the first required test do not count');
    my $either = qrstr/(?:$run\w|a)/;
    ok(!optimization(qr/$either/)->{stclass},
       'a short alternative bypasses the expensive prefix');
    my $capture = qrstr/($run\w)/;
    my $cap_rx = qr/$capture/;
    like(optimization($cap_rx)->{stclass}, qr/^ANYOF/,
         'a required capture also starts with the optional tests');
    ok('!z' =~ $cap_rx && $1 eq 'z', 'skip to the start of the capture');

    my $words = qrstr/(?a:\w?\w?)(?u:\w?)\d/;
    ok("!\x{100}1" =~ /$words/ && $-[0] == 1,
       'the Unicode word class adds starts after repeated ASCII word classes');
    my $both = qrstr/\w?\w?\W?\d/;
    ok('!1' =~ /$both/ && $-[0] == 0,
       'the complement adds starts even after repeated word classes');
}

# A pattern that can only match at the start of the subject has one
# candidate start, so a trie there is given as a plain class of its
# first characters. Anywhere else it stays an automaton to search with.
{
    local $ENV{PERL_NUREX} = 1;
    my $starts = runperl(prog => q{
        use re Debug => qw(DUMP);
        my @rx = (qr{^(?:dist|ext|cpan)/}, qr{\A(dist|ext|cpan)/\w+/},
                  qr{^(?:dist|ext|cpan)/}m, qr{(?:dist|ext|cpan)/x});
        for my $s (q{dist/Foo/}, q{lib/Foo/}, qq{lib\next/Foo/}, q{a cpan/x}, q{ext}, q{}) {
            print join(q{}, map { $s =~ $_ ? 1 : 0 } @rx), q{ };
        }
    }, stderr => 1);
    is(scalar(() = $starts =~ /\bstclass ANYOF\[cde\] anchored\(SBOL\)/g), 2,
       'a trie under a start anchor has a class of first characters');
    is(scalar(() = $starts =~ /\bstclass AHOCORASICK-EXACT\b/g), 2,
       'a trie that can start anywhere, or at any line, keeps its automaton');
    like($starts, qr/1110 0000 0010 0001 0000 0000 /,
         'and the matches are those of the pattern');
}

{
    my $dump = runperl(prog => q{
        use re qw(nurex);
        use re Debug => qw(DUMP);
        for my $pattern (q{\s+$}, q{\d{2,}\z}, q{^\s+|\s+$}, q{\A\s+|\s+\z},
                         q{\s+?$}, q{\s++$}, q{\s*$}, q{(\s+)$}, q{(?m:\s+$)},
                         q{\s{2,3}$}, q{\s+$|^\s+}, q{^[ \t]+|[ \t]+$}) {
            print STDERR qq{tail candidate\n};
            my $rx = qr/$pattern/;
        }
    }, stderr => 1);
    my (undef, @candidates) = split /^tail candidate\n/m, $dump;
    is(join('', map { /\btail [^\n]*\bcomplete\b/ ? 1 : 0 } @candidates),
       '111100000000', 'only complete runs and two-arm trims can finish in reverse');
}

{
    use re 'nurex';

    my $spaces = "x\x{2003} \n";
    ok($spaces =~ /\s+$/p, 'a greedy whitespace suffix includes the final newline');
    is("${^PREMATCH}|${^MATCH}|${^POSTMATCH}", "x|\x{2003} \n|",
       'the whitespace suffix supplies the whole-match strings');
    pos($spaces) = 2;
    ok($spaces =~ /\s+$/g && $-[0] == 2, 'start a trailing whitespace run at pos');

    my $digits = "x\x{660}2\n";
    ok($digits =~ /\d+$/ && $-[0] == 1 && $+[0] == 3,
       'a digit suffix ends before the final newline');
    unlike($digits, qr/\d+\z/, 'a strict end anchor requires digits through the end');
    ok($digits =~ /\d+$/a && $-[0] == 2,
       'an ASCII digit suffix starts after a non-ASCII digit');
    unlike("x\x{660}", qr/\d{2,}\z/, 'one multibyte digit cannot satisfy a two-character minimum');
    like("x\x{660}2", qr/\d{2,}\z/, 'two digits satisfy the minimum');
}

{
    use re 'nurex';

    for my $space (' ', "\x{2003}") {
        my $text = "${space}x$space\n";
        ok($text =~ /^\s+|\s+$/p && ${^MATCH} eq $space && $-[0] == 0,
           'the leading arm wins before a later suffix');
        pos($text) = 2;
        ok($text =~ /^\s+|\s+$/gp && ${^MATCH} eq "$space\n" && $-[0] == 2,
           'the suffix wins once pos has passed the beginning');
        is($text =~ s/^\s+|\s+$//g, 2, 'the substitution finds both runs');
        is($text, 'x', 'the middle of the subject stays intact');
    }

    my $text = '  ';
    is($text =~ s/^\s+|\s+$//g, 1, 'overlapping arms match a whitespace-only subject once');
    unlike('x', qr/^\s+|\s+$/, 'the subject can miss both arms');
    ok("x12\n" =~ /^\d+|\d+$/ && $-[0] == 1 && $+[0] == 3,
       'the trailing digit arm stops before the final newline');
    ok('  x ' =~ /\s+$|^\s+/ && $-[0] == 0 && $+[0] == 2,
       'the later branch can start earlier in the subject');
}

{
    my @core = do { no re 'nurex'; (qr/\s+\z/d, qr/\s+\z/u, qr/\s+\z/a) };
    my @nu = do { use re 'nurex'; (qr/\s+\z/d, qr/\s+\z/u, qr/\s+\z/a) };
    for my $cp (0xA0, 0x85) {
        my $subject = 'x' . chr(utf8::unicode_to_native($cp));
        for my $encoding ('byte', 'UTF-8') {
            utf8::upgrade($subject) if $encoding eq 'UTF-8';
            my @expected = ($encoding eq 'UTF-8' ? 1 : 0, 1, 0);
            for my $index (0 .. $#nu) {
                my $name = sprintf 'U+%04X in a %s subject under /%s',
                                   $cp, $encoding, substr('dua', $index, 1);
                my $ordinary = $subject =~ $core[$index] ? 1 : 0;
                my $reverse = $subject =~ $nu[$index] ? 1 : 0;
                is($ordinary, $expected[$index], "$name in the core compiler");
                is($reverse, $ordinary, "$name in the reverse scan");
            }
        }
    }

    my @digits = (
        do { no re 'nurex'; qr/\d+$/ },
        do { use re 'nurex'; qr/\d+$/ },
    );
    for my $rx (@digits) {
        my $compiler = re::_is_nurex($rx) ? 'nurex' : 'core';
        ok('x12' =~ $rx, "$compiler matches the digit suffix");
        ok('x' !~ $rx, "$compiler misses without a digit suffix");
        is(join(',', @-, @+), '1,3', "$compiler keeps match offsets after a miss");
    }
}

{
    use re 'nurex';
    no warnings 'regexp';

    unlike('AA', qr/AA{1,0}/, 'a zero maximum below the minimum fails');
}

{
    use re 'nurex';
    our $REGMARK;
    local $REGMARK;

    ok('a' =~ /a(*:x)/, 'the first pattern sets a mark');
    is($REGMARK, 'x', 'the first mark is visible');
    ok('a' =~ /a(?:(*:y)b){0}/, 'the zero-count group is skipped');
    is($REGMARK, 1, 'a skipped mark leaves the successful match unmarked');
}

{
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = 1;
    is(runperl(prog => q{
        use re qw(optimization);
        my $rx = qr/schlu\x{df}strasse/iiu;
        my $plan = optimization($rx);
        print q{word } if $plan->{stclass} =~ /^EXACTFUP? /;
        for my $s (qq{xSCHLUSSSTRA\x{1e9e}E}, q{schlussstrasse}, q{schlustrasse}) {
            print $s =~ $rx ? qq{$-[0],$+[0] } : q{- };
        }
    }, stderr => 1), 'word 1,14 0,14 - ',
       'a Unicode fold can cross the source letters of one searched word');
}

{
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{
        use re qw(optimization);
        my $rx = qr/(?<=\$)\d+/u;
        print q{bitmap } if optimization($rx)->{stclass} =~ /^ANYOF\[/;
        for my $s (q{$123}, qq{a7\$\x{661}}, qq{A\$\x{ff13}}, q{x123}) {
            print $s =~ $rx ? qq{$-[0],$+[0] } : q{- };
        }
    }, stderr => 1), 'bitmap 1,4 3,4 2,3 - ',
       'the Unicode digit start class handles ASCII and wide digits');
}

{
    use re 'nurex';

    my $trim = qr/^\s+|\s+$/;
    for my $text ('none', '', 'x') {
        unlike($text, $trim, "neither trim arm matches '$text'");
    }
    like('  x', $trim, 'the head arm still matches leading space');
    like('x  ', $trim, 'the tail arm still matches after a head miss');
    like('x', qr/^\s*|\s+$/, 'the head arm can match an empty string');
    like("x\n y", qr/^\s+|\s+$/m, 'a multiline head matches after a newline');
    like('A!', qr/^A|[0-9]+$/, 'the head can start outside the tail class');
    like('x1', qr/^A|[0-9]+$/, 'the tail can start outside the head class');

    for my $cp (0xA0, 0x2028) {
        my $wide = chr($cp) . 'x';
        utf8::upgrade($wide);
        my $bytes = $wide;
        utf8::encode($bytes);
        for my $case ([qr/^\s+|\s+$/a, 0, '/a'],
                      [qr/^\s+|\s+$/u, 1, '/u'],
                      [qr/^\s+|\s+$/d, 1, '/d']) {
            my ($rx, $accept, $name) = @$case;
            is(0 + ($wide =~ $rx), $accept, "$name wide space $cp at the head");
            unlike($bytes, $rx, "$name encoded bytes of $cp at the head");
        }
    }

    our $head_calls;
    for my $case ([qr/(?{++$head_calls})^\s+|\s+$/, 5],
                  [qr/^(?{++$head_calls})\s+|\s+$/, 1]) {
        my ($rx, $miss_calls) = @$case;
        local $head_calls = 0;
        unlike('none', $rx, 'the trim pattern with a block misses');
        is($head_calls, $miss_calls, 'the miss runs each block it reaches');
        $head_calls = 0;
        like('  x', $rx, 'the trim pattern with a block matches');
        is($head_calls, 1, 'the head match runs the block once');
    }
}

# A group that is called again at the same position without any progress
# dies. The result of a search is that of the first start that matches or
# dies, so a search may not leave out a start where the call is reached, even
# if nothing could match there. In (a|(?1)b) every match has an 'a', but
# "c" dies all the same.
{
    use re 'nurex';
    no warnings 'regexp';

    my $outcome = sub {
        my ($pattern, $subject) = @_;
        my $result = eval {
            $subject =~ /$pattern/ ? "$-[0],$+[0]" : 'no match';
        };
        return $result if defined $result;
        return $@ =~ /^Infinite recursion in regex at / ? 'dies' : $@;
    };

    # Too short for any match
    for my $case (['(a|(?1))',                  ''],
                  ['(?:(a|(?1)))',              ''],
                  ['(?(DEFINE)(a|(?1)))(?1)',   ''],
                  ['((?1)a)',                   ''],
                  ['((?1)a)',                   'b'],
                  ['(?R)a',                     ''],
                  ['((?1){0,2}(?:aa|a).{0,2})', 'b'],
                  ['(?(DEFINE)(?<x>(?&y)foo)(?<y>(?&x)bar))(?&x)',  'foo'],
                  ['(?(DEFINE)(?<x>(?&y)foo)(?<y>(?&x)bar))z(?&x)', 'zfoo'],

    # Without a character or a word that every match has
                  ['(?1)(a|(?1)b)',             'c'],
                  ['z(a|(?1)b)c',               'zzz'],

    # In a lookaround
                  ['(?=(?1))b(?(DEFINE)((?1)a))',    'c'],
                  ['(?=a(?1))b(?(DEFINE)((?1)a))',   'a'],
                  ['x(?!(?1))bcd(?(DEFINE)((?1)a))', 'x'],
                  ['(?<=(?=(?1)))b(?(DEFINE)((?1)a))', 'c'])
    {
        my ($pattern, $subject) = @$case;
        is($outcome->($pattern, $subject), 'dies',
           "/$pattern/ on '$subject' dies with Infinite recursion");
    }

    # What an attempt needs before the call can still rule out a start, and
    # a match that comes first is found.
    for my $case (['(a|(?1)b)',                 'a',   '0,1'],
                  ['(a|(?1)b)',                 'ac',  '0,1'],
                  ['(a|(?1)b)',                 'c',   'dies'],
                  ['z(a|(?1)b)c',               'b',   'no match'],
                  ['z(a|(?1)b)c',               'zac', '0,3'],
                  ['[xy](a|(?1)b)',             'ab',  'no match'],
                  ['x(?=(?1))b(?(DEFINE)((?1)a))', 'c', 'no match'],
                  ['((?(R)a|(?1)b))',           'c',   'no match'],
                  ['((?(R1)a|(?1)b))',          'cab', '1,3'],
                  ['(\((?:[^()]|(?1))*\))',     '(',   'no match'],
                  ['(\((?:[^()]|(?1))*\))',     '((a)', '1,4'])
    {
        my ($pattern, $subject, $expect) = @$case;
        is($outcome->($pattern, $subject), $expect,
           "/$pattern/ on '$subject': $expect");
    }

    # A recursive call makes the greatest length of a lookbehind unbounded.
    # It is a compile error even when the subject has a matching start.
    for my $case (['(?<=(?1))(a|(?1))',                             'aa'],
                  ['(?<=(a|(?1)))b',                                'ab'],
                  ['(?<=(?1))b(?(DEFINE)(aa|(?:c|(?1))))',          'cb'],
                  ['(?<=(?1))b(?(DEFINE)(a|(?>c|(?1))))',           'ab'],
                  ['(?<=(?2))b(?(DEFINE)(aa|(?=a)(?=((?1)))(?1)))', 'aab'],
                  ['(?<=c(?1){2})b(?(DEFINE)(a|(?1)))',             'caab'],
                  ['^a(?<=(?1))b(?(DEFINE)(a|(?1)))',                'ab'],
                  ['(?<!(?1))b(?(DEFINE)(aa|(?1)))',                'ab'])
    {
        my ($pattern, $subject) = @$case;
        like($outcome->($pattern, $subject),
             qr/^Lookbehind longer than 255 not implemented/, "/$pattern/ is unbounded");
    }

    # A group with a bounded length can still be called from a lookbehind.
    for my $case (['(?<=(?1))b(?(DEFINE)(a|cc))',      'ab', '1,2'],
                  ['(?<!(?1))b(?(DEFINE)(a|cc))',      'ab', 'no match'],
                  ['(?<=(*COMMIT)(?1))x|b(?(DEFINE)(aa))',   'ab', '1,2'],
                  ['(?<=(*COMMIT)b{2,1})x|b',          'ab', '1,2'])
    {
        my ($pattern, $subject, $expect) = @$case;
        is($outcome->($pattern, $subject), $expect,
           "/$pattern/ on '$subject': $expect");
    }
    {
        my $warned = '';
        local $SIG{__WARN__} = sub { $warned .= "@_" };
        use warnings;
        my $pattern = '(?<=(a|(?1)))b';
        eval { qr/$pattern/ };
        is($warned, '', 'an unbounded lookbehind gives no variable-length warning');
    }

    # A condition can name a group that is not there.
    is($outcome->('a(?(R1)b|c)(?R)?', 'ac'), '0,2',
       'a test for a call to a group that does not exist');
}

{
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = 1;
    like(runperl(prog => q{
        print q{St} =~ /s*+(*fb)(?(?=t)s|(?R))/iia ? q{match} : q{no match};
    }, stderr => 1), qr/^Infinite recursion in regex at /,
       'a pattern with a fold break dies at the end of the subject');
}

# A recursion that always takes text before it calls again cannot die like
# this. It keeps the least length, the words and the start class.
{
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{
        use re qw(optimization);
        for my $p (q{(\((?:[^()]++|(?1))*\))}, q{(a(?1)?b)c}, q{[xy](z(?1)?)w},
                   q{((?(R)a|(?1)b)x)}, q{((?(R1)a|(?1)b)x)}, q{(?1)c(a|b)}) {
            my %o = %{optimization(qr/$p/)};
            print join(q{,}, $o{minlen}, map { $_ // q{-} }
                       @o{qw(anchored floating stclass)}), q{ };
        }
    }, stderr => 1),
       '2,(,),- 3,a,bc,- 3,z,w,ANYOFM[xy] 2,-,x,- 2,-,x,- 3,c,-,ANYOF[ab] ',
       'other recursive patterns keep all that the search goes by');

    # A lookbehind can go back over text, so a call in one is followed
    # whether or not text comes before it. These do not lead back to
    # themselves, however many there are.
    is(runperl(prog => q{
        use re qw(optimization);
        my $calls = q{(?&one)} x 17;
        for my $p (qq{(?<=$calls)needle(?(DEFINE)(?<one>a))},
                   q{(?<=(?2))x(a(?1)?b)(?(DEFINE)(c))}) {
            my %o = %{optimization(qr/$p/)};
            print join(q{,}, $o{minlen}, map { $_ // q{-} }
                       @o{qw(anchored floating)}), q{ };
        }
    }, stderr => 1), '6,needle,- 3,xa,b ',
       'nor do calls in a lookbehind that lead nowhere take any of it');
}

# With /ii a letter that is in a longer fold can take a third of a character,
# as in the first character of "\x{1E9A}", which folds to "a\x{2BE}". A fold can
# go on through a call, so the least length of a group that is called is
# rounded down to whole characters, and that of the lookbehind itself up. The
# commit shows which subjects are too short to try a start in.
{
    use re 'nurex';
    no warnings 'regexp';

    my @nines = map { '9' x $_ } 0 .. 3;
    utf8::upgrade($_) for @nines;
    for my $case (['(?1)',      'a',   0],
                  ['(?1)(?1)',  'a',   0],
                  ['(?1){3}',   'ss',  0],
                  ['(?1)',      'sss', 1],
                  ['d(?1)',     'a',   1],
                  ['(?1)s',     'a',   1],

    # A letter that is in no longer fold takes a whole character
                  ['(?1)',      'd',   1],
                  ['(?1)(?1)',  'd',   2],
                  ['(?1)',      'dd',  2],
                  ['(?1)(?1)',  'sd',  2],
                  ['ss(?1)',    'd',   2],
                  ['\w\w(?1)', 'a',   2],
                  ['[b-d](?1)', 'd',   2],

    # So does every letter without /ii
                  ['(?-i:s)(?1)',  '(?-i:s)',  2],
                  ['(?^i:s)(?1)',  '(?^i:s)',  2])
    {
        my ($body, $group, $least) = @$case;
        my $pattern = "(?ii)(?<=(*COMMIT)$body)|\\z(?(DEFINE)($group))";
        my @tried = grep { $nines[$_] !~ /$pattern/ } 0 .. 3;
        is("@tried", join(' ', $least .. 3),
           "/$body/ with ($group) under /ii has the least length $least");
    }
    for my $case (['(?1)', 'a', 1], ['(?1)(?1)', 'ss', 4], ['(?1)', 'sss', 3]) {
        my ($body, $group, $least) = @$case;
        my $pattern = "(?<=(*COMMIT)$body)|\\z(?(DEFINE)($group))";
        my @tried = grep { ('9' x $_) !~ /$pattern/ } 0 .. 5;
        is("@tried", join(' ', $least .. 5),
           "/$body/ with ($group) has the least length $least");
    }

    # A lookbehind finds the same text as without the commit.
    for my $case (['(?<=(?1))x(?(DEFINE)(ss))',       "\x{DF}x",     '1,2'],
                  ['(?<=(?1)(?1))x(?(DEFINE)(s))',    "\x{DF}x",     '1,2'],
                  ['(?<=(?1)\x{2BE})x(?(DEFINE)(a))', "\x{1E9A}x",   '1,2'],
                  ['(?<=(?1)(?1))x(?(DEFINE)(d))',    'Ddx',         '2,3'],
                  ['(?<=(?1)(?1))x(?(DEFINE)(d))',    'dx',          'no match'],
                  ['(?<!(?1)(?1))x(?(DEFINE)(d))',    'dx',          '1,2'])
    {
        my ($pattern, $subject, $expect) = @$case;
        utf8::upgrade($subject);
        my $got = $subject =~ /(?ii)$pattern/ ? "$-[0],$+[0]" : 'no match';
        is($got, $expect, "/$pattern/ii: $expect");
    }
}

# A byte pattern on a byte string has the byte rules under /d, and no character
# has a longer fold there, so each letter of a lookbehind takes one character.
# The code block shows where the lookbehind starts: it runs once for each
# distance from the end. No body matches a 9, so every start is tried.
{
    use re 'nurex';
    no warnings 'regexp';

    my @starts;
    my $starts_of = sub {
        my ($body, $pattern_utf8, $subject_utf8) = @_;
        my $pattern = "(?ii)^9{6}(?<=(?{ push \@starts, 6 - pos })$body)";
        my $subject = '9' x 6;
        utf8::upgrade($pattern) if $pattern_utf8;
        utf8::upgrade($subject) if $subject_utf8;
        use re 'eval';
        @starts = ();
        $subject =~ /$pattern/;
        return "@starts";
    };

    for my $case (
        # A body, its starts in a byte string, and those in any other
        ['aa',                 '2',      '2 1'],
        ['[a][a]',             '2',      '2 1'],
        ['ss',                 '2',      '2 1'],
        ["s\xDF",              '2',      '3 2 1'],
        ["\xDF",               '1',      '2 1'],
        ["[\xDF]",             '1',      '2 1'],
        ["(?:\xDF|a)",         '1',      '2 1'],
        ["\xDF{2}",            '2',      '4 3 2'],
        ["(*fc:\xDF)",         '1',      '2 1'],
        ["(*fc:[\xDFx])",      '1',      '2 1'],
        ['(*fc:[a-z]){3}',     '3',      '3 2 1'],
        ["[\xDFi]{3}",         '3',      '6 5 4 3 2 1'],
        ["(*fc:[\xDFi]){2}",   '2',      '4 3 2 1'],
        ["[\xD0-\xF0]",        '1',      '2 1'],
        ["[^9\xDF]{2}",        '2',      '2'],
        ['(?:ss|x)',           '2 1',    '2 1'],
        ['(?>s(*ACCEPT)k)sss', '5 4',    '5 4 3 2'],

        # Only the part under /d has the byte rules
        ["(?u:\xDF)\xDF",      '3 2',    '4 3 2'],
        ['(?u:aaa)aaa',        '6 5 4',  '6 5 4 3 2'],

        # These have the same lengths for every string
        ['(?u:aa)',            '2 1',    '2 1'],
        ["(?u:\xDF)",          '2 1',    '2 1'],
        ['(?a:aa)',            '2 1',    '2 1'],
        ['(?aa:aa)',           '2',      '2'],
        ['(?-i:aa)',           '2',      '2'],
        ['(?^i:aa)',           '2',      '2'],
        ['dd',                 '2',      '2'],

        # A property asks for the rules of Unicode in the whole pattern
        ['aa(?:\p{Lu}{0})',    '2 1',    '2 1'],
    ) {
        my ($body, $byte, $wide) = @$case;
        my $name = $body =~ s/\xDF/\\xDF/gr;
        is($starts_of->($body, 0, 0), $byte, "starts of /(?<=$name)/ii in a byte string");
        is($starts_of->($body, 0, 1), $wide, "... in a UTF-8 string");
        is($starts_of->($body, 1, 0), $wide, "... in a byte string for a UTF-8 pattern");
    }

    # A cut shows it without a code block.
    for my $case (
        ['(?<=(*COMMIT)aa)|\z',                  "a",       '1,1'],
        ["(?<=(*COMMIT)s\xDF)|\\z",              "s",       '1,1'],
        ["^a\xDF(?<=(*COMMIT)\xDF)",             "a\xDF",   '0,2'],
        ["^a\xDF(?<=(*COMMIT)[\xDF])",           "a\xDF",   '0,2'],
        ["^a\xDF(?<=(*COMMIT)(*fc:\xDF))",       "a\xDF",   '0,2'],
        ["^a\xDF(?<=(*COMMIT)(?1))|(?!)(\xDF)",  "a\xDF",   '0,2'],
        ["^a\xDF(?(?<=(*COMMIT)\xDF)|x)",        "a\xDF",   '0,2'],
        ["^aa(?<!(*COMMIT)\xDF)",                "aa",      '0,2'],
        ['^(?:.(?<!(*COMMIT)aa))+',              "sts",     '0,3'],
    ) {
        my ($pattern, $subject, $want) = @$case;
        my $got = $subject =~ /(?ii)$pattern/ ? "$-[0],$+[0]" : 'no match';
        is($got, $want, "/" . ($pattern =~ s/\xDF/\\xDF/gr) . "/ii on a byte string");
    }
}

{
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {},
use re qw(eval optimization);
our ($returned, $runs);
my @errors;

# Each has the least length of a match. The block does not run with less.
for my $case ([q{(?=(??{ $returned })c)cc}, 2], [q{(?=(**{ $returned })c)cc}, 2],
              [q{(*fc:(?=(??{ $returned })s)s\w+s)}, 1],
              [q{(*fc:(?=(**{ $returned })s)s\w+s)}, 1],
              [q{(?&g)cc(?(DEFINE)(?<g>(??{ $returned })))}, 2]) {
    my ($pattern, $least) = @$case;
    my $rx = qr/$pattern/iiu;
    for my $subject ('x', 'xy') {
        my $runs = length $subject >= $least;
        $returned = '(';
        my $lived = eval { $subject =~ $rx; 1 };
        push @errors, "$pattern on '$subject' did not die" if $runs && ($lived || $@ !~ /Unmatched \(/);
        push @errors, "$pattern on '$subject' died" if !$runs && !$lived;
        $returned = '(*COMMIT:tag)';
        local $REGERROR = 'unset';
        push @errors, "$pattern on '$subject' has the wrong tag"
            if $subject =~ $rx || $REGERROR ne ($runs ? 'tag' : 'unset');
    }
}

for my $case (
    ['a(*:x)bc',                       'ab',     'x', 1],
    ['(?:a(*PRUNE:X)bc|y(*PRUNE:Y)z)',  'axy',    'Y', 1],
    ['(?&g)cc(?(DEFINE)(?<g>a(*:g)b))', 'a',      'g', 1],
    ['(?<=x(*:m)y)zz',                 'xy',     'm', 0],
    ['b(*:direct)cc|(?<=(?&g))zz(?(DEFINE)(?<g>xyz(*:behind)w))',
                                       'xyzw',   'behind', 0],
    ['w(?&g)zz(?(DEFINE)(?<g>(?<=xyz(*:through)w)))',
                                       'xyzw',   'through', 1],
    ['abc(?(DEFINE)(?<g>a(*:g)b))',     'a',      1,   3],
) {
    my ($pattern, $subject, $name, $minlen) = @$case;
    my $rx = qr/$pattern/;
    local $REGERROR = 'unset';
    push @errors, "$pattern on '$subject' lost $name"
        if $subject =~ $rx || $REGERROR ne $name;
    push @errors, "$pattern did not retain the safe minimum $minlen"
        if optimization($rx)->{minlen} != $minlen;
}

$runs = 0;
my $pure = qr/(?{ ++$runs })cc/;
'x' =~ $pure;
push @errors, 'plain code changed the minimum'
    if $runs || optimization($pure)->{minlen} != 2;
print @errors ? join("\n", @errors) . "\n" : "ok\n";
PROG
                  'the least length preserves named verbs and deferred patterns');
}

{
    local $ENV{PERL_NUREX} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {},
use re qw(optimization);
require './test.pl';
watchdog(30);
my $groups = 40;
my $pattern = '(?(DEFINE)((*:name)a)';
for my $group (2 .. $groups) {
    my $length = 2 ** ($groups - $group);
    my $call = '(?' . ($group - 1) . ')';
    my $long = $length >= 16384
        ? '(?:x{16384}){' . int($length / 16384) . '}' : 'x{' . $length . '}';
    $pattern .= "($long$call|$call)";
}
$pattern .= ")z(?$groups)";
my $rx = qr/$pattern/;
watchdog(0);
print "ok\n" if optimization($rx)->{minlen} == 1;
PROG
                  'the least length through a chain of calls');
}

# The same without a call. The length is that of the pattern as written,
# whatever the compiler makes of it, and even if it can tell that no fold
# makes the text any shorter.
{
    use re 'nurex';
    no warnings 'regexp';

    my @nines = map { '9' x $_ } 0 .. 3;
    utf8::upgrade($_) for @nines;
    my $lengths = sub {
        my ($body) = @_;
        my $pattern = "(?ii)(?<=(*COMMIT)$body)|\\z";
        return join ' ', grep { $nines[$_] !~ /$pattern/ } 0 .. 3;
    };
    for my $case (['aaa',                       '1 2 3'],
                  ['ddd',                       '3'],
                  ['aad',                       '2 3'],
                  ['[a-c]{3}',                  '1 2 3'],
                  ['[b-d]{3}',                  '3'],
                  ['(?:a|b)(?:a|b)(?:a|b)',     '1 2 3'],
                  ['(?:aaa|ddd)',               '1 2 3'],
                  ['(?-i:aaa)',                 '3'],
                  ['(?aa:aaa)',                 '3'],

    # A named set takes a whole character
                  ['\p{Lu}{3}',                 '3'],

    # In (*fold_classes:...) only written characters are looked at
                  ['(*fc:[b-d]{3})',            '3'],
                  ['(*fc:[a-c]{3})',            '1 2 3'],
                  ['(*fc:\s{3})',               '1 2 3'],
                  ['(*fc:[\s]{3})',             '1 2 3'],
                  ['(*fc:(?[ \w & [d] ]){3})',  '1 2 3'],
                  ['(*fc:(?[ [a-d] - [a] ]){3})', '3'],
                  ['(*fc:(?[ [d] | [\N{U+64.64}] ]){3})', '3'],

    # A sequence is no such character. A test for one letter whose members
    # are all taken away still counts.
                  ['(*fc:(?[ [\N{U+64.64}] ]))', '2 3'],
                  ['(*fc:(?[ [\N{U+64.64}] - [d] ]))', '2 3'],
                  ['(*fc:(?[ [\N{U+64.64}d] - [d] ]))', '1 2 3'],
                  ['(*fc:(?[ [\N{U+64.64}\x{DF}] - [\x{DF}] ]))', '1 2 3'],

    # A \P{} that excludes only sequences has every character. The complement
    # of that has no test for one character, but that of \w has one.
                  ['(*fc:(?[ [\N{U+64.64}] + ![\P{na=KEYCAP DIGIT ONE}] ]))', '2 3'],
                  ['(*fc:(?[ [\N{U+64.64}] + [^\P{na=KEYCAP DIGIT ONE}] ]))', '2 3'],
                  ['(*fc:(?[ [\N{U+64.64}] + ![\P{na=KEYCAP DIGIT ONE}d] ]))', '2 3'],
                  ['(*fc:(?[ [\N{U+64.64}] + !!![\P{na=KEYCAP DIGIT ONE}] ]))', '2 3'],
                  ['(*fc:(?[ [\P{na=KEYCAP DIGIT ONE}]'
                   . ' ^ [\P{na=KEYCAP DIGIT ONE}\N{U+66.66.69}] ])){2}', '2 3'],
                  ['(*fc:(?[ [\N{U+64.64}] + ![\w] ]))', '1 2 3'])
    {
        my ($body, $expect) = @$case;
        is($lengths->($body), $expect, "/$body/ii needs one of these lengths: $expect");
    }

    # An ordinary lookbehind matches as before, and a search keeps its filters.
    for my $case (['(?<=aaa)b',     'xaaAb', '4,5'],
                  ['(?<=aaa)b',     'aab',   'no match'],
                  ['(?<!aaa)b',     'aaab',  'no match'],
                  ['(?<=[a-c]{3})b', 'cabb', '3,4'],
                  ['(?<=ss)b',      "\x{DF}b", '1,2'],
                  ['(?<=\x{DF})b',  'ssb',   '2,3'])
    {
        my ($pattern, $subject, $expect) = @$case;
        utf8::upgrade($subject);
        my $got = $subject =~ /(?ii)$pattern/ ? "$-[0],$+[0]" : 'no match';
        is($got, $expect, "/$pattern/ii: $expect");
    }
    is(runperl(prog => q{
        use re qw(nurex optimization);
        for my $p (q{(?<=aaa)bbb}, q{aaabbb(?<=bbb)}) {
            my %o = %{optimization(qr/(?ii)$p/)};
            print qq{$o{minlen} };
        }
    }, stderr => 1), '3 6 ', 'the least length of the match is as before');
    {
        my $warned = '';
        local $SIG{__WARN__} = sub { $warned .= "@_" };
        use warnings;
        my $rx = eval { qr/(?ii)(?<=(aaa))b/ };
        $rx = eval { qr/(?ii)(?<=((*fc:[^t])))b/ };
        is($warned, '', 'one third for a letter does not make the length variable');
    }
}

# The operators of a (?[ ]) work on texts of whole characters, but each sequence
# in one is measured as it is written.
{
    use re 'nurex';
    no warnings 'regexp';

    for my $case (['(?ii)(?[ [\N{U+61.61}] ])',         '1 2 3'],
                  ['(?ii)(?[ [\N{U+61.61}] ]){2}',      '2 3'],
                  ['(?ii)(?[ [\N{U+61.61}] - [x] ])',   '1 2 3'],
                  ['(?ii)(?[ [\N{U+61.61}] | [\N{U+62.62}] ])', '1 2 3'],

    # No longer fold has these letters
                  ['(?ii)(?[ [\N{U+64.64}] ])',         '2 3'],
                  ['(?aaii)(?[ [\N{U+73.73}] ])',       '2 3'],

    # Under other modifiers a sequence has only texts of its own length. The
    # texts are compared if the operands differ in that.
                  ['(?[ [\N{U+61.61}] ])',              '2 3'],
                  ['(?ii)(?[ (?^:(?[ [\N{U+61.61}] ])) ])', '2 3'],
                  ['(?ii)(?[ [\N{U+61.61}] | (?^:(?[ [\N{U+62.62}] ])) ])', '2 3'],
                  ['(?[ (?^ii:(?[ [\N{U+61.61}] ])) ])', '1 2 3'],

    # The test for one character still counts if its members are all taken
    # away. A sequence by itself has no such test.
                  ['(?ii)(?[ [\N{U+64.64}d] - [d] ])',  '1 2 3'],
                  ['(?[ [\N{U+64.64}d] - [d] ])',       '1 2 3'],
                  ['(?[ [\N{U+64.64}] | ([a] & [b]) ])', '1 2 3'],
                  ['(?[ [\N{U+64.64}] - [d] ])',        '2 3'],
                  ['(?[ [\N{U+64.64}] ])',              '2 3'],

    # One character can have the fold of a sequence. It is a member of the test
    # then, whatever modifiers the other operands have.
                  ['(?ii)(?[ \N{U+73.73} - \p{Any} ])', '1 2 3'],
                  ['(?ii)(?[ (\N{U+73.73} + (?^iiaa:(?[ \N{U+61.62} ]))) - \p{Any} ])', '1 2 3'],
                  ['(?ii)(?[ ((?^iiaa:(?[ \N{U+61.62} ])) + \N{U+73.73}) - \p{Any} ])', '1 2 3'],
                  ['(?ii)(?[ (\N{U+73.73} ^ (?^i:(?[ \N{U+61.62} ]))) - \p{Any} ])',    '1 2 3'],
                  ['(?ii)(?[ (\N{U+73.73} - (?^:(?[ \N{U+61.62} ]))) - \p{Any} ])',     '1 2 3'],
                  ['(?ii)(?[ (\N{U+66.66.69} + (?^iiaa:(?[ \N{U+61.62} ]))) - \p{Any} ])', '1 2 3'],
                  ['(?ii)(?[ (\N{U+73.73} & (?^iiaa:(?[ [z] + \N{U+73.73} ]))) - \p{Any} ])', '1 2 3'],

    # None has it here, or not under the modifiers where it is written
                  ['(?ii)(?[ (\N{U+61.62} + (?^iiaa:(?[ \N{U+61.62} ]))) - \p{Any} ])', '2 3'],
                  ['(?ii)(?[ (\N{U+61.62} + (?^iiaa:(?[ \N{U+73.73} ]))) - \p{Any} ])', '2 3'],
                  ['(?ii)(?[ (\N{U+61.61.61} + (?^iiaa:(?[ \N{U+62.62.62} ]))) - \p{Any} ])', '3'],

    # The letters of a sequence are thirds of a character if no operand has a
    # sequence under other modifiers. One that an operator took away has no say.
                  ['(?ii)(?[ \N{U+73.73} ]){3}', '2 3'],
                  ['(?ii)(?[ \N{U+73.73} + ([s] & (?^iiaa:(?[ \N{U+61.62} ]))) ]){3}', '2 3'],
                  ['(?ii)(?[ ((?^:(?[ \N{U+61.62} ])) & [z]) + \N{U+73.73} ]){3}',      '2 3'],
                  ['(?ii)(?[ \N{U+73.73} - ((?^i:(?[ \N{U+61.62} ])) & [z]) ]){3}',     '2 3'],
                  ['(?ii)(?[ \N{U+73.73} + (?^iiaa:(?[ \N{U+61.62} ])) ]){3}',          '3'],
                  ['(?ii)(?[ \N{U+73.73} - (?^iiaa:(?[ \N{U+61.62} ])) ]){3}',          '3'],
                  ['(?ii)(?[ (\N{U+73.73} - (?^iiaa:(?[ \N{U+61.62} ]))) + \N{U+73.73} ]){3}', '3'])
    {
        my ($body, $expect) = @$case;
        my $pattern = "(?<=(*COMMIT)$body)|\\z";
        is(join(' ', grep { ('9' x $_) !~ /$pattern/ } 0 .. 3), $expect,
           "/$body/ in a lookbehind needs one of these lengths: $expect");
    }

    # What an ordinary lookbehind matches does not change.
    for my $case (['(?<=(?[ [\N{U+61.61}] ]))b',        'xaab',  '3,4'],
                  ['(?<=(?[ [\N{U+61.61}] ]))b',        'ab',    'no match'],
                  ['(?<=(?[ [\N{U+64.64}d] - [d] ]))b', 'ddb',   '2,3'],
                  ['(?<=(?[ [\N{U+64.64}d] - [d] ]))b', 'db',    'no match'],
                  ['(?<!(?[ [\N{U+64.64}d] - [d] ]))b', 'ddb',   'no match'])
    {
        my ($pattern, $subject, $expect) = @$case;
        for my $flags ('', '(?ii)') {
            my $got = $subject =~ /$flags$pattern/ ? "$-[0],$+[0]" : 'no match';
            is($got, $expect, "/$flags$pattern/: $expect");
        }
    }

    # Two arms that are the same once they are compiled, but have different
    # least lengths. The shorter one calls the group at the position where a
    # call of it is already open.
    {
        my @arms = map "(?<=(?=(?1))$_)",
                       '(?[ [\N{U+64.64}] ])', '(?[ [\N{U+64.64}d] - [d] ])';
        for my $either (join('|', @arms), join('|', reverse @arms)) {
            my $pattern = "\\A9(?:$either)\\z(?(DEFINE)((?1)))";
            my $died = !eval { '9' =~ /$pattern/; 1 };
            ok($died && $@ =~ /^Infinite recursion in regex/,
               "/$pattern/ dies with Infinite recursion");
        }
    }
}

# An ACCEPT ends an atomic group, a possessive repeat, a lookaround or a call
# early, and what comes after that goes on from where the ACCEPT was. In
# ((?>(*ACCEPT)a)(?1)) the group calls itself without taking the 'a' first.
{
    use re 'nurex';
    no warnings 'regexp';

    my $outcome = sub {
        my ($pattern, $subject) = @_;
        my $result = eval {
            $subject =~ /$pattern/ ? "$-[0],$+[0]" : 'no match';
        };
        return $result if defined $result;
        return $@ =~ /^Infinite recursion in regex at / ? 'dies' : $@;
    };

    for my $part ('(?>(*ACCEPT)a)',
                  '(?>(?:a|(*ACCEPT))b)',
                  '(?>(*ACCEPT)a){2}',
                  '(*asr:(*ACCEPT)a)',
                  '(?:(*ACCEPT)a)++',
                  '(?:(*ACCEPT)a){2}+',
                  '(?:(?>(*ACCEPT)a)|ab)',
                  '(?:(*ACCEPT)a)?+',
                  '(?=(*ACCEPT)a)',
                  '(?<=(*ACCEPT)a)',
                  '(?(?=(*ACCEPT)a)|b)',
                  '(?2)(?(DEFINE)((*ACCEPT)a))',
                  '(?2)(?(DEFINE)((?>(*ACCEPT)a)))')
    {
        my $pattern = "(?1)xyz(?(DEFINE)($part(?1)))";
        for my $subject ('', 'b') {
            is($outcome->($pattern, $subject), 'dies',
               "/$pattern/ on '$subject' dies with Infinite recursion");
        }
    }

    # The text in front of the ACCEPT is still needed, and so is any that
    # comes after the group.
    for my $case (['(?1)xyz(?(DEFINE)((?>b(*ACCEPT)a)(?1)))', 'b',    'no match'],
                  ['(?1)xyz(?(DEFINE)((?>(*ACCEPT)a)b(?1)))', 'b',    'no match'],
                  ['(?1)xyz(?(DEFINE)((?!(*ACCEPT)a)(?1)))',  'b',    'no match'],
                  ['(?1)xyz(?(DEFINE)((?>(*ACCEPT)a)))',      'axyz', '1,4'],
                  ['(?>b(*ACCEPT)a)c',                        'abc',  '1,3'],
                  ['(?>b(*ACCEPT)a)c',                        'b',    'no match'],
                  ['(?:b(*ACCEPT)a)++c',                      'bc',   '0,2'])
    {
        my ($pattern, $subject, $expect) = @$case;
        is($outcome->($pattern, $subject), $expect,
           "/$pattern/ on '$subject': $expect");
    }

    # An attempt also has to be made if all that it does is report a name.
    for my $part ('(?>(*ACCEPT)a)', '(*asr:(*ACCEPT)a)', '(?:(*ACCEPT)a)++') {
        my $pattern = "(?1)xyz(?(DEFINE)($part(*FAIL:name)))";
        our $REGERROR;
        local $REGERROR;
        ok('' !~ /$pattern/, "/$pattern/ does not match the empty string");
        is($REGERROR, 'name', '... and reports the name');
    }
}

# With an anchor that every path goes through, only the starts that it allows
# are tried. An ACCEPT in front of the anchor can end the match without it. It
# makes no difference that the "ss" can be matched by one sharp s.
{
    use re 'nurex';
    for my $flags ('', 'ii') {
        for my $part ('(?:(?=b)(*ACCEPT)|)', '(?:|(?=b)(*ACCEPT))',
                      '(?:(?=b)(*ACCEPT:name)|)')
        {
            my $pattern = "(?$flags)$part^s[s]";
            ok('ab' =~ /$pattern/ && $-[0] == 1 && $+[0] == 1,
               "/$pattern/ matches 'ab' at 1");
        }
        ok('ab' !~ /(?$flags)(?:(?=b)|)^s[s]/, "but not without the ACCEPT");
        ok("a\nss" =~ /(?$flags)(?:(?=b)(*ACCEPT)|)(?m:^)s[s]/ && $-[0] == 2,
           'and the anchor can still match');
    }
}

# A verb in front of the anchor can end the search, or leave a name, at a start
# that the anchor does not allow. Such a start has to be tried as well.
{
    use re qw(nurex eval);
    our $REGERROR;

    my $outcome = sub {
        my ($pattern, $subject) = @_;
        local $REGERROR;
        return "$-[0],$+[0]" if $subject =~ /$pattern/;
        return $REGERROR eq '1' ? 'no match' : "no match, $REGERROR";
    };

    # The first group of patterns ends the search in front of the second line.
    # The others leave the name "seen" at the end of the subject.
    for my $case (['(?:(?=a)(*COMMIT)|)(?m:^)s[s]',           "ba\nss", 'no match'],
                  ['(?:(?=a)(*COMMIT:seen)|)(?m:^)s[s]',      "ba\nss", 'no match, seen'],
                  ['(?:(?=a\ns(*SKIP)x)|)(?m:^)s[s]',         "ba\nss", 'no match'],
                  ['(?1)(?m:^)s[s](?(DEFINE)((?=a)(*COMMIT)|))', "ba\nss", 'no match'],

                  ['(*PRUNE:seen)^(*FAIL:n)s[s]',             'ab', 'no match, seen'],
                  ['(*MARK:seen)^(*FAIL:n)s[s]',              'ab', 'no match, seen'],
                  ['(?=(*PRUNE:seen))^(*FAIL:n)s[s]',         'ab', 'no match, seen'],
                  ['(?!b(*FAIL:seen))^(*FAIL:n)s[s]',         'ab', 'no match, seen'],
                  ['(?1)^(*FAIL:n)s[s](?(DEFINE)((*PRUNE:seen)))', 'ab', 'no match, seen'],
                  ['(?=(??{"(*PRUNE:seen)"}))^(*FAIL:n)s[s]', 'ab', 'no match, seen'])
    {
        my ($part, $subject, $expect) = @$case;
        (my $shown = $subject) =~ s/\n/\\n/;
        for my $flags ('', 'ii') {
            is($outcome->("(?$flags)$part", $subject), $expect,
               "/(?$flags)$part/ on '$shown': $expect");
        }
    }

    # Other verbs only end the attempt, which cannot match in any case.
    for my $part ('(?:(?=a)(*PRUNE)|)', '(?:(?=a)(*THEN)|)', '(?:(?=a)(*FAIL)|)') {
        is($outcome->("(?ii)$part(?m:^)s[s]", "ba\nss"), '3,5',
           "/(?ii)$part(?m:^)s[s]/ can match on the second line");
    }
    is(runperl(prog => q{
        use re qw(nurex optimization);
        for my $p (q{^s[s]}, q{(*PRUNE)^s[s]}, q{(?=a(*THEN)b|)^s[s]},
                   q{^(*PRUNE:n)s[s]}, q{^(*COMMIT)s[s]}, q{(?1)^s[s]((*PRUNE))},
                   q{(*PRUNE:n)^s[s]}, q{(*COMMIT)^s[s]}) {
            print optimization(qr/(?ii)$p/)->{q{anchor SBOL}};
        }
    }, stderr => 1), '11111100',
       'the anchor is used if no such verb comes before it');
}

# The name of an ACCEPT that is reached counts for a failed search, also if
# the ACCEPT cannot end anything there. That is so in the middle of a fold,
# and at the end of a script run with letters of two scripts.
{
    use re 'nurex';
    our ($REGMARK, $REGERROR);
    my $sharp_s = "\x{df}b";
    my $scripts = "a\x{430}";
    utf8::upgrade($sharp_s);

    for my $case (['(?ii)(?=s(*ACCEPT:name))ab',         $sharp_s],
                  ['(?ii)(?!s(*ACCEPT:name))ab',         $sharp_s],
                  ['(?ii)(?<=s(*ACCEPT:name))ab',        $sharp_s],
                  ['(?ii)(s(*ACCEPT:name)x)ab',          $sharp_s],
                  ['(?ii)s(*ACCEPT:name)x',              $sharp_s],
                  ['(?ii)(?>(s(*ACCEPT:name)))ab',       $sharp_s],
                  ['(?ii)(*sr:s(*ACCEPT:name))ab',       $sharp_s],
                  ['^(*sr:..(*ACCEPT:name))',            $scripts],
                  ['^(?=(*sr:..(*ACCEPT:name)))',        $scripts])
    {
        my ($pattern, $subject) = @$case;
        local ($REGMARK, $REGERROR);
        ok($subject !~ /$pattern/ && $REGERROR eq 'name',
           "/$pattern/ fails and reports the name");
    }

    # It does not count for a match on another path, or if the ACCEPT is not
    # reached.
    {
        local ($REGMARK, $REGERROR);
        ok($sharp_s =~ /(?ii)(*MARK:first)(?:(?=s(*ACCEPT:name))|)ss/
           && $REGMARK eq 'first', 'a match reports the name on its path');
        ok($scripts =~ /^(*MARK:first)(?:(*sr:..(*ACCEPT:name))|.)/
           && $REGMARK eq 'first', '... and with a script run');
        ok($sharp_s !~ /(?ii)(*MARK:first)(?1)ab(?(DEFINE)((s)(*ACCEPT:name)))/
           && $REGERROR eq 'first', 'a group cannot close in front of the ACCEPT');
    }

    # An ACCEPT without a name leaves the one before it.
    {
        local ($REGMARK, $REGERROR);
        ok($sharp_s !~ /(?ii)(*MARK:first)(?=s(*ACCEPT))ab/
           && $REGERROR eq 'first', 'an ACCEPT without a name');
    }
}

{
    use re 'nurex';
    my $subject = "\N{LATIN SMALL LETTER SHARP S}";
    my $got = $subject =~ /(?ii)(?:\Gb|[s])(?:\Gb|[s])/ ? "$-[0],$+[0]" : 'no match';
    is($got, '0,1', '\\G in unused arms allows a fold across the other arms');

    pos($subject) = 1;
    ok($subject !~ /(?ii)[s]\G[s]/, '\\G needs a position between characters');

    $subject .= 'x';
    for my $case (['[s][s]\Gx',         1, '0,2'],
                  ['s*\Gx',             1, '0,2'],
                  ['(?:\xDF|s)+\Gx',    1, '0,2'],
                  ['\G(?<=[s][s])x',    1, '1,2'],
                  ['(?<=[s][s]\G)x',    1, '1,2'],
                  ['(?<=\G[s][s])x',    0, '1,2'])
    {
        my ($pattern, $start, $want) = @$case;
        pos($subject) = $start;
        $got = $subject =~ /(?ii)$pattern/g ? "$-[0],$+[0]" : 'no match';
        is($got, $want, "/$pattern/iig from pos $start on sharp s and x");
    }

    $subject = "x\N{LATIN SMALL LETTER SHARP S}";
    pos($subject) = 1;
    ok($subject !~ /(?ii)(*COMMIT)\G[s][s]/, 'a commit before \\G can end the search');
}

# The name of a (*THEN) counts for a failed search from when it is passed,
# as the name of a (*PRUNE) does. It need not be backed into.
{
    use re 'nurex';
    our ($REGMARK, $REGERROR);

    for my $case (
        # What the (*THEN) is in has ended
        ['(?>a(*THEN:n))b',               'n'],
        ['(?=a(*THEN:n))b',               'n'],
        ['(?!a(*THEN:n))b',               'n'],
        ['(?<=a(*THEN:n))b',              'n'],
        ['(?:a(*THEN:n))++b',             'n'],
        ['^(?>a(*MARK:k))(?>a(*THEN:n))b', 'n'],

        # Another verb is backed into first
        ['a(*THEN:n)(*PRUNE)b',           'n'],
        ['a(*THEN:n)(*SKIP)b',            'n'],
        ['a(*THEN:n)(*COMMIT)b',          'n'],

        # The last name counts
        ['a(*THEN:n)(*MARK:k)b',          'k'],
        ['a(*THEN:n)(*FAIL:k)b',          'k'],
        ['a(*THEN:n)(*PRUNE:k)b',         'k'],
        ['a(*MARK:k)(*THEN:n)b',          'n'],
        ['^(?:a(*THEN:n)b|a(*THEN:k)c)',  'k'],

        # Without another verb, or not passed at all
        ['a(*THEN:n)b',                   'n'],
        ['(?>b(*THEN:n)|a)(*FAIL)',       '1'],
    ) {
        my ($pattern, $name) = @$case;
        local ($REGMARK, $REGERROR);
        ok('aac' !~ /$pattern/ && $REGERROR eq $name,
           "/$pattern/ fails and reports $name");
    }

    # A match reports the name on its path, or 1.
    for my $case (['^(?:a(*THEN:n)b|a(*MARK:k)a)', 'k'],
                  ['^a(*THEN:n)a',                 'n'],
                  ['^(?:a(*THEN:n)b|a)a',          '1'])
    {
        my ($pattern, $name) = @$case;
        local ($REGMARK, $REGERROR);
        ok('aac' =~ /$pattern/ && $REGMARK eq $name && !$REGERROR,
           "/$pattern/ matches and reports $name");
    }
}

# Backing into a (*SKIP) without a name leaves the last name that was
# passed. It need not be that of a (*MARK).
{
    use re 'nurex';
    our ($REGMARK, $REGERROR);

    for my $case (
        ['^b(*MARK:k)(*PRUNE:m)(*SKIP)a',      'm'],
        ['^b(*MARK:k)(*COMMIT:m)(*SKIP)a',     'm'],
        ['^b(*MARK:k)(*THEN:m)(*SKIP)a',       'm'],
        ['^b(*MARK:k)(?=(*PRUNE:m))(*SKIP)a',  'm'],
        ['^b(*MARK:k)(?=(*ACCEPT:m))(*SKIP)a', 'm'],
        ['^b(*MARK:k)(*SKIP)(*FAIL:m)',        'm'],
        ['^b(*MARK:k)(*SKIP)a',                'k'],
        ['^b(*SKIP)(*MARK:k)a',                'k'],
        ['^b(*PRUNE:m)(*SKIP)a',               'm'],

        # With a name it counts as passing that mark again.
        ['^b(*MARK:k)(*PRUNE:m)(*SKIP:k)a',    'k'],
        ['^b(*MARK:k)(*PRUNE:m)(*SKIP:m)a',    'm'],
    ) {
        my ($pattern, $name) = @$case;
        local ($REGMARK, $REGERROR);
        ok('bx' !~ /$pattern/ && $REGERROR eq $name,
           "/$pattern/ fails and reports $name");
    }

    # The search still goes on at the same place, and a match reports the
    # name on its path, or 1.
    for my $case (['b(*MARK:k)(*PRUNE:m)(*SKIP)a|x',          1, '1'],
                  ['b(*MARK:k)x(*MARK:l)(*SKIP:k)a|b|x',      1, '1'],
                  ['b(*MARK:k)x(*PRUNE:m)(*SKIP)a|b|x|(*:e)', 2, 'e'],
                  ['b(*MARK:k)(*SKIP)x',                      0, 'k'],
                  ['b(*MARK:k)(*PRUNE:m)(*SKIP)x',            0, 'm'])
    {
        my ($pattern, $start, $name) = @$case;
        local ($REGMARK, $REGERROR);
        ok('bx' =~ /$pattern/ && $-[0] == $start && $REGMARK eq $name,
           "/$pattern/ matches at $start and reports $name");
    }
}

{
    use re qw(nurex optimization);
    our $REGERROR;
    my $subject = "\N{LATIN SMALL LETTER SHARP S}";
    utf8::upgrade($subject);

    for my $pattern ('s(*ACCEPT:m)', '(?=s(*ACCEPT:m))',
                     's(*PRUNE:m)', 's(*COMMIT:m)') {
        my $rx = qr/(?ii)$pattern/;
        local $REGERROR;
        ok($subject !~ $rx && $REGERROR eq 'm',
           "/$pattern/ii reports the name reached in the fold");
    }

    for my $pattern ('s(*MARK:m)', 's(*FAIL:m)', 'b(*ACCEPT:m)') {
        my $rx = qr/(?ii)$pattern/;
        local $REGERROR;
        ok($subject !~ $rx && $REGERROR eq '1',
           "/$pattern/ii reaches no name in a fold");
        ok(!optimization($rx)->{pending_fold},
           "/$pattern/ii needs no pending folds");
    }

    # A cut without a name can only end an attempt that fails anyway, if there
    # is no other way and no other start to try.
    for my $pattern ('s(*PRUNE)', 's(*THEN)', 's(*PRUNE)(*MARK:m)',
                     's(*THEN)|\w', '(?:\W|s(*THEN))\w',
                     '^s(*COMMIT)', '\Gs(*COMMIT)', 'b(*COMMIT)|(*MARK:m)',
                     's|b(*COMMIT)', '(s)(*COMMIT)|') {
        my $rx = qr{(?ii)$pattern};
        ok(!optimization($rx)->{pending_fold},
           "\/$pattern\/ii needs no pending folds");
    }
}

# A letter can take a part of the fold of one character, and a cut behind it
# is then passed inside that fold. It acts there like anywhere else, also if
# nothing in the pattern can take the rest of the fold.
{
    use re qw(nurex eval);

    my $sharp_s = "\x{DF}";
    my $ffi     = "\x{FB03}";
    my $iota    = "\x{390}";    # folds to U+3B9 U+308 U+301

    # The offsets of the first match, or of all of them
    my $offsets = sub {
        my ($rx, $subject, $all) = @_;
        my @found;
        while ($subject =~ /$rx/g) {
            push @found, "$-[0],$+[0]";
            last if !$all || @found > 20;
        }
        return "@found" || 'none';
    };
    my $check = sub {
        my ($pattern, $subject, $want, $all) = @_;
        my $shown = ($all ? 'm//g with ' : '') . _q($pattern) . ' on '
                  . join ' ', map { sprintf '%X', ord } split //, $subject;

        my $rx = qr/$pattern/;
        utf8::upgrade(my $wide = $subject);
        is($offsets->($rx, $wide, $all), $want, "$shown: $want");
        return if !utf8::downgrade(my $bytes = $subject, 1);
        is($offsets->($rx, $bytes, $all), $want, "$shown as bytes: $want");
    };

    # These pass no cut in the fold, or one that ends nothing.
    for my $case (
        ['(?iiu)s(*THEN)|',                  $sharp_s,        '0,0'],
        ['(?iiu)s(*THEN)|(?{1})',            $sharp_s,        '0,0'],
        ['(?iiu)s(*SKIP)|',                  $sharp_s,        '0,0'],
        ['(?iiu)s(*SKIP:m)|',                $sharp_s,        '0,0'],
        ['(?iiu)(s)(*COMMIT)|',              $sharp_s,        '0,0'],
        ['(?iiu)s(?{1})(*COMMIT)|',          $sharp_s,        '0,0'],
        ['(?iiu)(?!s(*COMMIT))',             $sharp_s,        '0,0'],
        ['(?iiu)(?i:s)(*COMMIT)|',           $sharp_s,        '0,0'],
        ['(?iiaa)s(*COMMIT)|',               $sharp_s,        '0,0'],
        ['(?ii)ffi(*COMMIT)|',               $ffi,            '0,1'],
        ['(?iiu)s(*PRUNE)',                  $sharp_s . 's',  '1,2'],

        # The cut is reached here since other text could finish a fold.
        ['(?iiu)s(*COMMIT)\d?+',             $sharp_s . 's',  'none'],
        ['(?ii)\x{3B9}\x{308}(*COMMIT)|',    $iota,           'none'],
        ['(?iiu)s(*COMMIT)|a?',              $sharp_s,        'none'],
        ['(?iiu)[st](*COMMIT)|',             $sharp_s,        'none'],
        ['(?iiu)(?:s|t)(*COMMIT)|',          $sharp_s,        'none'],
        ['(?iiu)s{1,2}(*COMMIT)x|',          $sharp_s,        'none'],
        ['(?iiu)(?>s(*COMMIT))|',            $sharp_s,        '0,0'],
    ) {
        $check->(@$case);
    }

    # Nothing in these can take the rest of the fold.
    for my $case (
        ['(?iiu)s(*COMMIT)|',                    $sharp_s,        'none'],
        ['(?iiu)s(*COMMIT)|\G',                  $sharp_s,        'none'],
        ['(?iiu)s(*COMMIT)|(?{1})',              $sharp_s,        'none'],
        ['(?iiu)s(*PRUNE)|',                     $sharp_s,        '1,1'],
        ['(?iiu)s(*PRUNE)|(?{1})',               $sharp_s,        '1,1'],
        ['(?iiu)(?:s|\w)(*THEN)|\d',             $sharp_s,        'none'],
        ['(?iiu)(?:s|\w)(*THEN)',                $sharp_s,        'none'],
        ['(?iiu)(?=s(*COMMIT))|',                $sharp_s,        'none'],
        ['(?iiu)(?(?=.)s(*COMMIT))|',            $sharp_s,        'none'],
        ['(?iiu)(??{ "|\\\\w" })s(*PRUNE)',      $sharp_s . 's',  '1,2'],

        # A lookbehind tries the places where it can begin in turn
        ['(?ii)(?<=ff(*PRUNE)\b)',               "f\x{FB00}",     'none'],

        # The other starts are given up too
        ['(?iiu)s(*COMMIT)',                     $sharp_s . 's',  'none'],

        # Three letters, so two places inside the fold
        ['(?ii)f(*COMMIT)|',                     $ffi,            'none'],
        ['(?ii)ff(*COMMIT)|',                    $ffi,            'none'],
        ['(?ii)ff(*PRUNE)|',                     $ffi,            '1,1'],
        ['(?ii)\x{3B9}(*COMMIT)|',               $iota,           'none'],
        ['(?iiaa)\x{17F}(*COMMIT)|',             $sharp_s,        'none'],

        # Each match of a list
        ['(?iiu)s(*PRUNE)|\w',   "${sharp_s}sa$sharp_s", '1,2 2,3',  1],
        ['(?iiu)s(*COMMIT)|\w',  "sa${sharp_s}s",        '0,1 1,2',  1],
    ) {
        $check->(@$case);
    }

    for my $case (['(?iiu)s(*PRUNE)|\w',  "${sharp_s}XX$sharp_s"],
                  ['(?iiu)s(*COMMIT)|\w', "${sharp_s}sa$sharp_s"])
    {
        my ($pattern, $want) = @$case;
        (my $text = "${sharp_s}sa$sharp_s") =~ s/$pattern/X/g;
        is($text, $want, 's///g with ' . _q($pattern));
    }
}

# The name of a property that a program could define is looked up when the
# match gets to the test. If it is still not defined, the match dies, even if
# the rest of the pattern cannot match. At the end of the subject the test
# fails without the name, and a known member of a class decides first.
{
    use re 'nurex';

    my $died = qr/^Unknown user-defined property name/;
    my $run  = sub {
        my ($pattern, $subject) = @_;
        my $got = eval { $subject =~ /$pattern/ ? "$-[0],$+[0]" : 'no match' };
        return $got // ($@ =~ $died ? 'dies' : $@);
    };
    my $check = sub {
        for my $case (@_) {
            my ($pattern, $subject, $expected) = @$case;
            (my $shown = $subject) =~ s{([^ -\x7D])}{sprintf '\x{%x}', ord $1}ge;
            is($run->($pattern, $subject), $expected,
               "/$pattern/ on '$shown' with an undefined property: $expected");
        }
    };

    $check->(
        ['x\p{IsNurexAbsent}',               'abc', 'no match'],
        ['x\p{IsNurexAbsent}',               'x',   'no match'],
        ['\p{IsNurexAbsent}x',               '',    'no match'],
        ['\p{IsNurexAbsent}x',               'abx', 'dies'],
        ['[\p{IsNurexAbsent}a]x',            'ax',  '0,2'],
        ['[^\p{IsNurexAbsent}a]',            'a',   'no match'],
        ['a|\p{IsNurexAbsent}',              'ab',  '0,1'],
        ['ab\p{IsNurexAbsent}|cd',           'acd', '1,3'],
        ['(?=x)\p{IsNurexAbsent}',           'ab',  'no match'],
        ['\p{IsNurexAbsent}\z',              'ab',  'dies'],
        ['$\p{IsNurexAbsent}',               'b',   'no match'],
        ['(\p{IsNurexAbsent}x){0}ab(?=(?1))', 'ab', 'no match'],
    );

    # Required text, the least length, the first characters and the anchors
    # may only be used for what comes before the test.
    $check->(
        ['\p{IsNurexAbsent}x',               'abc', 'dies'],
        ['\p{IsNurexAbsent}*x',              'bc',  'dies'],
        ['[\p{IsNurexAbsent}a]x',            'abc', 'dies'],
        ['[^\p{IsNurexAbsent}a]x',           'ab',  'dies'],
        ['\p{IsNurexAbsent}xx',              'a',   'dies'],
        ['a\p{IsNurexAbsent}xx',             'ab',  'dies'],
        ['a?\p{IsNurexAbsent}[xy]',          'b',   'dies'],
        ['^\p{IsNurexAbsent}+x',             'b',   'dies'],
        ['\p{IsNurexAbsent}[xy]$',           'ab',  'dies'],
        ['(?=\p{IsNurexAbsent})x',           'a',   'dies'],
        ['(?!\p{IsNurexAbsent})xy',          'a',   'dies'],
        ['a(?<=\p{IsNurexAbsent})b',         'a',   'dies'],
        ['(?:ab|\p{IsNurexAbsent}b)x',       'b',   'dies'],
        ['(\p{IsNurexAbsent}|b)(?1)x',       'a',   'dies'],
        ['(\p{IsNurexAbsent}x){0}a?(?1)',    'b',   'dies'],
        ['a(?:\p{IsNurexAbsent}b)*?\x{100}', 'ab',  'dies'],
        ['a(\p{IsNurexAbsent})*?x',          'ab',  'dies'],
        ['a\p{IsNurexAbsent}{1,3}?x',        'ab',  'dies'],
    );

    # Nor may a test run that no attempt gets to.
    $check->(
        ['(?!b)\p{IsNurexAbsent}',              'b',    'no match'],
        ['(?<=a)\p{IsNurexAbsent}',             'b',    'no match'],
        ['a[\p{IsNurexAbsent}b]??(?=[cx])',     'abd',  'no match'],
        ['a[\p{IsNurexAbsent}b]{1,2}?(?=[cx])', 'abbd', 'no match'],
        ['a+(?=[^a\p{IsNurexAbsent}])b',         'aa',   'no match'],
    );

    # A lazy loop looks for the text after it, and has to test what it passes
    # over on the way there. The text may also be one that the subject cannot
    # have, as a wide character in a string of bytes.
    $check->(
        ['a\p{IsNurexAbsent}*?x',            'ab',  'dies'],
        ['a[\p{IsNurexAbsent}b]*?x',         'abc', 'dies'],
        ['a\p{IsNurexAbsent}*\x{100}',       'ab',  'dies'],
        ['a\p{IsNurexAbsent}{2}\x{100}',     'ab',  'dies'],
    );

    # A lookaround after a loop may keep the loop from giving anything back.
    # It is still tested at each length of the loop, as that test can die.
    $check->(
        ['a??(?!\p{IsNurexAbsent})(?=b)',    'a',  'dies'],
        ['a+(?=\p{IsNurexAbsent})b',         'aa', 'dies'],
        ['a+(?!\p{IsNurexAbsent})b',         'aa', 'dies'],
        ['c(ab)*?(?<=\p{IsNurexAbsent})b',   'cd', 'dies'],
    );

    # A lookahead that says nothing about what follows is left out, and so is
    # an alternative that cannot match, but not if the test is in there.
    $check->(
        ['(?!b\p{IsNurexAbsent})ab',         'bc', 'dies'],
        ['(?:\p{IsNurexAbsent}(?=\d)a|c)',   'b',  'dies'],
        ['(?:\p{IsNurexAbsent}(?!a)a|c)x',   'b',  'dies'],
    );

    # That a known member decides first also holds above the bitmap.
    $check->(
        ['[\p{IsNurexAbsent}\x{100}]',       "\x{100}", '0,1'],
        ['[\p{IsNurexAbsent}\p{L}]+',        "\x{100}a\x{101}", '0,3'],
        ['[^\p{IsNurexAbsent}\x{100}]',      "\x{100}", 'no match'],
    );
    $check->(
        ['[\p{IsNurexAbsent}\x{100}]',           "\x{101}", 'dies'],
        ['[^\p{IsNurexAbsent}\x{100}]',          "\x{101}", 'dies'],
    );

    # split and m//g search in the same way.
    ok(!eval { my @parts = split /\p{IsNurexAbsent}xx/, 'ab'; 1 }
       && $@ =~ $died, 'split dies too');
    my $subject = 'axb';
    ok(!eval { () = $subject =~ /(?:ax|\p{IsNurexAbsent}yy)/g; 1 }
       && $@ =~ $died, 'and so does m//g after a match');

    # Once it is defined, all is as if it had been there from the start.
    my $id = 0;
    for my $case (
        ['%sx',         'abx',  '1,3'],
        ['%sx',         'aby',  'no match'],
        ['%s*x',        'abbx', '1,4'],
        ['%s*?x',       'abbx', '1,4'],
        ['a%s*?x',      'abcx', 'no match'],
        ['[%sa]+x',     'cabx', '1,4'],
        ['[^%sa]x',     'bxcx', '2,4'],
        ['^%s+?\x{100}', 'bb',  'no match'],
        ['(?!b)%s',     'ab',   'no match'],
    ) {
        my ($template, $subject, $expected) = @$case;
        my $name  = 'IsNurexLater' . ++$id;
        my $regex = sprintf $template, "\\p{$name}";
        my $rx    = qr/$regex/;
        no strict 'refs';
        *{"main::$name"} = sub { sprintf "%x\n", ord 'b' };
        for (1, 2) {
            is($subject =~ $rx ? "$-[0],$+[0]" : 'no match', $expected,
               "/$regex/ on '$subject' with the property defined later");
        }
    }
}

# Under /ii a class that is not negated tries its members in an order: those
# with a longer fold, then the properties, then the single characters. So a
# character that is written in the class has to wait for the name.
{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {},
use re 'nurex';
my @failed;
my $check = sub {
    my ($rx, $subject, $want) = @_;
    my $got = eval { $subject =~ $rx ? "$-[0],$+[0]" : 'no match' }
              // ($@ =~ /^Unknown user-defined property name/ ? 'dies' : $@);
    push @failed, sprintf "%s on %vX: %s, not %s\n", $rx, $subject, $got, $want
        if $got ne $want;
};
for my $case (
    ['[\p{IsAbsent}x]',         'x',             'dies'],
    ['[x\p{IsAbsent}]',         'X',             'dies'],
    ['[\p{IsAbsent}x]+',        'x',             'dies'],
    ['[\p{IsAbsent}x]++',       'x',             'dies'],
    ['[\p{IsAbsent}a]',         'a',             'dies'],
    ['[\p{IsAbsent}a]++',       'a',             'dies'],
    ['(?>[\p{IsAbsent}a])',     'a',             'dies'],
    ['[\p{IsAbsent}s]',         "\xDF",          'dies'],
    ['(?aa)[\p{IsAbsent}x]',    'x',             'dies'],
    ['(?aa)[\p{IsAbsent}s]',    's',             'dies'],
    ['[\p{IsAbsent}1]',         '1',             'dies'],
    ['[\p{IsAbsent}\x{100}]',   "\x{101}",       'dies'],
    ['[\p{IsAbsent}\dx]',       'x',             'dies'],
    ['[\p{IsAbsent}\dx]',       '1',             '0,1'],
    ['[\p{IsAbsent}x\w]',       'x',             '0,1'],
    ['[\p{IsAbsent}\p{L}x]',    "\x{100}",       '0,1'],
    ['[\p{IsAbsent}\xDF]',      "\xDF",          '0,1'],
    ['[\p{IsAbsent}\xDF]',      'ss',            '0,2'],
    ['[\p{IsAbsent}\xDFs]',     's',             'dies'],
    ['[^\p{IsAbsent}x]',        'x',             'no match'],
    ['x[\p{IsAbsent}x]',        'x',             'no match'],
    ['(?^i:[\p{IsAbsent}x])',   'x',             '0,1'],
) {
    my ($pattern, $subject, $want) = @$case;
    $check->(qr/$pattern/ii, $subject, $want);
}

# In a (*fold_classes:...) the name has to be known.
push @failed, "a fold class with an undefined name is not refused\n"
    if eval { my $pattern = "(*fc:[\\p{IsAbsent}x])"; qr/$pattern/ii };

# Once it is defined, the character counts too.
my $id = 0;
for my $case (
    ['[%sx]+',         "Xbx",      '0,3'],
    ['[%ss]s',         "\xDF",     '0,1'],
    ['[%s\x{100}]+',   "b\x{101}", '0,2'],
    ['[%sa-f\x{100}-\x{110}]+', "aE\x{101}bZ", '0,4'],
) {
    my ($template, $subject, $want) = @$case;
    my $name = 'IsLater' . ++$id;
    my $pattern = sprintf $template, "\\p{$name}";
    my $rx = qr/$pattern/ii;
    *$name = sub { "62\n" };
    $check->($rx, $subject, $want) for 1, 2;
}
print @failed ? @failed : "ok\n";
PROG
                  'the order of the members with an undefined property');
}

# The named sets of a class are one alternative under /ii, in which the known
# ones decide first. The match can come back to the class for a written letter
# that takes part in a longer fold. If a known set had the character before,
# that is no reason to look for the name that is not defined.
{
    local $ENV{PERL_FOLD_II} = 1;
    my $run = <<'PROG';
use re 'nurex';
no warnings 'once';
*IsNow = sub { "61\t7A\n" };
my @failed;
for my $case (@cases) {
    my ($pattern, $subject, $want) = @$case;
    my $rx = qr/$pattern/ii;
    *IsSoon = sub { "61\t7A\n" };
    my $got = eval { $subject =~ $rx ? "$-[0],$+[0]" : 'no match' }
              // ($@ =~ /^Unknown user-defined property name/ ? 'dies' : $@);
    push @failed, sprintf "%s on %vX: %s, not %s\n", $pattern, $subject, $got, $want
        if $got ne $want;
    undef *IsSoon;
}
print @failed ? @failed : "ok\n";
PROG

    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
my @cases = (
    ['[s\p{L}\p{IsAbsent}]s',         's',         'no match'],
    ['[\p{IsAbsent}s\p{L}]s',         'S',         'no match'],
    ['[s\p{L}\p{IsAbsent}]{2}',       's',         'no match'],
    ['[s\p{L}\p{IsAbsent}]s|.',       's',         '0,1'],
    ['[s\w\p{IsAbsent}]s',            's',         'no match'],
    ['[s\p{IsNow}\p{IsAbsent}]s',     's',         'no match'],
    ['[a-z\p{L}\p{IsAbsent}]s',       's',         'no match'],
    ['(?aa)[\x{17F}\p{L}\p{IsAbsent}]\x{17F}', "\x{17F}", 'no match'],

    # Under /ii \p{Lu} matches a small letter too
    ['[f\p{Lu}\p{IsAbsent}]ff',       'f',         'no match'],

    # The letter can still match a part of a fold
    ['[s\p{L}\p{IsAbsent}]s',         "s\xDF",     '1,2'],
);
PROG
                  'a known member decides when the match comes back to a class');

    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
my @cases = (
    ['[k\p{L}\p{IsAbsent}]k',         'k',         'no match'],
    ['[\p{L}\p{IsAbsent}]s',          's',         'no match'],
    ['[s\p{L}\p{IsAbsent}]s',         "\xDF",      '0,1'],
    ['[s\p{L}\p{IsAbsent}]',          's',         '0,1'],

    # A name that is defined by now is known
    ['[s\p{IsSoon}\p{IsAbsent}]s',    's',         'no match'],

    # No known set has the character
    ['[s\p{IsAbsent}]s',              's',         'dies'],
    ['[s\d\p{IsAbsent}]s',            's',         'dies'],
    ['[s\d\p{IsAbsent}]s',            '1s',        '0,2'],
    ['[s\p{L}\p{IsAbsent}]s',         '1s',        'dies'],

    # These are three alternatives
    ['(?:\p{L}|\p{IsAbsent}|s)s',     's',         'dies'],
);
PROG
                  'the name is needed if no known set has the character');

    # An inverted class is not a list of alternatives, and keeps its letters
    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
my @cases = (
    ['^[^s\p{L}\p{IsAbsent}]s',       's',         'no match'],
    ['^[^s\p{L}\p{IsAbsent}]s',       "\xDF",      'no match'],
    ['^[^s\p{L}\p{IsAbsent}]s',       '1s',        'dies'],
    ['^[^s\p{L}\p{IsAbsent}]{2}',     's',         'no match'],
    ['^[^s\p{L}\p{IsAbsent}]{2}',     "\xDFs",     'no match'],
    ['^[^s\p{L}\p{IsAbsent}]{2}',     '11',        'dies'],
    ['^[^s\p{IsAbsent}]s',            's',         'no match'],
    ['^[^s\p{IsAbsent}]s',            "\xDF",      'dies'],
    ['^[^s\p{IsAbsent}]{2}',          's',         'no match'],
    ['^[^s\p{IsAbsent}]{2}',          "\xDF",      'dies'],
    ['^[^s\p{IsSoon}]s',              '1s',        '0,2'],
    ['^[^s\p{IsSoon}]s',              "\xDFs",     '0,2'],
    ['^[^s\p{IsSoon}]s',              'as',        'no match'],
    ['^[^s\p{IsSoon}]{2}',            "1\xDF",     '0,2'],
    ['^[^s\p{IsSoon}]{2}',            '1s',        'no match'],
);
PROG
                  'an inverted class with a name that is looked up late');

    # A named set and the written letter can both have a character. That is
    # still one way to match it, or the failures double with each character.
    # Match twice, as the first match can settle a name.
    fresh_perl_is(<<'PROG', "ok\n", {},
use re 'nurex';
no warnings 'once';
my ($ways, @failed);
for my $case (
    ['[s\p{L}]',                        's'],
    ['[s\p{L}\p{IsAbsent}]',            's'],
    ['[s\p{L}\p{IsAbsent}]',            'S'],
    ['[s\p{L}\p{IsAbsent}]',            "\x{17F}"],
    ['[f\p{Lu}\p{IsAbsent}]',           'f'],
    ['[s\p{L}\p{IsOther}]',             's'],
    ['[s\p{IsSoon}]',                   's'],
    ['[s\p{IsSoon}]',                   "\x{17F}"],
    ['[s\p{IsSoon}\p{IsAbsent}]',       's'],
    ['[s\p{L}\p{IsSoon}\p{IsAbsent}]',  's'],
) {
    my ($class, $character) = @$case;
    my $rx = qr/^$class{10}(?{ $ways++ })(?!)/ii;
    *IsSoon = sub { "73\n17F\n" };
    *IsOther = sub { "31\n" };
    for (1, 2) {
        $ways = 0;
        eval { ($character x 10) =~ $rx; 1 } or $ways = $@;
        push @failed, sprintf "%s on %vX: %s\n", $class, $character, $ways
            if $ways ne '1';
    }
    undef *IsSoon;
    undef *IsOther;
}
print @failed ? @failed : "ok\n";
PROG
                  'a set and a letter of the class are one way to match');
}

# A name that has been defined by the time of the match counts as known, and
# decides before one that is still not defined.
{
    use re 'nurex';

    my $id = 0;
    for my $case (
        ['[\p{%1$s}\p{%2$s}]',       'b',       '0,1'],
        ['[\p{%2$s}\p{%1$s}]',       'b',       '0,1'],
        ['[\p{%2$s}\p{%1$s}]+',      'bbc',     'dies'],
        ['[^\p{%1$s}\p{%2$s}]',      'b',       'no match'],
        ['[\p{%2$s}\P{%1$s}]',       'c',       '0,1'],
        ['[\p{%2$s}\P{%1$s}]',       'b',       'dies'],
        ['[x\p{%2$s}\p{%1$s}\d]+$',  '1xb',     '0,3'],
        ['[\p{%1$s}\p{%2$s}]',       "\x{100}", '0,1'],
        ['[\p{%1$s}\p{%2$s}]*?x',    'bbx',     '0,3'],
        ['[\p{%1$s}\p{%2$s}]',       'c',       'dies'],
    ) {
        my ($template, $subject, $expected) = @$case;
        my $name    = 'IsNurexSecond' . ++$id;
        my $pattern = sprintf $template, $name, 'IsNurexAbsent';
        my $rx      = qr/$pattern/;
        no strict 'refs';
        *{"main::$name"} = sub { "62\n100\n" };
        for (1, 2) {
            my $got = eval { $subject =~ $rx ? "$-[0],$+[0]" : 'no match' }
                // ($@ =~ /^Unknown user-defined property name \\p\{main::IsNurexAbsent\}/
                    ? 'dies' : $@);
            is($got, $expected, sprintf "/%s/ on '%vd' with one name defined",
                                        $pattern, $subject);
        }
    }

    # Both count when the second is defined after a match.
    my $rx = qr/[\p{IsNurexFirst}\p{IsNurexThen}]+/;
    no warnings 'once';
    *IsNurexFirst = sub { "62\n" };
    my @got = eval { 'b' =~ $rx ? $& : 'no match' };
    *IsNurexThen = sub { "63\n" };
    push @got, 'abcd' =~ $rx ? $& : 'no match';
    is("@got", 'b bc', 'a name can be defined between two matches');
}

# \h, \v and their complements are known sets as well, which decide before a
# name that is not defined. A written range can wait for the name, and it can
# go up to the highest code point.
{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {},
use re 'nurex';
no warnings qw(once non_unicode portable);
my $top = sprintf "%X", ~0 >> 1;
my @failed;
my $id = 0;
for my $case (
    # The class, a subject, and the result while the name is not defined and
    # when it is defined as "b"
    ['\H%s',                        'a',         '0,1',  '0,1'],
    ['%s\H',                        "\x{4E00}",  '0,1',  '0,1'],
    ['\H%s',                        "\x{110000}", '0,1', '0,1'],
    ['\H%s',                        ' ',         'dies', 'no match'],
    ['\h%s',                        ' ',         '0,1',  '0,1'],
    ['%s\h',                        "\x{3000}",  '0,1',  '0,1'],
    ['\h%s',                        'b',         'dies', '0,1'],
    ['\V%s',                        'a',         '0,1',  '0,1'],
    ['\V%s',                        "\n",        'dies', 'no match'],
    ['\v%s',                        "\x{2028}",  '0,1',  '0,1'],
    ['\v%s',                        'a',         'dies', 'no match'],
    ["\\x{100}-\\x{$top}%s",   "\x{4E00}",  'dies', '0,1'],
    ["\\x{100}-\\x{$top}%s",   'a',         'dies', 'no match'],
) {
    my ($template, $subject, @want) = @$case;
    my $name = 'IsLate' . ++$id;
    my $class = sprintf "[$template]", "\\p{$name}";
    my $rx = qr/$class/ii;
    for my $want (@want) {
        my $got = eval { $subject =~ $rx ? "$-[0],$+[0]" : 'no match' }
                  // ($@ =~ /^Unknown user-defined property name/ ? 'dies' : $@);
        push @failed, sprintf "%s on %vX: %s, not %s\n", $class, $subject, $got, $want
            if $got ne $want;
        *$name = sub { "62\n" };
    }
}
print @failed ? @failed : "ok\n";
PROG
                  '\h, \v and an open range beside an undefined property');
}

# m//g begins in front of pos() by the greatest distance to the first \G that
# a match can pass. A block must not run in front of that. It dies there in
# these tests. If the search began too late, a match would be lost.
{
    use re qw(nurex eval);

    my $check = sub {
        my ($pattern, $subject, $pos, $first, $want) = @_;
        my $block = '(?{ die "too early" if pos() < $first })';
        my $code  = $pattern =~ s/<>/$block/gr;

        no warnings 'regexp';
        pos($subject) = $pos;
        my $got = eval { $subject =~ /$code/g ? "$-[0],$+[0]" : 'none' }
                  // ($@ =~ /^too early/ ? 'too early' : $@);
        is($got, $want, "m/$pattern/g on '$subject' from pos $pos");
    };

    # Each <> is a block. After pos() is the first place where it can run.
    # In these the most text in front of any \G is more than the distance to
    # the first one that is passed.
    for my $case (
        ['(?:<>\Ga){0,2}b',                    'bb',     1, 1, '1,2'],
        ['(?:<>\Ga)*b',                        'bbb',    2, 2, '2,3'],
        ['(?:<>\Ga)*?b',                       'bbb',    2, 2, '2,3'],
        ['(?:<>\Ga(*COMMIT)c){0,2}b',          'aaab',   3, 3, '3,4'],
        ['<>(?:a\G)*ab\Gc',                    'aabc',   3, 1, '1,4'],
        ['<>(?:a\Gb|b){2}',                    'aaab',   3, 1, 'none'],
        ['<>(?:a\Gb|b){3}',                    'bbbabb', 5, 2, 'none'],

        # Two in a sequence
        ['<>\Gaa\Gb|b',                        'aaab',   3, 3, '3,4'],
        ['<>(?:\G|\G)a\Gb',                    'aab',    2, 2, 'none'],
        ['<>(?:a\Gb|\Gbb)\Gc|b',               'aaab',   3, 2, '3,4'],
        ['(a\G)?<>aa\Gb',                      'aaab',   3, 1, '1,4'],

        # Lookarounds, conditions and calls
        ['<>b(?<=\Gb)c',                       'bbbc',   2, 2, '2,4'],
        ['<>b(?<=\Gab)c',                      'aabc',   1, 1, '2,4'],
        ['<>(?!aa\G)b',                        'aab',    2, 2, '2,3'],
        ['<>(?(?=a\G)\Gab\Gc|b)',              'aaab',   3, 2, '3,4'],
        ['<>(?1)(?1)c|b(?(DEFINE)(a\G))',      'aaab',   3, 2, '3,4'],
    ) {
        $check->(@$case);
    }

    for my $case (
        ['<>a+\Gb',                            'xaab',    3, 0, '1,4'],
        ['<>(?:ab){2}\Gc',                     'abababc', 6, 2, '2,7'],
        ['<>(?:a\G|bb){2,}c',                  'bbbbac',  5, 0, '0,6'],
        ['<>(?:a\G){0}ab',                     'aaab',    3, 3, 'none'],
        ['(?:<>a\Gb){0}(?:c|b\Ga)',            'aaba',    3, 3, '2,4'],
        ['<>a\G<>b\Gc',                        'aaabc',   3, 2, 'none'],
        ['<>(?|(aa)\G|(a)\G)b',                'aaaab',   4, 2, '2,5'],
        ['<>(?:(a)|b)*\1?\Gc',                 'abac',    3, 0, '0,4'],
        ['<>(?i)[a-c]{2}\Gd',                  'aabcd',   4, 2, '2,5'],

        # Lookarounds
        ['<>(?=\Ga)b',                         'aab',     2, 2, 'none'],
        ['<>(?=a\G)ab',                        'aaab',    3, 2, '2,4'],
        ['<>(?=ab\G)abc',                      'aabc',    3, 1, '1,4'],
        ['<>(?<=\Ga)b',                        'aab',     1, 1, '2,3'],
        ['<>(?<=(?=a\G))ab',                   'aaab',    3, 2, '2,4'],

        # An (*ACCEPT) leaves out what follows, but no more than its group.
        ['<>(?>a(*ACCEPT)\G)c\Gb',             'aacb',    3, 1, '1,4'],
        ['<>(?>a(*ACCEPT)aa)\Gb',              'aaab',    3, 0, '2,4'],
        ['<>(?:a(*ACCEPT)\Gb)?',               'aab',     2, 1, '2,2'],

        # The parts of a group that only groups are parts of the sequence
        # around it, so none of them takes the "c" without passing the \G.
        ['<>(?:(*ACCEPT)\G)c\Gb',              'ccb',     2, 2, '2,2'],
        ['<>(?i:(?:(*ACCEPT)\G))c\Gb',         'ccb',     2, 2, '2,2'],
        ['<>((*ACCEPT)\G)c\Gb',                'ccb',     2, 1, '2,2'],
        ['<>(?:(*ACCEPT)\G){1}c\Gb',           'ccb',     2, 1, '2,2'],
        ['<>(?:a(?:a|\G))(?:a)\Gb',            'aaaab',   4, 1, '1,5'],

        # Conditions
        ['<>(?(?=a\G)ab|c)',                   'aaab',    3, 2, '2,4'],
        ['<>(?(?!aa\G)c|a)ab',                 'aaab',    3, 1, '1,4'],
        ['<>(?(?<=\Ga)b|c)',                   'aab',     1, 1, '2,3'],
        ['(b)?<>(?(1)a\G|a)c',                 'bbac',    3, 2, '1,4'],
        ['<>(a\G)?(?(1)b|\Gb)',                'aaab',    2, 1, 'none'],

        # Calls
        ['<>a(?1)(?(DEFINE)(a\Gb))',           'aaaab',   4, 2, '2,5'],
        ['<>(?1)(?1)(?(DEFINE)(\Ga|b))',       'bbbaa',   3, 2, '2,4'],
        ['<>(?1)c(?(DEFINE)(\G|a(?1)))',       'aaaac',   4, 0, '0,5'],
        ['<>(?1)c(?(DEFINE)(a\Gb|c(?2))(\G|bb))', 'aaabc', 3, 2, '2,5'],
        ['<>(?(DEFINE)(aaa\G))\Gb',            'aaab',    3, 3, '3,4'],
        ['<>(?(DEFINE)(aaa\G))a\Gb',           'aaab',    3, 2, '2,4'],

        # Verbs. One directly before a \G acts behind it.
        ['a(*PRUNE)<>\Gb|c',                   'aaab',    3, 3, '2,4'],
        ['<>(*PRUNE)a\Gb',                     'aaab',    3, 2, '2,4'],
        ['<>(*COMMIT)\Gb',                     'aaab',    3, 3, '3,4'],
        ['<>a(*COMMIT)\Gb|c',                  'aaac',    3, 2, 'none'],
        ['<>a(*COMMIT)\Gb|c',                  'aabc',    2, 1, '1,3'],
    ) {
        $check->(@$case);
    }
}

# The distance to the first \G when full folding is on. A letter can be a part of
# a fold, so the least that a literal or a class with a written member takes is
# nothing. A test for a whole character takes one. Under /d the most that \xDF
# takes is one character of a byte string and two of any other.
{
    use re qw(nurex eval);

    our $first;
    my $check = sub {
        my ($pattern, $subject, $pos, $start, $want) = @_;
        no warnings qw(regexp experimental::regex_sets);
        local $first;
        my $code = '(?{ $first //= pos() })' . $pattern;
        my $kind = utf8::is_utf8($subject) ? 'characters' : 'bytes';
        utf8::encode(my $name = $pattern);
        pos($subject) = $pos;
        my $got = eval { $subject =~ /$code/g ? "$-[0],$+[0]" : 'none' } // $@;
        is("$got from " . ($first // 'nowhere'), "$want from $start",
           "m/$name/g from pos $pos in $kind");
    };

    for my $case (
        ['.',           '2,3'],
        ['\w',          '2,3'],
        ['\d',          'none'],
        ['\h',          'none'],
        ['\R',          'none'],
        ['\p{L}',       '2,3'],
        ['\p{Zl}',      'none'],
        ['[\w]',        '2,3'],
        ['[\d]',        'none'],
        ['[\w\h]',      '2,3'],
        ['[[:alpha:]]', '2,3'],
        ['[^x]',        '2,3'],
        ['[^\W]',       '2,3'],
        ['(?[ \w ])',   '2,3'],
        ['(?[ [s] ])',  'none'],
        ['(?[ [a] ])',  '2,3'],
    ) {
        my ($atom, $want) = @$case;
        $check->("(?ii)\\w(?<=\\G$atom)", 'aaaa', 2, 2, $want);
    }

    for my $case (
        ['s',           'none'],
        ['1',           'none'],
        ['[a]',         '2,3'],
        ['[1]',         'none'],
        ['[a-c]',       '2,3'],
        ['[s\d]',       'none'],
        ['[1\d]',       'none'],
        ['[a\W]',       '2,3'],
        ['(*fold_classes:\w)',   '2,3'],
        ['(*fold_classes:[^s])', '2,3'],
        ['[\N{U+73.73}a]',             '2,3'],
        ['(?[ \N{U+73.73} ])',         'none'],
        ['(?[ \w + \N{U+73.73} ])',    '2,3'],
    ) {
        my ($atom, $want) = @$case;
        $check->("(?ii)\\w(?<=\\G$atom)", 'aaaa', 2, 1, $want);
    }

    # Where the search begins in a byte string, and in the same one as UTF-8
    for my $case (
        ['(?ii)\x{df}\G',                     'aba',   2, 1, 0, 'none'],
        ['(?ii)[\x{df}]\G',                   'aba',   2, 1, 0, 'none'],
        ['(?ii)[s\x{df}]\G',                  'aba',   2, 1, 0, 'none'],
        ['(?ii)[\x{df}\d]\G',                 'aba',   2, 1, 0, 'none'],
        ['(?ii)\x{df}{2}\G',                  'ababa', 4, 2, 0, 'none'],
        ['(?ii)\w\x{df}\G',                   'ababa', 4, 2, 1, 'none'],
        ['(?ii)(?:\x{df}|b)\Ga',              'ababa', 4, 3, 2, '3,5'],
        ['(?ii)(?=\x{df}\G)',                 'aba',   2, 1, 0, 'none'],
        ['(?ii)\x{df}(?<=\G\x{df})',          'aba',   2, 1, 0, 'none'],
        ['(?ii)(?1)\G(?(DEFINE)(\x{df}))',    'aba',   2, 1, 0, 'none'],
        ['(?ii)\x{df}\Gc',                    "ab\xDFc", 3, 2, 1, '2,4'],
    ) {
        my ($pattern, $subject, $pos, $in_bytes, $in_chars, $want) = @$case;
        $check->($pattern, $subject, $pos, $in_bytes, $want);
        utf8::upgrade($subject);
        $check->($pattern, $subject, $pos, $in_chars, $want);
    }

    for my $case (
        ['(?iiu)\x{df}\G',                    'aba',   2, 0, 'none'],
        ['(?iia)\x{df}\G',                    'aba',   2, 0, 'none'],
        ['(?ii)[\x{df}\x{100}]\G',            'aba',   2, 0, 'none'],
        ['(?ii)\x{df}+\G',                    'ababa', 4, 0, 'none'],
        ['(?ii)ss\G',                         'ababa', 4, 2, 'none'],
        ['(?iiu)\x{df}\Gc',                   'xssc',  3, 1, '1,4'],
    ) {
        my ($pattern, $subject, @rest) = @$case;
        $check->($pattern, $subject, @rest);
        utf8::upgrade($subject);
        $check->($pattern, $subject, @rest);
    }

    # The same program is used for both kinds of string.
    my $rx = qr{(?ii)(?{ $first //= pos() })\x{df}\Gc};
    for my $case (['bytes', 'xssc', 2, 'none'], ['characters', 'xssc', 1, '1,4'],
                  ['bytes', "x\xDFc", 1, '1,3'])
    {
        my ($kind, $subject, $start, $want) = @$case;
        utf8::upgrade($subject) if $kind eq 'characters';
        local $first;
        pos($subject) = length($subject) - 1;
        my $got = $subject =~ /$rx/g ? "$-[0],$+[0]" : 'none';
        is("$got from $first", "$want from $start", "one regexp on $kind");
    }

  SKIP: {
        require Config;
        skip 'no threads', 1 if !$Config::Config{useithreads} || is_miniperl();
        fresh_perl_is(<<'PROG', '1', {}, 'a cloned regexp has the distance in a byte string');
use re 'nurex';
use threads;
our $first;
my $rx = qr{(?ii)(?{ $first //= pos() })\x{df}\G};
print threads->create(sub {
    my $subject = 'aba';
    pos($subject) = 2;
    $subject =~ /$rx/g;
    $first;
})->join;
PROG
    }
}


# An unused definition cannot prevent a later literal from being required.
{
    use re qw(nurex optimization);

    for my $case (
        [q{(?&q)(?(DEFINE)(?<p>x|(*ACCEPT))(?<q>[^z]))needle},
         'an unused rule beside a direct call'],
        [q{(?&q)(?(DEFINE)(?<p>x|(*ACCEPT))(?<q>(?&r))(?<r>[^z]))needle},
         'an unused rule beside a chain of calls'],
        [q{\b(?&q)(?(DEFINE)(?<p>x|(*ACCEPT))(?<q>[ab]))needle},
         'an unused rule after a word boundary'],
    ) {
        my ($pattern, $name) = @$case;
        my $rx = qr/$pattern/;
        my $plan = optimization($rx);
        is($plan->{anchored} // $plan->{floating} // '', 'needle', $name);
        ok('aneedle' =~ $rx, "$name matches its required text");
        ok('a' !~ $rx, "$name requires the suffix");
    }

    my $block_result = eval {
        'aa' =~ /(?&p)(?{ die "block\n" })c(?(DEFINE)(?<p>a)(?<q>(*ACCEPT)))/;
        1;
    };
    ok(!$block_result && $@ =~ /^block\n/,
       'an unused ACCEPT cannot let a search check skip a dying block');

    for my $pattern (
        q{(?&q)(?(DEFINE)(?<p>x|(*ACCEPT))(?<q>(?&p)))needle},
        q{(?=(?&p))(?&q)(?(DEFINE)(?<p>x|(*ACCEPT))(?<q>[^z]))needle},
        q{(?(?=(?&p))(?&q)|z)(?(DEFINE)(?<p>x|(*ACCEPT))(?<q>[^z]))needle},
    ) {
        my $rx = qr/$pattern/;
        ok('aneedle' =~ $rx, "a reachable ACCEPT in /$pattern/ keeps a match");
    }
}


# An unnamed FAIL has no successful way and cannot report a name.
{
    use re qw(nurex optimization);
    our $REGERROR;
    for my $case (
        [q{\A(?:(a)|aa)*(?:f\1|(*FAIL))c}, 'afac', 'a loop with a backreference'],
        [q{\A(?:(a)|aa)*(?:f\1|(*F))c}, 'afac', 'the short spelling of FAIL'],
        [q{\A(?:a|aa)*(?&q)(?:f|(*FAIL))c(?(DEFINE)(?<q>[^z]))},
         'afc', 'a call before FAIL'],
        [q{\A\w*\w*\w*(?:f|(*FAIL))c}, 'fc', 'adjacent word repeats'],
    ) {
        my ($pattern, $subject, $name) = @$case;
        my $rx = qr/$pattern/;
        my $plan = optimization($rx);
        is($plan->{floating} // $plan->{anchored} // '', 'c', $name);
        ok($subject =~ $rx, "$name matches when the suffix is present");
        local $REGERROR;
        ok('aaaa' !~ $rx, "$name fails without the suffix");
        is($REGERROR, 1, "$name reports an unnamed failure");
    }

    my $fail_width = optimization(qr/(?:f|(*FAIL))c/)->{minlen};
    my $never_width = optimization(qr/(?:f|(?!))c/)->{minlen};
    is($fail_width, $never_width, 'plain FAIL and a failing assertion have the same least length');

    for my $pattern (q{(?:[bd]|(*FAIL))\w},
                     q{(?:(*F)|[bd])\w}) {
        my $rx = qr/$pattern/;
        my $plan = optimization($rx);
        like($plan->{stclass} // '', qr/^ANYOF/, "$pattern has a start class");
        ok('zzbd' =~ $rx && $-[0] == 2, "$pattern finds a valid start");
    }

    for my $case (
        [qr/(?{ die "block\n" })(?:f|(*FAIL))c/, 'aaaa'],
        [qr/(?:(?{ die "block\n" })(*FAIL)|x)/, 'aaaa'],
        [qr/(?:(?{ die "block\n" })(*FAIL)|[bc])\w/, 'aaaa'],
        [qr/(?&q)(?(DEFINE)(?<q>(?{ die "block\n" })(*FAIL)))x/, 'aaaa'],
        [qr/(?:f|(*FAIL))(?{ die "block\n" })c/, 'f'],
    ) {
        my ($rx, $subject) = @$case;
        my $result = eval { $subject =~ $rx; 1 };
        ok(!$result && $@ =~ /^block\n/, "a block reached by $rx can die");
    }
    my $runs = 0;
    my $after = qr/\A(?:(a)|aa)*(?:f\1|(*FAIL))c(?{ $runs++ })/;
    my $after_plan = optimization($after);
    is($after_plan->{floating} // '', '', 'a later block keeps the existing search plan');
    ok('afac' =~ $after && $runs, 'a block after the suffix runs on a match');

    my $named = qr/\A(?:f|(*FAIL:X))c/;
    local $REGERROR;
    ok('aaaa' !~ $named, 'a named failure still fails');
    is($REGERROR, 'X', 'a named failure reports its name without the suffix');
}


# A later or optional GPOS need not hide checks that hold at every start.
{
    use re qw(nurex optimization);
    our $REGERROR;
    my $required = qr/\A(?:(a)|aa)*\1(?:b\G|)c/;
    TODO: {
        local $::TODO = 'a later GPOS hides required text';
        is(optimization($required)->{floating} // '', 'c',
           'keep the required suffix around an optional GPOS');
    }
    my $first = qr/(?=(?:(a)|aa)*\1[^a])[bd](?:c\G|)/;
    TODO: {
        local $::TODO = 'a later GPOS hides first characters';
        like(optimization($first)->{stclass} // '', qr/^ANYOF/,
             'keep the first-character check around an optional GPOS');
    }

    for my $case ([qr/[ab]*\Gc/, 'aabc', 3, '0,4'],
                  [qr/(?:a\G|b)c/, 'ac', 1, '0,2'],
                  [qr/ab(?:c\G|)d/, 'abcd', 3, '0,4']) {
        my ($rx, $text, $at, $expect) = @$case;
        pos($text) = $at;
        my $match = $text =~ /$rx/g;
        is($match ? "$-[0],$+[0]" : 'no match', $expect,
           "$rx can start before pos $at");
    }
    my $end = 'a';
    pos($end) = 1;
    ok($end !~ /a\G/g, 'a match starting before pos cannot end at pos');
    my $empty = 'ax';
    pos($empty) = 1;
    ok($empty =~ /\G(?:|x)/g && $-[0] == 1 && $+[0] == 1,
       'an empty match can start at pos');

    my $list = 'acbc';
    pos($list) = 1;
    my @matches = ($list =~ /(?:a\G|b)c/g);
    is(join('|', @matches), 'ac|bc', 'list matching keeps the earlier and later starts');
    my $sub = 'acbc';
    pos($sub) = 1;
    my $count = ($sub =~ s/(?:a\G|b)c/X/g);
    is("$sub $count", 'XX 2', 'global substitution keeps the matches');
    my $split = 'acbc';
    pos($split) = 1;
    my @parts = split /(?:a\G|b)c/, $split, -1;
    is(join('|', map { "[$_]" } @parts), '[]|[]|[]', 'split keeps the separators');

    my $late = 'aa';
    pos($late) = 1;
    my $died = !eval { $late =~ /(?=a\p{IsNurexNeverDefined})[bd](?:c\G|)/g; 1 };
    ok($died && $@ =~ /Unknown user-defined property/, 'a late property can throw');
    my $marked = 'aa';
    pos($marked) = 1;
    local $REGERROR;
    ok($marked !~ /(?=a(*MARK:X))[bd](?:c\G|)/g && $REGERROR eq 'X',
       'a named verb before a failed suffix reports its name');
    my $blocked = 'aa';
    pos($blocked) = 1;
    $died = !eval { $blocked =~ /(?{ die "block\n" })[bd](?:c\G|)/g; 1 };
    ok($died && $@ =~ /^block\n/, 'a code block can throw');

    {
        local $ENV{PERL_NUREX} = 1;
        local $ENV{PERL_FOLD_II} = 1;
        is(runperl(prog => q{
            use re q{nurex};
            my $text = "\x{df}c";
            utf8::upgrade($text);
            pos($text) = 1;
            if ($text =~ /(?ii:ss)\Gc/g) {
                print "$-[0],$+[0] ", pos($text);
            } else {
                print q{no match};
            }
        }, stderr => 1), '0,2 2', 'a full fold can start before GPOS');
    }
}

done_testing();
