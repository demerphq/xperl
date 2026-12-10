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
for (iter($stream)) {
    is($calls, $_, 'for pulls one item before entering the body');
    push @seen, $_;
    last if $_ == 2;
}
is_deeply(\@seen, [1, 2], 'last stops an unbounded producer immediately');
is($calls, 2, 'last does not request another item');
@seen = ();
push @seen, $_ for iter($stream);
is_deeply(\@seen, [3, 4], 'a later loop resumes the same adapter');
is($calls, 5, 'the stop value is consumed but not returned');
is_deeply([map { $_ } iter($stream)], [], 'completed adapter stays empty');

my $batch = iter(gen { yield (); yield undef; yield (0, ''); return (7, 8) });
@seen = ();
for (iter($batch)) { push @seen, $_; last }
is_deeply(\@seen, [undef], 'empty yields are skipped and undef is a value');
is_deeply([map { $_ } iter($batch)], [0, '', 7, 8],
          'pending yield and final return values survive an early last');

my $direct = iter(gen { yield undef; yield 42 });
ok(!defined $direct->(), 'direct scalar call returns yielded undef');
ok($direct->more, 'yielded undef does not mean the end');
is($direct->(), 42, 'direct scalar call returns the value, not its count');
is_deeply([$direct->()], [], 'direct list call reports completion');

is_deeply([map { $_ } iter(gen { return (1, 2, 3) }, 'never')], [1, 2, 3],
          'native completion applies even when a stop value is supplied');
