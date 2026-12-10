use strict;
use warnings;

use Test::More;
use Scalar::Util qw(weaken);
use generator;
use builtin 'iter';
no warnings 'experimental::builtin';

use XGraph;

# A path with a spare vertex at the end: a -> b -> c, d.
sub path_graph {
    my $graph = XGraph->new;
    $graph->add_vertex($_) for qw(a b c d);
    $graph->add_edge_by_names('a', 'b');
    $graph->add_edge_by_names('b', 'c');
    return $graph;
}

sub vertex_names {
    my ($graph) = @_;
    return gen {
        my $next = $graph->vertex_iterator;
        while (defined(my $id = $next->())) {
            yield $graph->vertex_name_by_id($id);
        }
    };
}

sub items {
    my ($generator) = @_;
    return [map { $_ } iter($generator)];
}

sub invalidated {
    my ($error) = @_;
    return ref($error)
        && $error->has_diagnostic('XGraph::ITERATOR_INVALIDATED');
}

subtest 'a generator yields the vertices' => sub {
    my $graph = path_graph();
    is_deeply(items(vertex_names($graph)), [qw(a b c d)], 'all of them');

    my ($left, $right) = map { vertex_names($graph) } 1 .. 2;
    is_deeply([map { ($left->(), $right->()) } 1 .. 2], [qw(a a b b)],
              'two generators keep separate positions');

    $graph->delete_vertex_by_id(2);
    is_deeply(items(vertex_names($graph)), [qw(a c d)],
              'a deleted vertex is skipped');

    my $empty = vertex_names(XGraph->new);
    is_deeply([$empty->()], [], 'an empty graph yields nothing');
    ok($empty->completed, 'and completes');

    $graph->freeze;
    is_deeply(items(vertex_names($graph)), [qw(a c d)], 'a frozen graph');
};

subtest 'iter() over the vertex iterator itself' => sub {
    my $graph = path_graph();
    my @seen;
    for my $id (iter($graph->vertex_iterator, undef)) {
        push @seen, $id;
        last if $id == 3;
    }
    is_deeply(\@seen, [1, 2, 3], 'stops early');

    is_deeply([map { $_ } iter($graph->vertex_iterator, undef)], [1 .. 4],
              'to the end');
};

# The cursor is made by the first call, so only a change after that call
# is a change during the iteration.
subtest 'changing the graph while a generator is suspended' => sub {
    my $graph = path_graph();
    my $names = vertex_names($graph);
    $graph->add_vertex('e');
    is($names->(), 'a', 'a change before the first call does no harm');

    $graph->set_vertex_metadata(2, { colour => 'red' });
    is($names->(), 'b', 'nor does a metadata change');

    $graph->add_vertex('f');
    ok(!eval { $names->(); 1 }, 'a structural change throws');
    ok(invalidated($@), 'with the expected condition');
    ok($names->failed, 'and fails the generator');
    is_deeply(items(vertex_names($graph)), ['a' .. 'f'],
              'a new generator sees the new graph');
};

subtest 'recovering inside the generator' => sub {
    my $graph = path_graph();
    my $restarts = 0;
    my $names = gen {
        my %seen;
        {
            my $next = $graph->vertex_iterator;
            my $finished = eval {
                while (defined(my $id = $next->())) {
                    yield $graph->vertex_name_by_id($id) unless $seen{$id}++;
                }
                1;
            };
            last if $finished;

            my $error = $@;
            die $error unless invalidated($error);
            $restarts++;
            redo;
        }
    };

    is($names->(), 'a', 'starts');
    $graph->add_vertex('e');
    is_deeply(items($names), ['b' .. 'e'], 'continues with a new cursor');
    is($restarts, 1, 'after one restart');
};

subtest 'generators and fold_vertices' => sub {
    my $graph = path_graph();
    my $names = vertex_names($graph);
    my $pairs = $graph->fold_vertices('', sub {
        my ($vertex, $text) = @_;
        return $text . $vertex->name . $names->();
    });
    is($pairs, 'aabbccdd', 'a callback can resume a generator');

    my $totals = gen {
        for my $start (1, 2) {
            yield $graph->fold_vertices($start, sub { $_[1] + $_[0]->id });
        }
    };
    is_deeply(items($totals), [11, 12], 'a generator can run folds');
};

subtest 'a generator as the source of a graph' => sub {
    my $names = gen { yield $_ for qw(x y z) };
    my $graph = XGraph->new;
    $graph->add_vertex($_) for iter($names);
    is_deeply(items(vertex_names($graph)), [qw(x y z)], 'adds its vertices');
};

subtest 'lifetime of the graph' => sub {
    my $graph = path_graph();
    weaken(my $weak = $graph);
    my $names = vertex_names($graph);
    is($names->(), 'a', 'starts');

    undef $graph;
    is($names->(), 'b', 'the suspended generator keeps the graph');

    undef $names;
    ok(!defined $weak, 'abandoning the generator frees it');

    $graph = path_graph();
    weaken($weak = $graph);
    $names = vertex_names($graph);
    $names->();
    $graph->add_vertex('e');
    eval { $names->() };
    ok(invalidated($@), 'a generator fails');

    undef $_ for $@, $graph, $names;
    ok(!defined $weak, 'and does not keep the graph');
};

done_testing;
