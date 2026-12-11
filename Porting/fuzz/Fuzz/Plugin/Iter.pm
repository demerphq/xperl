package Fuzz::Plugin::Iter;

# The plugin for iter(): its consumers (for, map, grep, list assignment,
# the iterator methods) and its sources (generators, hand-written
# iterators, plain callables, objects with CALL or ITER, channels).
#
# It builds on Fuzz::Plugin::Suspend. The generators, the tasks and the
# waits of a program come from that plugin's grammar, and this one adds
# the statements which make sources and consume them, the two kinds of
# node those statements need, and variants which write each loop over
# iter() in another form which should pull the same items at the same
# moments.

use xperl;

# The rest of the tool is found from here, so that this file compiles on
# its own, as t/porting/utils.t requires of everything in Porting.
use File::Basename ();
use lib File::Basename::dirname(__FILE__) . '/../..';
use Fuzz::Build qw(raw blk inner visible declare fresh block lines any_node flatten);
use Fuzz::Plugin::Suspend qw(val vals plain_val condition args guarded factory_call deeper_factory s_note);

# The loop forms which give one consumer the same items in the same order,
# with the source called at the same moments. consumer() knows how to
# write each one. The reasons behind the table are in the README.
my %LAZY_FORMS = (
    stateful  => [qw(for for_topic map grep wassign)],
    stopped   => [qw(for for_topic map grep wassign)],
    plain     => [qw(for for_topic map grep)],
    plainstop => [qw(for for_topic map grep wassign)],
    call      => [qw(for for_topic map grep)],
    callstop  => [qw(for for_topic map grep wassign)],
    iterobj   => [qw(for for_topic map grep)],
    chan      => [qw(for for_topic map grep hand)],
);

# ---- the plugin interface ----

sub name ($class) { return 'iter' }

sub summary ($class) { return 'iter(): its consumers and sources, on top of generators and tasks' }

sub options ($class) {
    return (
        Fuzz::Plugin::Suspend->options,
        light => '1 to keep generators and tasks to what sources and consumers need',
    );
}

# What this plugin adds to the grammar it builds on. The keys are the
# ones Fuzz::Plugin::Suspend documents.
sub extension ($options) {
    return {
        light => $options->{light} ? 1 : 0,

        # Whether this program may have channels, which need a task.
        setup => sub ($model, $rand) { $model->{chan} = !$model->{tiny} && $rand->chance(30) },

        statements => sub ($cx, $flags) {
            return (
                [ 5,                               \&s_source ],
                [ 12 * $flags->{room},             \&s_consume ],
                [ 6 * ($flags->{srcs} ? 1 : 0),    \&s_iter_statement ],
                [ 4 * ($flags->{srcs} ? 1 : 0),    \&s_iter_method ],
                [ $cx->{ctl} ? 12 : 0,             \&s_ctl ],
            );
        },
        tiny_statements => sub ($cx, $flags) { return ([ $flags->{gens}, \&s_consume ]) },

        # iter() called through a reference cannot wait for its source.
        wild_waits => sub ($cx, $n, $wait) {
            my @srcs = visible($cx, 'srcs');
            my $iter = @srcs ? iter_of($cx->{r}->pick(@srcs)) =~ s/^iter/\$iter$n->/r
                             : "\$iter$n->(sub { my \$w = $wait; return })";
            return "my \$iter$n = \\&builtin::iter;\nT(\$A, 'iter-ref', eval { [$iter] } // XO());";
        },

        kinds      => { consume => \&consumer, ctl => \&loop_control },
        parts      => [ parts() ],
        needs_task => sub ($text) { $text =~ /Channel->new/ },

        # Variants which write the loops another way, with and without
        # waits.
        variants => sub ($model, $waits) {
            return unless grep { $_->{k} eq 'consume' && @{ $_->{alts} } } Fuzz::Plugin::Suspend::all_nodes($model);
            return (
                (map { { name => "alt$_", mode => 'none', alt => $_, driver => 'task' } } 1, 2),
                ($waits ? { name => 'mixed-alt3', mode => 'mixed', alt => 3, driver => 'task' } : ()),
            );
        },
    };
}

