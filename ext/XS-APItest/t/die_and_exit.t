#!perl
#
# Tests for die_and_exit() in util.c, which reports an exception as an
# uncaught die and ends the process with _exit(), or with exit() when
# asked to.

use strict;
use warnings;

use Test::More;
use XS::APItest;

my $count = 0;

# Run code in a fresh perl with XS::APItest loaded; return its combined
# output and exit status.
sub run_child {
    my ($code) = @_;
    my $file = "die_and_exit_$$" . '_' . ++$count . '.pl';
    open my $fh, '>', $file or die "Can't write $file: $!";
    print $fh "use strict; use warnings; use XS::APItest;\n", $code;
    close $fh or die "Can't close $file: $!";
    my @inc = map { "-I$_" } grep { !ref } @INC;
    my $out = `"$^X" @inc $file 2>&1`;
    my $status = $?;
    unlink $file;
    return ($out, $status >> 8, $status & 127);
}

{
    my ($out, $code, $signal) = run_child(<<'EOT');
END { print "END ran\n" }
package Guard { sub DESTROY { print "DESTROY ran\n" } }
our $guard = bless {}, 'Guard';
$| = 0;
print "buffered";
eval {
    XS::APItest::die_and_exit::die_and_exit("boom\n", 7);
};
print "eval returned\n";
EOT
    is $code, 7, 'the process exits with the given code';
    is $signal, 0, 'and not by a signal';
    like $out, qr/buffered/, 'buffered output is flushed';
    like $out, qr/^boom$/m, 'the exception is printed';
    unlike $out, qr/eval returned/, 'an eval does not catch it';
    unlike $out, qr/END ran/, 'END blocks do not run';
    unlike $out, qr/DESTROY ran/, 'global destruction does not run';
}

{
    my ($out, $code) = run_child(<<'EOT');
for my $i (1) {
    local $SIG{__DIE__} = sub {
        print "die hook saw: $_[0]";
        print "in eval: ", ($^S ? 1 : 0), "\n";
        last;
    };
    eval { XS::APItest::die_and_exit::die_and_exit("from loop\n", 9) };
}
print "escaped the loop\n";
EOT
    is $code, 9, 'loop control in the die hook does not stop the exit';
    like $out, qr/^die hook saw: from loop$/m, 'the die hook runs';
    like $out, qr/^in eval: 0$/m, 'the die hook sees no enclosing eval';
    unlike $out, qr/escaped the loop/, 'loop control cannot leave the hook';
}

{
    my ($out, $code) = run_child(<<'EOT');
local $SIG{__DIE__} = sub { die "hook replaced: $_[0]" };
eval { XS::APItest::die_and_exit::die_and_exit("original\n", 11) };
print "eval returned\n";
EOT
    is $code, 11, 'a dying die hook does not change the exit code';
    like $out, qr/hook replaced: original/, 'what the die hook throws is reported';
    unlike $out, qr/eval returned/, 'and is not caught by an outer eval';
}

{
    my ($out, $code) = run_child(<<'EOT');
eval { die "first\n" };
my $caught = ${^ERROR_OBJ};
local $SIG{__EXCEPT__} = sub {
    my ($e) = @_;
    print "except hook: ", ref $e, " ",
        join(',', map { $_->code } @{ $e->contents }), "\n";
};
XS::APItest::die_and_exit::die_and_exit($caught, 12);
EOT
    is $code, 12, 'an exception object is accepted';
    like $out, qr/^except hook: XPerl::Exception ERROR_USER_TEXT$/m,
        'the exception hook sees the canonical exception';
    like $out, qr/^first$/m, 'and its message is printed';
}

{
    my ($out, $code) = run_child(<<'EOT');
END { print "END ran\n" }
$| = 0;
print "buffered\n";
XS::APItest::die_and_exit::die_and_exit("normal\n", 13, 1);
EOT
    is $code, 13, 'the normal flag keeps the exit code';
    like $out, qr/^normal$/m, 'the exception is printed';
    like $out, qr/^END ran$/m, 'END blocks run with the normal flag';
}

done_testing;
