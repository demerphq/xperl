# Turn 3 checks for final.md (X7, X8, X13, R1).
# Run from the probe build: ./perl -Ilib path/to/fable-probe-turn3.pl
use xperl;
no warnings;
use builtin qw(refaddr);
use XPerl::Exception ();
use XPerl::Diagnostic::Catalog ();

sub roots ($e) { join ',', map { $_->code } $e->contents->@* }
sub same ($a, $b) { ref $a && ref $b && refaddr($a) == refaddr($b) ? 1 : 0 }

# X7: a payload whose isa claims a registered child and denies its parent.
package Fake {
    sub isa { $_[1] eq 'XPerl::Diagnostic::Error::Async::Timeout' }
}
try { die bless {}, 'Fake' }
catch ($v, $e) {
    say 'X7 child ', ($v isa XPerl::Diagnostic::Error::Async::Timeout) ? 1 : 0,
        ' parent ', ($v isa XPerl::Diagnostic::Error::Async) ? 1 : 0,
        ' roots ', roots($e);
}

# X7: a repeated isa can change its answer.
package Flip {
    my $calls;
    sub isa { $calls++ % 2 }
}
my $flip = bless {}, 'Flip';
say 'X7 repeated isa ', join ',', map { ($flip isa Foo) ? 1 : 0 } 1 .. 3;

# X8 and R1: a caught record thrown again with die is a payload.
my $record;
try { die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_TIMEOUT', seconds => 5) }
catch ($v, $e) { $record = $e->contents->[0] }

try { die $record }
catch ($e) {
    say 'R1 one-variable catch gets the record ', same($e, $record),
        ' code ', $e->code,
        ' isa its class ', ($e isa XPerl::Diagnostic::Error::Async::Timeout) ? 1 : 0;
}

try { die $record }
catch ($v, $e) {
    say 'R1 roots ', roots($e),
        ' has_diagnostic ', $e->has_diagnostic('ERROR_ASYNC_TASK_TIMEOUT') ? 1 : 0;

    # X8: the same reference as payload and as a diagnostic node.
    $e->append($record);
    say 'X8 after append ', roots($e), ' payload is the record ', same($v, $record);
}

# R1: the module catalog's diagnostic method needs no new constructor.
my $catalog = XPerl::Diagnostic::Catalog->define(
    namespace  => 'FableTurn3',
    conditions => {
        EMPTY => {
            class     => 'FableTurn3::Diagnostic::Empty',
            parent    => 'XPerl::Diagnostic::Error::Numeric::Domain',
            severity  => 'FATAL_ERROR',
            params    => [{ name => 'operation', type => 'text' }],
            templates => { en => 'No observations for %{operation}' },
        },
    },
);
my $module = $catalog->diagnostic('EMPTY', operation => 'mean');
try { die $module }
catch ($v, $e) {
    say 'R1 module diagnostic is the catch value ', same($v, $module),
        ' roots ', roots($e),
        ' has_diagnostic ', $e->has_diagnostic($module->code) ? 1 : 0;
}

# X13: last TRY inside a try body leaves a user's TRY loop today,
# with no exception involved.
my @seen;
TRY: for my $i (1 .. 3) {
    try { push @seen, $i; last TRY }
    catch ($v) { }
}
say "X13 loop iterations before last TRY: @seen";
