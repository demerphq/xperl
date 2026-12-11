package Fuzz::Rand;

# The choices behind a generated program. Two sources of choices share one
# interface: a seeded pseudo-random sequence for campaigns, and a replayed
# path through the tree of choices for the bounded exhaustive mode.
#
# Perl's own rand() is not used. Its sequence belongs to the interpreter
# running the tool, and a seed has to name the same program whichever
# build of the tool regenerates it.

use xperl;

use constant MASK => 0xFFFFFFFF;

sub new ($class, $seed) {
    my $self = bless { state => 0, path => undef }, $class;

    # Neighbouring seeds must not give neighbouring sequences, so the seed
    # is stirred before use. Each product stays below 2**53.
    my $x = ($seed ^ 0x9E3779B9) & MASK;
    for (1 .. 4) {
        $x ^= $x >> 15;
        $x = (($x & 0xFFFF) * 0x2C1B + ((($x >> 16) * 0x2C1B & 0xFFFF) << 16)) & MASK;
        $x ^= $x >> 13;
        $x = ($x + 0x7F4A7C15) & MASK;
    }
    $self->{state} = $x || 0x1234567;    # xorshift never leaves zero

    return $self;
}

# An enumerator replays PATH, a list of earlier answers, and answers zero
# to every question after it. It records how many answers each question
# allowed, so that next_path() can find the following path.
sub enumerator ($class, $path = []) {
    return bless { path => [@$path], asked => [], at => 0 }, $class;
}

sub enumerating ($self) { return defined $self->{path} }

# An integer from 0 to $n - 1.
sub int ($self, $n) {
    return 0 if $n <= 1;

    if ($self->{path}) {
        my $at = $self->{at}++;
        my $answer = $self->{path}[$at] // 0;
        $answer = $n - 1 if $answer >= $n;
        $self->{path}[$at] = $answer;
        $self->{asked}[$at] = $n;
        return $answer;
    }

    my $x = $self->{state};
    $x ^= ($x << 13) & MASK;
    $x ^= $x >> 17;
    $x ^= ($x << 5) & MASK;
    $self->{state} = $x;

    # The low bits of an xorshift are its weakest.
    return ($x >> 7) % $n;
}

# True PERCENT times in a hundred. An enumerator takes both branches of
# every question which can go either way.
sub chance ($self, $percent) {
    return 0 if $percent <= 0;
    return 1 if $percent >= 100;
    return $self->int(2) if $self->{path};
    return $self->int(100) < $percent;
}

sub pick ($self, @list) { return $list[ $self->int(scalar @list) ] }

sub range ($self, $low, $high) { return $low + $self->int($high - $low + 1) }

# One of the values in a list of [WEIGHT, VALUE] pairs. Entries of no
# weight are never chosen. An enumerator ignores the sizes of the weights.
sub weighted ($self, @pairs) {
    @pairs = grep { $_->[0] > 0 } @pairs;
    return $pairs[ $self->int(scalar @pairs) ][1] if $self->{path};

    my $total = 0;
    $total += $_->[0] for @pairs;
    my $roll = $self->int($total);
    for my $pair (@pairs) {
        return $pair->[1] if ($roll -= $pair->[0]) < 0;
    }
    return $pairs[-1][1];
}

# A number to seed another sequence with. A plugin which wants one part of
# a program to stay the same while another part changes gives each part a
# sequence of its own.
sub sub_seed ($self) { return $self->int(0x7FFFFFFF) }

# A sequence of its own for one part of a program. An enumerator has only
# the one tree of choices, so it stands in for its own parts.
sub split ($self) {
    return $self if $self->{path};
    return ref($self)->new($self->sub_seed);
}

# The path after the one just replayed, in the order of an odometer, or
# nothing once every path has been visited.
sub next_path ($self) {
    my @path  = @{ $self->{path} }[ 0 .. $self->{at} - 1 ];
    my @asked = @{ $self->{asked} };

    while (@path) {
        if ($path[-1] + 1 < $asked[$#path]) {
            $path[-1]++;
            return \@path;
        }
        pop @path;
    }
    return;
}

1;
