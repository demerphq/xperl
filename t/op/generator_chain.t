#!./perl

# A generator which calls another from its own body does not start a nested
# run loop for it. The caller's loop enters the callee and returns to the
# caller when it yields, ends or dies. Nothing about that should be visible
# from Perl, apart from the depth it allows.

use strict;
use warnings;
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

plan(tests => 27);

use generator;
use experimental qw(defer);
no warnings q(experimental::builtin);

# Contexts and values.
{
    my $inner = gen { yield 1, 2; yield 3, 4; yield 5, 6; return 7, 8 };
    my $outer = gen {
        my $scalar = $inner->();
        my @list   = $inner->();
        $inner->();
        my @final  = $inner->();
        my @after  = $inner->();
        yield "scalar=$scalar list=@list final=@final after=" . scalar(@after);
    };
    is(scalar $outer->(), 'scalar=1 list=3 4 final=7 8 after=0',
        'a called generator returns its values in the context of each call');
    ok($inner->completed, 'the called generator completed');
}

{
    my $inner = gen { yield wantarray ? 'list' : defined wantarray ? 'scalar' : 'void' for 1 .. 3 };
    my $outer = gen {
        my @in_list = $inner->();
        my $in_scalar = $inner->();
        yield "@in_list $in_scalar";
    };
    is(scalar $outer->(), 'list scalar', 'wantarray in the callee follows each call');
}

{
    my $inner = gen ($first) { my $reply = yield "first=$first"; return "reply=$reply" };
    my $outer = gen {
        my $question = $inner->('A');
        my $answer = $inner->('B');
        yield "$question $answer";
    };
    is(scalar $outer->(), 'first=A reply=B',
        'arguments reach the signature and then the suspended yield');
}

{
    my $outer = gen { my $value = (gen { yield 'temporary' })->(); yield $value };
    is(scalar $outer->(), 'temporary',
        'a generator with no other reference survives its own call');
}

# A callee keeps its place, whoever calls it next.
{
    my $inner = gen { yield 'one'; yield 'two'; yield 'three' };
    my $outer = gen { yield 'outer:' . $inner->(); yield 'outer:' . $inner->() };
    is(scalar $outer->(), 'outer:one', 'the first value comes through the caller');
    is(scalar $inner->(), 'two', 'the callee can then be called from outside a generator');
    is(scalar $outer->(), 'outer:three', 'and again from the generator');
}

{
    my $deepest = gen { yield "deep$_" for 1 .. 2 };
    my $middle = gen {
        while (1) {
            my $value = $deepest->();
            last if $deepest->exhausted;
            yield "middle($value)";
        }
    };
    my $top = gen {
        while (1) {
            my $value = $middle->();
            last if $middle->exhausted;
            yield "top($value)";
        }
    };
    my @seen;
    while (1) {
        my @values = $top->();
        last if $top->exhausted;
        push @seen, @values;
    }
    is("@seen", 'top(middle(deep1)) top(middle(deep2))',
        'values pass up through three generators');
}

# What belongs to each generator stays with it.
{
    our $shared = 'outside';
    my $inner = gen { yield $shared; local $shared = 'inner'; yield $shared; yield $shared };
    my $outer = gen {
        local $shared = 'outer';
        my $seen_by_inner = $inner->();
        $inner->();
        yield "inner saw $seen_by_inner, outer sees $shared, inner keeps " . $inner->();
    };
    is(scalar $outer->(), 'inner saw outer, outer sees outer, inner keeps inner',
        'a local is seen by a callee and a parked callee keeps its own');
    is($shared, 'outside', 'neither local outlives its generator');
}

{
    my $inner = gen { $_ = 'inner topic'; 'inner' =~ /(inn)/; yield "$_/$1/@_" };
    my $outer = gen {
        $_ = 'outer topic';
        'outer' =~ /(out)/;
        my $from_inner = $inner->('x', 'y');
        yield "$from_inner | $_/$1";
    };
    is(scalar $outer->(), 'inner topic/inn/x y | outer topic/out',
        'the topic, the arguments and the regex captures are per generator');
}

