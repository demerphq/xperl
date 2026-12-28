#!./perl

# If X fails, or matches but leads nowhere, a second X in the same choice
# does the same again. So (?:X|X) can be (?:X), and Nu-regex drops the later
# copy. It must not do so where the second try can be seen. A (?{ }) or
# (??{ }) anywhere in the pattern can count it, and a verb, a code block or
# a capture inside X does more than match text. See
# S_nurex_drop_duplicates() in regcomp_nurex_rewrite.c.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;

# Run a script under one compiler and return its lines.
sub lines_of {
    my ($nurex, $script) = @_;

    my $file = tempfile();
    open my $out, '>', $file or die "Can't write $file: $!";
    print $out $script;
    close $out or die "Can't close $file: $!";

    local $ENV{PERL_NUREX} = $nurex;
    return split /^/, runperl(progfile => $file, stderr => 1);
}

# The instructions of each pattern as Nu-regex compiles it, with their
# arguments. A pattern is Perl source, so it can hold its own pragma.
sub programs {
    my @source = @_;

    # The literals compile before the program runs, so the marks have to.
    my $script = "use re qw(Debug DUMP);\n";
    $script .= "BEGIN { print STDERR qq{\\nPATTERN $_\\n} } { my \$n; $source[$_] }\n"
        for 0 .. $#source;

    my @programs;
    for (lines_of(1, $script)) {
        if (/^PATTERN/) {
            push @programs, '';
        }
        elsif (/^\s*\d+:/) {
            $programs[-1] .= $_;
        }
    }
    return @programs;
}

# Each pair is a pattern and one with the same program.
sub same_program {
    my ($what, @pairs) = @_;
    my @got = programs(map { @$_ } @pairs);
    {
        local our $TODO;
        is(scalar @got, 2 * @pairs, "$what: a program for each pattern");
    }
    for my $pair (@pairs) {
        my ($got, $want) = splice @got, 0, 2;
        is($got, $want, "$what: $pair->[0] is $pair->[1]" =~ s/\n/\\n/gr);
    }
}

# The second of each pair has one arm less. The first must keep it.
sub other_program {
    my ($what, @pairs) = @_;
    my @got = programs(map { @$_ } @pairs);
    {
        local our $TODO;
        is(scalar @got, 2 * @pairs, "$what: a program for each pattern");
    }
    for my $pair (@pairs) {
        my ($got, $want) = splice @got, 0, 2;
        isnt($got, $want, "$what: $pair->[0] is not $pair->[1]");
    }
}

our $TODO;

