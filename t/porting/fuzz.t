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
require Fuzz::Build;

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
# With $FAULT set, the second variant goes wrong at statement 4. The fault
# "build" only shows under a build which sets FUZZ_STUB_ODD for its children.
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
            $text .= "eval { T(grep { 0 } 1) };\n" if $FAULT eq 'unnamed';
            $text .= "T('actor', [1], 2);\n" if $FAULT eq 'shifted';
            $text .= "ck_same('a list', [1, undef], [1, 2]);\n" if $FAULT eq 'unexpected';
            $text .= "T('actor', 'ghost', 7);\n" if $FAULT eq 'poison';
            $text .= "kill 'SEGV', \$\$; sleep 5;\n" if $FAULT eq 'signal';
            $text .= "exit 0;\n" if $FAULT eq 'stops';
            $text .= "T('actor', 'odd') if \$ENV{FUZZ_STUB_ODD};\n" if $FAULT eq 'build';
        }
        $text .= "ck_same('a list', [1, [2]], [1, [2]]);\n";
        $text .= "bad('a value nothing should be given was recorded') if recorded(qr/\\|ghost /);\n";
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

# A fault which records an event of its own makes the variants differ as
# well, so some of these are failures of two kinds.
for my $fault (
    [ differs    => 'differs-two',           'a variant which records another event' ],
    [ warns      => 'stderr',                'a warning' ],
    [ invariant  => 'invariant',             'a broken invariant' ],
    [ unnamed    => 'differs-two invariant', 'an event recorded with no actor, in an eval' ],
    [ shifted    => 'differs-two invariant', 'an event recorded with a value where its name belongs' ],
    [ unexpected => 'invariant',             'a value which is not the one the program expected' ],
    [ poison     => 'differs-two invariant', 'a recorded value which the program looks for at its end' ],
    [ signal     => 'crash-signal',          'death by a signal' ],
    [ stops      => 'truncated',             'a program which stops before its end marker' ],
) {
    local $Fuzz::Plugin::Stub::FAULT = $fault->[0];
    is(kinds($stub, $model), $fault->[1], "$fault->[2] is reported as: $fault->[1]");
}

{
    local $Fuzz::Plugin::Stub::FAULT = 'warns';
    local @Fuzz::Plugin::Stub::EXPECTED = (qr/^a note$/);
    is(kinds($stub, $model), '', 'a line the plugin expects on standard error is not a failure');
}

# ---- several builds ----

# A failure is reported once for each signature, with the build it was
# first seen on, which is the one to reproduce it with, and with every
# build which showed it.
{
    local $Fuzz::Plugin::Stub::FAULT = 'differs';
    my @builds = map { { %$perl, name => $_ } } qw(first second);
    my $case = Fuzz::Oracle::judge_case($stub, $model, \@builds, $dir, @limits);
    my @failures = @{ $case->{failures} };

    is(join(' ', map { $_->{kind} } @failures), 'differs-two', 'a failure which two builds show is reported once');
    is("@{ $failures[0]{perls} }", 'first', '... for the first build which showed it');
    is("@{ $failures[0]{builds} }", 'first second', '... with every build which showed it');
}

{
    local $Fuzz::Plugin::Stub::FAULT = 'build';
    my @builds = ({ %$perl, name => 'first' }, { %$perl, name => 'second', env => { FUZZ_STUB_ODD => 1 } });
    my $case = Fuzz::Oracle::judge_case($stub, $model, \@builds, $dir, @limits);
    my @failures = sort { $a->{kind} cmp $b->{kind} } @{ $case->{failures} };

    is(join('; ', map { "$_->{kind}: @{ $_->{builds} }" } @failures),
       'build-second: first second; differs-two: second',
       'a fault of one build is a difference between builds, and between variants under that build');
    is(join(' ', map { Fuzz::Oracle::pointed_at($_->{kind}, $_->{builds}, 2) } @failures), 'second second',
       '... and both failures point at that build');
}

is(Fuzz::Oracle::pointed_at('invariant', [qw(b a)], 3), 'a+b', 'a failure points at the builds which showed it');
is(Fuzz::Oracle::pointed_at('invariant', [qw(b a)], 2), 'every build', '... or at none in particular');

# ---- the reducer ----

{
    local $Fuzz::Plugin::Stub::FAULT = 'differs';
    my $still_fails = sub { kinds($stub, $_[0]) eq 'differs-two' };
    my $reduced = Fuzz::Reduce::reduce($model, $still_fails);
    is(join(' ', map { $_->{n} } @{ $reduced->{statements} }), '4',
       'the reducer keeps the one statement the failure needs');
    is(scalar @{ $model->{statements} }, 6, '... and leaves the model it was given alone');
}