sub generate ($class, $rand, $size, $options) {
    return Fuzz::Plugin::Suspend::build($rand, $size, $options, extension($options));
}

sub generate_tiny ($class, $rand, $options) {
    return Fuzz::Plugin::Suspend::build_tiny($rand, $options, extension($options));
}

sub variants ($class, $model) { return Fuzz::Plugin::Suspend::variant_list($model, extension({})) }

sub render ($class, $model, $variant) { return Fuzz::Plugin::Suspend::source_text($model, $variant, extension({})) }

# A loop which collects its items first calls its source earlier than one
# which pulls them. consumer() notes when a variant has such a loop where
# the reference has not, and the comparison is then of each body and each
# source apart, which the grammar this builds on already knows how to do.
sub normalise ($class, $model, $variant, $reference, $trace) {
    return Fuzz::Plugin::Suspend::projection($model, $variant, $reference, $trace);
}

# ---- the grammar ----

sub batches ($cx, $widest) {
    my $r = $cx->{r};
    my @batches;
    for (1 .. $r->range(1, 4)) {
        my $width = $r->int($widest + 1);
        push @batches, '[' . join(', ', map { $r->chance(75) ? plain_val($cx) : val($cx) } 1 .. $width) . ']';
    }
    return @batches;
}

# What a source sub does before it returns its values.
sub source_body ($cx, $label, $n) {
    my ($m, $r) = @$cx{qw(m r)};
    my @body = (raw("T($label, 'call');"));

    if ($cx->{wait} && $r->chance(2 * $m->{wait_rate})) {
        my $w = fresh($cx);
        ++$m->{waits};
        push @body, raw("T($label, 'wait', %%W($w){" . plain_val($cx) . '}%%);');
    }
    return @body;
}

