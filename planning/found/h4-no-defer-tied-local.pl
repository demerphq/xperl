# No defer block at all: the exception comes from restoring a localised
# tied hash element while pp_return unwinds.
use feature qw(try); no warnings;

package Boom {
    sub TIEHASH { bless {}, shift }
    sub FETCH   { 1 }
    sub EXISTS  { 1 }
    sub DELETE  { 1 }
    sub STORE   { die "store $_[2]\n" if $_[2] eq 'restore'; 1 }
}

tie my %h, 'Boom';
$h{k} = 'init';

sub f {
    for my $v (map { "item$_" } 1 .. 3) {
        print "iter $v\n";
        try {
            local $h{k} = 'tmp';
            $main::armed = 1;
            return "ret1", "ret2", "ret3";
        }
        catch ($e) { print "caught $e" }
    }
    return "end";
}

{
    package Boom;
    no warnings 'redefine';
    # Die only when the saved value is put back during the unwind.
    *STORE = sub { die "on restore\n" if $main::armed && $_[2] ne 'tmp'; 1 };
}

my @r = f();
print "got @r\n";
