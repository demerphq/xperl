#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc(qw(. ../lib));
}

# A :private field is visible to a class-qualified shape only inside the
# lexical scope of the field's declaration, which is where code could name
# the field.  Named field tests, closed shapes and rest captures all use
# that rule.  Each case runs in its own interpreter.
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

my $private_todo = q{:private fields are visible to every pattern};

my $job = q{
    class Job {
        field $name :param = 'upload';
        field $pending :private = 4;

        method inside () {
            dispatch ($self) {
                on (Job { '$pending' => $p, ... }) { return "named $p" }
                on (_)                             { return 'named miss' }
            }
        }
        method inside_exact () {
            dispatch ($self) {
                on (Job { '$name' => _ }) { return 'exact without private' }
                on (Job { '$name' => _, '$pending' => _ }) { return 'exact with private' }
                on (_)                    { return 'exact miss' }
            }
        }
        method inside_rest () {
            dispatch ($self) {
                on (Job { %rest }) { return join ',', sort keys %rest }
            }
        }
        method inside_closure () {
            my $check = sub ($object) {
                dispatch ($object) {
                    on (Job { '$pending' => $p, ... }) { return "closure $p" }
                    on (_)                             { return 'closure miss' }
                }
            };
            return $check->($self);
        }
        method inside_eval () {
            return eval q{
                dispatch ($self) {
                    on (Job { '$pending' => $p, ... }) { "eval $p" }
                    on (_)                             { 'eval miss' }
                }
            } // "eval died: $@";
        }
        sub plain_sub ($object) {
            dispatch ($object) {
                on (Job { '$pending' => $p, ... }) { return "plain sub $p" }
                on (_)                             { return 'plain sub miss' }
            }
        }
    }
};

check_case('code inside the class sees a private field', $job . q{
    my $object = Job->new;
    say $object->inside;
    say $object->inside_exact;
    say $object->inside_rest;
    say $object->inside_closure;
    say $object->inside_eval;
    say Job::plain_sub($object);
}, "named 4\nexact with private\n\$name,\$pending\nclosure 4\neval 4\nplain sub 4");

check_case('code outside the class does not see a private field', $job . q{
    my $object = Job->new;
    dispatch ($object) {
        on (Job { '$pending' => _, ... }) { say 'named visible' }
        on (_)                            { say 'named hidden' }
    }
    dispatch ($object) {
        on (Job { '$name' => 'upload' }) { say 'exact without private' }
        on (_)                           { say 'exact miss' }
    }
    dispatch ($object) {
        on (Job { %rest }) { say join ',', sort keys %rest }
    }
    dispatch ($object) {
        on (Job { '$name' => _, @rest }) { say scalar @rest }
    }
}, "named hidden\nexact without private\n\$name\n0", $private_todo);

check_case('the same package outside the class block does not see it', $job . q{
    package Job {
        sub later ($object) {
            dispatch ($object) {
                on (Job { '$pending' => _, ... }) { return 'visible' }
                on (_)                            { return 'hidden' }
            }
        }
    }
    say Job::later(Job->new);
}, "hidden", $private_todo);

check_case('a subclass does not see its parent private field', $job . q{
    class Retry :isa(Job) {
        field $tries = 2;
        method peek () {
            dispatch ($self) {
                on (Job { '$pending' => _, ... }) { return 'parent private visible' }
                on (Job { '$name' => $n })        { return "parent view $n" }
                on (_)                            { return 'miss' }
            }
        }
    }
    say Retry->new->peek;
}, "parent view upload", $private_todo);

check_case('a role private field is visible in the role, not the class', q{
    role Secretive {
        field $secret :private = 7;
        method role_peek () {
            dispatch ($self) {
                on (Keeper { '$secret' => $s, ... }) { return "role $s" }
                on (_)                               { return 'role miss' }
            }
        }
    }
    class Keeper :does(Secretive) {
        field $open = 1;
        method class_peek () {
            dispatch ($self) {
                on (Keeper { '$secret' => _, ... }) { return 'class sees role private' }
                on (Keeper { '$open' => 1 })        { return 'class exact' }
                on (_)                              { return 'class miss' }
            }
        }
    }
    my $keeper = Keeper->new;
    say $keeper->role_peek;
    say $keeper->class_peek;
}, "role 7\nclass exact", $private_todo);

check_case('a multisub pattern outside the class does not see it', $job . q{
    use feature 'multisub';
    no warnings 'experimental::multisub';
    multi sub probe (Job { '$pending' => $p, ... }) { "visible $p" }
    multi sub probe ($other)                        { 'hidden' }
    say probe(Job->new);
}, "hidden", $private_todo);

done_testing();
