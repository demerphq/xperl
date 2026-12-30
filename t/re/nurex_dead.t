#!./perl

# A possessive loop takes all that it can, so in a++a the second a never
# matches. Neither does the second alternative of (?>a|ab). The new regex
# compiler takes such parts out, or makes them fail if something in them
# has to stay. See S_nurex_drop_dead() in regcomp_nurex_rewrite.c.

BEGIN {
    chdir 't' if -d 't';
    require './re/compiler.pl';
    select_compiler(1);
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('no dynamic loading on miniperl, so no re');
}

use strict;
use warnings;
use re qw(optimize qrstr);

# Each case is a pattern, what is left of it, and pairs of a subject and
# where the match is. The offsets of captures follow those of the match.
sub check {
    my ($what, @cases) = @_;
    for my $case (@cases) {
        my ($pattern, $left, @subjects) = @$case;
        is(optimize($pattern), $left, "$what: what is left of $pattern")
            if defined $left;
        while (my ($subject, $expected) = splice @subjects, 0, 2) {
            my $got = $subject =~ /$pattern/
                ? join ' ', map { defined $-[$_] ? "$-[$_]-$+[$_]" : 'u' } 0 .. $#-
                : '-';
            (my $name = $subject) =~ s{\n}{\\n}g;
            is($got, $expected, "$what: $pattern on '$name'");
        }
    }
}

check('an alternative goes',
    [qrstr/x(?:a++a|b)y/,           qrstr/x(?:b)y/,      'xaay', '-', 'xby', '0-3'],
    [qrstr/x(?:b|a*+a)y/,           qrstr/x(?:b)y/,      'xay', '-',  'xby', '0-3'],
    [qrstr/x(?:b|a++a|c)y/,         undef,            'xcy', '0-3', 'xaay', '-'],
    [qrstr/x(?:a{2,}+a|b)y/,        qrstr/x(?:b)y/,      'xaaay', '-'],
    [qrstr/x(?:(?>a+)a|b)y/,        qrstr/x(?:b)y/,      'xaay', '-'],
    [qrstr/x(?:(?>ca+)a|b)y/,       qrstr/x(?:b)y/,      'xcaay', '-'],
    [qrstr/x(?:(?:a++)a|b)y/,       qrstr/x(?:b)y/,      'xaay', '-'],
    [qrstr/x(?:[ab]++a|c)y/,        qrstr/x(?:c)y/,      'xbay', '-'],
    [qrstr/x(?:(?:a|b)++[ab]|c)y/,  qrstr/x(?:c)y/,      'xbay', '-'],
    [qrstr/x(?:\w++\d|-)y/,         qrstr/x(?:-)y/,      'xa1y', '-'],
    [qrstr/x(?:.++a|b)y/s,          qrstr/x(?:b)y/s,     "x\nay", '-'],
);

# What is behind the loop has to take a character on every way through it.
check('looking past what is behind the loop',
    [qrstr/x(?:a++b?a|c)y/,         undef,            'xaabay', '0-6'],
    [qrstr/x(?:a++a?a|c)y/,         qrstr/x(?:c)y/,      'xaaay', '-'],
    [qrstr/x(?:a++\ba|c)y/,         qrstr/x(?:c)y/,      'xaay', '-'],
    [qrstr/x(?:a++(?=a)a|c)y/,      undef,            'xaay', '-'],
    [qrstr/x(?:a++(?:a|ab)|c)y/,    qrstr/x(?:c)y/,      'xaay', '-'],
    [qrstr/x(?:a++(?:a|b)|c)y/,     undef,            'xaby', '0-4'],
    [qrstr/x(?:a++(?:a|)|c)y/,      undef,            'xaay', '0-4'],
    [qrstr/x(?:(?:a++a|b++b)|c)y/,  undef,            'xaay', '-', 'xcy', '0-3'],
);

