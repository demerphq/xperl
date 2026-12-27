#!perl

# Test which regex engine compiles a pattern, and what a pattern with a code
# block gets, where the engine of a module is in scope. XS::APItest has a
# minimal engine for this. It looks for the text of the pattern as it is
# written, so "." does not match "a" there.

use strict;
use warnings;

BEGIN { require '../../t/test.pl' }

use Config;
use XS::APItest ();

my @warnings;
$SIG{__WARN__} = sub { push @warnings, @_ };

sub no_warnings {
    my ($name) = @_;

    is(join("", @warnings), "", "$name: no warnings");
    @warnings = ();
}

# The engine is the one in scope of the operator, whatever object from another
# engine the operator had before.

my $perls = qr/perl/;
my $other = do {
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
    qr/other/;
};
my $other_op_comp = do {
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine(1) }
    qr/other/;
};

# Call the sub with strings and objects in turn. It returns whether "a" matches
# its argument.
sub engine_is {
    my ($expect, $name, $code) = @_;

    for my $list ([ "string first", ".", $other, ".", $perls, "." ],
                  [ "object first", $other, ".", $$other, "..?", ".", "." ],
                  [ "op_comp",      ".", $other_op_comp, ".", "." ],
                  [ "perl's first", $perls, ".", $$perls, "." ])
    {
        my ($order, @patterns) = @$list;
        my @used;
        for my $pattern (@patterns) {
            my $matched = $code->($pattern);
            my $is_object = ref $pattern || ref \$pattern eq "REGEXP";
            push @used, $matched ? "perl" : "other" unless $is_object;
        }
        # The engine of the last regexp is used
        local $::TODO = "engine of an earlier object is used"
            if $order eq "string first"
            || (($expect eq "perl") xor ($order eq "perl's first"));
        is("@used", join(" ", ($expect) x @used), "$name: $order");
    }
}

engine_is("perl", "m//",    sub { "a" =~ /$_[0]/ });
engine_is("perl", "=~",     sub { "a" =~ $_[0] });
engine_is("perl", "qr//",   sub { my $qr = qr/$_[0]/; "a" =~ $qr });
engine_is("perl", "s///",   sub { my $s = "a"; $s =~ s/$_[0]/b/; $s eq "b" });
engine_is("perl", "split",  sub { split(/$_[0]/, "1a2", -1) > 1 });
engine_is("perl", "array",  sub { my @list = $_[0]; "a" =~ /@list/ });

engine_is("perl", "string eval", eval 'sub { "a" =~ /$_[0]/ }');
engine_is("perl", "code block", sub {
    my ($pattern) = @_;
    my $matched;
    "x" =~ m{x(?{ $matched = "a" =~ /$pattern/ })};
    $matched;
});

{
    my ($pattern, $matched);
    my $qr = qr{x(?{ $matched = "a" =~ /$pattern/ })};
    engine_is("perl", "code block of a qr// used in another scope", sub {
        ($pattern) = @_;
        BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
        "x" =~ $qr;
        $matched;
    });
}

sub in_perls_scope { "a" =~ /$_[0]/ }
{
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
    sub in_other_scope { "a" =~ /$_[0]/ }

    engine_is("perl", "sub called from another scope",
              sub { in_perls_scope($_[0]) });
    engine_is("other", "m//, other engine", sub { "a" =~ /$_[0]/ });
    engine_is("other", "qr//, other engine",
              sub { my $qr = qr/$_[0]/; "a" =~ $qr });
    engine_is("other", "string eval, other engine",
              eval 'sub { "a" =~ /$_[0]/ }');

    my $closure = sub { "a" =~ /$_[0]/ };
    BEGIN { delete $^H{regcomp} }
    engine_is("other", "closure, other engine", sub { $closure->($_[0]) });
    engine_is("other", "sub, other engine", sub { in_other_scope($_[0]) });
}

engine_is("perl", "condition of a loop with the other engine", sub {
    my ($pattern) = @_;
    my ($n, $matched) = (0, 0);
    while (($matched += "a" =~ /$pattern/), $n++ < 2) {
        BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
        my $x = "b" =~ /$n/;
    }
    $matched == 3;
});
engine_is("perl", "after a do block with the other engine", sub {
    my ($pattern) = @_;
    do {
        BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
        my $x = "b"; 1;
    } && "a" =~ /$pattern/;
});

# The same text is compiled again for the other engine

{
    my $dot = do {
        BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
        qr/./;
    };
    my @matched = map { "a" =~ $_ ? 1 : 0 } ".", $dot, ".", $dot, ".";
    local $::TODO = "engine of an earlier object is used";
    is("@matched", "1 0 1 0 1", "an object with the same text as the string");
}
no_warnings("engine in scope");

# The debugging engine of the re module is another one too