{
    local $TODO = 'duplicate arms are kept';

    same_program('one arm is left',
        ['qr/(?:ab|ab)x/',           'qr/(?:ab)x/'],
        ['qr/ab|ab/',                'qr/ab/'],
        ['qr/(?:a|a)x/',             'qr/(?:a)x/'],
        ['qr/(?:\d\d|\d\d)x/',       'qr/(?:\d\d)x/'],
        ['qr/(?:[ab]c+|[ab]c+)x/',   'qr/(?:[ab]c+)x/'],
        ['qr/(?:ab|ab|ab|ab)x/',     'qr/(?:ab)x/'],
        ['qr/(?:ab|ab)+x/',          'qr/(?:ab)+x/'],
        ['qr/(?:ab|ab){2,3}?x/',     'qr/(?:ab){2,3}?x/'],
    );

    # The group still does what it did for its two arms.
    same_program('the kind of group stays',
        ['qr/(ab|ab)x/',             'qr/(ab)x/'],
        ['qr/(ab|ab)+x/',            'qr/(ab)+x/'],
        ['qr/(?<n>ab|ab)x/',         'qr/(?<n>ab)x/'],
        ['qr/(?>a+|a+)x/',           'qr/(?>a+)x/'],
        ['qr/(?=ab|ab)a/',           'qr/(?=ab)a/'],
        ['qr/(?!ab|ab)a/',           'qr/(?!ab)a/'],
        ['qr/a(?<=ab|ab)x/',         'qr/a(?<=ab)x/'],
        ['qr/(?|ab|ab)x/',           'qr/(?|ab)x/'],
        ['qr/(?|(a)|b|b)x/',         'qr/(?|(a)|b)x/'],
        ['qr/(*sr:ab|ab)x/',         'qr/(*sr:ab)x/'],
    );

    same_program('the first copy stays where it is',
        ['qr/(?:ab|c+|ab)x/',        'qr/(?:ab|c+)x/'],
        ['qr/(?:c+|ab|ab)x/',        'qr/(?:c+|ab)x/'],
        ['qr/(?:ab|c+|ab|c+|ab)x/',  'qr/(?:ab|c+)x/'],
        ['qr/(?:a|b+|a)x/',          'qr/(?:a|b+)x/'],
        ['qr/(?:(a)|b+|b+)x/',       'qr/(?:(a)|b+)x/'],
        ['qr/(?:a(*PRUNE)|b+|b+)x/', 'qr/(?:a(*PRUNE)|b+)x/'],
    );

    # The arms of an inner group go first, which can make two arms of the
    # group around it alike.
    same_program('nested groups',
        ['qr/((?:a|a)|(?:a|a))x/',        'qr/((?:a))x/'],
        ['qr/(?:(?:ab|ab)c|(?:ab)c)x/',   'qr/(?:(?:ab)c)x/'],
        ['qr/(?:(?:ab)|ab)x/',            'qr/(?:(?:ab))x/'],
        ['qr/(?:ab|(?:(?:ab|ab)))x/',     'qr/(?:ab)x/'],
        ['qr/(?:(?=a|a)\w|(?=a)\w)x/',    'qr/(?:(?=a)\w)x/'],
    );

    # Only what an arm does counts, not how it is laid out.
    same_program('the same contents',
        ['qr/(a)(?:\1b|\1b)x/',           'qr/(a)(?:\1b)x/'],
        ['qr/(?<n>a)(?:\k<n>|\k<n>)x/',   'qr/(?<n>a)(?:\k<n>)x/'],
        ['qr/(a)(?:(?1)b|(?1)b)x/',       'qr/(a)(?:(?1)b)x/'],
        ['qr/(a)(?:(?(1)b|c)|(?(1)b|c))x/', 'qr/(a)(?:(?(1)b|c))x/'],
        ['qr/(?:\bab$|\bab$)x/m',         'qr/(?:\bab$)x/m'],
        ['qr/(?:\R\X|\R\X)x/',            'qr/(?:\R\X)x/'],
        ['qr/(?:[^ab]c|[^ba]c)x/',        'qr/(?:[^ab]c)x/'],
        ['qr/(?:ab|ab)x/i',               'qr/(?:ab)x/i'],
        ['qr/(?:.b|.b)x/s',               'qr/(?:.b)x/s'],
        ['qr/(?: ab | a b )x/x',          'qr/(?:ab)x/x'],
        ["qr/(?: ab # one\n | ab # two\n )x/x", 'qr/(?:ab)x/x'],
        ['qr/(?:(?i:ab)|(?i:ab))x/',      'qr/(?:(?i:ab))x/'],
        ['qr/(?:\p{Lu}b|\p{Lu}b)x/',      'qr/(?:\p{Lu}b)x/'],
        ['qr/(?:\N{U+100}b|\N{U+100}b)x/', 'qr/(?:\N{U+100}b)x/'],
        ['use locale; qr/(?:\wb|\wb)x/',  'use locale; qr/(?:\wb)x/'],
    );

    # An optimistic block leaves open how often it runs.
    same_program('an optimistic block outside the arms',
        ['qr/(?:ab|ab)(*{ $n++ })x/',     'qr/(?:ab)(*{ $n++ })x/'],
        ['qr/(*{ $n++ })(?:ab|ab)x/',     'qr/(*{ $n++ })(?:ab)x/'],
        ['qr/(?:ab|ab)(**{ $n++ })x/',    'qr/(?:ab)(**{ $n++ })x/'],
        ['qr/(?:ab|ab)(?(*{ $n++ })x|y)/', 'qr/(?:ab)(?(*{ $n++ })x|y)/'],
    );

    # A verb outside the arms sees the same failure once or twice.
    same_program('a verb outside the arms',
        ['qr/(?:ab|ab)(*PRUNE)x/',        'qr/(?:ab)(*PRUNE)x/'],
        ['qr/(*MARK:m)(?:ab|ab)(*SKIP:m)x/', 'qr/(*MARK:m)(?:ab)(*SKIP:m)x/'],
        ['qr/(?:(?:ab|ab)(*THEN)x|a)/',   'qr/(?:(?:ab)(*THEN)x|a)/'],
    );
}

