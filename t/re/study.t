#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;

my @bodies = (
    'a?b?', '[ab]?\\d?', '(?:a?|b?)',
    '(?:\\x{100}|\\x{101})?', '(?=a?)a?', '(?>a?)b?',
    '\\w?\\s?', '[^a]?a?', '(?:a{0,2})?', '(?i:a?)',
);
my @subjects = ('', 'a', 'b', 'ab', 'ba', 'aaa', 'bbb', 'aba',
                'ababab', '1 a', 'AAa', "\x{100}\x{101}", 'zaabz');

for my $body (@bodies) {
    my $expanded = qr/(?:$body)(?:$body)(?:$body)/;
    my @sources = (
        "($body)(?1)(?1)",
        "(?(DEFINE)(?<part>$body))(?&part)(?&part)(?&part)",
        "(?(DEFINE)(?<part>$body)(?<pair>(?&part)(?&part)))"
            . '(?&pair)(?&part)',
        "(?>(?:$body)(?:$body)(?:$body))",
    );
    for my $source (@sources) {
        my $re = qr/$source/;
        for my $s (@subjects) {
            my $expected = $s =~ $expanded ? "$-[0]:$+[0]" : '-';
            my $got = $s =~ $re ? "$-[0]:$+[0]" : '-';
            is($got, $expected, "study start class for $source");
        }
    }
}

{
    my $source = '(?1)((?<=a{256})b)';
    eval { qr/$source/ };
    like($@, qr/Lookbehind longer than/, 'study can fail inside a subpattern call');
    my $re = qr/(a?b?)(?1)/;
    ok('ab' =~ $re, 'compile and match after unwinding a failed study');
}

{
    my $body = 'a?' x 1000;
    my $source = "($body)" . '(?1)' x 1000;
    my $re = qr/$source/;
    ok('a' =~ $re, 'study a quantified group with many subpattern calls');
}

done_testing();
