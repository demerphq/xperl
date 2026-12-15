#!/usr/bin/env perl

# Map today's diagnostic classes and codes onto the proposed design.
#
#   ./perl -Ilib map-classes.pl /path/to/xperl-checkout OUTDIR
#
# Writes OUTDIR/mapping.txt (one line per class of today, then the
# proposed classes with their sizes) and OUTDIR/mapping-codes.tsv (one
# line per code). Reads the catalog and changes nothing in the checkout.
#
# The class mapping is mechanical and follows the rules in design.md:
#
#   Family::Subject[::Kind]
#
# The family comes from the code's severity, the subject from a table
# keyed on today's second-level class, and the kind from a seed guess
# based on tags and code names. The kind seeds are a starting point for
# producer review. They are not a classification.

use strict;
use warnings;
use Cwd qw(abs_path);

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

# Today's second-level Error class => proposed subject. A subject is a
# part of the language or runtime that a user would name. Small classes
# of today fold into the nearest subject.
my %error_subject = (
    Async            => 'Async',
    Call             => 'Call',
    Compilation      => 'Syntax',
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
    Numeric          => 'Value',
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
    Strict           => 'Syntax',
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

# Today's Error::Internal::X => Panic::Subject. The same subject list.
my %panic_subject = (
    %error_subject,
    Array     => 'Value',
    Assertion => 'Interpreter',
    Embedding => 'Interpreter',
    Hash      => 'Value',
    Locale    => 'Unicode',
    Opcode    => 'Interpreter',
    Pad       => 'Interpreter',
    Scalar    => 'Value',
    Stack     => 'Interpreter',
);

# Subjects where an "invalid" kind says nothing, because every error
# there is about invalid source text.
my %no_invalid_kind = map { $_ => 1 } qw(Syntax Regexp Format);

sub tags_of {
    my ($d) = @_;
    return map { $_ => 1 } @{ $d->{tags} || [] };
}

# A seed guess at the kind of an error. Order matters: the first rule
# that fires wins, and the more specific evidence comes first.
sub seed_kind {
    my ( $d, $subject ) = @_;

    # Compile-time errors about source text get no kind. A handler
    # cannot act on "this syntax is not allowed" any differently from
    # any other syntax error.
    return undef if $subject eq 'Syntax';
    my %tag  = tags_of($d);
    my $code = $d->{code};

    return 'Timeout'     if $code =~ /TIMEOUT|TIMED_OUT/ && $code !~ /TIMEOUT_(?:REQUIRED|TEMPLATE|DURATION)/;
    return 'Exhausted'   if $code =~ /OUT_OF_MEMORY|ALLOCATION_FAILED|EXHAUSTED|_LIMIT(?:_|\z)|TOO_DEEP|NESTING/;
    return 'Unsupported' if $tag{'condition:unavailable_unsupported'};
    return 'NotFound'    if $code =~ /NOT_FOUND|NO_SUCH|LOOKUP_FAILED/;
    return 'Exists'      if $tag{'condition:conflict_duplicate'};
    return 'Denied'      if $tag{'condition:mutation_access_restriction'};
    return 'Unavailable' if $code =~ /_BUSY|_CLOSING|_CLOSED|IN_USE|NOT_RUNNING/;

    return undef if $no_invalid_kind{$subject};
    return 'Invalid'
      if $tag{'condition:type_mismatch'}
      || $tag{'condition:size_count_range'}
      || $tag{'condition:invalid_syntax_value_state'};
    return undef;
}

sub map_code {
    my ( $code, $class ) = @_;
    my $d     = $diag{$code};
    my %tag   = tags_of($d);
    my @parts = split /::/, $class =~ s/\A\Q$ROOT\E:://r;
    my $top   = shift @parts;

    # Notes and everything tagged as a hint are annotations.
    if ( $top eq 'Note' ) {
        return ( "Note::" . ( $parts[0] // 'Context' ), 'note' );
    }
    if ( $tag{'role:context_hint'} && $top eq 'Error' ) {
        return ( 'Note::Context', 'hint recorded as an error today' );
    }
    if ( $tag{'role:context_hint'} && $top eq 'Warning' && $d->{severity} eq 'NOTE' ) {
        return ( 'Note::Hint', 'hint recorded as a warning today' );
    }

    if ( $top eq 'Warning' ) {

        # Keep the deepest ancestor that is a warnings:: category.
        my $walk = $class;
        while ( $walk ne "$ROOT\::Warning" && !$classes->{$walk}{warning_category} ) {
            $walk = $classes->{$walk}{parent};
        }
        my $target = $walk =~ s/\A\Q$ROOT\E:://r;
        return ( 'Warning::Severe::Internal', 'internal warning without a category' )
          if $target eq 'Warning' && ( $parts[0] // '' ) eq 'Internal';
        return ( $target, $walk eq $class ? 'category' : 'subject class folded into its category' );
    }

    if ( $code eq 'ERROR_ASYNC_TASK_CANCELLED' ) {
        return ( 'Interrupt::Cancelled', 'cancellation' );
    }

    my $internal = ( $parts[0] // '' ) eq 'Internal';
    if ( $internal || $d->{severity} eq 'INTERNAL_ERROR' ) {
        shift @parts if $internal;
        my $subject = $panic_subject{ $parts[0] // '' } // 'Interpreter';
        my $note    = !$internal                           ? 'INTERNAL_ERROR severity outside Error::Internal'
          : $d->{severity} ne 'INTERNAL_ERROR' ? 'review: Error::Internal class with FATAL_ERROR severity'
          :                                      'panic';
        return ( "Panic::$subject", $note );
    }

    return ( 'Error', 'no subject today' ) if !@parts;

    my $subject = $error_subject{ $parts[0] } // die "No subject for $class\n";
    return ( "Error::$subject", 'carrier' ) if $subject =~ /\A(?:User|FatalizedWarning)\z/;

    my $kind = seed_kind( $d, $subject );
    return ( "Error::$subject" . ( $kind ? "::$kind" : '' ), $kind ? 'kind is a seed guess' : 'subject' );
}

my ( %codes_in, %target_of_code, %note_of_code );
for my $code ( sort keys %{ $model->{by_code} } ) {
    my $row = $model->{by_code}{$code};
    next if $row->{role} eq 'formatting helper';
    my $class = $row->{proposed_class};
    push @{ $codes_in{$class} }, $code;
    ( $target_of_code{$code}, $note_of_code{$code} ) = map_code( $code, $class );
}

# Per-code mapping.
open my $tsv, '>', "$out/mapping-codes.tsv" or die "$out/mapping-codes.tsv: $!\n";
print {$tsv} join( "\t", qw(number code severity class_today class_proposed note) ), "\n";
for my $code ( sort { $diag{$a}{number} <=> $diag{$b}{number} } keys %target_of_code ) {
    print {$tsv} join( "\t",
        $diag{$code}{number}, $code, $diag{$code}{severity},
        $model->{by_code}{$code}{proposed_class} =~ s/\A\Q$ROOT\E:://r,
        $target_of_code{$code}, $note_of_code{$code} ),
      "\n";
}
close $tsv or die $!;

# Per-class mapping: where the codes each class holds directly end up.
open my $txt, '>', "$out/mapping.txt" or die "$out/mapping.txt: $!\n";
print {$txt} <<'HEAD';
Mechanical mapping from today's diagnostic classes to the proposed design.
Generated by map-classes.pl. Names are relative to the root package.

Part 1 lists every class of today with the codes it holds directly and
the proposed classes those codes move to. "(empty)" classes hold no code
and are dropped. Part 2 lists the proposed classes and their sizes.
Kinds (the third level under Error) are seed guesses from tags and code
names, for review. mapping-codes.tsv has the same mapping per code.

== Part 1: today's classes ==
HEAD

my ( %proposed, %fate );
for my $class ( sort keys %$classes ) {
    next unless $class =~ /\A\Q$ROOT\E::/;
    my $short = $class =~ s/\A\Q$ROOT\E:://r;
    my @codes = @{ $codes_in{$class} || [] };

    my %to;
    $to{ $target_of_code{$_} }++ for @codes;
    $proposed{$_} += $to{$_} for keys %to;

    my $fate =
        !@codes                                 ? 'dropped'
      : keys %to == 1 && exists $to{$short}     ? 'kept'
      : keys %to == 1                           ? 'moved'
      :                                           'split';
    $fate{$fate}++;

    printf {$txt} "%-58s %3d  %s\n", $short, scalar @codes,
      @codes
      ? join( ', ', map { "$_ ($to{$_})" } sort { $to{$b} <=> $to{$a} || $a cmp $b } keys %to )
      : '(empty)';
}

print {$txt} "\n== Part 2: proposed classes ==\n";
my %family;
for my $class ( sort keys %proposed ) {
    printf {$txt} "%-40s %4d\n", $class, $proposed{$class};
    my ($family) = split /::/, $class;
    $family{$family}{classes}++;
    $family{$family}{codes} += $proposed{$class};
}

# Parents that hold no code directly still exist as classes.
my %all = map { $_ => 1 } keys %proposed;
for my $class ( keys %proposed ) {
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

print {$txt} "\n== Summary ==\n";
printf {$txt} "today: %d classes under the root; fate: %s\n",
  scalar( grep { /\A\Q$ROOT\E::/ } keys %$classes ),
  join( ', ', map { "$_ $fate{$_}" } sort keys %fate );
printf {$txt} "proposed: %d classes, including empty parents and empty warning categories\n", scalar keys %all;
for my $family ( sort keys %family ) {
    my $n = grep { /\A\Q$family\E(?:::|\z)/ } keys %all;
    printf {$txt} "  %-10s %3d classes  %4d codes\n", $family, $n, $family{$family}{codes};
}
my %depth;
$depth{ scalar( () = /::/g ) + 1 }++ for keys %all;
printf {$txt} "depth below the root: %s\n", join( ', ', map { "$_ => $depth{$_}" } sort keys %depth );
my %size;
for my $class ( keys %proposed ) {
    my $n = $proposed{$class};
    $size{ $n == 1 ? '1' : $n <= 3 ? '2-3' : $n <= 9 ? '4-9' : $n <= 49 ? '10-49' : '50+' }++;
}
printf {$txt} "class sizes (codes held directly): %s\n",
  join( ', ', map { "$_: " . ( $size{$_} // 0 ) } qw(1 2-3 4-9 10-49 50+) );
close $txt or die $!;
