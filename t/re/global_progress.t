#!./perl

# Where a m//g match may end. Write A for pos(), or 0 when it is not
# set. A match ends at or after A, and after A when the previous match
# was empty or when this one began before A, which only \G allows.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;
use Config;
no warnings 'regexp';     # a quantified \G is reported

skip_all('built with PERL_LEGACY_GLOBAL_MATCH_PROGRESS')
    if grep { $_ eq 'PERL_LEGACY_GLOBAL_MATCH_PROGRESS' }
        Config::non_bincompat_options();

# The spans of the matches of a scalar m//g loop, cut off after eight.
# It is 'refused' when a (*COMMIT) or (*SKIP) is before the \G.
sub scalar_spans {
    my ($rx, $subject, $pos) = @_;
    pos($subject) = $pos;
    my @got;
    eval {
        while ($subject =~ /$rx/g) {
            push @got, "$-[0]-$+[0]";
            if (@got == 8) {
                push @got, 'LOOP';
                last;
            }
        }
        1;
    } or push @got, refusal();
    return "@got";
}

sub refusal {
    return 'refused' if $@ =~ /^\(\*COMMIT\), \(\*SKIP\) or \(\?\?\{\.\.\.\}\) before \\G in regex/;
    die $@;
}

my @cases = (
    # pattern        subject  pos    spans                 name

    # A match that would have to end at pos() is refused.
    [ 'a+\G',        'aaa',   2,     '',                   'variable text before \G' ],
    [ 'a\G',         'aaa',   2,     '',                   'fixed text before \G' ],
    [ '(.\G)',       'ABC',   1,     '',                   'captured text before \G' ],
    [ 'x|a\G',       'xa',    2,     '',                   '\G ends the second branch' ],
    [ 'a\K\G',       'aaa',   1,     '',                   '\K does not move where the match began' ],

    # The other branches and later starts are still tried.
    [ 'a\Gb|',       'ab',    1,     '0-2 2-2',            'an empty branch after a match through \G' ],
    [ '(?:.\G|)',    'abc',   1,     '1-1 2-2 3-3',        'the empty branch is taken at pos()' ],
    [ '(?=a*\G)a',   'aaa',   2,     '2-3',                '\G in a lookahead' ],

    # A \K called from a lookahead must not put the start of the match
    # after its end, since the search would then go on from there.
    [ '(?=(?1))(?(DEFINE)(a\K))',  'ab', undef, '0-0',         '\K called from a lookahead' ],
    [ '(?=(?1))(?(DEFINE)(.?\K))', 'ab', undef, '0-0 1-1 2-2', 'the same at each position' ],
    [ '.*\G',        'abc',   2,     '2-2',                'a leading .* is tried at later starts' ],
    [ 'b+(?:x\G)?',  'abb',   2,     '2-3',                'a leading b+ is tried again inside a run of b' ],
    [ '[ab]+(?:x\G|)', 'abab', 2,    '2-4',                'the same for a class' ],
    [ '(?=.\G)(?:a|ab)+', 'ab', 1,   '0-2',                'a loop at the end retries a longer arm' ],
    [ '(?=.\G)(?:[ab]|a\d)+', 'a1', 1, '0-2',              'so does a loop of single steps' ],

    # An iteration that is given back takes its \G with it, so what is
    # left must not begin before pos().
    [ '(?:x\G)?xy',  'xxy',   2,     '',                   'an optional group through \G is given back' ],
    [ '(?:x\G|)xy',  'xxy',   2,     '',                   'the same as an alternation' ],
    [ '(?:x\G)*xy',  'xxy',   2,     '',                   'a starred group through \G is given back' ],
    [ '(?:.\G)?xxx', 'xxxxx', undef, '0-3',                'no second match from before pos()' ],
    [ '(?:x\G)?xy',  'xxxy',  2,     '1-4',                'an iteration that is kept keeps its \G' ],
    [ '\A(?:x|x\G)?xy|q+\Gq', 'xxy', 1, '0-3',            'retry a fixed-width arm through \G' ],
    [ '\A(?:x(?:(?=\G))??)?xy|q+\Gq', 'xxy', 1, '0-3',    'retry a fixed-width iteration through a lazy assertion' ],

    # A \G in the condition of (?(cond)yes|no) counts when the body of the
    # condition matched, also when that makes a negative condition false.
    # The q+\Gq branch makes the search start before pos().
    [ '\A(?(?=a\G)ab|z)|q+\Gq', 'ab', 1, '0-2',            'a positive condition that holds' ],
    [ '\A(?(?!a\G)z|ab)|q+\Gq', 'ab', 1, '0-2',            'a negative condition whose body matched' ],
    [ '(*clear_capture_mode:\A(?(?!a\G)z|ab)|q+\Gq)', 'ab', 1, '0-2',
                                                           'the same in clear capture mode' ],
    [ '(?(?!.\G)z|x)', 'xxx', 1,     '',                   'a match through that \G still ends after pos()' ],
    [ '\A(?(?!a\G(*ACCEPT)x)z|ab)|q+\Gq', 'ab', 1, '0-2',  'the same with a body ended by (*ACCEPT)' ],
    [ '\A(?(?!a(*ACCEPT)\G)z|ab)|q+\Gq', 'ab', 1, '',      'an (*ACCEPT) before the \G' ],
    [ '\A(?(?!a\Gx)ab|z)|q+\Gq', 'ab', 1, '',              'a negative condition whose body did not match' ],
    [ '\A(?!a\Gx)ab|q+\Gq', 'ab', 1,     '',               'a negative lookahead that is not a condition' ],
    [ '\A(?!(?(?!a\G)z|x))ab|q+\Gq', 'ab', 1, '',          'a negative condition inside such a lookahead' ],
    [ '\A(?!(?(?!a\G)z|ab)x)ab|q+\Gq', 'ab', 1, '',        'the same when its "no" branch matched' ],
    [ '\A(?:(?(?!a\G)z|ac)|ab)|q+\Gq', 'ab', 1, '',        'a "no" branch that is given back' ],
    [ '\A(?:(?(?!a\G)z|a)c|ab)|q+\Gq', 'ab', 1, '',        'the same when the text after it fails' ],

    # An attempt that begins before pos() is an attempt like any other, and
    # a verb would act in it. A (*COMMIT) or (*SKIP) is not allowed there, as
    # t/re/verbs_gpos.t tests.
    [ '\w(*COMMIT)|q+\Gq', 'aab', 1, 'refused',            '(*COMMIT) in an attempt before pos()' ],
    [ '\w(*SKIP)|q+\Gq', 'aab', 1,   'refused',            '(*SKIP) in an attempt before pos()' ],
    [ '\w(*PRUNE)|q+\Gq', 'aab', 1,  '1-2 2-3',            '(*PRUNE) in an attempt before pos()' ],

    # A verb directly before a \G acts after it.
    [ '(*COMMIT)\Gb', 'xaab', 3,     '3-4',                '(*COMMIT) before a leading \G' ],
    [ 'a(*COMMIT)\Gb', 'xaab', 3,    '2-4',                '(*COMMIT) between text and \G' ],

    # A match that begins before pos() and ends after it stands.
    [ 'a\Gb',        'aab',   2,     '1-3',                'text on both sides of \G' ],
    [ 'a\G|a',       'aaaa',  undef, '0-1 1-2 2-3 3-4',    'each match is reported once' ],
    [ 'x|cc\G',      'xxx',   1,     '1-2 2-3',            'a branch without \G starts at pos()' ],

    # The search backs up by the greatest distance to a \G on any path,
    # which can be in a later iteration than the first.
    [ '(?:a\Gb|b){2}', 'bab', 2,     '0-3',                '\G in the second iteration' ],
    [ 'b(?:a\G)?b',  'bab',   2,     '0-3',                '\G in an optional group' ],
    [ 'a\G+b',       'ab',    1,     '0-2',                'a repeated \G' ],
    [ 'a\G*b',       'ab',    1,     '0-2',                'a starred \G' ],
    [ 'a\G?b',       'ab',    1,     '0-2',                'an optional \G' ],
    [ 'a\G*?b',      'ab',    1,     '0-2',                'a lazy starred \G' ],
    [ '(?|\G..{0,2}|b){1,2}a', 'abaa', 2, '1-4',           '\G in the last iteration of a counted group' ],
    [ 'b(?=a\G)ab',  'bab',   2,     '0-3',                '\G in a lookahead after other text' ],
    [ 'b(?:x|a\G)b', 'bab',   2,     '0-3',                '\G in an alternative after other text' ],
    [ '(?:foo|bar\Gx|bar\Gy)z', 'baryz', 3, '0-5',         '\G in alternatives that share a prefix' ],
    [ '(a\G)?b(?1)b', 'bab',  2,     '0-3',                '\G in a group that is called later' ],
    [ '(?(DEFINE)(?<g>a\G))b(?&g)b', 'bab', 2, '0-3',      '\G in a definition' ],
    [ '(?:abc|b\Gd|cax)', 'cabd', 3, '2-4',               '\G in an alternative beside a longer one' ],
    [ '(?:abc|b\Gd|c(*COMMIT)x)', 'cabd', 3, 'refused',   'the same with a (*COMMIT) in another' ],

    # Without a limit on that distance it starts at the beginning.
    [ '(?:(?:a\G)?b)+', 'bab', 2,    '0-3',                '\G in a later iteration of a plus group' ],
    [ '\A(?:a\G|aa|a)*?c', 'aaaaaac', 3, '0-7',            '\G in a lazy starred group' ],
    [ '(.{2,}b+a|\G){1,2}a+', 'bbbaa', 4, '0-5',           '\G after an unbounded first iteration' ],
    [ '.*\Gc',       'abc',   2,     '0-3',                '\G after a leading .*' ],
    [ '(a\Gb|c(?1))', 'ccab', 3,     '0-4',                '\G in a group that calls itself' ],

    # A group that calls itself without taking any text first puts its \G no
    # further away. The search must not start before pos() then, as the call
    # recurses without end at the start of the string.
    [ '\A(?R)|\G\z', 'b',     1,     '1-1',                'recursion before \G in another alternative' ],
    [ '\G\z|\A(?R)', 'b',     1,     '1-1',                'recursion after it' ],
    [ '\A(?:x|(?R))?|\G\z', 'b', 1,  '1-1',                'recursion in an optional group' ],
    [ '(?:\b(?=\A(?R)))*|\G\z', 'b', 1, '1-1',             'recursion in a repeat that takes no text' ],
    [ '(?<g>\A(?&h)|x)|(?<h>\A(?&g)|y)|\G\z', 'b', 1, '1-1', 'two groups that call each other' ],
    [ '(?(DEFINE)(?<g>\G))\A(?R)|\G\z', 'b', 1, '1-1',     'recursion beside a definition' ],
    [ '(b)|\G\z|c+(?1)|\A(?R)', 'a', 1, '1-1',             'a call at any distance to a group without \G' ],

    # A \G that no match can pass, and recursion that reaches none, do not
    # make the search start early either.
    [ '(?(DEFINE)(?<g>aaa\G))\A(?R)|\G\z', 'b', 1, '1-1',  '\G in a definition that is not called' ],
    [ '(aaa\G){0}\A(?R)|\G\z', 'b', 1, '1-1',              '\G in a {0} group that is not called' ],
    [ 'x*y(?(DEFINE)(?<g>\G))|\G\z|\A(?R)', 'b', 1, '1-1', '\G in a definition after unbounded text' ],
    [ '(a(?1)?b)|\G\z|\A(?R)', 'c', 1, '1-1',              'recursion with text and without \G' ],

    # A call that text can come before puts the \G further away each time.
    [ '(a\Gb)|c+(?1)', 'ccab', 3,    '0-4',                'a call at any distance to a group with \G' ],
    [ '(?(DEFINE)(?<g>a\Gb|c(?&g)))(?&g)', 'ccab', 3, '0-4', 'a definition that calls itself' ],
    [ '(?:a(?R)?b|\Gc)+', 'aacbb', 2, '0-5',               'recursion with text on both sides' ],
    [ '(?(DEFINE)(?<h>\Gz|(?(<m>)(?!)|(?&g)))(?<g>x(?<m>)(?&g)|(?(<m>)(?&h)|(?!))))(?&h)',
                     'xxz',   2,     '0-3',                '\G in the caller of a group that calls itself' ],

    # A \G that every match passes at a fixed distance leaves one start.
    [ '\Ga',         'aaxa',  undef, '0-1 1-2',            'a leading \G' ],
    [ '\Ga',         'ba',    undef, '',                   'a leading \G is not tried later' ],
    [ '\Ga(?:b|c\G)', 'xab',  1,     '1-3',                'a leading \G and another in an alternative' ],
    [ 'a(?:b\Gc)+',  'abc',   2,     '0-3',                '\G in the first iteration of a plus group' ],

    # An early start that is rejected because it ends at pos() must not
    # stop the start at pos() from ending there. The super-linear cache
    # remembers positions where a loop failed.
    [ '(?:a+\G)*',   'aaa',   2,     '2-2 3-3',            'a starred group with a plus before \G' ],
    [ '(?:a{1,3}\G)*', 'aaa', 2,     '2-2 3-3',            'the same with a counted repeat' ],
    [ '(?:(?:a|aa|aaa)\G)*', 'aaa', 2, '2-2 3-3',          'the same with alternatives' ],
    [ '(b*\G?)*',    'bba',   1,     '0-2 2-2 3-3',        'the same with an optional \G' ],

    # Without \G nothing begins before pos().
    [ 'a|',          'a',     undef, '0-1 1-1',            'an empty match after a match' ],
    [ 'a??',         'a',     undef, '0-0 0-1 1-1',        'a lazy optional character' ],
    [ 'a\K',         'aaa',   undef, '1-1 2-2 3-3',        '\K at the end' ],
);

