package XStats;

use strict;
use warnings;
use XPerl::Diagnostic::Catalog;

our $VERSION = '0.01';

{

    package XStats::Diagnostic::InvalidArgument;
    our @ISA = ('XPerl::Diagnostic::Error::Numeric::Domain');
}

my %argument_rules = (
    TOO_MANY_VALUES =>
      [ 'TooManyValues', 'XStats: %{argument} exceeds the supported array extent' ],
    INVALID_NUMERIC_VALUE =>
      [ 'NumericValue', 'XStats: %{argument} must be a plain number' ],
    INVALID_NUMERIC_ARRAY =>
      [ 'NumericArray', 'XStats: %{argument} must be a plain array of finite numbers' ],
    INVALID_BIN_EDGES => [
        'BinEdges',
        'XStats: %{argument} must contain at least two strictly increasing edges'
    ],
    INVALID_BIN_COUNT => [
        'BinCount',
        'XStats: %{argument} must be a positive U32 integer with room for its edges'
    ],
    INVALID_BIN_RANGE =>
      [ 'BinRange', 'XStats: %{argument} must contain two ordered finite endpoints' ],
    INVALID_BIN_CLOSURE =>
      [ 'BinClosure', 'XStats: %{argument} must be left or right' ],
    COLLAPSED_BIN_EDGES => [
        'CollapsedBinEdges', 'XStats: %{argument} produces indistinguishable bin edges'
    ],
    CONFLICTING_BIN_OPTIONS => [
        'ConflictingBinOptions',
        'XStats: %{argument} cannot combine edges with bins or range'
    ],
    STORED_DATA_REQUIRED =>
      [ 'StoredData', 'XStats: %{argument} requires stored observations' ],
    INVALID_PROBABILITY => [
        'Probability',
        'XStats: %{argument} must be a plain finite number between zero and one'
    ],
    INVALID_RANK =>
      [ 'Rank', 'XStats: %{argument} must be an integer from one through count' ],
    INVALID_QUANTILE_METHOD =>
      [ 'QuantileMethod', 'XStats: %{argument} must be linear or empirical' ],
    INVALID_TRIM_FRACTIONS =>
      [ 'TrimFractions', 'XStats: %{argument} must sum to less than one' ],
    INVALID_OPTION_LIST =>
      [ 'OptionList', 'XStats: %{argument} requires key/value options' ],
    UNKNOWN_OPTION => [ 'UnknownOption', 'XStats: unknown option for %{argument}' ],
    INVALID_SMOOTHING_WEIGHTS => [
        'SmoothingWeights',
        'XStats: %{argument} must be positive weights matching the observations'
    ],
    INVALID_ADJUSTMENT => [ 'Adjustment', 'XStats: %{argument} must be zero or one' ],
    INVALID_FILTER     => [ 'Filter', 'XStats: %{argument} must be a code reference' ],
    INVALID_MINIMUM_COUNT =>
      [ 'MinimumCount', 'XStats: %{argument} must be a positive U32 integer' ],
    INVALID_BOOTSTRAP_STATISTIC =>
      [ 'BootstrapStatistic', 'XStats: bootstrap %{argument} must be mean or median' ],
    INVALID_RESAMPLE_COUNT =>
      [ 'ResampleCount', 'XStats: %{argument} must be a positive U32 integer' ],
    INVALID_SEED => [ 'Seed', 'XStats: %{argument} must be an unsigned U32 integer' ],
    INVALID_INTERVAL_METHOD =>
      [ 'IntervalMethod', 'XStats: %{argument} must be percentile or basic' ],
    INVALID_CONFIDENCE =>
      [ 'Confidence', 'XStats: %{argument} must be strictly between zero and one' ],
    INVALID_MATH_DOMAIN =>
      [ 'MathDomain', 'XStats: value outside the domain of %{argument}' ],
    INVALID_ARITY =>
      [ 'Arity', 'XStats: incorrect number of arguments for %{argument}' ],
    LIST_CONTEXT_REQUIRED =>
      [ 'ListContext', 'XStats: %{argument} must be called in list context' ],
    NOT_AN_OBJECT =>
      [ 'NotAnObject', 'XStats: the %{argument} must be an XStats object' ],
    INCREMENTAL_DATA_REQUIRED =>
      [ 'IncrementalData', 'XStats: %{argument} requires XStats::Sparse objects' ],
);

