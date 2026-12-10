#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;
use feature 'state';
use Config;
BEGIN {
    skip_all('requires interpreter threads') unless $Config{useithreads};
}
use threads;
use generator;
use builtin 'iter';
no warnings 'experimental::builtin';

sub is_deeply {
    my ($got, $expected, $name) = @_;
    ok(eq_array($got, $expected), $name);
}

my $n = 0;
my $plain = iterator->new(sub {
    return $n if ++$n <= 3;
    CORE::__SUB__->set_state(iterator::COMPLETED);
    return;
});
my ($first) = iter($plain);
is($first, 1, 'parent consumes the first value');
is_deeply(threads->create(sub { [map { $_ } iter($plain)] })->join, [2, 3],
          'child consumes its own copy of an iterator');
is_deeply([map { $_ } iter($plain)], [2, 3], 'child does not change the parent iterator');

my @batches = ([10, 20], [30]);
my $batched = iterator->new(sub {
    return @{shift @batches} if @batches;
    CORE::__SUB__->set_state(iterator::COMPLETED);
    return;
});
($first) = iter($batched);
is($first, 10, 'parent leaves part of a batch unread');
is_deeply(threads->create(sub { [map { $_ } iter($batched)] })->join, [20, 30],
          'child has its own copy of the unread items');
is_deeply([map { $_ } iter($batched)], [20, 30], 'and the parent keeps its own');

my $finished = iterator->new(sub {
    CORE::__SUB__->set_state(iterator::COMPLETED);
    return 'result', $n;
});
() = iter($finished);
is_deeply(threads->create(sub { [$finished->result] })->join, ['result', $n],
          'child has its own copy of a result');
is_deeply([$finished->result], ['result', $n], 'and the parent keeps its own');

my $stepped = iterator->new(sub { return 'item', ++$n });
$stepped->step;
is_deeply(threads->create(sub { my @had = $stepped->items; $stepped->step; [@had, $stepped->items] })->join,
          ['item', $n, 'item', $n + 1], 'child has its own copy of the items of a step');
is_deeply([$stepped->items], ['item', $n], 'and the parent keeps its own');

{
    use feature 'generator';
    my $bare = gen { yield 7 };
    ok(threads->create(sub { !defined iterator::state($bare) })->join,
       'generator continuation is skipped when a thread is created');
    is($bare->(), 7, 'parent generator remains usable after cloning');
}

my $loop_source = sub { state $i = 0; ++$i };
for my $value (iter($loop_source, 3)) {
    is(threads->create(sub { $value })->join, $value,
       'cloning an active foreach keeps the current loop value');
}

sub thread_owner {
    gen {
        my ($park_first, $label) = @_;
        yield 'ready' if $park_first;
        my $joined = threads->create(sub { "child $_[0]" }, $label)->join;
        my $comparisons = 0;
        my @sorted = sort { ++$comparisons; $a cmp $b } qw(two one);
        yield [$joined, "@sorted", $comparisons > 0];
        return "done $label";
    };
}
for my $park_first (0, 1) {
    my $g = thread_owner();
    my $label = $park_first ? 'resumed call' : 'initial call';
    my $result = $g->($park_first, $label);
    if ($park_first) {
        is($result, 'ready', 'owner suspends before creating a thread');
        $result = $g->();
    }
    is_deeply($result, ["child $label", 'one two', 1],
              "thread creation and sort callbacks return to the generator on its $label");
    is($g->(), "done $label", "generator finishes after creating a thread on its $label");
}

done_testing;
