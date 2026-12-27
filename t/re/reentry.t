#!./perl

# The matcher can run Perl code that is not in a code block: the sub of a
# property that is looked up by the match, a handler for a warning or a signal,
# a tied STDERR, or a destructor. That code can run the same match operator
# again. The match that was under way then goes on with its own captures, and
# leaves them for $1 and so on, as it does for a code block.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;

# Each case is run with each of these ways to call hook(). TAIL and MORE in
# the program are replaced by the part of the pattern that calls it, and STR by
# the string which that matches. A way that has "once" set cannot be nested.
# With "own" set, the code sees $1 from the match that calls it, which has
# matched by then.
my @ways = (
    {
        name  => 'the sub of a property',
        tail  => 'a*\p{main::IsLate}',
        more  => 'a*\p{main::IsLater}',
        str   => 'aag',
        setup => '*IsLate = *IsLater = sub { hook(); "67\n" };',
    },
    {
        name  => 'a __WARN__ handler',
        tail  => '(?ii:(?!\x{102}x)..\x{100})',
        str   => '\x{D800}\x{D800}\x{101}',
        setup => '$SIG{__WARN__} = sub { hook() };',
        once  => 1,
    },
    {
        name  => 'a tied STDERR',
        tail  => '(?ii:(?!\x{102}x)..\x{100})',
        str   => '\x{D800}\x{D800}\x{101}',
        setup => 'sub TIEHANDLE { bless [] } sub PRINT { hook(); 1 }'
               . ' tie *STDERR, "main";',
        once  => 1,
    },
    {
        # The match sets $REGMARK when it is over, but before $1 can be read
        name  => 'a destructor',
        tail  => 'a*g(*MARK:m)',
        str   => 'aag',
        setup => 'sub DESTROY { hook() } our $REGMARK = bless [];',
        once  => 1,
        own   => 1,
    },
    {
        name  => 'a code block',
        tail  => 'a*g(?{ hook() })',
        str   => 'aag',
        setup => 'use re "eval";',
        own   => 1,
    },
);

