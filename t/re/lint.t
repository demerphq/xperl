#!./perl

# What "use re 'strict'" and "use re 'lint'" say of a pattern that is a likely
# mistake, and what they leave alone.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib', '../ext/re');
    skip_all_if_miniperl("no dynamic loading on miniperl, no re");
}

use strict;
use warnings;

my %level = (
    default => "",
    strict  => "no warnings 'experimental::re_strict'; use re 'strict';",
    lint    => "use re 'lint';",
);

# Selects one of the compilers, or the default one if it is empty
our $compiler = "";

# Returns '-' if the pattern compiles in silence at this level, 'w' if it warns
# and 'e' if it is refused, and the text of the messages.
sub outcome {
    my ($level, $pattern) = @_;

    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my $compiled = eval "use warnings; $compiler $level{$level} qr/\$pattern/; 1";

    return ("e", $@) if ! $compiled;
    return @warnings ? ("w", join "", @warnings) : ("-", "");
}

# Each test is a pattern and three letters for what outcome() returns by
# default, under 'strict' and under 'lint'.  Then comes text that is in the
# messages of each level that has any, and an error must have a marker for the
# place in the pattern or the whole pattern after it.  A last field names the
# levels that don't do this yet.
sub check {
    my ($title, @tests) = @_;

    note($title);
    for (@tests) {
        my ($pattern, $want, $text, $todo) = @$_;
        my %want;
        @want{qw(default strict lint)} = split //, $want;

        for my $level (qw(default strict lint)) {
            local $::TODO = "not so yet"
                if $todo && $todo =~ /\b$level\b/;

            my ($got, $message) = outcome($level, $pattern);
            $got .= " and says $message"
                if    $got ne '-'
                   && $message !~ ($got eq 'e' ? qr{\Q$text\E.*(?:<-- HERE| in regex m/)}
                                               : qr/\Q$text\E/);
            my $shown = $pattern =~ s/\n/\\n/gr;
            $shown =~ s/([^ -~])/sprintf "\\x{%x}", ord $1/ge;
            is($got, $want{$level}, "$level: $shown");
        }
    }
}

# The same with each compiler, whatever the default one is
sub check_both {
    my ($title, @tests) = @_;

    for ("no re 'nurex';", "use re 'nurex';") {
        $compiler = $_;
        check("$title, with $compiler", @tests);
    }
    $compiler = "";
}

check("a backslash and a letter without a meaning",
    [ '\y',      'wee', 'Unrecognized escape \y' ],
    [ '\y{2}',   'wee', 'Unrecognized escape \y' ],
    [ 'ab\y',    'wee', 'Unrecognized escape \y' ],
    [ '^*\y',    'wee', 'Unrecognized escape \y' ],
    [ '[\y]',    'wee', 'Unrecognized escape \y' ],
    [ '\\\\y',   '---' ],
    [ '\-',      '---' ],
);

{
    $compiler = "use re 'nurex';";
    for my $case (
        [strict => '\p{gc=/\y/}', 'Unrecognized escape'],
        [lint   => '\p{gc=/\y/}', 'Unrecognized escape'],
        [lint   => '\p{name=/\y/}', 'Unrecognized escape'],
        [lint   => '\p{sc=/yi|yi/}', 'Alternative is the same'],
        [lint   => '\p{sc=/^y|z/}', 'Only the first alternative is anchored'],
    ) {
        my ($level, $pattern, $text) = @$case;
        my ($result, $message) = outcome($level, $pattern);
        is($result, 'e', "$level refuses $pattern");
        like($message, qr/\Q$text\E/, "$level explains the refusal of $pattern");
    }
    $compiler = "";
}

check("a number without a digit",
    [ '\xg',     'wee', 'Non-hex character' ],
    [ '\x{}',    'wee', 'Empty \x{}' ],
    [ '\x{_}',   'wee', 'Empty \x{}' ],
);

check("a set, a sequence or nothing at an end of a range",
    [ '[a-\d]',                    'wee', 'False [] range "a-\d"' ],
    [ '[\d-z]',                    'wee', 'False [] range "\d-"' ],
    [ '[a-\N{PERL_EMPTY_STRING}]', 'wee', 'False [] range "a-' ],
    [ '[\N{PERL_EMPTY_STRING}-z]', 'wee', '' ],
    [ '[a\N{PERL_EMPTY_STRING}]',  'www', 'Ignoring zero length \N{}' ],
    [ '[\N{PERL_EMPTY_STRING}-]',  'www', 'Ignoring zero length \N{}' ],
    [ '[\d-]',                     '---' ],
);

check("a class that as a whole is a POSIX form",
    [ '[:alpha:]',  'wee', 'POSIX syntax [: :] belongs inside' ],
    [ '[:^alpha:]', 'wee', 'POSIX syntax [: :] belongs inside' ],
    [ '[:foo:]',    'wee', 'POSIX syntax [: :] belongs inside' ],
    [ '[.a.]',      'wee', 'POSIX syntax [. .] belongs inside' ],
    [ '[=a=]',      'wee', 'POSIX syntax [= =] belongs inside' ],
    [ '[[:alpha:]]', '---' ],
    [ '[:[:alpha:]]', '---' ],
);

check_both("nearly a POSIX form",
    [ '[[:alpha]]',    'wee', 'Assuming NOT a POSIX class since' ],
    [ '[[ALPHA:]]',    'wee', 'Assuming NOT a POSIX class since' ],
    [ '[[ :alpha:]]',  'wee', 'Assuming NOT a POSIX class since' ],
    [ '[[^:alpha:]]',  'wee', 'Assuming NOT a POSIX class since' ],
    [ '[alpha:]',      'wee', 'Assuming NOT a POSIX class since' ],
    [ '[[:alpha:]x[:digit]a]',
                       'wee', 'Assuming NOT a POSIX class since' ],
    [ '[[:alphabet]',  '---' ],
);

# The old compiler goes by how much of the text would have to be edited. Nurex
# has a rule. The whole class is a mistake if it is [:TEXT:], [.TEXT.] or
# [=TEXT=]. Otherwise there has to be the name of a POSIX class behind a '[',
# with a ':' before it or a ":]" after it.
{
    my $outside = 'belongs inside character classes';
    my $near = 'Assuming NOT a POSIX class since';

    # Another warning, about the ']' that is left over
    my $bracket = "Unescaped literal ']'";

    local $compiler = "no re 'nurex';";
    check("nearly a POSIX form, with the old compiler",
        [ '[^:alpha:]',        'wee', "POSIX syntax [: :] $outside" ],
        [ '[:alpha]',          'wee', "POSIX syntax [: :] $outside" ],
        [ '[:ALpha]',          'wee', "POSIX syntax [: :] $outside" ],
        [ '[:alpha[:digit:]]', 'wee', "POSIX syntax [: :] $outside" ],
        [ '[:alpha42]',        '---' ],
        [ '[:[x:]',            '---' ],
        [ '[\[:alpha]',        'www', $near ],
        [ '[.].]',             'www', "POSIX syntax [. .] $outside" ],
        [ '[=]=]',             'www', "POSIX syntax [= =] $outside" ],
        [ '[;upper;]',         'wee', "POSIX syntax [; ;] $outside" ],
        [ '[;;]',              'wee', "POSIX syntax [; ;] $outside" ],
        [ '[foo:alpha]',       'www', $near ],
        [ '[[=alpha]',         'www', $near ],
        [ '[[=alpha]]',        'www', $near ],
        [ '[[alpha]',          'www', $near ],
    );

    $compiler = "use re 'nurex';";
    check("the whole class is a POSIX form, with nurex",
        [ '[:[x:]',            'wee', "POSIX syntax [: :] $outside" ],
        [ '[:[=x:]',           'wee', "POSIX syntax [: :] $outside", 'strict lint' ],
        [ '[: alpha:]',        'wee', "POSIX syntax [: :] $outside" ],
        [ '[:alpha :]',        'wee', "POSIX syntax [: :] $outside" ],
        [ '[:\d:]',            'wee', "POSIX syntax [: :] $outside" ],
        [ '[::]',              'wee', "POSIX syntax [: :] $outside" ],
        [ '[:alpha:]\x{100}',  'wee', "POSIX syntax [: :] $outside" ],
        [ '(?xx)[:alpha:]',    'wee', "POSIX syntax [: :] $outside" ],
        [ '(?xx)[ :foo:]',     '---' ],
        [ '[^:foo:]',          '---' ],
        [ '[:]',               '---' ],
        [ '[.foo:]',           '---' ],

        # The first ']' ends the class or the POSIX class in it
        [ '[.].]',             '-ww', $bracket, 'default strict lint' ],
        [ '[=]=]',             '-ww', $bracket, 'default strict lint' ],
        [ '[:a[:digit:]]',     '---' ],
        [ '[:a[:digit:]:]',    '---' ],
        [ '[:\]:]',            '---' ],
        [ '[;upper;]',         '---', undef, 'default strict lint' ],
        [ '[;;]',              '---', undef, 'default strict lint' ],
        [ '[;;]\x{100}',       '---', undef, 'default strict lint' ],
    );
    check("nearly a POSIX form, with nurex",
        [ '[:alpha]',          'wee', $near, 'default strict lint' ],
        [ '[:ALpha]',          'wee', $near, 'default strict lint' ],
        [ '[:alpha42]',        'wee', $near, 'default strict lint' ],
        [ '[:alpha:42]',       'wee', $near, 'default strict lint' ],
        [ '[^:alpha:]',        'wee', $near, 'default strict lint' ],
        [ '[ ^:^ alpha]',      'wee', $near ],
        [ '[:alpha[:digit:]]', 'wee', $near, 'default strict lint' ],
        [ '[\\\\[:alpha]',     'wee', $near ],
        [ '[!-[:alpha]',       'wee', $near ],
        [ '[:alpha\d]',        'wee', $near, 'default strict lint' ],
        [ '[:alpha]\x{100}',   'wee', $near, 'default strict lint' ],
        [ '(?xx)[ : alpha ]',  'wee', $near, 'default strict lint' ],
        [ '[:alpha\p{IsNotThereYet}]', 'wee', $near, 'default strict lint' ],
        [ '[x[:alpha\p{IsNotThereYet}]', 'wee', $near ],

        # An escaped '[' begins nothing
        [ '[\[:alpha]',        '---', undef, 'default strict lint' ],
        [ '[\[alpha:]',        '---', undef, 'default strict lint' ],

        # Only a ':' counts, and only next to the name
        [ '[foo:alpha]',       '---', undef, 'default strict lint' ],
        [ '[foo:alpha:]',      '---', undef, 'default strict lint' ],
        [ '[[=alpha]',         '---', undef, 'default strict lint' ],
        [ '[[=alpha]]',        '-ww', $bracket, 'default strict lint' ],
        [ '[[.alpha]]',        '-ww', $bracket, 'default strict lint' ],
        [ '[[alpha]',          '---', undef, 'default strict lint' ],
        [ '[[;alpha;]]',       '-ww', $bracket, 'default strict lint' ],
        [ '[[alpha :]]',       '-ww', $bracket, 'default strict lint' ],

        # A name has to be a whole word, and to be right
        [ '[[:alhpa]]',        '-ww', $bracket, 'default strict lint' ],
        [ '[:alphax]',         '---', undef, 'default strict lint' ],
        [ '[xalpha:]',         '---', undef, 'default strict lint' ],
        [ '[[: a l p h a]]',   '-ww', $bracket, 'default strict lint' ],
        [ "[:\xa0alpha]",      '---', undef, 'default strict lint' ],
    );
    check("nearly a POSIX form in a set, with nurex",
        [ '(?[ [:alpha] ])',   'eee', 'Malformed POSIX class in regex set' ],
        [ '(?[ [[:ALPHA]] ])', 'eee', 'Malformed POSIX class in regex set' ],
        [ '(?[ [[=alpha]] ])', 'eee', q{Unexpected ']' with no following ')'} ],
        [ '(?[ [[=alpha] ])',  '---', undef, 'default strict lint' ],
        [ '(?[ [[alpha] ])',   '---', undef, 'default strict lint' ],
        [ '(?[ [[:alhpa] ])',  '---', undef, 'default strict lint' ],
        [ '(?[ [;upper;] ])',  '---', undef, 'default strict lint' ],
        [ '(?[ [\[:alpha] ])', '---', undef, 'default strict lint' ],
    );
}

