#!perl -w

use strict;
use warnings;
use Test::More;

use XS::APItest;

my %ix;
sub showix {
    diag join ", ", map { $ix{$_} > 1 ? "$_ x $ix{$_}" : $_ } sort { $a <=> $b } keys %ix;
}
my $len = 100;
my $str= "a" x $len;
my $pat= join "|", map { "a" x $_ } 1 .. $len;

$str=~/^($pat)(??{ $ix{get_savestack_ix()}++; "(?!)" })/;
my $keys= 0+keys %ix;
cmp_ok($keys,">",0, "We expect at least one key in %ix for (??{ ... }) test");
cmp_ok($keys,"<=", 2, "We expect no more than two keys in %ix if (??{ ... }) does not leak")
    or showix();

%ix= ();
$str=~/^($pat)(?{ $ix{my $x=get_savestack_ix()}++; })(?!)/;
$keys= 0+keys %ix;
cmp_ok($keys,">",0, "We expect at least one key in %ix for (?{ ...  }) test");
cmp_ok($keys, "<=", 2, "We expect no more than two keys in %ix if (?{ ... }) does not leak")
    or showix();

%ix= ();
$str=~/^($pat)(?(?{ $ix{my $x=get_savestack_ix()}++; })x|y)(?!)/;
$keys= 0+keys %ix;
cmp_ok($keys,">",0, "We expect at least one key in %ix for (?(?{ ... })yes|no) test");
cmp_ok($keys, "<=", 2, "We expect no more than two keys in %ix if (?(?{ ... })yes|no) does not leak")
    or showix();

# Reading $! as a string copies strerror() text, whose buffer is freed at
# scope exit. A magic get pops its own save-stack record only while that
# record is on top, so a buffer freed by the caller's scope would leave
# both records behind until the scope ends.
{
    my ($before, $after, $text);
    $! = 2;
    $before = get_savestack_ix();
    $text = "$!";
    $after = get_savestack_ix();
    is($after, $before, 'reading $! as a string leaves the save stack as it was');
    ok(length $text, '... and gives the error text');
}

done_testing();
