#!./perl

# Every match needs the literal text and the least length behind a block that
# returns a pattern, whatever it returns. Without them the search can end
# before it runs the block. But the block can return a (*COMMIT), so a start
# that would get to the block is not left out for a later one that matches.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl has no re.pm for optimization()');
}

use strict;
use warnings;
use re qw(nurex eval optimization);

our ($REGMARK, $REGERROR, $runs, $returned, $ran);

# In these patterns B stands for the block.
my @forms = ('(??{ $runs++; $returned })', '(**{ $runs++; $returned })');

sub compiled {
    my ($pattern, $form) = @_;
    return $pattern =~ s/B/$form/gr;
}

# Each case has a pattern, a subject without a match, and a subject with one.
# The block returns an empty pattern, and it does not run for the first.
{
    local $returned = '';
    for my $case (
        [ 'a+Bxyz',           'aaaaaaaa', 'aaxyz' ],
        [ 'a+Bx',             'aaaaaaaa', 'aax' ],
        [ 'Bxyz',             'aaaaaaaa', 'aaxyz' ],
        [ 'Ba{9}',            'aaaaaaaa', 'aaaaaaaaa' ],
        [ 'aBa{8}',           'aaaaaaaa', 'aaaaaaaaa' ],
        [ '\bBxyz',           'aaaaaaaa', 'aa xyz' ],
        [ 'xyzBb',            'aaxyzaa',  'xyzb' ],
        [ '(?:B|b)xyz',       'aaaaaaaa', 'abxyz' ],
        [ 'a(?=Bx)x',         'aaaaaaaa', 'aax' ],
        [ '(?=Bx)x',          'aaaaaaaa', 'aax' ],
        [ '^a*Bxyz',          'aaaaaaaa', 'aaxyz' ],
        [ 'a+B(\w)xyz\1',     'aaaaaaaa', 'aabxyzb' ],
        [ 'a+(?i:Bx)yz',      'aaaaaaaa', 'aaXyz' ],
        [ 'a+(B(b)c)',        'aaaaaaaa', 'aabc' ],
        [ '(?:aBb)+c',        'aabaabab', 'abababc' ],
        [ 'a+Bb$',            'aabaaaaa', 'aab' ],

        # A repeat and the text behind it
        [ 'Ba+x',             'aaaayyya', 'aaax' ],
        [ 'Ba+x',             'xxxaaaaa', 'aaax' ],
        [ 'B(?:ab){3}',       'abcababc', 'ababab' ],
        [ '(?:Ba)+x',         'xaaaaaaa', 'aax' ],

        # Two blocks
        [ 'a+BbBcd',          'aaabbbbb', 'aabcd' ],
        [ 'a+BcdBb',          'aaabbbbb', 'aacdb' ],
    ) {
        my ($pattern, $without, $with) = @$case;
        for my $form (@forms) {
            my $rx = do { my $p = compiled($pattern, $form); qr/$p/ };
            my $name = compiled($pattern, substr($form, 0, 4) . ' })');
            $runs = 0;
            ok($without !~ $rx, "$name does not match '$without'");
            TODO: {
                local $::TODO = 'the text behind the block is not required';
                is($runs, 0, "$name: the block does not run");
            }
            ok($with =~ $rx, "$name matches '$with'");
        }
    }
}

# The plan has no greatest offset, as the block can return a pattern of any
# length. An empty one counts for the least offset and the least length.
{
    local $returned = '';
    for my $case (
        [ 'a+Bxyz',        'xyz',  1, 4 ],
        [ 'abBxyz',        'xyz',  2, 5 ],
        [ 'Bx(?:y|zz)abc', 'abc',  2, 5 ],
        [ 'a(?=B)xyz',     'axyz', 0, 4 ],
        [ '(?=aB)xyz',     'xyz',  0, 3 ],
        [ '(?:a|bbB)xyz',  'xyz',  1, 4 ],
        [ 'Ba+xy',         'axy',  0, 3 ],
    ) {
        my ($pattern, $text, $offset, $minlen) = @$case;
        for my $form (@forms) {
            my $rx = do { my $p = compiled($pattern, $form); qr/$p/ };
            my %plan = %{ optimization($rx) };
            my $name = compiled($pattern, substr($form, 0, 4) . ' })');
            my $has = join ' ', $plan{floating} // '-', $plan{'floating min offset'},
                       $plan{'floating max offset'} > 0x7fff_0000 ? 'or more' : $plan{'floating max offset'},
                       'of', $plan{minlen};
            TODO: {
                local $::TODO = 'the text behind the block is not required';
                is($has, "$text $offset or more of $minlen", "$name: the text, its offset, and the least length");
            }
        }
    }
}

