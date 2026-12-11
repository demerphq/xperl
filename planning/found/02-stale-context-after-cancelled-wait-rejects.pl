# The context a generator body sees after a later call continues a wait
# which a cancelled call left behind, when the awaited task fails.
#
# A task calls a generator, the generator awaits, and the task is cancelled
# while it waits. A later call continues the saved wait (XPerl::Task,
# GENERATORS). If the awaited task resolves, the body goes on in the
# context of the later call, as pod/perlgenerator.pod says of every call
# ("The context in which the generator is called is also the context in
# which the body continues to run"). If the awaited task fails, and the
# body catches that with eval or try, the body goes on in the context of
# the cancelled call: wantarray is wrong, and "return LIST" is evaluated
# for the wrong context.
#
# All four builds (normal at 3403c279; asan, threads, rcstack at 6b255ce0)
# print the same:
#     resolve, list then scalar: body sees scalar, the call got (last)
#     reject, list then scalar: body sees list, the call got (first)
#     reject, scalar then list: body sees scalar, the call got (last)
#     end
# Expected: the second line as the first, and the third
#     reject, scalar then list: body sees list, the call got (first,middle,last)
#
# Uses gen, await and tasks, so it is the fork's own code. Where to look:
# S_generator_reentry() in run.c throws the pending resume_exception
# before it gives the body's sub frame the context of this call
# ("frame->blk_gimme = context"), so a resume which delivers an exception
# skips the update. Read from the source; not confirmed by a patched build.
#
# Found by: fuzz.pl --plugin suspend --seed 2701320 --size 8, variant later
# (normal build, run r10), as the invariant "a generator called in scalar
# context sees list context".
#
#     ./perl -Ilib THIS-FILE
use xperl;
require XPerl::Task;

my @helpers;

# A task which another task settles a turn later.
sub settled_later ($how) {
    my ($task, $resolver) = XPerl::Task->deferred;
    push @helpers, (async sub () {
        cede;
        $how eq 'resolve' ? $resolver->resolve('value') : $resolver->reject("failed\n");
        return;
    })->();
    return $task;
}

sub context ($want) { return $want ? 'list' : defined $want ? 'scalar' : 'void' }

my $SEEN;

sub make ($how) {
    return gen {
        eval { my $waited = await settled_later($how); 1 };
        $SEEN = context(wantarray);
        return ('first', 'middle', 'last');
    };
}

# The call which is cancelled while the generator waits.
async sub first_call ($g, $context) {
    if ($context eq 'list') { my @got = $g->() }
    else                    { my $got = $g->() }
    say 'NOT REACHED';
    return;
}

async sub main () {
    for my $case ([ resolve => 'list', 'scalar' ], [ reject => 'list', 'scalar' ], [ reject => 'scalar', 'list' ]) {
        my ($how, $first, $second) = @$case;

        my $g = make($how);
        my $task = first_call($g, $first);
        cede;
        $task->cancel;

        my @got = $second eq 'list' ? $g->() : scalar $g->();
        say "$how, $first then $second: body sees $SEEN, the call got (", join(',', @got), ')';
    }
    return;
}

run(main());
say 'end';
