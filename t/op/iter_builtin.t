#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;
use generator;
use builtin qw(iter indexed);
no warnings 'experimental::builtin';

sub is_deeply {
    my ($got, $expected, $name) = @_;
    ok(eq_array($got, $expected), $name);
}

# The first use of iter() loads what it needs.
fresh_perl_is(<<'CODE', '1 2 3', {}, 'iter() works in a program that loads nothing else');
use builtin 'iter';
no warnings 'experimental::builtin';
my @values = (1, 2, 3, undef);
print join ' ', iter(sub { shift @values }, undef);
CODE

my $calls = 0;
my $stream = iterator->new(sub {
    return $calls if ++$calls <= 4;
    CORE::__SUB__->set_state(iterator::COMPLETED);
    return 'result';
});
{
    local $@ = 'earlier error';
    my @unused = iter(sub { return });
    is($@, 'earlier error', 'iter preserves the current exception');
}
my @seen;
for (iter($stream)) {
    is($calls, $_, 'for pulls one item before entering the body');
    push @seen, $_;
    last if $_ == 2;
}
is_deeply(\@seen, [1, 2], 'last stops an unbounded producer immediately');
is($calls, 2, 'last does not request another item');
@seen = ();
push @seen, $_ for iter($stream);
is_deeply(\@seen, [3, 4], 'a later loop resumes the same iterator');
is_deeply([map { $_ } iter($stream)], [], 'a completed iterator stays empty');
is($calls, 5, 'and is not called again');

$calls = 0;
is_deeply([iter(sub { ++$calls }, 5)], [1 .. 4], 'a stop value is not returned');
is($calls, 5, 'but it is consumed');

my $batch = gen { yield (); yield undef; yield (0, ''); return (7, 8) };
@seen = ();
for (iter($batch)) { push @seen, $_; last }
is_deeply(\@seen, [undef], 'empty yields are skipped and undef is a value');
is_deeply([map { $_ } iter($batch)], [0, ''],
          'a pending yield survives an early last, and returned values are not items');

my $undef = gen { yield undef; yield 42 };
my $count = my ($item) = iter($undef);
is($count, 1, 'a yielded undef is an item');
ok(!defined $item, 'and gives undef');
is_deeply([iter($undef)], [42], 'and does not mean the end');
is_deeply([iter($undef)], [], 'which comes later');

is_deeply([map { $_ } iter(gen { yield (1, 2, 3) }, 'never')], [1, 2, 3],
          'native completion applies even when a stop value is supplied');
is_deeply([map { $_ } iter(gen { yield (1, 2, 3) }, 2)], [1],
          'a native batch stops at a matching value');

my @items = (undef, '', 0, '0', 'stop');
is_deeply([map { $_ } iter(sub { shift @items }, 'stop')], [undef, '', 0, '0'],
          'false values are data when they differ from the stop value');
@items = ('', 0, undef, 99);
is_deeply([map { $_ } iter(sub { shift @items }, undef)], ['', 0],
          'explicit undef stop matches only undef');

# Without a stop value, a plain callable ends when it returns an empty list.
my @batches = ([1, 2], [undef], [0, ''], [], [99]);
my $batched = sub { @{shift @batches} };
is_deeply([map { $_ } iter($batched)], [1, 2, undef, 0, ''],
          'a plain callable gives its batches until an empty list');
is(scalar @batches, 1, 'the empty list is the last call');

is_deeply([map { $_ } iter(sub { return })], [],
          'a plain callable that returns nothing is empty');

@batches = ([1, 2, 3], [4], []);
for (iter($batched)) { last }
is_deeply([map { $_ } iter($batched)], [4],
          'a plain callable does not keep the rest of a batch');

# An iterator's state decides when it ends, and an empty list does not.
@batches = ([1], [], [2], ['result']);
my $stateful = iterator->new(sub {
    CORE::__SUB__->set_state(iterator::COMPLETED) if @batches == 1;
    return @{shift @batches};
});
is_deeply([map { $_ } iter($stateful)], [1, 2],
          'an empty batch does not end an iterator');

# A stop value ends an iterator early.
@batches = ([1], [], [2, 'stop'], [3], ['result']);
$stateful = iterator->new(sub {
    CORE::__SUB__->set_state(iterator::COMPLETED) if @batches == 1;
    return @{shift @batches};
});
is_deeply([map { $_ } iter($stateful, 'stop')], [1, 2],
          'an iterator ends at a stop value');
ok($stateful->running, 'without changing its state');

