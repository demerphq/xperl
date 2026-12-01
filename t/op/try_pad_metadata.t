#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

# Vary the pad offset through the opcode range. Metadata must remain a
# lexical variable regardless of whether its number matches an opcode.
fresh_perl_is(<<'PERL', 'caught', {}, 'two-variable catch retains its pad metadata through cleanup');
use v5.40;
use feature 'try';
for my $padding (0 .. 600) {
    my $declarations = $padding
        ? 'my (' . join(',', map { "\$pad$_" } 1 .. $padding) . ');'
        : '';
    my $body = eval 'sub {' . $declarations . q!
        try { die "caught\n" }
        catch ($cause, $exception) {
            return $exception->has_errors && "$cause" eq "caught\n";
        }
    }!;
    die $@ unless $body;
    die "catch failed with padding $padding\n" unless $body->();
}
print 'caught';
PERL

done_testing();
