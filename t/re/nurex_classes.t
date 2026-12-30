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
    is(runperl(prog => q{
        my $s = chr(0x660).chr(0x2003).chr(0x100);
        print q{ok} if $s =~ /\d\s\w/u && $s !~ /\d\s\w/a
                    && $s =~ /\D\S\W/aa;
    }, stderr => 1), 'ok', 'shorthand classes use the active character set');

    is(runperl(prog => q{
        my $s = qq{\t\n};
        print q{ok} if $s =~ /\h\v/ && $s !~ /\H\V/ && $s !~ /\N{2}/s;
    }, stderr => 1), 'ok', 'horizontal and vertical space and non-newline atoms');

    is(runperl(prog => q{
        my $rx = qr{[\\\\/][^\\\\/]+$};
        my $s = q{lib/re.pm};
        $s =~ s/$rx//;
        print $s if re::_is_nurex($rx);
    }, stderr => 1), 'lib', 'strip the last path component as XSLoader does');

    is(runperl(prog => q{
        my $s = chr(0).chr(0x100).q{a};
        print $-[0], q{ }, $+[0] if $s =~ /[^\0]+/;
    }, stderr => 1), '1 3', 'an inverted byte class includes wide characters');

    is(runperl(prog => q{
        my $pat = q{[ab]} x 32;
        my $rx = qr/$pat/;
        print q{ok} if re::_is_nurex($rx) && (q{ab} x 16) =~ $rx;
    }, stderr => 1), 'ok', 'allocate room for every bracketed class');

    is(runperl(prog => q{
        my $s = chr(0x100);
        print q{ok} if $s =~ /[[:word:]]/u && $s !~ /[[:word:]]/a
                    && $s =~ /[[:^word:]]/aa && $s =~ /[^[:^word:]]/u;
    }, stderr => 1), 'ok', 'inner and outer POSIX class complements');

    is(runperl(prog => q{
        print q{ok} if qq{\b} =~ /[\b]/ && q{a} !~ /[\b]/;
    }, stderr => 1), 'ok', 'backslash b inside brackets is a backspace');

    is(runperl(prog => q{
        my $s = q{a}.chr(0x301).q{b};
        while ($s =~ /\b{gcb}/g) {
            print $-[0];
        }
        print q{ } if $s =~ /a\B{g}/;
        while ($s =~ /\X/g) {
            print $-[0], q{-}, $+[0], q{ };
        }
    }, stderr => 1), '023 0-2 2-3 ', 'grapheme boundaries and clusters agree');

    is(runperl(prog => q{
        my $s = qq{a\r\nb};
        print q{ok} if $s =~ /a\Rb/ && $s !~ /a\R\n/ && $s =~ /(?<=\R)b/;
    }, stderr => 1), 'ok', 'a CRLF sequence is one line break');

    is(runperl(prog => q{
        my $rx = qr/^[^\W_0-9]\w*\z/;
        my $s = chr(0xe9).q{2};
        print q{byte} if $s !~ $rx;
        utf8::upgrade($s);
        print q{ wide} if $s =~ $rx;
    }, stderr => 1), 'byte wide', 'mixed classes keep the subject-dependent word rules');

    is(runperl(prog => q{
        my $s = qq{a\n}.chr(0x100);
        print q{ok} if $s =~ /\A[\s\S]{3}\z/ && $s !~ /[^\s\S]/;
    }, stderr => 1), 'ok', 'complementary class elements cover the whole character set');

    is(runperl(prog => q{
        my $s = chr(0x100).chr(0x100);
        print q{ok} if $s =~ /(?a:((?u)\w)\W)/ && $1 eq chr(0x100);
    }, stderr => 1), 'ok', 'restore the outer character set after a nested group');

    is(runperl(prog => q{
        my $s = chr(0xe9);
        print q{ok} if $s =~ /(?u:\w)/ && $s !~ /(?a:\w)/
                    && $s !~ /(?aa:[[:alnum:]])/;
    }, stderr => 1), 'ok', 'inline character sets govern shorthand and POSIX classes');

    is(runperl(prog => q{
        my $rx = qr/^(?i:[a-z])$/;
        print q{ok} if re::_is_nurex($rx) && q{K} =~ $rx
                    && chr(0x212a) =~ $rx && chr(0x212a) !~ /^[a-z]$/iaa;
    }, stderr => 1), 'ok', 'fold ranges according to the active character set');

    is(runperl(prog => q{
        my $rx = qr/(?iaa:[\x{FB00}])/;
        print q{ok} if chr(0xfb00) =~ $rx && q{ff} !~ $rx;
    }, stderr => 1), 'ok', 'restricted folding keeps the ligature distinct from ff');

    is(runperl(prog => q{
        for my $rx (qr/[\x{FB05}]/iaa, qr/[a\x{FB05}]/iaa) {
            print 0 + ($_ =~ $rx) for chr(0xfb05), chr(0xfb06), q{st}, q{a};
        }
    }, stderr => 1), '11001101', 'a restricted fold can be a single ligature');

}

