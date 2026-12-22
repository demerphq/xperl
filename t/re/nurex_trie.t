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
    my $nested = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/(?:foo|bar|(?:baz|bop|bing)|zoop)/;
        print q{matched} if q{xbing} =~ $rx;
    }, stderr => 1);
    like($nested, qr/6 arms -> word trie EXACT .*combined nested arms.*Final program.*TRIE-EXACT.*matched/s,
         'one trie covers the inner words and both outer neighbours');

    my $nullable = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/(|a|ab)c/;
    }, stderr => 1);
    like($nullable, qr/word trie EXACT \(accepts empty word\).*TRIE-EXACT/s,
         'an empty arm can accept at the trie root');
    unlike($nullable, qr/stclass AHOCORASICK/, 'a nullable trie cannot filter starts alone');

    my $folded = runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/(ab|a)b*c/i;
        for (qw(xAbbc xaC)) {
            print qq{capture=$1\n} if /$rx/;
        }
    }, stderr => 1);
    like($folded, qr/TRIE-EXACTFU.*stclass ANYOFM\[Aa\]/s,
         'search for the shortest folded word and keep the trie for matching');
    like($folded, qr/capture=Ab.*capture=a/s, 'both words still capture');

    my $folded_tail = runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/(ab|ab*)bc/i;
        for (qw(xAbbc xaBC xabBbc)) {
            print qq{capture=$1\n} if /$rx/;
        }
    }, stderr => 1);
    like($folded_tail, qr/TRIE-EXACTFU.*stclass ANYOFM\[Aa\]/s,
         'the same search when an arm continues after its word');
    like($folded_tail, qr/capture=Ab.*capture=a.*capture=ab/s,
         'each arm with a continuation still captures');

    is(runperl(prog => q{
        print q{ok} if qq{x\x{fb00}c} =~ /(ff|f)c/iu;
    }), 'ok', 'the folded word can start with a ligature');

    is(runperl(prog => q{
        for (qw(c ac abc)) {
            print q{[}, $1, q{]} if /^(|a|ab)c$/;
        }
        my $s = q{a};
        while ($s =~ /(?:|a)/g) {
            print $-[0], $+[0];
        }
    }, stderr => 1), '[][a][ab]000111', 'empty words preserve source order and global retries');

    my $mixed = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/(cat|dog|[0-9]+|fox|hound)!/;
    }, stderr => 1);
    like($mixed, qr/partial trie: 2 words, 6 bytes.*partial trie: 2 words, 8 bytes.*Final program.*TRIE-EXACT.*PLUS.*TRIE-EXACT/s,
         'two word tries flank an ordinary quantified arm');

    is(runperl(prog => q{
        my $rx = qr/(cat|cater|([0-9]+)|fox|hound)!/;
        for (qw(cater! 44! hound!)) {
            print $1, $2 // q{-} if /$rx/;
        }
    }, stderr => 1), 'cater-4444hound-',
       'partial tries preserve retries and capture scope across an ordinary arm');

    unlike(runperl(prog => q{
        BEGIN { ${^RE_TRIE_MAXBUF} = -1 }
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/cat|dog|\d+|fox|hound/;
    }, stderr => 1), qr/partial trie|TRIE-EXACT/, 'disabled tries include partial groups');

    my $native = runperl(prog => q{
        use re Debug => qw(OPTIMISE OPTIMISEM DUMP);
        my $rx = qr/\A.(?:\xE9a|\xEFb)\z/;
        print q{native-ok} if qq{z\xEFb} =~ $rx;
    }, stderr => 1);
    like($native, qr/word trie EXACT.*2 bytes.*TRIE-EXACT.*native-ok/s,
         'native characters join adjacent text in trie words');

    is(runperl(prog => q{
        my $rx = qr/(?:a(?:cd){6}z|b(?:cd){6}x)/;
        print q{both} if re::_is_nurex($rx)
                      && (q{a}.(q{cd} x 6).q{z}) =~ $rx
                      && (q{b}.(q{cd} x 6).q{x}) =~ $rx;
    }, stderr => 1), 'both', 'repeat expansion cannot crowd out the last arm');

    is(runperl(prog => q{
        my $rx = qr/a(?:cd){30}z|b/;
        my $long = q{a}.(q{cd} x 30).q{z};
        my $s = chr(0x100).$long.q{b};
        while ($s =~ /$rx/g) {
            print $-[0], q{-}, $+[0], q{ };
        }
    }, stderr => 1), '1-63 63-64 ', 'shorter arm can match at the last character');

    is(runperl(prog => q{
        my $s = q{ababc};
        print $s =~ s/ab|abc/X/gr;
    }, stderr => 1), 'XXc', 'branch order survives emission');

    is(runperl(prog => q{
        my $rx = qr/(?<word>cat|cater|dog)(s)?/;
        print $+{word}, q{ }, $-[0] if q{xcater} =~ $rx;
        print q{ }, $1 if q{xcater!} =~ /(cat|cater|dog)!/;
    }, stderr => 1), 'cat 1 cater',
       'ordered words retry a longer prefix when the continuation fails');

    is(runperl(prog => q{
        my $rx = qr/(?|(?<w>0|1)|(?<w>cat|dog))([!])\k<w>/;
        for (qw(x1!1 xdog!dog)) {
            print $-[0], q{ }, $+{w}, $2 if /$rx/;
        }
    }, stderr => 1), '1 1!1 dog!',
       'both word representations retain branch reset capture identities');

    is(runperl(prog => q{
        my $n = 0;
        q{abc} =~ /(?:abc|abc)(?{++$n})(*FAIL)/;
        print $n;
    }, stderr => 1), '2', 'identical words retry the continuation for each arm');

    is(runperl(prog => q{
        my $rx = qr/abcdex|cde|z/;
        for my $s (q{abcde}, chr(0x100) . q{abcde}) {
            print $-[0], $& if $s =~ $rx;
        }
    }, stderr => 1), '2cde3cde', 'a failed word can contain a later start');

    is(runperl(prog => q{
        BEGIN { ${^RE_TRIE_MAXBUF} = -1 }
        print $1 if q{xcater!} =~ /(cat|cater|dog)!/;
    }, stderr => 1), 'cater', 'disabled tries retain ordered branch matching');

    is(runperl(prog => q{
        my $rx = qr/(?|(?<w>(?:cat|cater)|dog)|(?<w>fox))!\k<w>/;
        for (qw(cater!cater fox!fox)) {
            print $1, $+{w} if /$rx/;
        }
    }, stderr => 1), 'catercaterfoxfox',
       'a retry within nested words preserves branch reset captures');

    is(runperl(prog => q{
        my $n = 0;
        q{abc} =~ /(?:(?:abc|abc)|other)(?{++$n})(*FAIL)/;
        print $n;
    }, stderr => 1), '2', 'nested duplicate words each retry the continuation');

    is(runperl(prog => q{
        print $2 if q{ac} =~ /(?:a(b)|a(c))|z/;
        print $& if q{ababd} =~ /(?:(?:a|b)+|c)d/;
    }, stderr => 1), 'cababd', 'nested captures and quantifiers keep their scope');

    is(runperl(prog => q{
        my $rx = qr/(?|cat(?<part>e)X|cate(?<part>r))(!)\k<part>/;
        print $-[0], q{ }, $+{part}, $2, $^N if q{xcater!r} =~ $rx;
    }, stderr => 1), '1 r!!',
       'jump trie retries keep physical and logical captures separate');

    is(runperl(prog => q{
        my $rx = qr/ab(c)X|ab(c)Y|ab/;
        for (qw(abcY ab)) {
            print $&, q{ }, $1 // q{-}, $2 // q{-}, q{ } if /$rx/;
        }
    }, stderr => 1), 'abcY -c ab -- ',
       'equal prefixes can jump to different captures or the common exit');

    is(runperl(prog => q{
        print $2 if q{abd} =~ /a(b)(*THEN)c|ab(d)/;
    }, stderr => 1), 'd', 'THEN retries the next arm after a prefix match');

    is(runperl(prog => q{
        my @words = (q{aaa} .. q{zzz});
        my $arms = join q{|}, map { $_ . q{(?=!)} } @words;
        my $rx = qr/\A($arms)!\z/;
        for (qw(aaa mno zzz)) {
            print $1 if ($_ . q{!}) =~ $rx;
        }
        print q{bad} if q{zzz?} =~ $rx;
    }, stderr => 1), 'aaamnozzz',
       'early and late trie continuations can reach a distant capture exit');

    is(runperl(prog => q{
        my $words = join q{|}, 12120 .. 32645;
        my $rx = qr/\A([xy]($words)){2,4}?z\z/;
        for (qw(x12120y32645z x12120z x12120y14321x23456z)) {
            print $2, q{ } if /$rx/;
        }
    }, stderr => 1), '32645 23456 ',
       'a lazy repeat can cross a large trie and retain the last capture');

    is(runperl(prog => q{
        my $word = q{a} x 270000;
        my $rx = qr/\A(?:a(b)|$word(c)|a(d))\z/;
        for (q{ab}, $word . q{c}, q{ad}) {
            print $^N if /$rx/;
        }
    }, stderr => 1), 'bcd', 'a jump trie can skip a single oversized arm');

    is(runperl(prog => q{
        BEGIN { ${^RE_TRIE_MAXBUF} = -1 }
        my $word = q{a} x 270000;
        my $rx = qr/\A(?:a(b)|$word(c)|a(d))\z/;
        for (q{ab}, $word . q{c}, q{ad}) {
            print $^N if /$rx/;
        }
    }, stderr => 1), 'bcd', 'a long branch retains capture bounds with tries disabled');

    is(runperl(prog => q{
        my $s = chr(0xdf);
        utf8::downgrade($s);
        my $rx = qr/ss|xyz/id;
        print 0 + ($s =~ $rx);
        utf8::upgrade($s);
        print 0 + ($s =~ $rx);
    }, stderr => 1), '01', 'a byte subject keeps the dependent fold of ss');

    my $promoted_byte = runperl(prog => q{
        use re Debug => qw(DEPARSE PRETTY);
        my $sharp_s = qq{\N{U+DF}};
        utf8::downgrade($sharp_s);
        my $pattern = q{\A(?i:[s} . $sharp_s . q{])\N{U+61}\z};
        die q{expected a byte pattern} if utf8::is_utf8($pattern);
        my $rx = qr/$pattern/;
        my $matches = join q{}, map { 0 + ($_ =~ $rx) }
            q{sa}, q{ssa}, $sharp_s . q{a}, q{za};
        print qq{matches $matches\n};
    }, stderr => 1);
    like($promoted_byte, qr/^matches 1110$/m,
         'Unicode promotion preserves the full fold of a native sharp s in a class');

    is(runperl(prog => q{
        my $rx = qr/s(A)|ss(B)|ff(C)|ffi(D)/iu;
        for my $s (chr(0xdf).q{B}, chr(0xfb03).q{D}) {
            print $^N, $+[0] if $s =~ $rx;
        }
    }, stderr => 1), 'B2D2', 'a folded jump trie retries only at character boundaries');

    is(runperl(prog => q{
        my $s = chr(0x212a);
        print 0 + ($s =~ /k|x/iu), 0 + ($s =~ /k|x/iaa);
        print 0 + (q{A} =~ /a|b/i);
    }, stderr => 1), '101', 'folded one-byte alternatives retain their character rules');

    # Alternatives directly under a lookaround or an atomic group.
    my $inside = runperl(prog => q{
        use re Debug => qw(DUMP);
        for my $p (q{x(?=foo|bar)}, q{(?!ab|ac)\w}, q{(?<=a|bc)d}, q{(?<!ab|cd)e}, q{(?>foo\d|fob\w)x}) {
            print STDERR qq{PATTERN $p\n};
            my $rx = qr/$p/;
        }
    }, stderr => 1);
    my %program = $inside =~ /^PATTERN (\S+)\n(.*?)(?=^PATTERN|\z)/msg;
    is(scalar keys %program, 5, 'each pattern in the lookaround set was dumped');
    for my $p (sort keys %program) {
        like($program{$p}, qr/TRIE-EXACT/, "/$p/ uses a trie");
        unlike($program{$p}, qr/BRANCH/, "/$p/ has no branches left");
    }

    is(runperl(prog => q{
        for my $t ([q{x(?=foo|bar)}, q{xfo xbar}], [q{(?!ab|ac)\w}, q{abac}], [q{(?<=a|bc)d}, q{cd bcd ad}],
                   [q{(?<!ab|cd)e}, q{abe cde xe}], [q{(?>foo\d|fob\w)x}, q{fobx fob1x}], [q{(?>ab|abc)c}, q{abc abcc}],
                   [q{(?=ab(*THEN)x|a)a}, q{ab}], [q{(?>a|ab)+c}, q{aabc aac}], [q{(?i)(?<=ss|k)x}, qq{\xdfx Kx}]) {
            my ($p, $s) = @$t;
            my @at;
            push @at, $-[0] while $s =~ /$p/g;
            print join(q{,}, @at), q{;};
        }
    }, stderr => 1), '4;1,3;5,8;9;5;0,4;0;5;4;', 'tries inside lookaround and atomic groups match as branches do');

    # A group that is a whole arm gives its arms to the outer trie, also
    # when text follows the words. A control verb in the group keeps
    # the alternations apart.
    my $flat = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/a\d|(?:b\d|(?:c\w|e\d))|d\d/;
    }, stderr => 1);
    like($flat, qr/5 arms -> jump trie EXACT \(combined nested arms\).*Final program.*TRIE-EXACT.*<e> \(20\)/s,
         'one jump trie covers nested arms with continuations');
    unlike($flat, qr/BRANCH/, 'and no branches are left');

    my $verb = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/a\d|(?:b(*THEN)\d|c\d)|d\d/;
    }, stderr => 1);
    like($verb, qr/nested continuations with a verb.*Final program.*BRANCH/s,
         'a verb in a nested arm keeps the branches');

    is(runperl(prog => q{
        for my $t ([q{a\d|(?:b\d|(?:c\w|e\d))|d\d}, q{ax b1 cz e9 ez d2}], [q{(?:a(\d)|(?:b(\w)|c))\1?x}, q{a11x bzx cx}],
                   [q{^(?:ab|(?:a|abc)c)$}, q{ac abcc ab}], [q{(?:a\d|(?:ab\w|a))+$}, q{a1abca}]) {
            my ($p, $s) = @$t;
            my @at;
            push @at, $-[0] . (defined $+ ? $+ : q{}) while $s =~ /$p/g;
            print join(q{,}, @at), q{;};
        }
    }, stderr => 1), '3,6,9,15;01,5z,9;;0;', 'nested jump arms match as branches do');
}

