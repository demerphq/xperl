#!./perl

# exit() called from a destructor. The destructor must run only once, and
# END blocks keep the final say over the exit status.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;

skip_all("exit status mapping differs on VMS") if $^O eq 'VMS';

# Run $code in a new perl, returning its output and exit status.
sub run_code {
    my ($code) = @_;
    my $output = runperl(prog => "\$| = 1; $code", stderr => 1);
    return ($output, $? >> 8);
}

my ($output, $status) = run_code(
    'package O { sub DESTROY { print qq{DESTROY\n}; exit 23 } }'
    . ' { my $o = bless {}, q{O}; }'
    . ' END { print qq{END $?\n}; $? = 5 }');
is($output, "DESTROY\nEND 23\n", 'a destructor that exits runs once');
is($status, 5, 'END sets the status after a destructor exits');

($output, $status) = run_code(
    'package W { sub DESTROY { print qq{W\n}; exit 37 } }'
    . ' package O { sub DESTROY { print qq{O\n}; exit 23 } }'
    . ' { my $w = bless {}, q{W}; my $o = bless {}, q{O}; }'
    . ' END { print qq{END $?\n} }');
is($output, "W\nO\nEND 23\n",
    'objects freed while an exit unwinds are destroyed once each');
is($status, 23, 'the exit nested in the unwinding sets the status');

($output, $status) = run_code(
    'package W { sub DESTROY { print qq{W\n}; exit 37 } }'
    . ' my $w = bless {}, q{W};'
    . ' END { print qq{END $?\n}; $? = 5 } exit 23');
is($output, "W\nEND 37\n", 'a lexical freed by exit is destroyed before END only');
is($status, 5, 'END sets the status after the exit');

($output, $status) = run_code(
    'package O { sub DESTROY { print qq{DESTROY\n}; our $keep = $_[0]; exit 23 } }'
    . ' { my $o = bless {}, q{O}; }'
    . ' END { print qq{END\n}; $? = 5 }');
is($output, "DESTROY\nEND\nDESTROY\n",
    'an object its destructor keeps alive is destroyed again later');
is($status, 23, 'its later exit sets the status');

($output, $status) = run_code(
    'package O { sub DESTROY { print qq{DESTROY\n} } }'
    . ' our $o = bless {}, q{O};'
    . ' END { $? = 5 } exit 23');
is($output, "DESTROY\n", 'global destruction still destroys objects');
is($status, 5, 'END status holds without a destructor exit');

done_testing();
