#!./perl

# The matcher keeps its backtrack states in slabs of 4K, and a match leaves the
# slabs it used for the next one. These check that they are kept for as long as
# they are of use, that there is a limit, and that they are given back.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('requires XS::APItest and the re extension');
}

use strict;
use warnings;
no warnings 'regexp';
use Config;

BEGIN {
    skip_all('XS::APItest not available')
        unless $Config{extensions} =~ m{\bXS/APItest\b};
}

use XS::APItest qw(regmatch_slab_count);

# The matches of one compiler. A call of deep() needs a state or more for each
# character. The recursion cannot become a simple loop. The two patterns with
# a code block run the block on the way out of the recursion. The short one
# has a backreference, so that no optimization can match without the matcher.
our $code;
my %compiled = (
    'old compiler' => sub {
        no re 'iirex';
        return (qr/^(a(?1)?b)$/, qr/^(a(?1)?(?{ $code->() })b)$/, qr/^(.)\1$/);
    },
    'iirex' => sub {
        use re 'iirex';
        return (qr/^(a(?1)?b)$/, qr/^(a(?1)?(?{ $code->() })b)$/, qr/^(.)\1$/);
    },
);

# More than enough matches to give back what a deep match left
my $many  = 100;
my $limit = 1024;

for my $name ('old compiler', 'iirex') {
    my ($nested, $with_code, $short) = $compiled{$name}->();
    my $deep  = sub { my $n = shift; return ('a' x $n . 'b' x $n) =~ $nested };
    my $shorts = sub { my $n = shift; my $k = 0; $k += 'bb' =~ $short for 1 .. $n; $k };

    # Whatever ran before
    is($shorts->($many), $many, "$name: short matches");
    is(regmatch_slab_count(), 1, '... leave one slab');

    ok($deep->(1000), "$name: a deep match");
    my $used = regmatch_slab_count();
    cmp_ok($used, '>', 64, '... leaves many slabs');
    ok($deep->(1000), 'the same again');
    is(regmatch_slab_count(), $used, '... uses the slabs that were there');

    my $low = $used;
    for (1 .. 20) {
        $deep->(1000);
        for (1 .. 10) {
            $shorts->(1);
            my $now = regmatch_slab_count();
            $low = $now if $now < $low;
        }
    }
    is($low, $used, "$name: short matches between deep ones free nothing");

    $deep->(200) for 1 .. $many;
    my $less = regmatch_slab_count();
    cmp_ok($less, '<', $used, "$name: matches that need less free the rest");
    cmp_ok($less, '>', 1, '... but not what they use');

    $shorts->($many);
    is(regmatch_slab_count(), 1, "$name: short matches free all but one");

    ok($deep->(20_000), "$name: a match that needs more than the limit");
    is(regmatch_slab_count(), $limit, '... leaves as many as the limit');
    $shorts->($many);
    is(regmatch_slab_count(), 1, '... until short matches free them');

    # Matches in a block use the slabs above those of the outer match. The
    # outer match must find its own states as they were.
    my $text = 'a' x 300 . 'b' x 300;
    my ($calls, $most) = (0, 0);
    $code = sub {
        $calls++;
        $shorts->(1) or die;
        $deep->(20_000) or die if $calls == 1;
        my $now = regmatch_slab_count();
        $most = $now if $now > $most;
    };
    ok($text =~ $with_code, "$name: a match with matches in its block");
    is($+[1], 600, '... has the right captures');
    is($calls, 300, '... and ran the block each time');
    is($most, $limit, '... and a huge match in the block kept to the limit');

    # Leave a match, and one in the block of another, by an exception
    $code = sub { die "stop\n" };
    ok(!eval { $text =~ $with_code; 1 }, "$name: die in a deep match");
    is($@, "stop\n", '... with that error');
    my $inner = $with_code;
    $code = sub {
        local $code = sub { die "inner\n" };
        $text =~ $inner;
    };
    ok(!eval { $text =~ $with_code; 1 }, "$name: die two matches deep");
    is($@, "inner\n", '... with that error');
    ok($deep->(1000), '... and the next deep match works');
    $shorts->($many);
    is(regmatch_slab_count(), 1, '... and the slabs are given back');

    SKIP: {
        skip('no threads', 4) unless $Config{useithreads};
        require threads;

        $deep->(1000);
        my $before = regmatch_slab_count();
        my @in = threads->create({ context => 'list' }, sub {
            my @seen = regmatch_slab_count();
            push @seen, $deep->(200) ? 1 : 0, regmatch_slab_count();
            return @seen;
        })->join;
        is($in[0], 0, "$name: a new thread has no slabs");
        ok($in[1], '... and can match');
        cmp_ok($in[2], '<', $before, '... with slabs of its own');
        is(regmatch_slab_count(), $before, '... apart from those of its parent');
        $shorts->($many);
    }
}

done_testing();
