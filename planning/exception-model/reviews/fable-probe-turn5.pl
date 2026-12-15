# Turn 5 checks for final.md (R1, R3).
# Run from the probe build: ./perl -Ilib path/to/fable-probe-turn5.pl
# The plain warn line on stderr is expected.
use xperl;
use builtin qw(refaddr);
use XPerl::Exception ();
sub roots ($e) { join ',', map { $_->code } $e->contents->@* }
sub same ($a, $b) { ref $a && ref $b && refaddr($a) == refaddr($b) ? 1 : 0 }

my $record;
try { die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_TIMEOUT', seconds => 5) }
catch ($v, $e) { $record = $e->contents->[0] }

# R1a: fatal category warning just before die $d
try {
    use warnings FATAL => 'uninitialized';
    my $u; my $s = "x$u";
    die $record;
}
catch ($v, $e) { say 'R1 fatal: same ', same($v,$record), ' roots ', roots($e) }

# R1b: dying __WARN__ hook
try {
    local $SIG{__WARN__} = sub { die "hook died\n" };
    my $u; my $s = "x$u";
    die $record;
}
catch ($v, $e) { say 'R1 hook: same ', same($v,$record), ' roots ', roots($e) }

# R1c: non-fatal warning with a non-dying hook leaves the throw alone
my @w;
try {
    local $SIG{__WARN__} = sub { push @w, $_[0] };
    my $u; my $s = "x$u";
    die $record;
}
catch ($v, $e) { say 'R1 plain: same ', same($v,$record), ' roots ', roots($e), ' warnings ', scalar @w }

# R1d: a generic forwarder that does not know what it holds
sub forward ($code) { try { $code->() } catch ($e) { die $e } }
try { forward(sub { die $record }) }
catch ($v, $e) { say 'R1 forwarder: same ', same($v,$record), ' roots ', roots($e) }

# R1e: FATAL => 'all' with warn() builtin: is plain warn fatalised?
try {
    use warnings FATAL => 'all';
    warn "plain warn\n";
    die $record;
}
catch ($v, $e) { say 'R1 warn builtin under FATAL all: same ', same($v,$record), ' roots ', roots($e) }

# R3: rebless between tests, no isa override
package Before { }
package After  { our @ISA = ('XPerl::Diagnostic::Error::Async::Timeout') }
try { die bless {}, 'Before' }
catch ($v, $e) {
    my $p1 = ($v isa XPerl::Diagnostic::Error::Async) ? 1 : 0;
    bless $v, 'After';
    my $p2 = ($v isa XPerl::Diagnostic::Error::Async) ? 1 : 0;
    my $c2 = ($v isa XPerl::Diagnostic::Error::Async::Timeout) ? 1 : 0;
    say "R3 parent before $p1, parent after $p2, child after $c2, roots ", roots($e),
        ' Before->can(isa)==UNIVERSAL ', (Before->can('isa') == \&UNIVERSAL::isa ? 1:0);
}

# R1: plain warn is not fatalised, but a dying hook still replaces the throw.
try { local $SIG{__WARN__} = sub { die "hook died\n" }; warn "w\n"; die $record }
catch ($v, $e) { say 'R1 plain warn, dying hook: same ', same($v,$record), ' roots ', roots($e) }

# R1: a fatal compile-time warning stops compilation; nothing runs.
my $ran = 0;
my $ok = eval q{
    use warnings FATAL => 'syntax';
    $ran = 1;
    multi sub pick($x) { 1 }
    multi sub pick(42) { 2 }
    1;
};
say 'R1 fatal compile-time warning: compiled ', $ok ? 1 : 0, ' ran ', $ran;
