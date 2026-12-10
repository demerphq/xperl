use strict;
use warnings;

use Config;
use Math::BigInt;
use Math::BigRat;
use POSIX qw(frexp ldexp nextafter HUGE_VAL);
use Test::More;
use XStats::Full;
use XStats::Sparse;

my $precision = $Config{nvmantbits} + 1;
my $largest   = nextafter( HUGE_VAL(), 0 );
my $smallest  = nextafter( 0, 1 );

my @methods = qw(variance standard_deviation
  population_variance population_standard_deviation);

# The exact rational value of an NV.
sub rational {
    my ($x) = @_;
    return Math::BigRat->new(0) unless $x;

    my ( $fraction, $exponent ) = frexp($x);
    my $integer = Math::BigRat->new( sprintf '%.0f', ldexp( $fraction, $precision ) );
    my $power   = Math::BigInt->new(2)->bpow( abs( $exponent - $precision ) );
    $exponent < $precision ? $integer->bdiv($power) : $integer->bmul($power);
    return $integer;
}

# The exact variance, as a rational.
sub exact_variance {
    my ( $values, $population ) = @_;
    my $sum     = Math::BigRat->new(0);
    my $squares = Math::BigRat->new(0);

    for my $value (@$values) {
        my $exact = rational($value);
        $sum->badd($exact);
        $squares->badd( $exact->copy->bmul($exact) );
    }

    my $n = @$values;
    $squares->bmul($n)->bsub( $sum->copy->bmul($sum) );
    $squares->bdiv( $n * ( $population ? $n : $n - 1 ) );
    return $squares;
}

# Is this NV the exact value (or its square root), correctly rounded?  The
# value must lie between the midpoints of the NV and its two neighbours.
sub is_rounded {
    my ( $got, $exact, $root, $name ) = @_;

    for my $limit ( 0, HUGE_VAL() ) {
        my $neighbour = nextafter( $got, $limit );
        next if $neighbour == $got || $neighbour == HUGE_VAL();

        my $midpoint = rational($got)->badd( rational($neighbour) )->bdiv(2);
        $midpoint->bmul( $midpoint->copy ) if $root;

        my $order = $exact->bcmp($midpoint);
        $order = -$order if $neighbour < $got;
        return ok( 0, $name ) if $order > 0;
    }
    return ok( 1, $name );
}

