package XGraph::Diagnostics;

use 5.036003;
use strict;
use warnings;
use XPerl::Diagnostic::Catalog;

our $VERSION = '0.01';

# Longer caller-supplied text is cut, so that reporting a bad argument never
# fails on the size of that argument.
use constant MAX_TEXT => 1000;

# The common parent of every rejected call, option or container.
{
    package XGraph::Diagnostic::InvalidArgument;
    our @ISA = ('XPerl::Diagnostic::Error::Call::Binding');
}

my $INVALID  = 'XGraph::Diagnostic::InvalidArgument';
my $ERROR    = 'XPerl::Diagnostic::Error';
my $INTERNAL = "${ERROR}::Internal";

# Each entry holds the class suffix, the parent class, the English template
# and the typed parameters.
my %conditions = (

    # Rejected arguments.
    NOT_A_GRAPH => [
        'InvalidArgument::NotAGraph', $INVALID,
        'XGraph: not an XGraph object',
    ],
    NOT_A_CURSOR => [
        'InvalidArgument::NotACursor', $INVALID,
        'XGraph: not an XGraph cursor',
    ],
    EXPECTED_ARRAY => [
        'InvalidArgument::ExpectedArray', $INVALID,
        'XGraph: %{argument} must be an array reference',
        argument => 'text',
    ],
    EXPECTED_HASH => [
        'InvalidArgument::ExpectedHash', $INVALID,
        'XGraph: %{argument} must be a hash reference',
        argument => 'text',
    ],
    EXPECTED_CODE => [
        'InvalidArgument::ExpectedCode', $INVALID,
        'XGraph: %{argument} must be a code reference',
        argument => 'text',
    ],
    UNEXPECTED_REFERENCE => [
        'InvalidArgument::UnexpectedReference', $INVALID,
        'XGraph: %{argument} must not be a reference',
        argument => 'text',
    ],
    UNDEFINED_VALUE => [
        'InvalidArgument::UndefinedValue', $INVALID,
        'XGraph: %{argument} must be defined',
        argument => 'text',
    ],
    ODD_PAIR_COUNT => [
        'InvalidArgument::OddPairCount', $INVALID,
        'XGraph: %{argument} must hold an even number of values',
        argument => 'text',
    ],
    UNKNOWN_OPTION => [
        'InvalidArgument::UnknownOption', $INVALID,
        q{XGraph: unknown option '%{option}' for %{operation}},
        operation => 'text',
        option    => 'text',
    ],
    TOO_MANY_ARGUMENTS => [
        'InvalidArgument::TooManyArguments', $INVALID,
        'XGraph: too many arguments for %{operation}',
        operation => 'text',
    ],
    INVALID_VERTEX_MODE => [
        'InvalidArgument::VertexMode', $INVALID,
        q{XGraph: vertex_mode must be name or id, not '%{mode}'},
        mode => 'text',
    ],
    MIXED_PATH_FORMS => [
        'InvalidArgument::MixedPathForms', $INVALID,
        'XGraph: paths must not mix vertices and nested paths',
    ],
    INVALID_BATCH_SIZE => [
        'InvalidArgument::BatchSize', $INVALID,
        'XGraph: the batch size must be positive',
    ],
    INVALID_VERTEX_ID => [
        'InvalidArgument::VertexID', $INVALID,
        'XGraph: a vertex ID must be a positive integer within the supported range',
    ],
    INVALID_LABEL => [
        'InvalidArgument::Label', $INVALID,
        'XGraph: an edge label must not be a reference',
    ],

    # Requests that do not fit the state of the graph.
    UNKNOWN_VERTEX => [
        'UnknownVertex', $ERROR,
        q{XGraph: no live vertex '%{vertex}'},
        vertex => 'text',
    ],
    DUPLICATE_VERTEX_NAME => [
        'DuplicateVertexName', $ERROR,
        q{XGraph: vertex name '%{name}' is already in use},
        name => 'text',
    ],
    DUPLICATE_VERTEX_ID => [
        'DuplicateVertexID', $ERROR,
        'XGraph: vertex ID %{vertex} is already in use',
        vertex => 'uv',
    ],
    UNKNOWN_LABEL => [
        'UnknownLabel', $ERROR,
        q{XGraph: edge label '%{label}' has not been declared},
        label => 'text',
    ],
    EDGE_EXISTS => [
        'EdgeExists', $ERROR,
        'XGraph: the edge from vertex %{from} to vertex %{to} already exists',
        from => 'uv',
        to   => 'uv',
    ],
    CYCLE_REJECTED => [
        'CycleRejected', $ERROR,
        'XGraph: an edge from vertex %{from} to vertex %{to} would create a cycle',
        from => 'uv',
        to   => 'uv',
    ],
    FROZEN => [
        'Frozen', "${ERROR}::Mutation::ReadOnly",
        'XGraph: the graph is frozen',
    ],
    ITERATOR_INVALIDATED => [
        'IteratorInvalidated', "${ERROR}::Iterator",
        'XGraph: the graph changed while it was being iterated',
    ],
    THREAD_CLONE_REQUIRES_FROZEN => [
        'ThreadCloneRequiresFrozen', $ERROR,
        'XGraph: only a frozen graph can be used in another thread',
    ],

    # Limits and failures outside the graph.
    VERTEX_ID_EXHAUSTED => [
        'VertexIDExhausted', $ERROR,
        'XGraph: no vertex IDs are left',
    ],
    LABEL_LIMIT => [
        'LabelLimit', $ERROR,
        'XGraph: a graph cannot hold more than %{limit} edge labels',
        limit => 'uv',
    ],
    ALLOCATION_FAILED => [
        'AllocationFailed', "${ERROR}::Memory::Size",
        'XGraph: the %{object} is too large',
        object => 'text',
    ],
    FILE_WRITE_FAILED => [
        'FileWriteFailed', "${ERROR}::IO::Filesystem",
        q{XGraph: cannot %{operation} '%{path}': %{error}},
        operation => 'text',
        path      => 'text',
        errno     => 'iv',
        error     => 'text',
    ],

    # Broken invariants, which are bugs in XGraph itself.
    INTERNAL_STATE => [
        'InternalState', $INTERNAL,
        'XGraph: internal error: %{state}',
        state => 'text',
    ],
);

