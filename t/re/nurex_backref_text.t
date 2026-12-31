#!./perl

# A backreference repeats the text of its group, so (ab)?\1[^z]c needs "ab" as
# well as "c". A loop can have read the "ab" just before, so that "ab" says
# little, while a missing "c" ends the search at once. So the other texts of
# the pattern come first.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl has no re.pm for optimization()');
}

use strict;
use warnings;
use re qw(nurex optimization);

sub texts {
    my %plan = %{ optimization($_[0]) };
    return join ' ', map { $_ // '-' } @plan{qw(anchored floating)};
}

# The pattern, the text with a fixed offset, and the one without.
my $q = '(?(DEFINE)(?<q>[^z]c))';
for my $case (
    [ '(ab)?\1[^z]c',               '-', 'c' ],
    [ '(ab)?\1[^z]cd',              '-', 'cd'   ],
    [ '(ab)?\1[^z]cde',             '-', 'cde'  ],
    [ '(bb)?\1[^z]b',               '-', 'b' ],
    [ '(ab)\1[^z]c',                'abab', 'c' ],
    [ '(?:(ab)|b)\1.[xy]',          '-', 'b' ],
    [ '(ab)?\1.(?:cd|ed)',          '-', 'd' ],

    # From a call
    [ '(a)?\1(?&q)' . $q,           '-', 'c' ],
    [ '(ab)?\1(?&q)' . $q,          '-', 'c' ],
    [ 'b(ab)?\1(?&q)' . $q,         'b', 'c' ],

    # In front of the text, a fixed text would hide a floating one
    [ '\A(?=(ab))?\1.*c',           '-', 'c' ],

    # A text that has the other one in it hides nothing.
    [ '(ab)\1c',                    'abab', 'abc' ],
    [ '(ab)?\1c',                   '-', 'abc'  ],
    [ '(ab)\1{3}d',                 'abababab', 'abababd' ],

    # Nothing else is there.
    [ '(ab)?\1',                    '-', 'ab'   ],
    [ '(ab)?\1[^z]',                '-', 'ab'   ],

    # Beside a fixed text
    [ 'x(foo).*\1',                 'xfoo', 'foo' ],
    [ '(foo).*\1',                  'foo', 'foo'  ],
    [ '\Ax(foo).*\1',               'xfoo', 'foo' ],
    [ '\Ac(?:b|bb|)(aa)?\1',        'c', '-' ],
) {
    my ($pattern, $fixed, $floating) = @$case;
    is(texts(qr/$pattern/), "$fixed $floating", "$pattern: the texts");
}

for my $case (
    [ '(ab)?\1[^z]c',        'xababyc',    '1-7' ],
    [ '(ab)?\1[^z]c',        'xabayc',     'no match' ],
    [ '(ab)?\1[^z]c',        'ababzcababxc', '6-12' ],
    [ '(ab)\1[^z]c',         'cababbabab1c', '6-12' ],
    [ '(bb)?\1[^z]b',        'bbbb1bbbbb', '0-6' ],
    [ '(ab)?\1(?&q)' . $q,   'cababac',    '1-7' ],
    [ '\A(?=(ab))?\1.*c',    'abc',        '0-3' ],
    [ '\A(?=(ab))?\1.*c',    'acb',        'no match' ],
    [ '(ab)\1c',             'ababababc',  '4-9' ],
    [ 'x(foo).*\1',          'xfoxfoofo xfoofoo', '3-17' ],
    [ '\Ac(?:b|bb|)(aa)?\1', 'cbbaaaa',    '0-7' ],
) {
    my ($pattern, $subject, $want) = @$case;
    for my $utf8 (0, 1) {
        my $s = $subject;
        utf8::upgrade($s) if $utf8;
        is($s =~ /$pattern/ ? "$-[0]-$+[0]" : 'no match', $want,
           "$pattern on '$subject'" . ($utf8 ? ' in UTF-8' : ''));
    }
}

# Without a text to look for, these take all ways through the loop.
{
    watchdog(120);
    my $subject = 'ab' x 40;
    ok($subject !~ /\A(?:(ab)|abab)*\1[^z]c/, 'no way of the loop is tried without a "c"');
    ok('a' x 80 !~ /\A[ac](?:(a)|aa)*\1(?&q)(?(DEFINE)(?<q>[^z]c))/, '... nor if a call needs it');

    # The matcher gives up a floating check that has been of no use for about a
    # hundred times. The fixed "c" still has to be tested then.
    my $count = 0;
    for my $s (('cbaab') x 400, 'a' x 80) {
        $count++ if $s =~ /\A(?=(?:(aa)|a){0,99}x|c)c(?:b|bb|)\1/;
    }
    is($count, 0, 'the fixed text is looked for however often the pattern is used');
}

done_testing();