check('parts that can match',
    [qrstr/a++b/,                   qrstr/a++b/,         'aab', '0-3'],
    [qrstr/a++a?/,                  qrstr/a++a?/,        'aa', '0-2'],
    [qrstr/a++a*b/,                 undef,            'aab', '0-3'],
    [qrstr/^a{0,3}+a/,              qrstr/^a{0,3}+a/,    'aaaa', '0-4', 'aaa', '-'],
    [qrstr/^a?+a/,                  qrstr/^a?+a/,        'aa', '0-2', 'a', '-'],
    [qrstr/^(?>a+?)a/,              undef,            'aa', '0-2'],
    [qrstr/^(?>a+|b)a/,             undef,            'ba', '0-2'],
    [qrstr/^a++[ab]/,               undef,            'aab', '0-3'],
    [qrstr/^.*+\n/,                 undef,            "ab\n", '0-3'],
    [qrstr/^[^a]*+a/,               undef,            'bba', '0-3'],
    [qrstr/^\d++\w/,                undef,            '12a', '0-3'],
    [qrstr/^\s*+$/,                 qrstr/^\s*+$/,       "  \n", '0-3', '', '0-0'],
    [qrstr/^\s*+$|b/m,              undef,            " \n", '0-2'],
    [qrstr/^(?:ab)*+a/,             undef,            'ababa', '0-5'],
    [qrstr/^(?:a|bc)*+b/,           undef,            'abcb', '0-4'],
);

# Under /d the two sets depend on the subject.
{
    my $nbsp = "\xA0";
    utf8::upgrade(my $wide = $nbsp);
    ok("a$nbsp" =~ /^\w++\W/,    '\W after \w');
    ok("a\xE9" =~ /^\w++\xE9/,   'a letter that \w takes only in UTF-8');
    utf8::upgrade(my $letter = "a\xE9");
    ok($letter !~ /^\w++\xE9/,   '... where it does take it');
    ok("a$nbsp" =~ /^[^\s]++$nbsp/ ? 0 : 1, 'a class without \s takes the byte');
    ok("a$wide" =~ /^[^\s]++$nbsp/, '... but not in UTF-8');
    ok("a\xE9" =~ /^[\w]++\xE9/a, '\w under /a does not take it');
}

# The numbers of the captures stay, and so does a group that is called.
check('captures and calls',
    [qrstr/x(?:(a)++a|(b))y/,       undef,            'xby', '0-3 u 1-2', 'xaay', '-'],
    [qrstr/x(?:a++a(q)|(b))y/,      undef,            'xby', '0-3 u 1-2'],
    [qrstr/(a++a)|(b)/,             undef,            'aab', '2-3 u 2-3'],
    [qrstr/(a++a|c)|(b)/,           undef,            'aac', '2-3 2-3'],
    [qrstr/(?:a++a(b)|c)(?1)/,      undef,            'aabcb', '3-5'],
    [qrstr/(?:a++(?<n>a)|c)(?&n)/,  undef,            'aaca', '2-4'],
    [qrstr/(?|a++a(x)|b(y))(z)/,    undef,            'aaxzbyz', '4-7 5-6 6-7'],
    [qrstr/(?(DEFINE)(b++b|c))d(?1)/, undef,          'dbbdc', '3-5'],
    [qrstr/^(?>(a)|a(b))/,          undef,            'ab', '0-1 0-1'],
);

