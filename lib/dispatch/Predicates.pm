package dispatch::Predicates;

use strict;
use warnings;
use feature 'signatures';
no warnings 'experimental::signatures';

use B ();
use Exporter 'import';
use Scalar::Util ();
use overload ();

our $VERSION = '0.02';
our @EXPORT = qw(
    Any Int Integer Num Number
    NonRefVal BlessedVal DefinedVal RefVal True False
    Diagnostic
);
our @EXPORT_OK = @EXPORT;
our %EXPORT_TAGS = (all => \@EXPORT_OK);

sub Any :predicate ($subject) { 1 }

sub _native_numeric ($value) {
    return 0 if ref $value;
    my $flags = B::svref_2object(\$value)->FLAGS;
    return !!(($flags & (B::SVf_IOK() | B::SVf_NOK()))
              && !($flags & B::SVf_POK()));
}

sub _numeric_value ($value) {
    return 0 unless defined $value;
    if (ref $value) {
        return 0 unless Scalar::Util::blessed($value)
            && overload::Method($value, '0+');
        return eval { no warnings; 0 + $value; 1 } ? 1 : 0;
    }
    return 0 unless Scalar::Util::looks_like_number($value);
    my $ok = eval { no warnings; 0 + $value; 1 };
    return $ok ? 1 : 0;
}

sub Num :predicate ($subject) { _numeric_value($subject) }

sub Int :predicate ($subject) {
    return 0 unless _numeric_value($subject);
    return eval { no warnings; $subject == int($subject) ? 1 : 0 } || 0;
}

sub Number :predicate ($subject) { _native_numeric($subject) }

sub Integer :predicate ($subject) {
    return 0 unless _native_numeric($subject);
    my $flags = B::svref_2object(\$subject)->FLAGS;
    return !!($flags & B::SVf_IOK());
}

sub NonRefVal :predicate ($subject) { !ref $subject }
sub BlessedVal :predicate ($subject) { !!Scalar::Util::blessed($subject) }
sub DefinedVal :predicate ($subject) { defined $subject }
sub RefVal :predicate ($subject) { !!ref $subject }
sub True :predicate ($subject) { !!$subject }
sub False :predicate ($subject) { !$subject }

# Only canonical exceptions are asked, so an unrelated object with a
# has_diagnostic method of its own does not match.
sub Diagnostic :predicate ($subject, $code) {
    Scalar::Util::blessed($subject)
        && $subject->isa('XPerl::Exception')
        && $subject->has_diagnostic($code)
}

1;

__END__

=head1 NAME

dispatch::Predicates - standard predicates for dispatch-on patterns

=head1 DESCRIPTION

This module exports the standard predicates used in C<dispatch_on> data-shape
patterns. See L<perldispatchon/Shared predicates> for the predicate list and
semantics.

=cut
