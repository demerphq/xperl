#!perl

# Test what perl's own regex engine does with a qr// object that another
# engine compiled. XS::APItest has a minimal engine for this.

use strict;
use warnings;

use Test::More;
use Config;
use File::Temp;

use XS::APItest ();

our $TODO;
our $hits;

my @warnings;
$SIG{__WARN__} = sub { push @warnings, @_ };

# Compile the text with the other engine. The options are the package
# variables that it reads, without their prefix.
sub other {
    my ($text, %opt) = @_;
    no warnings "once";

    local $XS::APItest::fake_regex_text = $opt{text} // "wrapped";
    local $XS::APItest::fake_regex_pok  = $opt{pok};
    local $XS::APItest::fake_regex_fill = $opt{fill};

    if ($opt{op_comp}) {
        BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine(1) }
        return qr/$text/;
    }
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
    return qr/$text/;
}

sub no_warnings {
    my ($name) = @_;

    is(join("", @warnings), "", "$name: no warnings");
    @warnings = ();
}

sub dies_like {
    my ($code, $expect, $name) = @_;

    my $result = eval { $code->(); 1 };
    is($result, undef, "$name: dies");
    like($@, $expect, "$name: error");
}

my $not_supported
    = qr/^Pattern compiled by another regex engine returned by \(\?\?\{ \.\.\. \}\) is not supported at /;
my $no_text
    = qr/^Pattern compiled by another regex engine has no text to interpolate at /;
my $not_allowed = qr/^Eval-group not allowed at runtime/;

# Each kind of object to try
my @kinds = (
    [ "no POK"         => () ],
    [ "POK"            => pok => 1 ],
    [ "raw text"       => text => "raw" ],
    [ "raw text, POK"  => text => "raw", pok => 1 ],
    [ "op_comp"        => op_comp => 1 ],
    [ "op_comp, POK"   => op_comp => 1, pok => 1 ],
);

# The object by itself

for my $kind (@kinds) {
    my ($name, @opt) = @$kind;
    my $q = other("b.", @opt);

    ok("ab.c" =~ $q,     "$name: the other engine runs a bare object");
    ok("abxc" !~ $q,     "$name: and takes its text literally");
    ok("ab.c" =~ /$q/,   "$name: the same between slashes");
    ok("abxc" !~ /$q/,   "$name: and no match");

    my $copy = qr/$q/;
    ok("abxc" !~ $copy,  "$name: qr// of it is the same object");

    my @one = ($q);
    ok("abxc" !~ /@one/, "$name: so is an array with only that");
}
is("" . other("b"), "(?^:b)", "the object as a string");
is("" . other("b", text => "raw"), "b", "the object as a string, raw text");
no_warnings("bare object");

# An object that is part of a pattern gives its text

for my $kind (@kinds) {
    my ($name, @opt) = @$kind;
    my $q = other("b", @opt);

    local $TODO = "the text is lost without POK" unless { @opt }->{pok};

    ok("xyz" !~ /^$q/, "$name: /^\$q/ does not match without the text");
    ok("byz" =~ /^$q/, "$name: /^\$q/ matches");
    is(("xby" =~ /x($q)y/)[0], "b", "$name: in a group");
    ok("xyz" !~ /^$$q/, "$name: the object without its reference");

    my $dot = other("b.", @opt);
    ok("xbyz" =~ /x${dot}z/, "$name: perl's rules apply to the text");

    my @qs = (other("b", @opt), other("c", @opt));
    ok("xb cy" =~ /x@{qs}y/, "$name: array");
    ok("x y"   !~ /x@{qs}y/, "$name: array, no match");

    my $qr = qr/^$q\z/;
    is(ref $qr, "Regexp", "$name: qr// with it");
    ok("b" =~ $qr, "$name: qr// with it matches");
    ok("c" !~ $qr, "$name: qr// with it, no match");

    is(re::qrstr/x$q/r, "x$$q", "$name: re::qrstr") if { @opt }->{pok};
    is(re::qrstr/x$q/r, "x" . "$q", "$name: re::qrstr is as a string");
    is(re::qrstr/$q/r,  "$q", "$name: re::qrstr with nothing else");

    no_warnings($name);
}

{
    package Other::Overload;
    use overload 'qr' => sub { $_[0]{qr} };
}
{
    package Other::Tied;
    sub TIEARRAY { my ($class, @list) = @_; bless [@list], $class }
    sub FETCH    { $_[0][$_[1]] }
    sub FETCHSIZE { scalar @{$_[0]} }
}

