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
    my ($op) = $jump =~ /^(\w+)/;
    is $after, 1, "$jump cannot leave the sub";
    like $@, qr/^Can't "$op" out of a contained sub/,
        "$jump reports a contained escape";
}

# The kind passed in cflags names the code in the message.
for my $kind ([ 'call_as_fork_hook',     'a fork hook' ],
              [ 'call_as_fork_sub_body', 'a fork_sub body' ]) {
    my ($func, $what) = @$kind;
    my $call = \&{"XS::APItest::contained::$func"};
    my $after = 0;
    OUTER: for my $i (1) {
        $call->(sub { no warnings 'exiting'; next OUTER });
        $after = 1;
    }
    is $after, 1, "$func: the caller's loop carries on";
    like $@, qr/^Can't "next" out of \Q$what\E/, "$func names $what";
}

# A label found nowhere is reported the same way: the sub cannot see the
# caller's code to tell whether the caller has it.
{
    my $code = eval "sub { no warnings 'exiting'; last NOWHERE }" or die $@;
    XS::APItest::contained::call($code);
    like $@, qr/^Can't "last" out of a contained sub/, 'a label found nowhere';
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

# With PERL_CALL_CONTAINED_EXIT_NOW, exit ends the process at once: no
# scope is unwound, so neither destructors nor END blocks run.
my $file = "call_sv_contained_$$.pl";
open my $fh, '>', $file or die "Can't write $file: $!";
print $fh <<'EOT';
use XS::APItest;
package Guard { sub DESTROY { print "DESTROY ran\n" } }
END { print "END ran\n" }
$| = 1;
{
    my $guard = bless {}, 'Guard';
    XS::APItest::contained::call_exit_now(sub { eval { exit 5 }; print "eval caught exit\n" });
    print "returned\n";
}
EOT
close $fh;
my @inc = map { "-I$_" } grep { !ref } @INC;
my $out = `"$^X" @inc $file 2>&1`;
is $? >> 8, 5, 'a trapped exit keeps its status';
is $out, '', 'nothing runs after a trapped exit';

$out = `"$^X" @inc -MXS::APItest -e "END { print qq{END ran\\n} } XS::APItest::contained::call(sub { exit 3 })" 2>&1`;
is $? >> 8, 3, 'without the flag exit is a normal exit';
is $out, "END ran\n", 'and runs END blocks';
unlink $file;

done_testing;
