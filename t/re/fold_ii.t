#!./perl

# The /ii modifier: a second 'i' is a flag of its own, carried beside /i as
# /xx is beside /x.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    require './loc_tools.pl';
    set_up_inc('../lib', '../ext/re');
    skip_all_if_miniperl("no dynamic loading on miniperl, no re");
}

use strict;
use warnings;

use re qw(regexp_pattern);

delete local $ENV{PERL_FOLD_II};

# How a compiled pattern prints, and what regexp_pattern() says of it.
for my $case (
    [ 'i',       qr/ss/i,       '(?^i:ss)',       'i' ],
    [ 'ii',      qr/ss/ii,      '(?^ii:ss)',      'ii' ],
    [ 'iii',     qr/ss/iii,     '(?^ii:ss)',      'ii' ],
    [ 'imi',     qr/ss/imi,     '(?^mii:ss)',     'mii' ],
    [ 'iix',     qr/ss/iix,     '(?^iix:ss)',     'iix' ],
    [ 'msiixxn', qr/ss/msiixxn, '(?^msiixxn:ss)', 'msiixxn' ],
    [ 'iip',     qr/ss/iip,     '(?^pii:ss)',     'iip' ],
    [ 'iiu',     qr/ss/iiu,     '(?^uii:ss)',     'uii' ],
    [ 'iiaa',    qr/ss/iiaa,    '(?^aaii:ss)',    'aaii' ],
    [ 'msiixxnaap', qr/ss/msiixxnaap, '(?aapmsiixxn:ss)', 'aamsiixxnp' ],
) {
    my ($flags, $qr, $string, $modifiers) = @$case;

    is("$qr", $string, "qr/ss/$flags prints");
    is((regexp_pattern($qr))[1], $modifiers,
       "regexp_pattern() modifiers of qr/ss/$flags");
}

# A printed pattern gives the same pattern back.
for my $qr (qr/ss/i, qr/ss/ii, qr/ss/msiixxn) {
    my $again = eval "qr/$qr/";
    is("$again", "(?^:$qr)", "$qr interpolates with its flags");

    my $alone = qr/$qr/;
    is("$alone", "$qr", "$qr alone in a pattern keeps its flags");
}

# The flags still act once interpolated. The subject is UTF-8 because \xDF has
# no fold under /d otherwise.
{
    my $sharp_s = "a\xDF";
    utf8::upgrade($sharp_s);
    my $qr = qr/ss/ii;
    like($sharp_s, qr/a$qr/, "qr/ss/ii matches sharp s inside a pattern");
}

# Inline forms compile, and turning off 'i' turns off both.
for my $case (
    [ '(?ii)ss',            "SS", 1 ],
    [ '(?ii:ss)',           "SS", 1 ],
    [ '(?^ii:ss)',          "SS", 1 ],
    [ '(?iii:ss)',          "SS", 1 ],
    [ '(?i-i:ss)',          "SS", 0 ],
    [ '(?ii-i:ss)',         "SS", 0 ],
    [ '(?ii-ii:ss)',        "SS", 0 ],
    [ '(?ii)a(?-i:b)c',     "AbC", 1 ],
    [ '(?ii)a(?-i:b)c',     "ABC", 0 ],
    [ '(?ii)a(?^:b)c',      "ABC", 0 ],
    [ '(?i:a(?ii:b)c)d',    "ABCd", 1 ],
    [ '(?i:a(?ii:b)c)d',    "ABCD", 0 ],
) {
    my ($pattern, $subject, $expect) = @$case;

    is(scalar($subject =~ /^(?:$pattern)\z/ ? 1 : 0), $expect,
       "'$subject' against $pattern");
}

# Other operators take the modifier.
{
    my $text = "aXbx";
    is($text =~ s/x/-/iigr, "a-b-", "s///ii");
    is(join("|", split /x/ii, $text), "a|b", "split with /ii");
}

# use re '/flags'
{
    use re '/i';
    is(qr/a/ . "",   "(?^i:a)",  "use re '/i'");
    is(qr/a/i . "",  "(?^i:a)",  "one i on the operator does not add up");
    is(qr/a/ii . "", "(?^ii:a)", "/ii on the operator under use re '/i'");
}
{
    my @warnings;
    BEGIN { $SIG{__WARN__} = sub { push @warnings, @_ } }
    use re '/ii';
    BEGIN { delete $SIG{__WARN__} }

    is("@warnings", "", "use re '/ii' does not warn");
    is(qr/a/ . "",  "(?^ii:a)", "use re '/ii'");
    is(qr/a/i . "", "(?^i:a)", "one i on the operator replaces /ii");
    {
        use re '/i';
        is(qr/a/ . "", "(?^i:a)", "use re '/i' replaces /ii");
    }
    {
        no re '/i';
        is(qr/a/ . "", "(?^:a)", "no re '/i' turns off both");
    }
    {
        no re '/ii';
        is(qr/a/ . "", "(?^:a)", "no re '/ii' turns off both");
    }
    {
        use re '/x';
        is(qr/a/ . "", "(?^iix:a)", "use re '/x' adds to '/ii'");
    }
}
{
    use re '/iixx';
    is(qr/a/ . "", "(?^iixx:a)", "use re '/iixx'");
}

# B::Deparse
{
    require B::Deparse;
    my $deparse = B::Deparse->new;

    for my $case (
        [ '/ss/i',         sub { m/ss/i } ],
        [ '/ss/ii',        sub { m/ss/ii } ],
        [ 'qr/ss/iix',     sub { qr/ss/iix } ],
        [ 's/ss/t/ii',     sub { s/ss/t/ii } ],
        [ '/ss/aaii',      sub { m/ss/iiaa } ],
        [ '/ss/iin',       sub { m/ss/iin } ],
    ) {
        my ($source, $code) = @$case;
        my $text = $deparse->coderef2text($code);

        ok(index($text, "$source;") >= 0, "$source deparses")
            or diag($text);

        my $back = eval "sub $text";
        is($deparse->coderef2text($back), $text, "$source round trips");
    }
}

for my $compiler (0, 1) {
    local $ENV{PERL_NUREX} = $compiler;
    fresh_perl_is(<<'PROG', "ok\n", {}, "folding is chosen per pattern, compiler $compiler");
our $plain = qr/ss/iu;
my $full = qr/x/iiu;
my $subject = "\xDFx";
my @failed;
for my $case (
    [ qr/^(?i:ss)(?ii:x)$/u,       0 ],
    [ qr/^(?i:ss)x$/u,              1 ],
    [ qr/^$plain(?=x)x$/iiu,        0 ],
    [ qr/^$plain$full$/u,           0 ],
    [ qr/^(?i:ss)(?ii-i:x)$/u,      1 ],
    [ qr/^(?i:ss)(?-ii:x)$/u,       1 ],
    [ qr/^(?i:ss)x(*fb)$/u,         1 ],
    [ qr/^(?^iu:ss)(?^u:x)$/iiu,    0 ],
    [ qr/^(?i:ss)x(?#ii)$/u,        1 ],
    [ qr/^(?i:ss)x[()i]?$/u,        1 ],
    [ qr/^(??{ $plain })x$/iiu,     1 ],
) {
    my ($re, $want) = @$case;
    push @failed, "$re" if ($subject =~ $re ? 1 : 0) != $want;
}
my $alone = qr/$plain/ii;
push @failed, 'lone qr with outer /ii' unless "\xDF" =~ $alone && "\xDF" =~ /$plain/ii;
{
    use re 'eval';
    our $compiled;
    my $pattern = '^(?<part>(?i:ss))(?{ BEGIN { $compiled++ } })(?ii:x)$';
    my $re = qr/$pattern/u;
    push @failed, 'code block compiled twice' unless $compiled == 1;
    push @failed, 'named capture after reparse'
        unless 'SSx' =~ $re && $+{part} eq 'SS';
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

{
    local $ENV{PERL_NUREX} = 1;
    fresh_perl_is(<<'PROG', "yes yes no\n", {}, "a fold class takes the pattern's folding rules");
print "\xDFx" =~ /^(?i:ss)(*fc:x)$/u ? "yes " : "no ";
print "\xDF" =~ /^(*fc:[st][st])$/iu ? "yes " : "no ";
print "\xDF" =~ /^(*fc:(?i:[st][st]))$/iiu ? "yes\n" : "no\n";
PROG
}

{
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    re::optimize('(?i:ss)x{3,1}(?ii:x)');
    is(scalar @warnings, 1, 're::optimize warns once when a later group selects /ii');
}

# With PERL_FOLD_II=1 in the environment, /i folds one character to one.
{
    local $ENV{PERL_FOLD_II} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "simple folding under PERL_FOLD_II");
my @failed;
for my $case (
    [ qr/^ss$/iu,                 "\xDF",               0 ],
    [ qr/^ss$/iiu,                "\xDF",               1 ],
    [ qr/^\xDF$/i,                "\x{1E9E}",           1 ],
    [ qr/^(?:cat|kiss|\xDF)$/iu,  "\x{212A}I\x{17F}s",  1 ],
    [ qr/^(?:cat|kiss|\xDF)$/iu,  "ki\xDF",             0 ],
    [ qr/^(?:cat|kiss|\xDF)$/iu,  "\x{1E9E}",           1 ],
    [ qr/^(?:cat|kiss)$/iaa,      "\x{212A}iss",        0 ],
    [ qr/^(?:\xB5m|\xFFz)$/iu,    "\x{39C}M",           1 ],
    [ qr/^k+$/i,                  "kK\x{212A}",         1 ],
    [ qr/.*ss/iu,                 "x\xDF",              0 ],
    [ qr/frobnitz/iu,             "x\x{2020}FROBNITZ", 1 ],
    [ qr/kiss/iu,                 "x\x{212A}I\x{17F}s", 1 ],
) {
    my ($re, $string, $expect) = @$case;
    push @failed, $re if ($string =~ $re ? 1 : 0) != $expect;
}
my $long = "A" x 600;           # Needs more than one node
push @failed, "long" unless lc($long) =~ /^$long$/iu;
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

# The same rules hold for backreferences, classes, lookbehinds and scoped
# modifiers, whichever compiler is used.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "/i and /ii with PERL_NUREX=$nurex");
my @failed;

# Pattern, subject, whether it matches under /i, and under /ii
for my $case (
    # Backreferences
    [ '^(\xDF)\1$',              "\xDFss",         0, 1 ],
    [ '^(\xDF)\1$',              "\xDF\x{1E9E}",   1, 1 ],
    [ '^(ss)\1$',                "ss\xDF",         0, 1 ],
    [ '^(ss)\1$',                "ssSS",           1, 1 ],
    [ '^(?<k>k)\k<k>$',          "k\x{212A}",      1, 1 ],

    # Classes
    [ '^[\xDF]$',                "ss",             0, 1 ],
    [ '^[\xDF]$',                "\x{1E9E}",       1, 1 ],
    [ '^[a-k]$',                 "\x{212A}",       1, 1 ],
    [ '^[^k]$',                  "\x{212A}",       0, 0 ],

    # Lookbehinds
    [ '(?<=\x{3B9}\x{308}\x{301})x', "\x{390}x",   0, 1 ],
    [ '(?<=\x{390})x',           "\x{1FD3}x",      1, 1 ],
    [ '(?<=s)sx',                "\xDFx",          0, 0 ],

    # Tries
    [ '^(?:cat|kiss|dog)$',      "KI\xDF",         0, 1 ],
    [ '^(?:cat|kiss|dog)$',      "\x{212A}ISS",    1, 1 ],

    # Scoped modifiers
    [ '^(?i:ss)$',               "\xDF",           0, 0 ],
    [ '^(?ii:ss)$',              "\xDF",           1, 1 ],
    [ '^(?ii)ss$',               "\xDF",           1, 1 ],
    [ '^(?ii)(?i)ss$',           "\xDF",           0, 0 ],
    [ '^(?ii:a(?i:ss))$',        "A\xDF",          0, 0 ],
    [ '^(?i:a(?ii:ss))$',        "A\xDF",          1, 1 ],
    [ '^(?ii-i:ss)$',            "SS",             0, 0 ],

    # /aa keeps ASCII letters apart from others
    [ '^(?iaa:ss)$',             "\xDF",           0, 0 ],
    [ '^(?iiaa:ss)$',            "\xDF",           0, 0 ],
    [ '^(?iiaa:ss)$',            "SS",             1, 1 ],
    [ '^(?iiaa:k)$',             "\x{212A}",       0, 0 ],
    [ '^(?iiaa:\xDF)$',          "\x{1E9E}",       1, 1 ],
) {
    my ($pattern, $string, $simple, $full) = @$case;

    for my $utf8 (0, 1) {
        my $subject = $string;
        if ($utf8) {
            utf8::upgrade($subject);
        }
        else {
            next unless utf8::downgrade($subject, 1);
        }
        my $where = $utf8 ? "UTF-8" : "bytes";

        push @failed, "$pattern /i $where"
            if ($subject =~ /$pattern/iu ? 1 : 0) != $simple;
        push @failed, "$pattern /ii $where"
            if ($subject =~ /$pattern/iiu ? 1 : 0) != $full;
    }
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

# A property that names characters folds as they do under /i, and its
# complement is what is left. Other properties keep their members.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {},
no warnings 'experimental::uniprop_wildcards';
sub IsSmallA { "61\n" }
my @failed;

for my $case (
    # One character
    [ '\p{name=LATIN SMALL LETTER A}',             "A", 1 ],
    [ '[\p{name=LATIN SMALL LETTER A}z]',          "A", 1 ],
    [ '\p{name=KELVIN SIGN}',                      "k", 1 ],
    [ '\p{name=LATIN SMALL LETTER SHARP S}',       "\x{1E9E}", 1 ],
    [ '\p{name=LATIN SMALL LETTER SHARP S}',       "ss", 0 ],

    # Complements
    [ '[^\P{name=LATIN SMALL LETTER A}]',          "A", 1 ],
    [ '\P{^name=LATIN SMALL LETTER A}',            "A", 1 ],
    [ '\P{name=LATIN SMALL LETTER A}',             "A", 0 ],
    [ '[^\p{name=LATIN SMALL LETTER A}]',          "A", 0 ],
    [ '\P{name=LATIN SMALL LETTER A}',             "B", 1 ],
    [ '(?!\p{name=LATIN SMALL LETTER A})(?s:.)',   "A", 0 ],

    # Wildcards
    [ '\p{na=/^LATIN SMALL LETTER A$/}',           "A", 1 ],
    [ '\p{na=/^LATIN SMALL LETTER [AB]$/}',        "B", 1 ],
    [ '\p{na=/^LATIN SMALL LETTER [AB]$/}',        "C", 0 ],

    # /aa keeps ASCII letters apart from others
    [ '(?aa)\p{name=LATIN SMALL LETTER K}',        "K", 1 ],
    [ '(?aa)\p{name=LATIN SMALL LETTER K}',        "\x{212A}", 0 ],

    # No folding without /i, nor of a property that is not a name
    [ '(?-i)\p{name=LATIN SMALL LETTER A}',        "A", 0 ],
    [ '\p{IsSmallA}',                              "A", 0 ],
) {
    my ($pattern, $subject, $want) = @$case;
    push @failed, $pattern if ($subject =~ /^$pattern\z/i ? 1 : 0) != $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "names under /i with PERL_NUREX=$nurex");
}

# A name is folded in a (?[ ]) too, before the operators see it.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {},
no warnings 'experimental::uniprop_wildcards';
my @failed;

for my $case (
    # The name and its complement
    [ '(?[ \p{name=LATIN SMALL LETTER A} ])',         "A", 1 ],
    [ '(?[ \p{name=LATIN SMALL LETTER A} ])',         "a", 1 ],
    [ '(?[ ! \p{name=LATIN SMALL LETTER A} ])',       "A", 0 ],
    [ '(?[ \P{name=LATIN SMALL LETTER A} ])',         "A", 0 ],
    [ '(?[ \P{name=LATIN SMALL LETTER A} ])',         "B", 1 ],
    [ '(?[ [^\p{name=LATIN SMALL LETTER A}] ])',      "A", 0 ],

    # As an operand
    [ '(?[ [A-C] - \p{name=LATIN SMALL LETTER A} ])', "A", 0 ],
    [ '(?[ [A-C] & \p{name=LATIN SMALL LETTER A} ])', "A", 1 ],

    # One character for one, with /ii as well
    [ '(?[ \p{name=LATIN SMALL LETTER SHARP S} ])',   "\x{1E9E}", 1 ],
    [ '(?[ \p{name=LATIN SMALL LETTER SHARP S} ])',   "ss", 0 ],

    # Wildcards
    [ '(?[ \p{na=/^LATIN SMALL LETTER [AB]$/} ])',    "B", 1 ],

    # Without /i
    [ '(?-i:(?[ \p{name=LATIN SMALL LETTER A} ]))',   "A", 0 ],
) {
    my ($pattern, $subject, $want) = @$case;
    for my $i ('i', 'ii') {
        push @failed, "$pattern /$i"
            if ($subject =~ /(?$i)^$pattern\z/ ? 1 : 0) != $want;
    }
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "names in (?[ ]) with PERL_NUREX=$nurex");
}

# A property has the same members in a class whatever else is there. One that
# has a single member could become a literal, and must not gain its folds. The
# name of one character stands for the class of that character written, and its
# complement for the complement of that class.
for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
no warnings 'experimental::uniprop_wildcards';

# Each property alone, and with a member that has no folds
my $snowman = "2603\n";
sub IsSmallA     { sprintf "%x\n", ord 'a' }
sub IsSmallAPlus { IsSmallA() . $snowman }
sub IsSmallK     { sprintf "%x\n", ord 'k' }
sub IsSmallKPlus { IsSmallK() . $snowman }
sub IsKelvin     { "212a\n" }
sub IsKelvinPlus { IsKelvin() . $snowman }
sub IsEAcute     { sprintf "%x\n", ord "\N{U+E9}" }
sub IsEAcutePlus { IsEAcute() . $snowman }
sub IsSharpS     { sprintf "%x\n", ord "\N{U+DF}" }
sub IsSharpSPlus { IsSharpS() . $snowman }
sub IsAlpha1     { "3b1\n" }
sub IsAlpha1Plus { IsAlpha1() . $snowman }

my @subjects = ("a", "A", "b", "k", "K", "\x{212A}", "\N{U+E9}", "\N{U+C9}",
                "s", "\N{U+DF}", "\x{1E9E}", "\x{3B1}", "\x{391}",
                "\x{345}", "\x{3B9}", "\x{399}", "\x{1FBE}");

# The property, and which of the subjects it matches under /i
my @cases = (
    # Defined by the user
    [ 'IsSmallA', "a" ],
    [ 'IsSmallK', "k" ],
    [ 'IsKelvin', "\x{212A}" ],
    [ 'IsEAcute', "\N{U+E9}" ],
    [ 'IsSharpS', "\N{U+DF}" ],
    [ 'IsAlpha1', "\x{3B1}" ],

    # The same with company
    [ 'IsSmallAPlus', "a" ],
    [ 'IsSmallKPlus', "k" ],
    [ 'IsKelvinPlus', "\x{212A}" ],
    [ 'IsEAcutePlus', "\N{U+E9}" ],
    [ 'IsSharpSPlus', "\N{U+DF}" ],
    [ 'IsAlpha1Plus', "\x{3B1}" ],

    # Only COMBINING GREEK YPOGEGRAMMENI is in this one
    [ 'ccc=IS', "\x{345}" ],

    # Names
    [ 'name=LATIN SMALL LETTER A',              "aA" ],
    [ 'name=LATIN SMALL LETTER K',              "kK\x{212A}", "kK" ],
    [ 'name=KELVIN SIGN',                       "kK\x{212A}", "\x{212A}" ],
    [ 'name=LATIN SMALL LETTER E WITH ACUTE',   "\N{U+E9}\N{U+C9}" ],
    [ 'name=LATIN SMALL LETTER SHARP S',        "\N{U+DF}\x{1E9E}" ],
    [ 'name=GREEK SMALL LETTER ALPHA',          "\x{3B1}\x{391}" ],

    # A wildcard that finds one name
    [ 'na=/^LATIN SMALL LETTER A$/',            "aA" ],
);

# Spellings of the set, and of its complement
my @spellings = (
    [ '\p{%s}',         1 ],
    [ '\P{^%s}',        1 ],
    [ '[\p{%s}]',       1 ],
    [ '[^\P{%s}]',      1 ],
    [ '(?[ \p{%s} ])',  1 ],
    [ '(?[ !\P{%s} ])', 1 ],

    [ '\P{%s}',         0 ],
    [ '\p{^%s}',        0 ],
    [ '[\P{%s}]',       0 ],
    [ '[^\p{%s}]',      0 ],
    [ '(?[ \P{%s} ])',  0 ],
    [ '(?[ !\p{%s} ])', 0 ],
);

my @failed;
for my $case (@cases) {
    my ($property, $members, $members_aa) = @$case;

    for my $flags (qw(i iu ia iaa)) {
        my $has = $flags eq 'iaa' ? $members_aa // $members : $members;

        for my $spelling (@spellings) {
            my ($format, $positive) = @$spelling;
            my $pattern = sprintf $format, $property;
            my $qr = qr/^(?$flags:$pattern)\z/;

            for my $subject (@subjects) {
                my $want = (index($has, $subject) >= 0) == $positive;

                for my $utf8 (0, 1) {
                    my $string = $subject;
                    if ($utf8) {
                        utf8::upgrade($string);
                    }
                    else {
                        next unless utf8::downgrade($string, 1);
                    }

                    next if ($string =~ $qr) == $want;
                    push @failed, sprintf "%s /%s U+%04X%s\n", $pattern,
                                  $flags, ord $subject, $utf8 ? " UTF-8" : "";
                }
            }
        }
    }
}
print @failed ? ("failed:\n", @failed) : "ok\n";
PROG
                      "properties of one character under /i with"
                      . " PERL_NUREX=$nurex PERL_FOLD_II=$fold_ii");
    }
}

