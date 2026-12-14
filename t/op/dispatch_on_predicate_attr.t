#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc(qw(. ../lib));
}

# A sub declared with :predicate is a dispatch predicate whatever its
# parameters are called.  A sub whose first signature parameter is named
# $subject is still treated as one, with a deprecation warning when the
# pattern is compiled.  Each case runs in its own interpreter and prints
# its warnings, so an unexpected warning shows up in the output.
sub check_case {
    my ($name, $code, $expected, $todo) = @_;
    my $result = fresh_perl(
        "use strict; use warnings; use feature qw(dispatch_on say signatures);"
        . " no warnings 'experimental::signatures';"
        . " BEGIN { \$SIG{__WARN__} = sub { print 'warn: ', \$_[0] } }\n" . $code,
        {},
    );
    my $status = $?;

    # Without the attribute these programs do not compile, so a TODO
    # reason covers the exit status as well as the output.
    local $::TODO = $todo if defined $todo;
    is($result, $expected, $name);
    is($status, 0, "$name: clean exit");
}

my $attr_todo = q{the :predicate attribute is not implemented};

check_case('the attribute makes any signature a predicate', q{
    sub Between :predicate ($value, $low, $high) {
        $value >= $low && $value <= $high
    }
    for my $value (3, 30) {
        dispatch ($value) {
            on ($n = Between(1, 10)) { say "in range $n" }
            on (_)                   { say "out of range $value" }
        }
    }
}, "in range 3\nout of range 30", $attr_todo);

check_case('a predicate without a signature receives the subject in @_', q{
    sub Positive :predicate { $_[0] > 0 }
    dispatch (5) {
        on (Positive()) { say 'positive' }
        on (_)          { say 'other' }
    }
}, "positive", $attr_todo);

check_case('a lexical predicate', q{
    my sub Even :predicate ($n) { $n % 2 == 0 }
    dispatch ([4, 5]) {
        on ([Even(), $odd]) { say "even then $odd" }
        on (_)              { say 'other' }
    }
}, "even then 5", $attr_todo);

check_case('attributes::get reports the attribute', q{
    use attributes ();
    sub Marked :predicate ($value) { 1 }
    sub Plain ($value) { 1 }
    say join ',', attributes::get(\&Marked);
    say scalar(() = attributes::get(\&Plain));
}, "predicate\n0", $attr_todo);

check_case('the $subject convention still works and is deprecated', q{
    sub Small ($subject) { $subject < 10 }
    dispatch (3) {
        on (Small()) { say 'small' }
        on (_)       { say 'large' }
    }
}, qq{warn: Treating main::Small as a dispatch predicate because its first parameter is named \$subject is deprecated; declare it with :predicate at - line 4.\nsmall}, $attr_todo);

check_case('the deprecation warning has its own category', q{
    no warnings 'deprecated::dispatch_subject_predicate';
    sub Small ($subject) { $subject < 10 }
    dispatch (3) {
        on (Small()) { say 'small' }
        on (_)       { say 'large' }
    }
}, "small", $attr_todo);

check_case('an attributed $subject sub does not warn', q{
    sub Small :predicate ($subject) { $subject < 10 }
    dispatch (3) {
        on (Small()) { say 'small' }
        on (_)       { say 'large' }
    }
}, "small", $attr_todo);

check_case('the standard predicates do not warn', q{
    use dispatch::Predicates;
    for my $value (3, 'x', undef, [], \1) {
        dispatch ($value) {
            on (Int())        { say 'int' }
            on (DefinedVal()) { say 'defined' }
            on (_)            { say 'other' }
        }
    }
}, "int\ndefined\nother\ndefined\ndefined");

check_case('an ordinary zero-argument call is still a computed pattern', q{
    sub limit ($value = 7) { $value }
    dispatch (7) {
        on (limit()) { say 'computed' }
        on (_)       { say 'other' }
    }
}, "computed");

done_testing();
