#!./perl

# Fuzz tester for the interpreter: generates programs with the plugins in
# Fuzz/Plugin, runs them and judges the results. See README.md in this
# directory, and the POD of Fuzz.pm for the plugin interface.
#
#   ./perl -Ilib Porting/fuzz/fuzz.pl --count 2000 --jobs 4

use xperl;
use FindBin ();
use lib $FindBin::Bin;
use Cwd ();
use File::Path ();
use File::Spec ();
use Getopt::Long ();
use JSON::PP ();
use Fuzz ();
use Fuzz::Rand ();
use Fuzz::Oracle ();
use Fuzz::Reduce ();

my %opt = (
    seed    => 1,
    count   => 200,
    jobs    => 1,
    timeout => 20,
    size    => 3,
    mem     => 2048,
    save    => 5,
);
my (@plugin_names, @perl_specs, @settings);

Getopt::Long::GetOptions(
    'plugin=s'     => \@plugin_names,
    'list-plugins' => \$opt{list},
    'option=s'     => \@settings,
    'seed=i'       => \$opt{seed},
    'count=i'      => \$opt{count},
    'jobs=i'       => \$opt{jobs},
    'perl=s'       => \@perl_specs,
    'timeout=f'    => \$opt{timeout},
    'size=i'       => \$opt{size},
    'keep=s'       => \$opt{keep},
    'mem=i'        => \$opt{mem},
    'save=i'       => \$opt{save},
    'show'         => \$opt{show},
    'exhaustive'   => \$opt{exhaustive},
    'path=s'       => \$opt{path},
    'reduce=s'     => \$opt{reduce},
    'signature=s'  => \$opt{signature},
    'help'         => \$opt{help},
) or usage(2);
usage(0) if $opt{help};
usage(2) if @ARGV || $opt{size} < 1 || $opt{jobs} < 1;

sub usage ($status) {
    print <<'USAGE';
fuzz.pl [options]

  --plugin NAME   a plugin to generate programs with; repeat for several,
                  which take the seeds in turn (default: every plugin)
  --list-plugins  describe the plugins and stop
  --option N=V    a setting for the plugins' grammars; repeat for several
  --seed N        first seed of the campaign (default 1)
  --count N       how many programs (default 200)
  --jobs N        how many run at once (default 1)
  --perl SPEC     an interpreter to test; repeat for several. SPEC is a
                  path, or name=NAME,path=PATH,inc=DIR,env=VAR=VALUE,
                  mem=MB,rss=MB (default: the perl running this tool)
  --timeout S     seconds each child may take (default 20)
  --mem MB        address space each child may use (default 2048)
  --size N        how large the programs are, from 1 (default 3)
  --keep DIR      where results and failing programs go
  --save N        failing programs kept for each signature and job (default 5)
  --show          print the variants of the program for --seed and stop
  --exhaustive    every program of each plugin's tiny grammar, up to
                  --count of them for each plugin
  --path LIST     with --exhaustive --show, the program on this path
  --reduce DIR    shrink the failing program saved in DIR
  --signature S   with --reduce, which of its failures to keep
USAGE
    exit $status;
}

if ($opt{list}) {
    for my $name (Fuzz::plugin_names()) {
        my $plugin = Fuzz::plugin($name);
        say "$name: ", $plugin->summary, $plugin->can('generate_tiny') ? '' : ' (no --exhaustive)';
        my %about = $plugin->can('options') ? $plugin->options : ();
        say "    --option $_=...  $about{$_}" for sort keys %about;
    }
    exit 0;
}

my %setting = map { /\A(\w+)=(.*)\z/s ? ($1 => $2) : die "--option wants NAME=VALUE, not '$_'\n" } @settings;
my @plugins = map { Fuzz::plugin($_) } @plugin_names ? @plugin_names : Fuzz::plugin_names();
my $perls = [ map { perl_spec($_) } @perl_specs ? @perl_specs : Cwd::abs_path($^X) ];

# A setting which none of the plugins in use knows is a mistake, and would
# otherwise be ignored without a word.
for my $setting (sort keys %setting) {
    my @known = map { my %about = $_->can('options') ? $_->options : (); keys %about } @plugins;
    die "--option $setting: no plugin in use has that option (see --list-plugins)\n"
        unless grep { $_ eq $setting } @known;
}

