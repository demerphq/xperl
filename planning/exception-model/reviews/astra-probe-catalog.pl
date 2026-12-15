use strict;
use warnings;
use Cwd qw(abs_path);
unshift @INC, abs_path("lib");
our ($CONF,$META);
chdir '../exception-proposal' or die $!;
require './regen/diag_lib.pm';
require './regen/diag_classes.pm';
require './regen/warnings_data.pm';
do './diag_conf.pl' or die $@ || $!;
my $d = Diag::Migration::diagnostics($CONF);
my $model = Diag::Classes::build_model($d, $CONF->{diagnostic_classes},
    Perl::Regen::Warnings::tree(), Diag::Migration::read_source('warnings.h'));
my (%explicit, %classes, %tags);
my ($formats, $bare, $assigned) = (0,0,0);
for my $row (@$d) {
    my $target = $model->{by_code}{$row->{code}};
    if ($target->{role} eq 'formatting helper') { $formats++; next }
    $classes{$target->{proposed_class}}++;
    if ($row->{class}) { $assigned++; $explicit{$row->{class}}++ }
    else { $bare++ }
    for my $prefix (qw(role condition)) {
        $tags{$prefix}++ if grep { /^$prefix:/ } @{$row->{tags} || []};
    }
}
printf "entries %d formats %d explicit %d in %d classes implicit %d\n",
    scalar @$d, $formats, $assigned, scalar keys %explicit, $bare;
printf "declared %d generated registry %d below Diagnostic %d singleton %d\n",
    scalar keys %{$CONF->{diagnostic_classes}}, scalar keys %{$model->{classes}},
    scalar(grep { /^XPerl::Diagnostic::/ } keys %{$model->{classes}}),
    scalar(grep { $_ == 1 } values %classes);
print "ordinary tags condition=$tags{condition} role=$tags{role}\n";
