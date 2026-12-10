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

my $calls = 0;
my $stream = iter(sub { ++$calls }, 5);
is($calls, 0, 'constructing iter does not call the producer');
{
    local $@ = 'earlier error';
    my $unused = iter(sub { 1 }, 2);
    is($@, 'earlier error', 'constructing an adapter preserves the current exception');
}
my @seen;
for ($stream) {
    is($calls, $_, 'for pulls one item before entering the body');
    push @seen, $_;
    last if $_ == 2;
}
is_deeply(\@seen, [1, 2], 'last stops an unbounded producer immediately');
is($calls, 2, 'last does not request another item');
@seen = ();
push @seen, $_ for $stream;
is_deeply(\@seen, [3, 4], 'a later loop resumes the same adapter');
is($calls, 5, 'the stop value is consumed but not returned');
is_deeply([map { $_ } $stream], [], 'completed adapter stays empty');

my $batch = iter(gen { yield (); yield undef; yield (0, ''); return (7, 8) });
@seen = ();
for ($batch) { push @seen, $_; last }
is_deeply(\@seen, [undef], 'empty yields are skipped and undef is a value');
is_deeply([map { $_ } $batch], [0, ''],
          'a pending yield survives an early last, and returned values are not items');

my $direct = iter(gen { yield undef; yield 42 });
ok(!defined $direct->(), 'direct scalar call returns yielded undef');
ok(!$direct->completed, 'yielded undef does not mean completion');
is($direct->(), 42, 'direct scalar call returns the value, not its count');
is_deeply([$direct->()], [], 'direct list call reports completion');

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
eval { iter(sub { 1 }) };
like("$@", qr/requires a stop value/, 'plain callable requires an explicit stop');

{
    package IterCallable;
    use overload '&{}' => sub { sub { die "wrong call path\n" } }, fallback => 1;
    sub can { return }
    sub CALL { ++$_[0]{calls} }
}
my $object = bless { calls => 0 }, 'IterCallable';
is_deeply([map { $_ } iter($object, 3)], [1, 2], 'CALL takes precedence over call overload');
{
    package IterOverload;
    use overload '&{}' => sub { my $self = shift; sub { ++$self->{calls} } }, fallback => 1;
}
$object = bless { calls => 0 }, 'IterOverload';
is_deeply([map { $_ } iter($object, 3)], [1, 2], 'call overload works without CALL');

my ($recursive, $recursive_calls);
$recursive = iter(sub {
    if (!$recursive_calls++) {
        my @end = $recursive->();
        return 42;
    }
    return 0;
}, 0);
is_deeply([$recursive->()], [], 'completion during a recursive pull remains final');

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

