#!./perl

# (*fold_break) matches everywhere. Under /i, no character that folds to
# several letters can match across it, so that s(*fold_break)s does not match
# a sharp s and ss does. Both regex compilers have it. Joining letters over
# more than the edge of a group is only done by the new one. (*fb) is the same.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;

my %char = (
    SS  => "\N{U+DF}",      # sharp s, folds to ss
    ST  => "\x{FB06}",      # folds to st
    FF  => "\x{FB00}",      # folds to ff
    FI  => "\x{FB01}",      # folds to fi
    FFI => "\x{FB03}",      # folds to ffi
);

sub spell {
    my ($text) = @_;
    $text =~ s/<([A-Z]+)>/$char{$1} \/\/ die "no character $1"/ge;
    utf8::upgrade($text);
    return $text;
}

# Compile a pattern in which <B> stands for the assertion.
sub compile {
    my ($nurex, $pattern, $flags, $break) = @_;
    $break //= '(*fold_break)';
    $pattern =~ s/<B>/$break/g;
    $pattern = spell($pattern);
    my $code = "qr'$pattern'$flags";
    my $rx = $nurex ? do { use re 'nurex'; eval $code }
                    : do { no re 'nurex';  eval $code };
    return $rx;
}

sub offsets {
    my ($rx, $subject) = @_;
    return $subject =~ $rx ? "$-[0]-$+[0]" : '-';
}

my @compilers = (['original compiler', 0], ['new compiler', 1]);
ok(!re::_is_nurex(compile(0, 'x', '')), 'this is the original compiler');
ok(!!re::_is_nurex(compile(1, 'x', '')), 'and this the new one');

