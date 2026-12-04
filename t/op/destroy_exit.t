#!./perl

# exit() called from a destructor. The destructor stops, the free that
# called it finishes, and then the program exits. Each destructor runs
# once, and END blocks keep the final say over the exit status.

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
# Which lexical is freed first depends on the build, so check the status
# against the order the destructors ran in.
my %code = (W => 37, O => 23);
my ($first, $second) = $output =~ /\A([WO])\n([WO])\nEND (\d+)\n\z/;
ok(defined $second && $first ne $second,
    'objects freed while an exit unwinds are destroyed once each')
    or diag("got: $output");
is($status, $second && $code{$second},
    'the exit nested in the unwinding sets the status');
like($output, qr/END \Q$status\E\n\z/, 'END sees that status');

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

($output, $status) = run_code(
    'package O { sub DESTROY { print qq{$_[0]{n}\n}; exit 23 if $_[0]{n} == 3 } }'
    . ' { my @a = map { bless { n => $_ }, q{O} } 1 .. 4; }'
    . ' print qq{after\n}; END { print qq{END $?\n} }');
is($output, "4\n3\n2\n1\nEND 23\n",
    'the rest of a container is freed before the exit');
is($status, 23, 'the exit from the container sets the status');

($output, $status) = run_code(
    'package O { sub DESTROY { exit 23 } }'
    . ' my $o = bless {}, q{O};'
    . ' eval { undef $o; print qq{same statement\n}; 1 };'
    . ' print qq{after eval\n}; END { print qq{END $?\n} }');
is($output, "END 23\n", 'an eval does not catch the exit, and nothing after it runs');

SKIP: {
    require Config;
    skip('leak counts need a DEBUGGING build', 1)
        unless $Config::Config{ccflags} =~ /-DDEBUGGING\b/;
    local $ENV{PERL_DESTRUCT_LEVEL} = 2;
    ($output, $status) = run_code(
        'package O { sub DESTROY { exit 23 } }'
        . ' { my @a = map { bless [], q{O} } 1 .. 3; my $h = { o => bless {}, q{O} }; }');
    is($output, '', 'nothing leaks when a destructor exits part-way through a free');
}

done_testing();
