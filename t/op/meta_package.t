#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');

    local @INC = (sub { die 'unexpected module load' });
    no warnings 'experimental::builtin';
    my $registered = 'XPerl::Meta::Package'->can('name');
    my $mirror = builtin::meta_package('main');
    ::ok(!$registered, 'mirror class registers on first successful call');
    ::is($mirror->name, 'main', 'fully qualified builtin needs no module load');
}

use strict;
use warnings;
use Config;
use utf8;
no warnings 'experimental::builtin';

package MOPExample::Base {
    use overload q("") => 'description', fallback => 1;
    sub description { 'description' }
    sub inherited { 'base' }
}
package MOPExample {
    our @ISA = ('MOPExample::Base');
    our $inherited = 42;
    our $version = 1;
    our @array = (1, 2);
    our %hash = (x => 3);
    sub method { 'method' }
    our $__ANON__ = 17;
    sub factory { return sub { 12 } }
    sub forward;
    use constant PI => 3.14;
    use overload '+' => sub { 8 }, bool => sub { 1 }, '*' => sub { 3 }, fallback => 1;
}
package MOPExample::Child { our $x = 0 }
package MOPExample::Child::Grandchild { our $y = 0 }
package MOPEmpty {}
package MOPUnicode::Å { our $å = 3 }
package MOPExample::Text {
    our $out;
    open our $handle, '<', \'' or die $!;
    *out = $handle;
    $out = 5;
    format report =
line
.
}

package MOPImported {
    use builtin 'meta_package';
    ::ok(meta_package('main')->is_current, 'builtin can be imported lexically');
}
sub meta_package { 'local sub' }
is(meta_package(), 'local sub', 'import does not change a package sub');

my $mirror = builtin::meta_package('MOPExample');
is($mirror->name, 'MOPExample', 'name');
ok($mirror->is_current, 'canonical binding is current');
ok($mirror == builtin::meta_package('MOPExample'), 'same stash identity');
ok($mirror eq 'XPerl::Meta::Package(MOPExample)', 'textual equality');
ok($mirror != builtin::meta_package('main'), 'different stash identity');
ok($mirror != 3, 'a number does not identify a package mirror');

is(builtin::meta_package('MOPMissing::DoesNotExist'), undef, 'absent package');
ok(!exists $::{'MOPMissing::'}, 'absent prefix is not created');
is(builtin::meta_package({}), undef, 'ordinary hash has no stash provenance');
ok($mirror == builtin::meta_package(\%MOPExample::), 'named stash reference');
ok($mirror == builtin::meta_package(bless({}, 'MOPExample')), 'blessed argument');
my $wide = builtin::meta_package("MOPUnicode::Å");
is($wide->name, "MOPUnicode::Å", "Unicode package name");
is($wide->symbol(q{$å}), \$MOPUnicode::Å::å, "Unicode symbol name");

{
    no strict 'refs';
    *{'MOPExample::Phantom::'} = *MOPExample::method;
    *{'MOPExample::AliasChild::'} = *MOPExample::Child::;
    *{'MOPExample::Cycle::'} = *MOPExample::;
}
is(builtin::meta_package('MOPExample::Phantom'), undef,
   'namespace lookup leaves a code-only namespace glob alone');
ok($mirror == builtin::meta_package('MOPExample::Cycle::Cycle'),
   'cyclic aliases resolve in a finite path');
is(join(' ', $mirror->packages),
   'MOPExample::AliasChild MOPExample::Base MOPExample::Child MOPExample::Cycle MOPExample::Text',
   'sorted immediate namespace bindings include aliases');
is(scalar($mirror->packages), 5, 'scalar packages counts immediate child bindings');

my @full = sort keys %MOPExample::;
scalar each %MOPExample::;
my $constant_type = ref \$MOPExample::{PI};
my @names = $mirror->symbols;
is(join(' ', @names), join(' ', sort @names), 'symbols are sorted by name');
is(scalar($mirror->symbols), scalar(@names), 'scalar symbols counts slots');
my @code_symbols = $mirror->symbols('&');
is(scalar($mirror->symbols('&')), scalar(@code_symbols), 'scalar symbols respects filter');
is(ref \$MOPExample::{PI}, $constant_type, "enumeration preserves compact constant slot");
my $remaining = 0;
$remaining++ while each %MOPExample::;
is($remaining, @full - 1, 'symbol enumeration preserves an active iterator');

my %names = map { $_ => 1 } @names;
for my $name (qw($version @array %hash &method &forward &PI)) {
    ok($names{$name}, "lists $name");
}
ok(!$names{'%Child::'}, 'namespace hash excluded from symbols');
ok(!$names{'&(+'} && !$names{'$()'}, 'overload handler and fallback bookkeeping excluded');
ok(!grep(!/^&/, $mirror->symbols('&')), 'code filter');
is($mirror->symbol('$version'), \$MOPExample::version, 'reference to existing scalar');
{
    local *MOPExample::version;
    $MOPExample::version = 71;
    is(${$mirror->symbol('$version')}, 71, 'mirror reads a localized slot');
}
ok(!$names{'&__ANON__'} && $names{'$__ANON__'},
   'anonymous bookkeeping is hidden and the shared scalar is listed');
