#!./perl

# X{n} means X written n times, also when X can only match the empty string.
# The compilers may drop the count on a body that only tests the position,
# as testing it again gives the same answer. A capture, a code block or a
# call in the body can tell the iterations apart, so the count stays there.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib', '../ext/re');
    skip_all_if_miniperl("no dynamic loading on miniperl, no re");
}

use strict;
use warnings;

# Each case is a pattern, a subject and what is expected: the offsets of the
# match and of its groups, or "no match", then how often the code ran. In a
# pattern A stands for code that counts, and B for code that counts and
# returns "a".
my @changed = (
    # A block alone, lazy and possessive
    [ '(?{A}){3}?a',                'aaaa', '0,1 runs 3' ],
    [ '(?{A}){2,3}?a',              'aaaa', '0,1 runs 2' ],
    [ '(?{A}){3}+a',                'aaaa', '0,1 runs 3' ],
    [ '(?{A}){2,3}+a',              'aaaa', '0,1 runs 2' ],

    # In a group, a capture or a condition
    [ '(?:(?{A})){3}a',             'aaaa', '0,1 runs 3' ],
    [ '((?{A})){3}a',               'aaaa', '0,1 0,0 runs 3' ],
    [ '(?:(?{A})|(?!)){3}a',        'aaaa', '0,1 runs 3' ],
    [ '(?:(?(?{A})|)){3}a',         'aaaa', '0,1 runs 3' ],
    [ '(?:\b(?{A})){3}a',           'aaaa', '0,1 runs 3' ],

    # Nested counts multiply
    [ '(?:(?{A}){2}){3}',           'aaaa', '0,0 runs 6' ],
    [ '(?:(?{A}){2,}){3}',          'aaaa', '0,0 runs 6' ],
    [ '(?:(?:(?{A}){2}){2}){2}',    'aaaa', '0,0 runs 8' ],

    # In a lookahead
    [ '(?=(?{A})a){3}a',            'aaaa', '0,1 runs 3' ],
    [ '^(?=a(?{A})){3}a',           'aaaa', '0,1 runs 3' ],
    [ '^(?=a(?{A})){2,}a',          'aaaa', '0,1 runs 2' ],
    [ '(?:(?=(?{A})a)){3}a',        'aaaa', '0,1 runs 3' ],
    [ '^a(?!b|(?{A})b){3}a',        'aaaa', '0,2 runs 3' ],

    # In a lookbehind
    [ '^a(?<=a(?{A})){3}a',         'aaaa', '0,2 runs 3' ],
    [ '^a(?<=(a)(?{A})){2,}a',      'aaaa', '0,2 0,1 runs 2' ],
    [ '^a(?<!(?{A})b){3}a',         'aaaa', '0,2 runs 3' ],

    # A block that returns a pattern, in a lookahead
    [ '(?=(??{B})){3}a',            'aaaa', '0,1 runs 3' ],
    [ '(?=(??{B})){2,3}a',          'aaaa', '0,1 runs 2' ],

    # A call in a lookahead may lead to a block or a capture
    [ '(?=(?1)){3}(a(?{A}))',       'aaaa', '0,1 0,1 runs 4' ],
    [ '(?=(?&n)){3}(?<n>a(?{A}))',  'aaaa', '0,1 0,1 runs 4' ],

    # A later iteration can take another alternative, or see what an
    # earlier one captured
    [ '(?:(?=(a))|(?=(.))){2}\2',   'a',    '0,1 0,1 0,1 runs 0' ],
    [ '(?:(?=(a))|(?=(.))){2,}\2',  'a',    '0,1 0,1 0,1 runs 0' ],
    [ '(?=(?(1)z|(a))){2}a',        'a',    'no match runs 0' ],
    [ '(?=\g{1}?(.)){2,}',          'abc',  '0,0 1,2 runs 0' ],
    [ '(?=\g{1}?(.)(?2)){2,}(?(DEFINE)(x?))',
                                    'abc',  '0,0 1,2 - runs 0' ],

    # The second iteration calls the group that it is in, without end
    [ '((?(1)(?=(?1))|)){1}',       'a',    '0,0 0,0 runs 0' ],
    [ '((?(1)(?=(?1))|)){2}',       'a',    'dies: Infinite recursion in regex runs 0' ],

    # A counted body inside a loop that takes text
    [ '^(?:a(?{A}){2}){3}',         'aaaa', '0,3 runs 6' ],
    [ '^(?:a(?=(a)(?{A})){2}){3}a', 'aaaa', '0,4 3,4 runs 6' ],
    [ '^(?:a(?<=(a)(?{A})){2,})+$', 'aaaa', '0,4 3,4 runs 8' ],
);

