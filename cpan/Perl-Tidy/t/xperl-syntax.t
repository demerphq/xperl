use strict;
use warnings;
use Test::More;
use Perl::Tidy;
use File::Temp qw(tempfile);
use IPC::Open3;
use Symbol qw(gensym);

my $has_xperl = eval 'use xperl; 1';

sub compile_source {
    my ($source) = @_;
    my ( $file, $path ) =
      tempfile( 'tidy-syntax-XXXXXX', DIR => '.', UNLINK => 1 );
    print {$file} $source;
    close $file or die $!;
    my $stderr = gensym;
    my $pid =
      open3( undef, my $stdout, $stderr,
        $^X, ( map { "-I$_" } grep { !ref } @INC ),
        '-c', $path );
    my $out = do { local $/; <$stdout> };
    my $err = do { local $/; <$stderr> };
    waitpid( $pid, 0 );
    return ( $?, $out . $err );
}

sub format_source {
    my ( $source, $options ) = @_;
    my ( $output, $errors, $stderr ) = ( '', '', '' );
    my $status = Perl::Tidy::perltidy(
        source      => \$source,
        destination => \$output,
        errorfile   => \$errors,
        stderr      => \$stderr,
        argv        => '-npro ' . ( $options || '' ),
    );
    return ( $status, $output, $errors, $stderr );
}

