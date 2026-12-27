#!perl

# m?PATTERN? matches only once between calls to reset(), whatever regex engine
# compiles the pattern. XS::APItest has a minimal engine for this, which looks
# for the text of the pattern as it is written.

use strict;
use warnings;

BEGIN { require '../../t/test.pl' }

use Config;
use XS::APItest ();

# Objects of each engine, which an operator can get in place of a string
my %object = (
    perl => qr/a/,
    re   => do { use re Debug => 'RECORD'; qr/a/ },
);
{
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
    $object{other} = qr/a/;
}
{
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine(1) }
    $object{op_comp} = qr/a/;
}

# An operator for each engine that can be in scope
my %match = (
    perl => sub { "ab" =~ m?$_[0]? ? 1 : 0 },
    re   => do { use re Debug => 'RECORD'; sub { "ab" =~ m?$_[0]? ? 1 : 0 } },
);
{
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
    $match{other} = sub { "ab" =~ m?$_[0]? ? 1 : 0 };
}
{
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine(1) }
    $match{op_comp} = sub { "ab" =~ m?$_[0]? ? 1 : 0 };
}

# A pattern that is known at compile time
my %constant = (
    perl => sub { "ab" =~ m?a? ? 1 : 0 },
    re   => do { use re Debug => 'RECORD'; sub { "ab" =~ m?a? ? 1 : 0 } },
);
{
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
    $constant{other} = sub { "ab" =~ m?a? ? 1 : 0 };
}
{
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine(1) }
    $constant{op_comp} = sub { "ab" =~ m?a? ? 1 : 0 };
}

# Under threads a pattern of these engines that is compiled again forgets that
# the operator has matched
my $todo = $Config{useithreads} && "state of m?? with another engine";
my %forgets = (other => 1, op_comp => 1);

sub reset_elsewhere {
    package Elsewhere;
    reset;
}

# Patterns to use one after the other, and which of them match
my @lists = (
    [ "the same string",       "100",  "a", "a", "a" ],
    [ "strings that change",   "1000", "a", "b", "b", "a" ],
    [ "no match at first",     "0100", "z", "a", "b", "a" ],
    (map { [ "objects ($_)",   "100",  ($object{$_}) x 3 ] } sort keys %object),
    (map {
        [ "string and objects ($_)", "01000", "z", $object{$_}, "b", $object{$_}, "a" ]
    } sort keys %object),
    [ "objects of all engines", "01000", "z", map $object{$_}, sort keys %object ],
);

for my $engine (sort keys %match) {
    my $code = $match{$engine};

    for my $list (@lists) {
        my ($name, $expect, @patterns) = @$list;
        my $last = $patterns[-1];
        local $::TODO = $todo
            if $forgets{$engine} && grep !ref, @patterns[1 .. $#patterns];

        reset;
        is(join("", map $code->($_), @patterns), $expect, "$engine: $name");

        reset_elsewhere();
        is($code->($last), 0, "$engine: $name: after reset in another package");

        reset;
        is(join("", map $code->($_), $last, $last), "10",
           "$engine: $name: after reset");
    }

    $code = $constant{$engine};
    reset;
    is($code->() . $code->(), "10", "$engine: constant pattern");
    reset;
    is($code->() . $code->(), "10", "$engine: constant pattern: after reset");
}

SKIP: {
    skip("no threads", 1) unless $Config{useithreads};
    require threads;

    for my $engine (sort keys %match) {
        my $code = $match{$engine};

        for my $pattern ("a", $object{$engine}) {
            my $name = ref $pattern ? "object" : "string";
            local $::TODO = $todo if $forgets{$engine};

            # A thread starts with the state of the operator in its parent, and
            # has its own from then on.
            my $run = sub {
                my $first = join "", map $code->($_), "b", $pattern;
                reset;
                return $first . join "", map $code->($_), $pattern, "b";
            };

            reset;
            is(threads->create($run)->join, "1010",
               "$engine: $name in a thread, not matched before");
            is(join("", map $code->($_), $pattern, "b"), "10",
               "$engine: $name in the parent, which has not matched yet");
            is(threads->create($run)->join, "0010",
               "$engine: $name in a thread, matched before");
            {
                local $::TODO = "" if ref $pattern;
                is($code->($pattern), 0,
                   "$engine: $name in the parent after reset in a thread");
            }

            my $nested = threads->create(sub {
                my $inner = threads->create($run)->join;
                return $inner . $code->($pattern);
            })->join;
            is($nested, "00100", "$engine: $name in a nested thread");
        }
    }
}

done_testing();
