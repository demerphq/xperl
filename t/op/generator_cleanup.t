#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}
use strict;
use warnings;
use generator;

sub abandon { undef $_[0] }

{
    package GeneratorCleanupGuard;
    sub DESTROY { $_[0]->() }
}

my @seen;
{
    local $_ = 'caller';
    my $g = gen {
        $_ = 'owner';
        my $guard = bless sub {
            push @seen, $_;
            $_ = 'cleanup';
        }, 'GeneratorCleanupGuard';
        yield 1;
    };
    is($g->(), 1, 'generator suspends with live cleanup');
    abandon($g);
    is(join(',', @seen), 'owner', 'abandoned scope cleanup sees its own topic');
    is($_, 'caller', 'abandoned scope cleanup preserves the caller topic');
}

sub abandon_with_arguments {
    my $caller_arguments = \@_;
    my $owner_arguments;
    my $g = gen {
        $owner_arguments = \@_;
        yield $_[0];
    };
    is($g->('owner argument'), 'owner argument', 'generator has its own arguments');
    abandon($g);
    is(\@_, $caller_arguments, 'abandonment preserves the caller argument array identity');
    is(join(',', @_), 'caller argument', 'abandonment restores the caller argument array');
    is(join(',', @$owner_arguments), 'owner argument', 'escaped argument array keeps its contents');
}
abandon_with_arguments('caller argument');

{
    local $_ = 'temporary caller';
    my @topics;
    my $g = gen {
        $_ = 'temporary owner';
        my @pending = (
            bless(sub {
                push @topics, $_;
                my $text = join '', map { "temporary $_" } 1 .. 4096;
                die "missing temporary data" unless length $text;
            }, 'GeneratorCleanupGuard'),
            scalar(yield 'pending list')
        );
    };
    is($g->(), 'pending list', 'temporary survives yield in an unfinished list');
    abandon($g);
    is(join(',', @topics), 'temporary owner', 'temporary is destroyed once under its owner');
    is($_, 'temporary caller', 'temporary cleanup preserves the caller topic');
}

# Cleanup may abandon a second execution while the first is unwinding.
{
    local $_ = 'outside';
    my @order;
    my $inner = gen {
        $_ = 'inner';
        my $guard = bless sub {
            push @order, $_;
            $_ = 'inner cleanup';
        }, 'GeneratorCleanupGuard';
        yield 1;
    };
    my $outer = gen {
        $_ = 'outer';
        my $guard = bless sub {
            push @order, $_;
            undef $inner;
            push @order, $_;
        }, 'GeneratorCleanupGuard';
        yield 2;
    };
    is($inner->(), 1, 'inner execution suspends');
    is($outer->(), 2, 'outer execution suspends');
    undef $outer;
    is(join(',', @order), 'outer,inner,outer',
       'nested abandonment restores each cleanup environment');
    is($_, 'outside', 'nested abandonment preserves the caller topic');
}