check('the first way through an atomic group',
    [qrstr/^(?>a|ab)c/,             qrstr/^(?>a)c/,      'abc', '-', 'ac', '0-2'],
    [qrstr/^(?>a|ab)(?>c|cd)$/,     undef,            'ac', '0-2', 'acd', '-'],
    [qrstr/^(?>ab|a)c/,             qrstr/^(?>ab|a)c/,   'abc', '0-3', 'ac', '0-2'],
    [qrstr/^(?>[ab]|a)c/,           undef,            'bc', '0-2', 'ac', '0-2'],
    [qrstr/^(?>[ab]|ac)c/,          undef,            'acc', '0-2', 'ac', '0-2'],
    [qrstr/^(?>a|[ab]c)c/,          undef,            'acc', '0-2', 'bcc', '0-3'],
    [qrstr/^(?>a|b|ab)c/,           undef,            'bc', '0-2', 'abc', '-'],
    [qrstr/^(?>(?:|a+)ab)c/,        undef,            'aabc', '0-4', 'abc', '0-3'],
    [qrstr/^(?>a|a+b)*c/,           undef,            'aabc', '-', 'aac', '0-3'],
    [qrstr/^(?>|a)a/,               undef,            'a', '0-1', 'aa', '0-1'],
    [qrstr/^(?>a|a(?=b))c/,         undef,            'ac', '0-2'],
);

# Nothing can match. The search must not look at anything before the string.
check('a whole pattern',
    [qrstr/a++a/,                   undef,            'aaa', '-', '', '-'],
    [qrstr/^a++a$/,                 undef,            'aaa', '-', '', '-'],
    [qrstr/(a++a)/,                 undef,            'aaa', '-', '', '-'],
    [qrstr/xyz(?:a++a|b++b)/,       undef,            'xyzaaa', '-'],
    [qrstr/(?:a++a)*b/,             undef,            'aab', '2-3'],
    [qrstr/(?!a++a)b/,              undef,            'aab', '2-3'],
);

# Under /i a class takes whole characters, and does not take a sharp s if it
# has only the s. An s behind the loop can be the start of one.
sub check_fold {
    my ($what, @cases) = @_;
    for my $case (@cases) {
        my ($pattern, $subject, $expected) = @$case;
        utf8::upgrade($subject);
        my $got = $subject =~ /$pattern/i ? "$-[0]-$+[0]" : '-';
        is($got, $expected, "$what: $pattern on " . display($subject));
    }
}

check_fold('a loop over a class without the character',
    ['^[sa]++s+$',               "s\xDF",         '0-2'],
    ['^[sa]++ss$',               "s\xDF",         '0-2'],
    ['^[sa]++s{2,}$',            "s\xDF",         '0-2'],
    ['^[sa]++s?s+$',             "s\xDF",         '0-2'],
    ['^[sa]++s(?:s)$',           "s\x{1E9E}",     '0-2'],
    ['^[sa]{2,}+s{2,}$',         "ss\xDF",        '0-3'],
    ['^(?>x[sa]+)s+$',           "xs\xDF",        '0-3'],
    ['^(?:[sa]|b)++s+$',         "s\xDF",         '0-2'],
    ['^[a-z]*+\x{17F}+$',        "\xDF",          '0-1'],
    ['^[sa]++(?:s|b)t$',         "s\x{FB06}",     '0-2'],
    ['^[a-z]++f+i$',             "a\x{FB03}",     '0-2'],
    ['\A.+[sa]{2,}+(?:s{2,}|S)\z', "\x{17F}\x{17F}S\xDF", '0-4'],
);

# These take the character, and a loop over a letter takes the letters of it.
# With just the s and what folds to it, a class is the letter. Were a class
# under rules that make it an alternation of its letters, [sa]++ would be on
# this list too.
check_fold('a loop that leaves none',
    ['^\w++ss$',                 "a\xDF",         '-'],
    ['^\w++s+$',                 "a\xDF",         '-'],
    ['^[^b]++s+$',               "a\xDF",         '-'],
    ['^.++s+$',                  "a\xDF",         '-'],
    ['^s++s+$',                  "s\xDF",         '-'],
    ['^s++\xDF$',                "s\xDF",         '-'],
    ['^[s]++s+$',                "s\xDF",         '-'],
    ['^(?:\w++s+|s){2}$',        "\xDF",          '0-1'],
    ['^(?:s++s+|s){2}$',         "\xDF",          '0-1'],
);

