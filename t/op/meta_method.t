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
use Config;
no warnings 'experimental::builtin';

package MethodSource { sub f { 'source' } }
package MethodBase {
    sub f { 'base' }
    sub inherited { 'base inherited' }
}
package MethodOther { sub inherited { 'other inherited' } }
package MethodKid {
    no warnings 'once';
    our @ISA = ('MethodBase');
    our $inherited = 44;
    our $autocalled;
    *f = \&MethodSource::f;
    sub own { 'local' }
    sub can { die 'unexpected can override' }
    sub AUTOLOAD { ++$autocalled; return 'from AUTOLOAD' }
    use overload q("") => sub { 'instance' };
}
my $kid = meta_package('MethodKid');

ok(!defined $kid->method('f'), 'plain local method heuristic excludes an import');
ok(defined $kid->sub('f'), 'sub lookup includes an import');
ok(!defined $kid->method('inherited'), 'local lookup excludes inherited methods');
my $local = $kid->method('own');
is($local->name, 'own', 'method name is the binding key');
is($local->owner, 'MethodKid', 'local binding owner');
is($local->origin, 'MethodKid', 'local declaration origin');
ok($local->is_current, 'local binding is current');
ok($local != $kid && $local != $local->sub, 'different mirror kinds compare unequal');
is("$local", 'XPerl::Meta::Method(MethodKid::own)', 'text describes the binding');
my @local = $kid->methods;
is(join(' ', map { $_->name } @local), join(' ', sort qw(AUTOLOAD can own)),
   'local methods are sorted and exclude overload handlers');
is(scalar($kid->methods), 3, 'scalar methods counts local bindings');

my $winner = $kid->find_method('f');
is($winner->owner, 'MethodKid', 'effective import hides an inherited name');
is($winner->origin, 'MethodSource', 'effective import preserves declaration origin');
is($winner->name, 'f', 'effective import keeps its local key');
is($winner->sub->code->(), MethodKid->f, 'matches ordinary dispatch');
ok($winner == $kid->find_method('f'), 'same owner, key and CV compare equal');

{
    local *MethodKid::f = \&MethodBase::f;
    my $changed = $kid->find_method('f');
    ok(!$winner->is_current && $winner != $changed, 'rebinding stales the retained method');
    is($winner->sub->code->(), 'source', 'old binding retains its CV');
    is($changed->sub->code->(), 'base', 'fresh binding sees the replacement CV');
}
ok($winner->is_current, 'restoring the same binding restores currentness');

my $warm = UNIVERSAL::can('MethodKid', 'inherited');
my $glob = B::svref_2object(\*MethodKid::inherited);
my $gen = $glob->CVGEN;
my $inherited = $kid->find_method('inherited');
ok($gen != 0, 'ordinary dispatch warmed the cache');
is($inherited->owner, 'MethodBase', 'warm cache never becomes the owner');
is($inherited->sub->code, $warm, 'static inherited winner matches dispatch');
is($glob->CVGEN, $gen, 'passive lookup leaves the warm cache intact');

@MethodKid::ISA = ('MethodOther');
$gen = $glob->CVGEN;
my $fresh = $kid->find_method('inherited');
is($fresh->owner, 'MethodOther', 'fresh lookup follows a changed MRO');
ok($inherited->is_current, 'old winner remains current at its own owner');
is($inherited->sub->code->(), 'base inherited', 'old winner still describes the first owner');
is($glob->CVGEN, $gen, 'passive lookup leaves the stale cache intact');
is($MethodKid::inherited, 44, 'shared scalar slot stays intact');

ok(!defined($kid->find_method('dynamic_only')), 'AUTOLOAD supplies no synthetic static method');
ok(defined($kid->find_method('AUTOLOAD')), 'installed AUTOLOAD remains a binding');
is($MethodKid::autocalled, undef, 'static lookup never calls AUTOLOAD');

my $core = meta_package('CORE');
ok(!defined $core->find_method('sqrt'), 'synthetic CORE sub has no static binding yet');
ok(!exists $CORE::{sqrt}, 'static lookup does not install a CORE glob');
ok(CORE->can('sqrt'), 'ordinary runtime can synthesize the CORE sub');
ok(defined $core->find_method('sqrt'), 'an installed CORE binding can be found');

