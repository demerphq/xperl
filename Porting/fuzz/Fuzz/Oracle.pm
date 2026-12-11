package Fuzz::Oracle;

# Runs the variants of a test program and judges what they did, with the
# help of the plugin which made it.
#
# Every child runs under a time limit and a memory limit, with its output
# in files, so that nothing a child does can hang or starve the driver.
# A judgement is a list of failures, each with a signature which is the
# same for two programs that fail in the same way.

use xperl;

# The rest of the tool is found from here, so that this file compiles on
# its own, as t/porting/utils.t requires of everything in Porting.
use File::Basename ();
use lib File::Basename::dirname(__FILE__) . '/..';
use Time::HiRes ();
use POSIX ();
use Fuzz ();

# Output which means the interpreter itself went wrong, whatever else the
# program did. The first which matches names the failure.
my @CRASH_TEXT = (
    [ asan         => qr/AddressSanitizer|LeakSanitizer/ ],
    [ ubsan        => qr/runtime error:/ ],
    [ assertion    => qr/Assertion .* failed|assertion failed/i ],
    [ panic        => qr/\bpanic:/ ],
    [ 'semi-panic' => qr/semi-panic/ ],
    [ bizarre      => qr/Bizarre/ ],
    [ 'free'       => qr/Attempt to free (?:unreferenced|non-existent|temp prematurely)/ ],
    [ unbalanced   => qr/Unbalanced (?:scopes|saves|tmps|context|string table)/ ],
    [ leaked       => qr/leaked|Scalars leaked/i ],
    [ 'double-free' => qr/double free|corrupted|malloc\(\)|free\(\): invalid/ ],
);

# ---- running one child ----

# Runs PERL on FILE and returns what happened: exit status, signal,
# whether it was stopped for time or memory, and its two output streams.
sub run_child ($perl, $file, %limit) {
    my ($out, $err) = ("$file.out", "$file.err");
    my $timeout = $limit{timeout} // 20;

    my $pid = fork // die "fork: $!";
    if (!$pid) {
        # A group of its own, so that the child and anything it starts
        # can be stopped together.
        POSIX::setpgid(0, 0);
        open STDIN,  '<', '/dev/null' or POSIX::_exit(126);
        open STDOUT, '>', $out        or POSIX::_exit(126);
        open STDERR, '>', $err        or POSIX::_exit(126);
        $ENV{$_} = $perl->{env}{$_} for keys %{ $perl->{env} };
        $ENV{PERL_DESTRUCT_LEVEL} //= 2;

        # The address-space limit is the shell's, because Perl has no
        # setrlimit of its own. A CPU limit backs up the timer below.
        my @limits = ('ulimit -c 0', 'ulimit -t ' . (2 * $timeout + 5));
        push @limits, 'ulimit -v ' . ($perl->{mem} * 1024) if $perl->{mem};
        { exec '/bin/sh', '-c', join('; ', @limits, 'exec "$@"'), 'sh',
            $perl->{path}, "-I$perl->{inc}", $file; }
        POSIX::_exit(127);
    }

    # Wait without blocking, so that the time limit and the limit on
    # resident memory can both be enforced from here. The second is for
    # builds, such as AddressSanitizer ones, which reserve too much
    # address space for the shell's limit to be usable.
    my $started = Time::HiRes::time();
    my ($status, $stopped, $nap) = (undef, '', 0.001);
    while (1) {
        if (waitpid($pid, POSIX::WNOHANG()) == $pid) { $status = $?; last }

        if (Time::HiRes::time() - $started > $timeout) { $stopped = 'timeout' }
        elsif ($perl->{rss} && resident_mb($pid) > $perl->{rss}) { $stopped = 'memory' }

        if ($stopped) {
            kill 'KILL', -$pid;
            waitpid($pid, 0);
            $status = $?;
            last;
        }
        Time::HiRes::sleep($nap);
        $nap = $nap * 1.5 if $nap < 0.02;
    }

    my %result = (
        stopped => $stopped,
        signal  => $status & 127,
        exit    => $status >> 8,
        out     => slurp($out),
        err     => slurp($err),
    );
    unlink $out, $err;
    return \%result;
}

sub signal_name ($number) {
    require Config;
    return (split ' ', $Config::Config{sig_name})[$number] // $number;
}