# Nor does such a member take part in a longer fold with what is beside it. A
# character that is written still does, and still folds.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 0;

    fresh_perl_is(<<'PROG', "ok\n", {},
no warnings 'experimental::uniprop_wildcards';
sub IsSmallA { sprintf "%x\n", ord 'a' }
sub IsSmallF { sprintf "%x\n", ord 'f' }
sub IsEitherF { sprintf "%x\n%x\n", ord 'f', ord 'F' }
sub IsKelvin { "212a\n" }
sub IsSharpS { sprintf "%x\n", ord "\N{U+DF}" }
my @failed;

for my $case (
    # Properties beside a letter
    [ '\p{IsSmallF}f',                   "ff",       1 ],
    [ '\p{IsSmallF}f',                   "fF",       1 ],
    [ '\p{IsSmallF}f',                   "Ff",       0 ],
    [ '\p{IsSmallF}f',                   "\x{FB00}", 0 ],
    [ 'f[\p{IsSmallF}]',                 "\x{FB00}", 0 ],
    [ '\p{IsEitherF}f',                  "FF",       1 ],
    [ '\p{IsEitherF}f',                  "\x{FB00}", 0 ],

    # A user-defined property does not gain folds under /l
    [ '(?l)\p{IsKelvin}',                "\x{212A}", 1 ],
    [ '(?l)\p{IsKelvin}',                "k",        0 ],
    [ '(?l)\p{IsSharpS}',                "ss",       0 ],

    # Written characters
    [ '[a]',                             "A",        1 ],
    [ '[^a]',                            "A",        0 ],
    [ '[a\p{IsSmallA}]',                 "A",        1 ],
    [ '[^a\p{IsSmallA}]',                "A",        0 ],
    [ '[f]f',                            "\x{FB00}", 1 ],
    [ '[\N{U+DF}]',                      "ss",       1 ],

    # The name of one character, as if written in a class
    [ '\p{name=LATIN SMALL LETTER F}f',  "\x{FB00}", 1 ],
    [ '\p{name=LATIN SMALL LETTER SHARP S}',  "ss",  1 ],
    [ '[\p{name=LATIN SMALL LETTER SHARP S}a]', "ss", 1 ],
    [ '[^\p{name=LATIN SMALL LETTER SHARP S}]', "ss", 0 ],
    [ '\p{name=LATIN SMALL LIGATURE LONG S T}', "st", 1 ],
    [ '(?aa)\p{name=LATIN SMALL LETTER SHARP S}', "ss", 0 ],
) {
    my ($pattern, $subject, $want) = @$case;
    push @failed, sprintf "%s %vX\n", $pattern, $subject
        if ($subject =~ /^$pattern\z/i ? 1 : 0) != $want;
}
print @failed ? ("failed:\n", @failed) : "ok\n";
PROG
                  "one character beside others with PERL_NUREX=$nurex");
}

# A name wildcard denotes the class containing the selected characters.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 0;

    fresh_perl_is(<<'PROG', "ok\n", {},
no warnings 'experimental::uniprop_wildcards';
my $letters = 'na=/^LATIN SMALL LETTER [AK]$/';
my $sharp = 'na=/^LATIN SMALL LETTER (?:A|SHARP S)$/';
my @failed;
for my $pair (
    [ "\\p{$letters}", '[ak]' ], [ "\\P{$letters}", '[^ak]' ],
    [ "[^\\P{$letters}]", '[ak]' ], [ "[\\P{$letters}z]", '[^ak]' ],
    [ "\\p{$sharp}", '[a\N{U+DF}]' ],
) {
    my ($pattern, $written) = @$pair;
    for my $flags (qw(i iu iaa)) {
        for my $subject ('a', 'A', 'K', "\x{212a}", 'z', 'ss', "\x{1e9e}") {
            my $got = $subject =~ /^(?$flags:$pattern)\z/;
            my $want = $subject =~ /^(?$flags:$written)\z/;
            push @failed, "$pattern /$flags " . sprintf('%vX', $subject)
                if $got != $want;
        }
    }
}
print @failed ? join("\n", @failed) : "ok\n";
PROG
                  "fold name wildcards with PERL_NUREX=$nurex");
}

# A name wildcard can select sequences beside single characters. Its
# complement folds the characters as the wildcard itself does.
for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
no warnings 'experimental::uniprop_wildcards';
my $names = 'na=/^(?:KEYCAP DIGIT ONE|LATIN SMALL LETTER [AK])$/';
my @failed;
for my $flags ('u', 'iu', 'iiu', 'iaa') {
    for my $subject ('a', 'A', 'b', "\x{212A}", "1\x{FE0F}\x{20E3}", '12') {
        my $selected = $subject =~ /^(?$flags:\p{$names})/ ? 1 : 0;
        for my $pattern ("\\P{$names}", "[\\P{$names}]", "[%\\P{$names}]",
                         "(?[ \\P{$names} ])") {
            my $got = $subject =~ /^(?$flags:$pattern)/ ? 1 : 0;
            push @failed, "$pattern /$flags " . sprintf('%vX', $subject)
                if $got == $selected;
        }
    }
}
print @failed ? join("\n", @failed) : "ok\n";
PROG
                      "complement of a wildcard with a sequence,"
                      . " PERL_NUREX=$nurex PERL_FOLD_II=$fold_ii");
    }
}

# Under /l the single characters that such a wildcard selects have the folds of
# the locale in which the match runs. These are the lengths that match.
{
    my $utf8_locale = find_utf8_ctype_locale();

    for my $locale ('C', 'UTF-8') {
      SKIP: {
        skip('no locales', 4) unless locales_enabled('LC_ALL');
        skip('no UTF-8 locale', 4) if $locale ne 'C' && ! $utf8_locale;
        local $ENV{LC_ALL} = $locale eq 'C' ? 'C' : $utf8_locale;

        for my $nurex (0, 1) {
            for my $fold_ii (0, 1) {
                local $ENV{PERL_NUREX} = $nurex;
                local $ENV{PERL_FOLD_II} = $fold_ii;

                fresh_perl_is(<<'PROG', "ok\n", {},
use locale;
no warnings;
my $utf8 = $ENV{LC_ALL} ne 'C';
my @subjects = ('k', 'K', "\x{212A}", "\xE9", "\xC9", "\x{101}", "\x{100}",
                "1\x{FE0F}\x{20E3}", '1');
my @failed;
for my $case (
    [ 'KELVIN SIGN',                         $utf8 ? '111000030' : '001000030' ],
    [ 'LATIN SMALL LETTER K',                $utf8 ? '111000030' : '110000030' ],
    [ 'LATIN SMALL LETTER E WITH ACUTE',     $utf8 ? '000110030' : '000100030' ],
    [ 'LATIN CAPITAL LETTER A WITH MACRON',  '000001130' ],
) {
    my ($name, $lengths) = @$case;
    my $names    = "name=/^(?:$name|KEYCAP DIGIT ONE)\$/";
    my $others   = $lengths =~ tr/013/100/r;
    my $selected = $lengths =~ tr/013/011/r;

    # The old compiler takes the whole sequence in the class with two negations
    $selected = $lengths if ! $ENV{PERL_NUREX};

    for my $row (
        [ "\\p{$names}",      $lengths ],
        [ "\\P{$names}",      $others ],
        [ "[\\P{$names}]",    $others ],
        [ "[%\\P{$names}]",   $others ],
        [ "[^\\P{$names}]",   $selected ],
        $utf8 ? [ "(?[ \\P{$names} ])", $others ] : (),
        $utf8 ? [ "(?[ [^\\P{$names}] ])", $selected ] : (),
    ) {
        my ($pattern, $want) = @$row;
        for my $flags ('i', 'ii') {
            my $re = qr/^(?$flags:$pattern)/;
            my $got = join '', map { $_ =~ $re ? length $& : 0 } @subjects;
            push @failed, "$pattern /$flags gives $got for $want" if $got ne $want;
        }
    }
}
print @failed ? join("\n", @failed) : "ok\n";
PROG
                              "a wildcard with a sequence in the locale $locale,"
                              . " PERL_NUREX=$nurex PERL_FOLD_II=$fold_ii");
            }
        }
      }
    }
}

for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 0;
    local $ENV{LC_ALL} = 'C';

    fresh_perl_is(<<'PROG', "ok\n", {},
sub IsSmallA { sprintf "%x\n", ord 'a' }
my @failed;
for my $property ('name=LATIN SMALL LETTER A', 'IsSmallA', 'CWU') {
    for my $subject ('a', 'A', 'b', 'x', 'X') {
        my $positive = $subject =~ /\p{$property}/il;
        my $negative = $subject =~ /\P{$property}/il;
        my $mixed = $subject =~ /[b\P{$property}]/il;
        my $written = $subject =~ /[x\p{$property}]/il;
        my $inverted = $subject =~ /[^x\p{$property}]/il;
        my $want = $property eq 'IsSmallA' ? $subject eq 'a'
                 : $property eq 'CWU' ? $subject =~ /\p{CWU}/u
                 : $subject =~ /[a]/il;
        push @failed, "$property $subject"
            if $positive != $want || $negative == $want
            || $mixed != (!$want || $subject eq 'b')
            || $written != ($want || $subject =~ /x/il)
            || $inverted == $written;
    }
}
print @failed ? join("\n", @failed) : "ok\n";
PROG
                  "locale property complements with PERL_NUREX=$nurex");
}

for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 0;
    local $ENV{LC_ALL} = 'C';
    fresh_perl_is(<<'PROG', "ok\n", {},
sub IsSmallA { sprintf "%x\n", ord 'a' }
for my $negate ('', '^') {
    my $pattern = "[$negate" . 'q\p{IsSmallA}]';
    my $rx = qr/(?il:$pattern){3}/;
    for my $ch (map { chr } 0 .. 255) {
        my $matches = $ch eq 'a' || $ch =~ /q/il;
        my $miss = $negate ? 'q' : '!';
        my $subject = $miss x 32 . $ch x 3;
        my $offset = $subject =~ $rx ? $-[0] : -1;
        die ord($ch), " offset $offset in $pattern"
            if $offset != (($negate ? !$matches : $matches) ? 32 : -1);
    }
}
print "ok\n";
PROG
                  "byte scan of a mixed locale class with PERL_NUREX=$nurex");
}

# Compile before the sub exists, so the first match resolves the property.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 0;
    local $ENV{LC_ALL} = 'C';

    fresh_perl_is(<<'PROG', "0101101001100100", {},
my ($positive, $negative, $mixed, $inverted);
BEGIN {
    $positive = qr/\p{IsSmallA}/il;
    $negative = qr/\P{IsSmallA}/il;
    $mixed = qr/[x\p{IsSmallA}]/il;
    $inverted = qr/[^[:digit:]x\p{IsSmallA}]/il;
}
sub IsSmallA { sprintf "%x\n", ord 'a' }
for my $subject ('A', 'a', 'X', '2') {
    print map { $subject =~ $_ ? 1 : 0 } $positive, $negative, $mixed, $inverted;
}
PROG
                  "locale fold of a deferred property with PERL_NUREX=$nurex");
}

# Under /l the name of one character is that character written in a class as
# well. A user-defined property keeps the characters its sub returned.
SKIP: {
    my $utf8_locale = find_utf8_ctype_locale();
    skip("no UTF-8 locale", 2) unless defined $utf8_locale;

    for my $nurex (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        local $ENV{PERL_FOLD_II} = 0;
        local $ENV{LC_ALL} = $utf8_locale;

        fresh_perl_is(<<'PROG', "ok\n", {},
sub IsSmallK  { sprintf "%x\n", ord 'k' }
sub IsKelvin  { "212a\n" }
sub IsSharpS  { sprintf "%x\n", ord "\N{U+DF}" }
sub IsEitherF { sprintf "%x\n%x\n", ord 'f', ord 'F' }
my @failed;

for my $case (
    # Names with a longer fold
    [ '\p{name=LATIN SMALL LETTER SHARP S}',        "\N{U+DF}", 1 ],
    [ '\p{name=LATIN SMALL LETTER SHARP S}',        "\x{1E9E}", 1 ],
    [ '\p{name=LATIN SMALL LETTER SHARP S}',        "ss",       1 ],
    [ '\p{name=LATIN SMALL LETTER SHARP S}',        "SS",       1 ],
    [ '\p{name=LATIN CAPITAL LETTER SHARP S}',      "\N{U+DF}", 1 ],
    [ '\p{name=LATIN CAPITAL LETTER SHARP S}',      "ss",       1 ],
    [ '\p{name=LATIN SMALL LIGATURE LONG S T}',     "\x{FB05}", 1 ],
    [ '\p{name=LATIN SMALL LIGATURE LONG S T}',     "\x{FB06}", 1 ],
    [ '\p{name=LATIN SMALL LIGATURE LONG S T}',     "st",       1 ],

    # Simple folds between a character below 256 and one above
    [ '\p{name=LATIN SMALL LETTER K}',              "K",        1 ],
    [ '\p{name=LATIN SMALL LETTER K}',              "\x{212A}", 1 ],
    [ '[\p{name=LATIN SMALL LETTER K}\x{2603}]',    "\x{212A}", 1 ],
    [ '\p{name=KELVIN SIGN}',                       "k",        1 ],
    [ '[^\p{name=KELVIN SIGN}]',                    "k",        0 ],

    # Properties
    [ '\p{IsSmallK}',                               "K",        0 ],
    [ '\P{IsSmallK}',                               "K",        1 ],
    [ '\P{IsSmallK}',                               "\x{212A}", 1 ],
    [ '\P{name=LATIN SMALL LETTER K}',              "\x{212A}", 0 ],
    [ '\P{name=KELVIN SIGN}',                       "k",        0 ],
    [ '(?:\P{name=KELVIN SIGN}|\P{name=LATIN SMALL LETTER A})', "k", 1 ],
    [ '\p{IsSmallK}',                               "\x{212A}", 0 ],
    [ '\p{IsKelvin}',                               "\x{212A}", 1 ],
    [ '\p{IsKelvin}',                               "k",        0 ],
    [ '\p{IsSharpS}',                               "\N{U+DF}", 1 ],
    [ '\p{IsSharpS}',                               "ss",       0 ],
    [ '\p{IsEitherF}f',                             "\x{FB00}", 0 ],

    # Written characters
    [ '[\N{U+DF}]',                                 "ss",       1 ],
    [ '[k]',                                        "\x{212A}", 1 ],
) {
    my ($pattern, $subject, $want) = @$case;
    push @failed, sprintf "%s %vX\n", $pattern, $subject
        if ($subject =~ /^(?il:$pattern)\z/ ? 1 : 0) != $want;
}
print @failed ? ("failed:\n", @failed) : "ok\n";
PROG
                      "one character under /il with PERL_NUREX=$nurex");
    }
}

SKIP: {
    my $utf8_locale = find_utf8_ctype_locale();
    skip("no UTF-8 locale", 4) unless defined $utf8_locale;
    for my $nurex (0, 1) {
        for my $fold_ii (0, 1) {
            local $ENV{PERL_NUREX} = $nurex;
            local $ENV{PERL_FOLD_II} = $fold_ii;
            local $ENV{LC_ALL} = $utf8_locale;
            fresh_perl_is(<<'PROG', "ok\n", {},
no warnings 'experimental::uniprop_wildcards';
my $flags = $ENV{PERL_FOLD_II} ? 'il' : 'iil';
my @failed;
for my $case (
    ['name=LATIN SMALL LETTER K', 'k', "\x{212A}"],
    ['name=KELVIN SIGN', "\x{212A}", 'k'],
    ['name=LATIN SMALL LETTER SHARP S', "\x{df}", "\x{1E9E}"],
    ['na=/^LATIN SMALL LETTER [AK]$/', 'ak', "\x{212A}"],
) {
    my ($name, $letters, $subject) = @$case;
    for my $extra ('', 'x') {
        my $written = $subject =~ /(?$flags:[$extra$letters])/;
        my $positive = $subject =~ /(?$flags:[$extra\p{$name}])/;
        my $negative = $subject =~ /(?$flags:[$extra\P{$name}])/;
        push @failed, "$name $extra ($flags)"
            unless $written && $positive && !$negative;
    }
}
print @failed ? join("\n", @failed) : "ok\n";
PROG
                          "locale name folds across 255 with PERL_NUREX=$nurex"
                          . " PERL_FOLD_II=$fold_ii");
        }
    }
}

for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 0;
    fresh_perl_is(<<'PROG', "ok\n", {},
no warnings 'experimental::uniprop_wildcards';
my $name = 'na=/^LATIN SMALL LIGATURE F[FI]$/';
my $rx = qr/\A\p{$name}+\z/i;
die "parent" unless "ffFIff" =~ $rx;
require Config;
if ($Config::Config{useithreads}) {
    require threads;
    die "child" unless threads->create(sub { "ffFIff" =~ $rx ? 1 : 0 })->join;
}
print "ok\n";
PROG
                  "quantified name wildcard with PERL_NUREX=$nurex");
}

# The same goes for /ii. A property of one character has no fold, long or
# short, but one that is written has both, and so has the class that the name
# of one character stands for.
for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
sub IsSmallA { sprintf "%x\n", ord 'a' }
sub IsSmallK { sprintf "%x\n", ord 'k' }
sub IsKelvin { "212a\n" }
sub IsEAcute { sprintf "%x\n", ord "\N{U+E9}" }
sub IsSharpS { sprintf "%x\n", ord "\N{U+DF}" }
sub IsSmallF { sprintf "%x\n", ord 'f' }
my @failed;

sub check {
    my ($pattern, $flags, $subject, $want) = @_;

    for my $utf8 (0, 1) {
        my $string = $subject;
        if ($utf8) {
            utf8::upgrade($string);
        }
        else {
            next unless utf8::downgrade($string, 1);
        }

        push @failed, sprintf "%s /%s %vX%s\n", $pattern, $flags, $subject,
                              $utf8 ? " UTF-8" : ""
            if ($string =~ /^(?$flags:$pattern)\z/ ? 1 : 0) != $want;
    }
}

# Every spelling of the set and of its complement
for my $case (
    [ 'IsSmallA', "a" ],
    [ 'IsSmallK', "k" ],
    [ 'IsKelvin', "\x{212A}" ],
    [ 'IsEAcute', "\N{U+E9}" ],
    [ 'IsSharpS', "\N{U+DF}" ],
) {
    my ($property, $member) = @$case;

    for my $flags ('ii', 'iiaa') {
        for my $subject ("a", "A", "k", "K", "\x{212A}", "\N{U+E9}",
                         "\N{U+C9}", "\N{U+DF}", "\x{1E9E}")
        {
            my $in = $subject eq $member ? 1 : 0;

            check($_, $flags, $subject, $in)
                for "\\p{$property}", "\\P{^$property}", "[\\p{$property}]",
                    "[^\\P{$property}]", "(?[ \\p{$property} ])",
                    "(?[ !\\P{$property} ])";

            check($_, $flags, $subject, 1 - $in)
                for "\\P{$property}", "\\p{^$property}", "[\\P{$property}]",
                    "[^\\p{$property}]", "(?[ \\P{$property} ])",
                    "(?[ !\\p{$property} ])";
        }
    }
}

for my $case (
    # Properties and longer folds
    [ '\p{IsSharpS}',                        "ss",       0 ],
    [ '\p{IsSmallF}f',                       "ff",       1 ],
    [ '\p{IsSmallF}f',                       "\x{FB00}", 0 ],

    # Written characters
    [ '[a]',                                 "A",        1 ],
    [ '[^a]',                                "A",        0 ],
    [ '[a\p{IsSmallA}]',                     "A",        1 ],
    [ '[\N{U+DF}]',                          "ss",       1 ],
    [ '[f]f',                                "\x{FB00}", 1 ],

    # Names
    [ '\p{name=LATIN SMALL LETTER A}',       "A",        1 ],
    [ '\P{name=LATIN SMALL LETTER A}',       "A",        0 ],
    [ '\p{name=LATIN SMALL LETTER SHARP S}', "ss",       1 ],
    [ '\p{name=LATIN SMALL LETTER SHARP S}', "\x{1E9E}", 1 ],
    [ '\p{name=LATIN SMALL LETTER F}f',      "\x{FB00}", 1 ],
) {
    my ($pattern, $subject, $want) = @$case;
    check($pattern, 'ii', $subject, $want);
}
print @failed ? ("failed:\n", @failed) : "ok\n";
PROG
                      "properties of one character under /ii with"
                      . " PERL_NUREX=$nurex PERL_FOLD_II=$fold_ii");
    }
}

# The two ligatures for "st" are folds of each other. Under /aa a class of one
# of them, that does not fold, is not taken for the other.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;

    fresh_perl_is(<<'PROG', "ok\n", {},
sub IsLongST { "fb05\n" }
sub IsST     { "fb06\n" }
my @failed;

# The pattern, and whether it matches each of the ligatures
for my $case (
    # Without /i
    [ '(?aa:[\x{FB05}])',                1, 0 ],
    [ '(?aa:[\x{FB06}])',                0, 1 ],
    [ '(?aa:\p{IsLongST})',              1, 0 ],
    [ '(?aa:[\x{FB05}\x{FB06}])',        1, 1 ],

    # A property does not fold
    [ '(?iaa:\p{IsLongST}\x{100}?)',     1, 0 ],
    [ '(?iaa:\p{IsST}\x{100}?)',         0, 1 ],
    [ '(?iiaa:\p{IsLongST}\x{100}?)',    1, 0 ],

    # A written character does
    [ '(?iaa:[\x{FB05}])',               1, 1 ],
    [ '(?iaa:[\x{FB06}])',               1, 1 ],
) {
    my ($pattern, @want) = @$case;
    my @got = map { /^$pattern\z/ ? 1 : 0 } "\x{FB05}", "\x{FB06}";
    push @failed, "$pattern: @got\n" if "@got" ne "@want";
}
print @failed ? ("failed:\n", @failed) : "ok\n";
PROG
                  "the st ligatures under /aa with PERL_NUREX=$nurex");
}

# A written character with a longer fold has that fold in a class too, by
# itself, in a range, or by name.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;

    fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;

