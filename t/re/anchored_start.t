#!./perl

# A pattern anchored to the start of the string is tried at one
# position, and the matcher can turn a string down on its first
# character alone. These are the cases in which that character does
# not decide, or decides differently by encoding.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;

sub IsLowerX { "61\t7a\n" }
sub IsDig    { "30\t39\n" }

# Pattern, then pairs of string and whether it matches.
my @cases = (
    [ '^\d+$',     "123" => 1, "x1" => 0, "" => 0, "1\n" => 1, "\x{661}" => 1 ],
    [ '(?a)^\d+$', "123" => 1, "x1" => 0, "\x{661}" => 0 ],
    [ '^\w+',      "abc" => 1, " a" => 0, "_" => 1, "\x{e9}" => 'utf8', "\x{100}" => 1 ],
    [ '^\W',       " a" => 1, "a" => 0, "\x{e9}" => 'bytes', "\x{100}" => 0 ],
    [ '^\s\S',     " a" => 1, "a " => 0, "\x{a0}a" => 'utf8', "\x{85}a" => 'utf8', "\x{2028}a" => 1 ],
    [ '(?u)^\s\S', "\x{a0}a" => 1, "a" => 0 ],
    [ '^\D',       "a" => 1, "1" => 0, "\x{661}" => 0 ],

    [ '\A[0-9]{1,8}\z',      "\x{e9}12" => 0, '012' => 1 ],
    [ '\A[\x{e0}-\x{f6}]+\z', "\x{e9}" => 1, "\x{b5}\x{e9}" => 0 ],
    [ '(?u:\A\w+\z)', "\x{e9}" => 1, "\x{a0}" => 0 ],
    [ '(?u:\A\W+\z)', "\x{e9}" => 0, "\x{a0}" => 1 ],
    [ '(?d:\A\w+\z)', "\x{e9}" => 'utf8' ],

    # Classes that list their characters.
    [ '^[a-z]+:',    "http:" => 1, "Http:" => 0, ":" => 0 ],
    [ '^[^a-z]x',    "Ax" => 1, "ax" => 0, "\x{e9}x" => 1, "\x{100}x" => 1 ],
    [ '(?i)^[k-m]x', "kx" => 1, "Kx" => 1, "\x{212a}x" => 1, "jx" => 0 ],
    [ '^[\x{100}-\x{200}a]x', "ax" => 1, "\x{150}x" => 1, "bx" => 0 ],
    [ '^(inf|nan)',  "inf" => 1, "nan" => 1, "ind" => 0, "x" => 0 ],

    # A property defined at run time is not in the class's bitmap.
    [ '^\p{IsLowerX}',                 "a" => 1, "A" => 0 ],
    [ '^[\p{IsDig}\p{IsLowerX}]+$',    "a1" => 1, "A1" => 0 ],
    [ '^[^\p{IsDig}]x',                "ax" => 1, "1x" => 0 ],

    # In a UTF-8 string a folded sharp s can begin with an s.
    [ '(?i)(?d:^\x{df}+)',      "ss" => 'utf8', "\x{df}" => 1, "x" => 0 ],
    [ '(?i)(?d:^(\x{df},?)+$)', "ss" => 'utf8', "\x{df}," => 1 ],
    [ '(?i)^\x{df}x',           "ssx" => 'utf8', "SSx" => 'utf8', "\x{17f}sx" => 1, "sx" => 0 ],

    # Nothing to consume, or something else to try first.
    [ '^\d*x',      "x" => 1, "12x" => 1, "y" => 0 ],
    [ '^(?=\d)\w',  "1" => 1, "a" => 0 ],
    [ '^\bx',       "x" => 1, " x" => 0 ],
    [ '^x?\d',      "x1" => 1, "1" => 1, "y1" => 0 ],
    [ '(?m)^\d',    "a\n1" => 1, "a\nb" => 0 ],
    [ '(?s)^.x',    "\nx" => 1, "xy" => 0 ],
);

for my $case (@cases) {
    my ($source, @pairs) = @$case;
    my $rx = qr/$source/;
    my @failed;

    while (my ($string, $expect) = splice @pairs, 0, 2) {
        for my $encoding ('bytes', 'utf8') {
            my $copy = $string;
            if ($encoding eq 'utf8') { utf8::upgrade($copy) }
            elsif (!utf8::downgrade($copy, 1)) { next }

            my $want = $expect eq '1' || $expect eq $encoding ? 1 : 0;
            my $got  = $copy =~ $rx ? 1 : 0;
            push @failed, sprintf "%vd as %s: got %d", $string, $encoding, $got
                if $got != $want;
        }
    }
    is "@failed", "", "/$source/";
}

# A later start is not the start of the string.
{
    my $string = "a1";
    pos($string) = 1;
    ok $string !~ /^\d/g, 'an anchored pattern does not match from pos()';

    my $count = () = "12 34" =~ /^\d+/g;
    is $count, 1, 'and matches once under /g';

    (my $changed = "x1") =~ s/^\d//;
    is $changed, "x1", 'a substitution leaves a string it does not match';
}

# Code in front of the first character runs whether or not it matches.
{
    my $ran = 0;
    ok "x" !~ /\A(?{ ++$ran })\d+/, 'a miss behind a leading code block';
    is $ran, 1, 'runs the code block';

    $ran = 0;
    ok "x" !~ /\A(?=(?{ ++$ran }))\d+/, 'a miss behind code in a lookahead';
    is $ran, 1, 'runs that code block';

    our $REGMARK;
    local $REGMARK;
    ok "x" !~ /\A(*MARK:here)\d+/, 'a miss behind a verb';
}

{
    my $trace = fresh_perl(q{
        use re Debug => 'EXECUTE';
        my $subject = chr(utf8::unicode_to_native(0xe9)) . '12';
        die 'unexpected digit match' if $subject =~ /\A[0-9]{1,8}\z/;
    }, { stderr => 1 });
    like $trace, qr/^Start class cannot match at the anchored start$/m,
        'reject a non-ASCII byte before looking ahead for a digit';
}

done_testing();