{
    # These four programs check the class rewrites for traditional /i.
    local $ENV{PERL_NUREX} = 1;
    delete local $ENV{PERL_FOLD_II};
    is(runperl(prog => q{
        my $pat = q{[s\x{df}]a};
        my $rx = qr/$pat/ui;
        for my $s (q{ssa}, q{sa}, chr(0xdf).q{a}) {
            print $& eq $s ? q{Y} : q{N} if re::_is_nurex($rx) && $s =~ $rx;
        }
    }, stderr => 1), 'YYY', 'a class permits both a full fold and a single letter');

    is(runperl(prog => q{
        my $s = chr(0xdf);
        for my $rx (qr/[s]s/ui, qr/s[s]/ui, qr/[sS]s/ui, qr/[s-s]s/ui,
                    qr/[fs]s/ui, qr/[s]+s/ui, qr/[s](s)/ui, qr/[s]s/aai) {
            print 0 + ($s =~ $rx);
        }
    }, stderr => 1), '11110100', 'only compatible class and literal folds can join');

    is(runperl(prog => q{
        my $rx = qr/([f\x{FB00}\x{FB03}])/ui;
        print $1 if q{ffi} =~ $rx;
    }, stderr => 1), 'ffi', 'try the longest class fold first');

    is(runperl(prog => q{
        my $rx = qr/^(?:[s\xdf]){2}$/ui;
        print 0 + ($_ =~ $rx) for qw(s ss sss ssss sssss);
    }, stderr => 1), '01110', 'repeat a class with a variable width fold');
}

{
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{
        my $rx = qr/\A(\p{Alphabetic}+)\P{Alphabetic}\z/;
        my $s = chr(0x100).q{a1};
        print length($1) if re::_is_nurex($rx) && $s =~ $rx;
    }, stderr => 1), '2', 'Unicode properties and their complements');

    is(runperl(prog => q{
        my $rx = qr/(?aa:\p{Any})/;
        print q{ok} if chr(0x100) =~ $rx && chr(0x100) !~ /[^\p{Alphabetic}]/
                    && q{0} =~ /\p{nv=-0}/;
    }, stderr => 1), 'ok', 'properties retain their Unicode meaning under /aa');

    is(runperl(prog => q{
        my $s = chr(0xe9).q{A};
        print 0 + ($s =~ $_) for qr/^\wA$/d, qr/^\w\pL$/d,
                                 qr/^[\w]\pL$/d, qr/^\w(?a:\pL)$/d;
    }, stderr => 1), '0110', 'a property under /d promotes an earlier /d class');

    is(runperl(prog => q{
        my $lower = qr/(?x:(?[ [a-z] ]))/;
        my $rx = qr/^(?[ $lower - [aeiou] + [0-9] ])+$/;
        print 0 + ($_ =~ $rx) for qw(b2 ab bZ 123);
    }, stderr => 1), '1001', 'interpolate a scoped set into a set expression');

    is(runperl(prog => q{
        my $rx = qr/^(?[ [a-c] ^ [b-d] ])(?[ ![0-9] & \p{ASCII} ])$/;
        print 0 + ($_ =~ $rx) for qw(ax bx dx d0);
    }, stderr => 1), '1010', 'combine symmetric difference, complement and intersection');

    is(runperl(prog => q{
        sub IsMine { return q{0042} . chr(10) }
        my $rx = qr/^[a\p{IsMine}]$/;
        print 0 + ($_ =~ $rx) for qw(a B b);
    }, stderr => 1), '110', 'combine a user-defined property with a literal');

    is(runperl(prog => q{
        my $rx = qr/^[a\p{IsLater}]\P{IsLater}$/i;
        sub IsLater { return q{0042} . chr(10) }
        print 0 + ($_ =~ $rx) for qw(ax Bx BB xx);
    }, stderr => 1), '1100', 'resolve a property declared after a folded class');

    is(runperl(prog => q{
        no warnings q{experimental::uniprop_wildcards};
        my $rx = qr/\p{gc=:\ALu\z:}/;
        print 0 + ($_ =~ $rx) for qw(A a 1);
    }, stderr => 1), '100', 'match complete property values with wildcard anchors');

    is(runperl(prog => q{
        my $rx = qr/^\p{name=KATAKANA LETTER AINU P}+$/;
        my $p = chr(0x31f7).chr(0x309a);
        print 0 + ($_ =~ $rx) for $p, $p.$p, chr(0x31f7);
    }, stderr => 1), '110', 'a name property can return a sequence');

    # A private-use override is keyed by an internal table number, which
    # changes with the Unicode version. Find the one for Lu by trial.
    is(runperl(prog => q{
        no warnings;
        my $override = q{=E000} . chr(9) . q{E001} . chr(10) . chr(7);
        my $try = sub {
            my ($index, $rx, $cp) = @_;
            eval sprintf q{BEGIN { $^H{private_use} = q{%s%s}; $^H |= 0x20000 }
                           chr(%d) =~ /%s/ ? 1 : 0}, $index, $override, $cp, $rx;
        };
        my ($index) = grep { $try->($_, q{\p{Lu}}, 0xE000) } 1 .. 4000;
        print defined $index ? q{found } : q{missing };
        for my $rx (q{^\p{Lu}}, q{^[\p{Lu}0]}, q{^\P{Lu}}, q{^(?[ \p{Lu} + [0] ])}) {
            print $try->($index, $rx, $_) // q{E} for 0xE000, 0xE001, 0xE002, 65;
            print q{ };
        }
    }, stderr => 1), 'found 1101 1101 0010 1101 ',
       'a private-use override extends a property');
}

