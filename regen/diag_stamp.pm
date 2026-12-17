# A stamp is local to this checkout. Only a successful ordinary run can
# create one. Explicit checks always regenerate and compare every file.
package Diag::Stamp;
use strict;
use warnings;
use Digest::SHA ();
use File::Temp ();

my $path = 'regen/.diag-stamp';

sub fingerprint {
    my (@files) = @_;
    my $sha = Digest::SHA->new(256);
    for my $file (@files) {
        open my $in, '<:raw', $file or return;
        local $/;
        my $bytes = <$in>;
        return unless defined $bytes && length($bytes) == -s $in;
        $sha->add($file, "\0", length($bytes), "\0", $bytes);
    }
    return $sha->hexdigest;
}

sub snapshot {
    my $index = Diag::Catalog::index_data();
    my @inputs = qw(MANIFEST regen/opcodes regen/regen_lib.pl regen/warnings_data.pm
                    regen/diag.pl lib/unicore/cldr/plural.pl diag/catalog.json
                    diag/documentation/messages.json);
    push @inputs, sort glob 'regen/diag_*.pm';
    push @inputs, sort glob 'diag/metadata/*.json';
    push @inputs, map { "diag/definitions/$_.json" } @{$index->{definitions}};
    push @inputs, grep { !m{\Aext/XPerl-DiagPack-[^/]+/} }
        Diag::Migration::source_files({ include_extensions => 1, include_includes => 1 });

    my @outputs = ( $index->{pod_file}, qw(diag_conf.pl diag_op_conf.pl perldiag.h
        perldiag_data.inc perldiag_helpers.inc perldiag_plural.inc) );
    for my $lang (sort keys %{$index->{languages}}) {
        push @inputs, "diag/languages/$lang/operations.json";
        push @inputs, "diag/languages/$lang/messages.json" unless $lang eq 'en';
        my $uc = uc $lang;
        push @outputs, map { "ext/XPerl-DiagPack-$uc/$_" }
            ("$uc.pm", "$uc.xs", "${uc}_data.inc", 'Makefile.PL');
    }
    my $before = fingerprint(@inputs);
    return unless defined $before;
    return { before => $before, inputs => \@inputs, outputs => \@outputs };
}

sub matches {
    my ($state) = @_;
    return unless $state && open my $in, '<:raw', $path;
    my $line = <$in>;
    return unless defined $line && $line =~ /\A\Q$^V\E $state->{before} ([0-9a-f]{64})\n\z/;
    my $expected = $1;
    my $actual = fingerprint(@{$state->{outputs}});
    return defined $actual && $expected eq $actual;
}

sub save {
    my ($state) = @_;
    return unless $state;
    # A source edit during a long run must not certify stale tables.
    my $after = fingerprint(@{$state->{inputs}});
    return unless defined $after && $after eq $state->{before};
    my $outputs = fingerprint(@{$state->{outputs}});
    return unless defined $outputs;
    my $tmp = eval { File::Temp->new(DIR => 'regen') } or return;
    print {$tmp} "$^V $after $outputs\n" or return;
    close $tmp or return;
    rename $tmp->filename, $path;
}

1;
