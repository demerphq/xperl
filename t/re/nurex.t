#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    require './charset_tools.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('needs the standalone regex compiler');
    skip_all('requires -DPERL_NUREX') unless defined &re::_is_nurex;

    # Engine selection happens during interpreter startup.
    unless (re::_is_nurex(qr/(?:)/)) {
        die 'Nu-regex was not selected' if $ENV{PERL_NUREX};
        local $ENV{PERL_NUREX} = 1;
        print runperl(progfile => 're/nurex.t');
        exit($? ? 1 : 0);
    }
}

use strict;
use warnings;
use Config;
use re ();

ok(re::_is_nurex(qr/acde|bcde/), 'the standalone compiler owns these patterns');

if (!$::IS_EBCDIC) {
    my $info = re::optimization(qr/(?:a[01]end|a[23]end)/);
    is($info->{anchored}, 'end', 'find a required suffix across class arms');
    is($info->{'anchored min offset'}, 2, 'suffix starts after a literal and a set');
    is($info->{'anchored max offset'}, 2, 'suffix has a fixed offset');

    for my $case (['acde|bcde', 0], ['acdef|bcdeg', 1]) {
        my ($source, $shift) = @$case;
        my $rx = qr/$source/;
        my $plan = re::optimization($rx);
        is($plan->{anchored}, 'cde', "common literal for $source");
        is($plan->{'anchored min offset'}, 1, "minimum offset for $source");
        is($plan->{'anchored max offset'}, 1, "maximum offset for $source");
        is($plan->{'anchored end shift'}, $shift, "end shift for $source");
    }
}

{
    my $dump = runperl(
        switches => ['-Mre=Debug,OPTIMISE'],
        prog => 'qr/cat|dog|[0-9]+|fox|hound/;',
        stderr => 1,
    );
    is(scalar(() = $dump =~ /Nu-regex partial trie: 2 words/g), 2,
       'each literal run in a mixed choice gets a trie');
}

for my $case (
    ['[01]|[23]', '[0-3]'],
    ['[a-m]|[n-z]', '[a-z]'],
    ['[ace]|[z0]', '[acez0]'],
    ['[ab]|[bc]|[cd]', '[a-d]'],
    ['[ab]|[ab]', '[ab]'],
    [join('|', ('[ab]') x 15, '[yz]'), '[abyz]'],
    [join('|', ('[ab]') x 16, '[yz]'), '[abyz]'],
) {
    my ($arms, $union) = @$case;
    my $rx = qr/(?:$arms)/;
    for my $suffix ('', "\x{100}\x{212a}") {
        my $subject = join('', map { chr } 0..255) . $suffix;
        is(join('', $subject =~ /$rx/g), join('', $subject =~ /$union/g),
           "set union for $arms");
    }
}

for my $case (
    ['a[01]end|a[23]end', 'a4enda0enda3end', 'a0end/a3end'],
    ['id[abc]|id[de]', 'idfidbide', 'idb/ide'],
    ['[ab]z|[cd]z', 'ezazdz', 'az/dz'],
    ['x[ab]q|x[bc]q|x[dz]q', 'xbqxzq', 'xbq/xzq'],
    ['a[01]end|b[23]end', 'a2endb0endb2end', 'b2end'],
    ['a[01]end|a[23]bad', 'a2enda0bada2bad', 'a2bad'],
    ['a[01]end|a[23]end|a[45]z', 'a4enda5za2end', 'a5z/a2end'],
    ['[ab][01]|[cd][23]', 'a2c0d3', 'd3'],
    ['[abc][01]|[a-c][23]', 'd0c3a1', 'c3/a1'],
    ['[ab][01]|[cd][10]', 'b2a1d0', 'a1/d0'],
    ['[ab][01]|[ab][23]|[cd][01]', 'c2d3b2c0', 'b2/c0'],
    ['[ab][01]|[cd][01]|[ab][23]', 'c2d3b2c0', 'b2/c0'],
    ['x[ace][01][yz]q|x[eca][23][zy]q', 'xa2yqxb2zqxe0zq', 'xa2yq/xe0zq'],
    ['[ab][01]|[ab][23]|[cd][01]|[cd][23]', 'b3c2a4d0', 'b3/c2/d0'],
    ['a[01]|a2long|a[23]', 'a2longa3', 'a2long/a3'],
    ['a[01]|a[23]|a4long|a[45]|a[67]', 'a4longa2a7', 'a4long/a2/a7'],
    ['a[01]|a[23]|a2long', 'a2long', 'a2'],
    ['[ab]|[cd]|x[01]a[ab]z|x[23]a[ab]z', 'x2aazb', 'x2aaz/b'],
    ['x[01]end|x[23]end|y[45]end|y[67]end', 'x4endy0endx2endy7end',
        'x2end/y7end'],
    ['a[01]|[23]a', 'a23a', '3a'],
    ['a[01]z|aa[23]z', 'a2zaa2z', 'aa2z'],
) {
    my ($arms, $input, $expected) = @$case;
    my $rx = qr/(?:$arms)/;
    for my $prefix ('', "\x{100}") {
        my $subject = $prefix . $input;
        is(join('/', $subject =~ /$rx/g), $expected, "factor $arms");
    }
}