# A negated class takes one character, at a position where none of its members
# matches. That is so as well for a member that is the complement of a sequence.
{
    local $ENV{PERL_NUREX} = 1;

    for my $fold_ii (0, 1) {
        local $ENV{PERL_FOLD_II} = $fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
no warnings 'experimental::uniprop_wildcards';
my $one   = "1\x{FE0F}\x{20E3}";
my $two   = "2\x{FE0F}\x{20E3}";
my %name  = (
    X => 'na=KEYCAP DIGIT ONE',
    Y => 'na=KEYCAP DIGIT TWO',
    M => 'na=/^(?:KEYCAP DIGIT ONE|LATIN SMALL LETTER A)$/',
);
my @failed;
for my $case (
    # X is a property that names a sequence
    [ '[^\P{X}]',                 $one,      '0,1' ],
    [ '[^\P{X}]',                 'x',       'no' ],
    [ '[^\P{X}]',                 '1',       'no' ],
    [ '[^\p{^X}]',                $one,      '0,1' ],
    [ '[^\P{X}]\x{FE0F}',         $one,      '0,2' ],
    [ '(?:[^\P{X}]|\x{FE0F})+',   $one,      '0,2' ],

    # Beside characters, which exclude a position on their own
    [ '[^1\P{X}]',                $one,      'no' ],
    [ '[^2\P{X}]',                $one,      '0,1' ],
    [ '[^\p{Any}\P{X}]',          $one,      'no' ],

    # Beside another sequence, or another complement
    [ '[^\N{U+31.FE0F}\P{X}]',    $one,      'no' ],
    [ '[^\p{X}\P{X}]',            $one,      'no' ],
    [ '[^\N{U+61.62}\P{X}]',      $one,      '0,1' ],
    [ '[^\P{X}\P{Y}]',            $one,      'no' ],
    [ '[^\P{X}\P{X}]',            $one,      '0,1' ],

    # A name wildcard with a sequence and a character
    [ '[^\P{M}]',                 $one,      '0,1' ],
    [ '[^\P{M}]',                 'a',       '0,1' ],
    [ '[^\P{M}]',                 'b',       'no' ],
    [ '(?i)[^\P{M}]',             'A',       '0,1' ],
    [ '[^a\P{M}]',                'a',       'no' ],
    [ '[^\P{M}\P{X}]',            $one,      '0,1' ],
    [ '[^\P{M}\P{X}]',            'a',       'no' ],

    # A class that is not negated has the complement as a member
    [ '[1\P{X}]',                 $one,      '0,1' ],
    [ '[2\P{X}]',                 $one,      'no' ],
    [ '[2\P{X}]',                 $two,      '0,1' ],
) {
    my ($class, $subject, $want) = @$case;
    my $pattern = $class =~ s/\{(\^?)([XYM])\}/{$1$name{$2}}/gr;
    for my $flags ('u', 'iu', 'iiu', 'iaa') {
        my $got = $subject =~ /^(?$flags:$pattern)/ ? "$-[0],$+[0]" : 'no';
        push @failed, "$class /$flags gives $got" if $got ne $want;
    }
}

# It has the width of one character in a lookbehind and in a repeat
push @failed, 'lookbehind'
    if "$one$one" !~ /(?<=[^\P{na=KEYCAP DIGIT ONE}])\x{FE0F}/ || $-[0] != 1;
push @failed, 'repeat'
    if $one !~ /^(?:[^\P{na=KEYCAP DIGIT ONE}]\x{FE0F}\x{20E3}){1,2}\z/;
print @failed ? join("\n", @failed) : "ok\n";
PROG
                      "a negated class with the complement of a sequence,"
                      . " PERL_FOLD_II=$fold_ii");
    }
}

