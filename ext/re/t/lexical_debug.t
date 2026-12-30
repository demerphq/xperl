#!./perl

BEGIN {
    require Config;
    if (($Config::Config{'extensions'} !~ /\bre\b/) ){
        print "1..0 # Skip -- Perl configured without re module\n";
        exit 0;
    }
}

use strict;

# must use a BEGIN or the prototypes wont be respected meaning 
# tests could pass that shouldn't
BEGIN { require "../../t/test.pl"; }
my $out = runperl(progfile => "t/lexical_debug.pl", stderr => 1 );

print "1..40\n";

# Each pattern will produce an EXACT node with a specific string in 
# it, so we will look for that. We can't just look for the string
# alone as the string being matched against contains all of them.

ok( $out =~ /EXACT <foo>/, "Expect 'foo'"    );
ok( $out !~ /EXACT <bar>/, "No 'bar'"        );
ok( $out =~ /EXACT <baz>/, "Expect 'baz'"    );
ok( $out !~ /EXACT <bop>/, "No 'bop'"        );
ok( $out =~ /EXACT <boq>/, "Expect 'boq'"    );
ok( $out !~ /EXACT <bor>/, "No 'bor'"        );
ok( $out =~ /EXACT <fip>/, "Expect 'fip'"    );
ok( $out !~ /EXACT <fop>/, "No 'baz'"        );
ok( $out =~ /<liz>/,       "Got 'liz'"       ); # in a TRIE so no EXACT
ok( $out =~ /<zoo>/,       "Got 'zoo'"       ); # in a TRIE so no EXACT
ok( $out =~ /<zap>/,       "Got 'zap'"       ); # in a TRIE so no EXACT
ok( $out =~ /Count=9\n/,   "Count is 9")
    or diag($out);

my $native = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(TRIEE);
my ($e, $f, $bad) = map { chr utf8::unicode_to_native($_) } (0xe9, 0xef, 0xea);
my $re = qr/\A.(?:${e}a|${f}b)\z/;
my @matched;
for my $target (q(X).$e.q(a), q(X).$bad.q(a), q(Xqa)) {
    push @matched, $target =~ $re ? 1 : 0;
}
print qq(matched: @matched\n);
PROG

is(scalar(() = $native =~ /native input, fused octet transitions/g), 3,
    'tracing executes the fused native loop for each target');
my $e = sprintf '%X', utf8::unicode_to_native(0xe9);
like($native, qr/TRIE: Char:0x$e\s+CP:0x$e\s+.* - good ->.* via St:0x[1-9A-F]/,
    'trace shows a successful two-octet character and its middle state');
my $bad = sprintf '%X', utf8::unicode_to_native(0xea);
like($native, qr/TRIE: Char:0x$bad\s+CP:0x$bad\s+.* - fail ->.* via St:0x[1-9A-F]/,
    'trace shows a failed continuation transition and its middle state');
my $q = sprintf '%X', ord 'q';
like($native, qr/TRIE: Char:0x$q\s+.* - fail ->/,
    'trace shows a failed first transition');
my $a = sprintf '%X', ord 'a';
like($native, qr/TRIE: Char:0x$a\s+.* - good ->/,
    'trace shows an invariant native character');
unlike($native, qr/TRIE: Octet:/,
    'native trace reports characters rather than individual UTF octets');
like($native, qr/matched: 1 0 0/, 'traced matches give the expected results');

my $refs = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(MATCH);
q{dogyy} =~ /(?|cat(?<w>s)|dog(?<w>y))\k<w>/;
q{dogyy} =~ /(?|cat(s)|dog(y))\1/;
PROG
like($refs, qr/REFN1,2 .*: "y"/, 'named reference shows the participating buffer');
like($refs, qr/REF1 .*: "y"/, 'numbered reference follows branch reset numbering');

my $rendering = runperl(prog => <<'PROG', stderr => 1);
my ($deparse, $optimise);
{
    use re Debug => qw(DEPARSE);
    BEGIN {
        $deparse = ${^RE_DEBUG_FLAGS};
        print qq{deparse\n} if $deparse && $^H{regcomp};
    }
}
BEGIN { print qq{outside\n} unless $^H{regcomp}; }
{
    use re Debug => qw(OPTIMISE);
    BEGIN {
        $optimise = ${^RE_DEBUG_FLAGS};
        print qq{optimise\n} if $optimise && !($optimise & $deparse);
    }
}
{
    use re Debug => qw(PRETTY);
    BEGIN {
        my $pretty = ${^RE_DEBUG_FLAGS};
        print qq{pretty\n} if $pretty && $^H{regcomp}
            && !($pretty & ($deparse | $optimise));
    }
}
PROG
is($rendering, "deparse\noutside\noptimise\npretty\n",
   'DEPARSE and PRETTY enable separate lexical debug modes');

