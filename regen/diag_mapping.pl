#!/usr/bin/env perl

use strict;
use warnings;
use charnames ':full';
use FindBin qw($RealBin);

my $tap = @ARGV == 1 && $ARGV[0] eq '--tap';
die "Usage: perl regen/diag_mapping.pl [--tap]\n" if @ARGV && !$tap;

chdir "$RealBin/.." or die "Cannot enter Perl source tree: $!\n";
require './regen/diag_lib.pm';
require './regen/diag_classes.pm';
require './regen/warnings_data.pm';
require './regen/diag_catalog.pm';
my $conf = Diag::Catalog->load(languages => [], skip_documentation => 1);

my $diagnostics = Diag::Migration::diagnostics($conf);
my $model       = Diag::Classes::build_model(
    $diagnostics,
    $conf->{diagnostic_classes},
    Perl::Regen::Warnings::tree(),
    Diag::Migration::read_source('warnings.h')
);
my $workbook = Diag::Classes::workbook($model);
my $registry = Diag::Classes::registry_report($model);

# The diagnostic review tools read this registry, so the generic
# regeneration test, which discovers this script too, checks that it still
# matches the catalog. The workbook is only printed for review.
my $path = 'Porting/diag-review/diagnostic-class-registry.tsv';
if ($tap) {
    my $matches = Diag::Migration::read_source($path) eq $registry;
    print( $matches ? 'ok' : 'not ok', " - $path matches the diagnostic class model\n" );
    exit( $matches  ? 0    : 1 );
}

print $workbook;

open my $out, '>', $path or die "Cannot write $path: $!\n";
print {$out} $registry;
close $out or die "Cannot close $path: $!\n";
