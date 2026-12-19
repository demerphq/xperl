#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
    skip_all('requires -DPERL_NUREX') unless defined &re::_is_nurex;
}

use strict;
use warnings;

{
    local $ENV{PERL_NUREX} = 1;
    like(runperl(prog => q{
        use re Debug => qw(DUMP);
        my $rx = qr/a*?b+[cd]{2,5}/;
    }, stderr => 1), qr/MINMOD.*STAR.*PLUS.*CURLY/s,
       'simple unbounded repeats omit the explicit bounds');

    my $repeats = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my @rx = (qr/(a)+b/, qr/(ab|cd)+ab/, qr/(a|bc)+d/, qr/(a(b))+c/);
    }, stderr => 1);
    like($repeats, qr/repeat #\d+ at byte 0 -> CURLYN.*Final program.*CURLYN.*repeat #\d+ at byte 0 -> CURLYM.*Final program.*CURLYM.*CURLYX.*CURLYX/s,
         'fixed repeats specialize while variable widths and inner captures keep loop state');

    is(runperl(prog => q{
        sub compile { qr/$_[0]/ }
        my $prefix = q{\A} . (q{.} x 1020) . q{a(?:b)};
        my $text = (q{x} x 1020) . q{ab};
        for my $case ([q{(}, q{Unmatched (}, q{x}],
                      [q{\k<missing>}, q{Reference to nonexistent named group}, q{y}]) {
            my ($bad, $message, $end) = @$case;
            eval { compile($prefix . $bad) };
            print q{error } if index($@, $message) >= 0;
            my $rx = compile($prefix . q{(?<unit>c(?:d))(?&unit)} . $end . q{\z});
            print qq{$+{unit} } if ($text . q{cdcd} . $end) =~ $rx;
        }
    }, stderr => 1), 'error cd error cd ',
       'parse and binding failures after index growth leave the next compilation intact');
}

done_testing();