my $diagnostics = XPerl::Diagnostic::Catalog->define(
    namespace  => 'XStats',
    conditions => {
        (
            map {
                $_ => {
                    class => 'XStats::Diagnostic::InvalidArgument::'
                      . $argument_rules{$_}[0],
                    parent    => 'XStats::Diagnostic::InvalidArgument',
                    severity  => 'FATAL_ERROR',
                    params    => [ { name => 'argument', type => 'text' } ],
                    templates => { en => $argument_rules{$_}[1] },
                }
            } keys %argument_rules
        ),
        (
            map {
                my ( $code, $class, $message, $parent ) = @$_;
                $code => {
                    class     => "XStats::Diagnostic::$class",
                    parent    => $parent,
                    severity  => 'FATAL_ERROR',
                    params    => [ { name => 'operation', type => 'text' } ],
                    templates => { en => $message },
                }
            } (
                [
                    'NONZERO_OBSERVATIONS_REQUIRED',
                    'NonzeroObservations',
                    'XStats: %{operation} requires nonzero observations',
                    'XPerl::Diagnostic::Error::Numeric::Domain'
                ],
                [
                    'NONNEGATIVE_OBSERVATIONS_REQUIRED',
                    'NonnegativeObservations',
                    'XStats: %{operation} requires nonnegative observations',
                    'XPerl::Diagnostic::Error::Numeric::Domain'
                ],
                [
                    'UNDEFINED_STATISTIC',
                    'UndefinedStatistic',
                    'XStats: %{operation} is undefined for these observations',
                    'XPerl::Diagnostic::Error::Numeric::Domain'
                ],
                [
                    'UNSUPPORTED_MATH',
                    'UnsupportedMath',
                    'XStats: %{operation} requires native NV error-function support',
                    'XPerl::Diagnostic::Error::Numeric'
                ],
                [
                    'UNSUPPORTED_NUMERIC_FORMAT',
                    'UnsupportedNumericFormat',
                    'XStats: %{operation} does not support this NV format',
                    'XPerl::Diagnostic::Error::Numeric'
                ],
                [
                    'TOO_MANY_OBSERVATIONS',
                    'TooManyObservations',
                    'XStats: too many observations for %{operation}',
                    'XPerl::Diagnostic::Error::Numeric::Domain'
                ],
                [
                    'READ_ONLY_OBJECT',
                    'ReadOnlyObject',
                    'XStats: cannot %{operation} on a read-only object',
                    'XPerl::Diagnostic::Error::Mutation::ReadOnly'
                ],
                [
                    'UNKNOWN_OPERATION',
                    'UnknownOperation',
                    'XStats: unknown operation %{operation}',
                    'XPerl::Diagnostic::Error::Internal'
                ],
                [
                    'NUMERICAL_RESOLUTION',
                    'NumericalResolution',
                    'XStats: %{operation} cannot be resolved at NV precision',
                    'XPerl::Diagnostic::Error::Numeric'
                ],
            )
        ),
        INPUT_OUT_OF_RANGE => {
            class     => 'XStats::Diagnostic::InputOutOfRange',
            parent    => 'XPerl::Diagnostic::Error::Numeric',
            severity  => 'FATAL_ERROR',
            params    => [ { name => 'argument', type => 'text' } ],
            templates =>
              { en => 'XStats: numeric input for %{argument} is out of range' },
        },
        RESULT_OVERFLOW => {
            class     => 'XStats::Diagnostic::ResultOverflow',
            parent    => 'XPerl::Diagnostic::Error::Numeric',
            severity  => 'FATAL_ERROR',
            params    => [ { name => 'statistic', type => 'text' } ],
            templates => { en => 'XStats: numerical overflow in %{statistic}' },
        },
        INSUFFICIENT_OBSERVATIONS => {
            class    => 'XStats::Diagnostic::InsufficientObservations',
            parent   => 'XPerl::Diagnostic::Error::Numeric::Domain',
            severity => 'FATAL_ERROR',
            params   => [
                { name => 'operation', type => 'text' },
                { name => 'actual',    type => 'uv' },
                { name => 'required',  type => 'uv' },
            ],
            templates => {
                en =>
'XStats: %{operation} requires observations (need %{required}, got %{actual})'
            },
        },
        INVALID_OBSERVATION => {
            class     => 'XStats::Diagnostic::InvalidArgument::Observation',
            parent    => 'XStats::Diagnostic::InvalidArgument',
            severity  => 'FATAL_ERROR',
            params    => [ { name => 'index', type => 'uv' } ],
            templates =>
              { en => 'XStats: observation %{index} must be a plain finite number' },
        },
        INVALID_OBJECT => {
            class     => 'XStats::Diagnostic::InvalidObject',
            parent    => 'XPerl::Diagnostic::Error',
            severity  => 'FATAL_ERROR',
            params    => [ { name => 'part', type => 'text' } ],
            templates => { en => 'XStats: the object has an invalid %{part}' },
        },
        PAIRED_LENGTH_MISMATCH => {
            class    => 'XStats::Diagnostic::InvalidArgument::PairedLength',
            parent   => 'XStats::Diagnostic::InvalidArgument',
            severity => 'FATAL_ERROR',
            params   => [
                { name => 'operation', type => 'text' },
                { name => 'expected',  type => 'uv' },
                { name => 'actual',    type => 'uv' },
            ],
            templates => {
                en =>
'XStats: %{operation} needs %{expected} paired values, got %{actual}'
            },
        },
        NUMERICAL_INVARIANT => {
            class     => 'XStats::Diagnostic::NumericalInvariant',
            parent    => 'XPerl::Diagnostic::Error::Internal::Numeric',
            severity  => 'FATAL_ERROR',
            params    => [ { name => 'operation', type => 'text' } ],
            templates =>
              { en => 'XStats: invalid arithmetic state during %{operation}' },
        },
    },
);

