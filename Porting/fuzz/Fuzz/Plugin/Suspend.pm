package Fuzz::Plugin::Suspend;

# The plugin for generators and async tasks: yield, yield_from, await and
# cede, in generators which call each other beneath tasks.
#
# A program has generator factories (mk_g1 ...), sometimes task functions
# (t1 ...), and a root sub which starts everything. Its variants differ
# in how each wait is written and in whether the program runs inside a
# task at all, and must print the same trace: suspension is not supposed
# to show.
#
# Another plugin can build on this grammar. The subs build(), build_tiny(),
# variant_list(), source_text() and projection() do the work of the plugin
# methods and take a hash of extensions, described at build(). The subs in
# @EXPORT_OK are the vocabulary an extension's statements are written
# with. Fuzz::Plugin::Iter is the plugin which does this.
#
# The variants of a program can only disagree about what the interpreter
# does differently for them. So a program also checks what it can work out
# for itself: what a call is given against what the generator said it
# was handing over, the context and the arguments a body sees against
# those of the call, the captures of its own matches, the results of its
# tasks. The helpers for that are in parts(), and README.md beside this
# file lists what is checked.
#
# Raw text can hold two markers, which are replaced according to the
# variant: %%W(N){LITERAL}%% is a wait which gives LITERAL, and
# %%F(N){TEXT}%% is a wait which fails with TEXT.

use xperl;

# The rest of the tool is found from here, so that this file compiles on
# its own, as t/porting/utils.t requires of everything in Porting.
use File::Basename ();
use lib File::Basename::dirname(__FILE__) . '/../..';
use Exporter 'import';
use Fuzz::Build qw(raw blk held context inner visible declare fresh end_block block lines flatten);
use Fuzz::Skeleton ();

our @EXPORT_OK = qw(val vals plain_val condition args guarded factory_call deeper_factory s_note
                    list_call checked);

# ---- the plugin interface ----

sub name ($class) { return 'suspend' }

sub summary ($class) { return 'generators and async tasks: yield, yield_from, await and cede' }

sub options ($class) {
    return (
        wild  => '1 for only programs whose outcome depends on which task runs first, 0 for none',
        known => '1 to write what is left out because it fails for a known reason',
    );
}

sub generate ($class, $rand, $size, $options) { return build($rand, $size, $options, {}) }

sub generate_tiny ($class, $rand, $options) { return build_tiny($rand, $options, {}) }

sub variants ($class, $model) { return variant_list($model, {}) }

sub render ($class, $model, $variant) { return source_text($model, $variant, {}) }

sub normalise ($class, $model, $variant, $reference, $trace) {
    return projection($model, $variant, $reference, $trace);
}

# ---- the grammar ----

# Builds a model. EXT is how another plugin adds to the grammar:
#
#   light            true for a program which keeps this vocabulary to
#                    what the extension's own statements need
#   setup            sub ($model, $rand), called once the kind of program
#                    is known, to make the extension's own decisions
#   statements       sub ($cx, \%flags) returning [WEIGHT, SUB] entries to
#                    add to the table of statements; FLAGS says what is
#                    visible and allowed at this point
#   tiny_statements  the same for the tiny grammar
#   wild_waits       sub ($cx, $n, $wait) returning statements which wait
#                    somewhere that cannot suspend
#
# and source_text() and variant_list() describe the ones they use.
sub build ($rand, $size, $options, $ext) {
    return grammar($rand, $size, 0, $options, $ext);
}

sub build_tiny ($rand, $options, $ext) {
    return grammar($rand, 1, 1, $options, $ext);
}

sub grammar ($rand, $size, $tiny, $options, $ext) {
    my %model = (
        size  => $size,
        tiny  => $tiny,
        light => $ext->{light} ? 1 : 0,
        next  => 0,     # the last number given to a variable or marker
        waits => 0,     # how many wait markers the text holds
    );
    my $m = \%model;

    # What kind of program this is. A wild program uses operations whose
    # outcome depends on which task runs first, so its variants are not
    # compared with each other.
    $m->{known} = $options->{known} ? 1 : 0;
    $m->{wild}  = $options->{wild} // ($tiny ? 0 : $rand->chance(25));
    $m->{multi} = $tiny ? $rand->chance(50)
                : $m->{wild} || $rand->chance($m->{light} ? 30 : 60);
    $ext->{setup}->($m, $rand) if $ext->{setup};
    $m->{wait_rate} = $tiny ? 6 : $rand->pick(0, 8, 16, 30);

    my $factories = $tiny ? 1 : 1 + $rand->int(1 + $size);
    my $tasks     = !$m->{multi} ? 0 : $tiny ? 1 : 1 + $rand->int(1 + int($size / 2));

    my $new_context = sub (%fields) {
        return context($m, $rand,
            statement => \&statement,
            ext       => $ext,
            yield     => $fields{kind} eq 'gen',   # a yield may be written here
            wait      => 1,                        # a wait may be written here
            topic     => 1,                        # $_ is the body's own here
            ctl       => undef,                    # the loop a next may leave
            %fields);
    };

    # Later factories are generated first. A body can only refer to the
    # factories after its own, which keeps the depth of calls bounded, and
    # to itself through a counter which each level decrements.
    $m->{factories} = [ map { { name => "mk_g$_" } } 1 .. $factories ];
    for my $index (reverse 0 .. $factories - 1) {
        my $cx = $new_context->(kind => 'gen', index => $index,
                                budget => $tiny ? 3 : 3 + $rand->int(2 + $size));
        $cx->{scopes}[0]{vals} = ['$p[0]', '$_[0]'];
        my $body = block($cx, 99);

        # Half the bodies which reach their end return something there.
        # What a generator returns is not one of its items, and a return
        # left to chance is too rare for anything to depend on that.
        push @$body, s_return($cx) if !$tiny && !$cx->{scopes}[0]{ended} && $rand->chance(50);
        $m->{factories}[$index]{body} = $body;
    }

    $m->{tasks} = [ map { { name => "t$_" } } 1 .. $tasks ];
    for my $index (reverse 0 .. $tasks - 1) {
        my $cx = $new_context->(kind => 'task', index => $index,
                                budget => $tiny ? 2 : 3 + $rand->int(2 + $size));
        $cx->{scopes}[0]{vals} = ['$p[0]'];

        # Every task is handed a generator by the task which starts it.
        # A generator is offered twice: under "gens" to the statements
        # which call it, and under "srcs" to an extension which wants a
        # source of a sequence.
        declare($cx, gens => '$p[1]');
        declare($cx, srcs => { var => '$p[1]', kind => 'gen', class => 'stateful', total => 0 });
        $m->{tasks}[$index]{body} = block($cx, 99);
    }

    my $cx = $new_context->(kind => 'task', index => -1,
                            budget => $tiny ? 3 : 5 + $rand->int(4 + 2 * $size));
    $m->{root} = { name => 'root', body => block($cx, 99) };

    return $m;
}

# ---- values ----

