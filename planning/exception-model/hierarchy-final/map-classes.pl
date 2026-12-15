#!/usr/bin/env perl

# Map today's diagnostic classes and codes onto the reconciled design.
#
#   ./perl -Ilib map-classes.pl /path/to/xperl-checkout OUTDIR
#
# Writes OUTDIR/mapping.txt (one line per class of today, then the
# proposed classes with their sizes, then the classes that core code and
# tests name) and OUTDIR/mapping-codes.tsv (one line per code). Reads
# the catalog and the sources, and changes nothing in the checkout.
#
# The mapping is mechanical and follows the rules in design.md. It is a
# projection for review. It does not settle any producer question.
#
#   family    from the class of today, checked against the severity
#   subject   from a table keyed on today's second-level class
#   subgroup  a short closed list of classes kept by name, either as an
#             existing vocabulary or because the class has methods
#   pair      a class that does a kind, only for the two proposed
#             Timeout codes
#
# Every other kind is written to the TSV as a candidate for review and
# has no effect on the class.

use strict;
use warnings;
use Cwd        qw(abs_path);
use File::Find qw(find);

my $tree = shift // die "Usage: $0 CHECKOUT OUTDIR\n";
my $out  = abs_path( shift // die "Usage: $0 CHECKOUT OUTDIR\n" );
chdir $tree or die "Cannot enter $tree: $!\n";

our ( $CONF, $META );
require './regen/diag_lib.pm';
require './regen/diag_classes.pm';
require './regen/warnings_data.pm';
do './diag_conf.pl' or die $@ || $!;

my $diagnostics = Diag::Migration::diagnostics($CONF);
my $model       = Diag::Classes::build_model(
    $diagnostics,
    $CONF->{diagnostic_classes},
    Perl::Regen::Warnings::tree(),
    Diag::Migration::read_source('warnings.h'),
);
my $classes = $model->{classes};
my %diag    = map { $_->{code} => $_ } @$diagnostics;
my $ROOT    = 'XPerl::Diagnostic';

# Today's second-level Error class => subject in the reconciled design.
# User and FatalizedWarning are carriers, and Internal is the holding
# class for internal codes that have not been reviewed.
my %error_subject = (
    Async            => 'Async',
    Call             => 'Call',
    Compilation      => 'Compilation',
    ControlFlow      => 'ControlFlow',
    Debugger         => 'System',
    DiagnosticAPI    => 'DiagnosticAPI',
    Dispatch         => 'Call',
    FatalizedWarning => 'FatalizedWarning',
    Format           => 'Format',
    IO               => 'IO',
    Iterator         => 'Iterator',
    LexicalExport    => 'Load',
    LexicalImport    => 'Load',
    Load             => 'Load',
    Memory           => 'System',
    Mutation         => 'Mutation',
    Numeric          => 'Numeric',
    Object           => 'Object',
    Overload         => 'Object',
    Pack             => 'Format',
    Phase            => 'Load',
    Propagation      => 'User',
    RNG              => 'System',
    Regexp           => 'Regexp',
    Run              => 'System',
    Security         => 'Security',
    Smartmatch       => 'Value',
    Strict           => 'Strict',
    String           => 'Value',
    SymbolTable      => 'Value',
    Syntax           => 'Syntax',
    System           => 'System',
    Taint            => 'Security',
    Threads          => 'System',
    Type             => 'Value',
    Unicode          => 'Unicode',
    Unsupported      => 'System',
    User             => 'User',
    Value            => 'Value',
);

my %carrier = map { $_ => 1 } qw(User FatalizedWarning);

# Classes below a subject that are kept by name. The first four are an
# existing vocabulary that a handler or a pragma already uses. The
# IO::Async classes define accessor methods in XPerl::Async::IO and
# XPerl::Async::IO::BufferedReader, so they stay until those methods
# have another home.
my $VOCABULARY = q{retained subgroup};
my $METHODS    = q{retained: the class has methods};
my %subgroup   = (
    q{Call::Binding}        => $VOCABULARY,
    q{Strict::Refs}         => $VOCABULARY,
    q{Strict::Subs}         => $VOCABULARY,
    q{Strict::Vars}         => $VOCABULARY,
    q{IO::Async}            => $METHODS,
    q{IO::Async::Framing}   => $METHODS,
    q{IO::Async::Libuv}     => $METHODS,
    q{IO::Async::Limit}     => $METHODS,
    q{IO::Async::Resolver}  => $METHODS,
);

# The proposed kind pairs. Only Timeout ships, for these two codes. The
# I/O timeout stays below IO::Async because it inherits its methods.
my %pair = (
    ERROR_ASYNC_TASK_TIMEOUT => 'Error::Async::Timeout',
    ERROR_ASYNC_IO_TIMEOUT   => q{Error::IO::Async::Timeout},
);

sub tags_of {
    my ($d) = @_;
    return map { $_ => 1 } @{ $d->{tags} || [] };
}

# A guess at a failure kind, from tags and code names. It goes into the
# TSV so that a later review has a starting list. It is not a class.
sub kind_candidate {
    my ( $d, $subject ) = @_;

    return '' if $subject =~ /\A(?:Syntax|Compilation|Strict)\z/;
    my %tag  = tags_of($d);
    my $code = $d->{code};

    return 'Timeout'     if $code =~ /TIMEOUT|TIMED_OUT/ && $code !~ /TIMEOUT_(?:REQUIRED|TEMPLATE|DURATION)/;
    return 'Exhausted'   if $code =~ /OUT_OF_MEMORY|ALLOCATION_FAILED|EXHAUSTED|_LIMIT(?:_|\z)|TOO_DEEP|NESTING/;
    return 'Unsupported' if $tag{'condition:unavailable_unsupported'};
    return 'NotFound'    if $code =~ /NOT_FOUND|NO_SUCH|LOOKUP_FAILED/;
    return 'Exists'      if $tag{'condition:conflict_duplicate'};
    return 'Denied'      if $tag{'condition:mutation_access_restriction'};
    return 'Unavailable' if $code =~ /_BUSY|_CLOSING|_CLOSED|IN_USE|NOT_RUNNING/;
    return '';
}

# Returns the class in the reconciled design, a kind candidate and a note.
sub map_code {
    my ( $code, $class ) = @_;
    my $d     = $diag{$code};
    my %tag   = tags_of($d);
    my @parts = split /::/, $class =~ s/\A\Q$ROOT\E:://r;
    my $top   = shift @parts;

    if ( $top eq 'Note' ) {
        my $note = $d->{severity} eq 'NOTE' ? 'note' : "review: Note class with severity $d->{severity}";
        return ( 'Note::' . ( $parts[0] // 'Context' ), '', $note );
    }

    if ( $top eq 'Warning' ) {
        return ( 'Note::Hint', '', 'review: hint with severity NOTE in a Warning class' )
          if $tag{'role:context_hint'} && $d->{severity} eq 'NOTE';

        # Keep the deepest ancestor that is a warnings:: category.
        my $walk = $class;
        while ( $walk ne "$ROOT\::Warning" && !$classes->{$walk}{warning_category} ) {
            $walk = $classes->{$walk}{parent};
        }
        my $target = $walk =~ s/\A\Q$ROOT\E:://r;
        my $note =
            $walk eq $class                          ? 'category'
          : ( $parts[0] // '' ) eq 'Internal'        ? 'review: internal warning with no category class'
          :                                            'subject class folded into its category';
        return ( $target, '', $note );
    }

    return ( 'Interrupt::Cancelled', '', 'cancellation' )
      if $code eq 'ERROR_ASYNC_TASK_CANCELLED';

    my $internal = ( $parts[0] // '' ) eq 'Internal';
    if ( $d->{severity} eq 'INTERNAL_ERROR' ) {
        my $note = $internal ? 'Panic candidate (F2)' : 'review: INTERNAL_ERROR outside Error::Internal';
        return ( 'Panic', '', $note );
    }
    return ( 'Error::Internal', '', 'review: internal class with severity FATAL_ERROR' )
      if $internal;

    return ( 'Error', '', 'no subject today' ) if !@parts;

    my $subject = $error_subject{ $parts[0] } // die "No subject for $class\n";
    return ( "Error::$subject", '', 'carrier' ) if $carrier{$subject};

    return ( $pair{$code}, 'Timeout', 'proposed kind pair' ) if $pair{$code};

    my $hint = $tag{'role:context_hint'} ? 'review: relation, tagged context_hint' : '';

    # A retained subgroup takes everything at or below it today.
    for my $depth ( reverse 1 .. $#parts ) {
        my $name = join '::', $subject, @parts[ 1 .. $depth ];
        next unless $subgroup{$name};
        return ( "Error::$name", kind_candidate( $d, $subject ), $hint || $subgroup{$name} );
    }

    return ( "Error::$subject", kind_candidate( $d, $subject ), $hint || 'subject' );
}

my ( %codes_in, %target_of_code, %kind_of_code, %note_of_code );
for my $code ( sort keys %{ $model->{by_code} } ) {
    my $row = $model->{by_code}{$code};
    next if $row->{role} eq 'formatting helper';
    my $class = $row->{proposed_class};
    push @{ $codes_in{$class} }, $code;
    ( $target_of_code{$code}, $kind_of_code{$code}, $note_of_code{$code} ) = map_code( $code, $class );
}

# Per-code mapping.
open my $tsv, '>', "$out/mapping-codes.tsv" or die "$out/mapping-codes.tsv: $!\n";
print {$tsv} join( "\t", qw(number code severity class_today class_final kind_candidate note) ), "\n";
for my $code ( sort { $diag{$a}{number} <=> $diag{$b}{number} } keys %target_of_code ) {
    print {$tsv} join( "\t",
        $diag{$code}{number}, $code, $diag{$code}{severity},
        $model->{by_code}{$code}{proposed_class} =~ s/\A\Q$ROOT\E:://r,
        $target_of_code{$code}, $kind_of_code{$code}, $note_of_code{$code} ),
      "\n";
}
close $tsv or die $!;

# Per-class mapping: where the codes each class holds directly end up.
open my $txt, '>', "$out/mapping.txt" or die "$out/mapping.txt: $!\n";
print {$txt} <<'HEAD';
Mechanical mapping from today's diagnostic classes to the reconciled design.
Generated by map-classes.pl. Names are relative to XPerl::Diagnostic.

Part 1 lists every class of today with the codes it holds directly and
the classes those codes move to. Empty classes are marked kept or dropped.
Part 2 includes parents and categories with zero direct codes. Part 3
lists the classes that core code and tests name today. Part 4 counts the
kind candidates, which are seed guesses for review and are not classes.
mapping-codes.tsv has the same mapping per code, with a note column
that marks the review items.

== Part 1: today's classes ==
HEAD

my ( %final, %fate, %target_of_class );
$final{$_}++ for values %target_of_code;

# Parents that hold no code directly still exist as classes.
my %all = map { $_ => 1 } keys %final;
for my $class ( keys %final ) {
    my @parts = split /::/, $class;
    pop @parts;
    while (@parts) {
        $all{ join '::', @parts } = 1;
        pop @parts;
    }
}

# Every warnings:: category keeps its class even when it holds no code.
for my $class ( keys %$classes ) {
    $all{ $class =~ s/\A\Q$ROOT\E:://r } = 1 if $classes->{$class}{warning_category};
}

for my $class ( sort keys %$classes ) {
    next unless $class =~ /\A\Q$ROOT\E::/;
    my $short = $class =~ s/\A\Q$ROOT\E:://r;
    my @codes = @{ $codes_in{$class} || [] };

    my %to;
    $to{ $target_of_code{$_} }++ for @codes;
    $target_of_class{$short} = \%to;

    my $fate =
        !@codes                             ? ( $all{$short} ? 'empty-kept' : 'dropped' )
      : keys %to == 1 && exists $to{$short} ? 'kept'
      : keys %to == 1                       ? 'moved'
      :                                       'split';
    $fate{$fate}++;

    printf {$txt} "%-58s %3d  %s\n", $short, scalar @codes,
      @codes
      ? join( ', ', map { "$_ ($to{$_})" } sort { $to{$b} <=> $to{$a} || $a cmp $b } keys %to )
      : $all{$short} ? '(empty, kept)' : '(empty, dropped)';
}

print {$txt} "\n== Part 2: classes in the reconciled design ==\n";
my %family;
for my $class ( sort keys %all ) {
    $final{$class} //= 0;
    printf {$txt} "%-40s %4d\n", $class, $final{$class};
    my ($family) = split /::/, $class;
    $family{$family}{codes} += $final{$class};
}

# Part 3: the classes that core code and tests name.
my %named;
find(
    {
        no_chdir => 1,
        wanted   => sub {
            return unless -f && /\.(?:pm|pl|t)\z/;
            open my $fh, '<', $_ or return;
            while ( my $line = <$fh> ) {
                $named{$1}{$File::Find::name}++ while $line =~ /\bXPerl::Diagnostic::((?:Error|Warning|Note)(?:::\w+)*)/g;
            }
        },
    },
    qw(lib t ext),
);

print {$txt} "\n== Part 3: classes named in lib, t and ext ==\n";
for my $short ( sort keys %named ) {
    my $uses = 0;
    $uses += $_ for values %{ $named{$short} };
    my $to = $target_of_class{$short};
    my $where =
        !$classes->{"$ROOT\::$short"} ? 'not a registered class'
      : $all{$short}                  ? 'kept'
      : $to && %$to                   ? 'retired, codes move to ' . join( ', ', sort keys %$to )
      :                                 'retired, holds no code';
    printf {$txt} "%-40s %2d uses in %d files  %s\n", $short, $uses, scalar keys %{ $named{$short} }, $where;
}

print {$txt} "\n== Part 4: kind candidates, not classes ==\n";
my %candidate;
$candidate{ $kind_of_code{$_} || '(none)' }++ for keys %kind_of_code;
printf {$txt} "%-14s %4d\n", $_, $candidate{$_} for sort keys %candidate;

print {$txt} "\n== Summary ==\n";
printf {$txt} "today: %d classes under the root; fate: %s\n",
  scalar( grep { /\A\Q$ROOT\E::/ } keys %$classes ),
  join( ', ', map { "$_ $fate{$_}" } sort keys %fate );
printf {$txt} "reconciled: %d classes, including empty parents and empty warning categories\n", scalar keys %all;
for my $family ( sort keys %family ) {
    my $n = grep { /\A\Q$family\E(?:::|\z)/ } keys %all;
    printf {$txt} "  %-10s %3d classes  %4d codes\n", $family, $n, $family{$family}{codes};
}
my %depth;
$depth{ scalar( () = /::/g ) + 1 }++ for keys %all;
printf {$txt} "depth below the root: %s\n", join( ', ', map { "$_ => $depth{$_}" } sort keys %depth );

my %review;
for my $code ( keys %note_of_code ) {
    next unless $note_of_code{$code} =~ /\A(review: [^,]+|Panic candidate)/;
    $review{$1}++;
}
print {$txt} "review items:\n";
printf {$txt} "  %4d  %s\n", $review{$_}, $_ for sort keys %review;
close $txt or die $!;