# Frames in these files belong to XStats, so an error is reported at the first
# frame outside them.
my %own_file = ( __FILE__, 1 );

sub _register_file { $own_file{ $_[0] } = 1 }

# Build the exception without throwing it.  The C code calls this and throws
# the result itself.
sub _exception {
    my ( $condition, $values ) = @_;

    my ( $file, $line );
    my $depth = 0;
    while ( my @frame = caller $depth ) {
        ( $file, $line ) = @frame[ 1, 2 ];
        last unless $own_file{$file};
        ++$depth;
    }

    my $exception = XPerl::Exception->_new;
    $exception->append(
        $diagnostics->_capture( $condition, $values, $file, $line, $depth ) );
    $exception->_record_throw( { reason => 'throw', file => $file, line => $line } );
    return $exception;
}

require XSLoader;
XSLoader::load( __PACKAGE__, $VERSION );

1;

__END__

=head1 NAME

XStats - XS statistics library

=head1 SYNOPSIS

    use XStats::Full;
    use XStats::Sparse;

    my $full = XStats::Full->new([1, 2, 3]);
    my $sparse = XStats::Sparse->new->add([1, 2, 3]);

=head1 DESCRIPTION

XStats::Full retains finite numeric observations in a packed native array
inside a blessed scalar's PV. Numeric strings are accepted. Undef, references,
sparse slots, magical values, tied arrays, NaN and infinities are rejected.
Integers are converted to Perl's NV type and may lose precision. A requested
result outside the finite NV range raises an exception. An overflowing sum
does not prevent a finite mean or median, or later additions that cancel it.

Numeric SVs use their stored numeric value, including dualvars.  String
observations and probabilities follow Perl's numeric string rules and convert directly in the
numerical backend without setting an NV cache on the input scalar.
Overflow and nonzero strings that round to zero raise
C<XStats::INPUT_OUT_OF_RANGE>, with an C<argument> parameter.
Representable subnormal inputs are accepted.

C<XStats::Sparse> retains bounded incremental summaries instead of the
observations. Both classes use Perl's configured NV type.
C<XStats> loads the shared XS extension and diagnostic catalog.
Construct statistics objects with C<XStats::Full> or C<XStats::Sparse>.

