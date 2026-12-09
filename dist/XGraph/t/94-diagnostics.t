use strict;
use warnings;

use Test::More;
use XGraph;
use XGraph::IO::DOT;

# Run the code, and check that it throws the condition with these parameters
# from the line of the caller's own code.
sub throws_condition {
    my ($code, $condition, $params, $name) = @_;

    subtest "$condition: $name" => sub {
        ok(!eval { $code->(); 1 }, 'throws');

        my $error = $@;
        isa_ok($error, 'XPerl::Exception') or return;

        my $diagnostic = $error->find_diagnostic("XGraph::$condition");
        ok($diagnostic, 'has the condition') or return diag("$error");

        my %got = map { $_->{name} => $_->{value} } @{ $diagnostic->params };
        is_deeply(\%got, $params, 'has the parameters');

        is($diagnostic->location->{file}, __FILE__,
           'is reported in the calling file');
    };
}

# Arguments that do not have the right form.
my $graph = XGraph->new;
my $first = $graph->add_vertex('first');
my $second = $graph->add_vertex('second');

throws_condition(sub { XGraph->new('acyclic') },
    'ODD_PAIR_COUNT', { argument => 'options' }, 'new');
throws_condition(sub { XGraph->new([] => 1) },
    'UNEXPECTED_REFERENCE', { argument => 'option name' }, 'new');
throws_condition(sub { XGraph->new(colour => 1) },
    'UNKNOWN_OPTION', { operation => 'new', option => 'colour' }, 'new');
throws_condition(sub { XGraph->from_edges(colour => 1) },
    'UNKNOWN_OPTION', { operation => 'from_edges', option => 'colour' },
    'from_edges');
throws_condition(sub { XGraph->from_edges(vertex_mode => 'other') },
    'INVALID_VERTEX_MODE', { mode => 'other' }, 'from_edges');
throws_condition(sub { XGraph->from_edges(edges => [1]) },
    'ODD_PAIR_COUNT', { argument => 'edge pairs' }, 'from_edges');
throws_condition(sub { XGraph->from_edges(labeled_edges => []) },
    'EXPECTED_HASH', { argument => 'labeled_edges' }, 'from_edges');
throws_condition(sub { XGraph->from_edges(paths => [['a'], 'b']) },
    'MIXED_PATH_FORMS', {}, 'from_edges');
throws_condition(sub { XGraph->from_edges(edges => [undef, 'a']) },
    'UNDEFINED_VALUE', { argument => 'vertex name' }, 'from_edges');

throws_condition(sub { $graph->add_vertex('a', 'b') },
    'TOO_MANY_ARGUMENTS', { operation => 'add_vertex' }, 'add_vertex');
throws_condition(sub { $graph->add_vertex({}) },
    'UNEXPECTED_REFERENCE', { argument => 'name' }, 'add_vertex');
throws_condition(sub { $graph->add_edge_by_ids($first, $second, 'a', 'b') },
    'TOO_MANY_ARGUMENTS', { operation => 'add_edge_by_ids' },
    'add_edge_by_ids');
throws_condition(sub { $graph->add_edge_by_ids('x', $second) },
    'INVALID_VERTEX_ID', {}, 'add_edge_by_ids');
throws_condition(sub { $graph->declare_label([]) },
    'INVALID_LABEL', {}, 'declare_label');
throws_condition(sub { $graph->induced_subgraph('x') },
    'EXPECTED_ARRAY', { argument => 'vertex IDs' }, 'induced_subgraph');
throws_condition(sub { $graph->fold_vertices(0, 'x') },
    'EXPECTED_CODE', { argument => 'fold_vertices callback' },
    'fold_vertices');
throws_condition(sub { $graph->_vertex_cursor->next_batch(0) },
    'INVALID_BATCH_SIZE', {}, 'next_batch');
throws_condition(sub { XGraph::vertex_count('x') },
    'NOT_A_GRAPH', {}, 'a method called on a string');
throws_condition(sub { XGraph::Cursor::next({}) },
    'NOT_A_CURSOR', {}, 'a cursor method called on a hash');