# An expression for one scalar value. Fresh numbers are preferred to a
# small alphabet because a trace of distinct values says where each one
# came from.
sub val ($cx) {
    my $r = $cx->{r};
    return 100 + fresh($cx) if $cx->{m}{tiny};

    my @seen = visible($cx, 'vals');
    return $r->pick(@seen) if @seen && $r->chance(30);

    return $r->weighted(
        [ 10, sub { 100 + fresh($cx) } ],
        [ 4,  sub { $r->int(4) } ],
        [ 3,  sub { "'" . $r->pick(qw(a b c)) . "'" } ],
        [ 2,  sub { 'undef' } ],
        [ 1,  sub { "''" } ],
        [ 2,  sub { '[' . $r->int(9) . ", ['" . $r->pick(qw(x y)) . "', undef]]" } ],
        [ 1,  sub { '{ k => [' . $r->int(9) . '] }' } ],
        [ 2,  sub { "Obj->new('o" . fresh($cx) . "')" } ],
    )->();
}

sub vals ($cx, $low, $high) {
    my $count = $cx->{r}->range($low, $high);
    return join ', ', map { val($cx) } 1 .. $count;
}

# A value which is safe to compare as text.
sub plain_val ($cx) {
    my $r = $cx->{r};
    return $r->weighted([ 5, 100 + fresh($cx) ], [ 2, $r->int(3) ], [ 2, "'" . $r->pick(qw(a b)) . "'" ]);
}

sub condition ($cx) {
    my $r = $cx->{r};
    my @seen = visible($cx, 'vals');
    my $subject = @seen ? $r->pick(@seen) : $r->int(5);
    return $r->pick("num($subject) % 2", "num($subject) > 1", "!defined($subject)", $r->int(2));
}

# ---- statements ----

sub statement ($cx) {
    my ($m, $r, $ext) = @$cx{qw(m r ext)};

    my $core  = $m->{light} ? 0 : 1;
    my $light = $m->{light} ? 1 : 0;
    my $gen   = $cx->{yield} ? 1 : 0;
    my $task  = $cx->{kind} eq 'task' ? 1 : 0;
    my $room  = $cx->{depth} < 3 ? 1 : 0;
    my $gens  = () = visible($cx, 'gens');
    my $tasks = () = visible($cx, 'tasks');
    my $srcs  = () = visible($cx, 'srcs');
    my $wild  = $m->{wild} ? 1 : 0;
    my $waits = $cx->{wait} ? $m->{wait_rate} : 0;
    my $made  = @{ $m->{factories} } - 1 - ($cx->{kind} eq 'gen' ? $cx->{index} : -1);
    my $spawn = $task && $m->{multi} ? @{ $m->{tasks} } - 1 - $cx->{index} : 0;

    # Whether an exception may be thrown here with nothing to catch it.
    # In the root that would end the program before most of it had run.
    my $bare = $cx->{in_eval} || !($task && $cx->{index} < 0) ? 1 : 0;
    local $cx->{bare} = $bare;

    my %flags = (gen => $gen, task => $task, room => $room, gens => $gens, tasks => $tasks,
                 srcs => $srcs, wild => $wild, waits => $waits, made => $made, spawn => $spawn);

    if ($m->{tiny}) {
        return $r->weighted(
            [ $gen,                 \&s_yield ],
            [ $gen && $made,        \&s_yield_from ],
            [ $made && !$gens,      \&s_newgen ],
            [ $gens,                \&s_call ],
            [ $room,                \&s_eval ],
            [ $cx->{depth} ? 1 : 0, \&s_die ],
            [ 1,                    \&s_wait ],
            [ $spawn && !$tasks,    \&s_spawn ],
            [ $tasks,               \&s_await ],
            [ $gen,                 \&s_return ],
            ($ext->{tiny_statements} ? $ext->{tiny_statements}->($cx, \%flags) : ()),
        )->($cx);
    }

    return $r->weighted(
        [ 3,                                  \&s_note ],
        [ 14 * $gen,                          \&s_yield ],
        [ 3 * $room * ($core + $light),       \&s_loop ],
        [ 3 * $room * ($core + $light),       \&s_if ],
        [ ($gens ? 3 : 10) * ($made ? 1 : 0), \&s_newgen ],
        [ 10 * ($gens ? 1 : 0) * $core,       \&s_call ],
        [ 2 * ($gens ? 1 : 0) * $light,       \&s_call ],
        [ 12 * $gen * ($gens || $made ? 1 : 0), \&s_yield_from ],
        [ 4 * $gen * $room * $core,           \&s_recurse ],
        [ 1 * $gen,                           \&s_return ],
        [ $task && $cx->{depth} ? 1 : 0,      \&s_return ],
        [ 3 * $gen * ($m->{multi} ? 1 : 0),   \&s_await_arg ],
        [ ($cx->{in_eval} ? 4 : $bare) * $core, \&s_die ],
        [ 4 * $room * $core,                  \&s_eval ],
        [ 2 * $room * $core,                  \&s_try ],
        [ 2 * $core,                          \&s_defer ],
        [ 1 * $gen,                           \&s_want ],
        [ 2 * $core,                          \&s_local ],
        [ 2 * $core,                          \&s_local_check ],
        [ 2 * $core,                          \&s_obj ],
        [ $waits,                             \&s_wait ],
        [ 2 * ($waits ? 1 : 0),               \&s_cede ],
        [ 4 * ($gens ? 1 : 0) * $core,        \&s_errchk ],
        [ 1 * $cx->{topic} * $core,           \&s_topic ],
        [ 2 * $gen * $core,                   \&s_refused_yield ],
        [ 2 * $gen * $core,                   \&s_map_yield ],
        [ 2 * $room * $core,                  \&s_match ],
        [ 2 * $core,                          \&s_match_check ],
        [ ($tasks ? 10 : 30) * ($spawn ? 1 : 0), \&s_spawn ],
        [ 12 * ($tasks ? 1 : 0),              \&s_await ],
        [ 5 * ($tasks ? 1 : 0),               \&s_all ],
        [ 8 * $wild * ($tasks ? 1 : 0),       \&s_cancel ],
        [ 5 * $wild * ($tasks ? 1 : 0),       \&s_race ],
        [ 3 * $wild * ($tasks ? 1 : 0),       \&s_state ],
        [ 4 * $wild * ($cx->{wait} ? 1 : 0),  \&s_wild_wait ],
        ($ext->{statements} ? $ext->{statements}->($cx, \%flags) : ()),
    )->($cx);
}

sub s_note ($cx) { return raw("T(\$A, 'note', " . vals($cx, 1, 2) . ');') }

# True some of the time, for a check which costs a statement of its own.
# The tiny grammar has every such check, rather than a choice for each
# which would multiply its programs.
sub checked ($cx, $percent) { return $cx->{m}{tiny} ? 1 : $cx->{r}->chance($percent) }

# A yield of these values. A list in parentheses is compiled another way
# from a bare one, so both are written.
sub yield_of ($cx, $values) {
    return "yield $values" if $cx->{m}{tiny} || $cx->{r}->chance(60);
    return "yield($values)";
}

# Every yield and return of a generator says first what it is about to
# hand over. What the caller then receives is checked against that, by a
# call which made a record of itself and by a loop which has the generator
# to itself. The values are written out twice. Writing them twice can only
# make a second object with the same tag, which is released at once.
sub giving ($kind, $values) { return "giving(\$K, '$kind'" . (length $values ? ", $values" : '') . ');' }