my $replace = iter(gen { yield 1; yield 2 });
@seen = ();
for ($replace) {
    push @seen, $_;
    $replace = iter(gen { yield 99 });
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
@seen = ();
push @seen, $_ for @single;
is_deeply(\@seen, [4, 5], 'sole adapter in an array follows the list path');
my $stored = iter(gen { yield 9 });
@seen = ();
push @seen, $_ for (1, $stored, 2);
is_deeply(\@seen, [1, $stored, 2], 'mixed list retains an adapter as an ordinary value');
my @indexed;
for my ($index, $value) (indexed($stored)) { push @indexed, $index, $value }
is_deeply(\@indexed, [0, $stored], 'indexed optimization does not consume a stored adapter');

{
    package IterTied;
    sub TIESCALAR { bless [$_[1]], $_[0] }
    sub FETCH { $_[0][0] }
}
tie my $tied, 'IterTied', $stored;
my $previous = $tied;
(tied $tied)->[0] = 77;
is_deeply([map { $_ } $tied], [77], 'a tied scalar with a stale adapter reference is ordinary data');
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
    my $unbounded = iter(sub { ++$calls }, -1);
    OUTER: for (1) {
        if ($consumer eq 'map') {
            map { last OUTER if $_ == 3; $_ } $unbounded;
        }
        else {
            grep { last OUTER if $_ == 3; 1 } $unbounded;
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
    my $input = iter(sub { ++$n <= 1000 ? IterLifetime->new : undef }, undef);
    if ($consumer eq 'map') { map { $_ } $input }
    else { grep { 1 } $input }
    is($IterLifetime::live, 0, "void $consumer releases its inputs");
    cmp_ok($IterLifetime::maximum, '<=', 2,
           "void $consumer retains bounded input storage");
}

# A for loop resumes a generator itself and does not call the adapter for
# each item. The two share the adapter's buffer, so they can be mixed.
{
    my $make = sub { return iter(gen { yield 1, 2, 3; yield 4; return }) };

    my $adapter = $make->();
    @seen = ();
    for ($adapter) { push @seen, $_; last }
    push @seen, map { $adapter->() } 1 .. 3;
    is_deeply(\@seen, [1, 2, 3, 4], 'direct calls carry on where a loop stopped');
    ok(!$adapter->completed, 'the adapter is not complete on its last item');
    is_deeply([$adapter->()], [], 'but on the call after it');
    ok($adapter->completed, 'as its generator is');

    $adapter = $make->();
    @seen = ($adapter->());
    push @seen, $_ for $adapter;
    is_deeply(\@seen, [1, 2, 3, 4], 'a loop carries on where a direct call stopped');
    ok($adapter->completed, 'and leaves the adapter complete');

    $adapter = iter(gen { yield $_ for 1 .. 6; return });
    @seen = ();
    for my $outer ($adapter) {
        for my $inner ($adapter) { push @seen, "$outer.$inner"; last if $inner == 3 }
    }
    is_deeply(\@seen, ['1.2', '1.3', '4.5', '4.6'], 'nested loops share one adapter');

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
# and a "yield from" do.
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

    my $delegates = gen { my @result = yield from $make->(); yield "got @result"; return };
    is_deeply([map { $_ } iter($delegates)], [1, 2, 3, 'got result more'],
              'and so does a yield from');

    # An iterator written by hand has no call after its last item. It marks
    # itself complete as it hands that item over, and the item counts.
    my @queue = (1, 2);
    my $manual;
    $manual = iterator->new(sub {
        my $item = shift @queue;
        $manual->set_state(iterator::COMPLETED) unless @queue;
        return $item;
    });
    is_deeply([map { $_ } iter($manual)], [1, 2],
              'the last item of a hand-written iterator is still an item');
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
        my $item = shift @queue;
        $manual->set_state(iterator::COMPLETED) unless @queue;
        return $item;
    });
    bless $manual, 'generator';
    @seen = ();
    push @seen, $_ for iter($manual);
    is_deeply(\@seen, [1, 2, 3], 'an iterator blessed into generator keeps its last item');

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
    ok(!eval { iter(IterNotOne->new); 1 }, 'ITER has to return an iterator or a generator');

    package IterPlain { sub new { return bless [], $_[0] } }
    ok(!eval { iter(IterPlain->new); 1 }, 'an object with no ITER method still needs a stop value');
}