# In a (?[ ]) '!' makes the same test as the '^' of a class. It gives one
# character, at a position where no member of the operand matches. The other
# operators work on what their operands match at that position.
{
    local $ENV{PERL_NUREX} = 1;

    for my $fold_ii (0, 1) {
        local $ENV{PERL_FOLD_II} = $fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
my $one  = "1\x{FE0F}\x{20E3}";
my @failed;
for my $case (
    # Q is ab, R is bc, and X is the property that names a sequence
    [ '!Q',                 'ab',     'no' ],
    [ '!Q',                 'ac',     '0,1' ],
    [ '!!Q',                'ab',     '0,1' ],
    [ '!!Q',                'ac',     'no' ],
    [ '!!!Q',               'ab',     'no' ],
    [ '!![cQ]',             'cx',     '0,1' ],
    [ '![^Qc]',             'ab',     '0,1' ],
    [ '![^Qc]',             'bb',     'no' ],

    # Each operator, with a complement on either side and on both
    [ 'Q + !Q',             'abc',    '0,2' ],
    [ '!R | Q',             'ab',     '0,2' ],
    [ 'Q + !R',             'bc',     'no' ],
    [ '[a] & !Q',           'ab',     'no' ],
    [ '[a] & !Q',           'ac',     '0,1' ],
    [ '!Q & Q',             'ab',     'no' ],
    [ '![c] & !Q',          'ab',     'no' ],
    [ '![c] & !Q',          'bb',     '0,1' ],
    [ '[a] - Q',            'ab',     '0,1' ],
    [ '[a] - !Q',           'ab',     '0,1' ],
    [ '[a] - !Q',           'ac',     'no' ],
    [ '[aQ] - !Q',          'ab',     '0,2' ],
    [ '!Q - Q',             'ac',     '0,1' ],
    [ '!R - !Q',            'ab',     '0,1' ],
    [ '!R - !Q',            'bb',     'no' ],
    [ '!Q ^ !R',            'ab',     '0,1' ],
    [ '!Q ^ !R',            'bc',     '0,1' ],
    [ '!Q ^ !R',            'xx',     'no' ],
    [ '!Q ^ [aQ]',          'ab',     '0,2' ],

    # At one position only one of them holds
    [ '![Qa] | [QRd]',      'bc',     '0,2' ],
    [ '![Qa] | [QRd]',      'bb',     '0,1' ],
    [ '![Qa] - [QRd]',      'bc',     '0,1' ],
    [ '![Qa] - ![QRd]',     'bc',     '0,1' ],
    [ '![Qa] - ![QRd]',     'bb',     'no' ],
    [ '!(!Q & !R)',         'ab',     '0,1' ],
    [ '!(!Q & !R)',         'bc',     '0,1' ],
    [ '!(!Q & !R)',         'ac',     'no' ],
    [ '!(Q + !Q)',          'z',      'no' ],
    [ '!!(Q + !Q)',         'z',      '0,1' ],

    # The complement of a property that names a sequence, and a class
    [ '\P{X}',              $one,     'no' ],
    [ '!\P{X}',             $one,     '0,1' ],
    [ '[^\P{X}]',           $one,     '0,1' ],
    [ '[1\P{X}]',           $one,     '0,1' ],
    [ '[2\P{X}]',           $one,     'no' ],
    [ '[^1\P{X}]',          $one,     'no' ],
    [ '[^2\P{X}]',          $one,     '0,1' ],
    [ '[1\P{X}]',           '1x',     '0,1' ],
    [ '[^\P{X}] + \p{X}',   $one,     '0,3' ],

    # A set in the set
    [ '!(?^:(?[ !Q ]))',    'ab',     '0,1' ],
    [ '!(?^:(?[ ![Qc] ])) & [a-z]', 'ab', '0,1' ],
    [ '!(?^:(?[ ![Qc] ])) & [a-z]', 'ax', 'no' ],
) {
    my ($set, $subject, $want) = @$case;
    my $pattern = $set =~ s/Q/\\N{U+61.62}/gr =~ s/R/\\N{U+62.63}/gr
                       =~ s/\{X\}/{na=KEYCAP DIGIT ONE}/gr;
    for my $flags ('u', 'iu', 'iiu', 'iaa') {
        my $got = $subject =~ /^(?$flags:(?[ $pattern ]))/ ? "$-[0],$+[0]" : 'no';
        push @failed, "$set /$flags on $subject gives $got" if $got ne $want;
    }
}

# Under /i the sequences are compared without regard to case
push @failed, "'aBC' gives $&"
    if 'aBC' !~ /(?[ !!\N{U+41.42} ])/i || $& ne 'a';

# The class takes one character in a lookbehind, and in a repeat it tests
# every position anew
push @failed, 'lookbehind' if 'abx' =~ /(?<=(?[ !!\N{U+61.62} ]))x/
                           || 'abx' !~ /(?<=(?[ !!\N{U+61.62} ]))b/;
push @failed, "repeat gives $&"
    if 'xbabcab' !~ /(?[ !\N{U+61.62} ])+/ || $& ne 'xb';

# Each text is matched in one way
my $n = 0;
'ab' =~ /^(?[ [a] + !\N{U+62.63} + \N{U+61.62} ])(?{ $n++ })(*FAIL)/;
push @failed, "$n ways" if $n != 2;

# Sequences that are joined first need one test, and any number of them can be
# excluded one by one. A symmetric difference has a case for each way in which
# they can match.
for my $case (
    [ ' + ',  1 ],
    [ ' & ',  1 ],
    [ ' ^ ',  0 ],
) {
    my ($op, $compiles) = @$case;
    my $set = join $op, map { sprintf '!\N{U+61.%X}', $_ } 0x62 .. 0x75;
    my $re = eval { qr/^(?[ $set ])/ };
    push @failed, $@ if $compiles && !$re;
    push @failed, "20 sets joined with $op"
        if !$compiles
        && $@ !~ /^Too many combinations of sequences in \(\?\[\.\.\.\]\) in regex; marked by <-- HERE/;
}
print @failed ? join("\n", @failed) : "ok\n";
PROG
                      "the operator ! and sequences, PERL_FOLD_II=$fold_ii");
    }
}

