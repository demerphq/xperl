#!perl
#
# Tests for the sub name index (sub_index_cvs() in gv.c), which records
# the packages that create a glob with one of the names listed in
# PERL_SUB_INDEX_NAMES in perl.h.

use strict;
use warnings;

use Config;
use Test::More;
use XS::APItest;

# Declared first, so these packages create their globs in this order.
package First  { sub FORK_CHILD { 'First' } }
sub FORK_CHILD { 'main' }
package Second { sub FORK_CHILD { 'Second' } sub FORK_EXIT { 'Second exit' } }
package NoSub  { our $FORK_CHILD = 1; }
package main;

sub names {
    my ($name) = @_;
    return map { $_->() } XS::APItest::sub_index::cvs($name);
}

is_deeply [ names('FORK_CHILD') ], [qw(First main Second)],
    'subs are found in the order their packages created the glob';
is_deeply [ names('FORK_EXIT') ], ['Second exit'],
    'a package without the sub contributes nothing';
is_deeply [ names('FORK_PARENT') ], [], 'a name nobody used has no subs';

# Every name sees the packages in one order, the order in which they first
# created any indexed glob, so the subs of one package can be paired.
eval q{
    package OrderA { sub FORK_PREPARE { 'A' } }
    package OrderB { sub FORK_PREPARE { 'B' } sub FORK_PARENT { 'B' } }
    package OrderA { sub FORK_PARENT { 'A' } }
    1;
} or die $@;
is_deeply [ grep { /^Order/ } XS::APItest::sub_index::stashes() ],
    [qw(OrderA OrderB)], 'packages are listed once, in first-creation order';
is_deeply [ grep { /^[AB]$/ } names('FORK_PARENT') ], [qw(A B)],
    'every name follows the same package order';

ok !eval { XS::APItest::sub_index::cvs('FORK_CHILDREN'); 1 },
    'only the listed names are indexed';

# Subs defined at run time, by string eval and by glob assignment.
eval q{ package Late { sub FORK_CHILD { 'Late' } } 1 } or die $@;
{
    no strict 'refs';
    *{'Glob::FORK_CHILD'} = sub { 'Glob' };
}
is_deeply [ names('FORK_CHILD') ], [qw(First main Second Late Glob)],
    'subs defined at run time are found after the earlier ones';

# An undefined sub is skipped, and keeps its place when redefined.
{
    no warnings 'redefine';
    undef &Second::FORK_CHILD;
    is_deeply [ names('FORK_CHILD') ], [qw(First main Late Glob)],
        'an undefined sub is skipped';
    eval q{ sub Second::FORK_CHILD { 'Second again' } 1 } or die $@;
    is_deeply [ names('FORK_CHILD') ],
        [ 'First', 'main', 'Second again', 'Late', 'Glob' ],
        'a redefined sub keeps its package\'s place';
}

# A sub aliased into another package is listed once.
{
    no strict 'refs';
    *{'Alias::FORK_CHILD'} = \&First::FORK_CHILD;
}
is_deeply [ names('FORK_CHILD') ],
    [ 'First', 'main', 'Second again', 'Late', 'Glob' ],
    'a sub aliased into another package is listed once';

# A package removed from the symbol table is skipped, and a freed stash
# leaves no dangling entry behind.
eval q{ package Doomed { sub FORK_CHILD { 'Doomed' } } 1 } or die $@;
is_deeply [ (names('FORK_CHILD'))[-1] ], ['Doomed'], 'Doomed is listed';
delete $main::{'Doomed::'};
is_deeply [ names('FORK_CHILD') ],
    [ 'First', 'main', 'Second again', 'Late', 'Glob' ],
    'a deleted package is skipped';
eval q{ package Later { sub FORK_CHILD { 'Later' } } 1 } or die $@;
is_deeply [ names('FORK_CHILD') ],
    [ 'First', 'main', 'Second again', 'Late', 'Glob', 'Later' ],
    'a package defined after a freed one is listed after the others';

# A method call through a subclass caches the inherited sub in the
# subclass's stash. That cache entry is not a hook of its own.
eval q{
    package Cached::Base { sub FORK_PARENT { 'Cached::Base' } }
    package Cached::Derived { our @ISA = ('Cached::Base') }
    1;
} or die $@;
my @before = names('FORK_PARENT');
Cached::Derived->FORK_PARENT;
is_deeply [ names('FORK_PARENT') ], \@before,
    'a method-cache entry is not listed';
undef &Cached::Base::FORK_PARENT;
Cached::Derived->can('FORK_PARENT');
ok !grep({ $_ eq 'Cached::Base' } names('FORK_PARENT')),
    'an undefined sub leaves no cached copy behind';

XS::APItest::sub_index::install('ByInit', 'FORK_EXIT', sub { 'ByInit' });
ok grep({ $_ eq 'ByInit' } names('FORK_EXIT')),
    'a glob made with gv_init_pvn() is indexed';

SKIP: {
    skip 'no threads', 1 unless $Config{useithreads};
    require threads;
    my $got = threads->create(sub { join ',', names('FORK_CHILD') })->join;
    is $got, 'First,main,Second again,Late,Glob,Later',
        'a new thread has a copy of the index';
}

done_testing;
