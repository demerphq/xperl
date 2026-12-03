#!./perl -w

# An encoding layer above :crlf, which hands out its buffer one translated
# line at a time.

BEGIN {
    unless (eval { require Encode } ) {
        print "1..0 # Skip: not Encode\n";
        exit 0;
    }
    if (ord("A") == 193) {
        print "1..0 # Skip: EBCDIC\n";
        exit 0;
    }
}

use strict;
use Test::More;

my $file = "crlf$$";
END { 1 while unlink $file }

# Lines of varying length put multibyte characters and CRLF pairs on every
# offset of the lower layer's buffer boundary.
for my $ending ("\r\n", "\n", "mixed") {
    my @lines = map {
        my $end = $ending eq 'mixed' ? ($_ % 3 ? "\r\n" : "\n") : $ending;
        ('p' x ($_ % 5)) . ("\x{20ac}" x (1 + $_ % 4)) . $end
    } 1 .. 3000;
    open my $out, '>:raw:encoding(UTF-8)', $file or die "$file: $!";
    print {$out} @lines;
    close $out or die "$file: $!";

    open my $in, '<:crlf:encoding(UTF-8)', $file or die "$file: $!";
    my ($position, $wrong_line, $wrong_tell) = (0, 0, 0);
    for my $line (@lines) {
        (my $want = $line) =~ s/\r\n/\n/;
        my $got = <$in>;
        $wrong_line++ unless defined $got && $got eq $want;
        utf8::encode(my $raw = $line);
        $position += length $raw;
        $wrong_tell++ unless tell($in) == $position;
    }
    is($wrong_line, 0, "lines with '\Q$ending\E' endings decode intact");
    is($wrong_tell, 0, "tell is exact after each line with '\Q$ending\E' endings");
    ok(!defined <$in>, "no data follows the last line with '\Q$ending\E' endings");
    close $in;
}

{
    # Decoding each line separately makes reading many times slower, as
    # every decode is a method call.
    open my $out, '>:raw', $file or die "$file: $!";
    print {$out} "line\r\n" x 2000;
    close $out or die "$file: $!";
    my $calls = 0;
    no warnings 'redefine';
    my $decode = \&Encode::utf8::decode;
    local *Encode::utf8::decode = sub { $calls++; goto &$decode };
    open my $in, '<:crlf:encoding(UTF-8)', $file or die "$file: $!";
    my $count = () = <$in>;
    is($count, 2000, 'read every line');
    cmp_ok($calls, '<', 100, 'lines held by :crlf are decoded together');
}

done_testing();
