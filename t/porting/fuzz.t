#!./perl -w

# Tests for the fuzz tester in Porting/fuzz: that each plugin generates
# the same programs from the same seeds and that those programs pass, and
# that the framework notices a failure and can reduce it. A handful of
# seeds is enough here. Campaigns are run by hand, with fuzz.pl.

BEGIN {
    @INC = '..' if -f '../TestInit.pm';
}
use TestInit qw(T); # T is chdir to the top level
use strict;
use warnings;
use Config;
use Cwd ();
use File::Temp ();

require './t/test.pl';

skip_all_if_miniperl('the generated programs need the full interpreter');
skip_all_without_dynamic_extension('Time::HiRes');
skip_all('the runner needs fork and /bin/sh') unless $Config{d_fork} && -x '/bin/sh';

use lib 'Porting/fuzz';
require Fuzz;
require Fuzz::Rand;
require Fuzz::Oracle;
require Fuzz::Reduce;

my $dir = File::Temp::tempdir(CLEANUP => 1);
my $perl = {
    name => 'perl',
    path => Cwd::abs_path($^X),
    inc  => Cwd::abs_path('lib'),
    env  => {},
    mem  => 2048,
    rss  => 0,
};
my @limits = (timeout => 60);

# A plugin which does very little, to show the framework what it should
# catch. Its programs record one event for each statement of the model.
# With $FAULT set, the second variant goes wrong at statement 4.
{
    package Fuzz::Plugin::Stub;

    our $FAULT = '';
    our @EXPECTED;

    sub name    { 'stub' }
    sub summary { 'a plugin for the framework to be tested with' }

    sub generate {
        my ($class, $rand, $size, $options) = @_;
        return { statements => [ map { { k => 'step', n => $_ } } 1 .. 6 ] };
    }

    sub variants { return ({ name => 'one' }, { name => 'two' }) }

    sub render {
        my ($class, $model, $variant) = @_;
        my $text = '';
        for my $step (@{ $model->{statements} }) {
            $text .= "T('actor', 'step', $step->{n});\n";
            next unless $step->{n} == 4 && $variant->{name} eq 'two';
            $text .= "T('actor', 'extra');\n" if $FAULT eq 'differs';
            $text .= "warn qq(a note\\n);\n" if $FAULT eq 'warns';
            $text .= "bad('an invariant');\n" if $FAULT eq 'invariant';
            $text .= "kill 'SEGV', \$\$; sleep 5;\n" if $FAULT eq 'signal';
            $text .= "exit 0;\n" if $FAULT eq 'stops';
        }
        return $text;
    }

    sub normalise {
        my ($class, $model, $variant, $reference, $trace) = @_;
        return { all => $trace };
    }

    sub expected_errors { return @EXPECTED }
}

sub kinds {
    my ($plugin, $model) = @_;
    my $case = Fuzz::Oracle::judge_case($plugin, $model, [$perl], $dir, @limits);
    return join ' ', sort map { $_->{kind} } @{ $case->{failures} };
}

# ---- the oracles ----

my $stub = 'Fuzz::Plugin::Stub';
my $model = $stub->generate(Fuzz::Rand->new(1), 1, {});

is(kinds($stub, $model), '', 'a program which does nothing wrong passes');

for my $fault (
    [ differs   => 'differs-two',  'a variant which records another event' ],
    [ warns     => 'stderr',       'a warning' ],
    [ invariant => 'invariant',    'a broken invariant' ],
    [ signal    => 'crash-signal', 'death by a signal' ],
    [ stops     => 'truncated',    'a program which stops before its end marker' ],
) {
    local $Fuzz::Plugin::Stub::FAULT = $fault->[0];
    is(kinds($stub, $model), $fault->[1], "$fault->[2] is a failure of kind $fault->[1]");
}

{
    local $Fuzz::Plugin::Stub::FAULT = 'warns';
    local @Fuzz::Plugin::Stub::EXPECTED = (qr/^a note$/);
    is(kinds($stub, $model), '', 'a line the plugin expects on standard error is not a failure');
}

# ---- the reducer ----

{
    local $Fuzz::Plugin::Stub::FAULT = 'differs';
    my $still_fails = sub { kinds($stub, $_[0]) eq 'differs-two' };
    my $reduced = Fuzz::Reduce::reduce($model, $still_fails);
    is(join(' ', map { $_->{n} } @{ $reduced->{statements} }), '4',
       'the reducer keeps the one statement the failure needs');
    is(scalar @{ $model->{statements} }, 6, '... and leaves the model it was given alone');
}

# ---- the plugins ----

my @names = Fuzz::plugin_names();
ok(scalar(grep { $_ eq 'pipeline' } @names), 'the plugin directory is searched');

for my $name (@names) {
    my $plugin = Fuzz::plugin($name);
    is($plugin->name, $name, "plugin $name loads and knows its name");

    for my $seed (1 .. 4) {
        my $make = sub { $plugin->generate(Fuzz::Rand->new($seed), 2, {}) };
        my ($first, $again) = ($make->(), $make->());
        my @texts = map { my $model = $_; join "\n", map { Fuzz::program($plugin, $model, $_) } $plugin->variants($model) }
                    $first, $again;
        ok($texts[0] eq $texts[1], "$name: seed $seed always gives the same program");
        is(kinds($plugin, $first), '', "$name: the program for seed $seed passes");
    }

    # The tiny grammar must at least produce programs, path after path.
    next unless $plugin->can('generate_tiny');
    my ($path, $count) = ([], 0);
    while ($path && $count < 5) {
        my $rand = Fuzz::Rand->enumerator($path);
        my $tiny = $plugin->generate_tiny($rand, {});
        ++$count if length Fuzz::program($plugin, $tiny, ($plugin->variants($tiny))[0]);
        $path = $rand->next_path;
    }
    ok($count > 0, "$name: the tiny grammar can be enumerated");
}

done_testing();
