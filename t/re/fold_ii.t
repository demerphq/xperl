#!./perl

# The /ii modifier: a second 'i' is a flag of its own, carried beside /i as
# /xx is beside /x.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib', '../ext/re');
    skip_all_if_miniperl("no dynamic loading on miniperl, no re");
}

use strict;
use warnings;

use re qw(regexp_pattern);

# How a compiled pattern prints, and what regexp_pattern() says of it.
for my $case (
    [ 'i',       qr/ss/i,       '(?^i:ss)',       'i' ],
    [ 'ii',      qr/ss/ii,      '(?^ii:ss)',      'ii' ],
    [ 'iii',     qr/ss/iii,     '(?^ii:ss)',      'ii' ],
    [ 'imi',     qr/ss/imi,     '(?^mii:ss)',     'mii' ],
    [ 'iix',     qr/ss/iix,     '(?^iix:ss)',     'iix' ],
    [ 'msiixxn', qr/ss/msiixxn, '(?^msiixxn:ss)', 'msiixxn' ],
    [ 'iip',     qr/ss/iip,     '(?^pii:ss)',     'iip' ],
    [ 'iiu',     qr/ss/iiu,     '(?^uii:ss)',     'uii' ],
    [ 'iiaa',    qr/ss/iiaa,    '(?^aaii:ss)',    'aaii' ],
    [ 'msiixxnaap', qr/ss/msiixxnaap, '(?aapmsiixxn:ss)', 'aamsiixxnp' ],
) {
    my ($flags, $qr, $string, $modifiers) = @$case;

    is("$qr", $string, "qr/ss/$flags prints");
    is((regexp_pattern($qr))[1], $modifiers,
       "regexp_pattern() modifiers of qr/ss/$flags");
}

# A printed pattern gives the same pattern back.
for my $qr (qr/ss/i, qr/ss/ii, qr/ss/msiixxn) {
    my $again = eval "qr/$qr/";
    is("$again", "(?^:$qr)", "$qr interpolates with its flags");

    my $alone = qr/$qr/;
    is("$alone", "$qr", "$qr alone in a pattern keeps its flags");
}

# The flags still act once interpolated. The subject is UTF-8 because \xDF has
# no fold under /d otherwise.
{
    my $sharp_s = "a\xDF";
    utf8::upgrade($sharp_s);
    my $qr = qr/ss/ii;
    like($sharp_s, qr/a$qr/, "qr/ss/ii matches sharp s inside a pattern");
}

# Inline forms compile, and turning off 'i' turns off both.
for my $case (
    [ '(?ii)ss',            "SS", 1 ],
    [ '(?ii:ss)',           "SS", 1 ],
    [ '(?^ii:ss)',          "SS", 1 ],
    [ '(?iii:ss)',          "SS", 1 ],
    [ '(?i-i:ss)',          "SS", 0 ],
    [ '(?ii-i:ss)',         "SS", 0 ],
    [ '(?ii-ii:ss)',        "SS", 0 ],
    [ '(?ii)a(?-i:b)c',     "AbC", 1 ],
    [ '(?ii)a(?-i:b)c',     "ABC", 0 ],
    [ '(?ii)a(?^:b)c',      "ABC", 0 ],
    [ '(?i:a(?ii:b)c)d',    "ABCd", 1 ],
    [ '(?i:a(?ii:b)c)d',    "ABCD", 0 ],
) {
    my ($pattern, $subject, $expect) = @$case;

    is(scalar($subject =~ /^(?:$pattern)\z/ ? 1 : 0), $expect,
       "'$subject' against $pattern");
}

# Other operators take the modifier.
{
    my $text = "aXbx";
    is($text =~ s/x/-/iigr, "a-b-", "s///ii");
    is(join("|", split /x/ii, $text), "a|b", "split with /ii");
}

# use re '/flags'
{
    use re '/i';
    is(qr/a/ . "",   "(?^i:a)",  "use re '/i'");
    is(qr/a/i . "",  "(?^i:a)",  "one i on the operator does not add up");
    is(qr/a/ii . "", "(?^ii:a)", "/ii on the operator under use re '/i'");
}
{
    my @warnings;
    BEGIN { $SIG{__WARN__} = sub { push @warnings, @_ } }
    use re '/ii';
    BEGIN { delete $SIG{__WARN__} }

    is("@warnings", "", "use re '/ii' does not warn");
    is(qr/a/ . "",  "(?^ii:a)", "use re '/ii'");
    is(qr/a/i . "", "(?^i:a)", "one i on the operator replaces /ii");
    {
        use re '/i';
        is(qr/a/ . "", "(?^i:a)", "use re '/i' replaces /ii");
    }
    {
        no re '/i';
        is(qr/a/ . "", "(?^:a)", "no re '/i' turns off both");
    }
    {
        no re '/ii';
        is(qr/a/ . "", "(?^:a)", "no re '/ii' turns off both");
    }
    {
        use re '/x';
        is(qr/a/ . "", "(?^iix:a)", "use re '/x' adds to '/ii'");
    }
}
{
    use re '/iixx';
    is(qr/a/ . "", "(?^iixx:a)", "use re '/iixx'");
}

# B::Deparse
{
    require B::Deparse;
    my $deparse = B::Deparse->new;

    for my $case (
        [ '/ss/i',         sub { m/ss/i } ],
        [ '/ss/ii',        sub { m/ss/ii } ],
        [ 'qr/ss/iix',     sub { qr/ss/iix } ],
        [ 's/ss/t/ii',     sub { s/ss/t/ii } ],
        [ '/ss/aaii',      sub { m/ss/iiaa } ],
        [ '/ss/iin',       sub { m/ss/iin } ],
    ) {
        my ($source, $code) = @$case;
        my $text = $deparse->coderef2text($code);

        ok(index($text, "$source;") >= 0, "$source deparses")
            or diag($text);

        my $back = eval "sub $text";
        is($deparse->coderef2text($back), $text, "$source round trips");
    }
}

done_testing();
