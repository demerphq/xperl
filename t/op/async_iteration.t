#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use xperl;
use builtin qw(refaddr weaken);
use XPerl::Exception ();

$SIG{ALRM} = sub { die "async iteration test timed out\n" };
alarm 30;

{
    my @events;
    my $generator = gen {
        yield ();
        push @events, 'before await';
        await XPerl::Task->delay(0);
        yield undef, 10;
        cede;
        yield 20;
        return 30;
    };
    my $main = async sub () {
        my $other = async sub () { push @events, 'other task' };
        my $peer = $other->();
        my @values;
        for my $value (iter($generator)) { push @values, $value }
        ok(eq_array(\@values, [undef, 10, 20]),
            'iteration relays waits and cedes without exposing scheduler values');
        ok(eq_array(\@events, ['before await', 'other task']),
            'a generator await lets another task run before its first item');
        ok($generator->completed, 'iteration runs the generator to its end and records completion');
        await $peer;
    };
    run($main->());
}

{
    my $generator = gen { yield 10, 20, 30; cede; yield 40; return };
    my $adapter = iter($generator);
    my $main = async sub () {
        my @first;
        for my $value ($adapter) { push @first, $value; last }
        ok(eq_array(\@first, [10]) && !$generator->completed,
            'last stops pulling before the next generator call');
        my @rest;
        for my $value ($adapter) { push @rest, $value }
        ok(eq_array(\@rest, [20, 30, 40]), 'a saved adapter retains surplus values after last');
    };
    run($main->());
}

{
    my @pulled;
    my $generator = gen {
        for my $value (1 .. 3) {
            await XPerl::Task->delay(0);
            push @pulled, $value;
            yield $value;
        }
        return;
    };
    my $main = async sub () {
        my (@seen, $redone);
        for my $value (iter($generator)) {
            if ($value == 1 && !$redone++) { push @seen, 'redo'; redo }
            next if $value == 2;
            push @seen, $value;
        }
        ok(eq_array(\@seen, ['redo', 1, 3]), 'next and redo retain ordinary loop control');
        ok(eq_array(\@pulled, [1, 2, 3]), 'redo does not pull another generator item');
    };
    run($main->());
}

{
    my $generator = gen {
        for my $value (1 .. 3) { await XPerl::Task->delay(0); yield $value }
        return;
    };
    my $main = async sub () {
        my @rows;
        for my ($left, $right) (iter($generator)) { push @rows, [$left, $right] }
        ok(@rows == 2 && eq_array($rows[0], [1, 2]) && eq_array($rows[1], [3, undef]),
            'multi-variable iteration can await between columns and pads its last row');
    };
    run($main->());
}

{
    package AsyncIterationItem;
    sub DESTROY { push @{$_[0]{events}}, 'destroy first' }
    package main;
    my @events;
    my $generator = gen {
        yield bless({events => \@events}, 'AsyncIterationItem');
        yield 'second';
        yield 'third';
        push @events, 'pull fourth';
        await XPerl::Task->delay(0);
        yield 'fourth';
        return;
    };
    my $main = async sub () {
        for my ($left, $right) (iter($generator)) { }
        ok(eq_array(\@events, ['destroy first', 'pull fourth']),
            'each loop variable is rebound before the next column is pulled');
    };
    run($main->());
}

{
    my ($source, $resolver) = XPerl::Task->deferred;
    my $generator = gen { yield await $source; return };
    my $adapter = iter($generator);
    my $consume = async sub () {
        my @values;
        for my $value ($adapter) { push @values, $value }
        return \@values;
    };
    my $main = async sub () {
        my $first = $consume->();
        cede;
        my $competing = $consume->();
        my $failure;
        try { await $competing }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_RELAY_BUSY'),
            'overlapping pulls retain exclusive generator ownership');
        $first->cancel;
        ok(!$source->completed && !$source->failed, 'cancelling an iteration leaves its borrowed source alive');
        my $replacement = $consume->();
        cede;
        $resolver->resolve(42);
        ok(eq_array(await $replacement, [42]), 'a replacement loop resumes the saved generator await');
    };
    run($main->());
}