# An interpreter under test, with where its library is and what its
# children need in their environment.
sub perl_spec ($spec) {
    my %perl = (env => {}, mem => $opt{mem}, rss => 0);

    for my $field ($spec =~ /=/ ? split(/,/, $spec) : "path=$spec") {
        my ($key, $value) = split /=/, $field, 2;
        die "--perl: unknown field '$key' in '$spec'\n" unless $key =~ /^(?:name|path|inc|env|mem|rss)$/;

        if ($key eq 'env') {
            my ($variable, $setting) = split /=/, $value, 2;
            $perl{env}{$variable} = $setting;
        }
        else {
            $perl{$key} = $value eq 'none' ? 0 : $value;
        }
    }

    die "--perl: '$spec' names no path\n" unless defined $perl{path};
    $perl{path} = Cwd::abs_path($perl{path}) // die "--perl: no such file $perl{path}\n";
    $perl{inc} //= File::Spec->catdir((File::Spec->splitpath($perl{path}))[1], 'lib');
    $perl{name} //= (File::Spec->splitdir((File::Spec->splitpath($perl{path}))[1]))[-2] // 'perl';
    return \%perl;
}

# The model for one case. A case is a plugin and either a seed or, for an
# exhaustive run, a path through the choices of the plugin's tiny grammar
# written as numbers joined by commas.
sub model_for ($plugin, $id) {
    return $plugin->generate_tiny(Fuzz::Rand->enumerator([ split /,/, $id ]), \%setting) if $opt{exhaustive};
    return $plugin->generate(Fuzz::Rand->new($id), $opt{size}, \%setting);
}

# The command-line options which name a case, for the comment at the top
# of every program.
sub header ($plugin, $id) {
    my $how = join ' ', '--plugin', $plugin->name,
        ($opt{exhaustive} ? "--exhaustive --path '$id'" : "--seed $id --size $opt{size}"),
        map { "--option $_=$setting{$_}" } sort keys %setting;
    return ("case: $how", "regenerate: ./perl -Ilib Porting/fuzz/fuzz.pl $how --show");
}

if ($opt{show}) {
    my $plugin = $plugins[0];
    my $id = $opt{exhaustive} ? $opt{path} // '' : $opt{seed};
    my $model = model_for($plugin, $id);
    for my $variant ($plugin->variants($model)) {
        print '#' x 70, "\n", Fuzz::program($plugin, $model, $variant, header($plugin, $id)), "\n";
    }
    exit 0;
}

$opt{keep} //= File::Spec->catdir(File::Spec->tmpdir, "fuzz.$$");
File::Path::make_path($opt{keep});

if (defined $opt{reduce}) {
    reduce_case($opt{reduce});
    exit 0;
}

campaign();
exit 0;

# ---- a campaign ----