my @unchanged = (
    # A repeat ends after an iteration that takes no text, once the
    # minimum has been met
    [ '(?{A}){0}a',                 'aaaa', '0,1 runs 0' ],
    [ '(?{A})?a',                   'aaaa', '0,1 runs 1' ],
    [ '(?{A}){0,2}a',               'aaaa', '0,1 runs 1' ],
    [ '(?{A})*+a',                  'aaaa', '0,1 runs 1' ],
    [ '(?{A})+?a',                  'aaaa', '0,1 runs 1' ],
    [ '^(?=a(?{A}))*a',             'aaaa', '0,1 runs 1' ],
    [ '^(?=a(?{A}))+a',             'aaaa', '0,1 runs 1' ],
    [ '(?=(??{B}))*a',              'aaaa', '0,1 runs 1' ],
    [ '(?:(?=(a))|(?=(.)))+\2',     'ab',   '0,1 - 0,1 runs 0' ],

    # A lazy repeat runs only if what follows fails without it
    [ '(?{A})*?a',                  'aaaa', '0,1 runs 0' ],
    [ '(?{A}){0,2}?a',              'aaaa', '0,1 runs 0' ],

    # The body can take text, or it is not known that it cannot
    [ '^(?:(?=a(?{A}))|x){3}a',     'aaaa', '0,1 runs 3' ],
    [ '^(?:(?=a(?{A}))|x){2,}a',    'aaaa', '0,1 runs 2' ],
    [ '(?:(??{B})){3}',             'aaaa', '0,3 runs 3' ],
    [ '(?1){3}a(?(DEFINE)((?=a)(?{A})))', 'aaaa', '0,1 - runs 3' ],

    # A group in the body that is set in the same way each time
    [ '(?=(a)){3}a',                'aaaa', '0,1 0,1 runs 0' ],
    [ '((?=(a))){2}a',              'aaaa', '0,1 0,0 0,1 runs 0' ],

    # Tests, whose count makes no difference
    [ '(?=a){3}a',                  'aaaa', '0,1 runs 0' ],
    [ '^{3}a',                      'aaaa', '0,1 runs 0' ],
    [ '(?!b)+a',                    'aaaa', '0,1 runs 0' ],
    [ '(?<=a){2,3}a',               'aaaa', '1,2 runs 0' ],
    [ '(?:){4}a',                   'aaaa', '0,1 runs 0' ],

    # A repeat in retain capture mode shows no difference for \K or a verb
    [ 'a(?:\K){2}a',                'aaaa', '1,2 runs 0' ],
    [ 'a\K{2}a',                    'aaaa', '1,2 runs 0' ],
    [ 'a(?:(*PRUNE)){2}a',          'aaaa', '0,2 runs 0' ],
    [ 'a(*PRUNE){2}a',              'aaaa', '0,2 runs 0' ],
    [ '(?:(*F)){0}a',               'aaaa', '0,1 runs 0' ],
    [ 'a(*ACCEPT){2}b',             'aaaa', '0,1 runs 0' ],
);

# Each quantifier in retain capture mode, the default, and then in clear
# capture mode. In clear capture mode an iteration that takes no text and is
# not needed for the minimum is tried and then rejected, as in ECMAScript. Its
# block has run by then.
my @modes = (
    [ '(?{A}){3}a',                 'aaaa', '0,1 runs 3' ],
    [ '(*clear_capture_mode:(?{A}){3})a',
                                    'aaaa', '0,1 runs 3' ],
    [ '(?{A}){2,3}a',               'aaaa', '0,1 runs 2' ],
    [ '(*clear_capture_mode:(?{A}){2,3})a',
                                    'aaaa', '0,1 runs 3' ],
    [ '(?{A}){2,}a',                'aaaa', '0,1 runs 2' ],
    [ '(*clear_capture_mode:(?{A}){2,})a',
                                    'aaaa', '0,1 runs 3' ],
    [ '(?{A})+a',                   'aaaa', '0,1 runs 1' ],
    [ '(*clear_capture_mode:(?{A})+)a',
                                    'aaaa', '0,1 runs 2' ],
    [ '(?{A})*a',                   'aaaa', '0,1 runs 1' ],
    [ '(*clear_capture_mode:(?{A})*)a',
                                    'aaaa', '0,1 runs 1' ],
    [ '(?:(?{A})|x)+a',             'aaaa', '0,1 runs 1' ],
    [ '(*clear_capture_mode:(?:(?{A})|x)+)a',
                                    'aaaa', '0,1 runs 2' ],

    # Once the empty iteration is rejected, the other alternative is tried
    [ '(|a)+',                      'aa',   '0,0 0,0 runs 0' ],
    [ '(*clear_capture_mode:(|a)+)',
                                    'aa',   '0,2 1,2 runs 0' ],
);