for my $case (
    # Ranges
    [ '[\xDE-\xE0]',                           "ss",       1 ],
    [ '[\xDE-\xE0]',                           "\xDF",     1 ],
    [ '[\xDE-\xE0]',                           "\x{1E9E}", 1 ],
    [ '[\xDE-\xE0]',                           "\xFE",     1 ],
    [ '[\xDE-\xE0]',                           "s",        0 ],
    [ '[\x{FB05}-\x{FB06}]',                   "st",       1 ],
    [ '[\xDF-\xDFa]',                          "ss",       1 ],
    [ '(?:[\xDE-\xE0]){2}',                    "\xDFss",   1 ],

    # Names
    [ '\p{name=LATIN SMALL LETTER SHARP S}',   "ss",       1 ],
    [ '[\p{name=LATIN SMALL LETTER SHARP S}a]', "ss",      1 ],
    [ '[\p{name=LATIN SMALL LETTER SHARP S}a]', "\x{1E9E}", 1 ],
    [ '\p{name=LATIN SMALL LETTER A}',         "A",        1 ],

    # A complement tests one whole character
    [ '[^\xDE-\xE0]',                          "s",        1 ],
    [ '[^\xDE-\xE0]',                          "\x{1E9E}", 0 ],
    [ '\P{name=LATIN SMALL LETTER SHARP S}',   "s",        1 ],
    [ '\P{name=LATIN SMALL LETTER SHARP S}',   "\x{1E9E}", 0 ],

    # /aa keeps ASCII letters apart from others
    [ '(?aa)[\xDE-\xE0]',                      "ss",       0 ],
    [ '(?aa)[\xDE-\xE0]',                      "\xDF",     1 ],

    # Simple folding
    [ '(?i)[\xDE-\xE0]',                       "ss",       0 ],
) {
    my ($pattern, $subject, $want) = @$case;
    push @failed, $pattern if ($subject =~ /^$pattern\z/iiu ? 1 : 0) != $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "longer folds in a class with PERL_NUREX=$nurex");
}

# Under /ii a class of written members is the alternation of them. Its letters
# take part in folds as they do outside of a class. The sets that test one
# whole character do not.
{
    local $ENV{PERL_NUREX} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "a written class is an alternation under /ii");
my @failed;

# Pattern, subject, and the offsets of the match
for my $case (
    # The class has one end of the fold
    [ '[st]s',              "\xDF",             '0,1' ],
    [ '[st]t',              "\x{FB06}",         '0,1' ],
    [ '^s[a-z]$',           "\xDF",             '0,1' ],
    [ '^s?[st]$',           "\xDF",             '0,1' ],
    [ '^s??[st]$',          "\xDF",             '0,1' ],
    [ '^s{2}[st]$',         "s\xDF",            '0,2' ],
    [ '^([st]s)$',          "\xDF",             '0,1' ],
    [ '^([st])s$',          "\xDF",             'no' ],
    [ '^[st]$',             "\xDF",             'no' ],

    # Both ends, or a loop
    [ '^[st][st]$',         "\xDF",             '0,1' ],
    [ '^[a-z]{2}$',         "\xDF",             '0,1' ],
    [ '^[fi][fi][fi]$',     "\x{FB03}",         '0,1' ],
    [ '^[a-z]+$',           "Stra\xDFe",        '0,6' ],
    [ '\b[a-z]+\b',         "- Stra\xDFe -",    '2,8' ],
    [ '^[a-z]+?s$',         "a\xDF",            '0,2' ],
    [ '^[a-z]{5}$',         "a\xDFaa",          '0,4' ],
    [ '^[st]{3}$',          "\xDF\xDF",         'no' ],

    # Members with a fold of their own
    [ '^[\xDFa]s$',         "s\xDF",            '0,2' ],
    [ '^s[\xDFa]$',         "\xDFs",            '0,2' ],
    [ '^[\N{U+61.73}b]s$',  "a\xDF",            '0,2' ],

    # A set that tests a character, alone and beside letters
    [ '[^t]s',              "\xDF",             'no' ],
    [ '\ws',                "\xDF",             'no' ],
    [ '(?[ [s] ])s',        "\xDF",             'no' ],
    [ '^[s\d]s$',           "\xDF",             '0,1' ],
    [ '[s\d]s',             "1\xDF",            '1,2' ],
    [ '^[s\d]{3}$',         "1\xDF",            '0,2' ],
    [ '[s\w]{1,2}',         "\xDFa",            '0,2' ],
    [ '[s\w]++',            "\x{FB06}",         '0,1' ],

    # A possessive repeat keeps what it took of a fold
    [ '^[sa]++s+$',         "s\xDF",            'no' ],
    [ '^[a-z]*+\x{17F}+$',  "\xDF",             'no' ],
    [ '^[a-z]++ss$',        "a\xDF",            'no' ],
    [ '^(?>(?:[fi]|f*+){1,2})$', "\x{FB00}f",   'no' ],
    [ '^[sa]++t$',          "s\x{FB06}",        '0,2' ],

    # Only /ii has longer folds, and other rules have other folds
    [ '(?i)[st]s',          "\xDF",             'no' ],
    [ '(?ii:[st])(?i:s)',   "\xDF",             'no' ],
    [ '(?aa)[st]s',         "\xDF",             'no' ],
) {
    my ($pattern, $subject, $want) = @$case;
    utf8::upgrade($subject);
    my $got = $subject =~ /(?iiu)$pattern/ ? "$-[0],$+[0]" : 'no';
    push @failed, "$pattern gives $got" if $got ne $want;
}

# Under /d a byte subject has no such folds
for my $utf8 (0, 1) {
    my $sharp_s = "\xDF";
    utf8::upgrade($sharp_s) if $utf8;
    for my $pattern ('^[st]s$', '^[st]{2}$', '^[a-z]+$') {
        push @failed, "$pattern /d with UTF-8 $utf8"
            if ($sharp_s =~ /$pattern/ii ? 1 : 0) != $utf8;
    }
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

# The verbs that only cut are no break, and a fold can be matched beside a
# lookahead. What keeps or tests a position has to stand between characters.
{
    local $ENV{PERL_NUREX} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "verbs and lookaheads beside a fold under /ii");
my @failed;

# Pattern, subject, and the offsets of the match
for my $case (
    # Cutting keeps no position
    [ 's(*PRUNE)s',             "\xDF",     '0,1' ],
    [ 's(*COMMIT)s',            "\xDF",     '0,1' ],
    [ '(?:s(*THEN)s|x)',        "\xDF",     '0,1' ],
    [ '[st](*PRUNE)[st]',       "\x{FB06}", '0,1' ],
    [ 's(*PRUNE:name)s',        "\xDF",     '0,1' ],

    # A path that is part way through a fold makes the cut
    [ '(?:s(*PRUNE)x|\xDF)',    "\xDF",     'no' ],
    [ '(?:s(*COMMIT)x|\xDF)',   "\xDFss",   'no' ],
    [ '(?:s(*THEN)x|\xDF)',     "\xDF",     '0,1' ],
    [ '(?:s(*PRUNE)x|\xDF)',    "\xDFss",   'no' ],

    # These keep one
    [ 's(*MARK:m)s',            "\xDF",     'no' ],
    [ 's(*SKIP)s',              "\xDF",     'no' ],
    [ 's(*MARK:m)s',            "sS",       '0,2' ],

    # A fold is matched whole inside of a lookahead, or outside
    [ '(?=[st]s)[a-z]++',       "\xDF",     '0,1' ],
    [ '(?![st]{2})s',           "\xDFs",    '1,2' ],
    [ '^[sa]++(?=s)',           "s\xDF",    'no' ],
    [ '^[sa]++(?=t)s?',         "s\xDFt",   '0,2' ],
    [ 's(?=s)',                 "\xDF",     'no' ],
    [ '(?!s)[st]s',             "\xDF",     '0,1' ],
) {
    my ($pattern, $subject, $want) = @$case;
    my $got = $subject =~ /$pattern/iiu ? "$-[0],$+[0]" : 'no';
    push @failed, "$pattern gives $got" if $got ne $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

# A (*SKIP:name) goes back to an earlier (*MARK:name), and does nothing if there
# is none. It does not keep the position it is at, so it is no break. A character
# whose fold is "ss" matches as the text "ss" does, wherever the mark is.
for my $fold_ii (0, 1) {
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = $fold_ii;

    # What each program below starts and ends with
    my $check = <<'PROG';
use re 'eval';
my @failed;

# See whether U+DF and "ss" match as a whole, and what is in group 1
sub check {
    my ($pattern, $want_sharp_s, $want_ss) = @_;
    my $sharp_s = "\xDF";
    utf8::upgrade($sharp_s);

    for my $case ([ 'U+DF', $sharp_s, $want_sharp_s ], [ 'ss', 'ss', $want_ss ]) {
        my ($name, $subject, $want) = @$case;
        my $got = $subject =~ /$pattern/ii ? "$-[0],$+[0]" : 'no';
        $got .= " with $1" if $got ne 'no' && defined $1;
        push @failed, "$pattern gives $got on $name" if $got ne $want;
    }
}
PROG
    my $report = 'print @failed ? "failed: @failed\n" : "ok\n";' . "\n";

    fresh_perl_is($check . <<'PROG' . $report, "ok\n", {},
# There is no mark
check('s(*SKIP:x)s',                                '0,1', '0,2');
check('(*MARK:y)s(*SKIP:x)s',                       '0,1', '0,2');
check('(?>s(*SKIP:x)s)',                            '0,1', '0,2');
check('^(?:s(*SKIP:x))+$',                          '0,1', '0,2');
check('(??{ "s(*SKIP:x)s" })',                      '0,1', '0,2');

# There is one, but the skip is not backed into
check('(*MARK:x)s(*SKIP:x)s',                       '0,1', '0,2');
check('s(*SKIP:x)s(*MARK:x)',                       '0,1', '0,2');
check('(?:(*MARK:x)a|s(*SKIP:x)s)',                 '0,1', '0,2');
check('(?1)s(*SKIP:x)s(?(DEFINE)((*MARK:x)))',      '0,1', '0,2');

# A returned pattern and the one around it find each other's marks
check('(*MARK:x)(??{ "s(*SKIP:x)s" })',             '0,1', '0,2');
check('(??{ "(*MARK:x)" })s(*SKIP:x)s',             '0,1', '0,2');
PROG
                  "a named skip inside a fold with PERL_FOLD_II=$fold_ii");

    # The start is given up, so the other alternative is not tried
    fresh_perl_is($check . <<'PROG' . $report, "ok\n", {},
check('^(*MARK:m)(?:s(*SKIP:m)x|ss)$',              'no', 'no');
check('(*MARK:x)(?:s(*SKIP:x)x|ss)',                'no', 'no');
check('(*MARK:x)(?:(??{ "s(*SKIP:x)x" })|ss)',      'no', 'no');
check('(??{ "(*MARK:x)" })(?:s(*SKIP:x)x|ss)',      'no', 'no');
PROG
                  "a named skip cuts inside a fold with PERL_FOLD_II=$fold_ii");

    fresh_perl_is($check . <<'PROG' . $report, "ok\n", {},
# Without a mark there is no cut
check('(?:s(*SKIP:x)x|ss)',                         '0,1', '0,2');

# The others that only cut
check('s(*PRUNE:x)s',                               '0,1', '0,2');
check('s(*THEN:x)s',                                '0,1', '0,2');
check('s(*COMMIT:x)s',                              '0,1', '0,2');

# These need a position between the letters
check('s(*SKIP)s',                                  'no',  '0,2');
check('s(*MARK:x)s',                                'no',  '0,2');
check('s(*MARK:x)(*SKIP:x)s',                       'no',  '0,2');
check('s(*ACCEPT)s',                                'no',  '0,1');
check('s(?{ 1 })s',                                 'no',  '0,2');
PROG
                  "other verbs inside a fold with PERL_FOLD_II=$fold_ii");
}

# Under /i no fold goes over a verb, also if /i has the longer folds.
for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;
my $sharp_s = "\xDF";
utf8::upgrade($sharp_s);

for my $verb ('(*PRUNE:x)', '(*THEN:x)', '(*COMMIT:x)', '(*SKIP:x)',
              '(*SKIP)', '(*MARK:x)') {
    push @failed, "$verb in U+DF" if $sharp_s =~ /s${verb}s/i;
    push @failed, "$verb in sS"   if "sS" !~ /s${verb}s/i;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                      "verbs between letters under /i with"
                      . " PERL_NUREX=$nurex PERL_FOLD_II=$fold_ii");
    }
}

# The sequences in a (?[ ]) have their full folds under /ii. Each begins and
# ends between two characters.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;

    fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;

# Pattern, subject, and the offsets of the match
for my $case (
    # Matching
    [ '(?[ \N{U+73.73} ])',                    "\xDF",      '0,1' ],
    [ '(?[ \N{U+73.73} ])',                    "Ss",        '0,2' ],
    [ '(?[ \N{U+73.73} ])',                    "\x{1E9E}",  '0,1' ],
    [ '(?[ \N{U+DF.61} ])',                    "ssa",       '0,3' ],
    [ '(?[ \N{U+DF.61} ])',                    "\xDFa",     '0,2' ],
    [ '(?[ \N{U+73.73} + [b] ])',              "\xDF",      '0,1' ],

    # Two sequences with the same fold are the same one
    [ '(?[ \N{U+DF.61} & \N{U+73.73.61} ])',   "\xDFa",     '0,2' ],
    [ '(?[ \N{U+DF.61} - \N{U+73.73.61} ])',   "\xDFa",     'no' ],

    # A character is not a sequence.  In nurex it is one of the texts that a
    # sequence with the same full fold matches.
    [ '(?[ \N{U+73.73} - [\xDF] ])',           "\xDF",
      $ENV{PERL_NUREX} ? 'no' : '0,1' ],
    [ '(?[ \N{U+73.73} - [\xDF] ])',           "sS",        '0,2' ],
    [ '(?[ [\xDF] ])',                         "ss",        'no' ],

    # A complement looks for the sequence first
    [ '^(?[ ! \N{U+73.73} ])',                 "\xDF",      'no' ],
    [ '^(?[ ! \N{U+73.73} ])',                 "ss",        'no' ],
    [ '^(?[ ! \N{U+73.73} ])',                 "sa",        '0,1' ],

    # The edges are between characters
    [ '(?[ \N{U+73.73} ])s',                   "s\xDF",     'no' ],
    [ '(?[ \N{U+73.74} ])t',                   "s\x{FB06}", 'no' ],

    # Other rules
    [ '(?aa)(?[ \N{U+73.73} ])',               "\xDF",      'no' ],
    [ '(?i)(?[ \N{U+73.73} ])',                "\xDF",      'no' ],
    [ '(?i)(?[ \N{U+DF.61} ])',                "\x{1E9E}A", '0,2' ],
) {
    my ($pattern, $subject, $want) = @$case;
    my $got = $subject =~ /$pattern/iiu ? "$-[0],$+[0]" : 'no';
    push @failed, "$pattern gives $got" if $got ne $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "sequences in (?[ ]) with PERL_NUREX=$nurex");
}

# In a (*fold_classes:...) the least length of a set goes by what its operators
# leave, if the set has only text that is written or given by its plain name. A
# named set such as \w tests a single letter, which counts as a third of a
# character even if no letter is left. The (*COMMIT) shows whether the lookbehind
# was tried.
{
    local $ENV{PERL_NUREX} = 1;
    fresh_perl_is(<<'PROG', <<'WANT', {}, 'least length of what is left of a set in a fold class');
for ([ '(?[ [\xDF] - \N{U+73.73} ])s', "\xDF" ],
     [ '(?[ [\xDF] ^ \N{U+73.73} ])s', "\xDF" ],
     [ 'n(?[ [k] - \p{name=LATIN SMALL LETTER X} ])', "x" ],
     [ 'n[x\p{name=LATIN SMALL LETTER I WITH MACRON AND GRAVE}]', "x" ],
     [ '(?[ [\xDF] & \w ])s', "\xDF" ],
     [ 'n(?[ [k] - \P{name=LATIN SMALL LETTER X} ])', "x" ])
{
    my ($body, $subject) = @$_;
    utf8::upgrade($subject);
    print $subject =~ /(?<=(*COMMIT)(*fc:$body))|\z/ii ? "$-[0],$+[0]" : "none", "\n";
}
PROG
1,1
1,1
1,1
1,1
none
none
WANT
}

# In a (*fold_classes:...) the operands of a (?[ ]) are sets of words.
{
    local $ENV{PERL_NUREX} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;

for my $case (
    # A written member gives its fold
    [ '(?[ [\xDF] + [a] ])',                   "ss",        '0,2' ],
    [ '(?[ [\xDF] + [a] ])',                   "\xDF",      '0,1' ],
    [ '(?[ [\xDE-\xE0] ])',                    "ss",        '0,2' ],
    [ '(?[ [\xDF] + [a] ])',                   "s",         'no' ],

    # The operators are those of the words
    [ '(?[ [a\xDF] & [\x{1E9E}b] ])',          "ss",        '0,2' ],
    [ '(?[ [a\xDF] - \N{U+73.73} ])',          "\xDF",      'no' ],
    [ '(?[ [a\xDF] - [s] ])',                  "ss",        '0,2' ],

    # A complement has only single letters
    [ '^(?[ ! [\xDF] ])$',                     "\xDF",      'no' ],
    [ '^(?[ ! [\xDF] ])$',                     "s",         '0,1' ],
    [ '^(?[ ! [\xDF] ]){2}$',                  "\xDF",      '0,1' ],
    [ '^(?[ [^\xDF] ])',                       "ss",        '0,1' ],
) {
    my ($pattern, $subject, $want) = @$case;
    my $got = $subject =~ /(*fold_classes:$pattern)/iiu ? "$-[0],$+[0]" : 'no';
    push @failed, "$pattern gives $got" if $got ne $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "(?[ ]) in (*fold_classes:...)");
}

# In a (*fold_classes:...) a complement gives single letters, and each can be
# a part of a fold. [^...] and (?[ ! ... ]) are the same there. The rest of
# the words in a (?[ ]) are what the operators make of them.
{
    local $ENV{PERL_NUREX} = 1;

    my $run = <<'PROG';
my @failed;
for my $case (@cases) {
    my ($pattern, $subject, $want) = @$case;
    for my $utf8 (0, 1) {
        utf8::upgrade($subject) if $utf8;
        my $got = $subject =~ /$pattern/iiu ? "$-[0],$+[0]" : 'no';
        push @failed, "$pattern gives $got with UTF-8 $utf8" if $got ne $want;
    }
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG

    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
# Pattern, subject, and the offsets of the match
my @cases = (
    [ '^(*fc:(?[ [a\xDF] - \N{U+73.73} ]))$',  "\xDF",      'no' ],
    [ '^(*fc:(?[ [\xDF] & \N{U+73.73} ]))$',   "\xDF",      '0,1' ],
    [ '^(*fc:(?[ [\xDF] & \N{U+73.73} ]))$',   "ss",        '0,2' ],
    [ '^(*fc:(?[ \N{U+73.73} - [\xDF] ]))$',   "\xDF",      'no' ],
    [ '^(*fc:(?[ [\xDF] ^ \N{U+73.73} ]))$',   "\xDF",      'no' ],
    [ '^(*fc:(?[ [\xDF] + \N{U+73.73} ]))$',   "\xDF",      '0,1' ],
    [ '^(*fc:(?[ ! \N{U+73.73} ])s)$',         "\xDF",      '0,1' ],
    [ '^(*fc:(?[ !! \N{U+73.73} ]))$',         "\xDF",      'no' ],

    # One letter is not all of a fold
    [ '^(*fc:[^\N{U+73.73}])$',                "\xDF",      'no' ],
    [ '^(*fc:[^\N{U+61.61}])$',                "\xDF",      'no' ],

    # Outside of the group the operators compare what the operands match, and
    # a complement looks for the sequence
    [ '^(?[ \N{U+73.73} - [\xDF] ])$',         "\xDF",      'no' ],
    [ '^(?[ \N{U+73.73} - [\xDF] ])$',         "ss",        '0,2' ],
    [ '^[^\N{U+73.73}]$',                      "\xDF",      'no' ],
    [ '^[^\N{U+73.73}]',                       "ss",        'no' ],
);
PROG
                  "words of a class");

    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
my @cases = (
    [ '^(*fc:[^\N{U+73.73}]s)$',               "\xDF",      '0,1' ],
    [ '^s(*fc:[^\N{U+61.61}])$',               "\xDF",      '0,1' ],
    [ '^(*fc:[^\N{U+73.73}])',                 "ss",        '0,1' ],
    [ '^(*fc:[^\N{U+73.73}]{2})$',             "\xDF",      '0,1' ],
    [ '^(*fc:[^\N{U+73.73}]+)$',               "s\xDF",     '0,2' ],
    [ '^(*fc:[^\N{U+73.73}a]s)$',              "\xDF",      '0,1' ],
    [ '^(*fc:[^\N{U+73.73}s]s)$',              "\xDF",      'no' ],
    [ '^(*fc:[^\N{U+66.69}]i)$',               "\x{FB01}",  '0,1' ],
);
PROG
                  "[^...] in (*fold_classes:...)");

    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
my @cases = (
    [ '^(*fc:(?[ ! [\xDF] ]){2})$',            "\xDF",      '0,1' ],
    [ '^(*fc:(?[ ! \N{U+73.73} ]){2})$',       "\xDF",      '0,1' ],
    [ '^(*fc:[^a]{2})$',                       "\xDF",      '0,1' ],
    [ '^(*fc:[^a]{2}+)$',                      "\xDF",      '0,1' ],
    [ '^(*fc:[^a]{1,2})$',                     "\xDF",      '0,1' ],
    [ '^(*fc:[^a]{2})$',                       "\xDFs",     'no' ],
    [ '^(*fc:[^a]{3})$',                       "\xDFs",     '0,2' ],
    [ '^(*fc:[^a]{1,3})',                      "s\xDFs",    '0,2' ],
    [ '^(*fc:[^a]{1,3}?)',                     "\xDFs",     '0,1' ],
    [ '^(*fc:s[^a]{0,2})$',                    "\xDF",      '0,1' ],
    [ '^(*fc:[^s]{2})$',                       "\xDF",      'no' ],
);
PROG
                  "counts in (*fold_classes:...)");
}