{
    local $TODO = "the text is lost without POK";

    my $object = bless { qr => other("b") }, "Other::Overload";
    ok("xyz" !~ /^$object/, "from a qr overload, no match");
    ok("byz" =~ /^$object/, "from a qr overload");

    tie my @tied, "Other::Tied", other("b"), ${ other("c") };
    ok("xyz" !~ /^$tied[0]/, "tied element, no match");
    ok("byz" =~ /^$tied[0]/, "tied element");
    ok("xyz" !~ /^$tied[1]/, "tied element with the object itself, no match");
    ok("cyz" =~ /^$tied[1]/, "tied element with the object itself");
    ok("xb cy" =~ /x@{tied}y/, "tied array");

    no_warnings("overload and tie");
}

# UTF-8

for my $pok (0, 1) {
    local $TODO = "the text is lost without POK" unless $pok;

    my $name  = $pok ? "UTF-8, POK" : "UTF-8";
    my $wide  = other("\x{100}b", pok => $pok);
    my $upper = other("\xE9",     pok => $pok);

    ok("x\x{100}b" =~ /^x$wide\z/,  "$name: UTF-8 text in a byte pattern");
    ok("x"         !~ /^x$wide\z/,  "$name: UTF-8 text, no match");
    ok("\xE9\x{100}b" =~ /^\xE9$wide\z/,
                                    "$name: the pattern is upgraded for it");
    ok("\x{100}\xE9" =~ /^\x{100}$upper\z/,
                                    "$name: byte text in a UTF-8 pattern");
    ok("\x{100}\xE9\x{100}b" =~ /^\x{100}$upper$wide\z/, "$name: both");
    ok("\x{100}\xE9" !~ /^\x{100}$wide\z/, "$name: other text, no match");

    {
        use bytes;
        my $octets = "x\x{100}b";
        ok($octets =~ /^x$wide\z/, "$name: under use bytes");
        ok("x"     !~ /^x$wide\z/, "$name: under use bytes, no match");
    }
    no_warnings($name);
}

# The private data is not taken for that of perl's own engine

for my $op_comp (0, 1) {
    my $name = "other private data, op_comp $op_comp";
    my $q    = other("\xE9", pok => 1, op_comp => $op_comp, fill => 0x101);

    ok("x\xE9" =~ /^x$q\z/,             "$name: part of a pattern");
    ok("\x{100}\xE9" =~ /^\x{100}$q\z/, "$name: part of a UTF-8 pattern");
    no_warnings($name);
}

# Code in the text is run-time code

for my $kind (@kinds) {
    my ($name, @opt) = @$kind;
    my $q = other('(?{ $::hits++ })b', @opt);

    local $TODO = "the text is lost without POK" unless { @opt }->{pok};

    dies_like(sub { "ab" =~ /a$q/ }, $not_allowed, "$name: code in the text");
    dies_like(sub { "\x{100}b" =~ /\x{100}$q/ }, $not_allowed,
              "$name: code in the text, UTF-8 pattern");

    use re 'eval';
    $hits = 0;
    ok("ab" =~ /a$q/, "$name: code in the text with use re 'eval'");
    is($hits, 1, "$name: the code was run");
    ok("\x{100}b" =~ /\x{100}$q/,
       "$name: code in the text with use re 'eval', UTF-8 pattern");
    is($hits, 2, "$name: the code was run again");
    no_warnings("$name with code");
}

# The rest of the pattern can have code blocks before and after it

{
    local $TODO = "the text is lost without POK";

    my $seen = "";
    my $own  = qr/(?{ $seen .= "own" })c/;
    my $q    = other("\xE9");

    ok("\x{100}\xE9c!" =~
        /^\x{100}(?{ $seen .= "first " })$q(?{ $seen .= "then " })$own!\z/,
       "code blocks around the text");
    is($seen, "first then own", "code blocks around the text were run");
    no_warnings("code blocks");
}

# An object without text

