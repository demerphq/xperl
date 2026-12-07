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
    like $out, qr/^original$/m, 'and the original message is not displaced';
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

{
    my ($out, $code) = run_child(<<'EOT');
package Guard { sub DESTROY { print "DESTROY ran\n" } }
END { print "END ran\n" }
$| = 1;
{
    my $guard = bless {}, 'Guard';
    local $SIG{__DIE__} = sub { exit 44 };
    XS::APItest::die_and_exit::die_and_exit("before the exit\n", 15);
}
EOT
    is $code, 15, 'exit in a die hook does not change the exit code';
    like $out, qr/^before the exit$/m, 'the message is still printed';
    unlike $out, qr/DESTROY ran/, 'exit in a die hook unwinds no scope';
    unlike $out, qr/END ran/, 'and runs no END block';
}

SKIP: {
    skip 'no PerlIO::via', 3 unless eval { require PerlIO::via; 1 };
    my ($out, $code, $signal) = run_child(<<'EOT');
use PerlIO::via;
package Broken { sub PUSHED { bless {}, shift } sub WRITE { length $_[1] }
                 sub FLUSH { print STDOUT "via FLUSH ran\n"; die "flush\n" } }
END { print "END ran\n" }
$| = 1;
open my $fh, '>:via(Broken)', \my $buffer or die "open: $!";
print $fh "pending";
XS::APItest::die_and_exit::die_and_exit("via handle\n", 16);
EOT
    is $code, 16, 'a :via handle does not change the exit code';
    unlike $out, qr/via FLUSH ran/, 'a :via layer is not flushed';
    unlike $out, qr/END ran/, 'and no END block runs';
}

SKIP: {
    skip 'no SIGPIPE', 2 unless exists $SIG{PIPE};
    my ($out, $code, $signal) = run_child(<<'EOT');
pipe my $r, my $w or die "pipe: $!";
close $r;
open STDERR, '>&', $w or die "dup: $!";
XS::APItest::die_and_exit::die_and_exit("nobody reads this\n", 17);
EOT
    is $signal, 0, 'a closed STDERR pipe does not end the process by SIGPIPE';
    is $code, 17, 'the exit code is kept';
}

# Rendering the exception can run Perl code. If it exits or dies, the
# status is still the one asked for, and descriptor 2 gets what the
# exception stores, read without running Perl code.
for my $case (
    [ 'exits'      => q{use overload '""' => sub { exit 47 }, fallback => 1} ],
    [ 'dies'       => q{use overload '""' => sub { die "render died\n" }, fallback => 1} ],
) {
    my ($what, $class) = @$case;
    my ($out, $code, $signal) = run_child(<<"EOT");
package Bad { $class }
XS::APItest::die_and_exit::die_and_exit(bless([], 'Bad'), 21);
EOT
    is($code, 21, "a render that $what: exit status");
    is($signal, 0, "a render that $what: no signal");
    like($out, qr/^ERROR_USER_REFERENCE Bad=ARRAY\(0x[0-9a-f]+\) \(\S+ line \d+\)$/m,
         "a render that $what: what the exception stores is written");
}

done_testing;
