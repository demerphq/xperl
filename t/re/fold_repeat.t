#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_unicode_tables();
}

use strict;
use warnings;
use feature qw(fc unicode_strings);

# Group the single-character folds by their common result. Include the
# result itself, since it is usually absent from the mapping.
sub fold_classes {
    require Unicode::UCD;
    my @ranges = Unicode::UCD::prop_invlist('Changes_When_Casefolded');
    my %classes;
    while (@ranges) {
        my ($start, $end) = splice @ranges, 0, 2;
        for my $cp ($start .. $end - 1) {
            my $c = chr $cp;
            my $fold = fc $c;
            next unless length($fold) == 1;
            $classes{$fold}{$c} = $classes{$fold}{$fold} = 1;
        }
    }
    return map { $classes{$_} } sort keys %classes;
}

# In #25082, each byte was accepted if it occurred at that position in
# any partner. Form every such byte string, including mixtures of three
# or more partners, and keep the ones that encode a character.
sub mix_bytes {
    my (@words) = @_;
    my @mixes = ('');
    for my $i (0 .. length($words[0]) - 1) {
        my %bytes = map { substr($_, $i, 1) => 1 } @words;
        my @next;
        for my $prefix (@mixes) {
            push @next, map { $prefix . $_ } sort keys %bytes;
        }
        @mixes = @next;
    }
    return grep { utf8::decode($_) && length($_) == 1 } @mixes;
}

# An optional repeat must stop before a false partner. A plus must do
# the same after consuming a true partner. Check the end offset so that
# an empty match and a match consuming the wrong character differ.
sub check_repeats {
    my $negatives = 0;
    for my $class (fold_classes()) {
        my @partners = sort keys %$class;
        my %by_width;
        for my $c (@partners) {
            my $bytes = $c;
            utf8::encode($bytes);
            push @{$by_width{length $bytes}}, $bytes;
        }
        for my $width (sort keys %by_width) {
            my $words = $by_width{$width};
            next if @$words < 2;
            my @mixed = grep { fc($_) ne fc($partners[0]) } mix_bytes(@$words);
            next unless @mixed;
            for my $bytes (@$words) {
                my $c = $bytes;
                utf8::decode($c);
                my $literal = quotemeta $c;
                for my $q ('*', '?', '{0,3}', '+') {
                    my $rx = qr/\A$literal$q/iu;
                    for my $other (@partners, @mixed) {
                        my $true = fc($other) eq fc($c);
                        my $subject = $q eq '+' ? $c . $other : $other;
                        utf8::upgrade($subject);
                        my $want = ($q eq '+') + $true;
                        my $got = $subject =~ $rx ? $+[0] : -1;
                        die sprintf("U+%04X%s with U+%04X: expected %d, got %d\n",
                                    utf8::native_to_unicode(ord $c), $q,
                                    utf8::native_to_unicode(ord $other), $want, $got)
                            unless $got == $want;
                    }
                }
                $negatives += @mixed;
            }
        }
    }
    die "no mixed-byte fold pairs\n" unless $negatives;
    print "checked $negatives mixed-byte pairs\n";
}

# Start a fresh interpreter for each combination of compiler and folding
# rules. The patterns themselves use ordinary Perl 5 Unicode folding.
if (@ARGV && $ARGV[0] eq 'check') {
    check_repeats();
    exit;
}
for my $compiler (0, 1) {
    for my $fold (0, 1) {
        local $ENV{PERL_NUREX} = $compiler;
        local $ENV{PERL_FOLD_II} = $fold;
        my $out = runperl(progfile => 're/fold_repeat.t', args => ['check'],
                          stderr => 1);
        like($out, qr/\Achecked [1-9][0-9]* mixed-byte pairs\s*\z/,
             "caseless repeats consume whole partners (compiler $compiler, fold $fold)");
    }
}
done_testing();