for my $opt ([ text => "none" ], [ text => "none", op_comp => 1 ]) {
    my $name = join " ", @$opt;
    my $q    = other("b", @$opt);

    ok("ab" =~ $q,   "$name: a bare object matches");
    ok("a"  !~ $q,   "$name: a bare object does not match");
    ok("ab" =~ /$q/, "$name: the same between slashes");

    local $TODO = "taken for an empty string";

    dies_like(sub { "xyz" =~ /^$q/ },       $no_text, "$name: /^\$q/");
    dies_like(sub { "xyz" =~ /$q$q/ },      $no_text, "$name: twice");
    dies_like(sub { my @l = ("a", $q); "xyz" =~ /@l/ },
                                            $no_text, "$name: array");
    dies_like(sub { my $r = qr/^$q/ },      $no_text, "$name: qr//");
    dies_like(sub { my $r = re::qrstr/$q/ }, $no_text, "$name: re::qrstr");
    no_warnings($name);
}
{
    local $TODO = "taken for an empty string";
    my $q = other("", text => "raw", pok => 1);
    dies_like(sub { "xyz" =~ /^$q/ }, $no_text, "empty text");
    no_warnings("empty text");
}
{
    my $q = other("");
    ok("xyz" =~ /^${q}x/, "an empty pattern with a wrapper has a text");
    @warnings = ();
}

# The pattern is for the other engine, and perl joins the parts

for my $op_comp (0, 1) {
    local $TODO = "the text is lost without POK";
    my $q = other("b", text => "raw", op_comp => $op_comp);

    local $XS::APItest::fake_regex_text = "raw";
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
    ok("a.b" =~ /.$q/, "part of a pattern for the other engine");
    ok("a.c" !~ /.$q/, "part of a pattern for the other engine, no match");
    BEGIN { delete $^H{regcomp} }
    no_warnings("pattern for the other engine");
}

# An object returned by a block

for my $kind (@kinds, [ "no text" => text => "none" ]) {
    my ($name, @opt) = @$kind;
    my $q = other("b", @opt);

    local $TODO = "its private data is read as a program";

    dies_like(sub { "abcab" =~ /a(??{ $q })c/ },   $not_supported,
              "$name: block returns a reference");
    dies_like(sub { "abcab" =~ /a(??{ $$q })c/ },  $not_supported,
              "$name: block returns the object");
    dies_like(sub { "abcab" =~ /a(**{ $q })c/ },   $not_supported,
              "$name: optimistic block");
    dies_like(sub { "abab" =~ /(?:a(??{ $q }))+/ for 1 .. 2 }, $not_supported,
              "$name: the same scalar each time");

    {
        my $held = "b";
        my $use  = sub { "abcab" =~ /a(??{ $held })c/ };
        {
            local $TODO;
            ok($use->(), "$name: a scalar with a string");
        }
        $held = $q;
        dies_like($use, $not_supported, "$name: the scalar now has a reference");
        dies_like($use, $not_supported, "$name: and again");

        {
            local $TODO;
            $held = "b";
            ok($use->(), "$name: the scalar has a string again");
        }
        $held = $$q;
        dies_like($use, $not_supported, "$name: the scalar now has the object");

        {
            local $TODO;
            $held = qr/b/;
            ok($use->(), "$name: the scalar has a qr// of perl's own");
        }
    }

    my $object = bless { qr => $q }, "Other::Overload";
    dies_like(sub { "abcab" =~ /a(??{ $object })c/ }, $not_supported,
              "$name: from a qr overload");

    dies_like(sub { "abcab" =~ /a(??{ qr{(??{ $q })} })c/ }, $not_supported,
              "$name: in a pattern returned by a block");

    ok("abcab" =~ /a(?:x|bc)a/, "$name: a match after the error");
    no_warnings("$name, returned by a block");
}

# As part of a pattern or a string that is returned, it gives its text

for my $kind (@kinds) {
    my ($name, @opt) = @$kind;
    my $q = other("b", @opt);

    ok("abcab" =~ /a(??{ "$q" })c/, "$name: block returns its string");
    ok("abcab" =~ /(??{ "a$q" })c/, "$name: block returns a string with it");

    local $TODO = "the text is lost without POK" unless { @opt }->{pok};
    ok("abcab" =~ /(??{ qr{a$q} })c/, "$name: block returns a qr// with it");
    ok("aca"   !~ /(??{ qr{a$q} })c/, "$name: and no match");
    no_warnings("$name, text returned by a block");
}

# The other engine is in scope where the block is