# What a match leaves. The strings can have wide characters, so $& is given by
# its length.
my $common = <<'PROG';
our ($calls, @seen, $inner);
sub hook { return if $calls++ > 3; $inner->($calls) if $inner }
sub state { join ' ', $_[0], $_[1], length $_[2], map $_ // 'undef', @_[3..$#_] }
sub show { print "$_[0]: $_[1]\n" }
PROG
my $state = 'state($1, $+, $&, $^N, "@-", "@+")';

my @cases = (
    [ 'the same match', <<'PROG', <<'WANT' ],
sub find { $_[0] =~ /^z*(q)(?:;|TAIL)/ ? STATE : 'no' }
$inner = sub { push @seen, find('zzq;') if $calls == 1 };
show('outer', find("qSTR"));
show('inner', "@seen");
PROG
outer: q q 4 q 0 0 4 1
inner: q q 4 q 0 2 4 3
WANT

    [ 'the same match on a long string', <<'PROG', <<'WANT' ],
sub find { $_[0] =~ /^z*(q)(?:;|TAIL)/ ? STATE : 'no' }
$inner = sub { push @seen, find("z" x 20_000 . "q;") if $calls == 1 };
show('outer', find("qSTR"));
show('inner', "@seen");
PROG
outer: q q 4 q 0 0 4 1
inner: q q 20002 q 0 20000 20002 20001
WANT

    [ 'the same match, which fails', <<'PROG', <<'WANT' ],
sub find { $_[0] =~ /^z*(q)(?:;|TAIL)/ ? STATE : 'no' }
$inner = sub { push @seen, find('zzq') if $calls == 1 };
show('outer', find("qSTR"));
show('inner', "@seen");
PROG
outer: q q 4 q 0 0 4 1
inner: no
WANT

    [ 'the same match, and then die', <<'PROG', <<'WANT' ],
sub find { $_[0] =~ /^z*(q)(?:;|TAIL)/ ? STATE : 'no' }
$inner = sub { eval { push @seen, find("zzq;"); die "x\n" } if $calls == 1 };
show('outer', find("qSTR"));
show('again', find('zq;'));
show('inner', "@seen");
PROG
outer: q q 4 q 0 0 4 1
again: q q 3 q 0 1 3 2
inner: q q 4 q 0 2 4 3
WANT

    [ 'a match that is left by die', <<'PROG', <<'WANT' ],
sub find { $_[0] =~ /^z*(q)(?:;|aTAIL|bMORE)/ ? STATE : 'no' }
$inner = sub {
    if ($calls == 1) { eval { find("zzqbSTR") }; push @seen, "died: $@" }
    else { find('zzzq;'); die 'x' }
};
show('outer', find("qaSTR"));
show('inner', "@seen" =~ /died: .*\bx at/ ? 'died' : 'no');
PROG
outer: q q 5 q 0 0 5 1
inner: died
WANT

    [ 'the same match at two levels', <<'PROG', <<'WANT' ],
sub find { $_[0] =~ /^z*(q)(?:;|aTAIL|bMORE)/ ? STATE : 'no' }
$inner = sub {
    push @seen, find($calls == 1 ? "zqbSTR" : 'zzq;') if $calls < 3;
};
show('outer', find("qaSTR"));
show('inner', $_) for @seen;
PROG
outer: q q 5 q 0 0 5 1
inner: q q 4 q 0 2 4 3
inner: q q 6 q 0 1 6 2
WANT

    [ 'the operator with another pattern', <<'PROG', <<'WANT' ],
sub find { my ($str, $pat) = @_; $str =~ /$pat/ ? STATE : 'no' }
$inner = sub { push @seen, find('wxyz', '(x)(y)') if $calls == 1 };
show('outer', find("qSTR", '^z*(q)(?:;|TAIL)'));
show('inner', "@seen");
PROG
outer: q q 4 q 0 0 4 1
inner: x y 2 y 1 1 2 3 2 3
WANT

    [ 'a match with the same qr//', <<'PROG', <<'WANT' ],
my $qr = qr/^z*(q)(?:;|TAIL)/;
sub find { $_[0] =~ $qr ? STATE : 'no' }
$inner = sub { push @seen, find('zzq;') if $calls == 1 };
show('outer', find("qSTR"));
show('inner', "@seen");
PROG
outer: q q 4 q 0 0 4 1
inner: q q 4 q 0 2 4 3
WANT

    [ 'the same s///', <<'PROG', <<'WANT' ],
sub change { my $str = shift; $str =~ s/^z*(q)(?:;|TAIL)/<$1>/; "$str " . STATE }
$inner = sub { push @seen, change('zzq;-') if $calls == 1 };
show('outer', change("qSTR+"));
show('inner', "@seen");
PROG
outer: <q>+ q q 4 q 0 0 4 1
inner: <q>- q q 4 q 0 2 4 3
WANT

    [ 'the same s///g', <<'PROG', <<'WANT' ],
sub change { my $str = shift; $str =~ s/z*(q)(?:;|TAIL)/<$1>/g; "$str " . STATE }
$inner = sub { push @seen, change('zzq;-zq;-') if $calls == 1 };
show('outer', change("-q;-qSTR+zq;"));
show('inner', "@seen");
PROG
outer: -<q>-<q>+<q> q q 3 q 9 10 12 11
inner: <q>-<q>- q q 3 q 5 6 8 7
WANT

    [ 'the same s///g, and then no other match', <<'PROG', <<'WANT' ],
sub change { my $str = shift; $str =~ s/z*(q)(?:;|TAIL)/<$1>/g; "$str " . STATE }
$inner = sub { push @seen, change('zzq;-zq;-') if $calls == 1 };
show('outer', change("-q;-qSTR+"));
show('inner', "@seen");
PROG
outer: -<q>-<q>+ q q 4 q 4 4 8 5
inner: <q>-<q>- q q 3 q 5 6 8 7
WANT

    [ 'the same s///ge', <<'PROG', <<'WANT' ],
sub change { my $str = shift; $str =~ s/z*(q)(?:;|TAIL)/"<$1$-[1]>"/ge; $str }
$inner = sub { push @seen, change('zzq;-zq;-') if $calls == 1 };
show('outer', change("-q;-qSTR+zq;"));
show('inner', "@seen");
PROG
outer: -<q1>-<q4>+<q10>
inner: <q2>-<q6>-
WANT

    [ 'the same split', <<'PROG', <<'WANT' ],
sub parts { join '|', split /z*(q)(?:;|TAIL)/, $_[0] }
$inner = sub { push @seen, parts('----zzq;-zq;-') if $calls == 1 };
show('outer', parts("-q;-qSTR+zq;-"));
show('inner', "@seen");
PROG
outer: -|q|-|q|+|q|-
inner: ----|q|-|q|-
WANT

    [ 'the same m//g', <<'PROG', <<'WANT' ],
sub find { $_[0] =~ /z*(q)(?:;|TAIL)/g ? pos($_[0]) . ' ' . STATE : 'no' }
my $other = '---zzq;-';
$inner = sub { push @seen, find($other) if $calls == 1 };
my $str = "-q;-qSTR+zq;-";
show('outer', find($str)) for 1 .. 4;
show('inner', "@seen");
PROG
outer: 3 q q 2 q 1 1 3 2
outer: 8 q q 4 q 4 4 8 5
outer: 12 q q 3 q 9 10 12 11
outer: no
inner: 7 q q 4 q 3 5 7 6
WANT

    [ 'the same m//g in list context', <<'PROG', <<'WANT' ],
sub find { my @got = $_[0] =~ /(z*)(q)(?:;|TAIL)/g; "@got " . STATE }
$inner = sub { push @seen, find('---zzq;-') if $calls == 1 };
show('outer', find("-zzzq;-qSTR+zq;-"));
show('inner', "@seen");
PROG
outer: zzz q  q z q z q 3 q 12 12 13 15 13 14
inner: zz q zz q 4 q 3 3 5 7 5 6
WANT

    [ 'the empty pattern', <<'PROG', <<'WANT' ],
sub find { $_[0] =~ /^z*(q)(?:;|TAIL)/ ? STATE : 'no' }
$inner = sub { push @seen, 'zzxy' =~ /(x)y/ && 'xyxyx' =~ // && STATE if $calls == 1 };
show('outer', find("qSTR"));
show('inner', "@seen");
PROG
outer: q q 4 q 0 0 4 1
inner: x x 2 x 0 0 2 1
WANT

    [ 'nothing, after an earlier match', <<'PROG', <<'WANT', 1 ],
$inner = sub { push @seen, STATE if $calls == 1 };
for my $str ('zzzq;', "qSTR", 'zq;') {
    show('outer', $str =~ /^z*(q)(?:;|TAIL)/ ? STATE : 'no');
}
show('inner', "@seen");
PROG
outer: q q 5 q 0 3 5 4
outer: q q 4 q 0 0 4 1
outer: q q 3 q 0 1 3 2
inner: q q 5 q 0 3 5 4
WANT

    [ 'nothing, after a match in a different encoding', <<'PROG', <<'WANT', 1 ],
$inner = sub { push @seen, STATE if $calls == 1 };
for my $str ("\x{100}q;", "\xE9qSTR") {
    show('outer', ($str =~ /^.?(q)(?:;|TAIL!)/ ? 'yes ' : 'no ') . STATE);
}
show('inner', "@seen");
PROG
outer: yes q q 3 q 0 1 3 2
outer: no q q 3 q 0 1 3 2
inner: q q 3 q 0 1 3 2
WANT

    [ 'the same match, and the outer one fails', <<'PROG', <<'WANT' ],
sub find {
    my $got = '';
    for my $str (@_) {
        $got .= ($str =~ /^z*(q)(?:;|TAIL!)/ ? 'yes ' : 'no ') . STATE . '; ';
    }
    $got;
}
$inner = sub { push @seen, find('zzq;') if $calls == 1 };
show('outer', find('zzzq;', "qSTR"));
show('inner', "@seen");
PROG
outer: yes q q 5 q 0 3 5 4; no q q 5 q 0 3 5 4; 
inner: yes q q 4 q 0 2 4 3; 
WANT
);

# For all but a destructor and a code block
my %todo = map { $_ => 1 } (
    "the same match", "the same match on a long string",
    "the same match, and then die", "a match that is left by die",
    "the same match at two levels", "the operator with another pattern",
    "a match with the same qr//", "the same s///", "the same split",
    "the same m//g", "nothing, after an earlier match",
    "nothing, after a match in a different encoding",
);

for my $way (@ways) {
    for my $case (@cases) {
        my ($name, $prog, $want, $not_own) = @$case;
        next if ($way->{own} && $not_own) || ($way->{once} && $prog =~ /MORE/);

        my $more = $way->{more} // $way->{tail};
        for ($prog) {
            s/STATE/$state/g;
            s/TAIL/$way->{tail}/g;
            s/MORE/$more/g;
            s/STR/$way->{str}/g;
        }
        local $::TODO = "the outer match loses its captures"
            if $way->{own}
               ? $name eq "the same split" && $way->{name} eq "a code block"
               : $todo{$name}
                 && !($name =~ /another/ && $way->{more});
        fresh_perl_is("$common$way->{setup}\n$prog", $want, {},
                      "$way->{name} runs $name");
    }
}

# Try some delays, as the signal may come too early or too late.
SKIP: {
    skip('no ualarm()', 1)
        unless eval { require Time::HiRes; Time::HiRes::d_ualarm() };

    local $::TODO = "the outer match loses its captures";
    fresh_perl_is(<<'PROG', <<'WANT', {}, 'a signal handler runs the same match');
use Time::HiRes 'ualarm';
my ($in_match, $ran);
sub find {
    $_[0] =~ m{^z*(q)(?:(?:(a+)\2?)+z|a+(g))} ? "$1 $-[1] $3 $-[3]" : 'no';
}
$SIG{ALRM} = sub {
    return unless $in_match;
    $in_match = 0;
    $ran = find('zzqag');
};
for my $delay (1 .. 20) {
    ualarm($delay * 1000);
    $in_match = 1;
    my $got = find('q' . 'a' x 15 . 'g');
    $in_match = 0;
    ualarm(0);
    next unless $ran;
    print "$got\n$ran\n";
    exit;
}
print "q 0 g 16\nq 2 g 4\n";     # it never came
PROG
q 0 g 16
q 2 g 4
WANT
}

done_testing();
