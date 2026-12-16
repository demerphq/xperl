#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');

    local @INC = (sub { die 'unexpected module load' });
    no warnings 'experimental::builtin';
    my $registered = 'XPerl::Meta::Sub'->can('name');
    my $mirror = builtin::meta_sub(sub { 1 });
    ::ok(!$registered, 'sub mirrors register lazily');
    ::is($mirror->name, '__ANON__', 'fully qualified builtin needs no module load');
}

use xperl;
use async;
use Config;
use builtin qw(meta_package meta_sub);
no warnings 'experimental::builtin';

package MetaSource {
    our $fetched;
    our $slot = 9;
    sub FETCH_CODE_ATTRIBUTES { ++$fetched; return 'injected' }
    sub plain :lvalue :method { $slot }
    sub declared :predicate { 1 }
    sub rebound { 2 }
    sub forward;
    sub fill;
    sub cleared { 3 }
    sub materialized_elsewhere;
    sub deleted;
    sub prototyped :prototype($$);
    use constant ANSWER => 42;
    use constant LIST => (4, 5);
    use constant REPLACED => 6;
    async sub future ($x) { return builtin::meta_sub(__SUB__); }
    multi sub pick (1) { 1 }
    multi sub pick ($other) { $other }
}

package MetaOther {
    no warnings 'once';
    *alias = \&MetaSource::plain;
}

sub MetaForeign::external { 6 }
my sub lexical { 7 }
my $anonymous = sub { 8 };
my $anonymous_other = sub { 8 };

role MetaRole { method required; method supplied { 'role' } }
class MetaClass :does(MetaRole) {
    field $x :param :reader;
    method required { 12 }
}
my $pkg = meta_package('MetaSource');

my $plain = $pkg->sub('plain');
is($plain->name, 'plain', 'short name');
is($plain->package, 'MetaSource', 'own package');
is($plain->fullname, 'MetaSource::plain', 'qualified name');
ok($plain->is_lvalue && !$plain->is_method && $plain->has_body, 'ordinary attributed sub');
is(join(' ', $plain->attributes), 'lvalue method', 'core attributes');
is(scalar($plain->attributes), 2, 'scalar attributes counts core attributes');
ok(!$MetaSource::fetched, 'attribute enumeration skips custom hooks');
is($plain->code, \&MetaSource::plain, 'code is the retained CV');
ok($plain == meta_sub(\&MetaSource::plain), 'same CV identity');
ok($plain != $pkg, 'different mirror types compare unequal');
ok($plain eq 'XPerl::Meta::Sub(MetaSource::plain)', 'string equality compares its description');
ok(meta_package('MetaOther')->sub('alias') == $plain, 'an import shares its CV');
is(meta_package('MetaOther')->sub('alias')->package, 'MetaSource', 'alias keeps sub name origin');
is(meta_sub(\&MetaForeign::external)->package, 'MetaForeign', 'name follows fully qualified declaration');
ok(meta_sub(\&lexical)->is_lexical, 'lexical declaration');
is(meta_sub(\&lexical)->name, 'lexical', 'lexical sub name');
ok(meta_sub($anonymous)->is_anon, 'anonymous declaration');
ok(meta_sub($anonymous) != meta_sub($anonymous_other), 'distinct anonymous CVs');
ok(meta_sub($anonymous) eq meta_sub($anonymous_other), 'anonymous descriptions can be equal');

ok($pkg->sub('declared')->is_predicate, 'predicate declaration flag');
is(join(' ', $pkg->sub('declared')->attributes), 'predicate', 'predicate attribute');
ok($pkg->sub('pick')->is_multi, 'multisub flag');
ok(meta_package('MetaClass')->sub('required')->is_method, 'method declaration flag');
my $required = meta_package('MetaRole')->sub('required');
ok($required->is_method && !$required->has_body, 'role requirement is a method stub');
is(meta_package('MetaClass')->sub('supplied')->package, 'MetaRole', 'composed method reports its origin');
my $reader = meta_package('MetaClass')->sub('x');
ok($reader->is_xs && $reader->is_method && $reader->has_body, 'generated XS accessor');
ok(!defined($reader->line), 'XS body has no statement line');
ok(meta_sub(\&builtin::meta_package)->is_xs, 'ordinary XS');
ok(!defined($pkg->sub('missing')), 'missing binding is absent');
ok(!exists $MetaSource::{missing}, 'lookup does not create missing globs');