# iter() gives a list, so the compiler rejects it anywhere else.
{
    my $wrong = qr/^iter\(\) can only be used in list context/;

    for my $code ('my $x = iter($source)', 'scalar(iter($source))',
                  'if (iter($source)) { }', 'while (my $x = iter($source)) { }',
                  '1 + iter($source)', 'iter($source)->()', 'iter(iter($source))',
                  '$hash{x} = iter($source)', 'my $x = $y ? iter($source) : 1',
                  'my $x = do { 1; iter($source) }', 'iter($source); 1') {
        my $ran = 0;
        my $ok = eval "no strict; \$ran = 1; $code; 1";
        ok(!$ok, "rejected: $code");
        like("$@", $wrong, '... with the reason');
        is($ran, 0, '... before anything runs');
    }

    # The caller's context decides for the last value of a sub.
    sub pass_on { return iter(gen { yield 1, 2 }) }
    sub last_value { iter(gen { yield 1, 2 }) }
    sub either { return wantarray ? iter(gen { yield 1, 2 }) : 'scalar' }

    for my $name ('pass_on', 'last_value') {
        my $sub = main->can($name);
        is_deeply([$sub->()], [1, 2], "$name gives its caller a list");
        ok(!eval { my $x = $sub->(); 1 }, "$name cannot give a scalar");
        like("$@", $wrong, '... with the reason');
        ok(!eval { $sub->(); 1 }, "$name cannot be called for nothing");
    }
    is(scalar(either()), 'scalar', 'a sub can ask what its caller wants');

    # The same holds for a call through a reference.
    my $ref = \&builtin::iter;
    is_deeply([$ref->(gen { yield 1, 2 })], [1, 2], 'a reference gives a list');
    ok(!eval { my $x = $ref->(gen { yield 1 }); 1 }, 'but not a scalar');
    like("$@", $wrong, '... with the reason');

    # Every kind of list will do.
    my @list = (iter(gen { yield 1 }), [iter(gen { yield 2 })]->[0],
                (iter(gen { yield 3, 4 }))[1], sort(iter(gen { yield 6, 5 })));
    is_deeply(\@list, [1, 2, 4, 5, 6], 'lists of other kinds are accepted');
    my %hash = iter(gen { yield a => 1 });
    is($hash{a}, 1, 'a hash can be filled from iter()');
}