other_program('arms that differ',
    ['qr/(?:ab|(?i:ab))x/',          'qr/(?:ab)x/'],
    ['qr/(?:.b|(?s:.b))x/',          'qr/(?:.b)x/'],
    ['qr/(?:\wb|(?a:\wb))x/u',       'qr/(?:\wb)x/u'],
    ['qr/(?:^b|(?m:^b))x/',          'qr/(?:^b)x/'],
    ['qr/(?:a b|(?x:a b))x/',        'qr/(?:a b)x/'],
    ['qr/(?:a+b|a+?b)x/',            'qr/(?:a+b)x/'],
    ['qr/(?:a+b|a++b)x/',            'qr/(?:a+b)x/'],
    ['qr/(?:a{2}b|a{3}b)x/',         'qr/(?:a{2}b)x/'],
    ['qr/(?:(?=a)\w|(?!a)\w)x/',     'qr/(?:(?=a)\w)x/'],
    ['qr/(?:(?>a+)b|(?:a+)b)x/',     'qr/(?:(?>a+)b)x/'],
    ['qr/(a)(b)(?:\1c|\2c)x/',       'qr/(a)(b)(?:\1c)x/'],
    ['qr/(a)(b)(?:(?1)c|(?2)c)x/',   'qr/(a)(b)(?:(?1)c)x/'],
    ['qr/(?:[ab]c|[^ab]c)x/',        'qr/(?:[ab]c)x/'],
    ['qr/(?:\bab|\Bab)x/',           'qr/(?:\bab)x/'],
);

# Each arm of a condition has its own meaning, even if they look alike.
other_program('a condition',
    ['qr/(a)?(?(1)b+|b+)x/',         'qr/(a)?(?(1)b+)x/'],
);

other_program('a capture in the arms',
    ['qr/(?:(a)|(a))x/',             'qr/(?:(a))x/'],
    ['qr/(?|(a)|(a))x/',             'qr/(?|(a))x/'],
    ['qr/(?:(?<n>a)|(?<n>a))x/',     'qr/(?:(?<n>a))x/'],
    ['qr/(?:a(?:(b))|a(?:(b)))x/',   'qr/(?:a(?:(b)))x/'],
);

other_program('a verb in the arms',
    map { ["qr/(?:a$_|a$_)x/", "qr/(?:a$_)x/"] }
        '(*PRUNE)', '(*PRUNE:n)', '(*SKIP)', '(*SKIP:n)', '(*COMMIT)', '(*COMMIT:n)',
        '(*THEN)', '(*THEN:n)', '(*F)', '(*FAIL:n)', '(*MARK:n)', '(*:n)', '(*ACCEPT)',
        '(*ACCEPT:n)', '(?:b(*THEN)|c)',
);

other_program('a code block in the arms',
    map { ["qr/(?:a$_|a$_)x/", "qr/(?:a$_)x/"] }
        '(?{ $n++ })', '(??{ $n++ })', '(*{ $n++ })', '(**{ $n++ })', '(?(?{ $n })b|c)',
        '(?(*{ $n })b|c)', '(?:b(*{ $n++ }))+',
);

other_program('a block that must run as written, anywhere in the pattern',
    ['qr/(?:ab|ab)(?{ $n++ })x/',         'qr/(?:ab)(?{ $n++ })x/'],
    ['qr/(?{ $n++ })(?:ab|ab)x/',         'qr/(?{ $n++ })(?:ab)x/'],
    ['qr/(?:(?{ $n++ })a|b)(?:ab|ab)x/',  'qr/(?:(?{ $n++ })a|b)(?:ab)x/'],
    ['qr/(?:(?{ $n++ })(?:ab|ab))+x/',    'qr/(?:(?{ $n++ })(?:ab))+x/'],
    ['qr/(?1)x((?{ $n++ }))?(?:ab|ab)/',  'qr/(?1)x((?{ $n++ }))?(?:ab)/'],
    ['qr/(?:ab|ab)(??{ $n++ })x/',        'qr/(?:ab)(??{ $n++ })x/'],
    ['qr/(?:ab|ab)(?(?{ $n++ })x|y)/',    'qr/(?:ab)(?(?{ $n++ })x|y)/'],
    ['qr/(?:ab|ab)(*{ $n })(?{ $n++ })/', 'qr/(?:ab)(*{ $n })(?{ $n++ })/'],
);

# Two empty arms are duplicates like any others.
same_program('empty arms',
    ['qr/(?:x||)y/',                 'qr/(?:x|)y/'],
    ['qr/(?:|x|)y/',                 'qr/(?:|x)y/'],
    ['qr/a(?:|)y/',                  'qr/ay/'],
    ['qr/(?:x||)(*{ $n++ })y/',      'qr/(?:x|)(*{ $n++ })y/'],
);

{
    local $TODO = 'an empty arm is dropped although a block can count it';
    other_program('empty arms and a block that must run as written',
        ['qr/(?:x||)(?{ $n++ })y/',           'qr/(?:x|)(?{ $n++ })y/'],
        ['qr/(?{ $n++ })(?:|)y/',             'qr/(?{ $n++ })(?:)y/'],
    );
}

