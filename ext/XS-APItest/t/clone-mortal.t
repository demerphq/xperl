#!perl
use strict;
use warnings;
use Config;
require '../../t/test.pl';

skip_all('requires ithreads') unless $Config{useithreads};
skip_all_without_dynamic_extension('B');
skip_all_without_dynamic_extension('threads');
plan(2);

my $setup = <<'PERL';
use strict;
use warnings;
use B ();
use XS::APItest ();

our %retained;
sub temporary_flag {
    my (undef, $value) = B::svref_2object(\%retained)->ARRAY;
    return ($value->FLAGS & B::SVs_TEMP()) ? 1 : 0;
}
PERL

fresh_perl_is($setup . <<'PERL', '1 0', {}, 'a cloned scalar belongs only to its own temporary stack');
use threads ();

# The XS store returns its stored SV as a mortal. Keep the expression open
# so that the parent's temporary stack owns it while the thread is cloned.
my @observed = (
    XS::APItest::Hash::store(\%retained, 'value', 42),
    temporary_flag(),
    threads->create(sub { temporary_flag() })->join(),
);
print join ' ', @observed[1, 2];
PERL

# clone_with_stack() destroys the original interpreter and carries on in
# the copy. threads keeps its shared state in memory owned by the original,
# so it must not be loaded here: the copy would read that memory after it
# is freed, when its own destruction calls the threads hook.
fresh_perl_is($setup . <<'PERL', '1 1', {}, 'copying the temporary stack preserves its scalar ownership');
my @observed = (
    XS::APItest::Hash::store(\%retained, 'value', 42),
    temporary_flag(),
    do { XS::APItest::clone_with_stack(); temporary_flag() },
);
print join ' ', @observed[1, 2];
PERL
