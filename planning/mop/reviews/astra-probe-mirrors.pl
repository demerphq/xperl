use xperl;
use B ();
use attributes ();
use Sub::Util ();
use mro ();
use builtin qw(refaddr);

sub held ($x) { $x }
my $hold = \&held;
say 'held before ', defined(&$hold) ? 1 : 0;
undef &held;
say 'held after ', defined(&$hold) ? 1 : 0,
    ' same CV ', refaddr($hold) == refaddr(\&held) ? 1 : 0;

package Source {
    sub f { 'source' }
    sub FETCH_CODE_ATTRIBUTES { ++$Source::calls; return 'custom' }
}
package Parent { sub f { 'parent' } }
package Kid {
    our @ISA = ('Parent');
    no warnings 'once';
    *f = \&Source::f;
    our $cached = 42;
}
say 'resolution ', Kid->f, ' name ', Sub::Util::subname(Kid->can('f'));
my @attr = attributes::get(\&Source::f);
say "attributes @attr callbacks $Source::calls";
say 'cache before ', B::svref_2object(\*Kid::cached)->CVGEN;
my $miss = Kid->can('cached');
say 'cache after ', B::svref_2object(\*Kid::cached)->CVGEN,
    " value $Kid::cached";

package Child { our @ISA = ('Ghost::Parent') }
say 'ghost ', exists $::{'Ghost::'} ? 1 : 0,
    ' descendants ', join ',', @{mro::get_isarev('Ghost::Parent')};
package Base { sub greet { 1 } }
package Caller { our @ISA = ('Base'); our $greet = 12 }
Caller->can('greet');
say 'cached owner ', Sub::Util::subname(Caller->can('greet')),
    ' CVGEN ', B::svref_2object(\*Caller::greet)->CVGEN;

sub where {
    # separate declaration and first statement
    return 17;
}
say 'where first COP ', B::svref_2object(\&where)->START->line;
sub named (:$key) { return $key // 'undef' }
for my $a ([], ['key', 1], ['key', 1, 'key', 2], ['key']) {
    try { say "named [@$a] ", named(@$a) }
    catch ($v,$e) { say "named [@$a] ", $e->diagnostics->[0]->code }
}
role R { method required; method supplied { 1 } }
class C :does(R) {
    field $x :param :reader;
    method required { 2 }
    async method later ($x) { $x }
}
say 'role source ', Sub::Util::subname(C->can('supplied')),
    ' required visible ', R->can('required') ? 1 : 0,
    ' constructor alias ', refaddr(C->can('new')) == refaddr(C->can('CONSTRUCT')) ? 1 : 0;
my $factory = B::svref_2object(C->can('later'));
say 'async factory ', $factory->XSUB ? 1 : 0, ' body ', ref $factory->ASYNC_BODY;
multi sub choose (1) { 1 }
multi sub choose ($other) { 2 }
say 'multi ', choose(3), ' line ', B::svref_2object(\&choose)->START->line;