# A for loop draws on the source itself and does not call the adapter. It
# has to give what calling the adapter gives, for every kind of source.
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
            sub { my $n = 0; iter(sub { ++$n > 4 ? undef : $n }, undef) },
            [1, 2, 3, 4],
        'a closure with a string stop value',
            sub { my @v = qw(a b END c); iter(sub { shift @v }, 'END') },
            ['a', 'b'],
        'a closure which returns a list',
            sub { my $n = 0; iter(sub { ++$n > 3 ? undef : ($n, $n * 10) }, undef) },
            [10, 20, 30],
        'a closure which returns nothing',
            sub { my $n = 0; iter(sub { ++$n > 2 ? 'x' : () }, 'x') },
            [undef, undef],
        'an undef stop value does not match an empty string',
            sub { my @v = ('a', '', 'b', undef, 'c'); iter(sub { shift @v }, undef) },
            ['a', '', 'b'],
        'an empty stop value does not match undef',
            sub { my @v = ('a', undef, 'b', '', 'c'); iter(sub { shift @v }, '') },
            ['a', undef, 'b'],
        'a stop value is compared as a string',
            sub { my @v = (1, 2.0, '3.0', 3, 4); iter(sub { shift @v }, 3) },
            [1, 2, '3.0'],
        'a stop value is compared through overloading',
            sub {
                my @v = map { my $x = $_; bless \$x, 'IterStringy' } qw(a b z c);
                iter(sub { shift @v }, 'z');
            },
            ['a', 'b'],
        'an iterator',
            sub { iter($completing->(4, sub { $_[0] })) },
            [1, 2, 3, 4],
        'an iterator which returns several values',
            sub { iter($completing->(3, sub { ($_[0], $_[0] * 10) })) },
            [1, 10, 2, 20, 3, 30],
        'an iterator which returns nothing on some calls',
            sub { iter($completing->(6, sub { $_[0] % 2 ? () : $_[0] })) },
            [2, 4, 6],
        'an iterator which returns values as it completes',
            sub { iter($completing->(2, sub { $_[0] }, ['last', 'two'])) },
            [1, 2, 'last', 'two'],
        'an iterator with a stop value',
            sub { my $n = 0; iter(iterator->new(sub { $n += 2; ($n - 1, $n) }), 4) },
            [1, 2, 3],
        'a generator',
            sub { iter(gen { yield $_ for 1 .. 4; return 99 }) },
            [1, 2, 3, 4],
        'a generator with a stop value',
            sub { iter(gen { yield 1, 2, 3; yield 4, 5, 6; return 99 }, 5) },
            [1, 2, 3, 4],
        'an object with a CALL method',
            sub { iter(IterCounter->new, undef) },
            [1, 2, 3, 4],
    );

    while (my ($name, $make, $expected) = splice @sources, 0, 3) {
        my (@by_for, @by_call, @by_map);

        push @by_for, $_ for $make->();

        my $adapter = $make->();
        while ($adapter->running) {
            my @values = $adapter->();
            last unless @values || $adapter->running;
            push @by_call, @values;
        }

        @by_map = map { $_ } $make->();

        no warnings 'uninitialized';
        is_deeply(\@by_for, $expected, "for over $name");
        is_deeply(\@by_call, \@by_for, "... as calls of the adapter give");
        is_deeply(\@by_map, \@by_for, "... and as map gives");
    }
}

# The loop and the adapter share one buffer, so they can take turns.
{
    my $n = 0;
    my $it = iter(sub { ++$n > 6 ? undef : $n }, undef);
    my @got;
    for my $x ($it) { push @got, $x; last if $x == 2 }
    push @got, 'call ' . $it->();
    for my $x ($it) { push @got, $x }
    is_deeply(\@got, [1, 2, 'call 3', 4, 5, 6], 'a loop, a call and a loop take turns at a closure');
    ok($it->completed, 'and the loop completes the adapter');

    $n = 0;
    $it = iter(sub { ++$n > 5 ? undef : $n }, undef);
    @got = ();
    for my ($x, $y) ($it) { push @got, "$x:" . ($y // 'undef') }
    is_deeply(\@got, ['1:2', '3:4', '5:undef'], 'a loop over several variables fills the last row with undef');
}

# What the source does around its values.
{
    my $n = 0;
    my $it = iter(sub { die "source died\n" if ++$n == 2; $n > 4 ? undef : $n }, undef);
    my @got;
    ok(!eval { for my $x ($it) { push @got, $x } 1 }, 'a source which dies ends the loop');
    is($@, "source died\n", 'with its exception');
    for my $x ($it) { push @got, $x }
    is_deeply(\@got, [1, 3, 4], 'and a later loop carries on, as the adapter would');

    $n = 0;
    my $self;
    $self = iter(sub { $self->set_state(iterator::COMPLETED) if ++$n == 3; $n }, undef);
    @got = ();
    for my $x ($self) { push @got, $x }
    is_deeply(\@got, [1, 2], 'a source which completes the adapter ends the loop there');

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
        $counted->set_state(iterator::COMPLETED) if ++$n > 1;
        return wantarray ? 'list' : 'scalar';
    });
    for my $x (iter($counted)) { push @got, $x }
    is_deeply(\@got, ['list', 'list'], 'an iterator is called in list context');
}

