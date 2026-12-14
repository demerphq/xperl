#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc(qw(. ../lib));
}

# A role name in a class-qualified shape tests role membership, and a hash
# shape qualified by a role sees only the fields that role supplies.  Each
# case runs in its own interpreter so a crash cannot hide behind the
# expected output.
sub check_case {
    my ($name, $code, $expected, $todo) = @_;
    my $result = fresh_perl(
        "use strict; use warnings; use feature qw(dispatch_on say signatures class);"
        . " no warnings qw(experimental::signatures experimental::class);"
        . " use dispatch::Predicates;\n" . $code,
        {},
    );
    my $status = $?;
    {
        local $::TODO = $todo if defined $todo;
        is($result, $expected, $name);
    }
    is($status, 0, "$name: clean exit");
}

my $role_todo = q{role names in class shapes are not implemented};

check_case('a role name tests membership', q{
    role Job {}
    class Upload :does(Job) {}
    class Other {}
    for my $object (Upload->new, Other->new, 'Upload', bless({}, 'Job')) {
        dispatch ($object) {
            on (Job { ... }) { say 'job' }
            on (_)           { say 'other' }
        }
    }
}, "job\nother\nother\nother", $role_todo);

check_case('subclasses and roles composed through roles are members', q{
    role Inner {}
    role Outer :does(Inner) {}
    class Base :does(Outer) {}
    class Child :isa(Base) {}
    dispatch (Child->new) {
        on (Inner { ... }) { say 'inner' }
        on (_)             { say 'other' }
    }
    dispatch (Child->new) {
        on (Outer {}) { say 'outer' }
        on (_)        { say 'other' }
    }
}, "inner\nouter", $role_todo);

check_case('a role shape sees only the role fields', q{
    role Counted { field $count = 3 }
    class Thing :does(Counted) { field $name = 'thing' }
    my $thing = Thing->new;
    dispatch ($thing) {
        on (Counted { '$count' => $count }) { say "count $count" }
        on (_)                              { say 'miss' }
    }
    dispatch ($thing) {
        on (Counted { '$name' => _, ... }) { say 'class field visible' }
        on (_)                             { say 'class field hidden' }
    }
    dispatch ($thing) {
        on (Counted { %rest }) { say join ',', sort keys %rest }
        on (_) { say q{miss} }
    }
    dispatch ($thing) {
        on (Thing { '$count' => 3, '$name' => 'thing' }) { say 'class view' }
        on (_)                                         { say 'no class view' }
    }
}, "count 3\nclass field hidden\n\$count\nclass view", $role_todo);

check_case('a role shape selects the consumer slot, not a subclass field', q{
    role Counted { field $count = 3 }
    class Base :does(Counted) {}
    class Child :isa(Base) { field $count = 9 }
    my $child = Child->new;
    dispatch ($child) {
        on (Counted { '$count' => $count }) { say "role $count" }
        on (_)                              { say 'miss' }
    }
    dispatch ($child) {
        on (Child { '$count' => $count }) { say "child $count" }
        on (_)                            { say 'miss' }
    }
}, "role 3\nchild 9", $role_todo);

check_case('a role view includes the roles it composes', q{
    role Inner { field $inner = 1 }
    role Outer :does(Inner) { field $outer = 2 }
    class Thing :does(Outer) { field $own = 3 }
    my $thing = Thing->new;
    dispatch ($thing) {
        on (Outer { %rest }) { say join ',', map { "$_=$rest{$_}" } sort keys %rest }
        on (_) { say q{miss} }
    }
    dispatch ($thing) {
        on (Inner { %rest }) { say join ',', map { "$_=$rest{$_}" } sort keys %rest }
        on (_) { say q{miss} }
    }
    dispatch ($thing) {
        on (Inner { '$inner' => 1 }) { say 'exact inner' }
        on (_)                       { say 'miss' }
    }
}, "\$inner=1,\$outer=2\n\$inner=1\nexact inner", $role_todo);

check_case('a role shape reaches the public reference', q{
    role Tagged { field $tag :param = 'none' }
    class Record :does(Tagged) :accept_blessed(HASH) {}
    my $record = bless { id => 5 }, 'Record';
    dispatch ($record) {
        on (Tagged { '$self' => { id => $id }, ... }) { say "payload $id" }
        on (_)                                        { say 'miss' }
    }
    $record->CONSTRUCT(tag => 'new');
    dispatch ($record) {
        on (Tagged { '$tag' => $tag }) { say "tag $tag" }
        on (_)                         { say 'miss' }
    }
}, "payload 5\ntag new", $role_todo);

check_case('a role shape works as a multisub argument pattern', q{
    use feature 'multisub';
    no warnings 'experimental::multisub';
    role Shape { field $sides :param }
    class Square :does(Shape) {}
    multi sub describe (Shape { '$sides' => $n }) { "sides $n" }
    multi sub describe ($other)                   { 'other' }
    say describe(Square->new(sides => 4));
    say describe(42);
}, "sides 4\nother", $role_todo);

done_testing();
