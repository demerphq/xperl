use strict;
use warnings;

use Config;
use Test::More;

plan skip_all => 'Perl was built without ithreads'
    unless $Config{useithreads};

require threads;
require threads::shared;
use XGraph;

{
    package My::Graph;
    our @ISA = ('XGraph');
}

# A small graph with names, labels and metadata.
sub build {
    my ($class) = @_;
    my $graph = ($class || 'XGraph')->new;
    my ($x, $y, $z) = map { $graph->add_vertex($_) } qw(x y z);

    $graph->add_edge_by_names('x', 'y', 'near');
    $graph->add_edge_by_names('y', 'z');
    $graph->set_vertex_metadata($x, { color => 'red' });
    return $graph;
}

# Everything we can easily see about a graph, as plain data.
sub describe {
    my ($graph) = @_;
    return {
        class    => ref $graph,
        frozen   => $graph->is_frozen,
        vertices => $graph->vertex_ids,
        names    => [ map { $graph->vertex_name_by_id($_) } @{ $graph->vertex_ids } ],
        edges    => $graph->edges,
        labels   => $graph->labels,
        path     => $graph->path(1, 3),
        metadata => $graph->vertex_metadata(1),
    };
}

# Run code in a thread and return its single result.
sub in_thread {
    my ($code, @args) = @_;
    my $thread = threads->create({ context => 'scalar' }, $code, @args);
    return scalar $thread->join;
}

# Does this code throw this condition?  Safe to use in a thread.
sub throws {
    my ($condition, $code) = @_;
    return 0 if eval { $code->(); 1 };
    return $@->has_diagnostic("XGraph::$condition") ? 1 : 0;
}

my $requires_frozen = 'THREAD_CLONE_REQUIRES_FROZEN';

subtest 'a frozen graph can be used in a thread' => sub {
    my $graph = build()->freeze;

    is_deeply(in_thread(sub { describe($graph) }),
        describe($graph), 'through a closure');
    is_deeply(in_thread(sub { describe($_[0]) }, $graph),
        describe($graph), 'as an argument');

    my $subclass = build('My::Graph')->freeze;
    is_deeply(in_thread(sub { describe($subclass) }),
        describe($subclass), 'in a subclass');

    is_deeply(
        in_thread(sub { in_thread(sub { describe($graph) }) }),
        describe($graph), 'in a thread made by a thread'
    );
};

subtest 'a frozen graph stays frozen in a thread' => sub {
    my $graph = build()->freeze;

    ok(in_thread(sub { throws(FROZEN => sub { $graph->add_vertex }) }),
        'no new vertices');
    ok(in_thread(sub { throws(FROZEN => sub { $graph->delete_vertex_by_id(1) }) }),
        'no deleted vertices');

    my $count = in_thread(sub {
        my $copy = $graph->mutable_copy;
        $copy->add_vertex for 1 .. 100;
        return $copy->vertex_count . ' ' . $graph->vertex_count;
    });
    is($count, '103 3', 'a mutable copy can change');
    is($graph->vertex_count, 3, 'and the original does not');
};

subtest 'each thread has its own metadata' => sub {
    my $graph = build()->freeze;

    is(in_thread(sub { $graph->vertex_metadata(1)->{color} = 'blue' }),
        'blue', 'changed in the thread');
    is($graph->vertex_metadata(1)->{color}, 'red', 'and not outside it');

    my $cyclic = build();
    $cyclic->set_vertex_metadata(2, { graph => $cyclic });
    $cyclic->freeze;
    is(in_thread(sub { $cyclic->vertex_metadata(2)->{graph}->vertex_count }),
        3, 'metadata which refers to its own graph');

    # Break the cycle.
    delete $cyclic->vertex_metadata(2)->{graph};
};

subtest 'the last user frees the vertices and edges' => sub {
    my $graph    = build()->freeze;
    my $expected = describe($graph);
    my $gone : shared = 0;

    my $thread = threads->create({ context => 'scalar' }, sub {
        {
            lock($gone);
            threads::shared::cond_wait(\$gone) until $gone;
        }
        return describe($graph);
    });

    undef $graph;
    {
        lock($gone);
        $gone = 1;
        threads::shared::cond_signal(\$gone);
    }
    is_deeply(scalar $thread->join, $expected, 'a thread outlives the original');

    my $kept = build()->freeze;
    in_thread(sub { undef $kept; 1 }) for 1 .. 5;
    is_deeply(describe($kept), $expected, 'the original outlives its threads');

    my @threads = map {
        threads->create({ context => 'scalar' }, sub {
            my $same = 0;
            $same += @{ $kept->path(1, 3) } == 3 for 1 .. 200;
            return $same;
        })
    } 1 .. 8;
    is_deeply([ map { scalar $_->join } @threads ], [ (200) x 8 ],
        'several threads read at once');
};

subtest 'a thread can return a frozen graph' => sub {
    my $new = in_thread(sub { build()->freeze });
    is_deeply(describe($new), describe(build()->freeze), 'made in the thread');

    my $graph = build()->freeze;
    my $same  = in_thread(sub { $graph });
    undef $graph;
    is($same->edge_count, 2, 'inherited by the thread');

    my $mutable = in_thread(sub { build() });
    ok(throws($requires_frozen => sub { $mutable->vertex_count }),
        'but not a mutable one');
};

subtest 'a mutable graph cannot be used in a thread' => sub {
    my $graph = build();

    my %calls = (
        is_frozen    => [],
        freeze       => [],
        clone        => [],
        mutable_copy => [],
        vertex_count => [],
        vertex_ids   => [],
        edges        => [],
        labels       => [],
        add_vertex   => [],
        has_edge     => [ 1, 2 ],
        path         => [ 1, 3 ],
        is_acyclic   => [],
        to_dot       => [],
    );
    for my $method (sort keys %calls) {
        ok(in_thread(sub {
            throws($requires_frozen => sub { $graph->$method(@{ $calls{$method} }) });
        }), $method);
    }

    ok(in_thread(sub {
        in_thread(sub { throws($requires_frozen => sub { $graph->edges }) });
    }), 'nor in a thread made by that one');

    $graph->add_vertex;
    is($graph->vertex_count, 4, 'the original still works');
    $graph->freeze;
    is(in_thread(sub { $graph->vertex_count }), 4, 'and can be shared once frozen');
};

subtest 'vertex views follow their graph' => sub {
    my $graph  = build();
    my $vertex = $graph->vertex(1);

    ok(in_thread(sub { throws($requires_frozen => sub { $vertex->name }) }),
        'of a mutable graph');
    $graph->freeze;
    is(in_thread(sub { $vertex->name }), 'x', 'of a frozen graph');
};

subtest 'iterators belong to one thread' => sub {
    my $graph  = build()->freeze;
    my $cursor = $graph->_vertex_cursor;

    is(in_thread(sub { defined $$cursor ? 1 : 0 }), 0, 'a cursor is not copied');
    is_deeply(
        in_thread(sub {
            my $next = $graph->vertex_iterator;
            my @ids;
            while (defined(my $id = $next->())) { push @ids, $id }
            return \@ids;
        }),
        [ 1, 2, 3 ],
        'but a thread can make its own'
    );
    is($cursor->next, 1, 'and the original still works');
};

done_testing;