is($mirror->symbol('@array'), \@MOPExample::array, 'reference to existing array');
is($mirror->symbol('%hash'), \%MOPExample::hash, 'reference to existing hash');
is($mirror->symbol('&method'), \&MOPExample::method, 'reference to existing CV');
is($mirror->symbol('&PI')->(), 3.14, 'explicit lookup materializes a compact constant');
is(ref \$MOPExample::{PI}, "GLOB", "code reference uses the materialized slot");
is(ref($mirror->symbol('&forward')), 'CODE', 'explicit lookup materializes a forward declaration');
is($mirror->symbol('$absent'), undef, 'missing local symbol');
ok(!exists $MOPExample::{absent}, 'missing symbol does not create a glob');

is(MOPExample->can('inherited')->(), 'base', 'warm inherited cache');
is($mirror->symbol('&inherited'), undef, 'cached code is not a local symbol');
is($mirror->symbol('$inherited'), \$MOPExample::inherited, 'scalar survives cached code slot');
ok(!grep($_ eq '&inherited', $mirror->symbols('&')), 'cached code is not enumerated');

my @operators = sort qw(+ bool *);
is(join(' ', $mirror->overloads), join(' ', @operators), 'overloads are sorted and local');
is(scalar($mirror->overloads), scalar(@operators), 'scalar overloads counts operators');
my $base = builtin::meta_package("MOPExample::Base");
is(join(" ", sort $base->overloads), q(""),
   'named handler counts and fallback does not');
my $text = builtin::meta_package('MOPExample::Text');
is(join(' ', $text->symbols('IO::')), 'IO::out', 'IO slot spelling');
is(join(' ', $text->symbols('FORMAT::')), 'FORMAT::report', 'format slot spelling');
is($text->symbol('IO::out'), *MOPExample::Text::out{IO}, 'IO slot lookup');
is($text->symbol('FORMAT::report'), *MOPExample::Text::report{FORMAT}, 'format slot lookup');
is($text->symbol('$out'), \$MOPExample::Text::out, 'same glob can have IO and scalar slots');

my $empty = builtin::meta_package('MOPEmpty');
is(scalar($empty->packages), 0, 'scalar packages returns zero for no children');
is(scalar($empty->symbols('&')), 0, 'scalar symbols returns zero for no matching slot');
is(scalar($empty->overloads), 0, 'scalar overloads returns zero for no local handler');

package MOPOriginal { our $before = 54 }
my $old = builtin::meta_package('MOPOriginal');
{
    no warnings 'once';
    *MOPAlias:: = *MOPOriginal::;
}
is(builtin::meta_package('MOPAlias')->name, 'MOPOriginal', 'alias reports canonical name');
ok($old == builtin::meta_package('MOPAlias'), 'alias has same identity');
delete $::{'MOPOriginal::'};
ok(!$old->is_current, 'surviving alias does not keep canonical name current');
ok($old == builtin::meta_package('MOPAlias'), 'alias retains identity after canonical deletion');
is($old->name, 'MOPOriginal', 'canonical name survives removal');
is(${ $old->symbol('$before') }, 54, 'removed stash retains local slots');
eval q{ package MOPOriginal; our $after = 55; 1 } or die $@;
my $new = builtin::meta_package('MOPOriginal');
ok(!$old->is_current && $new->is_current, 'reused name identifies new stash');
ok($old != $new && $old eq $new, 'same text and distinct package identities');

package MOPPrevious { our $old_slot = 1 }
package MOPDestination { our $new_slot = 1 }
my $previous = builtin::meta_package("MOPPrevious");
{
    no warnings "once";
    *MOPPreviousAlias:: = *MOPPrevious::;
    *MOPPrevious:: = *MOPDestination::;
}
ok(!$previous->is_current && $previous == builtin::meta_package("MOPPreviousAlias"),
   "rebinding a canonical name leaves a stale mirror even while an alias survives");

SKIP: {
    skip("threads required", 3) unless $Config{useithreads};
    require threads;
    my $checks = threads->create(sub {
        return [$old == builtin::meta_package("MOPAlias"),
                !$old->is_current && $new->is_current,
                ${$old->symbol(q{$before})}];
    })->join;
    ok($checks->[0], "cloned mirror and cloned alias have the same stash");
    ok($checks->[1], "thread preserves current and stale stash identities");
    is($checks->[2], 54, "thread can read the retained stash");
}

for my $test (
    [sub { builtin::meta_package(undef) }, 'ERROR_TYPE_META_PACKAGE_ARGUMENT_INVALID'],
    [sub { builtin::meta_package([]) }, 'ERROR_TYPE_META_PACKAGE_ARGUMENT_INVALID'],
    [sub { 'XPerl::Meta::Package'->name }, 'ERROR_TYPE_META_PACKAGE_MIRROR_REQUIRED'],
    [sub { $mirror->symbol('method') }, 'ERROR_VALUE_META_SYMBOL_NAME_INVALID'],
    [sub { $mirror->symbols('?') }, 'ERROR_VALUE_META_SYMBOL_SLOT_INVALID'],
) {
    eval { $test->[0]->(); 1 };
    my $error = ${^ERROR_OBJ};
    ok($error && $error->has_diagnostic($test->[1]), $test->[1]);
}

done_testing();
