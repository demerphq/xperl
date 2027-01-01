#!./perl

BEGIN {
    chdir 't' if -d 't';
    unshift @INC, '../lib';
}

sub encode_value {
    return '-' unless defined $_[0];
    return '[' . join(',', unpack('W*', $_[0])) . ']';
}

# The compiler is selected at process startup. Run the existing test
# driver in each child so quoting and interpolation stay in one place.
if (@ARGV && $ARGV[0] eq 'record') {
    shift;
    die "wrong compiler" if !!re::_is_iirex(qr/x/) != $ENV{PERL_IIREX};
    our $compare_captures = sub {
        my @fields = (encode_value($&), encode_value($^N), encode_value($+),
                      map { defined $_ ? $_ : '-' } @-, '/', @+);
        for my $name (sort keys %-) {
            push @fields, encode_value($name), map { encode_value($_) } @{$-{$name}};
        }
        return join ' ', @fields;
    };
    do './re/regexp.pl' or die $@ || $!;
    print "# complete\n";
    exit;
}

require './test.pl';
set_up_inc('../lib');
skip_all_if_miniperl('miniperl always uses the core engine');

use strict;
use warnings;
my @runs;
for my $mode (0, 1) {
    local $ENV{PERL_IIREX} = $mode;
    my $out = runperl(progfile => 're/iirex_compare.t', args => ['record'],
                      stderr => 1);
    die "incomplete run for compiler $mode\n" . substr($out, -500)
        unless $out =~ /# complete\s*\z/;
    my %results;
    while ($out =~ /^# result (\d+ [01]) (.*)$/mg) {
        die "duplicate result $1" if exists $results{$1};
        $results{$1} = $2;
    }
    ok(scalar keys %results, "compiler $mode returned results");
    push @runs, \%results;
}
my ($core, $tree) = @runs;
is(join(',', sort keys %$tree), join(',', sort keys %$core),
   'same cases in both runs');

# Identify known differences by pattern so inserting rows in re_tests
# cannot silently exempt an unrelated test.
open my $fh, '<', 're/re_tests' or die "re/re_tests: $!";
my (@patterns, @flags);
while (<$fh>) {
    ($patterns[$.], undef, $flags[$.]) = split /\t/;
}
close $fh;
for my $key (sort { length($a) <=> length($b) || $a cmp $b } keys %$core) {
    my ($line, $wide) = split / /, $key;
    my $pattern = $patterns[$line];
    my $expected = $core->{$key};
    my $actual = $tree->{$key};
    my $label = "re_tests $line " . ($wide ? 'upgraded' : 'original');
    # CURLYM leaves $^N at B on ACCEPT. The outer capture closes with AB.
    if ($pattern eq q{/(A(A|B(*ACCEPT)|C)+D)(E)/}) {
        my ($ab, $b) = map { encode_value($_) } qw(AB B);
        $expected =~ s/^\Q$ab $b\E /$ab $ab /;
    }
    # Marked as a TODO for the original compiler only.
    if (($flags[$line] // '') =~ /O/) {
        isnt($actual, $expected, "$label differs");
        next;
    }
    is($actual, $expected, $label);
}
done_testing();
