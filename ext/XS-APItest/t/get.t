
# Tests for the get_*v functions.

use Test::More tests => 5;
use XS::APItest;

# XXX So far we only test get_cv.

is get_cv("utf8::encode"), \&utf8::encode, 'get_cv(utf8::encode)';

# A named sub always gets a glob, so store a code reference in the stash
# directly, as the sub-in-stash optimisation once did.
BEGIN { $::{foo} = sub { " ooof" } }
die "Test has been sabotaged: sub foo{} should not create a full glob"
    unless ref $::{foo} eq 'CODE';

my $subref = get_cv("foo");
is ref $subref, "CODE", 'got a coderef from get_cv("globless sub")';
is &$subref, " ooof", 'got the right sub';

BEGIN { $::{bar} = sub { "burr" } }
$subref = get_cv_flags("bar",GV_NOADD_NOINIT);
is ref $subref, "CODE", 'got a coderef from get_cv with GV_NOADD_NOINIT';
is &$subref, "burr", 'got the right sub';
