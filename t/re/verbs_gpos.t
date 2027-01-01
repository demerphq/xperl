#!./perl

# (*COMMIT) and (*SKIP) in a pattern with a \G. One directly before a \G
# acts as if it were written after it. When text can come before a \G, or a
# \G is in a lookbehind, m//g refuses a pattern where one of these verbs can
# be reached before a \G was passed.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;
no warnings 'regexp';     # a quantified \G is reported

my @cases = (
    # pattern, subject, pos(), then what m//, m//g and s///g match
    # and the fields split returns

    # No text can come before the \G. The search for a m//g match begins at
    # pos(), and a verb before the \G acts there.
    [ '\Gfoo(*COMMIT)bar', 'xfoobar', 1,         '1-7', '1-7', '1-7', 'x' ],
    [ '(*COMMIT)\Gb', 'xaab', 3,                 '',    '3-4', '',    'xaab' ],
    [ 'x(*COMMIT)y|\Gb', 'xaab', 3,              '',    '3-4', '',    'xaab' ],

    # The verb comes after the \G.
    [ 'a\Gb(*COMMIT)c', 'xaabc', 3,              '2-5', '2-5', '2-5', 'xa' ],
    [ '(?<=a\G)(*COMMIT)b', 'xaab', 3,           '3-4', '3-4', '3-4', 'xaa' ],
    [ 'a\G+(*COMMIT)b', 'xaab', 3,               '2-4', '2-4', '2-4', 'xa' ],
    [ '(?:a\G|a\Gb)(*COMMIT)b', 'xaab', 3,       '2-4', '2-4', '2-4', 'xa' ],
    [ 'a(?=\G)(*COMMIT)b', 'xaab', 3,            '2-4', '2-4', '2-4', 'xa' ],
    [ 'a\G(?1)b(?(DEFINE)((*COMMIT)))', 'xaab', 3,
                                                 '2-4', '2-4', '2-4', 'xa' ],

    # Other verbs can be anywhere.
    [ 'a(*PRUNE)\Gb', 'xaab', 3,                 '2-4', '2-4', '2-4', 'xa' ],
    [ 'a\Gb|x(*PRUNE)y', 'xaab', 3,              '2-4', '2-4', '2-4', 'xa' ],

    # An attempt that begins before pos() passes the \G in the lookahead and
    # then a (*COMMIT), which ends the search, although every match has to
    # begin at the distance of the \G after the lookahead.
    [ '(?=\G|.(*COMMIT)\Ga)\G', 'bbba', 2,       '',    '',    '',    'bbba' ],
    [ '(?=\G|.\G(*COMMIT)a)\G', 'bbba', 2,       '',    '',    '',    'bbba' ],
    [ '(?=b\Gb|bb\G(*COMMIT)c)b\Gb', 'bbba', 2,  '',    '',    '',    'bbba' ],
    [ '(?=\G|.\G(*SKIP)a)\G', 'bbba', 2,         '2-2', '2-2', '2-2', 'bb|ba' ],

    # The verb is directly before the \G.
    [ 'a(*COMMIT)\Gb', 'xaab', 3,                '2-4', '2-4', '2-4', 'xa' ],
    [ 'a?(*COMMIT)\Gb', 'xaab', 3,               '2-4', '2-4', '2-4', 'xa' ],
    [ 'a(*COMMIT)\Gb|c', 'xxac', 1,              '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(*SKIP)\Gb|c', 'xxac', 1,                '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(*COMMIT)(*SKIP:n)\Gb|c', 'xxac', 1,     '3-4', '3-4', '3-4', 'xxa' ],
    [ '(?x) a (*COMMIT) # comment' . "\n" . '\G b|c', 'xxac', 1,
                                                 '3-4', '3-4', '3-4', 'xxa' ],

    # A non-capturing group with one alternative and no quantifier is what
    # is in it. An interpolated qr// is such a group.
    [ 'a(*COMMIT)(?:\Gb)|c', 'xxac', 1,          '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(*COMMIT)(?:\G)b|c', 'xxac', 1,          '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(?:(*COMMIT))\Gb|c', 'xxac', 1,          '3-4', '3-4', '3-4', 'xxa' ],
    [ '(?:a(*COMMIT))\Gb|c', 'xxac', 1,          '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(*SKIP)(?^:\Gb)|c', 'xxac', 1,           '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(*COMMIT)(?i:\GB)|c', 'xxac', 1,         '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(*COMMIT)(?|\Gb)|c', 'xxac', 1,          '3-4', '3-4', '3-4', 'xxa' ],
    [ '(?:a(*COMMIT))(?:(*SKIP)(?:(?:\G)b))|c', 'xxac', 1,
                                                 '3-4', '3-4', '3-4', 'xxa' ],
    [ '(?:a(*COMMIT))\Gb', 'xaab', 3,            '2-4', '2-4', '2-4', 'xa' ],
    [ '(?:(?:a|x)(?:(*COMMIT)))(?:\G)(?:b)', 'xaab', 3,
                                                 '2-4', '2-4', '2-4', 'xa' ],
    [ '(?:a\G)(?:(*COMMIT)b)', 'xaab', 3,        '2-4', '2-4', '2-4', 'xa' ],
    [ 'a(?:\G(*COMMIT))+b', 'xaab', 3,           '2-4', '2-4', '2-4', 'xa' ],

    # An empty group of that kind is nothing.
    [ 'a(*COMMIT)(?:)\Gb', 'xaab', 3,            '2-4', '2-4', '2-4', 'xa' ],
    [ 'a(*COMMIT)(?:)\Gb|c', 'xxac', 1,          '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(*COMMIT)(?:)\Gb|z(*COMMIT)\Gy|c', 'xxac', 1,
                                                 '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(?:(*COMMIT))(?:(?:)\G)b', 'xaab', 3,    '2-4', '2-4', '2-4', 'xa' ],
    [ 'a(?:)(*COMMIT)(?:(?:))(*SKIP)(?^i:)(?:(?:)(?:)\Gb)|c', 'xxac', 1,
                                                 '3-4', '3-4', '3-4', 'xxa' ],
    [ '(?:a(?:)(*COMMIT)(?:))(?:(?:(?:)\G)(?:))(?:)b|c', 'xxac', 1,
                                                 '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a(*COMMIT)(?|)\Gb|c', 'xxac', 1,          '3-4', '3-4', '3-4', 'xxa' ],
    [ 'a\G(?:)(*COMMIT)b', 'xaab', 3,            '2-4', '2-4', '2-4', 'xa' ],

    # Something is between the two, or one of them has a quantifier.
    [ 'a(*COMMIT)b\Gc', 'xabc', 3,               '1-4', undef, '1-4', 'x' ],
    [ 'a(*COMMIT)(*PRUNE)\Gb', 'xaab', 3,        '2-4', undef, '2-4', 'xa' ],
    [ 'a(*COMMIT){1}\Gb', 'xaab', 3,             '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)\G{1}b', 'xaab', 3,             '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)(?:){1}\Gb', 'xaab', 3,         '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)()\Gb', 'xaab', 3,              '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)(?>)\Gb', 'xaab', 3,            '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)(?=)\Gb', 'xaab', 3,            '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)(?:|)\Gb', 'xaab', 3,           '',    undef, '',    'xaab' ],

    # The two are not in the same sequence.
    [ 'a(*COMMIT)(\G)b', 'xaab', 3,              '',    undef, '',    'xaab' ],
    [ 'a((*COMMIT))\Gb', 'xaab', 3,              '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)(?>\G)b', 'xaab', 3,            '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)(?:\G|y)b', 'xaab', 3,          '',    undef, '',    'xaab' ],
    [ 'a(?:(*COMMIT)|y)\Gb', 'xaab', 3,          '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)(?:\G){1}b', 'xaab', 3,         '',    undef, '',    'xaab' ],
    [ 'a(?:(*COMMIT)){1}\Gb', 'xaab', 3,         '',    undef, '',    'xaab' ],
    [ 'a(*COMMIT)(?:(?:\G){1}b)', 'xaab', 3,     '',    undef, '',    'xaab' ],

    # The verb is in a branch without a \G.
    [ 'x(*COMMIT)y|a\Gb', 'xaab', 3,             '',    undef, '',    'xaab' ],
    [ 'a\Gb|x(*COMMIT)y', 'xaab', 3,             '',    undef, '',    'xaab' ],

    # The \G before the verb can be left out.
    [ '(?:a\G)*(*SKIP)b', 'xaab', 3,             '2-4', undef, '2-4', 'xa' ],
    [ '(?>ba(*ACCEPT)\G)(*COMMIT)b|a\Gc', 'baac', 3,
                                                 '',    undef, '',    'baac' ],

    # The \G before the verb is in a condition, which does not count.
    [ '(?(?=a\G)a|x)(*COMMIT)b', 'xaab', 3,      '',    undef, '',    'xaab' ],

    # A \G in a lookbehind or a negative lookaround does not count for a
    # verb in the same one.
    [ '(?<=a?\G(*COMMIT))x', 'ax', 1,            '',    undef, '',    'ax' ],
    [ '(?<=a?(*COMMIT)\G)x', 'ax', 1,            '',    undef, '',    'ax' ],
    [ '(?<=\G(*COMMIT)a)b', 'xaab', 2,           '3-4', undef, '3-4', 'xaa' ],
    [ 'aa(*:m)(?!\G(*SKIP:m)b)|a\Gx', 'aax', 2,  '',    undef, '',    'aax' ],

    # A \G in a group that is called does not count, and a verb in one
    # counts at the call.
    [ 'a(?1)(*COMMIT)b(?(DEFINE)(\G))', 'xaab', 3,
                                                 '2-4', undef, '2-4', 'xa' ],
    [ 'a(?1)b\G(?(DEFINE)((*COMMIT)))', 'xaab', 4,
                                                 '',    undef, '',    'xaab' ],
    [ 'a(?1)\Gb(?(DEFINE)((?2))((*COMMIT)))', 'xaab', 3,
                                                 '',    undef, '',    'xaab' ],
);