# A held block is shortened like any other, and its statements are never
# moved out of it.
{
    my $held = Fuzz::Build::held('if (1)', [ map { Fuzz::Build::raw("step($_);") } 1 .. 3 ], ' # end');
    my $nodes = [ Fuzz::Build::raw('before();'), $held ];

    is(join('|', Fuzz::Build::lines($nodes, 0)),
       'before();|if (1) {|    step(1);|    step(2);|    step(3);|} # end',
       'a held block is written as a block');
    is(scalar(Fuzz::Build::flatten($nodes)), 5, '... and its statements are found inside it');

    # Fails for as long as the second step is there, wherever it is.
    my $has_two = sub { scalar grep { ($_->{t} // '') eq 'step(2);' } Fuzz::Build::flatten($_[0]{body}) };
    my $reduced = Fuzz::Reduce::reduce({ body => $nodes }, $has_two);
    is(join('|', Fuzz::Build::lines($reduced->{body}, 0)), 'if (1) {|    step(2);|} # end',
       '... which the reducer shortens without unwrapping the block');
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

# ---- what the iter plugin compares ----

# A variant which writes a loop in another form is held to the same items
# at the same moments. If the loop can be left before its end, the place
# of its source's cleanup is not compared, because nothing says when a
# loop lets go of its source.
{
    my $iter = Fuzz::plugin('iter');

    # One loop over a generator source, in the body of a generator or in
    # the root sub, with these statements after the one which records
    # the item.
    my $model_with = sub {
        my ($where, @more) = @_;
        my @nodes = (
            Fuzz::Build::raw('my $s1 = mk_g2($TA, "$A>g2.2", 0);'),
            {
                k    => 'consume', id => 3, var => '$v3', form => 'for', alts => ['step'],
                src  => { var => '$s1', kind => 'gen', class => 'stateful' },
                body => [ Fuzz::Build::raw(q{T($A, 'item', $v3);}), @more ],
            },
        );
        return {
            factories => [ { name => 'mk_g1', body => $where eq 'gen' ? \@nodes : [] } ],
            tasks     => [],
            root      => { body => $where eq 'gen' ? [] : \@nodes },
        };
    };
    my $leaves_early = $model_with->('root', Fuzz::Build::raw(q{die "boom 4\n";}));

    my $reference = { name => 'task',  level => 'exact' };
    my $same_form = { name => 'later', level => 'exact' };
    my $other_form = { name => 'alt1', level => 'exact', alt => 1 };

    my $compare = sub {
        my ($model, $variant, $left, $right) = @_;
        my @groups = map { $iter->normalise($model, $variant, $reference, $_) } $left, $right;
        return Fuzz::Oracle::difference(@groups) ? 'differ' : 'agree';
    };

    my @source_last  = ('T0|item 1', 'T0|defer 5', 'T0|defer 4', 'T0>g2.2|defer 2', 'T0|caught');
    my @source_first = ('T0|item 1', 'T0>g2.2|defer 2', 'T0|defer 5', 'T0|defer 4', 'T0|caught');

    is($compare->($leaves_early, $other_form, \@source_last, \@source_first), 'agree',
       'iter: another loop form may let go of its source at another moment');
    is($compare->($leaves_early, $same_form, \@source_last, \@source_first), 'differ',
       '... which the same form may not');

    my @other_item = map { s/item 1/item 2/r } @source_first;
    is($compare->($leaves_early, $other_form, \@source_last, \@other_item), 'differ',
       '... and the items are still compared');

    my @no_cleanup = grep { !/g2\.2\|defer/ } @source_first;
    is($compare->($leaves_early, $other_form, \@source_last, \@no_cleanup), 'differ',
       '... and so is whether the source was cleaned up at all');

    my @own_order = ('T0|item 1', 'T0>g2.2|defer 2', 'T0|defer 4', 'T0|defer 5', 'T0|caught');
    is($compare->($leaves_early, $other_form, \@source_last, \@own_order), 'differ',
       '... and the order of the cleanup which is not the source\'s');

    is($compare->($model_with->('root'), $other_form, \@source_last, \@source_first), 'differ',
       'iter: a loop which only records its items ends with its source, and is compared exactly');
    is($compare->($model_with->('gen'), $other_form, \@source_last, \@source_first), 'agree',
       '... unless it is in a generator, which can be dropped part-way');

    # The generator a task was handed is its second parameter, and has a
    # label which starts with an M.
    my $handed = $model_with->('root', Fuzz::Build::raw(q{die "boom 4\n";}));
    $handed->{root}{body}[1]{src}{var} = '$p[1]';
    my @handed_last  = map { s/T0>g2\.2/MT0.1/r } @source_last;
    my @handed_first = map { s/T0>g2\.2/MT0.1/r } @source_first;

    is($compare->($handed, $other_form, \@handed_last, \@handed_first), 'agree',
       'iter: the same goes for a loop over the generator a task was handed');
}

done_testing();