{
    my $own    = qr/b/;
    my $string = "b";

    ok("abcab" =~ /a(??{
            BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
            $string })c/, "string, other engine in scope of the block");
    ok("abcab" =~ /a(??{
            BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
            "[" . $string . "]" })c/,
       "class in a string, other engine in scope of the block");
    ok("abcab" =~ /a(??{
            BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
            $own })c/, "own qr//, other engine in scope of the block");

    use re 'eval';
    $hits = 0;
    my $code = '(?{ $::hits++ })b';
    for my $n (1, 2) {
        ok("abcab" =~ /a(??{
                BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
                $code })c/,
           "string with code, other engine in scope of the block");
        is($hits, $n, "the code was run");
    }
    no_warnings("other engine in scope of the block");
}

# The other engine is in scope where a pattern of perl's own is run. A copy
# of the text is compiled there for the code blocks in it.

for my $op_comp (0, 1) {
    use re 'eval';
    my $code  = '(?{ $::hits++ })b';
    my $outer = qr/a(??{ $code })c/;
    my $own   = qr/z/;

    my @matched;
    $hits = 0;
    if ($op_comp) {
        BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine(1) }
        @matched = map { eval { scalar("abcab" =~ $_) } } $outer, $own, $code;
    }
    else {
        BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
        @matched = map { eval { scalar("abcab" =~ $_) } } $own, $outer, $code;
        @matched[0, 1] = @matched[1, 0];
    }

    ok($matched[0], "string with code returned to a qr//, op_comp $op_comp");
    ok($matched[2], "string with code after a qr//, op_comp $op_comp");
    ok($hits >= 2,  "the code was run at each place");
    no_warnings("other engine in scope of the match");
}

# A qr// goes between perl's own engines as it was compiled, with the
# variables of its code blocks.

SKIP: {
    skip "no re module", 1 unless $Config{extensions} =~ /\bre\b/;

    my (@plain, @debug);
    my $seen = "";
    for my $n (1, 2) {
        push @plain, qr/(?{ $seen .= "plain$n " })b/;
    }

    # Keep the debug output away from the results
    my $log = File::Temp->new;
    open my $stderr, ">&", \*STDERR or die "Cannot dup STDERR: $!";
    open STDERR, ">&", $log         or die "Cannot redirect STDERR: $!";

    my @results;
    my $try = sub {
        my ($name, $matched) = @_;
        push @results, [ $name, $matched, $seen ];
        $seen = "";
    };

    # Compile this now, as that gives debug output too
    eval q{
        use re 'debug';
        for my $n (1, 2) {
            push @debug, qr/(?{ $seen .= "debug$n " })b/;
        }
        for my $n (0, 1) {
            my $p = $plain[$n];
            my $m = $n + 1;
            $try->("plain$m returned",
                   scalar "abc" =~ /a(??{ $p })c/);
            $try->("plain$m interpolated",
                   scalar "abc" =~ /a${p}c/);
            $try->("plain$m interpolated, UTF-8",
                   scalar "\x{100}\xE9bc" =~ /\x{100}\xE9${p}c/);
        }
        1;
    } or push @results, [ "eval: $@", 0, "" ];
    for my $n (0, 1) {
        my $d = $debug[$n];
        my $m = $n + 1;
        $try->("debug$m returned",     scalar "abc" =~ /a(??{ $d })c/);
        $try->("debug$m interpolated", scalar "abc" =~ /a${d}c/);
        $try->("debug$m interpolated, UTF-8",
               scalar "\x{100}\xE9bc" =~ /\x{100}\xE9${d}c/);
    }
    eval q{
        use re Debug => 'EXECUTE';
        for my $n (0, 1) {
            my $d = $debug[$n];
            my $m = $n + 1;
            $try->("debug$m returned to a Debug pattern",
                   scalar "abc" =~ /a(??{ $d })c/);
            $try->("debug$m interpolated in a Debug pattern",
                   scalar "abc" =~ /a${d}c/);
        }
        1;
    } or push @results, [ "eval: $@", 0, "" ];

    open STDERR, ">&", $stderr or die "Cannot restore STDERR: $!";

    for my $result (@results) {
        my ($name, $matched, $ran) = @$result;
        my ($which) = $name =~ /^(\w+)/;
        ok($matched, "$name: matches");
        is($ran, "$which ", "$name: its own code block was run");
    }
    ok(-s $log->filename, "there was debug output");
    no_warnings("perl's own engines");
}

done_testing();
