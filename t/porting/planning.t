#!./perl -w

# planning/ holds working notes. Release archives exclude it and a checkout
# may not have it at all, so nothing outside it may read from it or point
# readers at it. Tools may write reports there when the directory exists.
# The files allowed to name it below only exclude or describe it.

BEGIN {
    @INC = '..' if -f '../TestInit.pm';
}
use TestInit qw(T); # T is chdir to the top level
use strict;

require './t/test.pl';

find_git_or_skip('all');

my %allowed = map { $_ => 1 } qw(
    .gitignore
    AGENTS.md
    MANIFEST.SKIP
    t/porting/planning.t
);

my @found = grep { !$allowed{$_} } split /\n/,
    `git grep -l -I -E -e "(^|[^[:alnum:]_])planning/" -e "['\\"]planning['\\"]" -- . ":!planning"`;

is("@found", '', 'no file outside planning/ depends on it')
    or diag("Remove these references to planning/: @found");

done_testing();