{
    my $primary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my $generator = gen { await XPerl::Task->rejected($primary); return };
    my $main = async sub () {
        my $failure;
        try { for my $value (iter($generator)) { die 'unexpected item' } }
        catch ($cause, $exception) { $failure = $exception }
        is(refaddr($failure), refaddr($primary), 'a producer failure retains its canonical identity');
    };
    run($main->());
}

{
    my $main = async sub () {
        my $generator = gen { await XPerl::Task->delay(0); yield 42 };
        my $failure;
        try {
            my @sorted = sort {
                for my $value (iter($generator)) { }
                $a <=> $b;
            } (2, 1);
        }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure && $failure->has_diagnostic('ERROR_ASYNC_NATIVE_SUSPENSION_UNSUPPORTED'),
            'iteration in a native callback cannot suspend that native caller');
    };
    run($main->());
}

{
    my ($source, $resolver) = XPerl::Task->deferred;
    my $weak;
    my $generator = gen {
        my $value = {held => 'first column'};
        $weak = $value;
        weaken($weak);
        yield $value;
        undef $value;
        yield await $source;
        return;
    };
    my $adapter = iter($generator);
    my $consume = async sub () {
        my @rows;
        for my ($left, $right) ($adapter) { push @rows, [$left, $right] }
        return \@rows;
    };
    my $main = async sub () {
        my $first = $consume->();
        cede;
        ok(defined $weak, 'a partial row retains its bound first column while awaiting the second');
        $first->cancel;
        ok(!defined $weak, 'cancelling a partial row releases loop bindings');
        $resolver->resolve(42);
        my $rows = await $consume->();
        ok(@$rows == 1 && eq_array($rows->[0], [42, undef]),
            'a later loop starts a fresh row when resuming the saved source');
    };
    run($main->());
}

{
    my @source = (10, 20, 'stop');
    my $producer = sub { await XPerl::Task->delay(0); return shift @source };
    my $main = async sub () {
        my @values;
        for my $value (iter($producer, 'stop')) { push @values, $value }
        ok(eq_array(\@values, [10, 20]), 'ordinary callable producers can await during iteration');
    };
    run($main->());
}

{
    my $generator = gen { 'inner' =~ /(inner)/; cede; yield 42; return };
    my $main = async sub () {
        'outer' =~ /(outer)/;
        local $@ = 'saved error';
        for my $value (iter($generator)) {
            is($1, 'outer', 'producer regex captures do not replace consumer captures');
            is($@, 'saved error', 'a pull preserves the consumer legacy error scalar');
        }
    };
    run($main->());
}

