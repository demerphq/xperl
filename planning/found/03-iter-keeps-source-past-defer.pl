# When the source of a loop is cleaned up, against a defer block of the
# sub or generator the loop is in, if the loop is left before its end.
#
# FALSE POSITIVE of the fuzzer, as far as the documentation goes: the two
# loop forms give the same items at the same moments, which is all that
# pod/perliterator.pod and Fuzz/Plugin/README.md claim for them. They
# differ in how long the source stays alive, which nothing documents.
#
#     for my $v (iter($s)) { ... }            keeps $s alive until after the
#     while (my ($v) = iter($s)) { ... }      defer blocks of the enclosing
#                                             sub or gen body have run
#     while ($s->step) { for my $v ($s->items) { ... } }      does not
#
# So a "defer" in the source runs after the consumer's own "defer" in the
# first two forms and before it in the third, although "my $s" is declared
# after the consumer's defer in all of them. The fuzzer saw it as
#     differs-mixed-alt3: defer / defer
# for a generator dropped while it was suspended inside such a loop.
#
# All four builds print the same (normal at 3403c279; asan, threads and
# rcstack at 6b255ce0):
#     gen, abandoned in for iter:        consumer-defer, source-cleanup
#     gen, abandoned in step and items:  source-cleanup, consumer-defer
#     sub, die in for iter:              consumer-defer, source-cleanup
#     sub, die in step and items:        source-cleanup, consumer-defer
#     sub, return in for iter:           consumer-defer, source-cleanup
#     sub, for iter runs to its end:     source-cleanup, consumer-defer
#     eval block, die in for iter:       source-cleanup, consumer-defer
#     end
# The last two lines show that it is not simply "iter() holds its source":
# the order depends on how the loop is left and on what encloses it. That
# may deserve a decision of its own, but no document says which is right.
#
# Found by: fuzz.pl --plugin iter --seed 2501567 --size 2, variants task
# and mixed-alt3 (normal build, run r08).
#
#     ./perl -Ilib THIS-FILE
use xperl;

my @events;

sub source () {
    return gen {
        defer { push @events, 'source-cleanup' }
        yield 1;
        yield 2;
        return;
    };
}

sub report ($name) {
    say sprintf '%-34s %s', "$name:", join ', ', @events;
    @events = ();
    return;
}

# A generator which is dropped while it is suspended inside its loop.
my %consumer = (
    'for iter' => sub { gen {
        defer { push @events, 'consumer-defer' }
        my $s = source();
        for my $v (iter($s)) { yield $v }
        return;
    } },
    'step and items' => sub { gen {
        defer { push @events, 'consumer-defer' }
        my $s = source();
        while ($s->step) { for my $v ($s->items) { yield $v } }
        return;
    } },
);

for my $form ('for iter', 'step and items') {
    {
        my $g = $consumer{$form}->();
        $g->();
    }
    report("gen, abandoned in $form");
}

# An ordinary sub, left in the ordinary ways.
my @sub = (
    [ 'sub, die in for iter' => sub {
        defer { push @events, 'consumer-defer' }
        my $s = source();
        for my $v (iter($s)) { die "x\n" }
    } ],
    [ 'sub, die in step and items' => sub {
        defer { push @events, 'consumer-defer' }
        my $s = source();
        while ($s->step) { for my $v ($s->items) { die "x\n" } }
    } ],
    [ 'sub, return in for iter' => sub {
        defer { push @events, 'consumer-defer' }
        my $s = source();
        for my $v (iter($s)) { return }
    } ],
    [ 'sub, for iter runs to its end' => sub {
        defer { push @events, 'consumer-defer' }
        my $s = source();
        for my $v (iter($s)) { }
        return;
    } ],
);

for my $case (@sub) {
    my ($name, $body) = @$case;
    eval { $body->(); 1 };
    report($name);
}

eval {
    defer { push @events, 'consumer-defer' }
    my $s = source();
    for my $v (iter($s)) { die "x\n" }
};
report('eval block, die in for iter');

say 'end';