# An iteration that clear capture mode rejects is backtracked into like any
# other, so a verb in it can end the search. This needs one iteration beyond
# the minimum, and in retain capture mode there is none.
my @rejected = (
    [ '(*COMMIT)+',                 'S',  '0,0 runs 0' ],
    [ '(*clear_capture_mode:(*COMMIT)+)',
                                    'S',  'no match runs 0', 1 ],
    [ '(*clear_capture_mode:(*COMMIT))+',
                                    'S',  'no match runs 0', 1 ],
    [ '(*clear_capture_mode:(*COMMIT)++)',
                                    'S',  'no match runs 0', 1 ],
    [ '(*COMMIT){1,3}',             'S',  '0,0 runs 0' ],
    [ '(*clear_capture_mode:(*COMMIT){1,3})',
                                    'S',  'no match runs 0', 1 ],
    [ '(*COMMIT){2,3}',             'S',  '0,0 runs 0' ],
    [ '(*clear_capture_mode:(*COMMIT){2,3})',
                                    'S',  'no match runs 0', 1 ],
    [ '(*clear_capture_mode:(*COMMIT){2,})',
                                    'S',  'no match runs 0', 1 ],

    # Among alternatives, in a condition, and in a group with the other mode
    [ '(?:(*COMMIT)|)+',            'S',  '0,0 runs 0' ],
    [ '(*clear_capture_mode:(?:(*COMMIT)|)+)',
                                    'S',  'no match runs 0', 1 ],
    [ '(*clear_capture_mode:(?:|(*COMMIT))+)',
                                    'S',  'no match runs 0', 1 ],
    [ '(*clear_capture_mode:(?:(?(?=S)(*COMMIT)|))+)',
                                    'S',  'no match runs 0', 1 ],
    [ '(*clear_capture_mode:(?:(*retain_capture_mode:(*COMMIT)+))+)',
                                    'S',  'no match runs 0', 1 ],
    [ '(*clear_capture_mode:(*retain_capture_mode:(*COMMIT)+))',
                                    'S',  '0,0 runs 0' ],

    # Other verbs. A (*THEN) goes on with the next alternative.
    [ 'x|(*PRUNE)+S',               'aS', '1,2 runs 0' ],
    [ '(*clear_capture_mode:x|(*PRUNE)+)S',
                                    'aS', 'no match runs 0', 1 ],
    [ '(*clear_capture_mode:x|(*PRUNE:name)+)S',
                                    'aS', 'no match runs 0', 1 ],
    [ '(*clear_capture_mode:x|(*SKIP)+)S',
                                    'aS', 'no match runs 0', 1 ],
    [ '(*THEN)+a|(*THEN)+',         'aS', '0,1 runs 0' ],
    [ '(*clear_capture_mode:(*THEN)+a|S)',
                                    'aS', '1,2 runs 0', 1 ],

    # No iteration goes beyond the minimum, or nothing shows that one did
    [ '(*clear_capture_mode:(*COMMIT){2})',
                                    'S',  '0,0 runs 0' ],
    [ '(*clear_capture_mode:(*COMMIT)+?)',
                                    'S',  '0,0 runs 0' ],
    [ '(*clear_capture_mode:(*MARK:name)+)',
                                    'S',  '0,0 runs 0' ],
    [ '(*clear_capture_mode:(?=(*COMMIT))+)',
                                    'S',  '0,0 runs 0' ],
    [ '(*clear_capture_mode:(*ACCEPT)+)',
                                    'S',  '0,0 runs 0' ],

    # These were right without that iteration
    [ '(*clear_capture_mode:(*COMMIT)*)',
                                    'S',  'no match runs 0' ],
    [ '(*clear_capture_mode:(*COMMIT)?)',
                                    'S',  'no match runs 0' ],
    [ '(*clear_capture_mode:(?:(*COMMIT)|a)+)',
                                    'S',  'no match runs 0' ],
);

# Nothing is promised about how often an optimistic block runs. It has to
# run at least once here, and not more often than the pattern says.
my @optimistic = (
    [ '(*{A}){3}a',                 'aaaa', '0,1', 3 ],
    [ '(*{A}){2,3}a',               'aaaa', '0,1', 3 ],
    [ '(?=(*{A})a){3}a',            'aaaa', '0,1', 3 ],
    [ '^(?=a(*{A}))*a',             'aaaa', '0,1', 1 ],
    [ '(?:(*{A}){2}){3}',           'aaaa', '0,0', 6 ],
    [ '(?=(**{B})){3}a',            'aaaa', '0,1', 3 ],
    [ '(?:(**{B})){3}',             'aaaa', '0,3', 3 ],
);