# '~' in a (?[ ]) gives everything that its operand does not have. A result with
# all longer sequences of characters can't be matched.
{
    local $ENV{PERL_NUREX} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, 'the operator ~ in an extended class');
my @failed;
for my $case (
    [ '[b] & ~[a]',                 'b',    1 ],
    [ '[ab] & ~[a]',                'a',    0 ],
    [ '~[a] & [ab]',                'b',    1 ],
    [ '~[a] & [ab]',                'a',    0 ],
    [ '[a-c]&~[b]',                 'c',    1 ],
    [ '~~[b]',                      'b',    1 ],
    [ '~~[b]',                      'a',    0 ],
    [ '~ ~ [b]',                    'b',    1 ],
    [ '!~[b]',                      'b',    1 ],
    [ '!~[b]',                      'a',    0 ],
    [ '~![b] & [ab]',               'b',    1 ],
    [ '[a-c] - ~[b]',               'b',    1 ],
    [ '[a-c] - ~[b]',               'a',    0 ],
    [ '~[a] ^ ~[b]',                'a',    1 ],
    [ '~[a] ^ ~[b]',                'c',    0 ],
    [ '~(~[a] + [b])',              'a',    1 ],
    [ '~(~[a] & ~[b])',             'b',    1 ],
    [ '~(~[a] & ~[b])',             'c',    0 ],
    [ '~\w & [[:punct:]]',          '!',    1 ],
    [ '~\w & [[:punct:]]',          '_',    0 ],
    [ '~[:word:] & [_!]',           '!',    1 ],

    # Interpolated, with modifiers of its own
    [ '[b] & (?^:(?[ ~[a] ]))',     'b',    1 ],
    [ '[Ab] & (?^i:(?[ ~[a] ]))',   'A',    0 ],
    [ '~(?^:(?[ ~[b] ]))',          'b',    1 ],

    # Elsewhere it is a character
    [ '[~]',                        '~',    1 ],
    [ '\~',                         '~',    1 ],
) {
    my ($set, $subject, $want) = @$case;
    my $got = eval { $subject =~ /^(?[ $set ])$/ ? 1 : 0 } // $@;
    push @failed, "$set with $subject gives $got" if $got ne $want;
}
push @failed, 'a tilde outside of (?[ ])' if "~~~" !~ /^~[~]\~$/;
print @failed ? "failed: @failed\n" : "ok\n";
PROG

    fresh_perl_is(<<'PROG', "ok\n", {}, 'refused with the operator ~');
