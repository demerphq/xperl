#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('B');
}

use strict;
use warnings;
use async;
no warnings qw(experimental::builtin experimental::defer);

my @events;
sub handoff ($name) {
    push @events, "$name before";
    cede;
    push @events, "$name after";
}
async sub worker ($name) { handoff($name); return $name }
async sub together () {
    my $a = worker('A');
    my $b = worker('B');
    return [await $a, await $b];
}
is(join(',', @{run(together())}), 'A,B', 'cede retains task results');
is(join(',', @events), 'A before,B before,A after,B after',
   'ordinary helpers hand off to other runnable tasks');

async sub alone () { cede; cede (); return 42 }
is(run(alone()), 42, 'a lone task can cede repeatedly');

async sub expressions () {
    my $scalar = cede;
    my @list = (cede);
    return !defined($scalar) && !@list;
}
ok(run(expressions()), 'cede has no return payload');

my $ok = eval { handoff('outside'); 1 };
my $error = ${^ERROR_OBJ} // $@;
ok(!$ok, 'cede requires a task dispatcher');
like("$error", qr/owning task execution loop/, 'outside cede explains its boundary');

for my $source ('cede(42)', 'cede(do { die "evaluated" })', 'cede(1, 2)') {
    my $code = eval "sub { $source }";
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$code, 'cede rejects arguments during compilation');
    like("$error", qr/Too many arguments.*cede/, 'the diagnostic identifies cede arity');
}

{
    my $code = eval 'use generator; sub { yield; }';
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$code && $error->has_diagnostic('ERROR_ITERATOR_GENERATOR_YIELD_OUTSIDE_GENERATOR'),
        'yield is rejected outside a generator even with async enabled');
}

async sub call_reference () {
    my $cede = \&builtin::cede;
    my $ok = eval { $cede->(42); 1 };
    ok(!$ok, 'a code reference to cede rejects arguments at runtime');
    $cede->();
    return 42;
}
is(run(call_reference()), 42, 'a code reference to cede hands off without retaining a native frame');
is(prototype(\&builtin::cede), '', 'cede advertises a zero-argument prototype');

# The builtin hands off by itself when it is called through a reference,
# so the value of the call and the stack around it must be as for any
# other call which returns an empty list.
{
    package CedeTied {
        sub TIESCALAR ($class, $code) { return bless {code => $code, fetches => 0}, $class }
        sub FETCH ($self) { ++$self->{fetches}; return $self->{code} }
    }
    package CedeOverload {
        use overload '&{}' => sub ($self, @) { ++$self->{calls}; return $self->{code} },
            fallback => 1;
    }
    my $cede = \&builtin::cede;
    sub cede_with_caller_arguments { &$cede; return 'inherited' }
    async sub reference_contexts () {
        my @seen;
        my $peer = (async sub () { for (1 .. 5) { push @seen, 'peer'; cede } return 1 })->();

        my $scalar = $cede->();
        push @seen, defined $scalar ? 'defined' : 'undef';
        my @list = ($cede->());
        push @seen, scalar @list;
        my @around = ('before', $cede->(), 'after');
        push @seen, "@around";

        tie my $tied, 'CedeTied', $cede;
        $tied->();
        push @seen, 'fetched ' . tied($tied)->{fetches};
        my $object = bless {code => $cede, calls => 0}, 'CedeOverload';
        $object->();
        push @seen, "resolved $object->{calls}";

        await $peer;
        return join ',', @seen;
    }
    is(run(reference_contexts()),
        'peer,undef,peer,0,peer,before after,peer,fetched 1,peer,resolved 1',
        'a call to cede through a reference hands off and returns nothing in any context');

    async sub reference_arguments () {
        my $empty = cede_with_caller_arguments();
        my $refused = !eval { sub { &$cede }->('argument'); 1 };
        return "$empty," . ($refused ? 'refused' : 'accepted');
    }
    is(run(reference_arguments()), 'inherited,refused',
        'a bare ampersand call to cede checks the arguments it inherits');

    use generator;
    my $generator = gen { $cede->(); yield 'yielded' };
    async sub reference_in_generator () { return scalar $generator->() }
    is(run(reference_in_generator()), 'yielded',
        'a generator called from a task can cede through a reference');
}

{
    no feature 'async';
    use builtin 'cede';
    sub imported_handoff { cede; return 43 }
}
async sub call_imported_handoff () { return imported_handoff() }
is(run(call_imported_handoff()), 43, 'an ordinary helper can import cede independently of async syntax');

{
    my $cede = \&builtin::cede;
    my $ok = eval { $cede->(); 1 };
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$ok && $error->has_diagnostic('ERROR_ASYNC_CEDE_OUTSIDE_TASK'),
        'a code reference cannot cede outside the owning task loop');
}

