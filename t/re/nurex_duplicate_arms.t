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
    is(scalar @got, 2 * @pairs, "$what: a program for each pattern");
    for my $pair (@pairs) {
        my ($got, $want) = splice @got, 0, 2;
        is($got, $want, "$what: $pair->[0] is $pair->[1]" =~ s/\n/\\n/gr);
    }
}

# The second of each pair has one arm less. The first must keep it.
sub other_program {
    my ($what, @pairs) = @_;
    my @got = programs(map { @$_ } @pairs);
    is(scalar @got, 2 * @pairs, "$what: a program for each pattern");
    for my $pair (@pairs) {
        my ($got, $want) = splice @got, 0, 2;
        isnt($got, $want, "$what: $pair->[0] is not $pair->[1]");
    }
}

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
    ['qr/(?: a b | a  b )x/x',        'qr/(?:a b)x/x'],
    ["qr/(?: ab # one\n | ab # two\n )x/x", 'qr/(?:ab)x/x'],
    ['qr/(?:(?i:ab)|(?i:ab))x/',      'qr/(?:(?i:ab))x/'],
    ['qr/(?:\p{Lu}b|\p{Lu}b)x/',      'qr/(?:\p{Lu}b)x/'],
    ['qr/(?:\N{U+100}b|\N{U+100}b)x/', 'qr/(?:\N{U+100}b)x/'],
    ['qr/(?:a.*b|a.*b)x/',            'qr/(?:a.*b)x/'],
);