sub s_yield ($cx) {
    my $r = $cx->{r};
    my $n = fresh($cx);
    my $values = vals($cx, 0, $cx->{m}{tiny} ? 1 : 3);
    my $said = giving('y', $values);

    # The context of the call which has just resumed the body.
    my $want = !$cx->{m}{tiny} && $r->chance(50) ? want_check($cx) : '';

    return $r->weighted(
        [ 3, sub { raw("$said\nT(\$A, 'resumed', chk('c$n', 'before', (" . yield_of($cx, $values) . "), 'after'));$want") } ],

        # The same, with what the yield gave checked against the arguments
        # of the call which resumed it.
        [ 2, sub {
            raw("$said\nmy \@y$n = chk('c$n', 'before', (" . yield_of($cx, $values) . "), 'after');\n"
              . "taking(\$K, 'list', \@y$n);\nT(\$A, 'resumed', \@y$n);$want");
        } ],
        [ 3, sub { raw("$said\n" . yield_of($cx, $values) . ";$want") } ],
        [ 2, sub {
            declare($cx, vals => "\$y$n");
            my $taken = checked($cx, 50) ? "\ntaking(\$K, 'scalar', \$y$n);" : '';
            raw("$said\nmy \$y$n = " . yield_of($cx, $values) . ";$taken\nT(\$A, 'resumed1', \$y$n);$want");
        } ],
        [ 1, sub {
            my $value = val($cx);
            raw('(' . giving('y', $value) =~ s/;\z//r . ', ' . yield_of($cx, $value) . ') for 1 .. ' . $r->range(1, 3) . ';');
        } ],
    )->();
}

sub s_loop ($cx) {
    my $r = $cx->{r};
    my $n = fresh($cx);
    my $times = $r->range(1, 3);
    my $in = inner($cx, ctl => undef);

    # A loop over a package variable binds it for the loop, and that
    # binding has to be put aside and brought back around a suspension
    # as a local is. Its value changes with each pass, so the checks
    # inside only record it.
    if (!$cx->{m}{tiny} && $r->chance(15)) {
        my $name = 'L' . $r->range(1, 3);
        $in->{scopes}[-1]{locals}{$name} = '?';
        return blk("for \$$name (1 .. $times)", block($in, $r->range(1, 3)));
    }

    declare($in, vals => "\$i$n");
    my $head = $r->chance(70) ? "for my \$i$n (1 .. $times)"
                              : "for (my \$i$n = 0; \$i$n < $times; ++\$i$n)";
    return blk($head, block($in, $r->range(1, 3)));
}

sub s_if ($cx) {
    my $r = $cx->{r};
    my $node = blk('if (' . condition($cx) . ')', block(inner($cx), $r->range(1, 2)));
    if ($r->chance(40)) {
        $node->{mid} = 'else';
        $node->{b2}  = block(inner($cx), $r->range(1, 2));
    }
    return $node;
}

# The arguments which every factory takes before its own: the label of the
# task, the label of the new generator, and how far it may still recurse.
sub factory_call ($cx, $index, $depth) {
    my $name = $cx->{m}{factories}[$index]{name};
    my $n = fresh($cx);
    return "$name(\$TA, \"\$A>g" . ($index + 1) . ".$n\", $depth" . args($cx, ', ') . ')';
}

sub args ($cx, $lead = '') {
    my $values = vals($cx, 0, 2);
    return length $values ? "$lead$values" : '';
}

# The index of a factory this body may use, or nothing.
sub deeper_factory ($cx) {
    my $first = $cx->{kind} eq 'gen' ? $cx->{index} + 1 : 0;
    my $last  = $#{ $cx->{m}{factories} };
    return if $first > $last;
    return $cx->{r}->range($first, $last);
}

sub s_newgen ($cx) {
    my $index = deeper_factory($cx) // return s_note($cx);
    my $n = fresh($cx);
    declare($cx, gens => "\$g$n");
    declare($cx, srcs => { var => "\$g$n", kind => 'gen', class => 'stateful', total => 0 });

    # A task sometimes gives a generator one of its tasks to wait for.
    my @tasks = visible($cx, 'tasks');
    my $call = factory_call($cx, $index, $cx->{r}->int(3));
    $call =~ s/\)\z/, $tasks[-1])/ if @tasks && $cx->{r}->chance(40);
    return raw("my \$g$n = $call;");
}

# Waits for the tasks among the arguments the generator was made with.
sub s_await_arg ($cx) {
    return raw("eval { T(\$A, 'await-arg', map { await \$_ } grep { builtin::blessed(\$_) && \$_->isa('XPerl::Task') } \@p); 1 }"
             . " or T(\$A, 'caught', XO());");
}

# Most calls are caught where they are made. A program whose first failed
# call ended its body would exercise little.
sub guarded ($cx, $statement, $rate = 75) {
    return raw($statement) unless $cx->{r}->chance($rate);
    return raw(caught($statement));
}

# The text of a statement, or of several lines of them, in an eval which
# records what it caught.
sub caught ($statement) {
    return "eval { $statement 1 } or T(\$A, 'caught', XO());" unless $statement =~ /\n/;
    return join "\n", 'eval {', map({ "    $_" } split /\n/, $statement), '    1;', "} or T(\$A, 'caught', XO());";
}

# A call of a generator for a list, recorded as EVENT. Half are written
# plainly. The other half make a record of the call, which the generator
# finds while it runs and leaves what it hands over in, so that what came
# back can be checked against what was sent: see the helpers in parts().
sub list_call ($cx, $g, $args, $event = 'call') {
    my $n = fresh($cx);
    return "T(\$A, '$event', chk('c$n', 'before', $g->($args), 'after'));" unless checked($cx, 50);

    return join "\n",
        "my \$k$n = calling($g, 'list'" . (length $args ? ", $args" : '') . ');',
        "my \@c$n = chk('c$n', 'before', do { local \$CALL = \$k$n; $g->($args) }, 'after');",
        "given(\$k$n, $g, \@c$n);",
        "T(\$A, '$event', \@c$n);";
}

sub s_call ($cx) {
    my $r = $cx->{r};
    my @gens = visible($cx, 'gens') or return s_newgen($cx);
    my $g = $r->pick(@gens);
    my $n = fresh($cx);
    my $args = args($cx);
    my $record = "calling($g, 'WANT'" . (length $args ? ", $args" : '') . ')';

    return $r->weighted(
        [ 6, sub { guarded($cx, list_call($cx, $g, $args)) } ],
        [ 3, sub {
            declare($cx, vals => "\$r$n");
            my $call = "\$r$n = $g->($args);";
            $call = join "\n", "my \$k$n = " . $record =~ s/WANT/scalar/r . ';',
                               "\$r$n = do { local \$CALL = \$k$n; $g->($args) };",
                               "given(\$k$n, $g, \$r$n);"
                if checked($cx, 50);
            raw("my \$r$n;\n" . caught($call) . "\nT(\$A, 'scall', \$r$n);");
        } ],
        [ 2, sub {
            guarded($cx, checked($cx, 50) ? '{ local $CALL = ' . $record =~ s/WANT/void/r . "; $g->($args); }"
                                          : "$g->($args);");
        } ],
        [ 1, sub { guarded($cx, "T(\$A, 'calls', map { $g->(\$_) } 1 .. 2);") } ],
        [ 2, sub { raw("T(\$A, 'state', state_of($g), $g->result);") } ],
    )->();
}