sub message {
    my ($pattern) = @_;
    return qr{^\Q(*COMMIT), (*SKIP) or (??{...}) before \G in regex m/$pattern/ at \E};
}

sub run_cases {
    my ($compile, $compiler) = @_;

    for my $case (@cases) {
        my ($pattern, $string, $pos, $match, $global, $replace, $fields)
            = @$case;
        my $rx = $compile->($pattern);
        my $subject = $string;

        pos($subject) = $pos;
        my $got = $subject =~ $rx ? "$-[0]-$+[0]" : '';
        is($got, $match, "$compiler: m/$pattern/");

        # The same qr// object can be used with and without /g.
        pos($subject) = $pos;
        $got = eval { $subject =~ /$rx/g ? "$-[0]-$+[0]" : '' };
        is($got, $global, "$compiler: m/$pattern/g");

        pos($subject) = $pos;
        my $count = eval { my $n = () = $subject =~ /(?:$rx)/g; $n };
        my $error = $@;

        if (defined $global) {
            is(!!$count, !!length $global, "$compiler: m/$pattern/g in a list");
        }
        else {
            is($count, undef, "$compiler: m/$pattern/g in a list");
            is(pos($subject), $pos, "$compiler: pos() is unchanged");

            eval { my $found = $subject =~ /$rx/g };
            like($@, message($pattern), "$compiler: the message");
        }

        my @replaced;
        pos($subject) = $pos;
        $subject =~ s/$rx/push @replaced, "$-[0]-$+[0]"; ''/ge;
        is("@replaced", $replace, "$compiler: s/$pattern//g");

        pos($subject = $string) = $pos;
        is(join('|', split $rx, $subject), $fields,
           "$compiler: split /$pattern/");
    }
}