# Pattern, modifiers, subject and where the match is, or a dash for none. A
# fifth item is for the new compiler if that differs.
my @cases = (
    # Without it, to show what it does.
    ['^ss$',                  'ii', '<SS>',     '0-1'],
    ['^ffi$',                 'ii', '<FFI>',    '0-1'],
    ['^f<B>fi$',              'ii', '<FFI>',    '-'],
    ['^f<B>fi$',              'ii', 'f<FI>',    '0-2'],
    ['^f<B>fi$',              'ii', '<FF>i',    '-'],
    ['^ff<B>i$',              'ii', '<FF>i',    '0-2'],
    ['^f<B>f<B>i$',           'ii', 'ffi',      '0-3'],

    ['^s<B>s$',               'ii', '<SS>',     '-'],
    ['^s<B>s$',               'ii', 'sS',       '0-2'],
    ['^s<B>ss$',              'ii', 's<SS>',    '0-2'],
    ['^s<B>ss$',              'ii', '<SS>s',    '-'],
    ['^ss<B>s$',              'ii', '<SS>s',    '0-2'],
    ['^ss<B>s$',              'ii', 's<SS>',    '-'],
    ['^<SS><B>s$',            'ii', 's<SS>',    '-'],
    ['^s<B>s$',               'iiu',  '<SS>',   '-'],
    ['^s<B>s$',               'iia',  '<SS>',   '-'],
    ['^s <B> s$',             'iix',  '<SS>',   '-'],

    # In a group, and more than once.
    ['^(?:s<B>)s$',           'ii', '<SS>',     '-'],
    ['^s(?:<B>s)$',           'ii', '<SS>',     '-'],
    ['^s(?:<B>)s$',           'ii', '<SS>',     '-'],
    ['^s(<B>)s$',             'ii', 'ss',       '0-2'],
    ['^s<B><B>s$',            'ii', '<SS>',     '-'],
    ['^(?ii:s)<B>(?ii:s)$',     '',  '<SS>',     '-'],
    ['^(?ii:s)(?ii:s)$',        '',  '<SS>',     '0-1'],
    ['^s(?-i:<B>)s$',         'ii', '<SS>',     '-'],

    # Beside alternatives, loops and optional letters.
    ['^(?:a|s)s$',            'ii', '<SS>',     '-', '0-1'],
    ['^(?:a|s)<B>s$',         'ii', '<SS>',     '-'],
    ['^(?:a|s)<B>s$',         'ii', 'as',       '0-2'],
    ['^(?:a|s<B>)s$',         'ii', '<SS>',     '-'],
    ['^s<B>(?:a|s)$',         'ii', '<SS>',     '-'],
    ['^s?<B>s$',              'ii', '<SS>',     '-'],
    ['^s+<B>s$',              'ii', '<SS>',     '-'],
    ['^s+<B>s$',              'ii', '<SS>s',    '-', '0-2'],
    ['^s+<B>s$',              'ii', 's<SS>',    '-'],
    ['^s+<B>ss$',             'ii', 's<SS>',    '0-2'],
    ['^(?:s<B>)+$',           'ii', '<SS>',     '-'],
    ['^(?:s<B>)+$',           'ii', 'sss',      '0-3'],
    ['^(?:s<B>){2}$',         'ii', '<SS>',     '-'],
    ['^(?:s<B>|t)+$',         'ii', '<ST>',     '-'],

    # It matches everywhere, also in an empty string.
    ['<B>',                   'ii', '',         '0-0'],
    ['^<B>$',                 'ii', '',         '0-0'],
    ['<B>',                   'ii', 'ab',       '0-0'],
    ['<B>$',                  'ii', 'ab',       '2-2'],
    ['a<B>b',                 'ii', 'xab',      '1-3'],
    ['<B>ss',                 'ii', 'x<SS>',    '1-2'],
    ['ss<B>',                 'ii', 'x<SS>',    '1-2'],
    ['<B>[bc]d',              'ii', 'abbd',     '2-4'],
    ['(?=<B>)b',              'ii', 'ab',       '1-2'],
    ['(?!<B>)b',              'ii', 'ab',       '-'],
    ['(?<=a<B>)b',            'ii', 'ab',       '1-2'],
    ['<B>.*b',                'ii', "a\nab",    '2-4'],

    # Two words that a trie could take whole. It must not make one of ss.
    ['^(?:s<B>s|foo)$',       'ii', '<SS>',     '-'],
    ['^(?:s<B>s|foo)$',       'ii', 'ss',       '0-2'],
    ['^(?:s<B>s|foo)$',       'ii', 'foo',      '0-3'],
    ['^(?:s<B>s|s<B>t|f<B>f)$', 'ii', '<ST>',   '-'],
    ['^(?:s<B>s|s<B>t|f<B>f)$', 'ii', 'st',     '0-2'],
    ['^(?:<B>s|b)s$',         'ii', 'ss',       '0-2'],
    ['^s(?:<B>s|b)$',         'ii', '<SS>',     '-'],
    ['^(?:foo|bar|s<B>s)s$',  'ii', 's<SS>',    '-', '0-2'],
    ['^(?1)$|(s<B>s)$',       'ii', '<SS>',     '-'],
    ['^(?1)$|(s<B>s)$',       'ii', 'ss',       '0-2'],

    # As the only item of a group, and with other quantifiers.
    ['^(?:<B>){0,3}s$',       'ii', 's',        '0-1'],
    ['^s(?:<B>|b)s$',         'ii', 'ss',       '0-2'],
    ['^s(?><B>)s$',           'ii', '<SS>',     '-'],
    ['^s(<B>){2}s$',          'ii', 'ss',       '0-2'],
    ['^s(?(?=<B>)s|x)$',      'ii', 'ss',       '0-2'],

    # Nothing changes for a pattern without folds.
    ['^s<B>s$',               '',  'ss',       '0-2'],
    ['^s<B>s$',               '',  '<SS>',     '-'],
    ['a<B>b',                 '',  'xab',      '1-3'],
    ['^s<B>s$',               'iaa', 'ss',     '0-2'],
);