# \w\w needs two characters and s{2} can be one.
check_fold('ways through an atomic group with a class',
    ['^(?>[sa]|s+b)$',           "\xDFb",         '0-2'],
    ['^(?>[sa]|s{2}b)$',         "\xDFb",         '0-2'],
    ['^(?>\w\w|s{2}!)$',         "\xDF!",         '0-2'],
    ['^(?>s\w|s{2}!)$',          "\xDF!",         '0-2'],
    ['^(?>\w\w|s(?:s)!)$',       "\xDF!",         '0-2'],
    ['^(?>\w|s{2}!)!$',          "\xDF!",         '0-2'],
    ['^(?>\w|s{2}!)$',           "\xDF!",         '-'],
);

# In the first of these no round takes the sharp s if the ss is gone, as the
# rules do not join two rounds of such a loop.
check_fold('a fold across the end of the first way',
    ['^(?:(?>s|ss)|t|s){1,3}$',       "\xDF",          '0-1'],
    ['^(?:(?>s|s+)|t|s){1,3}$',       "\xDF",          '0-1'],
    ['^(?:(?>s|s?s)|t|s){1,3}$',      "\xDF",          '0-1'],
    ['^(?:(?>s|sa*s)|t|s){1,3}$',     "\xDF",          '0-1'],
    ['^(?:(?>s|s(?:a|t))|t|s){1,3}$', "\x{FB06}",      '0-1'],
    ['^(?:(?>f|ffi)|i|f){1,3}$',      "\x{FB03}",      '0-1'],
);
check_fold('no fold across the end of the first way',
    ['^(?>s|sa)s$',                   "\xDF",          '0-1'],
    ['^(?>s|sa+|s\w)s$',              "\xDF",          '0-1'],
    ['^(?>as|as[st])s$',              "a\xDF",         '0-2'],
);

# By the letters s\w*+s is ss, with the loop inside the character. Whether the
# alternative is gone shows in the other one, which is ss if it is alone.
check_fold('a loop over a class that can take nothing',
    ['^(?:\w*+s|s){2}$',              "\xDF",          '-'],
    ['^(?:(?>\w*)s|s){2}$',           "\xDF",          '-'],
    ['^(?:(?:\w|-)*+s|s){2}$',        "\xDF",          '-'],
    ['^(?:\w*+b|s){2}$',              "\xDF",          '0-1'],
    ['^(?:(?>\w*)b|s){2}$',           "\xDF",          '0-1'],
    ['^(?:\w++s|s){2}$',              "\xDF",          '0-1'],
    ['^(?:(?>\w+)s|s){2}$',           "\xDF",          '0-1'],
    ['^(?:\w{2,}+s|s){2}$',           "\xDF",          '0-1'],
    ['^(?:s*+s|s){2}$',               "\xDF",          '0-1'],
);

# Without /i all of these go.
check('the same without /i',
    [qrstr/^(?:(?>s|ss)|t|s){1,3}$/,  qrstr/^(?:(?>s)|t|s){1,3}$/, 'sst', '0-3'],
    [qrstr/^(?>s|s+t)a/,              qrstr/^(?>s)a/,      'sa', '0-2', 'sta', '-'],
    [qrstr/^(?:\w*+s|-)$/,            qrstr/^(?:-)$/,      '-', '0-1', 'as', '-'],
    [qrstr/^(?:(?>\w*)s|-)$/,         qrstr/^(?:-)$/,      '-', '0-1', 'as', '-'],
);

# A byte string under /d has a sharp s that is no ss.
{
    my $bytes = "a\xDF";
    ok($bytes !~ /^\w++s+$/i,     'a byte string under /d');
    ok("s\xDF" !~ /^[sa]++s+$/i,  '... and with a class of letters');
    ok("s\xDF" =~ /^[sa]++s+$/iu, '... which does match under /u');
}

