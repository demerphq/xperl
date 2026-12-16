#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use xperl;
use builtin 'meta_package';
use mro ();
use B ();
no warnings 'experimental::builtin';

package EvidenceCounter {
    sub new { bless { n => 0 }, shift }
    sub inc { $_[0]{n}++ }
    sub can { die 'unexpected can override' }
}
package EvidenceUtility {
    use Exporter 'import';
    our @EXPORT = qw(new);
    sub new { 'new utility value' }
}
package EvidenceExporter {
    use parent 'Exporter';
}

class EvidenceNative {
    BEGIN {
        my $open = meta_package('EvidenceNative');
        ::is($open->kind, 'class', 'class kind before sealing');
        ::ok(!$open->is_sealed, 'open class has not been sealed');
    }
}
role EvidenceRole { method DESTROY {} }
package EvidencePlain {}

my $plain = meta_package('EvidencePlain');
my $object = bless {}, 'EvidencePlain';
is($plain->kind, 'package', 'plain package kind');
ok(!$plain->is_sealed, 'plain package is not sealed');
is(scalar($plain->class_evidence), 0, 'blessing alone leaves no evidence');
ok(!$plain->looks_like_class, 'a package with no evidence does not qualify');
is(scalar($plain->superclasses), 0, 'no declared superclasses');
is(scalar($plain->subclasses), 0, 'no direct children');
is(scalar($plain->all_subclasses), 0, 'no descendants');
is(scalar($plain->mro), 1, 'MRO contains the package itself');

my $counter = meta_package('EvidenceCounter');
is(join(' ', $counter->class_evidence), 'constructor', 'Counter qualifies before its first instance');
ok($counter->looks_like_class, 'constructor alone satisfies the heuristic');
my $utility = meta_package('EvidenceUtility');
is(join(' ', $utility->class_evidence), 'constructor', 'an unrelated utility new is constructor evidence');
ok($utility->looks_like_class, 'a utility exporting new can be a false positive');

my $native = meta_package('EvidenceNative');
ok($native->is_sealed, 'native class seals when its definition closes');
is(join(' ', $native->class_evidence), 'declared constructor', 'native declaration and constructor evidence');
ok($native->looks_like_class, 'native class qualifies');
my $role = meta_package('EvidenceRole');
is($role->kind, 'role', 'role kind');
is(join(' ', $role->class_evidence), 'destructor', 'role can have a destructor');
ok(!$role->looks_like_class, 'roles never qualify');

my $exporter = meta_package('Exporter');
ok(grep($_ eq 'subclassed', $exporter->class_evidence), 'Exporter records loaded descendants');
ok(meta_package('EvidenceExporter')->looks_like_class, 'inheritance for imports qualifies');
my $diagnostic = meta_package('XPerl::Diagnostic::Error');
is($diagnostic->kind, 'package', 'plain diagnostic package kind');
ok($diagnostic->looks_like_class, 'diagnostic has inheritance evidence');

package EvidenceBase {
    use overload q("") => sub { 'plain' };
    use constant new => 17;
    sub DESTROY {}
}
package EvidenceOther { sub unrelated { 1 } }
package EvidenceZ { our @ISA = ('EvidenceBase', 'EvidenceOther'); our $new = 41 }
package EvidenceA { our @ISA = ('EvidenceBase') }
package EvidenceLeaf { our @ISA = ('EvidenceZ') }
my $base = meta_package('EvidenceBase');
my $z = meta_package('EvidenceZ');

is(join(' ', $base->class_evidence), 'subclassed constructor overload destructor', 'fixed evidence tag order');
is(join(' ', $z->class_evidence), 'isa subclassed constructor overload destructor', 'inherits method evidence');
is(ref \$EvidenceBase::{new}, 'REF', 'evidence leaves compact constructor untouched');
is(join(' ', $z->superclasses), 'EvidenceBase EvidenceOther', 'parent declaration order');
is(scalar($z->superclasses), 2, 'scalar parent count');
is(join(' ', $base->subclasses), 'EvidenceA EvidenceZ', 'direct subclasses sorted');
is(join(' ', $base->all_subclasses), 'EvidenceA EvidenceLeaf EvidenceZ', 'descendants sorted');
is(scalar($base->subclasses), 2, 'scalar direct count');
is(scalar($base->all_subclasses), 3, 'scalar descendant count');
is(scalar($z->class_evidence), 5, 'scalar evidence count');
{
    local @EvidenceZ::ISA = ('EvidenceOther');
    is(join(' ', $base->all_subclasses), 'EvidenceA', 'reverse index observes localized inheritance');
}
is(join(' ', $base->all_subclasses), 'EvidenceA EvidenceLeaf EvidenceZ', 'reverse index observes restoration');