{
    no warnings 'once';
    local *UNIVERSAL::mop_test_universal = sub { 'universal' };
    my $universal = $kid->find_method('mop_test_universal');
    is($universal->owner, 'UNIVERSAL', 'UNIVERSAL is the final lookup root');
    is($universal->sub->code->(), 'universal', 'retained universal code');
    my @effective = $kid->all_methods;
    my @names = map { $_->name } @effective;
    my %by_name = map { $_->name => $_ } @effective;
    is(join(' ', @names), join(' ', sort @names), 'effective names are sorted');
    is(scalar($kid->all_methods), scalar(@names), 'scalar effective count');
    is(scalar(keys %by_name), scalar(@names), 'effective list has one winner per key');
    ok($by_name{'f'} == $kid->find_method('f'), 'effective list and lookup agree on import winner');
    ok($by_name{'inherited'} == $fresh, 'effective list includes inherited winner');
    ok($by_name{'mop_test_universal'} == $universal, 'effective list includes UNIVERSAL winner');
    ok(!$by_name{'(""'} && !$by_name{'(('}, 'effective list hides overload bookkeeping');
}

package MethodCompact {
    use constant label => 17;
    sub pending;
}
my $compact = meta_package('MethodCompact');
my $label = $compact->method('label');
my $pending = $compact->method('pending');
ok($label && $pending, 'plain local methods include compact declarations');
ok($label->is_current && $pending->is_current, 'compact bindings start current');
is(join(' ', map { $_->name } $compact->methods), 'label pending', 'compact method enumeration');
is(ref \$MethodCompact::{label}, 'REF', 'lookup and enumeration do not upgrade compact constants');
is(ref \$MethodCompact::{pending}, 'SCALAR', 'lookup and enumeration do not upgrade forward declarations');
my $materialized = $compact->symbol('&label');
ok($label->is_current && $label == $compact->method('label'),
   'verified external compact constant upgrade preserves method identity');
is($label->sub->code, $materialized, 'constant keeps its verified code');
my $stub = $pending->sub->code;
ok($pending->is_current && $pending == $compact->method('pending'),
   'method stays current when its Sub materializes a compact stub');
is(ref($stub), 'CODE', 'materialized stub is callable as a code reference');
ok(!$pending->is_required, 'plain forward declaration is no role requirement');

role MethodRole {
    field $label :reader;
    method needed;
    method supplied { 'role body' }
}
class MethodNative :does(MethodRole) {
    field $x :param :reader :writer;
    method needed { 'satisfied' }
    sub utility { 'ordinary sub' }
}
class MethodSameKey {
    no warnings 'redefine';
    field $v :reader(slot) :writer(slot) = 4;
}

my $role = meta_package('MethodRole');
my $required = $role->method('needed');
ok($required->is_required && !$required->sub->has_body, 'role requirement is a bodyless method binding');
my $native = meta_package('MethodNative');
ok(!$native->method('needed')->is_required, 'method implementation satisfies the requirement');
is(join(' ', map { $_->name } $native->methods),
   join(' ', sort qw(CONSTRUCT does label needed new set_x supplied x)),
   'native view includes declarations, composed methods and generated methods');
ok(!defined $native->method('utility'), 'native local view excludes a package sub');
ok(defined $native->find_method('utility'), 'effective lookup can still dispatch a package sub');

my $construction = $native->method('CONSTRUCT');
my $new = $native->method('new');
ok($new->is_generated && $construction->is_generated, 'native constructors are generated');
ok($new != $construction && $new->sub == $construction->sub,
   'constructor aliases are distinct bindings of the same Sub');
ok($native->method('does')->is_generated, 'native package role query is generated');
my $supplied = $native->method('supplied');
is($supplied->origin, 'MethodRole', 'composed method reports role origin');
is($supplied->owner, 'MethodNative', 'composed method owner is the consumer');
ok(!$supplied->is_generated, 'declared composed method keeps declaration provenance');
my $label_reader = $native->method('label');
is($label_reader->origin, 'MethodRole', 'composed accessor reports field provider');
ok($label_reader->is_generated, 'composed accessor is generated');
is($label_reader->accessor_kind, 'reader', 'reader accessor kind');
is($native->method('set_x')->accessor_kind, 'writer', 'writer accessor kind');
is($supplied->accessor_kind, undef, 'ordinary method has no accessor kind');
is(meta_package('MethodSameKey')->method('slot')->accessor_kind, 'writer',
   'the installed writer replaces a same-key reader');