SKIP: {
    skip "no re module", 4 unless $Config{extensions} =~ /\bre\b/;

    my $out = runperl(stderr => 1, prog => <<'PROG');
$| = 1;
my $debug = do { use re q(debug); qr/zz/ };
for my $p (q(b), $debug, q(c), $debug, q(zz)) {
    print qq(== using $p\n);
    my $qr = qr/$p/;
}
print qq(== done\n);
PROG
    local $::TODO = "engine of an earlier object is used";
    unlike($out, qr/^Compiling REx "c"/m,
           "string after a debugging object: not compiled for debugging");
    is(() = $out =~ /^Compiling REx "zz"/mg, 1,
       "string with the text of the object: not compiled for debugging");

    $out = runperl(stderr => 1, prog => <<'PROG');
my $plain = qr/zz/;
use re q(debug);
for my $p (q(b), $plain, q(c), q(c)) { my $qr = qr/$p/ }
PROG
    like($out, qr/^Compiling REx "c"/m,
         "string after a plain object: compiled for debugging");
    like($out, qr/^Skipping recompilation of unchanged REx "c"/m,
         "the same string again is not compiled again");
}

# A qr// with a literal code block needs an engine that takes the ops of the
# block, which is one with op_comp.

my $not_supported
    = qr/^Code block in qr\/\/ is not supported by the regex engine in scope at /;

my @literal = (
    [ 'qr//',               'my $q = qr/a(?{ 1 })b/' ],
    [ 'qr//, closure',      'my $q = qr/a(?{ sub { $x } })b/' ],
    [ 'qr//, two blocks',   'my $q = qr/a(?{ 1 })b(?{ 2 })/' ],
    [ 'qr//, (??{ })',      'my $q = qr/a(??{ 1 })b/' ],
    [ 'qr//, (*{ })',       'my $q = qr/a(*{ 1 })b/' ],
    [ 'qr//, (**{ })',      'my $q = qr/a(**{ 1 })b/' ],
    [ 'qr//, condition',    'my $q = qr/a(?(?{ 1 })b|c)/' ],
);

# Elsewhere the engine gets the text, and can do with it what it wants
my @as_text = (
    [ 'm//',                '$x =~ /a(?{ 1 })b/' ],
    [ 'm//, two blocks',    '"a(?{ 1 })b(??{ 2 })" =~ /a(?{ 1 })b(??{ 2 })/' ],
    [ 's///',               '$x =~ s/a(?{ 1 })b/c/' ],
    [ 's///e',              '$x =~ s/a(?{ 1 })b/uc $x/e' ],
    [ 'split',              'split(/a(?{ 1 })b/, $x) == 2' ],
    [ 'run-time qr//',      'my $q = qr/$y(?{ 1 })b/; $x =~ $q' ],
    [ 'run-time qr//, closure', 'my $q = qr/$y(?{ sub { $x } })b/ for 1, 2; 1' ],
    [ 'run-time m//',       '$x =~ /$y(?{ 1 })b/' ],
    [ 'run-time s///',      '$x =~ s/$y(?{ 1 })b/c/' ],
    [ 'run-time split',     'split(/$y(?{ 1 })b/, $x) == 2' ],
    [ 'string',             'my $s = q{a(?{ 1 })b}; $x =~ $s' ],
);

for my $eval ("", "use re 'eval'; ") {
    my $with = $eval ? ", use re 'eval'" : "";

    for my $test (@literal) {
        my ($name, $code) = @$test;

        for my $op_comp (0, 1) {
          TODO: {
            my $full = "literal code block, $name$with";

            # The compile is left unfinished and may not return
            todo_skip("$full: no error", 1) if !$op_comp;

            my $result = eval 'my $x = "1a(?{ 1 })b2"; ' . $eval
                . "BEGIN { \$^H{regcomp} = XS::APItest::fake_regex_engine($op_comp) } "
                . "$code; 1";
            my $error  = $@;

            if ($op_comp) {
                is($result, 1, "$full: op_comp takes it")
                    or diag($error);
            }
            else {
                like($error, $not_supported, "$full: error");
            }
          }
        }
        is(eval 'my $x = 1; my $f = sub { $x + 1 }; $f->()', 2,
           "literal code block, $name$with: code after it compiles");
    }

    for my $test (@as_text) {
        my ($name, $code) = @$test;

        for my $op_comp (0, 1) {
            my $result = eval 'my $x = "1a(?{ 1 })b2"; my $y = "a"; ' . $eval
                . "BEGIN { \$^H{regcomp} = XS::APItest::fake_regex_engine($op_comp) } "
                . $code;
            ok($result,
               "code block as text, $name$with, op_comp $op_comp: has the text")
                or diag($@);
        }
    }
}

{
    my $result = eval <<'CODE';
        BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
        my $q = qr/a[(?{}]b/;
        ref $q;
CODE
    is($result, "Regexp", "a class that looks like a code block");
}

# In the middle of a file, where the parser has more to do

$::TODO = "no error";
fresh_perl_like(<<'PROG', $not_supported, {}, "qr// in a block of a file");
BEGIN { alarm 20 if $^O ne "MSWin32" }
use strict;
use XS::APItest ();
my $x = 1;
{
    BEGIN { $^H{regcomp} = XS::APItest::fake_regex_engine() }
    my $q = qr/a(?{ $x })b/;
    print ref $q, "\n";
}
print "end\n";
PROG
undef $::TODO;
no_warnings("code blocks");

done_testing();
