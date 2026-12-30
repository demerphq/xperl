#!./perl

# Under /i a sharp s matches ss, since that is its case fold. The new
# regex compiler rewrites patterns in which the two letters can match one
# after the other but are in different pieces, as in s?s, so that they are
# next to each other in the program. See regcomp_nurex_fold.inc.
#
# The original compiler has none of this. The last test says what it does,
# and the rest is for the new compiler only.

BEGIN {
    # The first section checks the rewrites for traditional /i.
    if (($ENV{PERL_FOLD_II} // '') eq '1') {
        delete $ENV{PERL_FOLD_II};
        exec $^X, (-d 't' ? '-Ilib' : '-I../lib'), $0, @ARGV or die $!;
    }
    chdir 't' if -d 't';
    require './re/compiler.pl';
    select_compiler(1);
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;
use re qw(optimize);

# The names stand for characters in patterns and in subjects.
my %char = (
    K   => "\x{212A}",      # Kelvin sign, folds to k
    SS  => "\N{U+DF}",      # sharp s, folds to ss
    CSS => "\x{1E9E}",      # capital sharp s, folds to ss
    LS  => "\x{17F}",       # long s, folds to s
    ST  => "\x{FB06}",      # folds to st
    FF  => "\x{FB00}",      # folds to ff
    FI  => "\x{FB01}",      # folds to fi
    FL  => "\x{FB02}",      # folds to fl
    FFI => "\x{FB03}",      # folds to ffi
    FFL => "\x{FB04}",      # folds to ffl
    NJ  => "\x{149}",       # folds to U+2BC and n
    APO => "\x{2BC}",
    DOT => "\x{0307}",
    IDOT => "\x{0130}",
    JCARON => "\x{01F0}",
    HLINE => "\x{1E96}",
    MACRON => "\x{0331}",
    SNOW => "\x{2603}",
    ECH => "\x{565}",       # with YWN, what U+0587 folds to
    YWN => "\x{582}",
    EW  => "\x{587}",
    MEN => "\x{574}",       # with NOW, what U+FB13 folds to
    NOW => "\x{576}",
    MN  => "\x{FB13}",
    UPS => "\x{3C5}",       # with PSI, what U+1F50 folds to
    PSI => "\x{313}",
    UP  => "\x{1F50}",
    DIA => "\x{308}",       # after a t, what U+1E97 folds to
);

sub spell {
    my ($text) = @_;
    $text =~ s/<(\w+)>/$char{$1} \/\/ die "no character $1"/ge;
    return $text;
}

# Each case is a pattern, the modifiers, a subject and where the match is
# to be: the offsets of its start and end, or a dash if there is none. The
# subject is UTF-8, so that /i and /iu are the same.
sub check {
    my ($what, @cases) = @_;
    for my $case (@cases) {
        my ($pattern, $flags, $text, $expected) = @$case;
        my $subject = spell($text);
        utf8::upgrade($subject);
        my $spelled = spell($pattern);
        my $rx = eval "qr'$spelled'$flags" // die "/$pattern/$flags: $@";
        my $got = $subject =~ $rx ? "$-[0]-$+[0]" : '-';
        is($got, $expected, "$what: /$pattern/$flags on $text");
    }
}

check('groups and letters next to each other',
    ['^(?:s)(?:s)$',       'i', '<SS>',      '0-1'],
    ['^s(?:(?:s))$',       'i', '<CSS>',     '0-1'],
    ['^(?:f(?:f))i$',      'i', '<FFI>',     '0-1'],
    ['^s{1}s$',            'i', '<SS>',      '0-1'],
);

check('repeats of one letter are one repeat',
    ['^ss+$',              'i', '<SS>',      '0-1'],
    ['^s+s$',              'i', '<SS>s',     '0-2'],
    ['^s+s+$',             'i', '<SS>',      '0-1'],
    ['^s*ss?$',            'i', '<SS><SS>',  '0-2'],
    ['^(?:s?){2}$',        'i', '<SS>',      '0-1'],
    ['^(?:s{2}){2}$',      'i', 's<SS>s',    '0-3'],
    ['^(?:s+){2}$',        'i', '<SS>',      '0-1'],
    ['^(?:s*)*$',          'i', '<SS><SS>',  '0-2'],
    ['^s+s$',              'i', 's',         '-'],
);

check('letters before and after alternatives',
    ['^(?:a|s)s$',         'i', '<SS>',      '0-1'],
    ['^s(?:a|s)$',         'i', '<SS>',      '0-1'],
    ['^(?:a|s)street$',    'i', '<SS>treet', '0-6'],
    ['^(?:a|s)street$',    'i', 's<ST>reet', '0-6'],
    ['^(?:a|s)sss$',       'i', '<SS><SS>',  '0-2'],
    ['^(?:a|s)sss$',       'i', 's<SS>s',    '0-3'],
    ['^f(?:f|l)i$',        'i', '<FFI>',     '0-1'],
    ['^f(?:|f)i$',         'i', '<FI>',      '0-1'],
    ['^f(?:|f)i$',         'i', '<FFI>',     '0-1'],
    ['^s(?:t(?:a|b)|x)$',  'i', '<ST>b',     '0-2'],
    ['^(?:a|(?:b|s))s$',   'i', '<SS>',      '0-1'],
    ['^(?|a|s)s$',         'i', '<SS>',      '0-1'],
    ['^(?:a|s)x$',         'i', '<SS>x',     '-'],
);

# The first alternative that matches is still the one that is used.
check('the order of alternatives',
    ['(?:s|ss)s',          'i', 'sss',       '0-2'],
    ['(?:ss|s)s',          'i', 'sss',       '0-3'],
    ['(?:s|ss)s',          'i', '<SS><SS>',  '0-1'],
    ['s(?:|s)',            'i', '<SS>',      '0-1'],
);

check('an optional letter or word',
    ['^s?s$',              'i', '<SS>',      '0-1'],
    ['^s??s$',             'i', '<SS>',      '0-1'],
    ['^ss?$',              'i', '<SS>',      '0-1'],
    ['^sx?s$',             'i', '<SS>',      '0-1'],
    ['^sx*s$',             'i', '<SS>',      '0-1'],
    ['^s(?:at)?s$',        'i', '<SS>',      '0-1'],
    ['^s.*s$',             'i', '<SS>',      '0-1'],
    ['^ff?i$',             'i', '<FFI>',     '0-1'],
    ['^ff?i$',             'i', '<FI>',      '0-1'],
    ['^<APO>?n$',          'i', '<NJ>',      '0-1'],
    ['s?s',                'i', '<SS>s',     '0-1'],
    ['s??s',               'i', 'ss',        '0-1'],
    ['^sx+s$',             'i', '<SS>',      '-'],
);

check('a letter or word with a count',
    ['^s{2}$',             'i', '<SS>',      '0-1'],
    ['^s{2,3}$',           'i', '<SS>',      '0-1'],
    ['^s{2,3}$',           'i', 's<SS>',     '0-2'],
    ['^s{0,2}$',           'i', '<SS>',      '0-1'],
    ['^s{8}$',             'i', '<SS>' x 4,  '0-4'],
    ['^(?:ts){2}$',        'i', 't<ST>s',    '0-3'],
    ['^(?:ts){1,2}$',      'i', 't<ST>s',    '0-3'],
    ['s{2,3}',             'i', 'sssss',     '0-3'],
    ['s{2,3}?',            'i', 'sssss',     '0-2'],
    ['s{1,2}?',            'i', '<SS>',      '0-1'],
    ['s{1,2}?',            'i', 's<SS>',     '0-1'],
    ['s{1,2}?$',           'i', '<SS>',      '0-1'],
    ['^s{2}$',             'i', '<SS>s',     '-'],

    # One more than what is written out.
    ['^s{9}$',             'i', 's' x 9,     '0-9'],
    ['^s{9}$',             'i', 's' . '<SS>' x 4, '-'],
    ['^s{2,9}$',           'i', '<SS>',      '-'],
);

# A repeat that is not written out matches its letters one by one, so the
# ss beside it has to stay a literal.
check('letters beside a count that is not written out',
    ['sss{0,20}',          'i', '<SS>',      '0-1'],
    ['^sss{0,7}$',         'i', '<SS>',      '0-1'],
    ['^sss{0,6}$',         'i', '<SS>',      '0-1'],
    ['^s{0,20}ss$',        'i', '<SS>',      '0-1'],
    ['^s{0,20}?ss$',       'i', '<SS>',      '0-1'],
    ['^sss{7,}$',          'i', '<SS>' . 's' x 7, '0-8'],
    ['^s{7,}ss$',          'i', 's' x 7 . '<SS>', '0-8'],
    ['^sss{6,}$',          'i', '<SS>' x 4,  '0-4'],
    ['^fff{0,7}$',         'i', '<FF>',      '0-1'],
    ['^<SS>s{0,8}$',       'i', '<SS>',      '0-1'],
    ['^s{1,8}s$',          'i', '<SS>',      '0-1'],
    ['^s{0,20}s*ss$',      'i', '<SS>',      '0-1'],
    ['^(?:ss?){9}$',       'i', 's' x 9,     '0-9'],
    ['^(?:ss|s){9,}$',     'i', '<SS>' x 9,  '0-9'],
    ['^(?:ff{0,3}){2,3}$', 'i', 'f<FF>',     '0-2'],
    ['^sss{0,20}$',        'i', 's',         '-'],
);

# A class matches one whole character, and shares none with the letter
# beside it. (?:s|t) is not the same as [st].
check('a class beside a letter',
    ['^[st]s$',            'i', '<SS>',      '-'],
    ['^(?:s|t)s$',         'i', '<SS>',      '0-1'],
    ['^s[st]$',            'i', '<SS>',      '-'],
    ['^s[st]$',            'i', '<ST>',      '-'],
    ['^s(?:s|t)$',         'i', '<ST>',      '0-1'],
    ['^s[st]$',            'i', '<LS>T',     '0-2'],
    ['^s[a-z]$',           'i', '<ST>',      '-'],
    ['^s[a-z\d]$',         'i', 's7',        '0-2'],
    ['^s[<LS>x]$',         'i', '<SS>',      '-'],
    ['^s(?:[st])$',        'i', '<SS>',      '-'],
    ['^s(?:a|[st])$',      'i', '<SS>',      '-'],
    ['^s(?:s|[tu])$',      'i', '<SS>',      '0-1'],
    ['^s(?:s|[tu])$',      'i', '<ST>',      '-'],
    ['^[st][st]$',         'i', '<SS>',      '-'],
    ['^[st]{2}$',          'i', '<SS>',      '-'],
);

check('letters next to each other if a class is left out',
    ['^s[ab]?s$',          'i', '<SS>',      '0-1'],
    ['^s[st]*s$',          'i', '<SS>',      '0-1'],
    ['^s[st]?s$',          'i', 's<SS>',     '-'],
);

# A class whose members all have the same fold is that letter.
check('a class of one letter',
    ['^[s]s$',             'i', '<SS>',      '0-1'],
    ['^[sS]s$',            'i', '<SS>',      '0-1'],
    ['^[Ss<LS>]?s$',       'i', '<SS>',      '0-1'],
    ['^[sS]+s$',           'i', '<SS>',      '0-1'],
    ['^[s]{2}$',           'i', '<SS>',      '0-1'],
    ['^[s]+$',             'i', '<SS>',      '0-1'],
    ['^(?:[s]|[t])+$',     'i', '<ST>',      '0-1'],
    ['^s[st]$',            'i', '<SS>',      '-'],
);

# One that lists a sharp s matches ss for it, but not an s of that and
# something else, unless it is in one piece with a letter.
check('a class with a character that folds to several',
    ['^[<SS>]$',           'i', 'ss',        '0-2'],
    ['^[<SS>]s$',          'i', 's<SS>',     '0-2'],
    ['^(?:a|s)s[<SS>]$',   'i', 'a<SS>s',    '0-3'],
    ['^[<SS>]s?$',         'i', 's<SS>',     '-'],
    ['^<SS>s?$',           'i', 's<SS>',     '0-2'],
    ['^[<SS>]{2}$',        'i', 's<SS>s',    '-'],
    ['^<SS>{2}$',          'i', 's<SS>s',    '0-3'],
    ['^[<SS>]+$',          'i', 's<SS>s',    '-'],
    ['^[<SS>s]s$',         'i', '<SS>s',     '0-2'],
    ['^[<SS>x]s$',         'i', 's<SS>',     '-'],
    ['^[<SS>x]s$',         'i', 'sss',       '0-3'],
);

check('something else than letters in a class',
    ['^s[^a]$',            'i', '<SS>',      '-'],
    ['^s.$',               'i', '<SS>',      '-'],
    ['^s\w$',              'i', '<SS>',      '-'],
    ['^s[\w]$',            'i', '<SS>',      '-'],
    ['^s\p{Ll}$',          'i', '<SS>',      '-'],
    ['^s(?[ [st] ])$',     'i', '<SS>',      '-'],
);

check('an extended class of one letter',
    ['^(?[ [s] ])$',       'i', 'S',         '0-1'],
    ['^(?[ [k] ])$',       'i', '<K>',       '0-1'],
    ['^(?[ [s] ])s$',      'i', 'sS',        '0-2'],
    ['^(?[ [s] ])s$',      'i', '<SS>',      '-'],
    ['^s(?[ [s] ])$',      'i', '<SS>',      '-'],
    ['^(?[ [s] ])+$',      'i', '<SS>',      '-'],
    ['^(?[ [s] ])(?:a|s)$', 'i', '<SS>',     '-'],
    ['^(?[ [s] ])s\x{100}?$', 'i', '<SS>',   '-'],
    ['^(?[ [a] ])(?[ [b] ])$', '', 'ab',     '0-2'],
);

check('a loop over letters',
    ['^s+$',               'i', '<SS>',      '0-1'],
    ['^s*$',               'i', 's<CSS>s',   '0-3'],
    ['^s+$',               'i', '<ST>',      '-'],
    ['^f+$',               'i', '<FF>f<FF>', '0-3'],
    ['^f+$',               'i', '<FFI>',     '-'],
    ['s+',                 'i', 'a<SS>s',    '1-3'],
    ['s+?',                'i', '<SS>s',     '0-1'],
    ['^s{2,}$',            'i', '<SS>',      '0-1'],
    ['^s{3,}$',            'i', '<SS>s',     '0-2'],
    ['^s{3,}$',            'i', 's<SS>',     '0-2'],
    ['^s{3,}$',            'i', '<SS><SS>',  '0-2'],
    ['^s{3,}$',            'i', '<SS>',      '-'],
    ['^s{9,}$',            'i', '<SS>' x 5,  '-'],
    ['^a+$',               'i', '<SS>',      '-'],
);

check('a loop over a class',
    ['[a-z]+',             'i', 'stra<SS>e', '0-4'],
    ['[a-z]*',             'i', 'e<FFI>x',   '0-1'],
    ['[a-z]+?$',           'i', 'e<FFI>x',   '2-3'],
    ['^[fi]+$',            'i', '<FFI>',     '-'],
    ['^[st]+$',            'i', '<ST>',      '-'],
    ['^[st]+$',            'i', '<SS>',      '-'],
    ['^(?:[st])+$',        'i', '<SS>',      '-'],
    ['^(?:[st]|[fi])+$',   'i', '<SS>',      '-'],
    ['^[st]+s$',           'i', '<SS>',      '-'],
    ['^[^a]+$',            'i', '<SS>',      '0-1'],
    ['^[\w]+$',            'i', '<ST>',      '0-1'],
);

check('a loop over alternatives that are letters',
    ['^(?:s|t)+$',         'i', '<ST>',      '0-1'],
    ['^(?:s|t)+$',         'i', '<SS>',      '0-1'],
    ['^(?:s|t)+$',         'i', '<ST><SS>',  '0-2'],
    ['^(?:(?:s|t)+|x)+$',  'i', '<ST>x',     '0-2'],
    ['^(?:f|i)*$',         'i', '<FFI>',     '0-1'],
    ['^(?:s|[t])+$',       'i', '<ST>',      '0-1'],
    ['^(?:s|ss)+$',        'i', '<SS>',      '0-1'],
    ['^(?:s|t)+?$',        'i', '<ST>',      '0-1'],
    ['^(?:s|at)+$',        'i', 'ta',        '-'],
);

# Only the letters can match a character together.
check('a loop over letters and a class',
    ['^(?:s|[tu])+$',      'i', '<SS>',      '0-1'],
    ['^(?:s|[tu])+$',      'i', 'u<SS>t',    '0-3'],
    ['^(?:s|[tu])+$',      'i', '<ST>',      '-'],
    ['^(?:s|[st])+$',      'i', '<ST>',      '-'],
    ['^(?:(?:s|[tu])+|st)+$', 'i', '<ST>',   '0-1'],
    ['^(?:[s-u]|st|f)+$',  'i', 'u<ST>f',    '0-3'],
);

check('a loop over a word',
    ['^(?:ts)+$',          'i', 't<ST>s',    '0-3'],
    ['^(?:ts)+$',          'i', 't<ST><ST>s', '0-4'],
    ['^(?:ts)*$',          'i', 't<ST>s',    '0-3'],
    ['^(?:ts){2,}$',       'i', 't<ST>s',    '0-3'],
    ['^(?:ts)+?$',         'i', 't<ST>s',    '0-3'],
    ['(?:ts)+?',           'i', 'tsts',      '0-2'],
    ['(?:ts)+',            'i', 'tstst',     '0-4'],
    ['^(?:ts)+$',          'i', 't<ST>',     '-'],
    ['^s(?:at)+$',         'i', 'satat',     '0-5'],
    ['^s(?:ta)+$',         'i', '<ST>ata',   '0-4'],
    ['^(?:as)+t$',         'i', 'asa<ST>',   '0-4'],
);

# A capture or an assertion sees the position between the letters.
check('what is between two letters keeps them apart',
    ['^(s)s$',             'i', '<SS>',      '-'],
    ['^s(s)$',             'i', '<SS>',      '-'],
    ['^(?:(s))+s$',        'i', '<SS>',      '-'],
    ['^(?=s)ss$',          'i', '<SS>',      '-'],
    ['^s(?=s)s$',          'i', '<SS>',      '-'],
    ['^s(?!t)s$',          'i', '<SS>',      '-'],
    ['^s(?<=s)s$',         'i', '<SS>',      '-'],
    ['^s\Bs$',             'i', '<SS>',      '-'],
    ['^s\bs$',             'i', '<SS>',      '-'],
    ['^s$s',               'i', '<SS>',      '-'],
    ['^s^s',               'im', '<SS>',     '-'],
    ['^s\Ks$',             'i', '<SS>',      '-'],
    ['^s(*PRUNE)s$',       'i', '<SS>',      '-'],
    ['^(s?)\1s$',          'i', '<SS>',      '-'],
    ['^s(?1)$(?(DEFINE)(s))', 'i', '<SS>',   '-'],
    ['^(?>s)s$',           'i', '<SS>',      '-'],
    ['^s?+s$',             'i', '<SS>',      '-'],
    ['^s(?-i:s)$',         'i', '<SS>',      '-'],
    ['^s(?aa:s)$',         'i', '<SS>',      '-'],
);

# Two letters beside each other in one of those are still joined.
check('the rules apply inside a group that keeps its letters',
    ['^(s?s)$',            'i', '<SS>',      '0-1'],
    ['^(?>s?s)$',          'i', '<SS>',      '0-1'],
    ['^(?>(?:a|s)s)$',     'i', '<SS>',      '0-1'],
    ['^(?=s?s$)',          'i', '<SS>',      '0-0'],
    ['^s++$',              'i', '<SS>',      '0-1'],
    ['^(?>(?:s|t)+)$',     'i', '<ST>',      '0-1'],
    ['^(?:s|t)++$',        'i', '<ST>',      '0-1'],
    ['^(?1)$(?(DEFINE)(s?s))', 'i', '<SS>',  '0-1'],
    ['^(?:(a)|s?s)$',      'i', '<SS>',      '0-1'],
);

# A possessive or atomic loop keeps what it takes. s*+ takes both letters
# of ss, so /^s*+ss$/ has never matched that, and it does not match a sharp
# s either now that the loop can take one.
check('a loop that keeps a character the rest needs',
    ['^s*+ss$',            'i', 'ss',        '-'],
    ['^s*+ss$',            'i', '<SS>',      '-'],
    ['^(?:a|s)++ss$',      'i', 'ass',       '-'],
    ['^(?:a|s)++ss$',      'i', 'a<SS>',     '-'],
    ['^(?>s*)ss$',         'i', 'ss',        '-'],
    ['^(?>s*)ss$',         'i', '<SS>',      '-'],
    ['s++',                'i', '<SS>',      '0-1'],
    ['(?>s+)',             'i', '<SS>',      '0-1'],
);

# The body of a lookaround has the rules as well, and it keeps its first
# match too. A negative one can so refuse a sharp s, where /(?!s{2})ss/ found
# one before only because the lookahead could not see the two letters in it.
# It has never matched ss. Lookbehind does not allow s+, which has no
# greatest length.
check('a loop or a count in a lookaround',
    ['(?=s+)',             'i', '<SS>',      '0-0'],
    ['^(?=s+$)',           'i', '<SS>s',     '0-0'],
    ['^(?=s+)ss$',         'i', '<SS>',      '0-1'],
    ['^(?=(?:s|t)+$)',     'i', '<ST>',      '0-0'],
    ['(?<=^s{1,2})x',      'i', '<SS>x',     '1-2'],
    ['(?<=^s?s)x',         'i', '<SS>x',     '1-2'],
    ['(?<=^(?:a|s)s)x',    'i', '<SS>x',     '1-2'],
    ['(?<!^s{2})x',        'i', 'ssx',       '-'],
    ['(?<!^s{2})x',        'i', '<SS>x',     '-'],
    ['^(?!s{2})ss',        'i', 'ss',        '-'],
    ['^(?!s{2})ss',        'i', '<SS>',      '-'],
    ['^(?!(?:a|s)s)ss',    'i', 'ss',        '-'],
    ['^(?!(?:a|s)s)ss',    'i', '<SS>',      '-'],
    ['^(?!s{3})ss',        'i', '<SS>',      '0-1'],
    ['^(?(?=s{2})ss|x)$',  'i', '<SS>',      '0-1'],
);

# A class does not take one.
check('a loop over a class leaves such a character',
    ['^[a-z]++ss$',        'i', 'ass',       '-'],
    ['^[a-z]++ss$',        'i', 'a<SS>',     '0-2'],
);

# A greedy loop gives the character back.
check('a loop that gives back a character the rest needs',
    ['^(?:a|s)+ss$',       'i', 'a<SS>',     '0-2'],
    ['^(?:a|s|t)+st$',     'i', 'a<ST>',     '0-2'],
    ['^s+ss$',             'i', 's<SS>',     '0-2'],
    ['^s+ss$',             'i', '<SS>s',     '0-2'],
    ['^s+ss$',             'i', '<SS>',      '-'],
    ['^s*ss$',             'i', '<SS>',      '0-1'],
    ['^s*ss$',             'i', 's<SS>',     '0-2'],
    ['^s*ss$',             'i', '<SS>s',     '0-2'],
);

# The last s of the loop and the letter behind it can be one character. So
# can several s and that letter, as in the ffi ligature.
check('a loop over a letter before another letter',
    ['^s+t$',              'i', '<ST>',      '0-1'],
    ['^s+t$',              'i', 'st',        '0-2'],
    ['^s+t$',              'i', '<SS>T',     '0-2'],
    ['^s+t$',              'i', '<LS><SS>s<ST>', '0-4'],
    ['^s+t$',              'i', 't',         '-'],
    ['^s+t$',              'i', '<SS>',      '-'],
    ['^s+t$',              'i', '<ST>t',     '-'],
    ['^s*t$',              'i', 't',         '0-1'],
    ['^s*t$',              'i', '<ST>',      '0-1'],
    ['^s*t$',              'i', '<SS><ST>',  '0-2'],
    ['^f+i$',              'i', '<FI>',      '0-1'],
    ['^f+i$',              'i', '<FFI>',     '0-1'],
    ['^f+i$',              'i', '<FF><FFI>', '0-2'],
    ['^f*l$',              'i', '<FFL>',     '0-1'],
    ['^f+l$',              'i', 'l',         '-'],
);

check('one that needs two letters',
    ['^s*st$',             'i', '<SS>T',     '0-2'],
    ['^s*st$',             'i', '<ST>',      '0-1'],
    ['^s+st$',             'i', '<SS>t',     '0-2'],
    ['^s+st$',             'i', 's<ST>',     '0-2'],
    ['^s+st$',             'i', '<SS><ST>',  '0-2'],
    ['^s+st$',             'i', '<ST>',      '-'],
    ['^s+st$',             'i', 'st',        '-'],
    ['^ss+t$',             'i', 's<ST>',     '0-2'],
    ['^s{2,}t$',           'i', '<SS>t',     '0-2'],
    ['^s{2,}t$',           'i', '<ST>',      '-'],
    ['^ff+i$',             'i', '<FFI>',     '0-1'],
    ['^ff+i$',             'i', '<FF>i',     '0-2'],
    ['^ff+i$',             'i', 'f<FI>',     '0-2'],
    ['^ff+i$',             'i', '<FF><FFI>', '0-2'],
    ['^ff+i$',             'i', '<FI>',      '-'],
    ['^f+fl$',             'i', '<FFL>',     '0-1'],
);

# Such a loop has one way to match from any place, so a lazy one ends in
# the same place.
check('where such a loop is',
    ['s+t',                'i', 'x<SS><ST>t', '1-3'],
    ['s+?t',               'i', 'x<SS><ST>t', '1-3'],
    ['^s*?st$',            'i', '<SS><ST>',  '0-2'],
    ['^s+ta$',             'i', '<ST>a',     '0-2'],
    ['^s+treet$',          'i', '<SS>treet', '0-6'],
    ['^[a-z]?s+t$',        'i', 'a<ST>',     '0-2'],
    ['^as+t$',             'i', 'a<ST>',     '0-2'],
    ['^(s+t)$',            'i', '<ST>',      '0-1'],
    ['^(?:s+t|x)$',        'i', '<ST>',      '0-1'],
    ['^(?:s+t){2}$',       'i', '<ST><SS>t', '0-3'],
    ['^(?:s+t)+x$',        'i', '<ST><ST>x', '0-3'],
    ['^(?>s+t)$',          'i', '<SS><ST>',  '0-2'],
    ['^(?=s+t$)',          'i', '<ST>',      '0-0'],
    ['^(?!s+t$)',          'i', '<ST>',      '-'],
    ['^s+tf+i$',           'i', '<ST><FFI>', '0-2'],
);

# These loops are over a letter that cannot be next to itself in a fold, so
# an iteration is split off.
check('a loop that gives its last letter to the next one',
    ['^<ECH>+<YWN>$', 'i', '<EW>',   '0-1'],
    ['^<ECH>+<YWN>$', 'i', '<ECH><EW>', '0-2'],
    ['^<MEN>*<NOW>$', 'i', '<MN>',  '0-1'],
    ['^<UPS>+<PSI>$', 'i', '<UP>',  '0-1'],
    ['^<APO>+n$',          'i', '<APO><NJ>', '0-2'],
);

# A character that also has the letter in front of the loop, or the one
# behind the t, cannot be told apart by the first letters, so such a loop
# is left alone. So is one with a count, or that needs three letters.
check('loops that are not changed',
    ['^(?:a|s)s+t$',       'i', 'ast',       '0-3'],
    ['^(?:a|s)s+t$',       'i', 'a<ST>',     '-'],
    ['^s+t(?:<DIA>|a)$', 'i', 'sta',      '0-3'],
    ['^s+t(?:<DIA>|a)$', 'i', '<ST>a',    '-'],
    ['^(?:s+t|s)+$',       'i', 'sst',       '0-3'],
    ['^(?:s+t|s)+$',       'i', '<ST>',      '-'],
    ['^s{3,}t$',           'i', 'ssst',      '0-4'],
    ['^s{3,}t$',           'i', 'ss<ST>',    '-'],
    ['^s{1,9}t$',          'i', 'sst',       '0-3'],
    ['^s{1,9}t$',          'i', '<ST>',      '-'],
    ['^s++t$',             'i', '<SS>t',     '0-2'],
    ['^s++t$',             'i', '<ST>',      '-'],
    ['^(?>s+)t$',          'i', '<ST>',      '-'],
    ['^(s+)t$',            'i', '<ST>',      '-'],
    ['^s+(*fold_break)t$', 'i', '<ST>',      '-'],
    ['^s+[t]$',            'i', '<ST>',      '0-1'],
    ['^s+[tu]$',           'i', '<ST>',      '-'],
    ['^s+t$',              'iaa', '<ST>',    '-'],
    ['^s+t$',              'iaa', 'sst',     '0-3'],
);

# A possessive loop leaves none of its letters, so a part that needs one
# right behind it cannot match, and is not tried.
check('an alternative that cannot match is left out',
    ['(?:s*+ss|s){2,4}',   'i', '<SS><SS>',  '0-2'],
    ['^(?:s*+ss|s)+$',     'i', '<SS>',      '0-1'],
    ['(?:s*+ss|s){7}',     'i', 'ss<LS><SS><SS><CSS>s', '0-5'],
    ['^(?:f++f|s)s$',      'i', '<SS>',      '0-1'],
    ['^s*+st$',            'i', '<ST>',      '-'],
    ['^s*+st$',            'i', 'st',        '-'],
    ['^(?>st|s)$',         'i', '<ST>',      '0-1'],
);

# The s cannot take the character, and the other alternative can. It stays,
# though it never matches the letters.
check('a fold across the end of the first alternative',
    ['^(?>s|st)$',         'i', '<ST>',      '0-1'],
    ['^(?>s|st)$',         'i', 'st',        '-'],
    ['^s(?>(?:|s+)ss){3}', 'i', 'ss<LS>s<SS>ss', '-'],
);

# Letters stay where they are in front of an atomic group. If they went into
# it, they would be missing from what the piece before them can use.
check('letters in front of an atomic group',
    ['^s?sa*+$',           'i', '<SS>',      '0-1'],
    ['^s+sa++$',           'i', '<SS>a',     '0-2'],
    ['^s?s(?>s|a)$',       'i', '<SS>s',     '0-2'],
    ['^s+?s(?>st)$',       'i', '<SS><ST>',  '0-2'],
    ['^ss*+$',             'i', '<SS>',      '-'],
    ['^s(?>s)$',           'i', '<SS>',      '-'],
    ['^(?>s)s$',           'i', '<SS>',      '-'],
    ['^s++s$',             'i', '<SS>',      '-'],
);

check('modifiers',
    ['^s?s$',              '',    '<SS>',    '-'],
    ['^s+$',               '',    '<SS>',    '-'],
    ['^s?s$',              'iaa', '<SS>',    '-'],
    ['^(?:s|t)+$',         'iaa', '<SS>',    '-'],
    ['^s?s$',              'ia',  '<SS>',    '0-1'],
    ['^(?:s|t)+$',         'ia',  '<SS>',    '0-1'],
    ['^s?s$',              'iu',  '<SS>',    '0-1'],
    ['^(?i:s?s)$',         '',    '<SS>',    '0-1'],
    ['^s?s<ST>?$',         'i',   '<SS>',    '0-1'],
);

# Under /d a sharp s in a string that is not UTF-8 has no case fold. The
# letters that are brought together and the loops keep to that.
{
    my $bytes = spell('<SS>');
    utf8::downgrade($bytes);
    for my $pattern ('^s?s$', '^(?:a|s)s$', '^s{2,3}$', '^s+$',
                     '^(?:s|t)+$', '^(?:s|[tu])+$', '^(?:ss)+$')
    {
        ok($bytes !~ /$pattern/i, "/$pattern/i does not match a sharp s in bytes");
        ok($bytes =~ /$pattern/iu, "/$pattern/iu does");
        ok($bytes =~ /$pattern/ia, "and so does /$pattern/ia");
    }

    ok("${bytes}t" !~ /^s+t$/i, 'nor does a loop before another letter');
    ok("${bytes}t" =~ /^s+t$/iu, 'but it does under /u');
    ok("s$bytes" . 't' !~ /^s+st$/i, 'nor one that needs two letters');
    ok("s$bytes" . 't' =~ /^s+st$/iu, 'but that does under /u');
    ok('sst' =~ /^s+st$/i, 'and both match letters');
}

# A branch reset that has no captures, or one alternative, is a plain group.
check('letters in and beside a branch reset',
    ['^(?|s)s$',           'i', '<SS>',      '0-1'],
    ['^(?|s)(?:s)$',       'i', '<SS>',      '0-1'],
    ['^(?:s)(?|s)$',       'i', '<SS>',      '0-1'],
    ['^(?|f)f$',           'i', '<FF>',      '0-1'],
    ['^(?|(?|f)f)i$',      'i', '<FFI>',     '0-1'],
    ['^(?|a|s)s$',         'i', '<SS>',      '0-1'],
    ['^s(?|a|s)$',         'i', '<SS>',      '0-1'],
    ['^(?|s|t)+$',         'i', '<ST>',      '0-1'],
    ['^(?|s)?s$',          'i', '<SS>',      '0-1'],
    ['^s(?|s(a))$',        'i', '<SS>a',     '0-2'],
    ['^s(?|s(a)|(b))$',    'i', '<SS>a',     '0-2'],
    ['^(?|(s))s$',         'i', '<SS>',      '-'],
    ['^(?|(s)|(t))s$',     'i', '<SS>',      '-'],
    ['^(?|(a)|s)s$',       'i', '<SS>',      '0-1'],
);

# The captures are those of the alternative that matched.
for my $case (
    ['^s(?:t|(a))$',       '<ST>',   'undef'],
    ['^s(?:t|(a))$',       'sa',     'a'],
    ['^(?:(a)|s)s$',       'as',     'a'],
    ['^(?:(a)|(s))?s(b)$', 'sb',     'undef undef b'],
    ['^(?:(a)|(b)|s)s$',   'bs',     'undef b'],
    ['^(?|(a)|s(b))s$',    'sbs',    'b'],
    ['^(?|(a)|s)s(b)$',    '<SS>b',  'undef b'],
    ['^(?|s(a))s(b)$',     'sasb',   'a b'],
    ['^s(?|s(a))(?|(b)|(c)(d))(e)$', '<SS>acde', 'a c d e'],
    ['^(?<x>a)?s?s$',      'a<SS>',  'a'],
) {
    my ($pattern, $text, $expected) = @$case;
    my $subject = spell($text);
    utf8::upgrade($subject);
    my @got = $subject =~ /$pattern/i;
    is("@{[map { $_ // 'undef' } @got]}", $expected,
       "captures of /$pattern/i on $text");
}

# A text of more than 255 letters is several literals.
{
    my $long = 'st' x 200;
    ok("${long}s" =~ /^(?:a|s)$long$/i ? 0 : 1, 'a long text does not match a shorter one');
    ok("s$long" =~ /^(?:a|s)$long$/i, 'a long text after an alternative');
    ok(('st' x 400) =~ /^(?:$long){2}$/i, 'a long text with a count');
}

# A pattern whose letters are all in classes matches the same with both
# compilers.
{
    my $prog = q{
        my @subjects = map { utf8::upgrade($_); $_ }
            (chr 0xdf), (chr 0xfb06), (chr 0xfb03), (q{s} . chr 0xdf),
            (chr(0xdf) . q{s}), q{ss}, q{sss}, q{ffi}, (chr(0xfb00) . q{i});
        for my $rx (qr/^[st]+$/i, qr/^[a-z]+$/i, qr/^[a-z]++$/i, qr/^[st][st]$/i,
                    qr/^[st]{2,3}$/i, qr/^(?:[st]|[fi])+$/i, qr/^(?>[f-i]*)$/i,
                    qr/^[\xDF]$/i, qr/^[\xDFx]+$/i, qr/^[\xDF][st]?$/i,
                    qr/^[\xDF]{1,2}$/i, qr/^[^a]+$/i, qr/^(?:a|[st])[st]$/i)
        {
            print map { 0 + ($_ =~ $rx) } @subjects;
            print q{ };
        }
    };
    my %got;
    for my $nurex (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        $got{$nurex} = runperl(prog => $prog, stderr => 1);
    }
    like($got{0}, qr/\A(?:[01]{9} ){13}\z/, 'classes with the original compiler');
    is($got{1}, $got{0}, 'classes match the same with the new one');
}

# The original compiler joins letters only if nothing but groups is between
# them.
{
    local $ENV{PERL_NUREX} = 0;
    is(runperl(prog => q{
        my $s = chr 0xdf;
        print 0 + ($s =~ $_)
            for qr/^ss$/iu, qr/^(?:s)s$/iu, qr/^s?s$/iu, qr/^[st]s$/iu,
                qr/^(?:a|s)s$/iu, qr/^s+$/iu, qr/^[a-z]+$/iu;
    }, stderr => 1), '1100000', 'the original compiler joins literals only');

    # Its loops do not take a sharp s, which is then left for the ss.
    is(runperl(prog => q{
        print 0 + ((q{a} . chr 0xdf) =~ $_)
            for qr/^as*+ss$/iu, qr/^[a-z]++ss$/iu, qr/^a(?>s*)ss$/iu,
                qr/^as++$/iu, qr/^a(?>s+)$/iu;
    }, stderr => 1), '11100', 'nor does it let a loop take a sharp s');
}

# The debug output has the pattern as it was rewritten.
{
    local $ENV{PERL_NUREX} = 1;
    my $out = runperl(prog => q{use re Debug => q(ALL); }
                            . q{my @x = (qr/(?:a|s)s[st]+/i, qr/s?s(?:[tu]){1,2}/i); }
                            . q{print STDERR q(done)},
                      stderr => 1);
    like($out, qr/\[st\]\+/, 'a class with a quantifier behind rewritten letters');
    like($out, qr/\[tu\]\{1,2\}/, '... and one that had it on a group');
    like($out, qr/done/, 'the program goes on');
}

{
    my $pattern = '^(*fc:i[^s])$|^(?d:\w)$';
    my $byte = chr utf8::unicode_to_native(0xE9);
    my $rx = qr/$pattern/ii;
    like($char{IDOT}, $rx, 'a class supplies a wide folded letter');
    unlike($byte, $rx, 'the generated letter leaves a sibling /d in byte mode');
    utf8::upgrade($pattern);
    my $wide = qr/$pattern/ii;
    like($char{IDOT}, $wide, 'the UTF-8 spelling matches the same fold');
    like($byte, $wide, 'the UTF-8 pattern selects Unicode rules for /d');
}

{
    no warnings 'experimental::uniprop_wildcards';
    my $member = '\p{name=/^LATIN SMALL LETTER I WITH DOT ABOVE AND ACUTE\z/}';
    my $subject = "\x{fb03}\x{307}\x{301}";
    unlike($subject, qr/^ff$member$/iia, 'the wildcard member starts at a character boundary');
    like($subject, qr/^(*fc:ff$member)$/iia, 'a fold can enter the computed word in (*fc)');
    like($subject, qr/^(*fc:ff(?[ $member ]))$/iia, 'a fold can enter the extended set word');
}

check('folding class scope',
    ['^(*fold_classes:[a-z]+)$',       'iiu', 'stra<SS>e', '0-6'],
    ['^(*fc:[st]s)$',                   'ii', '<SS>',      '0-1'],
    ['^(*fc:[st][st])$',               'iiu', '<SS>',      '0-1'],
    ['^(*fc:(?:[a-z])[a-z])$',         'iiu', '<SS>',      '0-1'],
    ['^(*fc:[a-z])(*fc:[a-z])$',        'ii', '<SS>',      '0-1'],
    ['^(*fc:(*fc:[a-f])(?:[a-f][a-z]))$', 'iiu', '<FFI>', '0-1'],
    ['^(*fc:([a-z])[a-z])$',           'iiu', '<SS>',      '-'],
    ['^(*fc:[fi][fi][fi][fi])$',       'iiu', '<FFI>f',    '0-2'],
    ['^(*fc:[fi][fi][fi][fi])$',       'iiu', 'f<FFI>',    '0-2'],
    ['^(*fc:[fi][fi][fi][fi])$',       'iiu', '<FI><FI>',  '0-2'],
    ['^(*fc:[fi][fi][fi][fi])$',       'iiu', '<FI>f',     '-'],
    ['^(*fc:s?(?ii:[st]))$',            'iiu', '<SS>',      '0-1'],
    ['^(*fc:s[a-z]+)$',                'iiu', '<SS>',      '0-1'],
    ['^(*fc:h\D)$',                    'iiu', 'h1',        '-'],
    ['^(*fc:i\p{M})$',                 'iiu', "i\x07",     '-'],
    ['^(*fc:\p{L}n)$',                 'iiu', "\xbc"."n",  '-'],
    ['^(*fc:a[^\xbe])$',               'iiu', "a\xbe",     '-'],
    ['^(*fc:i[^x])$',                  'iiu', 'i<DOT>',    '0-2'],
    ['^(*fc:i[^s])$',                  'iiu', '<IDOT>',    '0-1'],
    ['^(*fc:j[^x])$',                  'iiu', '<JCARON>',  '0-1'],
    ['^(*fc:h\D)$',                    'iiu', '<HLINE>',   '0-1'],
    ['^(*fc:\Dn)$',                    'iiu', '<NJ>',      '0-1'],
    ['^(*fc:[\x{1E96}-\x{1E97}])$',    'iiu', 'h1',        '-'],
    ['^(*fc:[\x{1E96}-\x{1E97}])$',    'iiu', '<HLINE>',   '0-1'],
    ['^(*fc:[\x{1E96}-\x{1E97}])$',    'iiu', 'h<MACRON>', '0-2'],
    ['^(*fc:[\x{148}-\x{149}])$',       'ii', '<NJ>',      '0-1'],
    ['^(*fc:[\x{100}-\x{17F}])$',      'iiu', "i\x07",     '-'],
    ['^(*fc:[\x{12F}-\x{130}])$',      'iiu', '<IDOT>',    '0-1'],
    ['^(*fc:[\x{12F}-\x{130}])$',      'iiu', 'i<DOT>',    '0-2'],
    ['^(*fc:[\x{0}-\x{10FFFF}])$',     'iiu', 'h1',        '-'],
    ['^(*fc:ai[^x])$',                 'iiu', 'a<IDOT>',   '0-2'],
    ['^(*fc:ai[^x])$|<SNOW>',          'iiu', 'a<IDOT>',   '0-2'],
    ['^(*fc:ai\p{M})$',                'iiu', 'a<IDOT>',   '0-2'],
    ['^(*fc:xj[^x])$',                 'iiu', 'x<JCARON>', '0-2'],
    ['^(*fc:[^x]na)$',                 'iiu', '<NJ>a',     '0-2'],
    ['^(*fc:a[^x][^x])$',              'iiu', 'a<FF>',     '0-2'],
    ['^(*fc:a[^x][^x])$|<SNOW>',       'iiu', 'a<FF>',     '0-2'],
    ['^(*fc:a\w\w)$',                  'iiu', 'a<SS>',     '0-2'],
    ['^(*fc:a\w\w)$|<SNOW>',           'iiu', 'a<SS>',     '0-2'],
    ['^(*fc:s[a-z][a-z])$',            'iiu', 's<SS>',     '0-2'],
    ['^(*fc:\w\ws)$',                  'iiu', '<SS>s',     '0-2'],
    ['^(*fc:[a-z]s[a-z])$',            'iiu', 'a<SS>',     '0-2'],
    ['^(*fc:[a-z]f(?:[a-z]|n))$',       'iiu', '<FF>a',     '0-2'],
    ['^(*fc:[a-z]f(?:[a-z]n)?)$',      'iiu', '<FF>',      '0-1'],
    ['^(*fc:[a-z]i(?:\w|x))$',         'iiu', '<FI>a',     '0-2'],
    ['^(*fc:[a-z]i(?:\w|x))$|<SNOW>',  'iiu', '<FI>a',     '0-2'],
    ['^(*fc:(?:a|s)s[a-z][a-z])$',      'iiu', 'as<SS>',    '0-3'],
    ['^(*fc:[a-z][a-z]s[a-z]?)$',       'iiu', 'a<SS>',     '0-2'],
    ['^(*fc:[a-z][a-z]s[a-z]?)$',       'iiu', '<SS>s',     '0-2'],
    ['^(*fc:t?s[a-z][a-z])$',           'iiu', '<SS>a',     '0-2'],
    ['^(*fc:.[f-l]f[a-z]??)$',          'iiu', 'x<FF>',     '0-2'],
    ['^(*fc:[a-z][f-l]fi?)',            'ii', 'a<FF><SS>', '0-2'],
    ['^(*fc:f[a-z]s[st]ss(?:[f-l]n[a-z]|[^x].)?)$', 'iiu', '<FF><ST><SS><FF>', '0-4'],
    ['^(*fc:(?:\w|x)i\p{M})$',         'iiu', 'a<IDOT>',   '0-2'],
    ['^(*fc:(?:\w|x)i\p{M})$|<SNOW>',  'iiu', 'a<IDOT>',   '0-2'],
    ['^(*fc:[\xdf\w])$',               'iiu', '<FF>',      '-'],
    ['^(*fc:[\xdf\w])$',               'iiu', 'ss',        '0-2'],
    ['^(*fc:[\xdf\w]s)$',              'iiu', '<SS>',      '0-1'],
    ['^(*fc:[\xdf\w])$',               'iia', '<LS>',      '0-1'],
    ['^(*fc:\P{Cn})$',                 'iiu', '<SS>',      '-'],
    ['^(*fc:\P{Cn}\P{Cn})$',           'iiu', '<SS>',      '0-1'],
    ['^(*fc:[^\p{Cn}])$',              'iiu', '<FF>',      '-'],
    ['^(*fc:\p{Ccc=0})$',              'iiu', '<FF>',      '-'],
    ['^(*fc:\p{Nv=NaN})$',             'iiu', '<FF>',      '-'],
    ['^(*fc:(?[ [\x{FB00}] ]))$',      'iiu', '<FF>',      '0-1'],
    ['^(*fc:(?[ [\x{FB00}] ]))$',      'iiu', 'ff',        '0-2'],
    ['^(*fc:(?[ [\x{FB00}] ]))$|\x{2603}', 'ii', '<FF>', '0-1'],
    ['^(*fc:(?[ [\x{FB00}-\x{FB00}] ]))$|\x{2603}', 'iiu', '<FF>', '0-1'],
    ['^(*fc:(?[ [\x{FB00}a]-[a] ]))$|\x{2603}', 'iia', '<FF>', '0-1'],
    ['^(*fc:(?[ [s] ])[st])$',         'iiu', '<SS>',      '0-1'],
    ['^(*fc:(?[ [s] ])[st])$|\x{2603}', 'iiu', '<SS>',     '0-1'],
    ['^(?:(*fc:x)|s*+ss|s)+$',          'ii', '<SS>',      '0-1'],
    ['^(?:(?-i:(*fc:x))|(?>s|sa)s)$',   'ii', '<SS>',      '0-1'],
    ['^(?:(*fc:x)|(?>s|sa)s)$',         'ii', '<SS>',      '0-1'],
    ['(?<=(*fc:[st][st]))x',           'iiu', '<SS>x',     '1-2'],
    ['^(*fc:[a-z]?[a-z])$',            'iiu', '<SS>',      '0-1'],
    ['^(*fc:[a-z]??[a-z])$',            'ii', '<SS>',      '0-1'],
    ['^(*fc:[a-z][a-z]?)$',            'iiu', '<SS>',      '0-1'],
    ['^(*fc:[a-z][a-z0-9]*)$',          'ii', '<SS>0',     '0-2'],
    ['^(*fc:[a-z]s*)$',                 'ii', '<SS>',      '0-1'],
    ['^(*fc:[a-z]s+)$',                'iiu', '<SS>',      '0-1'],
    ['^(*fc:\w\w+)$',                  'iiu', '<FFI>',     '0-1'],
    ['^(*fc:[a-z]?[a-z][a-z])$',        'iiu', '<SS>',      '0-1'],
    ['^(*fc:[a-z]*[a-z0-9])$',          'ii', '<SS>',      '0-1'],
    ['^(*fc:[a-z]+s)$',                'iiu', '<SS>',      '0-1'],
    ['^(*fc:s+[a-z])$',                 'ii', '<SS>',      '0-1'],
    ['^(*fc:s+[a-z])$',                'iiu', 's<ST>',     '0-2'],
    ['^(*fc:[a-f]+[f-z]+)$',           'iiu', '<FI>',      '0-1'],
    ['^(*fc:[a-f]+[f-z]+)$',            'ii', '<FFI>z',    '0-2'],
    ['^(*fc:[a-f]*?[f-z]+?)',          'iiu', '<FFI>z',    '0-1'],
    ['^(*fc:[a-f]+?[f-z]+)',           'iiu', '<FFI>z',    '0-2'],
    ['^(*fc:[a-f]*[f-z]?)$',            'ii', '<FFI>',     '0-1'],
    ['^(*fc:[a-f]*?[f-z]??)',          'iiu', '<FFI>',     '0-0'],
    ['^(*fc:[a-f]?[f-z]?)',            'iiu', '<FI>',      '0-1'],
    ['^(*fc:[a-f]??[f-z]?)',           'iiu', '<FI>',      '0-0'],
    ['^(*fc:[a-z]x?[a-z])$',           'iiu', '<SS>',      '0-1'],
    ['^(*fc:[a-z]x??[a-z])$',           'ii', '<SS>',      '0-1'],
    ['^(*fc:[a-z]x?[a-z])$',            'ii', 'sxs',       '0-3'],
    ['^(*fc:[a-z]x?[a-z])$',            'ii', 'sx',        '0-2'],
    ['^[sa]++s+$',                    'iu', 's<SS>',     '0-2'],
    ['^(*fc:[sa]++s+)$',              'iiu', 's<SS>',     '-'],
    ['^(*fc:[^\d][^x])$',              'iiu', '<FF>',      '0-1'],
    ['^(*fc:[^x]s)$',                    'ii', '<SS>',      '0-1'],
    ['^(*fc:s[^x])$',                    'ii', '<SS>',      '0-1'],
    ['^(*fc:[^s]+)$',                  'iiu', '<SS>',      '-'],
    ['^(*fc:(?:[^x]{1,2})+)$',          'ii', 'xx',        '-'],
    ['^(*fc:(?:[^x]{1,2})+)$',          'ii', 'AF',        '0-2'],
    ['^(*fc:(?:[^,]+)+)$',              'ii', ',,',        '-'],
    ['^(*fc:(?:\S+?)+)$',               'ii', '  ',        '-'],
    ['^(*fc:(?:.+?)+y)$',               'ii', 'ay',        '0-2'],
    ['^(*fc:(?:[^x]|s)+)$',             'ii', 'xx',        '-'],
    ['^(*fc:\P{ASCII}s)$',              'ii', 'ss',        '-'],
    ['^(*fc:\P{ASCII}s)$',             'iiu', 'ss',        '-'],
    ['^(*fc:\P{ASCII}t)$',              'ii', 'st',        '-'],
    ['^(*fc:\P{ASCII}+)$',              'ii', '<SS>',      '-'],
    ['^(*fc:[[:^ascii:]]s)$',           'ii', 'ss',        '-'],
    ['^(*fc:\p{Block: Latin_Extended_A}s)$', 'ii', 'ss',   '0-2'],
    ['^(*fc:\W)s$',                    'iia', 'ss',        '-'],
    ['^(*fc:\w)$',                       'ii', '<SS>',      '-'],
    ['^(*fc:\w\w)$',                     'ii', '<FF>',      '0-1'],
    ['^(*fc:\w\w*)$',                    'ii', '<SS>',      '0-1'],
    ['^(*fc:\w*\w)$',                   'iiu', '<SS>',      '0-1'],
    ['^(*fc:\w\w*?)$',                   'ii', '<FFI>',     '0-1'],
    ['^(*fc:\p{L}\p{L})$',               'ii', '<FF>',      '0-1'],
    ['^(*fc:[[:alpha:]][[:alpha:]])$', 'iiu', '<FF>',      '0-1'],
    ['^(*fc:.)$',                       'iiu', '<SS>',      '-'],
    ['^(*fc:..)$',                       'ii', '<FF>',      '0-1'],
    ['^(*fc:\N\N)$',                    'iiu', '<FF>',      '0-1'],
    ['^(*fc:[\N{U+DE}-\N{U+E0}])$',    'iiu', 'ss',        '0-2'],
    ['^(*fc:[st])[st]$',               'iiu', '<SS>',      '0-1'],
    ['^(*fc:(?^iu:[st][st]))$',        'iiu', '<SS>',      '-'],
    ['^(*fc:[a-z]+)$',                   '', '<SS>',      '-'],
    ['^(*fc:(?1))$(?(DEFINE)([st][st]))',
                                      'iiu', '<SS>',      '0-1'],
    ['^(?1)$(?(DEFINE)((*fc:[st][st])))',
                                      'iiu', '<SS>',      '0-1'],
);

# A plain group is no boundary, also within a repeat or an alternative.
check('scoped classes in plain groups',
    ['^(?:(*fc:[a-z])(*fc:[a-z]))?$',    'iiu', '<SS>',      '0-1'],
    ['^(?:(*fc:[a-z])(*fc:[a-z])|x)$',   'iiu', '<SS>',      '0-1'],
    ['^(*fc:(?:(?:[a-z])[a-z])+)$',      'iiu', '<SS>',      '0-1'],
    ['^(*fc:[a-z])(*fc:[a-z])$',         'iiu', '<SS>',      '0-1'],
    ['^(*fc:(?:[a-z])[a-z])$',           'iiu', '<SS>',      '0-1'],
    ['^(*fc:(?:[a-z][a-z])+)$',          'iiu', '<SS>',      '0-1'],

    # Deeper, and at the other side.
    ['^(*fc:(?:x|(?:[a-f](?:[a-z]))+))$', 'ii', '<FF><FI>',  '0-2'],
    ['^(*fc:(?>(?:[a-f])[f-l]))$',       'iiu', '<FL>',      '0-1'],
    ['^(*fc:(?:(?:\w)\w)??)$',            'ii', '<IDOT>',    '0-1'],

    # The letters have to be there, and the group cannot be left out.
    ['^(*fc:(?:(?:[a-z])[a-z])+)$',      'iiu', '<SS>s',     '-'],
    ['^(*fc:(?:(?:[a-e])[a-z])+)$',      'iiu', '<SS>',      '-'],
    ['^(?:(*fc:[a-z])(*fc:[a-r])|x)$',   'iiu', '<SS>',      '-'],
    ['^(?:(*fc:[a-z])[a-z])?$',          'iiu', '<SS>',      '0-1'],

    # A capture is a boundary there too.
    ['^(*fc:(?:([a-z])[a-z])+)$',        'iiu', '<SS>',      '-'],
    ['^(?:(*fc:([a-z]))(*fc:[a-z])|x)$', 'iiu', '<SS>',      '-'],
    ['^(*fc:(?:([a-z][a-z]))+)$',        'iiu', '<SS>',      '0-1'],
);

# In a loop of alternatives a property is a class like any other.
check('a scoped property in a loop of alternatives',
    ['^(*fc:(?:\P{Cn}|x)+)$',            'iiu', '<SS>',      '0-1'],
    ['^(*fc:(?:x|\P{Cn})+)$',             'ii', 'x<FFI>',    '0-2'],
    ['^(*fc:(?:\p{L}|x)+)$',             'iiu', '<SS>',      '0-1'],
);

{
    my $byte = chr utf8::unicode_to_native(0xDF);
    my $wide = $byte;
    utf8::upgrade($wide);
    my $one = qr/\A(*fc:.)\z/dii;
    my $two = qr/\A(*fc:[^x][^x])\z/dii;
    like($byte, $one, '/d scoped dot takes a byte sharp s as one letter');
    unlike($wide, $one, '/d scoped dot needs a fold of one letter in UTF-8');
    unlike($byte, $two, '/d scoped classes do not share a byte sharp s');
    like($wide, $two, '/d scoped classes share a UTF-8 sharp s');
    my $spelling = optimize(q{(?iiu:(*fc:[st][st]))});
    like($wide, qr/\A$spelling\z/, 'optimized source keeps the fold scope');
    my $opaque = qr/[st][st]/iu;
    unlike($wide, qr/\A(*fc:$opaque)\z/iiu,
           'an interpolated qr keeps its own class scope');
    my $scope = qr/(*fc:x)/ii;
    like($wide, qr/\A(?:$scope|(?>s|sa)s)\z/ii,
         'an interpolated scope leaves the other arm eligible for simplification');

    my $runs = 0;
    ok($wide =~ /\A(*fc:[st][st])(?{ $runs++ })\z/iiu,
       'a fold may end before a code block');
    is($runs, 1, 'a shared fold supplies one way to enter the code block');
}

{
    my $long_s = chr utf8::unicode_to_native(0x17F);
    my $kelvin = chr utf8::unicode_to_native(0x212A);
    my $eacute = chr utf8::unicode_to_native(0xE9);
    utf8::upgrade($eacute);
    like($long_s, qr/\A(*fc:\w)\z/iia, 'scoped ASCII word tests the letter');
    like($kelvin, qr/\A(*fc:[a-z])\z/iia, 'the scoped range takes Kelvin as k');
    unlike($long_s, qr/\A(*fc:\w)\z/iiaa, '/aa keeps the ASCII fold boundary');
    unlike($long_s, qr/\A(*fc:\P{ASCII})\z/ii, 'long s folds to an ASCII letter');
    unlike($kelvin, qr/\A(*fc:\P{ASCII})\z/ii, 'Kelvin folds to an ASCII letter');
    like($eacute, qr/\A(*fc:\P{ASCII})\z/ii, 'e-acute folds to a non-ASCII letter');
    like($long_s, qr/\A(*fc:\p{ASCII})\z/ii, 'ASCII includes the letter of long s');
    unlike($long_s, qr/\A(*fc:[^s])\z/ii, 'a negated class excludes long s with s');
    unlike('s', qr/\A(*fc:[^\x{17F}])\z/ii, 'a negated class excludes s with long s');
    like('s', qr/\A(*fc:[\x{17F}])\z/ii, 'an explicit long s includes the letter s');
}

{
    my $above = chr 0x110000;
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    unlike($above, qr/\A(*fc:(?:\P{Cn}|x)+)\z/ii, 'a code point above Unicode in a loop');
    ok(@warnings && !(grep { !/non-Unicode/ } @warnings), 'warns about the property');
    @warnings = ();
    like($above, qr/\A(*fc:(?:[^x]|\P{Cn})+)\z/ii, '... taken by another alternative');
    is("@warnings", '', 'does not');
}

{
    my $classes = '[fi]' x 48;
    my $subject = $char{FFI} x 16;
    like($subject, qr/\A(*fc:$classes)\z/iiu,
         'many adjacent classes can share folds in the same match');
}

{
    my $classes = '[a-z]' x 2300;
    like('x', qr/\A(?:(*fc:$classes)|x)\z/iiu, 'long class run in an alternative');
    like('', qr/\A(?: (*fc:$classes) )?\z/iiux, 'long optional class run');
}

{
    local $ENV{PERL_NUREX} = 1;
    my $out = runperl(prog => q{use re Debug => q(DUMP); }
                           . q{my $p = q{(*fc:[\x{0}-\x{10FFFF}])}; }
                           . q{my $rx = qr/$p/iiu; print STDERR qq(compiled\n);},
                      stderr => 1);
    like($out, qr/^compiled$/m, 'debug compilation of a byte-spelled wide range');
}

{
    for my $case (['(*fc)', qr/requires a terminating ':'/],
                  ['(*fc:', qr/Unterminated/],
                  ['(*FC:a)', qr/Unknown verb pattern 'FC'/],
                  ['(*fcx:a)', qr/Unknown '\(\*\.\.\.\)' construct 'fcx'/]) {
        my ($pattern, $message) = @$case;
        ok(!eval { qr/$pattern/i }, "rejects /$pattern/");
        like($@, $message, 'reports the invalid scope');
    }

    local $ENV{PERL_NUREX} = 0;
    for my $name (qw(fc fold_classes)) {
        like(runperl(prog => "qr/(*$name:[st])/i", stderr => 1),
             qr/Unknown '\(\*\.\.\.\)' construct '$name'/,
             "the original compiler reports $name as unknown");
    }
}

{
    my $pattern = q{(*fc:\p{IsNurexScopeNotDefined})};
    ok(!eval { qr/$pattern/i }, 'reject a property deferred to match time');
    like($@, qr/property resolved at match time/, 'explain the scope restriction');

    sub IsNurexScopeFixed { "0061\n" }
    like('a', qr/\A(*fc:\p{IsNurexScopeFixed})\z/ii,
         'a property defined at compile time can be projected');
}

check('folds across alternatives and repeated classes',
    ['^(*fc:(?:\w|-)(?:\w|-))$',         'iiu', '<SS>',      '0-1'],
    ['^(*fc:(?:\w|-)(?:\w|-))$',         'iiu', 'ss',        '0-2'],
    ['^(*fc:(?:[a-z][a-z])+)$',          'iiu', 'a<SS>a',    '0-3'],
    ['^(*fc:(?:[a-z][a-z])+)$',          'iiu', 'assa',      '0-4'],
    ['^(*fc:[a-f]++i)$',                 'iiu', '<FI>',      '0-1'],
    ['^(*fc:[a-f]++i)$',                 'iiu', 'fi',        '0-2'],

    # Two classes and a letter do share.
    ['^(*fc:[a-f][a-f]i)$',              'iiu', '<FFI>',     '0-1'],
);

check('a scoped class in an alternative that cannot match',
    ['^(?:s*+ss(*fc:[ab])|s)+$',         'iiu', '<SS>',      '0-1'],
    ['^(?:s*+ss(*fc:[ab])|s)+$',         'iiu', 'ss',        '0-2'],
    ['^(?:s*+ss[ab]|s)+$',               'iu', '<SS>',      '0-1'],
);

check('folds in a negative lookahead or an atomic group',
    ['^(*fc:(?!(?:[a-z][a-z])+$)[a-z]+)$', 'iiu', 'a<SS>a',  '-'],
    ['^(*fc:(?!(?:[a-z][a-z])+$)[a-z]+)$', 'iiu', 'assa',    '-'],
    ['^(*fc:(?>[^a]+?a??s))$',           'iiu', '<SS>s',     '-'],
    ['^(*fc:(?>[^a]+?a??s))$',           'iiu', 'sss',       '-'],
    ['^(*fc:(?:[^a]+?a??s)?+)$',         'iiu', '<SS>s',     '-'],
    ['^(*fc:(?:[^a]+?a??s)?+)$',         'iiu', 'sss',       '-'],
);

# Under /d some loops miss folds in a UTF-8 subject, so here /ii and /iiu are
# not the same. The escapes keep the pattern itself in bytes.
{
    my ($sharp_s, $e_acute, $micro) =
        map { sprintf '\x%02x', utf8::unicode_to_native($_) } 0xDF, 0xE9, 0xB5;

    # A class that lists or excludes a sharp s.
    for my $case (["[^$sharp_s]+",       '<IDOT>', '-'],
                  ["[^$sharp_s]+",       '<FF>', '-'],
                  ["[$sharp_s\\D]+",     '<FF>', '0-1'],
                  ["[${sharp_s}a-z]+",   '<FF>', '0-1'])
    {
        my ($loop, $text, $under_d) = @$case;
        check('a loop over a class with a sharp s under /d',
            ["^(*fc:$loop)\$",            'ii', $text,       $under_d],
            ["^(*fc:$loop)\$",           'iiu', $text,       '0-1'],
            ["^(*fc:$loop)\$|<SNOW>",     'ii', $text,       '0-1'],
        );
    }

    for my $loop ("(?:$e_acute|\\D)+", "(?:$e_acute|[a-z])+",
                  "(?:x$e_acute|\\D)+")
    {
        check('a loop with a letter above ASCII in an alternative under /d',
            ["^(*fc:$loop)\$",            'ii', '<FF>',      '0-1'],
            ["^(*fc:$loop)\$",           'iiu', '<FF>',      '0-1'],
        );
    }

    # Such letters are no problem in a class.
    check('other letters above ASCII in a scoped class under /d',
        ["^(*fc:[^$e_acute]+)\$",         'ii', '<FF>',      '0-1'],
        ["^(*fc:[$e_acute\\D]+)\$",       'ii', '<FF>',      '0-1'],
    );

    check('a loop with a micro sign in an alternative',
        ["^(*fc:(?:$micro|\\D)+)\$",     'iiu', '<FF>',      '0-1'],
        ["^(*fc:(?:$micro|\\D)+)\$|<SNOW>", 'ii', '<FF>',    '0-1'],
    );
}

done_testing();
