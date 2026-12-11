package Fuzz::Reduce;

# Shrinks a failing test program.
#
# The reduction works on the model and not on the text, because a failure
# is often a difference between two variants, and only the model can keep
# their texts in step. It needs to know one thing about a model, which the
# plugin interface lays down: a statement list is a non-empty array of
# hashes which each have a "k" key. A candidate is kept when the variants
# and builds involved in the original failure still fail in the same way.

use xperl;
use Storable ();

sub is_statement_list ($value) {
    return ref $value eq 'ARRAY' && @$value && !grep { ref $_ ne 'HASH' || !defined $_->{k} } @$value;
}

# Every statement list in a model, outermost first. The order is the same
# for a model and for its copy, so a position in this list names the same
# place in both.
sub statement_lists ($model) {
    my (@lists, %seen);
    my $visit;
    $visit = sub ($value) {
        return unless ref $value;
        return if $seen{$value}++;    # a model may refer to one thing twice

        push @lists, $value if is_statement_list($value);
        if    (ref $value eq 'ARRAY') { $visit->($_) for @$value }
        elsif (ref $value eq 'HASH')  { $visit->($value->{$_}) for sort keys %$value }
        return;
    };
    $visit->($model);
    return @lists;
}

sub size ($model) {
    my $count = 0;
    $count += @$_ for statement_lists($model);
    return $count;
}

# Returns the smallest model found for which STILL_FAILS is true. It is
# called with a candidate and must not change it.
sub reduce ($model, $still_fails, %opt) {
    my $log = $opt{log} // sub { };
    my $tries = 0;

    # Applies EDIT to a copy, and adopts the copy if it still fails.
    my $attempt = sub ($edit) {
        my $candidate = Storable::dclone($model);
        $edit->($candidate) or return 0;
        ++$tries;
        return 0 unless $still_fails->($candidate);
        $model = $candidate;
        return 1;
    };

    my $progress = 1;
    while ($progress) {
        $progress = 0;

        # Remove runs of statements, long runs first: most of a generated
        # program has nothing to do with its failure.
        my $index = 0;
        while ($index < (my @lists = statement_lists($model))) {
            my $length = @{ $lists[$index] };
            for (my $run = $length; $run >= 1; $run = int($run / 2)) {
                my $start = 0;
                while ($start < @{ (statement_lists($model))[$index] // [] }) {
                    my $removed = $attempt->(sub ($candidate) {
                        my $list = (statement_lists($candidate))[$index] // return 0;
                        return 0 if $start >= @$list;
                        splice @$list, $start, $run;
                        return 1;
                    });
                    if ($removed) { $progress = 1 }
                    else          { $start += $run }
                }
            }
            ++$index;
        }

        # Put the contents of a node in its place, which removes a loop,
        # a condition or some other wrapper from around them.
        $index = 0;
        while ($index < (my @lists = statement_lists($model))) {
            my $at = 0;
            while ($at < @{ (statement_lists($model))[$index] // [] }) {
                my $node = (statement_lists($model))[$index][$at];
                my $hoisted = 0;
                for my $part (grep { is_statement_list($node->{$_}) } sort keys %$node) {
                    $hoisted = $attempt->(sub ($candidate) {
                        my $list = (statement_lists($candidate))[$index] // return 0;
                        splice @$list, $at, 1, @{ $list->[$at]{$part} };
                        return 1;
                    });
                    last if $hoisted;
                }
                if ($hoisted) { $progress = 1 }
                else          { ++$at }
            }
            ++$index;
        }

        $log->(sprintf 'reduced to %d statements after %d runs', size($model), $tries);
    }

    return $model;
}

1;
