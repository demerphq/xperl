package Fuzz::Plugin::Pipeline;

# A small plugin: closures in sort, map and grep pipelines.
#
# It is the worked example of the plugin interface, and uses nothing but
# what the POD of Fuzz.pm describes. README.md walks through it.
#
# A program has a few pipelines. Each takes a list of numbers through
# stages, and each stage is a closure which records the element it was
# given. The variants write the same pipeline as one nested expression, as
# a loop for each stage, and as one loop which takes each element through
# every stage before the next element starts.

use xperl;

# The rest of the tool is found from here, so that this file compiles on
# its own, as t/porting/utils.t requires of everything in Porting.
use File::Basename ();
use lib File::Basename::dirname(__FILE__) . '/../..';
use Fuzz ();

sub name ($class) { return 'pipeline' }

sub summary ($class) { return 'closures in sort, map and grep pipelines, against explicit loops' }

sub options ($class) { return (undef => '0 for data with no undefined values, which then never warns') }

# ---- the model ----

# The model is { pipes => [...] }. A pipe is a node with a list of stage
# nodes, and both lists are statement lists as the reducer understands
# them, so it can remove whole pipelines and single stages.

sub generate ($class, $rand, $size, $options) {
    my $number = 0;

    # The data comes from a sequence of its own, so that the same seed
    # keeps its lists when the grammar of the stages changes.
    my $data = $rand->split;
    my $undef = $options->{undef} // 1;

    my @pipes;
    for my $id (1 .. 1 + $rand->int($size)) {
        my @items = map { $undef && $data->chance(8) ? 'undef' : $data->int(10) } 1 .. $data->range(0, 3 + $size);

        my @stages = map { stage($rand, ++$number) } 1 .. $rand->range(1, 2 + $size);
        push @pipes, { k => 'pipe', id => $id, data => join(', ', @items), stages => \@stages };
    }
    return { pipes => \@pipes };
}

# Every program of a deliberately small grammar: one pipeline of one or
# two stages over a fixed list.
sub generate_tiny ($class, $rand, $options) {
    my @stages = map { tiny_stage($rand, $_) } 1 .. 1 + $rand->int(2);
    return { pipes => [ { k => 'pipe', id => 1, data => '3, 1, 2', stages => \@stages } ] };
}

# One stage. "code" is the body of its closure, which is given $x, or $x
# and $y for a comparison. A stage with "state" keeps a counter between
# calls, and one which "dies" can throw.
sub stage ($rand, $n) {
    my $k = $rand->range(1, 4);
    return $rand->weighted(
        [ 4, { k => 'map',  n => $n, code => "return \$x + $k;" } ],
        [ 2, { k => 'map',  n => $n, code => 'return ($x, $x);' } ],
        [ 2, { k => 'map',  n => $n, code => 'return $x + $count++;', state => 1 } ],
        [ 1, { k => 'map',  n => $n, code => "die \"stage $n\\n\" if \$x > 6 + $k; return \$x;", dies => 1 } ],
        [ 4, { k => 'grep', n => $n, code => 'return $x % 2;' } ],
        [ 2, { k => 'grep', n => $n, code => "return \$x > $k;" } ],
        [ 2, { k => 'grep', n => $n, code => 'return $count++ % 2;', state => 1 } ],
        [ 2, { k => 'sort', n => $n, code => 'return $x <=> $y;' } ],
        [ 1, { k => 'sort', n => $n, code => 'return $y % 3 <=> $x % 3 || $x <=> $y;' } ],
        [ 1, { k => 'reverse', n => $n } ],
    );
}

sub tiny_stage ($rand, $n) {
    return $rand->pick(
        { k => 'map',  n => $n, code => 'return $x + 1;' },
        { k => 'grep', n => $n, code => 'return $x % 2;' },
        { k => 'sort', n => $n, code => 'return $x <=> $y;' },
    );
}

# ---- variants ----

# "chain" is the reference. "loops" does the same work in the same order.
# "fused" changes the order, as normalise() explains, and is only a
# different text if some pipeline can be fused.
sub variants ($class, $model) {
    my @variants = ({ name => 'chain' }, { name => 'loops' });
    push @variants, { name => 'fused' } if grep { fusible($_) } @{ $model->{pipes} };
    return @variants;
}

