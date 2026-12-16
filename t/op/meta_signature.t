#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use xperl;
use utf8;
use async;
use builtin qw(meta_package meta_sub);
use Config;
no warnings qw(experimental::builtin experimental::signature_named_parameters);

BEGIN {
    local @INC = (sub { die 'unexpected module load' });
    ok(!'XPerl::Meta::Signature'->can('text'), 'signature methods are installed on first use');
    is(builtin::meta_sub(sub ($x) { $x })->signature->text, '($x)',
       'signature inspection does not load a module');
    ok(!'XPerl::Meta::Parameter'->can('name'), 'parameter methods wait for parameter mirrors');
}

my $evaluated = 0;
sub sized ($width, $height //= ++$evaluated, :$unit ||= 'px', %options) {
    return [$width, $height, $unit, \%options];
}
sub required_named (:$zeta, :$alpha ||= 4) { [$zeta, $alpha] }
sub sh ($lead, %rest) { [ $lead, scalar keys %rest ] }
sub sa ($lead, @rest) { [$lead, @rest] }
sub placeholders ($, $=, @) { 1 }
sub named_unicode (:$poids, :$mål = 2) { [$poids, $mål] }
sub deparse_named (:$req, :$option = 3, @slurpy) { [$req, $option, @slurpy] }
sub no_signature { }
sub forward;
sub empty () { }
sub retained ($old = 'unused') { $old }
async sub future ($a, :$b = 4) { return builtin::meta_sub(__SUB__); }
multi sub choice (1) { 1 }
multi sub choice ($x) { $x }

role SignatureRole {
    method mix ($first, :$zeta, :$alpha ||= 5) { $first + $zeta + $alpha }
}
class SignatureClass :does(SignatureRole) {
    method native ($first, :$zeta, :$alpha ||= 5) { $first + $zeta + $alpha }
    method simple { 7 }
    method empty_method () { 8 }
    async method later ($first = 1) { $first }
    field $value :reader = 9;
}