# A match without /g scans from the start of the string whatever pos()
# holds. \G still asserts pos(), but a start before it need not pass it.
my @plain_cases = (
    # pattern   subject  pos  span    name
    [ 'a|\Ga',  'aaa',   1,   '0-1',  'a branch without \G matches before pos()' ],
    [ '\G?',    'aaa',   1,   '0-0',  'an optional \G' ],
    [ '\Ga',    'aaa',   1,   '1-2',  'a leading \G still asserts pos()' ],
    [ 'a\G',    'aaa',   2,   '1-2',  'a match may end at pos()' ],
    [ 'a\G+',   'a',     1,   '0-1',  'a repeated \G after text' ],
    [ 'a\Gb?\G', 'a',    1,   '0-1',  'a second \G after optional text' ],
    [ '\G(?!a\G)', '', undef, '0-0', 'a leading \G and another in a negative lookahead' ],
    [ '\G(?:a\G|b)', 'b', undef, '0-1', 'a leading \G and another in an alternative' ],

    # A verb before the \G acts at the starts before pos().
    [ '(*COMMIT)\Gb', 'xaab', 3, '',     '(*COMMIT) before a leading \G' ],
    [ '(*COMMIT)\Gb', 'xaab', 0, '',     'the same with pos() at the start' ],
    [ '(*COMMIT)\Gx', 'xaab', 0, '0-1',  'the same where it matches' ],
    [ '(*COMMIT)\K\G', 'aa', 1, '',      '(*COMMIT) and \K before \G' ],
    [ 'a(*COMMIT)\Gb', 'xaab', 3, '2-4', '(*COMMIT) between text and \G acts after it' ],
    [ 'a(*COMMIT){1}\Gb', 'xaab', 3, '', 'one with a quantifier acts before it' ],
    [ '.{2}(*SKIP)\G', 'aba', 3, '1-3',  '(*SKIP) between text and \G acts after it' ],
    [ '.{2}(*SKIP){1}\G', 'aba', 3, '',  'one with a quantifier acts before it' ],
    [ '(*PRUNE)\Gb', 'xaab', 3, '3-4',   '(*PRUNE) leaves later starts alone' ],
    [ '\Gb(*COMMIT)', 'xaab', 3, '3-4',  '(*COMMIT) after \G does not act before it' ],
    [ '(?1)\Gb(?(DEFINE)((*COMMIT)))', 'xaab', 3, '', 'a call to a (*COMMIT) before \G' ],
);

