#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use xperl;
use builtin qw(meta_package package_does);
use Config;
no warnings 'experimental::builtin';

our @adjusted;

role MirrorRootRole {
    field $r :param(rank) :reader(role_r) = 5;
    method needed;
    ADJUST { push @main::adjusted, 'root' }
}
role MirrorLeftRole :does(MirrorRootRole) {
    field $left :reader //= 6;
    ADJUST { push @main::adjusted, 'left' }
}
role MirrorRightRole :does(MirrorRootRole) {
    field $right :reader ||= 7;
    ADJUST { push @main::adjusted, 'right' }
}
role MirrorExtraRole {
    field $extra :reader = 8;
}

class MirrorBase :does(MirrorLeftRole) :does(MirrorRightRole) {
    field $unset;
    field $explicit :reader = undef;
    field $same :private :reader(base_private) = 11;
    ADJUST { push @main::adjusted, 'base' }
    method needed { 'satisfied' }
    method DOES { die 'unexpected user DOES' }
}
class MirrorChild :isa(MirrorBase) :does(MirrorExtraRole) {
    field $r :inherited :reader(alias_r);
    field $same :private :reader(child_private) = 22;
    field $child :reader = 9;
    ADJUST { push @main::adjusted, 'child' }
}

my $root = meta_package('MirrorRootRole');
my $left = meta_package('MirrorLeftRole');
my $base = meta_package('MirrorBase');
my $child = meta_package('MirrorChild');

is(join(' ', $base->roles), 'MirrorLeftRole MirrorRightRole', 'direct roles omit the diamond root');
is(scalar($base->roles), 2, 'scalar direct role count');
is(join(' ', $child->roles), 'MirrorExtraRole', 'direct roles omit superclass roles');
is(join(' ', $child->all_roles), 'MirrorExtraRole MirrorLeftRole MirrorRightRole MirrorRootRole',
   'role closure includes superclass roles and deduplicates the diamond');
is(scalar($child->all_roles), 4, 'scalar role closure count');
is(join(' ', $left->roles), 'MirrorRootRole', 'roles exposes direct composition of a role');
is(join(' ', $left->all_roles), 'MirrorRootRole', 'role closure from a role');
my @candidates = qw(MirrorExtraRole MirrorLeftRole MirrorRightRole MirrorRootRole NonexistentRole);
is(join(' ', $child->all_roles), join(' ', grep { package_does('MirrorChild', $_) } @candidates),
   'role closure agrees with nominal does without invoking the DOES override');

my @requirements = $left->required_methods;
is(join(' ', map { $_->name } @requirements), 'needed', 'composed role reports inherited requirement');
is(scalar($left->required_methods), 1, 'scalar requirements count');
ok($requirements[0]->is_required && !$requirements[0]->sub->has_body,
   'requirement describes the existing native stub');
is($requirements[0]->origin, 'MirrorRootRole', 'requirement keeps its declaring origin');
is(scalar($base->required_methods), 0, 'class satisfied the requirement');

my $role_field = $root->field('$r');
is($role_field->viewing_class, 'MirrorRootRole', 'role viewing context');
is($role_field->origin, 'MirrorRootRole', 'role field origin');
is($role_field->storage_owner, undef, 'role in isolation has no storage class');
is($role_field->param_name, 'rank', 'role field parameter name');
is($role_field->default_mode, '=', 'role default assignment mode');
my ($role_reader) = $role_field->accessors;
is($role_reader->name, 'role_r', 'role field accessor');
ok($role_reader->field == $role_field, 'role accessor returns the same field declaration');

