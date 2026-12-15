#!/usr/bin/env perl

# Print the whole diagnostic class tree, indented, with the codes each
# class holds directly. With --codes the codes are listed under each class.
#
#   ./perl -Ilib tree-dump.pl [--codes] /path/to/xperl-checkout [CLASS-PREFIX]

use strict;
use warnings;

my $with_codes = @ARGV && $ARGV[0] eq '--codes' ? shift : 0;
my $tree       = shift // die "Usage: $0 [--codes] CHECKOUT [PREFIX]\n";
my $prefix     = shift // 'XPerl::Diagnostic';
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
my ( %kids, %codes, %subtree );

push @{ $kids{ $classes->{$_}{parent} // '' } }, $_ for keys %$classes;

my %diag = map { $_->{code} => $_ } @$diagnostics;
for my $code ( keys %{ $model->{by_code} } ) {
    my $row = $model->{by_code}{$code};
    next if $row->{role} eq 'formatting helper';
    push @{ $codes{ $row->{proposed_class} } }, $code;
}

sub total {
    my ($class) = @_;
    my $n = @{ $codes{$class} || [] };
    $n += total($_) for @{ $kids{$class} || [] };
    return $subtree{$class} = $n;
}

sub show {
    my ( $class, $indent ) = @_;
    my $entry = $classes->{$class};
    my $own   = @{ $codes{$class} || [] };

    printf "%s%s  [%d/%d]%s%s%s\n", '  ' x $indent, $class =~ s/.*:://r, $own, $subtree{$class},
      $entry->{warning_category} ? "  warnings::$entry->{warning_category}" : '',
      $entry->{leaf_only}        ? '  leaf'                                  : '',
      $entry->{roles}            ? '  roles'                                 : '';

    if ($with_codes) {
        for my $code ( sort @{ $codes{$class} || [] } ) {
            my $d    = $diag{$code};
            my @tags = map { s/\A(?:condition|role)://r } grep { /\A(?:condition|role):/ } @{ $d->{tags} || [] };
            printf "%s- %s  %s%s\n", '  ' x ( $indent + 2 ), $code, $d->{severity}, @tags ? "  (@tags)" : '';
        }
    }
    show( $_, $indent + 1 ) for sort @{ $kids{$class} || [] };
}

total($prefix);
show( $prefix, 0 );