my @cases = (
    [ 'builtin predicate patterns', <<'SOURCE' ],
use xperl;
multi sub classify($number = Int()) {return $number}
multi sub classify($other) {return $other}
my $value = 1;
dispatch ($value) {
    on ($number = Int()) {say $number}
    on ($text = DefinedVal()) {say $text}
}
SOURCE
    [ 'roles keep separate method namespaces', <<'SOURCE' ],
use xperl;
role First {method same() {return 1}}
role Second {method same() {return 2}}
role Combined :implements(First) {method required;}
class Consumer :implements(Combined) {method required() {return 3}}
my $object = Consumer->new;
my $member = $object implements First;
my $composed = $object implements Combined;
SOURCE
    [ 'role versions and async methods', <<'SOURCE' ],
use xperl;
role Versioned 1.2 {
    async multi method fetch(0) {return 0}
    async multi method fetch($x if $x > 0) {return await lookup($x)}
}
role Another {async method fetch($x) {return await lookup($x)}}
SOURCE
    [ 'named and anonymous async subs', <<'SOURCE' ],
use xperl;
async sub fetch($x) {return await lookup($x)}
my $callback = async sub ($x) {return await lookup($x)};
SOURCE
    [ 'lexical async declarations', <<'SOURCE' ],
use xperl;
my async sub fetch($x) {return await lookup($x)}
{ my async sub fetch($x) {return await other($x)} }
state async sub cached() {return await fetch(1)}
SOURCE
    [ 'async multi clauses', <<'SOURCE' ],
use xperl;
async multi sub fetch(0) {return 0}
async multi sub fetch($x if $x > 0) {return await lookup($x)}
SOURCE
    [ 'async methods', <<'SOURCE' ],
use xperl;
class Example {
    async method fetch($x) {return await lookup($x)}
    my async method private($x) {return await lookup($x)}
    async multi method choose(0) {return 0}
    async multi method choose($x if $x > 0) {return await lookup($x)}
}
SOURCE
    [ 'multiline prefixes', <<'SOURCE' ],
use xperl;
my
async # declaration prefix
sub fetch($x) {return await lookup($x)}
async
multi
sub choose(0) {return 0}
{ my async # first scope
sub same_name() {return 1} }
{ my async # second scope
sub same_name() {return 2} }
SOURCE
    [ 'generator expressions and lazy iteration', <<'SOURCE' ],
use xperl;
my $flag = 1;
my $g = gen {yield 1, 2; yield /pattern/; return;};
for (iter $g) {say $_}
my @mapped = map {$_ * 2} iter gen {yield 1; yield 2;};
my @kept = grep {$_ > 1} iter gen {yield 1; yield 2;};
my $choice = $flag ? gen {yield 1;} : gen {yield 2;};
my $adder = gen ($x, $y) {yield $x + $y;};
SOURCE
    [ 'defer ends its statement', <<'SOURCE', <<'EXPECTED' ],
use xperl;
my $x = 0;
defer { cleanup(); } dispatch ($x) {on (0) {zero()} on ($n if $n > 0) {positive($n)}}
SOURCE
use xperl;
my $x = 0;
defer { cleanup(); }
dispatch ($x) {
    on (0)              { zero() }
    on ( $n if $n > 0 ) { positive($n) }
}
EXPECTED
    [ 'defer inside async and generator bodies', <<'SOURCE' ],
use xperl;
async sub work($x) {defer {cleanup($x)} return await lookup($x)}
my $g = gen {defer {cleanup()} yield 1;};
SOURCE
    [ 'await and yield operands', <<'SOURCE' ],
use xperl;
my $x = 1;
async sub work($x) {my $y = await lookup($x) // fallback(); return $y;}
my $g = gen {yield /foo/; yield $x ? 1 : 2; yield ();};
SOURCE
    [ 'ordinary calls and keys', <<'SOURCE' ],
async($x); gen($x); defer($x); await($x); yield($x);
role($x); implements($x);
$object->async($x); $object->gen($x); $object->defer($x);
$object->await($x); $object->yield($x);
$object->role($x); $object->implements($x);
my %names = (async => 1, gen => 2, defer => 3, await => 4, yield => 5);
SOURCE
    [ 'declared ordinary functions retain their prototypes', <<'SOURCE' ],
use strict;
sub yield () {42}
sub await () {24}
my $x = yield / 2;
my $y = yield / 3;
my $a = await / 2;
my $b = await / 3;
SOURCE
    [ 'aliased ordinary functions retain slash heuristics', <<'SOURCE' ],
use strict;
BEGIN { *await = sub () {42}; *yield = sub () {24}; }
my $x = await / 2;
my $y = await / 3;
my $a = yield / 2;
my $b = yield / 3;
SOURCE
    [ 'signed generator expression chaining', <<'SOURCE', <<'EXPECTED' ],
use xperl;
my $v = gen ($x) {yield $x}->(3);
SOURCE
use xperl;
my $v = gen ($x) { yield $x }
  ->(3);
EXPECTED
    [ 'signatureless generator expression chaining', <<'SOURCE', <<'EXPECTED' ],
use xperl;
my $v = gen {yield 3}->();
SOURCE
use xperl;
my $v = gen { yield 3 }
  ->();
EXPECTED
);

for my $case (@cases) {
    my ( $name, $source, $want ) = @$case;
    my ( $status, $output, $errors, $stderr ) = format_source($source);
    is( $status, 0,     "$name accepted" );
    is( $errors, '',    "$name has no parsing diagnostics" );
    is( $stderr, '',    "$name has no stderr" );
    is( $output, $want, "$name formatting" ) if defined $want;

    my ( $again_status, $again, $again_errors ) = format_source($output);
    is( $again_status, 0,       "$name formatted output accepted" );
    is( $again_errors, '',      "$name formatted output has no diagnostics" );
    is( $again,        $output, "$name formatting is stable" );

  SKIP: {
        skip 'syntax compilation requires XPerl', 2 unless $has_xperl;
        my ( $original_status, $original_errors ) = compile_source($source);
        is( $original_status, 0, "$name source compiles" )
          or diag $original_errors;
        my ( $compiled_status, $compiled_errors ) = compile_source($output);
        is( $compiled_status, 0, "$name formatted output compiles" )
          or diag $compiled_errors;
    }
}

my ( $status, $output, $errors ) =
  format_source( 'gen($x); defer($x); await($x); yield($x); async($x);',
    '-uf=noxperl' );
is( $status, 0,  'XPerl recognition can be disabled' );
is( $errors, '', 'disabled syntax has no diagnostics' );
unlike(
    $output,
    qr/\b(?:gen|defer|await|yield|async) \(/,
    'ordinary function spacing is retained'
);

my ( $reenabled, undef, $reenabled_errors ) =
  format_source( 'defer { cleanup(); } work();', '-uf=xperl' );
is( $reenabled, 0, 'XPerl recognition can be reenabled in the same process' );
is( $reenabled_errors, '', 'reenabled syntax has no diagnostics' );

done_testing();