# What the block returns can have any length, and can be more than the end of
# the subject has room for.
for my $case (
    [ 'aBxyz',        'bc{0,40}', 'zab' . 'c' x 40 . 'xyz', '1-46' ],
    [ 'aBxyz',        '',         'zaxyz',                  '1-5' ],
    [ 'aBxyz',        '.*',       'zaxyzxyza',              '1-8' ],
    [ 'aBxyz',        'xyz|',     'zaxyzxyz',               '1-8' ],
    [ 'aBxyz',        'xyz|',     'zaxyz',                  '1-5' ],
    [ '(?:b|B)xyz$',  'a+',       'aaxyzaxyz',              '5-9' ],
    [ '(?:a|B)a+x',   '(?=a)',    'baaax',                  '1-5' ],
    [ '(?<=a)Bxy',    'b*?',      'axaabbxy',               '4-8' ],
    [ 'aBb',          'a(*ACCEPT)x', 'aab',                 '0-3' ],
    [ 'aBb',          'b\K',      'xabb',                   '3-4' ],
    [ 'BBBx',         'a|',       'baax',                   '1-4' ],
    [ '(aBb)+?x',     'c?',       'abacbabx',               '0-8' ],
) {
    my ($pattern, $returns, $subject, $want) = @$case;
    local $returned = $returns;
    for my $form (@forms) {
        my $p = compiled($pattern, $form);
        my $name = compiled($pattern, substr($form, 0, 4) . " $returns })");
        is($subject =~ /$p/ ? "$-[0]-$+[0]" : 'no match', $want, "$name on '$subject'");
    }
}

# A (*COMMIT) from the block ends the search at the first start that gets to
# it, although the text shows that there is no match at that start.
for my $case (
    [ 'aBz|b',        '(*COMMIT)a',   'ab',     'no match' ],
    [ '(?=Bc)c',      '(*COMMIT)',    'xc',     'no match' ],
    [ '(?=Bcd)cd',    '(*COMMIT)',    'xcd',    'no match' ],
    [ '(?:a|)(?=Bc)c', '(*COMMIT)',   'xc',     'no match' ],
    [ 'a(?=Bc)c',     '(*COMMIT)b|',  'abac',   'no match' ],
    [ 'aBcd',         'b(*COMMIT)',   'abaacd', 'no match' ],
    [ 'aBcd',         '(*COMMIT)b',   'xaacd',  'no match' ],
    [ 'aBcd',         'a(*PRUNE)b|',  'aacd',   '1-4' ],
    [ 'aBcd',         'a(*SKIP)|',    'aaacd',  '2-5' ],
) {
    my ($pattern, $returns, $subject, $want) = @$case;
    local $returned = $returns;
    for my $form (@forms) {
        my $p = compiled($pattern, $form);
        my $name = compiled($pattern, substr($form, 0, 4) . " $returns })");
        is($subject =~ /$p/ ? "$-[0]-$+[0]" : 'no match', $want, "$name on '$subject'");
    }
}

# Some things in the pattern itself still have to happen at such a start.
for my $form (@forms) {
    my $start = substr($form, 0, 4) . ' })';
    local $returned = '';

    for my $case ([ 'B(*PRUNE:n)xyz', 'n' ], [ 'a(*PRUNE:n)Bxyz', 'n' ],
                  [ 'B(?:a(*FAIL:n)|b)xyz', 'n' ], [ '(?&q)Bxyz(?(DEFINE)(?<q>a(*COMMIT:n)))', 'n' ]) {
        my ($pattern, $error) = @$case;
        my $p = compiled($pattern, $form);
        local ($REGMARK, $REGERROR);
        ok('aaaa' !~ /$p/, compiled($pattern, $start) . ' does not match');
        is($REGERROR, $error, '... and its name is reported');
    }

    for my $case ([ 'B(?:\p{IsNeverDefined}|a)xyz', qr/IsNeverDefined/ ],
                  [ '(?:\p{IsNeverDefined}|a)Bxyz', qr/IsNeverDefined/ ],
                  [ 'B(?&q)xyz(?(DEFINE)(?<q>b?(?&q)))', qr/Infinite recursion/ ]) {
        my ($pattern, $error) = @$case;
        my $p = compiled($pattern, $form);
        ok(!eval { 'aaaa' =~ /$p/; 1 } && $@ =~ $error,
           compiled($pattern, $start) . ' dies');
    }

    # A class behind the block is not looked for.
    my $p = compiled('B[xy]', $form);
    $runs = 0;
    ok('aaaa' !~ /$p/ && $runs, compiled('B[xy]', $start) . ' runs the block');
}

# Positions in s///g, split and with \G
for my $form (@forms) {
    my $start = substr($form, 0, 4) . ' })';
    local $returned = 'b?';
    my $p = compiled('aBcd', $form);
    (my $s = 'acdabcdacabcd') =~ s/$p/-/g;
    is($s, '--ac-', "s///g with $start");
    is(join('|', split /$p/, '1abcd2acd3acb'), '1|2|3acb', "split with $start");

    my $g = compiled('\GaBcd', $form);
    my $subject = 'acdabcdacabcd';
    my @at;
    push @at, pos $subject while $subject =~ /$g/g;
    is("@at", '3 7', "\\G with $start");
    pos($subject) = 9;
    my $before = compiled('(?:ac|)\GaBcd', $form);
    ok($subject =~ /$before/g && $-[0] == 7, "text before \\G with $start");
}

done_testing();