sub run_cases {
    my ($compile, $compiler) = @_;

    for my $case (@plain_cases) {
        my ($pattern, $subject, $pos, $want, $name) = @$case;
        my $rx = $compile->($pattern);
        pos($subject) = $pos;
        my $got = $subject =~ $rx ? "$-[0]-$+[0]" : '';
        is($got, $want, "$compiler, no /g: $name: /$pattern/");
    }

    # s///g and split also start at the beginning of the string, and take
    # \G from pos() for their first match.
    for my $case ([ '(*COMMIT)\Gb', 'xaab', 'xaab' ], [ '(*PRUNE)\Gb', 'xaa[b]', 'xaa' ]) {
        my ($pattern, $replaced, $fields) = @$case;
        my $rx = $compile->($pattern);

        pos(my $subject = 'xaab') = 3;
        is(join('|', split $rx, $subject), $fields, "$compiler: split /$pattern/");

        pos($subject) = 3;
        $subject =~ s/$rx/[$&]/g;
        is($subject, $replaced, "$compiler: s/$pattern/[\$&]/g");
    }

    for my $case (@cases) {
        my ($pattern, $subject, $pos, $want, $name) = @$case;
        my $rx = $compile->($pattern);
        is(scalar_spans($rx, $subject, $pos), $want,
           "$compiler, scalar: $name: /$pattern/g");

        # List context reports the candidates a code block sees, so
        # check only that it finds the same number of matches.
        pos($subject) = $pos;
        my $count = () = eval { $subject =~ /$rx/g };
        if ($want eq 'refused') {
            is(refusal(), $want, "$compiler, list: $name: /$pattern/g");
            next;
        }
        my $groups = () = "" =~ /|$rx/;     # one value for each group
        $count /= $groups;
        my $expected = () = $want =~ /\d+-\d+/g;
        is($count, $expected, "$compiler, list: $name: /$pattern/g");
    }
}

{
    no re 'nurex';
    run_cases(sub { my $p = shift; qr/$p/ }, 'old compiler');
}

{
    use re 'nurex';
    run_cases(sub { my $p = shift; qr/$p/ }, 'Nu-regex');
}

done_testing();