package MetaSort { sub z {} sub a; use constant b => 4 }
my $sorted = meta_package('MetaSort');
my $before_compact = ref \$MetaSort::{a};
keys %MetaSort::;
scalar each %MetaSort::;
my @listed = $sorted->subs;
is(join(' ', map { $_->name } @listed), 'a b z', 'sub mirrors sorted by binding name');
is(scalar($sorted->subs), scalar(@listed), 'scalar subs counts code bindings');
is(scalar(meta_package('MetaSort')->sub('a')->attributes), 0, 'scalar attributes can return zero');
is(ref \$MetaSort::{a}, $before_compact, 'sub enumeration leaves declarations compact');
my @remaining;
while (my ($key) = each %MetaSort::) { push @remaining, $key }
is(scalar(@remaining), scalar(keys %MetaSort::) - 1, 'sub enumeration leaves the iterator in place');

package MetaTied { sub retained { 5 } }
package MetaTie {
    sub TIEHASH { bless {}, shift }
    sub FETCH { die 'unexpected fetch from tied stash' }
}
tie %MetaTied::, 'MetaTie';
my $tied = meta_package('MetaTied');
is($tied->sub('retained')->code->(), 5, 'sub lookup reads own slots without invoking tie');
my @tied_subs = $tied->subs;
is(scalar($tied->subs), scalar(@tied_subs), 'scalar and list subs agree for a tied stash');
is(join(' ', map { $_->name } @tied_subs), 'retained', 'list subs reads own entries of tied stash');
untie %MetaTied::;

my $forward = $pkg->sub('forward');
my $forward_copy = $pkg->sub('forward');
ok($forward == $forward_copy && !$forward->has_body, 'compact forward declaration identity');
is($forward->prototype, undef, 'unprototyped forward declaration');
is($pkg->sub('prototyped')->prototype, '$$', 'compact prototype is available');
my $compact_stub = $forward->code;
is(ref($compact_stub), 'CODE', 'forward handle materializes the original compact stub');
ok($forward == meta_sub($compact_stub), 'materialized mirror shares its CV identity');
ok($forward == $forward_copy, 'earlier compact mirrors share retained binding identity');

my $answer = $pkg->sub('ANSWER');
is(ref \$MetaSource::{ANSWER}, 'REF', 'sub lookup leaves scalar constant compact');
ok($answer->is_constant && $answer->has_body, 'compact scalar constant facts');
is($answer->prototype, '', 'empty constant prototype');
my $answer_code = $pkg->symbol('&ANSWER');
ok($answer == meta_sub($answer_code), 'verified external upgrade shares original identity');
is($answer->code->(), 42, 'verified upgrade gives original constant');
my $list = $pkg->sub('LIST');
ok($list->is_constant, 'compact list constant');
my $list_code = $pkg->symbol('&LIST');
is(join(' ', $list->code->()), '4 5', 'externally upgraded list constant keeps its original value');
ok($list == meta_sub($list_code), 'verified list upgrade shares original identity');

my $replaced_constant = $pkg->sub('REPLACED');
my $old_constant = $pkg->symbol('&REPLACED');
{
    no strict 'refs';
    no warnings 'redefine';
    *{'MetaSource::REPLACED'} = sub :prototype() { 33 };
}
is($old_constant->(), 6, 'external handle retains old constant');
is($pkg->sub('REPLACED')->code->(), 33, 'original slot now holds replacement CV');
eval { $replaced_constant->code; 1 };
ok(${^ERROR_OBJ}->has_diagnostic('ERROR_VALUE_META_SUB_STALE_BINDING'),
   'preserving the slot alone cannot establish constant continuity');