sub s_yield_from ($cx) {
    my $r = $cx->{r};
    my @gens = visible($cx, 'gens');
    my $index = deeper_factory($cx);
    return s_yield($cx) unless @gens || defined $index;

    my $target = @gens && (!defined $index || $r->chance(55)) ? $r->pick(@gens)
                                                              : factory_call($cx, $index, $r->int(2));
    my $n = fresh($cx);

    # While it delegates, what this generator hands over is what the other
    # one yields, which the other one cannot know to say on its behalf.
    # So it says once that its callers can no longer tell what to expect.
    my $loose = 'loose($K);';

    # The other body runs in the context of the yield_from, whichever call
    # resumes it, and what it returns is the value of the yield_from. Half
    # the time a record of the delegation tells the other body the first
    # and collects the second.
    my $record = checked($cx, 50);
    my $before = $record ? "$loose\nmy \$k$n = delegating(my \$d$n = $target, 'WANT');" : $loose;
    my $from   = $record ? "do { local \$CALL = \$k$n; yield_from \$d$n }" : "yield_from $target";

    return $r->weighted(
        [ 5, sub {
            my $text = $record
                ? "\nmy \@c$n = chk('c$n', 'before', ($from), 'after');\nreturned(\$k$n, \@c$n);\nT(\$A, 'yf', \@c$n);"
                : "\nT(\$A, 'yf', chk('c$n', 'before', ($from), 'after'));";
            guarded($cx, $before =~ s/WANT/list/r . $text, 40);
        } ],
        [ 3, sub {
            declare($cx, vals => "\$r$n");
            my $after = $record ? "\nreturned(\$k$n, \$r$n);" : '';
            raw($before =~ s/WANT/scalar/r . "\nmy \$r$n = $from;$after\nT(\$A, 'yf1', \$r$n);");
        } ],
        [ 2, sub { guarded($cx, "$loose\nyield_from $target;", 30) } ],
    )->();
}

# A generator which makes another from its own factory, one level down.
sub s_recurse ($cx) {
    # KNOWN FAULT. A closure which makes another from its own factory can
    # lose the captures of a match it has in scope. Perl does this for a
    # closure which is not kept, and XPerl for one kept in a lexical as
    # well. The two are kept apart until that is put right.
    return s_note($cx) if $cx->{matched} && !$cx->{m}{known};

    my $n = fresh($cx);
    my $in = inner($cx, self_made => 1);
    declare($in, gens => "\$g$n");
    my $make = raw("my \$g$n = " . factory_call($cx, $cx->{index}, '$d - 1') . ';');
    return blk('if ($d > 0)', [ $make, @{ block($in, $cx->{r}->range(1, 2)) } ]);
}

# A generator returns a list, and a task or the root one value.
sub s_return ($cx) {
    end_block($cx);

    # What a task returns carries its label, as its last line does.
    return raw('return ' . ($cx->{index} < 0 ? val($cx) : '[$TA, ' . val($cx) . ']') . ';') unless $cx->{kind} eq 'gen';

    my $values = vals($cx, 0, 2);
    return raw(giving('r', $values) . "\nreturn" . (length $values ? " $values;" : ';'));
}

# Most exceptions are text. One in five is a reference, which takes
# another path through exception delivery.
sub s_die ($cx) {
    end_block($cx);
    my $n = fresh($cx);
    return raw("die ['boom', $n];") if !$cx->{m}{tiny} && $cx->{r}->chance(20);
    return raw("die \"boom $n\\n\";");
}

