#!perl

BEGIN {
    chdir 't' if -d 't';
    require '../../../t/test.pl';
    set_up_inc('../../../lib');
}

use strict;
use warnings;
use feature 'lexical_subs';
use XS::APItest;
use generator;
use builtin 'iter';
no warnings 'experimental::builtin';

plan(tests => 24);

SKIP: {
    my $caller_names = scope_name_stack_address();
    skip 'requires debugging scope names', 3 unless $caller_names;
    my $owner = gen { yield scope_name_stack_address() };
    isnt($owner->(), $caller_names, 'a suspended context owns its scope names');
    is(scope_name_stack_address(), $caller_names, 'yield restores caller scope names');
    undef $owner;
    is(scope_name_stack_address(), $caller_names, 'cleanup restores caller scope names');
}

ok(process_state_roundtrip(), 'process state saves and restores');
is(process_scheduler_reject(), -1, 'scheduler rejects an incomplete setup');
ok(process_scheduler_switch(), 'scheduler alternates independent process states');

# Warm the same code before measuring, so cached pads and other first-use
# allocations do not look like values retained by an iterator invocation.
sub growth {
    my ($work) = @_;
    $work->();
    my $before = sv_count();
    $work->();
    return sv_count() - $before;
}

is(growth(sub {
    my $it = iterator->new(sub { 1 });
    iterator::state($it) for 1 .. 100;
}), 0, 'state lookups release their returned values');

is(growth(sub {
    my $it = gen { yield $_ for 1 .. 100 };
    my $count = grep { 0 } iter($it);
}), 0, 'native lazy consumption releases yielded values');

is(growth(sub {
    for (1 .. 20) {
        my $source = gen { yield [$_], [$_], [$_] for 1 .. 3 };
        for (iter($source)) { last }
        my ($next) = iter($source);
    }
}), 0, 'a partly consumed generator and its unread items are released');

is(growth(sub {
    for (1 .. 20) {
        my $it;
        $it = iterator->new(sub { undef $it; [1] });
        for (iter($it)) { last }
    }
}), 0, 'an iterator may release itself while it is called');

# Stepping one, from here and from the loop of another generator.
for my $kind ('iterator', 'generator') {
    my $make = sub {
        my $n = 0;
        return $kind eq 'generator'
            ? gen { my @sent = yield [$_], [$_] for 1 .. 5; return [], [] }
            : iterator->new(sub {
                  return ([$n], [$n]) if ++$n <= 5;
                  CORE::__SUB__->set_state(iterator::COMPLETED);
                  return [], [];
              });
    };

    is(growth(sub {
        for (1 .. 20) {
            my $it = $make->();
            my $items = 0;
            while ($it->step([], [])) { $items += () = $it->items }
            my @result = $it->result;
        }
    }), 0, "stepping a $kind releases its items and result");

    is(growth(sub {
        for (1 .. 20) {
            my $it = $make->();
            my $outer = gen {
                my @list = ([], $it->step([]), $it->step);
                yield $it->items while $it->step;
                return $it->result;
            };
            while ($outer->step) { my @items = $outer->items }
        }
    }), 0, "... as does stepping it inside a generator");

    is(growth(sub {
        for (1 .. 20) {
            my $it = $make->();
            my ($one) = iter($it);
            $it->step;
            my @kept = $it->items;
            $it->step;
        }
    }), 0, "... and stopping part-way");
}

is(growth(sub {
    for (1 .. 20) {
        my $it = iterator->new(sub { die ['error'] });
        eval { $it->step };
        eval { $it->step };
        $it = iterator->new(sub { die ['error'] });
        my $outer = gen { eval { $it->step }; eval { yield for iter($it) }; return };
        $outer->();
    }
}), 0, 'an iterator which dies in a step is released');

{
    package StopDies;
    use overload 'eq' => sub { die "comparison failed\n" };
}
is(growth(sub {
    for (1 .. 20) {
        my $stop = bless [], 'StopDies';
        eval { for (iter(sub { [1] }, $stop)) { } };
    }
}), 0, 'a stop comparison that dies releases the item');

is(growth(sub {
    my $it = gen { return };
    $it->() for 1 .. 100;
}), 0, 'completed calls release their argument arrays');

is(growth(sub {
    my $it = gen { my $value = yield() for 1 .. 100 };
    $it->();
    $it->(23, 24) for 1 .. 100;
}), 0, 'scalar yield expressions release resumed values');

is(growth(sub {
    my $it = gen { my @values = yield() for 1 .. 100 };
    $it->();
    $it->(23, 24) for 1 .. 100;
}), 0, 'list yield expressions release resumed values');

sub escaping_subs {
    gen {
        my $x = $_[0];
        my sub reader { $x }
        my $fail = yield [\&reader, sub { $x }];
        die "generator failed\n" if $fail;
        return $x;
    };
}
for my $exit (qw(return fail drop)) {
    is(growth(sub {
        for (1 .. 25) {
            my $owner = escaping_subs();
            my $readers = $owner->('value');
            if ($exit eq 'return') {
                $owner->();
            }
            elsif ($exit eq 'fail') {
                eval { $owner->(1) };
            }
            undef $owner;
            $_->() for @$readers;
        }
    }), 0, "escaped lexical and anonymous subs release their pads after $exit");
}