my $sig = meta_sub(\&sized)->signature;
is(ref($sig), 'XPerl::Meta::Signature', 'signature mirror type');
is($sig->min_args, 1, 'minimum counts mandatory positionals');
is($sig->max_args, undef, 'hash slurpy has no upper bound');
is($sig->text, q{($width, $height //= ..., :$unit ||= ..., %options)},
   'text shows default operators and omits the expressions');
is(scalar($sig->params), 4, 'scalar params returns count');
my @p = $sig->params;
is(join(' ', map { $_->name } @p), '$width $height $unit %options', 'names include sigils');
is(join(' ', map { $_->sigil } @p), '$ $ $ %', 'parameter sigils');
is(join(' ', map { $_->kind } @p), 'positional positional named slurpy', 'parameter kinds');
is(join(' ', map { $_->index } @p), '0 1 2 3', 'zero-based declaration index');
is(join('', map { $_->is_required ? 1 : 0 } @p), '1000', 'requirement flags');
is(join(' ', map { $_->default_mode // 'none' } @p), 'none //= ||= none', 'all default modes');
is($evaluated, 0, 'inspection leaves default expressions unevaluated');
ok(!$INC{'B/Deparse.pm'}, 'signature mirror works without B::Deparse');
my $actual = sized(40, undef, unit => '', quality => 8);
is(join(' ', @$actual[0 .. 2]), '40 1 px', 'call still evaluates defaults');
is($actual->[3]->{quality}, 8, 'named slurpy retains other pairs');

my $named = meta_sub(\&required_named)->signature;
is($named->min_args, 0, 'required named parameter does not raise minimum positional count');
is($named->max_args, 0, 'named parameters do not occupy positional slots');
is($named->text, q{(:$zeta, :$alpha ||= ...)}, 'named parameters keep declaration order');
my @named = $named->params;
ok($named[0]->is_required && !$named[1]->is_required, 'required named parameters are marked');
ok(!eval { required_named(); 1 }, 'call without a required named pair fails');
is(required_named(zeta => 1, zeta => 2)->[0], 2, 'last duplicate named value wins at callsite');
ok(!eval { required_named('zeta'); 1 }, 'odd named tail fails at callsite');
my @unicode = meta_sub(\&named_unicode)->signature->params;
is($unicode[1]->name, '$mål', 'named parameter UTF-8 bytes survive copying');

is(meta_sub(\&sh)->signature->max_args, undef, 'hash slurpy accepts five arguments');
is(sh(42, x => 1, y => 2)->[1], 2, 'five-argument slurpy hash call');
ok(!eval { sh(42, 'x'); 1 }, 'slurpy hash requires an even tail');
is(meta_sub(\&sa)->signature->max_args, undef, 'array slurpy has no upper bound');
is(join(' ', @{sa(42, 3, 5, 6)}), '42 3 5 6', 'array slurpy accepts an odd tail');
my @empty_names = meta_sub(\&placeholders)->signature->params;
ok(!grep(defined($_->name), @empty_names), 'placeholders have no name');
is(join(' ', map { $_->sigil } @empty_names), '$ $ @', 'unnamed parameters still have sigils');
is($empty_names[1]->default_mode, '=', 'bare optional placeholder keeps its operator');
ok($empty_names[0]->is_required && !$empty_names[1]->is_required, 'placeholder requirements');

my $pkg = meta_package('SignatureClass');
for my $name (qw(native mix)) {
    my $sub = $pkg->method($name)->sub;
    my $decl = $sub->signature;
    is($decl->min_args, 1, "$name minimum omits the implicit invocant");
    is($decl->max_args, 1, "$name maximum omits the implicit invocant");
    is($decl->text, q{($first, :$zeta, :$alpha ||= ...)}, "$name lists only declared parameters");
}
is($pkg->sub('simple')->signature, undef, 'implicit invocant alone is not a signature');
is($pkg->sub('empty_method')->signature->text, '()', 'explicit empty method signature');
is(meta_sub(\&empty)->signature->text, '()', 'explicit empty sub signature');
is(scalar(meta_sub(\&empty)->signature->params), 0, 'zero parameter count');
is(meta_sub(\&no_signature)->signature, undef, 'sub without signature');
is(meta_sub(\&forward)->signature, undef, 'forward declaration without a body');
is(meta_sub(\&choice)->signature, undef, 'multisub has no single signature');
is($pkg->sub('value')->signature, undef, 'generated XS accessor has no signature');
is(meta_sub(\&builtin::meta_sub)->signature, undef, 'XS declaration has no signature');

my $async_method = $pkg->method('later')->sub->signature;
is($async_method->text, q{($first = ...)}, 'async method omits its implicit invocant');
is($async_method->max_args, 1, 'async method bounds omit the implicit invocant');
my $async = meta_sub(\&future)->signature;
is($async->text, q{($a, :$b = ...)}, 'async factory describes its body signature');
my $body = run(future(42, b => 6));
is($body->signature->text, $async->text, 'async body gives the same parameter facts');
ok($body->signature != $async, 'factory and body remain distinct Sub identities');

ok($sig == meta_sub(\&sized)->signature, 'same Sub and description compare equal');
ok($named != $sig && $p[0] != $sig, 'different signature subjects and types compare unequal');
ok($p[2] == (meta_sub(\&sized)->signature->params)[2], 'parameter equality includes signature and index');
ok($p[1] != $p[2], 'different indices are unequal');
my $live = meta_sub(\&retained);
my $copy = $live->signature;
my ($prior) = $copy->params;
undef &retained;
is($live->signature, undef, 'in-place body removal is visible through a live Sub');
is($copy->text, q{($old = ...)}, 'retained signature survives body removal');
is($prior->name, '$old', 'retained parameter survives body removal');
eval q{sub retained ($new, $extra) { $new + $extra } 1} or die $@;
ok($live == meta_sub(\&retained), 'new body is installed on the retained CV');
my $new = $live->signature;
is($new->text, q{($new, $extra)}, 'live Sub describes the replacement body');
ok($copy != $new && $prior != ($new->params)[0], 'changed facts distinguish snapshots of the same Sub');

SKIP: {
    skip('threads required', 3) unless $Config{useithreads};
    require threads;
    my $results = threads->create(sub {
        return [$copy->text, $prior->name,
                $sig == meta_sub(\&sized)->signature && $p[2] == ($sig->params)[2]];
    })->join;
    is($results->[0], q{($old = ...)}, 'copied signature survives clone after body removal');
    is($results->[1], '$old', 'parameter survives clone');
    ok($results->[2], 'fresh and retained child mirrors agree');
}

require B::Deparse;
my $deparse = B::Deparse->new;
like($deparse->coderef2text(\&SignatureClass::native), qr/^\(\$first, :\$zeta, :\$alpha \|\|= 5\)/,
     'deparser associates named default with the correct parameter after stripping the invocant');

my $copy_source = $deparse->coderef2text(\&deparse_named);
my $deparse_copy = eval "sub $copy_source" or die $@;
is(join(' ', @{$deparse_copy->(req => 1, req => 2, other => 4, 'odd')}), '2 3 other 4 odd',
   'deparsed binder keeps the last named pair and preserves the array tail');
ok(!eval { $deparse_copy->(); 1 }, 'deparsed binder enforces required named parameters');

for my $request (
    [sub { 'XPerl::Meta::Signature'->text }, 'ERROR_TYPE_META_SIGNATURE_MIRROR_REQUIRED'],
    [sub { 'XPerl::Meta::Parameter'->name }, 'ERROR_TYPE_META_PARAMETER_MIRROR_REQUIRED'],
) {
    eval { $request->[0]->(); 1 };
    my $error = ${^ERROR_OBJ};
    ok($error && $error->has_diagnostic($request->[1]), $request->[1]);
}

done_testing();
