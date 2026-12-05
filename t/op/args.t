#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

plan( tests => 29 );

# test various operations on @_

sub new1 { bless \@_ }
{
    my $x = new1("x");
    my $y = new1("y");
    is("@$y","y", 'bless');
    is("@$x","x", 'bless');
}

sub new2 { splice @_, 0, 0, "a", "b", "c"; return \@_ }
{
    my $x = new2("x");
    my $y = new2("y");
    is("@$x","a b c x", 'splice');
    is("@$y","a b c y", 'splice');
}

sub new3 { goto &new1 }
{
    my $x = new3("x");
    my $y = new3("y");
    is("@$y","y", 'goto: single element');
    is("@$x","x", 'goto: single element');
}

sub new4 { goto &new2 }
{
    my $x = new4("x");
    my $y = new4("y");
    is("@$x","a b c x", 'goto: multiple elements');
    is("@$y","a b c y", 'goto: multiple elements');
}

# see if cx_popsub() gets to see the right pad across a dounwind() with
# a reified @_

sub methimpl {
    my $refarg = \@_;
    die( "got: @_\n" );
}

sub method {
    &methimpl;
}

my $failcount = 0;
sub try {
    eval { method('foo', 'bar'); };
    print "# $@" if $@;
    $failcount++;
}

for (1..5) { try() }
is($failcount, 5,
    'cx_popsub sees right pad across a dounwind() with reified @_');

# bug #21542 local $_[0] causes reify problems and coredumps

sub local1 { local $_[0] }
my $foo = 'foo'; local1($foo); local1($foo);
is($foo, 'foo',
    "got 'foo' as expected rather than '\$foo': RT \#21542");

sub local2 { local $_[0]; last L }
L: { local2 }
pass("last to label");

$|=1;

sub foo { local(@_) = ('p', 'q', 'r'); }
sub bar { unshift @_, 'D'; @_ }
sub baz { push @_, 'E'; return @_ }
for (1..3) { 
    is(join('',foo('a', 'b', 'c')),'pqr', 'local @_');
    is(join('',bar('d')),'Dd', 'unshift @_');
    is(join('',baz('e')),'eE', 'push @_');
} 

# [perl #28032] delete $_[0] was freeing things too early

{
    my $flag = 0;
    sub X::DESTROY { $flag = 1 }
    sub f {
	delete $_[0];
	ok(!$flag, 'delete $_[0] : in f');
    }
    {
	my $x = bless [], 'X';
	f($x);
	ok(!$flag, 'delete $_[0] : after f');
    }
    ok($flag, 'delete $_[0] : outside block');
}

	
# my ($x, ...) = @_ in void context is performed by the padrange op
# without pp_aassign, unless @_ or an argument is magical. Check that both
# paths give the same results.
{
    my @got;
    sub args_myargs { my ($a, $b, $c) = @_; push @got, join "|", map { $_ // "u" } $a, $b, $c }

    args_myargs(1, 2);
    args_myargs(1, 2, 3, 4);
    args_myargs();
    my @sparse;
    $#sparse = 2;
    $sparse[1] = "mid";
    args_myargs(@sparse);
    is(join(",", @got), "1|2|u,1|2|3,u|u|u,u|mid|u", 'my (...) = @_ with short, long, empty and sparse @_');

    @got = ();
    {
        package ArgsFetch;
        sub TIESCALAR { bless [] }
        sub FETCH { "fetched" }
    }
    tie my $tied, "ArgsFetch";
    args_myargs($tied, 5);
    {
        require Tie::Array;
        tie my @tied, "Tie::StdArray";
        @tied = (7, 8);
        local *_ = \@tied;
        &args_myargs;
    }
    is(join(",", @got), "fetched|5|u,7|8|u", 'my (...) = @_ with a tied argument and a tied @_');

    my $orig = "orig";
    sub args_myargs_copy { my ($x) = @_; $x = "changed" }
    args_myargs_copy($orig);
    is($orig, "orig", 'my (...) = @_ copies the arguments');

    my @subs;
    sub args_myargs_capture { my ($p, $q) = @_; push @subs, sub { "$p$q" } }
    args_myargs_capture($_, $_ * 2) for 1..3;
    is(join(",", map { $_->() } @subs), "12,24,36", 'each call gets fresh lexicals');
}

# shift on the plain @_ from a sub call takes a short path. Holes still
# shift out as undef, and the caller's variables are not copied.
{
    sub args_shift_holes { $#_ = 2; my @got; push @got, shift() // "u" for 1..4; "@got" }
    is(args_shift_holes("a"), "a u u u", 'shift @_ with holes');

    my $var = "v";
    sub args_shift_alias { ${\ shift} .= "!" }
    args_shift_alias($var);
    is($var, "v!", 'shift @_ returns the caller\'s variable');
}