# Errors.
{
    my $inner = gen { yield 1; die "inner died\n" };
    my $outer = gen {
        $inner->();
        my $ok = eval { $inner->(); 1 };
        my $error = $@;
        yield $ok ? 'no error' : "caught: $error";
        yield 'carried on';
    };
    is(scalar $outer->(), "caught: inner died\n", 'a caller can catch the error of a generator it called');
    ok($inner->failed, 'that generator has failed');
    is(scalar $outer->(), 'carried on', 'the caller carries on afterwards');
}

{
    my $inner = gen { die "inner died\n" };
    my $middle = gen { $inner->(); yield 'not reached' };
    my $outer = gen { $middle->(); yield 'not reached' };
    ok(!eval { $outer->(); 1 }, 'an error nobody catches reaches the first caller');
    is($@, "inner died\n", 'it is the original error');
    ok($inner->failed && $middle->failed && $outer->failed,
        'every generator it passed through has failed');
}

{
    my $inner = gen { eval { die "recovered\n" }; yield "inner caught: $@" };
    my $outer = gen { yield scalar $inner->() };
    is(scalar $outer->(), "inner caught: recovered\n", 'a callee can catch its own error');
}

{
    my $outer;
    my $inner = gen { $outer->(); yield 'not reached' };
    $outer = gen { yield eval { $inner->(); 1 } ? 'no error' : 'refused' };
    is(scalar $outer->(), 'refused', 'a generator cannot call one which is waiting for it');
    undef $outer;
}

# Calls which do not come straight from the caller's loop still work. They
# resume the callee in a nested loop, as before.
{
    my $inner = gen { yield $_ for 1 .. 9 };
    my $outer = gen {
        my @sorted = sort { $inner->(); $a <=> $b } 3, 1, 2;
        yield "@sorted next=" . $inner->();
    };
    like(scalar $outer->(), qr/\A1 2 3 next=\d\z/, 'a generator called from a sort block');
}

{
    my $inner = gen { yield "args=@_" };
    sub jump_to_inner { goto &$inner }
    my $outer = gen { yield scalar jump_to_inner('x') };
    is(scalar $outer->(), 'args=x', 'a generator reached with goto');
}

{
    my $inner = gen { yield $_ * 10 for 1 .. 3 };
    my $outer = gen { my @seen; push @seen, $_ for builtin::iter($inner); yield "@seen" };
    is(scalar $outer->(), '10 20 30', 'a generator consumed with iter');
}

# Cleanup.
{
    my @steps;
    my $outer = gen {
        my $inner = gen { defer { push @steps, 'inner cleanup' } yield 1; yield 2 };
        $inner->();
        yield 'parked';
    };
    $outer->();
    undef $outer;
    is("@steps", 'inner cleanup', 'abandoning the caller unwinds a parked callee');
}

# Each level used to need C stack for its own resume, so this depth
# overflowed it.
fresh_perl_is(<<'PERL', '20000', {}, 'generators can call each other to a great depth');
use feature qw(generator signatures);
no warnings 'recursion';
my $make;
$make = sub ($depth) {
    gen {
        return 0 unless $depth;
        my $inner = $make->($depth - 1);
        return 1 + $inner->();
    }
};
print scalar $make->(20000)->();
PERL

# exit unwinds every generator in the chain, innermost first.
fresh_perl_is(<<'PERL', "inner cleanup\nouter cleanup\nEND\n", {}, 'exit from a called generator unwinds its callers');
use feature qw(generator defer);
no warnings 'experimental::defer';
END { print "END\n" }
my $inner = gen { defer { print "inner cleanup\n" } yield 1; exit 3 };
my $outer = gen { defer { print "outer cleanup\n" } $inner->(); $inner->(); print "not reached\n" };
$outer->();
print "not reached\n";
PERL
is($? >> 8, 3, 'and the exit status is kept');
