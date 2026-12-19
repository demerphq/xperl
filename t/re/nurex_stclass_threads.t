#!./perl

use strict;
use warnings;
my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(1);
chdir 't' if -d 't';
require './test.pl';
set_up_inc('../lib');
skip_all_without_config('useithreads');
skip_all_if_miniperl('no dynamic loading on miniperl, no threads');

# The first class can consume the whole run. The second cannot match
# any character given back. Cloning the regexp must preserve both the
# possessive loop and the start class that skips the remaining starts.
my $trace = fresh_perl(q{
    use threads;
    use re 'debug';
    sub probe {
        for my $n (10, 100, 1000) {
            warn "begin $n\n";
            my @parts = split /[.;]+[\'\"]+/, '.' x $n;
            die "unexpected split" unless @parts == 1 && $parts[0] eq '.' x $n;
            warn "end $n\n";
        }
    }
    probe();
    threads->create(\&probe)->join();
    warn "done\n";
}, {});
like($trace, qr/^done$/m, 'split returns the entire run');
for my $n (10, 100, 1000) {
    my @runs = $trace =~ /^begin $n\n(.*?)^end $n$/msg;
    is(scalar @runs, 2, "parent and worker both split $n characters");
    for my $who (qw(parent worker)) {
        my $run = shift(@runs) // '';
        my @counts = $run =~ /can match (\d+) times/g;
        is("@counts", "$n 0", "$who tries one run of $n and one failing follower");
    }
}
done_testing();