my $infinite = q{'~' leaves infinitely many members in (?[...])};
my @failed;
for my $case (
    [ '~[a]',                       $infinite ],
    [ '~![a]',                      $infinite ],
    [ '~[a] + [b]',                 $infinite ],
    [ '[b] ^ ~[a]',                 $infinite ],
    [ '~[a] - [b]',                 $infinite ],
    [ '~[a] & ~[b]',                $infinite ],
    [ '(?^:(?[ ~[a] ]))',           $infinite ],

    # Also with some of the sequences left out
    [ '~\N{U+61.62}',               $infinite ],
    [ '~!\N{U+61.62}',              $infinite ],
    [ '~[^\N{U+61.62}]',            $infinite ],
    [ '\N{U+61.62} | ~\N{U+61.62}', $infinite ],
    [ '~[a] - \N{U+61.62}',         $infinite ],
    [ '~(\N{U+61.62} & [a])',       $infinite ],

    [ '~',                          'Incomplete expression within' ],
    [ '(~)',                        'Incomplete expression within' ],
    [ '[a] ~ [b]',                  'Operand with no preceding operator' ],
) {
    my ($set, $want) = @$case;
    my $got = eval { qr/^(?[ $set ])$/; 1 } ? 'compiled' : $@;
    push @failed, "$set: $got" if $got !~ /^\Q$want\E/;
}

# One set with a '~' does not affect the next
push @failed, "a set after another: $@"
    if ! eval { "bab" =~ /^(?[ [b] & ~[a] ])(?[ \N{U+61.62} ])$/ };
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

# The operator ~ beside sequences. Its operand and its result can have
# sequences, as long as the whole set comes to a finite number of them. A '!'
# before it looks for any longer text that the operand does not have.
{
    local $ENV{PERL_NUREX} = 1;

    for my $fold_ii (0, 1) {
        local $ENV{PERL_FOLD_II} = $fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
my $one  = "1\x{FE0F}\x{20E3}";
my @failed;
for my $case (
    # Q is ab, R is abc, and X is the property that names a sequence
    [ '~~Q',                'ab',     '0,2' ],
    [ '~~Q',                'ac',     'no' ],
    [ '~~[aQ]',             'ac',     '0,1' ],
    [ 'Q & ~[a]',           'ab',     '0,2' ],
    [ '[aQ] & ~[a]',        'ac',     'no' ],
    [ '[aQ] & ~Q',          'ab',     '0,1' ],
    [ 'Q & ~!Q',            'ab',     '0,2' ],
    [ '[Q] - ~[aQ]',        'ab',     '0,2' ],
    [ '[RQ] - ~R',          'abc',    '0,3' ],
    [ '~[a] - ~[aQ]',       'ab',     '0,2' ],
    [ '~[aR] ^ ~[aQ]',      'abc',    '0,3' ],
    [ '~(~Q + [a])',        'ab',     '0,2' ],
    [ '~(~Q & ~R)',         'abc',    '0,3' ],
    [ '~(~Q & ~R)',         'abd',    '0,2' ],

    # The result has no sequence
    [ '[b] & ~Q',           'b',      '0,1' ],
    [ '[b] & ~[^Q]',        'ba',     'no' ],
    [ '[a] & ~[^Q]',        'ab',     '0,1' ],
    [ '[a] & ~!Q',          'ac',     'no' ],
    [ '[1] & ~\P{X}',       $one,     '0,1' ],
    [ '[1] & ~\P{X}',       '1',      'no' ],

    # Without a sequence, but any longer text is in the complement
    [ '!~[a]',              'a',      '0,1' ],
    [ '!~[a]',              'ab',     'no' ],
    [ '!~[a]',              'b',      'no' ],
    [ '!!~[a]',             'ab',     '0,1' ],
    [ '!!~[a]',             'a',      'no' ],

    # An exception holds only for that text
    [ '!~[aQ]',             'a',      '0,1' ],
    [ '!~[aQ]',             'ab',     '0,1' ],
    [ '!~[aQ]',             'ac',     'no' ],
    [ '!~[aQ]',             'abc',    'no' ],
    [ '!~[aQR]',            'abc',    '0,1' ],
    [ '!~[aQR]',            'abcd',   'no' ],
    [ '!~[aQR]',            'abd',    'no' ],
    [ '!~[aR]',             'abc',    'no' ],
    [ '!!~[aQ]',            'ab',     'no' ],
    [ '!!~[aQ]',            'abc',    '0,1' ],
    [ '!~[^Q]',             'a',      '0,1' ],
    [ '!~[^Q]',             'ab',     'no' ],
    [ '!(!~[a] ^ ~!\P{X})',  'a',      '0,1' ],
    [ '!~[^b]',             'a',      '0,1' ],
    [ '![b] & !~[aQ]',      'ab',     '0,1' ],
    [ '[aQ] - !~[a]',       'a',      'no' ],
    [ '[aQ] - !~[a]',       'ab',     '0,2' ],

    # A set in the set
    [ '~(?^:(?[ ~Q ]))',    'ab',     '0,2' ],
    [ 'Q & (?^:(?[ ~[a] ]))', 'ab',   '0,2' ],
) {
    my ($set, $subject, $want) = @$case;
    my $pattern = $set =~ s/Q/\\N{U+61.62}/gr =~ s/R/\\N{U+61.62.63}/gr
                       =~ s/\{X\}/{na=KEYCAP DIGIT ONE}/gr;
    for my $flags ('u', 'iu', 'iaa') {
        my $got = eval {
            $subject =~ /^(?$flags:(?[ $pattern ]))/ ? "$-[0],$+[0]" : 'no';
        } // $@;
        push @failed, "$set /$flags on $subject gives $got" if $got ne $want;
    }
}

# It is the end of the subject that counts, and not of the line
push @failed, 'a line feed' if "a\n" =~ /^(?[ !~[a] ])/;
push @failed, 'the last character'
    if 'baa' !~ /(?[ !~[a] ])/ || $-[0] != 2;
print @failed ? join("\n", @failed) : "ok\n";
PROG
                      "the operator ~ and sequences, PERL_FOLD_II=$fold_ii");
    }
}