my $ast = runperl(prog => <<'PROG', stderr => 1);
use re qw(nurex);
use re Debug => qw(AST);
my $rx = qr/a(?:b)c(?:x{2}){3}/;
PROG
my $ast_begin = qr/^REDEBUG AST BEGIN /m;
my $folded_repeat = qr/^REDEBUG AST NODE [^\n]*literal EXACT "x" \{6\}$/m;
like($ast, qr/${ast_begin}Parsed.*?${ast_begin}Join\ adjacent\ literals.*?
              $folded_repeat.*?${ast_begin}Optimized\n/sx,
     'AST records the parsed tree, a rewrite, and the folded repeat');
like($ast, qr/${ast_begin}edit:\ remove\ \#3,\ used\ up\ by\ a\ join\n
              REDEBUG\ AST\ KEEP\ 3\n
              REDEBUG\ AST\ TAIL\ 4\n
              REDEBUG\ AST\ END\n
              .*?${ast_begin}Optimized\n
              REDEBUG\ AST\ KEEP\ 4\n
              REDEBUG\ AST\ END\n/sx,
     'an AST snapshot spells out only the rows that differ from the one before');
like($ast, qr/^REDEBUG\ PARSE\ STEP\ 0\ 0\ 1\ open\ group\n
               REDEBUG\ PARSE\ NODE\ 0\ 0\ 0\ -\ 0\ choice\n
               .*?^REDEBUG\ PARSE\ NODE\ \d+\ \d+\ 7\ 15\ 2\ choice\n
               .*?^REDEBUG\ PARSE\ STEP\ 18\ \d+\ \d+\ finish\ group\n
               REDEBUG\ PARSE\ NODE\ \d+\ \d+\ 7\ 18\ 2\ choice\ \{3\}\n
               .*?${ast_begin}Parsed/msx,
     'AST records the tree as the parser builds it, one change at a time');
like($ast, qr/${ast_begin}edit:\ join\ literal\ \#5\ into\ \#2\n
              .*?^REDEBUG\ AST\ NODE\ 2\ [^\n]*literal\ EXACT\ "ab"\n
              .*?${ast_begin}edit:\ join\ literal\ \#6\ into\ \#2\n
              .*?${ast_begin}Join\ adjacent\ literals\n/msx,
     'AST records each edit inside a rewrite pass before the pass itself');
like($ast, qr/${ast_begin}Optimized.*?^REDEBUG\ EMIT\ 2\ (\d+)\ (\d+)\n(??{ $2 > $1 ? '' : '(*FAIL)' })/msx,
     'AST records the regnodes each node of the final tree emits');

my $recording = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(RECORD);
my ($capture, @words, $resume, $closed, @spans);
my $rx = qr/\A(a|ab)c?\z/;
my $subject = q(ab);
my $buffer = re::_record_exec(sub {
    $capture = $1 if $subject =~ $rx;
});
my $size = length pack q(j6), (0) x 6;
for (my $i = 0; $i < length $buffer; $i += $size) {
    my ($tag, $byte, $depth, $node, $arg, $value) =
        unpack q(j6), substr($buffer, $i, $size);
    push @words, qq($arg at $byte) if $tag == ord q(T);
    $resume = 1 if $tag == ord q(R) && $node == -1;
    $closed = qq($value..$byte) if $tag == ord q(C) && $arg == 1;
    push @spans, qq($value..$byte) if $tag == ord q(V) && $arg == 1;
}
print qq(capture=$capture ($closed); words=@words; resumed=$resume\n);
print qq(spans=@spans\n);
PROG
is($recording, "capture=ab (0..2); words=1 at 1 2 at 2; resumed=1\nspans=0..1 -1..-1 0..2\n",
   'structured recording includes retries and the capture spans they change');

my $search = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(RECORD);
my $rx = qr/(needle)z/;
my $subject = q(abcneedlezy);
my $buffer = re::_record_exec(sub { $subject =~ $rx });
my $size = length pack q(j6), (0) x 6;
for (my $i = 0; $i < length $buffer; $i += $size) {
    my ($tag, $byte, $depth, $node, $arg, $value) =
        unpack q(j6), substr($buffer, $i, $size);
    print chr($arg), qq( at $byte\n) if $tag == ord q(Q);
    if ($tag == ord q(A)) {
        print qq(attempt at $byte\n);
        last;
    }
}
PROG
is($search, "I at 0\na at 3\nM at 3\nattempt at 3\n",
   'the required substring precedes the attempt in the structured recording');