my ( %definitions, %is_text );
for my $condition ( keys %conditions ) {
    my ( $class, $parent, $template, @parameters ) = @{ $conditions{$condition} };

    my @params;
    while (@parameters) {
        my ( $name, $type ) = splice @parameters, 0, 2;
        push @params, { name => $name, type => $type };
        $is_text{$condition}{$name} = 1 if $type eq 'text';
    }

    $definitions{$condition} = {
        class     => "XGraph::Diagnostic::$class",
        parent    => $parent,
        severity  => 'FATAL_ERROR',
        params    => \@params,
        templates => { en => $template },
    };
}

my $catalog = XPerl::Diagnostic::Catalog->define(
    namespace  => 'XGraph',
    conditions => \%definitions,
);

# Frames in these files belong to XGraph, so an error is reported at the first
# frame outside them.
my %own_file = ( __FILE__, 1 );

sub register_file { $own_file{ $_[0] } = 1 }

# Build the exception without throwing it.  The C code calls this and throws
# the result itself.
sub exception {
    my ( $condition, %values ) = @_;

    for my $name ( keys %{ $is_text{$condition} // {} } ) {
        my $text = $values{$name} // '';
        $values{$name} = substr "$text", 0, MAX_TEXT;
    }

    my ( $file, $line );
    my $depth = 0;
    while ( my @frame = caller $depth ) {
        ( $file, $line ) = @frame[ 1, 2 ];
        last unless $own_file{$file};
        ++$depth;
    }

    my $exception = XPerl::Exception->_new;
    $exception->append(
        $catalog->_capture( $condition, \%values, $file, $line, $depth ) );
    $exception->_record_throw( { reason => 'throw', file => $file, line => $line } );
    return $exception;
}

sub throw { die exception(@_) }

1;

__END__

=head1 NAME

XGraph::Diagnostics - the diagnostic catalog for XGraph

=head1 DESCRIPTION

This is an implementation module of L<XGraph>.  It defines XGraph's error
conditions and builds the exceptions for them.  Direct use is unsupported, and
the interface may change without notice.  The conditions themselves are
documented under L<XGraph/ERRORS>.

=cut
