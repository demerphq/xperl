#!perl

use strict;
use warnings;
use Config;

require '../../t/test.pl';

$Config{usemultiplicity}
    or skip_all('Independent interpreters require multiplicity');

plan(8);

for my $construct_both (0, 1) {
    for my $destroy_first (0, 1) {
        for my $fold (0, 1) {
            fresh_perl_is(qq{
                use XS::APItest;
                print XS::APItest::independent_uniprop_caches(
                    $construct_both, $destroy_first, $fold);
            }, '15', {},
                "Independent property caches: construct_both=$construct_both, "
                . "destroy_first=$destroy_first, fold=$fold");
        }
    }
}