sub campaign () {
    my $json = JSON::PP->new->canonical;

    # Each job is a process of its own, so that a child which takes the
    # driver's process down with it loses one job and not the campaign.
    my @pids;
    for my $job (0 .. $opt{jobs} - 1) {
        my $pid = fork // die "fork: $!";
        if ($pid) { push @pids, $pid; next }

        my $work = "$opt{keep}/work.$job";
        File::Path::make_path($work);
        open my $results, '>', "$opt{keep}/results.$job" or die "results.$job: $!";
        $results->autoflush(1);

        my %saved;
        each_case($job, sub ($plugin, $id, $model) {
            my $case = Fuzz::Oracle::judge_case($plugin, $model, $perls, $work,
                timeout => $opt{timeout}, header => [ header($plugin, $id) ]);

            for my $failure (@{ $case->{failures} }) {
                next if $saved{ $failure->{sig} }++ >= $opt{save};
                $failure->{saved} = save_failure($plugin, $id, $work, $case);
                last;
            }
            print $results $json->encode({
                plugin   => $plugin->name,
                id       => $id,
                variants => scalar @{ $case->{variants} },
                fuel     => $case->{fuel},
                failures => $case->{failures},
            }), "\n";
        });
        close $results;
        File::Path::remove_tree($work);
        exit 0;
    }

    my $lost = 0;
    for my $pid (@pids) {
        waitpid $pid, 0;
        $lost++ if $?;
    }

    # Gather what the jobs wrote.
    my (%by_signature, %total, %programs);
    for my $job (0 .. $opt{jobs} - 1) {
        open my $results, '<', "$opt{keep}/results.$job" or next;
        while (my $line = <$results>) {
            my $case = $json->decode($line);
            $total{programs}++;
            $programs{ $case->{plugin} }++;
            $total{runs} += $case->{variants} * @$perls;
            $total{fuel}++ if $case->{fuel};
            $total{failing}++ if @{ $case->{failures} };
            for my $failure (@{ $case->{failures} }) {
                my $entry = $by_signature{"$case->{plugin}: $failure->{sig}"} //= { count => 0, ids => [], saved => [] };
                $entry->{count}++;
                push @{ $entry->{ids} }, $case->{id} if @{ $entry->{ids} } < 8;
                push @{ $entry->{saved} }, $failure->{saved} if $failure->{saved};
                $entry->{detail} //= $failure->{detail};
                $entry->{kind} //= $failure->{kind};
                $entry->{perls}{$_} = 1 for @{ $failure->{builds} };
            }
        }
    }

    my @report = sprintf "%d programs (%s), %d runs, %d ran out of fuel, %d failing, %d signatures",
        $total{programs} // 0, join(', ', map { "$programs{$_} $_" } sort keys %programs),
        map({ $_ // 0 } @total{qw(runs fuel failing)}), scalar keys %by_signature;
    push @report, "$lost jobs did not finish: their remaining programs were not run" if $lost;

    # One fault can show as many signatures. With several builds, the
    # build each signature points at is the first thing to sort them by.
    if (@$perls > 1 && %by_signature) {
        my %pointing;
        $pointing{ Fuzz::Oracle::pointed_at($_->{kind}, [ keys %{ $_->{perls} } ], scalar @$perls) }++
            for values %by_signature;

        push @report, 'signatures by build: '
            . join ', ', map { "$pointing{$_} $_" } sort { $pointing{$b} <=> $pointing{$a} || $a cmp $b } keys %pointing;
    }

    for my $signature (sort { $by_signature{$b}{count} <=> $by_signature{$a}{count} || $a cmp $b } keys %by_signature) {
        my $entry = $by_signature{$signature};
        push @report, '',
            "$entry->{count} x $signature",
            "    builds: " . join(' ', sort keys %{ $entry->{perls} }),
            "    first:  $entry->{detail}",
            "    cases:  @{ $entry->{ids} }",
            map { "    saved:  $_" } @{ $entry->{saved} }[ 0 .. ($#{ $entry->{saved} } > 2 ? 2 : $#{ $entry->{saved} }) ];
    }

    open my $summary, '>', "$opt{keep}/summary.txt" or die "summary.txt: $!";
    print $summary "$_\n" for @report;
    close $summary;
    say for @report;
    say "\nresults are in $opt{keep}";
    return;
}

# Calls WORK with the plugin, identifier and model of each case which
# falls to this job. Every job walks the same sequence and takes its share
# of it.
sub each_case ($job, $work) {
    if (!$opt{exhaustive}) {
        for my $index (grep { $_ % $opt{jobs} == $job } 0 .. $opt{count} - 1) {
            my $plugin = $plugins[ $index % @plugins ];
            my $id = $opt{seed} + $index;
            $work->($plugin, $id, model_for($plugin, $id));
        }
        return;
    }

    my $index = 0;
    for my $plugin (grep { $_->can('generate_tiny') } @plugins) {
        my $path = [];
        for (my $done = 0; $path && $done < $opt{count}; ++$done, ++$index) {
            my $rand = Fuzz::Rand->enumerator($path);
            my $model = $plugin->generate_tiny($rand, \%setting);
            $work->($plugin, join(',', @{ $rand->{path} }[ 0 .. $rand->{at} - 1 ]), $model) if $index % $opt{jobs} == $job;
            $path = $rand->next_path;
        }
    }
    return;
}

# Keeps the variants of a failing case, with what is needed to reduce it.
sub save_failure ($plugin, $id, $work, $case) {
    my $name = join '-', $plugin->name, ($opt{exhaustive} ? 'path' : 'seed'), $id =~ tr/,/-/r;
    my $dir = "$opt{keep}/failures/$name";
    File::Path::make_path($dir);

    for my $variant (@{ $case->{variants} }) {
        open my $in,  '<', "$work/$variant.pl" or next;
        open my $out, '>', "$dir/$variant.pl"  or die "$dir/$variant.pl: $!";
        print $out $_ while <$in>;
        close $out;
    }
    write_report($dir, $plugin, $id, $case->{failures});
    return $dir;
}

sub write_report ($dir, $plugin, $id, $failures) {
    open my $case, '>', "$dir/case.json" or die "$dir/case.json: $!";
    print $case JSON::PP->new->canonical->pretty->encode({
        plugin   => $plugin->name,
        id       => $id,
        size     => $opt{size},
        options  => \%setting,
        tiny     => $opt{exhaustive} ? 1 : 0,
        failures => $failures,
    });
    close $case;

    open my $report, '>', "$dir/report.txt" or die "$dir/report.txt: $!";
    for my $failure (@$failures) {
        print $report "$failure->{sig}\n",
            "    variants: @{ $failure->{variants} }\n",
            "    builds:   @{ $failure->{builds} }\n",
            "    detail:   $failure->{detail}\n\n";
    }
    close $report;
    return;
}

# ---- reducing a saved case ----

sub reduce_case ($dir) {
    open my $in, '<', "$dir/case.json" or die "$dir/case.json: $!\n";
    my $case = JSON::PP->new->decode(do { local $/; <$in> });

    # The case is regenerated with the plugin and options it was made with.
    my $plugin = Fuzz::plugin($case->{plugin});
    @opt{qw(size exhaustive)} = @$case{qw(size tiny)};
    %setting = %{ $case->{options} };
    my $model = model_for($plugin, $case->{id});

    my ($failure) = grep { !defined $opt{signature} || index($_->{sig}, $opt{signature}) >= 0 } @{ $case->{failures} }
        or die "no failure in $dir matches --signature\n";

    # A difference is the same difference wherever in the trace it first
    # shows, so its kind is enough. Any other failure keeps its signature.
    my $same = $failure->{kind} =~ /^(?:differs|build)-/
        ? sub ($other) { $other->{kind} eq $failure->{kind} }
        : sub ($other) { $other->{sig} eq $failure->{sig} };

    my $work = "$opt{keep}/reduce-work";
    File::Path::make_path($work);
    my @known = map { $_->{name} } @$perls;
    my $only = { variants => $failure->{variants}, perls => [ grep { my $name = $_; grep { $_ eq $name } @known } @{ $failure->{perls} } ] };
    die "the failure needs the builds '@{ $failure->{perls} }': give them with --perl\n"
        unless @{ $only->{perls} } == @{ $failure->{perls} };

    my $still_fails = sub ($candidate) {
        my $judged = Fuzz::Oracle::judge_case($plugin, $candidate, $perls, $work, timeout => $opt{timeout}, only => $only);
        return scalar grep { $same->($_) } @{ $judged->{failures} };
    };

    say "reducing: $failure->{sig}";
    die "the saved case no longer fails in this way\n" unless $still_fails->($model);
    $model = Fuzz::Reduce::reduce($model, $still_fails, log => sub ($text) { say $text });

    # Write the variants involved, and judge them once more for the report.
    my $out = "$dir/reduced";
    File::Path::make_path($out);
    my $judged = Fuzz::Oracle::judge_case($plugin, $model, $perls, $out,
        timeout => $opt{timeout}, only => $only, header => [ header($plugin, $case->{id}), 'reduced by --reduce' ]);
    write_report($out, $plugin, $case->{id}, $judged->{failures});
    File::Path::remove_tree($work);

    say "$_->{sig}\n    $_->{detail}" for @{ $judged->{failures} };
    say "reduced programs are in $out: @{[ map { qq($_.pl) } @{ $only->{variants} } ]}";
    return;
}
