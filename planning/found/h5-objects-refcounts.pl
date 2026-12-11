# The abandoned return again, with objects everywhere, to see whether the
# reference counts still add up: every object must be destroyed exactly
# once, and the loop must still see its own items.
use feature qw(defer try); no warnings;

my ($made, $gone) = (0, 0);
my %alive;
package Obj {
    sub new     { $made++; my $o = bless [ $_[1] ], $_[0]; $alive{$o}++; $o }
    sub DESTROY { $gone++; print "DOUBLE DESTROY of $_[0][0]\n" if --$alive{$_[0]} < 0 }
    sub v       { $_[0][0] }
}

sub f {
    my @seen;
    for my $v (Obj->new("item1"), Obj->new("item2"), Obj->new("item3")) {
        push @seen, ref $v ? $v->v : "<<$v>>";
        try {
            defer { my @junk = map { Obj->new("junk$_") } 1 .. 4; die Obj->new("exception") }
            return Obj->new("ret1"), Obj->new("ret2");
        }
        catch ($e) { }
    }
    return @seen;
}

{
    my @r = f();
    print "seen: @r\n";
}
print "made=$made gone=$gone\n";