sub resident_mb ($pid) {
    open my $statm, '<', "/proc/$pid/statm" or return 0;
    my (undef, $pages) = split ' ', scalar(<$statm>) // '';
    return ($pages // 0) * 4096 / 1048576;
}

sub slurp ($file) {
    open my $in, '<', $file or return '';
    local $/;
    return scalar(<$in>) // '';
}

# ---- judging one run ----

# Turns a child's result into a verdict: its trace and invariant lines if
# it ran to the end, and the failure if it did not or should not have.
# EXPECTED holds patterns for lines on standard error which are normal.
sub judge_run ($result, @expected) {
    my %verdict = (trace => [], bad => [], fuel => 0);
    my ($out, $err) = @$result{qw(out err)};

    my ($trace, $invariants, $marker) = $out =~ /\A== trace\n(.*)^== invariants\n(.*)^== (\w+)\n\z/ms;
    if (defined $marker) {
        $verdict{trace} = [ split /\n/, $trace ];
        $verdict{bad}   = [ split /\n/, $invariants ];
        $verdict{fuel}  = $marker eq 'FUEL';
    }

    my $fail = sub ($kind, $line) { $verdict{failure} = { kind => $kind, line => $line }; return \%verdict };

    return $fail->('timeout', 'no answer within the time limit') if $result->{stopped} eq 'timeout';
    return $fail->('memory', 'resident memory over the limit')   if $result->{stopped} eq 'memory';

    # The signs of a crash count whatever the plugin expects to see.
    for my $crash (@CRASH_TEXT) {
        my ($name, $pattern) = @$crash;
        next unless $err =~ /^(.*$pattern.*)$/m;
        return $fail->("crash-$name", $1);
    }

    my @unexpected = grep { my $line = $_; /\S/ && !grep { $line =~ $_ } @expected } split /\n/, $err;
    my $first_err = $unexpected[0] // '';

    # Running into the memory limit is the limit doing its work, and may
    # end in an abort, so it is looked for before the signal.
    return $fail->('memory', $first_err) if $err =~ /Out of memory/;
    return $fail->('crash-signal', 'SIG' . signal_name($result->{signal}) . ": $first_err") if $result->{signal};

    # A program which does not compile is a mistake in the plugin's
    # grammar, and is reported apart from what the interpreter does wrong.
    return $fail->('grammar', $first_err)
        if !defined $marker && $err =~ /syntax error|Global symbol|compilation (?:errors|aborted)|^Can't find label|Execution of \S+ aborted/m;

    return $fail->('truncated', "exit $result->{exit}: $first_err") unless defined $marker;
    return $fail->('exit', "exit $result->{exit}: $first_err") if $result->{exit};
    return $fail->('stderr', $first_err) if length $first_err;
    return $fail->('invariant', $verdict{bad}[0]) if @{ $verdict{bad} };

    return \%verdict;
}

# A failure's line with everything which varies between like failures
# taken out: file names, addresses and numbers, which include the numbers
# in the names a grammar makes up.
sub scrub ($line) {
    $line =~ s/ at \S+ line \d+\.?//g;
    $line =~ s/0x[0-9a-f]+/ADDR/gi;
    $line =~ s{/\S+/}{}g;
    $line =~ s/\d+/N/g;
    return substr($line, 0, 160);
}

sub signature ($kind, $line) { return "$kind: " . scrub($line) }

# ---- comparing traces ----

# The first place where two sets of groups of lines differ, or nothing.
sub difference ($left, $right) {
    for my $key (sort keys %{ { %$left, %$right } }) {
        my ($l, $r) = ($left->{$key} // [], $right->{$key} // []);
        for my $index (0 .. ($#$l > $#$r ? $#$l : $#$r)) {
            my ($a, $b) = ($l->[$index] // '(nothing more)', $r->[$index] // '(nothing more)');
            return { at => $index, group => $key, left => $a, right => $b } if $a ne $b;
        }
    }
    return;
}

# The part of an event which says what happened, without who or what to.
sub event_of ($line) {
    my ($event) = $line =~ /\|(\S+)/;
    return $event // $line;
}

# The builds a failure points at, as one word for a summary to count
# signatures under: the build which disagreed with the first one, if the
# failure is such a disagreement, and otherwise the builds which showed
# it. ALL is how many builds were run.
sub pointed_at ($kind, $builds, $all) {
    return $1 if $kind =~ /\Abuild-(.+)\z/;
    return @$builds == $all ? 'every build' : join '+', sort @$builds;
}

# ---- judging a whole case ----

# Writes the variants of a model into DIR, runs each under every perl and
# returns the failures found. ONLY restricts the work to the variants and
# perls named in an earlier failure, which is what the reducer wants.
sub judge_case ($plugin, $model, $perls, $dir, %opt) {
    my @variants = $plugin->variants($model);
    my $reference = $variants[0];
    my @expected = Fuzz::expected_errors($plugin, $model);

    if (my $only = $opt{only}) {
        my %wanted = map { $_ => 1 } @{ $only->{variants} };
        @variants = grep { $wanted{ $_->{name} } } @variants;
        $perls = [ grep { my $name = $_->{name}; grep { $_ eq $name } @{ $only->{perls} } } @$perls ];
    }

    # Every variant is rendered before any trace is normalised, which the
    # plugin interface promises.
    my %text = map { $_->{name} => Fuzz::program($plugin, $model, $_, @{ $opt{header} // [] }) } @variants;

    my (%verdict, @failures);
    for my $variant (@variants) {
        my $name = $variant->{name};
        my $file = "$dir/$name.pl";
        open my $out, '>', $file or die "$file: $!";
        print $out $text{$name};
        close $out or die "$file: $!";

        for my $perl (@$perls) {
            my $verdict = judge_run(run_child($perl, $file, timeout => $opt{timeout}), @expected);
            $verdict{$name}{ $perl->{name} } = $verdict;

            my $failure = $verdict->{failure} or next;
            push @failures, {
                kind     => $failure->{kind},
                sig      => signature($failure->{kind}, $failure->{line}),
                detail   => $failure->{line},
                variants => [$name],
                perls    => [ $perl->{name} ],
            };
        }
    }

    # A run is comparable if it finished in good order. One which ran out
    # of fuel was cut short at a point which depends on the variant.
    my $usable = sub ($name, $perl) {
        my $verdict = $verdict{$name}{ $perl->{name} } or return;
        return if $verdict->{failure} && $verdict->{failure}{kind} ne 'invariant';
        return if $verdict->{fuel};
        return $verdict;
    };

    # Each variant against the reference, after the plugin has reduced
    # both traces to what it says must be the same.
    for my $perl (@$perls) {
        my $base = $usable->($reference->{name}, $perl) or next;
        for my $variant (@variants) {
            my $name = $variant->{name};
            next if $name eq $reference->{name};
            my $other = $usable->($name, $perl) or next;

            my $left  = $plugin->normalise($model, $variant, $reference, $base->{trace}) // next;
            my $right = $plugin->normalise($model, $variant, $reference, $other->{trace}) // next;
            my $diff = difference($left, $right) or next;

            my $kind = "differs-$name";
            push @failures, {
                kind     => $kind,
                sig      => signature($kind, event_of($diff->{left}) . ' / ' . event_of($diff->{right})),
                detail   => "$reference->{name} and $name differ at line $diff->{at} of group '$diff->{group}': "
                          . "'$diff->{left}' against '$diff->{right}'",
                variants => [ $reference->{name}, $name ],
                perls    => [ $perl->{name} ],
            };
        }
    }

    # The same text must do the same under every build.
    my ($first, @others) = @$perls;
    for my $variant (@variants) {
        my $name = $variant->{name};
        my $base = $usable->($name, $first) or next;
        for my $perl (@others) {
            my $other = $usable->($name, $perl) or next;
            my $diff = difference({ all => $base->{trace} }, { all => $other->{trace} }) or next;
            my $kind = "build-$perl->{name}";
            push @failures, {
                kind     => $kind,
                sig      => signature($kind, event_of($diff->{left}) . ' / ' . event_of($diff->{right})),
                detail   => "$first->{name} and $perl->{name} differ at line $diff->{at} of $name: "
                          . "'$diff->{left}' against '$diff->{right}'",
                variants => [$name],
                perls    => [ $first->{name}, $perl->{name} ],
            };
        }
    }

    # One failure is enough to report for each signature: the first, whose
    # variants and builds are the ones to reproduce it with. Its "builds"
    # are every build which showed that signature.
    my (%shown, %seen);
    for my $failure (@failures) {
        $shown{ $failure->{sig} }{$_} = 1 for @{ $failure->{perls} };
    }
    @failures = grep { !$seen{ $_->{sig} }++ } @failures;

    for my $failure (@failures) {
        $failure->{builds} = [ grep { $shown{ $failure->{sig} }{$_} } map { $_->{name} } @$perls ];
    }

    my $fuel = grep { $_->{fuel} } map { values %$_ } values %verdict;
    return { failures => \@failures, variants => [ map { $_->{name} } @variants ], fuel => $fuel, verdict => \%verdict };
}

1;