# In a set expression the old compiler takes it as a list of characters
{
    my $pattern = '(?[ [:word] ])';

    local $compiler = "no re 'nurex';";
    check("nearly a POSIX form in a set, with the old compiler",
        [ $pattern, 'wee', 'Assuming NOT a POSIX class since' ]);

    $compiler = "use re 'nurex';";
    check("nearly a POSIX form in a set, with nurex",
        [ $pattern, 'eee', 'Malformed POSIX class in regex set' ]);
}

check("a { that could be meant as a quantifier",
    [ 'a{b',   'wee', 'Unescaped left brace in regex is' ],
    [ '(?:){', 'wee', 'Unescaped left brace in regex is' ],
    [ '{b{c',  'wee', 'Unescaped left brace in regex is' ],
    [ 'a\{b',  '---' ],
);

check("a least count above the greatest",
    [ 'a{3,1}',  'wee', q/Quantifier {n,m} with n > m can't match/ ],
    [ 'a{1,0}?', 'wee', q/Quantifier {n,m} with n > m can't match/ ],
    [ 'a{1,3}',  '---' ],
);

check("a modifier that belongs on the operator",
    [ '(?g)a',   'wee', 'Useless (?g) - use /g modifier' ],
    [ '(?-g)a',  'wee', "Useless (?-g) - don't use /g modifier" ],
    [ '(?c)a',   'wee', 'Useless (?c) - use /gc modifier' ],
    [ '(?-c)a',  'wee', "Useless (?-c) - don't use /gc modifier" ],
    [ '(?o)a',   'wee', 'Useless (?o) - use /o modifier' ],
    [ '(?-o)a',  'wee', "Useless (?-o) - don't use /o modifier" ],
    [ '(?ig:a)', 'wee', 'Useless (?g) - use /g modifier' ],
    [ '(?^g:a)', 'wee', 'Useless (?g) - use /g modifier' ],
    [ '(?-p)a',  'wee', 'Useless use of (?-p)' ],
    [ '(?i-s)a', '---' ],
);

# It works in the pattern too, for all of it, so 'strict' only warns
{
    my $text = '(?p) in the pattern - use the /p modifier';
    check("the modifier p, which is for the whole pattern",
        [ '(?p)a',         '-we', $text ],
        [ '(?p:a)',        '-we', $text ],
        [ '(?p-i)a',       '-we', $text ],
        [ '(?pp)a',        '-we', $text ],
        [ '(?ip)a',        '-we', $text ],
        [ '(?xp:a)',       '-we', $text ],
        [ '(?up:a)',       '-we', $text ],
        [ '(?^p)a',        '-we', $text ],
        [ '(?^ip:a)',      '-we', $text ],
        [ '(?^pp:a)',      '-we', $text ],
        [ '(?pmsixxn:a)',  '-we', $text ],
        [ '(?aaapmsixxn:a)', 'eee', 'Regexp modifier "a" may appear' ],
        [ '(?gp)a',        'wee', 'Useless (?g) - use /g modifier' ],
        [ '(?^dp:a)',      'eee', 'Sequence (?^d...) not recognized' ],

        # What perl writes for a qr//p
        [ '(?^p:a)',       '---' ],
        [ '(?^pi:a)',      '---' ],
        [ '(?^up:a)',      '---' ],
        [ '(?^aap:a)',     '---' ],
        [ '(?^lp:a)',      '---' ],
        [ '(?upmsixxn:a)', '---' ],
        [ '(?upmsiixxn:a)', '---' ],
    );

    # Each qr//p that there can be, as an object and as its text
    note("a qr//p in another pattern");
    for my $level (qw(strict lint)) {
        my @wrong;
        for my $charset ('', qw(d u l a aa)) {
            for my $set (0 .. 15) {
                for my $x ('', 'x', 'xx') {
                    my $flags = join "", $x, $charset,
                        map { $set & (1 << $_) ? (qw(m s i n))[$_] : '' } 0 .. 3;
                    my $qr = eval "qr/a/p$flags" or die $@;
                    for my $inner ($qr, "$qr") {
                        for my $pattern ($inner, "b${inner}c") {
                            my ($got, $message) = outcome($level, $pattern);
                            push @wrong, "$pattern: $message" if $got ne '-';
                        }
                    }
                }
            }
        }
        is("@wrong", "", "$level: perl's own p is let be");
    }
}

{
    my $text = 'Code point 0x80000000 is not Unicode, requires a Perl extension';
    check("a number that only Perl has a character for",
        [ '\x{80000000}',        'wee', $text ],
        [ 'a\x{80000000}',       'wee', $text ],
        [ '\o{20000000000}',     'wee', $text ],
        [ '\N{U+80000000}',      'wee', $text ],
        [ '[\x{80000000}]',      'wee', $text ],
        [ '[^\N{U+80000000}]',   'wee', $text ],
        [ '[a-\x{80000000}]',    'wee', $text ],
        [ '(?[ \x{80000000} ])', 'wee', $text ],
        [ '\x{10FFFF}',          '---' ],
    );
}

# What follows can be what was meant, and is only suspicious.  It is an error
# just under 'lint'.

check("a { with nothing before it that could be repeated",
    [ '{b',         '-we', 'Unescaped left brace in regex is' ],
    [ '{2}',        '-we', 'Unescaped left brace in regex is' ],
    [ 'a|{b',       '-we', 'Unescaped left brace in regex is' ],
    [ '^{b',        '-we', 'Unescaped left brace in regex is' ],
    [ 'a+{b',       '-we', 'Unescaped left brace in regex is' ],
    [ '({b)',       '-we', 'Unescaped left brace in regex is' ],
    [ 'a{2}(?#c){b', '-we', 'Unescaped left brace in regex is' ],
    [ '\{b',        '---' ],
    [ '[{]b',       '---' ],
);

{
    my $text = q/terminates \x early.  Resolved as "\x06/;
    check("a hexadecimal number of one digit",
        [ '\x6z',     'wwe', "Non-hex character 'z' $text" ],
        [ '\x6z*',    'wwe', "Non-hex character 'z' $text" ],
        [ 'a\x6]',    'wwe', "Non-hex character ']' $text" ],
        [ '[\x6]',    'wwe', "Non-hex character ']' $text" ],
        [ '[\x6-\x7a]', 'wwe', "Non-hex character '-' $text" ],
        [ '\x6',      '-we', 'Only one digit after \x' ],
        [ 'a\x6',     '-we', 'Only one digit after \x' ],
        [ '\x06z',    '---' ],
        [ '\x{6}z',   '---' ],

        # Here there is no digit, or something else between the braces
        [ '\x{6z}',   'eee', 'Non-hex character' ],
        [ '[\xg]',    'wee', 'Non-hex character' ],
        [ '\x',       'wee', 'Empty \x' ],

        # (?[ ]) needs two digits at every level
        [ '(?[ \x6 ])',     'eee', 'Non-hex character' ],
        [ '(?[ [\x6] ])',   'eee', 'Non-hex character' ],
        [ '(?[ [\xabc] ])', 'eee', 'Use \x{...} for more than two hex' ],
    );
}

check("an octal number that ends at an 8 or a 9",
    [ '\18',   'wwe', q/Non-octal character '8' terminates \0 early/ ],
    [ '\08',   'wwe', q/Non-octal character '8' terminates \0 early/ ],
    [ 'a\019', 'wwe', q/Non-octal character '9' terminates \0 early/ ],
    [ '\0128', '--e', 'Use \o{...} for an octal number' ],
    [ '\o{1}8', '---' ],
);

check("a Unicode boundary where the rules are those of ASCII",
    [ '(?a)\b{wb}',    'wwe', q/Using \/u for '\b{wb}' instead of \/a/ ],
    [ '(?aa)\B{gcb}',  'wwe', q/Using \/u for '\B{gcb}' instead of \/aa/ ],
    [ '(?a:\b{ sb })', 'wwe', 'Using /u for' ],
    [ '(?a)\b',        '---' ],
    [ '\b{lb}',        '---' ],
);

check("what is a comment under /xx elsewhere, in a class",
    [ '(?xx)[a#]',     'wwe', q/Use of unescaped '#' in [] is deprecated/ ],
    [ "(?xx)[a\nb]",   'wwe', 'Use of literal vertical space in [] is' ],
    [ '(?xx)[a\#]',    '---' ],
    [ '(?x)[a#]',      '---' ],
);

check("an underscore that is not between two digits",
    [ '\x{41_}',    'wwe', 'Misplaced _ in \x{}' ],
    [ '\x{_41}',    'wwe', 'Misplaced _ in \x{}' ],
    [ '\x{ 4__1 }', 'wwe', 'Misplaced _ in \x{}' ],
    [ '\o{10__1}',  'wwe', 'Misplaced _ in \o{}' ],
    [ '[\x{41_}]',  'wwe', 'Misplaced _ in \x{}' ],
    [ '[\o{_101}]', 'wwe', 'Misplaced _ in \o{}' ],
    [ '\x{4_1}',    '---' ],
    [ '\o{10_1}',   '---' ],
);

{
    my $text = 'is not Unicode, may not be portable';
    check("a number above those of Unicode",
        [ '\x{110000}',        '--e', "Code point 0x110000 $text" ],
        [ 'a\x{7FFFFFFF}',     '--e', "Code point 0x7FFFFFFF $text" ],
        [ '\o{4200000}',       '--e', "Code point 0x110000 $text" ],
        [ '\N{U+110000}',      '--e', "Code point 0x110000 $text" ],
        [ '[\x{110000}]',      '--e', "Code point 0x110000 $text" ],
        [ '[^\N{U+110000}]',   '--e', "Code point 0x110000 $text" ],
        [ '[\x{100}-\x{110000}]', '--e', "Code point 0x110000 $text" ],
        [ '(?[ \x{110000} ])', '--e', "Code point 0x110000 $text" ],
        [ '(?[ [\x{110000}] ])', '--e', "Code point 0x110000 $text" ],
        [ '\x{10FFFF}',        '---' ],
        [ '(?[ ! [a] ])', '---' ],
    );
}

{
    my $text = q/in \p{} or \P{} is deprecated because:/;
    check("a property that Unicode advises against",
        [ '\p{Hyphen}',         'wwe', "Use of 'Hyphen' $text" ],
        [ '\P{ Hyphen }',       'wwe', "Use of 'Hyphen' $text" ],
        [ '[a\p{^lb=sg}]',      'wwe', "Use of 'lb=sg' $text" ],
        [ '(?[ \p{Hyphen} ])', 'wwe', "Use of 'Hyphen' $text" ],
        [ '\p{Dash}',           '---' ],
        [ '\p{lb=HY}',          '---' ],
    );
}

{
    $compiler = "use re 'nurex';";
    check("deprecated property values selected by a wildcard",
        [ '\p{Hyphen=/^N$/}', 'wwe', 'is deprecated because:' ],
        [ '\p{lb=/^S/}',     'wwe', 'is deprecated because:' ],
        [ '\p{lb=/^SP$/}',   'www', 'wildcards feature is experimental' ],
    );
    $compiler = "";
}

{
    my $many = 'matches null string many times';
    my $once = 'Quantifier unexpected on zero-length expression';
    check("a repeat of what can only match the empty string",
        [ '^*',           'wwe', "^* $many" ],
        [ '\b+a',         'wwe', "\\b+ $many" ],
        [ '(?:^|$)*',     'wwe', "(?:^|\$)* $many" ],
        [ '(?:a{0})+',    'wwe', "(?:a{0})+ $many" ],
        [ 'a(^)*',        'wwe', "(^)* $many" ],
        [ '(?=a){2}',     'wwe', $once ],
        [ '(?!a){1,3}b',  'wwe', $once ],
        [ '(?:\b){0}a',   'wwe', $once ],

        # Whether the assertion holds can be seen in the capture group
        [ '(?=(a)){2}',   '---' ],
        [ '(?=(a))?',     '---' ],

        # Can match something
        [ '(?:^|a)*',     '---' ],
        [ '(?:a?)*',      '---' ],
        [ '(a)\1*',       '---' ],
        [ '(a)(?1)*',     '---' ],
    );
}

{
    my $text = 'Useless use of greediness modifier';
    check_both("a modifier of a quantifier that has only one count",
        [ 'a{2}?',        'wwe', "$text '?'" ],
        [ '(?i:s{2}?)',   'wwe', "$text '?'" ],
        [ '(?:a|b){2,2}?', 'wwe', "$text '?'" ],
        [ 'a{2}+',        '--e', "$text '+'" ],
        [ '.{2,2}+b',     '--e', "$text '+'" ],
        [ '[ab]{2}+',     '--e', "$text '+'" ],
        [ '\d{ 2 }+',     '--e', "$text '+'" ],
        [ '(?:ab){2}+',   '--e', "$text '+'" ],
        [ '((?<n>a)\w){2}+', '--e', "$text '+'" ],

        # Of a conditional only one alternative is tried
        [ '(?(1)a|b){2}+',        '--e', "$text '+'" ],
        [ '(a)(?(1)a|b){2}+',     '--e', "$text '+'" ],
        [ '(a)(?(1)a){2}+',       '--e', "$text '+'" ],
        [ '(?(?=a|ab)a|b){2}+',   '--e', "$text '+'" ],
        [ '(?(R)a|b){2}+',        '--e', "$text '+'" ],
        [ '(a)(?(1)a|b??){2}+',   '---' ],
        [ '(a)(?(1)(?:a|ab)|b){2}+', '---' ],

        # These keep to the first way that they find
        [ '(?>a|ab){2}+',         '--e', "$text '+'" ],
        [ '(?:a*+b){2}+',         '--e', "$text '+'" ],
        [ '(?:(?=a|b)\w){2}+',    '--e', "$text '+'" ],
        [ '(*asr:a|ab){2}+',      '--e', "$text '+'" ],
        [ '(?>a(?1)){2}+(b)',     '---' ],
        [ '(?>a(*PRUNE)b){2}+',   '---' ],

        [ '(a)\1{2}+',            '--e', "$text '+'" ],
        [ '(?:\ba){2}+',          '--e', "$text '+'" ],
        [ '(?:a(?:)){2}+',        '--e', "$text '+'" ],
        [ '(?:a(?(DEFINE)(b|c))){2}+', '--e', "$text '+'" ],
        [ '(*sr:ab){2}+',         '--e', "$text '+'" ],
        [ '\R{2}+',               '--e', "$text '+'" ],
        [ '\X{2}+',               '--e', "$text '+'" ],
        [ '\N{U+61.62}{2}+',      '--e', "$text '+'" ],
        [ '(?[ [ab] ]){2}+',      '--e', "$text '+'" ],
        [ '(*sr:a|ab){2}+',       '---' ],
        [ '(?|(a)|(ab)){2}+',     '---' ],

        # Each sequence in a class is a way of its own
        [ '[\N{U+61.62}]{2}+',    '--e', "$text '+'" ],
        [ '[\N{U+61.62}a]{2}+',   '---' ],
        [ '[\N{U+61.62}\d]{2}+',  '---' ],
        [ '[\N{U+61.62}\N{U+61.63}]{2}+', '---' ],
        [ '(?[ [a] + \N{U+61.62} ]){2}+', '---' ],

        # but one that is written twice is still one way
        [ '[\N{U+61.62}\N{U+61.62}]{2}+',  '--e', "$text '+'" ],
        [ '[\N{U+61.62}\N{U+61.62}c]{2}+', '---' ],
        [ '[\p{na=KEYCAP DIGIT ONE}\N{U+31.FE0F.20E3}]{2}+', '--e', "$text '+'" ],

        # The complement of a sequence is one way, apart from the other members
        [ '[\P{na=KEYCAP DIGIT ONE}]{2}+', '--e', "$text '+'" ],
        [ '[\P{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT ONE}]{2}+', '--e', "$text '+'" ],
        [ '[\P{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT TWO}]{2}+', '---' ],
        [ '[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}]{2}+', '---' ],
        [ '[\P{na=KEYCAP DIGIT ONE}a]{2}+', '---' ],

        # and [^\P{}] is one way too
        [ '[^\P{na=KEYCAP DIGIT ONE}]{2}+', '--e', "$text '+'" ],

        # In a (?[ ]) all the single characters are one way
        [ '(?[ [\P{na=KEYCAP DIGIT ONE}] ]){2}+', '--e', "$text '+'" ],
        [ '(?[ [\P{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT ONE}] ]){2}+', '--e', "$text '+'" ],
        [ '(?[ [\P{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT TWO}] ]){2}+', '--e', "$text '+'" ],

        # In a (?[ ]) these are the sequences that the operators leave, and one
        # way for the single characters if the operands give it such a part,
        # even if no character is left in that
        [ '(?[ [\N{U+61.62}] + [c] ]){2}+',  '---' ],
        [ '(?[ [\N{U+61.62}] - [c] ]){2}+',  '--e', "$text '+'" ],
        [ '(?[ [\N{U+61.62}c] - [c] ]){2}+', '---' ],
        [ '(?[ [\N{U+61.62}c] & [c] ]){2}+', '--e', "$text '+'" ],
        [ '(?[ [c] - [\N{U+61.62}] ]){2}+',  '--e', "$text '+'" ],
        [ '(?[ ![\N{U+61.62}] ]){2}+',       '--e', "$text '+'" ],
        [ '(?[ [\N{U+61.62}\N{U+63.64}] ]){2}+',     '---' ],
        [ '(?[ [\N{U+61.62}] + [\N{U+63.64}] ]){2}+', '---' ],

        # The same where one operand is the result of another operator
        [ '(?[ ([c] - [c]) + [\N{U+61.62}] ]){2}+', '---' ],
        [ '(?[ ([\N{U+61.62}] & [c]) + [\N{U+61.62}] ]){2}+', '--e', "$text '+'" ],
        [ '(?[ [\N{U+61.62}] ^ [c] ]){2}+',  '---' ],
        [ '(?[ !![\N{U+61.62}] ]){2}+',      '--e', "$text '+'" ],
        [ '(?[ ![\N{U+61.62}\N{U+63.64}] ^ ![\N{U+63.64}] ]){2}+', '--e', "$text '+'" ],

        # A set has a sequence only once
        [ '(?[ [\N{U+61.62}\N{U+61.62}] ]){2}+',  '--e', "$text '+'" ],
        [ '(?[ [\N{U+61.62}\N{U+61.62}c] ]){2}+', '---' ],
        [ '(?[ [\N{U+61.62}\N{U+61.62}\N{U+61.63}] ]){2}+', '---' ],

        # No sequence of the operands is left here
        [ '(?[ [\N{U+61.62}\N{U+63.64}c] & [c] ]){2}+', '--e', "$text '+'" ],
        [ '(?[ ![\N{U+61.62}\N{U+63.64}] ]){2}+',       '--e', "$text '+'" ],

        # Here a '+' keeps a shorter or another match from being tried
        [ '(?:a|ab){2}+', '---' ],
        [ '(?:a*b?){2}+', '---' ],
        [ '(?:ab??){2}+', '---' ],

        # Under /i one character can match a part of what another one does
        [ '(?i)s{2}+',    '---' ],
        [ '(?i:s){2}+',   '---' ],
        [ '(?i:[s]){2}+', '---' ],
        [ '(?i:[^s]){2}+', '---' ],
        [ '(?i:(?[ [s] ])){2}+', '---' ],
        [ '(?[ (?^i:(?[ [s] ])) ]){2}+', '---' ],
        [ '(s)(?i:\1){2}+', '---' ],
        [ '(?i)\d{2}+',   '---' ],

        # That is not so for a class with nothing but such as \d in it
        [ '(?i:\d){2}+',  '--e', "$text '+'" ],
        [ '(?i:[\d]){2}+', '--e', "$text '+'" ],
        [ '(?i:.){2}+',   '--e', "$text '+'" ],

        [ 'a++',          '---' ],
        [ 'a{2,}+',       '---' ],
        [ 'a{1,2}?b',     '---' ],
        [ 'a{2}',         '---' ],
    );

    # A complement in a (?[ ]) can only have single characters in nurex, and
    # these are one way.  In the original compiler it is a negated set, and two
    # negations leave the sequences.
    for ([ '(?[ [\P{na=KEYCAP DIGIT ONE}\N{U+61.62}] ]){2}+',     'e', '-' ],
         [ '(?[ !![\N{U+61.62}c] ]){2}+',                         '-', 'e' ],
         [ '(?[ [\N{U+61.62}c] - ![\N{U+61.62}] ]){2}+',          'e', '-' ])
    {
        my ($pattern, @want) = @$_;
        for ("no re 'nurex';", "use re 'nurex';") {
            $compiler = $_;
            my ($got, $message) = outcome('lint', $pattern);
            is($got, shift @want, "lint: $pattern, with $compiler");
            like($message, qr{\Q$text '+'\E.*<-- HERE}, '... for its suffix')
                if $got eq 'e';
        }
    }
    $compiler = "";

    # These sets have nothing in them, and by default only one compiler warns of
    # that
    for ("no re 'nurex';", "use re 'nurex';") {
        $compiler = $_;
        for my $pattern ('(?[ [\N{U+61.62}] & [c] ]){2}+',
                         '(?[ \N{U+61.62} & \N{U+63.64} ]){2}+')
        {
            my ($got, $message) = outcome('lint', $pattern);
            is($got, 'e', "lint: $pattern, with $compiler");
            like($message, qr{\Q$text '+'\E.*<-- HERE}, '... for its suffix');
        }
    }
    $compiler = "";
}

{
    my $hex   = 'Use \x{...} for more than two hex characters';
    my $octal = 'Use \o{...} for an octal number with a digit after it';
    check("a digit after a number that is complete without it",
        [ '\0011',     '--e', $octal ],
        [ '\3334',     '--e', "\\3334 is" ],
        [ 'a\0019*',   '--e', $octal ],
        [ '[\0018]',   '--e', $octal ],
        [ '\x123',     '--e', $hex ],
        [ 'a\xabc',    '--e', $hex ],
        [ '[\x123]',   '--e', $hex ],
        [ '[\x02-\x045]', '--e', $hex ],
        [ '\o{1}1',    '---' ],
        [ '\x{12}3',   '---' ],
        [ '\001a',     '---' ],
        [ '\333',      '---' ],
        [ '\x12g',     '---' ],
        [ '(?x)\x12 3', '---' ],
        [ '(?x)\001 1', '---' ],
    );
}

{
    my $text = 'is a reference or an octal number, depending on the groups';
    check("two digits that can be a reference or a character",
        [ '\10',           '--e', "\\10 $text" ],
        [ 'a\11',          '--e', "\\11 $text" ],
        [ '\12+',          '--e', "\\12 $text" ],
        [ '\1234',         '--e', "\\1234 $text" ],
        [ '\128',          'wwe', '8' ],
        [ '(a)' x 12 . '\12', '--e', "\\12 $text" ],
        [ '(a)' x 12 . '\g12', '---' ],
        [ '(a)\1',         '---' ],
        [ '(a)\g{1}0',     '---' ],
        [ '\o{10}',        '---' ],
        [ '\010',          '---' ],

        # Three octal digits are how a character is written
        [ '\123',          '---' ],

        # These can't be octal
        [ '(a)' x 80 . '\80', '---' ],
    );
}

{
    my $text = 'is an octal number in a character class, not a reference';
    check("a number in a class that would be a reference elsewhere",
        [ '[\1]',      '--e', "\\1 $text" ],
        [ '(a)[^\1]',  '--e', "\\1 $text" ],
        [ '[\16\1]',   '--e', "\\16 $text" ],
        [ '[\001]',    '---' ],
        [ '[\o{1}]',   '---' ],
        [ '[\377]',    '---' ],

        # A 0 in front is never one of a reference
        [ '[\0]',      '---', '' ],
        [ '[\06]',     '---', '' ],
        [ '[\0005]',   '--e', 'with a digit after it' ],
        [ '[\18]',     'wwe', q/Non-octal character '8'/ ],
        [ '[\08]',     'wwe', q/Non-octal character '8'/ ],

        # A set has always wanted three digits
        [ '(?[ [\1] ])', 'eee', 'Need exactly 3 octal digits' ],
        [ '(?[ \07 ])',  'eee', 'Need exactly 3 octal digits' ],
    );
}

{
    my $text = q/Unescaped '-' between two members of a character class/;
    check("a - between two members of a class that is not a range",
        [ '[A-Z-0]',      '--e', $text ],
        [ '[a-c-e]',      '--e', $text ],
        [ '[^a-c-\d]',    '--e', $text ],
        [ '(?xx)[ a-c - e ]', '--e', $text ],
        [ '[A-Z0-]',      '---' ],
        [ '[-A-Z0]',      '---' ],
        [ '[^-A-Z0]',     '---' ],
        [ '[A-Z\-0]',     '---' ],
        [ '[a-c-]',       '---' ],
        [ '(?xx)[ a-c - ]', '---' ],
        [ '(?xx)[ - a ]', '---' ],
    );
}

{
    my $text = '\P{^...} is a double negation';
    check("a property that is negated twice",
        [ '\P{^L}',       '--e', $text ],
        [ '\P{ ^ L }',    '--e', $text ],
        [ '[a\P{^L}]',    '--e', $text ],
        [ '(?[ \P{^L} ])', '--e', $text ],
        [ '\P{L}',        '---' ],
        [ '\p{^L}',       '---' ],
        [ '[^\p{^L}]',    '---' ],
    );
}

check("what 'strict' refuses comes before what only 'lint' does",
    [ '{b\y',             'wee', 'Unrecognized escape \y' ],
    [ '\18[[:alpha]]',    'wee', 'Assuming NOT a POSIX' ],
    [ '\p{Hyphen}[a-\d]', 'wee', 'False [] range "a-\d"' ],
    [ '(?p)a(?-p)',       'wee', 'Useless use of (?-p)' ],
    [ '\x{4__1}\x{}',     'wee', 'Empty \x{}' ],
    [ '\x{110000}a{3,1}', 'wee', 'Quantifier {n,m} with n' ],
    [ '(?[ \x41 ])\y',    'wee', 'Unrecognized escape \y' ],
    [ '\x6z\y',           'wee', 'Unrecognized escape \y' ],
    [ '{b(',              'eee', 'Unmatched (' ],
    [ '{b(?<=a*)',        'eee', 'Lookbehind longer than' ],
);

{
    # To read the code in such a pattern, perl compiles it once more with "=" in
    # place of the code if it has to start over, as it does for the (?|...)
    my $pattern = '(??{"a"}){2}(?|b)';
    local $SIG{__WARN__} = sub { };     # The copy can still draw one
    ok(eval "no warnings; use re 'eval', 'lint'; qr/\$pattern/",
       "a repeat of code that is only known at run time")
        or diag($@);
}

# The numbers here are those of ASCII
if ($::IS_ASCII) {
    check("a character that has a plainer spelling",
        [ '\c;',         'wwe', '"\c;" is more clearly written simply as "\{"' ],
        [ '[\c!]',       'wwe', '"\c!" is more clearly written simply as "a"' ],
        [ '(?[ \x41 ])', 'wwe', '"\x41 " is more clearly written simply as "A"' ],
        [ '(?[ [\x{41}] ])',
                         'wwe', '"\x{41}" is more clearly written simply as "A"' ],
        [ '\c[',         '---' ],
        [ '\x41',        '---' ],
        [ '(?[ [A] ])',  '---' ],
    );

    my $text = 'Ranges of ASCII printables should be some subset of';
    check("a range from a capital to a small letter",
        [ '[A-z]',     '-we', $text ],
        [ '[^A-z]',    '-we', $text ],
        [ '[X-c0]',    '-we', $text ],
        [ '[\x41-z]',  '-we', $text ],
        [ '(?i)[A-z]', '-we', $text ],
        [ '[A-Za-z]',  '---' ],

        # These only warn
        [ '[0-A]',     '-ww', $text ],
        [ '[ -~]',     '-ww', $text ],
    );

    check("a range in (?[ ]) that is not what it looks like",
        [ '(?[ [A-z] ])',     'wwe', $text ],
        [ '(?[ [0-A] ])',     'wwe', $text ],
        [ '(?[ [\x41-Z] ])',  'wwe', $text ],
        [ '(?[ [\N{U+00}-\x01] ])',
                              'wwe', 'Both or neither range ends should be' ],
        [ '(?[ [A-Z] ])',     '---' ],
        [ '(?[ [a-z0-9] ])',  '---' ],
        [ '(?[ [\x01-\x09] ])', '---' ],
    );
}

# This has no match, but not for being empty.  There can be a warning.
for my $pattern ('[^\w\W]{2}', '(?[ [a] - [a] ]){2}b', '(?:[^\w\W]|^){2}',
                 '[^\w\W]+', '(?:[^\w\W])*b')
{
    my ($got) = outcome('lint', $pattern);
    isnt($got, 'e', "lint: $pattern");
}
is((outcome('lint', '(?=[^\w\W]){2}'))[0], 'e',
   'lint: a class in an assertion does not count');

check("a quantifier that only makes an assertion optional",
    [ '^?',           '--e', 'makes a zero-length expression optional' ],
    [ 'a\b?',         '--e', 'makes a zero-length expression optional' ],
    [ '(?=a)?',       '--e', 'makes a zero-length expression optional' ],
    [ '(?!a){0,3}?',  '--e', 'makes a zero-length expression optional' ],
    [ '(?:^|$)?b',    '--e', 'makes a zero-length expression optional' ],
    [ '(?x) $ ?',     '--e', 'makes a zero-length expression optional' ],
    [ '(?:(?(?=a)^|$))?', '--e', 'makes a zero-length expression optional' ],
    [ '(?m:^)?+',     '--e', 'makes a zero-length expression optional' ],

    # A capture is set or not, and what a call matches is not known
    [ '(?=(a))?',     '---' ],
    [ '()?',          '---' ],
    [ '(a)(?:(?1))?', '---' ],
    [ '((*PRUNE))?a', '---' ],
    [ '(?:(*PRUNE)|x)?a', '---' ],

    # A lookaround takes nothing, whatever a call in it matches
    [ '(?=(?1))?(a)', '--e', 'makes a zero-length expression optional' ],
    [ '(?>(*PRUNE))?a', '--e', 'makes a zero-length expression optional' ],

    [ '(?:^|a)?',     '---' ],
    [ '(?:\b\w)?',    '---' ],
    [ '(?:(a)\1)?',   '---' ],
);

# A verb or a code block takes nothing, though it does something.  Which
# warnings there are without 'lint' depends on the compiler, as does the text of
# the error for a verb.
{
    my $optional = 'Quantifier (?:makes a zero-length expression optional'
                 . '|unexpected on zero-length expression)';
    my $verdict = sub {
        my ($pattern) = @_;
        return eval "no warnings; use re 'eval', 'lint'; qr/\$pattern/; 1"
               ? "accepted" : $@;
    };

    note("an optional verb or code block");
    for my $body (qw[(*PRUNE) (*SKIP) (*THEN) (*COMMIT) (*ACCEPT) (*MARK:x)
                     (*FAIL:x) (*FAIL) (?{1}) (*{1}) (?:(?{1})) (?:(?{1})|\b)
                     (?=(?{1})) (?(?{1})\b) (?=(??{"a"}))])
    {
        for my $quantifier ('?', '??', '?+', '{,2}', '{0,3}?') {
            like($verdict->("$body${quantifier}a"), qr/^$optional.*<-- HERE/,
                 "lint: $body${quantifier}a");
        }
        like($verdict->("$body*a"),
             qr/^(?:$optional|.* matches null string many)/, "lint: $body*a");
    }

    # What these match is not known, or a capture tells if they were taken
    for my $pattern ('(??{"a"})?', '(**{"a"})?', '(?(?{1})x)?', '((?{1}))?a',
                     '(?=(?{1})(a))?a')
    {
        is($verdict->($pattern), "accepted", "lint: $pattern");
    }
}

my $eleven = '(a)' x 11;
check("two alternatives that are the same",
    [ 'a|b|a',             '--e', 'the same as an earlier one' ],
    [ 'ab|c|ab|d',         '--e', 'the same as an earlier one' ],
    [ 'x(?:a|b|a)',        '--e', 'the same as an earlier one' ],
    [ '(?:a)|(?:a)',       '--e', 'the same as an earlier one' ],
    [ '(?|(a)|(a))',       '--e', 'the same as an earlier one' ],
    [ '(?=ab|ab)',         '--e', 'the same as an earlier one' ],
    [ '(?i:a|a)',          '--e', 'the same as an earlier one' ],
    [ '||a',               '--e', 'the same as an earlier one' ],
    [ '\x{100}|b|\x{100}', '--e', 'the same as an earlier one' ],
    [ 'a|b|(?u)c|a',       '---' ],

    # What is no part of the pattern makes no difference
    [ '(a(?#x)|a)',        '--e', 'the same as an earlier one' ],
    [ '(a|(?#x)a)',        '--e', 'the same as an earlier one' ],
    [ '(?:a(?#x)b|ab)',    '--e', 'the same as an earlier one' ],
    [ '(?:(?:a(?#|))|(?:a))', '--e', 'the same as an earlier one' ],
    [ 'a(?#x)+(?#y)?b|a+?b', '--e', 'the same as an earlier one' ],
    [ '(?x: a | a )',      '--e', 'the same as an earlier one' ],
    [ "(?x:a # c\n|a)",    '--e', 'the same as an earlier one' ],
    [ "(?x:a # |a\n|a)",   '--e', 'the same as an earlier one' ],
    [ '(?x:(?-x:a b) |(?-x:a b))', '--e', 'the same as an earlier one' ],
    [ '(?xx:[a b]|[ab])',  '--e', 'the same as an earlier one' ],
    [ '(?xx:[ ^a]|[^ a])', '--e', 'the same as an earlier one' ],
    [ '(?xx:[a - c]|[a-c])', '--e', 'the same as an earlier one' ],
    [ "\x{100}(?#x)b|\x{100}b", '--e', 'the same as an earlier one' ],
    [ '(?x:\x41 1|\x41(?#x)1)', '--e', 'the same as an earlier one' ],
    [ '(?:\{(?#x)1|\{1)', '--e', 'the same as an earlier one' ],
    [ '(?x:\{a? 2|\{ a?2)', '--e', 'the same as an earlier one' ],
    [ '(?:\[(?#x):|\[:)', '--e', 'the same as an earlier one' ],
    [ '(?x:\\\\1 2|\\\\12)', '--e', 'the same as an earlier one' ],
    [ '(?x:\\\\b {2}|\\\\b{2})', '--e', 'the same as an earlier one' ],
    [ '(?xx:[{1 2]|[{12])', '--e', 'the same as an earlier one' ],
    [ '(?xx:[[ :]|[[:])', '--e', 'the same as an earlier one' ],

    # But this is part of it
    [ '( a|a )',           '---' ],
    [ '(a#|a)',            '---' ],
    [ '(?x:a\ |a)',        '---' ],
    [ '(?x:a[#]|a)',       '---' ],
    [ '(?x:a\#|a)',        '---' ],
    [ '(?x:[a b]|[ab])',   '---' ],
    [ '(?xx:[a\ b]|[ab])', '---' ],
    [ '(?x:(?-x:a b)|ab)', '---' ],
    [ '(?x:(?:a b(?-x) )|(?:a b(?-x)))', '---' ],
    [ '(?:a\(?#|a\(?)',    '---' ],

    # Without the gap it is something else
    [ $eleven . '(?x:\g1 1|\g11)', '---' ],
    [ $eleven . '(?x:\g-1 1|\g-11)', '---' ],

    # With a call in it too
    [ '(a)(?:(?1)|b|(?1))', '--e', 'the same as an earlier one' ],

    # Each has a capture of its own
    [ '(a)|(a)',           '---' ],
    [ 'x(a)|x(a)',         '---' ],
    [ '(?<n>a)|(?<n>a)',   '---' ],

    [ 'a|b|c',             '---' ],
    [ 'a|(?:a|b)',         '---' ],
    [ '(?:a|b)(?:a|b)',    '---' ],

    # The modifiers are not the same
    [ 'a|(?i)b|a',         '---' ],
    [ 'a|(?m)b|a',         '---' ],
    [ '(?(?=a)b|b)',       '---' ],
);

{
    my $start = 'Only the first alternative is anchored to the start';
    my $end   = 'Only the last alternative is anchored to the end';
    check("an anchor for one alternative of the pattern",
        [ '^a|b',             '--e', $start ],
        [ '\Aa|b|c',          '--e', $start ],
        [ '(?m)^a|b',         '--e', $start ],
        [ '(^)a|b',           '--e', $start ],
        [ '^a|b$',            '--e', $start ],
        [ '^\s+|\s+$',        '--e', $start ],
        [ '(?:^a|^b)c|d',     '--e', $start ],
        [ 'a|b$',             '--e', $end ],
        [ 'a|b|c\z',          '--e', $end ],
        [ '^a|^b\Z',          '--e', $end ],

        # A group shows that it is meant
        [ '(?:^a)|b',         '---' ],
        [ 'a|(b$)',           '---' ],
        [ '(?:^\s+)|(?:\s+$)', '---' ],

        [ '(?:^a)(?:)|b',     '---' ],
        [ '(?:)(?:^a)|b',     '---' ],
        [ 'a|(b$)(*E)',       '---' ],
        [ '(?:^a)(?>)|b',     '--e', $start ],
        [ '(?:^)a|b',         '--e', $start ],

        # It is there for all
        [ '^(?:a|b)$',        '---' ],
        [ '^a|^b',            '---' ],
        [ 'a$|b$',            '---' ],
        [ '^a|(?:b|^c)',      '---' ],

        [ '^$|a',             '---' ],
        [ 'a|$',              '---' ],
        [ 'a|^b|c',           '---' ],
        [ 'a|b$|c',           '---' ],
        [ '(?:^a|b)',         '---' ],
        [ '(?:^a|b)c',        '---' ],
        [ '(?:^a|b)?c|d',     '---' ],

        # A call can come from elsewhere
        [ '^(a)|(?1)',        '---' ],
    );
}

{
    my $text = 'Anchor cannot match here';
    check("an anchor with text on the wrong side",
        [ 'a^b',              '--e', $text ],
        [ 'a\Ab',             '--e', $text ],
        [ 'a+^',              '--e', $text ],
        [ 'a(?:b|^c)',        '--e', $text ],
        [ '(?:ab|c)(^)',      '--e', $text ],
        [ 'a$bc',             '--e', $text ],
        [ 'a\Zb{2}',          '--e', $text ],
        [ '(?:a$)bc',         '--e', $text ],
        [ 'a\zb',             '--e', $text ],
        [ 'a\z\n',            '--e', $text ],
        [ '\x{e9}^\x{100}',   '--e', $text ],
        [ 'a$\N{U+62.62}',    '--e', $text ],
        [ 'a$\N{KEYCAP DIGIT ONE}', '--e', $text ],
        [ 'a$\p{Name=KEYCAP DIGIT ONE}', '--e', $text ],
        [ 'a$[\N{KEYCAP DIGIT ONE}]', '--e', $text ],
        [ 'a$(?[ [\N{KEYCAP DIGIT ONE}] ])', '--e', $text ],
        [ '\N{ KEYCAP DIGIT ONE }^', '--e', $text ],
        [ '(?ii)a$\N{KEYCAP DIGIT ONE}', '--e', $text ],
        [ 'a$\N{KEYCAP DIGIT ONE}?', '---' ],
        [ 'a$\N{DIGIT ONE}', '---' ],
        [ 'a$[\N{U+62.62}]',  '--e', $text ],
        [ 'a$(?[ [\N{U+62.62}] ])', '--e', $text ],
        [ 'a$(?[ \N{U+62.62} ])',   '--e', $text ],
        [ 'a$(?[ [\N{U+62.62}\N{U+63.63.63}] ])', '--e', $text ],
        [ 'a$(?[ [\N{U+62.62}] + \N{U+63.63} ])',   '--e', $text ],
        [ 'a$(?[ [c\N{U+62.62}] - [c] ])',         '--e', $text ],
        [ 'a$(?[ [c\N{U+62.62}] & [d\N{U+62.62}] ])', '--e', $text ],
        [ 'a$(?:bb|cd)',      '--e', $text ],
        [ '(?:a$bc|(*FAIL))', '--e', $text ],

        [ 'a*^b',             '---' ],
        [ '(?:a|)^b',         '---' ],
        [ '(?=a)^',           '---' ],
        [ '(?:^a){2}',        '---' ],
        [ '(?m)a^b',          '---' ],
        [ '(?m)a$bc',         '---' ],
        [ 'a$b',              '---' ],
        [ 'a$\n',             '---' ],
        [ 'a$b*',             '---' ],
        [ 'a(?<=^a)',         '---' ],
        [ '(?<!^)a',          '---' ],
        [ 'a$[\N{U+62.62}b]', '---' ],
        [ 'a$[\N{U+62.62}\w]','---' ],
        [ 'a$(?[ [\N{U+62.62}] + [c] ])', '---' ],
        [ 'a$(?[ [\N{U+62.62}c] ])',     '---' ],
        [ 'a$(?[ ! [\N{U+62.62}] ])',    '---' ],
        [ 'a$(?[ [\N{U+62.62}] ])?',     '---' ],
        [ 'a$(?:bb|c)',       '---' ],
        [ 'a$(?:bb){0,2}',    '---' ],

        # A verb with which the match or the attempt can end hides what is on
        # the other side of it
        [ 'a$(*ACCEPT)bb',    '---' ],
        [ 'a$(*PRUNE)bb',     '---' ],
        [ 'a$(*SKIP)bb',      '---' ],
        [ 'a$(*THEN)bb',      '---' ],
        [ 'a$(*COMMIT)bb',    '---' ],
        [ 'a$(*PRUNE:x)bb',   '---' ],
        [ 'a$b(*PRUNE)b',     '---' ],
        [ 'a$(?:(*PRUNE)|bb)bb', '---' ],
        [ 'a(*ACCEPT)^',      '---' ],
        [ 'a(*PRUNE)^',       '---' ],
        [ '(*PRUNE)a$bc',     '--e', $text ],
        [ 'a(*PRUNE)b^',      '--e', $text ],
        [ 'a$bb(*PRUNE)',     '--e', $text ],
        [ 'a$(*MARK:x)bb',    '--e', $text ],
        [ 'a(*:x)^',          '--e', $text ],
        [ '(?:x(*PRUNE)|a$bb)', '--e', $text ],

        # In an atomic group, a possessive repeat, an atomic script run or a
        # group that is called, an (*ACCEPT) ends only that, and what is behind
        # it in there is not needed to get past
        [ '(?>(*ACCEPT)b)^',  '---' ],
        [ '(*atomic:(*ACCEPT)b)^', '---' ],
        [ '(?:(*ACCEPT)b){1}+^', '---' ],
        [ '(?:(*ACCEPT)b)++^', '---' ],
        [ '(*asr:(*ACCEPT)b)^', '---' ],
        [ '((?>(*ACCEPT)b))^', '---' ],
        [ '(?>(*COMMIT)(*ACCEPT)b)^', '---' ],
        [ '(?>b|(*ACCEPT)b)^', '---' ],
        [ '(?>(?:(*ACCEPT)|b)b)^', '---' ],
        [ '(?>(?:(*ACCEPT)a)?b)^', '---' ],
        [ 'a$(?>(*ACCEPT)b)', '---' ],
        [ 'a$(?>b(*ACCEPT)b)', '---' ],
        [ '(?1)^(?(DEFINE)((*ACCEPT)b))', '---' ],
        [ '(?1)^(?(DEFINE)((?>(*ACCEPT)b)))', '---' ],
        [ '(?>a(*ACCEPT)b)^', '--e', $text ],
        [ '(?>a(*ACCEPT))^',  '--e', $text ],
        [ '(?>(*ACCEPT)b)a^', '--e', $text ],
        [ '(?>(*ACCEPT)b)a$bc', '--e', $text ],
        [ 'a$(?>(*ACCEPT)b)bb', '--e', $text ],
        [ 'a$(?>bb(*ACCEPT)b)', '--e', $text ],
        [ '(*ACCEPT)b^',      '--e', $text ],
        [ '((*ACCEPT)b)^',    '--e', $text ],
        [ '(*sr:(*ACCEPT)b)^', '--e', $text ],
        [ '(?:(*ACCEPT)b){1}^', '--e', $text ],
        [ '(?>(*PRUNE)b)^',   '--e', $text ],

        # A call takes what the group does
        [ '(x)(?1)a$bc',      '--e', $text ],
        [ 'a$(?(DEFINE)(bb))(?1)', '--e', $text ],
        [ 'a$(?1)(?(DEFINE)(bb))', '--e', $text ],
        [ 'a$(?+1)(?(DEFINE)(bb))', '--e', $text ],
        [ 'a$(?(DEFINE)(bb))(?-1)', '--e', $text ],
        [ 'a$(?&n)(?(DEFINE)(?<n>bb))', '--e', $text ],
        [ 'a$(?P>n)(?(DEFINE)(?<n>bb))', '--e', $text ],
        [ 'a$(?1)(?(DEFINE)((?2))(bb))', '--e', $text ],
        [ '(b)a$(?1)(?1)',    '--e', $text ],
        [ '(b)a$(?1){2}',     '--e', $text ],
        [ '(b)(?1)^',         '--e', $text ],
        [ 'a|bc$(?R)c',       '--e', $text ],
        [ 'a$(?(DEFINE)(b))(?1)', '---' ],
        [ 'a$(?(DEFINE)(bb|c))(?1)', '---' ],
        [ 'a$(?(DEFINE)((*ACCEPT)bb))(?1)', '---' ],

        # A group that is called can be matched elsewhere, and a lookaround
        # does not take what is in it
        [ 'a(^)|(?1)',        '---' ],
        [ 'a($)bb|(?1)',      '---' ],
        [ 'a(^b)|(?1)',       '---' ],
        [ 'a(b^)|(?1)',       '--e', $text ],
        [ 'a(?=$)bb',         '---' ],
        [ 'a(?=^)',           '---' ],
        [ 'a(?=$bb)',         '--e', $text ],
        [ '(?(?=a$bb)a|b)',   '--e', $text ],
        [ 'a$(?=bb)',         '---' ],
        [ '(a)$(?(1)bb|cc)',  '--e', $text ],
        [ '(a)$(?(1)bb)',     '---' ],

        # A letter that is in the fold of one character to several can be a
        # part of that.  Whether there is a fold with just this text is not
        # asked.
        [ '(?ii)a$ss',        '---' ],
        [ '(?ii)a$ffi',       '---' ],
        [ '(?ii)a$sf',        '---' ],
        [ '(?ii)a$s(?#)s',    '---' ],
        [ '(?ii)a$aa',        '---' ],
        [ '(?ii)a$\x{61}a',   '---' ],
        [ '(?ii)a$a(?#)a',    '---' ],
        [ '(?ii)a$sss',       '---' ],
        [ '(?ii)a$\x{df}s',   '---' ],
        [ '(?ii)a$s{3}',      '---' ],
        [ '(?ii)a$[st]t',     '---' ],
        [ '(?ii)a$[a-z]{2}',  '---' ],
        [ '(?ii)a$[\N{U+73.73}]s', '---' ],
        [ '(?ii)a$(?[ [\N{U+73.73}] ])s', '---' ],
        [ '(?ii)a$(?[ [\N{U+62.62.62}\N{U+73.73}] ])s', '---' ],
        [ '(?ii)a$(?[ [\N{U+73.73}] + [b] ])s', '---' ],
        [ '(?ii)a$\x{df}',    '---' ],
        [ '(?ii)a$b',         '---' ],
        [ '(?ii)a\Zss',       '---' ],
        [ '(?ii)a$(?:bb|ss)', '---' ],
        [ '(?iiaa)a$\x{17f}\x{17f}', '---' ],
        [ '(?iiaa)a$(?[ [\N{U+17F.17F}] ])', '---' ],

        # Any other character is one, and no fold has more than three
        [ '(?ii)a$bb',        '--e', $text ],
        [ '(?ii)a\Zbb',       '--e', $text ],
        [ '(?ii)a$sb',        '--e', $text ],
        [ '(?ii)a$bs',        '--e', $text ],
        [ '(?ii)a$ssss',      '--e', $text ],
        [ '(?ii)a$[bx]s',     '--e', $text ],
        [ '(?ii)a$[^b]s',     '--e', $text ],
        [ '(?ii)a$.s',        '--e', $text ],
        [ '(?ii)a$\N{U+62.62}', '--e', $text ],
        [ '(?ii)a$(?[ [\N{U+62.62}] ])', '--e', $text ],
        [ '(?ii)a$(?[ [\N{U+73.62}] ])', '--e', $text ],
        [ '(?ii)a$(?[ [\N{U+73.73}] ])ss', '--e', $text ],
        [ '(?ii)a$(?[ [s] ])s',  '--e', $text ],
        [ '(?iiaa)a$(?[ [\N{U+73.73}] ])', '--e', $text ],
        [ '(?iiaa)a$ss',      '--e', $text ],
        [ '(?ii)a\zss',       '--e', $text ],
        [ '(?ii)s^',          '--e', $text ],

        # With /ii anywhere in the pattern, /i is simple in all of it
        [ '(?ii:b)(?i:a$ss)', '--e', $text ],
        [ '(?i:a$ss)|(?ii:b)', '--e', $text ],
    );

    # The complement of a sequence is a member that matches one character, so
    # that can be the line feed, whatever sequences are beside it
    check_both("an anchor beside a class with the complement of a sequence",
        [ '$[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}]',      '---' ],
        [ '$[\N{U+61.62}\P{na=KEYCAP DIGIT ONE}]',      '---' ],
        [ '(?m)$[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}]',  '---' ],
        [ '$[\P{na=KEYCAP DIGIT ONE}]',                 '---' ],
        [ '$[\P{na=KEYCAP DIGIT ONE}a]',                '---' ],
        [ '$[\N{U+61.62}]',                             '--e', $text ],
        [ '\Z[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}]',     '---' ],
        [ '\Z[\P{na=KEYCAP DIGIT ONE}]',                '---' ],
        [ '\Z[\N{U+61.62}]',                            '--e', $text ],
        [ '$[\p{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT ONE}]', '---' ],
        [ '(?<=$[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}])', '---' ],

        # It still takes that character
        [ '$[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}]{2}',   '--e', $text ],
        [ '\z[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}]',     '--e', $text ],
        [ '[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}]^',      '--e', $text ],
        [ '[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}]\A',     '--e', $text ],
    );

    for my $compiler ("no re 'nurex';", "use re 'nurex';") {
        my $pattern = '$[\P{na=KEYCAP DIGIT ONE}\N{U+61.62}]';
        my $at = eval $compiler . <<'MATCH';
            "x\nb" =~ /$pattern/m ? "$-[0]-$+[0]" : "no match";
MATCH
        is($at, "1-2", "the complement of a sequence matches the line feed"
                       . " behind a \$, with $compiler");
    }

    # What /i means depends on the environment
    my $prog = <<'PROG';
use re "lint";
print join(" ", map { eval { qr/$_/ } ? "accepted" : "refused" }
                    '(?i)a$bb', '(?i)a$ss', '(?ii)a$ss', '(?i)a$[st]t'), "\n";
PROG
    {
        delete local $ENV{PERL_FOLD_II};
        fresh_perl_is($prog, "refused accepted accepted accepted\n", {},
                      'lint: text behind a $ where /i is full');
    }
    {
        local $ENV{PERL_FOLD_II} = 1;
        fresh_perl_is($prog, "refused refused accepted refused\n", {},
                      'lint: text behind a $ where /i is simple');
    }

    # A class in a (*fold_classes:...) can match one letter of a fold.  It is not
    # asked what is in it, unless all of that is written there.  Only nurex
    # has the construct.
    note("a class behind a \$ in a (*fold_classes:...)");
    my $in_fold_classes = sub {
        my ($behind) = @_;
        my $pattern = "(*fold_classes:a\$$behind)";
        return (eval "no warnings; use re 'nurex', 'lint'; qr/\$pattern/ii; 1"
                ? "accepted" : $@,
                "lint: $pattern");
    };
    for my $behind (qw(\ws \wss \Ws \ds \hs \Vs \Ns .s \p{L}s \P{L}s \p{Han}s
                       [\w]s [^\w]s [\d]s [b\d]s [[:digit:]]s [[:^alpha:]]s
                       [^b]s [^\x{df}]s [s]s [a-z]s [\x{df}]s \w\w\w
                       [\N{U+62.62}b]s [\N{U+62.62}\d]s [\N{U+62.62}\x{df}]ss),
                    '[\p{Name=KEYCAP DIGIT ONE}b]s',
                    '(?[ \d ])s', '(?[ [b] + \d ])s', '(?[ ![^b] ])s',
                    '(?[ [bs] - [s] ])s', '(?[ [\N{U+62.62}] + [b] ])s')
    {
        my ($got, $name) = $in_fold_classes->($behind);
        is($got, "accepted", $name);
    }
    for my $behind (qw(\wsss \Rs \Xs [b]s [bx]s [0-9]s [\x{df}]ss bs \w\w\w\w
                       [\N{U+62.62}]),
                    '(?[ [b] ])s', '(?[ [b] + [x] ])s', '(?[ [\N{U+62.62}] ])',
                    '(?[ [b\N{U+62.62}] - [b] ])')
    {
        my ($got, $name) = $in_fold_classes->($behind);
        like($got, qr/^\Q$text\E/, $name);
    }

    # Plain /i is like that too, unless it is simple
    my $plain = <<'PROG';
use re "nurex", "lint";
print join(" ", map { eval { qr/(*fold_classes:$_)/i } ? "accepted" : "refused" }
                    'a$\ws', 'a$(?[ \w ])s', 'a$(?[ [\N{U+73.73}] ])s', 'a$[b]s'), "\n";
PROG
    {
        delete local $ENV{PERL_FOLD_II};
        fresh_perl_is($plain, "accepted accepted accepted refused\n", {},
                      'lint: a class in a (*fold_classes:...) where /i is full');
    }
    {
        local $ENV{PERL_FOLD_II} = 1;
        fresh_perl_is($plain, "refused refused refused refused\n", {},
                      'lint: a class in a (*fold_classes:...) where /i is simple');
    }

    # Elsewhere a class like that matches a whole character
    for my $behind (qw(\ws [\d]s [^b]s [b\d]s .s), '(?[ \d ])s') {
        my $pattern = "(?ii)a\$$behind";
        ok(! eval "no warnings; use re 'lint'; qr/\$pattern/",
           "lint: $pattern");
        like($@, qr/^\Q$text\E/, "... for the anchor");
    }

    # A code block takes nothing, and nor is it known that (??{...}) does
    for my $pattern ('(?{1})a$bb', 'a$bb(?{1})', 'a$(?{1})bb', 'a(?{1})^',
                     '(?:x(?{1})|a$bb)', '(??{""})a$bb', 'a$(??{""})bb',
                     '(?(?{1})a|b)$bb', 'a$(?(?{1})bb|cc)')
    {
        eval "no warnings; use re 'eval', 'lint'; qr/\$pattern/";
        like($@, qr/^\Q$text\E/, "lint: $pattern");
    }
    for my $pattern ('(??{""})$b', 'a$(?(?{1})bb)', '(??{""})^a') {
        ok(eval "no warnings; use re 'eval', 'lint'; qr/\$pattern/",
           "lint: $pattern");
    }
}

{
    my $text = 'Lazy quantifier with nothing behind it';
    check("a lazy quantifier that is the last thing",
        [ 'a(.*?)',           '--e', $text ],
        [ 'a.*?',             '--e', $text ],
        [ 'a+?',              '--e', $text ],
        [ 'a{1,2}?',          '--e', $text ],
        [ 'a(?:b|c??)',       '--e', $text ],
        [ 'a(?>b*?)(?:)',     '--e', $text ],
        [ '(?x) a b*? # end', '--e', $text ],

        [ 'a(.*?)$',          '---' ],
        [ 'a(.*?)b',          '---' ],
        [ 'a.*?(?=b)',        '---' ],
        [ 'a(.*?)()',         '---' ],
        [ '(?:a.*?)+b',       '---' ],
        [ '(?:a.*?){2}',      '---' ],
        [ 'a(?=b.*?)',        '---' ],
        [ 'a.*',              '---' ],
        [ '(a)(?:(?1)b.*?)',  '---' ],
    );
}

{
    my $text = 'The first match of the pattern is always empty';
    check("a pattern that is always content with nothing",
        [ '\w??',             '--e', $text ],
        [ '^(.*?)',           '--e', $text ],
        [ 'a*?|b',            '--e', $text ],
        [ '(?:a*?)(b??)',     '--e', $text ],
        [ '(?=a)b*?',         '--e', $text ],

        [ '^(.*?)$',          '---' ],
        [ 'a*?$',             '---' ],
        [ 'a??b',             '---' ],
        [ 'a*|b',             '---' ],

        # These take no text, or are written to be empty
        [ '^$',               '---' ],
        [ '(?=a)',            '---' ],
        [ '|a',               '---' ],
        [ '(?:|a)',           '---' ],
        [ '',                 '---' ],
    );
}

{
    my $text = 'Reference to a group that cannot have matched';
    check_both("a reference that always fails",
        [ '\1(a)',            '--e', $text ],
        [ '(a)|b\1',          '--e', $text ],
        [ '(a\1)',            '--e', $text ],
        [ '(a)(?:b|\g{-1}\2(c))', '--e', $text ],
        [ '\k<n>(?<n>a)',     '--e', $text ],
        [ '(?P=n)(?<n>a)',    '--e', $text ],
        [ '(?|(a)|\1(b))',    '--e', $text ],
        [ '(?(?=(a))b|\1)',   '--e', $text ],
        [ '(?(?=\1)(a)|b)',   '--e', $text ],
        [ '(?(1)\1|(a))',     '--e', $text ],
        [ '(?(R)(a)|\1)',     '--e', $text ],
        [ '(?|(?<n>a)|\k<n>(b))', '--e', $text ],

        # The group is never matched, or can be matched no more than none times
        [ '(?(DEFINE)(a))\1', '--e', $text ],
        [ '(a){0}\1',         '--e', $text ],
        [ '(?:b(a)){0}\1',    '--e', $text ],
        [ '(a)?\1',           '---' ],
        [ '(a){0,1}\1',       '---' ],

        # What a negative lookaround sets is gone behind it
        [ '(?!(a))\1',        '--e', $text ],
        [ '(?<!(a))\1',       '--e', $text ],
        [ '(*nla:(a))\1',     '--e', $text ],
        [ '(?!(?!(a)))\1',    '--e', $text ],
        [ '(?:(?!(a))b|\1){2}', '--e', $text ],
        [ '(?!(a)\1)b',       '---' ],
        [ '(?<=(a))\1',       '---' ],
        [ '(*pla:(a))\1',     '---' ],

        # But as a condition it has set that when the 'no' alternative is tried,
        # unless the mode is to clear it
        [ '(?(?!(a))\1|b)',   '--e', $text ],
        [ '(?(?!(a))b|a\1)',  '---' ],
        [ '(?(?<!(a))b|\1)',  '---' ],
        [ '(?(*nla:(a))b|\1)', '---' ],
        [ '(?(?!(a))b|a)\1',  '---' ],
        [ '(?(?!(?!(a)))b|\1)', '--e', $text ],
        [ '(*clear_capture_mode:(?(?!(a))b|a\1))', '--e', $text ],
        [ '(*clear_capture_mode:(?(?!(a))b|a))\1', '--e', $text ],
        [ '(*clear_capture_mode:(?(?=(a))\1|b))',  '---' ],
        [ '(*clear_capture_mode:(*retain_capture_mode:(?(?!(a))b|\1)))', '---' ],

        [ '(a)\1',            '---' ],
        [ '(a)(?:b|\1)',      '---' ],
        [ '(?:\1b|(a))+',     '---' ],
        [ '(?:(a)|b\1){2}',   '---' ],
        [ '(a\1?)',           '---' ],
        [ '^(a\1?)(a\1?)$',   '---' ],
        [ '(?:\1|b)*(a)',     '---' ],
        [ '(?=(a))\1',        '---' ],
        [ '(?(?=(a))\1|b)',   '---' ],
        [ '(?<n>a)|(?<n>b)\k<n>', '---' ],
        [ '(?|(a)|(b))\1',    '---' ],
        [ '(?|(?<n>a){0}|(b))\k<n>', '---' ],
        [ '(?(DEFINE)(\1))a', '---' ],
        [ '(a)|b\1(?1)',      '---' ],
    );
}

# Errors must not need the category of the warning
{
    no warnings;
    for my $level (qw(strict lint)) {
        for my $pattern ('\y', '[:alpha:]', '[[:alpha]]', 'a{3,1}', '(?g)',
                         '(?-p)', '\x{80000000}')
        {
            ok(! eval "$level{$level} no warnings; qr/\$pattern/",
               "$level: $pattern is refused without warnings too");
        }
    }
}

done_testing();