# The member with the longest fold comes first in a class, however short it is
# as it was written.
for my $fold_ii (0, 1) {
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = $fold_ii;

    fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;

# Pattern, subject, and the offsets of the match
my @cases = (
    [ '[\N{U+DF.DF}\N{U+73.73.73}]',           "ssss",      '0,4' ],
    [ '[\N{U+73.73.73}\N{U+DF.DF}]',           "ssss",      '0,4' ],
    [ '^(?>[\N{U+DF.DF}\N{U+73.73.73}])$',     "ssss",      '0,4' ],
    [ '[\N{U+73.73.73.73}\N{U+73.73.73}]',     "ssss",      '0,4' ],
    [ '[\xDF\N{U+DF.DF}]',                     "ssss",      '0,4' ],
    [ '[\N{U+DF.DF}\xDF]',                     "ssss",      '0,4' ],
    [ '[\x{FB00}-\x{FB06}\N{U+DF.DF}]',        "ssss",      '0,4' ],
    [ '[\N{U+FB03.61}\N{U+66.66.69}]',         "ffia",      '0,4' ],
    [ '^(?>[\N{U+FB03.61}\N{U+66.66.69}])$',   "ffia",      '0,4' ],
    [ '[\N{U+FB03.61}\N{U+66.66.69}]',         "\x{FB03}a", '0,2' ],
    [ '^(?>[\N{U+DF.73}\N{U+73.73}])$',        "sss",       '0,3' ],

    # An extended class
    [ '(?[ \N{U+DF.DF} + \N{U+73.73.73} ])',   "ssss",      '0,4' ],
    [ '(?[ \N{U+73.73.73} + \N{U+DF.DF} ])',   "ssss",      '0,4' ],
    [ '^(?>(?[ \N{U+DF.DF} + \N{U+73.73.73} ]))$', "ssss",  '0,4' ],
    [ '(?[ \N{U+FB03.61} + \N{U+66.66.69} ])', "ffia",      '0,4' ],
    [ '^(?>(?[ \N{U+FB03.61} + \N{U+66.66.69} ]))$', "ffia", '0,4' ],

    # A fold class
    [ '(*fc:[\N{U+DF.DF}\N{U+73.73.73}])',     "ssss",      '0,4' ],
    [ '^(*fc:(?>[\N{U+DF.DF}\N{U+73.73.73}]))$', "ssss",    '0,4' ],
    [ '(*fc:(?[ \N{U+DF.DF} + \N{U+73.73.73} ]))', "ssss",  '0,4' ],

    # Simple folds are as long as what is written
    [ '(?^ui:[\N{U+DF.DF}\N{U+73.73.73}])',    "ssss",      '0,3' ],
    [ '(?^u:[\N{U+DF.DF}\N{U+73.73.73}])',     "ssss",      '0,3' ],
);
for my $case (@cases) {
    my ($pattern, $subject, $want) = @$case;
    my $got = $subject =~ /$pattern/iiu ? "$-[0],$+[0]" : 'no';
    push @failed, "$pattern gives $got" if $got ne $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "longest member first with PERL_FOLD_II=$fold_ii");
}

# \P{} of a property with a sequence is a complement as well. All spellings
# of one set agree, whether or not it is in a (?[ ]).
{
    local $ENV{PERL_NUREX} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;
my $keycap = "#\x{FE0F}\x{20E3}";

# Spellings of one set, and what it matches at the start of a subject. K is
# the property, and S is the sequence ss.
my @cases = (
    # Every single letter, and nothing longer
    [ [ '\P{K}', '[\P{K}]', '(?[ \P{K} ])', '(?[ ! \p{K} ])', '(?[ [\P{K}] ])' ],
      [ '',      $keycap,  '0,1' ],
      [ '',      "ss",     '0,1' ],
      [ '$',     "\xDF",   'no' ],
      [ '{2}$',  "\xDF",   '0,1' ],
      [ 's$',    "\xDF",   '0,1' ] ],

    # The complement of that has nothing
    [ [ '[^\P{K}]', '(?[ ! \P{K} ])', '(?[ !! \p{K} ])', '(?[ [^\P{K}] ])',
        '(?[ ! [\P{K}] ])' ],
      [ '',      $keycap,  'no' ],
      [ '',      "ss",     'no' ],
      [ '',      "\xDF",   'no' ] ],

    # With a word beside it, that stays
    [ [ '[\P{K}S]', '(?[ [\P{K}S] ])', '(?[ \P{K} + S ])', '(?[ [\P{K}] + S ])' ],
      [ '',      $keycap,  '0,1' ],
      [ '',      "ss",     '0,2' ],
      [ '$',     "\xDF",   '0,1' ],
      [ '{2}$',  "\xDF",   '0,1' ],
      [ '$',     "s",      '0,1' ] ],
    [ [ '[\P{K}\xDF]', '(?[ [\P{K}\xDF] ])', '(?[ \P{K} + [\xDF] ])' ],
      [ '',      "ss",     '0,2' ],
      [ '$',     "\xDF",   '0,1' ] ],
    [ [ '[\P{K}\p{K}]', '(?[ [\P{K}\p{K}] ])', '(?[ \P{K} + \p{K} ])' ],
      [ '',      $keycap,  '0,3' ],
      [ '{2}$',  "\xDF",   '0,1' ] ],
    [ [ '[r-t\N{U+24.61}]', '(?[ [r-t\N{U+24.61}] ])' ],
      [ '{2}$',  "\xDF",   '0,1' ],
      [ '{1,2}$', "\$a\xDF", 'no' ],
      [ '{2,3}$', "\$a\xDF", '0,3' ] ],
    [ [ '[^\P{K}S]', '(?[ [^\P{K}S] ])', '(?[ ! [\P{K}S] ])' ],
      [ '',      $keycap,  'no' ],
      [ '',      "ss",     'no' ] ],
);
for my $case (@cases) {
    my ($spellings, @matches) = @$case;
    for my $set (@$spellings) {
        my $pattern = $set =~ s/S/\\N{U+73.73}/r =~ s/K/na=KEYCAP NUMBER SIGN/gr;
        for my $match (@matches) {
            my ($rest, $subject, $want) = @$match;
            my $got = $subject =~ /^(*fc:$pattern$rest)/iiu ? "$-[0],$+[0]" : 'no';
            push @failed, "$set$rest gives $got" if $got ne $want;
        }
    }
}

print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "\\P{} of a sequence in (*fold_classes:...)");

    # Outside of the group the sequences are looked for
    fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;
my $keycap = "#\x{FE0F}\x{20E3}";
for my $case (
    [ '^[\P{K}]',   $keycap,  'no' ],
    [ '^\P{K}',     $keycap,  'no' ],
    [ '^[^\P{K}]',  $keycap,  '0,1' ],
    [ '^[^\P{K}]$', '#',      'no' ],
    [ '^(?[ [^\P{K}] ])', $keycap, '0,1' ],
) {
    my ($pattern, $subject, $want) = @$case;
    $pattern =~ s/K/na=KEYCAP NUMBER SIGN/;
    my $got = $subject =~ /$pattern/iiu ? "$-[0],$+[0]" : 'no';
    push @failed, "$pattern gives $got" if $got ne $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "\\P{} of a sequence under /ii");
}

# In a (*fold_classes:...) a (?[ ]) that is an operand of another has to have
# the same folding rules. Outside of one it can have its own.
{
    local $ENV{PERL_NUREX} = 1;

    my $run = <<'PROG';
my @failed;
for my $case (@cases) {
    my ($outer, $operand, $want) = @$case;
    my $got = eval { "ss" =~ /(?^$outer:^(*fc:(?[ $operand ]))$)/ ? 1 : 0 };
    if (! defined $got) {
        $got = $@ =~ /^Nested \(\?\[\.\.\.\]\) with other folding rules is not allowed in \(\*fold_classes:\.\.\.\)/
             ? 'refused' : $@;
    }
    push @failed, "$operand in $outer gives $got" if $got ne $want;

    # No group of that kind
    push @failed, "$operand in $outer alone"
        if ! eval { "\xDF" =~ /(?^$outer:^(?[ $operand ])$)/ };
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG

    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
# The modifiers of the outer set, the operand, and whether "ss" matches
my @cases = (
    [ 'iiu',  '(?^iiu:(?[ [\xDF] ]))',               1 ],
    [ 'iiu',  '(?^ii:(?[ [\xDF] ]))',                1 ],
    [ 'iiu',  '(?^iia:(?[ [\xDF] ]))',               1 ],
    [ 'iia',  '(?^iiu:(?[ [\xDF] ]))',               1 ],
    [ 'iiu',  '(?x:(?[ [\xDF] ]))',                  1 ],
    [ 'iiaa', '(?^iiaa:(?[ [\xDF] ]))',              0 ],
    [ 'iu',   '(?^i:(?[ [\xDF] ]))',                 0 ],
    [ 'u',    '(?^:(?[ [\xDF] ]))',                  0 ],

    # Nothing folds, so there is no table of folds
    [ 'u',    '(?^aa:(?[ [\xDF] ]))',                0 ],

    # Only the modifiers in force at the operand count
    [ 'iiu',  '(?^i:(?^iiu:(?[ [\xDF] ])))',         1 ],

    # A qr// brings its modifiers along
    [ 'iiu',  qr/(?[ [\xDF] ])/ii,                   1 ],
    [ 'iiu',  qr/(?[ [\xDF] ])/iiu,                  1 ],
    [ 'iiu',  qr/(?[ [\xDF] ])/iia,                  1 ],
);
PROG
                  "a (?[ ]) in another in (*fold_classes:...)");

    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
my @cases = map { [ @$_, 'refused' ] } (
    [ 'iiu',  '(?^i:(?[ [\xDF] ]))'                    ],
    [ 'iiu',  '(?i:(?[ [\xDF] ]))'                     ],
    [ 'iiu',  '(?^:(?[ [\xDF] ]))'                     ],
    [ 'iiu',  '(?^iiaa:(?[ [\xDF] ]))'                 ],
    [ 'iiaa', '(?^iiu:(?[ [\xDF] ]))'                  ],
    [ 'iu',   '(?^ii:(?[ [\xDF] ]))'                   ],
    [ 'u',    '(?^ii:(?[ [\xDF] ]))'                   ],
    [ 'iiu',  '[a] + (?^i:(?[ [\xDF] ]))'              ],
    [ 'iiu',  '(?^iiu:(?[ (?^i:(?[ [\xDF] ])) ]))'     ],
    [ 'iiu',  '(?^iiu:(?^i:(?[ [\xDF] ])))'            ],

    [ 'iiu',  qr/(?[ [\xDF] ])/i                       ],
    [ 'iiu',  qr/(?[ [\xDF] ])/iiaa                    ],
    [ 'iiu',  qr/(?[ [\xDF] ])/                        ],
);
PROG
                  "other folding rules in (*fold_classes:...)");
}

# '~' in a (?[ ]) gives all words that its operand does not have. In a
# (*fold_classes:...) that includes those of several letters, which '!' leaves
# out.
{
    local $ENV{PERL_NUREX} = 1;

    my $run = <<'PROG';
my @failed;
for my $case (@cases) {
    my ($set, $subject, $want, $flags) = @$case;
    $flags //= 'iiu';

    # Q is a sequence, and R is the one that a sharp s folds to
    my $pattern = $set =~ s/Q/\\N{U+61.62}/gr =~ s/R/\\N{U+73.73}/gr;
    my $got = eval {
        # Keep simple /i in force for the rows that reset the outer /ii.
        $subject =~ /(?^$flags:^(*fc:(?[ $pattern ]))$)/ii ? "$-[0],$+[0]" : 'no';
    };
    if (! defined $got) {
        $got = $@ =~ /^'~' leaves infinitely many members in \(\?\[\.\.\.\]\) in regex; marked by <-- HERE/
             ? 'infinite'
             : $@;
    }
    push @failed, "$set gives $got" if $got ne $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG

    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
# The set, a subject, and the offsets of the match
my @cases = (
    [ '[\xDF] & ~[a]',                    "ss",      '0,2' ],
    [ '[\xDF] & ~[a]',                    "SS",      '0,2' ],
    [ '[\xDF] & ~[a]',                    "\xDF",    '0,1' ],
    [ '[\xDF] & ![a]',                    "ss",      'no' ],
    [ '[b] & ~[a]',                       "B",       '0,1' ],
    [ '[ab] & ~[a]',                      "a",       'no' ],
    [ '[\xDF] & ~R',                      "ss",      'no' ],
    [ '[\xDFQ] & ~R',                     "ab",      '0,2' ],
    [ '[\xDFQ] & ~R',                     "\xDF",    'no' ],
    [ '[\xDE-\xE0] & ~[a]',               "ss",      '0,2' ],

    # Two complements
    [ '~~[\xDF]',                         "ss",      '0,2' ],
    [ '!![\xDF]',                         "ss",      'no' ],
    [ '!~[\xDF]',                         "ss",      'no' ],
    [ '!~[b]',                            "b",       '0,1' ],
    [ '~~~~[\xDF]',                       "ss",      '0,2' ],
    [ '~![\xDF] & [\xDF]',                "ss",      '0,2' ],

    # Each operator, with a complement on the left, on the right and on both
    # sides
    [ '~(~[\xDF] + [a])',                 "ss",      '0,2' ],
    [ '~([a] | ~[\xDF])',                 "ss",      '0,2' ],
    [ '~(~[\xDF] + R)',                   "ss",      'no' ],
    [ '~(~[a\xDF] + ~[b\xDF])',           "ss",      '0,2' ],
    [ '~(~[a\xDF] + ~[b\xDF])',           "a",       'no' ],
    [ '~[a] & [\xDF]',                    "ss",      '0,2' ],
    [ '~(~[a] & ~[\xDF])',                "a",       '0,1' ],
    [ '~(~[a] & ~[\xDF])',                "ss",      '0,2' ],
    [ '[\xDF] - ~[a\xDF]',                "ss",      '0,2' ],
    [ '[\xDF] - ~[a]',                    "ss",      'no' ],
    [ '~(~[a] - [\xDF])',                 "ss",      '0,2' ],
    [ '~[a] - ~[\xDF]',                   "ss",      '0,2' ],
    [ '~[a] - ~[\xDF]',                   "a",       'no' ],
    [ '~[\xDF] ^ ~[a]',                   "ss",      '0,2' ],
    [ '~[\xDF] ^ ~[a]',                   "a",       '0,1' ],
    [ '~(~[\xDF] ^ [a])',                 "ss",      '0,2' ],
    [ '~([\xDF] ^ ~[a])',                 "a",       '0,1' ],

    # It binds as '!' does
    [ '~[a] & [\xDF] + [a]',              "a",       '0,1' ],
    [ '~([a] & [\xDF]) & [a]',            "a",       '0,1' ],
    [ '~([a] + ([q] - [q])) & [\xDF]',    "ss",      '0,2' ],

    # A set in the set
    [ '[\xDF] & (?^iiu:(?[ ~[a] ]))',     "ss",      '0,2' ],
    [ '[\xDF] & (?^iiu:(?[ ~[\xDF] ]))',  "ss",      'no' ],
    [ '~(?^iiu:(?[ ~[\xDF] ]))',          "ss",      '0,2' ],
    [ '~(?^iiu:(?[ [a] ])) & Q',          "ab",      '0,2' ],

    # Without a fold of several letters there are none to have
    [ '[b] & ~[a]',                       "B",       '0,1', 'iu' ],
    [ '[b] & ~[a]',                       "b",       '0,1', 'u' ],
    [ '[\xDF] & ~[a]',                    "\xDF",    '0,1', 'iu' ],
    [ '[\xDF] & ~[a]',                    "ss",      'no',  'iu' ],
    [ 'Q & ~[a]',                         "ab",      '0,2', 'iu' ],
    [ 'Q & ~[a]',                         "ab",      '0,2', 'u' ],

    # A character in a class
    [ '[~]',                              "~",       '0,1' ],
);
PROG
                  "full complements in (*fold_classes:...)");

    fresh_perl_is(<<'PROG' . $run, "ok\n", {},
my @cases = (
    ( map { [ $_, "ss", 'infinite' ] }
        '~[a]',
        '~![\xDF]',
        '~~~[\xDF]',
        '~[a] + [\xDF]',
        '[\xDF] + ~[a]',
        '~[a] & ~[\xDF]',
        '~[a] - [\xDF]',
        '~[a] ^ [\xDF]',
        'Q + ~Q',
        'Q | ~Q',
        '~([a] + (Q - Q))',
        '~\p{Any}',
        '(?^iiu:(?[ ~[a] ]))' ),
    [ '~[a]',               "b",    'infinite', 'iu' ],
    [ '~[a]',               "b",    'infinite', 'u' ],
    [ 'Q + ~Q',             "ab",   'infinite', 'iu' ],
    [ 'Q + ~Q',             "ab",   'infinite', 'u' ],
);
PROG
                  "full complements that are refused in (*fold_classes:...)");

    # Outside of the group a sharp s is one character
    fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;
for my $case (
    [ '[\xDF] & ~[a]',      "\xDF", 1 ],
    [ '[\xDF] & ~[a]',      "ss",   0 ],
    [ '~~[\xDF]',           "\xDF", 1 ],
    [ '~~[\xDF]',           "ss",   0 ],
) {
    my ($set, $subject, $want) = @$case;
    my $got = $subject =~ /^(?[ $set ])$/iiu ? 1 : 0;
    push @failed, "$set with $subject" if $got != $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "full complements in a (?[ ]) by itself");
}

# A (*fold_break) stops the folds that go over it, and no others.
{
    local $ENV{PERL_NUREX} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "a fold break among pending folds");
my @failed;

