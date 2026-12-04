#!./perl

# An exception thrown through an XSUB's callback inside a generator or an
# async sub, and caught there. On builds with a reference-counted stack a
# catch like this once left the stack marked as still inside the XSUB, so
# the next op that needed a counted stack failed an assertion.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('XS::APItest');
}

use strict;
use warnings;
use feature 'try';
no warnings 'experimental::try';
no warnings 'experimental::builtin';
use async;
use generator;
use XS::APItest ();

# Die inside Perl code that an XSUB calls, so the exception leaves
# through the XSUB.
sub through_xsub {
    my ($message) = @_;
    XS::APItest::call_sv(sub { die $message }, XS::APItest::G_SCALAR());
}

# Catch exceptions every way, before and after a suspension. Pushing
# onto a list after each catch needs a counted stack.
sub catch_all {
    my ($round, $seen) = @_;
    try { through_xsub("try $round\n") } catch ($e) { push @$seen, $e }
    eval { through_xsub("eval $round\n") };
    push @$seen, $@;
    eval { die "plain $round\n" };
    push @$seen, $@;
    return;
}

my @expected = map { ("try $_\n", "eval $_\n", "plain $_\n") } 1, 2;

{
    my $generator = gen {
        my @seen;
        for my $round (1, 2) {
            catch_all($round, \@seen);
            try { through_xsub("inline $round\n") } catch ($e) {
                push @seen, $e;
            }
            yield scalar @seen;
        }
        yield join '', @seen;
    };
    is(join(',', $generator->(), $generator->()), '4,8',
        'a generator keeps running after catching exceptions from an XSUB');
    is(($generator->())[0],
        join('', map { ("try $_\n", "eval $_\n", "plain $_\n", "inline $_\n") } 1, 2),
        'it caught each exception once');
}

{
    my $task = async sub () {
        my @seen;
        for my $round (1, 2) {
            catch_all($round, \@seen);
            await XPerl::Task->delay(0);
        }
        return join '', @seen;
    };
    is(run($task->()), join('', @expected),
        'an async sub keeps running after catching exceptions from an XSUB');
}

{
    # The catch is in the async sub's own frame, which only its own loop
    # can restart.
    my $task = async sub () {
        my @seen;
        for my $round (1, 2) {
            try { through_xsub("own $round\n") } catch ($e) { push @seen, $e }
            await XPerl::Task->delay(0);
            push @seen, "after $round\n";
        }
        return join '', @seen;
    };
    is(run($task->()), "own 1\nafter 1\nown 2\nafter 2\n",
        'an async sub restarts its own catch after an XSUB exception');
}

done_testing();
