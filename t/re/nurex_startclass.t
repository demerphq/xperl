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
    is(runperl(prog => q{
        use re qw(optimization);
        my $word = qr/^_?[^\W_0-9]\w\z/d;
        my $other = qr/_?[\W_]/d;
        my $s = chr(utf8::unicode_to_native(0xe9));
        print optimization($word)->{stclass} ? q{filter} : q{none};
        for (1..2) {
            print q{ }, 0 + ((q{_} . $s . q{a}) =~ $word), 0 + ($s =~ $other);
            utf8::upgrade($s);
        }
    }, stderr => 1), 'filter 01 10',
       'a start class after an optional prefix covers both /d target encodings');

    is(runperl(prog => q{
        use re qw(optimization);
        my $rx = qr/\p{IsLater}/;
        my $optional = qr/x?\p{IsLater}/;
        sub IsLater { qq{0042\n0100\n} }
        print optimization($rx)->{stclass_match} ? q{direct} : q{slow};
        for my $p ($rx, $optional) {
            for (q{a}, q{xB}, qq{x\x{100}}) {
                print /$p/ ? qq{ $-[0]-$+[0]} : q{ miss};
            }
        }
    }, stderr => 1), 'direct miss 1-2 1-2 miss 0-2 0-2',
       'a deferred property can filter starts directly but cannot skip a prefix');

    is(runperl(prog => q{
        my $s = chr(0x100) . q{xabba2};
        print $-[0], q{ }, $1 if $s =~ /([ab]+)\d/;
        print q{ }, $-[0], q{ }, $1 if $s =~ /x?([ab]+)\d/;
    }, stderr => 1), '2 abba 1 abba',
       'a start class inside a capture cannot skip an optional prefix');

    my $starts = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/(?iu)(ss)(?1)/;
        my $word = qr/\bword/;
        print $-[0] if qq{x\xDF\xDF} =~ $rx;
    }, stderr => 1);
    like($starts, qr/start class #\d+.*stclass EXACTFUP <ss>.*stclass BOUND.*1/s,
         'folded words before calls and word boundaries can filter starts');

    like(runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/(?=[abc])[bcd]/;
    }, stderr => 1), qr/lookahead #\d+ restricts the start class\n.*stclass ANYOFM\[bc\]/s,
       'a required lookahead intersects the consuming start class');

    is(runperl(prog => q{
        print $& if q{z} =~ /(?=a*)[az]/;
        print $& if q{az} =~ /(?=a)?z/;
        print $& if q{0c} =~ /(?=\D)[0c]/;
        print $& if q{bc} =~ /(?=[^a])(?=[ac])[abc]/;
    }, stderr => 1), 'zzcc', 'only mandatory nonempty lookaheads constrain starts');

    my $initials = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM);
        my $rx = qr/[ab]?c/;
    }, stderr => 1);
    like($initials, qr/set contributes.*literal contributes.*synthetic stclass .*?\[abc\]/s,
         'the start class includes both the optional set and the following literal');

    my $locale = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/(?l)[[:digit:]]?x/;
        for (qw(z7x zx)) {
            print $& if /$rx/;
        }
    }, stderr => 1);
    like($locale, qr/floating #\d+ "x" offset=0\.\.1.*synthetic stclass "ANYOFPOSIXL.*EXACTL.*7xx/s,
         'a locale class keeps its runtime digit test and exact literal');

    is(runperl(prog => q{
        my $rx = qr/(?|a(b)|x(y))?c/;
        for (qw(zabc zxyc zc)) {
            print $-[0], $1 // q{-} if /$rx/;
        }
    }, stderr => 1), '1b1y1-', 'optional reset arms and the empty path all supply starts');

    is(runperl(prog => q{
        my $s = chr(0x130);
        print q{dot} if $s =~ /x?i\x{307}/iu;
        print q{kelvin} if chr(0x212a) =~ /x?k/iu;
        print q{sharp} if chr(0xdf) =~ /x?ss/iu;
    }, stderr => 1), 'dotkelvinsharp', 'a folded prefix may start with a single wide character');

    # A sharp s under /di can take two characters of a UTF-8 subject.
    # With nothing after it and no check, the whole subject is open to
    # the start class, repeated or not.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $p (q{\xdf}, q{\xdf+}, q{\xdf{2,}}, q{\xdf*}, q{\xdf+x}) {
            print optimization(qr/$p/i)->{stclass} ? q{class } : q{none };
        }
        my $s = q{x} . q{s} x 4;
        utf8::upgrade($s);
        for ($s, q{xss}, q{x} . chr(0xdf) x 2, q{ss} . chr(0x17f)) {
            print /\xdf+/i ? qq{$-[0]-$+[0] } : q{- };
        }
    }, stderr => 1), 'class class class none none 1-5 - 1-3 0-2 ',
       'a repeated sharp s at the end of the pattern keeps its start class');

    is(runperl(prog => q{
        my $rx = qr/a?c?/;
        my $s = q{za};
        print $-[0] while $s =~ /$rx/g;
    }, stderr => 1), '012', 'a nullable pattern keeps empty starts outside the class');

    is(runperl(prog => q{
        my $s = q{x} . chr(0x661) . q{3 };
        print $-[0], q{ }, length($1) if $s =~ /(\d+)\s/u;
    }, stderr => 1), '1 2', 'a repeated Unicode digit class can start at a wide digit');

    # A call at the start of the pattern can start with whatever can
    # start its group, wherever the group is. A group that reaches
    # itself before consuming anything gets no start class: filtering
    # on its other arm would hide the recursion error. A group that
    # only passes on a call to one already visited adds nothing new.
    is(runperl(prog => q{
        use re qw(optimization);
        for my $p (q{(?1)(a(b)|(c))}, q{(?&n)\s(?(DEFINE)(?<n>[a-z]+))},
                   q{(?1)?z(a)}, q{(?2)(a)(b|c)x}, q{(?1)x((?1)a|b)},
                   q{(?1)|(?2)(?(DEFINE)(a)((?1)))}) {
            my $class = optimization(qr/$p/)->{stclass} // q{-};
            print $class, q{ };
        }
    }, stderr => 1), q{ANYOFM[ac] ANYOF[a-z] ANYOF[az] ANYOFM[bc] - ANYOF[a] },
       q{a leading call takes its start class from the group});

    is(runperl(prog => q{
        for my $s (qw(xxabab zzcc ab zzza qab cabx bxb aabxb), q{q w}) {
            for my $rx (qr/(?1)(a(b)|(c))/, qr/(?&n)\s(?(DEFINE)(?<n>[a-z]+))/,
                        qr/(?1)?z(a)/, qr/(?2)(a)(b|c)x/, qr/(?1)x(b|a(?1))/) {
                print $s =~ $rx ? qq{$-[0]$+[0]} : q{-};
            }
            print q{ };
        }
    }, stderr => 1), q{26---- 24---- ----- --24-- ----- 03--04- ----03 ----05 -02--- },
       q{matches are unchanged behind a leading call});

    is(runperl(prog => q{
        for my $s (qw(axa xxabab bxb ax)) {
            my $r = eval { $s =~ /(?1)x((?1)a|b)/ ? q{Y} : q{N} };
            print $r // ($@ =~ /^Infinite recursion/ ? q{R} : q{?});
        }
    }, stderr => 1), q{RRRN},
       q{a group that calls itself first still reports the recursion});

    # A verb after the first word of an arm does not stop the words
    # from being searched for. At a start where no word matches, the
    # trie fails before the verb could run. No subject here ends
    # where a verb would run with too little left to match: the two
    # compilers allow different lengths for that.
    my $verbs = runperl(prog => q{
        use re Debug => q{DUMP};
        qr/b(*:m)f|aw/; qr/b(*SKIP)f|aw/; qr/b(*PRUNE:p)f|aw/;
        qr/b(*COMMIT:c)f|aw/; qr/b(*F)f|aw/; qr/b(*ACCEPT)f|aw/;
    }, stderr => 1);
    is(scalar(() = $verbs =~ /^stclass AHOCORASICK-EXACT/mg), 6,
       'an arm that goes on to a verb still gives a word to search for');

    is(runperl(prog => q{
        our ($REGERROR, $REGMARK);
        for my $s (qw(bxa aabx bxaw bfaw aaaw xbxb)) {
            for my $rx (qr/b(*:m)f|aw/, qr/b(*SKIP)f|a(*:n)w/, qr/b(*PRUNE:p)f|aw/) {
                ($REGERROR, $REGMARK) = (q{-}, q{-});
                print $s =~ $rx ? qq{$-[0]$+[0]$REGMARK} : qq{!$REGERROR};
                print q{,};
            }
            print q{ };
        }
    }, stderr => 1), q{!m,!1,!p, !m,!n,!p, 241,24n,241, 02m,021,02p, 241,24n,241, !m,!1,!p, },
       'and the marks and the matches are as they were');
}

done_testing();