package EvidenceAliasBase { sub marker { 1 } }
{
    no warnings 'once';
    *EvidenceAliasParent:: = *EvidenceAliasBase::;
}
@EvidenceAliasChild::ISA = ('EvidenceAliasParent');
is(join(' ', meta_package('EvidenceAliasBase')->subclasses), 'EvidenceAliasChild',
   'direct inheritance through an alias resolves to its stash');

package EvidenceCacheBase { sub new { 6 } }
package EvidenceCacheChild { our @ISA = ('EvidenceCacheBase'); our $new = 44 }
my $cache_mirror = meta_package('EvidenceCacheChild');
my $glob = B::svref_2object(\*EvidenceCacheChild::new);
EvidenceCacheChild->can('new');
my $generation = $glob->CVGEN;
ok($generation && grep($_ eq 'constructor', $cache_mirror->class_evidence), 'finds inherited constructor with warm cache');
is($glob->CVGEN, $generation, 'evidence leaves warm cache intact');
@EvidenceCacheChild::ISA = ('EvidenceOther');
$generation = $glob->CVGEN;
is(join(' ', $cache_mirror->class_evidence), 'isa', 'stale cached constructor is ignored after parent change');
is($glob->CVGEN, $generation, 'evidence leaves stale cache intact');
is($EvidenceCacheChild::new, 44, 'scalar sharing cached glob survives');

package EvidenceDiamondBase { }
package EvidenceDiamondLeft { our @ISA = ('EvidenceDiamondBase') }
package EvidenceDiamondRight { our @ISA = ('EvidenceDiamondBase') }
package EvidenceDiamond { our @ISA = ('EvidenceDiamondLeft', 'EvidenceDiamondRight') }
my $diamond = meta_package('EvidenceDiamond');
for my $algorithm ('dfs', 'c3') {
    my $different = $algorithm eq 'dfs' ? 'c3' : 'dfs';
    mro::set_mro('EvidenceDiamondLeft', $different);
    mro::set_mro('EvidenceDiamondRight', $different);
    mro::set_mro('EvidenceDiamond', $algorithm);
    my @expected = @{mro::get_linear_isa('EvidenceDiamond')};
    is(join(' ', $diamond->mro), join(' ', @expected), "$algorithm diamond order");
    is(scalar($diamond->mro), scalar(@expected), "$algorithm scalar count");
}

{
    no strict 'refs';
    for my $i (0 .. 44) {
        @{"EvidenceDepth${i}::ISA"} = $i ? ('EvidenceDepth' . ($i - 1)) : ();
        mro::set_mro("EvidenceDepth$i", $i % 2 ? 'dfs' : 'c3');
    }
}
my $deep = meta_package('EvidenceDepth44');
is(scalar($deep->mro), 45, 'deep mixed inheritance keeps every ancestor');
is(join(' ', $deep->mro), join(' ', @{mro::get_linear_isa('EvidenceDepth44')}),
   'deep mixed inheritance matches runtime');

package EvidenceTie {
    sub TIEARRAY { bless {}, shift }
    sub FETCHSIZE { die 'unexpected tied ISA FETCHSIZE' }
    sub FETCH { die 'unexpected tied ISA FETCH' }
}
package EvidenceTied { our @ISA = ('EvidenceBase') }
tie @EvidenceTied::ISA, 'EvidenceTie';
my $tied = meta_package('EvidenceTied');
is(join(' ', $tied->superclasses), 'EvidenceBase', 'tied ISA exposes raw parent names');
is(join(' ', $tied->mro), 'EvidenceTied EvidenceBase', 'MRO avoids tied ISA callbacks');
untie @EvidenceTied::ISA;

package EvidenceName {
    our $calls;
    use overload q("") => sub { ++$calls; 'EvidenceBase' };
}
my $name = bless {}, 'EvidenceName';
@EvidenceMagic::ISA = ($name);
$EvidenceName::calls = 0;
my $magic = meta_package('EvidenceMagic');
is($magic->kind, 'package', 'local kind remains available for overloaded parents');
for my $method (qw(superclasses mro class_evidence)) {
    eval { $magic->$method; 1 };
    my $error = ${^ERROR_OBJ};
    ok($error && $error->has_diagnostic('ERROR_VALUE_META_ISA_OVERLOADED_NAME',
                                       name => 'EvidenceMagic'),
       "$method reports an opaque parent name");
}
is($EvidenceName::calls, 0, 'inspection never invokes parent stringification');
@EvidenceMagic::ISA = ();