{
    local $ENV{PERL_NUREX} = 1;
    like(runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/(*sr:ab|ac)/;
    }, stderr => 1), qr/SROPEN.*TRIE-EXACT.*SRCLOSE/s,
       'the script check encloses the trie');
    is(runperl(prog => q{
        for my $s (q{ab}, q{ac}, qq{a\x{3b1}}, qq{\x{3b1}\x{3b2}}) {
            print 0 + ($s =~ /\A(*sr:ab|ac|a\x{3b1}|\x{3b1}\x{3b2})\z/);
        }
        print 0 + (q{abc} =~ /\A(*sr:a|ab)c\z/);
        print 0 + (q{abc} =~ /\A(*asr:a|ab)c\z/);
    }, stderr => 1), '110110', 'script runs reject mixed scripts and preserve atomicity');
}

{
    local $ENV{PERL_NUREX} = 1;
    like(runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/(?:\d+foo|\d+bar|\d+baz)/;
    }, stderr => 1), qr/factor common class.*TRIE-EXACT/s,
       'sharing a digit run exposes the words to the trie');
    is(runperl(prog => q{
        print $& if q{12X} =~ /(?:\d+2|\d+X|\d+Y)/;
        print $& if q{axyz} =~ /(?:[ab]x|[ba]xy|[ab]xyz)z/;
    }, stderr => 1), '12axyz',
       'the first arm can shorten its run and the trie can retry a longer word');
}

done_testing();
