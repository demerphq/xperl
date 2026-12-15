#!/usr/bin/env perl

# Summarise the diagnostic class tree as the generators see it.
#
#   ./perl -Ilib tree-summary.pl /path/to/xperl-checkout
#
# The effective class of every code comes from Diag::Classes::build_model,
# the same model regen/diag.pl and regen/diag_mapping.pl use, so implicit
# classes (warning categories, Internal, Note::Hint, the bare Error base)
# are counted where the runtime puts them.

use strict;
use warnings;

my $tree = shift // die "Usage: $0 CHECKOUT\n";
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
my $by_code = $model->{by_code};

sub short {
    my ($class) = @_;
    return $class =~ s/\AXPerl::Diagnostic:://r;
}

sub depth {
    my ($class) = @_;
    my $n = 0;
    $n++ while defined( $class = $classes->{$class}{parent} );
    return $n;    # XPerl::Diagnostic is 1, Error is 2, Error::IO is 3
}

sub ancestors {
    my ($class) = @_;
    my @chain = ($class);
    push @chain, $class while defined( $class = $classes->{$class}{parent} );
    return @chain;
}

# ---- per code -------------------------------------------------------------

my ( %own, %subtree, %explicit, %sev, %sev_by_top, %tag_by_top, %tag_total );
my ( $total, $render, $implicit ) = ( 0, 0, 0 );
my ( %implicit_class, %code_class, %role_tag, %kind_by_top );
my %diag_by_code = map { $_->{code} => $_ } @$diagnostics;

