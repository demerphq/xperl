use strict;
use warnings;
require './regen/diag.pl';
require './regen/diag_pack.pm';

our ( $CONF, $META );
do './diag_conf.pl';
die 'Cannot load the diagnostic catalog' unless ref($CONF) eq 'HASH';

sub fixture_diagnostic {
    my ( $code, $number, $name ) = @_;

    return {
        code     => $code,
        number   => $number,
        kind     => 'CORE_RUNTIME',
        severity => 'FATAL_ERROR',
        message  => {
            templates => { en => "Value %{$name}" },
            args      => [ { name => $name, type => 'text', format_str => 's' } ],
        },
        emit => { api => 'CROAK' },
    };
}

# Render an isolated fixture without publishing or editing the real catalog.
sub fixture_catalog {
    my (@definitions) = @_;
    @definitions =
      map { +{ %$_, message => { %{ $_->{message} } }, emit => { %{ $_->{emit} } } } } @definitions;
    my $conf = {
        severities      => $CONF->{severities},
        exception_kinds => $CONF->{exception_kinds},
        diagnostics     => {
            FATAL_ERROR => { CORE_RUNTIME => { map { $_->{code} => $_ } @definitions } },
        },
    };
    my $diagnostics = Diag::Migration::diagnostics($conf);
    my @table       = sort { $a->{code} cmp $b->{code} } @$diagnostics;
    my %index;
    @index{ map { $_->{code} } @table } = 1 .. @table;

    return ( $diagnostics, \@table, \%index );
}

sub fixture_data {
    my ( $diagnostics, $table, $index ) = fixture_catalog(@_);
    my $class_model = Diag::Classes::build_model(
        $diagnostics, $CONF->{diagnostic_classes},
        Perl::Regen::Warnings::tree(), Diag::Migration::read_source('warnings.h')
    );
    return render_data( $diagnostics, $table, $index, build_selector_layouts($diagnostics),
        $CONF->{languages}, $CONF->{plural_rules}, $class_model );
}

sub fixture_pack_data {
    my ( $language,    @definitions ) = @_;
    my ( $diagnostics, $table )       = fixture_catalog(@definitions);
    my $selector_layouts = build_selector_layouts($diagnostics);
    my $language_layouts =
      build_language_selector_layouts( $diagnostics, $language, $selector_layouts, Diag::Words::catalog() );
    my $template_analysis = build_template_analysis($diagnostics);
    my $words             = Diag::Words::compile( $diagnostics, undef, { $language => $language_layouts } );
    return Diag::Pack::_render_data(
        $diagnostics,       $table, $language, $selector_layouts, $language_layouts,
        $CONF->{languages}, $CONF->{plural_rules}, $template_analysis, $words
    );
}

sub fixture_header {
    my ( $diagnostics, $table, $index ) = fixture_catalog(@_);
    return render_header( $diagnostics, $table, $index, build_helpers( $diagnostics, {} ), {} );
}

1;