# Under /ii the operators in a (?[ ]) compare the texts that their operands
# match. A sequence matches one character where that has the same full fold, and
# each operand has the folding rules of the place where it is written.
{
    local $ENV{PERL_NUREX} = 1;
    local our $TODO = 'nurex compares sequences by their folds';

    for my $fold_ii (0, 1) {
        local $ENV{PERL_FOLD_II} = $fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
my $ss     = '\N{U+73.73}';
my $long_s = "\x{17F}";
my @failed;

# The texts that match at the start of the subject, as their lengths in the
# order in which they are tried
for my $case (
    # The sequence has the single character among its texts
    [ 'ii', "$ss & [\\xDF]",      "\xDF",       '1' ],
    [ 'ii', "$ss & [\\xDF]",      "\x{1E9E}",   '1' ],
    [ 'ii', "$ss & [\\xDF]",      'ss',         '' ],
    [ 'ii', "$ss - [\\xDF]",      "\xDF",       '' ],
    [ 'ii', "$ss - [\\xDF]",      "S$long_s",   '2' ],
    [ 'ii', "$ss ^ [\\xDF]",      "\xDF",       '' ],
    [ 'ii', "$ss ^ [\\xDF]",      'ss',         '2' ],
    [ 'ii', "$ss ^ [\\xDF] ^ $ss", "\xDF",      '1' ],
    [ 'ii', "[\\xDF] - $ss",      "\xDF",       '' ],
    [ 'ii', "[\\xDF] & !$ss",     "\xDF",       '' ],
    [ 'ii', "[\\xDF] & !$ss",     "\x{1E9E}",   '' ],
    [ 'ii', "[^s] & !$ss",        "\x{1E9E}",   '' ],
    [ 'ii', "[\\xDF] - !$ss",     "\xDF",       '1' ],
    [ 'ii', "!!$ss",              "\xDF",       '1' ],
    [ 'ii', "!!$ss",              "s$long_s",   '1' ],
    [ 'ii', "$ss & ~[\\xDF]",     "\xDF",       '' ],
    [ 'ii', "~~$ss",              "\xDF",       '1' ],
    [ 'ii', "!~[\\xDF$ss]",       "\xDF",       '1' ],
    [ 'ii', "!~[\\xDF$ss]",       'ss',         '' ],

    # A union has it once
    [ 'ii', "[$ss] + [^x]",       "\xDF",       '1' ],
    [ 'ii', "[$ss\\xDF]",         "\xDF",       '1' ],
    [ 'ii', "$ss | !\\N{U+61.62}", "\xDF",      '1' ],
    [ 'ii', "[s$ss]",             'ss',         '2 1' ],

    # Some characters have a part of the fold
    [ 'ii', '\N{U+66.66.69}',     "\x{FB03}",   '1' ],
    [ 'ii', '\N{U+66.66.69}',     "\x{FB00}I",  '2' ],
    [ 'ii', '\N{U+66.66.69}',     "F\x{FB01}",  '2' ],
    [ 'ii', '\N{U+66.66.69} - [\x{FB03}]', "\x{FB03}", '' ],
    [ 'ii', '\N{U+66.66.69} - [\x{FB03}]', "\x{FB00}i", '2' ],
    [ 'ii', '[\x{FB00}] & !\N{U+66.66.69}', "\x{FB00}i", '' ],
    [ 'ii', '[\x{FB00}] & !\N{U+66.66.69}', "\x{FB00}f", '1' ],
    [ 'ii', '\N{U+DF.73} & \N{U+73.DF}', "\xDFs", '2' ],
    [ 'ii', '\N{U+DF.73} & \N{U+73.DF}', "s\xDF", '2' ],
    [ 'ii', '\N{U+DF.73} & \N{U+73.DF}', 'sss', '3' ],

    # Under /aa it is the fold of two long s
    [ 'iiaa', "$ss & [\\xDF]",    "\xDF",       '' ],
    [ 'iiaa', "\\N{U+17F.17F} & [\\xDF]", "\xDF", '1' ],
    [ 'iiaa', "\\N{U+17F.17F} - [\\xDF]", "\xDF", '' ],
    [ 'iiaa', "\\N{U+17F.17F} - [\\xDF]", "$long_s$long_s", '2' ],

    # An operand with other rules
    [ 'ii', "$ss & (?^:(?[ $ss ]))", 'ss',      '2' ],
    [ 'ii', "$ss & (?^:(?[ $ss ]))", 'SS',      '' ],
    [ 'ii', "$ss & (?^:(?[ $ss ]))", "\xDF",    '' ],
    [ 'ii', "$ss - (?^:(?[ $ss ]))", 'ss',      '' ],
    [ 'ii', "$ss - (?^:(?[ $ss ]))", "s$long_s", '2' ],
    [ 'ii', "$ss - (?^i:(?[ $ss ]))", "\xDF",   '1' ],
    [ 'ii', "$ss - (?^iiaa:(?[ $ss ]))", "s$long_s", '2' ],
    [ 'ii', "$ss - (?^iiaa:(?[ $ss ]))", 'sS',  '' ],
    [ '',   "$ss + (?^ii:(?[ $ss ]))", "\xDF",  '1' ],
    [ '',   "$ss + (?^ii:(?[ $ss ]))", 'ss',    '2' ],
    [ '',   "[\\xDF] & (?^ii:(?[ $ss ]))", "\xDF", '1' ],
    [ '',   "[\\xDF] & (?^ii:(?[ $ss ]))", "\x{1E9E}", '' ],
    [ '',   "!(?^ii:(?[ $ss ]))", "\xDF",       '' ],
) {
    my ($flags, $set, $subject, $want) = @$case;
    my $shown = join ' ', map { sprintf '%X', ord } split //, $subject;
    for my $utf8 (0, 1) {
        utf8::upgrade($subject) if $utf8;
        our @ends = ();
        my $re = eval {
            use re 'eval';
            my $rules = $flags =~ /a/ ? $flags : "u$flags";
            qr/^(?^$rules:(?[ $set ]))(?{ push @ends, pos })(*FAIL)/;
        };
        $subject =~ $re if $re;
        my $got = $re ? "@ends" : $@;
        push @failed, "$set /$flags on $shown gives '$got' with UTF-8 $utf8"
            if $got ne $want;
    }
}

# A sequence with many texts has to work too, alone or beside something else
my $long = '\N{U+' . join('.', (61) x 60) . '}';
push @failed, 'a long sequence' if ('a' x 60) !~ /^(?[ $long ])$/iiu;

my $many = '\N{U+' . join('.', (73) x 60) . '}';
for my $case (
    [ "$many",                    '30' ],
    [ "[a$many]",                 '30' ],
    [ "[^$many]",                 '' ],
    [ "$many + $ss",              '30 1' ],
    [ "$many - [\\xDF]",          '30' ],
    [ "$many & $many",            '30' ],
    [ "$many - $many",            '' ],
    [ "!!$many",                  '1' ],
    [ "~~$many",                  '30' ],
) {
    my ($set, $want) = @$case;
    our @ends = ();
    use re 'eval';
    my $re = eval { qr/^(?[ $set ])(?{ push @ends, pos })(*FAIL)/iiu };
    ("\xDF" x 30) =~ $re if $re;
    push @failed, "many texts, $set: " . ($re ? "@ends" : $@)
        if ! $re || "@ends" ne $want;
}

# But not where its texts would have to be compared with others one by one
for my $set ("$many & (?^:(?[ $many ]))", "!~[s$many]") {
    push @failed, "$set: $@"
        if eval { qr/(?[ $set ])/iiu }
        || $@ !~ /^Too many combinations of sequences in \(\?\[\.\.\.\]\) in regex; marked by <-- HERE/;
}
print @failed ? join("\n", @failed) : "ok\n";
PROG
                      "texts of the operands under /ii, PERL_FOLD_II=$fold_ii");
    }
}

done_testing();
