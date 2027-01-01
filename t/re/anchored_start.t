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

my ($latin_e, $micro, $nbsp) = map { chr utf8::unicode_to_native($_) } 0xe9, 0xb5, 0xa0;

# Pattern, then pairs of string and whether it matches.
my @cases = (
    [ '^\d+$',     "123" => 1, "x1" => 0, "" => 0, "1\n" => 1, "\x{661}" => 1 ],
    [ '(?a)^\d+$', "123" => 1, "x1" => 0, "\x{661}" => 0 ],
    [ '^\w+',      "abc" => 1, " a" => 0, "_" => 1, "\x{e9}" => 'utf8', "\x{100}" => 1 ],
    [ '^\W',       " a" => 1, "a" => 0, "\x{e9}" => 'bytes', "\x{100}" => 0 ],
    [ '^\s\S',     " a" => 1, "a " => 0, "\x{a0}a" => 'utf8', "\x{85}a" => 'utf8', "\x{2028}a" => 1 ],
    [ '(?u)^\s\S', "\x{a0}a" => 1, "a" => 0 ],
    [ '^\D',       "a" => 1, "1" => 0, "\x{661}" => 0 ],

    [ '\A[0-9]{1,8}\z', $latin_e . '12' => 0, '012' => 1 ],
    [ '\A[\N{U+00E0}-\N{U+00F6}]+\z', $latin_e => 1, $micro . $latin_e => 0 ],
    [ '(?u:\A\w+\z)', $latin_e => 1, $nbsp => 0 ],
    [ '(?u:\A\W+\z)', $latin_e => 0, $nbsp => 1 ],
    [ '(?d:\A\w+\z)', $latin_e => 'utf8' ],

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

{
    my $trace = fresh_perl(q{
        use re Debug => 'EXECUTE';
        my $subject = "ordinary text\n=cut";
        die 'unexpected anchored match' if $subject =~ /^=cut/;
        die 'missing multiline match' unless $subject =~ /^=cut/m;
        utf8::upgrade($subject);
        die 'unexpected anchored match' if $subject =~ /^=[a-z]+/;
    }, { stderr => 1 });
    is scalar(() = $trace =~ /^Literal cannot match at the anchored start$/mg),
        2, 'reject a wrong literal prefix only at an absolute start';
    unlike $trace, qr/unexpected anchored match|missing multiline match/,
        'preserve the anchored and multiline match results';
}

# pp_match() turns a string down by its first byte when the pattern is
# an absolute anchor and then a literal. The groups below check that a
# match rejected there leaves the same things behind as any other miss.

for my $case (
    [ '^=cut',         "=cut" => 1, "=cu" => 0, "xcut" => 0, "\n=cut" => 0, "" => 0 ],
    [ '\A=[a-z]+',     "=ab" => 1, "x=ab" => 0, "" => 0 ],
    [ '^(?:=)c',       "=c" => 1, "c=c" => 0 ],
    [ '(?m)^=cut',     "x\n=cut" => 1, "x=cut" => 0 ],
    [ '^x|y',          "ay" => 1, "xa" => 1, "a" => 0 ],
    [ '^x?y',          "y" => 1, "xy" => 1, "ay" => 0 ],
    [ '(?i)^=a',       "=A" => 1, "a=a" => 0 ],
    [ '(?i)^x',        "X" => 1, "ax" => 0 ],
    [ "^\0a",          "\0a" => 1, "a\0a" => 0, "" => 0 ],
    [ '^(=cut)',       "=cut" => 1, "xcut" => 0 ],
    [ "^=$latin_e",    "=$latin_e" => 1, "x$latin_e" => 0 ],
    [ "^$latin_e",     $latin_e => 1, "x" => 0, "\x{100}" => 0 ],
    [ "^=\x{100}",     "=\x{100}" => 1, "x\x{100}" => 0, "=" => 0 ],
) {
    my ($source, @pairs) = @$case;
    utf8::upgrade(my $upgraded = $source);
    my @regexps = (qr/$source/, qr/$upgraded/);
    my @failed;

    while (my ($string, $expect) = splice @pairs, 0, 2) {
        for my $encoding ('bytes', 'utf8') {
            my $copy = $string;
            if ($encoding eq 'utf8') { utf8::upgrade($copy) }
            elsif (!utf8::downgrade($copy, 1)) { next }

            for my $i (0, 1) {
                my $scalar = $copy =~ $regexps[$i] ? 1 : 0;
                my @list   = $copy =~ $regexps[$i];
                push @failed, sprintf "%vd as %s, regexp %d", $string, $encoding, $i
                    if $scalar != $expect || (@list ? 1 : 0) != $expect;
            }
        }
    }
    is "@failed", "", sprintf "first byte of /%s/", $source =~ s/([^ -~])/sprintf '\x{%x}', ord $1/ger;
}

# Captures of the last successful match, from another regexp and then
# from the regexp that misses.
{
    ok "abc" =~ /(b)(?<last>c)/, 'a match to remember';
    ok "x=y" !~ /^=y/, 'a miss on the first byte';
    is "$1$2$+{last}|$`|$&|$'|@-|@+", "bcc|a|bc||1 1 2|3 2 3",
        'keeps the captures of another regexp';

    my @seen;
    my @strings = ("=one", "two", "\x{100}", "", "=three");
    my $i = 0;
  AGAIN:
    my $hit = $strings[$i] =~ /^=(\w+)/ ? 1 : 0;
    push @seen, "$hit:$1:$&:@-:@+";
    goto AGAIN if ++$i < @strings;
    is "@seen", join(" ", ("1:one:=one:0 1:4 4", ("0:one:=one:0 1:4 4") x 3,
                           "1:three:=three:0 1:6 6")),
        'a miss keeps the captures of the same regexp';
}

# pos() after a miss, with and without /c.
for my $start (undef, 0, 1) {
    my $name = defined $start ? "pos() at $start" : "no pos()";

    my $string = "x=cut";
    pos($string) = $start;
    ok $string !~ /^=cut/g, "//g misses with $name";
    is pos($string), undef, '... and resets pos()';

    pos($string) = $start;
    ok $string !~ /^=cut/gc, "//gc misses with $name";
    is pos($string), $start, '... and keeps pos()';

    pos($string) = $start;
    ok $string !~ /^=cut/, "a match without //g misses with $name";
    is pos($string), $start, '... and keeps pos()';

    pos($string) = $start;
    my @list = $string =~ /^=cut/g;
    is scalar @list, 0, "//g in list context finds nothing with $name";
    is pos($string), undef, '... and resets pos()';
}

{
    my $string = "=cut";
    ok $string =~ /^=/g, '//g matches at the start';
    ok $string !~ /^=/gc, '... and not at pos()';
    is pos($string), 1, '... which //gc keeps';

    my $count = () = "x=" =~ /^=/g;
    is $count, 0, 'counting the matches of a miss';
}

# A miss does not use up m?? or change what an empty pattern repeats.
{
    my @hits;
    for my $string ("ax", "xa", "xb") {
        push @hits, $string =~ m?^x? ? 1 : 0;
    }
    is "@hits", "0 1 0", 'm?? matches once, after a miss';

    @hits = ();
    for my $string ("ax", "xa", "xb") {
        push @hits, $string =~ m?^x? ? 1 : 0;
        reset;
    }
    is "@hits", "0 1 1", 'reset lets it match again';

    ok "=cut" =~ /^=/, 'a match for the empty pattern to repeat';
    ok "x=cut" !~ /^x=y/, '... and a miss after it';
    ok "x=cut" !~ //, 'the empty pattern misses on the first byte';
    ok "=x" =~ //, '... and still repeats the last match';
}

{
    my ($string, @kinds) = ("==x");
    while ($string =~ /^=/) { $string = substr $string, 1 }
    is $string, "x", 'a loop ends at the first miss';

    for my $line ("=cut", "#x", "", "text") {
        if    ($line =~ /^=/) { push @kinds, "pod" }
        elsif ($line =~ /^#/) { push @kinds, "comment" }
        else                  { push @kinds, "other" }
    }
    is "@kinds", "pod comment other other", 'a chain of anchored matches';
}

# A miss still warns about the string.
{
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my $undef;
    ok $undef !~ /^=/, 'an undefined string misses';
    is scalar @warnings, 1, '... and warns once';
}

SKIP: {
    require Config;
    skip 'no taint support', 1 unless $Config::Config{taint_support};
    my $got = fresh_perl(q{
        use re 'taint';
        my $taint = substr $^X, 0, 0;
        sub tainted { local $@; !eval { no warnings; eval "#" . substr $_[0], 0, 0; 1 } }

        my @strings = ("=one$taint", "two", "x$taint");
        my $i = 0;
      AGAIN:
        my $hit = $strings[$i] =~ /^=(\w+)/ ? 1 : 0;
        my $got = $1;
        print "$hit:$got:", tainted($got) ? 1 : 0, "\n";
        goto AGAIN if ++$i < @strings;

        "two" =~ /^(\w+)/;
        $strings[2] =~ /^=(\w+)/;
        print tainted($1) ? 1 : 0, "\n";
    }, { switches => ['-T'], stderr => 1 });
    is $got, "1:one:1\n0:one:1\n0:one:1\n0", 'a miss leaves the taint of $1 alone';
}

SKIP: {
    my @kinds = qw(POSIXA POSIXD POSIXU NPOSIXU ANYOF ANYOFM ANYOFR ANYOFRb);
    skip 'the expected start-class opcodes are for ASCII builds', scalar @kinds
        if ord('A') != 65;
    my $trace = fresh_perl(q{
        use re 'iirex', 'optimization';
        use re Debug => 'EXECUTE';
        my $e = chr utf8::unicode_to_native(0xe9);
        my $nbsp = chr utf8::unicode_to_native(0xa0);
        my $micro = chr utf8::unicode_to_native(0xb5);
        my @cases = (
            [ qr/\A(?a:\d){1,8}\z/, $e . '12' ],
            [ qr/\A(?d:\w)+\z/, $e . 'a' ],
            [ qr/\A(?u:\w)+\z/, $nbsp . 'a' ],
            [ qr/\A(?u:\W)+\z/, $e . '!' ],
            [ qr/\A[ace]+\z/, $e . 'ace' ],
            [ qr/\A[d-g]+\z/, $e . 'd' ],
            [ qr/\A[h-m]+\z/, $e . 'h' ],
            [ qr/\A[\x{e0}-\x{f6}]+\z/, $micro . $e ],
        );
        for my $case (@cases) {
            my ($rx, $subject) = @$case;
            my $start = optimization($rx)->{stclass} // 'none';
            my $bracket = index($start, '[');
            $start = substr($start, 0, $bracket) if $bracket >= 0;
            print STDERR "Checking $start\n";
            die 'unexpected match' if $subject =~ $rx;
        }
    }, { stderr => 1 });
    for my $kind (@kinds) {
        like $trace,
            qr/^Checking \Q$kind\E\n(?:(?!^Checking ).*\n)*^Start class cannot match at the anchored start$/m,
            "$kind rejects at the anchored start";
    }
}

done_testing();
