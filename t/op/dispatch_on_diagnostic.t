#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc(qw(. ../lib));
}

# Diagnostic('CODE') from dispatch::Predicates matches an XPerl::Exception
# whose diagnostic graph contains CODE, and rejects every other value
# without dying.  Each case runs in its own interpreter and prints its
# warnings.
sub check_case {
    my ($name, $code, $expected, $todo) = @_;
    my $result = fresh_perl(
        "use strict; use warnings; use feature qw(dispatch_on say signatures try);"
        . " no warnings qw(experimental::signatures experimental::try);"
        . " BEGIN { \$SIG{__WARN__} = sub { print 'warn: ', \$_[0] } }\n" . $code,
        {},
    );
    my $status = $?;

    local $::TODO = $todo if defined $todo;
    is($result, $expected, $name);
    is($status, 0, "$name: clean exit");
}

my $todo = q{Diagnostic() is not implemented};

check_case('a caught error matches its diagnostic code', q{
    use dispatch::Predicates;
    my $zero = 0;
    try { my $x = 1 / $zero }
    catch ($error) {
        dispatch ($error) {
            on (Diagnostic('ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO')) { say 'zero' }
            on (_) { say 'other' }
        }
        dispatch ($error) {
            on (Diagnostic('ERROR_USER_TEXT')) { say 'wrong code' }
            on (_) { say 'other code' }
        }
    }
}, "zero\nother code", $todo);

check_case('other values do not match and do not die', q{
    use dispatch::Predicates;
    package NotAnException { sub new { bless {}, shift } sub has_diagnostic { 1 } }
    for my $value (undef, 'ERROR_USER_TEXT', [], {}, NotAnException->new) {
        dispatch ($value) {
            on (Diagnostic('ERROR_USER_TEXT')) { say 'match' }
            on (_) { say 'miss' }
        }
    }
}, "miss\nmiss\nmiss\nmiss\nmiss", $todo);

check_case('a pinned code and a capture', q{
    use dispatch::Predicates;
    my $code = 'ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO';
    my $zero = 0;
    try { my $x = 1 / $zero }
    catch ($error) {
        dispatch ($error) {
            on ($e = Diagnostic(^$code)) { say ref $e }
            on (_) { say 'other' }
        }
    }
}, "XPerl::Exception", $todo);

check_case('the predicate is an ordinary function too', q{
    use dispatch::Predicates;
    my $zero = 0;
    try { my $x = 1 / $zero }
    catch ($error) {
        say Diagnostic($error, 'ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO') ? 'yes' : 'no';
        say Diagnostic($error, 'ERROR_USER_TEXT') ? 'yes' : 'no';
        say Diagnostic('text', 'ERROR_USER_TEXT') ? 'yes' : 'no';
    }
}, "yes\nno\nno", $todo);

check_case('use xperl imports it lexically', q{
    use xperl;
    my $zero = 0;
    try { my $x = 1 / $zero }
    catch ($error) {
        dispatch ($error) {
            on (Diagnostic('ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO')) { say 'zero' }
            on (_) { say 'other' }
        }
    }
    say main->can('Diagnostic') ? 'package' : 'lexical';
}, "zero\nlexical", $todo);

done_testing();