# Matching can warn about the locale, or about a code point above Unicode.
# Whether it gets there would depend on the arms that are left.
other_program('a warning while matching',
    ['use locale; qr/(?:\wb|\wb)x/',  'use locale; qr/(?:\wb)x/'],
    ['qr/(?:\p{Cn}b|\p{Cn}b)x/',      'qr/(?:\p{Cn}b)x/'],
    ['qr/(?:ab|ab)\p{Cn}/',           'qr/(?:ab)\p{Cn}/'],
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

# The verb or the block is in a group that the arms call, or in one that this
# group calls. If the pattern has either, all arms with a call are kept.
other_program('a call that can lead to a verb or a code block',
    ['qr/(?:(?1)b|(?1)b)x(a(*THEN)|c)/',      'qr/(?:(?1)b)x(a(*THEN)|c)/'],
    ['qr/(?:(?&n)|(?&n))x(?<n>a(*PRUNE)|c)/', 'qr/(?:(?&n))x(?<n>a(*PRUNE)|c)/'],
    ['qr/(?:(?P>n)|(?P>n))x(?<n>a(*F)|c)/',   'qr/(?:(?P>n))x(?<n>a(*F)|c)/'],
    ['qr/(?:(?1)|(?1))x((?2))(a(*SKIP)|c)/',  'qr/(?:(?1))x((?2))(a(*SKIP)|c)/'],
    ['qr/a(?:(?R)b|(?R)b|c(*COMMIT))x/',      'qr/a(?:(?R)b|c(*COMMIT))x/'],
    ['qr/(?:(?1)b|(?1)b)x(a(*{ $n++ }))/',    'qr/(?:(?1)b)x(a(*{ $n++ }))/'],
    ['qr/(?:(?1)|(?1))(a)(*PRUNE)/',          'qr/(?:(?1))(a)(*PRUNE)/'],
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

# Two empty arms are duplicates like any others. One of them has to stay.
same_program('empty arms',
    ['qr/(?:x||)y/',                 'qr/(?:x|)y/'],
    ['qr/(?:|x|)y/',                 'qr/(?:|x)y/'],
    ['qr/a(?:|)y/',                  'qr/ay/'],
    ['qr/(?:x|x|)y/',                'qr/(?:x|)y/'],
    ['qr/(?:x|(?:)|)y/',             'qr/(?:x|)y/'],
    ['qr/(|)y/',                     'qr/()y/'],
    ['qr/(?:x||)(*{ $n++ })y/',      'qr/(?:x|)(*{ $n++ })y/'],
);

other_program('the last empty arm',
    ['qr/(?:x|)y/',                  'qr/(?:x)y/'],
    ['qr/(?:x||)y/',                 'qr/(?:x)y/'],
    ['qr/(?:x|x|)y/',                'qr/(?:x)y/'],
);

other_program('empty arms and a block that must run as written',
    ['qr/(?:x||)(?{ $n++ })y/',           'qr/(?:x|)(?{ $n++ })y/'],
    ['qr/(?{ $n++ })(?:|)y/',             'qr/(?{ $n++ })(?:)y/'],
);

# An error or a warning is about the pattern as it was written.
{
    my @patterns = (
        '(?<=((?1)|(?1)))a', '(?<=((?1)$|(?1)$))a', '(?<=((?1)|(?1)|a))a', '(?<=\X|\X)a',
        '(?:(?=a)*|(?=a)*)b', '(?:a|a)(?:|){1}b', 'a(?:(?:a\z|a\z){1}[^a][ab])',
        '(?:c(?:|){1}[as]|c(?:|){1}[as])', '(?:[b-a]|[b-a])', '(?:\y|\y)', '(?:a{2,1}|a{2,1})',
    );
    my @want = (
        'error', 'error', 'error', 'error', 'warning warning', 'warning', '', 'warning', 'error',
        'warning warning', 'warning warning',
    );
    for my $i (0 .. $#patterns) {
        my @warnings;
        local $SIG{__WARN__} = sub { push @warnings, 'warning' };
        my $rx = eval { use re 'nurex'; qr/$patterns[$i]/ };
        is($rx ? "@warnings" : 'error', $want[$i], "what is reported for $patterns[$i]");
    }
}

# With one arm the (*COMMIT) is directly before the \G and can move behind it.
# With two it cannot, and such a pattern is refused when it is matched.
for my $case (['(?:b(*COMMIT)|b(*COMMIT))\Gc|x', 'refused'], ['(?:b(*COMMIT))\Gc|x', '1-2']) {
    my ($pattern, $want) = @$case;
    use re 'nurex';
    my $subject = 'bx';
    pos($subject) = 0;
    my $got = eval { $subject =~ /$pattern/g ? "$-[0]-$+[0]" : 'none' };
    is($got // 'refused', $want, "a (*COMMIT) before a \\G: $pattern");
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

        [q{\A(??{ 'a|a' })(?{ $n++ })(?!)},        'a',    2],
        [q[\A(??{ q{(??{ 'a|a' })} })(?{ $n++ })(?!)], 'a', 2],
        ['\A(?:$string)(?{ $n++ })(?!)',           'a',    2],
        ['\A$object(?{ $n++ })(?!)',               'a',    2],

        # A returned qr// object was compiled without the block in sight.
        ['\A(??{ $object })(?{ $n++ })(?!)',       'a',    1],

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
        ['(?:||)(?{ $n++ })(?!)',                  'x',    6, 2],
    );
    my @optimistic = (
        ['\A(?:\d|\d)(*{ $n++ })[xy]',             '1z',   1, 2],
        ['\A(?:\d\d|\d\d)(*{ $n++ })[xy]',         '11z',  1, 2],
        ['\A(?:x||)(*{ $n++ })(?!)',               'z',    1, 2],
    );

    my $script = <<'EOP';
no warnings;
use re 'eval';
my $n;
my $string = 'a|a';
my $object = qr/a|a/;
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
            is($got[$i], $nurex ? $want[0] : $want[-1],
               "blocks run with PERL_NUREX=$nurex for $pattern on '$subject'");
        }
    }
}

