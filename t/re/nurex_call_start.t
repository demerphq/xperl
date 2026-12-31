#!./perl

# A subpattern call fails at once if the next character is one that the group
# can do nothing with. These check which characters the compiler finds, and
# that a call is made wherever leaving it out could be noticed: by a match, a
# code block, the name of a verb, a warning or an error.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('requires the re extension');
}

use strict;
use warnings;
use Config;
use re qw(nurex eval);
no warnings 'experimental::regex_sets';

# The variable is read at startup, so it selects the compiler only in
# the interpreters started here.
local $ENV{PERL_NUREX} = 1;

ok(re::_is_nurex(qr/x/), 'patterns in this file are compiled by nurex');

# The line with the next characters for group 1, or 'any' if it has no test.
sub start_of {
    my ($pattern) = @_;
    my $dump = fresh_perl(qq{no warnings; use re 'eval'; use re Debug => 'DUMP'; my \$rx = '$pattern'; qr/\$rx/;},
                          { stderr => 1 });
    $dump =~ /GOSUB1/ or return "no call: $dump";
    return $dump =~ /^call 1(?: '\w+')? only at (.*)$/m ? $1 : 'any';
}

for my $case (
    # Text
    ['(ab)',                        '[a]'],
    ['(ab|cd|\d)',                  '[0-9ac], non-ASCII'],
    ['(a?b)',                       '[ab]'],
    ['(a*?b{2})',                   '[ab]'],
    ['(a{0}b)',                     '[b]'],
    ['(\Kb)',                       '[b]'],
    ['((?:a|)(?:b|)c)',             '[abc]'],
    ['((?>a|b)c)',                  '[ab]'],
    ['([^a])',                      '[^a], non-ASCII', 'not'],
    ['(\x{100})',                   '[], non-ASCII'],

    # Nothing, at some characters
    ['(a$)',                        '[a]'],
    ['(a|$)',                       '[\\na], end'],
    ['(a|\z)',                      '[a], end'],
    ['(a|)',                        'any'],
    ['(a|\b)',                      'any'],
    ['((?=a)|b)',                   '[ab]'],
    ['((?=a)[ab])',                 '[a]'],
    ['((?!a)[ab])',                 '[ab]'],

    # Other groups
    ['((?2)c)(a?)',                 '[ac]'],
    ['((?2)*c)(a)',                 '[ac]'],
    ['((?2)|x)(a(?1)?)',            '[ax]'],
    ['(\((?1)*\))',                 '[(]'],

    # Folds
    ['((?i)ab)',                    '[Aa], non-ASCII'],
    ['((?i)[k])',                   '[Kk], non-ASCII'],

    # Where a call always has to be made
    ['((?1)a|b)',                   'any'],
    ['((?2)a|b)((?1)|c)',           'any'],
    ['((??{q(a)})b)',               'any'],
    ['((?{1})b)',                   'any'],
    ['((*PRUNE)b)',                 'any'],
    ['((*ACCEPT)b)',                'any'],
    ['((*FAIL:x)b)',                'any'],
    ['((?=.(?{1}))b)',              '[^\\n], non-ASCII, end', 'not'],
    ['((?<=(?{1}))b)',              'any'],
    ['(a|\2)(b)',                   'any'],
    ['((?l)a)',                     'any'],
    ['((?l:\w))',                   'any'],
) {
    my ($group, $expect, $not) = @$case;
    my $got = start_of("^(?1)(?(DEFINE)$group)");
    # A set with most characters is long. Only look at what it leaves out.
    if ($not) {
        isnt($got, 'any', "/$group/ has a test");
        next;
    }
    is($got, $expect, "the next characters for /$group/");
}

our @ran;
our ($REGMARK, $REGERROR);

# The offsets of the match and of the groups, or 'no' or the error, and what
# else can be seen.
sub outcome {
    my ($pattern, $subject) = @_;
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, $_[0] };
    @ran = ();
    ($REGMARK, $REGERROR) = ('') x 2;
    my $rx = do { no warnings; use re 'eval'; qr/$pattern/ };
    my $result;
    eval {
        $result = $subject =~ $rx
            ? join ' ', map { defined $-[$_] ? "$-[$_],$+[$_]" : '-' } 0 .. $#-
            : 'no';
        1;
    } or $result = $@ =~ s/ (?:in regex|at \S+ line) .*//sr;
    $result .= " ran @ran" if @ran;
    $result .= " mark $REGMARK" if $REGMARK && $REGMARK ne '1';
    $result .= " error $REGERROR" if $REGERROR && $REGERROR ne '1';
    $result .= " warned $warnings[0]" if @warnings;
    return $result;
}

