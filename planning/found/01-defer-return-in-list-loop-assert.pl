# A return through a defer (or finally) block, from inside a foreach over
# a list, when the sub was not called in void context and returns fewer
# values than the loop still holds on the stack.
#
# Every DEBUGGING build (asan, threads, rcstack at 6b255ce0) aborts with
#     perl: inline.h:4241: Perl_cx_pushblock: Assertion `cxstack_ix <= 0
#       || CxTYPE(cx-1) == CXt_SUBST || cx->blk_oldsp >= (cx-1)->blk_oldsp' failed.
# A build without DEBUGGING (the main checkout, and /usr/bin/perl 5.38.2)
# prints what it should:
#     list: 2
#     scalar: 2
#     finally: 2
#     end
#
# No fork feature is used. pp_return shifts the returned values down over
# the loop's items (leave_adjust_stacks) before dounwind() leaves the loop,
# so the defer block's context is pushed with a stack pointer below the
# blk_oldsp of the loop context which is still beneath it. pp_return and
# invoke_defer_block_() are as in Perl blead at the merge base 19fcf8a0,
# apart from diagnostics. Not run on a DEBUGGING build of blead.
#
# Found by: fuzz.pl --plugin iter --seed 3001909 --size 3, variant alt1
# (four-build run r02, first reported for asan; threads and rcstack fail
# the same way on replay). Each of the three calls below fails alone.
#
#     /tmp/claude-0/s/333605684333/scratchpad/threads/perl THIS-FILE
use v5.36;
use feature qw(defer try);
no warnings;

sub with_defer {
    for my $v (1, 2, 3) {
        defer { 1 }
        return 2;
    }
    return 0;
}

sub with_finally {
    for my $v (1, 2, 3) {
        try { return 2 }
        catch ($e) { }
        finally { 1 }
    }
    return 0;
}

my @list = with_defer();
say "list: @list";

my $scalar = with_defer();
say "scalar: $scalar";

my @finally = with_finally();
say "finally: @finally";

say "end";