{
    no re 'iirex';
    run_cases(sub { my $p = shift; qr/$p/ }, 'old compiler');
}

{
    use re 'iirex';
    run_cases(sub { my $p = shift; qr/$p/ }, 'iirex');
}

# The pattern is written out, and is compiled with the program.
{
    my $string = 'xabc';
    pos($string) = 3;
    ok($string =~ /a(*COMMIT)b\Gc/, 'a constant pattern without /g');

    pos($string) = 3;
    eval { my $found = $string =~ /a(*COMMIT)b\Gc/g };
    like($@, message('a(*COMMIT)b\Gc'), 'a constant pattern with /g');
}

# The \G is in a qr// that is interpolated after the verb, or the verb is in
# one before the \G.
sub run_interpolated {
    my ($compiler, %matches) = @_;
    for my $name (sort keys %matches) {
        pos(my $string = 'xxac') = 1;
        my $found = eval { $matches{$name}->() for $string; pos $string };
        is($found // $@, 4, "$compiler: $name");
    }
}

{
    no re 'iirex';
    my $gpos = qr/\Gb/;
    my $verb = qr/a(*COMMIT)/i;
    my $empty = '(?^:)';
    run_interpolated('old compiler',
        'an empty group between them'  => sub { /a(*COMMIT)$empty\Gb|c/g },
        'qr// with a \G after a verb'  => sub { /a(*COMMIT)$gpos|c/g },
        'qr// with a verb before a \G' => sub { /$verb\Gb|c/g },
        'both in a qr//'               => sub { /$verb$gpos|c/g });
}

{
    use re 'iirex';
    my $gpos = qr/\Gb/;
    my $verb = qr/a(*COMMIT)/i;
    my $empty = '(?^:)';
    run_interpolated('iirex',
        'an empty group between them'  => sub { /a(*COMMIT)$empty\Gb|c/g },
        'qr// with a \G after a verb'  => sub { /a(*COMMIT)$gpos|c/g },
        'qr// with a verb before a \G' => sub { /$verb\Gb|c/g },
        'both in a qr//'               => sub { /$verb$gpos|c/g });
}

# Moving the verb can take another parse, which must keep the code blocks.
{
    my ($outer, $inner) = (0, 0);
    my $rx = qr/b(?{ $inner++ })/;
    my $string = 'xaab';
    pos($string) = 3;
    ok($string =~ /a(*COMMIT)\G$rx(?{ $outer++ })/g, 'code after the verb');
    is("$outer $inner", '1 1', 'each code block ran once');
}

# The pattern that (??{ ... }) returns can have such a verb, so it counts as
# one that stays where it is. The rule goes by what is written, so it makes
# no difference what the code returns.
{
    use re 'eval';
    for my $test (
        # pattern                                 string, pos, m//g
        [ '\G(%s{ "a" })b',                       'xab',  1, '1-3' ],
        [ 'a\G(%s{ "b" })',                       'xab',  2, '1-3' ],
        [ '(?:a\G|b\G)(%s{ "b" })',               'xab',  2, '1-3' ],
        [ '\Ga|(%s{ "b" })',                      'xab',  2, '2-3' ],
        [ 'a(%s{ "b" })',                         'xab',  0, '1-3' ],
        [ 'a(?=\G(%s{ "b" }))b',                  'xab',  2, '1-3' ],
        [ 'a(?1)\Gb(?(DEFINE)(x?)((%s{ "" })))',  'xab',  2, '1-3' ],
        [ '(%s{ "a" })\Gb',                       'xab',  2, undef ],
        [ 'a(%s{ "" })\Gb',                       'xab',  2, undef ],
        [ 'a(?:(%s{ "" }))\Gb',                   'xab',  2, undef ],
        [ 'a(?=(%s{ "" }))\Gb',                   'xab',  2, undef ],
        [ 'a\Gb|(%s{ "b" })',                     'xab',  2, undef ],
        [ '(?:a\G)?(%s{ "b" })',                  'xab',  2, undef ],
        [ 'a(?1)\Gb(?(DEFINE)((%s{ "" })))',      'xab',  2, undef ],
        [ 'a(?1)\Gb(?(DEFINE)((?2))((%s{ "" })))', 'xab', 2, undef ],
    ) {
        my ($template, $string, $pos, $want) = @$test;
        for my $opener ('??', '**') {
            my $pattern = sprintf $template, $opener;

            pos($string) = $pos;
            my $got = eval { $string =~ /$pattern/g ? "$-[0]-$+[0]" : '' };
            if (defined $want) {
                is($got, $want, "m/$pattern/g");
                next;
            }
            is($got, undef, "m/$pattern/g dies");
            like($@, message($pattern), '... and says why');

            pos($string) = $pos;
            ok(eval { my $found = $string =~ /$pattern/; 1 },
               "m/$pattern/ does not die");
            ok(eval { (my $copy = $string) =~ s/$pattern//g; 1 },
               "s/$pattern//g does not die");
        }
    }
}

# A \G in the sequence of a group that is called counts for what comes after
# it in that group.
{
    use re 'eval';
    for my $test (
        # pattern                                    string, pos, m//g

        # Every way to the verb passes the \G.
        [ 'a(?1)(?(DEFINE)(\Gb(*COMMIT)c))',         'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)(\Gb(*SKIP)c))',           'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)(\Gb(??{ "c" })))',        'xaabc', 3, '2-5' ],
        [ '(?1)(?(DEFINE)(a\Gb(*COMMIT)c))',         'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)(\Gb(*COMMIT)x))|abc',     'xaabc', 3, '' ],
        [ 'a(?1)(?(DEFINE)((?:x|y)?\Gb(*COMMIT)c))', 'xaabc', 3, '2-5' ],

        # The \G is in a group with one alternative.
        [ 'a(?1)(?(DEFINE)((?:\G)b(*COMMIT)c))',     'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)((\G)b(*COMMIT)c))',       'xaabc', 3, '2-5' ],

        # The verb is directly before the \G and acts after it.
        [ 'a(?1)(?(DEFINE)((*COMMIT)\Gbc))',         'xaabc', 3, '2-5' ],

        # Further calls, a second call, and recursion.
        [ 'a(?1)(?(DEFINE)((?2)c)(\Gb(*COMMIT)))',   'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)(\G(?2)c)(b(*COMMIT)))',   'xaabc', 3, '2-5' ],
        [ 'a(?1)(?1)?(?(DEFINE)(\Gb(*COMMIT)c))',    'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)(\Gb(*COMMIT)(?:(?1)|c)))', 'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)((?:y(?1))?\Gb(*COMMIT)c))', 'xaabc', 3, '2-5' ],

        # An (*ACCEPT) ends the call, so nothing after it is reached.
        [ 'a(?1)(?(DEFINE)((?:x(*ACCEPT)|)\Gb(*COMMIT)c))',
                                                     'xaabc', 3, '2-5' ],

        # The verb can be reached without the \G.
        [ 'a(?1)(?(DEFINE)(b(*COMMIT)c\G))',         'xaabc', 5, undef ],
        [ 'a(?1)(?(DEFINE)((?:\G|y)b(*COMMIT)c))',   'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)(\Gb|y(*COMMIT)))',        'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)(\G?b(*COMMIT)c))',        'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)((?:\G)*b(*COMMIT)c))',    'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)((?(?=\G)|)b(*COMMIT)c))', 'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)((?2)b(*COMMIT)c)(\G))',   'xaabc', 3, undef ],

        # A \G does not count for a verb in the same lookbehind or negative
        # lookaround, also when a call there leads to both.
        [ '(?<=a?(?1))b(?(DEFINE)(\G(*COMMIT)))',    'xaabc', 3, undef ],
        [ 'a(?!(?1))b(?(DEFINE)(\G(*SKIP)x))',       'xaabc', 3, undef ],
        [ 'a(?<!(?1))b(?(DEFINE)(\G(*SKIP)x))',      'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)((?!(?2))\Gb)(\G(*SKIP)x))',
                                                     'xaabc', 3, undef ],
        [ 'a(?!(?1))(?2)(?(DEFINE)((?2))(\G(*SKIP)x))',
                                                     'xaabc', 3, undef ],
    ) {
        my ($pattern, $string, $pos, $want) = @$test;
        pos($string) = $pos;
        my $got = eval { $string =~ /$pattern/g ? "$-[0]-$+[0]" : '' };
        is($got, $want, "m/$pattern/g");
        like($@, message($pattern), '... and says why') if !defined $want;
    }
}

# iiRex sees any \G that every way to the verb passes in the called group.
# The old compiler sees only one that is in the sequence of the group.
{
    use re 'iirex';
    for my $test (
        # pattern                                    string, pos, m//g

        # Each alternative passes one.
        [ 'a(?1)(?(DEFINE)((?:\G|y\G)b(*COMMIT)c))', 'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)(\Gb(*COMMIT)c|\Gx(*SKIP)y))',
                                                     'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)((?(?=b)\G|\G)b(*COMMIT)c))',
                                                     'xaabc', 3, '2-5' ],

        # The \G or its group has a quantifier, or the group is another kind.
        [ 'a(?1)(?(DEFINE)(\G+b(*COMMIT)c))',        'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)((?:\Gb){1}(*COMMIT)c))',  'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)((?>\Gb)(*COMMIT)c))',     'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)((?=\G)b(*COMMIT)c))',     'xaabc', 3, '2-5' ],
        [ 'a(?1)(?(DEFINE)((?<=a\G)b(*COMMIT)c))',   'xaabc', 3, '2-5' ],

        # The verb is in the same alternative as the \G.
        [ 'a(?1)(?(DEFINE)((?:\Gb(*COMMIT)|x)c))',   'xaabc', 3, '2-5' ],

        # The verb is reached through a further call.
        [ 'a(?1)(?(DEFINE)((?>\G)(?2)c)(b(*COMMIT)))',
                                                     'xaabc', 3, '2-5' ],

        # Some way to the verb passes none.
        [ 'a(?1)(?(DEFINE)((?:\G|y)b(*COMMIT)c))',   'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)((?(?=b)\G)b(*COMMIT)c))', 'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)((?:\Gb){0,1}(*COMMIT)c))', 'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)((?!\G)b(*COMMIT)c))',     'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)((?>b(*ACCEPT)\G)(*COMMIT)c))',
                                                     'xaabc', 3, undef ],
        [ 'a(?1)(?(DEFINE)((?:\G|(?2))c)(b(*COMMIT)))',
                                                     'xaabc', 3, undef ],
        [ 'a(?!(?1))b(?(DEFINE)((?>\G)(*SKIP)x))',   'xaabc', 3, undef ],
    ) {
        my ($pattern, $string, $pos, $want) = @$test;
        pos($string) = $pos;
        my $got = eval { $string =~ /$pattern/g ? "$-[0]-$+[0]" : '' };
        is($got, $want, "iirex: m/$pattern/g");
        like($@, message($pattern), '... and says why') if !defined $want;
    }
}

{
    use re 'iirex';
    no warnings 'regexp';
    local $::TODO = 'the search bound counts ACCEPT in an impossible repeat';

    for my $modifier ('', '?') {
        my $subject = 'xxxz';
        my @attempts;
        pos($subject) = 3;
        $subject =~ /(?{ push @attempts, pos() })
                     (?:(?<=(?=abc\G)(?:(?: (*ACCEPT) ){2,1}$modifier|x)zzz)|a\Gb)/gx;
        is("@attempts", '2 3 4', "impossible repeat {2,1}$modifier cannot shorten lookbehind");
    }

    my $subject = 'xxab';
    pos($subject) = 3;
    my $match = eval {
        $subject =~ /(?:(?=x)(?R)|(?<=(?=abc\G)(?:(?: (*ACCEPT) ){2,1}|x)zzz)|a\Gb)/gx
            ? $& : '';
    };
    is($match, 'ab', 'an impossible repeat cannot move the search back into recursion');
}

# The refusal does not depend on the subject. One that is too short for any
# match is refused as well.
{
    use re 'eval';
    for my $test (
        # pattern                       string
        [ 'xy(?:(??{ "a" })\Gb)?',      'x' ],
        [ 'x(?:(??{ "a" })\G)?',        '' ],
        [ 'x(?:(**{ "a" })\G)?',        '' ],
        [ 'x(?1)?(?:a\G)?((??{ "a" }))', '' ],
    ) {
        my ($pattern, $string) = @$test;
        is(eval { $string =~ /$pattern/ || 0 }, 0, "m/$pattern/ on '$string'");
        ok(!defined eval { $string =~ /$pattern/g || 0 }, "m/$pattern/g on '$string'");
        like($@, message($pattern), '... and says why');
    }
}

# The message shows a pattern in UTF-8.
{
    my $string = "a\x{100}b";
    pos($string) = 2;
    eval { my $found = $string =~ /a(*SKIP)\x{100}\Gb|\N{U+101}/g };
    like($@, qr/^\Q(*COMMIT), (*SKIP) or (??{...}) before \G in regex\E/,
         'a pattern with a character above 0xFF');
}

done_testing();