# A verb or a code block can tell that a part was tried.
{
    my $count = 0;
    ok('aa' !~ /^(?:(?{ $count++ })a++a|b)/, 'a code block before the part');
    is($count, 1, '... has run');

    ok('aab' !~ /a(*COMMIT)a*+a|b/, 'a verb before the part');
    ok('aab' =~ /a++a(*COMMIT)|b/,  'a verb behind the part');
    our $REGMARK;
    ok('aab' =~ /(*MARK:x)a++a|b/,  'a mark before the part');
}

# These die, with or without the pass. The length is only checked later, so
# a lookbehind has to stay in a part that is taken out.
for my $pattern ('(?<=a++a|b)c', '(?<!a*+a)c',
                 'a++a(?<=x{256})', '(?:a++a(?<=x{256})|b)',
                 '(?:(?<!x{256})a++a|b)', '(?:a++a(?!(?<=x{256}))|b)',
                 '(?:a++a(?<=x*)|b)', '(?>a|a(?<=x{256}))',
                 # Without the (?>...) another pass takes out the alternative
                 '(?:(?=\d)(?>a|ab)(?<=x{256})|b)', '(?:(?=\d)a(?<=x{256})|b)')
{
    ok(!eval { qr/$pattern/ }, "/$pattern/ is still an error");
    like($@, qr/^Lookbehind longer than 255 not implemented/, '... of the length');
}
{
    # A call that takes nothing is not made more or less likely.
    my $got = eval { 'b' =~ /((?1)|.*+ab)/ ? 'match' : 'none' } // 'died';
    local $ENV{PERL_NUREX} = 1;
    is($got, 'died', 'a group that calls itself is left alone');
}

# No repeat is reported that the pattern does not have.
{
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    for my $pattern ('(?:a++a)*b', '(?:a++a|)*b', '(?>|a)*b') {
        ok('ab' =~ /$pattern/, "/$pattern/ matches");
    }
    is("@warnings", '', 'and there are no warnings');
}

# Those that it does have are still reported, even in a part that goes.
{
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    for (['(?:a++a(?:\b){2}|b)', 'zero-length expression'],
         ['(?:(?:a{3,1}){2}a++a|b)', 'zero-length expression'],
         ['(?>a|a(?:){2})', 'zero-length expression'],
         ['(?>ab|ab1)(?:|){1}b', 'zero-length expression'],
         ['(?:a++a(?<=(a|bc))|b)', 'lookbehind with capturing is experimental'],
         ['(?>a|a(?<=(a|bc)))', 'lookbehind with capturing is experimental'])
    {
        my ($pattern, $expected) = @$_;
        @warnings = ();
        ok(eval { qr/$pattern/ }, "/$pattern/ compiles");
        like("@warnings", qr/\Q$expected/, "... with the warning about a $expected");
    }

    # The calls repeat a group that can take a character, as written.
    @warnings = ();
    for my $pattern ('((?:a++a|))(?1){2}', '((?>|a))(?1){2}') {
        ok('b' =~ /$pattern/, "/$pattern/ matches");
    }
    is("@warnings", '', 'and there are no warnings about the calls');
}

# A property that is not there is an error once a match gets to it.
for my $pattern ('(?:\p{IsNotThere}a++a|b)', '\p{IsNotThere}(?:a++a|b++b)') {
    ok(!eval { 'aab' =~ /$pattern/; 1 }, "/$pattern/ dies");
    like($@, qr/^Unknown user-defined property name/, '... about the property');
}

# So is a warning about a property and a code point above Unicode.
{
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    ok("\x{110000}aab" =~ /(?:\p{Cn}a++a|b)/, 'a property before the part');
    like("@warnings", qr/^Matched non-Unicode code point/, '... still warns');
}

# A character that is not in the locale is reported when it is compared.
SKIP: {
    require './loc_tools.pl';
    skip('no locales', 1) unless locales_enabled('LC_CTYPE');
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    require POSIX;
    POSIX::setlocale(&POSIX::LC_CTYPE, 'C');
    () = "\x{100}ab" =~ /x?(?!(?l:a)b++b)/;
    like("@warnings", qr/^Wide character/, 'the warning about a locale stays');
}

done_testing();