# The third column is the outcome for a UTF-8 subject. The fourth is the one
# for bytes, if that differs. A <1> stands for a block that notes that it ran.
for my $case (
    # Text before anything else, from each kind of arm
    ['^(?1)$(?(DEFINE)(ab|cd))',                    'cd',       '0,2'],
    ['^(?1)$(?(DEFINE)(a?+b?c))',                   'c',        '0,1'],
    ['^(?1)$(?(DEFINE)((?|(b)|(c)|x)))',            'x',        '0,1'],
    ['^(?1)$(?(DEFINE)(\((?:x|(?1))*\)))',          '((x)())',  '0,7'],
    ['^(?1)x(?(DEFINE)(a|))',                       'x',        '0,1'],
    ['^(?1)x(?(DEFINE)(a{0}))',                     'x',        '0,1'],
    ['^(?1)$(?(DEFINE)((?>a|b)c))',                 'bc',       '0,2'],
    ["^a(?1)(?(DEFINE)(b|\$))",                     "a\n",      '0,1'],
    ["^a(?1)(?(DEFINE)(b|(?m:\$)))",                "a\nb",     '0,1'],
    ['^a(?1)(?(DEFINE)(b|\z))',                     'a',        '0,1'],
    ['^a(?1)b(?(DEFINE)(c|\B))',                    'ab',       '0,2'],
    ['^a(?1)b(?(DEFINE)(c|(?<=a)))',                'ab',       '0,2'],
    ['^a(?1)b(?(DEFINE)(c|(?!c)))',                 'ab',       '0,2'],
    ['^a(?1)b(?(DEFINE)(c|(?=b)))',                 'ab',       '0,2'],
    ['^a(?1)b(?(DEFINE)(c|(?<!b)))',                'ab',       '0,2'],
    ['^a(?1)b(?(DEFINE)(c|(?!)|(?<=(?<!b)a)))',     'ab',       '0,2'],
    ['^(?1)$(?(DEFINE)(\n\n))',                     "\n\n",     '0,2'],
    ['^(?1)$(?(DEFINE)(\R))',                       "\r\n",     '0,2'],
    ['^(?1)$(?(DEFINE)(\X))',                       "\r\n",     '0,2'],
    ['^(?1)$(?(DEFINE)(\N))',                       'a',        '0,1'],
    ['^(?1)$(?(DEFINE)(.))',                        "\xe9",     '0,1'],
    ['^(?1)$(?(DEFINE)((?s:.)))',                   "\n",       '0,1'],
    ['^(?1)$(?(DEFINE)([^\n]))',                    "\x{100}",  '0,1'],

    # The group is also reached in place, with other limits.
    ['^(a){0}(?1)$',                                'a',        '0,1'],
    ['^(a|)*b(?1)$',                                'b',        '0,1 0,0'],
    ['^(b)?(?1)c$',                                 'bc',       '0,2'],

    # A block before the first character runs also where that is wrong.
    ['^(?:(?1)|b)(?(DEFINE)(<1>a))',                'b',        '0,1 ran 1'],
    ['^(?:(?1)|b)(?(DEFINE)((?:|c)<1>a))',          'b',        '0,1 ran 1'],
    ['^(?:(?1)|b)(?(DEFINE)(x|(?:<1>|c)a))',        'b',        '0,1 ran 1'],
    ['^(?:(?1)|b)(?(DEFINE)((?2)a)(<2>))',          'b',        '0,1 ran 2'],
    ['^(?:(?1)|b)(?(DEFINE)((??{ push @ran, 3; "a" })))', 'b',        '0,1 ran 3'],

    # So does a block in a lookaround, though it has text before it.
    ['^(?:(?1)|b)(?(DEFINE)((?=b<1>)a))',           'b',        '0,1 ran 1'],
    ['^(?:(?1)|b)(?(DEFINE)((?!b<1>c)a))',          'b',        '0,1 ran 1'],
    ['^b(?:(?1)|c)(?(DEFINE)((?<=b<1>)a))',         'bc',       '0,2 ran 1'],
    ['^(?:(?1)|b)(?(DEFINE)((?=(?2))a)(b(?3))(<1>))', 'b',        '0,1 ran 1'],
    ['^(?:(?1)|b)(?(DEFINE)((?(?=b<1>)a|c)))',      'b',        '0,1 ran 1'],

    # Verbs
    ['^(?:(?1)|b)(?(DEFINE)((*COMMIT)a))',          'b',        'no'],
    ['(?:(?1)|b)(?(DEFINE)((*PRUNE:p)a))',          'bc',       'no error p'],
    ['^(?:(?1)|c)(?(DEFINE)((*MARK:m)a))',          'b',        'no error m'],
    ['^(?:(?1)|c)(?(DEFINE)((*FAIL:f)))',           'b',        'no error f'],
    ['^(?1)b(?(DEFINE)((*ACCEPT)a))',               'b',        '0,1'],
    ['^(?1)b(?(DEFINE)((?:(*ACCEPT)|c)a))',         'b',        '0,1'],
    ['^(?1)b(?(DEFINE)((?2)a)(c|(*ACCEPT)d))',      'b',        'no'],
    ['^(?1)b(?(DEFINE)((?=(*ACCEPT)a)))',           'b',        '0,1'],
    ['^(?:a|(?1))$(?(DEFINE)(b(*THEN)c|b))',        'b',        '0,1'],

    # A group that reaches itself without taking text has to die, but not where
    # there is text to take first.
    ['(?(DEFINE)(b(?1)?|(?1)c))(?:(?1)|a)',         'a',        'Infinite recursion'],
    ['(?(DEFINE)((?2)c)(b|(?1)))(?:(?1)|a)',        'a',        'Infinite recursion'],
    ['(?(DEFINE)((?2)c)(b|(?1)))(?:(?2)|a)',        'a',        'Infinite recursion'],
    ['(?(DEFINE)(x|(?2))((?1)y))^(?:(?2)|a)',       'a',        'Infinite recursion'],
    ['(?(DEFINE)((?=a(?2))x)((?2)))^(?:(?1)|a)',    'ab',       'Infinite recursion'],
    ['(?(DEFINE)(b(?1)|c))^(?:(?1)|a)',             'a',        '0,1'],
    ['^a(?:(?1)|b)(?(DEFINE)((?<=(?2))c)((?=(?1))))', 'ab',       'Infinite recursion'],
    ['^(?:x(?R)?|(?R)y)',                           'a',        'Infinite recursion'],

    # Conditions
    ['^(?1)$(?(DEFINE)((?(R)a|b)))',                'a',        '0,1'],
    ['^(b)(?2)$(?(DEFINE)((?(1)a|c)))',             'ba',       '0,2 0,1'],
    ['^(b)?(?2)$(?(DEFINE)((?(1)a|c)))',            'c',        '0,1'],
    ['^(?1)$(?(DEFINE)((?(R1)a|b)))',               'a',        '0,1'],
    ['^(?1)$(?(DEFINE)((?(R2)b|a)))',               'a',        '0,1'],
    ['^(?1)b(?(DEFINE)((?(R2)c)))',                 'b',        '0,1'],
    ['^(b)?(?2)c(?(DEFINE)((?(1)a)))',              'c',        '0,1'],
    ['^(?:(?1)|b)(?(DEFINE)((?(?{ push @ran, 4; 0 })a|c)))', 'b',        '0,1 ran 4'],

    # Backreferences
    ['^(b)(?2)$(?(DEFINE)(\1|a))',                  'bb',       '0,2 0,1'],
    ['^(b?)(?2)c$(?(DEFINE)(\1|a))',                'c',        '0,1 0,0'],
    ['^(?i:(b)(?2)$)(?(DEFINE)((?i:\1)|a))',        'bB',       '0,2 0,1'],

    # Properties that are not known when the pattern is compiled
    ['^(?:(?1)|b)(?(DEFINE)(\p{IsNever}|a))',       'b',        'Unknown user-defined property name \p{main::IsNever}'],
    ['^(?:(?1)|b)(?(DEFINE)((?=b\p{IsNever})a))',   'bb',       'Unknown user-defined property name \p{main::IsNever}'],

    # Folds
    ['^(?1)$(?(DEFINE)((?i)k))',                    "\x{212a}", '0,1'],
    ['^(?1)$(?(DEFINE)((?i)\x{212a}))',             'k',        '0,1'],
    ['^(?1)$(?(DEFINE)((?i)[\x{212a}]))',           'K',        '0,1'],
    ['^(?1)$(?(DEFINE)((?i)\x{17f}))',              'S',        '0,1'],
    ['^(?1)$(?(DEFINE)((?i)[a-s]))',                "\x{17f}",  '0,1'],
    ['^(?1)$(?(DEFINE)((?i)\xe9))',                 "\xc9",     '0,1', 'no'],
    ['^(?1)$(?(DEFINE)((?i)\xb5))',                 "\x{3bc}",  '0,1'],
    ['^(?1)$(?(DEFINE)((?ii)ss))',                  "\xdf",     '0,1', 'no'],
    ['^(?1)$(?(DEFINE)((?ii)\xdf))',                'Ss',       '0,2', 'no'],
    ['^(?1)$(?(DEFINE)((?ii)[\xdf]))',              'ss',       '0,2', 'no'],
    ['^(?1)$(?(DEFINE)((?ii)[^a]))',                'ss',       'no'],
    ['^(?1)$(?(DEFINE)((?ii)\x{fb01}))',            'FI',       '0,2'],
    ['^(?1)$(?(DEFINE)((?ii)fi))',                  "\x{fb01}", '0,1'],
    # The call starts in the middle of a character.
    ['^(?ii:s(?1))$(?(DEFINE)((?ii)s))',            "\xdf",     '0,1', 'no'],
    ['^(?ii:s(?1))$(?(DEFINE)((?ii)[s]))',          "\xdf",     '0,1', 'no'],
    ['^(?ii:f(?1))$(?(DEFINE)((?ii)i))',            "\x{fb01}", '0,1'],
    ['^(?ii:f(?1))$(?(DEFINE)((?ii)f(?2))((?ii)i))', "\x{fb03}", '0,1'],
    ['^(?ii:f(?1))x(?(DEFINE)((?ii)i))',            "\x{fb01}x", '0,2'],

    # Bytes above 127, which /d takes in one way or another
    ['^(?1)$(?(DEFINE)(\w))',                       "\xe9",     '0,1', 'no'],
    ['^(?1)$(?(DEFINE)((?u)\w))',                   "\xe9",     '0,1'],
    ['^(?1)$(?(DEFINE)(\W))',                       "\xe9",     'no', '0,1'],
    ['^(?1)$(?(DEFINE)([\W\d]))',                   "\xe9",     'no', '0,1'],
    ['^(?1)$(?(DEFINE)([[:^alpha:]]))',             "\xe9",     'no', '0,1'],
    ['^(?1)$(?(DEFINE)(\xe9))',                     "\xe9",     '0,1'],
    ['^(?1)$(?(DEFINE)(\s))',                       "\xa0",     '0,1', 'no'],
    ['^(?1)$(?(DEFINE)((?a)\W))',                   "\xe9",     '0,1'],
    ['^(?1)$(?(DEFINE)((?l)\w))',                   'a',        '0,1'],

    # A script run fails or passes only once its text is known.
    ['^(?1)$(?(DEFINE)((*sr:ab|c)))',               'c',        '0,1'],
    ['^(?1)b(?(DEFINE)((*sr:a*)))',                 'b',        '0,1'],
) {
    my ($pattern, $subject, $utf8, $bytes) = @$case;
    (my $text = $pattern) =~ s/<(\d)>/(?{ push \@ran, $1 })/g;
    my $shown = display($subject);
    utf8::upgrade($subject);
    is(outcome($text, $subject), $utf8, "/$pattern/ on $shown");
    if (utf8::downgrade($subject, 1)) {
        is(outcome($text, $subject), $bytes // $utf8, "/$pattern/ on $shown as bytes");
    }
}

{
    # The class has only ASCII characters, but a property has something to say
    # about one that is not in Unicode.
    use warnings FATAL => 'non_unicode';
    my $rx = qr/^(?:(?1)|.)(?(DEFINE)([\p{ASCII_Hex_Digit}x]))/;
    ok(!eval { "\x{110000}" =~ $rx; 1 }, 'a class dies for a character above Unicode');
    like($@, qr/^Matched non-Unicode code point/, '... with the right error');
    ok("\x{100}" =~ $rx, '... but not for one below that');
}

{
    my $rx = qr/^(?1)$(?(DEFINE)(\p{IsLate}))/;
    eval 'sub IsLate { return "61\n" }';
    ok('a' =~ $rx, 'a property that is defined after the pattern');
}

{
    # The captures and $^N are as if the calls had been made.
    ok('ab' =~ /^(a)(?:(?3)|(b))(?(DEFINE)((c)d))/ && !defined $4, 'a refused call sets no group');
    is("$+ $^N", 'b b', 'and does not change the last ones');
}

SKIP: {
    skip 'needs threads', 1 unless $Config::Config{useithreads};
    require threads;
    my $rx = qr/^(?1)*$(?(DEFINE)(a|b|\((?1)*\)))/;
    my $run = sub { join '', map { $_ =~ $rx ? 1 : 0 } '(ab)', '', 'c', '(a' };
    is(threads->create($run)->join . $run->(), '11001100', 'a thread has its own copy of the tests');
}

{
    # Only 255 groups can have a test.
    my $groups = join '', map { "(?<g$_>" . chr(65 + $_ % 26) . "$_;)" } 1 .. 300;
    my $calls = join '|', map { "(?&g$_)" } 1 .. 300;
    my $rx = qr/^(?:$calls)*$(?(DEFINE)$groups)/;
    is(join('', map { $_ =~ $rx ? 1 : 0 }
            'O300;', 'B1;', 'V255;W256;X257;', 'O301;', 'W255;', 'O300;x'), '111000',
       'more groups than there are numbers for');
}

done_testing();
