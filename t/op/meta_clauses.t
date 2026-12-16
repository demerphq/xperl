#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use xperl;
use async;
use builtin qw(meta_package meta_sub);
use Config;
no warnings 'experimental::builtin';

BEGIN {
    local @INC = (sub { die 'unexpected module load' });
    multi sub bootstrap_clause ($value) { $value }
    is(scalar(builtin::meta_sub(\&bootstrap_clause)->clauses), 1,
       'clause inspection does not load a module');
}

class ClauseShape { field $one :param }
my $pin = 2;
my $guard_runs = 0;
multi sub shapes () { 'empty' }
multi sub shapes (1) { 'literal' }
multi sub shapes (['pair', $z, $a] if ++$guard_runs && $z > 0) { 'array' }
multi sub shapes ({ first => $take, %rest }) { 'hash' }
multi sub shapes (ClauseShape { '$one' => $item }) { 'class' }
multi sub shapes (^$pin, $tail, @later) { 'open' }
multi sub shapes (/(?<z>z)(?<a>a)/, $after) { 'regex' }
multi sub shapes ($item, $next, $more, ...) { 'ellipsis' }
multi sub cloned_regex (/(?<z>z)(?<a>a)/) { $z . $a }
sub not_multi ($item) { $item }

class ClauseAsync {
    async multi method run (1, $value) { $value }
    async multi method run ($plain, ...) { $plain }
}

my $sub = meta_sub(\&shapes);
my @clauses = $sub->clauses;
is(scalar($sub->clauses), 8, 'scalar clauses returns the size of the source list');
is(join(' ', map { $_->index } @clauses), '0 1 2 3 4 5 6 7',
   'source clauses keep their zero-based declaration order');
is(ref($clauses[0]), 'XPerl::Meta::Clause', 'clause mirror type');
ok($clauses[0]->sub == $sub, 'clause returns the retained Sub');
is($clauses[0]->file, __FILE__, 'header reports source file');
for my $i (1 .. $#clauses) {
    cmp_ok($clauses[$i]->line, '>', $clauses[$i-1]->line, 'header has its own source line');
}
is(join('', map { $_->has_guard ? 1 : 0 } @clauses), '00100000', 'guard presence follows source');
is($guard_runs, 0, 'inspection leaves guards and bodies unevaluated');
ok(!$INC{'B/Deparse.pm'}, 'clauses are available without the deparser');
is(join(' ', map { $_->min_args // 'unknown' } @clauses), '0 1 1 1 1 2 2 3',
   'bounds count argument patterns, including each nested shape as one');
is(join(' ', map { $_->max_args // 'open' } @clauses), '0 1 1 1 1 open 2 open',
   'slurpy and ellipsis leave the maximum open');
is(scalar($clauses[0]->bindings), 0, 'empty head has no bindings');
is(scalar($clauses[1]->bindings), 0, 'literal does not bind');
is(join(' ', $clauses[2]->bindings), '$a $z', 'array bindings are sorted by name');
is(join(' ', $clauses[3]->bindings), '$take %rest', 'hash value and slurpy bindings');
is(join(' ', $clauses[4]->bindings), '$item', 'class field binding');
is(join(' ', $clauses[5]->bindings), '$tail @later', 'pinned variable is absent and slurpy capture is present');
is(join(' ', $clauses[6]->bindings), '$a $after $z', 'regex and ordinary bindings share name order');
is(scalar($clauses[6]->bindings), 3, 'scalar bindings returns count');
is(join(' ', $clauses[7]->bindings), '$item $more $next', 'ellipsis does not bind');
is(shapes(['pair', 1, 2]), 'array', 'ordinary call still runs the guard');
is($guard_runs, 1, 'guard ran exactly once during dispatch');
is(shapes(ClauseShape->new(one => 3)), 'class', 'class pattern still dispatches');
is(shapes(2, 1, 5), 'open', 'slurpy head still dispatches');
is(shapes('za', 'tail'), 'regex', 'regex still dispatches');

my $async = meta_package('ClauseAsync')->method('run')->sub;
my @async = $async->clauses;
is(scalar(@async), 2, 'async multi method binding exposes its clauses');
ok($async[0]->sub == $async && $async == meta_sub(\&ClauseAsync::run),
   'async clauses retain the public factory');
is(join(' ', map { $_->min_args } @async), '2 1', 'async method arity omits the invocant');
is($async[1]->max_args, undef, 'async method open bound');
is(run(ClauseAsync->new->run(1, 3)), 3, 'async factory dispatch still works');
is(scalar(meta_sub(\&not_multi)->clauses), 0, 'ordinary sub has an empty clause list');
is(scalar(meta_sub(\&builtin::meta_package)->clauses), 0, 'XS sub has an empty clause list');

my @fresh = $sub->clauses;
ok($clauses[2] == $fresh[2] && $clauses[2] != $fresh[3], 'clause equality keeps subject, index and facts');
ok($clauses[2] != $sub, 'different mirror types compare unequal');
my $saved = $clauses[2];
my $old_line = $saved->line;
undef &shapes;
is(scalar($sub->clauses), 0, 'live Sub reports no clauses after its body is cleared');
is($saved->line, $old_line, 'retained clause keeps header location after body removal');
is(join(' ', $saved->bindings), '$a $z', 'retained clause keeps bindings after body removal');
eval q{
    multi sub shapes (1) { 'one' }
    multi sub shapes (2) { 'two' }
    multi sub shapes ($changed, $more) { 'replacement' }
    1;
} or die $@;
ok($sub == meta_sub(\&shapes), 'replacement uses the same CV');
my @replacement = $sub->clauses;
ok($saved != $replacement[2] && $saved->sub == $replacement[2]->sub,
   'different copied facts distinguish clauses of the same Sub at the same index');

sub install_stable ($result) {
    my $source = qq{\n#line 100 "stable-multisub.pl"\nmulti sub stable (\$x) { $result }\n1;};
    eval $source or die $@;
}
install_stable(1);
my ($prior) = meta_sub(\&stable)->clauses;
undef &stable;
install_stable(2);
my ($same_facts) = meta_sub(\&stable)->clauses;
ok($same_facts == $prior, 'the same copied facts and CV compare equal after a body change');
is(stable(42), 2, 'new body is callable through the same subject');

SKIP: {
    skip('threads required', 4) unless $Config{useithreads};
    require threads;
    my $copy = threads->create(sub {
        return [$saved->line, join(' ', $saved->bindings),
                $replacement[2] == ($sub->clauses)[2] && $async[0] == ($async->clauses)[0],
                join(' ', (meta_sub(\&cloned_regex)->clauses)[0]->bindings)];
    })->join;
    is($copy->[0], $old_line, 'cloned clause keeps its copied location');
    is($copy->[1], '$a $z', 'clone keeps copied bindings after body changes');
    ok($copy->[2], 'fresh and retained clauses compare equal in the child');
    is($copy->[3], '$a $z', 'child can freshly inspect shared regex capture metadata');
}

SKIP: {
    skip('XS::APItest required', 1) unless eval { require XS::APItest; 1 };
    ok(XS::APItest::multisub_clause_arity_unknown(), 'unrecognized heads have unknown arity');
}

eval { 'XPerl::Meta::Clause'->index; 1 };
ok(${^ERROR_OBJ}->has_diagnostic('ERROR_TYPE_META_CLAUSE_MIRROR_REQUIRED'),
   'wrong Clause invocant has a structured diagnostic');

done_testing();
