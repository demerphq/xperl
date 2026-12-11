# The same abandoned return, with no loop: the list being built for the
# assignment is on the stack when the return starts.
use feature qw(defer try); no warnings;

sub f {
    my @x = (
        (map { "item$_" } 1 .. 3),
        do {
            try {
                defer { die "oops\n" }
                return "r";
            }
            catch ($e) { }
            "tail";
        },
    );
    print "x = [@x]\n";
    return "end";
}

my @r = f();
print "got @r\n";
