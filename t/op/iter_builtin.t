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

done_testing;
