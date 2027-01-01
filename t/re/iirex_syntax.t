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
    local $ENV{PERL_IIREX} = 1;
    is(runperl(prog => q{
        my $rx = qr/(a)(?P<x>b)(?<y>c)\g{x}\k{y}(?P=x)\k<y>/n;
        print qq{$1 $2 $#+} if re::_is_iirex($rx) && q{abcbcbc} =~ $rx;
    }, stderr => 1),
       'b c 2', '/n counts only named captures');

    like(runperl(prog => q{qr/\k<absent>(?<x>a)/}, stderr => 1),
         qr/Reference to nonexistent named group/,
         'reject a name still missing at the end of the pattern');

    like(runperl(prog => q{qr/(?+2)(?|(a)|(b))/}, stderr => 1),
         qr/Reference to nonexistent group/,
         'forward calls count a shared number once');
    for my $call (qw((?2) (?-3) (?+1) (?&absent))) {
        my $error = runperl(prog => "qr/(?|(a)|(b))$call/", stderr => 1);
        like($error, qr/Reference to nonexistent (?:named )?group/,
             "reject unresolved call $call after branch reset");
    }

    like(runperl(prog => q{qr/(?(DEFINE)(a)|(b))/}, stderr => 1),
         qr/does not allow branches/, 'DEFINE cannot have an else arm');
    like(runperl(prog => q{qr/(?(R&absent)a|b)/}, stderr => 1),
         qr/Reference to nonexistent named group/,
         'reject an unknown name in a recursion condition');

    is(runperl(prog => q{
        my $source = q{(?&z)} . (q{(a)} x 60) . q{(?<z>b|c)(?61)};
        my $rx = qr/$source/;
        my $text = q{c} . (q{a} x 60) . q{bc};
        print qq{$#+ $-[61] $+{z} $+[0]}
            if re::_is_iirex($rx) && $text =~ $rx;
    }, stderr => 1), '61 61 b 63', 'calls on both sides of a late definition');

    is(runperl(prog => q{
        my $rx = qr/(?=(?<x>ab))|ab|c/;
        die q{wrong engine} unless re::_is_iirex($rx);
        my $s = chr(0x100).q{abc};
        for (1..4) {
            last unless $s =~ /$rx/g;
            print $-[0], q{..}, $+[0], q{:}, $+{x} // q{-}, q{ };
        }
    }, stderr => 1), '1..1:ab 1..3:- 3..4:- ',
       'global lookahead can retry a consuming arm at the same position');

    is(runperl(prog => q{
        my $rx = qr/(?=b)|b|/;
        die q{wrong engine} unless re::_is_iirex($rx);
        my $s = q{ab};
        for (1..5) {
            last unless $s =~ /$rx/g;
            print $-[0], q{..}, $+[0], q{ };
        }
    }, stderr => 1), '0..0 1..1 1..2 2..2 ',
       'global lookahead progresses past empty matches');

    is(runperl(prog => q{
        my $rx = qr/a(?=bc)b|a|b|c/;
        die q{wrong engine} unless re::_is_iirex($rx);
        for my $s (q{abcb}, q{ab}) {
            while ($s =~ /$rx/g) {
                print $-[0], q{..}, $+[0], q{ };
            }
            print qq{\n};
        }
    }, stderr => 1), "0..2 2..3 3..4 \n0..1 1..2 \n",
       'lookahead leaves later input and shorter consuming arms available');

    for my $body ('a{256}', 'xa{0,255}', 'a+', '(?R)') {
        like(runperl(prog => "qr/(?<=$body)b/;", stderr => 1),
             qr/Lookbehind longer than 255 not implemented/,
             "reject lookbehind with width beyond the limit in $body");
    }

    like(runperl(prog => q{
        qr/(?<=(?&x))b(?(DEFINE)(?<x>a(?&y))(?<y>b(?&x)))/;
    }, stderr => 1), qr/Lookbehind longer than 255 not implemented/,
       'a cycle of calls in lookbehind has no finite upper bound');

    like(runperl(prog => q{qr/(?<=(a|aa))b/;}, stderr => 1),
         qr/Variable length positive lookbehind with capturing is experimental/,
         'warn about a capture inside variable length lookbehind');

    is(runperl(prog => q{
        my $rx = qr/ a b # quantify the b
                      + c /x;
        print $& if re::_is_iirex($rx) && q{abbc} =~ $rx;
    }, stderr => 1), 'abbc', '/x skips comments before a quantifier');

    is(runperl(prog => q{
        use warnings;
        my $rx = qr/(?:ca{0}|da{0})+/;
        print $& if q{cd} =~ $rx;
    }, stderr => 1), 'cd', 'a literal before {0} gives the group width');

    is(runperl(prog => q{
        my $rx = qr/(?s:.)(?-s:.)/;
        my $nl = chr(10);
        print q{ok} if re::_is_iirex($rx)
                    && ($nl.q{a}) =~ $rx && (q{a}.$nl) !~ $rx;
    }, stderr => 1), 'ok', 'dot uses the flags of its enclosing group');

    is(runperl(prog => q{
        my $nl = chr(10);
        my $s = q{a}.$nl;
        print q{end} if $s =~ /\Aa\Z/ && $s !~ /\Aa\z/;
        $s = $nl.$s;
        print q{ line} if $s =~ /(?m:^a$)/ && $s !~ /^a$/ && $s !~ /(?m)\Aa$/;
    }, stderr => 1), 'end line', 'line anchors and absolute string ends');

    is(runperl(prog => q{
        my $s = chr(256).q{a};
        print q{ok} if $s =~ /\ba/a && $s =~ /\Ba/u && $s !~ /\ba/u;
    }, stderr => 1), 'ok', 'word boundaries use the pattern character set');

    is(runperl(prog => q{
        my $pat = q{(?x) \b strict \.pmc? \z};
        my $rx = qr/$pat/;
        print q{ok} if re::_is_iirex($rx) && q{lib/strict.pm} =~ $rx
                    && q{strict.pmc} =~ $rx && q{unstrict.pm} !~ $rx;
    }, stderr => 1), 'ok', 'extended pattern used when loading strict');

    is(runperl(prog => q{
        my $s = q{ab}.chr(10).q{cd};
        my @lines = split /^/, $s;
        my @whole = split /\A/, $s;
        print scalar @lines, q{ }, scalar @whole;
    }, stderr => 1), '2 1', 'split distinguishes a caret from an absolute anchor');

    is(runperl(prog => q{
        print q{boundary} if q{ab} =~ /(?:\Bb+)\b{wb}/d;
        my $s = chr(utf8::unicode_to_native(0xe9));
        for (1, 2) {
            print q{ word} if $s =~ /\w\b{wb}/d;
            print q{ class} if $s =~ /[\w!]\b{wb}/d;
            utf8::upgrade($s);
        }
    }, stderr => 1), 'boundary word class word class',
       'a braced boundary applies Unicode rules to earlier /d atoms');

    like(runperl(prog => q{qr/(|*)b/}, stderr => 1),
         qr/Quantifier follows nothing .*\* <-- HERE /,
         'point just past the quantifier at the start of an arm');
    like(runperl(prog => q{qr/(*)/}, stderr => 1),
         qr/Unknown verb pattern .*\) <-- HERE /,
         'an empty verb needs a colon to mean MARK');
    like(runperl(prog => q{qr/(?|(a)|(b))\g{-3}/}, stderr => 1),
         qr/Reference to nonexistent or unclosed group .*\- <-- HERE 3/,
         'a relative backreference cannot precede the first physical group');
    like(runperl(prog => q{qr/(*MARK)/}, stderr => 1),
         qr/has a mandatory argument/, 'MARK requires a name');

    is(runperl(prog => q{
        my $rx = qr/(?|(a)(b)(c)(d)(e)(f)|(g)(h)(i)(j))\10/;
        print q{ok} if (q{abcdef}.chr(8)) =~ $rx && (q{ghij}.chr(8)) =~ $rx;
    }, stderr => 1), 'ok', 'six logical captures leave backslash 10 octal');

    is(runperl(prog => q{
        my $rx = qr/(?|(a)|(b))(c)(d)(e)(f)(g)(h)(i)(j)(k)\10/;
        print q{ok} if q{acdefghijkk} =~ $rx && q{acdefghijkj} !~ $rx;
    }, stderr => 1), 'ok', 'ten logical captures make backslash 10 a reference');

    is(runperl(prog => q{
        for my $rx (qr/^(*sr:a|ab)c$/, qr/^(*asr:a|ab)c$/,
                    qr/^(*script_run:(*sr:a|ab)c)$/,
                    qr/^(*script_run:(*atomic_script_run:a|ab)c)$/) {
            print 0 + (q{abc} =~ $rx);
        }
    }, stderr => 1), '1010', 'nested script runs retain atomic group semantics');

    is(runperl(prog => q{
        my $rx = qr/^(*sr:(?<word>.+))$/;
        print $+{word} if q{ab} =~ $rx;
        print q{bad} if (q{a}.chr(0x393)) =~ $rx;
    }, stderr => 1), 'ab', 'check the script of the entire captured span');

    is(runperl(prog => q{
        my $s = q{ababc};
        my $rx = qr/(a)\Kb/;
        $s =~ s/$rx/$1/g;
        print $s if re::_is_iirex($rx);
    }, stderr => 1), 'aaaac', 'reset the start of a substitution after a capture');

    like(runperl(prog => q{qr/(?=(?>a\K))/}, stderr => 1),
         qr/not permitted in lookahead.*K <-- HERE /,
         'an atomic group inside lookahead still disallows a match reset');

    like(runperl(prog => q{qr/(?a-x/}, stderr => 1),
         qr/not terminated .*x <-- HERE /, 'unfinished inline modifiers');

    like(runperl(prog => q{qr/(?PX<n>foo)/}, stderr => 1),
         qr/not recognized .*PX <-- HERE /, 'invalid group after P');

    is(runperl(prog => q{
        for my $p (q{a} x 511, q{a} x 512, q{|} x 512, q{()} x 256,
                   q{[a]} x 170, q{(} x 256 . q{)} x 256) {
            my $rx = qr/$p/;
            print q{Y} if re::_is_iirex($rx) && (q{a} x 512) =~ $rx;
        }
    }, stderr => 1), 'YYYYYY', 'dense trees fit within the source limit');

    is(runperl(prog => q{
        my $p = q{(a)} x 256 . q{(?:(b)|cd)+b\z};
        my $rx = qr/$p/;
        for my $suffix (qw(cdb bb)) {
            print $256, $257 // q{-}
                if re::_is_iirex($rx) && (q{a} x 256 . $suffix) =~ $rx;
        }
    }, stderr => 1), 'a-ab', 'backtrack across a complex loop after 256 captures');

    is(runperl(prog => q{
        my $p = q{([ab])} x 512 . q{(?|(?<w>x)|(?<w>y))\k<w>};
        my $rx = qr/$p/;
        print $512, $513, $+{w} if (q{b} x 512 . q{yy}) =~ $rx;
    }, stderr => 1), 'byy', 'grow the class and capture tables across a branch reset');

    is(runperl(prog => q{
        my $p = chr(0xe9) x 512;
        my $s = chr(0xc9) x 512;
        my $rx = qr/$p/ui;
        print $+[0] if re::_is_iirex($rx) && $s =~ $rx;
    }, stderr => 1), '512', 'one folded non-ASCII atom per byte');

    is(runperl(prog => q{
        for my $prefix (q{x} x 513, q{x} x 66000, q{.} x 66000) {
            my $p = $prefix . q{(?|(?<v>a)|(?<v>b))\k<v>};
            my $s = (q{x} x length $prefix) . q{bb};
            my $rx = qr/$p/;
            print $+[0], q{ }, $1, q{ }, $+{v}, q{ } if re::_is_iirex($rx) && $s =~ $rx;
        }
    }, stderr => 1), '515 b b 66002 b b 66002 b b ',
        'preserve capture identities past 16-bit source, literal and node offsets');

    like(runperl(prog => q{qr/(a/}, stderr => 1),
         qr/Unmatched \( .*\( <-- HERE /, 'report a missing close parenthesis in a short pattern');

    is(runperl(prog => q{
        for my $p (q{\k<missing>+}, q{\g{ missing }}, q{(?&missing)*},
                   q{(?(<missing>)yes|no)}, q{(?(R&missing)yes|no)}) {
            eval { qr/$p/ };
            print q{Y} if index($@, q{missing <-- HERE }) >= 0;
        }
    }, stderr => 1), 'YYYYY', 'mark the name when binding a missing capture');

    is(runperl(prog => q{
        for my $n (0..255) {
            my $s = q{a}.chr($n).q{b};
            my $rx = qr/^\Q$s\E$/;
            die $n unless re::_is_iirex($rx) && $s =~ $rx;
        }
        print q{ok};
    }, stderr => 1), 'ok', 'quotemeta can escape every byte including controls');

    is(runperl(prog => q{
        my $brace = chr(123);
        for my $p ($brace, q{a}.$brace, q{a}.$brace.q{1}) {
            my $rx = qr/$p/;
            print q{Y} if re::_is_iirex($rx) && $p =~ $rx;
        }
    }, stderr => 1), 'YYY', 'an incomplete quantifier can be literal text');

    is(runperl(prog => q{
        my $rx = qr/(?p)a/;
        print ${^PREMATCH}, ${^MATCH}, ${^POSTMATCH}
            if re::_is_iirex($rx) && q{bat} =~ $rx;
    }, stderr => 1), 'bat', 'inline p preserves the surrounding match text');

    like(runperl(prog => q{qr/a[]b/}, stderr => 1),
         qr/Unmatched \[ .*a\[ <-- HERE /, 'point to the unmatched bracket');

    like(runperl(prog => q{
        use warnings;
        my $rx = qr/(?:\b)+x/;
    }, stderr => 1), qr/Quantifier unexpected on zero-length expression/,
        'warn when a repeated group can only match the empty string');

    is(runperl(prog => q{
        use warnings;
        local $SIG{__WARN__} = sub {
            print q{W} if index($_[0], q{Quantifier unexpected}) >= 0;
        };
        for my $p (q{(?&f){0}(?<f>)}, q{(?1){2}(?=x)()},
                   q{(?&f){2}(?<f>x){0}}, q{(?&f)?(?<f>)},
                   q{(?&f){2}(?<f>())}) {
            my $rx = qr/$p/;
            print q{.};
        }
    }, stderr => 1), '.....', 'no repeat warnings for calls');

    is(runperl(prog => q{
        my $p = q{\c}.chr(0x30cd);
        my $rx = eval { qr/$p/ };
        print q{ok} if !$rx && utf8::valid($@)
                    && index($@, $p.q{ <-- HERE }) >= 0;
    }, stderr => 1), 'ok', 'keep the error marker outside a multibyte character');

    like(runperl(prog => q{qr/(a)\kx/}, stderr => 1),
         qr/Sequence \\k\.\.\. not terminated in regex; marked by <-- HERE in m\/\(a\)\\k <-- HERE x\//,
         'mark an unterminated named reference after its introducer');

    like(runperl(prog => q{my $p = q{(a)} x 65534; qr/$p/}, stderr => 1),
         qr/^Too many capture groups \(limit is 65533\) in regex m\//,
         'report the capture limit as the existing compiler does');

    # The existing compiler has no such limit.
    like(runperl(prog => q{my $p = q{(?{1})} x 65537; eval qq{qr/$p/}; print $@},
                 stderr => 1),
         qr/^Too many code blocks \(limit is 65536\) in regex m\//,
         'report the limit on embedded code blocks');

    # The empty name can only match the empty string, like an empty group.
    # The existing compiler gives the same warnings.
    my $many = 'matches null string many times';
    my $zero = 'Quantifier unexpected on zero-length expression';
    for my $case (['+', $many], ['*', $many], ['{2,}', $many], ['?'], ['{0,2}'],
                  ['{2}', $zero], ['+?', $many, $zero])
    {
        my ($quantifier, @want) = @$case;
        for my $atom ('\N{PERL_EMPTY_STRING}', '(?:\N{PERL_EMPTY_STRING})', '(?:)') {
            my @warnings;
            local $SIG{__WARN__} = sub { push @warnings, $_[0] };
            my $rx = do { use re 'iirex'; qr/a$atom$quantifier/ };
            my @got = map { /(\Q$many\E|\Q$zero\E)/ ? $1 : $_ } @warnings;
            is("@got", "@want", "warnings for /a$atom$quantifier/");
        }
    }
}

{
    # What a literal "{" follows has to be seen in the source, as an empty
    # group leaves nothing in the tree.
    my $brace = 'Unescaped left brace in regex is';
    for my $case (['(?:^){b', 0], ['(?:(?:\A)){b', 0], ['(?m)^{b', 0],
                  ['(?i:(?s)^(?i)){b', 0], ['(?n)(^){b', 0],
                  ['(?|^){b', 0], ['(?|\A){b', 0], ['(?|(?:^)){b', 0],
                  ['(?:(?|^)){b', 0], ['(?:(?|(?:^))){b', 0], ['(?m)(?|^){b', 0],
                  ['(?|^|x){b', 1], ['(?|(^)){b', 1],
                  ['(?:){b', 1], ['a(?:){b', 1], ['(?=){b', 1],
                  ['(*PRUNE)(?:){b', 1], ['(*EMPTY){b', 1],
                  ['(?:^|){b', 1], ['(?:|^){b', 1],
                  # Empty patterns beside the anchor do not count.
                  (map { ["$_\{b", 0] }
                       '(?:^(?:))', '(?:(?:)^)', '(?:(?|)^)', '(?|(?:)^)', '(?|^(?|))',
                       '(?:(?:(?:)(?:))^)', '(?:(*E)^)', '(?:^(*EMPTY))',
                       '(?:(?i)(?:)(?:(?:)\A(?:))(?s:))', '(?n:()(^))',
                       '(*fc:^(*fc:))', '(?:(?#)(*retain_capture_mode:)^)'),
                  (map { ["$_\{b", 1] }
                       '^(?:)', '(?:(?:)(?:))', '(?:(?:)^^)', '(?:^(?:)^)', '(?:(?:|)^)',
                       '(?:^(?:|))', '(?:(?:)*^)', '(?:(*E)?^)', '(?:(?:)^?)', '(?:(?=)^)',
                       '(?:(?>)^)', '(?:()^)', '(?:(?:)$)', '(?:(?:)(^))', '(?:(?:)(?>^))',
                       '(?:(*PRUNE)^)'))
    {
        my ($pattern, $operand) = @$case;
        my @warnings;
        local $SIG{__WARN__} = sub { push @warnings, $_[0] };

        my $rx = do { use re 'iirex'; qr/$pattern/ };
        ok(re::_is_iirex($rx), "/$pattern/ is compiled");
        is(scalar(grep /^$brace passed through/, @warnings), $operand,
           $operand ? '... with a warning' : '... without a warning');

        @warnings = ();
        $rx = eval {
            no warnings 'experimental::re_strict';
            use re 'iirex', 'strict';
            qr/$pattern/;
        };
        if ($operand) {
            like($@, qr/^$brace illegal here/, '... and is refused under strict');
        }
        else {
            is(scalar(grep /^$brace passed through/, @warnings), 1,
               '... and warns under strict');
        }
    }
}

{
    # Lint has another message for what is optional, and the other levels say
    # nothing about it.
    my $many = 'Quantifier unexpected on zero-length expression';
    my $optional = 'Quantifier makes a zero-length expression optional';
    for my $verb (qw(PRUNE fold_break FAIL ACCEPT COMMIT THEN SKIP MARK:name)) {
        for my $case (['{2}', $many], ['*', $many], ['{0}', $many], ['{1,3}', $many],
                      ['?'], ['??'], ['?+'], ['{0,2}'], ['{,3}'])
        {
            my ($count, @want) = @$case;
            my $pat = "(*$verb)$count";
            for my $strict (0, 1) {
                my @warnings;
                local $SIG{__WARN__} = sub { push @warnings, $_[0] =~ s/ in regex.*//sr };
                my $re = $strict
                    ? do { no warnings 'experimental::re_strict';
                           use re 'iirex', 'strict'; qr/$pat/ }
                    : do { use re 'iirex'; qr/$pat/ };
                is("@warnings", "@want", "warnings for /$pat/ (strict=$strict)");
            }
            eval { use re 'iirex', 'lint'; qr/$pat/ };
            my $refusal = @want ? $many : $optional;
            like($@, qr/^$refusal/, "lint refuses /$pat/");
        }
    }

    # So it is with other things that take no text.
    for my $atom ('(?{1})', '(?:(?{1}))', '(?:(?{1})\b)', '(*{1})', '(?=a)', '(?:\b)', '(?:)') {
        for my $count ('?', '??', '?+', '{0,2}', '{,3}') {
            my $pat = "a$atom$count";
            use re 'eval';
            for my $strict (0, 1) {
                my @warnings;
                local $SIG{__WARN__} = sub { push @warnings, $_[0] =~ s/ in regex.*//sr };
                my $re = $strict
                    ? do { no warnings 'experimental::re_strict';
                           use re 'iirex', 'strict'; qr/$pat/ }
                    : do { use re 'iirex'; qr/$pat/ };
                is("@warnings", "", "no warnings for /$pat/ (strict=$strict)");
            }
            eval { use re 'iirex', 'lint'; qr/$pat/ };
            like($@, qr/^$optional/, "lint refuses /$pat/");
        }
    }
}

{
    # Both compilers give the same messages, errors included, at each level
    my %level = (
        default => "",
        strict  => "no warnings 'experimental::re_strict'; use re 'strict';",
        lint    => "use re 'lint';",
    );
    my @patterns = (
        # Without a meaning, or not what was written
        '\y', 'ab\y{2}', '(?i)\y', 'a{3,1}', '(?:a|b){3,1}?', '(a){1,0}+',
        '\x{80000000}', 'a\N{U+80000000}{2}', '(?a)[\x{80000000}]',
        '[a-\N{PERL_EMPTY_STRING}]', '[[:alpha]]', '[:alpha:]', '(?g-c)a',
        '(?-p)a', '(?p)a', '(?^ip:a)', '(?^up:a)',

        # Only suspicious
        '{b', 'a|{2}', '^{b', '(?:a)+{b', '\18', '(?i)\08', '(?a)\b{wb}',
        '(?aa:\B{ sb })', '(?xx)[a#]',
        'a\x{41_}', '\o{1__01}', '(?i)\x{_41}', '\c;', '(?i)\c!+',
        '\x{110000}', '[\x{110000}]', '(?[ [A-z] ])',
        '^*', 'a(?:^|$)+', '(?=a){2}b', '(?!a){1,3}', '(?=(a)){2}', '(?:\b){0}',
        '(?:)(?=a)+', '(?i)^*',
        'a{2}?', '(?i:s{2}?)', 'a{2}+', '((?:[ab]\d)){2,2}+', '(?:a|ab){2}+',
        '\p{Hyphen}', '(?p)a\18{b', '[\c;\p{Hyphen}]',
        '\x6z', '\x6', '[a\x6]', '(?i)\x6+', '\x6-\x{110000}',
        '[A-Z-0]', '[A-z]', '(?i)[A-z]', '\P{^L}+',
        '\10', '(?i)ab\1234', '(?|(a)|(b))\11*', '(a)' x 10 . '\10+',
        '\0011', '(?i)a\0018?', '[\0011]',

        # What the parts of the pattern show
        '^?', '\x{e9}(?=a){0,3}?', '(?x) \b ? a', '(?(?=a)b|(?!c)?)',
        '(?(*pla:(a))b)?', '(*EMPTY)?', '\N{PERL_EMPTY_STRING}?',
        'a|b|a', 'ab+|c|ab+', "\xe9|\\x{100}|\xe9", '(?u:a|a)', 'a|(?u)b|a',
        '(?|(a)|(a))', '(*asr:ab|ab)', '(*atomic:|)', '(?>|)', '(?!a|a)',
        '^ab|c', "\xe9|\\x{100}\\z", '(?:^a)|b', '^\s+|\s+$', '^$|ab',
        'ab^c', 'ab$c', 'ab$cd', '(?i)ab$cd', '(?i)ab$ss', 'ab\N{U+100}^',
        '$[^a]\X', '^\R\A', '(?:ab$|c)de{2}', '(?(?=a)$|b)cd',
        'ab(.*?)', "\xe9\\x{100}??", '(?i)abc+?', '(?x) ab (?: c*? ) # d',
        'ab??\N{PERL_EMPTY_STRING}', '\w??', 'a*?|b', '(?:a*?)+', '(a??)+',
        '(*retain_capture_mode:(?:a*?)+)', '(*sr:a*?)', '(?<=ab??)',
        '\1(ab)', 'ab\g{-1}(c)', '(a)|bc\1', '(?<n>ab\k<n>)', '(?P=n)(?<n>a)',
        '(?|(a)|b\1(c))', '(?:\1|(a))+', '(?n:(a)(?<n>b))\2',
        '(?(?=(a))\1|\1)', '(?(1)\1|(a))',

        # What 'strict' refuses comes first
        '{b\y', '\18[[:alpha]]', '\c;(?-p)', '\x{4__1}\x{}',
        '(?a)\b{wb}[a-\d]', '{b(', '{b(?<=a*)',
    );

    for my $pattern (@patterns) {
        for my $level (qw(default strict lint)) {
            my @messages;
            for my $compiler ("no re 'iirex';", "use re 'iirex';") {
                my $said = '';
                local $SIG{__WARN__} = sub { $said .= $_[0] };
                eval "$compiler use warnings; $level{$level} qr/\$pattern/; 1"
                    or $said .= "died: $@";
                push @messages, $said =~ s/ at \(eval \d+\) line \d+\.$//gmr;
            }
            is($messages[1], $messages[0], "$level: the messages for /$pattern/");
        }
    }
}

{
    # A name for one character is read as a class when it is under /i
    for my $test ([ 'strict', '80000000' ], [ 'lint', '80000000' ],
                  [ 'lint', '110000' ])
    {
        my ($level, $number) = @$test;
        ok(! eval "no warnings; use re 'iirex', '$level'; qr/(?i)a\\N{U+$number}/",
           "$level: a name for 0x$number under /i is refused");
        like($@, qr/^Code point 0x$number is not Unicode.*\{U\+$number\} <-- HERE/,
             '... with the marker behind it');
    }
}

{
    # A warning is about the pattern as it was written. An alternative that a
    # rewrite finds to be impossible still has its width.
    my $zero = 'Quantifier unexpected on zero-length expression';
    my $lookbehind = 'Variable length positive lookbehind with capturing is experimental';
    for my $case (
        ['(?:(?=a)b|)+'], ['(?:||(?=a)[bc])++'], ['(?:(?:)|(?=a)b){1}c'],
        ['(?:(?=a)|(?!b)){2}c', $zero], ['(?:){1}ab', $zero],
        ['(?<=(?:(?=a)bcc|(c)))a', $lookbehind], ['(?<=(?:bcc|(c)))a', $lookbehind],
        ['(?<=(?:(?=a)b|(c)))a'],
    ) {
        my ($pattern, @want) = @$case;
        for my $compiler (0, 1) {
            my @warnings;
            local $SIG{__WARN__} = sub { push @warnings, $_[0] =~ s/ in regex.*//sr };
            my $rx = $compiler ? do { use re 'iirex'; qr/$pattern/ }
                               : do { no re 'iirex'; qr/$pattern/ };
            is("@warnings", "@want",
               "warnings for /$pattern/ from the " . ($compiler ? 'iirex' : 'old') . ' compiler');
        }
    }

    # The old compiler joins the text around the empty group first, and then
    # does not see it.
    for my $pattern ("(?:ss(?:){1}|c)", "(?:c(?:|){1}[as]|c)", "(?:a|(?:){1}(?=a)b)") {
        my @warnings;
        local $SIG{__WARN__} = sub { push @warnings, $_[0] =~ s/ in regex.*//sr };
        my $rx = do { use re 'iirex'; qr/$pattern/ };
        is("@warnings", $zero, "warnings for /$pattern/");
    }
}

{
    # The number of a group in a condition can have any size, and no pattern
    # has a group with such a number. The matches are in re_tests.
    for my $condition (map { ($_, "R$_", "+$_") } 2147483648, '9' x 26) {
        for my $compiler (0, 1) {
            local $ENV{PERL_IIREX} = $compiler;
            my $name = "($condition) from the " . ($compiler ? 'iirex' : 'old') . ' compiler';
            my $dump = runperl(prog => qq{
                use re qw(Debug DUMP);
                my \$rx = qr/(?($condition)a|b)/;
                no re;
                print qq{engine:}, 0 + re::_is_iirex(\$rx), qq{ };
                print q{ab} =~ \$rx ? qq{match:\$-[0]\\n} : qq{no match\\n};
            }, stderr => 1);

            like($dump, qr/\b(?:GROUPP\d+|INSUBP) .*\bIFTHEN\b/s, "the dump shows $name");
            like($dump, qr/engine:$compiler match:1$/m, "... and $name is false");
        }
    }
}

# All the warnings that a pattern has, in the order in which they come. Those
# of the old compiler are here where they are different.
{
    my $clear = '... is more clearly written simply as ...';
    my $zero = 'Quantifier unexpected on zero-length expression';
    my $many = '... matches null string many times';
    my $less = "Quantifier {n,m} with n > m can't match";
    my $lazy = "Useless use of greediness modifier '?'";

    my sub warnings_of {
        my ($pattern, $iirex, $category) = @_;
        my @warnings;
        local $SIG{__WARN__} = sub {
            push @warnings, $_[0] =~ s/ in regex.*//sr =~ s/^"\\c.*?" /... /sr
                                  =~ s/" at .*|(?<=as )".*/.../sr
                                  =~ s/^.*(?= matches null)/.../sr;
        };
        eval "no warnings; use warnings '$category';"
           . ($iirex ? 'use' : 'no') . " re 'iirex'; qr/\$pattern/"
            or push @warnings, "refused: $@";
        return join '|', @warnings;
    }

    # In a set expression an escape for a printable character has a warning of
    # its own
    for my $case (
        ['(?[ \c; ])',          '',     $clear],
        ['(?[ [\c;] ])',        '',     $clear],
        ['(?[ [\c;-\c;] ])',    '',     $clear],
        ['(?[ [!-\c;] ])',      '',     'Ranges of ASCII printables should be some'
                                      . ' subset of "0-9", "A-Z", or "a-z"'],
        ['(?[ \c; ])\x{100}',   '',     $clear],
        ['\c;(?[ \c; ])',       $clear, $clear],
        ['\c;[\c;]',            "$clear|$clear", ''],
        ['(?[ \cA ])',          '',     ''],
    ) {
        my ($pattern, $syntax, $regexp) = @$case;
        is(warnings_of($pattern, 1, 'syntax'), $syntax, "syntax warnings for $pattern");
        is(warnings_of($pattern, 1, 'regexp'), $regexp, "regexp warnings for $pattern");
    }
    is(warnings_of('(?[ \c; ])', 0, 'syntax'), $clear,
       'the old compiler has a syntax warning in a set');

    # What a call matches is said elsewhere, so it does not count as something
    # that takes no text
    is(warnings_of($_, 1, 'regexp'), '', "no warning for $_")
        for '(?1){3}(\b)', '(?1){3}()', '(?&f){2}(?<f>)', '(?1){1,2}(\b)', '(?1)+(\b)',
            '(?:(?1)){3}(\b)', '(?:(?1)\b){3}(\b)', '(\b)(?1){2}', '(?R){2}';
    is(warnings_of($_, 1, 'regexp'), $zero, "a warning for $_")
        for '(?=(?1)){3}(\b)', '(?1)(?=a){3}(\b)', '(?1){0}(?=a){2}(a)';

    # A warning about something at the end of the pattern does not hide the one
    # about a repeat of nothing, which comes when the whole pattern is read
    for my $case (
        ['^{2}?',       "$lazy|$zero"],
        ['^{2}?a',      "$lazy|$zero"],
        ['^{3}a{2}?',   "$lazy|$zero"],
        ['(?:){2}?',    "$lazy|$zero"],
        ['^{3}b{3,1}',  "$less|$zero"],
        ['(*PRUNE){2}?', "$zero|$lazy"],
        ['^+',          $many],
        ['a{2}?',       $lazy],
    ) {
        my ($pattern, $want) = @$case;
        is(warnings_of($pattern, 1, 'regexp'), $want, "warnings for $pattern");
    }
    is(warnings_of('^{2}?', 0, 'regexp'), $lazy, 'the old compiler has one for ^{2}?');

    # A repeat with the least count above the greatest cannot match. That is
    # not the same as matching no text.
    for my $case (
        ['(?:a{2,1}){2}',       $less],
        ['(?:a{2,1}){1,2}',     $less],
        ['(?:a{2,1}){0}',       $less],
        ['(?:a{2,1})+',         $less, "$less|$many"],
        ['(?:a{2,1})*b',        $less, "$less|$many"],
        ['(?:a{2,1}\b){2}',     $less],
        ['(?:\ba{2,1}){2}',     $less],
        ['(?:a{2,1}|\b){2}',    $less],
        ['(?:(?:a{2,1})){2}',   $less],
        ['(?>a{2,1}){2}',       $less],
        ['(?:(?:a{2,1}){3}){2}', $less],
        ['(?:(?:a{3,2}){2,1}){2}', "$less|$less"],

        # These match no text, whether or not something in them can match
        ['(?=a{2,1}){2}',       "$less|$zero", "$less|$zero"],
        ['(?:(?=a{2,1})\b){2}', "$less|$zero", "$less|$zero"],
        ['(?:(?:a{2,1}){0}\b){2}', "$less|$zero", "$less|$zero"],
        ['(?:(?=b){2,1}){2}',   "$less|$zero"],
        ['(?:(?=b){2,1})+',     "$less|$many"],
        ['(?:(?1){2,1}){2}(a)', $less],
        ['(?:a{0}){2}',         $zero, $zero],
        ['(?:a{0})+',           $many, $many],
        ['(?:a{0}\b){2}',       $zero, $zero],
    ) {
        my ($pattern, $want, $old) = @$case;
        is(warnings_of($pattern, 1, 'regexp'), $want, "warnings for $pattern");
        is(warnings_of($pattern, 0, 'regexp'), $old, "... and from the old compiler")
            if defined $old;
    }
}

{
    use utf8;
    use charnames qw(:full :short :loose);

    my $legacy = sub {
        no re 'iirex';
        return eval "qr/$_[0]/";
    };

    use re 'iirex';
    my $long_s = chr 0x17f;
    for my $name (
        "greek:${long_s}igma",
        "latin ${long_s}mall letter a",
        'hangul jungseong o--e',
        'hangul jungseong o---e',
        "greek:\nalpha",
        "greek:\falpha",
        "\ngreek:alpha",
    ) {
        my $pattern = '\N{' . $name . '}';
        my $label = $name =~ s/\n/\\n/gr =~ s/\f/\\f/gr =~ s/$long_s/<U+017F>/gr;

        ok(defined $legacy->($pattern), "legacy compiler accepts $label");
        local $::TODO = 'iiRex uses the legacy name lookup';
        eval "qr/$pattern/";
        like($@, qr/Unknown charname/, "iiRex rejects literal $label");
        eval { qr/$pattern/ };
        like($@, qr/Unknown charname/, "iiRex rejects interpolated $label");
    }

    my $pattern = '\p{na=hangul jungseong o--e}';
    ok(defined $legacy->($pattern), 'legacy compiler accepts O--E in a name property');
    {
        local $::TODO = 'iiRex uses the legacy name lookup';
        eval { qr/$pattern/ };
        like($@, qr/Can't find Unicode property definition/,
             'iiRex rejects O--E in a name property');
    }

    for my $variant (qw(o-e o_-e o-_e oe)) {
        my $source = '\N{hangul jungseong ' . $variant . '}';
        my $character = chr($variant eq 'oe' ? 0x116c : 0x1180);
        like($character, qr/$source/, "iiRex recognizes $variant");
    }
    like(chr(0x3b1), qr/\N{greek : alpha}/, 'short names allow ordinary spaces');
    is("\N{hangul jungseong o--e}", chr(0x1180),
       'a string in iiRex scope still accepts the legacy spelling');
}

{
    use utf8;
    use charnames ':alias' => { 'ſ' => 'U+0062' };
    use re 'iirex';
    like('b', qr/\N{ſ}/, 'a non-ASCII alias is still looked up exactly');
}

done_testing();
