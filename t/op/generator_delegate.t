#!./perl

# "yield_from EXPR" delegates to another generator. Everything that one
# yields is yielded by the generator which delegated, the arguments of later
# calls reach it as the values of its own yields, and what it returns is the
# value of the expression.

use strict;
use warnings;
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use generator;
no warnings q(experimental::builtin);

# Every call until the generator ends, each as a bracketed list.
sub drain {
    my ($generator, @arguments) = @_;
    my @calls;
    until ($generator->exhausted) {
        my @values = $generator->(@arguments);
        push @calls, '[' . join(',', map { $_ // 'undef' } @values) . ']';
    }
    return "@calls";
}

sub failure_of {
    my ($code) = @_;
    my $ok = eval { $code->(); 1 };
    return $ok ? undef : (${^ERROR_OBJ} // $@);
}

# Values out, and the value of the expression.
{
    my $inner = gen { yield 1; yield 2; return 'returned' };
    my $outer = gen {
        my $result = yield_from $inner;
        yield "got $result";
        return 'done';
    };
    is(drain($outer), '[1] [2] [got returned] [done]',
        'yields pass through and the return value comes back');

    my $lists = gen { yield 1, 2; yield; yield undef; return };
    my $passes = gen { yield_from $lists; return };
    is(drain($passes), '[1,2] [] [undef] []',
        'a yield of several values, of none and of undef each arrive unchanged');

    my $returns_list = gen { yield 'a'; return (7, 8, 9) };
    my $takes_list = gen { my @result = yield_from $returns_list; yield "@result"; return };
    is(drain($takes_list), '[a] [7 8 9] []', 'a returned list is the value in list context');

    my $returns_array = gen { yield 'a'; my @values = (7, 8, 9); return @values };
    my $takes_scalar = gen { my $result = yield_from $returns_array; yield $result; return };
    is(drain($takes_scalar), '[a] [3] []',
        'the other generator returns in the context of the expression');

    my $at_once = gen { return 'first', 'second' };
    my $no_yields = gen { my @result = yield_from $at_once; yield "@result"; return };
    is(drain($no_yields), '[first second] []', 'a generator which only returns yields nothing');
}

# Context.
{
    my $reports = sub {
        return gen {
            yield wantarray ? 'list' : defined wantarray ? 'scalar' : 'void';
            return;
        };
    };
    my ($in_list, $in_scalar, $in_void) = map { $reports->() } 1 .. 3;
    my $outer = gen {
        my @list = yield_from $in_list;
        my $scalar = yield_from $in_scalar;
        yield_from $in_void;
        return;
    };
    is(drain($outer), '[list] [scalar] [void] []',
        'the body delegated to sees the context of the expression');

    my $inner = gen { yield 'yielded'; return 'returned' };
    my $around = gen {
        my @values = ('before', (yield_from $inner), 'after');
        yield "@values";
        return;
    };
    is(drain($around), '[yielded] [before returned after] []',
        'the expression leaves the surrounding list intact');
}

# Values in.
{
    my $inner = gen {
        my $first = yield 'question';
        my @second = yield "got $first";
        return "last @second";
    };
    my $outer = gen { my $result = yield_from $inner; yield $result; return };
    is(join(' | ', scalar $outer->(), scalar $outer->('A'), scalar $outer->('B', 'C')),
        'question | got A | last B C',
        'arguments of later calls become the values of the inner yields');
}

# Recursion, which is what this is for.
{
    my $walk;
    $walk = sub {
        my ($node) = @_;
        return gen {
            return unless $node;
            yield_from $walk->($node->{left});
            yield $node->{value};
            yield_from $walk->($node->{right});
            return;
        };
    };
    my $tree = {
        value => 4,
        left  => { value => 2, left => { value => 1 }, right => { value => 3 } },
        right => { value => 6, left => { value => 5 }, right => { value => 7 } },
    };
    my $walker = $walk->($tree);
    my @values;
    push @values, $walker->() until $walker->exhausted;
    is("@values", '1 2 3 4 5 6 7', 'a recursive walk yields from each level');

    my $deepest = gen { yield 'c1'; yield 'c2'; return 'c' };
    my $middle = gen { my $result = yield_from $deepest; yield "b saw $result"; return 'b' };
    my $top = gen { my $result = yield_from $middle; yield "a saw $result"; return 'a' };
    is(drain($top), '[c1] [c2] [b saw c] [a saw b] [a]',
        'delegation through two generators');
}

# Whoever calls the delegating generator, the next call goes to the one it
# delegated to.
{
    my $make = sub {
        my $inner = gen { yield 1; yield 2; return 'r' };
        return gen { my $result = yield_from $inner; yield "then $result"; return };
    };

    my $called = $make->();
    my $caller = gen {
        my @values;
        push @values, scalar $called->() for 1 .. 3;
        yield "@values";
        return;
    };
    is(scalar $caller->(), '1 2 then r', 'called from the body of another generator');

    my $sorted = $make->();
    my @in_sort = sort { $a cmp $b } map { scalar $sorted->() } 1 .. 3;
    my $in_block = $make->();
    my @from_block;
    my @ignored = sort { push @from_block, scalar $in_block->(); 0 } 1, 2;
    is("@in_sort / @from_block", '1 2 then r / 1',
        'called from a native callback, which resumes it in a nested loop');
}

# The generator delegated to is not available to anyone else meanwhile.
{
    my $inner = gen { yield $_ for 1 .. 6; return };
    my @values = (scalar $inner->());

    my $outer = gen { yield_from $inner; return };
    push @values, scalar $outer->(), scalar $outer->();

    my $failure = failure_of(sub { $inner->() });
    ok($failure && $failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY'),
        'a generator which is being delegated to cannot be called');

    undef $outer;
    push @values, scalar $inner->();
    my $ordinary = gen { yield scalar $inner->(); return };
    push @values, scalar $ordinary->();
    is("@values", '1 2 3 4 5',
        'it carries on, called directly or delegated to, once the delegation is over');

    my $third = gen { yield 't1'; yield 't2'; return };
    my $calls_third = gen {
        my $first = $third->();
        yield "saw $first";
        my $second = $third->();
        yield "saw $second";
        return;
    };
    my $delegates = gen { yield_from $calls_third; return };
    is(drain($delegates), '[saw t1] [saw t2] []',
        'an ordinary call made by the generator delegated to still returns to it');
}

# Errors.
{
    my $dies = gen { yield 1; die "inner died\n" };
    my $catches = gen {
        my $ok = eval { yield_from $dies; 1 };
        yield $ok ? 'no error' : "caught $@";
        yield $dies->failed ? 'failed' : 'not failed';
        return;
    };
    is(drain($catches), "[1] [caught inner died\n] [failed] []",
        'an exception in the other generator is raised at the yield_from');

    my $also_dies = gen { yield 1; die "inner died\n" };
    my $propagates = gen { yield_from $also_dies; return };
    $propagates->();
    my $failure = failure_of(sub { $propagates->() });
    like("$failure", qr/inner died/, 'uncaught, it fails the delegating generator too');
    ok($propagates->failed, 'which is then failed');

    my $ended = gen { return 5 };
    $ended->();
    my $after_end = gen { my @result = yield_from $ended; yield scalar @result; return };
    is(drain($after_end), '[0] []', 'a generator which has already ended yields and returns nothing');

    my $twice_inner = gen { yield 1; return 'r' };
    my $twice = gen {
        my $first = yield_from $twice_inner;
        my @second = yield_from $twice_inner;
        yield "$first/" . scalar @second;
        return;
    };
    is(drain($twice), '[1] [r/0] []', 'delegating again to one which has ended');

    $failure = failure_of(sub { (gen { yield_from sub { 1 }; return })->() });
    ok($failure && $failure->has_diagnostic('ERROR_ITERATOR_GENERATOR_DELEGATE_REQUIRES_GENERATOR'),
        'the operand must be a generator');

    my @spare = (gen { yield 1 });
    $failure = failure_of(sub { (gen { yield_from @spare; return })->() });
    ok($failure && $failure->has_diagnostic('ERROR_ITERATOR_GENERATOR_DELEGATE_REQUIRES_GENERATOR'),
        'an array is not one, even if it holds one');

    my $self;
    $self = gen { yield_from $self; return };
    $failure = failure_of(sub { $self->() });
    ok($failure && $failure->has_diagnostic('ERROR_ITERATOR_GENERATOR_NO_SUSPENDED_CONTINUATION'),
        'a generator cannot delegate to itself');

    my $sort_inner = gen { yield 1 };
    my $in_sort = gen { my @sorted = sort { yield_from $sort_inner; 0 } 1, 2; return };
    $failure = failure_of(sub { $in_sort->() });
    ok($failure
        && $failure->has_diagnostic('ERROR_ITERATOR_GENERATOR_NATIVE_CALLBACK_UNSUPPORTED'),
        'yield_from is refused in a native callback, as yield is');
}

# A delegating generator which cannot be suspended is told so at its
# yield_from. The value which was on its way out is lost, as the value of a yield
# refused in the same place would be.
{
    my $inner = gen { yield 1; yield 2; return 'r' };
    my $outer = gen {
        my $ok = eval { local %SIG; yield_from $inner; 1 };
        my $failure = $ok ? undef : (${^ERROR_OBJ} // $@);
        yield $failure
            && $failure->has_diagnostic('ERROR_ITERATOR_GENERATOR_LOCALIZATION_UNSUPPORTED')
            ? 'refused' : 'not refused';
        my $result = yield_from $inner;
        yield "then $result";
        return;
    };
    is(drain($outer), '[refused] [2] [then r] []',
        'a delegating generator which cannot be suspended gets the error and can delegate again');
}

# The operand is an ordinary expression.
{
    require Tie::Scalar;
    my $inner = gen { yield 1; return };
    tie my $tied, 'Tie::StdScalar';
    $tied = $inner;
    my $outer = gen { yield_from $tied; return };
    is(drain($outer), '[1] []', 'a tied scalar holding a generator');

    my $with_parens = gen {
        my @around = ('before', (yield_from (gen { yield 'p'; return 'r' })), 'after');
        yield "@around";
        return;
    };
    is(drain($with_parens), '[p] [before r after] []',
        'an operand in parentheses, inside a list');

    my $next_line = gen {
        yield_from
            # the operand can follow on a later line
            $inner;
        return;
    };
    ok(!defined failure_of(sub { $next_line->() }), 'an operand on a later line');

    my $make_list = sub { return gen { yield 'q'; return } };
    my $parens = gen { yield_from($make_list->()); return };
    is(drain($parens), '[q] []', 'a call in parentheses');

    my %hash = (yield_from => 1);
    is($hash{yield_from}, 1, 'the keyword can still be a hash key');
}

# It parses as a named unary operator. Parentheses right after it hold the
# whole operand, with or without space between.
{
    my $make = sub {
        my (@result) = @_;
        return gen { yield 1; return wantarray ? @result : $result[0] };
    };

    my $result_of = sub {
        my ($generator) = @_;
        my @last;
        @last = $generator->() until $generator->exhausted;
        return join ',', @last;
    };

    is($result_of->(gen { return yield_from($make->(5)) + 1 }), 6,
        'an operator after the parentheses applies to the result');
    is($result_of->(gen { return yield_from ($make->(5)) + 1 }), 6,
        'and does after a space');
    is($result_of->(gen {
            return yield_from
                # a comment
                ($make->(5)) + 1;
        }), 6, 'and after a newline and a comment');

    is($result_of->(gen { my @r = (yield_from($make->(5, 6)), 7); return "@r" }), '5 6 7',
        'what follows a comma is not part of the operand');
    is($result_of->(gen { my @r = (yield_from $make->(5), 7); return "@r" }), '5 7',
        'nor is it without parentheses');

    is($result_of->(gen { my $inner = $make->(5); return yield_from $inner == 5 ? 'yes' : 'no' }),
        'yes', 'comparisons and the conditional operator bind less tightly');
    is($result_of->(gen { my $inner = $make->(5); return yield_from $inner < 6 }), 1,
        'and "<" is an operator after the operand');
    is($result_of->(gen { my $inner = $make->(0); my $r = yield_from $inner || 'other'; return $r }),
        'other', 'as does ||');
    is($result_of->(gen { my $inner = $make->(0); my $r = yield_from($inner) // 'other'; return $r }),
        0, 'and //');

    is($result_of->(gen { my @makers = ($make); return yield_from $makers[-2 + 1]->(5) }), 5,
        'a subscript and a call belong to the operand');
    is($result_of->(gen { return yield_from($make->([8, 9]))->[1] }), 9,
        'an arrow after the parentheses applies to the result');

    is($result_of->(gen {
            my @sum = map { yield_from($make->($_)) * 2 } 1 .. 3;
            return "@sum";
        }), '2 4 6', 'inside a map block');

    # yield is still a list operator.
    my @yielded = (gen { yield(1), 2; return })->();
    is("@yielded", '1 2', 'yield takes everything up to the end of the list');
}

# Its operand has scalar context.
{
    my $context;
    my $inner = gen { yield 1; return };
    my $choose = sub { $context = wantarray; return $inner };

    drain(gen { my @list = yield_from $choose->(); return });
    is($context, '', 'the operand has scalar context, even in a list');

    $context = undef;
    $inner = gen { yield 1; return };
    drain(gen { yield_from($choose->()); return });
    is($context, '', 'and in void context');
}

# The number of operands is checked during compilation.
{
    for my $source ('yield_from()', 'yield_from', 'yield_from +()', '1 + yield_from') {
        ok(!defined eval "sub { gen { $source; return } }", "'$source' does not compile");
        like($@, qr/^Not enough arguments for yield_from /, 'and says why');
    }

    for my $source ('yield_from($x, $y)', 'yield_from(my ($p, $q))', 'yield_from(qw(a b))') {
        ok(!defined eval "my (\$x, \$y); sub { gen { $source; return } }",
            "'$source' does not compile");
        like($@, qr/^Too many arguments for yield_from /, 'and says why');
    }
}

# The keyword leaves other uses of the word "from" alone, and it exists only
# where generators do.
{
    sub from { return "from(@_)" }
    my $ordinary = gen { yield from(1); yield from 2; return };
    is(drain($ordinary), '[from(1)] [from(2)] []',
        'a yield of a call to a sub named from is an ordinary yield');

    my $without = eval q{
        no feature 'generator';
        package DelegateElsewhere;
        sub yield_from { return "called with @_" }
        yield_from(1);
    };
    is($without, 'called with 1', 'a program without generators can use the name');

    my $compiled = eval q{ sub { my $g; yield_from $g } };
    my $error = ${^ERROR_OBJ};
    like($@, qr/^yield_from outside a gen /, 'yield_from outside a gen body is a compile-time error');

    my $diagnostic = $error
        && $error->find_diagnostic('ERROR_ITERATOR_GENERATOR_YIELD_OUTSIDE_GENERATOR');
    ok($diagnostic, 'which is the one for yield');

    eval q{ sub { yield 1 } };
    like($@, qr/^yield outside a gen /, 'and that still names yield');
}

# A delegating generator runs no statement of its own while the delegation
# lasts, so nothing may be left for it to clear up later. What passes
# through it must be released as promptly as it is for a direct call.
{
    my $live = 0;
    package DelegateCounted {
        sub new { ++$live; return bless [], $_[0] }
        sub DESTROY { --$live }
    }
    my $most = 0;
    my $inner = gen {
        for (1 .. 200) {
            my $received = yield DelegateCounted->new;
            undef $received;
            $most = $live if $live > $most;
        }
        return;
    };
    my $outer = gen { yield_from $inner; return };
    for (1 .. 200) {
        my $yielded = $outer->(DelegateCounted->new);
    }
    cmp_ok($most, '<=', 4,
        'yielded values and arguments are not kept for the length of a delegation');
}

# The delegating generator is kept by nothing but its own frames here, so
# giving it up frees the chain. The other generator stays usable.
{
    my $inner = gen { yield 1; yield 2; return };
    {
        my $outer = gen { yield_from $inner; return };
        $outer->();
    }
    is(scalar $inner->(), 2, 'abandoning the delegating generator releases the other one');
}

# A delegation which runs to its end uses no C stack for its depth.
# Abandoning one this deep part-way is another matter: freeing the
# generators recurses, as freeing any long chain of closures does.
fresh_perl_is(<<'PERL', '20000 15000 10000 5000 20000', {}, 'delegation can nest to a great depth');
use feature qw(generator signatures);
no warnings 'recursion';
my $make;
$make = sub ($depth) {
    gen {
        return 0 unless $depth;
        yield $depth if $depth % 5000 == 0;
        my $below = yield_from $make->($depth - 1);
        return $below + 1;
    }
};
my $generator = $make->(20000);
my @values;
push @values, $generator->() until $generator->exhausted;
print "@values";
PERL

# exit unwinds both generators, innermost first.
fresh_perl_is(<<'PERL', "inner cleanup\nouter cleanup\nEND\n", {}, 'exit from a generator delegated to unwinds the delegating one');
use feature qw(generator defer);
no warnings;
END { print "END\n" }
my $inner = gen { defer { print "inner cleanup\n" } yield 1; exit 3 };
my $outer = gen { defer { print "outer cleanup\n" } yield_from $inner; return };
$outer->();
$outer->();
PERL
is($? >> 8, 3, 'and the exit status is kept');

done_testing();