# Read cases from a file and print what each gives. This runs in the
# interpreters started below, as the compiler is chosen at startup.
my $program = <<'PROG';
    use re 'eval';
    no warnings 'regexp';
    our $n;
    open my $cases, '<', shift @ARGV or die "open: $!";
    while (my $case = <$cases>) {
        chomp $case;
        my ($pattern, $subject) = split /\t/, $case;
        $pattern =~ s/\{A\}/{ \$n++; 1 }/g;
        $pattern =~ s/\{B\}/{ \$n++; "a" }/g;

        $n = 0;
        my $result = eval {
            $subject =~ /$pattern/
                ? join ' ', map defined $-[$_] ? "$-[$_],$+[$_]" : '-', 0 .. $#+
                : 'no match';
        } // "dies: " . $@ =~ s/ at .*//sr;
        print "$result runs $n\n";
    }
PROG

sub results {
    my @cases = @_;
    my $file = tempfile();
    open my $out, '>', $file or die "open $file: $!";
    print $out "$_->[0]\t$_->[1]\n" for @cases;
    close $out or die "close $file: $!";
    return split /\n/, fresh_perl($program, { args => [ $file ] });
}

for my $nurex (0, 1) {
    for my $fold_ii (0, 1) {
        local $ENV{PERL_NUREX} = $nurex;
        local $ENV{PERL_FOLD_II} = $fold_ii;
        my $with = "PERL_NUREX=$nurex PERL_FOLD_II=$fold_ii";

        my @got = results(@changed);
        for my $case (@changed) {
            is(shift @got, $case->[2], "'$case->[1]' =~ /$case->[0]/, $with");
        }

        @got = results(@unchanged);
        for my $case (@unchanged) {
            is(shift @got, $case->[2], "'$case->[1]' =~ /$case->[0]/, $with");
        }

        @got = results(@modes);
        for my $case (@modes) {
            is(shift @got, $case->[2], "'$case->[1]' =~ /$case->[0]/, $with");
        }

        @got = results(@rejected);
        for my $case (@rejected) {
            local $::TODO = 'the iteration beyond the minimum is not tried'
                if $case->[3];
            is(shift @got, $case->[2], "'$case->[1]' =~ /$case->[0]/, $with");
        }

        @got = results(@optimistic);
        for my $case (@optimistic) {
            my ($pattern, $subject, $expect, $most) = @$case;
            my ($offsets, $runs) = split / runs /, shift(@got) // '';
            is($offsets, $expect, "'$subject' =~ /$pattern/, $with");
            ok($runs && $runs <= $most, "... runs its block 1 to $most times")
                or diag("it ran " . ($runs // 'an unknown number of') . " times");
        }
    }
}

# A test must not become more expensive for having a count. The program has
# no loop that goes round more than once.
for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;
    for my $case (
        # Anchors, boundaries and the empty group
        [ '^{3}a',                  0 ],
        [ '(?:^|\b){2,}a',          0 ],
        [ 'a(?:\b){5}',             0 ],
        [ 'a(?:\b{wb}){2}',         0 ],
        [ '(?:){4}a',               0 ],

        # Lookarounds that hold no group, block, call or verb
        [ '(?=a){3}a',              0 ],
        [ '(?!b)+a',                0 ],
        [ '(?<=a){2,3}b',           0 ],
        [ '(?<!a)*b',               0 ],
        [ '(?:(?=a)(?!b)){3}a',     0 ],
        [ '(*clear_capture_mode:(?=a)+)a',          0 ],
        [ '(*clear_capture_mode:(?:^|\b){2,3})a',   0 ],
        [ '(?=(?:ab|c)d){3}\w',     0 ],

        # Bodies that are not tests, to show that a loop is recognized
        [ '(?=(a)){3}a',            1 ],
        [ '(?=(?1)){3}(a)',         1 ],
        [ '(?:(?(?{1})|)){3}a',     1 ],
        [ '(?:(*PRUNE)|)+a',        0 ],
    ) {
        my ($pattern, $loops) = @$case;
        my $dump = fresh_perl("no warnings 'regexp'; use re Debug => 'DUMP'; qr'$pattern';",
                              { stderr => 1 });
        like($dump, qr/\bEND\b/, "/$pattern/ was dumped, PERL_NUREX=$nurex");

        my $loop = $dump =~ /CURLYX?\S*\{(?:\d+,(?:[2-9]|\d\d|INFTY))\}/;
        is(!!$loop, !!$loops, "... and has " . ($loops ? 'a' : 'no') . " loop");
    }
}

done_testing;