# map and grep take their input from a producer which waits, as for does.
{
    my $waits = sub {
        return gen {
            for my $item (1 .. 4) {
                await XPerl::Task->delay(0);
                yield $item;
            }
            return 'result';
        };
    };
    my $main = async sub () {
        my @doubled = map { $_ * 2 } iter($waits->());
        ok(eq_array(\@doubled, [2, 4, 6, 8]), 'map over a generator which awaits');
        is(scalar(map { ($_, $_) } iter($waits->())), 8, 'map in scalar context');

        my @odd = grep { $_ % 2 } iter($waits->());
        ok(eq_array(\@odd, [1, 3]), 'grep over a generator which awaits');
        is(scalar(grep { $_ > 1 } iter($waits->())), 3, 'grep in scalar context');

        my @nested = map { my $outer = $_; map { "$outer$_" } iter($waits->()) }
                         iter(gen { yield 'a'; await XPerl::Task->delay(0); yield 'b'; return });
        ok(eq_array(\@nested, [qw(a1 a2 a3 a4 b1 b2 b3 b4)]), 'nested maps which both wait');

        my @around = ('before', (map { $_ } iter($waits->())), 'after');
        ok(eq_array(\@around, ['before', 1 .. 4, 'after']),
            'a map which waits inside a larger list');

        my @waited = map { await XPerl::Task->resolved($_ * 100) } iter($waits->());
        ok(eq_array(\@waited, [100, 200, 300, 400]), 'the block can wait too');

        my @queue = (1, 2, 3, 'stop');
        my @plain = map { $_ } iter(sub { await XPerl::Task->delay(0); shift @queue }, 'stop');
        ok(eq_array(\@plain, [1, 2, 3]), 'a plain code reference which waits');

        my $failing = gen { await XPerl::Task->delay(0); yield 1; die "producer failed\n" };
        my @partial = ('start');
        my $ok = eval { push @partial, map { $_ } iter($failing); 1 };
        ok(!$ok && $@ eq "producer failed\n" && "@partial" eq 'start',
            'a producer which dies ends the map with its exception');

        my $resumable = $waits->();
        my $died = !eval { my @unused = map { die "block failed\n" if $_ == 2; $_ } iter($resumable); 1 };
        ok($died && scalar($resumable->()) == 3,
            'a block which dies leaves the generator where it was');
    };
    run($main->());

    my ($source, $resolver) = XPerl::Task->deferred;
    my $shared = gen { yield await $source; yield 2; return };
    my $takeover = async sub () {
        my $first = (async sub () { my @unused = map { $_ } iter($shared) })->();
        cede;
        $first->cancel;
        my $second = (async sub () { return join ',', map { $_ } iter($shared) })->();
        cede;
        $resolver->resolve(1);
        return await $second;
    };
    is(run($takeover->()), '1,2', 'a map cancelled in the middle of a pull can be taken over');

    my $failure;
    try { my @unused = map { $_ } iter($waits->()) }
    catch ($cause, $exception) { $failure = $exception }
    ok($failure && $failure->has_diagnostic('ERROR_ASYNC_NATIVE_SUSPENSION_UNSUPPORTED'),
        'outside a task a producer still cannot wait');
}

# A loop inside a generator which a task is running pulls in the same way.
{
    my $inner = gen {
        for my $item (1 .. 3) {
            await XPerl::Task->delay(0);
            yield $item;
        }
        return;
    };
    my $outer = gen {
        for my $item (iter($inner)) { yield $item * 10 }
        return;
    };
    my $main = async sub () {
        my @values;
        for my $value (iter($outer)) { push @values, $value }
        ok(eq_array(\@values, [10, 20, 30]),
            'a loop in a generator beneath a task can pull from one which awaits');
    };
    run($main->());
}

# A pull which dies leaves nothing behind on the consumer's stack.
{
    my $failing = gen { yield 1; await XPerl::Task->delay(0); die "producer failed\n" };
    my $following = gen { yield 'a'; yield 'b'; return };
    my $main = async sub () {
        my @values = ('before',
            (map {
                my @seen;
                my $ok = eval { for my $value (iter($failing)) { push @seen, $value } 1 };
                push @seen, $ok ? 'no error' : $@ =~ s/\n//r;
                for my $value (iter($following)) { push @seen, $value }
                @seen;
            } 1),
            'after');
        ok(eq_array(\@values, ['before', 1, 'producer failed', 'a', 'b', 'after']),
            'a failed pull unwinds cleanly inside a larger expression');
    };
    run($main->());
}

# A producer which is an ordinary sub can jump to the loop it is feeding.
# The pull it was making never returns, and must not be taken to have
# left values on the stack.
for my $control (qw(next redo last)) {
    no warnings 'exiting';
    my $main = async sub () {
        my ($calls, @seen) = (0);
        my @around = ('before',
            do {
                ROW: for my $item (iter(sub {
                    ++$calls;
                    if ($calls == 2) {
                        next ROW if $control eq 'next';
                        redo ROW if $control eq 'redo';
                        last ROW;
                    }
                    return $calls > 4 ? undef : $calls;
                }, undef)) {
                    push @seen, $item;
                }
                ();
            },
            'after');
        return join ',', @seen, @around;
    };
    my $expected = $control eq 'redo' ? '1,1,before,after' : '1,before,after';
    is(run($main->()), $expected,
        "a producer which leaves with $control ends the loop without disturbing the stack");
}

alarm 0;
done_testing();
