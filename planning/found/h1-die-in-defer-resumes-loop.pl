# A return that is abandoned part-way: the defer block dies while pp_return
# is unwinding, and a try block which the return was passing through
# catches it. The list loop then carries on, but pp_return has already
# shifted the return value down over the loop's items.
use feature qw(defer try); no warnings;

sub f {
    for my $v (map { "item$_" } 1 .. 3) {
        print "iter $v\n";
        try {
            defer { die "oops\n" }
            return "r";
        }
        catch ($e) { print "caught $e" }
    }
    return "end";
}

my @r = f();
print "got @r\n";