# Requests that do not fit the state of the graph.
$graph->add_edge_by_ids($first, $second);

throws_condition(sub { $graph->add_edge_by_ids($first, $second) },
    'EDGE_EXISTS', { from => $first, to => $second }, 'by ID');
throws_condition(sub { $graph->vertex(99) },
    'UNKNOWN_VERTEX', { vertex => 99 }, 'by ID');
throws_condition(sub { $graph->add_edge_by_names('first', 'absent') },
    'UNKNOWN_VERTEX', { vertex => 'absent' }, 'by name');
throws_condition(sub { $graph->add_vertex("first") },
    'DUPLICATE_VERTEX_NAME', { name => 'first' }, 'add_vertex');
throws_condition(sub { $graph->rename_vertex($second, 'first') },
    'DUPLICATE_VERTEX_NAME', { name => 'first' }, 'rename_vertex');

my $acyclic = XGraph->new(acyclic => 1, strict_labels => 1);
my ($from, $to) = map { $acyclic->add_vertex } 1 .. 2;
$acyclic->add_edge_by_ids($from, $to);

throws_condition(sub { $acyclic->add_edge_by_ids($to, $from) },
    'CYCLE_REJECTED', { from => $to, to => $from }, 'add_edge_by_ids');
throws_condition(sub { $acyclic->add_edge_by_ids($from, $to, "caf\x{e9}\x{263a}") },
    'UNKNOWN_LABEL', { label => "caf\x{e9}\x{263a}" }, 'a Unicode label');

my $cursor = $graph->_vertex_cursor;
$graph->add_vertex;
throws_condition(sub { $cursor->next },
    'ITERATOR_INVALIDATED', {}, 'a cursor after a mutation');

$graph->freeze;
throws_condition(sub { $graph->add_vertex }, 'FROZEN', {}, 'add_vertex');

# The graph survives the errors above.
is($graph->vertex_count, 3, 'failed calls leave the graph unchanged');
is($graph->edge_count, 1, 'failed calls leave its edges unchanged');

# Writing a file.
throws_condition(sub { $graph->write_dot(undef) },
    'UNDEFINED_VALUE', { argument => 'DOT path' }, 'write_dot');

{
    my $path = 'no-such-directory/graph.dot';
    ok(!eval { $graph->write_dot($path); 1 }, 'an unwritable file throws');

    my $error = $@;
    ok(ref($error) && $error->has_diagnostic('XGraph::FILE_WRITE_FAILED',
           operation => 'open', path => $path),
       'the error names the operation and the file');
}

# Where errors are reported, and what they belong to.
{
    my $line = __LINE__ + 1;
    eval { $graph->add_vertex };
    is($@->find_diagnostic('XGraph::FROZEN')->location->{line}, $line,
       'an error behind a Perl wrapper is reported at the caller');
    is($@->origin->{line}, $line, 'and so is the throw');

    $line = __LINE__ + 1;
    eval { $graph->vertex_name_by_id(99) };
    is($@->find_diagnostic('XGraph::UNKNOWN_VERTEX')->location->{line}, $line,
       'an error from XS is reported at the caller');

    $line = __LINE__ + 1;
    eval { XGraph->from_edges(paths => [[{}, 'a']]) };
    is($@->find_diagnostic('XGraph::UNEXPECTED_REFERENCE')->location->{line},
       $line, 'an error from a nested closure is reported at the caller');
}

eval { XGraph->new(colour => 1) };
isa_ok($@->find_diagnostic('XGraph::UNKNOWN_OPTION'),
       'XGraph::Diagnostic::InvalidArgument', 'a bad option');
eval { $graph->add_vertex };
isa_ok($@->find_diagnostic('XGraph::FROZEN'),
       'XPerl::Diagnostic::Error::Mutation::ReadOnly', 'a frozen graph');

# A bad argument too long to be a diagnostic parameter is still reported.
eval { XGraph->new('x' x 100_000 => 1) };
ok(ref($@) && $@->has_diagnostic('XGraph::UNKNOWN_OPTION'),
   'an enormous option name does not hide the error');

done_testing;
