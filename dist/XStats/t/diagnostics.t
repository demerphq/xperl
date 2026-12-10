use strict;
use warnings;

use POSIX qw(nextafter HUGE_VAL);
use Test::More;
use XStats::Full;
use XStats::Functions qw(covariance mean);
use XStats::Sparse;

# Run the code, and check that it throws the condition with these parameters
# from the line of this file where the code was written.
sub throws_condition {
    my ( $code, $condition, $params, $name ) = @_;
    my $line = ( caller 0 )[2];

    subtest "$condition: $name" => sub {
        ok( !eval { $code->(); 1 }, 'throws' );

        my $error = $@;
        isa_ok( $error, 'XPerl::Exception' ) or return;

        my $diagnostic = $error->find_diagnostic("XStats::$condition");
        ok( $diagnostic, 'has the condition' ) or return diag("$error");

        my %got = map { $_->{name} => $_->{value} } @{ $diagnostic->params };
        is_deeply( \%got, $params, 'has the parameters' );

        is( $diagnostic->location->{file}, __FILE__, 'is reported in this file' );
        is( $diagnostic->location->{line}, $line, 'and on the calling line' );
    };
}

my $full   = XStats::Full->new( [ 1, 2, 3 ] );
my $single = XStats::Full->new( [1] );
my $sparse = XStats::Sparse->new->add( [ 1, 2, 3 ] );

# Methods written in Perl, in XS, and as functions all check their arguments.
for my $method (
    qw(count sum sum_of_squares min max mean variance standard_deviation
    range min_index max_index values sorted_values population_variance
    population_standard_deviation)
  )
{
    throws_condition( sub { $full->$method(1) },
        'INVALID_ARITY', { argument => $method }, $method );
}

throws_condition( sub { $full->mean_stddev('population') },
    'INVALID_OPTION_LIST', { argument => 'mean_stddev' }, 'odd' );
throws_condition( sub { my @r = $full->mean_stddev( other => 1 ) },
    'UNKNOWN_OPTION', { argument => 'mean_stddev' }, 'other' );
throws_condition( sub { my $r = $full->mean_stddev },
    'LIST_CONTEXT_REQUIRED', { argument => 'mean_stddev' }, 'scalar' );

# Observations.
for my $class (qw(XStats::Full XStats::Sparse)) {
    my $object = $class eq 'XStats::Full' ? $class->new( [] ) : $class->new;

    throws_condition( sub { $object->add(1) },
        'INVALID_NUMERIC_ARRAY', { argument => 'values' }, "$class, no array" );
    throws_condition( sub { $object->add( [ 1, 'two' ] ) },
        'INVALID_OBSERVATION', { index => 1 }, "$class, text" );
    throws_condition( sub { $object->add( [ 1, 2, 9**9**9 ] ) },
        'INVALID_OBSERVATION', { index => 2 }, "$class, infinity" );
    is( $object->count, 0, "$class is unchanged" );
}

throws_condition( sub { XStats::Full->new( [undef] ) },
    'INVALID_OBSERVATION', { index => 0 }, 'new' );
throws_condition( sub { mean( [undef] ) },
    'INVALID_OBSERVATION', { index => 0 }, 'function' );

{

    package XStatsTiedArray;
    use Tie::Array;
    our @ISA = 'Tie::StdArray';
}
tie my @tied, 'XStatsTiedArray';
throws_condition( sub { XStats::Full->new( \@tied ) },
    'INVALID_NUMERIC_ARRAY', { argument => 'values' }, 'tied array' );

# Too few observations, or not the right kind of object.
for my $statistic (qw(variance standard_deviation)) {
    throws_condition( sub { $single->$statistic },
        'INSUFFICIENT_OBSERVATIONS', 
        { operation => $statistic, actual => 1, required => 2 }, $statistic );
}