for my $case (
    [ 's(*fold_break)s',           "\xDF",     'no' ],
    [ 's(*fold_break)s',           "sS",       '0,2' ],
    [ '(?:s(*fold_break)|x)s',     "\xDF",     'no' ],
    [ '(?:s(*fold_break)){2}',     "\xDF",     'no' ],
    [ '(?:s(*fold_break)?)s',      "\xDF",     '0,1' ],

    # Elsewhere in the pattern a possessive repeat keeps what it took
    [ 'a(*fold_break)[sa]++t',     "as\x{FB06}", '0,3' ],
    [ 'a(*fold_break)[sa]++s',     "as\xDF",   'no' ],
) {
    my ($pattern, $subject, $want) = @$case;
    my $got = $subject =~ /$pattern/iiu ? "$-[0],$+[0]" : 'no';
    push @failed, "$pattern gives $got" if $got ne $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

# The start and the end of a lookaround are breaks for a fold, even if there
# is nothing in it.
{
    use re 'nurex';
    my %subject = (ff => "\x{FB00}", ffi => "\x{FB03}", plain => 'ff');

    my @cases = (
        # The lookaround itself
        [ 'f(?=)f',                     'ff',    undef ],
        [ 'f(?<=)f',                    'ff',    undef ],
        [ 'f(*pla:)[f]',                'ff',    undef ],
        [ 'ff(?=)i',                    'ffi',   undef ],
        [ '(*fc:.)(?<=)f',              'ff',    undef ],

        # What is in it is nothing too
        [ 'f(?=(?:))f',                 'ff',    undef ],
        [ 'f(?<=(?:))[f]',              'ff',    undef ],
        [ 'f(?=|)f',                    'ff',    undef ],
        [ 'f(?=(?=))f',                 'ff',    undef ],
        [ 'f(?=(?=)|)f',                'ff',    undef ],
        [ 'f(?=(*EMPTY))f',             'ff',    undef ],

        # In a group, a repeat or a call
        [ 'f(?:(?=))f',                 'ff',    undef ],
        [ 'f(?>(?=))f',                 'ff',    undef ],
        [ 'f(?:(?=)|x)f',               'ff',    undef ],
        [ 'f(?:(?=)|(?<=))f',           'ff',    undef ],
        [ 'f(?:(?:(?=)(?<=)))f',        'ff',    undef ],
        [ '(?:f(?=)){2}',               'ff',    undef ],
        [ '(?:(?=)f)+',                 'ff',    undef ],
        [ '(?<=f(?=)f)$',               'ff',    undef ],
        [ 'f(?=)(*PRUNE)f',             'ff',    undef ],
        [ 'f(?1)(?(DEFINE)((?=)f))',    'ff',    undef ],
        [ '(?^:(?:(?=)(?ii:f)){2})',    'ff',    undef ],

        # Letters under different modifiers
        [ 'f(?-i:(?=))f',               'ff',    undef ],

        # Another arm is a way around it
        [ 'f(?:(?=)|)f',                'ff',    '0,1' ],
        [ 'f(?:|(?=))f',                'ff',    '0,1' ],
        [ 'f(?:(?:(?=)|)|)f',           'ff',    '0,1' ],
        [ 'f(?>(?=)|)f',                'ff',    '0,1' ],
        [ 'f(?|(?=)|)f',                'ff',    '0,1' ],
        [ 'f(?:x|(?=)|)f',              'ff',    '0,1' ],

        # Nothing is there
        [ 'f(?=){0}f',                  'ff',    '0,1' ],
        [ 'f(?:(?=)){0}f',              'ff',    '0,1' ],
        [ 'f(?=)?f',                    'ff',    '0,1' ],
        [ 'f(?:)f',                     'ff',    '0,1' ],
        [ 'f(*EMPTY)f',                 'ff',    '0,1' ],

        # No fold goes over it
        [ '(?=)ff(?<=)',                'ff',    '0,1' ],
        [ 'f(?=)f',                     'plain', '0,2' ],
        [ 'f(?:(?=)|x)f',               'plain', '0,2' ],
        [ 'f(?=)f',                     'ffi',   undef ],
        [ '(?iiaa)f(?=)f',              'ff',    undef ],

        # There is something in the lookaround
        [ 'f(?=f|)f',                   'ff',    undef ],
        [ 'f(?!x)f',                    'ff',    undef ],
        [ 'f(?=\N{PERL_EMPTY_STRING})f', 'ff',   undef ],
        [ 'f(?!)f',                     'plain', undef ],
    );
    for my $case (@cases) {
        no warnings 'regexp';    # A quantifier on nothing
        my ($pattern, $name, $want) = @$case;
        my $got = $subject{$name} =~ /$pattern/ii ? "$-[0],$+[0]" : undef;
        is($got, $want, "/$pattern/ii on $name");
    }

    # The text from re::optimize() has to match the same.
    for my $pattern ('f(?=)f', 'f(?:(?=)|x)f', 'f(?>(?<=))[f]') {
        my $text = re::optimize("(?ii)$pattern");
        unlike($subject{ff}, qr/$text/, "$pattern as $text");
    }

    # It is still dropped if no fold can go over it.
    for my $case ([ '1(?=)2',                    '12' ],
                  [ '1(?=(?:))(?<=)2',           '12' ],
                  [ '1(?:(?=)|)2(?:(?=)|(?:))3', '123' ])
    {
        my ($pattern, $text) = @$case;
        for my $flags ('', 'ii') {
            is(re::optimization(qr/(?$flags)$pattern/)->{anchored}, $text,
               "/$pattern/$flags needs one text");
        }
    }
}

# An empty lookaround that cannot be left out is a break as well: one that is
# a condition, that has a quantifier, or that comes after a verb. The other
# arm needs the matcher that lets folds go over the edges of nodes.
{
    use re 'nurex';
    my $ff = "\x{FB00}";
    my $sharp_s = "\xDF";
    utf8::upgrade($sharp_s);

    for my $case (
        [ 'f(?(?=)f|x)',                undef ],
        [ 'f(?(?<=)f|x)',               undef ],
        [ 'f(?(?=(?:))f)',              undef ],
        [ 'f(?(?=)|x)f',                undef ],
        [ 's[s]|f(?=){2}f',             undef ],
        [ 's[s]|f(?=)+f',               undef ],
        [ 's[s]|f(?=(?=)){1}f',         undef ],
        [ 's[s]|f(?=)++f',              undef ],
        [ 's[s]|f(*PRUNE)(?=)f',        undef ],
        [ 'f(?1)(?(DEFINE)((?=)+f))',   undef ],

        # The fold can go around these
        [ 's[s]|f(?=)?f',               '0,1' ],
        [ 's[s]|f(?=)*f',               '0,1' ],
        [ 's[s]|f(?=){0}f',             '0,1' ],

        # There is no fold at these
        [ '(?(?=)f|x)f',                '0,1' ],
        [ 'ff(?(?=)|x)',                '0,1' ],

        # This one always fails
        [ 'f(?(?!)x|f)',                undef ],
        [ '(?(?!)x|f)f',                '0,1' ],
    ) {
        no warnings 'regexp';    # A quantifier on nothing
        my ($pattern, $want) = @$case;
        my $got = $ff =~ /$pattern/ii ? "$-[0],$+[0]" : undef;
        is($got, $want, "/$pattern/ii on U+FB00");
    }

    # A condition that holds is not taken for the one of an earlier group.
    is('xf' =~ /(?(?!x)|x)(?(?=)f|y)/ii ? "$-[0],$+[0]" : undef, '0,2',
       'an empty condition after one that failed');
    is("x$sharp_s" =~ /(?(?!x)|x)(?(?=)s|y)s/ii ? "$-[0],$+[0]" : undef, '0,2',
       '... with a fold after it');
}

# Everything that needs or keeps a position stands between two characters.
# What only chooses or calls a part of the pattern does not.
{
    local $ENV{PERL_NUREX} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "groups, tests and calls around a fold under /ii");
my @failed;

# Pattern, subject, and the offsets of the match
for my $case (
    # Conditional groups
    [ '^(a)?(?(1)[sa]|t)++s$',    "as\xDF",     'no' ],
    [ '^(a)?(?(1)s|t)s$',         "a\xDF",      '0,2' ],
    [ '^(a)?(?(1)s|t)t$',         "a\x{FB06}",  '0,2' ],
    [ '^s(?(?=s)s|t)$',           "\xDF",       'no' ],
    [ '^(?(?=[st]s)[st]s|x)$',    "\xDF",       '0,1' ],

    # Branch reset
    [ '^(?|s|t)++s$',             "s\xDF",      'no' ],
    [ '^(?|s|t)t$',               "\x{FB06}",   '0,1' ],

    # Lookbehinds, whose widths are in characters
    [ '(?<=[st]{2})x',           "\xDFx",      '1,2' ],
    [ '(?<=a[a-z]{1,4})x',       "a\xDFx",     '2,3' ],
    [ '(?<![st]s)x',             "\xDFx",      'no' ],
    [ '(?<=[sa]{1,3}+)t',        "s\x{FB06}",  'no' ],

    # Backreferences and code
    [ '^(s)\1$',                  "\xDF",       'no' ],
    [ '^(ss)\1$',                 "\xDFsS",     '0,3' ],
    [ '^(a)\1[sa]++s$',           "aas\xDF",    'no' ],
    [ '^s(?{ 1 })s$',             "\xDF",       'no' ],
    [ '^(?{ 1 })[st]s$',          "\xDF",       '0,1' ],

    # Calls
    [ '^s(?1)$(?(DEFINE)(s))',    "\xDF",       '0,1' ],
    [ '^(s){0}(?1)s$',            "\xDF",       '0,1' ],
    [ '^(s){0}(?1)(?1)$',         "\xDF",       '0,1' ],
    [ '^(?1)$(?(DEFINE)(s(?1)|s))', "\xDF\xDF", '0,2' ],
    [ '^(?1)$(?(DEFINE)([st]{2}))', "\x{FB06}", '0,1' ],
    [ 's(?R)?t',                  "s\x{FB06}t", '0,3' ],

    # A group that is called keeps its own edges where it is written
    [ '^(s)(?1)$',                "\xDF",       'no' ],
    [ '^(s)(?1)$',                "sS",         '0,2' ],
    [ '^(s)(?1)s$',               "s\xDF",      '0,2' ],
) {
    my ($pattern, $subject, $want) = @$case;
    use re 'eval';
    my $got = $subject =~ /$pattern/iiu ? "$-[0],$+[0]" : 'no';
    push @failed, "$pattern gives $got" if $got ne $want;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG

    fresh_perl_is(<<'PROG', "yes\n", {}, "a plain caller honors /ii on a returned regex");
our $inner = qr/[st]s/iiu;
print "\xDF" =~ /^(??{ $inner })$/ ? "yes\n" : "no\n";
PROG

    fresh_perl_is(<<'PROG', "no yes\n", {}, "an /ii caller honors /i on a returned regex");
our $inner = qr/(?:s|t){2}/iu;
my $outer = qr/^s+(??{ $inner })$/iiu;
print join(' ', map { $_ =~ $outer ? 'yes' : 'no' } "\xDF\xDF", "\xDFss"), "\n";
PROG

    fresh_perl_is(<<'PROG', "ok\n", {}, "pending folds in a returned pattern");
my @failed;

for my $case (
    [ qr/[st]s/iiu,          "\xDF",         1 ],
    [ qr/(?:s|t){2}/iiu,     "\x{FB06}",     1 ],
    [ qr/[sa]++t/iiu,        "s\x{FB06}",    1 ],
    [ qr/[sa]++s/iiu,        "s\xDF",        0 ],
    [ qr/s/iiu,              "\xDF",         0 ],
) {
    our ($inner, $subject, $want) = @$case;
    push @failed, "$inner" if ($subject =~ /^(??{ $inner })$/    ? 1 : 0) != $want;
    push @failed, "$inner in /ii"
                           if ("a$subject" =~ /^a(??{ $inner })$/iiu ? 1 : 0) != $want;
}

# No fold goes over the edge of a returned pattern
our $s = qr/s/ii;
our @runs;
push @failed, "entry edge" if "\xDF" =~ /s(??{ push @runs, pos(); $s })/iiu || @runs;
push @failed, "return edge" if "\xDF" =~ /(??{ push @runs, pos(); $s })s/iiu;
push @failed, "block positions: @runs" unless "@runs" eq '0 1';
@runs = ();
push @failed, "string entry edge"
    if "\xDF" =~ /s(??{ push @runs, pos(); 's' })/iiu || @runs;
push @failed, "returned string inherits /ii" unless "\xDF" =~ /^(??{ 'ss' })$/iiu;
push @failed, "ordinary caller" unless "ss" =~ /^s(??{ $s })$/;

# The first alternative consumes b. The caller must be able to backtrack
# into the returned pattern and try its other alternative.
our $choice = qr/(?:s+b|s+)/iiu;
push @failed, "backtrack into returned pattern"
    unless "\xDFb" =~ /^(??{ $choice })(b)$/ && $1 eq 'b';
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

{
    local $ENV{PERL_NUREX} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "pending folds respect scoped modifiers");
my $sharp_s = "\xDF";
my $utf8_sharp_s = $sharp_s;
utf8::upgrade($utf8_sharp_s);
my @failed;
for my $case (
    [ qr/\A(?ii:s)(?i:s)\z/,          0, 0 ],
    [ qr/\A(?i:s)(?ii:s)\z/,          0, 0 ],
    [ qr/\A(?iiu:s)(?iu:x|)(?iiu:s)\z/, 1, 1 ],
    [ qr/\A(?iiu:s)(?iu:s)(?iiu:s?)\z/, 0, 0 ],
    [ qr/\A(?iiu:s)(?iid:s|t)\z/,      0, 1 ],
    [ qr/\A(?iid:s|t)(?iiu:s)\z/,      0, 1 ],
) {
    my ($re, $byte, $utf8) = @$case;
    push @failed, $re if ($sharp_s =~ $re ? 1 : 0) != $byte
                      || ($utf8_sharp_s =~ $re ? 1 : 0) != $utf8;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

{
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "atomic groups work on the folded text");
my @failed;
for my $case (
    [ '^s(?>s+)$',          "\xDF",       1 ],
    [ '^(?>s)s$',           "\xDF",       1 ],
    [ '^s\d*+s$',           "\xDF",       1 ],
    [ '^(?>s|ss)s$',        "\xDF",       1 ],
    [ '^(?>s|ss)s$',        "\xDFs",      0 ],
    [ '^(?>s|ss)$',         "\xDF",       0 ],
    [ '^f++(?:fi|zz)$',     "f\x{FB01}",  0 ],
    [ '^(?>f+)(?:fi|zz)$',  "f\x{FB01}",  0 ],
    [ '(?>s(?>s+)|.x)$',    "\xDFx",      0, 1 ],
    [ '^(s)s$',             "\xDF",       0 ],
    [ '^s(?=s)s$',          "\xDF",       0 ],
) {
    my ($pattern, $subject, $want, $simple) = @$case;
    utf8::upgrade($subject);
    push @failed, $pattern if ($subject =~ /$pattern/iiu ? 1 : 0) != $want;
    push @failed, "$pattern /i"
        if ($subject =~ /$pattern/iu ? 1 : 0) != ($simple // 0);
}
push @failed, '^(?>s|.)$' if "\xDF" =~ /^(?>s|.)$/iiu;
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

# Atomic groups and possessive repeats can commit inside a fold.
{
    local $ENV{PERL_NUREX} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "atomic and possessive commits inside a fold");
my $st = "s\x{FB06}";
my $fi = "f\x{FB01}";
my $sharp_s = "\xDF";
my @failed;

# If the group edge broke the fold, these first two patterns would match
# the initial "s" and "f", respectively.
for my $case (
    [ qr/s++/iiu,          $st ],
    [ qr/f++/iiu,          $fi ],
    [ qr/^(?>s|ss)$/iiu,   $sharp_s ],
    [ qr/(?>of|off)ice/iiu, "o\x{FB00}ice" ],
    [ qr/(?>s|st)op/iiu,    "\x{FB06}op" ],
) {
    my ($re, $subject) = @$case;
    push @failed, $re if $subject =~ $re;
}

push @failed, 's+ must match just the initial s'
    unless $st =~ /s+/iiu && $-[0] == 0 && $+[0] == 1;
push @failed, 'the ordinary group can match sharp s'
    unless $sharp_s =~ /^(?:s|ss)$/iiu && $-[0] == 0 && $+[0] == 1;
print @failed ? "failed: @failed\n" : "ok\n";
PROG
}

# (*ACCEPT) can end an atomic group or a call inside a fold, as the end of
# either can. Whatever else it ends needs a whole character there.
{
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = 1;

    fresh_perl_is(<<'PROG', "ok\n", {}, "(*ACCEPT) inside a fold");
my ($sharp_s, $capital, $st) = ("\xDF", "\x{1E9E}", "\x{FB06}");
my @failed;

for my $case (
    # The group ends inside the fold, and the rest takes the other half
    [ '(?>s(*ACCEPT))s',            $sharp_s,      '0-1' ],
    [ '(?>s(*ACCEPT))s',            $capital,      '0-1' ],
    [ '(?>s(*ACCEPT))s',            'ss',          '0-2' ],
    [ '(?>s(*ACCEPT))s',            "s\x{17F}",    '0-2' ],
    [ '^(?>s(*ACCEPT)x)s$',         $sharp_s,      '0-1' ],
    [ '^(?>s(*ACCEPT)x)s$',         $capital,      '0-1' ],
    [ '^(?>s(*ACCEPT)x)s$',         "s\x{17F}",    '0-2' ],
    [ '^(?>s(*ACCEPT)x)t$',         $st,           '0-1' ],
    [ '^(?>s(*ACCEPT)x)t$',         'st',          '0-2' ],
    [ '^s(?>(*ACCEPT)x)s$',         $sharp_s,      '0-1' ],
    [ '^s(?>s(*ACCEPT)x)$',         $sharp_s,      '0-1' ],

    # It is atomic, so its other branch is not tried after that
    [ '(?>s(*ACCEPT)|ss)',          $sharp_s,      '-' ],
    [ '(?>s(*ACCEPT)|ss)',          $capital,      '-' ],
    [ '(?>s(*ACCEPT)|ss)',          'ss',          '0-1' ],
    [ '(?>s(*ACCEPT)|st)',          $st,           '-' ],
    [ '^(?>s(*ACCEPT)|ss)s$',       $sharp_s,      '0-1' ],
    [ '^(?>s(*ACCEPT)|ss)s$',       "${sharp_s}s", '-' ],

    # A possessive repeat is an atomic group too
    [ '^(?:s(*ACCEPT)x)++s$',       $sharp_s,      '0-1' ],
    [ '^(?:t|s(*ACCEPT)x)++s$',     "t$sharp_s",   '0-2' ],

    # In a group or a conditional group inside the atomic group
    [ '^(?>(?:s(*ACCEPT)x|t)x)s$',  $sharp_s,      '0-1' ],
    [ '^(?>s(?(1)x|(*ACCEPT)x))s$|(z)', $sharp_s,  '0-1 u' ],

    # Each time round the group takes one half
    [ '^(?>s(*ACCEPT)x){2}$',       $sharp_s,      '0-1' ],
    [ '^(?>s(*ACCEPT)x){2}$',       'ss',          '0-2' ],
    [ '^(?>s(*ACCEPT)x){2}$',       "s$sharp_s",   '-' ],
    [ '^(?>s(*ACCEPT)x){3}$',       "s$sharp_s",   '0-2' ],

    # Only the innermost of these groups ends
    [ '^(?>(?>s(*ACCEPT)x)s)$',     $sharp_s,      '0-1' ],
    [ '^(?>(?>s(*ACCEPT)x)t|ss)$',  $sharp_s,      '0-1' ],

    # The match ends at a character
    [ 's(*ACCEPT)',                 $sharp_s,      '-' ],
    [ 's(*ACCEPT)',                 'ss',          '0-1' ],
    [ 's(*ACCEPT)|ss',              $sharp_s,      '0-1' ],
    [ '^(?>s)s(*ACCEPT)x',          $sharp_s,      '0-1' ],

    # A capture closes at one
    [ '^(?>(s(*ACCEPT)x))s$',       $sharp_s,      '-' ],
    [ '^(?>(s(*ACCEPT)x))s$',       'ss',          '0-2 0-1' ],
    [ '^(?>(s(*ACCEPT)x)|s)s$',     $sharp_s,      '0-1 u' ],
    [ '^(?>(?:(s(*ACCEPT)x)))s$',   $sharp_s,      '-' ],

    # A capture around the atomic group stays open, and one that has
    # already closed is no hindrance
    [ '^((?>s(*ACCEPT)x)s)$',       $sharp_s,      '0-1 0-1' ],
    [ '^(?>(s)s(*ACCEPT)x)s$',      "s$sharp_s",   '0-2 0-1' ],

    # A lookaround ends at one
    [ '^(?=s(*ACCEPT))ss$',         $sharp_s,      '-' ],
    [ '^(?=s(*ACCEPT))ss$',         'ss',          '0-2' ],
    [ '^(?!s(*ACCEPT))ss$',         $sharp_s,      '0-1' ],
    [ '^(?>(?=s(*ACCEPT))s)s$',     $sharp_s,      '-' ],
    [ '^(?=(?>s(*ACCEPT)x)s)ss$',   $sharp_s,      '0-1' ],

    # A subpattern call can end inside a fold, whichever way it ends. The
    # called group is no capture then.
    [ '(?(DEFINE)(s))(?1)(?1)',     $sharp_s,      '0-1 u' ],
    [ '(?(DEFINE)(s))(?1)',         $sharp_s,      '-' ],
    [ '^(?1)s$|z(s)',               $sharp_s,      '0-1 u' ],
    [ '^(?1)s$|z(s(*ACCEPT)x)',     $sharp_s,      '0-1 u' ],
    [ '^(?1)s$|z(s(*ACCEPT)x)',     $capital,      '0-1 u' ],
    [ '^(?1)s$|z(s(*ACCEPT)x)',     'ss',          '0-2 u' ],
    [ '^(?1)t$|z(s(*ACCEPT)x)',     $st,           '0-1 u' ],
    [ '^(?1)s$|z([st](*ACCEPT)x)',  $sharp_s,      '0-1 u' ],
    [ '^(?1){2}$|z(s(*ACCEPT)x)',   $sharp_s,      '0-1 u' ],
    [ '^(?1)$|z(s(*ACCEPT)x)',      $sharp_s,      '-' ],
    [ '(?(DEFINE)(s(*ACCEPT)))(?1)s', $sharp_s,    '0-1 u' ],

    # Unlike an atomic group, the call can be tried again
    [ '^(?1)$|z(s(*ACCEPT)x|ss)',   $sharp_s,      '0-1 u' ],
    [ '^(?>(?1))$|z(s(*ACCEPT)x|ss)', $sharp_s,    '-' ],
    [ '^(?>(?1))s$|z(s(*ACCEPT)x)', $sharp_s,      '0-1 u' ],
    [ '^(?1)$|z((?>s(*ACCEPT)x)s)', $sharp_s,      '0-1 u' ],

    # Another capture in the called group closes at a character
    [ '^(?1)s$|z((s)(*ACCEPT)x)',   $sharp_s,      '-' ],
    [ '^(?1)s$|z((s(*ACCEPT)x))',   $sharp_s,      '-' ],
    [ '^(?1)s$|z((s(*ACCEPT)x))',   'ss',          '0-2 u u' ],
    [ '^(?2)s$|z((s(*ACCEPT)x))',   $sharp_s,      '0-1 u u' ],

    # A call of the whole pattern
    [ 's(?R)|(*ACCEPT)',            "$sharp_s${capital}t", '0-2' ],
    [ 's(?:(?R)|(*ACCEPT)x)s',      $sharp_s,      '-' ],
    [ '^x(?R)?s$|s(*ACCEPT)x',      "x$sharp_s",   '0-2' ],
    [ '^x(?R)?s$|(s(*ACCEPT)x)',    "x$sharp_s",   '-' ],

    # In a lookahead, which itself ends at a character
    [ '^(?=(?1)s)ss$|z(s(*ACCEPT)x)', $sharp_s,    '0-1 u' ],
    [ '^(?=(?1))ss$|z(s(*ACCEPT)x)',  $sharp_s,    '-' ],
    [ '^(?1)s$|z((?=s(*ACCEPT)x)s)',  $sharp_s,    '-' ],

    # A script run is checked at one
    [ '^(?>(*sr:s(*ACCEPT)x))s$',   $sharp_s,      '-' ],
    [ '^(?>(*sr:s(*ACCEPT)x))s$',   'ss',          '0-2' ],
    [ '^(*sr:(?>s(*ACCEPT)x)s)$',   $sharp_s,      '0-1' ],

    # A class can take either half
    [ '^(?>s(*ACCEPT)x)[st]$',      $sharp_s,      '0-1' ],
    [ '^(?>[st](*ACCEPT)x)s$',      $sharp_s,      '0-1' ],

    # Without a fold
    [ '(?>a(*ACCEPT)x)b',           'ab',          '0-2' ],
) {
    my ($pattern, $subject, $want) = @$case;
    utf8::upgrade($subject);
    my $got = '-';
    if ($subject =~ /$pattern/ii) {
        $got = join ' ', map { defined $-[$_] ? "$-[$_]-$+[$_]" : 'u' } 0 .. $#-;
        $got .= ' u' x ($#+ - $#-);
    }
    push @failed, sprintf "%s on %vX: %s, not %s\n", $pattern, $subject, $got, $want
        if $got ne $want;
}

# The name counts if the group ends there
our ($REGMARK, $REGERROR);
utf8::upgrade($sharp_s);
push @failed, "no mark\n"
    unless $sharp_s =~ /^(?>s(*ACCEPT:half)x)s$/ii && $REGMARK eq 'half';
push @failed, "a mark from a failed match\n"
    if $sharp_s =~ /^(?=s(*ACCEPT:half))ss$/ii || $REGMARK;

# The position after the match is a whole character
my $text = "$sharp_s${sharp_s}s$sharp_s";
my @at;
push @at, "$-[0]-" . pos $text while $text =~ /(?>s(*ACCEPT)x)s/gii;
push @failed, "//g: @at\n" if "@at" ne "0-1 1-2 3-4";

print @failed ? @failed : "ok\n";
PROG
}

# (*asr:...) is a script run around an atomic group. The group keeps to its
# choice inside a fold, and then the run cannot end there.
{
    use re 'nurex';
    my %subject = (sharp_s => "\xDF", ss => 'ss', ffi => "\x{FB03}");
    utf8::upgrade($_) for values %subject;

    for my $case (
        [ '^(*asr:s?)ss',               'sharp_s', undef ],
        [ '^(*asr:s|)ss',               'sharp_s', undef ],
        [ '^(*asr:s|)',                 'sharp_s', undef ],
        [ '^(*asr:[s]?)ss',             'sharp_s', undef ],
        [ '^(*asr:s?)++ss',             'sharp_s', undef ],
        [ '^(?1)ss(?(DEFINE)((*asr:s?)))', 'sharp_s', undef ],
        [ '(?<=^(*asr:s?)ss)$',         'sharp_s', undef ],
        [ '^(*asr:f?)fi',               'ffi',     undef ],

        # An ACCEPT ends the group, and not the run
        [ '^(*asr:s(*ACCEPT)|)ss',      'sharp_s', undef ],
        [ '^(*asr:(?:s(*ACCEPT))?)ss',  'sharp_s', undef ],

        # These have another way to match
        [ '^(*asr:s?)?ss',              'sharp_s', '0,1' ],
        [ '^(*asr:s??)ss',              'sharp_s', '0,1' ],
        [ '^(*asr:s?s)',                'sharp_s', '0,1' ],
        [ '^(*sr:s?)ss',                'sharp_s', '0,1' ],

        # A capture has to end at a character, so the group does not get to
        # keep to it
        [ '^(*asr:(?:(s))?)ss',         'sharp_s', '0,1' ],

        [ '^(*asr:s?)s',                'ss',      '0,2' ],
        [ '^(*asr:s?)ss',               'ss',      undef ],
    ) {
        my ($pattern, $name, $want) = @$case;
        my $subject = $subject{$name};
        my $plain = $pattern =~ s/\(\*asr:((?:[^()]|(\((?:[^()]|(?2))*\)))*)\)/(*sr:(?>$1))/r;
        for my $spelling ($pattern, $plain eq $pattern ? () : $plain) {
            my $got = $subject =~ /$spelling/ii ? "$-[0],$+[0]" : undef;
            is($got, $want, "/$spelling/ii on $name");
        }
    }
}

# (*fold_classes:...) needs to know the folds of its classes when the pattern
# is compiled. What it refuses does not depend on /i or on PERL_FOLD_II.
for my $fold_ii (0, 1) {
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = $fold_ii;

    fresh_perl_is(<<'PROG', "ok\n", {},
my $locale = qr/^Locale rules are not allowed in \(\*fold_classes:\.\.\.\)/;
my $property = qr/^A property resolved at match time is not allowed in/;
sub IsDefined { "61\n" }
my @failed;

for my $case (
    # /l from inside the group
    [ '(*fc:(?l)[a])',              $locale ],
    [ '(*fc:(?l:[a]))',             $locale ],
    [ '(*fold_classes:(?l:a))',     $locale ],
    [ '(*fc:(?:b|(?l:a)))',         $locale ],

    # /l from outside
    [ '(?l:(*fc:a))',               $locale ],
    [ '(?l)(*fc:[a])',              $locale ],
    [ '(?^l:(*fc:a))',              $locale ],

    # A property that is not defined yet
    [ '(*fc:\p{IsNotDefined})',     $property ],
    [ '(*fc:[b\P{IsNotDefined}])',  $property ],
    [ '(*fc:(?aa:\p{IsNotDefined}))', $property ],

    # (?^...) ends the scope, and so does its closing parenthesis
    [ '(*fc:(?^l:a))' ],
    [ '(*fc:(?^:(?l:a)))' ],
    [ '(*fc:b|a)(?l:)' ],
    [ '(?^l:)(*fc:a)' ],
    [ '(*fc:\p{IsDefined})' ],
) {
    my ($pattern, $error) = @$case;

    for my $flags ('', 'i', 'ii') {
        my $matched = eval { 'a' =~ /(?$flags)$pattern/ };
        push @failed, "$pattern /$flags: " . ($@ || "no match\n")
            if $error ? $@ !~ $error : !$matched;
    }
}

# /l on the operator
for my $pattern ('(*fc:[a])', '(*fc:a)') {
    push @failed, "$pattern /l"  if eval { qr/$pattern/l }  || $@ !~ $locale;
    push @failed, "$pattern /il" if eval { qr/$pattern/il } || $@ !~ $locale;
}
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "refused in (*fold_classes:...) with PERL_FOLD_II=$fold_ii");

    fresh_perl_is(<<'PROG', "ok\n", {},
my $locale = qr/^Locale rules are not allowed in \(\*fold_classes:\.\.\.\)/;
my @failed;

# An operand of a (?[ ]) with modifiers of its own. A (?^...) there does not
# end the scope, as the operand is a part of the set.
for my $operand (
    '(?^l:(?[ [a] ]))',
    '(?^il:(?[ [a] ]))',
    '(?^iil:(?[ [a] ]))',
    '[b] + (?^iil:(?[ [a] ]))',
    '(?^l:(?^iiu:(?[ [a] ])))',
    qr/(?[ [a] ])/iil,
) {
    for my $flags ('', 'i', 'ii') {
        push @failed, "$operand /$flags: " . ($@ || "compiled\n")
            if eval { qr/(?$flags)(*fc:(?[ $operand ]))/ } || $@ !~ $locale;

        push @failed, "$operand /$flags alone: $@"
            if ! eval { 'a' =~ /(?$flags)(?[ $operand ])/ };
    }
}

# In an operand of an operand
my $operand = '(?^iiu:(?[ (?^iil:(?[ [a] ])) ]))';
push @failed, "$operand: " . ($@ || "compiled\n")
    if eval { qr{(?ii)(*fc:(?[ $operand ]))} } || $@ !~ $locale;
print @failed ? "failed: @failed\n" : "ok\n";
PROG
                  "/l in an operand in (*fold_classes:...) with"
                  . " PERL_FOLD_II=$fold_ii");
}

for my $compiler (0, 1) {
    local $ENV{PERL_NUREX} = $compiler;
    for my $simple (0, 1) {
        local $ENV{PERL_FOLD_II} = $simple;
        fresh_perl_is(<<'PROG', "ok\n", {},
my $long = '\N{U+17F.17F}';
my @failed;
for my $set ("[$long]", "(?[ [$long] ])", "(?[ [$long] + [X] ])",
             "(?[ [$long] - [X] ])", "(?[ [$long] & [$long] ])") {
    for my $word ($set, $ENV{PERL_NUREX} ? "(*fc:$set)" : ()) {
        my $rx = qr/\A$word\z/iiaa;
        for my $s ("\xDF", "\x{1E9E}", "\x{17F}\x{17F}") {
            push @failed, $word unless $s =~ $rx;
        }
        push @failed, $word if 'ss' =~ $rx;
    }
}
my $neg = qr/\A(?[ ! [$long] ])/iiaa;
push @failed, 'negation' if "\xDF" =~ $neg || 'ss' !~ $neg;
my $ascii = qr/\A(?[ [\N{U+73.73}] ])\z/iiaa;
push @failed, 'ASCII s' if "\xDF" =~ $ascii || 'ss' !~ $ascii;
my $mixed = qr/\A(?[ [\N{U+17F.73}] ])\z/iiaa;
push @failed, 'mixed s' if "\xDF" =~ $mixed || "s\x{17F}" =~ $mixed
                           || "\x{17F}s" !~ $mixed;
my $kelvin = qr/\A(?[ [\N{U+212A.212A}] ])\z/iiaa;
push @failed, 'Kelvin sign' if 'kk' =~ $kelvin || "\x{212A}\x{212A}" !~ $kelvin;
print @failed ? "failed: @failed\n" : "ok\n";
PROG
            "sequence folds under /iiaa, compiler $compiler, PERL_FOLD_II=$simple");
    }
}

for my $compiler (0, 1) {
    local $ENV{PERL_NUREX} = $compiler;
    fresh_perl_is(<<'PROG', "ok\n", {},
use strict;
use warnings;
no warnings 'experimental::uniprop_wildcards';
my $sharp = '\x{DF}';
my $ss = '\N{U+73.73}';
my $dotted = '\N{U+69.307.301}';
my $prop = '\p{name=/^LATIN SMALL LETTER I WITH DOT ABOVE AND ACUTE$/}';
my @failed;
my @at;
"ss" =~ /\A[\xDF\N{U+73.73}](?{ push @at, pos })x/iiu;
push @failed, "duplicate ss: @at" unless "@at" eq '2';
for my $flags (qw(iiu iiaa)) {
    for my $fc (0, $ENV{PERL_NUREX} ? 1 : ()) {
        for my $row (
            [$sharp, 'ss', $flags eq 'iiu' ? '2' : ''],
            [$ss, 'ss', '2'],
            ["$sharp$ss", 'ss', '2'], ["$ss$sharp", 'ss', '2'],
            ["$sharp$ss", "\xDF", '1'], ["$ss$sharp", "\xDF", '1'],
            ["$sharp$ss", "\x{17F}\x{17F}", '2'],
            [q{\N{U+53.53}\N{U+73.73}}, 'ss', '2'],
            [q{\N{U+73.73.73}\N{U+73.73}}, 'sss', '3 2'],
            [q{\N{U+73.74}\N{U+73.73}}, 'st', '2'],
            ["s$ss", 'ss', '2 1'],
            [$dotted, "i\x{307}\x{301}", '3'], [$prop, "i\x{307}\x{301}", '3'],
            ["$dotted$prop", "i\x{307}\x{301}", '3'],
            ["$prop$dotted", "i\x{307}\x{301}", '3'],
        ) {
            my ($members, $subject, $want) = @$row;
            my $class = "[$members]";
            $class = "(*fc:$class)" if $fc;
            my @seen;
            my $rx = qr/\A(?$flags:$class)(?{ push @seen, pos })x?(*FAIL)/;
            $subject =~ $rx;
            push @failed, "$flags $class: @seen (want $want)" if "@seen" ne $want;
        }
    }
}
# Keep a whole-character test separate when it reaches the same position.  The
# union in a (?[ ]) of nurex has a text only once.
my $union = $ENV{PERL_NUREX} ? '1' : '1 1';
for my $row (
    [q{[\xDF\P{Digit}]}, '1 1'],
    [q{(?[ [\N{U+73.73}] + [^x] ])}, $union],
    [q{(?[ [\N{U+73.73}\xDF] - [x] ])}, $union],
    [q{(?[ [\N{U+73.73}\xDF] & [^x] ])}, '1'],
    $ENV{PERL_NUREX} ? (
        [q{(*fc:(?[ [\xDF] + (~[x] & \N{U+73.73}) ]))}, '2'],
        [q{(*fc:(?[ [\xDF] & ~~\N{U+73.73} ]))}, '2'],
    ) : (),
) {
    my ($pattern, $want) = @$row;
    my @seen;
    my $rx = qr/^$pattern(?{ push @seen, pos })x?(*FAIL)/iiu;
    my $subject = $want eq '2' ? 'ss' : "\xDF";
    $subject =~ $rx;
    push @failed, "$pattern: @seen (want $want)" if "@seen" ne $want;
}
for my $members ("$prop$dotted", "$dotted$prop") {
    my $rx = qr/\Aff[$members]\z/iiu;
    push @failed, "written member in $members" if "\x{FB03}\x{307}\x{301}" !~ $rx;
}
print @failed ? join("\n", @failed)."\n" : "ok\n";
PROG
        "a positive class tries each folded word once, compiler $compiler");
}

{
    local $ENV{PERL_NUREX} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {},
use strict;
use warnings;
no warnings 'experimental::uniprop_wildcards';
my $w = '\N{U+69.307.301}';
my $grave = '\N{U+69.307.300}';
my $p = '\p{name=/LATIN SMALL LETTER I WITH DOT ABOVE AND GRAVE/}';
my @failed;
for my $row (
    [$w, 1], ["[$w]", 1], ["[$w$grave]", 1], ["[${w}\\p{L}]", 1],
    ["[$w$p]", 1], ["[$p$w]", 1], ["(*fc:[$p$w])", 1],
    ["[^$w$p]", 0], ["(?[ [$w$p] ])", 0],
) {
    my ($pattern, $want) = @$row;
    my $rx = qr/^ff$pattern$/iiu;
    my $subject = "\x{FB03}\x{307}\x{301}";
    my $matched = $subject =~ $rx;
    push @failed, $pattern if ($matched || 0) != $want;
}
my $mixed = qr/^ff[$w$p]$/iiu;
push @failed, 'wildcard shared grave' if "\x{FB03}\x{307}\x{300}" =~ $mixed;
push @failed, 'whole wildcard lost' unless "ffi\x{307}\x{300}" =~ $mixed;
print @failed ? join("\n", @failed)."\n" : "ok\n";
PROG
        'a wildcard word has its own fold boundaries');
}

# The search for a fold literal passes over a character only if no match can
# begin there. A match can begin at a character that folds to the first
# letter of the text, or to several letters that begin with it.
for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX}   = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;
        delete local $ENV{PERL_FOLD_II} if !$fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;

# Text, what matches it with one character for one, and what only full
# folding matches
for my $case (
    # The first letter has a partner outside ASCII, or has none
    [ 'submarine',  [ "submarine", "SUBMARINE", "\x{17F}ubmarine" ], [] ],
    [ 'kilo',       [ "kilo", "KiLo", "\x{212A}ilo" ],               [] ],
    [ 'bridge',     [ "bridge", "BRIDGE" ],                          [] ],
    [ 'bask',       [ "BASK", "ba\x{17F}\x{212A}" ],                 [] ],

    # The text has a partner of an ASCII letter in it
    [ '\x{17F}ub',  [ "sub", "SUB", "\x{17F}ub" ],                   [] ],
    [ '\x{212A}il', [ "kil", "KIL", "\x{212A}il" ],                  [] ],

    # Latin-1 letters with a partner above them
    [ '\xB5m',      [ "\xB5m", "\x{3BC}M", "\x{39C}m" ],             [] ],
    [ '\xE5b',      [ "\xE5b", "\xC5B", "\x{212B}b" ],               [] ],
    [ '\xFFz',      [ "\xFFz", "\x{178}Z" ],                         [] ],

    # Folds of several letters
    [ 'ssa',        [ "ssa", "SSA", "\x{17F}sa" ],   [ "\xDFa", "\x{1E9E}A" ] ],
    [ '\xDFa',      [ "\xDFa", "\x{1E9E}A" ],        [ "ssa", "S\x{17F}a" ] ],
    [ 'sta',        [ "sta", "\x{17F}TA" ],          [ "\x{FB05}a", "\x{FB06}a" ] ],
    [ 'ffix',       [ "ffix", "FFIX" ],              [ "\x{FB03}x", "\x{FB00}ix" ] ],
    [ 'h\x{331}a',  [ "h\x{331}a", "H\x{331}A" ],    [ "\x{1E96}a" ] ],
    [ 'j\x{30C}a',  [ "J\x{30C}a" ],                 [ "\x{1F0}a" ] ],

    # Not ASCII at all
    [ '\x{3C5}\x{3C0}', [ "\x{3C5}\x{3C0}", "\x{3A5}\x{3A0}" ],      [] ],
) {
    my ($text, $always, $full) = @$case;

    for my $match (@$always, @$full) {
        my $is_full = grep { $_ eq $match } @$full;

        # The start, the middle, the end, and nowhere
        for my $around (
            [ "",            " s k b" ],
            [ "sk ssu kib", " s k b" ],
            [ "\xE9 sk \xC5s", "" ],
            [ "sk ssu \xE2", undef ],
        ) {
            my ($before, $after) = @$around;
            my $string = $before . (defined $after ? $match . $after : "s");

            for my $utf8 (0, 1) {
                my $subject = $string;
                if ($utf8) {
                    utf8::upgrade($subject);
                }
                else {
                    next unless utf8::downgrade($subject, 1);
                }

                for my $flags ('iu', 'iiu') {
                    my $simple = $flags eq 'iu' && $ENV{PERL_FOLD_II};
                    my $want = defined $after && !($simple && $is_full)
                             ? length $before : -1;
                    my $got = $subject =~ /(?^$flags:$text)/ ? $-[0] : -1;
                    push @failed, sprintf "%s /%s on %vX, UTF-8 %d: %d, not %d\n",
                                          $text, $flags, $subject, $utf8, $got, $want
                        if $got != $want;

                    # An anchor leaves one start, which has its own test
                    my $first = $subject =~ /(?^$flags:^$text)/ ? 0 : -1;
                    my $want_first = $want == 0 ? 0 : -1;
                    push @failed, sprintf "^%s /%s on %vX, UTF-8 %d: %d, not %d\n",
                                          $text, $flags, $subject, $utf8,
                                          $first, $want_first
                        if $first != $want_first;
                }
            }
        }
    }
}

# /aa keeps ASCII letters apart from others, so those are no start
for my $case (
    [ 'submarine', "\x{17F}ubmarine sUbmarine", 10 ],
    [ 'kilo',      "\x{212A}ilo Kilo",          5 ],
    [ 'ssa',       "\xDFa \x{1E9E}a SSa",       6 ],
    [ 'bridge',    "\x{2020} BRIDGE",           2 ],
    [ 'kilo',      "\x{212A}ilo",               -1 ],
) {
    my ($text, $subject, $want) = @$case;
    for my $flags ('iaa', 'iiaa') {
        my $got = $subject =~ /(?^$flags:$text)/ ? $-[0] : -1;
        push @failed, "$text /$flags: $got, not $want\n" if $got != $want;
    }
}
print @failed ? @failed : "ok\n";
PROG
                      "starts of a fold literal, PERL_NUREX=$nurex, "
                      . "PERL_FOLD_II=$fold_ii");
    }
}

