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
    my $todo = 'the match sets pos() for the old value';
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
                my $pos = eval { pos $x } // $@ || 'undef';
                push @got,  "$case->[0] in $string->[0]: $ok, $pos";
                push @want, "$case->[0] in $string->[0]: ok, undef";
            }
        }

        local $::TODO = $todo unless $what eq "s///";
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
        local $::TODO = $todo;
        is(join(' ', map { $_ // 'undef' } @seen), '2 3 undef undef',
           '... and later blocks see no pos()');
    }

    {
        my $x = 'abcabc';
        my @seen;
        ok($x =~ /a(?{ push @seen, pos; $x = 'z' })b(?{ push @seen, pos })/,
           'a block follows one that changes the string');
        local $::TODO = $todo;
        is(join(' ', map { $_ // 'undef' } @seen), '1 undef', '... and sees no pos()');
    }

    {
        my $x = 'abcabc';
        my @seen;
        $x =~ s/([bc])/push @seen, pos $x; $x = "z" if @seen == 2; '-'/ge;
        is($x, 'a--a--', 's///ge goes on with the old value');
        local $::TODO = $todo;
        is(join(' ', map { $_ // 'undef' } @seen), '1 2 undef undef',
           '... and later replacements see no pos()');
    }

    {
        my $x = 'abcabc';
        pos($x) = 1;
        my $died = !eval { $x =~ /c(?{ $x = 'z'; die "stop\n" })/; 1 };
        ok($died, 'a block changes the string and dies');
        local $::TODO = $todo;
        is(pos $x, undef, '... and pos() is reset');
    }
}

{
    # Changing only the encoding of the string keeps pos(), which counts
    # characters. The end of the match is known as an offset in bytes.
    my $todo = 'the offset in bytes is for the other encoding';
    my $wide = my $bytes = "\xe9b\xead\xebf";
    utf8::upgrade($wide);

    for my $case ([ 'upgrade',   $bytes, \&utf8::upgrade ],
                  [ 'downgrade', $wide,  \&utf8::downgrade ])
    {
        my ($what, $string, $code) = @$case;

        my $x = $string;
        ok($x =~ /\xead(?{ $code->($x) })/g, "m//g with $what in a block");
        {
            local $::TODO = $todo;
            is(eval { pos $x }, 4, '... keeps pos()');
            is($x =~ /\G(.)/g ? $1 : 'no match', "\xeb", '... and the next match starts there');
        }

        $x = $string;
        $x =~ /b\xea/g;
        ok($x !~ /d\xeb(?{ $code->($x) })[xy]/gc, "a failed m//gc with $what in a block");
        {
            local $::TODO = $todo;
            is(eval { pos $x }, 3, '... keeps pos()');
            is($x =~ /\G(.)/g ? $1 : 'no match', 'd', '... and the next match starts there');
        }

        $x = $string;
        my @seen;
        $x =~ s/([bdf])/push @seen, eval { pos $x }; $code->($x); $1/ge;
        local $::TODO = $todo;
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

done_testing();