throws_condition( sub { my @r = $single->mean_stddev },
    'INSUFFICIENT_OBSERVATIONS', 
        { operation => 'mean_stddev', actual => 1, required => 2 }, 'sample' );
throws_condition( sub { my @r = XStats::Full->new( [] )->mean_stddev( population => 1 ) },
    'INSUFFICIENT_OBSERVATIONS', 
        { operation => 'mean_stddev', actual => 0, required => 1 }, 'population' );
throws_condition( sub { $single->correlation( [1] ) },
    'INSUFFICIENT_OBSERVATIONS', 
        { operation => 'correlation', actual => 1, required => 2 }, 'paired' );
throws_condition( sub { covariance( [ 1, 2 ], [ 1, 2, 3 ] ) },
    'PAIRED_LENGTH_MISMATCH', 
        { operation => 'covariance', expected => 2, actual => 3 }, 'covariance' );

throws_condition( sub { XStats::Full::_paired( $sparse, [ 1, 2, 3 ], 'covariance' ) },
    'STORED_DATA_REQUIRED', { argument => 'covariance' }, 'paired' );
throws_condition( sub { XStats::Full::_quantile( $sparse, 0.5 ) },
    'STORED_DATA_REQUIRED', { argument => 'quantile' }, 'median' );
throws_condition( sub { XStats::Full::_values( $sparse, 1 ) },
    'STORED_DATA_REQUIRED', { argument => 'sorted_values' }, 'copy' );
throws_condition( sub { $sparse->merge($full) },
    'INCREMENTAL_DATA_REQUIRED', { argument => 'merge' }, 'stored' );
throws_condition( sub { XStats::Full::_stat( {}, 'count' ) },
    'NOT_AN_OBJECT', { argument => 'invocant' }, 'hash' );

# The private operations refuse a name they do not know.
throws_condition( sub { $full->_stat('other') },
    'UNKNOWN_OPERATION', { operation => 'other' }, '_stat' );
throws_condition( sub { $full->_paired( [ 1, 2, 3 ], 'other' ) },
    'UNKNOWN_OPERATION', { operation => 'other' }, '_paired' );

# Objects that cannot be changed or cannot be trusted.
Internals::SvREADONLY( $$_, 1 ) for $full, $sparse;
throws_condition( sub { $full->add( [4] ) },
    'READ_ONLY_OBJECT', { operation => 'add' }, 'add' );
throws_condition( sub { $full->clear },
    'READ_ONLY_OBJECT', { operation => 'clear' }, 'clear' );
throws_condition( sub { $sparse->merge($sparse) },
    'READ_ONLY_OBJECT', { operation => 'merge' }, 'merge' );
Internals::SvREADONLY( $$_, 0 ) for $full, $sparse;

my $bad = bless \( my $bytes = 'bad' ), 'XStats::Full';
throws_condition( sub { $bad->count },
    'INVALID_OBJECT', { part => 'storage' }, 'short' );

my $long = bless \( my $storage = $$full . 'x' ), 'XStats::Full';
throws_condition( sub { $long->count },
    'INVALID_OBJECT', { part => 'extent' }, 'long' );

my $cut = bless \( my $partial = substr $$sparse, 0, -1 ), 'XStats::Sparse';
throws_condition( sub { $cut->count },
    'INVALID_OBJECT', { part => 'incremental storage' }, 'cut' );

# The whole family can be caught by its class.
eval { XStats::Full->new( [undef] ) };
my $observation = $@->find_diagnostic('XStats::INVALID_OBSERVATION');
isa_ok( $observation, 'XStats::Diagnostic::InvalidArgument' );
isa_ok( $observation, 'XPerl::Diagnostic::Error::Numeric::Domain' );

eval { Internals::SvREADONLY( $$full, 1 ); $full->clear };
isa_ok( $@->find_diagnostic('XStats::READ_ONLY_OBJECT'),
    'XPerl::Diagnostic::Error::Mutation::ReadOnly' );

done_testing;