my $unverifiable = $pkg->sub('materialized_elsewhere');
my $unverifiable_code = $pkg->symbol('&materialized_elsewhere');
ok($unverifiable != meta_sub($unverifiable_code), 'placeholder-only snapshot cannot identify an external upgrade');
eval { $unverifiable->code; 1 };
ok(${^ERROR_OBJ}->has_diagnostic('ERROR_VALUE_META_SUB_STALE_BINDING'),
   'requesting an unverifiable handle throws a stale-binding diagnostic');
my $deleted = $pkg->sub('deleted');
delete $MetaSource::{deleted};
eval 'sub MetaSource::deleted; 1' or die $@;
ok($deleted != $pkg->sub('deleted'), 'replacement compact entry has different identity');
eval { $deleted->code; 1 };
ok(${^ERROR_OBJ}->has_diagnostic('ERROR_VALUE_META_SUB_STALE_BINDING'),
   'code does not revive or return a replacement compact binding');

my $old = $pkg->sub('rebound');
{
    no warnings 'redefine';
    local *MetaSource::rebound = sub { 23 };
    is($pkg->sub('rebound')->code->(), 23, 'current binding can change');
    is($old->code->(), 2, 'old sub mirror retains original body');
}
my $fill = meta_sub(\&MetaSource::fill);
ok(!$fill->has_body, 'ordinary forward CV has no body');
eval 'sub MetaSource::fill { 10 }; 1' or die $@;
ok($fill->has_body && $fill->code->() == 10, 'refill makes a body visible on the same CV');
my $cleared = meta_sub(\&MetaSource::cleared);
undef &MetaSource::cleared;
ok(!$cleared->has_body, 'undef clears the retained CV in place');

my $async = $pkg->sub('future');
ok($async->is_async && !$async->is_xs && $async->has_body, 'async metadata follows Perl body');
ok(defined($async->line), 'async body supplies a source line');
my $async_factory = $async->code;
{
    no warnings 'redefine';
    local *MetaSource::future = sub { 'replacement' };
    my $body = run($async_factory->(4));
    is($body->name, 'future', 'body and factory have the same name');
    ok($async != $body, 'async body and factory have distinct CV identities');
    ok($async == meta_sub($async_factory), 'retained factory identity survives rebound name');
    is($async->line, $body->line, 'async factory reports body location');
}

my $line = __LINE__ + 3;
sub multiline
{
    return 17;
}
is(meta_sub(\&multiline)->line, $line, 'line is the first executable statement');
sub empty {}
is(meta_sub(\&empty)->line, undef, 'empty sub has no executable statement');
my $mapped = eval <<'CODE';
#line 41 "meta-declaration.pl"
sub ($arg) {
#line 80 "meta-statement.pl"
    return $arg;
}
CODE
die $@ unless $mapped;
my $location = meta_sub($mapped);
is($location->file, 'meta-statement.pl', 'file uses the first statement cop');
is($location->line, 80, 'line skips signature prologue and respects #line');

SKIP: {
    skip('threads required', 3) unless $Config{useithreads};
    require threads;
    my $copy = threads->create(sub {
        return [$old->code->(),
                $forward == meta_sub($compact_stub),
                $answer == meta_sub($answer_code)];
    })->join;
    is(join(' ', @$copy), '2 1 1', 'clone preserves retained and compact CV identities');
    is($old->code->(), 2, 'original mirror still owns its CV');
    is($answer->code, $answer_code, 'clone leaves original compact identity available');
}

for my $test (
    [sub { meta_sub('MetaSource::plain') }, 'ERROR_TYPE_META_SUB_ARGUMENT_INVALID'],
    [sub { 'XPerl::Meta::Sub'->name }, 'ERROR_TYPE_META_SUB_MIRROR_REQUIRED'],
    [sub { $pkg->sub(undef) }, 'ERROR_VALUE_META_SUB_NAME_INVALID'],
) {
    eval { $test->[0]->(); 1 };
    my $error = ${^ERROR_OBJ};
    ok($error && $error->has_diagnostic($test->[1]), $test->[1]);
}

done_testing();
