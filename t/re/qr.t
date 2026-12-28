#!./perl -w

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

my $rx = qr//;

is(ref $rx, "Regexp", "qr// blessed into 'Regexp' by default");


# Make sure /$qr/ doesn’t clobber match vars before the match (bug 70764).
{
 my $output = '';
 my $rx = qr/o/;
 my $a = "ooaoaoao";

 my $foo = 0;
 $foo += () = ($a =~ /$rx/g);
 $output .= "$foo\n"; # correct

 $foo = 0;
 for ($foo += ($a =~ /o/); $' && ($' =~ /o/) && ($foo++) ; ) { ; }
 $output .= "1: $foo\n"; # No error

 $foo = 0;
 for ($foo += ($a =~ /$rx/); $' && ($' =~ /$rx/) && ($foo++) ; ) { ; }
 $output .= "2: $foo\n"; # initialization warning, incorrect results

 is $output, "5\n1: 5\n2: 5\n", '$a_match_var =~ /$qr/';
}
for($'){
 my $output = '';
 my $rx = qr/o/;
 my $a = "ooaoaoao";

 my $foo = 0;
 $foo += () = ($a =~ /$rx/g);
 $output .= "$foo\n"; # correct

 $foo = 0;
 for ($foo += ($a =~ /o/); $' && /o/ && ($foo++) ; ) { ; }
 $output .= "1: $foo\n"; # No error

 $foo = 0;
 for ($foo += ($a =~ /$rx/); $' && /$rx/ && ($foo++) ; ) { ; }
 $output .= "2: $foo\n"; # initialization warning, incorrect results

 is $output, "5\n1: 5\n2: 5\n", q|/$qr/ with $'_ aliased to a match var|;
}

# Make sure /$qr/ calls get-magic on its LHS (bug 71470).
{
 my $scratch;
 sub qrBug::TIESCALAR{bless[], 'qrBug'}
 sub qrBug::FETCH { $scratch .= "[fetching]"; 'glat' }
 tie my $flile, "qrBug";
 $flile =~ qr/(?:)/;
 is $scratch, "[fetching]", '/$qr/ with magical LHS';
}

# Fetching the subject can replace the last reference to the pattern.
{
    package qrReplace;
    sub TIESCALAR { bless [$_[1]], $_[0] }
    sub FETCH { ${$_[0][0]} = qr/(second)/; 'first second' }

    package main;
    my $pattern = qr/(first)/;
    tie my $subject, 'qrReplace', \$pattern;
    my @matched = map { $subject =~ $pattern ? $1 : 'miss' } 1 .. 2;
    is "@matched", "first second", 'each match uses the qr selected before FETCH';
}

{
    package qrFetchPattern;
    sub TIESCALAR { shift; bless [@_], 'qrFetchPattern' }
    sub FETCH { shift @{$_[0]} }

    package main;
    tie my $pattern, 'qrFetchPattern', qr/(first)/, qr/(second)/;
    my @matched = map { 'first second' =~ $pattern ? $1 : 'miss' } 1 .. 2;
    is "@matched", "first second", 'a tied pattern supplies a fresh qr for each match';
}

# A regexp reference can itself have a qr overload.
{
    package qrAlternate;
    use overload 'qr' => sub { qr/(second)/ };

    package main;
    my $pattern = bless qr/(first)/, 'qrAlternate';
    is('first second' =~ $pattern ? $1 : 'miss', 'second',
       'qr overload takes precedence over the underlying regexp');
}

# A REGEXP scalar assigned to a tied hash element must reach STORE as a
# regexp, as it reaches an element of an ordinary hash.
{
 my $stored;
 sub qrStore::TIEHASH { bless {}, 'qrStore' }
 sub qrStore::FETCH { }
 sub qrStore::STORE { $stored = re::is_regexp($_[2]) ? "regexp" : "string" }
 my %plain;
 $plain{x} = ${qr/foo/};
 ok re::is_regexp($plain{x}), 'GH #13679: an ordinary hash element keeps the REGEXP';

 tie my %h, "qrStore";
 $h{x} = ${qr/foo/};
 is $stored, "regexp", 'GH #13679: tied STORE receives the REGEXP';
}

# A match through a qr// object runs on a temporary copy of the regexp.
# The copy converts the strings the optimizer looks for to the encoding
# of the subject, and shares the result with the regexp it was copied
# from. Each pattern is matched again as an interpolated string, which
# makes no copy.
{
 my @sources = (
     'foo\d+bar',                # two strings to look for
     '\d+bar$',                  # one that must end the subject
     '\x{100}?foo\d+bar',        # a UTF-8 pattern, strings all ASCII
     '\x{100}?\d+bar$',
     '\x{e9}t\x{e9}\d+',         # the string differs between encodings
     '\x{100}\d+bar',            # a string with no byte form
 );
 my @subjects = (
     "xfoo12bar", "foo12bar\n", "foo12baz", "12bar", "\x{e9}t\x{e9}7",
     "\x{100}3bar", "\x{100}foo4bar\n", "",
 );

 for my $source (@sources) {
     my $qr = qr/$source/;
     my @failed;

     # Three rounds: the first converts, the later ones find the
     # result on the original. Both encodings take turns.
     for my $round (1 .. 3) {
         for my $subject (@subjects) {
             for my $upgrade (0, 1) {
                 my $copy = $subject;
                 if ($upgrade) { utf8::upgrade($copy) }
                 elsif (!utf8::downgrade($copy, 1)) { next }

                 my $got  = $copy =~ $qr       ? "$-[0]-$+[0]" : 'miss';
                 my $want = $copy =~ /$source/ ? "$-[0]-$+[0]" : 'miss';
                 push @failed, "round $round, " . ($upgrade ? 'UTF-8' : 'byte')
                             . " subject of length " . length($copy)
                             . ": got $got, expected $want"
                     if $got ne $want;
             }
         }
     }
     is "@failed", "", "/$source/ through a qr object, both encodings";
 }

 # The copy that converts can outlive the qr object it came from.
 my $text = "caf\x{e9} 12 bar";
 utf8::upgrade($text);
 my $qr;
 $qr = qr/caf\x{e9} \d+(?{ undef $qr }) bar$/;
 ok $text =~ $qr, 'the qr object is freed during the match';
 is $qr, undef, '... and was freed';
}

# The converted string is kept on the regexp that the copies descend
# from, which is the one the qr operator owns. A qr object is itself a
# copy, so the string shows on the next object the operator makes.
{
 require re;
 my @cases = (
     [ 'a one-byte literal and a UTF-8 subject',
       sub { qr/r/ }, 1, 'anchored utf8', 'r' ],
     [ 'a byte pattern and a UTF-8 subject',
       sub { qr/(foo)\d+(bar)$/ }, 1, 'floating utf8', 'bar' ],
     [ 'a UTF-8 pattern and a byte subject',
       sub { qr/\x{100}?(foo)\d+(bar)$/ }, 0, 'floating', 'bar' ],
 );

 for my $case (@cases) {
     my ($name, $make, $upgrade, $field, $expected) = @$case;
     my $qr = $make->();
     is re::optimization($qr)->{$field}, undef,
         "$name: the other form is not there to begin with";

     my $subject = "foo12bar";
     utf8::upgrade($subject) if $upgrade;
     ok $subject =~ $qr, "$name: matches through the qr object";

     my $kept = re::optimization($make->())->{$field};
     $kept =~ s/\n\z// if defined $kept;
     is $kept, $expected, "$name: the converted string is kept for the next qr object";
 }
}

# The operator in "$subject =~ $qr" has a regexp of its own for a qr object,
# and that holds the captures. The tests from here on run one operator several
# times. It has to notice when the pattern is no longer the same, and to leave
# captures alone that are still in use when it is the same.

# What an operator sees after a match
sub captures {
 my ($starts, $ends) = map { join " ", map { $_ // "undef" } @$_ } \@-, \@+;
 return join ",", $1 // "undef", $starts, $ends;
}

# The same object again, after a failed match, and in an inner scope
{
 my $qr = qr/(\d)/;
 my @got;

 for my $subject ("a1", "b", "cc2", "d", "e") {
     my $matched = $subject =~ $qr ? "yes" : "no";
     push @got, "$matched:" . captures();
 }
 is "@got", "yes:1,1 1,2 2 no:1,1 1,2 2"
          . " yes:2,2 2,3 3 no:2,2 2,3 3 no:2,2 2,3 3",
     'one qr object: a failed match keeps the captures';

 # Each time round, the captures are those from before the block.
 @got = ();
 "k" =~ /(k)/;
 my $pass = 0;
 AGAIN: {
     ("a1", "b", "cc2", "d")[$pass] =~ $qr;
     push @got, $1;
     redo AGAIN if ++$pass < 4;
 }
 is "@got", "1 k 2 k", '... but not in a block that starts again';
}

{
 my $qr = qr/(\w)(\d)/;
 my @got;

 # The last match of each level is still needed after the inner calls,
 # whether those match or not.
 my $nested;
 $nested = sub {
     my ($subject, @inner) = @_;
     my $matched = $subject =~ $qr;
     push @got, $matched ? "$1$2" : "no";
     return if !@inner;

     $nested->(@inner);
     push @got, "$1$2";
     $nested->("--");
     push @got, "$1$2";

     "--" =~ $qr;
     push @got, "$1$2";
 };
 $nested->("a1", "b2", "c3");
 is "@got", "a1 b2 c3 b2 no b2 b2 a1 no a1 a1",
     'one qr object: inner calls leave the captures of the outer ones';

 @got = ();
 $nested->("d4", "e5") for 1 .. 3;
 is "@got", join(" ", ("d4 e5 d4 no d4 d4") x 3),
     '... and so do later calls';
 undef $nested;
}

# A qr object that is given another pattern, or replaced
{
 my $qr = qr/(a)/;
 my $alias = $qr;
 my @got;

 for my $pass (1 .. 6) {
     "ab" =~ $qr;
     push @got, captures();
     $$qr = ${ qr/a(b)/ } if $pass == 2;
     $$qr = ${ qr/(a)/ }  if $pass == 4;
 }
 is "@got", join(" ", map { ($_) x 2 } "a,0 0,1 1", "b,0 1,2 2", "a,0 0,1 1"),
     'the object is assigned to between matches';
 is $alias, $qr, '... and is still the same object';
}

{
 my $qr = qr/(a)/;
 my @got;

 for my $pass (1 .. 6) {
     "ab" =~ $qr;
     push @got, captures();
     $qr = qr/a(b)/ if $pass == 2;
     $qr = qr/(a)/  if $pass == 4;
 }
 is "@got", join(" ", map { ($_) x 2 } "a,0 0,1 1", "b,0 1,2 2", "a,0 0,1 1"),
     'the variable is assigned another object between matches';
}

{
 my @got;

 # No object lasts longer than its pass, so the next one can be given its
 # address. The pattern goes as well, being that of an eval.
 for my $letter ("a" .. "e", "x", "a") {
     my $qr = eval "qr/($letter)/";
     push @got, "abcde" =~ $qr ? "$1$-[1]" : "no" for 1 .. 2;
 }
 is "@got", "a0 a0 b1 b1 c2 c2 d3 d3 e4 e4 no no a0 a0",
     'a new object in each pass, the last one having been freed';
}

{
 my @got;

 # The operator has the only reference left while it matches and after that.
 my $run = sub {
     for my $subject ("a1", "b22") {
         $subject =~ $_[0];
         undef $_[0] if $subject eq "b22";
         push @got, captures();
     }
 };
 $run->(my $first  = qr/(\d+)/);
 $run->(my $second = qr/(\w)/);
 is "@got", "1,1 1,2 2 22,1 1,3 3 a,0 0,1 1 b,0 0,1 1",
     'the object is freed when the operator has matched with it';
}

# Closures made from one qr operator share the compiled pattern, and
# differ in the variables that the code block sees.
{
 my @closures = map { my $name = $_; qr/(\w)(?{ $name })/ } "A", "B";
 my @got;

 for my $qr (@closures[0, 0, 1, 1, 0]) {
     "xy" =~ $qr;
     push @got, $^R . captures();
 }
 is "@got", join(" ", map { $_ . "x,0 0,1 1" } qw(A A B B A)),
     'closures of one qr operator take turns';

 # Here the operator is run with one of them while the outer call still
 # needs the captures of another.
 @got = ();
 my $nested;
 $nested = sub {
     my ($qr, @inner) = @_;
     for my $subject ("p", "q") {
         $subject =~ $qr;
         push @got, "$^R$1";
         next if !@inner;

         $nested->($_) for @inner;
         push @got, "$1";
     }
 };
 $nested->($closures[0], @closures[1, 0, 1, 0]);
 is "@got",
     join(" ", map { ("A$_", ("Bp Bq Ap Aq") x 2, $_) } "p", "q"),
     '... also when an outer call needs the captures';
 undef $nested;
}

# The same after a call in which the operator was not needed further out
{
 my @closures = map { my $name = $_; qr/(\w)(?{ $name })/ } "A", "B";
 my @got;

 my $run;
 $run = sub {
     my ($qr, $subject, $inner) = @_;
     $subject =~ $qr;
     my $seen = "$^R$1";
     if ($inner) { $run->($inner, "i") }
     push @got, "$seen$1";
 };
 $run->($closures[0], "x", $closures[1]);
 $run->($closures[0], "y");
 $run->($closures[0], "z", $closures[0]);
 is "@got", "Bii Axx Ayy Aii Azz",
     'an inner match runs the code of its own closure';
 undef $run;

 # A match that fails at once does not run the code.
 @got = ();
 $run = sub {
     my ($qr, $inner) = @_;
     for my $subject ("x", "") {
         $subject =~ $qr;
         $run->($inner) if $inner && !length $subject;
     }
     push @got, $^R;
 };
 $run->($closures[0], $closures[1]);
 $run->($closures[0], $closures[0]);
 is "@got", "B B A A", '... also after a match that failed early';
 undef $run;
}

# Two variables with one object, and another object, in turn
{
 my $first  = qr/(b)(c)?/;
 my $second = $first;
 my $other  = qr/a(b)/;
 my @got;

 my @turns = ($first, $second, $other, $first, $other, $other, $second);
 for my $qr (@turns) {
     "xab" =~ $qr;
     push @got, captures();
 }
 my ($b, $ab) = ("b,2 2,3 3 undef", "b,1 2,3 3");
 is "@got", "$b $b $ab $b $ab $ab $b",
     'one object in two variables takes turns with another';

 # The other object fails to match, and the captures are those from before.
 @got = ();
 my $fails = qr/(z)/;
 for my $turn ([ "ab", $first ], [ "xxb", $second ], [ "ab", $fails ],
               [ "ab", $first ], [ "ab", $fails ])
 {
     my ($subject, $qr) = @$turn;
     $subject =~ $qr;
     push @got, captures();
 }
 my ($at_1, $at_2) = ("b,1 1,2 2 undef", "b,2 2,3 3 undef");
 is "@got", "$at_1 $at_2 $at_2 $at_1 $at_1",
     '... and keeps the captures when the other fails';
}

# Reading the subject runs the operator again, with the same object or
# another one. A tied subject is read before the operator takes the pattern,
# and an overloaded one after that.
{
 package qrRerun;
 use overload '""' => sub { $_[0][0]->() }, fallback => 1;
 sub TIESCALAR { bless [ $_[1] ], $_[0] }
 sub FETCH { $_[0][0]->() }
}
{
 my $qr    = qr/(\w)(\d)/;
 my $other = qr/(\d)/;
 my $match = sub { ${ $_[0] } =~ $_[1] ? captures() : "no:" . captures() };

 my ($inner_qr, $inner_subject, $inner_got);
 my $value = "--a1";
 my $code  = sub {
     $inner_got = $match->(\$inner_subject, $inner_qr);
     return $value;
 };
 tie my $tied, "qrRerun", $code;
 my $overloaded = bless [$code], "qrRerun";

 for my $case ([ "tied", \$tied ], [ "overloaded", \$overloaded ]) {
     my ($name, $subject) = @$case;

     for my $inner ([ "the same qr", $qr, "b,1 1 2,3 2 3" ],
                    [ "another qr", $other, "2,2 2,3 3" ])
     {
         (my $with, $inner_qr, my $expect) = @$inner;

         for my $pass (1 .. 2) {
             $inner_subject = "-b2";
             is $match->($subject, $qr), "a,2 2 3,4 3 4",
                 "$name subject, $with inside: outer match, pass $pass";
             is $inner_got, $expect, "... inner match, pass $pass";
         }

         $value = "--";
         "k" =~ /(k)/;
         is $match->($subject, $qr), "no:k,0 0,1 1",
             "$name subject, $with inside: failed outer match";
         $value = "--a1";

         $inner_subject = "--";
         is $match->($subject, $qr), "a,2 2 3,4 3 4",
             "$name subject, $with inside: outer match after a failed one";
         is $inner_got, "no:k,0 0,1 1",
             '... inner match fails';
     }
 }
}

# The same with captures from before that the outer match must keep
{
 my $qr = qr/(\w)(\d)/;
 my $match;
 my $code = sub { $match->("b2"); "--" };
 tie my $tied, "qrRerun", $code;
 my $overloaded = bless [$code], "qrRerun";
 my @got;

 $match = sub {
     for my $subject (@_) {
         $subject =~ $qr;
         push @got, "$1$2" if @_ > 1;
     }
 };
 $match->("a1", $overloaded, "c3", $overloaded, $overloaded);
 is "@got", "a1 a1 c3 c3 c3",
     'overloaded subject: a failed match keeps the captures';

 @got = ();
 $match->("a1", $tied, "c3", $tied, $tied);
 is "@got", "a1 a1 c3 c3 c3",
     'tied subject: a failed match keeps the captures';
 undef $match;
}

# A tied subject is read in a call for which the captures of the caller have to
# be kept, and reading it runs the operator with another object.
{
 my $qr    = qr/(\w)\d/;
 my $other = qr/\w(\d)/;
 my @got;

 my $match;
 $match = sub {
     my ($with, $subject, @inner) = @_;
     $$subject =~ $with;
     push @got, $1;
     return if !@inner;

     $match->(@inner);
     push @got, $1;
 };
 tie my $tied, "qrRerun", sub { $match->($other, \"b2"); "c3" };
 $match->($qr, \"a1", $qr, \$tied) for 1, 2;
 is "@got", "a 2 c a a 2 c a",
     'tied subject: the operator goes back to the first object';
 undef $match;
}

# A substitution whose own code runs it again
{
 my $qr = qr/(\w)(\d)/;

 my $subst;
 $subst = sub {
     my ($string, $depth) = @_;
     $string =~ s{$qr}{
         my $inner = $depth ? $subst->("x$2y$2", $depth - 1) : "";
         "$2$1($inner)";
     }ge;
     return $string;
 };
 is $subst->("a1-b2", 1), "1a(1x()1y())-2b(2x()2y())",
     "s/\$qr/.../e runs itself with the same object, pass $_" for 1, 2;
 undef $subst;
}

# The last reference to an object goes while the operator takes the pattern,
# and its destructor runs the operator with another one.
{
 my $match = sub { $_[0] =~ $_[1] ? $1 : "no" };
 my ($qr, @got);
 sub qrLast::DESTROY { push @got, $match->("xyz", qr/x(y)/) }

 tie my $tied, "qrRerun", sub { undef $qr; "ab" };
 for my $pass (1 .. 3) {
     $qr = bless qr/(\w)/, "qrLast";
     push @got, $match->("cd", $qr), $match->($tied, $qr);
 }
 is "@got", "y c a y c a y c a", 'the object is destroyed before the match';
}

# ${^LAST_SUCCESSFUL_PATTERN} is a reference to the regexp of an operator. An
# empty pattern in it is matched as such, while an empty string stands for the
# last pattern. Both can be a copy of the same regexp.
fresh_perl_is(<<'PROG', "0-0 0-0 0-0", {},
my ($last, @got);
sub run {
    my ($depth) = @_;
    my $pattern = "";
    for my $pass (1, 2) {
        "ab" =~ $pattern;
        push @got, "$-[0]-$+[0]";
        if ($depth) {
            $last = ${^LAST_SUCCESSFUL_PATTERN};
            run($depth - 1);
            last;
        }
        "b" =~ /(b)/;
        $pattern = $last;
    }
}
run(1);
print "@got";
PROG
     'an empty string and an empty regexp in turn');

# m?? matches once until reset(), whatever became of the regexp
{
 my $qr    = qr/(\w)/;
 my $other = qr/(\d)/;
 my $once  = sub { $_[0] =~ m?$_[1]? ? $1 : "no" };
 my @got;

 push @got, $once->("a1", $qr) for 1 .. 3;
 reset;
 push @got, $once->("b2", $qr) for 1 .. 3;
 is "@got", "a no no b no no", 'm?$qr? matches again after a reset';

 reset;
 @got = map { $once->("c3", $_) } $other, $qr, $qr;
 reset;
 push @got, map { $once->("d4", $_) } $qr, $other;
 is "@got", "3 no no d no", '... with another object in between';
}

# The regexp of the operator is marked as tainted if working out which object
# to use involved tainted data. That is so for one match only.
SKIP: {
 require Config;
 skip "no taint support", 1
     if exists $Config::Config{taint_support} && !$Config::Config{taint_support};

 fresh_perl_is(<<'PROG', "0 1 0 1 1 0 0", { switches => ["-T"] },
use Scalar::Util "tainted";
my $clean   = "";
my $tainted = substr $^X, 0, 0;
my $qr = qr/(\w)/;
my @got;
for my $data ($clean, $tainted, $clean, $tainted, $tainted, $clean) {
    "ab" =~ ("$data-", $qr)[1];
    push @got, tainted($1) ? 1 : 0;
}

# A failed match does not change the mark of the last one that matched.
for my $pass ([ $clean, "ab" ], [ $tainted, "--" ]) {
    my ($data, $subject) = @$pass;
    $subject =~ ("$data-", $qr)[1];
    if ($subject eq "--") {
        "cd" =~ ${^LAST_SUCCESSFUL_PATTERN};
        push @got, defined $1 ? tainted($1) ? 1 : 0 : "undef";
    }
}
print "@got";
PROG
     'one qr object is chosen with tainted data and without');
}

# An operator lets go of the last object when it is freed itself. The code
# blocks return a number because $^R would keep the object.
{
 my $destroyed = 0;
 sub qrCounted::DESTROY { $destroyed++ }

 my $match = eval q{ sub { "ab" =~ $_[0] ? $1 : "no" } };
 {
     my $counted = bless [], "qrCounted";
     my $qr = qr/(a)(?{ $counted && 1 })/;
     is join("", map { $match->($qr) } 1 .. 3), "aaa",
         'an operator from an eval matches';
 }
 is $destroyed, 0, '... and has the pattern when the object is gone';

 undef $match;
 is $destroyed, 1, '... until it is freed';

 # The same when calls inside others have used the operator
 $destroyed = 0;
 $match = eval q{
     sub {
         my ($depth, $self, $qr) = @_;
         "ab" =~ $qr;
         $self->($depth - 1, $self, $qr) for 1 .. $depth;
         return $1;
     }
 };
 {
     my $counted = bless [], "qrCounted";
     my $qr = qr/(a)(?{ $counted && 1 })/;
     is $match->(3, $match, $qr), "a", 'an operator matches in nested calls';
 }

 undef $match;
 is $destroyed, 1, '... and lets go of the pattern when it is freed';
}

done_testing();
