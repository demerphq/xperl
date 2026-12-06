#!perl
#
# Tests for call_sv_contained() in perl.c, which calls a sub on a stack of
# its own so that loop control and goto cannot leave it.

use strict;
use warnings;

use Test::More;
use XS::APItest;

is_deeply [ XS::APItest::contained::call(sub { map { $_ * 2 } @_ }, 1, 2, 3) ],
    [ 2, 4, 6 ], 'arguments and results pass through';

my @got = (0, XS::APItest::contained::call(sub { 'x' }), 9);
is_deeply \@got, [ 0, 'x', 9 ], 'results land on the caller\'s stack';

for my $jump ('last OUTER', 'next OUTER', 'redo OUTER', 'last', 'goto OUTER') {
    my $passes = 0;
    my $after = 0;
    OUTER: for my $i (1) {
        last if $passes++;      # a guard in case goto escapes
        my $code = eval "sub { no warnings 'exiting'; $jump }" or die $@;
        XS::APItest::contained::call($code);
        $after = 1;
    }
    is $after, 1, "$jump cannot leave the sub";
    like $@, qr/Label not found|Can't find label|Can't "last" outside/,
        "$jump fails with the usual error";
}

{
    my $passes = 0;
    INNER: for my $i (1) {
        last if $passes++;
        XS::APItest::contained::call(sub {
            INNER2: for my $j (1, 2) { next INNER2 }
            'done';
        });
    }
    is $@, '', 'loops inside the sub work as usual';
}

XS::APItest::contained::call(sub { die "inside\n" });
is $@, "inside\n", 'G_EVAL catches a die';

# exit, with and without the trap.
my $file = "call_sv_contained_$$.pl";
open my $fh, '>', $file or die "Can't write $file: $!";
print $fh <<'EOT';
use XS::APItest;
END { print "END ran\n" }
$| = 1;
XS::APItest::contained::call_trap_exit(sub { exit 5 });
print "returned\n";
EOT
close $fh;
my @inc = map { "-I$_" } grep { !ref } @INC;
my $out = `"$^X" @inc $file 2>&1`;
is $? >> 8, 5, 'a trapped exit keeps its status';
is $out, "exited with 5\n", 'the caller sees the exit and END does not run';
unlink $file;

done_testing;