my $blocks = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(RECORD);
my ($calls, $matched) = (0, 0);
my $nested = qr/z/;
my $returned = qr/((b))/;
my $rx = qr/\A(a)(?{ ++$calls; q(z) =~ $nested })(?(?{ 0 })z|)(??{ $returned })\z/;
my $subject = q(ab);
my $buffer = re::_record_exec(sub { $matched = $subject =~ $rx });
my ($size, %entries) = (length pack(q(j6), (0) x 6));
for (my $i = 0; $i < length $buffer; $i += $size) {
    my ($tag, $byte, $depth, $node, $arg, $value) =
        unpack q(j6), substr($buffer, $i, $size);
    print qq(attempt\n) if $tag == ord q(A);
    if ($tag == ord q(E)) {
        $entries{$arg} = $value;
        print qq(enter $value at $byte\n);
    }
    if ($tag == ord q(L)) {
        print qq(return $entries{$arg} at $byte ($value)\n);
    }
    if ($tag == ord q(G)) {
        $entries{switches} .= $arg ? q(R) : q(O);
    }
    print qq(unexpected inner capture\n) if $tag == ord q(V) && $arg > 1;
}
print qq(switched to returned program and back\n) if $entries{switches} =~ /RO/;
print qq(calls=$calls matched=$matched\n);
PROG
is($blocks,
   "attempt\nenter 0 at 1\nreturn 0 at 1 (-1)\nenter 1 at 1\nreturn 1 at 1 (0)\n"
       . "enter 2 at 1\nreturn 2 at 1 (-1)\nswitched to returned program and back\ncalls=1 matched=1\n",
   'block events preserve ownership, condition result and the outer capture history');

my $unwind = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(RECORD);
my $exception = bless {}, q(RegexException);
my $rx = qr/a(?{ die $exception })b/;
my $subject = q(ab);
my $buffer;
eval { re::_record_exec(sub { $subject =~ $rx }, \$buffer) };
print qq(original exception\n) if ref($@) && $@ == $exception;
my $size = length pack q(j6), (0) x 6;
for (my $i = 0; $i < length $buffer; $i += $size) {
    my ($tag, $byte, $depth, $node, $arg, $value) =
        unpack q(j6), substr($buffer, $i, $size);
    print qq(enter at $byte\n) if $tag == ord q(E);
    print qq(unwind at $byte\n) if $tag == ord q(X);
}
PROG
is($unwind, "original exception\nenter at 1\nunwind at 1\n",
   'a recording survives unwind with the original exception object');

my $replaced_buffer = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(RECORD);
my $buffer;
my $rx = qr/a(?{ $buffer = [] })b/;
my ($subject, $matched) = (q(ab));
re::_record_exec(sub { $matched = $subject =~ $rx }, \$buffer);
print qq(matched=$matched buffer=), ref($buffer), qq(\n);
PROG
is($replaced_buffer, "matched=1 buffer=ARRAY\n",
   'a Perl block can replace the caller-owned recorder buffer');

my $bounded = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(RECORD);
# The \B keeps either compiler from folding the group into one node.
my $rx = qr/\A(?:a\Bc){20000}\z/;
my $subject = q(ac) x 20000;
my ($matched, $buffer);
$buffer = re::_record_exec(sub { $matched = $subject =~ $rx; });
my $size = length pack q(j6), (0) x 6;
print qq($matched ), length($buffer) / $size, q( ),
      chr unpack(q(j), substr($buffer, -$size)), qq(\n);
PROG
is($bounded, "1 32769 !\n", 'buffer limit keeps the match result and marks truncation');

my $cached = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(RECORD);
my $rx = qr/^(a+|\w)+[b-d]/;
my $subject = (q(a) x 24) . q(!);
my $matched;
my $buffer = re::_record_exec(sub { $matched = $subject =~ $rx; });
my $size = length pack q(j6), (0) x 6;
for (my $i = 0; $i < length $buffer; $i += $size) {
    if (unpack(q(j), substr($buffer, $i, $size)) == ord q(K)) {
        print qq(cache hit\n) unless $matched;
        last;
    }
}
PROG
is($cached, "cache hit\n", 'recorder identifies execution skipped by the failure cache');

