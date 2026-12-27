#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require './charset_tools.pl';
}

$x='banana';
$x=~/.a/g;
is(pos($x), 2, "matching, pos() leaves off at offset 2");

$x=~/.z/gc;
is(pos($x), 2, "not matching, pos() remains at offset 2");

sub f { my $p=$_[0]; return $p }

$x=~/.a/g;
is(f(pos($x)), 4, "matching again, pos() next leaves off at offset 4");

# Is pos() set inside //g? (bug id 19990615.008 (#874))
$x = "test string?"; $x =~ s/\w/pos($x)/eg;
is($x, "0123 5678910?", "pos() set inside //g");

$x = "123 56"; $x =~ / /g;
is(pos($x), 4, "matching, pos() leaves off at offset 4");
{ local $x }
is(pos($x), 4, "value of pos() unaffected by intermediate localization");

# Explicit test that triggers the utf8_mg_len_cache_update() code path in
# Perl_sv_pos_b2u().

$x = "\x{100}BC";
$x =~ m/.*/g;
is(pos $x, 3, "utf8_mg_len_cache_update() test");

is(scalar pos $x, 3, "rvalue pos() utf8 test");


my $destroyed;
{ package Class; DESTROY { ++$destroyed; } }

$destroyed = 0;
{
    my $x = '';
    pos($x) = 0;
    $x = bless({}, 'Class');
}
is($destroyed, 1, 'Timely scalar destruction with lvalue pos');

eval 'pos @a = 1';
like $@, qr/^Can't modify array dereference in match position at /,
  'pos refuses @arrays';
eval 'pos %a = 1';
like $@, qr/^Can't modify hash dereference in match position at /,
  'pos refuses %hashes';
eval 'pos *a = 1';
is eval 'pos *a', 1, 'pos *glob works';

# Test that UTF8-ness of $1 changing does not confuse pos
"f" =~ /(f)/; "$1";	# first make sure UTF8-ness is off
"\x{100}a" =~ /(..)/;	# give PL_curpm a UTF8 string; $1 does not know yet
pos($1) = 2;		# set pos; was ignoring UTF8-ness
"$1";			# turn on UTF8 flag
is pos($1), 2, 'pos is not confused about changing UTF8-ness';

sub {
    $_[0] = "hello";
    pos $_[0] = 3;
    is pos $h{k}, 3, 'defelems can propagate pos assignment';
    $_[0] =~ /./g;
    is pos $h{k}, 4, 'defelems can propagate implicit pos (via //g)';
    $_[0] =~ /oentuhoetn/g;
    is pos $h{k}, undef, 'failed //g sets pos through defelem';
    $_[1] = "hello";
    pos $h{l} = 3;
    is pos $_[1], 3, 'reading pos through a defelem';
    pos $h{l} = 4;
    $_[1] =~ /(.)/g;
    is "$1", 'o', '//g can read pos through a defelem';
    $_[2] = "hello";
    () = $_[2] =~ /l/gc;
    is pos $h{m}, 4, '//gc in list cx can set pos through a defelem';
    $_[3] = "hello";
    $_[3] =~
        s<e><is pos($h{n}), 1, 's///g setting pos through a defelem'>egg;
    $h{n} = 'hello';
    $_[3] =~ /e(?{ is pos $h{n},2, 're-evals set pos through defelems' })/;
    pos $h{n} = 1;
    ok $_[3] =~ /\Ge/, '\G works with defelem scalars';
}->($h{k}, $h{l}, $h{m}, $h{n});

$x = bless [], chr 256;
pos $x=1;
bless $x, a;
is pos($x), 1, 'pos is not affected by reference stringification changing';
{
    my $w;
    local $SIG{__WARN__} = sub { $w .= shift };
    $x = bless [], chr 256;
    pos $x=1;
    bless $x, "\x{1000}";
    is pos $x, 1,
       'pos unchanged after increasing size of chars in stringification';
    is $w, undef, 'and no malformed utf8 warning';
}
$x = bless [], chr 256;
$x =~ /.(?{
     bless $x, a;
     is pos($x), 1, 'pos unaffected by ref str changing (in re-eval)';
})/;
{
    my $w;
    local $SIG{__WARN__} = sub { $w .= shift };
    $x = bless [], chr(256);
    $x =~ /.(?{
        bless $x, "\x{1000}";
        is pos $x, 1,
         'pos unchanged in re-eval after increasing size of chars in str';
    })/;
    is $w, undef, 'and no malformed utf8 warning';
}

