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
            is($got, $want{$level}, "$level: $pattern");
        }
    }
}

check("a backslash and a letter without a meaning",
    [ '\y',      'wee', 'Unrecognized escape \y', 'strict lint' ],
    [ '\y{2}',   'wee', 'Unrecognized escape \y', 'strict lint' ],
    [ 'ab\y',    'wee', 'Unrecognized escape \y', 'strict lint' ],
    [ '^*\y',    'wee', 'Unrecognized escape \y', 'strict lint' ],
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
    [ '[a-\N{PERL_EMPTY_STRING}]', 'wee', 'False [] range "a-', 'strict lint' ],
    [ '[\N{PERL_EMPTY_STRING}-z]', 'wee', '',                   'strict lint' ],
    [ '[a\N{PERL_EMPTY_STRING}]',  'www', 'Ignoring zero length \N{}' ],
    [ '[\N{PERL_EMPTY_STRING}-]',  'www', 'Ignoring zero length \N{}' ],
    [ '[\d-]',                     '---' ],
);

check("a class that as a whole is a POSIX form",
    [ '[:alpha:]',  'wee', 'POSIX syntax [: :] belongs inside', 'strict lint' ],
    [ '[:^alpha:]', 'wee', 'POSIX syntax [: :] belongs inside', 'strict lint' ],
    [ '[:foo:]',    'wee', 'POSIX syntax [: :] belongs inside', 'strict lint' ],
    [ '[.a.]',      'wee', 'POSIX syntax [. .] belongs inside', 'strict lint' ],
    [ '[=a=]',      'wee', 'POSIX syntax [= =] belongs inside', 'strict lint' ],
    [ '[[:alpha:]]', '---' ],
    [ '[:[:alpha:]]', '---' ],
);

check("nearly a POSIX form",
    [ '[[:alpha]]',    'wee', 'Assuming NOT a POSIX class since', 'strict lint' ],
    [ '[[ALPHA:]]',    'wee', 'Assuming NOT a POSIX class since', 'strict lint' ],
    [ '[[ :alpha:]]',  'wee', 'Assuming NOT a POSIX class since', 'strict lint' ],
    [ '[[^:alpha:]]',  'wee', 'Assuming NOT a POSIX class since', 'strict lint' ],
    [ '[alpha:]',      'wee', 'Assuming NOT a POSIX class since', 'strict lint' ],
    [ '[^:alpha:]',    'wee', 'POSIX syntax [: :] belongs inside', 'strict lint' ],
    [ '[:alpha]',      'wee', 'POSIX syntax [: :] belongs inside', 'strict lint' ],
    [ '[[:alpha:]x[:digit]a]',
                       'wee', 'Assuming NOT a POSIX class since', 'strict lint' ],
    [ '(?[ [:word] ])', 'wee', 'Assuming NOT a POSIX class since', 'strict lint' ],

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
    [ 'a{3,1}',  'wee', q/Quantifier {n,m} with n > m can't match/, 'strict lint' ],
    [ 'a{1,0}?', 'wee', q/Quantifier {n,m} with n > m can't match/, 'strict lint' ],
    [ 'a{1,3}',  '---' ],
);

check("a modifier that belongs on the operator",
    [ '(?g)a',   'wee', 'Useless (?g) - use /g modifier',        'strict lint' ],
    [ '(?-g)a',  'wee', "Useless (?-g) - don't use /g modifier", 'strict lint' ],
    [ '(?c)a',   'wee', 'Useless (?c) - use /gc modifier',        'strict lint' ],
    [ '(?-c)a',  'wee', "Useless (?-c) - don't use /gc modifier", 'strict lint' ],
    [ '(?o)a',   'wee', 'Useless (?o) - use /o modifier',        'strict lint' ],
    [ '(?-o)a',  'wee', "Useless (?-o) - don't use /o modifier", 'strict lint' ],
    [ '(?ig:a)', 'wee', 'Useless (?g) - use /g modifier',         'strict lint' ],
    [ '(?^g:a)', 'wee', 'Useless (?g) - use /g modifier',        'strict lint' ],
    [ '(?-p)a',  'wee', 'Useless use of (?-p)',                  'strict lint' ],
    [ '(?i-s)a', '---' ],
);

{
    my $text = 'Code point 0x80000000 is not Unicode, requires a Perl extension';
    check("a number that only Perl has a character for",
        [ '\x{80000000}',        'wee', $text, 'strict lint' ],
        [ 'a\x{80000000}',       'wee', $text, 'strict lint' ],
        [ '\o{20000000000}',     'wee', $text, 'strict lint' ],
        [ '\N{U+80000000}',      'wee', $text, 'strict lint' ],
        [ '[\x{80000000}]',      'wee', $text, 'strict lint' ],
        [ '[^\N{U+80000000}]',   'wee', $text, 'strict lint' ],
        [ '[a-\x{80000000}]',    'wee', $text, 'strict lint' ],
        [ '(?[ \x{80000000} ])', 'wee', $text, 'strict lint' ],
        [ '\x{10FFFF}',          '---' ],
    );
}

# Errors must not need the category of the warning
{
    no warnings;
    for my $level (qw(strict lint)) {
        for my $pattern ('\y', '[:alpha:]', '[[:alpha]]', 'a{3,1}', '(?g)',
                         '(?-p)', '\x{80000000}')
        {
            local $::TODO = "not refused yet";
            ok(! eval "$level{$level} no warnings; qr/\$pattern/",
               "$level: $pattern is refused without warnings too");
        }
    }
}

done_testing();