# A verb behind the choice stops the search as it does with one arm.
for my $case (['(*COMMIT)b', 'acab', 'none'], ['(*SKIP)b', 'aacab', '3-5']) {
    my ($rest, $subject, $want) = @$case;
    use re 'nurex';
    for my $arms ('(?:a|a)', '(?:a)') {
        is($subject =~ /$arms$rest/ ? "$-[0]-$+[0]" : 'none', $want,
           "$arms$rest on '$subject'");
    }
}

# Two single arms are joined into one string, and under full folding one
# character can match that string: U+1E9E folds to "ss" and U+FB01 to "fi".
# The copies of an arm must not make a difference to that. Before the copies
# were dropped, the forms with two arms in both groups did not match. With
# PERL_FOLD_II set, /i folds one character to one and nothing here matches.
{
    use re 'nurex';
    my $full = !$ENV{PERL_FOLD_II};

    my @forms = (
        ['(?:s|s)(?:s|s)', "\x{1e9e}"],
        ['(?:s)(?:s)',     "\x{1e9e}"],
        ['(?:s|s)s',       "\x{1e9e}"],
        ['ss',             "\x{1e9e}"],
        ['(?:f|f)(?:i|i)', "\x{fb01}"],
        ['(?:f)(?:i)',     "\x{fb01}"],
    );

    for my $form (@forms) {
        my ($pattern, $subject) = @$form;
        my $name = sprintf "%s on U+%04X under /i", $pattern, ord $subject;

        is($subject =~ /$pattern/i ? "$-[0]-$+[0]" : 'none',
           $full ? '0-1' : 'none', $name);
    }
}

# A backreference under /li warns about a wide character each time it is
# compared, so both copies of the arm have to stay.
{
    local $ENV{LC_ALL} = 'C';

    my $script = <<'END_SCRIPT';
use warnings;
use locale;

my $warned = 0;
local $SIG{__WARN__} = sub { $warned++ };

for my $pattern ('(.)(?:\1|\1).$', '(?<n>.)(?:\k<n>|\k<n>).$', '(.)(?:\1).$') {
    $warned = 0;
    my $matched = "\x{100}\x{100}" =~ /$pattern/li ? 'match' : 'none';
    print "$pattern $matched $warned\n";
}
END_SCRIPT

    my @want = (
        '(.)(?:\1|\1).$ none 4',
        '(?<n>.)(?:\k<n>|\k<n>).$ none 4',
        '(.)(?:\1).$ none 2',
    );

    for my $nurex (0, 1) {
        my @got = map { chomp; $_ } lines_of($nurex, $script);
        is("@got", "@want", "warnings of a backreference under /li with PERL_NUREX=$nurex");
    }
}