# Taking one element at a time through every stage gives the same result
# only if no stage needs the whole list, and gives each stage the same
# elements only if no stage can stop the pipeline part-way.
sub fusible ($pipe) { return !grep { $_->{k} =~ /^(?:sort|reverse)$/ || $_->{dies} } @{ $pipe->{stages} } }

# A fused pipeline runs its stages in turns, so the events of different
# stages interleave differently from the reference. Each stage still sees
# the same elements in the same order, so for that variant the events are
# compared within each actor, and an actor is one stage or one pipeline.
# The other variant must match the reference line for line.
sub normalise ($class, $model, $variant, $reference, $trace) {
    return Fuzz::by_actor($trace) if $variant->{name} eq 'fused';
    return { all => $trace };
}

# Arithmetic on an undefined element warns, in every variant alike.
sub expected_errors ($class, $model) { return (qr/^Use of uninitialized value/) }

# ---- rendering ----

sub render ($class, $model, $variant) {
    my $form = $variant->{name};
    return join "\n", map { pipe_text($_, $form eq 'fused' && !fusible($_) ? 'loops' : $form) } @{ $model->{pipes} };
}

sub pipe_text ($pipe, $form) {
    my $p = "p$pipe->{id}";
    my @stages = @{ $pipe->{stages} };
    my @lines = ("my \@data = ($pipe->{data});");

    # Each stage is a closure which records what it is given. A comparison
    # is not recorded: how often sort calls it, and with what, is sort's
    # own business.
    for my $stage (grep { defined $_->{code} } @stages) {
        my $actor = "$p.s$stage->{n}";
        my $sub = $stage->{k} eq 'sort' ? "sub (\$x, \$y) { $stage->{code} }"
                                        : "sub (\$x) { T('$actor', '$stage->{k}', \$x); $stage->{code} }";
        $sub = "do { my \$count = 0; $sub }" if $stage->{state};
        push @lines, "my \$s$stage->{n} = $sub;";
    }

    my @work = $form eq 'chain' ? chain($p, @stages) : $form eq 'loops' ? loops(@stages) : fused(@stages);
    return join "\n", '{', map({ "    $_" } @lines,
        'my @out;',
        'eval {', map({ "    $_" } @work), '    1;', "} or T('$p', 'died', XO());",
        "T('$p', 'out', \@out);"), '}', '';
}

# One expression, with the first stage innermost. The sentinels check
# that nothing a stage does disturbs the list being built around it.
sub chain ($p, @stages) {
    my $expression = '@data';
    for my $stage (@stages) {
        my $s = "\$s$stage->{n}";
        $expression = $stage->{k} eq 'map'  ? "map { $s->(\$_) } $expression"
                    : $stage->{k} eq 'grep' ? "grep { $s->(\$_) } $expression"
                    : $stage->{k} eq 'sort' ? "sort { $s->(\$a, \$b) } $expression"
                    :                         "reverse $expression";
    }
    return "\@out = chk('$p', 'before', ($expression), 'after');";
}

# A loop for each stage, each over the whole output of the one before.
sub loops (@stages) {
    my @lines = ('my @now = @data;');
    for my $stage (@stages) {
        my $s = "\$s$stage->{n}";
        push @lines, $stage->{k} eq 'map'  ? "{ my \@next; for my \$x (\@now) { push \@next, $s->(\$x) } \@now = \@next; }"
                   : $stage->{k} eq 'grep' ? "{ my \@next; for my \$x (\@now) { push \@next, \$x if $s->(\$x) } \@now = \@next; }"
                   : $stage->{k} eq 'sort' ? "\@now = sort { $s->(\$a, \$b) } \@now;"
                   :                         '@now = reverse @now;';
    }
    return (@lines, '@out = @now;');
}

# One loop over the data, with a nested loop for each map and a test for
# each grep.
sub fused (@stages) {
    my ($depth, $var, @lines) = (1, '$x0', 'for my $x0 (@data) {');
    for my $stage (@stages) {
        my $pad = '    ' x $depth;
        if ($stage->{k} eq 'map') {
            my $next = '$x' . $depth;
            push @lines, "${pad}for my $next (\$s$stage->{n}->($var)) {";
            ($depth, $var) = ($depth + 1, $next);
        }
        else {
            push @lines, "${pad}next unless \$s$stage->{n}->($var);";
        }
    }
    push @lines, ('    ' x $depth) . "push \@out, $var;";
    push @lines, ('    ' x $_) . '}' for reverse 0 .. $depth - 1;
    return @lines;
}

1;
