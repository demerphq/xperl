# Does a compact constant keep its value SV when the entry is upgraded?
# Run as ./perl -Ilib FILE from the probe build.
use strict;
use warnings;
use Scalar::Util 'refaddr';
use B;

package K { use constant PI => 3.14; }

no strict 'refs';

# Read the entry without naming \&K::PI, which would upgrade it at
# compile time.
my $entry = ${"K::"}{PI};
printf "entry before: %s\n", ref($entry) || 'not a reference';
my $value_addr = refaddr($entry);

K->can('PI');    # upgrades the entry to a glob with a constant sub

printf "entry after: %s\n", ref(\${"K::"}{PI});

my $const = B::svref_2object(*{"K::PI"}{CODE})->XSUBANY;
printf "same value SV after upgrade: %d\n",
    $value_addr == refaddr($const->object_2svref) ? 1 : 0;
