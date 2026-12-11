package Fuzz::Build;

# Helpers for the grammar of a plugin: the statement nodes a model is made
# of, the contexts and scopes a grammar keeps while it builds one, and the
# rendering of nodes as indented lines of source.
#
# A plugin need not use any of this. What the framework requires of a
# model is in the POD of Fuzz.pm, and these are one way to meet it.

use xperl;
use Exporter 'import';

our @EXPORT_OK = qw(
    raw blk held
    context inner visible declare fresh end_block block
    lines any_node flatten
);

# ---- nodes ----

# One or more whole statements, as text.
sub raw ($text) { return { k => 'raw', t => $text } }

# A head, a list of nodes in braces and a tail. MORE can give "mid" and
# "b2" for a second braced list, as in if and else, and "last" for a line
# which always ends the first list.
sub blk ($head, $body, $tail = '', %more) { return { k => 'blk', h => $head, b => $body, t => $tail, %more } }

# A block whose statements must stay inside it, because what they do is
# only right in its scope. The list is kept one level down, where the
# reducer still shortens it but does not see it as something to put in
# the place of the node.
sub held ($head, $body, $tail = '') { return { k => 'held', h => $head, hold => { b => $body }, t => $tail } }

# ---- contexts ----

# What a grammar knows at one point in a body: the model and the source of
# choices, how deeply nested the point is, how many more statements the
# body may have, and the scopes which enclose it. FIELDS holds whatever
# else the plugin keeps there. Its "statement" is the sub which block()
# calls for each statement, and its "budget" the number of statements the
# whole body may have.
sub context ($model, $rand, %fields) {
    my $budget = delete $fields{budget} // 10;
    return {
        m      => $model,
        r      => $rand,
        depth  => 0,
        budget => \$budget,
        scopes => [ {} ],
        %fields,
    };
}

# The context of a nested block. What is declared there goes out of scope
# at its end, and CHANGE replaces fields for the block and all inside it.
sub inner ($cx, %change) {
    return { %$cx, depth => $cx->{depth} + 1, scopes => [ @{ $cx->{scopes} }, {} ], %change };
}

# Everything of one sort which has been declared in an enclosing scope,
# outermost first.
sub visible ($cx, $sort) { return map { @{ $_->{$sort} // [] } } @{ $cx->{scopes} } }

sub declare ($cx, $sort, $item) { push @{ $cx->{scopes}[-1]{$sort} }, $item; return $item }

# A number no other call has returned for this model, for the name of a
# variable or anything else which has to be unique. The counter is kept in
# the model so that it carries over between the bodies of one program.
sub fresh ($cx) { return ++$cx->{m}{next} }

# Says that nothing after the statement being generated can run, as after
# a return, so that block() stops there.
sub end_block ($cx) { $cx->{scopes}[-1]{ended} = 1; return }

# Up to WANT statements, for as long as the body has budget left and the
# block has not been ended. A statement sub returns one node or several.
sub block ($cx, $want) {
    my @nodes;
    while ($want-- > 0 && ${ $cx->{budget} } > 0) {
        --${ $cx->{budget} };
        push @nodes, $cx->{statement}->($cx);
        last if $cx->{scopes}[-1]{ended};
    }
    return \@nodes;
}

# ---- rendering ----

# The lines of a list of nodes, indented to DEPTH. RENDER says how to
# write what this module does not know: its "text" sub is given the text
# of every raw node and of the head and tail of every block, and returns
# what to write for it, and "kinds" maps each other kind of node to a sub
# which is given the node, the depth and RENDER and returns its lines.
sub lines ($nodes, $depth, $render = {}) {
    my $pad = '    ' x $depth;
    my $text = $render->{text} // sub ($given) { $given };
    my @lines;

    for my $node (@$nodes) {
        my $kind = $node->{k};

        if ($kind eq 'raw') {
            push @lines, map { $pad . $_ } split /\n/, $text->($node->{t});
        }
        elsif ($kind eq 'blk') {
            push @lines, $pad . (length $node->{h} ? $text->($node->{h}) . ' {' : '{');
            push @lines, lines($node->{b}, $depth + 1, $render);
            if ($node->{b2}) {
                push @lines, "$pad}", "$pad$node->{mid} {";
                push @lines, lines($node->{b2}, $depth + 1, $render);
            }
            push @lines, "$pad    $node->{last}" if defined $node->{last};
            push @lines, "$pad}" . $text->($node->{t});
        }
        elsif ($kind eq 'held') {
            push @lines, $pad . (length $node->{h} ? $text->($node->{h}) . ' {' : '{');
            push @lines, lines($node->{hold}{b}, $depth + 1, $render);
            push @lines, "$pad}" . $text->($node->{t});
        }
        else {
            my $writer = $render->{kinds}{$kind} // die "no way to render a '$kind' node\n";
            push @lines, $writer->($node, $depth, $render);
        }
    }
    return @lines;
}

# ---- walking ----

# The lists of statements inside a node, whatever its kind: the ones it
# has directly, and the ones it holds one level down, as held() does. A
# list of statements is an array of hashes which each have a kind.
sub child_lists ($node) {
    my @inside = map { $node->{$_} } sort keys %$node;
    push @inside, map { my $holder = $_; map { $holder->{$_} } sort keys %$holder }
                  grep { ref $_ eq 'HASH' && !defined $_->{k} } @inside;

    return grep { ref $_ eq 'ARRAY' && @$_ && !grep { ref $_ ne 'HASH' || !defined $_->{k} } @$_ } @inside;
}

# Every node of a list and of the lists inside it.
sub flatten ($nodes) { return map { ($_, map { flatten($_) } child_lists($_)) } @$nodes }

# True if any node of a list, at any depth, satisfies the test.
sub any_node ($nodes, $test) {
    $test->($_) and return 1 for flatten($nodes);
    return 0;
}

1;