for my $code ( sort keys %$by_code ) {
    my $row  = $by_code->{$code};
    my $diag = $diag_by_code{$code};
    $total++;

    if ( $row->{role} eq 'formatting helper' ) {
        $render++;
        next;
    }

    my $class = $row->{proposed_class};
    $code_class{$code} = $class;
    $own{$class}++;
    $subtree{$_}++ for ancestors($class);

    if ( defined $diag->{class} ) {
        $explicit{$class}++;
    }
    else {
        $implicit++;
        $implicit_class{$class}++;
    }

    my @chain = reverse ancestors($class);    # DiagGroup, Diagnostic, top, ...
    my $top   = short( $chain[2] // $class );
    my $fam   = short( $chain[3] // $chain[2] // $class );

    $sev{ $row->{severity} }++;
    $sev_by_top{$top}{ $row->{severity} }++;
    $kind_by_top{$top}{ $row->{kind} }++;

    for my $tag ( @{ $diag->{tags} || [] } ) {
        if ( $tag =~ /\Acondition:(.+)/ ) {
            $tag_total{$1}++;
            $tag_by_top{$1}{$fam}++;
        }
        elsif ( $tag =~ /\Arole:(.+)/ ) {
            $role_tag{$1}{$class}++;
        }
    }
}

my $counted = $total - $render;

print "== Catalog ==\n";
printf "%5d codes; %d render-only formats; %d diagnostics with a class\n", $total, $render, $counted;
printf "%5d registered classes (%d from WARNING_TREE categories)\n",
  scalar keys %$classes, scalar grep { $classes->{$_}{warning_category} } keys %$classes;
printf "%5d classes hold at least one code directly; %d hold none\n",
  scalar( keys %own ), scalar( keys %$classes ) - scalar( keys %own );
printf "%5d codes get their class implicitly:\n", $implicit;

my %implicit_group;
for my $class ( keys %implicit_class ) {
    my $group =
        $class eq 'XPerl::Diagnostic::Error'             ? 'bare Error base'
      : $class eq 'XPerl::Diagnostic::Warning'           ? 'bare Warning base'
      : $class =~ /::Error::Internal\z/                  ? 'Error::Internal (INTERNAL_ERROR severity)'
      : $class =~ /::Error::Strict::/                    ? 'Error::Strict::*'
      : $class =~ /::Note::Hint\z/                       ? 'Note::Hint'
      : $class =~ /::Warning::/                          ? 'Warning::<category>'
      :                                                    $class;
    $implicit_group{$group} += $implicit_class{$class};
}
printf "      %5d %s\n", $implicit_group{$_}, $_
  for sort { $implicit_group{$b} <=> $implicit_group{$a} } keys %implicit_group;

print "\n== Severity ==\n";
printf "%5d %s\n", $sev{$_}, $_ for sort { $sev{$b} <=> $sev{$a} } keys %sev;

print "\n== Severity by top-level family ==\n";
for my $top ( sort keys %sev_by_top ) {
    printf "  %-8s %s\n", $top,
      join ', ', map { "$_=$sev_by_top{$top}{$_}" } sort keys %{ $sev_by_top{$top} };
}

print "\n== Kind by top-level family ==\n";
for my $top ( sort keys %kind_by_top ) {
    printf "  %-8s %s\n", $top,
      join ', ', map { "$_=$kind_by_top{$top}{$_}" } sort keys %{ $kind_by_top{$top} };
}

# ---- tree shape -----------------------------------------------------------

print "\n== Depth below XPerl::Diagnostic (Error = 1) ==\n";
my ( %class_depth, %code_depth );
for my $class ( keys %$classes ) {
    next unless $class =~ /\AXPerl::Diagnostic::/;
    my $d = depth($class) - 1;
    $class_depth{$d}++;
    $code_depth{$d} += $own{$class} // 0;
}
printf "  depth %d: %4d classes, %5d codes directly\n", $_, $class_depth{$_}, $code_depth{$_} // 0
  for sort { $a <=> $b } keys %class_depth;

print "\n== Class size (codes held directly) ==\n";
my %size_hist;
for my $class ( grep { /\AXPerl::Diagnostic\b/ } keys %$classes ) {
    my $n = $own{$class} // 0;
    my $bucket =
        $n == 0  ? '0'
      : $n == 1  ? '1'
      : $n <= 3  ? '2-3'
      : $n <= 9  ? '4-9'
      : $n <= 19 ? '10-19'
      : $n <= 49 ? '20-49'
      :            '50+';
    $size_hist{$bucket}++;
}
printf "  %-6s %4d classes\n", $_, $size_hist{$_} // 0 for qw(0 1 2-3 4-9 10-19 20-49 50+);

print "\n== Largest classes by codes held directly ==\n";
my @big = sort { $own{$b} <=> $own{$a} || $a cmp $b } keys %own;
printf "%5d %s\n", $own{$_}, short($_) for @big[ 0 .. 24 ];

for my $top (qw(Error Warning Note)) {
    my $root = "XPerl::Diagnostic::$top";
    printf "\n== %s: %d codes, %d directly ==\n", $top, $subtree{$root} // 0, $own{$root} // 0;

    my @kids = grep { ( $classes->{$_}{parent} // '' ) eq $root } keys %$classes;
    for my $kid ( sort { ( $subtree{$b} // 0 ) <=> ( $subtree{$a} // 0 ) || $a cmp $b } @kids ) {
        my @below = grep { $_ ne $kid && grep { $_ eq $kid } ancestors($_) } keys %$classes;
        printf "%5d %-34s %3d directly, %3d subclasses%s\n",
          $subtree{$kid} // 0, short($kid), $own{$kid} // 0, scalar @below,
          $classes->{$kid}{warning_category} ? "  [warnings::$classes->{$kid}{warning_category}]" : '';
    }
}

# ---- cross-cutting evidence ------------------------------------------------

print "\n== condition:* tags against second-level family ==\n";
for my $tag ( sort { $tag_total{$b} <=> $tag_total{$a} } keys %tag_total ) {
    my $fams = $tag_by_top{$tag};
    my @top  = sort { $fams->{$b} <=> $fams->{$a} || $a cmp $b } keys %$fams;
    printf "%5d %-36s in %2d families: %s\n", $tag_total{$tag}, $tag, scalar @top,
      join ', ', map { "$_=$fams->{$_}" } @top[ 0 .. ( $#top < 5 ? $#top : 5 ) ];
}

print "\n== role:* tags by class ==\n";
for my $tag ( sort keys %role_tag ) {
    my $classes_for = $role_tag{$tag};
    my $n           = 0;
    $n += $_ for values %$classes_for;
    printf "%5d %s\n", $n, $tag;
    printf "        %3d %s\n", $classes_for->{$_}, short($_)
      for sort { $classes_for->{$b} <=> $classes_for->{$a} || $a cmp $b } keys %$classes_for;
}

print "\n== Class names that recur under different parents (last component) ==\n";
my %leafname;
for my $class ( grep { /\AXPerl::Diagnostic::/ } keys %$classes ) {
    my ($leaf) = $class =~ /::(\w+)\z/;
    push @{ $leafname{$leaf} }, $class;
}
for my $leaf ( sort { @{ $leafname{$b} } <=> @{ $leafname{$a} } || $a cmp $b } keys %leafname ) {
    my @where = @{ $leafname{$leaf} };
    last if @where < 3;
    my $codes = 0;
    $codes += $subtree{$_} // 0 for @where;
    printf "%3d classes, %4d codes  %-16s %s\n", scalar @where, $codes, $leaf,
      join ' ', map { short($_) =~ s/::\Q$leaf\E\z//r } sort @where;
}

print "\n== Codes by name pattern (cross-cutting kinds) ==\n";
my %pattern = (
    TIMEOUT       => qr/TIMEOUT|TIMED_OUT/,
    CANCEL        => qr/CANCEL/,
    NOT_FOUND     => qr/NOT_FOUND|MISSING|NO_SUCH|UNKNOWN/,
    UNSUPPORTED   => qr/UNSUPPORTED|UNAVAILABLE|NOT_IMPLEMENTED|UNIMPLEMENTED/,
    PERMISSION    => qr/PERMISSION|DENIED|INSECURE|TAINT|FORBIDDEN/,
    READONLY      => qr/READ_?ONLY|MODIFICATION/,
    PANIC         => qr/PANIC/,
    OUT_OF_MEMORY => qr/OUT_OF_MEMORY|NOMEM|ALLOC/,
    EXIT_SIGNAL   => qr/\bEXIT|SIGNAL|INTERRUPT/,
);
for my $name ( sort keys %pattern ) {
    my %where;
    my $n = 0;
    for my $code ( grep { $_ =~ $pattern{$name} } keys %code_class ) {
        my @chain = reverse ancestors( $code_class{$code} );
        $where{ short( $chain[3] // $chain[2] ) }++;
        $n++;
    }
    printf "%5d %-14s %s\n", $n, $name,
      join ', ', map { "$_=$where{$_}" } sort { $where{$b} <=> $where{$a} || $a cmp $b } keys %where;
}
