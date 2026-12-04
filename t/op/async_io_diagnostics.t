#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Socket');
}
use strict;
use warnings;
use XPerl::Async::IO;
use XPerl::Task;
use JSON::PP qw(decode_json);
use Scalar::Util qw(refaddr);

my $failure = XPerl::Async::IO::_error('read', 'connection closed', 0, 0);
isa_ok($failure, 'XPerl::Exception');
my $diagnostic = $failure->contents->[0];
isa_ok($diagnostic, 'XPerl::Diagnostic::Error::IO');
is($diagnostic->code, 'ERROR_ASYNC_IO_FAILURE', 'I/O failures have a catalog code');
my %params = map { $_->{name} => $_ } @{$diagnostic->params};
is($params{errno}{type}, 'iv', 'errno is a signed diagnostic parameter');
is($params{transferred}{type}, 'uv', 'progress is an unsigned diagnostic parameter');
is($params{operation}{value}, 'read', 'operation is captured on the diagnostic');
my $json = decode_json($failure->as_json);
is($json->{contents}[0]{code}, 'ERROR_ASYNC_IO_FAILURE', 'serialization retains the condition code');
like($failure->render_as_annotated('en'), qr/read: connection closed/, 'normal rendering includes the I/O message');

my $native = XPerl::Async::IO::_make_error('LIBUV', 'read', 'connection reset by peer', 0, 0,
    uv_status => -4077, uv_name => 'ECONNRESET');
isa_ok($native, 'XPerl::Exception');
my $native_diagnostic = $native->find_diagnostic('ERROR_ASYNC_IO_LIBUV');
isa_ok($native_diagnostic, 'XPerl::Diagnostic::Error::IO::Async::Libuv');
is($native_diagnostic->uv_status, -4077, 'native status is retained without errno translation');
is($native_diagnostic->uv_name, 'ECONNRESET', 'native error name remains inspectable');
my %native_params = map { $_->{name} => $_ } @{$native_diagnostic->params};
is($native_params{uv_status}{type}, 'iv', 'native status uses a signed parameter');
is($native_diagnostic->errno, 0, 'a native-only failure supplies no OS errno');
is($native_diagnostic->transferred, 0, 'native read failure has known zero delivery');
like("$native", qr/read: connection reset by peer \(libuv ECONNRESET, -4077\)/,
    'native failure renders its provider identity');

my @seen;
{
    local $SIG{__EXCEPT__} = sub { push @seen, $_[0] };
    eval { die $failure };
    is(refaddr($@), refaddr($failure), 'delivery retains the canonical exception identity');
}
is(scalar @seen, 1, 'the I/O failure visits the canonical exception hook');
is(refaddr($seen[0]), refaddr($failure), 'the hook receives the canonical I/O exception');
ok(@{$failure->stack_trace}, 'ordinary exception delivery captures the stack');

my $read = XPerl::Async::IO::_operation_error($failure, 'TLS read', 0);
my $write = XPerl::Async::IO::_operation_error($failure, 'TLS write', 17);
isnt(refaddr($read), refaddr($write), 'independent operations get separate exception envelopes');
is(refaddr($read->contents->[0]), refaddr($diagnostic), 'read context retains the original diagnostic');
is(refaddr($write->contents->[0]), refaddr($diagnostic), 'write context retains the same cause');
is(XPerl::Async::IO::_details($read)->{operation}, 'TLS read', 'read context identifies the public operation');
is(XPerl::Async::IO::_details($write)->{transferred}, 17, 'write context carries its own progress');
is(XPerl::Async::IO::_details($read)->{transferred}, 0, 'write context does not change read progress');
is($failure->contents_count, 1, 'adding operation context leaves the original exception unchanged');
my $original_trace = JSON::PP->new->canonical->encode($failure->stack_trace);
is(JSON::PP->new->canonical->encode($write->stack_trace), $original_trace,
    'operation context preserves the captured stack');
my $write_trace = JSON::PP->new->canonical->encode($write->stack_trace);
$read->extend_stack;
is(JSON::PP->new->canonical->encode($write->stack_trace), $write_trace,
    'extending one operation stack does not change its sibling');

my $unknown = XPerl::Async::IO::_timeout_error('write_file', undef, 'Native I/O timed out');
isa_ok($unknown->contents->[0], 'XPerl::Diagnostic::Error::IO::Async::Timeout');
ok(!defined XPerl::Async::IO::_details($unknown)->{transferred}, 'unknown progress remains distinct from zero');
my $zero = XPerl::Async::IO::_timeout_error('write');
is(XPerl::Async::IO::_details($zero)->{transferred}, 0, 'pre-admission progress can be exactly zero');
my $final = XPerl::Async::IO::_with_progress($zero, 23);
is(XPerl::Async::IO::_details($final)->{transferred}, 23, 'final progress is captured in a new exception');
is(XPerl::Async::IO::_details($zero)->{transferred}, 0, 'finalizing progress does not mutate the earlier exception');

my $cancelled = XPerl::Task::_pending();
$cancelled->cancel;
eval { $cancelled->result };
isa_ok($@, 'XPerl::Exception');
is($@->contents->[0]->code, 'ERROR_ASYNC_TASK_CANCELLED', 'default cancellation is a task diagnostic');
ok(!XPerl::Async::IO::_diagnostic($@), 'task cancellation is not recast as an I/O failure');

# With the worker extension, step operations and the fields the steps
# use in a handle state are C structures, read through accessors that
# check what they are given.
SKIP: {
    skip('the worker extension is unavailable', 13)
        unless XPerl::Async::IO::_perlio_available();
    my $op = XPerl::Async::IO::Worker::_read_op({}, 5, undef, 0, 'read');
    isa_ok($op, 'XPerl::Async::IO::StepOp');
    is($op->operation, 'read', 'a step operation keeps its name');
    is($op->progress, 0, 'a new step operation has made no progress');
    ok(!eval { XPerl::Async::IO::StepOp::operation({}); 1 }, 'a hash is not a step operation');
    ok(${^ERROR_OBJ} && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_STEP_OPERATION'),
        'the operation accessor reports a catalog diagnostic');

    pipe(my $reader, my $writer) or die "pipe: $!";
    my $state = XPerl::Async::IO::_state($reader);
    isa_ok($state, 'XPerl::Async::IO::HandleState');
    ok(!$state->closed && !$state->claim('reader'), 'a new state is open and unclaimed');
    $state->set_claim('reader', 1);
    is($state->reader, 1, 'a claim is recorded');
    {
        my $holder = {};
        $state->set_weak_claim('writer', $holder);
        is($state->writer, $holder, 'a weak claim names its holder');
    }
    ok(!defined $state->writer, 'a weak claim lapses with its holder');
    $state->set_reader(undef);
    ok(!defined $state->reader, 'an undefined value releases a claim');
    ok(!eval { XPerl::Async::IO::HandleState::closed({}); 1 }, 'a hash is not a handle state');
    ok(${^ERROR_OBJ} && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_IO_HANDLE_STATE'),
        'the state accessor reports a catalog diagnostic');
}

done_testing();