sub s_eval ($cx) {
    # A next which left an eval would warn, so loop control for a loop
    # outside is not written inside one.
    my $in = inner($cx, in_eval => 1, ctl => undef);
    my $body = block($in, $cx->{r}->range(1, 3));

    # A return in an eval block only leaves the block, so a generator
    # which said it was about to return takes that back afterwards.
    my $unsaid = grep({ ($_->{t} // '') =~ /^giving\(\$K, 'r'/m } flatten($body)) ? ' not_returned($K);' : '';

    return blk('eval', $body, " or T(\$A, 'caught', XO());$unsaid", last => '1;');
}

sub s_try ($cx) {
    my $r = $cx->{r};
    my $in = inner($cx, in_eval => 1, ctl => undef);
    my $tail = " catch (\$e, \$x) { T(\$A, 'catch', XO(\$x)); }";
    $tail .= " finally { T(\$A, 'finally " . fresh($cx) . "'); }" if $r->chance(30);
    return blk('try', block($in, $r->range(1, 3)), $tail);
}

# A block which runs as its scope is left, however that happens: by
# falling off the end, by an exception, by a task being cancelled or by a
# generator being dropped. Some catch an exception of their own on the
# way, which has to work in the middle of any of those.
sub s_defer ($cx) {
    my $n = fresh($cx);
    return raw("defer { T(\$A, 'defer $n'); }") if $cx->{m}{tiny} || $cx->{r}->chance(70);
    return raw("defer { eval { die \"in defer $n\\n\" }; T(\$A, 'defer $n', XO()); }");
}

# The context of the call which resumed the generator most recently.
sub s_want ($cx) {
    return raw("T(\$A, 'want', wantarray ? 'list' : defined(wantarray) ? 'scalar' : 'void');" . want_check($cx));
}

# In an eval block wantarray gives the context of the block, so only the
# body outside one can be held to the context of its call. One flag
# stands for eval and try here, and the check is left out of both.
sub want_check ($cx) { return $cx->{in_eval} ? '' : "\nck_want(\$K, wantarray);" }

# A pattern match, and a block in which its captures must stay what they
# were whatever else matches in the meantime: a generator this body calls,
# its caller while it is suspended, another task. The block is held, which
# keeps the reducer from moving its statements out to where the captures
# are someone else's.
sub s_match ($cx) {
    return s_note($cx) if $cx->{self_made} && !$cx->{m}{known};

    my $n = fresh($cx);
    my $in = inner($cx, ctl => undef, matched => 1);
    $in->{scopes}[-1]{match} = "m$n";

    my @body = @{ block($in, $cx->{r}->range(1, 3)) };
    push @body, raw("ck_match(\$A, \$1, 'm$n');") unless $in->{scopes}[-1]{ended};

    # The match is the condition of the block, which the reducer cannot
    # take away from the statements that depend on it. The braces around
    # the whole are what end its scope.
    return held("{ if ('m$n-$n' =~ /\\A(m[0-9]+)-/)", \@body, ' }');
}

# A generator and a task start with no match of their own. The root is an
# ordinary sub, which sees whatever its caller matched last.
sub s_match_check ($cx) {
    my ($known) = grep { defined } map { $_->{match} } reverse @{ $cx->{scopes} };
    return raw("ck_match(\$A, \$1, '$known');") if defined $known;
    return s_note($cx) if $cx->{kind} eq 'task' && $cx->{index} < 0;
    return raw('ck_match($A, $1, undef);');
}

sub s_local ($cx) {
    my $name = 'L' . $cx->{r}->range(1, 3);
    my $value = 'v' . fresh($cx);
    $cx->{scopes}[-1]{locals}{$name} = $value;
    return raw("local \$$name = '$value';");
}

# Where this body has localised a variable itself, its value is known and
# anything else is a violation. Elsewhere the value belongs to whoever is
# calling, and is only recorded.
sub s_local_check ($cx) {
    my $name = 'L' . $cx->{r}->range(1, 3);
    my ($known) = grep { defined } map { $_->{locals}{$name} } reverse @{ $cx->{scopes} };
    return raw("ck_local(\$A, '$name', \$$name, '$known');") if defined $known && $known ne '?';
    return raw("T(\$A, '$name', \$$name);");
}

sub s_obj ($cx) {
    my $n = fresh($cx);
    declare($cx, vals => "\$o$n");
    return raw("my \$o$n = Obj->new('o$n');");
}

sub s_wait ($cx) {
    my $r = $cx->{r};
    my $m = $cx->{m};
    my $n = fresh($cx);
    ++$m->{waits};

    return raw("T(\$A, 'wait', %%W($n){" . plain_val($cx) . '}%%);') if $m->{tiny};

    return $r->weighted(
        [ 6, sub { raw("T(\$A, 'wait', %%W($n){" . plain_val($cx) . '}%%);') } ],
        [ 3, sub {
            declare($cx, vals => "\$w$n");
            raw("my \$w$n = %%W($n){" . plain_val($cx) . '}%%;');
        } ],
        [ 2, sub { raw("eval { T(\$A, 'waitf', %%F($n){failed $n}%%); 1 } or T(\$A, 'caught', XO());") } ],
        [ $cx->{bare}, sub { end_block($cx); raw("%%F($n){failed $n}%%;") } ],
    )->();
}

sub s_cede ($cx) { return { k => 'cede' } }

# A generator has its own $@, so a call which returns must leave the
# caller's alone.
sub s_errchk ($cx) {
    my @gens = visible($cx, 'gens') or return s_note($cx);
    my $g = $cx->{r}->pick(@gens);
    my $n = fresh($cx);
    return blk('eval', [
        raw("eval { die \"mark $n\\n\" };"),
        raw(list_call($cx, $g, args($cx))),
        raw("ck_err(\$A, \"mark $n\\n\");"),
    ], " or T(\$A, 'caught', XO());", last => '1;');
}

sub s_topic ($cx) { return raw('ck_topic($A);') }

# A yield throws where the interpreter is in the middle of something it
# cannot put aside: a sort block, a code block in a pattern, a block which
# runs as its scope is left. The generator can catch that and carry on,
# and nothing of the yield may be left behind. So it yields a value which
# no call may ever be given, and the driver looks for it in the trace.
# Where the exception is caught matters: inside the block the operation
# goes on to finish, and outside it the operation is abandoned.
sub s_refused_yield ($cx) {
    my $r = $cx->{r};
    my $n = fresh($cx);

    # Each is a block of its own, so that a match made here is not the
    # body's last match afterwards.
    my %site = (
        sort    => '{ my @s = sort { %s; $a <=> $b } 3, 1, 2; }',
        pattern => "{ 'abc' =~ /b(?{ %s })c/; }",
        defer   => '{ defer { %s } }',
        finally => '{ try { 1 } catch ($e) { } finally { %s } }',
    );
    my $where = $r->pick(sort keys %site);

    my $text = $r->chance(60)
        ? "my \$x$n = 'none'; " . sprintf($site{$where}, "eval { yield 'ghost$n'; 1 } or \$x$n = XO()")
          . " T(\$A, 'refused-$where', \$x$n);"
        : "T(\$A, 'refused-$where', eval { " . sprintf($site{$where}, "yield 'ghost$n'") . " 1 } ? 'ran' : XO());";
    return raw($text);
}

sub s_map_yield ($cx) {
    my $n = fresh($cx);
    my $times = $cx->{r}->range(1, 3);
    my $values = '$_, ' . val($cx);
    return raw("T(\$A, 'map-yield', map { " . giving('y', $values)
             . " chk('c$n', 'before', (" . yield_of($cx, $values) . "), 'after') } 1 .. $times);");
}

# ---- tasks ----

sub s_spawn ($cx) {
    my ($m, $r) = @$cx{qw(m r)};
    my $index = $r->range($cx->{index} + 1, $#{ $m->{tasks} });
    my $n = fresh($cx);
    declare($cx, tasks => "\$t$n");

    # The new task is handed a generator which this one may have begun,
    # and which no later statement here can reach. Its events could
    # interleave with either task's, so it has a label of its own which
    # puts it in neither. A wild program hands over a generator which
    # this task goes on using as well.
    my @gens = visible($cx, 'gens');
    my @before;
    my $handed = "\$g$n";
    if ($m->{wild} && @gens && $r->chance(75)) {
        $handed = $r->pick(@gens);
    }
    else {
        my $name = $m->{factories}[ deeper_factory($cx) ]{name};
        push @before, "my \$m$n = \"M\$TA.\" . ++\$SPAWNED{\"M\$TA\"};",
                      "my \$g$n = $name(\$m$n, \$m$n, " . $r->int(2) . args($cx, ', ') . ');';
        push @before, caught(list_call($cx, "\$g$n", args($cx)))
            for 1 .. $r->weighted([ 5, 0 ], [ 3, 1 ], [ 2, 2 ]);
    }

    # The first argument is a copy of its own. A task's arguments stay
    # aliases until it starts, so a variable which changed in the meantime
    # would give it a value which depends on when that was.
    #
    # The label is kept beside the task. What a task returns carries its
    # label, so whoever waits for it can tell that the value is its own.
    my $call = join "\n", @before,
        "my \$l$n = \$TA . '.' . ++\$SPAWNED{\$TA};",
        "my \$t$n = $m->{tasks}[$index]{name}(\$l$n, my \$p$n = " . val($cx) . ", $handed);";

    # Tasks on this list are awaited before the run ends. A wild program
    # sometimes leaves one off, for the run to cancel.
    return raw($call) if $m->{wild} && $r->chance(30);
    return raw("$call\npush \@ALL, \$t$n;");
}

sub s_await ($cx) {
    my @tasks = visible($cx, 'tasks') or return s_note($cx);
    my $t = $cx->{r}->pick(@tasks);
    return guarded($cx, "T(\$A, 'await', from([" . label_of($t) . "], await $t));", 70);
}

# The variable which holds the label of the task in this one.
sub label_of ($task) { return $task =~ s/\A\$t/\$l/r }

# Which input failed first depends on the order the tasks ran in, so only
# the fact of a failure is recorded. When none failed, the results must be
# those of the inputs in the order they were given. Each has finished by
# then, and waiting for a finished task gives no other task a turn.
sub s_all ($cx) {
    my $r = $cx->{r};
    my @tasks = visible($cx, 'tasks');
    my @inputs = map { $r->pick(@tasks) } 1 .. ($cx->{m}{tiny} ? 2 : $r->range(2, 3));

    # The case worth having is the one where the inputs do not finish in
    # the order they were given. A task started later tends to finish
    # later, so most of the time the inputs are different tasks, the
    # later ones first.
    if (!$cx->{m}{tiny} && $r->chance(70)) {
        my $last = $#tasks < 2 ? $#tasks : 2;
        @inputs = reverse @tasks[ $#tasks - $last .. $#tasks ];
        push @inputs, $inputs[0] if @inputs == 1;
    }
    my $list = join ', ', @inputs;
    my $each = join ', ', map { "await $_" } @inputs;

    return raw("{ my \$all = eval { await XPerl::Task->all($list) }; T(\$A, 'all', \$all ? \@\$all : 'failed');"
             . " ck_same(\"\$A: the results of all()\", \$all, [$each]) if \$all; }");
}

# Cancelling a task which has not started is the dull case, so the others
# are often given some turns first.
sub s_cancel ($cx) {
    my $r = $cx->{r};
    my $t = $r->pick(visible($cx, 'tasks'));
    my $turns = $r->weighted([ 4, '' ], [ 3, "cede;\n" ], [ 3, 'cede for 1 .. ' . $r->range(2, 4) . ";\n" ]);
    return raw("${turns}T(\$A, 'cancel', eval { $t->cancel; 1 } ? 'ok' : XO());");
}

sub s_race ($cx) {
    my $r = $cx->{r};
    my @tasks = visible($cx, 'tasks');
    my ($one, $two) = ($r->pick(@tasks), $r->pick(@tasks));
    my $labels = join ', ', map { label_of($_) } $one, $two;
    return raw("{ my \$race = eval { [from([$labels], await XPerl::Task->race($one, $two))] };"
             . " T(\$A, 'race', \$race ? \@\$race : XO()); }");
}

sub s_state ($cx) {
    my $t = $cx->{r}->pick(visible($cx, 'tasks'));
    return raw("T(\$A, 'task-state', $t->state);");
}

# Waits in places which cannot suspend. Whether one throws depends on
# whether the task it waits for has finished, which is why only a wild
# program has them. A run cannot be started inside another, either.
sub s_wild_wait ($cx) {
    my $r = $cx->{r};
    my $n = fresh($cx);
    ++$cx->{m}{waits};
    my $wait = "%%W($n){" . plain_val($cx) . '}%%';
    my @more = $cx->{ext}{wild_waits} ? $cx->{ext}{wild_waits}->($cx, $n, $wait) : ();

    return raw($r->pick(
        @more,
        "T(\$A, 'nested-run', eval { run(XPerl::Task->resolved(1)); 1 } ? 'ran' : XO());",
        "T(\$A, 'sort-wait', eval { my \@s = sort { my \$w = $wait; \$a <=> \$b } 2, 1; 1 } ? 'sorted' : XO());",
        "defer { T(\$A, 'defer-wait', eval { my \$w = $wait; 1 } ? 'waited' : XO()); }",
        "{ local \$H{x} = 1; T(\$A, 'local-wait', eval { my \$w = $wait; 1 } ? 'waited' : XO()); }",
    ));
}

# ---- variants ----

# How a wait which gives a value is written in each mode. "none" is the
# value itself, with no task involved.
my %WAIT = (
    none   => sub ($value) { $value },
    ready  => sub ($value) { "(await XPerl::Task->resolved($value))" },
    later  => sub ($value) { "(await later($value))" },
    soon   => sub ($value) { "(await soon($value))" },
    delay  => sub ($value) { "do { await XPerl::Task->delay(0); await XPerl::Task->resolved($value) }" },
    cede   => sub ($value) { "do { cede; $value }" },
    helper => sub ($value) { "wait_in_helper($value)" },
);

# The same for a wait which fails.
my %FAIL = (
    none   => sub ($text) { qq{do { die "$text\\n" }} },
    ready  => sub ($text) { qq{(await XPerl::Task->rejected("$text\\n"))} },
    later  => sub ($text) { qq{(await later_fail("$text\\n"))} },
    soon   => sub ($text) { qq{(await soon_fail("$text\\n"))} },
    delay  => sub ($text) { qq{do { await XPerl::Task->delay(0); await XPerl::Task->rejected("$text\\n") }} },
    cede   => sub ($text) { qq{do { cede; die "$text\\n" }} },
    helper => sub ($text) { qq{(await later_fail("$text\\n"))} },
);

my @MIXED = qw(later ready delay soon cede helper none);

# The variants of a model, the reference first. EXT can have
#
#   needs_task  sub ($text) which is true if the extension's statements in
#               this text need a task to run in
#   variants    sub ($model, $waits) returning more variants; a variant
#               has a name, a "mode" from %WAIT, a "driver" which is
#               "task" or "sync", and whatever the extension keeps there
sub variant_list ($model, $ext) {
    my $probe = body_text($model, render_state($model, { mode => 'none', driver => 'task' }, $ext));

    my $waits = grep { ($_->{t} // '') =~ /%%[WF]\(/ } all_nodes($model);

    my @variants = ({ name => 'task', mode => 'none', driver => 'task' });

    # A program with one task does nothing which needs a task, once its
    # waits are written as plain values.
    push @variants, { name => 'sync', mode => 'none', driver => 'sync' }
        unless @{ $model->{tasks} } || $model->{wild} || $ext->{needs_task} && $ext->{needs_task}->($probe);

    if ($waits) {
        push @variants, map { { name => $_, mode => $_, driver => 'task' } } qw(ready later delay mixed);
    }
    push @variants, $ext->{variants}->($model, $waits) if $ext->{variants};

    return @variants;
}

sub all_nodes ($model) {
    return map { flatten($_->{body}) } @{ $model->{factories} }, @{ $model->{tasks} }, $model->{root};
}

# How closely a variant's trace can be held to the reference's, loosest
# last: the same events in the same order, the same events within each
# task, and the same events from each body and each source.
my %LEVEL_RANK = (exact => 2, task => 1, fine => 0);

# The trace as the lines of each group which must match, for the looser
# of the levels the two texts were rendered at. A wild program is not
# compared at all.
sub projection ($model, $variant, $reference, $trace) {
    return if $model->{wild};

    my ($level) = sort { $LEVEL_RANK{$a} <=> $LEVEL_RANK{$b} } $variant->{level}, $reference->{level};
    my %groups;
    for my $line (@$trace) {
        my ($actor) = $line =~ /\A([^|]*)\|/;
        my $group = $level eq 'exact' ? 'all' : $level eq 'task' ? $actor =~ s/>.*//r : $actor;
        push @{ $groups{$group} }, $line;
    }
    return \%groups;
}

# ---- rendering ----

# What Fuzz::Build::lines needs to write the nodes of a variant. EXT can
# add "kinds", subs for the kinds of node its statements make. A sub is
# given the node, the depth and this hash, whose "state" it may read and
# change.
sub render_state ($model, $variant, $ext) {
    my %state = (%$variant, level => 'exact', salt => $model->{size});
    my $mode = sub ($id) {
        return $state{mode} unless $state{mode} eq 'mixed';
        return $MIXED[ ($id + $state{salt}) % @MIXED ];
    };

    return {
        state => \%state,
        text  => sub ($text) {
            $text =~ s/%%W\((\d+)\)\{(.*?)\}%%/$WAIT{ $mode->($1) }->($2)/ge;
            $text =~ s/%%F\((\d+)\)\{(.*?)\}%%/$FAIL{ $mode->($1) }->($2)/ge;
            return $text;
        },
        kinds => {
            cede => sub ($node, $depth, $render) { $state{driver} eq 'sync' ? () : ('    ' x $depth) . 'cede;' },
            %{ $ext->{kinds} // {} },
        },
    };
}

# The text of one variant. It leaves in the variant how closely its trace
# can be compared with the reference. EXT can add "parts", helper subs in
# the form Fuzz::Skeleton::select_parts takes.
sub source_text ($model, $variant, $ext) {
    my $render = render_state($model, $variant, $ext);
    my $state = $render->{state};
    my $body = body_text($model, $render);

    # With several tasks, a wait changes which of them runs next. An
    # await of a task which has finished is not such a wait: it gives no
    # other task a turn, so the "ready" variant keeps the exact order.
    $state->{level} = 'task'
        if $state->{level} eq 'exact' && $body =~ /^async sub /m && $variant->{mode} !~ /^(?:none|ready)$/;
    $variant->{level} = $state->{level};

    my $driver = $variant->{driver} eq 'sync' ? <<'SYNC' : <<'TASK';
eval { T('T0', 'root', root('T0')); 1 } or T('T0', 'root-died', XO());
SYNC
my $main = async sub () {
    eval { T('T0', 'root', root('T0')); 1 } or T('T0', 'root-died', XO());

    # Every task gets to finish, so that none is cancelled part-way at a
    # point which depends on the order they ran in.
    while (@ALL) {
        my $task = shift @ALL;
        eval { await $task; 1 };
    }
    return 1;
};
$_ = 'topic-main';
eval { run($main->()); 1 } or T('T0', 'run-died', XO());
bad('main: $_ was not restored') unless defined $_ && $_ eq 'topic-main';
TASK

    # A yield which was refused must have left nothing for any call.
    my $ghosts = $body =~ /'ghost[0-9]/
        ? "bad('a value which a refused yield was given reached a caller') if recorded(qr/\\bghost[0-9]/);\n" : '';

    my $program = "$body\n$driver\n\@ALL = \@HELPERS = ();\n$ghosts";
    my $helpers = Fuzz::Skeleton::select_parts([ parts(), @{ $ext->{parts} // [] } ], $program);
    return "$helpers\n$program";
}

# The subs of the program, without the helpers or the driver.
sub body_text ($model, $render) {
    my @parts;

    for my $factory (@{ $model->{factories} }) {
        push @parts, join "\n",
            "sub $factory->{name} (\$TA, \$A, \$d, \@p) {",
            '    my $K;',
            '    my $g = gen {',
            '        $_ = "topic-$A";',
            "        T(\$A, 'start', \@_);",
            "        taking(\$K, 'list', \@_);",
            lines($factory->{body}, 2, $render),
            '    };',
            '',
            '    # The body knows its generator by this, as its callers do. It',
            '    # cannot hold the generator itself, which would never be freed.',
            '    $K = born($g);',
            '    return $g;',
            '}';
    }

    for my $task (@{ $model->{tasks} }) {
        push @parts, join "\n",
            "async sub $task->{name} (\$TA, \@p) {",
            '    my $A = $TA;',
            '    $_ = "topic-$A";',
            "    T(\$A, 'begin', \$p[0]);",
            lines($task->{body}, 1, $render),
            '    return "$TA done";',
            '}';
    }

    push @parts, join "\n",
        'sub root ($TA) {',
        '    my $A = $TA;',
        '    $_ = "topic-$A";',
        lines($model->{root}{body}, 1, $render),
        "    return 'root-done';",
        '}';

    # A sub is only written if another sub still calls it, which keeps a
    # reduced program short. They are visited last first, because a sub is
    # only ever called by the ones written after it, or by itself.
    for my $index (reverse 0 .. $#parts - 1) {
        my ($name) = $parts[$index] =~ /sub (\w+)/;
        my $others = join "\n", @parts[ grep { $_ != $index && defined $parts[$_] } 0 .. $#parts ];
        undef $parts[$index] unless $others =~ /\b$name\(/;
    }

    return join "\n\n", grep { defined } @parts;
}

# The helper subs a program of this plugin can use, each filed under the
# pattern which says that a text needs it.
sub parts () {
    return (
        [ qr/^/ => <<'PART' ],
require XPerl::Task;

# Tasks which the run waits for, tasks which only have to stay alive, and
# the counters behind the labels of tasks.
my (@ALL, @HELPERS, %SPAWNED);
our %H;
PART
        [ qr/\bstate_of\(/ => <<'PART' ],

# The state of an iterator or generator. The four questions which can be
# asked about it have to give one answer between them.
sub state_of ($it) {
    my $state = $it->completed ? 'completed' : $it->failed ? 'failed' : 'running';

    my %is = map { $_ => $it->$_ ? 1 : 0 } qw(running completed failed exhausted);
    my $over = $state eq 'running' ? 0 : 1;
    bad('an iterator says of itself: ' . join ', ', map { "$_ $is{$_}" } sort keys %is)
        unless $is{running} != $over && $is{exhausted} == $over && $is{completed} + $is{failed} == $over;

    return $state;
}
PART
        [ qr/\bck_match\(/ => <<'PART' ],

sub ck_match ($actor, $got, $want) {
    return if defined $got ? defined $want && $got eq $want : !defined $want;
    my $body = defined $want ? "whose last match captured $want" : 'which has matched nothing';
    bad("$actor: \$1 is " . fmt($got) . " in a body $body");
    return;
}
PART
        [ qr/\bfrom\(/ => <<'PART' ],

# What waiting for a task gave. A task returns a value which carries its
# label, and that must be the label of one of the tasks which were asked.
sub from ($labels, @values) {
    my $value = $values[0];
    my $label = ref $value eq 'ARRAY' ? $value->[0] : ($value // '') =~ /\A(\S+) done\z/ ? $1 : 'no task';
    bad('the result of ' . join(' or ', @$labels) . ' was awaited, and that of ' . fmt($label) . ' was given')
        unless @values == 1 && grep { $_ eq ($label // '') } @$labels;
    return @values;
}
PART
        [ qr/\b(?:born|calling|delegating|giving|taking|given|returned|stepped|ck_want|loose|not_returned)\(
            |\b(?:watching|expecting|item|ended)\(/x => <<'PART' ],

# ---- what a generator hands over, against what is received ----
#
# A generator says what it is about to yield or return, with giving(). A
# call can make a record of itself with calling() and leave it in $CALL
# for as long as the call lasts, where the body finds it. The record then
# holds what the body said, for given() to compare with what the call
# returned, and the arguments and context of the call, for taking() and
# ck_want() to compare with what the body sees. A body only looks at a
# record which names its own generator, so a call which made no record
# checks nothing and misleads nobody.
#
# A loop which is the only user of its source has a queue of the items it
# should be given, which item() takes them from. For a generator the queue
# is filled by giving(), and for any other source it is written out.
our $CALL;
my (%LOOSE, %QUEUE);

# The key a generator is known by. An address can be used again, so what
# was kept for the last generator there is dropped.
sub born ($generator) {
    my $key = builtin::refaddr($generator);
    delete $LOOSE{$key};
    delete $QUEUE{$key};
    return $key;
}

sub calling ($generator, $want, @args) {
    return { key => builtin::refaddr($generator), want => $want, args => [ map { fmt($_) } @args ] };
}

# The record of a yield_from, for the context the other body runs in.
# Its yields are given the arguments of calls which this does not see.
sub delegating ($generator, $want) {
    return { key => builtin::refaddr($generator), want => $want, delegated => 1 };
}

sub giving ($key, $kind, @values) {
    my @said = map { fmt($_) } @values;
    $CALL->{sent} = [ $kind, @said ] if $CALL && $CALL->{key} == $key;
    push @{ $QUEUE{$key} }, @said if $kind eq 'y' && $QUEUE{$key};
    return;
}

# A generator which delegates hands over what another yields, so from
# then on a caller which was told nothing cannot conclude anything.
sub loose ($key) { $LOOSE{$key} = 1; return }

# A return which only left an eval block.
sub not_returned ($key) {
    delete $CALL->{sent} if $CALL && $CALL->{key} == $key && $CALL->{sent} && $CALL->{sent}[0] eq 'r';
    return;
}

# What a yield evaluated to, or the arguments a body started with.
sub taking ($key, $want, @got) {
    return unless $CALL && $CALL->{key} == $key && !$CALL->{delegated};

    my @args = @{ $CALL->{args} };
    my $expected = $want eq 'list' ? join(',', @args) : $args[0] // 'undef';
    my $had = join ',', map { fmt($_) } @got;
    bad("a body was given ($had) in $want context by a call whose arguments were (" . join(',', @args) . ')')
        unless $had eq $expected;
    return;
}

# The context a body sees. A loop always calls its source for a list.
sub ck_want ($key, $got) {
    my $want = $CALL && $CALL->{key} == $key ? $CALL->{want} : $QUEUE{$key} ? 'list' : return;
    my $context = $got ? 'list' : defined $got ? 'scalar' : 'void';
    bad("a generator called in $want context sees $context context") unless $context eq $want;
    return;
}

# What a call returned. In scalar context that is the first value of a
# yield and the last of a return. A body which said nothing ran off its
# end, or had ended before, and gave nothing.
sub given ($call, $generator, @got) {
    my ($kind, @said) = @{ $call->{sent} // [] };
    return if !defined $kind && $LOOSE{ $call->{key} };

    my $want = $call->{want};
    my $expected = $want eq 'list' ? join(',', @said) : !@said ? 'undef' : $kind eq 'y' ? $said[0] : $said[-1];
    my $had = join ',', map { fmt($_) } @got;
    my $told = told($kind, @said);
    bad("a call in $want context was given ($had) by a generator which $told") unless $had eq $expected;

    my $state = state_of($generator);
    bad("a generator which $told is $state") unless $state eq (($kind // '') eq 'y' ? 'running' : 'completed');

    # What it returned to a call for a list is its result from then on.
    return unless ($kind // '') eq 'r' && $want eq 'list';
    my $result = join ',', map { fmt($_) } $generator->result;
    bad("a generator which $told has the result ($result)") unless $result eq $expected;
    return;
}

sub told ($kind, @said) {
    return 'handed over nothing' unless defined $kind;
    return ($kind eq 'y' ? 'yielded' : 'returned') . ' (' . join(',', @said) . ')';
}
PART
        [ qr/\breturned\(/ => <<'PART' ],

# The value of a yield_from, which is what the other generator returned.
# Its record holds the last thing that body said. If that was a yield,
# the body then ran off its end and returned nothing.
sub returned ($call, @got) {
    my ($kind, @said) = @{ $call->{sent} // [] };
    @said = () unless ($kind // '') eq 'r';

    my $want = $call->{want};
    my $expected = $want eq 'list' ? join(',', @said) : @said ? $said[-1] : 'undef';
    my $had = join ',', map { fmt($_) } @got;
    bad("a yield_from in $want context gave ($had) for a generator which returned (" . join(',', @said) . ')')
        unless $had eq $expected;
    return;
}
PART
        [ qr/\bstepped\(/ => <<'PART' ],

# What a step left behind: whether there is more, and the items of the
# yield or the result of the return. A step does not always run the body.
# It hands over items which a loop left behind without calling anything,
# and gives the result of a generator which had already ended. So there
# is something to compare only when the body said something.
sub stepped ($call, $generator, $more) {
    my ($kind, @said) = @{ $call->{sent} // [] };
    return unless defined $kind;

    my $told = told($kind, @said);
    bad('a step said there was ' . ($more ? 'more' : 'no more') . " of a generator which $told")
        unless ($more ? 'y' : 'r') eq $kind;

    my $had = join ',', map { fmt($_) } $more ? $generator->items : $generator->result;
    bad('a step left (' . $had . ") as the " . ($more ? 'items' : 'result') . " of a generator which $told")
        unless $had eq join ',', @said;
    return;
}
PART
        [ qr/\b(?:watching|expecting|item|ended)\(/ => <<'PART' ],

# The queue of a loop over a generator which nothing else uses.
sub watching ($generator) {
    my $key = builtin::refaddr($generator);
    return { key => $key, queue => ($QUEUE{$key} = []) };
}

# The queue of a loop over any other source, whose items are known.
sub expecting (@items) { return { queue => [ map { fmt($_) } @items ] } }

# One item of a loop. PADDED is true for a variable which is left
# undefined when the items run out in the middle of a row. They run out
# when the queue is empty, or at any item if PADDED is 'stop': then the
# source has a stop value, which ends a row wherever it comes.
sub item ($stream, $got, $padded = 0) {
    $stream->{off} = 1 if defined $stream->{key} && $LOOSE{ $stream->{key} };
    return if $stream->{off};

    my $queue = $stream->{queue};
    return if $padded && !@$queue && !defined $got;

    # An undefined value here may be a real item or the end of the row,
    # and nothing says which, so the queue is of no more use.
    if ($padded eq 'stop' && !defined $got) {
        $stream->{off} = 1;
        return;
    }

    my ($had, $next) = (fmt($got), @$queue ? shift @$queue : 'nothing more');
    return if $had eq $next;

    # One complaint is enough: every later item is out of step.
    bad("a loop was given $had when its source had $next for it");
    $stream->{off} = 1;
    return;
}

# A loop which ran to its end has been given everything, and a source
# which keeps its own state has completed. RESULT is what the last call
# of a source written by hand returned, which is its result when a loop
# or a step made that call.
sub ended ($stream, $source = undef, $result = undef) {
    bad('a loop ran to its end and left its source ' . state_of($source)) if defined $source && state_of($source) ne 'completed';
    ck_same('the result of a source a loop ran to the end of', [ $source->result ], [$result]) if defined $result;

    return if $stream->{off} || defined $stream->{key} && $LOOSE{ $stream->{key} };
    bad('a loop ran to its end without being given (' . join(',', @{ $stream->{queue} }) . ')') if @{ $stream->{queue} };
    return;
}
PART
        [ qr/\b(?:later|wait_in_helper)\(/ => <<'PART' ],

# A task which another task resolves a turn from now.
sub later ($value) {
    my ($task, $resolver) = XPerl::Task->deferred;
    push @HELPERS, (async sub () { cede; $resolver->resolve($value); return })->();
    return $task;
}
PART
        [ qr/\blater_fail\(/ => <<'PART' ],

sub later_fail ($text) {
    my ($task, $resolver) = XPerl::Task->deferred;
    push @HELPERS, (async sub () { cede; $resolver->reject($text); return })->();
    return $task;
}
PART
        [ qr/\bsoon\(/ => <<'PART' ],

# A task with a body, which finishes after one turn of the timer.
sub soon ($value) { return (async sub () { await XPerl::Task->delay(0); return $value })->() }
PART
        [ qr/\bsoon_fail\(/ => <<'PART' ],

sub soon_fail ($text) { return (async sub () { await XPerl::Task->delay(0); die $text })->() }
PART
        [ qr/\bwait_in_helper\(/ => <<'PART' ],

# An ordinary sub which waits on behalf of whichever task called it.
sub wait_in_helper ($value) { return await later($value) }
PART
    );
}

1;