# Something that cannot be called is rejected at once.
for my $source (undef, 'name', [1, 2], {}) {
    my $ok = eval { my @items = iter($source); 1 };
    like($ok ? '' : "$@", qr/^iter\(\) requires a callable source/,
         'rejects ' . (ref $source || $source // 'undef'));
}

{
    package IterCallable;
    use overload '&{}' => sub { sub { die "wrong call path\n" } }, fallback => 1;
    sub can { return }
    sub CALL { ++$_[0]{calls} }
}
my $object = bless { calls => 0 }, 'IterCallable';
is_deeply([map { $_ } iter($object, 3)], [1, 2], 'CALL takes precedence over call overload');
@batches = ([1, 2], [3], []);
{
    package IterBatches;
    sub CALL { @{shift @batches} }
}
is_deeply([map { $_ } iter(bless {}, "IterBatches")], [1, 2, 3],
          "an object with CALL ends at an empty list too");
{
    package IterOverload;
    use overload '&{}' => sub { my $self = shift; sub { ++$self->{calls} } }, fallback => 1;
}
$object = bless { calls => 0 }, 'IterOverload';
is_deeply([map { $_ } iter($object, 3)], [1, 2], 'call overload works without CALL');

my ($recursive, $recursive_calls);
$recursive = iterator->new(sub {
    if (!$recursive_calls++) {
        my @nested = iter($recursive);
        return "@nested, 2";
    }
    CORE::__SUB__->set_state(iterator::COMPLETED);
    return 1;
});
is_deeply([iter($recursive)], [], 'an iterator can finish inside a recursive pull');
is($recursive_calls, 2, 'and is not called again');

$calls = 0;
my $redo = 0;
@seen = ();
for (iter(sub { ++$calls }, 4)) {
    if ($_ == 1 && !$redo++) { redo }
    next if $_ == 2;
    push @seen, $_;
}
is_deeply(\@seen, [1, 3], 'redo repeats the current item and next advances');
is($calls, 4, 'redo does not pull from the producer');

my $replace = gen { yield 1; yield 2 };
@seen = ();
for (iter($replace)) {
    push @seen, $_;
    $replace = gen { yield 99 };
}
is_deeply(\@seen, [1, 2], 'reassigning the source variable does not redirect a loop');

$calls = 0;
is_deeply([map { is($calls, $_, 'map input is pulled lazily'); ($_ * 2, $_ * 3) }
           iter(sub { ++$calls }, 4)], [2, 3, 4, 6, 6, 9],
          'map collects each block result');
is(scalar(map { ($_, $_) } iter(gen { yield (1, 2, 3) })), 6,
   'scalar map counts output values');
is_deeply([map { () } iter(gen { yield (1, 2, 3) })], [],
          'map may return no values on every iteration');
is_deeply([map { () } 1 .. 10], [], 'ordinary empty map remains safe');

$calls = 0;
is_deeply([grep { is($calls, $_, 'grep input is pulled lazily'); $_ % 2 }
           iter(sub { ++$calls }, 5)], [1, 3], 'grep retains accepted inputs');
is(scalar(grep { $_ % 2 } iter(gen { yield (1, 2, 3) })), 2,
   'scalar grep counts accepted inputs');
is_deeply([grep { $_ *= 10; 1 } iter(gen { yield (1, 2) })], [10, 20],
          'grep returns edits to its current input');
is_deeply([map { my $n = $_; map { $n + $_ } iter(gen { yield (10, 20) }) }
           iter(gen { yield (1, 2) })], [11, 21, 12, 22],
          'nested lazy maps have independent state');

$_ = 'outer';
eval { my @ignored = map { die "body failed\n" } iter(gen { yield 1 }) };
like("$@", qr/body failed/, 'map propagates a body exception');
is($_, 'outer', 'map restores the outer topic after an exception');
eval { my @ignored = grep { 1 } iter(sub { die "producer failed\n" }, undef) };
like("$@", qr/producer failed/, 'grep propagates a producer exception');
is($_, 'outer', 'grep restores the outer topic after a producer exception');

my @producer_topics;
my $topic_calls = 0;
my @accepted = grep { ++$_; 1 } iter(sub {
    push @producer_topics, $_;
    $_ = 'producer';
    ++$topic_calls;
}, 3);
is_deeply(\@accepted, [2, 3], 'producer writes cannot change accepted grep inputs');
is_deeply(\@producer_topics, ['outer', 'producer', 'producer'],
          'each producer call sees the enclosing topic');

'outside' =~ /(outside)/;
my $capture_calls = 0;
my @captures = map { $1 } iter(sub {
    'inside' =~ /(inside)/;
    ++$capture_calls;
}, 3);
is_deeply(\@captures, ['outside', 'outside'], 'producer matches do not replace caller captures');
is($1, 'outside', 'caller captures survive the consumer');

my @single = (iter(gen { yield (4, 5) }));
is_deeply(\@single, [4, 5], 'a list assignment drains iter now');
my $stored = gen { yield 9 };
@seen = ();
push @seen, $_ for (1, $stored, 2);
is_deeply(\@seen, [1, $stored, 2], 'mixed list retains a generator as an ordinary value');
my @indexed;
for my ($index, $value) (indexed($stored)) { push @indexed, $index, $value }
is_deeply(\@indexed, [0, $stored], 'indexed optimization does not consume a stored generator');

{
    package IterTied;
    sub TIESCALAR { bless [$_[1]], $_[0] }
    sub FETCH { $_[0][0] }
}
tie my $tied, 'IterTied', $stored;
my $previous = $tied;
(tied $tied)->[0] = 77;
is_deeply([map { $_ } $tied], [77], 'a tied scalar with a stale generator reference is ordinary data');
(tied $tied)->[0] = gen { yield (6, 7) };
is_deeply([map { $_ } iter($tied)], [6, 7], 'explicit iter snapshots a tied source');

our @shrinking = ($stored, 42);
@seen = ();
for (reverse @shrinking) {
    push @seen, $_;
    pop @shrinking if @seen == 1;
}
is_deeply(\@seen, [42, $stored], 'shrinking an array cannot turn a mixed list into an iterator source');

@seen = ();
for my ($a, $b) (iter(gen { yield (1, 2, 3) })) { push @seen, $a, $b }
is_deeply(\@seen, [1, 2, 3, undef], 'multi-variable for pads the final group');
@seen = ();
$calls = 0;
for (iter(sub { ++$calls }, -1)) { push @seen, $_; last if $_ == 3 }
is_deeply(\@seen, [1, 2, 3], 'last can terminate an infinite source');

for my $consumer ('map', 'grep') {
    $calls = 0;
    my $unbounded = iterator->new(sub { ++$calls });
    OUTER: for (1) {
        if ($consumer eq 'map') {
            map { last OUTER if $_ == 3; $_ } iter($unbounded);
        }
        else {
            grep { last OUTER if $_ == 3; 1 } iter($unbounded);
        }
    }
    is($calls, 3, "$consumer stops pulling when its body leaves the enclosing loop");
}

{
    package IterLifetime;
    our ($live, $maximum) = (0, 0);
    sub new {
        ++$live;
        $maximum = $live if $live > $maximum;
        return bless {}, shift;
    }
    sub DESTROY { --$live }
}
for my $consumer ('map', 'grep') {
    $IterLifetime::maximum = 0;
    my $n = 0;
    my $input = sub { ++$n <= 1000 ? IterLifetime->new : undef };
    if ($consumer eq 'map') { map { $_ } iter($input, undef) }
    else { grep { 1 } iter($input, undef) }
    is($IterLifetime::live, 0, "void $consumer releases its inputs");
    cmp_ok($IterLifetime::maximum, '<=', 2,
           "void $consumer retains bounded input storage");
}

# A for loop resumes a generator itself. Loops and other consumers of one
# generator share its buffer, so they can be mixed.
{
    my $make = sub { return gen { yield 1, 2, 3; yield 4; return } };

    my $source = $make->();
    @seen = ();
    for (iter($source)) { push @seen, $_; last }
    for (1 .. 3) { my ($item) = iter($source); push @seen, $item }
    is_deeply(\@seen, [1, 2, 3, 4], 'assignments carry on where a loop stopped');

    $source = $make->();
    @seen = my ($item) = iter($source);
    push @seen, $_ for iter($source);
    is_deeply(\@seen, [1, 2, 3, 4], 'a loop carries on where an assignment stopped');

    $source = gen { yield $_ for 1 .. 6; return };
    @seen = ();
    for my $outer (iter($source)) {
        for my $inner (iter($source)) { push @seen, "$outer.$inner"; last if $inner == 3 }
    }
    is_deeply(\@seen, ['1.2', '1.3', '4.5', '4.6'], 'nested loops share one generator');

    my $generator = gen { yield 1; yield 2; return };
    my $running;
    $running = gen { push @seen, $_ for iter($running); return };
    ok(!eval { $running->(); 1 }, 'a generator cannot loop over itself');
}

# Each level of generators looping over generators used to need C stack.
fresh_perl_is(<<'PERL', '20000 15000 10000 5000 0', {}, 'loops over generators can nest to a great depth');
use feature qw(generator signatures);
use builtin 'iter';
no warnings;
my $walk;
$walk = sub ($depth) {
    gen {
        yield $depth if $depth % 5000 == 0;
        if ($depth) {
            for my $item (iter($walk->($depth - 1))) { yield $item }
        }
        return;
    }
};
my @items;
push @items, $_ for iter($walk->(20000));
print "@items";
PERL

# What a generator returns is its result. A loop over its items does not
# see it, whichever of for, map and grep does the looping. A direct call
# and a "yield_from" do.
{
    my $make = sub { return gen { yield 1; yield 2, 3; return 'result', 'more' } };

    @seen = ();
    push @seen, $_ for iter($make->());
    is_deeply(\@seen, [1, 2, 3], 'for does not take returned values as items');
    is_deeply([map { $_ } iter($make->())], [1, 2, 3], 'nor does map');
    is_deeply([grep { 1 } iter($make->())], [1, 2, 3], 'nor does grep');

    @seen = ();
    for my ($first, $second) (iter($make->())) { push @seen, $first, $second }
    is_deeply(\@seen, [1, 2, 3, undef], 'nor a loop which takes two at a time');

    my $called = $make->();
    $called->() for 1 .. 2;
    is_deeply([$called->()], ['result', 'more'], 'a direct call still receives them');

    my $delegates = gen { my @result = yield_from $make->(); yield "got @result"; return };
    is_deeply([map { $_ } iter($delegates)], [1, 2, 3, 'got result more'],
              'and so does a yield_from');

    # An iterator written by hand ends in the same way, on the call which
    # marks it complete.
    my $manual = sub {
        my @queue = (1, 2, 3);
        return iterator->new(sub {
            return shift @queue if @queue;
            CORE::__SUB__->set_state(iterator::COMPLETED);
            return ('result', 'more');
        });
    };
    @seen = ();
    push @seen, $_ for iter($manual->());
    is_deeply(\@seen, [1, 2, 3], 'for does not take the result of a hand-written iterator as items');
    is_deeply([map { $_ } iter($manual->())], [1, 2, 3], 'nor does map');
    is_deeply([iter($manual->())], [1, 2, 3], 'nor does a list');

    $called = $manual->();
    $called->() for 1 .. 3;
    is_deeply([$called->()], ['result', 'more'], 'a direct call still receives it');
}

# Whether a source is a generator is a matter of what it is, not of the
# class it has been blessed into, and a source stepped through a CALL
# method is whatever that method makes of it.
{
    package IterBatch {
        our @ISA = ('generator');
        # Two steps of the generator for each call.
        sub CALL { my $self = shift; my @first = $self->(); my @second = $self->(); return (@first, @second) }
    }
    my $batched = bless gen { yield 1; yield 2; yield 3 }, 'IterBatch';
    is_deeply([map { $_ } iter($batched)], [1, 2, 3],
              'a CALL method which ends the generator loses none of its items');

    my @queue = (1, 2, 3);
    my $manual;
    $manual = iterator->new(sub {
        return shift @queue if @queue;
        $manual->set_state(iterator::COMPLETED);
        return 'result';
    });
    bless $manual, 'generator';
    @seen = ();
    push @seen, $_ for iter($manual);
    is_deeply(\@seen, [1, 2, 3], 'an iterator blessed into generator still keeps its result back');

    my $elsewhere = bless gen { yield 1; yield 2; return 9 }, 'IterElsewhere';
    @IterElsewhere::ISA = ('iterator');
    @seen = ();
    push @seen, $_ for iter($elsewhere);
    is_deeply(\@seen, [1, 2], 'a generator blessed into another class still keeps its result back');
}

# An object which is not an iterator can supply one from an ITER method.
{
    package IterCountdown {
        sub new { return bless { from => $_[1], calls => 0 }, $_[0] }
        sub ITER {
            my $self = shift;
            ++$self->{calls};
            my $remaining = $self->{from};
            return gen { yield $remaining-- while $remaining > 0; return 'ignored' };
        }
    }
    my $countdown = IterCountdown->new(3);
    @seen = ();
    push @seen, $_ for iter($countdown);
    is_deeply(\@seen, [3, 2, 1], 'iter() of an object uses what its ITER method returns');
    is_deeply([map { $_ } iter($countdown)], [3, 2, 1], 'and asks again for each iter()');
    is($countdown->{calls}, 2, 'once each time');
    is_deeply([map { $_ } iter($countdown, 2)], [3], 'a stop value applies to what ITER returned');

    package IterNotOne { sub new { return bless [], $_[0] } sub ITER { return 42 } }
    ok(!eval { my @items = iter(IterNotOne->new); 1 }, 'ITER has to return an iterator or a generator');

    package IterPlain { sub new { return bless [], $_[0] } }
    ok(!eval { my @items = iter(IterPlain->new); 1 }, 'an object with no ITER method has to be callable');
}

# Every consumer gives the same items, for every kind of source.
{
    package IterCounter {
        sub new { return bless { n => 0 }, $_[0] }
        sub CALL { my $self = shift; return ++$self->{n} > 4 ? undef : $self->{n} }
    }
    package IterStringy {
        use overload 'eq' => sub { ${ $_[0] } eq (ref $_[1] ? ${ $_[1] } : $_[1]) },
                     '""' => sub { ${ $_[0] } };
    }

    my $completing = sub {
        my ($limit, $values, $last) = @_;
        my $n = 0;
        my $it;
        $it = iterator->new(sub {
            if (++$n > $limit) {
                $it->set_state(iterator::COMPLETED);
                return $last ? @$last : ();
            }
            return $values->($n);
        });
        return $it;
    };

    my @sources = (
        'a closure with a stop value',
            sub { my $n = 0; [sub { ++$n > 4 ? undef : $n }, undef] },
            [1, 2, 3, 4],
        'a closure with a string stop value',
            sub { my @v = qw(a b END c); [sub { shift @v }, 'END'] },
            ['a', 'b'],
        'a closure which returns a list',
            sub { my $n = 0; [sub { ++$n > 3 ? undef : ($n, $n * 10) }, undef] },
            [10, 20, 30],
        'a closure which returns nothing',
            sub { my $n = 0; [sub { ++$n > 2 ? 'x' : () }, 'x'] },
            [undef, undef],
        'an undef stop value does not match an empty string',
            sub { my @v = ('a', '', 'b', undef, 'c'); [sub { shift @v }, undef] },
            ['a', '', 'b'],
        'an empty stop value does not match undef',
            sub { my @v = ('a', undef, 'b', '', 'c'); [sub { shift @v }, ''] },
            ['a', undef, 'b'],
        'a stop value is compared as a string',
            sub { my @v = (1, 2.0, '3.0', 3, 4); [sub { shift @v }, 3] },
            [1, 2, '3.0'],
        'a stop value is compared through overloading',
            sub {
                my @v = map { my $x = $_; bless \$x, 'IterStringy' } qw(a b z c);
                [sub { shift @v }, 'z'];
            },
            ['a', 'b'],
        'an iterator',
            sub { [$completing->(4, sub { $_[0] })] },
            [1, 2, 3, 4],
        'an iterator which returns several values',
            sub { [$completing->(3, sub { ($_[0], $_[0] * 10) })] },
            [1, 10, 2, 20, 3, 30],
        'an iterator which returns nothing on some calls',
            sub { [$completing->(6, sub { $_[0] % 2 ? () : $_[0] })] },
            [2, 4, 6],
        'an iterator which returns values as it completes',
            sub { [$completing->(2, sub { $_[0] }, ['last', 'two'])] },
            [1, 2],
        'an iterator with a stop value',
            sub { my $n = 0; [iterator->new(sub { $n += 2; ($n - 1, $n) }), 4] },
            [1, 2, 3],
        'a generator',
            sub { [gen { yield $_ for 1 .. 4; return 99 }] },
            [1, 2, 3, 4],
        'a generator with a stop value',
            sub { [gen { yield 1, 2, 3; yield 4, 5, 6; return 99 }, 5] },
            [1, 2, 3, 4],
        'an object with a CALL method',
            sub { [IterCounter->new, undef] },
            [1, 2, 3, 4],
    );

    while (my ($name, $make, $expected) = splice @sources, 0, 3) {
        my (@by_for, @by_list, @by_map);

        my ($source, @stop) = @{ $make->() };
        if (@stop) { push @by_for, $_ for iter($source, $stop[0]) }
        else       { push @by_for, $_ for iter($source) }

        ($source, @stop) = @{ $make->() };
        @by_list = @stop ? iter($source, $stop[0]) : iter($source);

        ($source, @stop) = @{ $make->() };
        @by_map = @stop ? map { $_ } iter($source, $stop[0]) : map { $_ } iter($source);

        no warnings 'uninitialized';
        is_deeply(\@by_for, $expected, "for over $name");
        is_deeply(\@by_list, \@by_for, "... as a list assignment gives");
        is_deeply(\@by_map, \@by_for, "... and as map gives");
    }
}

# Loops over one closure take turns.
{
    my $n = 0;
    my $source = sub { ++$n > 6 ? undef : $n };
    my @got;
    for my $x (iter($source, undef)) { push @got, $x; last if $x == 2 }
    my ($one) = iter($source, undef);
    push @got, "one $one";
    for my $x (iter($source, undef)) { push @got, $x }
    is_deeply(\@got, [1, 2, 'one 3', 4, 5, 6], 'a loop, an assignment and a loop take turns at a closure');

    $n = 0;
    @got = ();
    for my ($x, $y) (iter(sub { ++$n > 5 ? undef : $n }, undef)) { push @got, "$x:" . ($y // 'undef') }
    is_deeply(\@got, ['1:2', '3:4', '5:undef'], 'a loop over several variables fills the last row with undef');
}

# What the source does around its values.
{
    my $n = 0;
    my $it = sub { die "source died\n" if ++$n == 2; $n > 4 ? undef : $n };
    my @got;
    ok(!eval { for my $x (iter($it, undef)) { push @got, $x } 1 }, 'a source which dies ends the loop');
    is($@, "source died\n", 'with its exception');
    for my $x (iter($it, undef)) { push @got, $x }
    is_deeply(\@got, [1, 3, 4], 'and a later loop carries on');

    $n = 0;
    @got = ();
    'abc' =~ /(b)/;
    for my $x (iter(sub { 'zzz' =~ /(z)/; ++$n > 2 ? undef : $n }, undef)) { push @got, "$x$1" }
    is_deeply(\@got, ['1b', '2b'], 'a match in the source does not disturb the captures of the loop');

    $n = 0;
    @got = ();
    for my $x (iter(sub { ++$n > 1 ? undef : wantarray ? 'list' : 'scalar' }, undef)) { push @got, $x }
    is_deeply(\@got, ['scalar'], 'a source with a stop value is called in scalar context');

    $n = 0;
    @got = ();
    my $counted;
    $counted = iterator->new(sub {
        $counted->set_state(iterator::COMPLETED) if ++$n > 2;
        return wantarray ? 'list' : 'scalar';
    });
    for my $x (iter($counted)) { push @got, $x }
    is_deeply(\@got, ['list', 'list'], 'an iterator is called in list context');
}

# A source which is called from C cannot leave for a loop outside the call.
for my $control (qw(next last redo)) {
    my $leaving = sub {
        my $n = 0;
        return sub {
            if (++$n == 2) {
                no warnings 'exiting';
                next OUTER if $control eq 'next';
                last OUTER if $control eq 'last';
                redo OUTER;
            }
            return $n > 4 ? undef : $n;
        };
    };

    my @got;
    my $ok = eval { OUTER: for my $x (iter($leaving->(), undef)) { push @got, $x } 1 };
    ok(!$ok && $@ =~ /Label not found for "$control OUTER"/,
       "a source cannot leave a for loop with $control");
    is_deeply(\@got, [1], '... and the items before it were delivered');

    @got = ();
    $ok = eval { OUTER: for my $pass (1) { @got = map { $_ } iter($leaving->(), undef) } 1 };
    ok(!$ok && $@ =~ /Label not found for "$control OUTER"/,
       "nor a loop around a map with $control");
}

# The same without a label: the producer has no loop of its own to leave,
# and must not find one inside the machinery which calls it.
for my $control (qw(next last)) {
    my $leaving = sub {
        my $n = 0;
        return sub {
            if (++$n == 2) {
                no warnings 'exiting';
                next if $control eq 'next';
                last;
            }
            return $n > 4 ? undef : $n;
        };
    };
    my $refused = qr/Can't "$control" outside a loop block/;

    ok(!eval { for my $x (iter($leaving->(), undef)) { } 1 } && $@ =~ $refused,
       "a source cannot leave a for loop with a bare $control");
    ok(!eval { my @got = map { $_ } iter($leaving->(), undef); 1 } && $@ =~ $refused,
       "... nor a map");
    ok(!eval { my $n = grep { 1 } iter($leaving->(), undef); 1 } && $@ =~ $refused,
       "... nor a grep");
}

# Cases in which the loop once went its own way.
{
    # A sub is not called by name.
    sub iter_named { return 'stop' }
    my $by_name = qr/as a subroutine ref while "strict refs" in use/;
    ok(!eval { for my $x (iter('main::iter_named', 'stop')) { } 1 } && $@ =~ $by_name,
       'a for loop does not call a source by name');
    ok(!eval { my @got = map { $_ } iter('main::iter_named', 'stop'); 1 } && $@ =~ $by_name,
       '... as map does not');

    # A source which iterates over itself leaves values in the buffer.
    my @reentered;
    for my $consumer (qw(for map)) {
        my $it;
        my $n = 0;
        $it = iterator->new(sub {
            my $call = ++$n;
            if ($call == 1) { my ($inner) = iter($it); return ('outer', "got $inner") }
            if ($call >= 4) { $it->set_state(iterator::COMPLETED); return }
            return ("a$call", "b$call");
        });

        my @got;
        if ($consumer eq 'for') { push @got, $_ for iter($it) }
        else                    { @got = map { $_ } iter($it) }
        push @reentered, "@got";
    }
    is($reentered[0], 'b2 outer got a2 a3 b3',
       'values which a re-entrant source left in the buffer come first');
    is($reentered[1], $reentered[0], '... through map as well');

    # The stop value is compared in the same way, whatever pragmas are in force around the loop.
    package IterEqOnly {
        use overload 'eq' => sub { ${ $_[0] } eq (ref $_[1] ? ${ $_[1] } : $_[1]) },
                     '""' => sub { 'object' };
    }
    my $objects = sub { my @v = map { my $x = $_; bless \$x, 'IterEqOnly' } qw(a b z c); return \@v };

    my $values = $objects->();
    my @got;
    { no overloading; for my $x (iter(sub { shift @$values }, 'z')) { push @got, $$x } }
    is_deeply(\@got, ['a', 'b'], 'no overloading around a for loop does not reach the stop comparison');

    $values = $objects->();
    { no overloading; @got = map { $$_ } iter(sub { shift @$values }, 'z') }
    is_deeply(\@got, ['a', 'b'], '... nor around a map');

    my $wide = "\xe9";
    utf8::upgrade($wide);
    my @bytes = ('a', $wide, 'b');
    @got = ();
    { use bytes; for my $x (iter(sub { shift @bytes }, "\xe9")) { push @got, $x } }
    is_deeply(\@got, ['a'], 'nor does use bytes');

    # A CALL method can put anything in the place of its invocant.
    package IterVanishing {
        sub CALL { my $n = ++$_[0]{n}; $_[0] = undef if $n == 2; return $n }
    }
    @got = ();
    ok(!eval { for my $x (iter(bless({ n => 0 }, 'IterVanishing'), 5)) { push @got, $x } 1 }
           && $@ =~ /Can't call method "CALL" on an undefined value/,
       'a CALL method which undefines its invocant gets an ordinary error');
    is_deeply(\@got, [1, 2], '... after the items it had produced');
}

# map and grep draw on the source too, and share the buffer with a loop.
{
    my $n = 0;
    my $it;
    $it = iterator->new(sub {
        return ($n, $n * 10) if ++$n <= 4;
        $it->set_state(iterator::COMPLETED);
        return 'result';
    });
    my @got;
    for my $x (iter($it)) { push @got, $x; last }
    my ($one) = iter($it);
    push @got, "one $one", map { "map $_" } iter($it);
    is_deeply(\@got, [1, 'one 10', map { "map $_" } 2, 20, 3, 30, 4, 40],
       'a loop, an assignment and a map take turns at an iterator which returns pairs');
    is_deeply([map { $_ } iter($it)], [], 'a map over a completed iterator has no input');

    $n = 0;
    my @kept = grep { $_ % 2 } iter(sub { ++$n > 6 ? undef : $n }, undef);
    is_deeply(\@kept, [1, 3, 5], 'grep over a closure with a stop value');
    $n = 0;
    is(scalar(grep { $_ % 2 } iter(sub { ++$n > 6 ? undef : $n }, undef)), 3,
       'and in scalar context');

    $n = 0;
    my @nested = map { my $outer = $_; map { "$outer$_" } iter(gen { yield 'a', 'b'; return }) }
                 iter(sub { ++$n > 2 ? undef : $n }, undef);
    is_deeply(\@nested, [qw(1a 1b 2a 2b)], 'a map over one source inside a map over another');

    $n = 0;
    my @sorted = sort {
        my @inner = map { $_ } iter(sub { ++$n > 2 ? undef : $n }, undef);
        $a <=> $b
    } 3, 1, 2;
    is_deeply(\@sorted, [1, 2, 3], 'a map over a source inside a sort block');
}

# A glob is a source like any other callable.
{
    our $glob_calls = 0;
    sub iter_glob_source { return ++$glob_calls > 3 ? undef : $glob_calls }

    my @by_for;
    push @by_for, $_ for iter(*iter_glob_source, undef);
    $glob_calls = 0;
    my @by_map = map { $_ } iter(*iter_glob_source, undef);

    is_deeply(\@by_for, [1, 2, 3], 'for over a glob with a stop value');
    is_deeply(\@by_map, \@by_for, '... as map gives');
}

# A stored iterator is an ordinary value; iter() asks for its items.
{
    my $it = gen { yield 1; yield 2 };
    my @got;
    for ($it) { push @got, $_ }
    is(scalar(@got), 1, 'a loop over a stored iterator visits it once');
    ok(ref $got[0] eq ref $it, '... as the iterator itself');
    is_deeply([map { $_ } iter($it)], [1, 2], '... and iter() still drains it');
}

# iter() items among other items are pulled as the loop reaches them.
{
    my @log;
    my $n = 0;
    my $source = sub { push @log, "pull"; ++$n };
    for my $v ('a', iter($source, 3), 'b') { push @log, $v }
    is_deeply(\@log, ['a', 'pull', 1, 'pull', 2, 'pull', 'b'],
              'a mixed list pulls each item when the loop needs it');

    my @seen;
    for my $v (1, iter(gen { yield (2, 3) }), 4, iter(gen { yield (5) }), 6) {
        push @seen, $v;
    }
    is_deeply(\@seen, [1 .. 6], 'several iterators in one list');

    @seen = ();
    for my $v (iter(gen { return }), 'only') { push @seen, $v }
    is_deeply(\@seen, ['only'], 'an empty iterator contributes nothing');

    $n = 0;
    my $infinite = iterator->new(sub { ++$n });
    @seen = ();
    for my $v (0, iter($infinite), 'never') { push @seen, $v; last if $v == 2 }
    is_deeply(\@seen, [0, 1, 2], 'last stops an infinite iterator in a mixed list');
}

# Items, not calls, are the unit: several values from one call are all
# delivered, and a row may span iterators and ordinary items.
{
    my @seen;
    for my $v (iter(gen { yield (1, 2, 3); yield (4) })) { push @seen, $v }
    is_deeply(\@seen, [1, 2, 3, 4], 'every value of a multi-value yield is visited');

    @seen = ();
    for my ($a, $b) (iter(gen { yield (1, 2, 3) }), 4, iter(gen { yield (5) })) {
        push @seen, [$a, $b];
    }
    is_deeply([map { join ' ', map { $_ // 'undef' } @$_ } @seen],
              ['1 2', '3 4', '5 undef'],
              'rows span iterators and ordinary items');
}

# Outside a consumer that pulls, iter() in list context drains.
{
    my @all = iter(gen { yield (1, 2); yield 3 });
    is_deeply(\@all, [1, 2, 3], 'list assignment gets every item');
    is(join(',', iter(gen { yield ('x', 'y') })), 'x,y', 'a function argument list too');
    my $count = () = iter(gen { yield (1, 2, 3, 4) });
    is($count, 4, 'counting assignment drains');

    my @seen;
    for my $v (reverse iter(gen { yield (1, 2, 3) })) { push @seen, $v }
    is_deeply(\@seen, [3, 2, 1], 'reverse drains before the loop');

    my @pairs;
    for my ($i, $v) (indexed iter(gen { yield ('a', 'b') })) { push @pairs, "$i=$v" }
    is_deeply(\@pairs, ['0=a', '1=b'], 'indexed drains before the loop');

    my $ref = \&builtin::iter;
    is_deeply([$ref->(gen { yield (7, 8) })], [7, 8], 'a call through a reference drains');
}

# A list assignment to a fixed set of scalars takes only what it needs.
{
    my $calls = 0;
    my $it = iterator->new(sub { ++$calls });

    my ($first) = iter($it);
    is($first, 1, 'one scalar takes one item');
    is($calls, 1, '... and pulls no further');

    my ($x, undef, $z) = iter($it);
    is("$x $z", '2 4', 'undef takes a place too');
    is($calls, 4, '... and three places pull three items');

    my $gen = gen { yield (1, 2, 3); yield (4) };
    my ($p, $q) = iter($gen);
    is("$p $q", '1 2', 'several values from one call fill several places');
    is_deeply([map { $_ } iter($gen)], [3, 4], '... and the rest stay in the iterator');

    my $short = gen { yield (9) };
    my $count = (my ($m, $n) = iter($short));
    is($count, 1, 'the count is the number of items taken');
    ok(!defined $n, '... and missing items are undef');

    my $drip = gen { yield $_ for 1 .. 3 };
    my @rows;
    while (my ($v) = iter($drip)) { push @rows, $v }
    is_deeply(\@rows, [1, 2, 3], 'while loops over a list assignment from iter');

    my $rest = gen { yield (1, 2, 3) };
    my ($head, @tail) = iter($rest);
    is_deeply([$head, @tail], [1, 2, 3], 'an array on the left drains');
}

# An iterator which dies while iter() runs it has failed, and gives nothing
# more. Its exception is not changed.
{
    my $error;
    my $make = sub {
        my $calls = 0;
        my $throws = shift // sub { die $error };
        return iterator->new(sub { return $calls if ++$calls < 3; $throws->() });
    };
    my %consumer = (
        'a loop'  => sub { my $it = shift; my @got; push @got, $_ for iter($it); return @got },
        'a map'   => sub { my $it = shift; return map { $_ } iter($it) },
        'a list'  => sub { my $it = shift; return iter($it) },
        'a pair'  => sub { my $it = shift; my ($x, $y, $z) = iter($it); return $x },
    );

    for my $name (sort keys %consumer) {
        $error = bless [], 'IterError';
        my $it = $make->();
        my @got = eval { $consumer{$name}->($it) };
        is($@, $error, "$name gets the exception of an iterator which dies");
        ok($it->failed, '... which has failed');
        is_deeply([$consumer{$name}->($it)], $name eq 'a pair' ? [undef] : [], '... and gives nothing more');
    }

    # What goes wrong elsewhere is not the iterator's doing.
    my $it = $make->();
    eval { for my $x (iter($it)) { die "body\n" } };
    ok($@ eq "body\n" && $it->running, 'an exception in the body of a loop does not fail the iterator');

    $it = $make->();
    eval { my @x = map { die "body\n" } iter($it) };
    ok($@ eq "body\n" && $it->running, 'nor in the body of a map');

    {
        package IterBadStop;
        use overload 'eq' => sub { die "comparison\n" };
    }
    $it = $make->();
    eval { my @x = iter($it, bless [], 'IterBadStop') };
    ok($@ eq "comparison\n" && $it->running, 'nor in the comparison with a stop value');

    $it = iterator->new(sub { CORE::__SUB__->set_state(iterator::COMPLETED) if eval { die "caught\n" } || $@; return });
    is_deeply([iter($it)], [], 'an iterator may catch its own exception');
    ok($it->completed, '... and is not failed by it');

    $it = $make->();
    eval { $it->() for 1 .. 3 };
    ok($it->running, 'nor is one which is called directly');

    # A failure inside another iterator fails both.
    $error = "inner\n";
    my $inner = $make->();
    my $outer = iterator->new(sub { my @all = iter($inner); return @all });
    eval { my @x = iter($outer) };
    ok($@ eq "inner\n" && $inner->failed && $outer->failed, 'an iterator which another draws on fails both');
}

# An iterator with nothing in it ends without giving an item, and one which
# fails itself gives none either.
for my $ending ('COMPLETED', 'FAILED') {
    my $calls = 0;
    my $it = iterator->new(sub {
        ++$calls;
        CORE::__SUB__->set_state(iterator->can($ending)->());
        return 'result';
    });

    is_deeply([iter($it)], [], "an iterator which sets $ending at once has no items");
    is_deeply([map { $_ } iter($it)], [], '... then or later');
    is($calls, 1, '... and is called once');
}

# An iterator has one stream of items. What one iter() leaves behind is
# there for the next.
{
    my @batches = ([1, 2], [], [undef, 3], [4, 5, 6]);
    my $it = iterator->new(sub {
        return @{ shift @batches } if @batches;
        CORE::__SUB__->set_state(iterator::COMPLETED);
        return;
    });

    my @seen = my ($first) = iter($it);
    for (iter($it)) { push @seen, $_; last if @seen == 3 }
    push @seen, iter($it);

    is_deeply(\@seen, [1, 2, undef, 3, 4, 5, 6],
              'an assignment, a loop and a list share their place');
}

# A source with a CALL method is pulled in Perl, and the others in C. The
# stop comparison gives the same answer either way.
{
    package Test::Equal;
    use overload 'eq' => sub { ${ $_[0] } eq lc $_[1] }, '""' => sub { ${ $_[0] } };

    package IterQueue;
    sub CALL { shift @{$_[0]} }
}
for my $case (
    ['string',   [1, '1.0', 'x', 9], 'x',                                    '1 1.0'],
    ['undef',    ['', 0, undef, 9],  undef,                                  ' 0'],
    ['overload', ['a', 'END', 9],    bless(\(my $o = 'end'), 'Test::Equal'), 'a'],
) {
    my ($name, $values, $stop, $want) = @$case;

    my @queue = @$values;
    is(join(' ', iter(sub { shift @queue }, $stop)), $want,
       "$name stop value ends a plain sub");
    is(join(' ', iter(bless([@$values], 'IterQueue'), $stop)), $want,
       "$name stop value ends an object with CALL");
}

done_testing;