# These answers change when an arm is dropped, and are printed but not tested.
# With both arms the first matches at 0-3 in the Nu compiler. What a (*{ })
# gives may depend on how often it ran, and then there is no defined answer.
# $REGERROR shows which starts were tried, and that is left to the check for
# where a match can start.
{
    my @recorded = (
        ['(?:ab|ab)(?(*{ $n++ })x|y)', '',  'abx'],
        ['(S|(?:S))(*THEN:t)a',        'i', "\ns"],
    );
    for my $nurex (0, 1) {
        for my $case (@recorded) {
            my ($pattern, $flags, $subject) = @$case;
            our ($REGERROR, $REGMARK);
            local ($REGERROR, $REGMARK);
            my $n = 0;
            my $code = "$nurex" ? "use re 'nurex'" : "no re 'nurex'";
            my $got = eval "$code; \$subject =~ /$pattern/$flags" ? "$-[0]-$+[0]" : 'none';
            die $@ if $@;
            note(($nurex ? 'Nu' : 'old') . ": $pattern gives $got, \$REGERROR "
                 . ($REGERROR // 'undef'));
        }
    }
}

# A class is a set, so a sequence that is written twice in it is one member and
# one arm. Both compilers drop the copy as they read the class, whatever else
# is in the pattern, and a code block shows how many arms there are.
{
    my $keycap = '1\x{FE0F}\x{20E3}';

    my @runs = (
        # pattern, subject, how often a block after it runs
        [ '[\N{U+61.62}\N{U+61.62}]{2}',              'abab', 1 ],
        [ '\A[\N{U+61.62}\N{U+61.62}]',               'abab', 1 ],
        [ '\A[\N{U+61.62}\N{U+61.62}c]',              'abab', 1 ],
        [ '(?[ [\N{U+61.62}\N{U+61.62}] ]){2}',       'abab', 1 ],
        [ '\A[\N{U+61.62}\N{U+63.64}\N{U+61.62}]',    'abab', 1 ],
        [ '\A[\N{U+61.62}\N{U+0061.0062}]',           'abab', 1 ],
        [ '(?i)[\N{U+61.62}\N{U+61.62}]{2}',          'abab', 1 ],

        # A property can give the sequence too
        [ '\A[\p{na=KEYCAP DIGIT ONE}\N{U+31.FE0F.20E3}]',     $keycap, 1 ],
        [ '\A[\N{U+31.FE0F.20E3}\p{na=/KEYCAP DIGIT ONE/}]',   $keycap, 1 ],
        [ '\A(?[ [\p{na=KEYCAP DIGIT ONE}\N{U+31.FE0F.20E3}] ])', $keycap, 1 ],

        # Different sequences are different members
        [ '[\N{U+61.62}\N{U+63.64}]{2}',              'abcd', 1 ],
        [ '\A[\N{U+61.62}\N{U+61.62.63}]',            'abcd', 2 ],

        # Also if they match the same text under /i
        [ '(?i)[\N{U+61.62}\N{U+41.42}]{2}',          'abab', 4 ],
        [ '(?i)(?:ab|AB){2}',                         'abab', 4 ],

        # Not in a (?[ ]), and not under /ii, where the fold is what counts
        [ '(?ii)[\N{U+61.62}\N{U+41.42}]{2}',         'abab', 1 ],
        [ '(?i)(?[ [\N{U+61.62}\N{U+41.42}] ]){2}',   'abab', 1 ],
        [ '(?ii)(?[ [\N{U+61.62}\N{U+41.42}] ]){2}',  'abab', 1 ],
        [ '(?i)(?[ [\N{U+61.62}] + [\N{U+41.42}] ]){2}',  'abab', 1 ],
        [ '(?ii)(?[ [\N{U+61.62}] + [\N{U+41.42}] ]){2}', 'abab', 1 ],
        [ '(?ii)(?[ [\N{U+73.73}\N{U+DF}] ]){2}',     'ssss', 1 ],
        [ '(?ii)\A(?[ [\N{U+73.73.73}\N{U+DF.73}] ])', 'sss', 1 ],
        [ '(?i)\A(?[ [\N{U+61.62}\N{U+61.62.61}] ])', 'aba',  2 ],
        [ '(?ii)\A(?[ [\N{U+61.62}\N{U+61.62.61}] ])', 'aba', 2 ],

        # The complement of a sequence is a member as well
        [ '\A[\P{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT ONE}]', 'ab', 1 ],
        [ '\A[\P{na=KEYCAP DIGIT ONE}]',              'ab',   1 ],
        [ '[\P{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT ONE}]{2}', 'abc', 2 ],
        [ '[\P{na=KEYCAP DIGIT ONE}]{2}',              'abc',  2 ],
        [ '\A[\P{na=KEYCAP DIGIT ONE}\P{na=/\AKEYCAP DIGIT ONE\z/}]', 'ab', 1 ],
        [ '\A(?[ [\P{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT ONE}] ])', 'ab', 1 ],
        [ '\A[\P{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT TWO}]', 'ab', 2 ],

        # but a (?[ ]) joins them to one set of characters
        [ '\A(?[ [\P{na=KEYCAP DIGIT ONE}\P{na=KEYCAP DIGIT TWO}] ])', 'ab', 1 ],
    );

    my @found = (
        # pattern, subject, the offsets of all matches
        [ '[^\N{U+61.62}\N{U+61.62}]',                'abcab', '1-2 2-3 4-5' ],
        [ '[^\N{U+61.62}\N{U+61.62}c]',               'abcab', '1-2 4-5' ],
        [ '(?[ [\N{U+61.62}\N{U+61.62}] ])',          'abcab', '0-2 3-5' ],
        [ '(?[ [\N{U+61.62}\N{U+61.62}c] - [c] ])',   'abcab', '0-2 3-5' ],
        [ '(?[ ! [\N{U+61.62}\N{U+61.62}] ])',        'abcab', '1-2 2-3 4-5' ],
        [ '(?i)(?[ [\N{U+61.62}\N{U+41.42}] ])',      'aBcAb', '0-2 3-5' ],
        [ '(?i)(?[ ! [\N{U+61.62}\N{U+41.42}] ])',    'aBcAb', '1-2 2-3 4-5' ],

        # Under /i each character of a sequence in a (?[ ]) matches one, so
        # these are not the same
        [ '(?i)(?[ [\N{U+73.73.73}\N{U+DF.73}] ])',   '\N{U+DF}ssss', '0-2 2-5' ],

        # The operators compare members as wholes. Under /i a sequence is
        # the same as its other case, so the difference is empty and the
        # intersection has it.
        [ '(?i)(?[ [\N{U+61.62}] - [\N{U+41.42}] ])', 'abAB', '' ],
        [ '(?i)(?[ [\N{U+61.62}] & [\N{U+41.42}] ])', 'abAB', '0-2 2-4' ],

        # A sequence and a single character are different members of a set in
        # the old compiler, also where their full folds are the same
        [ '(?ii)(?[ [\N{U+73.73}] - [\N{U+DF}] ])',   'ss', '0-2' ],

        # There the member is taken away and not the text it matches, so the
        # sequence that is left still matches U+DF by its fold. In Nu-regex
        # the operators compare the texts.
        [ '(?ii)(?[ [\N{U+73.73}] - [\N{U+DF}] ])',   'ss\N{U+DF}', '0-2 2-3', '0-2' ],
        [ '(?ii)(?[ [\N{U+73.73}] & [\N{U+DF}] ])',   'ss\N{U+DF}', '', '2-3' ],
    );

    # The last of two sequences of the same length is tried first, and under
    # full folding these can match different lengths. With PERL_FOLD_II set,
    # /i folds one character to one and the order makes no difference.
    push @found, (
        [ '(?i)[\N{U+73.73}\N{U+DF.73}\N{U+73.73}]',  '\N{U+DF}ss', '0-1 1-3' ],
        [ '(?i)[\N{U+DF.73}\N{U+73.73}\N{U+DF.73}]',  '\N{U+DF}ss', '0-2' ],
    ) unless $ENV{PERL_FOLD_II};

    my $script = "no warnings;\nuse re 'eval';\nmy \$n;\n";
    for (@runs) {
        my ($pattern, $subject) = @$_;
        $script .= qq{\$n = 0; "$subject" =~ m~$pattern(?{ \$n++ })(*FAIL)~; print "\$n\\n";\n};
    }
    for (@found) {
        my ($pattern, $subject) = @$_;
        $script .= qq[{ my \$s = "$subject"; my \@at; push \@at, "\$-[0]-\$+[0]" ]
                 . qq[while \$s =~ m~$pattern~g; print "\@at\\n"; }\n];
    }

    for my $nurex (0, 1) {
        my $compiler = $nurex ? 'Nu-regex' : 'the old compiler';
        my @got = lines_of($nurex, $script);
        chomp @got;
        is(scalar @got, @runs + @found, "a line for each class with $compiler");

        for (@runs) {
            my ($pattern, $subject, $want) = @$_;
            is(shift @got, $want, "runs of a block after $pattern on $subject with $compiler");
        }
        for (@found) {
            my ($pattern, $subject, $want, $want_nurex) = @$_;
            my $differs = $nurex && defined $want_nurex;
            $want = $want_nurex if $differs;
            is(shift @got, $want, "matches of $pattern on $subject with $compiler");
        }
    }
}

# Characters with the same fold to several characters are one member of a class,
# as they match the same text. A choice that is written with an arm for each of
# them keeps its arms.
{
    my $iota = '\x{3B9}\x{308}\x{301}';

    my @runs = (
        # pattern, subject, how often a block after it runs
        [ '(?ii)\A[\x{DF}\x{1E9E}]{2}',               '"ssss"', 1 ],
    );

    # The answers to a match with one group. The second is for the old compiler,
    # if it differs.
    my @groups;

    # With PERL_FOLD_II set, /i folds one character to one, and these do not
    # match. The rows with only U+DF are under /u, as under /d it matches "ss"
    # only if the subject or the pattern is in UTF-8.
    push @runs, (
        [ '(?i)\A[\x{DF}\x{1E9E}]{2}',                '"ssss"', 1 ],
        [ '(?i)\A[\x{1E9E}\x{DF}]{2}',                '"ssss"', 1 ],
        [ '(?iu)\A[\x{DF}\x{DF}]{2}',                 '"ssss"', 1 ],
        [ '(?iu)\A[\x{DF}]{2}',                       '"ssss"', 1 ],
        [ '(?i)\A[\x{FB05}\x{FB06}]{2}',              '"stst"', 1 ],
        [ '(?i)\A[\x{390}\x{1FD3}]{2}',               qq{"$iota$iota"}, 1 ],
        [ '(?iu)\A[\x{DF}]{10}',                      '"ss" x 12', 1 ],
        [ '(?i)\A[\x{DF}\x{1E9E}]{10}',               '"ss" x 12', 1 ],
        [ '(?i)\A[\x{DF}\x{1E9E}]{20}',               '"ss" x 22', 1 ],

        # Other folds, a sequence and an arm of a choice are not the same
        [ '(?i)\A[\x{DF}\x{FB06}]{2}',                '"ssst"', 1 ],
        [ '(?i)\A[\x{1E9E}\N{U+73.73}]',              '"ssss"', 2 ],
        [ '(?i)\A(?:\x{DF}|\x{1E9E}){2}',             '"ssss"', 4 ],
    ) unless $ENV{PERL_FOLD_II};

    push @groups, (
        [ '(?i)^([\x{DF}\x{1E9E}]{4,40})$',           '"ss" x 6',         '0-12 0-12' ],
        [ '(?i)^([\x{DF}\x{1E9E}]{4,40})$',           '("ss" x 6) . "!"', 'none' ],

        # U+1E9E makes the pattern UTF-8, wherever it is in the class
        [ '(?i)^([\x{DF}\x{1E9E}])',                  '"ss"',             '0-2 0-2' ],
        [ '(?i)^([\x{1E9E}\x{DF}])',                  '"ss"',             '0-2 0-2' ],

        # Whether the class shares a character with the text beside it is as
        # it was with an arm for each member
        [ '(?i)(s[\x{DF}\x{DF}]t)',                   '"ss\x{FB05}"',     'none' ],
        [ '(?i)([\x{DF}\x{1E9E}]s)',                  '"s\x{1E9E}"',      '0-2 0-2', 'none' ],
    ) unless $ENV{PERL_FOLD_II};

    # /aa keeps the ASCII letters apart, so each of these folds to the other
    push @runs, [ '(?iaa)\A[\x{FB05}\x{FB06}]{2}', '"\x{FB05}\x{FB06}"', 1 ];

    my $script = "no warnings;\nuse re 'eval';\nmy \$n;\n";
    for (@runs) {
        my ($pattern, $subject) = @$_;
        $script .= qq{\$n = 0; ($subject) =~ m~$pattern(?{ \$n++ })(*FAIL)~; print "\$n\\n";\n};
    }
    for (@groups) {
        my ($pattern, $subject) = @$_;
        $script .= qq{print +($subject) =~ m~$pattern~ ? "\$-[0]-\$+[0] \$-[1]-\$+[1]\\n" : "none\\n";\n};
    }

    for my $nurex (0, 1) {
        my $compiler = $nurex ? 'Nu-regex' : 'the old compiler';
        my @got = lines_of($nurex, $script);
        chomp @got;
        is(scalar @got, @runs + @groups, "a line for each class with $compiler");

        for (@runs, @groups) {
            my ($pattern, $subject, @want) = @$_;
            is(shift @got, $nurex ? $want[0] : $want[-1],
               "members with the same fold are tried once: $pattern on $subject with $compiler");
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
        '(?:x|)b', '(?:x|x|)b', '(?:x|||)b', '(?:|)', 'a(?:|)b',

        # The arms take characters before a \G or are in a lookbehind.
        '(?:ab|ab)\Gc', '(?:a|a)\G', '(?:a|a)+\Gb', '(?:a|ab|a)\G[bc]', '\G(?:ab|ab)',
        '(?:a|a){2}\Gb', '(?:(?:ab|ab)|b|(?:ab|ab))\Gc', '(?:a|a)?\Gb|c',
        '(?<=(?:ab|ab))c', '(?<=(?:a|bb|a))[bc]', '(?<!(?:a|bb|a))[bc]', '(?<=(ab|ab))c',
        '(?<=x(?:a||a|)b)c', '(?<=(?:a|a){1,3})b', '(?<=(?:a|a)\Gb)c',

        # Calls into groups with a verb.
        '(?:(?1)b|(?1)b)c|(a(*THEN)|b)', '(?:(?1)|(?1))c|(a(*PRUNE)|b)',
        '(?:(?1)|(?1)|a)(?:c|(a(*F)|b))', '(?:(?1)|(?1))c|((?2))|(a(*COMMIT)|b)',
        '(?:a(?R)?b|a(?R)?b|b(*SKIP)c)',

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
        print ' mark ', $REGMARK // 'undef', ' error ', $REGERROR // 'undef';

        # A \G can be anywhere in the subject.
        for my $at (1 .. length($string) < 4 ? length $string : 4) {
            pos($string) = $at;
            print " at $at ", $string =~ /$rx[$rx]/g ? "$-[0]-$+[0]" : 'none';
        }
        print "\n";
    }
}
EOP
    # The old compiler makes no attempt where the subject is too short for a
    # match. Nu-regex reports the name that such an attempt passes.
    my %name_on_short = (
        '(*MARK:m)(?:a|a)(*SKIP:m)c|b' => ['',  'm'],
        'a(*MARK:m)(?:b|b)c|(*MARK:o)b' => ['',  'o'],
        '(?:(?:a|a)(*THEN:t)c|ab)'     => ['a', 't'],
        '(?:a(*THEN:t)c|b|b)c'         => ['a', 't'],
        '(?:a|a(*MARK:m)|a)b'          => ['a', 'm'],
    );

    my @old = lines_of(0, $script);
    my @new = lines_of(1, $script);
    is(scalar @old, @patterns * @subjects, 'a line for each pattern and subject');
    is(scalar @new, scalar @old, 'as many with the other compiler');

    for my $rx (0 .. $#patterns) {
        my @range = ($rx * @subjects .. ($rx + 1) * @subjects - 1);
        if (my $short = $name_on_short{$patterns[$rx]}) {
            my ($subject, $name) = @$short;
            my ($at) = grep { $subjects[$_] eq $subject } 0 .. $#subjects;
            $old[$range[$at]] =~ s/ error 1 / error $name /;
        }
        is(join('', map { $_ // '' } @new[@range]), join('', map { $_ // '' } @old[@range]),
           "both compilers match alike: $patterns[$rx]");
    }
}

done_testing();
