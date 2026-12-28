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

done_testing();
