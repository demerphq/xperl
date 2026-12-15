use xperl;
use builtin qw(refaddr);
use XPerl::Exception ();
use XPerl::Task::Group;
use XPerl::Diagnostic::Catalog ();

sub roots ($e) { join ',', map { $_->code } $e->contents->@* }
sub same ($a, $b) { defined($a) && defined($b) && refaddr($a) == refaddr($b) ? 1 : 0 }
package Pretend {
    sub isa { ++$Pretend::called; return $_[1] eq 'Other' }
}
my $obj = bless {}, 'Pretend';
say 'isa Other ', $obj isa Other ? 1 : 0, " calls $Pretend::called";
say 'builtins ', defined(&builtin::does) ? 1 : 0, ' ', defined(&builtin::package_does) ? 1 : 0;
my ($orig, $d);
my $hooks = 0;
{
    local $SIG{__DIE__} = sub { $hooks++ };
    try { die $obj }
    catch ($v,$e) {
        $orig = $e;
        $d = $e->contents->[0];
        say 'projection ', same($v,$obj), ' error_obj ', same(${^ERROR_OBJ},$e), ' ', roots($e);
        eval { die "inner\n" };
        say 'after eval error_obj ', same(${^ERROR_OBJ},$e);
    }
    my $before = $hooks;
    try { die $orig }
    catch ($v,$e) {
        say 'die again ', same($orig,$e), ' payload ', same($v,$obj),
            ' hooks ', $hooks - $before, ' ', roots($e);
    }
}
try { die $d }
catch ($v,$e) { say 'diagnostic projection ', same($d,$v),' ',roots($e) }
try { XPerl::Exception->_from_code('ERROR_FORK_SUB_RESULT_IO', error => 'demo') }
catch ($v,$e) { say "fork $v" }
{
    local @INC = (sub {
        return unless $_[1] eq 'BrokenAstra.pm';
        my $src = 'die XPerl::Exception->_from_code("ERROR_ASYNC_TASK_CANCELLED");';
        return \$src;
    }, @INC);
    try { require BrokenAstra }
    catch ($v,$e) { say 'require ',roots($e),' cancellation ',
        $e->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED') ? 1 : 0 }
}
our $thrown = $obj;
eval 'BEGIN { die $main::thrown }';
say 'BEGIN ',roots(${^ERROR_OBJ});
sub named (:$key = 1) { $key }
try { named(x => 1, y => 2) }
catch ($v,$e) { say 'named ', roots($e), ' descendants ',
    join ',', map { $_->code } $e->contents->[0]->contents->@* }
try { use warnings FATAL => 'uninitialized'; my $n; my $t = $n + 1 }
catch ($v,$e) { say 'fatalized ', roots($e),' child ', $e->contents->[0]->contents->[0]->code }

my $primary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
my ($source,$resolver) = XPerl::Task->deferred;
my $main = async sub () {
    my $sibling;
    my $group = XPerl::Task::Group->start(sub ($g) {
        $sibling = $g->spawn(sub { return await $source });
        $g->spawn(sub { await XPerl::Task->delay(0); die $primary });
        return await $source;
    });
    try { await $group->join }
    catch ($v,$e) { say 'join ', same($e,$primary), ' ', roots($e) }
    try { await $sibling }
    catch ($v,$e) { say 'sibling ', same($e,$primary), ' ', roots($e) }
    $resolver->resolve(1);
};
run($main->());

try { die $obj }
catch ($v) { say 'one-variable catch error_obj ', ref(${^ERROR_OBJ}) || 'none' }
my @trace;
for (1) {
    try { die "loop\n" }
    catch ($v) { push @trace, 'caught'; last }
    finally { push @trace, 'finally' }
}
say "trace @trace";
my $pkg = XPerl::Diagnostic::Catalog->define(
    namespace => 'AstraTest',
    conditions => {
        EMPTY => {
            class => 'AstraTest::Diagnostic::Empty',
            parent => 'XPerl::Diagnostic::Error::Numeric::Domain',
            severity => 'FATAL_ERROR',
            params => [],
            templates => { en => 'empty' },
        },
    },
);
my $module = $pkg->diagnostic('EMPTY');
say 'module ', $module->code, ' number ', $module->number // 'undef';
my $task = XPerl::Task->delay(0);
$task->cancel;
try { $task->result }
catch ($v, $e) { say 'cancel result ', roots($e), ' thrown ', $e->{thrown} // 'none' }

my $fresh = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
my $failed = XPerl::Task->rejected($fresh);
my $watch = async sub () {
    my $seen = 0;
    local $SIG{__DIE__} = sub { $seen++ };
    for (1, 2) {
        try { await $failed }
        catch ($v,$e) { say "await $_ same ", same($fresh,$e), " die hooks $seen" }
    }
};
run($watch->());
my $extra = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
try { die $extra }
catch ($v,$e) {
    $e->append($d);
    try { die $e }
    catch ($again,$next) { say 'edited projection ', same($again,$obj), ' same exception ', same($e,$next) }
}