# Declares a source of one of the kinds iter() accepts and returns its
# record and the nodes which make it. A total source is one which cannot
# throw and holds nothing a consumer could be made to share.
sub make_source ($cx, %want) {
    my ($m, $r) = @$cx{qw(m r)};
    my $n = fresh($cx);
    my $var = "\$s$n";
    my $label = "\"\$A>s$n\"";
    my $index = deeper_factory($cx);

    my $kind = $want{total}
        ? $r->pick(qw(iter iter plain plainstop call callstop))
        : $r->weighted(
            [ defined $index ? 8 : 0, 'gen' ], [ 5, 'iter' ], [ 3, 'plain' ], [ 3, 'plainstop' ],
            [ 2, 'call' ], [ 1, 'callstop' ], [ defined $index ? 2 : 0, 'iterobj' ],
            [ $m->{chan} && $cx->{wait} ? 6 : 0, 'chan' ],
        );

    my %src = (var => $var, kind => $kind, class => $kind, total => $want{total} ? 1 : 0);
    my @nodes;

    # A source which can throw does so on one call and carries on after it.
    my $dies = !$want{total} && $r->chance(15)
        ? sub ($left) { raw("die \"source $n died\\n\" if $left == " . $r->range(1, 2) . ';') }
        : undef;

    if ($kind eq 'gen') {
        $src{class} = 'stateful';
        push @nodes, raw("my $var = " . factory_call($cx, $index, $r->int(2)) . ';');
    }
    elsif ($kind eq 'iter') {
        $src{class} = 'stateful';
        my $single = $r->chance(40);
        $src{single} = $single;
        my @body = source_body($cx, $label, $n);
        push @body, $dies->("\@b$n") if $dies;
        push @body, raw("return \@{ shift \@b$n } if \@b$n;\n__SUB__->set_state(iterator::COMPLETED);\nreturn 'result$n';");
        push @nodes, raw("my \@b$n = (" . join(', ', batches($cx, $single ? 1 : 3)) . ');'),
                     blk("my $var = iterator->new(sub", \@body, ');');
    }
    elsif ($kind eq 'plain') {
        my @body = source_body($cx, $label, $n);
        push @body, $dies->("\@b$n") if $dies;
        push @body, raw("return \@{ shift(\@b$n) // [] };");

        # An empty batch would end the sequence early, which is allowed
        # but leaves the later batches untested.
        my @full = grep { $_ ne '[]' } batches($cx, 3);
        push @nodes, raw("my \@b$n = (" . join(', ', @full) . ');'), blk("my $var = sub", \@body, ';');
    }
    elsif ($kind eq 'plainstop') {
        $src{stop} = $r->chance(50) ? 'undef' : "'stop$n'";
        my @items = map { plain_val($cx) } 1 .. $r->range(0, 4);
        my @body = source_body($cx, $label, $n);
        push @body, $dies->("\@q$n") if $dies;
        push @body, raw("return \@q$n ? shift \@q$n : $src{stop};");
        push @nodes, raw("my \@q$n = (" . join(', ', @items) . ');'), blk("my $var = sub", \@body, ';');
    }
    elsif ($kind eq 'call') {
        my @full = grep { $_ ne '[]' } batches($cx, 3);
        push @nodes, raw("my $var = SrcCall->new($label, " . join(', ', @full) . ');');
    }
    elsif ($kind eq 'callstop') {
        $src{stop} = $r->chance(50) ? 'undef' : "'stop$n'";
        my @items = map { plain_val($cx) } 1 .. $r->range(0, 4);
        push @nodes, raw("my $var = SrcCallStop->new($label, $src{stop}, " . join(', ', @items) . ');');
    }
    elsif ($kind eq 'iterobj') {
        # The closure is called once for each iter(), so each loop starts
        # a generator of its own.
        push @nodes, raw("my $var = SrcIter->new($label, sub { " . factory_call($cx, $index, $r->int(2)) . ' });');
    }
    elsif ($kind eq 'chan') {
        # The producer records nothing. How far it gets before a consumer
        # stops depends on the order the tasks run in.
        my @items = map { plain_val($cx) } 1 .. $r->range(0, 5);
        push @nodes, raw("my $var = XPerl::Task::Channel->new(" . $r->range(1, 3) . ");\n"
                       . "produce($var, " . join(', ', @items) . ');');
    }

    # A stop value can cut a stateful source short as well.
    if ($src{class} eq 'stateful' && !$want{total} && $r->chance(15)) {
        $src{stop} = plain_val($cx);
        $src{class} = 'stopped';
    }

    return (\%src, @nodes);
}

sub s_source ($cx) {
    my ($src, @nodes) = make_source($cx);
    declare($cx, srcs => $src);
    declare($cx, gens => $src->{var}) if $src->{kind} eq 'gen';
    return @nodes;
}

sub iter_of ($src) { return "iter($src->{var}" . (defined $src->{stop} ? ", $src->{stop}" : '') . ')' }

