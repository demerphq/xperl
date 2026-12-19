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