my $capture_limit = runperl(prog => <<'PROG', stderr => 1);
use re Debug => qw(RECORD);
my $head = q((a)) x 180;
my $rx = qr/\A${head}(?:a\Bc){4000}\z/;
my $subject = (q(a) x 180) . (q(ac) x 4000);
my $matched;
my $buffer = re::_record_exec(sub { $matched = $subject =~ $rx; });
my $size = length pack q(j6), (0) x 6;
my $stopped = 0;
for (my $i = 0; $i < length $buffer; $i += $size) {
    ++$stopped if unpack(q(j), substr($buffer, $i, $size)) == ord q(U);
}
print qq($matched $stopped ), chr unpack(q(j), substr($buffer, -$size)), qq(\n);
PROG
is($capture_limit, "1 1 Z\n", 'capture inspection stops without cutting off execution recording');

my $source_map = runperl(prog => <<'PROG', stderr => 1);
my ($plain, $recorded);
{
    use re qw(nurex);
    $plain = qr/^(a|ab)c?$/;
    {
        use re Debug => qw(RECORD);
        $recorded = qr/^(a|ab)c?$/;
    }
}
print qq(unrecorded\n) unless defined re::_source_map($plain);
my ($utf8, $size, @pieces) = unpack q(L*), re::_source_map($recorded);
my (%nodes, $prefix);
while (@pieces) {
    my ($node, $word, $first, $last) = splice @pieces, 0, 4;
    if ($first == 0xFFFFFFFF && $last == $first) {
        delete $nodes{$node};
        next;
    }
    push @{$nodes{$node}{$word}}, qq($first-$last);
    $prefix = 1 if qq(@{$nodes{$node}{0}}) eq q(2-3 4-5);
}
print qq(header=$utf8,$size prefix=$prefix\n);
print qq(candidate 2=5-6\n) if grep {
    exists $_->{2} && qq(@{$_->{2}}) eq q(5-6)
} values %nodes;
PROG
is($source_map, "unrecorded\nheader=0,10 prefix=1\ncandidate 2=5-6\n",
   'source map preserves disjoint prefix and individual TRIE word ranges');

my $rewrite = runperl(prog => <<'PROG', stderr => 1);
use re qw(nurex);
use re Debug => qw(RECORD);
my $rx = qr/^(?:a{2}){3}$/;
my ($metadata, $rendered) = re::_rewrite_info($rx);
print qq(rendered=$rendered\n);
my @records = unpack q(L*), $metadata;
while (@records) {
    my (undef, $flags, $first, $last) = splice @records, 0, 4;
    if ($flags & 4) {
        print q(repeat=), substr($rendered, $first, $last - $first), qq(\n);
    }
}
PROG
like($rewrite, qr/\Arendered=\^a\{6\}\$\n(?:repeat=a\{6\}\n)+\z/,
     'repeat rewrite metadata points to its rendered bounds');

# The loop body is long enough that the loop needs a long jump to
# reach its exit.
my $long_loop = runperl(prog => <<'PROG', stderr => 1);
use re Debug => q(EXECUTE);
my $long = q(b) x 270_000;
print q(aaacq) =~ /^(?:(?:a|aa)(?:$long)?)*q/ ? qq(matched\n) : qq(no match\n);
PROG
like($long_loop,
     qr/WHILEM\[1\/1\]: \(cache\) marking failure at pos 3\n.*^no match$/ms,
     'trace of a failed loop iteration when the loop exit is a long jump');

# The last name in the list that the subpattern is matched against is
# followed by a line end too, and nothing comes after that one.
my $name_wildcard = runperl(prog => <<'PROG', stderr => 1);
use re Debug => q(COMPILE);
no warnings;
print q(:) =~ /\p{na=\/\s\/}/ ? qq(matched\n) : qq(no match\n);
PROG
like($name_wildcard, qr/^no match$/m,
     'a wildcard on the Name property that matches a blank');

# The two negations cancel out, so this is the sequence itself.  In Nu-regex the
# class takes one character of it
my $twice_inverted = runperl(prog => <<'PROG', stderr => 1);
use re Debug => q(COMPILE);
print qq(1\x{FE0F}\x{20E3}) =~ /\A[^\P{na=KEYCAP DIGIT ONE}]/ ? qq(matched $+[0]\n) : qq(no match\n);
PROG
my $is_nurex = defined(&re::_is_nurex) && re::_is_nurex(qr/x/);
{
    local our $TODO = 'Nu-regex takes the whole sequence' if $is_nurex;
    my $length = $is_nurex ? 1 : 3;
    like($twice_inverted, qr/^matched $length$/m,
         'an inverted class of the \P{} of a named sequence');
}