# Digits and the like have no other case, so the search can look for those
# in the middle of a caseless word.
for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX}   = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;
        delete local $ENV{PERL_FOLD_II} if !$fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
use re 'optimization';
my @failed;
for my $case (
    [ qr/ab12345cd/i,     '12345', 2 ],
    [ qr/win32/i,         '32',    3 ],
    [ qr/^cp65001/i,      '65001', 2 ],
    [ qr/\biso8859\d/i,   '8859',  3 ],
    [ qr/k12s/iaa,        '12',    1 ],
    [ qr/\xE912\xE8/iu,   '12',    1 ],
    [ qr/(?:ab12)+/i,     '12',    2 ],
    [ qr/ab12345cd/il,    undef ],
    [ qr/ab12?/i,         '1',     2 ],
) {
    my ($re, $want, $offset) = @$case;
    my $facts = optimization($re);
    my $got = $facts->{anchored};
    push @failed, sprintf "%s: %s at %s\n", $re, $got // 'none',
                          $facts->{'anchored min offset'} // '-'
        if ($got // 'none') ne ($want // 'none')
           || defined $want && $facts->{'anchored min offset'} != $offset;
}

# The words on the left match at the offset given, whatever the encoding
for my $case (
    [ 'ab12345cd', "12345 ab1234cd AB12345CD",      15 ],
    [ 'ab12345cd', "12345 ab1234cd AB12345C",       -1 ],
    [ 's12k',      "s1k \x{17F}12\x{212A}",          4 ],
    [ 'k_s_1',     "_ k_s_ \x{212A}_\x{17F}_1",      7 ],
    [ '^s12',      "\x{17F}12",                      0 ],
    [ '^s12',      "12 s12",                        -1 ],
    [ '\xE512z',   "\xE512 \x{212B}12Z",             4 ],
    [ '\xE512z',   "12z \xC512Z",                    4 ],
    [ '12s\z',     "12s 12\x{17F}",                  4 ],
    [ '(?:s1)+2',  "s1s \x{17F}1S12",                4 ],
) {
    my ($text, $subject, $want) = @$case;
    for my $utf8 (0, 1) {
        my $copy = $subject;
        $utf8 ? utf8::upgrade($copy) : utf8::downgrade($copy, 1);
        for my $flags ('iu', 'iiu') {
            my $got = $copy =~ /(?^$flags:$text)/ ? $-[0] : -1;
            push @failed, sprintf "%s /%s on %vX, UTF-8 %d: %d, not %d\n",
                                  $text, $flags, $copy, $utf8, $got, $want
                if $got != $want;
        }
    }
}
print @failed ? @failed : "ok\n";
PROG
                      "uncased text in a fold literal, PERL_NUREX=$nurex, "
                      . "PERL_FOLD_II=$fold_ii");
    }
}

{
    local $ENV{PERL_FOLD_II} = 1;
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{
        my $rx = qr/[a-z\x{df} ]+[0-9]/iiu;
        for my $s (qq{\x{fb03}7}, qq{\x{fb05}7}, qq{\x{df}7}, q{ss7}, q{ssx}) {
            print $s =~ $rx ? qq{$-[0],$+[0] } : q{- };
        }
        q{ss7} =~ /[s\x{df}]+?/iiu;
        print $+[0];
    }, stderr => 1), '0,2 0,2 0,2 0,3 - 2',
       'a greedy class run can take whole ligatures and a lazy run prefers its word');
}

# A pattern built at run time with a code block is compiled a second time
# to find the block, and that needs the fold flags as well.
{
    local $ENV{PERL_FOLD_II} = 1;
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{
        use re q{eval};
        my $text = q{^(*fc:(?[ [\x{df}] & ~~\N{U+73.73} ]))(?{ $n++ })x};
        for my $s (q{ssx}, qq{\x{df}x}, q{sx}) {
            print $s =~ /$text/ii ? qq{$-[0],$+[0] } : q{- };
        }
        print $n;
    }, stderr => 1), q{0,3 0,2 - 2},
       q{a set that needs /ii compiles at run time beside a code block});
}

# After an ASCII first letter, the search for a fold literal also looks at
# the second character. It may pass over a start only when both second
# characters are ASCII and differ, since either could otherwise be part of
# a fold of several letters.
for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX}   = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;
        delete local $ENV{PERL_FOLD_II} if !$fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;

# Text, what matches it with one character for one, and what only full
# folding matches. Each match is tried after starts that share its first
# letter.
for my $case (
    # The second letter decides
    [ 'sub',   [ "sub", "sUb", "SUB", "\x{17F}ub" ],          [] ],
    [ 'st',    [ "st", "sT", "\x{17F}t" ],                    [ "\x{FB05}", "\x{FB06}" ] ],
    [ 'sk',    [ "sk", "SK", "s\x{212A}", "\x{17F}\x{212A}" ], [] ],
    [ 'ks',    [ "ks", "k\x{17F}", "\x{212A}S" ],             [] ],

    # The second character of the subject is part of a longer fold
    [ 'sss',   [ "sss", "sS\x{17F}" ],     [ "s\xDF", "\xDFs", "S\x{1E9E}" ] ],
    [ 'ffi',   [ "ffi", "FfI" ],           [ "f\x{FB01}", "\x{FB00}i", "\x{FB03}" ] ],
    [ 'fst',   [ "fst", "FST" ],           [ "f\x{FB05}", "F\x{FB06}" ] ],
    [ 'hh\x{331}', [ "hh\x{331}", "HH\x{331}" ],   [ "h\x{1E96}" ] ],

    # The second character of the text is outside ASCII
    [ 's\xDF',     [ "s\xDF", "S\x{1E9E}" ],       [ "sss", "S\x{17F}s" ] ],
    [ 'f\x{FB01}', [ "f\x{FB01}" ],                [ "ffi", "\x{FB00}i", "\x{FB03}" ] ],
    [ 'a\xE5',     [ "a\xE5", "A\xC5", "a\x{212B}" ], [] ],
    [ 's\x{17F}',  [ "ss", "S\x{17F}", "s\x{17F}" ], [ "\xDF" ] ],

    # Two letters and no more
    [ 'ab',    [ "ab", "aB", "AB" ],               [] ],
) {
    my ($text, $always, $full) = @$case;
    my $first = substr $text, 0, 1;

    for my $match (@$always, @$full) {
        my $is_full = grep { $_ eq $match } @$full;

        # Starts with the right first letter and a wrong second one, in
        # ASCII and outside it, then the match or the end of the string
        for my $around (
            [ "",                          1 ],
            [ "$first-$first.",            1 ],
            [ uc($first) . "\xE9$first ",  1 ],
            [ "$first.$first\x{3B1}$first", 0 ],
            [ "$first-" . uc($first),      0 ],
        ) {
            my ($before, $has_match) = @$around;
            my $string = $before . ($has_match ? $match : "");

            for my $utf8 (0, 1) {
                my $subject = $string;
                if ($utf8) {
                    utf8::upgrade($subject);
                }
                else {
                    next unless utf8::downgrade($subject, 1);
                }

                for my $flags ('iu', 'iiu', 'iaa') {
                    my $simple = $flags eq 'iu' && $ENV{PERL_FOLD_II};

                    # The same pattern without a searched literal says
                    # what the answer is
                    my $slow = join "", map { sprintf '(?:\x{%X})', ord }
                                        split //, eval qq{"$text"};
                    my $want = $subject =~ /(?^$flags:(?=.)$slow)/s ? $-[0] : -1;
                    my $got  = $subject =~ /(?^$flags:$text)/ ? $-[0] : -1;

                    push @failed, sprintf "%s /%s on %vX, UTF-8 %d: %d, not %d\n",
                                          $text, $flags, $subject, $utf8, $got, $want
                        if $got != $want;

                    # And the table above says it for /u
                    next if $flags eq 'iaa';
                    my $table = $has_match && !($simple && $is_full)
                              ? length $before : -1;
                    push @failed, sprintf "%s /%s on %vX, UTF-8 %d: %d, table %d\n",
                                          $text, $flags, $subject, $utf8, $got, $table
                        if $got != $table;
                }
            }
        }
    }
}