C<harmonic_mean> accepts nonzero signed values and sums scaled, rounded
NV reciprocals exactly before one final rational division.  Reciprocal
underflow or a zero sum at NV precision raises C<NUMERICAL_RESOLUTION>.
Mixed-sign inputs also raise this condition when the reciprocal sum is
indistinguishable from zero within a conservative division-error bound.
The bound is count times one NV ulp at one after scaling the quotients to
magnitudes at most one.  This can reject ill-conditioned signed inputs
whose exact denominator is nonzero.
C<geometric_mean> accepts nonnegative values and returns zero when any value
is zero, after checking the entire domain.  It separates exact binary
exponents from rounded native logarithms and exponentials.
Both require stored observations.  Reciprocal divisions and libm calls use native
NV arithmetic and the active rounding mode; they are not promises of a
correctly rounded mathematical mean.  Constants are returned exactly.
Unresolvable results raise a structured condition instead of being clamped.

C<skewness> and C<excess_kurtosis> default to adjusted sample estimators;
C<adjusted =E<gt> 0> selects the unadjusted moment estimators.
C<kurtosis> is an alias for excess kurtosis, so a normal distribution has
population excess zero.  Adjusted skewness requires three observations and
adjusted kurtosis requires four; unadjusted queries require two.
Constant data has undefined shape and raises C<UNDEFINED_STATISTIC>.
These queries use centred, scaled NV products and exact sums of the rounded
products.  They are approximations, particularly for shape close to zero,
and reject detected arithmetic range loss with C<NUMERICAL_RESOLUTION>.

C<linear_regression(\@responses)> returns slope, intercept, count,
correlation, C<r_squared>, C<residual_rms>, and an C<unavailable> map.
Residual RMS divides the residual sum of squares by count, not count minus
two.  Its exact paired numerator is evaluated before rounding the fitted
coefficients, so exact fits have zero residual RMS.  A constant response has
a valid constant fit but undefined correlation and R squared, with
C<constant_response> reasons in C<unavailable>.

C<linear_trend> treats the stored observations as responses and uses
predictors 1 through count.  It returns the same fit structure.

C<filter_outlier(\&predicate, min_count =E<gt> 4)> considers at most one
observation: the one furthest from the exact arithmetic mean.  Ties use the
first insertion position.  The predicate receives an independent Full
snapshot, the candidate value and its zero-based insertion index.  A true
return removes that observation from the result copy.  A false return keeps
all observations.  Fewer than C<min_count> observations skip the predicate.
The minimum must be a positive U32 integer.

The result is C<{ values =E<gt> [...], removed_index =E<gt> ..., removed_value
=E<gt> ... }>.  Both removal fields are undef when nothing is removed.
The method does not modify the source object.  Callback mutations of the
snapshot or source do not affect the result copy or candidate selection.
Callback exceptions propagate unchanged.

C<exponential_smoothing(alpha =E<gt> $alpha)> returns a new array in
insertion order.  Alpha is the current-observation weight, between zero and
one inclusive: S[0] = x[0] and S[t] = (1-alpha)*S[t-1] + alpha*x[t].
Alpha zero repeats the first value; alpha one copies the input.

With C<weights =E<gt> \@weights>, require one positive finite weight per
observation.  Start W[0] = w[0] and use
p = alpha*w[t] / ((1-alpha)*W[t-1] + alpha*w[t]), then
S[t] = (1-p)*S[t-1] + p*x[t] and W[t] = (1-p)*W[t-1] + p*w[t].
These weights are smoothing metadata and do not change ordinary statistics.
Each recurrence is evaluated from the exact dyadic NV inputs before rounding
its result once, including the updated weight.  No intermediate NV products
or rounded p value are needed.  Equal weights reproduce ordinary smoothing.
Empty inputs return an empty array.

=head1 METHODS

C<new(\@values)> copies observations. C<add(\@values)> atomically appends
a batch and returns the receiving object. Allocation grows geometrically.
C<count>, C<sum> and C<sum_of_squares> return zero for an empty dataset. C<min>, C<max>, C<mean>, C<variance>, and
C<standard_deviation> require observations. Sample variance and standard
deviation require at least two observations and use denominator n-1.
C<population_variance> and C<population_standard_deviation> use denominator n.

C<values> returns an array reference containing a copy of the converted
observations in insertion order. C<sorted_values> returns a sorted copy.
Neither method changes the object. C<clear> empties an object and returns it
for reuse, retaining its allocated capacity.