async sub native_callback () {
    my @values = sort { handoff('sort'); $a <=> $b } 2, 1;
    return @values;
}
$ok = eval { run(native_callback()); 1 };
$error = ${^ERROR_OBJ} // $@;
ok(!$ok, 'sort callback cannot cede through its native caller');
like("$error", qr/owning task execution loop/, 'native callback reports suspension boundary');

async sub cleanup () { defer { handoff('defer') } return 1 }
$ok = eval { run(cleanup()); 1 };
$error = ${^ERROR_OBJ} // $@;
ok(!$ok, 'defer cannot suspend its cleanup runloop');
like("$error", qr/owning task execution loop/, 'cleanup reports suspension boundary');

{
    use generator;
    @events = ();
    my $generator = gen {
        handoff('generator helper');
        yield undef;
        return 43;
    };
    async sub consume ($generator) {
        my $first = XPerl::Task::next_value($generator);
        push @events, defined($first) ? 'wrong value' : 'generator undef';
        return XPerl::Task::next_value($generator);
    }
    async sub adapted () {
        my $consumer = consume($generator);
        my $sibling = worker('sibling');
        my $result = await $consumer;
        await $sibling;
        return $result;
    }
    is(run(adapted()), 43, 'adapter separates task handoff from generator values');
    is(join(',', @events),
       'generator helper before,sibling before,generator helper after,generator undef,sibling after',
       'adapter relays cede without inventing generator data');
    my $plain = gen { yield 7; return 8 };
    is($plain->(), 7, 'generator yield retains its payload');
    is($plain->(), 8, 'generator retains its return value');
    my $empty = gen { yield; return 9 };
    my @empty = $empty->();
    is(scalar @empty, 0, 'bare generator yield produces an empty list');
    is($empty->(), 9, 'bare generator yield suspends before returning');

    my $parked = gen { handoff('parked'); yield 'value'; return 'done' };
    async sub get_one ($gen) { return XPerl::Task::next_value($gen) }
    async sub cancel_adapter () {
        my $old = get_one($parked);
        cede;
        $old->cancel;
        return 'cancelled';
    }
    is(run(cancel_adapter()), 'cancelled', 'cancelling an adapter releases its generator claim');
    my $raw = eval { $parked->(); 1 };
    my $park_error = ${^ERROR_OBJ} // $@;
    ok(!$raw, 'a parked cede cannot be resumed outside a task');
    like("$park_error", qr/only be called from a task/, 'a call outside a task explains what is required');
    is(run(get_one($parked)), 'value', 'replacement adapter resumes a cede');
    is($parked->(), 'done', 'generator can resume directly after its value yield');

    my $broken = gen { my %h; local $h{key}; handoff('broken'); };
    $ok = eval { run(get_one($broken)); 1 };
    $error = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'uncaught park rejection fails the adapter');
    like("$error", qr/localization/, 'failed adapter reports the original park failure');
    $ok = eval { $broken->(); 1 };
    $error = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'raw resume of a failed generator reports failure');
    unlike("$error", qr/only be called from a task/, 'failed generator has no stale requirement for a task');
    $ok = eval { run(get_one($broken)); 1 };
    $error = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'replacement adapter cannot resume a failed generator');
    like("$error", qr/failed/, 'replacement reports the terminal generator state');
}

{
    our $outside = 'outside';
    async sub localized () {
        local $outside = 'inside';
        cede;
        return $outside;
    }
    is(run(localized()), 'inside', 'localization survives cede');
    is($outside, 'outside', 'cede restores the caller binding');
    async sub rejected_park () {
        my %hash;
        my $ok = eval { local $hash{key} = 1; cede; 1 };
        my $error = ${^ERROR_OBJ} // $@;
        ok(!$ok, 'unsupported localization rejects cede');
        like("$error", qr/localization/, 'failed park reports localization restriction');
        cede;
        return 44;
    }
    is(run(rejected_park()), 44, 'caught park failure does not retain a stale suspension reason');
}

require B::Deparse;
my $deparse_helper = sub { cede; return 17 };
my $source = B::Deparse->new->coderef2text($deparse_helper);
like($source, qr/\bcede\b/, 'deparser recognizes cede');
unlike($source, qr/CORE::yield|XXX/, 'cede deparses as a builtin call');
my $roundtrip = eval "sub $source";
$error = ${^ERROR_OBJ} // $@;
ok($roundtrip, 'deparsed cede helper compiles') or diag("$error");
sub expression_roundtrip { my $value = (cede) // 45; return $value }
$source = B::Deparse->new->coderef2text(\&expression_roundtrip);
$roundtrip = eval "sub $source";
$error = ${^ERROR_OBJ} // $@;
ok($roundtrip, 'deparsed cede expression compiles') or diag("$error");
async sub deparsed_expression () { return $roundtrip->() }
is(run(deparsed_expression()), 45, 'deparsed cede preserves expression precedence') if $roundtrip;

done_testing();