print @failed ? @failed : "ok\n";
PROG
            "second character of a fold literal, PERL_NUREX=$nurex"
          . " PERL_FOLD_II=$fold_ii");
    }
}

# A repeated class is matched a byte at a time on a byte subject, and only
# the characters that its bitmap does not settle are looked up. The answer
# has to be the one that the same repeat gives when a code block keeps it
# from being matched as a run. A code block also keeps a fold of several
# letters from crossing it, so that form is the answer only under /d, where
# no character of a byte subject has such a fold. Under the other rules the
# same subject in UTF-8, which is matched by other code, gives the answer.
for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX}   = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;
        delete local $ENV{PERL_FOLD_II} if !$fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
use re 'eval';
my @failed;

my @classes = (
    '[a-z ]', '[^a-z ]', '[a-z\xE4\xF6\xFC\xDF ]', '[^a-z\xDF]',
    '[sk]', '[^sk]', '[\xB5-\xFF]', '[^\xB5]', '[a-f\x{17F}\x{212A}]',
    '[\x{100}-\x{17F}]', '[^\x{100}-\x{17F}]', '[\w]', '[^\w]',
    '[[:alpha:]\x{FB00}]', '[f\x{FB00}]', '[\xDF]', '[^\xDF]', '[\xE5\xFF]',
);

my @subjects = (
    "SKin and KISS 12", "stra\xDFe STRASSE", "\xB5m \xC5 \xE5 \xFF \xDF",
    "abc\xE4\xD6\xFC xyz", "\x00\x7F\x80\x9F\xA0\xFF", "", "ffi fi st ss",
    join("", map { chr } 0 .. 255),
);

for my $class (@classes) {
    for my $flags ('', 'u', 'a', 'aa', 'i', 'iu', 'ia', 'iaa', 'iiu') {
        my $many = qr/(?^$flags:\G$class*)/;
        my $some = qr/(?^$flags:\G$class{2,5})/;
        my $slow_many = qr/(?^$flags:\G(?:$class(?{ 1 }))*)/;
        my $slow_some = qr/(?^$flags:\G(?:$class(?{ 1 })){2,5})/;

        for my $subject (@subjects) {
            die "wide subject" unless utf8::downgrade(my $copy = $subject, 1);

            utf8::upgrade(my $wide = $subject);
            my $full = $flags =~ /[ua]/;

            for my $from (0 .. length($subject)) {
                pos($subject) = pos($wide) = $from;
                my $want = $full ? ($wide =~ /$many/g ? $+[0] - $from : -1)
                         : $subject =~ /$slow_many/g ? $+[0] - $from : -1;
                pos($subject) = $from;
                my $got = $subject =~ /$many/g ? $+[0] - $from : -1;
                push @failed, sprintf "%s* /%s on %vX from %d: %d, not %d\n",
                                      $class, $flags, $subject, $from, $got, $want
                    if $got != $want;

                pos($subject) = pos($wide) = $from;
                $want = $full ? ($wide =~ /$some/g ? $+[0] - $from : -1)
                      : $subject =~ /$slow_some/g ? $+[0] - $from : -1;
                pos($subject) = $from;
                $got = $subject =~ /$some/g ? $+[0] - $from : -1;
                push @failed, sprintf "%s{2,5} /%s on %vX from %d: %d, not %d\n",
                                      $class, $flags, $subject, $from, $got, $want
                    if $got != $want;
            }
        }
    }
}

print @failed ? @failed[0 .. ($#failed > 20 ? 20 : $#failed)] : "ok\n";
PROG
            "repeated class on a byte subject, PERL_NUREX=$nurex"
          . " PERL_FOLD_II=$fold_ii");
    }
}

# The search for a fold literal remembers characters outside ASCII that
# cannot begin a match, and passes over them when it meets them again. A
# character whose fold begins as the fold of the text does is never one of
# them, whatever follows it.
for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX}   = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;
        delete local $ENV{PERL_FOLD_II} if !$fold_ii;

        fresh_perl_is(<<'PROG', "ok\n", {},
my @failed;

# Text in other scripts, with more distinct characters than the search
# remembers, each met more than once
my $greek    = join "", map { chr } 0x391 .. 0x3A1, 0x3A3 .. 0x3C9;
my $cyrillic = join "", map { chr } 0x410 .. 0x44F;
my $latin    = join "", map { chr } 0xC0 .. 0xD6, 0xD8 .. 0xF6, 0xF8 .. 0xFF;
my $mixed    = join " ", $greek, "sub ffl", $cyrillic, "k st", $latin;

# The text, and strings that match it under full folding
my @cases = (
    # The text begins with ASCII
    [ 'strasse', "strasse", "STRASSE", "stra\xDFe", "\x{17F}tra\x{1E9E}e",
                 "\x{FB05}rasse", "\x{FB06}ra\xDFe" ],
    [ 'ffl',     "ffl", "\x{FB04}", "\x{FB00}l", "f\x{FB02}" ],
    [ 'kelvin',  "kelvin", "\x{212A}ELVIN" ],
    [ 'i\x{307}x', "i\x{307}x", "\x{130}x", "I\x{307}X" ],
    [ 'j\x{30C}',  "j\x{30C}", "\x{1F0}" ],

    # The text begins outside ASCII
    [ '\x{3C5}\x{3C0}',  "\x{3C5}\x{3C0}", "\x{3A5}\x{3A0}" ],
    [ '\x{3C5}\x{313}\x{3B1}', "\x{3C5}\x{313}\x{3B1}", "\x{1F50}\x{391}" ],
    [ '\x{1F50}\x{3B1}', "\x{1F50}\x{3B1}", "\x{3A5}\x{313}\x{391}" ],
    [ '\x{3B9}\x{308}\x{301}', "\x{390}", "\x{1FD3}", "\x{399}\x{308}\x{301}" ],
    [ '\x{390}\x{3B1}',  "\x{390}\x{3B1}", "\x{3B9}\x{308}\x{301}\x{391}" ],
    [ '\xDFa',   "\xDFa", "ssa", "\x{1E9E}A", "S\x{17F}a" ],
    [ '\xE9t\xE9', "\xE9t\xE9", "\xC9T\xC9" ],
    [ '\x{436}\x{438}', "\x{436}\x{438}", "\x{416}\x{418}" ],
    [ '\x{149}a', "\x{149}a", "\x{2BC}nA" ],
    [ '\x{3C3}\x{3B1}', "\x{3C3}\x{3B1}", "\x{3C2}\x{391}", "\x{3A3}\x{3B1}" ],
    [ '\xB5m',   "\xB5m", "\x{3BC}M", "\x{39C}m" ],
);

for my $case (@cases) {
    my ($text, @matches) = @$case;
    my $slow = join "", map { sprintf '(?:\x{%X})', ord }
                        split //, eval qq{"$text"};

    for my $match (@matches, undef) {
        for my $before ($greek x 2, $cyrillic x 2, $latin x 2, $mixed x 2,
                        "$greek$latin$cyrillic" x 2, "\x{3C5}\x{3A5}\xDF s")
        {
            for my $subject (defined $match
                             ? ($before . $match . $greek,
                                $before . $match . $before . $match)
                             : ($before . $before))
            {
                for my $flags ('iu', 'iiu', 'iaa') {
                    # The same pattern without a searched literal says
                    # what the answer is
                    my @want;
                    push @want, "$-[0]-$+[0]"
                        while $subject =~ /(?^$flags:(?=.)$slow)/sg;
                    my @got;
                    push @got, "$-[0]-$+[0]"
                        while $subject =~ /(?^$flags:$text)/g;

                    push @failed, sprintf "%s /%s on %vX: %s, not %s\n",
                                          $text, $flags, $subject,
                                          "@got", "@want"
                        if "@got" ne "@want";
                }
            }
        }
    }
}

print @failed ? @failed[0 .. ($#failed > 10 ? 10 : $#failed)] : "ok\n";
PROG
            "starts of a fold literal in text of other scripts,"
          . " PERL_NUREX=$nurex PERL_FOLD_II=$fold_ii");
    }
}

{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {}, 'a repeat before a partial /aa fold');
use re 'nurex';
use strict;
use warnings;
my $sharp_s = "\x{DF}";
my $armenian = "\x{FB13}";
for my $case (
    (map { ["$_\\x{17F}\\x{17F}", $sharp_s, '0,1'] }
        ('a?', 'x*', 'x??', '[ab]?', '\w?', '\d{0,2}', 'x?+', '(x)?', '(?:xy)?')),
    ['a?\x{17F}+', "\x{1E9E}", '0,1'],
    ['x?\x{574}\x{576}', $armenian, '0,1'],
    ['x{1,2}\x{574}\x{576}', "x$armenian", '0,2'],
) {
    for my $wide (0, 1) {
        my ($pattern, $subject, $want) = @$case;
        utf8::upgrade($subject) if $wide;
        my $got = $subject =~ /(?iiaa)$pattern/ ? "$-[0],$+[0]" : 'no';
        die "$pattern on ", sprintf("%vX", $subject),
            " (upgraded=$wide): got $got, expected $want\n" if $got ne $want;
    }
}
print "ok\n";
PROG
}

SKIP: {
    my $locale = find_utf8_ctype_locale();
    skip('no UTF-8 locale', 2) unless defined $locale;
    for my $nurex (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        local $ENV{LC_ALL} = $locale;
        local $ENV{PERL_FOLD_II} = 1;
        fresh_perl_is(<<'PROG', "ok\n", {},
sub IsSmallS { sprintf "%x\n", ord 's' }
sub IsKelvin { "212a\n" }
sub IsSharpS { "df\n" }
sub IsTwo { sprintf "%x\n%x\n", ord 's', ord 'x' }
for my $case (
    ['[s\p{IsSmallS}]s', "\x{1e9e}", 1],
    ['[\x{212a}\p{IsKelvin}]', 'k', 1],
    ['[\x{df}\p{IsSharpS}]', 'ss', 1],
    ['[s\p{IsTwo}]s', "\x{1e9e}", 0],
    ['[s\p{IsTwo}]s', 'xs', 1],
) {
    my ($pattern, $subject, $want) = @$case;
    die $pattern if ($subject =~ /\A(?iil:$pattern)\z/ ? 1 : 0) != $want;
}
print "ok\n";
PROG
                      "duplicate property in a locale class, compiler $nurex");
    }
}

# One character can match letters from two iterations of a loop, or from two
# nodes. Text read under a different fold table, or a \G, stops the fold
# where it is on the path, and nowhere else.
{
    use re 'nurex';
    no warnings;

    my $half_ring = "\x{1E9A}";     # folds to "a\x{2BE}"
    my $tonos     = "\x{390}";      # folds to "\x{3B9}\x{308}\x{301}"
    my $loop      = '(?:x?[a\x{2be}]){2}';

    my sub matches_at {
        my ($pattern, $subject, $want) = @_;
        utf8::upgrade($subject);
        my $rx = eval { qr/(?ii)$pattern/ };
        my $got = !defined $rx ? $@ : $subject =~ $rx ? "$-[0],$+[0]" : 'no';
        is($got, $want, sprintf "/%s/ii on %vX: %s",
                                length $pattern > 80 ? substr($pattern, 0, 80) . '...'
                                                     : $pattern,
                                $subject, $want);
    }

    # The path goes past the text, and takes nothing of it
    for my $text ('(?aa:s)?', '(?aa:s)*', '(?aa:s){0}', '(?:(?aa:s)|)',
                  '(?:|(?aa:s))', '(?=(?aa:s)?)', '(?!(?aa:s))', '(?aa:s|t)?',
                  '(?aa:\xE9)?', '(?aa:\x{390})?', '(?aa:s\xDF)?',
                  '(?aa:' . '\xE9' x 300 . ')?',
                  '(?l:s)?', '(?l:\xE9)?', '(?l:[s])?', '(?l:\x{100})?',
                  '(?:\G)?', '\G{0}', '(?:\G|)', '(?=\G)?')
    {
        matches_at("\\A$loop$text\\z", $half_ring, '0,1');
        matches_at("\\A$text$loop\\z", $half_ring, '0,1');
    }

    # The path goes through the text before or after the character
    matches_at("\\A$loop(?aa:s)\\z",   "${half_ring}S",     '0,2');
    matches_at("\\A(?aa:s)$loop\\z",   "S$half_ring",       '0,2');
    matches_at("\\A$loop(?l:s)\\z",    "${half_ring}s",     '0,2');
    matches_at("\\A\\G$loop\\z",       $half_ring,          '0,1');
    matches_at("\\A$loop(?aa:s|t)$loop\\z", "${half_ring}t$half_ring",
                                                            '0,3');

    # Text under /aa has its own folds, also if it is not in one piece
    matches_at("\\A$loop" . '(?aa:\x{3b9}[\x{308}]\x{301})\z',
               "$half_ring$tonos", '0,2');
    matches_at('\A(?aa:\x{3b9}[\x{308}]\x{301})\z', $tonos, '0,1');

    # The text is where the fold would have to go through it
    matches_at($_->[0], $_->[1], 'no')
        for ['\Aa(?aa:\x{2be})\z',                     $half_ring],
            ['\A(?:x?a)(?aa:\x{2be}|y)\z',             $half_ring],
            ['\A(?aa:x?a)(?:x?\x{2be})\z',             $half_ring],
            ['\A(?aa:a|y)(?:x?\x{2be})\z',             $half_ring],
            ['\A(?:x?s)(?aa:s|t)\z',                   "\xDF"],
            ['\A(?:x?s)(?l:s)\z',                      "\xDF"],
            ['\A(?:x?a)\G(?:x?\x{2be})\z',             $half_ring],
            ['\A(?>[\x{2bc}n]?)(?aa:\x{2bc}|n)+\z',    "\x{149}"],
            ['\A(?:x?\x{3b9})(?aa:\x{308}|y)(?:x?\x{301})\z', $tonos];

    # A search with a \G has to go back over the text before it, which can be
    # one character or several
    for my $case (["$loop\\Gb",  "a${half_ring}b", 2, '1,3'],
                  ["$loop\\Gb",  "aa\x{2BE}b",     3, '1,4'],
                  ["\\G$loop",   "a$half_ring",    1, '1,2'],
                  ["\\G$loop",   $half_ring,       1, 'no'],
                  ["$loop\\Gb",  "${half_ring}b",  0, 'no'])
    {
        my ($pattern, $subject, $pos, $want) = @$case;
        pos($subject) = $pos;
        my $got = $subject =~ /(?ii)$pattern/g ? "$-[0],$+[0]" : 'no';
        is($got, $want, sprintf "/%s/iig on %vX from %d: %s",
                                $pattern, $subject, $pos, $want);
    }
}

# A class with one member above U+FF, alone or beside one that folds to
# several characters, stops no fold elsewhere in the pattern
{
    use re 'nurex';
    no warnings;

    for my $class ('[\x{430}\x{149}]', '[\x{430}\x{410}\x{149}]',
                   '[\x{4E00}\x{149}]', '[\x{2BC}\x{149}]', '[\x{DF}\x{430}]',
                   '(?[ [\x{4E00}] ])', '(?[ \N{U+31.FE0F.20E3} ])')
    {
        for my $pattern ("(?:$class)?[st][st]", "[st](?:$class)?[st]",
                         "[st][st](?:$class){0}")
        {
            my $subject = "\xDF";
            utf8::upgrade($subject);
            is($subject =~ /(?ii)\A$pattern\z/ ? "$-[0],$+[0]" : 'no', '0,1',
               "/$pattern/ii on U+DF");
        }
    }

    # The member can be a letter of the fold itself
    for my $case (['[\x{2BC}\x{149}]n',          "\x{149}", '0,1'],
                  ['n[\x{2BC}\x{149}]',          "\x{149}", 'no'],
                  ['[\x{3B9}\x{390}]\x{308}\x{301}', "\x{390}", '0,1'])
    {
        my ($pattern, $subject, $want) = @$case;
        is($subject =~ /(?ii)$pattern/ ? "$-[0],$+[0]" : 'no', $want,
           sprintf "/%s/ii on U+%X: %s", $pattern, ord $subject, $want);
    }

    # A possessive repeat keeps the first letter of the character
    is("\x{390}" =~ /(?ii)\x{3B9}?+[\x{3B9}\x{390}]/ ? "$-[0],$+[0]" : 'no',
       'no', '/\x{3B9}?+[\x{3B9}\x{390}]/ii on U+390');
}

# Nor does a class of the two cases of a letter where there is no /i
{
    use re 'nurex';
    no warnings;

    for my $class ('[Bb]', '[\xE9\xC9]', '[\x{100}\x{101}]', '[\x{430}\x{410}]')
    {
        for my $pattern ("(?-i:$class)?[st][st]", "[st](?-i:$class)?[st]",
                         "[st][st](?-i:$class){0}")
        {
            my $subject = "\xDF";
            utf8::upgrade($subject);
            is($subject =~ /(?ii)\A$pattern\z/ ? "$-[0],$+[0]" : 'no', '0,1',
               "/$pattern/ii on U+DF");
        }
    }
}

# Nor does a character that a byte pattern cannot hold as text
{
    use re 'nurex';
    no warnings;

    for my $char ('(?-i:(?l:\x{100}))', '(?-i:\x{80000001})') {
        for my $pattern ("(?:$char)?[st][st]", "[st](?:$char)?[st]",
                         "[st][st](?:$char){0}")
        {
            my $subject = "\xDF";
            utf8::upgrade($subject);
            is($subject =~ /(?ii)\A$pattern\z/ ? "$-[0],$+[0]" : 'no', '0,1',
               "/$pattern/ii on U+DF");
        }
    }
}

{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {}, 'partial folds under /iiaa');
use re 'nurex';
use strict;
use warnings;
my $sharp_s = "\x{DF}";
my $long_s = "\x{17F}";
my $tonos = "\x{390}";

for my $case (
    ['\x{17F}{2}', $sharp_s, '0,1'],
    ['\x{17F}+$', "$sharp_s$long_s", '0,2'],
    ['\x{17F}[\x{17F}x]', $sharp_s, '0,1'],
    ['[\x{17F}x](?:\x{17F}a|\x{17F}b|z)', "${sharp_s}b", '0,2'],
    ['(?:\x{17F}|z)[\x{17F}x]', $sharp_s, '0,1'],
    ['(?1)\x{17F}(?(DEFINE)(\x{17F}))', $sharp_s, '0,1'],
    ['(?<=\x{17F}{2})x', "${sharp_s}x", '1,2'],
    ['(?<=[\x{17F}x]{2})x', "${sharp_s}x", '1,2'],
    ['\x{3B9}?\x{308}\x{301}', "\x{1FD3}", '0,1'],
    ['(?>\x{3B9}|)\x{1FD3}', $tonos, 'no match'],
    ['(?:\x{3B9}(*PRUNE)z|\x{1FD3})', $tonos, 'no match'],
    ['s{2}', $sharp_s, 'no match'],
    ['\x{17F}(?u:s)', $sharp_s, 'no match'],
    ['(?u:s)\x{17F}', $sharp_s, 'no match'],
    ['\x{3B9}(?u:\x{308}\x{301})', $tonos, 'no match'],
    ['(?u:\x{3B9})\x{308}\x{301}', $tonos, 'no match'],
    ['\x{3B9}(?u:)\x{308}\x{301}', $tonos, '0,1'],
) {
    for my $wide (0, 1) {
        my ($pattern, $subject, $want) = @$case;
        utf8::upgrade($subject) if $wide;
        my $got = $subject =~ /(?iiaa)$pattern/ ? "$-[0],$+[0]" : 'no match';
        die "$pattern on ", sprintf("%vX", $subject),
            " (upgraded=$wide): got $got, expected $want\n" if $got ne $want;
    }
}
print "ok\n";
PROG
}

{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {}, 'fold classes under /aa');
use re 'nurex';
use strict;
use warnings;
my $sharp_s = "\x{DF}";
my $tonos = "\x{390}";
for my $case (
    ['(?iiaa)(*fc:.)', "$sharp_s$sharp_s", 'no'],
    ['(?ii)(?aa:(*fc:.))', "$sharp_s$sharp_s", 'no'],
    ['(?ii)(?aa:.)', "$sharp_s$sharp_s", '0,1'],
    ['(?iiaa)(*fc:..)', $sharp_s, '0,1'],
    ['(?iiaa)(*fc:\N{U+3B9}\p{M}{2})', $tonos, '0,1'],
    ['(?iiaa)(*fc:.)', "\x{FB00}", '0,1'],
    ['(?iiaa)(*fc:\p{ASCII})', "\x{17F}", 'no'],
    ['(?iiaa)(*fc:\P{ASCII})', "\x{17F}", '0,1'],
    ['(?iiaa)(*fc:\P{ASCII}{2})', $sharp_s, '0,1'],
    ['(?iiaa)(*fc:[^\x{DF}]{2})', $sharp_s, '0,1'],
    ['(?iiaa)(*fc:(?[ [\x{DF}] - [\N{U+17F.17F}] ]))', $sharp_s, 'no'],
    ['(?iiaa)(*fc:\N.)', $sharp_s, '0,1'],
    ['(?iiaa)(*fc:..)(?u:.)(*fc:..)', $sharp_s x 3, '0,3'],
    ['(?iiaa)(*fc:.(?u:..))', $tonos, 'no'],
    ['(?iiaa)(*fc:\p{Lu})', "\x{212A}", '0,1'],
) {
    for my $wide (0, 1) {
        my ($pattern, $subject, $want) = @$case;
        utf8::upgrade($subject) if $wide;
        my $got = $subject =~ /$pattern/ ? "$-[0],$+[0]" : 'no';
        die "$pattern on ", sprintf("%vX", $subject),
            " (upgraded=$wide): got $got, expected $want\n" if $got ne $want;
    }
}
print "ok\n";
PROG
}