sub s_consume ($cx) {
    my ($m, $r) = @$cx{qw(m r)};
    my $n = fresh($cx);
    my @visible = visible($cx, 'srcs');

    # A consumer either draws on a source which others can see, or has one
    # to itself in a block of its own.
    my $simple  = !$m->{tiny} && $r->chance(15);
    my $private = $simple || !@visible || $r->chance(35);
    my ($src, @make) = $private ? make_source($cx, total => $simple) : ($r->pick(@visible));

    my %node = (k => 'consume', id => $n, src => $src, var => "\$v$n");

    # Several loop variables at once.
    if (!$simple && !$m->{tiny} && $r->chance(15)) {
        my $in = inner($cx, ctl => undef, topic => 0);
        $node{vars} = [ "\$v$n", "\$u$n" ];
        $node{form} = 'for2';
        declare($in, vals => $_) for @{ $node{vars} };
        $node{body} = [ raw("T(\$A, 'pair', \$v$n, \$u$n);"), @{ block($in, $r->range(0, 1)) } ];

        # A list assignment can stand in for the loop only where the items
        # it did not take are kept, and where no stop value can end one
        # assignment in the middle of a row and let the next carry on.
        $node{alts} = $src->{class} eq 'stateful' ? ['wassign2'] : [];
    }
    else {
        my $in = inner($cx, ctl => $n, topic => 0);
        declare($in, vals => "\$v$n");
        $node{body} = [ raw("T(\$A, 'item', \$v$n);"), @{ $simple ? [] : block($in, $r->range(0, 2)) } ];

        # Loop control is rare when left to chance alone.
        push @{ $node{body} }, s_ctl($in) if !$simple && !$m->{tiny} && $r->chance(20);

        my %uses;
        any_node($node{body}, sub ($inner) { $uses{ $inner->{op} } = 1 if $inner->{k} eq 'ctl' && $inner->{c} == $n; 0 });

        my $shared = !$private && any_node($node{body}, sub ($inner) {
            return 1 if ($inner->{t} // '') =~ /\Q$src->{var}\E(?!\w)/;
            return ($inner->{src} // {}) == $src;
        });

        my @forms = @{ $LAZY_FORMS{ $src->{class} } };

        # A block of map or grep is not a loop, so it has nothing for a
        # next to leave.
        @forms = grep { !/^(?:map|grep)$/ } @forms if %uses;

        # Stepping hands over a call's items together. That only matches a
        # loop if nothing else can see the ones the loop had not reached.
        push @forms, 'step'
            if $src->{class} eq 'stateful' && !$shared && !$uses{last} && ($private || $src->{single});

        # Calling a plain source by hand matches as long as the body does
        # not draw on the same source.
        push @forms, 'hand' if $src->{class} =~ /^(?:plain|plainstop|call|callstop)$/ && !$shared;

        # With a source which cannot throw and a body which only records
        # the item, collecting everything first gives the same items too.
        # The source is then called earlier, which consumer() takes note of.
        push @forms, qw(list args) if $simple;

        $node{form} = $r->pick(@forms);
        $node{alts} = [ grep { $_ ne $node{form} } @forms ];
        $node{once} = [ map { $_->{guard} } grep { $_->{k} eq 'ctl' && $_->{op} eq 'redo' } flatten($node{body}) ];
    }

    my $loop = $private ? blk('', [ @make, \%node ]) : \%node;

    # The source may throw. Half the loops in a task catch that, so that
    # the task goes on to its other statements.
    return $loop unless $cx->{kind} eq 'task' && !$cx->{in_eval} && !$m->{tiny} && $r->chance(50);
    return blk('eval', [$loop], " or T(\$A, 'caught', XO());", last => '1;');
}

# next, last or redo for the consumer whose body this is. A redo is
# guarded so that it happens once.
sub s_ctl ($cx) {
    my $r = $cx->{r};
    my $op = $r->weighted([ 4, 'next' ], [ 4, 'last' ], [ 2, 'redo' ]);
    my %node = (k => 'ctl', op => $op, c => $cx->{ctl});
    $node{guard} = '$once' . fresh($cx) if $op eq 'redo';

    return blk('if (' . condition($cx) . ')', [ \%node ]);
}

# The places other than a loop where iter() gives a list.
sub s_iter_statement ($cx) {
    my $r = $cx->{r};
    my @srcs = visible($cx, 'srcs') or return s_source($cx);
    my $src = $r->pick(@srcs);
    my $iter = iter_of($src);
    my $n = fresh($cx);

    # The items a chan source has left are never the end of the story
    # for a later statement, as another loop may be waiting on it. The
    # statements below are all safe for it except taking a fixed number.
    my $text = $r->weighted(
        [ 4, "my \@l$n = $iter;\nT(\$A, 'list', \@l$n);" ],
        [ 4, "my (\$a$n, \$b$n) = $iter;\nT(\$A, 'two', \$a$n, \$b$n);" ],
        [ 2, "my (\$h$n, \@t$n) = $iter;\nT(\$A, 'head', \$h$n, \@t$n);" ],
        [ 2, "my \$n$n = () = $iter;\nT(\$A, 'count', \$n$n);" ],
        [ 2, "T(\$A, 'args', $iter);" ],
        [ 2, "T(\$A, 'aref', [$iter]);" ],
        [ 1, "T(\$A, 'reverse', reverse $iter);" ],
        [ 1, "T(\$A, 'slice', ($iter)[1]);" ],
        [ 1, "T(\$A, 'sort', sort { fmt(\$a) cmp fmt(\$b) } $iter);" ],
        [ 2, "T(\$A, 'mapped', map { [\$_] } $iter);" ],
        [ 2, "T(\$A, 'kept', grep { num(\$_) % 2 } $iter);" ],
        [ 1, "T(\$A, 'nmap', scalar(map { (\$_, \$_) } $iter));" ],
        [ 2, "for my \$m$n ('lead', $iter, 'trail') { T(\$A, 'mixed', \$m$n); }" ],
    );
    return guarded($cx, $text =~ s/\n/ /gr, 60);
}

sub s_iter_method ($cx) {
    my $r = $cx->{r};
    my @srcs = grep { $_->{class} =~ /^(?:stateful|stopped)$/ } visible($cx, 'srcs') or return s_source($cx);
    my $s = $r->pick(@srcs)->{var};

    return guarded($cx, $r->weighted(
        [ 4, "T(\$A, 'step', $s->step ? ('more', $s->items) : ('done', $s->result));" ],
        [ 2, "T(\$A, 'step', $s->step(" . vals($cx, 1, 2) . ") ? ('more', $s->items) : ('done', $s->result));" ],
        [ 2, "T(\$A, 'state', state_of($s), $s->result);" ],
        [ 2, "T(\$A, 'direct', chk('c" . fresh($cx) . "', 'before', $s->(" . args($cx) . "), 'after'));" ],
        [ 1, "T(\$A, 'items', scalar($s->items), $s->items);" ],
    ), 50);
}


# ---- rendering ----

# next, last or redo for a consumer, by the labels its loop has in the
# form this variant wrote it in.
sub loop_control ($node, $depth, $render) {
    my $pad = '    ' x $depth;
    my $labels = $render->{state}{labels}{ $node->{c} } // { inner => "C$node->{c}", outer => "C$node->{c}" };
    return $node->{op} eq 'last' ? "${pad}last $labels->{outer};"
         : $node->{op} eq 'next' ? "${pad}next $labels->{inner};"
         :                         "${pad}redo $labels->{inner} unless $node->{guard}++;";
}

# One loop over iter(), in the form this variant uses for it.
sub consumer ($node, $depth, $render) {
    my $state = $render->{state};
    my $pad = '    ' x $depth;
    my $id = $node->{id};
    my $src = $node->{src};
    my $s = $src->{var};
    my $v = $node->{var};
    my $iter = "iter($s" . (defined $src->{stop} ? ", $src->{stop}" : '') . ')';

    my @alts = @{ $node->{alts} };
    my $form = $state->{alt} && @alts ? $alts[ ($state->{alt} - 1 + $id) % @alts ] : $node->{form};

    # These two collect every item before the body sees one, so the
    # source's events come earlier than they do in a loop.
    $state->{level} = 'fine' if $form eq 'list' || $form eq 'args';

    # A loop made of two has the items in the inner one, where next and
    # redo belong, and last has to leave the outer.
    my ($inner, $outer) = ("C$id", "C$id");
    $outer = "O$id" if $form eq 'step' || $form eq 'hand';
    local $state->{labels}{$id} = { inner => $inner, outer => $outer };

    my @body = lines($node->{body}, $depth + 1, $render);
    my @deep = map { "    $_" } @body;
    my @once = map { "${pad}my $_ = 0;" } @{ $node->{once} // [] };
    my $call = $src->{class} =~ /^call/ ? "$s->CALL" : "$s->()";
    my $in = "$pad    ";

    return (@once, "$pad$inner: for my $v ($iter) {", @body, "$pad}") if $form eq 'for';

    return (@once, "$pad$inner: for ($iter) {", "${in}my $v = \$_;", @body, "$pad}") if $form eq 'for_topic';

    return ("${pad}my \@m$id = map {;", "${in}my $v = \$_;", @body, "${in}();", "$pad} $iter;") if $form eq 'map';

    return ("${pad}my \@m$id = grep {;", "${in}my $v = \$_;", @body, "${in}0;", "$pad} $iter;") if $form eq 'grep';

    return (@once, "$pad$inner: while (my ($v) = $iter) {", @body, "$pad}") if $form eq 'wassign';

    return (@once, "$pad$outer: while ($s->step) {", "$in$inner: for my $v ($s->items) {", @deep, "$in}", "$pad}")
        if $form eq 'step';

    return ("${pad}my \@l$id = $iter;", "$pad$inner: for my $v (\@l$id) {", @body, "$pad}") if $form eq 'list';

    return ("$pad$inner: for my $v (same($iter)) {", @body, "$pad}") if $form eq 'args';

    return ("${pad}for my (" . join(', ', @{ $node->{vars} }) . ") ($iter) {", @body, "$pad}") if $form eq 'for2';

    return ("${pad}while (my (" . join(', ', @{ $node->{vars} }) . ") = $iter) {", @body, "$pad}") if $form eq 'wassign2';

    die "no form $form" unless $form eq 'hand';

    # The loop written out by hand, for each kind of source which has a
    # way to be called directly.
    if ($src->{class} eq 'chan') {
        return (@once, "$pad$outer: while (1) {",
                "${in}my \$h$id = await $s->receive;",
                "${in}last $outer unless \$h$id\->[0];",
                "$in$inner: for my $v (\$h$id\->[1]) {", @deep, "$in}", "$pad}");
    }
    if (defined $src->{stop}) {
        return (@once, "$pad$outer: while (1) {",
                "${in}my \$h$id = $call;",
                "${in}last $outer if stopped(\$h$id, $src->{stop});",
                "$in$inner: for my $v (\$h$id) {", @deep, "$in}", "$pad}");
    }
    return (@once, "$pad$outer: while (my \@h$id = $call) {",
            "$in$inner: for my $v (\@h$id) {", @deep, "$in}", "$pad}");
}

# ---- helpers ----

# The helper subs and classes a program can use beyond the ones of the
# plugin this builds on.
sub parts () {
    return (
        [ qr/\bsame\(/ => <<'PART' ],

sub same (@list) { return @list }
PART
        [ qr/\bstopped\(/ => <<'PART' ],

# Whether a value ends a sequence with this stop value, as iter() decides.
sub stopped ($value, $stop) { return defined $stop ? defined $value && $value eq $stop : !defined $value }
PART
        [ qr/\bproduce\(/ => <<'PART' ],

require XPerl::Task::Channel;

# The task at the other end of a channel. It stops when the channel is
# closed under it, and the run cancels it if it is left waiting.
sub produce ($channel, @items) {
    push @HELPERS, (async sub () {
        for my $item (@items) { last unless await $channel->send($item) }
        $channel->close;
        return;
    })->();
    return;
}
PART
        [ qr/\bSrcCall->/ => <<'PART' ],

# A source which iter() calls through a CALL method until it gives nothing.
package SrcCall {
    sub new ($class, $actor, @batches) { return bless { actor => $actor, batches => \@batches }, $class }
    sub CALL {
        my ($self) = @_;
        main::T($self->{actor}, 'CALL');
        return @{ shift(@{ $self->{batches} }) // [] };
    }
}
PART
        [ qr/\bSrcCallStop->/ => <<'PART' ],

# The same, with one value to a call and a stop value to end on.
package SrcCallStop {
    sub new ($class, $actor, $stop, @items) { return bless { actor => $actor, stop => $stop, items => \@items }, $class }
    sub CALL {
        my ($self) = @_;
        main::T($self->{actor}, 'CALL');
        return @{ $self->{items} } ? shift @{ $self->{items} } : $self->{stop};
    }
}
PART
        [ qr/\bSrcIter->/ => <<'PART' ],

# An object which is iterable without being an iterator.
package SrcIter {
    sub new ($class, $actor, $make) { return bless { actor => $actor, make => $make }, $class }
    sub ITER {
        my ($self) = @_;
        main::T($self->{actor}, 'ITER');
        return $self->{make}->();
    }
}
PART
    );
}

1;
