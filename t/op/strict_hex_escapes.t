#!./perl

# A perl built with -DPERL_STRICT_HEX_ESCAPES refuses a \x with no hex
# digit, and anything but blanks and one number between the braces of
# \x{...}. See t/opbasic/qq.t and t/lib/warnings/toke for a default build.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;
no warnings qw(digit misc);
use Config;

skip_all('needs a perl built with PERL_STRICT_HEX_ESCAPES')
    unless grep { $_ eq 'PERL_STRICT_HEX_ESCAPES' }
        Config::non_bincompat_options();

my @bad = (
    [ '\x',         'Empty \x' ],
    [ '\x{}',       'Empty \x{}' ],
    [ '\x{ }',      'Empty \x{}' ],
    [ '\xg',        'Non-hex character' ],
    [ '\x{g}',      'Non-hex character' ],
    [ '\x{6g}',     'Non-hex character' ],
    [ '\x{41 42}',  'Non-hex character' ],
);

for (@bad) {
    my ($escape, $error) = @$_;
    for my $code (qq{"a$escape"}, qq{<<"X";\na$escape\nX\n},
                  qq{(my \$x = "a") =~ tr/a/$escape/r},
                  qq{(my \$x = "a") =~ s/a/$escape/r},
                  qq{qr/a$escape/}, qq{qr/[a$escape]/})
    {
        # What follows a bare \x in a here-doc or class is not a digit
        my $expect = $escape eq '\x' && $code =~ /^<<|\[/
                     ? 'Non-hex character' : $error;
        my $name = $code =~ s/\n/\\n/gr;
        is(eval $code, undef, "$name is refused");
        like($@, qr/^\Q$expect\E/, "... and says why");
    }
}

my @good = (
    [ '\x7',       chr 7 ],
    [ '\x41',      chr 0x41 ],
    [ '\x4g',      chr(4) . 'g' ],
    [ '\x{7}',     chr 7 ],
    [ '\x{ 41 }',  chr 0x41 ],
    [ '\x{4_1}',   chr 0x41 ],
    [ '\x{100}',   chr 0x100 ],
);

for (@good) {
    my ($escape, $want) = @$_;
    is(eval qq{"$escape"}, $want, qq{"$escape" is allowed});
    ok(eval qq{\$want =~ /\\A$escape\\z/}, "/$escape/ is allowed");
}

is(eval q{'\x\x{}'}, '\\' . 'x\\' . 'x{}', 'a single-quoted string has no \x');
is(eval q{"\o{101}"}, "\101", '\o{} is not affected');

done_testing();
