use strict;
use warnings;
use feature qw(class isa);
no warnings 'experimental::class';
use Scalar::Util 'refaddr';

role ProbeRole {}
class ProbeClass :does(ProbeRole) {}

{
    package ProbeLegacy;
    sub DOES { $_[1] eq 'ProbeRole' || $_[0]->SUPER::DOES($_[1]) }
}

my $native = ProbeClass->new;
my $legacy = bless {}, 'ProbeLegacy';
my $cancel = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
my $diagnostic = $cancel->contents->[0];

sub check {
    my ($description, $ok) = @_;
    die "FAIL $description\n" unless $ok;
    print "ok $description\n";
}

check('native class has nominal membership', $native does ProbeRole);
check('native default DOES sees role membership', $native->DOES('ProbeRole'));
check('native role membership leaves isa false', !($native isa ProbeRole));
check('legacy object may report structural DOES', $legacy->DOES('ProbeRole'));
check('legacy DOES leaves nominal membership false', !($legacy does ProbeRole));
check('diagnostic currently matches broad Error',
    $diagnostic isa XPerl::Diagnostic::Error);
check('diagnostic has the existing cancellation class',
    ref($diagnostic) eq 'XPerl::Diagnostic::Error::Async::Cancelled');
check('diagnostic has no nominal ProbeRole membership', !($diagnostic does ProbeRole));

eval { die $legacy };
check('eval preserves original blessed object in $@', refaddr($@) == refaddr($legacy));
check('canonical diagnostic carries the user reference',
    ${^ERROR_OBJ}->has_diagnostic('ERROR_USER_REFERENCE'));

my ($fatalized, $warning);
{
    use warnings FATAL => 'uninitialized';
    eval { my $x; my $y = $x + 1 };
    my $exception = ${^ERROR_OBJ};
    $fatalized = $exception->find_diagnostic('ERROR_FATALIZED_WARNING_WRAPPER');
    $warning = $fatalized->contents->[0];
}
check('wrapper is an Error subclass', $fatalized isa XPerl::Diagnostic::Error);
check('fatalized payload retains Warning::Uninitialized class',
    $warning isa XPerl::Diagnostic::Warning::Uninitialized);
check('fatalized payload retains warning severity', $warning->severity eq 'WARNING');
