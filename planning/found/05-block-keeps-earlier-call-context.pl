use xperl;
my $cond = 1;
sub show (@v) { return '(' . join(',', map { $_ // 'undef' } @v) . ')' }
{
    my $g = gen { return do { my $x = yield 1; (10, 20, 30) } };
    my $first = $g->();
    my @rest = $g->();
    say "do block, scalar then list: ", show(@rest);
}
{
    my $g = gen { return do { my $x = yield 1; (10, 20, 30) } };
    my @first = $g->();
    my $rest = $g->();
    say "do block, list then scalar: ", show($rest);
}
{
    my $g = gen { return eval { my $x = yield 1; (10, 20, 30) } };
    my $first = $g->();
    my @rest = $g->();
    say "eval block, scalar then list: ", show(@rest);
}
{
    my $g = gen { return eval { my $x = yield 1; die "x\n" } };
    my $first = $g->();
    my @rest = $g->();
    say "eval block dying, scalar then list: ", show(@rest);
}
{
    my $g = gen { return eval { my $x = yield 1; die "x\n" } };
    my @first = $g->();
    my @rest = $g->();
    say "eval block dying, list then list: ", show(@rest);
}
{
    my $g = gen { return eval { my $x = yield 1; die "x\n" } };
    my @first = $g->();
    my $rest = $g->();
    say "eval block dying, list then scalar: ", show($rest);
}