C<range> returns max minus min and raises a result-overflow exception if
that difference cannot be represented.  Range uses exact subtraction and
final nearest-even rounding, including under directed hardware modes.
C<min_index> and C<max_index> return
zero-based observation positions, selecting the first occurrence of a tie.
These three methods require at least one observation. Incremental positions
follow batch insertion order and treat a merge as appending the source's
observations.

C<summary> returns an independent hash containing C<count>, C<sum>,
C<sum_of_squares>, C<min>, C<max>, C<min_index>, C<max_index>, C<range>,
C<mean>, C<variance>, C<standard_deviation>, C<population_variance>,
C<population_standard_deviation>, C<q1>, C<median>, C<q3> and C<unavailable>.
Quartiles use linear interpolation.  One sorted copy serves all three.
Unavailable fields are undef, with reasons in the C<unavailable> hash:
C<empty>, C<insufficient_observations>, C<overflow> or C<requires_stored_data>.
Count and both sums are zero for empty data.  Incremental quartiles always
use C<requires_stored_data>, including for empty accumulators.
Overflow in one result leaves other results available.  Invalid arithmetic
state raises an exception instead of becoming an unavailable result.
Summary queries support read-only objects and do not alter native storage.

C<histogram(bins =E<gt> $count)> generates equal-width bins spanning the
observations' minimum and maximum.  The default count is 10.  An explicit
C<range =E<gt> [$lower, $upper]> sets the endpoints and permits empty data.
C<histogram(edges =E<gt> \@edges)> accepts at least two finite, strictly
increasing edges after NV conversion.  Explicit edges cannot be combined
with C<bins> or C<range>.  Histogram input arrays follow the same plain,
finite numeric rules as observations.

C<closed =E<gt> 'left'> is the default: bins are left-closed/right-open,
except the last upper endpoint is included.  C<closed =E<gt> 'right'> uses
left-open/right-closed bins, except the first lower endpoint is included.
Interior boundaries belong to exactly one bin.  Values outside the range
are counted separately.

The returned hash contains copied C<edges>, integer C<counts>, C<underflow>,
C<overflow>, total observation C<count> and C<closed>.  Generated bins also
include C<requested_bins>.  Counts plus underflow and overflow equal count.
An equal range produces one point bin with edges C<[$value, $value]> and
retains the requested bin count.  Only observations equal to that point
belong to its bin.

Generated interior edge j is the exact affine value
((bins-j)*lower + j*upper)/bins, rounded once to nearest-even NV.  Endpoints
are copied exactly.  If rounding collapses adjacent edges, the request raises
C<XStats::COLLAPSED_BIN_EDGES>.  Counts must be positive U32 integers whose
edge and count buffers fit the platform's array extent.  Callers must choose
bin counts that fit available memory.  Histograms require stored observations.

C<mean_stddev> returns (mean, sample standard deviation) in list context.
C<mean_stddev(population =E<gt> 1)> requests population standard deviation.
Scalar and void context are errors.

C<order_statistic($rank)> returns the observation at a one-based sorted rank,
from 1 through C<count>. C<quantile($p)> uses linear interpolation at
zero-based position (n-1)*p (the type 7 convention), with p between zero and
one. The affine combination is evaluated exactly and rounded once to
nearest-even NV. C<quantile($p, method =E<gt> 'empirical')> selects rank
max(1, ceil(n*p)). C<median> uses the linear quantile at 0.5.
C<interquartile_range> is quantile 0.75 minus quantile 0.25, with one sort
and an exact checked difference of the rounded NV quartiles.  These operations
preserve insertion order.

Probabilities mean the exact converted NV value, without an epsilon at rank
boundaries. For example, binary64 0.1 is slightly greater than 1/10, so its
empirical quantile of ten observations selects rank 2. Use
C<order_statistic> when an exact rank is wanted.

C<trimmed_mean(lower =E<gt> $fraction, upper =E<gt> $fraction)> defaults both
fractions to zero. Fractions must be nonnegative with an exact sum less than
one. Remove floor(n*lower) and floor(n*upper) observations from the respective
ends. The retained observations are summed exactly, then divided and rounded
once to nearest-even. This method requires at least one observation.

C<mode> returns C<{values =E<gt> [...], frequency =E<gt> N}>. It reports every
mode in increasing numeric order. Empty input returns an empty array and
frequency zero. All-distinct data returns every value with frequency one.
Mode compares converted NVs directly, including adjacent representable values.