for my $compiler (@compilers) {
    my ($name, $nurex) = @$compiler;
    for my $case (@cases) {
        my ($pattern, $flags, $text, $expected, $new) = @$case;
        $expected = $new if $nurex && defined $new;
        my $rx = compile($nurex, $pattern, $flags) // die "$pattern: $@";
        my $shown = $text =~ s/\n/\\n/gr;
        is(offsets($rx, spell($text)), $expected,
           "$name: /$pattern/$flags on '$shown'");

        next unless $pattern =~ /<B>/;
        $rx = compile($nurex, $pattern, $flags, '(*fb)') // die "$pattern: $@";
        is(offsets($rx, spell($text)), $expected, "$name: ... written (*fb)");
    }

    # A long literal is in another type of node.
    for my $length (126 .. 129, 254 .. 257, 300) {
        my $s = 's' x $length;
        my $with    = compile($nurex, "^$s<B>$s\$", 'ii');
        my $without = compile($nurex, "^$s$s\$", 'ii');

        # Sharp s throughout, and a single s where one side is of odd length.
        my $side = $char{SS} x int($length / 2) . 's' x ($length % 2);
        like("$side$side", $with, "$name: $length letters on each side");
        like("$s$s", $with, "$name: ... without a sharp s");

        # As many letters, but the middle is inside a sharp s.
        my $across = $length % 2 ? $char{SS} x $length
                                 : 's' . $char{SS} x ($length - 1) . 's';
        unlike($across, $with, "$name: ... with a sharp s across the middle");
        like($across, $without, "$name: ... which matches without the break");
    }

    # The modifiers for the character set stay what they are.
    {
        no feature 'unicode_strings';
        my ($lower, $upper) = ("\xE0", "\xC0");
        SKIP: {
            skip('these are other characters on EBCDIC', 2) if $::IS_EBCDIC;
            my $rx = compile($nurex, '\xE0', 'i');
            my $with = compile($nurex, '<B>\xE0', 'i');
            is($upper =~ $with ? 1 : 0, $upper =~ $rx ? 1 : 0,
               "$name: it does not select Unicode rules");
            like("$with", qr/\A\(\?\^i:/, "$name: ... as the modifiers show");
        }
    }

    # Quantifying a fold break leaves the match at the same position.
    {
        my @warnings;
        local $SIG{__WARN__} = sub { push @warnings, @_ };
        my $rx = compile($nurex, 'a<B>*b', 'i');
        is(offsets($rx, 'ab'), '0-2', "$name: with a quantifier");
        is(scalar @warnings, 1, "$name: ... which is warned about");
        my $message = $nurex ? qr/^Quantifier unexpected on zero-length expression/
                             : qr/^\(\*fold_break\)\* matches null string many times/;
        like($warnings[0], $message, "$name: ... as a repeat of empty text");

        for my $break ('(*fold_break)', '(*fb)') {
            @warnings = ();
            $rx = compile($nurex, '^s<B>?s$', 'i', $break);
            is(offsets($rx, 'ss'), '0-2', "$name: optional $break");
            local $::TODO = 'a warning that only lint should give' if $nurex;
            is(scalar @warnings, 0, "$name: no warning for optional $break");
        }

        @warnings = ();
        $rx = compile($nurex, '<B>+[ab]c', 'i');
        is(offsets($rx, 'aac'), '1-3', "$name: a quantifier at the start");
    }

    {
        local $SIG{__WARN__} = sub {}; # Optional assertions can warn.

        for my $break ('(*fold_break:)', '(*fb:)') {
            for my $case (
                ['^s<B>s$',    'ii',  '<SS>', '-'],
                ['^s<B>s$',    'ii',  'ss',   '0-2'],
                ['^s<B>?s$',   'ii',  'ss',   '0-2'],
                ['^s <B> s$',  'iix', 'ss',   '0-2'],
            ) {
                my ($pattern, $flags, $text, $expected) = @$case;
                my $rx = compile($nurex, $pattern, $flags, $break);
                my $got = defined $rx ? offsets($rx, spell($text)) : 'compile error';
                is($got, $expected, "$name: $break in /$pattern/$flags on '$text'");
            }
        }
    }

    for my $case (
        ['(*fold_break:s)',  qr/^Verb pattern 'fold_break' may not have an argument/],
        ['(*fb:s)',          qr/^Verb pattern 'fb' may not have an argument/],
        ['(*FOLD_BREAK)',    qr/^Unknown verb pattern 'FOLD_BREAK'/],
        ['(*FB)',            qr/^Unknown verb pattern 'FB'/],
        ['(*fbs)',           qr/^Unknown '\(\*\.\.\.\)' construct 'fbs'/],
        ['(*fb',             qr/^Unterminated '\(\*\.\.\.' construct/],
        ['(*fold_breaks)',   qr/^Unknown '\(\*\.\.\.\)' construct 'fold_breaks'/],
        ['(*fold_break',     qr/^Unterminated '\(\*\.\.\.' construct/],
        ['\b{fold_break}',   qr/^'fold_break' is an unknown bound type/],
        ['\B{fold_break}',   qr/^'fold_break' is an unknown bound type/],
    ) {
        my ($pattern, $expected) = @$case;
        my $rx = compile($nurex, $pattern, 'i');
        ok(!defined $rx, "$name: $pattern is an error");
        like($@, $expected, "$name: ... with its message");
    }
    is(offsets(compile($nurex, '^[(*fb)]$', ''), 'b'), '0-1',
       "$name: (*fb) in a class is its characters");
    is(offsets(compile($nurex, '^[(*fold_break)]$', ''), '*'), '0-1',
       "$name: in a class it is so many characters");

    # Verbs turn off optimizations, such as looking for text that has to be
    # in a match. This is not one.
    {
        my ($anchored, $floating) = re::regmust(compile($nurex, '<B>abc.*xyzw', ''));
        is($anchored, 'abc', "$name: text after it is still looked for");
        is($floating, 'xyzw', "$name: ... at any distance");
    }

    # A program can begin with it. That does not make it the empty pattern,
    # with which split goes from one character to the next. The fields are
    # those without a limit, and then those with a limit of 2.
    for my $case (['<B>b',         '',   'abcd',    'a|cd',    'a|cd'],
                  ['<B>^',         '',   "a\nb",    "a\nb",    "a\nb"],
                  ['<B>\s+',       '',   ' a  b',   '|a|b',    '|a  b'],
                  ['<B>[f]++',     'ii', 'aFfbfc',  'a|b|c',   'a|bfc'],
                  ['[^\x{E9}]\x{17F}\x{17F}',
                                   'ii', 'abcd',    'abcd',    'abcd'],
                  ['[^\x{E9}]\x{17F}\x{17F}',
                                   'ii', 'ab<SS>d', 'a|d',     'a|d'],
                  ['<B>',          '',   'abcd',    'a|b|c|d', 'a|bcd'],
                  ['<B>b|c',       '',   'abcd',    'a||d',    'a|cd'],
                  ['a{0}<B>b',     '',   'abcd',    'a|cd',    'a|cd'])
    {
        my ($pattern, $flags, $subject, $all, $two) = @$case;
        my $rx = compile($nurex, $pattern, $flags);
        is(join('|', split $rx, spell($subject)), $all,
           "$name: split /$pattern/$flags on " . $subject =~ s/\n/\\n/r);
        is(join('|', split $rx, spell($subject), 2), $two, "$name: ... with a limit");
    }
    for my $case (['(*fb)[f]++', 0], ['(*fb)', 1], ['', 1]) {
        my ($pattern, $null) = @$case;
        my $use = $nurex ? 'use' : 'no';
        my $out = runperl(prog => "$use re q(nurex); use re qw(Debug COMPILE); qr/$pattern/iiu",
                          stderr => 1);
        my ($bits) = $out =~ /^r->extflags:[ \t]*([^\n]*)/m;
        ok(defined $bits && ($bits =~ /\bNULL\b/ ? 1 : 0) == $null,
           "$name: the flag for the empty pattern is " . ($null ? 'set' : 'not set')
           . " for /$pattern/iiu") or diag($bits // $out);
    }

    # The matcher does not stop at it. The number after a node in the debug
    # output is that of the next one to match. The original compiler leaves
    # a node in the program, and links around it.
    my $use = $nurex ? 'use' : 'no';
    delete local $ENV{PERL_FOLD_II};    # Inspect the traditional /i program.
    my $folded_s = qr{EXACTF\w* <s>};
    for my $case (['s(*fold_break)s', $folded_s],
                  ['s(*fb)s', $folded_s],
                  ['\A[ab]{3}(*fold_break)[cd]\z', qr/CURLY\{3,3\}/],
                  ['(?:s|t)(*fold_break)s', $nurex ? qr/ANYOF\S+/ : $folded_s])
    {
        my ($pattern, $before) = @$case;
        my $out = runperl(prog => "$use re q(nurex); use re q(debug); qr/$pattern/i",
                          stderr => 1);
        my ($next) = $out =~ /^ *\d+: *$before \((\d+)\)$/m;
        my ($node) = $out =~ /^ *(\d+): *TAIL\{fold_break\} /m;
        ok(defined $next && $out =~ /^ *$next: *(?:$folded_s|ANYOF\S+) /m,
           "$name: the matcher goes on with what follows it in $pattern")
            or diag($out);
        is(defined $node ? 1 : 0, $nurex ? 0 : 1, "$name: ... and it is "
           . ($nurex ? 'not in the program' : 'in the debug output'));
    }
}

done_testing();