package MethodPath { sub source { 1 } }
package MethodCold { our @ISA = ('MethodPath::Phantom', 'MethodBase'); }
$MethodPath::{'Phantom::'} = *MethodPath::source;
mro::set_mro('MethodCold', 'c3');
my $cold = meta_package('MethodCold');
{
    use warnings FATAL => 'syntax';
    my @before = sort keys %MethodPath::;
    scalar each %MethodPath::;
    is($cold->find_method('f')->owner, 'MethodBase', 'cold C3 skips missing namespace without warning');
    ok(grep($_->name eq 'f', $cold->all_methods), 'effective list also skips missing ancestor');
    my @remaining;
    while (my ($key) = each %MethodPath::) { push @remaining, $key }
    is(scalar(@remaining), scalar(@before) - 1, 'effective lookup preserves active ancestor iterator');
    is(join(' ', sort keys %MethodPath::), join(' ', @before), 'effective lookup preserves ancestor keys');
    is(meta_package('MethodPath::Phantom'), undef, 'effective lookup leaves absent namespace intact');
}

package MethodDetached { sub kept { 23 } }
my $detached = meta_package('MethodDetached');
my $kept = $detached->method('kept');
{
    no warnings 'once';
    *MethodAlias:: = *MethodDetached::;
}
delete $::{'MethodDetached::'};
ok(!$kept->is_current, 'owner canonical deletion stales a method even with an alias');
is($kept->sub->code->(), 23, 'stale owner binding keeps code');
ok($detached->method('kept') == $kept, 'detached package still has its local binding');
for my $request (sub { $detached->all_methods }, sub { $detached->find_method('kept') }) {
    eval { $request->(); 1 };
    my $error = ${^ERROR_OBJ};
    ok($error && $error->has_diagnostic('ERROR_VALUE_META_PACKAGE_STALE'),
       'effective query rejects a stale owner');
}

for my $request (sub { $kid->method(undef) }, sub { $kid->find_method('') }) {
    eval { $request->(); 1 };
    my $error = ${^ERROR_OBJ};
    ok($error && $error->has_diagnostic('ERROR_VALUE_META_METHOD_NAME_INVALID'),
       'malformed method name throws structured diagnostic');
}
eval { 'XPerl::Meta::Method'->name; 1 };
my $invalid = ${^ERROR_OBJ};
ok($invalid && $invalid->has_diagnostic('ERROR_TYPE_META_METHOD_MIRROR_REQUIRED'),
   'method property requires a method mirror');

SKIP: {
    skip('threads required', 3) unless $Config{useithreads};
    require threads;
    my $copy = threads->create(sub {
        return [$fresh == meta_package('MethodKid')->find_method('inherited'),
                $kept->sub->code->(),
                !$kept->is_current];
    })->join;
    is(join(' ', @$copy), '1 23 1', 'clone preserves method binding and stale owner');
    ok($fresh->is_current, 'original remains current');
    is($fresh->sub->code->(), 'other inherited', 'original method keeps its Sub');
}

SKIP: {
    skip('XS::APItest required', 4) unless eval { require XS::APItest; 1 };
    package MethodPlugin { our @ISA = ('MethodOther'); sub local_hit { 24 } }
    mro::set_mro('MethodPlugin', 'justisa');
    my $plugin = meta_package('MethodPlugin');
    is($plugin->method('local_hit')->sub->code->(), 24, 'local lookup needs no MRO plugin');
    is($plugin->find_method('local_hit')->sub->code->(), 24, 'local winner needs no MRO fallback');
    for my $request (sub { $plugin->all_methods }, sub { $plugin->find_method('inherited') }) {
        eval { $request->(); 1 };
        my $error = ${^ERROR_OBJ};
        ok($error && $error->has_diagnostic('ERROR_VALUE_META_MRO_UNSUPPORTED', name => 'justisa'),
           'inherited lookup refuses to run opaque MRO');
    }
}

done_testing();