# Check every measure of a data set, whichever way the object was built.
sub check_spread {
    my ( $values, $name ) = @_;

    subtest $name => sub {
        my $full = XStats::Full->new($values);

        for my $method (@methods) {
            my $population = $method =~ /population/;
            my $exact      = exact_variance( $values, $population );
            is_rounded( $full->$method, $exact, scalar( $method =~ /deviation/ ),
                "$method is correctly rounded" );
        }

        is( $full->variance, $full->covariance($values), 'variance is covariance with itself' );

        my %built = (
            reversed => XStats::Full->new( [ reverse @$values ] ),
            batched  => XStats::Full->new( [] ),
            sparse   => XStats::Sparse->new->add($values),
        );
        $built{batched}->add( [$_] ) for @$values;

        for my $cut ( 0 .. @$values ) {
            my $left  = XStats::Sparse->new->add( [ @$values[ 0 .. $cut - 1 ] ] );
            my $right = XStats::Sparse->new->add( [ @$values[ $cut .. $#$values ] ] );
            $built{"merged at $cut"} = $left->merge($right);
        }

        for my $kind ( sort keys %built ) {
            is_deeply( [ map { $built{$kind}->$_ } @methods ],
                [ map { $full->$_ } @methods ], "$kind agrees exactly" );
        }
    };
}

check_spread( [ 1, 2 ],                                'two values' );
check_spread( [ 2, 2, 2 ],                             'constant values' );
check_spread( [ 0, 0, -0.0 ],                          'zeros' );
check_spread( [ 0.1, 0.2, 0.3, 0.7 ],                  'decimal fractions' );
check_spread( [ 1e16, 1e16 + 2, 1e16 + 4 ],            'a large offset' );
check_spread( [ 1e16, 1, -1e16, -1, 1e-20 ],           'mixed magnitudes' );
check_spread( [ 1, nextafter( 1, 2 ) ],                'adjacent values' );
check_spread( [ $smallest, -2 * $smallest, 0 ],        'subnormal values' );
check_spread( [ sqrt($largest), sqrt($largest) / 2 ], "squares near the limit" );

# A fixed sequence, so that a failure can be repeated.
my $state = 12345;

sub next_random {
    $state = ( $state * 1103515245 + 12345 ) % 2**31;
    return $state / 2**31;
}

for my $round ( 1 .. 6 ) {
    my $range  = 8 * $round;
    my @values = map { ldexp( next_random() - 0.5, int( $range * ( next_random() - 0.5 ) ) ) }
      1 .. 3 + $round;
    check_spread( \@values, "random values, round $round" );
}

subtest 'the ends of the range' => sub {
    my $wide = XStats::Full->new( [ $largest, -$largest ] );

    is( $wide->population_standard_deviation, $largest, 'a deviation that just fits' );
    for my $method (qw(variance standard_deviation population_variance)) {
        for my $query ( 1, 2 ) {
            ok( !eval { $wide->$method; 1 }, "$method overflows on query $query" );
            ok( $@->has_diagnostic( 'XStats::RESULT_OVERFLOW', statistic => $method ),
                'and says so' );
        }
    }

    my $tiny = XStats::Full->new( [ 1e-200, -1e-200 ] );
    is( $tiny->population_standard_deviation, 1e-200, 'a deviation whose square underflows' );
};

subtest 'results are remembered until the data changes' => sub {
    for my $class (qw(XStats::Full XStats::Sparse)) {
        my $object = $class eq 'XStats::Full' ? $class->new( [] ) : $class->new;

        $object->add( [ 1, 3 ] );
        is( $object->$_, $object->$_, "$class $_ is stable" ) for @methods;
        is( $object->population_variance, 1, "$class first answer" );

        my $copy = bless \( my $storage = $$object ), $class;
        $copy->add( [ 8, 8 ] );
        is( $copy->population_variance,   9.5, "$class changed copy" );
        is( $object->population_variance, 1,   "$class original" );

        $object->clear->add( [ 1, 5 ] );
        is( $object->population_variance, 4, "$class after clear" );
    }

    my $left = XStats::Sparse->new->add( [ 1, 3 ] );
    is( $left->population_variance, 1, 'before a merge' );
    $left->merge( XStats::Sparse->new->add( [ 8, 8 ] ) );
    is( $left->population_variance, 9.5, 'after a merge' );
};

# Larger data sets calculate every measure at once.
subtest 'every measure of a larger data set' => sub {
    my @values = map { next_random() } 1 .. 300;
    my %exact  = map { $_ => exact_variance( \@values, $_ ) } 0, 1;

    for my $first (@methods) {
        my $object = XStats::Full->new( \@values );
        $object->$first;

        for my $method (@methods) {
            my $exact = $exact{ $method =~ /population/ ? 1 : 0 };
            is_rounded( $object->$method, $exact, scalar( $method =~ /deviation/ ),
                "$method after $first" );
        }
    }

    my $wide = XStats::Full->new( [ ( $largest, -$largest ) x 150 ] );
    is( $wide->population_standard_deviation, $largest, 'one measure fits' );
    ok( !eval { $wide->variance; 1 }, 'another does not' );
    ok( $@->has_diagnostic( 'XStats::RESULT_OVERFLOW', statistic => 'variance' ),
        'and says so' );
};

subtest 'read-only objects' => sub {
    my $object = XStats::Full->new( [ 1, 3 ] );
    Internals::SvREADONLY( $$object, 1 );
    my $before = $$object;

    is( $object->population_variance, 1, 'can be queried' );
    is( $$object, $before, 'and are not changed' );
};

subtest 'summary and tuples' => sub {
    my $object  = XStats::Full->new( [ 0.1, 0.2, 0.7 ] );
    my $summary = $object->summary;
    is( $summary->{$_}, $object->$_, "summary $_" ) for @methods;

    is( ( $object->mean_stddev )[1], $object->standard_deviation, 'sample tuple' );
    is(
        ( $object->mean_stddev( population => 1 ) )[1],
        $object->population_standard_deviation,
        'population tuple'
    );

    my $single = XStats::Full->new( [7] );
    is( $single->population_variance,           0, 'variance of one value' );
    is( $single->population_standard_deviation, 0, 'deviation of one value' );
};

done_testing;
