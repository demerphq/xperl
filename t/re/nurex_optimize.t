#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('requires the re extension');
}

use strict;
use warnings;
use re qw(nurex optimize qrstr);

my $simple_i = ($ENV{PERL_FOLD_II} // '') eq '1';

ok(re::_is_nurex(qr/x/), 'patterns in this file are compiled by Nu-regex');

is(optimize(qrstr/(?:a{2})+a?/r), 'a{2,}',
   'optimize the raw pattern body without an enclosing flag group');

{
    no warnings 'regexp';
    my $got = optimize(qrstr/a{2,inf}/r);
    local $::TODO = 'explicit infinite upper bounds';
    is($got, 'a{2,}', 'optimize prints an infinite upper bound canonically');
}

{
    use re 'nurex';
    # Joining literals happens before assertion removal. Compiling the
    # printed pattern gives the compiler another chance to join them.
    # The two letters in f(?=i)i must still match separately. Without an
    # assertion between them, as in the second alternative of the last
    # pattern, they match the ligature too.
    for my $case (
        [qrstr/f(?=i)i/iu,          'fi',  "\x{FB01}"],
        [qrstr/f(?!x)f/iu,          'ff',  "\x{FB00}"],
        [qrstr/f(?=[i])[i]/iu,      'fi',  "\x{FB01}"],
        [qrstr/s(?=[t])[t]/iu,      'st',  "\x{FB05}"],
        [qrstr/f(?=f)f(?=i)i/iu,    'ffi', "\x{FB03}"],
        [qrstr/f(?:(?!i)i|i)/iu,    'fi',  "\x{FB01}", 1],
    ) {
        my ($pattern, $letters, $ligature, $joins) = @$case;
        for my $form (qw(original optimized)) {
            my $text = $form eq 'original' ? $pattern : optimize($pattern);
            my $rx = qr/$text/;
            ok($letters =~ $rx && $-[0] == 0 && $+[0] == length($letters)
               && ($joins && !$simple_i ? $ligature =~ $rx : $ligature !~ $rx),
               "$form $pattern matches the letters "
               . ($joins && !$simple_i ? "and" : "but not") . " the ligature");
        }
    }
}

{
    use re 'nurex';
    for my $case (
        [qrstr/\A(*clear_capture_mode:(a)?b)+\z/, 'abb', '-'],
        [qrstr/\A(*clear_capture_mode:(*retain_capture_mode:(a)?b)+)\z/, 'abb', 'a'],
        [qrstr/\A(?:(*clear_capture_mode:(?:(a)|b){1}))+\z/, 'ab', '-'],
        [qrstr/\A(*clear_capture_mode:(?:a+)+(b)?c)+\z/, 'abcac', '-'],
    ) {
        my ($pattern, $subject, $expected) = @$case;
        my $copy = optimize($pattern);
        is($subject =~ /$copy/ ? ($1 // '-') : 'miss', $expected,
           "preserve capture mode in $pattern");
    }
}

# Under /i one character can match a letter of the printed pattern and one of
# the text around it. An alternation of letters allows that and a class does
# not. A possessive loop keeps the letter.
{
    use re 'nurex';
    my ($sharp_s, $long_s, $st, $ff, $ffi, $a_ring)
        = ("\N{U+DF}", "\x{17F}", "\x{FB06}", "\x{FB00}", "\x{FB03}", "\x{1E9A}");
    for my $case (
        # Before, the pattern, after, the subject and whether it matches.
        ['',  qrstr/(?:s|t)/iu,            's',  $sharp_s,      !$simple_i],
        ['s', qrstr/(?:s|t)/iu,            '',   $sharp_s,      !$simple_i],
        ['s', qrstr/(?:s|t)/iu,            '',   $st,           !$simple_i],
        ['s', qrstr/s|t/iu,                '',   $st,           !$simple_i],
        ['',  qrstr/(?:s|t)/iu,            's',  "$long_s$long_s", 1],
        ['f', qrstr/(?:f|[bc])/iu,         'i',  $ffi,          !$simple_i],
        ['',  qrstr/(?:a|b)/iu,            "\x{2BE}", $a_ring,  !$simple_i],
        ['s', qrstr/s+a/iu,                '',   "${sharp_s}a", !$simple_i],
        ['s', qrstr/s*?a/iu,               '',   "${sharp_s}a", !$simple_i],
        ['s', qrstr/b?s/iu,                '',   $sharp_s,      !$simple_i],
        ['s', qrstr/[bc]*t/iu,             '',   $st,           !$simple_i],
        ['s', qrstr/(?:s|bc)*d/iu,         '',   'ssd',         1],
        ['f', qrstr/(?>f(?:s|f))|f*/iu,    '',   $ff,           !$simple_i],

        # A class in the pattern stays one, and an assertion stays.
        ['',  qrstr/[st]/iu,               's',  $sharp_s,      0],
        ['s', qrstr/(?:[s]|[tu])/iu,       '',   $sharp_s,      !$simple_i],
        ['s', qrstr/(?:[st]|[u])/iu,       '',   $st,           0],
        ['s', qrstr/(?!a)s/iu,             '',   $sharp_s,      0],
        ['s', qrstr/(?!a)(?:s|t)/iu,       '',   $sharp_s,      0],
        ['s', qrstr/(?>s)/iu,              '',   $sharp_s,      0],

        # Nothing joins them.
        ['s', qrstr/(?:s|t)/iaa,           '',   $sharp_s,      0],
    ) {
        my ($before, $pattern, $after, $subject, $expected) = @$case;
        utf8::upgrade($subject);
        my $copy = optimize($pattern);
        for my $text ($pattern, $copy) {
            is($subject =~ /\A(?:$before)(?:$text)(?:$after)\z/iu ? 1 : 0, 0 + $expected,
               ($text eq $copy ? "optimized $pattern" : $pattern)
               . " between '$before' and '" . ($after =~ s/[^ -~]/?/gr) . "'");
        }
    }
}

my $wide = "\x{100}";
is(optimize(qrstr/(?:a|b)*x/), qrstr/[ab]*+x/, 'repeat the new class directly');
is(optimize(qrstr/((?:a|b)|c)/), qrstr/([a-c])/, 'combine nested arms inside a capture');
is(optimize(qrstr/[ab]|[c-e]/), qrstr/[a-e]/, 'combine ranges from separate classes');
is(optimize(qrstr/(?:\d|[a-f])+x/a), qrstr/[0-9a-f]++x/a, 'combine a shorthand with a range');
# The set of \w has too many ranges to spell out.
is(optimize(qrstr/(?:\w|-)+x/u), qrstr/(?:\w|-)+x/u, 'print the arms of a long set');
is(optimize(qrstr/(?:\w|-)+(?:\w|-)*!/u), qrstr/(?:\w|-)++!/u,
   'and print them once when two repeats join');
is(optimize(qrstr/(?:\w|-)+x/d), qrstr/(?:\w|-)+x/d,
   'print the arms of a class that depends on the subject');
is(optimize(qrstr/(?:a|b)(?:x{2})+x?/), qrstr/(?:[ab])x{2,}/,
   'a later repeat still has the right source span after arms disappear');
is(optimize(qrstr/(?i:b|c)/), ($simple_i ? qrstr/(?i:b|c)/ : qrstr/(?i:(?-i:[BCbc]))/), 'folded alternatives under /i');
is(optimize(qrstr/(?i:s|t)/), qrstr/(?i:s|t)/, 'but not those that can join a letter beside them');
is(optimize(qrstr/(?iaa:s|t)/), ($simple_i ? qrstr/(?iaa:s|t)/ : qrstr/(?iaa:(?-i:[STst]))/), 'folded alternatives under /iaa');
is(optimize(qrstr/(?i:a|\xDF)/), qrstr/(?i:a|\xDF)/, 'leave a sharp s alone');
for my $pattern (qrstr/a|\x{100}/, qrstr/a|[^a]/, qrstr/[^a]|b/, qrstr/(?xx:\x20|\x23)/) {
    my $class = optimize($pattern);
    my @chars = ('a', 'b', ' ', '#', "\n", $wide);
    is(join('', grep { /$class/ } @chars), join('', grep { /$pattern/ } @chars),
       "printed class accepts the same characters as $pattern");
}
is(re::optimize(q{(?:a{2})+a?}), q{a{2,}}, 'return a rewritten string');
is(optimize(qrstr/[ab]+[ba]+/), qrstr/[ab]{2,}/, 'resolve classes before rewriting');
is(re::optimize(q{\N{U+100}}), q{\N{U+100}}, 'Unicode promotion keeps source bytes');
{
    use re 'nurex';
    my $nel = chr utf8::unicode_to_native(0x85);
    my $letter = chr utf8::unicode_to_native(0xe9);
    my $subject = $nel . $letter;
    for my $pattern (qrstr/(?!\x{100})\s$letter/d, qrstr/(?!\p{Lu})\s$letter/d) {
        my $copy = optimize($pattern);
        ok($subject =~ /$pattern/, 'the assertion promotes the byte pattern');
        ok($subject =~ /$copy/, 'the rewrite keeps Unicode rules and the literal');
    }
    for my $pattern (qrstr/(?!(?a:\p{Lu}))\s$letter/d, qrstr/(?!(?u:\p{Lu}))\s$letter/d) {
        my $copy = optimize($pattern);
        ok($subject !~ /$pattern/, 'a scoped property leaves the outer whitespace under /d');
        ok($subject !~ /$copy/, 'the rewrite keeps the outer whitespace under /d');
    }
    my $plain = optimize(qrstr/\s$letter/d);
    ok($subject !~ /$plain/, 'an ordinary byte pattern keeps dependent rules');

    use bytes;
    my $pattern = qrstr/(?!\p{Lu})\s$letter/d;
    my $copy = optimize($pattern);
    ok($subject =~ /$pattern/ && $subject =~ /$copy/,
       'under use bytes the rewrite keeps the original octets and Unicode rules');

    my @patterns = (qrstr/(?:\p{ASCII}|a)\s/d, qrstr/(?:\p{Lu}|x)\s/d,
                    qrstr/(?:\p{Lu}|x)\s/u);
    # On ASCII platforms these two classes are equal and their repeats join.
    push @patterns, qrstr/[\x00-\x7f]+\p{ASCII}+\s/d if ord('A') == 65;
    for my $source (@patterns) {
        my $text = "AA$nel";
        my $result = optimize($source);
        ok($text =~ /$source/ && eval { $text =~ /$result/ },
           "under use bytes $source still compiles and matches after rewriting");
    }
    is(optimize(qrstr/(?:a|b)/d), qrstr/(?:[ab])/d,
       'use bytes still allows ordinary byte alternatives to form a class');
}
{
    use re 'nurex';
    my $octets = chr(utf8::unicode_to_native(0xe9)) . $wide;
    utf8::encode($octets);
    use bytes;
    my $pattern = optimize(qrstr/\A\N{U+E9.100}{2}\z/);
    ok(($octets x 2) =~ /$pattern/,
       'a repeated wide sequence includes the UTF-8 octets of its Latin-1 prefix');
    ok(($octets . substr($octets, -1)) !~ /$pattern/,
       'the repeat cannot apply to the last octet alone');
    eval { optimize(q{(?[ \N{U+41.100} ])}) };
    like($@, qr/0x100 out of range under "use bytes"/,
         'a single operand of a set expression still has class semantics');
}

# A set with sequences is several nodes, which all come from the same text. That
# has to stay one item when what is around it is rewritten.
for my $case (['x{2}x{2}(?[ [c\N{U+61.62}] ])+', 'x{4}(?[ [c\N{U+61.62}] ])+'],
              ['(?:x{2})+x?(?[ ! \N{U+61.62} ])', 'x{2,}(?[ ! \N{U+61.62} ])'],

              # The sequence can't start there, so nothing has to be looked for
              ['[xy](?[ ! [\w\N{U+61.62}] ])', '[xy](?[ ! [\w\N{U+61.62}] ])']) {
    my ($pattern, $want) = @$case;
    is(optimize($pattern), $want, "keep the set in $pattern");
}

my $letter = 'a';
is(optimize(qrstr/(?:${letter}{2})+$letter?/), qrstr/a{2,}/,
   'rewrite interpolated pattern text inside the quote wrapper');
my $fragment = optimize(qrstr{
    (?<word> (?: [ab]{3} ){2,4} [ba]{0,2} )  # whole blocks and a tail
    \k<word>
}x);
like($fragment, qr/\[ab\]\{6,14\}/, 'rewrite the body of an extended pattern quote');
ok('abababababab' =~ /\A$fragment\z/ && $+{word} eq 'ababab',
   'the compiled fragment retains the named capture and reference');
ok('ABABABABABAB' !~ /\A$fragment\z/i, 'quote flags isolate the fragment');
is(optimize(qrstr/(?:ab)+(?:ab)+/), qrstr/(?:ab){2,}/, 'sum unbounded word counts');
is(optimize(qrstr/(?:ab){2}(?:a\x62){3}/), qrstr/(?:ab){5}/,
   'compare normalized words even when spelled differently');
is(optimize(qrstr/(?:${wide}b){2}(?:${wide}b){3}/), qrstr/(?:${wide}b){5}/,
   'count repeated words independently of their UTF-8 byte length');
is(optimize(qrstr/(?:a{3}){1,2}a{2,4}/), qrstr/a{5,10}/, 'shift both ends of a block range');
is(optimize(qrstr/(?:a{3})*a{6,8}/), qrstr/a{6,}/, 'retain a mandatory tail after zero blocks');
for my $pattern (qrstr/(?:a{3})+a{2,3}/, qrstr/(?:a{3})+a{2,5}/, qrstr/(?:a{3})+a{2,}/,
                 qrstr/(?:a{2}){1,1073741822}a{2,3}/) {
    is(optimize($pattern), $pattern, "keep holes, duplicate retries or overflow in $pattern");
}
is(optimize(qrstr/[ab]+?c?[de]/), qrstr/[ab]++c?+[de]/,
   'a lazy loop can skip splits before an optional literal');
is(optimize(qrstr/[ab]+c?d/), qrstr/[ab]++c?+d/,
   'both paths can start with literals');
# The optional literal commits where it can, but the class loop before
# it must not.
for my $case ([qrstr/[ab]+?a?[de]/, qrstr/[ab]+?a?+[de]/],
              [qrstr/[ab]+?c?[ad]/, qrstr/[ab]+?c?+[ad]/],
              [qrstr/[ab]+?c?(a)/,  qrstr/[ab]+?c?+(a)/],
              [qrstr/[ab]+?c?d?/], [qrstr/[ab]+?b[de]/]) {
    my ($pattern, $expected) = @$case;
    is(optimize($pattern), $expected // $pattern, "keep the loop in $pattern");
}
is(optimize(qrstr/[ab]+?c[de]/), qrstr/[ab]++c[de]/,
   'a required literal outside the class is enough');
is(optimize(qrstr/(?:[ab]+?|[xy]+)[cd]/), qrstr/(?:[ab]++|[xy]++)[cd]/,
   'both arms reach the same required class');
is(optimize(qrstr/(?:[ab]+?|[xy]+)[ad]/), qrstr/(?:[ab]+?|[xy]++)[ad]/,
   'only the second arm can commit');
is(optimize(qrstr/(?:x|(?:[ab]+?|d))[cd]/), qrstr/(?:x|(?:[ab]++|d))[cd]/,
   'a required class follows two nested choices');
is(optimize(qrstr/(?:[ab]+?c?|x)[de]/), qrstr/(?:[ab]++c?+|x)[de]/,
   'skipping the optional literal reaches the outer class');
for my $pattern (qrstr/(?:[ab]+?|x)[cd]?/, qrstr/(?:[ab]+?|x){2}[cd]/,
                 qrstr/(?>[ab]+?|x)[cd]/, qrstr/([ab]+?|x)[cd](?1)/,
                 qrstr/(?:[ab]+?|x)(?=a)[ad]/) {
    is(optimize($pattern), $pattern, "keep the split points in $pattern");
}
is(optimize(qrstr/(?:[ab]+?c?|x)[ae]/), qrstr/(?:[ab]+?c?+|x)[ae]/,
   'keep the split points before an optional literal that commits');
is(optimize(qrstr/(?:[ab]+?a?|[ab]+)[cd]?[ef]/),
   qrstr/(?:[ab]+?a?+|[ab]++)[cd]?+[ef]/,
   'the optional a affects only the first arm');
is(optimize(qrstr/(?:[ab]+?|[xy]+)(?:c|d?)[ae]/),
   qrstr/(?:[ab]+?|[xy]++)(?:c|d?+)[ae]/,
   'a nullable choice exposes the required test to both arms');
is(optimize(qrstr/(?:x|(?:[ab]+?|d)c?)e?[fg]/),
   qrstr/(?:x|(?:[ab]++|d)c?+)e?+[fg]/,
   'combine optional tests from different nesting levels');
for my $case ([qrstr/(?:[ab]+?|x)c?(a)/,     qrstr/(?:[ab]+?|x)c?+(a)/],
              [qrstr/(?:[ab]+?|x)c?(?=ab)a/, qrstr/(?:[ab]+?|x)c?+(?=ab)a/],
              [qrstr/(?:[ab]+?|x)(?:c|d?)/], [qrstr/(?:[ab]+?|x)[ac]?[ae]/]) {
    my ($pattern, $expected) = @$case;
    is(optimize($pattern), $expected // $pattern,
       "cannot commit across the suffix in $pattern");
}
is(optimize(qrstr/(?:x[ab]+?)+[cd]/), qrstr/(?:x[ab]++)+[cd]/,
   'neither another iteration nor the exit can use a shorter split');
is(optimize(qrstr/(?:x[ab]+?)*?[cd]/), qrstr/(?:x[ab]++)*?[cd]/,
   'a lazy star can skip a nonempty body');
is(optimize(qrstr/(?:x[ab]+?|y){2}[cd]/), qrstr/(?:x[ab]++|y){2}[cd]/,
   'check every entry arm even with a fixed iteration count');

# An arm that is one character test takes a run in each turn of a loop
# that never returns to an earlier iteration.
for my $case ([qrstr/"(?:[^"\\]|\\.)*"/,    qrstr/"(?:[^"\\]++|\\.)*"/],
              [qrstr/(?:[ab]|cd)*e/,       qrstr/(?:[ab]++|cd)*e/],
              [qrstr/(?:cd|[ab])+?e/,      qrstr/(?:cd|[ab]++)+?e/],
              [qrstr/(?:\w|-\w)+\s/,       qrstr/(?:\w++|-\w)+\s/],
              [qrstr/(?:[^<]|<[^>]*>)*\z/, qrstr/(?:[^<]++|<[^>]*+>)*\z/],
              [qrstr/(?:\s|#.*\n)*(?=\w)/, qrstr/(?:\s++|#.*+\n)*(?=\w)/],
              [qrstr/(?:a|\d+,)+;/,        qrstr/(?:a++|\d++,)+;/],
              [qrstr/(?:[ab]|cd)*+/,       qrstr/(?:[ab]++|cd)*+/],
              [qrstr/(?:[ab]|bc)*+/,       qrstr/(?:[ab]++|bc)*+/],
              [qrstr/(?:[ab]|c\w*?d)++/,   qrstr/(?:[ab]++|c\w*?d)++/]) {
    my ($pattern, $expected) = @$case;
    is(optimize($pattern), $expected, "take a run in $pattern");
}

for my $pattern (qrstr/(?:[ab]|bc)*d/,      # b starts both arms
                 qrstr/(?:[ab]|cd)*a/,      # the exit can use an a
                 qrstr/(?:[ab]|cd)*/,       # nothing has to follow
                 qrstr/(?:[ab]|c\d*)+1/,    # the second arm has two ways
                 qrstr/(?:[ab]|cd)+e/i,     # text under /i
                 qrstr/([ab]|cd)*e/,        # the capture would hold the run
                 qrstr/(?:[ab]|cd){2,}e/,   # a run is one iteration
                 qrstr/(?:[ab]|cd){0,3}e/,
                 qrstr/(?:bc|[ab])*+/,      # bc can begin inside a run
                 qrstr/(?:[ab]|(?:cd)+)+e/, # a nested group
                 qrstr/(?:[ab]|c?)+e/) {    # an arm that can match nothing
    is(optimize($pattern), $pattern, "one turn per character in $pattern");
}

{
    my @rx = (qr/"(?:[^"\\]|\\.)*"/, qr/(?:[ab]|cd)*e/, qr/(?:cd|[ab])+?e/,
              qr/(?:[ab]|bc)*+c/, qr/x(?:[^<]|<[^>]*>)*\z/);
    my @got;
    for my $subject (q{say "a \" b" and "c}, q{abcdbe}, q{cdcde}, q{abcc},
                     q{x a <b> c}, q{x a <b c}, q{"\\}, q{e}) {
        push @got, join ":", map { $subject =~ $_ ? $& : "-" } @rx;
    }
    is("@got", q{"a \" b":-:-:c:- -:abcdbe:abcdbe:abc:- -:cdcde:cdcde:c:-}
               . q{ -:-:-:abc:- -:-:-:c:x a <b> c -:-:-:c:- -:-:-:-:- -:e:-:-:-},
       'loops with runs match as before');
}

# The emitted flag keeps these runs in a standalone byte match.
# The optimized source must still admit the original retries.
{
    local $ENV{PERL_NUREX} = 1;
    for my $pattern (qrstr/"(?:[^"\\]+|\\.)+"/,
                     qrstr/'(?:\\.|[^'\\]+)*'/,
                     qrstr/"([^"\\]+|\\.)*"/) {
        is(optimize($pattern), $pattern, "keep the retries in $pattern");
        local $ENV{PERL_NUREX_TEST_PATTERN} = $pattern;
        my $dump = runperl(prog => q{use re Debug => q{DUMP}; qr/$ENV{PERL_NUREX_TEST_PATTERN}/;},
                           stderr => 1);
        like($dump, qr/<local-possessive>/, "keep the run locally in $pattern");
    }
}