# A source which is called from C cannot leave for a loop outside the call.
for my $control (qw(next last redo)) {
    my $leaving = sub {
        my $n = 0;
        return iter(sub {
            if (++$n == 2) {
                no warnings 'exiting';
                next OUTER if $control eq 'next';
                last OUTER if $control eq 'last';
                redo OUTER;
            }
            return $n > 4 ? undef : $n;
        }, undef);
    };

    my @got;
    my $ok = eval { OUTER: for my $x ($leaving->()) { push @got, $x } 1 };
    ok(!$ok && $@ =~ /Label not found for "$control OUTER"/,
       "a source cannot leave a for loop with $control");
    is_deeply(\@got, [1], '... and the items before it were delivered');

    @got = ();
    $ok = eval { OUTER: for my $pass (1) { @got = map { $_ } $leaving->() } 1 };
    ok(!$ok && $@ =~ /Label not found for "$control OUTER"/,
       "nor a loop around a map with $control");
}

# The same without a label: the producer has no loop of its own to leave,
# and must not find one inside the machinery which calls it.
for my $control (qw(next last)) {
    my $leaving = sub {
        my $n = 0;
        return iter(sub {
            if (++$n == 2) {
                no warnings 'exiting';
                next if $control eq 'next';
                last;
            }
            return $n > 4 ? undef : $n;
        }, undef);
    };
    my $refused = qr/Can't "$control" outside a loop block/;

    ok(!eval { for my $x ($leaving->()) { } 1 } && $@ =~ $refused,
       "a source cannot leave a for loop with a bare $control");
    ok(!eval { my @got = map { $_ } $leaving->(); 1 } && $@ =~ $refused,
       "... nor a map");
    ok(!eval { my $n = grep { 1 } $leaving->(); 1 } && $@ =~ $refused,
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

    # A source which calls its own adapter leaves values in the buffer.
    my @reentered;
    for my $consumer (qw(for map)) {
        my ($adapter, $it);
        my $n = 0;
        $it = iterator->new(sub {
            my $call = ++$n;
            if ($call == 1) { my $inner = $adapter->(); return ('outer', "got $inner") }
            if ($call >= 4) { $it->set_state(iterator::COMPLETED); return }
            return ("a$call", "b$call");
        });
        $adapter = iter($it);

        my @got;
        if ($consumer eq 'for') { push @got, $_ for $adapter }
        else                    { @got = map { $_ } $adapter }
        push @reentered, "@got";
    }
    is($reentered[0], 'b2 outer got a2 a3 b3',
       'values which a re-entrant source left in the buffer come first');
    is($reentered[1], $reentered[0], '... through map as well');

    # The stop value is compared as the adapter compares it, whatever
    # pragmas are in force around the loop.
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

# map and grep draw on the source too, and share the buffer with a loop
# and with direct calls.
{
    my $n = 0;
    my $it;
    $it = iterator->new(sub {
        $it->set_state(iterator::COMPLETED) if ++$n >= 4;
        return ($n, $n * 10);
    });
    my $adapter = iter($it);

    my @got;
    for my $x ($adapter) { push @got, $x; last }
    push @got, 'call ' . $adapter->();
    push @got, map { "map $_" } $adapter;
    is_deeply(\@got, [1, 'call 10', map { "map $_" } 2, 20, 3, 30, 4, 40],
       'a loop, a call and a map take turns at an iterator which returns pairs');
    ok($adapter->completed, 'and the map completes the adapter');
    is_deeply([map { $_ } $adapter], [], 'a map over a completed adapter has no input');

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
    $glob_calls = 0;
    my $adapter = iter(*iter_glob_source, undef);
    my @by_call;
    while ($adapter->running) { my @v = $adapter->(); push @by_call, @v }

    is_deeply(\@by_for, [1, 2, 3], 'for over a glob with a stop value');
    is_deeply(\@by_map, \@by_for, '... as map gives');
    is_deeply(\@by_call, \@by_for, '... and as calls of the adapter give');
}

done_testing;
