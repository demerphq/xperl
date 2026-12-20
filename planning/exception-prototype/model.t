use xperl;
use Test::More;
use Scalar::Util qw(refaddr);
use XPerl::Task ();
use XPerl::Async::IO ();
require './planning/exception-prototype/Model.pm';

sub caught ($value) {
    eval { die $value };
    return ${^ERROR_OBJ};
}
sub codes ($e) {
    return join ' ', map { $_->{code} // ref $_->{item} } @{Model::snapshot($e)};
}
sub failure (@roots) {
    my $e = XPerl::Exception->_new;
    $e->append($_) for @roots;
    return $e;
}
sub same ($x, $y, $why) {
    is(refaddr($x), refaddr($y), $why);
}

my ($source, $producer) = XPerl::Task->deferred;
my $task;
try { run($source->with_timeout(0)) }
catch ($cause, $e) { $task = $e }
ok(!$source->completed && !$source->failed, 'the observer times out before its source');
$producer->resolve('later');
is(run($source->with_timeout(0)), 'later', 'a completed source wins even at zero');
my $io = caught(XPerl::Async::IO::_timeout_error('write', undef));
my $timeout = [does => 'XPerl::Kind::Timeout'];
for my $e ($task, $io) {
    same(Model::match(Model::snapshot($e), @$timeout), $e->contents->[0],
        'the timeout selector binds the reporting diagnostic');
}
ok(!defined $io->contents->[0]->transferred, 'a timeout need not imply known progress');
my $cancel = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
ok(!defined Model::match(Model::snapshot($cancel), @$timeout), 'cancellation is separate');

{ package FalseValue; use overload bool => sub { 0 }, fallback => 1 }
my $false = bless {}, 'FalseValue';
my $user = caught($false);
is(codes($user), 'FalseValue ERROR_USER_REFERENCE', 'payload precedes its carrier');
same(Model::match(Model::snapshot($user), isa => 'FalseValue'), $false,
    'false objects remain selectable');

my $diagnostic = $task->contents->[0];
my $both = caught($diagnostic);
my $task_code = 'ERROR_ASYNC_TASK_TIMEOUT';
ok(!defined Model::match(Model::snapshot($both), is => $task_code),
    'a payload alone cannot match by diagnostic code');
$both->append($diagnostic);
is(codes($both), "$task_code ERROR_USER_REFERENCE", 'one identity retains both match modes');

eval { use warnings FATAL => 'uninitialized'; my $x; my $y = 1 + $x };
my $fatal = ${^ERROR_OBJ};
my $wrapper = $fatal->contents->[0];
my $warning = $wrapper->contents->[0];
my $ordinary;
{
    local $SIG{__EXCEPT__} = sub { $ordinary = shift };
    local $SIG{__WARN__} = sub {};
    use warnings 'uninitialized';
    my $x;
    my $y = 1 + $x;
}
ok(!$ordinary->has_errors, 'ordinary delivery continues');
my $detached = failure($warning);
ok($detached->has_errors, 'the fatalized warning retains its fatal flag when detached');
is(codes($detached), '', 'without its wrapper the warning supplies no ordinary candidate');
is(codes($ordinary), '', 'a warning alone supplies no candidate');
is(codes(failure($ordinary->contents->[0], $diagnostic)), $task_code, 'an unrelated error leaves a warning alone');
is(codes(failure($warning, $wrapper)), $warning->code . ' ' . $wrapper->code,
    'a warning seen earlier as a root remains visible through its wrapper');
eval { Model::group('warnings', $ordinary) };
like($@, qr/expected a failure/, 'reject warning-only members');
eval { Model::group('empty') };
like($@, qr/empty group/, 'reject empty groups');

eval q{qr'\p{NoSuchPropertyNameForTest}'};
my $regexp = ${^ERROR_OBJ};
my $context = $regexp->contents->[0];
my $cause = $context->contents->[0];
is(codes($regexp), $context->code . ' ' . $cause->code,
    'a context exposes its cause but the property suffix stays hidden');
my $plain = caught("plain\n");
my $outer = $plain->contents->[0];
$outer->append($diagnostic);
is(codes($plain), 'ERROR_USER_TEXT', 'closed contents stay hidden in ordinary queries');
my $family = sub ($d) {
    return 'Panic' if $d->code eq $task_code;
    return 'Interrupt' if $d->code eq 'ERROR_USER_TEXT';
    return undef;
};
same(Model::snapshot($plain, $family)->[0]{item}, $diagnostic,
    'a simulated panic in closed contents takes precedence over an interrupt');
my $payload_only = caught($diagnostic);
is(scalar @{Model::snapshot($payload_only, $family)}, 2, 'a payload cannot confer protection');

my $note = XPerl::Exception->_from_code('NOTE_ASYNC_IO_OPERATION',
    operation => 'write', transferred => 0, progress_known => 0)->contents->[0];
my $copy = $io->_with_context($note);
is(codes($copy), 'ERROR_ASYNC_IO_TIMEOUT', 'a delivery note stays out of selection');
same($copy->contents->[0], $io->contents->[0], 'copies share the condition');
is($io->contents_count, 1, 'adding the note leaves the original alone');

my $trace = $io->stack_trace;
ok(@$trace, 'the delivered I/O exception has a stack');
my $batch = Model::group('batch', Model::group('A', $task, $regexp),
    Model::group('B', $io, $user));
my %labels = (refaddr($task) => 'a1', refaddr($regexp) => 'a2',
    refaddr($io) => 'b1', refaddr($user) => 'b2', refaddr($copy) => 'X');
sub shape ($node) {
    return '-' unless defined $node;
    return $labels{refaddr($node)} unless ref($node) eq 'Model::Group';
    return ($node->heading // '') . '(' . join(',', map { shape($_) } @{$node->members}) . ')';
}
my $calls = 0;
my ($yes, $no) = Model::split_group($batch, sub ($e) {
    ++$calls;
    return defined Model::match(Model::snapshot($e), @$timeout);
});
is($calls, 4, 'one predicate call per occurrence');
is(shape($yes), 'batch(A(a1),B(b1))', 'matching projection keeps singleton branches');
is(shape($no), 'batch(A(a2),B(b2))', 'complement keeps the other branches');
ok(!defined Model::subgroup($batch, sub { 0 }), 'an empty projection is undef');
eval { scalar Model::split_group($batch, sub { 1 }) };
like($@, qr/list context/, 'reject a split that would lose a side');
eval { my @unused = Model::split_group($batch, sub { die "predicate failed\n" }) };
like($@, qr/predicate failed/, 'predicate failure escapes the query');

my $shared = Model::group('both', Model::group('L', $task), Model::group('R', $task));
my $index = 0;
my ($left, $right) = Model::split_group($shared, sub { !$index++ });
is(shape($left), 'both(L(a1))', 'first occurrence selected');
is(shape($right), 'both(R(a1))', 'second occurrence of the same reference retained');
my $rest = Model::dispatch($shared, [[$timeout, sub ($part, $items) {
    my @paths = Model::leaves($part);
    is(scalar @$items, 2, 'two bindings for one shared diagnostic');
    same($paths[1][-1], $task, 'the path ends at the original exception');
    same($items->[1], $diagnostic, 'the binding holds the actual diagnostic');
    return undef;
}]]);
ok(!defined $rest, 'handling all occurrences leaves nothing');

for my $case (
    [undef,     'batch(B(b2))'],
    ['forward', 'batch(A(a1),B(b1,b2))'],
    [$copy,     '(X,batch(B(b2)))'],
) {
    my $out = Model::dispatch($batch, [
        [$timeout, sub { return $case->[0] }],
        [[is => $cause->code], sub ($group, $items) {
            my ($path) = Model::leaves($group);
            same($path->[-1], $regexp, 'matching a cause preserves the entire failure');
            same($items->[0], $cause, 'the binding is the nested cause');
            return undef;
        }],
        [$timeout, sub { fail('later clauses cannot claim a new or forwarded timeout') }],
    ]);
    is(shape($out), $case->[1], 'recombine by original position and handler outcome');
}
same(Model::dispatch($task, []), $task, 'unclaimed plain input stays plain');
Model::dispatch($user, [[[isa => 'FalseValue'], sub ($part, $items) {
    is(shape($part), '(b2)', 'wrap plain input only when claimed');
    same($items->[0], $false, 'a false payload actually enters the handler');
    return undef;
}]]);
my $redelivered = Model::dispatch($batch, [
    [$timeout, sub ($part, $items) { return $part }],
    [[is => $cause->code], sub { return undef }],
]);
is(shape($redelivered), '(batch(A(a1),B(b1)),batch(B(b2)))',
    'returning the caught subgroup as a new failure keeps both projections distinct');
is_deeply($io->stack_trace, $trace, 'selection and recombination leave the original stack intact');

my $late = caught("second failure\n");
my $pair = Model::group('pair', $task, $late);
my $unclaimed = Model::dispatch($pair, [
    [$timeout, sub { $late->append($diagnostic); return undef }],
    [$timeout, sub { fail('later clauses must use the entry snapshot') }],
]);
my ($remaining) = Model::leaves($unclaimed);
same($remaining->[-1], $late, 'a handler cannot add candidates to a later clause');

my $choice = Model::select_one($regexp, [[is => $cause->code], [is => $context->code]]);
is($choice->[0], 0, 'clause order wins over diagnostic order');
same($choice->[1], $regexp, 'ordinary selection retains the exception');
same($choice->[2], $cause, 'ordinary selection binds the cause');
is(Model::select_one($batch, [$timeout, undef])->[0], 1, 'ordinary selection never searches a group');
my $members = $batch->members;
pop @$members;
is($batch->member_count, 2, 'the members array is detached');

my $raised = Model::dispatch($batch, [
    [$timeout, sub { die "new failure\n" }],
    [[is => 'ERROR_USER_TEXT'], sub { fail('new failures bypass later clauses') }],
    [undef, sub ($part, $items) {
        is(shape($part), 'batch(A(a2),B(b2))', 'fallback sees only unclaimed members');
        return undef;
    }],
]);
is(codes($raised), 'ERROR_USER_TEXT', 'a sole handler failure propagates directly');
eval { Model::dispatch($batch, [[undef, sub {}], [$timeout, sub {}]]) };
like($@, qr/unreachable clause/, 'reject a clause after the fallback');

my $mixed = Model::group('mixed', $plain, $regexp);
my $protected = Model::dispatch($mixed, [
    [[isa => 'XPerl::Diagnostic::Error::User'], sub { fail('hidden panic protects its owner') }],
    [[is => $cause->code], sub { return undef }],
], $family);
my @paths = Model::leaves($protected);
is(scalar @paths, 1, 'a protected member leaves its sibling selectable');
same($paths[0][-1], $plain, 'the complete protected failure survives');
done_testing();
