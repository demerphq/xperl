package generator;

use v5.40;

our @ISA = ('iterator');

sub import {
    require iterator;
    require feature;
    feature->import('generator', 'signatures');
}

1;

=head1 NAME

generator - enable generator syntax and generator object methods

=head1 SYNOPSIS

    use generator;

    my $g = gen {
        yield 1;
        return 'done';
    };

    while ($g->step) { print $g->items, "\n" }
    print $g->result, "\n";

=head1 DESCRIPTION

This pragma enables the experimental C<generator> and C<signatures> features.
It also loads the C<generator> package and its parent, C<iterator>.  The
syntax alone can be had with

    use feature qw(generator signatures);

The declarations apply from the point of the C<use generator> statement to
the end of the current lexical scope.  The pragma is the normal entry point
for code that uses generators, especially parameterized generators.  Code
that only needs the generator keywords can use C<use feature 'generator'>
instead.

The C<gen>, C<yield> and C<yield_from> constructs are feature syntax.
Generators are blessed into package C<generator> and remain callable as CODE
references.  The predicate methods are C<exhausted>, C<finished>,
C<completed>, C<failed>, and C<running>; the same names can be called as
C<generator::> package functions.  Generators also have the C<step>, C<items> and C<result> methods
of L<iterator>.

=head1 SEE ALSO

L<perlgenerator> is the complete guide.  L<perliterator> describes iterators
in general, and L<builtin/iter> loops over them.

=cut