package EvidencePath { sub source { 1 } }
package EvidenceColdC3 { our @ISA = ('EvidencePath::Phantom') }
$EvidencePath::{'Phantom::'} = *EvidencePath::source;
mro::set_mro('EvidenceColdC3', 'c3');
my $cold = meta_package('EvidenceColdC3');
is(meta_package('EvidencePath::Phantom'), undef, 'cold ancestor starts without a stash');
{
    use warnings FATAL => 'syntax';
    my @before = sort keys %EvidencePath::;
    scalar each %EvidencePath::;
    is(join(' ', $cold->mro), 'EvidenceColdC3 EvidencePath::Phantom', 'cold C3 retains missing ancestor name');
    is(join(' ', $cold->class_evidence), 'isa', 'evidence skips missing ancestor without a warning');
    is(meta_package('EvidencePath::Phantom'), undef, 'passive C3 does not materialize ancestor namespace');
    my @remaining;
    while (my ($key) = each %EvidencePath::) { push @remaining, $key }
    is(scalar(@remaining), scalar(@before) - 1, 'MRO leaves active ancestor iterator intact');
    is(join(' ', sort keys %EvidencePath::), join(' ', @before), 'MRO leaves ancestor keys intact');
}
mro::get_linear_isa('EvidenceColdC3');
ok(defined meta_package('EvidencePath::Phantom'), 'ordinary runtime still materializes ancestor namespace');

package EvidenceOrder1 {}
package EvidenceOrder2 {}
package EvidenceAB { our @ISA = ('EvidenceOrder1', 'EvidenceOrder2') }
package EvidenceBA { our @ISA = ('EvidenceOrder2', 'EvidenceOrder1') }
package EvidenceBad { our @ISA = ('EvidenceAB', 'EvidenceBA') }
mro::set_mro('EvidenceBad', 'c3');
eval { meta_package('EvidenceBad')->mro; 1 };
my $conflict = ${^ERROR_OBJ};
ok($conflict && $conflict->has_diagnostic('ERROR_OBJECT_COMPOSITION_INHERITANCE_C3_HIERARCHY_INCONSISTENT'),
   'invalid C3 hierarchy reports its structured diagnostic');

package EvidenceRetained { our @ISA = ('EvidenceBase'); sub tag { 'old' } }
package EvidenceNew { sub tag { 'new' } }
my $old = meta_package('EvidenceRetained');
{
    no warnings 'once';
    *EvidenceSurvivor:: = *EvidenceRetained::;
}
delete $::{'EvidenceRetained::'};
{
    no strict 'refs';
    *{'EvidenceRetained::'} = *EvidenceNew::;
}
is(join(' ', $old->superclasses), 'EvidenceBase', 'retained local parents remain readable');
is($old->sub('tag')->code->(), 'old', 'retained local code remains readable');
for my $method (qw(mro subclasses all_subclasses class_evidence looks_like_class)) {
    eval { $old->$method; 1 };
    my $error = ${^ERROR_OBJ};
    ok($error && $error->has_diagnostic('ERROR_VALUE_META_PACKAGE_STALE',
                                       name => 'EvidenceRetained'),
       "$method rejects stale canonical binding even when an alias survives");
}
is(join(' ', meta_package('EvidenceRetained')->mro), 'EvidenceNew', 'replacement sees its own inheritance');

SKIP: {
    skip('XS::APItest required', 5) unless eval { require XS::APItest; 1 };
    package EvidencePlugin { our @ISA = ('EvidenceBase'); sub local_sub { 24 } }
    mro::set_mro('EvidencePlugin', 'justisa');
    my $plugin = meta_package('EvidencePlugin');
    is($plugin->sub('local_sub')->code->(), 24, 'local sub lookup does not need the MRO plugin');
    is(join(' ', $plugin->superclasses), 'EvidenceBase', 'direct parents do not need the MRO plugin');
    for my $method (qw(mro class_evidence)) {
        eval { $plugin->$method; 1 };
        my $error = ${^ERROR_OBJ};
        ok($error && $error->has_diagnostic('ERROR_VALUE_META_MRO_UNSUPPORTED', name => 'justisa'),
           "$method rejects an opaque MRO callback");
    }
    is(join(' ', @{mro::get_linear_isa('EvidencePlugin')}), 'EvidencePlugin EvidenceBase',
       'ordinary runtime still calls the plugin');
}

done_testing();
