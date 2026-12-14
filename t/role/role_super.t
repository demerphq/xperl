#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all_without_dynamic_extension('Time::HiRes');
}

use v5.42;
use feature 'class';
use async;
no warnings qw(experimental::class experimental::builtin);

# SUPER:: in a composed role method starts the search at the parent of the
# class the role was composed into, as if the method had been written there.

class LeftParent  { method describe { 'left' } }
class RightParent { method describe { 'right' } }

role Describing {
    method describe { 'role+' . $self->SUPER::describe }
}

class LeftChild  :isa(LeftParent)  :does(Describing) {}
class RightChild :isa(RightParent) :does(Describing) {}

{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    is(eval { LeftChild->new->describe }, 'role+left',
        'SUPER:: from a role method reaches the first consumer\'s parent');
    is(eval { RightChild->new->describe }, 'role+right',
        'the same role method reaches a second consumer\'s parent');
}

# The method cache for SUPER:: lookups must not leak one consumer's answer
# into the other, since both run the same optree.
{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    my @seen;
    my @objects = (LeftChild->new, RightChild->new);
    for my $round (1 .. 3) {
        push @seen, eval { $_->describe } // 'died' for @objects;
    }
    is("@seen", join(' ', ('role+left', 'role+right') x 3),
        'alternating consumers each keep their own SUPER:: target');
}

# A subclass of the consumer must not change the starting point. Resolving
# from the object's class would find the composed method again and recurse.
class LeftGrandchild :isa(LeftChild) {}
class LeftOverride :isa(LeftChild) {
    method describe { 'override+' . $self->SUPER::describe }
}

{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    is(eval { LeftGrandchild->new->describe }, 'role+left',
        'a subclass of the consumer resolves from the consumer\'s parent');
    is(eval { LeftOverride->new->describe }, 'override+role+left',
        'a subclass override can reach the composed method and beyond');
}

# A role consumed by another role is flattened into the final class.
role InnerDescribing {
    method describe { 'inner+' . $self->SUPER::describe }
}
role OuterDescribing :does(InnerDescribing) {}
class NestedChild :isa(RightParent) :does(OuterDescribing) {}

{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    is(eval { NestedChild->new->describe }, 'inner+right',
        'a method from a role consumed by a role uses the final consumer');
}

# A closure inside a role method sees the same consumer.
role ClosureDescribing {
    method describer { return sub { 'closure+' . $self->SUPER::describe } }
}
class ClosureChild :isa(LeftParent) :does(ClosureDescribing) {}

{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    is(eval { ClosureChild->new->describer->() }, 'closure+left',
        'a closure inside a role method uses the method\'s consumer');
}

# A string eval inside a role method sees the same consumer.
role EvalDescribing {
    method describe { return eval q{ 'eval+' . $self->SUPER::describe } }
}
class EvalChild :isa(LeftParent) :does(EvalDescribing) {}

{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    is(EvalChild->new->describe, 'eval+left',
        'a string eval inside a role method uses the method\'s consumer');
}

# A method name chosen at run time takes the same path.
role DynamicDescribing {
    method describe {
        my $name = 'SUPER::describe';
        return 'dynamic+' . $self->$name;
    }
}
role SuperCan {
    method resolves_super {
        my $found = $self->can('SUPER::describe');
        return defined $found && $found == RightParent->can('describe');
    }
}
class DynamicChild :isa(RightParent) :does(DynamicDescribing, SuperCan) {}

{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    is(eval { DynamicChild->new->describe }, 'dynamic+right',
        'a dynamic SUPER:: method name uses the consumer');
    ok(DynamicChild->new->resolves_super, 'can("SUPER::describe") uses the consumer');
}

# SUPER::new reaches the parent's constructor.
class CountingParent {
    field $value :param :reader;
    our @built;
    sub new ($class, %args) {
        push @built, $class;
        return $class->CONSTRUCT(%args);
    }
}

role Cloning {
    method rebuilt ($value) { return ref($self)->SUPER::new(value => $value) }
}

class CloningChild :isa(CountingParent) :does(Cloning) {
    sub new ($class, %args) { die "child constructor must be skipped\n" }
}

{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    my $original = CloningChild->CONSTRUCT(value => 1);
    @CountingParent::built = ();
    my $copy = eval { $original->rebuilt(2) };
    is(ref($copy), 'CloningChild', 'SUPER::new constructs the invocant class');
    is($copy && $copy->value, 2, 'SUPER::new passes its arguments through');
    is("@CountingParent::built", 'CloningChild',
        'SUPER::new reaches the parent constructor and skips the child\'s');
}

# An async role method keeps its consumer across a suspension.
class AsyncParent {
    async method total ($extra) {
        await XPerl::Task->delay(0);
        return 10 + $extra;
    }
}
class OtherAsyncParent {
    async method total ($extra) { return 100 + $extra }
}

role AsyncTotal {
    async method total ($extra) {
        await XPerl::Task->delay(0);
        return 1 + await $self->SUPER::total($extra);
    }
}

class AsyncChild      :isa(AsyncParent)      :does(AsyncTotal) {}
class OtherAsyncChild :isa(OtherAsyncParent) :does(AsyncTotal) {}

async sub both_totals () {
    my $left  = AsyncChild->new->total(5);
    my $right = OtherAsyncChild->new->total(7);

    # Observe both tasks, so a failure in one does not leave the other
    # unobserved.
    my $left_total  = eval { await $left }  // "died";
    my $right_total = eval { await $right } // "died";
    return [$left_total, $right_total];
}

{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    is(eval { run(AsyncChild->new->total(2)) }, 13,
        'an async role method reaches its consumer\'s parent');
    ok(eq_array(eval { run(both_totals()) } // [], [16, 108]),
        'interleaved async role methods keep their own consumers');
}

# Without a parent, the lookup fails against the consumer rather than the
# role, which has no parents at all.
class Orphan :does(Describing) {}

ok(!eval { Orphan->new->describe; 1 }, 'SUPER:: fails when the consumer has no parent');
{
    local $::TODO = 'SUPER:: in a role method resolves against the role';
    like($@, qr/via package "Orphan"/,
        'the failure names the consumer');
}

done_testing();