my $alias = $child->field('$r');
is($alias->viewing_class, 'MirrorChild', 'inherited alias viewing class');
is($alias->origin, 'MirrorRootRole', 'inherited alias keeps the original role provider');
is($alias->storage_owner, 'MirrorBase', 'inherited alias keeps its storage class');
ok($alias->is_inherited, 'field lookup selects the explicit alias');
is($alias->param_name, undef, 'alias does not declare a parameter');
ok(!$alias->has_default, 'alias does not declare a default');
is($alias->default_mode, undef, 'alias does not declare a default mode');
is(join(' ', map { $_->name } $alias->accessors), 'alias_r', 'alias lists its local accessor');
is(scalar($alias->accessors), 1, 'scalar accessor count');
ok($child->method('alias_r')->field == $alias, 'alias Method points to its local Field');
is($child->find_method('needed')->field, undef, 'an ordinary method has no field metadata');

my @layout = $child->all_fields;
is(join(' ', map { $_->name } @layout), '$r $left $right $unset $explicit $same $extra $same $child',
   'all fields follow parent, composed role and local storage order');
is(scalar($child->all_fields), scalar(@layout), 'scalar layout count');
is(scalar($child->fields), 4, 'local fields include role storage and explicit alias');
my ($original) = grep { $_->name eq '$r' } @layout;
ok(!$original->is_inherited && $original != $alias, 'layout returns the original declaration, not alias');
is($original->viewing_class, 'MirrorChild', 'original appears in child storage view');
is($original->origin, 'MirrorRootRole', 'original declaration provider');
is($original->storage_owner, 'MirrorBase', 'original remains allocated by base');
is($original->param_name, 'rank', 'original carries its own parameter');
is($original->default_mode, '=', 'original carries its own default');
my ($original_reader) = $original->accessors;
is($original_reader->name, 'role_r', 'original keeps the accessor bound where storage was introduced');
is($original_reader->owner, 'MirrorBase', 'accessor owner is its installed class');
is($original_reader->field->viewing_class, 'MirrorBase', 'Method field uses the accessor native layout');
ok($original_reader->field == $child->find_method('role_r')->field, 'field lookup path preserves Method field identity');

my @private = grep { $_->name eq '$same' } @layout;
is(join(' ', map { $_->origin } @private), 'MirrorBase MirrorChild', 'same-named private fields are separate slots');
ok($private[0]->is_private && $private[1]->is_private && $private[0] != $private[1],
   'private declarations retain separate identities');
ok($child->field('$same') == $private[1], 'local declaration also appears in layout');
ok(!$base->field('$unset')->has_default && $base->field('$explicit')->has_default,
   'an explicit default of undef differs from no default');
is($base->field('$unset')->default_mode, undef, 'no default has no mode');
is($base->field('$explicit')->default_mode, '=', 'explicit undef uses ordinary assignment');
is($base->field('$left')->default_mode, '//=', 'defined-or default is preserved');
is($base->field('$right')->default_mode, '||=', 'false-or default is preserved');

my @base_adjust = $base->adjust_blocks;
is(scalar(@base_adjust), 4, 'base has its own and installed role ADJUST blocks');
is(scalar($base->adjust_blocks), 4, 'scalar ADJUST count');
is(scalar($child->adjust_blocks), 1, 'child ADJUST list only has locally installed blocks');
ok(!grep(!$_->has_body || !$_->is_method, @base_adjust), 'ADJUST mirrors are real method CVs');
is(join(' ', @adjusted), '', 'inspection did not run ADJUST');
my $object = MirrorChild->new;
is(join(' ', @adjusted), 'base left root right child', 'constructor uses declaration and installation order');
is($object->alias_r, 5, 'alias reads the original storage');
is($object->base_private, 11, 'base private field storage');
is($object->child_private, 22, 'child private field storage');

role MirrorCollisionRole { field $x :private :reader(role_x) = 2 }
class MirrorCollisionBase { field $x :reader = 1 }
class MirrorCollisionChild :isa(MirrorCollisionBase) :does(MirrorCollisionRole) {
    field $x :inherited :reader(alias_x);
}
my $collision = meta_package('MirrorCollisionChild');
my @collision_fields = $collision->fields;
is(join(' ', map { $_->origin } @collision_fields), 'MirrorCollisionRole MirrorCollisionBase',
   'fields lists both the role field and the explicit alias');
