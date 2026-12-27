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

# Returns '-' if the pattern compiles in silence at this level, 'w' if it warns
# and 'e' if it is refused, and the text of the messages.
sub outcome {
    my ($level, $pattern) = @_;

    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my $compiled = eval "use warnings; $level{$level} qr/\$pattern/; 1";

    return ("e", $@) if ! $compiled;
    return @warnings ? ("w", join "", @warnings) : ("-", "");
}

# Each test is a pattern and three letters for what outcome() returns by
# default, under 'strict' and under 'lint'.  Then comes text that is in the
# messages of each level that has any.  A last field names the levels that
# don't do this yet.
sub check {
    my ($title, @tests) = @_;

    note($title);
    for (@tests) {
        my ($pattern, $want, $text, $todo) = @$_;
        my %want;
        @want{qw(default strict lint)} = split //, $want;

        for my $level (qw(default strict lint)) {
            local $::TODO = "not refused yet"
                if $todo && $todo =~ /\b$level\b/;

            my ($got, $message) = outcome($level, $pattern);
            $got .= " and says $message"
                if $got ne '-' && $message !~ /\Q$text\E.*<-- HERE/;
            is($got, $want{$level}, "$level: " . $pattern =~ s/\n/\\n/gr);
        }
    }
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

check("nearly a POSIX form",
    [ '[[:alpha]]',    'wee', 'Assuming NOT a POSIX class since' ],
    [ '[[ALPHA:]]',    'wee', 'Assuming NOT a POSIX class since' ],
    [ '[[ :alpha:]]',  'wee', 'Assuming NOT a POSIX class since' ],
    [ '[[^:alpha:]]',  'wee', 'Assuming NOT a POSIX class since' ],
    [ '[alpha:]',      'wee', 'Assuming NOT a POSIX class since' ],
    [ '[^:alpha:]',    'wee', 'POSIX syntax [: :] belongs inside' ],
    [ '[:alpha]',      'wee', 'POSIX syntax [: :] belongs inside' ],
    [ '[[:alpha:]x[:digit]a]',
                       'wee', 'Assuming NOT a POSIX class since' ],
    [ '(?[ [:word] ])', 'wee', 'Assuming NOT a POSIX class since' ],

    # These could as well be meant
    [ '[foo:alpha]',   'www', 'Assuming NOT a POSIX class since' ],
    [ '[[=alpha]',     'www', 'Assuming NOT a POSIX class since' ],
    [ '[[alpha]',      'www', 'Assuming NOT a POSIX class since' ],
    [ '[[:alphabet]',  '---' ],
);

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
    [ '{b',         '-we', 'Unescaped left brace in regex is', 'lint' ],
    [ '{2}',        '-we', 'Unescaped left brace in regex is', 'lint' ],
    [ 'a|{b',       '-we', 'Unescaped left brace in regex is', 'lint' ],
    [ '^{b',        '-we', 'Unescaped left brace in regex is', 'lint' ],
    [ 'a+{b',       '-we', 'Unescaped left brace in regex is', 'lint' ],
    [ '({b)',       '-we', 'Unescaped left brace in regex is', 'lint' ],
    [ 'a{2}(?#c){b', '-we', 'Unescaped left brace in regex is', 'lint' ],
    [ '\{b',        '---' ],
    [ '[{]b',       '---' ],
);

check("an octal number that ends at an 8 or a 9",
    [ '\18',   'wwe', q/Non-octal character '8' terminates \0 early/, 'lint' ],
    [ '\08',   'wwe', q/Non-octal character '8' terminates \0 early/, 'lint' ],
    [ 'a\019', 'wwe', q/Non-octal character '9' terminates \0 early/, 'lint' ],
    [ '\0018', '---' ],
    [ '\o{1}8', '---' ],
);

check("a Unicode boundary where the rules are those of ASCII",
    [ '(?a)\b{wb}',    'wwe', q/Using \/u for '\b{wb}' instead of \/a/,   'lint' ],
    [ '(?aa)\B{gcb}',  'wwe', q/Using \/u for '\B{gcb}' instead of \/aa/, 'lint' ],
    [ '(?a:\b{ sb })', 'wwe', 'Using /u for', 'lint' ],
    [ '(?a)\b',        '---' ],
    [ '\b{lb}',        '---' ],
);

check("what is a comment under /xx elsewhere, in a class",
    [ '(?xx)[a#]',     'wwe', q/Use of unescaped '#' in [] is deprecated/, 'lint' ],
    [ "(?xx)[a\nb]",   'wwe', 'Use of literal vertical space in [] is',    'lint' ],
    [ '(?xx)[a\#]',    '---' ],
    [ '(?x)[a#]',      '---' ],
);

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
