#!./perl

# The matcher looks for two texts before it starts, one with a fixed offset and
# a floating one. A floating text that is found wherever the fixed one is says
# nothing, as the "aa" of the loop in (?:aaaa|(aa))+[^z]c. It must not keep out
# another text that is as long or shorter, such as the "c" there.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl has no re.pm for optimization()');
}

use strict;
use warnings;
use re qw(nurex optimization eval);

sub texts {
    my %plan = %{ optimization($_[0]) };
    return join ' ', map { $_ // '-' } @plan{qw(anchored floating)};
}

# The pattern, the text with a fixed offset, and the one without.
my $q = '(?(DEFINE)(?<q>[^z]c))';
for my $case (
    [ '(?:aaaa|(aa))+[^z]c',              'aa',  'c' ],
    [ '(?:aaa|(aa))+[^z]c',               'aa',  'c' ],
    [ '(?:aaaa|(aa))+[^z]bb',             'aa',  'bb' ],
    [ '(?:aaaa|(aa))+[^z]c.*bb',          'aa',  'bb' ],
    [ '(?:aaaa|(aa))+[^z]c$',             'aa',  "c\n" ],

    # A part of the fixed text says nothing either.
    [ 'x(?:aaaa|(aa))+[^z]c',             'xaa', 'c' ],

    # From a call
    [ '(?:aaaa|(aa))+(?&q)' . $q,         'aa',  'c' ],

    # Behind a block that returns a pattern
    [ '(??{""})(?:aaaa|(aa))+[^z]c',      '-',   'aa' ],

    # Longer, or somewhere else, it does say something.
    [ '(?:aaaa|(aa))+b[^z]c',             'aa',  'aab' ],
    [ 'aa(?:b|c)[^z]*aa.*c',              'aa',  'aa' ],

    # Nothing else is there.
    [ '(?:aaaa|(aa))+[^z]',               'aa',  '-' ],
) {
    my ($pattern, $fixed, $floating) = @$case;
    is(texts(qr/$pattern/), "$fixed $floating", "$pattern: the texts");
}

for my $case (
    [ '(?:aaaa|(aa))+[^z]c',              'baaaaaxc',  '2-8' ],
    [ '(?:aaaa|(aa))+[^z]c',              'caaaaaz',   'no match' ],
    [ '(?:aaaa|(aa))+[^z]c$',             "aaccaaac\n", '4-8' ],
    [ 'x(?:aaaa|(aa))+[^z]c',             'xaxaabc',   '2-7' ],
    [ '(?:aaaa|(aa))+(?&q)' . $q,         'caaabc',    '2-6' ],
    [ '(??{""})(?:aaaa|(aa))+[^z]c',      'caaabc',    '2-6' ],
) {
    my ($pattern, $subject, $want) = @$case;
    for my $utf8 (0, 1) {
        my $s = $subject;
        utf8::upgrade($s) if $utf8;
        is($s =~ /$pattern/ ? "$-[0]-$+[0]" : 'no match', $want,
           "$pattern on '" . $s =~ s/\n/\\n/r . "'" . ($utf8 ? ' in UTF-8' : ''));
    }
}

# The offset of the floating text is close to the greatest number here.
{
    my $far = 'a';
    $far = "(?:$far){32766}" for 1 .. 5;
    my $re = qr/$far(?:bbbb|(bb))+[^z]c/;
    is(texts($re), join(' ', ('a' x 4096) x 2), 'the texts after a very long repeat');
    ok('a' x 99 . 'bbxc' !~ $re, '... which a short subject does not have');
}

# The backreference keeps the matcher from remembering where it has failed. So
# these take all ways through the loop if nothing says that there is no "c".
{
    watchdog(120);
    my $subject = 'a' x 160;
    ok($subject !~ /(?:aaaa|(aa))+(?:x\1|[^z])c/, 'no way of the loop is tried without a "c"');
    ok($subject !~ /(?:aaaa|(aa))+(?:x\1|(?&q))(?(DEFINE)(?<q>[^z]c))c/, '... nor if a call needs it');
}

# To see whether one text implies another takes one search, however long they
# are. Going on from each place where the shorter one is found takes minutes.
{
    watchdog(60);
    my ($long, $half) = ('x' x 100_000, 'x' x 50_000);
    is(length texts(qr/^$long[xy]*$half/), 150_001, 'a long text that implies a floating one');
    is(length texts(qr/$half[xy]*$long/), 150_001, '... or that comes second');
    watchdog(0);
}

done_testing();