{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {}, 'property fold points in scoped classes');
use re 'nurex';
use strict;
use warnings;
sub IsFoldMark { "0345\n" }
my $iota = "\x{3B9}";
my $mark = "\x{345}";
for my $flags (qw(iiu iiaa)) {
    for my $case (
        ['(*fc:\p{M})', $iota, '0,1'],
        ['(*fc:[\p{M}])', $iota, '0,1'],
        ['(*fc:(?[ \p{M} ]))', $iota, '0,1'],
        ['(*fc:\p{M})', $mark, '0,1'],
        ['(*fc:\P{M})', $iota, 'no'],
        ['(*fc:[^\p{M}])', $iota, 'no'],
        ['(*fc:(?[ ! \p{M} ]))', $iota, 'no'],
        ['(*fc:\P{M})', $mark, 'no'],
        ['\p{M}', $iota, 'no'],
        ['\p{M}', $mark, '0,1'],
        ['(*fc:\p{IsFoldMark})', $iota, '0,1'],
        ['(*fc:\P{IsFoldMark})', $iota, 'no'],
        ['(*fc:\p{Greek})', $mark, '0,1'],
        ['(*fc:[[:alpha:]])', 'A', '0,1'],
        ['(*fc:\w)', 'x', '0,1'],
        ['(*fc:\p{name=KEYCAP DIGIT ONE})', "1\x{FE0F}\x{20E3}", '0,3'],
    ) {
        my ($pattern, $subject, $want) = @$case;
        my $got = $subject =~ /(?$flags)$pattern/ ? "$-[0],$+[0]" : 'no';
        die "$pattern/$flags on ", sprintf("%vX", $subject),
            ": got $got, expected $want\n" if $got ne $want;
    }
}
print "ok\n";
PROG
}

# Under /aa a letter in a class shares no character with ASCII text outside,
# also if the class has a member that folds to several characters
{
    use re 'nurex';
    no warnings;

    for my $case (['a(?aa:[\x{2BE}\x{390}])',                       "\x{1E9A}"],
                  ['(?:x?a)(?aa:[\x{2BE}\p{na=KEYCAP DIGIT ONE}])', "\x{1E9A}"],
                  ['(?aa:[\x{2BC}\x{390}])n',                       "\x{149}"])
    {
        my ($pattern, $subject) = @$case;
        is($subject =~ /(?ii)$pattern/ ? "$-[0],$+[0]" : 'no', 'no',
           sprintf "/%s/ii on U+%X", $pattern, ord $subject);
    }

    # Each part has its character, and the class still has its long member
    is("a\x{2BE}" =~ /(?ii)a(?aa:[\x{2BE}\x{390}])/ ? "$-[0],$+[0]" : 'no',
       '0,2', 'a letter under /aa matches itself');
    is("a\x{390}" =~ /(?ii)a(?aa:[\x{2BE}\x{390}])/ ? "$-[0],$+[0]" : 'no',
       '0,2', 'a long member under /aa matches itself');
}

# A class with a \P{} that has only sequences is still the alternation of its
# members, so the ones that are written are letters of a fold
{
    use re 'nurex';
    no warnings;

    my $not = '\P{na=KEYCAP DIGIT ONE}';
    for my $case (["^s[${not}s]\$",               "\xDF",     '0,1'],
                  ["^[s$not]s\$",                 "\xDF",     '0,1'],
                  ["^(?:x?[${not}st]){2}\$",      "\xDF",     '0,1'],
                  ["^[${not}a-z][${not}\\ds]\$",  "\xDF",     '0,1'],
                  ["^s[$not\\P{na=KEYCAP DIGIT TWO}s]\$", "\xDF", '0,1'],
                  ["^s[$not\\p{na=KEYCAP DIGIT TWO}s]\$", "\xDF", '0,1'],
                  ["^s[\\P{na=/^(?:KEYCAP DIGIT ONE|DIGIT ONE)\$/}s]\$",
                                                  "\xDF",     '0,1'],
                  ["(?<=s[${not}s])\$",           "\xDF",     '1,1'],
                  ["^a[$not\\x{2BE}]\$",          "\x{1E9A}", '0,1'],
                  ["^\\x{3B9}[$not\\x{308}]\\x{301}\$", "\x{390}", '0,1'])
    {
        my ($pattern, $subject, $want) = @$case;
        utf8::upgrade($subject);
        is($subject =~ /(?ii)$pattern/ ? "$-[0],$+[0]" : 'no', $want,
           sprintf "/%s/ii on U+%X", $pattern, ord $subject);
    }

    # What the \P{} matches is one whole character, and is tried first
    for my $case (["^s$not\$",               "\xDF",               'no'],
                  ["^s[$not]\$",             "\xDF",               'no'],
                  ["^s[^${not}s]\$",         "\xDF",               'no'],
                  ["^s(?[ $not + [s] ])\$",  "\xDF",               'no'],
                  ["^[${not}s]s?",           "\xDFS",              '0,2'],
                  ["^s[${not}s]\$",          "s\xDF",              '0,2'],
                  ["^[${not}s]",             "1\x{FE0F}\x{20E3}",  'no'],
                  ["^[${not}1]",             "1\x{FE0F}\x{20E3}",  '0,1'])
    {
        my ($pattern, $subject, $want) = @$case;
        utf8::upgrade($subject);
        is($subject =~ /(?ii)$pattern/ ? "$-[0],$+[0]" : 'no', $want,
           sprintf "/%s/ii on %vX: %s", $pattern, $subject, $want);
    }
}

{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {}, 'written long s in a mixed class under /aa');
use re 'nurex';
use strict;
use warnings;
my $sharp_s = "\x{DF}";
for my $case (
    (map { [$_, $sharp_s, '0,1'] }
        ('\x{17F}[s\x{17F}]', '[s\x{17F}]\x{17F}', '\x{17F}[S\x{17F}]',
         '\x{17F}[\x{DF}\x{17F}]', '\x{17F}[\x{1E9E}s\x{17F}]',
         '\x{17F}[\x{17F}]', '\x{17F}[a\x{17F}]', '\x{17F}[r-t\x{17F}]',
         '\x{17F}(?:s|\x{17F})', '[s\x{17F}][s\x{17F}]')),
    ['\A[s\x{17F}]\z', 'S', '0,1'],
    ['\A[s\x{17F}]\z', $sharp_s, 'no'],
    ['\A[s\x{17F}]s\z', $sharp_s, 'no'],
    ['\A[s\x{17F}](?u:s)\z', $sharp_s, 'no'],
) {
    for my $wide (0, 1) {
        my ($pattern, $subject, $want) = @$case;
        utf8::upgrade($subject) if $wide;
        my $got = $subject =~ /(?iiaa)$pattern/ ? "$-[0],$+[0]" : 'no';
        die "$pattern on ", sprintf("%vX", $subject),
            " (upgraded=$wide): got $got, expected $want\n" if $got ne $want;
    }
}
print "ok\n";
PROG
}

{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {}, 'scoped /aa classes with a named set and a longer word');
use re 'nurex';
use strict;
use warnings;
my $sharp_s = chr utf8::unicode_to_native(0xDF);
for my $case (
    ['(*fc:[\p{L}\N{U+DF}]\x{17F})', $sharp_s, '0,1'],
    ['(*fc:[\p{L}\N{U+61.62}]\x{17F})', $sharp_s, '0,1'],
    ['(*fc:[\p{L}\N{U+61.62}])', $sharp_s, 'no'],
    ['(*fc:[\x{FB14}[:^word:]])', "\x{FB13}", 'no'],
    ['(*fc:[\p{CWL}\x{1F88}])', "\x{3B9}", '0,1'],
    ['(*fc:[\p{L}\N{U+DF}])', $sharp_s, '0,1'],
    ['(*fc:[\p{L}\N{U+61.62}])', 'ab', '0,2'],
) {
    for my $wide (0, 1) {
        my ($pattern, $subject, $want) = @$case;
        utf8::upgrade($subject) if $wide;
        my $got = $subject =~ /(?iiaa)\A$pattern\z/ ? "$-[0],$+[0]" : 'no';
        die "$pattern on ", sprintf("%vX", $subject),
            " (upgraded=$wide): got $got, expected $want\n" if $got ne $want;
    }
}
print "ok\n";
PROG
}

{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {}, 'a singleton extended set in an /aa fold class');
use re 'nurex';
use strict;
use warnings;
my $sharp_s = chr utf8::unicode_to_native(0xDF);
my $long_s = "\x{17F}";
for my $case (
    ['\x{17F}(?[ [\x{17F}] ])', $sharp_s, '0,1'],
    ['(?[ [\x{17F}] ]){2}', $sharp_s, '0,1'],
    ['\x{17F}(?[ \N{U+17F} ])', $sharp_s, '0,1'],
    ['.(?[ ![^\x{17F}] ])', $sharp_s, '0,1'],
    ['\x{17F}[\x{17F}]', $sharp_s, '0,1'],
    ['\x{17F}(?[ [\x{17F}a] ])', $sharp_s, '0,1'],
    ['(?[ [\x{17F}] ])', $sharp_s, 'no'],
    ['(?[ [\x{17F}] ])', $long_s, '0,1'],
) {
    for my $wide (0, 1) {
        my ($pattern, $subject, $want) = @$case;
        utf8::upgrade($subject) if $wide;
        my $got = $subject =~ /(?iiaa)\A(*fc:$pattern)\z/
                ? "$-[0],$+[0]" : 'no';
        die "$pattern on ", sprintf("%vX", $subject),
            " (upgraded=$wide): got $got, expected $want\n" if $got ne $want;
    }
}
print "ok\n";
PROG
}

{
    # What is left of a class after its longer members can be one letter. In a
    # lookbehind that counts as a third of a character, as it does alone.
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {}, 'a letter beside a longer member in a lookbehind');
use re 'nurex';
use strict;
use warnings;
# U+390 folds to U+3B9 U+308 U+301, and U+149 to U+2BC n.
my $iota = "\x{390}";
for my $case (
    ['(?<=\x{3B9}[\x{149}\x{308}]\x{301})',            $iota,   '1,1'],
    ['(?<=\x{3B9}[\x{390}\x{308}]\x{301})',            $iota,   '1,1'],
    ['(?<=\x{3B9}(*fc:[\x{149}\x{308}])\x{301})',      $iota,   '1,1'],
    ['(?<!\x{3B9}[\x{149}\x{308}]\x{301})\z',          $iota,   'no'],
    ['(?<=a[\x{390}\x{2BE}])',                         "\x{1E9A}", '1,1'],

    ['(?<=(*COMMIT)n[\x{149}\x{2BC}]n)|\z',            'x',     'no'],
    ['(?<=(*COMMIT)n(*fc:[\x{149}\x{2BC}])n)|\z',      'x',     'no'],

    # Two letters are left here, or the set matches whole characters.
    ['(?<=\x{3B9}[\x{149}\x{308}x]\x{301})',           $iota,   '1,1'],
    ['(?<=(*COMMIT)n[\x{149}\x{2BC}x]n)|\z',           'x',     'no'],
    ['(?<=(*COMMIT)n(?[ [\x{149}\x{2BC}] ])n)|\z',     'x',     '1,1'],

    # Under /aa no fold with an n has U+2BC.
    ['(?aa)(?<=\x{3B9}[\x{149}\x{308}]\x{301})',       $iota,   '1,1'],
    ['(?aa)(?<=(*COMMIT)n[\x{149}\x{2BC}]n)|\z',       'x',     '1,1'],
) {
    my ($pattern, $subject, $want) = @$case;
    my $got = $subject =~ /(?ii)$pattern/ ? "$-[0],$+[0]" : 'no';
    die "$pattern on ", sprintf("%vX", $subject), ": got $got, expected $want\n"
        if $got ne $want;
}
print "ok\n";
PROG
}

# In a (*fold_classes:...) a character that a name wildcard finds gives its
# whole fold, as the character does when it is written or named by itself.
# Elsewhere the wildcard tests one character.
{
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {}, 'name wildcards in (*fold_classes:...)');
use re 'nurex';
use strict;
use warnings;
no warnings 'experimental::uniprop_wildcards';
my $fi = 'na=/^LATIN SMALL LIGATURE FI$/';
my $some = 'na=/^LATIN SMALL (?:LIGATURE F[IL]|LETTER A)$/';
my $sharp = 'na=/^LATIN SMALL LETTER SHARP S$/';
my $alpha = 'na=/^GREEK SMALL LETTER ALPHA WITH YPOGEGRAMMENI$/';
my $sharp_s = chr utf8::unicode_to_native(0xDF);
my @failed;
for my $case (
    # By itself, in a class and in a set, for one character or several
    ["(*fc:\\p{$fi})",                      'fi',              '0,2'],
    ["(*fc:\\p{$fi})",                      "\x{FB01}",        '0,1'],
    ["(*fc:[\\p{$fi}])",                    'fi',              '0,2'],
    ["(*fc:[x\\p{$fi}])",                   'FI',              '0,2'],
    ["(*fc:(?[ \\p{$fi} ]))",               'fi',              '0,2'],
    ["(*fc:\\p{$some})",                    'fl',              '0,2'],
    ["(*fc:\\p{$some})",                    'A',               '0,1'],
    ["(*fc:\\p{$some}{2})",                 "fia",             '0,3'],
    ["(*fc:\\p{$sharp})",                   'ss',              '0,2'],
    ["(*fc:\\p{$sharp})",                   "\x{1E9E}",        '0,1'],
    ["(*fc:\\p{$sharp})",                   $sharp_s,          '0,1'],

    # The operators compare the folds
    ["(*fc:(?[ \\p{$fi} + [x] ]))",         'fi',              '0,2'],
    ["(*fc:(?[ \\p{$fi} & [\\x{FB01}] ]))", 'fi',              '0,2'],
    ["(*fc:(?[ \\p{$fi} & \\N{U+66.69} ]))", "\x{FB01}",       '0,1'],
    ["(*fc:(?[ [\\x{FB01}y] - \\p{$fi} ]))", 'fi',             'no'],
    ["(*fc:(?[ [\\x{FB01}y] - \\p{$fi} ]))", 'y',              '0,1'],

    # The fold can be shared with what is beside the class
    ["f(*fc:\\p{$some}|i)",                 "\x{FB01}",        '0,1'],
    ["(*fc:s\\p{$sharp})",                  "s\x{1E9E}",       '0,2'],
    ["(*fc:s\\p{$sharp})",                  "${sharp_s}s",     '0,2'],

    # A complement takes one letter at a time. A longer fold takes none of
    # them away.
    ["(*fc:\\P{$fi})",                      'f',               '0,1'],
    ["(*fc:\\P{$fi})",                      'fi',              'no'],
    ["(*fc:\\P{$fi}i)",                     "\x{FB01}",        '0,1'],
    ["(*fc:[^\\p{$fi}]i)",                  "\x{FB01}",        '0,1'],
    ["(*fc:(?[ !\\p{$fi} ])i)",             "\x{FB01}",        '0,1'],
    ["(*fc:[^\\p{$some}])",                 'a',               'no'],

    # Outside of it
    ["\\p{$fi}",                            'fi',              'no'],
    ["\\p{$fi}",                            "\x{FB01}",        '0,1'],
    ["\\p{$sharp}",                         'ss',              'no'],
    ["\\p{$sharp}",                         "\x{1E9E}",        '0,1'],

    # Under /aa only a fold without ASCII letters is taken
    ["(?iiaa:(*fc:\\p{$fi}))",              'fi',              'no'],
    ["(?iiaa:(*fc:\\p{$fi}))",              "\x{FB01}",        '0,1'],
    ["(?iiaa:(*fc:\\p{$sharp}))",           'ss',              'no'],
    ["(?iiaa:(*fc:\\p{$sharp}))",           "\x{17F}\x{17F}",  '0,2'],
    ["(?iiaa:(*fc:\\p{$alpha}))",           "\x{3B1}\x{3B9}",  '0,2'],
    ["(*fc:\\p{$alpha})",                   "\x{3B1}\x{3B9}",  '0,2'],

    # Without full folding there is no longer fold
    ["(?^i:(*fc:\\p{$fi}))",                'fi',              'no'],
    ["(?^:(*fc:\\p{$fi}))",                 'fi',              'no'],

    # The characters without a name can be found together with others
    ['(*fc:\p{na=/^$|^LATIN SMALL LIGATURE FI$/})', 'fi',      '0,2'],
    ['(*fc:\p{na=/^$|^LATIN SMALL LIGATURE FI$/})', "\x{E000}", '0,1'],
) {
    my ($pattern, $subject, $want) = @$case;
    for my $wide (0, 1) {
        utf8::upgrade($subject) if $wide;
        my $got = $subject =~ /(?ii)^$pattern$/ ? "$-[0],$+[0]" : 'no';
        push @failed, "$pattern on " . sprintf("%vX", $subject)
                      . " (upgraded=$wide): got $got, expected $want\n"
            if $got ne $want;
    }
}

# In a lookbehind the test for one letter of a fold counts as a third of a
# character, and a wildcard is one, whatever it finds. So two of them fit
# before the end of "x", and the (*COMMIT) is reached. A class of written
# members has the length of its members.
for my $case (
    ['\p{na=/^LATIN SMALL LIGATURE FFI$/}',         0],
    ['\p{na=/^LATIN SMALL LIGATURE FF[IL]$/}',      0],
    ['\p{na=/^DIGIT ONE$/}',                        0],
    ['[\p{na=/^DIGIT ONE$/}]',                      0],
    ['[2\p{na=/^DIGIT ONE$/}]',                     0],
    ['(?[ \p{na=/^LATIN SMALL LIGATURE FFI$/} ])',  0],
    ['\p{na=LATIN SMALL LIGATURE FFI}',             1],
    ['[\x{FB03}]',                                  1],
    ['\p{na=DIGIT ONE}',                            1],
) {
    my ($set, $want) = @$case;
    my $got = 'x' =~ /(?ii)(?<=(*COMMIT)(*fc:$set{2}))|\z/ ? 1 : 0;
    push @failed, "the length of $set: got $got, expected $want\n"
        if $got != $want;
}
print @failed ? @failed : "ok\n";
PROG
}

# Elsewhere a name wildcard tests a whole character, also if it finds only one.
# Written or named by itself, that character is a letter, which can be a part
# of a longer fold.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    local $ENV{PERL_FOLD_II} = 1;
    fresh_perl_is(<<'PROG', "ok\n", {},
use strict;
use warnings;
no warnings 'experimental::uniprop_wildcards';
my $s = 'na=/^LATIN SMALL LETTER S$/';
my $sk = 'na=/^LATIN SMALL LETTER [SK]$/';
my $long_s = 'na=/^LATIN SMALL LETTER LONG S$/';
my $diaeresis = 'na=/^COMBINING DIAERESIS$/';
my $sharp_s = chr utf8::unicode_to_native(0xDF);
my @failed;
for my $case (
    # One character found, in each place that a property can have
    ["s\\p{$s}",                            $sharp_s,          'no'],
    ["\\p{$s}s",                            "\x{1E9E}",        'no'],
    ["s[\\p{$s}]",                          $sharp_s,          'no'],
    ["s[k\\p{$s}]",                         $sharp_s,          'no'],
    ["s[^\\P{$s}]",                         $sharp_s,          'no'],
    ["s(?[ \\p{$s} ])",                     $sharp_s,          'no'],
    ["s\\p{$long_s}",                       $sharp_s,          'no'],
    ["\\x{3B9}\\p{$diaeresis}\\x{301}",     "\x{390}",         'no'],
    ["\\x{3B9}[x\\p{$diaeresis}]\\x{301}",  "\x{390}",         'no'],

    # It still folds
    ["s\\p{$s}",                            'sS',              '0,2'],
    ["s\\p{$s}",                            "s\x{17F}",        '0,2'],
    ["s[\\p{$s}]",                          'sS',              '0,2'],
    ["(?i:\\p{$s})",                        "\x{17F}",         '0,1'],
    ["\\P{$s}",                             'S',               'no'],
    ["(?aa:\\p{$s})",                       "\x{17F}",         'no'],

    # Several found
    ["s\\p{$sk}",                           $sharp_s,          'no'],
    ["s\\p{$sk}",                           "s\x{212A}",       '0,2'],

    # The letter that it names, and one written beside it
    ['s\p{na=LATIN SMALL LETTER S}',        $sharp_s,          '0,1'],
    ['s[\p{na=LATIN SMALL LETTER S}]',      $sharp_s,          '0,1'],
    ['\x{3B9}\p{na=COMBINING DIAERESIS}\x{301}', "\x{390}",    '0,1'],
    ["s[s\\p{$s}]",                         $sharp_s,          '0,1'],

    # The characters without a name can be found together with others
    ['(?i:\p{na=/^$|^LATIN SMALL LETTER A$/})', 'A',           '0,1'],
    ['\p{na=/^$|^LATIN SMALL LETTER A$/}',  "\x{E000}",        '0,1'],
) {
    my ($pattern, $subject, $want) = @$case;
    for my $wide (0, 1) {
        utf8::upgrade($subject) if $wide;
        my $got = $subject =~ /(?iiu)^$pattern$/ ? "$-[0],$+[0]" : 'no';
        push @failed, "$pattern on " . sprintf("%vX", $subject)
                      . " (upgraded=$wide): got $got, expected $want\n"
            if $got ne $want;
    }
}

# Two whole characters do not fit before the end of "x", so a lookbehind for
# them does not run its (*COMMIT). Two letters can be in one character, if the
# rules are those of Unicode.
for my $case (
    ["\\p{$s}\\p{$s}",                      1],
    ["s\\p{$s}",                            1],
    ["[\\p{$s}]\\p{$s}",                    1],
    ["\\p{$sk}\\p{$sk}",                    1],
    ['ss',                                  0],
) {
    my ($body, $want) = @$case;
    utf8::upgrade(my $subject = 'x');
    my $got = $subject =~ /(?ii)(?<=(*COMMIT)$body)|\z/ ? 1 : 0;
    push @failed, "the length of $body: got $got, expected $want\n"
        if $got != $want;
}
print @failed ? @failed : "ok\n";
PROG
                  "name wildcards for one character with PERL_NUREX=$nurex");
}

done_testing();
