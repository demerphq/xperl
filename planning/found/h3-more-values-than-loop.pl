# Returning MORE values than the loop holds does not trip the assertion,
# but the loop's items have still been overwritten when the loop resumes.
use feature qw(defer try); no warnings;

sub f {
    for my $v (map { "item$_" } 1 .. 3) {
        print "iter $v\n";
        try {
            defer { die "oops\n" }
            return map { "ret$_" } 1 .. 5;
        }
        catch ($e) { }
    }
    return "end";
}

my @r = f();
print "got @r\n";