is_deeply([map { $_ } iter(gen { return (1, 2, 3) }, 2)], [1],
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
my $partial = iter($batched);
for (iter($partial)) { last }
is_deeply([map { $_ } iter($partial)], [2, 3, 4],
          'the rest of a batch survives an early last');
ok(!$partial->more, 'the iterator has ended');
is_deeply([map { $_ } iter($partial)], [], 'and stays ended');

@batches = ([5], [], [6]);
my $ended = iter($batched);
is($ended->(), 5, 'a direct call takes an item');
ok(!$ended->more, 'more finds the empty list');
is_deeply([$ended->()], [], 'a direct call after the end gives nothing');
is(scalar @batches, 1, 'and does not call the source again');

# A producer's state decides when it ends, and an empty list does not.
require producer;
@batches = ([1], [], [2]);
my $stateful = producer->new(sub {
    CORE::__SUB__->set_state(producer::COMPLETED) if @batches == 1;
    return @{shift @batches};
});
is_deeply([map { $_ } iter($stateful)], [1, 2],
          'an empty batch does not end a producer');

# A stop value ends a producer early.
@batches = ([1], [], [2, 'stop'], [3]);
$stateful = producer->new(sub {
    CORE::__SUB__->set_state(producer::COMPLETED) if @batches == 1;
    return @{shift @batches};
});
is_deeply([map { $_ } iter($stateful, 'stop')], [1, 2],
          'a producer ends at a stop value');
ok($stateful->running, 'without changing its state');

# Something that cannot be called is rejected at once.
for my $source (undef, 'name', [1, 2], {}) {
    my $ok = eval { my $it = iter($source); 1 };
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
for (iter($replace)) {
    push @seen, $_;
    $replace = iter(gen { yield 99 });
}
is_deeply(\@seen, [1, 2], 'reassigning the source variable does not redirect a loop');

$calls = 0;
is_deeply([map { is($calls, $_, 'map input is pulled lazily'); ($_ * 2, $_ * 3) }
           iter(sub { ++$calls }, 4)], [2, 3, 4, 6, 6, 9],
          'map collects each block result');
is(scalar(map { ($_, $_) } iter(gen { return (1, 2, 3) })), 6,
   'scalar map counts output values');
is_deeply([map { () } iter(gen { return (1, 2, 3) })], [],
          'map may return no values on every iteration');
is_deeply([map { () } 1 .. 10], [], 'ordinary empty map remains safe');

$calls = 0;
is_deeply([grep { is($calls, $_, 'grep input is pulled lazily'); $_ % 2 }
           iter(sub { ++$calls }, 5)], [1, 3], 'grep retains accepted inputs');
is(scalar(grep { $_ % 2 } iter(gen { return (1, 2, 3) })), 2,
   'scalar grep counts accepted inputs');
is_deeply([grep { $_ *= 10; 1 } iter(gen { return (1, 2) })], [10, 20],
          'grep returns edits to its current input');
is_deeply([map { my $n = $_; map { $n + $_ } iter(gen { return (10, 20) }) }
           iter(gen { return (1, 2) })], [11, 21, 12, 22],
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

my @single = (iter(gen { return (4, 5) }));
is_deeply(\@single, [4, 5], 'a list assignment drains iter now');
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
(tied $tied)->[0] = gen { return (6, 7) };
is_deeply([map { $_ } iter($tied)], [6, 7], 'explicit iter snapshots a tied source');

our @shrinking = ($stored, 42);
@seen = ();
for (reverse @shrinking) {
    push @seen, $_;
    pop @shrinking if @seen == 1;
}
is_deeply(\@seen, [42, $stored], 'shrinking an array cannot turn a mixed list into an iterator source');

@seen = ();
for my ($a, $b) (iter(gen { return (1, 2, 3) })) { push @seen, $a, $b }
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
    my $input = iter(sub { ++$n <= 1000 ? IterLifetime->new : undef }, undef);
    if ($consumer eq 'map') { map { $_ } iter($input) }
    else { grep { 1 } iter($input) }
    is($IterLifetime::live, 0, "void $consumer releases its inputs");
    cmp_ok($IterLifetime::maximum, '<=', 2,
           "void $consumer retains bounded input storage");
}

# A stored iterator is an ordinary value; iter() asks for its items.
{
    my $it = iter(gen { yield 1; yield 2 });
    my @got;
    for ($it) { push @got, $_ }
    is(scalar(@got), 1, 'a loop over a stored iterator visits it once');
    ok(ref $got[0] eq ref $it, '... as the iterator itself');
    is_deeply([map { $_ } iter($it)], [1, 2], '... and iter() still drains it');

    my $object = iter(gen { yield 5 });
    ok(ref $object, 'iter in scalar context returns the iterator');
}

# iter() items among other items are pulled as the loop reaches them.
{
    my @log;
    my $n = 0;
    my $it = iter(sub { push @log, "pull"; ++$n }, 3);
    for my $v ('a', iter($it), 'b') { push @log, $v }
    is_deeply(\@log, ['a', 'pull', 1, 'pull', 2, 'pull', 'b'],
              'a mixed list pulls each item when the loop needs it');

    my @seen;
    for my $v (1, iter(gen { return (2, 3) }), 4, iter(gen { return (5) }), 6) {
        push @seen, $v;
    }
    is_deeply(\@seen, [1 .. 6], 'several iterators in one list');

    @seen = ();
    for my $v (iter(gen { return () }), 'only') { push @seen, $v }
    is_deeply(\@seen, ['only'], 'an empty iterator contributes nothing');

    $n = 0;
    my $infinite = iter(sub { ++$n }, -1);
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
    for my ($a, $b) (iter(gen { yield (1, 2, 3) }), 4, iter(gen { return (5) })) {
        push @seen, [$a, $b];
    }
    is_deeply([map { join ' ', map { $_ // 'undef' } @$_ } @seen],
              ['1 2', '3 4', '5 undef'],
              'rows span iterators and ordinary items');
}

# Outside a consumer that pulls, iter() in list context drains.
{
    my @all = iter(gen { yield (1, 2); return 3 });
    is_deeply(\@all, [1, 2, 3], 'list assignment gets every item');
    is(join(',', iter(gen { return ('x', 'y') })), 'x,y', 'a function argument list too');
    my $count = () = iter(gen { return (1, 2, 3, 4) });
    is($count, 4, 'counting assignment drains');

    my @seen;
    for my $v (reverse iter(gen { return (1, 2, 3) })) { push @seen, $v }
    is_deeply(\@seen, [3, 2, 1], 'reverse drains before the loop');

    my @pairs;
    for my ($i, $v) (indexed iter(gen { return ('a', 'b') })) { push @pairs, "$i=$v" }
    is_deeply(\@pairs, ['0=a', '1=b'], 'indexed drains before the loop');

    my $ref = \&builtin::iter;
    is_deeply([$ref->(gen { return (7, 8) })], [7, 8], 'a call through a reference drains');
}

# A list assignment to a fixed set of scalars takes only what it needs.
{
    my $calls = 0;
    my $it = iter(sub { ++$calls }, -1);

    my ($first) = iter($it);
    is($first, 1, 'one scalar takes one item');
    is($calls, 1, '... and pulls no further');

    my ($x, undef, $z) = iter($it);
    is("$x $z", '2 4', 'undef takes a place too');
    is($calls, 4, '... and three places pull three items');

    my $gen = iter(gen { yield (1, 2, 3); yield (4) });
    my ($p, $q) = iter($gen);
    is("$p $q", '1 2', 'several values from one call fill several places');
    is_deeply([map { $_ } iter($gen)], [3, 4], '... and the rest stay in the iterator');

    my $short = iter(gen { return (9) });
    my $count = (my ($m, $n) = iter($short));
    is($count, 1, 'the count is the number of items taken');
    ok(!defined $n, '... and missing items are undef');

    my $drip = iter(gen { yield $_ for 1 .. 3 });
    my @rows;
    while (my ($v) = iter($drip)) { push @rows, $v }
    is_deeply(\@rows, [1, 2, 3], 'while loops over a list assignment from iter');

    my $rest = iter(gen { return (1, 2, 3) });
    my ($head, @tail) = iter($rest);
    is_deeply([$head, @tail], [1, 2, 3], 'an array on the left drains');
}

done_testing;
