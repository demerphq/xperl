#!./perl

BEGIN {
    require Config;
    if (($Config::Config{'extensions'} !~ /\bre\b/) ){
        print "1..0 # Skip -- Perl configured without re module\n";
        exit 0;
    }
}

use strict;

# must use a BEGIN or the prototypes wont be respected meaning
# tests could pass that shouldn't.
BEGIN { require "../../t/test.pl"; }

my $out = runperl(progfile => "t/intflags.pl", stderr => 1 );
like($out,qr/-OK-\n/, "intflags.pl ran to completion");

my %seen;
foreach my $line (split /\n/, $out) {
    $line=~s/^r->intflags:\s+// or next;
    length($_) and $seen{$_}++ for split /\s+/, $line;
}

# Ensure that all PREGf_* flags are covered by at least one pattern in
# t/intflags.pl. Reading from regnodes.h provides detection of flags
# added in the future should t/intflags.pl not get updated.
open my $regnodes_h, '<', '../../regnodes.h'
        or die "Can't open regnodes.h: $!\n";
my $content;
{
    local $/;
    $content = <$regnodes_h>;
}
close $regnodes_h;
my %PREGf;
$PREGf{$1}++ while ($content =~ /PREGf_([A-Za-z_]+)/g);

# These flags depend on the compiler and the folding mode.
delete @PREGf{qw(PENDING_FOLD PENDING_FOLD_BYTES PENDING_FOLD_AA
                FOLD_CLASSES LEGACY_NAMED_VERB BOUND_FIRST)};

my @missing = grep { !exists $seen{$_} } keys %PREGf;
my @unknown = grep { !exists $PREGf{$_} } keys %seen;
is((join ',', sort @missing), "", "every PREGf_* flag gets produced by t/intflags.pl");
is((join ',', sort @unknown), "", "t/intflags.pl emitted PREGf_* flags all exist in regnodes.h");
# Use the same candidate in both folding modes so plain /i is checked
# when it still means full folding as well as when it means simple folding.
for my $simple (0, 1) {
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = $simple;
    for my $flags (qw(iu iiu)) {
        my $dump = runperl(prog => "use re qw(Debug DUMP FLAGS); qr/s+/$flags",
                           stderr => 1);
        my ($bits) = $dump =~ /^r->intflags:[ \t]*([^\n]*)/m;
        ok(defined $bits && (($bits =~ /\bPENDING_FOLD\b/) == ($flags eq 'iiu')),
           "s+/$flags selects the matcher with PERL_FOLD_II=$simple");
    }
    for my $case (['\x{17F}+', 'iiaa', 1], ['s+', 'iiaa', 0], ['s+', 'iiu', 0]) {
        my ($pattern, $flags, $want) = @$case;
        my $dump = runperl(prog => "use re qw(Debug DUMP FLAGS); qr/$pattern/$flags",
                           stderr => 1);
        my ($bits) = $dump =~ /^r->intflags:[ \t]*([^\n]*)/m;
        ok(defined($bits) && (($bits =~ /\bPENDING_FOLD_AA\b/) == $want),
           "$pattern/$flags records whether it needs /aa fold states with PERL_FOLD_II=$simple");
    }
    my $dump = runperl(prog => q{use re qw(Debug DUMP FLAGS); qr/(??{ q(ss) })/},
                       stderr => 1);
    like($dump, qr/^r->intflags:[^\n]*\bDYNAMIC_EVAL\b/m, 'a block returns a regex');
    unlike($dump, qr/^r->intflags:[^\n]*\bPENDING_FOLD(?:_BYTES)?\b/m,
           'a returned regex does not select pending folds for its caller');

    $dump = runperl(prog => q{use re qw(Debug DUMP FLAGS); q(a) =~ /(*fc:(??{ q(a) }))/},
                    stderr => 1);
    my @flags = $dump =~ /^r->intflags:[ \t]*([^\n]*)/mg;
    is(join(',', map { /\bFOLD_CLASSES\b/ ? 1 : 0 } @flags), '0,1',
       'only the string returned in a (*fold_classes:...) gets FOLD_CLASSES');
}
my $legacy = runperl(prog => q{no re qw(nurex); use re qw(Debug DUMP FLAGS);
                             qr/(?:a(*PRUNE:X)bc|y(*PRUNE:Y)z)/}, stderr => 1);
like($legacy, qr/^r->intflags:[^\n]*\bLEGACY_NAMED_VERB\b/m,
     'the old compiler records a name that an extra trie start can reach');
for (['nurex', 1], ['the old compiler', 0]) {
    my ($name, $want) = @$_;
    my $use = $want ? 'use' : 'no';
    my $dump = runperl(prog => qq{$use re qw(nurex); use re qw(Debug DUMP FLAGS);
                                  qr/\\b(?:ab|cd)/i}, stderr => 1);
    my ($bits) = $dump =~ /^r->intflags:[ \t]*([^\n]*)/m;
    is(!!($bits =~ /\bBOUND_FIRST\b/), !!$want,
       "$name " . ($want ? 'records' : 'has no') . ' set of bytes after a boundary');
}
done_testing;