{
    package GeneratorCleanupTie;
    our ($fail, $failure);
    sub TIESCALAR { bless {value => 'outside'}, shift }
    sub FETCH { $_[0]{value} }
    sub STORE {
        my ($self, $value) = @_;
        if ($fail && $value eq 'outside') {
            --$fail;
            die($failure // "cleanup store failed\n");
        }
        $self->{value} = $value;
    }
}
# Tied element restoration can run Perl code. It must finish before yield,
# rather than leave an unsafe restore for a suspended owner's cleanup.
{
    local $_ = 'cleanup caller';
    our @tied;
    tie $tied[0], 'GeneratorCleanupTie';
    my ($caught, $cleaned) = (0, 0);
    my $g = gen {
        $_ = 'cleanup owner';
        my $guard = bless sub { ++$cleaned }, 'GeneratorCleanupGuard';
        {
            local $tied[0] = 'inside';
            eval { yield 'blocked' };
            $caught = $@;
            is($tied[0], 'inside', 'caught rejection retains the tied local');
        }
        yield 'safe';
    };
    is($g->(), 'safe', 'generator yields after the tied local ends');
    like($caught, qr/unsupported localization/, 'tied local rejects suspension');
    is($tied[0], 'outside', 'scope exit restores the tied element');
    is($cleaned, 0, 'rejection does not destroy the generator scope');
    abandon($g);
    is($cleaned, 1, 'abandonment destroys the surviving lexical guard once');
    is($_, 'cleanup caller', 'abandonment preserves the caller topic');
    untie $tied[0];
}

{
    our @fatal_tied;
    tie $fatal_tied[0], 'GeneratorCleanupTie';
    my $g = gen {
        local $fatal_tied[0] = 'inside';
        yield 'blocked';
    };
    my $ok = eval { scalar $g->(); 1 };
    ok(!$ok, 'uncaught rejection prevents parking a tied element');
    like($@, qr/unsupported localization/, 'tied element rejection reaches the caller');
    is($fatal_tied[0], 'outside', 'failed execution restores the tied element');
    untie $fatal_tied[0];
}

# Freeing one end of a long chain of generators frees all of them, without
# using more of the C stack for each. Every generator here holds the only
# reference to the next. The first program builds the chains it tests, and
# the rest of them share its subs.
my $chain = <<'PERL';
use feature qw(generator defer signatures);
use builtin qw(iter);
use warnings;
no warnings qw(experimental recursion);
$| = 1;
our ($count, %gone, @order) = (0);
package Guard { sub new { bless [@_[1 .. $#_]] } sub DESTROY { $_[0][0]->() } }

# The callback is called with its number by each generator's cleanup.
sub delegating ($depth, $cleanup = undef) {
    my $g = gen { yield 'leaf'; return 0 };
    for my $n (1 .. $depth) {
        my $inner = $g;
        $g = gen {
            my $guard = $cleanup && Guard->new(sub { $cleanup->($n) });
            my $below = yield_from $inner;
            return $below + 1;
        };
    }
    return $g;
}
PERL

fresh_perl_is($chain . <<'PERL', "new\nleaf\nsuspended\n20000\nfinished\n", {}, 'a long chain of delegating generators is freed');
my $new = delegating(20_000);
undef $new;
print "new\n";

my $suspended = delegating(20_000);
print $suspended->(), "\n";
undef $suspended;
print "suspended\n";

my $finished = delegating(20_000);
$finished->();
print $finished->(), "\n";
undef $finished;
print "finished\n";
PERL

fresh_perl_is($chain . <<'PERL', "called\nlooped\n", {}, 'so are generators which call and loop over each other');
my $called = gen { yield 1 };
for (1 .. 20_000) {
    my $inner = $called;
    $called = gen { yield $inner->() };
}
$called->();
undef $called;
print "called\n";

my $looped = gen { yield 1 };
for (1 .. 20_000) {
    my $inner = $looped;
    $looped = gen { for my $x (iter($inner)) { yield $x } };
}
$looped->();
undef $looped;
print "looped\n";
PERL

fresh_perl_is($chain . <<'PERL', "leaf\nend\n", {}, 'a long chain may be left for global destruction');
our $left = delegating(20_000);
print $left->(), "\n";
print "end\n";
PERL

# All the cleanup is over by the time the free is, outermost first.
fresh_perl_is($chain . <<'PERL', "500 1\n", {}, 'the cleanup of each generator runs before the free returns');
my $g = delegating(500, sub ($n) { push @order, $n });
$g->();
undef $g;
print scalar(@order), ' ', 0 + ("@order" eq join ' ', reverse 1 .. 500), "\n";
PERL

# A destructor can count on what it drops itself being gone at once, however
# deep the free it was called from.
fresh_perl_is($chain . <<'PERL', "500 0\n", {}, 'a destructor drops a generator of its own at any depth');
my $late = 0;
my $g = delegating(500, sub ($n) {
    my $mine = delegating(3, sub ($m) { ++$gone{$n} });
    $mine->();
    undef $mine;
    ++$late unless ($gone{$n} // 0) == 3;
});
$g->();
undef $g;
print scalar(keys %gone), " $late\n";
PERL

# A generator waiting to be freed no longer holds the one it delegated to.
fresh_perl_is($chain . <<'PERL', "leaf\nused 1\n", {}, 'cleanup can use a generator which a dropped one delegated to');
my $kept = gen { yield 'leaf'; yield 'used' };
my $g = gen {
    # These are released in reverse, so the guard goes after the generator
    # delegated to.
    my @pending = (
        Guard->new(sub { push @order, $kept->() }),
        scalar(yield_from gen { yield_from $kept; return }),
    );
    return;
};
for (1 .. 200) {
    my $inner = $g;
    $g = gen { yield_from $inner; return };
}
print $g->(), "\n";
undef $g;
print "@order ", scalar(@order), "\n";
PERL

# Failing cleanup does not keep the others from running.
fresh_perl_is($chain . <<'PERL', "500 cleanups, 500 warnings\n", {}, 'every generator is cleaned up when all of the cleanup dies');
my $warnings = 0;
$SIG{__WARN__} = sub { ++$warnings if $_[0] =~ /cleanup/ };
{
    my $g = delegating(500, sub ($n) { ++$count; die "oops\n" });
    $g->();
}
print "$count cleanups, $warnings warnings\n";
PERL

fresh_perl_is($chain . <<'PERL', "cleanups 500\n", {}, 'nor does one which exits keep the others from it');
END { print "cleanups $count\n" }
my $g = delegating(500, sub ($n) { ++$count; exit 3 if $n == 100 });
$g->();
undef $g;
print "not reached\n";
PERL
is($? >> 8, 3, 'and the exit status is kept');

fresh_perl_is(<<'PERL', "exited after 250\n", {}, 'a defer block can exit from among many frees');
use feature qw(generator defer);
no warnings;
my $count = 0;
END { print "exited after $count\n" }
my $g = gen { yield 1 };
for my $n (1 .. 250) {
    my $inner = $g;
    $g = gen { defer { ++$count; exit 4 if $n == 50 } yield_from $inner; return };
}
$g->();
undef $g;
print "not reached\n";
PERL
is($? >> 8, 4, 'and its exit status is kept');

# The exit waits until what is being freed is free, or it would leak.
fresh_perl_is(<<'PERL', "done\n", {}, 'nor is anything leaked by an exit from a single free');
use feature qw(generator defer);
no warnings;
BEGIN { $ENV{PERL_DESTRUCT_LEVEL} = 2 }
END { print "done\n" }
my $g = gen { defer { exit 4 } yield 1 };
$g->();
undef $g;
print "not reached\n";
PERL

done_testing;