for my $case (
    ['a[01]end|a[23]end', 'a4enda0enda3end', 'a0end/a3end'],
    ['[ab][01]|[ab][23]|[cd][01]', 'b3c2a4d0', 'b3/d0'],
    ['a[01]|a2long|a[23]', 'a2longa3', 'a2long/a3'],
    ['acde|bcde', 'zcdeacdebcde', 'acde/bcde'],
    ['acdef|bcdeg', "\x{100}zcdeacdegbcdegacdef", 'bcdeg/acdef'],
    ['apple|apples|pear', 'applespear', 'apple/pear'],
    [('.' x 63) . '|' . ('.' x 62), 'x' x 62, 'x' x 62],
    [('.' x 64) . '|' . ('.' x 62), 'x' x 62, 'x' x 62],
    [('a' x 255) . '|' . ('b' x 255), 'b' x 255, 'b' x 255],
    ['a.b|c.d', "a\nbcXd", 'cXd'],
    ['ab[01]|ab[23]+', 'ab233', 'ab233'],
    ['foo|bar|', 'foo', 'foo/'],
    ['foo|(bar)', 'bar', 'bar'],
) {
    my ($source, $subject, $want) = @$case;
    my $rx = qr/$source/;
    my @matches;
    while ($subject =~ /$rx/g) {
        push @matches, substr($subject, $-[0], $+[0] - $-[0]);
    }
    is(join('/', @matches), $want, "top-level $source");
}