The object representation is private binary storage, not serialization.
Do not modify the referenced scalar. Sums of converted observations are exact
internally. Sum and mean round once to NV, using nearest-even rounding. These
results are independent of observation order and incremental partitioning.
C<sum_of_squares> accumulates exact products of converted observations and
rounds once to nearest-even NV. Tiny squares contribute before rounding,
even when each product would underflow. Square overflow is reported only
when that result is requested. Stored objects cache the result on demand.
Incremental objects retain a separate bounded exact square accumulator.
The exact accumulator supports binary64, x87 extended and binary128 NV formats.
Other NV formats raise C<XStats::UNSUPPORTED_NUMERIC_FORMAT>.

Variance and standard deviation are calculated from the exact sums of the
observations and of their squares, and rounded once to nearest-even NV.  They
do not depend on the order of the observations or on how incremental objects
were divided and merged.  C<variance> equals the C<covariance> of the
observations with themselves.  A representable standard deviation is returned
even when its square would overflow or underflow.  Each result is remembered
until the observations change.  For stored observations the first query takes
time proportional to their number.

=head1 ERRORS

Failures throw an C<XPerl::Exception> holding a diagnostic with one of the
codes below.  Check for the code or the class instead of the message text:

    if (!eval { $stats->add(\@values); 1 }) {
        my $error = $@;
        die $error
          unless ref($error)
          && $error->has_diagnostic('XStats::INVALID_OBSERVATION');
        ...
    }

The location is the call in your own code, outside XStats.

=head2 Rejected arguments

These inherit from C<XStats::Diagnostic::InvalidArgument>.  Except where
noted, each has an C<argument> parameter naming the argument or method.

=over 4

=item Arrays and numbers

C<INVALID_OBSERVATION> has an C<index> parameter, the zero-based position of
the bad observation.  C<PAIRED_LENGTH_MISMATCH> has C<operation>, C<expected>
and C<actual>.  The others are C<INVALID_NUMERIC_ARRAY>,
C<INVALID_NUMERIC_VALUE> and C<TOO_MANY_VALUES>.

=item Calls

C<INVALID_ARITY>, C<INVALID_OPTION_LIST>, C<UNKNOWN_OPTION> and
C<LIST_CONTEXT_REQUIRED>.

=item Objects

C<NOT_AN_OBJECT>, C<STORED_DATA_REQUIRED> and C<INCREMENTAL_DATA_REQUIRED>.

=item Values

C<COLLAPSED_BIN_EDGES>, C<CONFLICTING_BIN_OPTIONS>, C<INVALID_ADJUSTMENT>,
C<INVALID_BIN_CLOSURE>, C<INVALID_BIN_COUNT>, C<INVALID_BIN_EDGES>,
C<INVALID_BIN_RANGE>, C<INVALID_BOOTSTRAP_STATISTIC>, C<INVALID_CONFIDENCE>,
C<INVALID_FILTER>, C<INVALID_INTERVAL_METHOD>, C<INVALID_MATH_DOMAIN>,
C<INVALID_MINIMUM_COUNT>, C<INVALID_PROBABILITY>, C<INVALID_QUANTILE_METHOD>,
C<INVALID_RANK>, C<INVALID_RESAMPLE_COUNT>, C<INVALID_SEED>,
C<INVALID_SMOOTHING_WEIGHTS> and C<INVALID_TRIM_FRACTIONS>.

=back

=head2 Unsuitable data

Except where noted, each has an C<operation> parameter.

=over 4

=item C<INSUFFICIENT_OBSERVATIONS>

Also has the C<actual> and C<required> counts.

=item C<INPUT_OUT_OF_RANGE>

A number does not fit the NV type.  Its parameter is C<argument>.

=item C<RESULT_OVERFLOW>

The result does not fit the NV type.  Its parameter is C<statistic>.

=item C<NUMERICAL_RESOLUTION>

The result cannot be resolved at NV precision.

=item C<UNDEFINED_STATISTIC>, C<NONZERO_OBSERVATIONS_REQUIRED>, C<NONNEGATIVE_OBSERVATIONS_REQUIRED>

The statistic does not exist for these observations.

=item C<TOO_MANY_OBSERVATIONS>

The object would hold more observations than a U32 can count.