for my $one(pos $x) {
    for my $two(pos $x) {
        $one = \1;
        $two = undef;
        is $one, undef,
           'no assertion failure when getting pos clobbers ref with undef';
    }
}

{
    # RT # 127518
    my $x = "\N{U+10000}abc";
    my %expected = (
        chars   => { length => 4, pos => 2 },
        bytes   => { length => 7, pos => 5 },
    );
    my %observed;
    $observed{chars}{length} = length($x);
    $x =~ m/a/g;
    $observed{chars}{pos}    = pos($x);

    {
        use bytes;
        $observed{bytes}{length} = length($x);
        $observed{bytes}{pos}    = pos($x);
    }

    is( $observed{chars}{length}, $expected{chars}{length},
         "Got expected length in chars");
    is( $observed{chars}{pos}, $expected{chars}{pos},
         "Got expected pos in chars");
    is( $observed{bytes}{length}, $expected{bytes}{length},
         "Got expected length in bytes");
    is( $observed{bytes}{pos}, $expected{bytes}{pos},
         "Got expected pos in bytes");
}

{
    # A code block can change the string that is being matched. That resets
    # pos(), as it does outside of a match, and the match does not set it
    # again: its position is one in the old value.
    my @changes = (
        [ 'an assignment'  => sub { $_[0] = 'ab' } ],
        [ 'a wide string'  => sub { $_[0] = "\x{100}b" } ],
        [ 'undef'          => sub { undef $_[0]; $_[0] = 'ab' } ],
        [ 'chop'           => sub { chop $_[0] for 1 .. 4 } ],
        [ 'an append'      => sub { $_[0] .= 'h' } ],
        [ 'substr'         => sub { substr($_[0], 1, 5) = '' } ],
        [ 'a substitution' => sub { $_[0] =~ s/bcde// } ],
    );
    my @strings = ([ 'bytes', "\xe9bcdefg" ], [ 'a wide string', "\x{100}bcdefg" ]);

    my $change;
    my $block = qr/(?{ $change->($_) })/;
    my @ops = (
        [ 'm//g',              sub { $_[0] =~ /g$block/g } ],
        [ 'm//',               sub { $_[0] =~ /g$block/ } ],
        [ 'a failed m//gc',    sub { $_[0] !~ /f${block}[xy]/gc } ],
        [ 'list m//gc',        sub { my $n = () = $_[0] =~ /[fg]$block/gc; $n == 2 } ],
        [ 'a failed s///',     sub { !($_[0] =~ s/f${block}[xy]//) } ],
        [ 's///',              sub { $_[0] =~ s/g$block/-/ } ],
        [ 's///r',             sub { ($_[0] =~ s/g$block/-/r) =~ /f-\z/ } ],
        [ 'split',             sub { my @got = split /[ce]$block/, $_[0]; @got == 3 } ],
    );

    for my $op (@ops) {
        my ($what, $code) = @$op;
        my (@got, @want);

        for my $string (@strings) {
            for my $case (@changes) {
                my $x = $string->[1];
                pos($x) = 1;
                $change = $case->[1];
                my $ok  = $code->($x) ? 'ok' : 'not ok';
                my $pos = eval { pos $x } // ($@ || 'undef');
                push @got,  "$case->[0] in $string->[0]: $ok, $pos";
                push @want, "$case->[0] in $string->[0]: ok, undef";
            }
        }

        is(join("\n", @got), join("\n", @want), "$what resets pos() when its block changes the string");
    }

    # An assignment to pos() is not a change of the string.
    for my $value (1, undef) {
        my $x = 'abcdefg';
        ok($x =~ /c(?{ pos($x) = $value })/g, 'a block assigns to pos()');
        is(pos $x, 3, '... and the match sets it afterwards');
    }

    {
        # The search starts from pos() of the string it had before.
        my $x = 'abcabc';
        my @seen;
        my @got = $x =~ /([bc])(?{ push @seen, pos; $x = 'z' if @seen == 2 })/g;
        is("@got", 'b c b c', 'list m//g goes on with the old value');
        is(join(' ', map { $_ // 'undef' } @seen), '2 3 undef undef',
           '... and later blocks see no pos()');
    }

    {
        my $x = 'abcabc';
        my @seen;
        ok($x =~ /a(?{ push @seen, pos; $x = 'z' })b(?{ push @seen, pos })/,
           'a block follows one that changes the string');
        is(join(' ', map { $_ // 'undef' } @seen), '1 undef', '... and sees no pos()');
    }

    {
        my $x = 'abcabc';
        my @seen;
        $x =~ s/([bc])/push @seen, pos $x; $x = "z" if @seen == 2; '-'/ge;
        is($x, 'a--a--', 's///ge goes on with the old value');
        is(join(' ', map { $_ // 'undef' } @seen), '1 2 undef undef',
           '... and later replacements see no pos()');
    }

    {
        my $x = 'abcabc';
        pos($x) = 1;
        my $died = !eval { $x =~ /c(?{ $x = 'z'; die "stop\n" })/; 1 };
        ok($died, 'a block changes the string and dies');
        is(pos $x, undef, '... and pos() is reset');
    }
}

{
    # Changing only the encoding of the string keeps pos(), which counts
    # characters. The end of the match is known as an offset in bytes.
    my $wide = my $bytes = "\xe9b\xead\xebf";
    utf8::upgrade($wide);

    for my $case ([ 'upgrade',   $bytes, \&utf8::upgrade ],
                  [ 'downgrade', $wide,  \&utf8::downgrade ])
    {
        my ($what, $string, $code) = @$case;

        my $x = $string;
        ok($x =~ /\xead(?{ $code->($x) })/g, "m//g with $what in a block");
        is(eval { pos $x }, 4, '... keeps pos()');
        is($x =~ /\G(.)/g ? $1 : 'no match', "\xeb", '... and the next match starts there');

        $x = $string;
        $x =~ /b\xea/g;
        ok($x !~ /d\xeb(?{ $code->($x) })[xy]/gc, "a failed m//gc with $what in a block");
        is(eval { pos $x }, 3, '... keeps pos()');
        is($x =~ /\G(.)/g ? $1 : 'no match', 'd', '... and the next match starts there');

        $x = $string;
        my @seen;
        $x =~ s/([bdf])/push @seen, eval { pos $x }; $code->($x); $1/ge;
        is(join(' ', map { $_ // 'undef' } @seen), '1 3 5',
           "pos() in s///ge with $what in the replacement");
    }
}

{
    # The next match begins at the start of the new value. These patterns
    # look at the string around the position. Use another process, since a
    # position beyond the end can stop perl.
    fresh_perl_is(<<'PROG', <<'WANT', {}, 'the match after one that changed the string');
$| = 1;
binmode STDOUT, ':utf8';
for my $string ('x' x 100 . 'g', "\x{101}" x 100 . 'g') {
    for my $value ('ab', "\x{100}b", '') {
        my @got;
        for my $next (qr/x*/, qr/\G(?:.|\z)/s, qr/.\G/, qr/\w+\G/, qr/b\z/) {
            my $x = $string;
            $x =~ /g(?{ undef $x; $x = $value })/g;
            push @got, $x =~ /$next/g ? "$-[0]-$+[0]" : 'no';
        }
        print length $value, ": @got\n";
    }
}
PROG
2: 0-0 0-1 no no 1-2
2: 0-0 0-1 no no 1-2
0: 0-0 0-0 no no no
2: 0-0 0-1 no no 1-2
2: 0-0 0-1 no no 1-2
0: 0-0 0-0 no no no
WANT
}

{
    # A tie can give a shorter string without resetting pos(). A position
    # beyond its end does not count for the next match.
    fresh_perl_is(<<'PROG', <<'WANT', {}, 'a match on a tied string that is shorter than pos()');
$| = 1;
sub TIESCALAR { bless [] }
sub FETCH { $value }
for my $string ('x' x 100, "\x{101}" x 100) {
    for my $bytes (0, 1) {
        my @got;
        for my $next (qr/a*/, qr/\Ga/, qr/.\G/, qr/\Gb/) {
            tie my $x, 'main';
            $value = $string;
            if ($bytes) { use bytes; $x =~ /\z/g }
            else        { $x =~ /\z/g }
            $value = 'ab';
            push @got, $x =~ /$next/g ? "$-[0]-$+[0]" : 'no';
        }
        print "@got\n";
    }
}
PROG
0-1 0-1 no no
0-1 0-1 no no
0-1 0-1 no no
0-1 0-1 no no
WANT
}

{
    # utf8::decode() looks for the start of the character at pos()
    package ShortTie {
        sub TIESCALAR { bless [ $_[1] ] }
        sub FETCH     { $_[0][0] }
        sub STORE     { $_[0][0] = $_[1] }
    }

    my $object = tie my $x, 'ShortTie', 'x' x 5000;
    $x =~ /\z/g;
    $object->[0] = byte_utf8a_to_utf8n("\xc4\x80");
    ok(utf8::decode($x), 'utf8::decode() on a tied string that is shorter than pos()');
    is($x, "\x{100}", '... gives the character');
    is(pos $x, undef, '... and resets pos()');
}

# The matcher can run Perl code that is not in a code block. If it changes
# the string, the operation goes on with the old value, and pos() is reset.
# Use another process for each, since perl could stop.
{
    my $setup = <<'PROG';
$| = 1;
our ($x, $calls);
sub change { undef $x; $x = join '', 'a', 'b'; my @other = map { 'z' x 200 } 1 .. 3 }
sub result {
    my ($what, $code) = @_;
    $calls = 0;
    my $got = join ' ', map { length > 9 ? 'length ' . length : $_ } $code->();
    my $now = length $x > 9 ? 'length ' . length $x : $x;
    print "$what: $got; ", $now, ' ', pos $x // 'undef', "\n";
}
PROG

    # The property gets its sub after the pattern is compiled, so the match
    # calls it. Each case has its own, since perl calls it only once.
    my $property = <<'PROG';
my $n = 0;
for my $char ('b', "\x{101}") {
    my $case = sub {
        my ($what, $hex, $pattern, $code) = @_;
        my $name = 'IsLate' . $n++;
        no strict 'refs';
        $pattern =~ s/IsLate/main::$name/;
        my $compiled = qr/$pattern/;
        *$name = sub { change(); "$hex\n" };
        $x = join '', ($char) x 200, 'g';
        pos($x) = 0;
        result($what, sub { $code->($compiled) });
    };
    my $hex = sprintf '%x', ord $char;
    $case->('m//g',      67,   '(\p{IsLate})', sub { $x =~ /$_[0]/g; ($1, $-[0]) });
    $case->('class',     67,   '([q\p{IsLate}])', sub { $x =~ /$_[0]/g; ($1, $-[0]) });
    $case->('negated',   $hex, '(\P{IsLate})', sub { $x =~ /$_[0]/g; ($1, $-[0]) });
    $case->('/i',        67,   '((?i)\p{IsLate})', sub { $x =~ /$_[0]/g; ($1, $-[0]) });
    $case->('run',       $hex, '\p{IsLate}+',  sub { $x =~ /$_[0]/g; $+[0] });
    $case->('m//',       67,   '\p{IsLate}',   sub { $x =~ /$_[0]/; $-[0] });
    $case->('failed //gc', '7a', '\p{IsLate}', sub { $x =~ /$_[0]/gc ? 'yes' : 'no' });
    $case->('list',      67,   '\p{IsLate}',   sub { my @got = $x =~ /$_[0]/g; @got });
    $case->('s///',      67,   '\p{IsLate}',   sub { $x =~ s/$_[0]/-/ });
    $case->('s///g',     67,   '\p{IsLate}',   sub { $x =~ s/$_[0]/-/g });
    $case->('s///g late', 67,  "$char$char|\\p{IsLate}", sub { $x =~ s/$_[0]/-/g });
    $case->('s///ge',    67,   "$char$char|\\p{IsLate}", sub { $x =~ s/$_[0]/lc '-'/ge });
    $case->('s///r',     67,   '\p{IsLate}',   sub { $x =~ s/$_[0]/-/r });
    $case->('split',     67,   '\p{IsLate}',   sub { split /$_[0]/, "$x", -1 });
    $case->('split var', 67,   '\p{IsLate}',   sub { split /$_[0]/, $x, -1 });
}
PROG
    my $want = <<'WANT';
m//g: g 200; ab undef
class: g 200; ab undef
negated: g 200; ab undef
/i: g 200; ab undef
run: 200; ab undef
m//: 200; ab undef
failed //gc: no; ab undef
list: g; ab undef
s///: 1; length 201 undef
s///g: 1; length 201 undef
s///g late: 101; length 101 undef
s///ge: 101; length 101 undef
s///r: length 201; ab undef
split: length 200 ; ab undef
split var: length 200 ; ab undef
WANT
    fresh_perl_is($setup . $property, $want x 2, {}, 'the sub of a property changes the string');

    fresh_perl_is($setup . <<'PROG', <<'WANT', {}, 'a __WARN__ handler changes the string');
# Folding a surrogate warns. With simple folding the search for a start may
# not have to fold it, so the patterns ask for full folding with /ii.
$SIG{__WARN__} = sub { change() unless $calls++ };
my $case = sub {
    my ($what, $code) = @_;
    $x = join '', ("\x{D800}") x 200, "\x{101}";
    pos($x) = 0;
    result($what, $code);
};
$case->('m//g',        sub { $x =~ /\x{100}/gii; $-[0] });
$case->('longer',      sub { $x =~ /\x{D800}\x{100}/gi; $-[0] });
$case->('failed //gc', sub { $x =~ /\x{102}/gcii ? 'yes' : 'no' });
$case->('list',        sub { my @got = $x =~ /\x{100}/gii; scalar @got });
$case->('s///',        sub { $x =~ s/\x{100}/-/ii });
$case->('s///r',       sub { $x =~ s/\x{100}/-/iir });
$case->('split',       sub { split /\x{100}/ii, $x, -1 });
PROG
m//g: 200; ab undef
longer: 199; ab undef
failed //gc: no; ab undef
list: 1; ab undef
s///: 1; length 201 undef
s///r: length 201; ab undef
split: length 200 ; ab undef
WANT

    fresh_perl_is($setup . <<'PROG', <<'WANT', {}, 'a __WARN__ handler runs the operator with another pattern');
sub match { my ($string, $pattern) = @_; $string =~ /$pattern/ii ? 'yes' : 'no' }
$SIG{__WARN__} = sub {
    return if $calls++;
    match('xyz', 'y');
    my @other = map { 'z' x (10 * $_) } 1 .. 200;
};
$x = '';
result('m//', sub { match("q\x{D800}\x{D800}\x{101}z", "\x{100}z") });
PROG
m//: yes;  undef
WANT

    fresh_perl_is($setup . <<'PROG', <<'WANT', {}, 'a tied STDERR changes the string');
sub TIEHANDLE { bless [] }
sub PRINT { change() unless $calls++; 1 }
tie *STDERR, 'main';
$x = join '', ("\x{D800}") x 200, "\x{101}";
pos($x) = 0;
result('m//g', sub { $x =~ /\x{100}/gii; $-[0] });
PROG
m//g: 200; ab undef
WANT

    fresh_perl_is($setup . <<'PROG', <<'WANT', {}, 'the sub of a property deletes the scalar');
my %h = (x => join '', ('b') x 200, 'g');
*IsLate = sub { delete $h{x}; my @other = map { 'z' x 200 } 1 .. 4; "67\n" };
$x = '';
result('m//g', sub { $h{x} =~ /(\p{main::IsLate})/g; ($1, $-[0]) });
PROG
m//g: g 200;  undef
WANT

    fresh_perl_is($setup . <<'PROG', <<'WANT', {}, 'a destructor called for $REGERROR changes the string');
sub DESTROY { change() }
$x = join '', ('b') x 200, 'g';
pos($x) = 5;
$REGERROR = bless [];
result('m//gc', sub { $x =~ /g(*:mark)y/gc ? 'yes' : 'no' });
PROG
m//gc: no; ab undef
WANT
}

SKIP:
{
    # A signal handler can run while the matcher backtracks. Try some
    # delays, as the signal may come too early or too late. $in_match is set
    # and cleared in the same statement as the match. Perl does not look for
    # signals in the ops between, so if the handler finds it set, the matcher
    # has called it.
    skip('no ualarm()', 1)
        unless eval { require Time::HiRes; Time::HiRes::d_ualarm() };

    my $got = fresh_perl(<<'PROG', {});
use Time::HiRes 'ualarm';
my ($x, $in_match);
for my $delay (1 .. 20) {
    my $changed = 0;
    $SIG{ALRM} = sub { return unless $in_match; $changed = 1; undef $x; $x = 'ab' };
    $x = join '', ('a') x 16, 'g';
    pos($x) = 0;
    ualarm($delay * 1000);
    $in_match = 1, $x =~ /^(?:(a+)\1?)+z|g/g, $in_match = 0;
    ualarm(0);
    next unless $changed;
    print "$-[0] ", pos $x // 'undef', "\n";
    exit;
}
print "no signal\n";
PROG
    skip('no signal came during the match', 1) if $got =~ /^no signal$/;
    is($got, '16 undef', 'a signal handler changes the string');
}

{
    # m//g does not match an empty string twice at the same place. A match
    # inside of a code block must not make it forget where that was.
    for my $nested (0, 1) {
        my $x = 'aab';
        my @got;
        while ($x =~ /x*/g) {
            push @got, pos $x;
            last if @got == 6;
            $x =~ /a(?{ $x =~ m!a!g if $nested })/;
        }
        is("@got", '0 1 2 3',
           'an empty match, then one with ' . ($nested ? 'a match in a block' : 'a block'));
    }

    # The other way around: a match that was not empty
    my $x = 'aab';
    $x =~ /a/g;
    $x =~ /b(?{ pos($x) = 0; $x =~ m!x*!g })/;
    ok($x =~ /\G(?=a)/gc, 'an empty match in a block does not count afterwards');
    is(pos $x, 1, '... and pos() is as before');
}

done_testing();