for my $pattern (qrstr/(?:[ab]+|bc)*d/,     # b starts both arms
                 qrstr/(?:[ab]+|cd)*a/,     # the exit can use an a
                 qrstr/(?:[ab]+|cd)*/,      # nothing has to follow
                 qrstr/(?:[ab]+|cd){2,}e/,  # a run is one iteration
                 qrstr/(?:[ab]+|cd){0,3}e/,
                 qrstr/([ab]+?|cd)*e/,      # the capture shows a lazy run
                 qrstr/(?:[ab]{2,}|cd)*e/,
                 qrstr/([ab]+|cd)*e\g{1}/) { # the capture is read again
    is(optimize($pattern), $pattern, "leave the run in $pattern");
}

{
    my @rx = (qr/"(?:[^"\\]+|\\.)+"/, qr/"([^"\\]+|\\.)*"/, qr/(?:a+|b+)*c/,
              qr/^(a+?|x)+$/, qr/(?:\w+|-\d*-)*;/);
    my @got;
    for my $subject (q{say "a \" b" and "c}, q{""}, q{aabbac}, q{aaa},
                     q{ab-12-c--;}, q{"a\\}, q{ab-1;}) {
        push @got, join ":", map { $subject =~ $_ ? "$&=" . ($1 // "") : "-" } @rx;
    }
    is("@got", q{"a \" b"=:"a \" b"= b:c=:-:- -:""=:-:-:- -:-:aabbac=:-:-}
               . q{ -:-:-:aaa=a:- -:-:c=:-:ab-12-c--;= -:-:-:-:- -:-:-:-:1;=},
       'loops that keep a run match as before');

    my $open = '"' . 'a' x 16 . '\\"';
    ok($open !~ /"(?:[^"\\]+|\\.)+"/, 'a string with no closing quote fails');
}

{
    use re 'nurex';
    my $run = qr/(?:a+|b)+c/;
    my $attempts = 0;
    ok('aaacz' =~ /\A(??{ $run })(??{ ++$attempts == 2 ? qr{z} : qr{x} })\z/,
       'a postponed caller sees the second partition of the run');
    is($attempts, 2, 'the postponed caller ran twice');

    $attempts = 0;
    ok('aaacz' =~ /\A(?:a+|b)+c(??{ ++$attempts == 2 ? qr{z} : qr{x} })\z/,
       'a continuation in the same pattern sees the second partition');
    is($attempts, 2, 'the local continuation ran twice');
}
is(optimize(qrstr/(?:x[ab]+?|)+[cd]/), qrstr/(?:x[ab]++|)+[cd]/,
   'an empty iteration leaves the exit test at the same position');
is(optimize(qrstr/(?:x[ab]+?|y?){2,4}[cd]/), qrstr/(?:x[ab]++|y?){2,4}[cd]/,
   'the optional restart and mandatory exit both reject a shorter run');
for my $pattern (qrstr/(?:x[ab]+?|a){2}[cd]/, qrstr/(?:x[ab]+?)+[ad]/,
                 qrstr/(?:x[ab]+?)++[cd]/, qrstr/(?:x[ab]+?|a?)+[cd]/,
                 qrstr/(?:x[ab]+?|)+[ad]/, qrstr/(?:x[ab]+?|())+[cd]/,
                 qrstr/(?:x[ab]+?)+[cd]?/, qrstr/(?:(x)[ab]+?)+[cd]/) {
    is(optimize($pattern), $pattern, "keep retries in $pattern");
}
my $prefix = q{[cd]?[ef]?} x 3;
is(optimize(qrstr/[ab]+${prefix}[cd]?[ef]/), qrstr/[ab]++${prefix}[cd]?+[ef]/,
   'a required eighth test completes the disjointness proof');
is(optimize(qrstr/[ab]+${prefix}[cd]?[ef]?x/), qrstr/[ab]++${prefix}[cd]?+[ef]?+x/,
   'a shared suffix summary reaches beyond eight optional tests');
is(optimize(qrstr/[ab]+(?:c|d?)(?:ef|gh)/), qrstr/[ab]++(?:c|d?+)(?:ef|gh)/,
   'the empty arm inherits the required first set of the following choice');
is(optimize(qrstr/[ab]+(?:c|d?)(?:ef|ah)/), qrstr/[ab]+(?:c|d?+)(?:ef|ah)/,
   'an overlap beyond an empty arm prevents commitment');
is(optimize(qrstr/[ab]+(?:c|d?)x?/), qrstr/[ab]+(?:c|d?)x?/,
   'the entire continuation can be empty');
is(optimize(qrstr/[ab]+(?:c|d?)(x)/), qrstr/[ab]++(?:c|d?+)(x)/,
   'a capture on an empty path supplies the required character');
is(optimize(qrstr/[ab]+(?:c|d?)(a)/), qrstr/[ab]+(?:c|d?+)(a)/,
   'an overlap inside a capture prevents commitment');

# A capture does not hide the character that follows a loop, whether
# the loop is inside it or before it. Nor does a test of the position.
for my $case (
    [qrstr/(\d+)a/,            qrstr/(\d++)a/],
    [qrstr/"([^"]*)"/,         qrstr/"([^"]*+)"/],
    [qrstr/[^,]+(,)/,          qrstr/[^,]++(,)/],
    [qrstr/(\w+)\s*=\s*(\w+)/, qrstr/(\w++)\s*+=\s*+(\w+)/],
    [qrstr/((\d+)a|b)+c/,      qrstr/((\d++)a|b)+c/],
    [qrstr/([ab]+?|x)[cd]/,    qrstr/([ab]++|x)[cd]/],
    [qrstr/\d+\ba/,            qrstr/\d++\ba/],
    [qrstr/\d+(?=a)b/,         qrstr/\d++(?=a)b/],
    [qrstr/\d+(?>ab|a)/,       qrstr/\d++(?>ab|a)/],
    [qrstr/(?<n>\d+)x\k<n>/,   qrstr/(?<n>\d++)x\k<n>/],
    [qrstr/(\d+)(?=a)/,        qrstr/(\d++)(?=a)/],
    [qrstr/[ab]+(?=[ac])[bc]/, qrstr/[ab]++(?=[ac])[bc]/],
    [qrstr/[ab]+?(?=[^a])[^b]/, qrstr/[ab]++(?=[^a])[^b]/],
    [qrstr/[ab]+(?=a)b/,       qrstr/[ab]++(?=a)b/],
) {
    my ($pattern, $expected) = @$case;
    is(optimize($pattern), $expected, "commit the loop in $pattern");
}

# A group that is called also runs with whatever follows the call.
for my $pattern (qrstr/(\d+)a(?1)5/, qrstr/(?<n>\d+)a(?&n)5/, qrstr/(\d+|a)+5/,
                 qrstr/(\d+)\g{1}/, qrstr/(\d+)\b/, qrstr/(\d+)(?=\d)/,
                 qrstr/[ab]+(?=[ac])[ad]/, qrstr/[ab]+(?=[ac])[bc]?/,
                 qrstr/(\d+)(?=a)(?1)/) {
    is(optimize($pattern), $pattern, "keep the loop in $pattern");
}

{
    use re 'nurex';
    my $s = "a\xe9";
    ok($s =~ /\A[a\xe9]+(?=\W)[b\xe9]\z/d,
       'all three tests accept the last character under byte rules');
    utf8::upgrade($s);
    ok($s =~ /\A[a\xe9]+(?=\w)[b\xe9]\z/d,
       'all three tests accept the last character under Unicode rules');
    ok("\0\0" =~ /\A[^a]+(?=[^b])[^c]\z/,
       'three complemented classes overlap at zero');
}

{
    no warnings 'regexp';  # These patterns deliberately repeat empty groups.
    is(optimize(qrstr/^(?:a(?:(?:))*)*/), qrstr/^a*/,
       'an empty group does not need a loop inside the star');
    is(optimize(qrstr/(?:[ab](?:)*(?:)+)+?/), qrstr/[ab]+?/,
       'drop consecutive empty groups and keep the lazy quantifier');
    is(optimize(qrstr/(?i:a(?:)*)*/), qrstr/(?i:a*)/,
       'keep the flag scope around the promoted atom');
    for my $pattern (qrstr/(?:a()*)*/, qrstr/(?:a(?=b)*)*/, qrstr/(?:a(?:|b)*)*/) {
        is(optimize($pattern), $pattern, "keep a significant tail in $pattern");
    }
}

is(optimize(qrstr/((?:a?)*)*c/), qrstr/(a*+)*c/,
   'commit the inner star after simplifying a nested optional');
is(optimize(qrstr/([ab]*)+c/), qrstr/([ab]*+)+c/,
   'a repeated capture can only restart the same run');
is(optimize(qrstr/(a*)*(?=b)/), qrstr/(a*+)*(?=b)/,
   'a lookahead rules out every shorter run');
for my $pattern (qrstr/(a*)*ab/, qrstr/(a*)*b?/, qrstr/(a*?)*c/,
                 qrstr/(a*)*?c/, qrstr/(a*){2,}c/, qrstr/(a*)*b\g{1}/,
                 qrstr/(*clear_capture_mode:(a*)*c)/) {
    is(optimize($pattern), $pattern, "keep the inner star in $pattern");
}
{
    use re 'nurex';
    for my $text ('c', 'aaac') {
        ok($text =~ /\A((?:a?)*)*c/, "nested optional matches $text");
        is($1, '', 'the last iteration captured the empty string');
        is($-[1], length($text) - 1, 'capture starts at the end of the run');
    }
}

# Under /d a bracketed class holding \w or \s is one set for a UTF-8
# subject and another for a byte subject. The loop commits when it is
# disjoint from what follows under both.
for my $case (
    [qrstr/[\w.-]+@/,       qrstr/[\w.-]++@/],
    [qrstr/[^\s=]+=/,       qrstr/[^\s=]++=/],
    [qrstr/[\s,]+x/,        qrstr/[\s,]++x/],
    [qrstr/([^\W\d]+)\d/,   qrstr/([^\W\d]++)\d/],
    [qrstr/[[:alpha:]]+1/,  qrstr/[[:alpha:]]++1/],
    [qrstr/[\w.]+[^\w.]/,   qrstr/[\w.]++[^\w.]/],
    [qrstr/[\W]+a/,         qrstr/[\W]++a/],
) {
    my ($pattern, $expected) = @$case;
    is(optimize($pattern), $expected, "commit the loop in $pattern");
}
for my $pattern (qrstr/[\w.]+\xE9/, qrstr/[^\w.]+\xE9/, qrstr/[\W]+\xE9/,
                 qrstr/[\s,]+\xA0/, qrstr/[^\s,]+\xA0/) {
    is(optimize($pattern), $pattern, "keep the loop in $pattern");
}

{
    my @got;
    for my $upgrade (0, 1) {
        for my $case ([qr/[\w.]+\xe9/, "a\xe9\xe9"], [qr/[^\w.]+\xe9/, " \xe9\xe9"],
                      [qr/[\s,]+\xa0/, " \xa0\xa0"], [qr/[\w.-]+@/, "a.\xe9-b\@"])
        {
            my ($rx, $subject) = @$case;
            utf8::upgrade($subject) if $upgrade;
            push @got, $subject =~ $rx ? "$-[0]-$+[0]" : 'miss';
        }
    }
    is("@got", '0-2 0-3 0-2 3-6 0-3 0-2 0-3 0-6',
       'a class with two readings matches the same in byte and UTF-8 subjects');
}

# A bounded loop gives back the same characters as an unbounded one.
for my $case (
    [qrstr/\d{1,3}\./,              qrstr/\d{1,3}+\./],
    [qrstr/(\d{1,3})\.(\d{1,3})\./, qrstr/(\d{1,3}+)\.(\d{1,3}+)\./],
    [qrstr/[a-f0-9]{1,8}-/,         qrstr/[a-f0-9]{1,8}+-/],
    [qrstr/\d{2,3}?a/,              qrstr/\d{2,3}+a/],
    [qrstr/\s{0,3}\S/,              qrstr/\s{0,3}+\S/],
    [qrstr/\d?x/,                   qrstr/\d?+x/],
) {
    my ($pattern, $expected) = @$case;
    is(optimize($pattern), $expected, "commit the loop in $pattern");
}
for my $pattern (qrstr/\d{2}x/, qrstr/[ab]{1,3}[ac]/, qrstr/\d{1,3}\d/, qrstr/\d{1,3}/) {
    is(optimize($pattern), $pattern, "keep the loop in $pattern");
}

{
    my @got = map { "12345.6" =~ $_ ? "$-[0]-$+[0]" : 'miss' }
        qr/\d{1,3}\./, qr/^\d{1,3}\./, qr/(?:\d{1,2}){2}\./, qr/\d{2,3}?\.\d/;
    is("@got", '2-6 miss 1-6 2-7',
       'a bounded loop that commits still lets the match start later');
}

# A character given back is not the end of the string, and only a
# newline can stand where $ holds.
for my $case (
    [qrstr/\d+\z/,           qrstr/\d++\z/],
    [qrstr/\s+\z/,           qrstr/\s++\z/],
    [qrstr/\d+$/,            qrstr/\d++$/],
    [qrstr/[ \t]+$/m,        qrstr/[ \t]++$/m],
    [qrstr/(\d+)\Z/,         qrstr/(\d++)\Z/],
    [qrstr/^\s*(\d+)\s*\z/,  qrstr/^\s*+(\d++)\s*+\z/],
    [qrstr/\w+(?:\s|\z)/,    qrstr/\w++(?:\s|\z)/],
    [qrstr/(?:x\d+)+\z/,     qrstr/(?:x\d++)+\z/],
    [qrstr/\d+?\b\z/,        qrstr/\d++\b\z/],
) {
    my ($pattern, $expected) = @$case;
    is(optimize($pattern), $expected, "commit the loop in $pattern");
}
for my $pattern (qrstr/\s+$/, qrstr/\s+$/m, qrstr/[^,]+\Z/, qrstr/\d+(?:\z)?/,
                 qrstr/\d+(?:\z|\d)/, qrstr/\d+(?=\z)/, qrstr/(\d+)\z(?1)/) {
    is(optimize($pattern), $pattern, "keep the loop in $pattern");
}

{
    my @got = map { "ab \n" =~ $_ ? "$-[0]-$+[0]" : 'miss' }
        qr'\s+$\n', qr/\s+\z/, qr/[ \t]+$/, qr/\w+$/, qr/\w+\s*?\Z/;
    is("@got", '2-4 2-4 2-3 miss 0-3',
       'a loop before an end of string test matches the same text');
}

{
    my @got;
    for my $case ([qr/(\d+)a/, '12a'], [qr/"([^"]*)"/, 'x"ab"'],
                  [qr/((\d+)a|b)+c/, '1ab22ac'], [qr/([ab]+?|x)[cd]/, 'abc'],
                  [qr/(\w+)\s*=\s*(\w+)/, 'key = value'])
    {
        my ($rx, $subject) = @$case;
        push @got, $subject =~ $rx ? join(':', map { $_ // '-' } $1, $2) : 'miss';
    }
    is("@got", '12:- ab:- 22a:22 ab:- key:value',
       'captures around a committed loop hold the same text');
}
is(re::optimize(''), '', 'empty pattern');
is(re::optimize('0'), '0', 'false but nonempty pattern');
{
    is(optimize(qrstr/(?:x|y){0}z/r), 'z', 'drop a zero-count choice');
    is(optimize(qrstr/[xy]{0}/r), '(?:)',
       'a pattern reduced to the empty match does not reuse the previous regex');
    local $ENV{PERL_NUREX} = 1;
    my $dump = runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/(?:(?1)){0}(x)z/;
        print qq{found=$1\n} if q{xz} =~ $rx;
    }, stderr => 1);
    like($dump, qr/^found=x$/m, 'the following capture still matches');
    unlike($dump, qr/^\s*\d+:\s+(?:CURLY|GOSUB)/m,
           'emit no instructions for a zero-count call');
}
is(optimize(q{(?i)f[xy]{0}f}), $simple_i ? q{(?i)ff} : q{(?i)f[xy]{0}f},
   'keep a boundary when the letters could match one ligature');
is(runperl(prog => q{
    use re qw(nurex);
    my $rx = qr/f[xy]{0}f/iu;
    print q{separate} if q{ff} =~ $rx && qq{\x{FB00}} !~ $rx;
}, stderr => 1), 'separate', 'omitting the repeat does not join the two folds');
is(runperl(prog => q{
    use re qw(nurex);
    my $rx = qr/(?:(?<item>xy)){0}(?&item)z/;
    print $& if q{xyz} =~ $rx;
}, stderr => 1), 'xyz', 'a capture under a zero-count wrapper remains callable');
is(re::optimize("a\0b"), "a\0b", 'embedded NUL');
is(re::optimize(q{a(?#ignore)b}), 'ab', 'drop comments without a repeat rewrite');
is(re::optimize(q{(?x:
    (?:a{2})+  # pairs
    a?         # final copy
)}), q{(?x: a{2,} )}, 'multiline extended pattern');
my $text = re::optimize("(?:$wide\{2})+$wide?");
is($text, "$wide\{2,}", 'wide characters survive rewriting');
ok(utf8::is_utf8($text), 'result carries UTF-8 flag');

my $pattern = qrstr/(?<pair>(?:a{2})+a?)\k<pair>/;
my $out = optimize($pattern);
is($out, qrstr/(?<pair>a{2,})\k<pair>/, 'retain scoped flags and named references');
ok('aaaaaa' =~ /\A$out\z/ && $+{pair} eq 'aaa', 'capture in recompiled string');
ok('AAAAAA' !~ /\A$out\z/i, 'inner reset protects against surrounding flags');

{
    use re 'eval';
    for my $block (q{(?{1})}, q{(??{1})}, q{(*{1})}) {
        eval { re::optimize($block) };
        like($@, qr/Eval-group not allowed/, "reject $block even under re eval");
    }
}
is(re::optimize('[(?{]a'), '[(?{]a', 'literal code-like characters are fine');
eval { re::optimize(q{(a}) };
like($@, qr/Unmatched/, 'report parse errors');
eval { re::optimize(q{\k<absent>}) };
like($@, qr/nonexistent/, 'report binding errors');
is(re::optimize(q{a{2}a{3}}), 'a{5}', 'can rewrite again after an error');

{
    local ${^RE_DEBUG_FLAGS} = 42;
    is(re::optimize('a'), 'a', 'explicit optimizer works with debugging flags');
    is(${^RE_DEBUG_FLAGS}, 42, 'restore debugging flags');
}
eval { re::optimize(qr/a/) };
like($@, qr/pattern string/, 'reject compiled regexes');

SKIP: {
    require Config;
    skip('no threads', 1) unless $Config::Config{useithreads};
    require threads;
    is(threads->create(sub { re::optimize(q{(?:x{2})+x?}) })->join,
       'x{2,}', 'rewrite in a cloned interpreter');
}

is(optimize(qrstr/(?:\d+foo|\d+bar|\d+baz)/), qrstr/\d++(?:foo|bar|baz)/,
   'a shorter digit run cannot reach any of the words');
is(optimize(qrstr/(?:[ab]x|[ba]y|[ab]z)/), qrstr/[ab](?:x|y|z)/,
   'move the first spelling of equal sets');
is(optimize(qrstr/(?:\d+2|\d+X|\d+Y)/), qrstr/(?:\d+2|\d++X|\d++Y)/,
   'a digit after the run keeps the class in each arm');
for my $pattern (qrstr/(?:[ab]x|[ab]y|[ab]z)+/,
                 qrstr/(?:[ab]x|[ac]y|[ab]z)/, qrstr/(?-i:[ab]x|[ab]y|[ab]z)/) {
    is(optimize($pattern), $pattern, "keep the class in each arm of $pattern");
}

is(runperl(prog => q{
    use re qw(optimize qrstr);
    print optimize(qrstr/(a)\1+/);
}), qrstr/(a)a+/, 'capture numbering is available on the first rewrite');
is(optimize(qrstr/(a)\1+/), qrstr/(a)a+/, 'repeat the known capture value');
is(optimize(qrstr/(a)\1+a+/), qrstr/(a)a{2,}/, 'the exposed repeat can join a neighbour');
is(optimize(qrstr/(\.)\g{-1}{2,4}?/), qrstr/(\.)\x2E{2,4}?/,
   'quote a captured metacharacter and keep the lazy bounds');
is(optimize(qrstr/(a|b)\1+/), qrstr/([ab])\g{1}+/,
   'a choice of characters still needs the reference');
for my $pattern (qrstr/(a)?\g{1}+/, qrstr/(a)(b)\g{1}+/, qrstr/(a)(?i:\g{1}+)/,
                 qrstr/(ab)\g{1}+/, qrstr/(?|(a)|(b))\g{1}+/) {
    is(optimize($pattern), $pattern, "keep the reference in $pattern");
}

# The parser decides what \12 means before the printer sees it.
my $twelve = '(x)' x 12;
is(optimize(qrstr/$twelve\12/), qrstr/$twelve\g{12}/,
   'a reference to the twelfth capture');
is(optimize(qrstr/\12\0\1234/), qrstr/\o{12}\o{0}\o{123}4/,
   'octal escapes end before a following digit');
is(optimize(qrstr/[\12\1]\xff/), qrstr/[\o{12}\o{1}]\xFF/,
   'digits in a class denote octal characters');
{
    # These deliberately short escapes warn about the following character.
    no warnings qw(digit regexp);
    is(optimize(qrstr/\018\08/), qrstr/\o{01}8\o{0}8/,
       'a non-octal digit starts the next literal');
    is(optimize(qrstr/\xF(?# gap)a/), qrstr/\x0Fa/,
       'a removed comment cannot extend a hex escape');
    is(optimize(qrstr/\xg\x/), qrstr/\x00g\x00/,
       'an empty hex escape denotes zero');
    my $copy = optimize(qrstr/[\x4]\x4(?=1)1/);
    ok("\x04\x041" =~ /\A$copy\z/, 'a removed lookahead cannot extend a hex escape');
    is(optimize(qrstr/a\x4(?:b|c)/), qrstr/a\x04(?:[bc])/,
       'keep the escape complete at a rewritten choice');
    my $arms = qrstr/(?:\x41b|\x41c)d/;
    is(optimize($arms), $arms, 'retain hex escapes in both literal arms');
    my $pattern = qrstr/\xff[\x3]\xF/;
    is(optimize($pattern), qrstr/\xFF[\x03]\x0F/,
       'print two hex digits inside and outside classes');
    utf8::upgrade($pattern);
    is(optimize($pattern), qrstr/\x{FF}[\x{3}]\x{F}/,
       'brace hexadecimal characters in a UTF-8 pattern');
}
is(optimize(qrstr/(a)\1(?# gap)2/), qrstr/(a)\g{1}2/,
   'a removed comment cannot extend a reference');
is(optimize(qrstr/(a)\1(?=2)2/), qrstr/(a)\g{1}2/,
   'a removed lookahead cannot extend a reference');
is(optimize(qrstr/(?|(a)|(b))\g-1\g1/), qrstr/(?|(a)|(b))\g{-1}\g{1}/,
   'preserve relative and absolute numbering across branch reset');
is(optimize(qrstr/(a)(b|c)\g-2/), qrstr/(a)([bc])\g{-2}/,
   'a rewritten capture still counts towards a relative reference');
my $named = qrstr/(?<n>a)\k<n>\k'n'\k{n}\g{n}\g{1}\o{12}/;
is(optimize($named), $named, 'keep delimited escapes intact');
{
    use re 'nurex';
    my $s = "x" . ("\x{100}" x 5);
    ok($s =~ /(\x{100})\1+\x{100}\z/, 'the repeated character can backtrack');
    is($1, "\x{100}", 'keep the original capture');
    is($&, substr($s, 1), 'consume the complete wide run');
    my $tries = 0;
    my $matched = 'aaaaax' =~ /\A(a)\1+(?{ ++$tries })b|\Aa/;
    is($tries, 4, 'a code block observes every retry of the reference');

    $tries = 0;
    ok('1111' =~ /\A\d+(?=1(?{ ++$tries }))[ab]|\A(?(?{ $tries == 3 })1|x)/,
       'a later arm sees retries before the following class fails');
    is($tries, 3, 'only a split before a 1 reaches the block');

    $tries = 0;
    ok('1111' =~ /\A\d+(?=(?{ ++$tries }))(?=a)|\A(?(?{ $tries == 4 })1|x)/,
       'a later arm sees retries before the second lookahead fails');
    is($tries, 4, 'every split reaches the first lookahead');
}

# A repeat of an optional character is one counted repeat. Every
# iteration can be empty, so the outer minimum makes no difference.
for my $case (
    [qrstr/(?:a?){12}/,                       qrstr/a{0,12}/],
    [qrstr/(?:a?){3,5}/,                      qrstr/a{0,5}/],
    [qrstr/(?:a?){0,5}/,                      qrstr/a{0,5}/],
    [qrstr/(?:a?){2,}/,                       qrstr/a*/],
    [qrstr/(?:a?)?/,                          qrstr/a?/],
    [qrstr/(?:a{0,3}){2,4}/,                  qrstr/a{0,12}/],
    [qrstr/(?:[ab]?){3}/,                     qrstr/[ab]{0,3}/],
    [qrstr/(?:.{0,2}){3}/,                    qrstr/.{0,6}/],
    [qrstr/^(?:a?){12}a{12}$/,                qrstr/^a{12,24}+$/],

    # A product from zero can be the inner repeat in turn.
    [qrstr/(?:(?:a?){2}){3}/,                 qrstr/a{0,6}/],
    [qrstr/(?:(?:a{1,2}){0,3}){2}/,           qrstr/a{0,12}/],

    # Captures elsewhere, and either capture mode around the group.
    [qrstr/(x)(?:a?){3}\g{1}/,                qrstr/(x)a{0,3}\g{1}/],
    [qrstr/(*clear_capture_mode:(?:a?){3})/,  qrstr/(*clear_capture_mode:a{0,3})/],

    # The largest product that is still a finite count.
    [qrstr/(?:a{0,2}){1073741823}/,           qrstr/a{0,2147483646}/],
) {
    my ($pattern, $want) = @$case;
    is(optimize($pattern), $want, "fold the optional body of $pattern");
}

for my $case (
    ['a capture as the group',     qrstr/(a?){3}/],
    ['a capture inside',           qrstr/(?:(a)?){3}/],
    ['a reference to a capture inside',
                                   qrstr/(?:(a)|b?){3}\g{1}/],
    ['a lazy body',                qrstr/(?:a??){3}/],
    ['a lazy group',               qrstr/(?:a?){1,3}?/],
    ['a possessive body',          qrstr/(?:a?+){3}/],
    ['a possessive group',         qrstr/(?:a?){3}+/],
    ['arms of different lengths',  qrstr/(?:(?:a|bc)?){3}/],
    ['two optional parts',         qrstr/(?:a?b?){3}/],
    ['a body that can be empty',   qrstr/(?:(?:a?b?)?){3}/],
    ['a reference as the body',    qrstr/(a)(?:\g{1}?){3}/],
    ['a verb that sees retries',   qrstr/(?:a?){3}(*PRUNE)b/],
    ['a product over the limit',   qrstr/(?:a{0,2}){1073741824}/],
) {
    my ($what, $pattern) = @$case;
    is(optimize($pattern), $pattern, "$what keeps $pattern as written");
}

# The existing compiler runs the nested loops as written. Compare the
# end of the match and the captures around it, on hits and misses, and
# with a suffix that makes the loop give characters back.
{
    my @bodies = ('(?:a?){3}', '(?:a?){2,4}', '(?:a?){2,}', '(?:a{0,2}){1,3}',
                  '(?:(?:a?){2}){2}', '(?:[ab]?){3}', '(?:(?:a?){2}b){1,2}');
    my @around = ('%s', '^%s$', '^(%s)(a*)', '^(%s)aa', '^(%s)(?:ab|b)', '^(?:(%s)b)+$',
                  '^(*clear_capture_mode:(?:(%s)(c)?b)+)');
    my @subjects = ('', 'b', 'a', 'aa', 'aaa', 'aaaaa', 'aab', 'aaaab', 'abaab', 'aaacbab', 'caaa');
    for my $body (@bodies) {
        my @differ;
        for my $around (@around) {
            my $text = sprintf $around, $body;
            my $nu = qr/$text/;
            my $old = do { no re 'nurex'; qr/$text/ };
            for my $subject (@subjects) {
                my @got = map {
                    $subject =~ $_ ? join(' ', map { $_ // '-' } @-, '/', @+) : 'miss'
                } $nu, $old;
                push @differ, "$text on '$subject': $got[0], not $got[1]"
                    if $got[0] ne $got[1];
            }
        }
        is("@differ", '', "$body matches as the nested loops do");
    }
    ok(('a' x 12) =~ /^(?:a?){12}a{12}$/ && $-[0] == 0 && $+[0] == 12,
       'twelve optional characters leave twelve for the count after them');
}

done_testing();