=item C<READ_ONLY_OBJECT>

=item C<INVALID_OBJECT>

The object's private storage has been damaged.  Its parameter is C<part>.

=item C<UNSUPPORTED_MATH>, C<UNSUPPORTED_NUMERIC_FORMAT>

This build of perl cannot calculate the result.

=back

C<NUMERICAL_INVARIANT> and C<UNKNOWN_OPERATION> report bugs in XStats.

=head1 LICENSE

This library is free software; you may redistribute it and/or modify it
under the same terms as Perl itself.

=cut

=head1 RESAMPLING

C<resample(seed =E<gt> $seed)> returns an array reference with the same number
of observations, drawn uniformly with replacement.

C<bootstrap_distribution(statistic =E<gt> 'mean', resamples =E<gt> 10000,
seed =E<gt> 1)> returns an array reference of bootstrap statistics. The other
supported statistic is C<median>. Working storage is reused inside the C loop.
Seeds are unsigned 32-bit integers. Repeat counts are positive U32 integers.
Callers must choose counts that fit available memory and execution time.

The current generator is xoshiro128**, initialized with four SplitMix32-style
mixed words. Rejection sampling avoids modulo bias in case selection. Each
call owns its RNG state, with seed 1 by default. Calls with identical inputs,
options, and seed reproduce draws within this implementation. This is not a
cryptographic RNG. Algorithm changes in future versions may change streams.
The application's RNG state is unaffected.

C<bootstrap_interval> accepts those options plus C<confidence> (default
0.95) and C<method> (C<percentile>, the default, or C<basic>).  It returns
C<estimate>, C<lower>, C<upper>, C<standard_error>, C<confidence>, C<method>,
C<statistic>, C<resamples> and C<seed> in a hash reference.

For confidence c, percentile bounds use type 7 quantiles at (1-c)/2 and
(1+c)/2.  Positions use the exact converted NV confidence without rounding
away the division by two.  Basic bounds are 2*estimate minus the upper and
lower NV quantiles respectively.  Reflection uses checked exact arithmetic,
so an overflowing intermediate 2*estimate does not lose a finite answer.
Bootstrap generation, sorting and bounds calculation use packed NV buffers
without an intermediate array of Perl scalars.  Medians use native selection
with a sort fallback for adversarial partitions.

C<interval_from_distribution(estimate =E<gt> $estimate, confidence =E<gt>
0.95, method =E<gt> 'percentile')> treats the receiver's stored values as a
supplied bootstrap distribution.  It preserves their insertion order and
returns the same result schema, with undef C<seed> and C<statistic>.
The functional form accepts the distribution array reference first.
The estimate must be finite, confidence strictly between zero and one, and
both interval methods require at least two bootstrap statistics.
Standard error is their sample standard deviation.

Ordinary case resampling assumes independent, representative observations.
Correlated data may require block resampling, which is not implemented.
Statistics::CaseResampling uses reflected/basic bounds, a different empirical
rank convention and different tail probabilities.  XStats uses conventional
two-sided confidence tails and its documented type 7 interpolation.

=head1 OTHER STATISTICS

C<median_absolute_deviation> returns raw, unscaled MAD around the median.
Each deviation is rounded from its exact difference.  A deviation outside
finite NV range raises C<NUMERICAL_RESOLUTION>, even if the median of all
deviations would be finite.  The method does not materialize infinite
intermediate values.

C<covariance(\@y)> returns sample covariance. C<correlation(\@y)> returns
Pearson correlation. C<linear_regression(\@y)> returns a hash with C<slope>,
C<intercept>, and C<count> for y = intercept + slope*x. These require equal
lengths and at least two observations. Correlation requires both inputs to
vary. Regression requires varying x values.  Undefined constant-input
correlation and constant-predictor regression raise C<UNDEFINED_STATISTIC>. Incremental objects do not
support these operations or resampling and order statistics.

Paired operations form raw products and centred numerators exactly from the
converted NV observations. Covariance, correlation and both regression
coefficients round once using nearest-even, including subnormal results and
signed underflow to zero. Regression computes the intercept independently
of the rounded slope. Intermediate products can exceed NV range. Only an
unrepresentable requested result raises a result-overflow exception.

The temporary arithmetic uses Perl-owned scratch storage and does not enlarge
the object.

=cut