# How often a block runs. The second number is for the old compiler, if it
# differs. That compiles a choice of nothing but empty arms as nothing, and
# runs an optimistic block as often as any other.
{
    my @counts = (
        # After the choice, before it, and inside other groups.
        ['\A(?:ab|ab)(?{ $n++ })(?!)',             'ab',   2],
        ['\A(?:ab|cd|ab)(?{ $n++ })(?!)',          'ab',   2],
        ['\A(?:\d\d|\d\d)(?{ $n++ })(?!)',         '11',   2],
        ['\A(?:\d|\d|\d)(?{ $n++ })(?!)',          '1',    3],
        ['\A(\d|\d)\1(?{ $n++ })(?!)',             '11',   2],
        ['\A(?{ $n++ })(?:\d|\d)[xy]',             '1z',   1],
        ['\A(?:(?{ $n++ })|c)(?:\d|\d)[xy]',       '1z',   1],
        ['\A(?:\d|\d)(?:c|(?{ $n++ }))[xy]',       '1z',   2],
        ['\A(?:\d|\d)(?(?{ $n++; 0 })x|y)',        '1z',   2],
        ['\A(?:\d(?{ $n++ })|\d(?{ $n++ }))[xy]',  '1z',   2],

        # Written before the choice, but run after it.
        ['\A(?:(?{ $n++ })(?:\d|\d)){3}[xy]',      '123z', 7],
        ['\A(?1)(?{ $n++ })[xy]((?:\d|\d))',       '12z',  2],
        ['(?(DEFINE)(?<c>(?{ $n++ })))\A(?:\d|\d)(?&c)[xy]', '1z', 2],

        # The block or the choice comes from a qr// object.
        ['\A(?:\d|\d)$block[xy]',                  '1z',   2],
        ['\A$choice(?{ $n++ })[xy]',               '1z',   2],
        ['\A$choice$block[xy]',                    '1z',   2],

        # A string returned to a block joins the pattern of that block.
        [q{\A(??{ '(?:\d|\d)' })(?{ $n++ })[xy]},  '1z',   2],
        [q{\A(**{ '(?:\d|\d)' })(?{ $n++ })[xy]},  '1z',   2],

        # An arm with other text for the same characters is no duplicate.
        ['\A(?:a|[ab])(?{ $n++ })(?!)',            'a',    2],
        ['\A(?:a|b|c)(?{ $n++ })(?!)',             'a',    1],

        # Atomic groups and lookarounds are left after the first arm.
        ['\A(?>\d|\d)(?{ $n++ })[xy]',             '1z',   1],
        ['\A(?=\d|\d)(?{ $n++ })[xy]',             '1z',   1],
    );
    my @empty = (
        ['\A(?:x||)(?{ $n++ })(?!)',               'x',    3],
        ['\A(?:x||)(?{ $n++ })(?!)',               'z',    2],
        ['\A(?:|x|)(?{ $n++ })(?!)',               'x',    3],
        ['\A(?{ $n++ })(?:x||)[xy]',               'z',    1],
        ['\A(?:|)(?{ $n++ })(?!)',                 'x',    2, 1],
        ['\A(||)(?{ $n++ })(?!)',                  'x',    3, 1],
    );
    my @optimistic = (
        ['\A(?:\d|\d)(*{ $n++ })[xy]',             '1z',   1, 2],
        ['\A(?:\d\d|\d\d)(*{ $n++ })[xy]',         '11z',  1, 2],
        ['\A(?:x||)(*{ $n++ })(?!)',               'z',    1, 2],
    );

    my $script = <<'EOP';
no warnings;
my $n;
my $block  = qr/(?{ $n++ })/;
my $choice = qr/(?:\d|\d)/;
sub show { my ($got) = @_; print $got ? "match\n" : "$n\n" }
EOP
    my @all = (@counts, @empty, @optimistic);
    $script .= "\$n = 0; show('$_->[1]' =~ m{$_->[0]});\n" for @all;

    for my $nurex (0, 1) {
        my @got = map { chomp; $_ } lines_of($nurex, $script);
        is(scalar @got, scalar @all, "a count for each pattern with PERL_NUREX=$nurex");
        for my $i (0 .. $#all) {
            my ($pattern, $subject, @want) = @{$all[$i]};
            local $TODO = 'duplicate arms are kept'
                if $nurex && $pattern =~ /^\Q\A(?:\d\d|\d\d)(*{/;
            local $TODO = 'an empty arm is dropped although a block can count it'
                if $nurex && $i >= @counts && $i < @counts + @empty && $want[0] > 1;
            is($got[$i], $nurex ? $want[0] : $want[-1],
               "blocks run with PERL_NUREX=$nurex for $pattern on '$subject'");
        }
    }
}

# What matches, what is captured and what the verbs report are the same as
# with the compiler that keeps the arms.
{
    my @patterns = (
        '(?:ab|ab)c', '(ab|ab)c', '(?:a|b|a)+c', '(?>ab|ab)c', '(?=ab|ab)\w+c',
        '(?!ab|ab)\w+c', '(?<=ab|ab)c', '(?<!ab|ab)c', '(?:ab|ab)+c', '(ab|ab)*?c',
        '((?:a|a)|(?:a|a))b', '(?:(?:a|b)|(?:a|b))+c', '(a|a)\1', '(a)(?:\1|\1)b',
        '(a|b)(?:(?1)|(?1))c', '(a(?:(?1)|(?1)|)b)', '(?|(a)|(a))b', '(?|(a)|b|b)+c',
        '(?:a|(a)|a)(?(1)c|b)', '(?:(a)|(a))b', '(?i:AB|AB)c', '(?:ab|(?i:ab))c',
        '(?:a.|a.)c', '(?s:a.|a.)c', '(?x: a b | a  b )c', '(?:^|^)ab', '(?m:^ab|^ab)$',
        '(?:a||)b', '(?:|a|)b', '(||)b', '(?:a\K|a\K)b', '(?:a+|a+)b', '(?:a+?|a+?){2}b',
        '(?:a++|a++)b', '(?:\w\w|\w\w)$', '(?:\x{e9}|\x{e9})c', '(?i:\x{e9}|\x{e9})c',
        '(?i:ss|ss)', '(?i:s|s)s', '(?i:s|s){2}', '(?:\x{100}|\x{100})c',
        '(a|a)?(?(1)b|c)', '(?:(?:ab|ab)|c|(?:ab|ab))+', '(?:a|ab|a|ab)c',

        # Verbs beside the choice, or in some of its arms.
        '(?:a|a)(*PRUNE:p)c|b', '(?:a|a)(*SKIP)c|b', '(*MARK:m)(?:a|a)(*SKIP:m)c|b',
        'a(*MARK:m)(?:b|b)c|(*MARK:o)b', '(?:a|a)(*COMMIT:c)c|b', '(?:(?:a|a)(*THEN:t)c|ab)',
        '(?:a(*THEN:t)c|b|b)c', '(?:a|a(*MARK:m)|a)b', '(?:a(*F)|a(*F)|ab)c',
        '(?:a(*ACCEPT)b|a(*ACCEPT)b)c', '(?:a(*PRUNE)|a(*PRUNE))c|b',
        '(*COMMIT)(?:|)\Gb|c', '(*COMMIT)(?:^|^)\Gb|c',
    );
    my @subjects = (
        '', 'a', 'b', 'ab', 'aab', 'abc', 'ababc', 'aabbc', 'ABc', 'xabc', "a\\nc", "ab\\nab",
        'acb', 'abd', 'bbc', 'ss', 'sss', '\x{df}', '\x{df}s', '\x{e9}c', '\x{c9}c\x{100}',
        '\x{100}c', '\x{1e9e}', 'aaaaaaaaaaaaad',
    );

    my $script = "no warnings;\nour (\$REGMARK, \$REGERROR);\nmy \@rx = (\n"
               . join('', map { "    qr{$_},\n" } @patterns) . ");\n"
               . 'my @subjects = (' . join(', ', map { qq{"$_"} } @subjects) . ");\n"
               . <<'EOP';
for my $rx (0 .. $#rx) {
    for my $subject (0 .. $#subjects) {
        ($REGMARK, $REGERROR) = ();
        my @found;
        my $string = $subjects[$subject];
        while ($string =~ /$rx[$rx]/g) {
            push @found, join ',', map { defined $-[$_] ? "$-[$_]-$+[$_]" : 'u' } 0 .. $#-;
            last if @found > 40;
        }
        print "$rx $subject: @found";
        $string =~ /$rx[$rx]/;
        print ' mark ', $REGMARK // 'undef', ' error ', $REGERROR // 'undef', "\n";
    }
}
EOP
    my @old = lines_of(0, $script);
    my @new = lines_of(1, $script);
    is(scalar @old, @patterns * @subjects, 'a line for each pattern and subject');
    is(scalar @new, scalar @old, 'as many with the other compiler');

    for my $rx (0 .. $#patterns) {
        my @range = ($rx * @subjects .. ($rx + 1) * @subjects - 1);
        is(join('', map { $_ // '' } @new[@range]), join('', map { $_ // '' } @old[@range]),
           "both compilers match alike: $patterns[$rx]");
    }
}

done_testing();