ok($collision->field('$x')->is_inherited, 'local alias takes precedence in single-field lookup');
is(scalar($collision->all_fields), 2, 'alias and role collision still allocates only two slots');
is(join(' ', map { $_->name } $collision_fields[0]->accessors), 'role_x',
   'composed field keeps its own reader when a local alias has the same name');
is(join(' ', map { $_->name } $collision_fields[1]->accessors), 'alias_x',
   'local alias keeps its separate reader');

our ($failed_field, $failed_method);
my $failed = eval <<'CLASS';
class MirrorFailed {
    field $saved :reader :param(old_argument) = undef;
    BEGIN {
        my $mirror = builtin::meta_package('MirrorFailed');
        $main::failed_field = $mirror->field('$saved');
        $main::failed_method = $mirror->method('saved');
    }
    # missing closing brace
CLASS
ok(!$failed && $failed_field && $failed_method, 'BEGIN observed incomplete class before it failed');
is($failed_field->param_name, 'old_argument', 'failed definition leaves copied parameter readable');
ok($failed_field->has_default, 'failed definition leaves copied default flag readable');
is(join(' ', map { $_->name } $failed_field->accessors), 'saved', 'failed definition leaves copied accessor description');
ok($failed_method->field == $failed_field, 'retained Method has copied Field after failure');
eval q{
    no warnings 'redefine';
    class MirrorFailed { field $saved :reader }
    1;
} or die $@;
my $replacement = meta_package('MirrorFailed')->field('$saved');
ok($failed_field != $replacement && !$replacement->has_default,
   'redefinition cannot redirect the copied declaration');

SKIP: {
    skip('threads required', 8) unless $Config{useithreads};
    require threads;
    my $copy = threads->create(sub {
        my $view = meta_package('MirrorChild');
        my $base = meta_package('MirrorBase');
        my $copy_alias = $view->field('$r');
        my $instance = MirrorChild->new;
        return [join(' ', $view->roles),
                join(' ', $base->roles),
                join(' ', $view->all_roles),
                join(' ', grep { package_does('MirrorChild', $_) } @candidates),
                $copy_alias == $alias,
                $view->method('alias_r')->field == $copy_alias,
                $base->field('$explicit')->has_default && !$base->field('$unset')->has_default,
                $instance->alias_r];
    })->join;
    is($copy->[0], 'MirrorExtraRole', 'child retains direct role declarations');
    is($copy->[1], 'MirrorLeftRole MirrorRightRole', 'child retains direct diamond edges');
    is($copy->[2], 'MirrorExtraRole MirrorLeftRole MirrorRightRole MirrorRootRole',
       'child retains composed role closure');
    is($copy->[2], $copy->[3], 'child role closure agrees with nominal does');
    ok($copy->[4], 'cloned field snapshots keep declaration identity');
    ok($copy->[5], 'child accessor links to child interpreter field');
    ok($copy->[6], 'fresh cloned mirrors distinguish explicit and absent defaults');
    is($copy->[7], 5, 'cloned object layout preserves alias access');
}

my $plain = meta_package('main');
is(scalar($plain->fields), 0, 'plain packages have no native fields');
is(scalar($plain->roles), 0, 'plain packages have no native roles');
is(scalar($plain->adjust_blocks), 0, 'plain packages have no ADJUST blocks');
is(scalar($plain->required_methods), 0, 'plain packages have no requirements');
is($child->field('$missing'), undef, 'absent field');
for my $request (
    [sub { $child->field('plain') }, 'ERROR_VALUE_META_FIELD_NAME_INVALID'],
    [sub { 'XPerl::Meta::Field'->name }, 'ERROR_TYPE_META_FIELD_MIRROR_REQUIRED']
) {
    eval { $request->[0]->(); 1 };
    my $error = ${^ERROR_OBJ};
    ok($error && $error->has_diagnostic($request->[1]), $request->[1]);
}

done_testing();