{
    my $rx = qr/a[01]|b[23]|(cd)\1|(ef)/;
    my $s = 'a0b2cdcdef';
    my @got;
    while ($s =~ /$rx/g) {
        push @got, join '/', $-[0], $+[0], $1 // '-', $2 // '-';
    }
    ok(eq_array(\@got, ['0/2/-/-', '2/4/-/-', '4/8/cd/-', '8/10/-/ef']),
       'capture numbering after completed arms');
    ok('zz' =~ /word|(?i:ZZ)/, 'flags apply at the start of the next arm');
    ok('word' !~ /WORD|(?i:ZZ)/, 'later flags leave an earlier arm alone');
    ok('ccc' =~ /foo|bar|c+/, 'quantifier after completed arms');
    ok('abc' =~ /foo|bar|(?#comment)abc/, 'comment before the next arm');
    ok('Z' =~ /foo|bar|\x{100}|Z/, 'UTF-8 restart after completed arms');
    my $bad = 'foo|bar|[';
    eval { qr/$bad/ };
    like($@, qr/Unmatched \[.*foo\|bar\|\[/, 'error points into the original pattern');
}

{
    local ${^RE_COMPILE_RECURSION_LIMIT} = 2;
    my $src = '(?:a(?:cd){2}z|b(?:cd){2}x)';
    eval { qr/$src/ };
    like($@, qr/Too many nested open parens/, 'fixed words respect nesting limit');
}

for my $buf (-1, 0, 65536) {
    local ${^RE_TRIE_MAXBUF} = $buf;
    for my $case (
        ['foo|foobar|food', 'foobar', 'foo'],
        ['food|foobar|foo', 'foobar', 'foobar'],
        ['a.b|a.b|a.c', 'xaXc', 'aXc'],
        ['.|ab', "\x{100}ab", "\x{100}"],
        ['ab|.', "\nab", 'ab'],
        [('x' x 255).'|z', 'x' x 255, 'x' x 255],
        [('x' x 256).'|z', 'x' x 256, 'x' x 256],
        [join('|', 1 .. 64), 'x64', '6'],
        ['a(?:cd){2}z|b(?:cd){2}x', 'acdzbcdcdx', 'bcdcdx'],
        ['(?:ab){2}(?:xy){2}|z', 'ababxyxyz', 'ababxyxy'],
        ['a(?:x){8}|b', 'axxxxxxxb', 'b'],
        ['a(?:cd){5}z|b', 'a'.('cd' x 5).'z', 'a'.('cd' x 5).'z'],
        ['a(?:cd){6}z|b(?:cd){6}x', 'b'.('cd' x 6).'x', 'b'.('cd' x 6).'x'],
        ['a(?:cd){30}|b(?:c){60}', 'b'.('c' x 60), 'b'.('c' x 60)],
        ['[01](?:cd){30}|[23](?:cd){31}', '2'.('cd' x 30), undef],
        ['[01](?:cd){30}|[23](?:cd){30}', '2'.('cd' x 30), '2'.('cd' x 30)],
        ['a(?:cd){0}z|b', 'az', 'az'],
        ['a(?:cd){2,3}z|b', 'acdcdcdz', 'acdcdcdz'],
        ['a(?:cd){2}|a(?:cd){2}x', 'acdcdx', 'acdcd'],
        ['a(?:cd){2}x|a(?:cd){2}', 'acdcdx', 'acdcdx'],
        ['ab|cd|', 'xy', ''],
        ['ab|cd|e[fg]', 'eg', 'eg'],
        ['[ace][a-c]|[0-9][A-Z]', 'dbeb', 'eb'],
        ['[ace][a-c]|[0-9][A-Z]', 'db9Q', '9Q'],
        ['[01]|[aA]', 'A', 'A'],
        ['[01]|[^x]', "\x{100}", "\x{100}"],
        ['[xy]' x 16 . '|ab', 'x' x 16, 'x' x 16],
        ['[xy]' x 17 . '|ab', 'x' x 17, 'x' x 17],
    ) {
        my ($arms, $text, $wanted) = @$case;
        my $rx = qr/(?:$arms)/;
        my $got = $text =~ $rx ? substr($text, $-[0], $+[0] - $-[0]) : undef;
        is($got, $wanted, "ordered choice with trie buffer $buf, " . substr($arms, 0, 28));
    }
}
ok("a\nb" =~ /(?:a.b|xyz)/s, 'dot includes newline in single-line mode');
ok("a\nb" !~ /(?:a.b|xyz)/, 'ordinary dot excludes newline');

for my $buf (-1, 0, 65536) {
    local ${^RE_TRIE_MAXBUF} = $buf;
    for my $case (
        ['(?:a\dneedle|b\wneedle)', 'needle', 2, 0, 'a1needle', 'bQneedle'],
        ['(?:acdef|bcdeg)',         'cde',    1, 1, 'acdef', 'bcdeg'],
        ['(?:x(?:a|b)word|y.word)', 'word',   2, 0, 'xaword', 'yZword'],
        ['(?:a.foo|b.foo|c.foo)',   'foo',    2, 0, 'aXfoo', 'cYfoo'],
        ['(?:a[01]needle|b\dneedle)', 'needle', 2, 0, 'a1needle', 'b2needle'],
        ['(?:a[01]needle|b(?:x|y)needle)', 'needle', 2, 0, 'a1needle', 'byneedle'],
        ['(?:a[01]needle|b[A-Z]needle)', 'needle', 2, 0, 'a1needle', 'bQneedle'],
        ['(?:a\.\+word|b\.\+word)', '.+word', 1, 0, 'a.+word', 'b.+word'],
        ['(?:a\d{2}word|b\w{2}word)', 'word', 3, 0, 'a11word', 'bQZword'],
        ['(?:a(?:cd){2}z|b(?:cd){2}x)', 'cdcd', 1, 1, 'acdcdz', 'bcdcdx'],
        ['(?:a(?:cd){5}z|b(?:cd){5}x)', 'cd' x 5, 1, 1,
            'a'.('cd' x 5).'z', 'b'.('cd' x 5).'x'],
        ['(?:a(?:cd){127}z|b(?:cd){127}x)', 'cd' x 127, 1, 1,
            'a'.('cd' x 127).'z', 'b'.('cd' x 127).'x'],
        ['(?:a(?:c){254}z|b(?:c){254}x)', 'c' x 254, 1, 1,
            'a'.('c' x 254).'z', 'b'.('c' x 254).'x'],
        ['(?:a(?:xy|zy){2}tail|b(?:xy|zy){2}tail)',
            'ytail', 4, 0, 'axyzytail', 'bzyxytail'],
    ) {
        my ($source, $literal, $offset, $tail, $left, $right) = @$case;
        my $rx = qr/$source/;
        my $name = "$source with trie buffer $buf";
        if (!$::IS_EBCDIC) {
            my $info = re::optimization($rx);
            is($info->{anchored}, $literal, "$name fixed string");
            is($info->{'anchored min offset'}, $offset, "$name minimum");
            is($info->{'anchored max offset'}, $offset, "$name maximum");
            is($info->{'anchored end shift'}, $tail, "$name end shift");
            ok(!$info->{isall}, "$name requires verification");
        }
        for my $prefix ("!!$literal", "\x{100}!$literal") {
            my $text = "$prefix$left$right";
            my @got = $text =~ /$rx/g;
            is(join('/', @got), "$left/$right", "$name skips a false hit");
            is($text =~ s/$rx/-/gr, "$prefix--", "$name substitution");
        }
    }

    for my $prefix ('', "\x{100}") {
        my $rx = qr/(?:aaaz|baax)/;
        my $s = $prefix . 'aaaazbaaabaaaxaaaz';
        my @hits = $s =~ /$rx/g;
        is(join('/', @hits), 'aaaz/aaaz', "overlapping start with trie buffer $buf");
        my $miss = $prefix . ('acdcdq' x 32);
        my $word = qr/(?:acdcdz|bcdcdx)/;
        ok($miss !~ $word, "repeated false suffixes with trie buffer $buf");
        my $late = $miss . 'bcdcdx';
        ok($late =~ $word, "final complete word with trie buffer $buf");
        is($-[0], length($miss), "final word offset with trie buffer $buf");
        is($late =~ s/$word/-/gr, "$miss-", "replace final word with trie buffer $buf");
    }

    my $mixed = qr/(?:a[01]needle|b(\d)needle)/;
    my $input = "zzneedleb3needlea1needle";
    my @digits;
    while ($input =~ /$mixed/g) {
        push @digits, $1 // '-';
    }
    is(join('/', @digits), '3/-', "capture in a mixed choice with trie buffer $buf");
    if (!$::IS_EBCDIC) {
        is(re::optimization($mixed)->{anchored}, 'needle',
           "shared suffix across a capture with trie buffer $buf");
    }

    my $pattern = '(?:(a\d)needle|(b\w)needle)';
    my $capture = qr/$pattern(?#$buf)/;
    if (!$::IS_EBCDIC) {
        is(re::optimization($capture)->{anchored}, 'needle',
           "common literal after different captures, trie buffer $buf");
    }
    my $text = "zzneedlea1needlebQneedle";
    my @spans;
    while ($text =~ /$capture/g) {
        push @spans, join '/', $-[0], $+[0], $1 // '-', $2 // '-';
    }
    ok(eq_array(\@spans, ['8/16/a1/-', '16/24/-/bQ']),
       "each arm sets only its own capture, trie buffer $buf");
}

for my $case (
    ['(?:a\dneedle|b\wthread)', 'bQthread'],
    ['(?:a\dneedle|bneedle)', 'bneedle'],
    ['(?:a\dneedle|)', ''],
    ['(?:a\dneedle|b\wneedle)?', ''],
    ['(?:a(*ACCEPT)needle|b.needle)', 'a'],
    ['(?:a\dneedle|b\wneedle)(*COMMIT)', 'bQneedle'],
    ['(?:a.needle|b.needle)(?=!)', 'azneedle!'],
    ['(?:a.needle|b.needle){0}', ''],
    ['(?:a.{1,2}needle|b.needle)', 'a12needle'],
    ['(?:a.{513}needle|b.{513}needle)', 'b'.('x' x 513).'needle'],
    ['(?:a(?:cd){2}z|bcdcdx)', 'bcdcdx'],
    ['(?:a(?i:needle)|bneedle)', 'aNEEDLE'],
    ['(?:a(?=x)xneedle|bneedle)', 'axneedle'],
    ['(?:a\Kneedle|bneedle)', 'aneedle'],
    ['(?:a.needle|b.needle)'.('x' x 512), 'azneedle'.('x' x 512)],
    ['(?:'.join('|', ('a.zz') x 70, 'b.yy').')', 'bXyy'],
) {
    my ($source, $text) = @$case;
    ok($text =~ /$source/, "match with " . substr($source, 0, 40));
}

my $rx = qr/(?:a\dneedle|b\wneedle)/;
my $subject = ('zzneedle' x 128) . 'bQneedle';
ok($subject =~ $rx, 'many false suffix hits before the last possible start');
is($-[0], 1024, 'last possible start');
ok(('zzneedle' x 128) !~ $rx, 'no arm can start at any suffix hit');
if ($Config{useithreads}) {
    require threads;
    my $offset = threads->create(sub {
        return $subject =~ $rx ? $-[0] : -1;
    })->join;
    is($offset, 1024, 'cloned search plan finds the last possible start');
}

ok("A1NEEDLE" =~ /(?:a\dneedle|b\wneedle)/i, 'case folding');
ok("a\x{661}needle" =~ /(?:a\dneedle|b\wneedle)/u, 'wide digit');
ok("b\x{100}needle" =~ /(?:a\dneedle|b\wneedle)/u, 'wide word character');
ok("aa" !~ /(?:a(*COMMIT)b|a.)/, 'a failed attempt can commit');
done_testing();
