#!./perl

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}

use strict;
use warnings;

my @shapes = (
    ['Point { x => $x }', 'bless({x => 42}, q(Point))'],
    ['Geometry::Point { x => $x }', 'bless({x => 42}, q(Geometry::Point))'],
    ['Point [$x]', 'bless([42], q(Point))'],
    ['Geometry::Point [$x]', 'bless([42], q(Geometry::Point))'],
    ['Point \\$x', 'do { my $n = 42; bless \\$n, q(Point) }'],
    ['Geometry::Point \\$x', 'do { my $n = 42; bless \\$n, q(Geometry::Point) }'],
    ['Point { x => Geometry::Point [$x] }',
     'bless({x => bless([42], q(Geometry::Point))}, q(Point))'],
    ['Point [Geometry::Point {x => $x}]',
     'bless([bless({x => 42}, q(Geometry::Point))], q(Point))'],
    ["Geometry::Point # a shape may start on the next line\n [\$x]",
     'bless([42], q(Geometry::Point))'],
);

my $prelude = <<'SOURCE';
use strict;
use warnings;
use feature qw(dispatch_on multisub);
no warnings 'experimental::multisub';
no feature 'indirect';
sub Point { die 'a class shape must not call this subroutine' }
SOURCE

for my $case (@shapes) {
    my ($pattern, $argument) = @$case;

    # A test name must stay on one line, or its tail is printed as stray
    # output between the harness results.
    (my $label = $pattern) =~ s/\n/\\n/g;
    fresh_perl_is($prelude . <<"SOURCE", '42', {}, "multi sub argument: $label");
multi sub example($pattern) { print \$x }
example($argument);
SOURCE
    fresh_perl_is($prelude . <<"SOURCE", '42', {}, "nested on pattern: $label");
my \$value = $argument;
dispatch ([\$value]) { on ([$pattern]) { print \$x } }
SOURCE
}

fresh_perl_is($prelude . <<'SOURCE', '42', {}, 'a lexical sub does not hide a class shape');
my sub Shape { die 'not a class shape' }
multi sub example(Shape [$x]) { print $x }
example(bless [42], 'Shape');
SOURCE

fresh_perl_is($prelude . <<'SOURCE', '42', {}, 'fat commas and function calls retain their syntax');
sub Constant() { 42 }
multi sub example({ Point => $x }, Constant()) { print $x }
example({Point => 42}, 42);
SOURCE

fresh_perl_is(<<'SOURCE', '41,42', {}, 'qualified sub names preserve adjacent attribute syntax');
sub value:lvalue { $main::first }
sub Scope::value:lvalue { $main::second }
value() = 41;
'Scope'->can('value')->() = 42;
print "$main::first,$main::second";
SOURCE

fresh_perl_is($prelude . <<'SOURCE', '42,missing', {}, 'capture assignments are patterns rather than defaults');
multi sub example($x = 42,) { $x }
print example(42);
eval { example() };
print ',missing' if $@;
SOURCE

for my $declaration (
    'multisub example($x) { 1 }',
    'multi sub example($x) if ($x) { 1 }',
    'multi subclass example($x) { 1 }',
    'multi methods example($x) { 1 }',
    'multi sub example($x) if $x { 1 }',
    'multi sub example($x) unless ($x) { 1 }',
    'multi sub example($x, $x) { 1 }',
    'multi sub example(^$unknown) { 1 }',
    'multi sub example(Point [) { 1 }',
    'multi sub example(Point { x => $x) { 1 }',
    'multi sub example($x) :method { 1 }',
    'my multi sub example($x) { 1 }',
) {
    fresh_perl_is($prelude . "local \$SIG{__WARN__} = sub {}; eval q!$declaration!; print \$@ ? q(rejected) : q(accepted);",
        'rejected', {}, "reject malformed declaration: $declaration");
}

fresh_perl_is(<<'SOURCE', 'rejected', {}, 'multi sub syntax requires its feature');
use strict;
no feature 'multisub';
eval q{multi sub example($x) { $x }};
print $@ ? 'rejected' : 'accepted';
SOURCE

fresh_perl_is(<<'SOURCE', 'experimental', {}, 'enabling multi sub retains its experimental warning');
BEGIN {
    $SIG{__WARN__} = sub { print 'experimental' if $_[0] =~ /multi is experimental/ };
}
use feature 'multisub';
multi sub example() { 42 }
SOURCE

fresh_perl_is($prelude . <<'SOURCE', '42,43', {}, 'empty guards and trailing commas share on syntax');
multi # a declaration modifier may be separated from its kind
sub empty(if 1) { 42 }
multi sub trailing($value, if $value > 0) { $value }
print join(',', empty(), trailing(43));
SOURCE

fresh_perl_is($prelude . <<'SOURCE', 'missing', {}, 'dispatch requires a callable predicate');
eval { dispatch (42) { on (Int()) { print 'matched' } } };
my $error = ${^ERROR_OBJ};
print 'missing' if $error && $error->has_diagnostic('ERROR_DISPATCH_CALL_TARGET_MISSING');
SOURCE

fresh_perl_is($prelude . <<'SOURCE', 'matched', {}, 'dispatch calls an imported predicate');
use dispatch::Predicates qw(Int);
dispatch (42) { on (Int()) { print 'matched' } }
SOURCE

# A clause after an unguarded clause which matches any subject can never run.
{
    my $clause_warnings = sub {
        my ($clauses) = @_;
        my $source = "use feature 'dispatch_on';\n"
            . "my \$code = sub { dispatch (\$_[0]) {\n"
            . join('', map { "    on $_ { 1 }\n" } @$clauses)
            . "} };\n";
        my @warnings;
        local $SIG{__WARN__} = sub { push @warnings, $_[0] };
        eval "$source; 1" or die $@;
        return @warnings;
    };

    my @got = $clause_warnings->(['(1)', '(_)']);
    is(scalar @got, 0, 'a final wildcard does not warn');
    @got = $clause_warnings->(['($x if $x > 1)', '(1)']);
    is(scalar @got, 0, 'a guarded capture does not warn');
    @got = $clause_warnings->(['([$x])', '([1])']);
    is(scalar @got, 0, 'a nested shape does not warn');

    local $::TODO = 'unreachable dispatch clauses do not warn yet';
    @got = $clause_warnings->(['(_)', '(1)']);
    is(scalar @got, 1, 'a clause after a wildcard warns');
    like($got[0] // '',
        qr/^dispatch clause is unreachable after the catch-all clause at line 3 at \(eval \d+\) line 4\.$/,
        '... naming both clauses');
    @got = $clause_warnings->(['($x)', '([$y])', '(2)']);
    is(scalar @got, 2, 'each clause after a capture warns');
}

done_testing();
