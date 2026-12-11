#!./perl

# An eval which catches an exception inside a defer or finally block,
# when the block runs because its scope is being unwound by a die.
#
# With PERL_RC_STACK the die op runs under pp_wrap(), which leaves the
# argument stack split while the scopes unwind. runops_wrap() then gives
# the block's run loop an extra JMPENV, the inner eval names that JMPENV
# as the one to restart it, and the restart has to be handed back to the
# code which runs the block. When it was not, the inner exception went on
# to an outer frame, which resumed the block in the wrong run loop.
#
# Each case runs in its own interpreter because the failure ended the
# program quietly with exit status 0, or tripped an assertion.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

plan 9;

my $prelude = <<'PERL';
use feature qw(defer try);
no warnings;
PERL

fresh_perl_is($prelude . <<'PERL', "defer saw inner\ncaught outer\nend", {},
sub f {
    defer { eval { die "inner\n" }; print "defer saw $@" }
    die "outer\n";
}
eval { f() };
print "caught $@";
print "end\n";
PERL
    'eval in a defer block run by a die out of a sub');

fresh_perl_is($prelude . <<'PERL', "defer saw inner\ncaught outer\nend", {},
eval {
    for my $i (1) {
        defer { eval { die "inner\n" }; print "defer saw $@" }
        die "outer\n";
    }
};
print "caught $@";
print "end\n";
PERL
    'eval in a defer block run by a die out of a loop body');

fresh_perl_is($prelude . <<'PERL', "finally saw inner\ncaught again\nend", {},
eval {
    try { die "outer\n" }
    catch ($e) { die "again\n" }
    finally { eval { die "inner\n" }; print "finally saw $@" }
};
print "caught $@";
print "end\n";
PERL
    'eval in a finally block run by a die out of the catch block');

# Each eval has to be restarted in turn, and so does one inside a defer
# block which itself runs during the unwinding of an eval in a defer block.
fresh_perl_is($prelude . <<'PERL',
sub f {
    defer {
        eval { die "one\n" };
        print "saw $@";

        eval {
            defer { eval { die "nested\n" }; print "nested saw $@" }
            die "two\n";
        };
        print "saw $@";

        eval { die "three\n" };
        print "saw $@";
    }
    die "outer\n";
}
for my $round (1, 2) {
    eval { f() };
    print "caught $@";
}
print "end\n";
PERL
    join("\n", ("saw one", "nested saw nested", "saw two", "saw three",
                "caught outer") x 2, "end"), {},
    'several evals and a nested defer block during unwinding');

# An exception which leaves the defer block replaces the one in flight,
# after an eval in the same block has caught another.
fresh_perl_is($prelude . <<'PERL', "caught from defer\nend", {},
sub f {
    defer { eval { die "inner\n" }; die "from defer\n" }
    die "outer\n";
}
eval { f() };
print "caught $@";
print "end\n";
PERL
    'die from a defer block after its eval has caught an exception');

# The scopes are destroyed once each, and the exception objects with them.
fresh_perl_is($prelude . <<'PERL',
package Counted {
    sub new     { bless [ $_[1] ] }
    sub DESTROY { print "destroy $_[0][0]\n" }
}
sub f {
    my $lexical = Counted->new('lexical');
    defer {
        eval { die Counted->new('inner') };
        print "defer saw ", ref $@, "\n";
        undef $@;
    }
    die Counted->new('outer');
}
eval { f(1, 2, 3) };
print "caught $@->[0]\n";
undef $@;
print "end\n";
PERL
    join("\n", "defer saw Counted", "destroy inner", "destroy lexical",
               "caught outer", "destroy outer", "end"), {},
    'exception objects are freed once');

# The die here is inside a tied FETCH, which the addition calls.
fresh_perl_is($prelude . <<'PERL',
sub f {
    defer { eval { die "inner\n" }; print "defer saw $@" }
    die "outer\n";
}
package Tied {
    sub TIESCALAR { bless [] }
    sub FETCH     { eval { main::f() }; print "FETCH caught $@"; 5 }
}
tie my $tied, 'Tied';
my $sum = eval { $tied + 1 };
print "sum $sum, error '$@'\n";
PERL
    "defer saw inner\nFETCH caught outer\nsum 6, error ''", {},
    'eval in a defer block run by a die inside a tied FETCH');

# With no eval around it the die ends the program, and the defer block
# runs as the program exits.
fresh_perl_is($prelude . <<'PERL', "outer\ndefer saw inner", { stderr => 1 },
$| = 1;
defer { eval { die "inner\n" }; print "defer saw $@" }
die "outer\n";
PERL
    'eval in a defer block run by an uncaught die');
is($? >> 8, 255, 'the uncaught die still sets the exit status');
