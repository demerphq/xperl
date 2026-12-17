use strict;
use warnings;
use File::Spec;
use File::Temp ();

# Give each test its own executable and work directory. The caller supplies
# the response code for the requests its driver sends.
sub fake_model {
    my ($directory, $body) = @_;
    my $fake_model = "$directory/fake-model";
    open my $script, '>:raw', $fake_model or die "Cannot create fake model: $!\n";
    my $test_perl = File::Spec->rel2abs($^X);
    print {$script} <<"FAKE_MODEL";
#!$test_perl
use strict;
use warnings;
my \$output;
while (\@ARGV) {
    my \$argument = shift \@ARGV;
    \$output = shift \@ARGV if \$argument eq '--output-last-message';
}
if (\$output =~ /transport/) {
    print STDERR "fake transport failure\\n";
    exit 17;
}
# Consume the prompt before responding, as the real model process does.
# Exiting early races the parent's pipe writes under parallel test load.
while (<STDIN>) { }
open my \$response, '>:raw', \$output or die \$!;
$body
close \$response or die \$!;
FAKE_MODEL
    close $script or die "Cannot close fake model: $!\n";
    chmod 0755, $fake_model or die "Cannot make fake model executable: $!\n";
    return $fake_model;
}

1;
