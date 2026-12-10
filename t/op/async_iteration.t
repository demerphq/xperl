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

sub async_leaving_source ($control, $waits) {
    my $calls = 0;
    return sub {
        await XPerl::Task->delay(0) if $waits;
        if (++$calls == 2) {
            no warnings 'exiting';
            next ROW if $control eq 'next';
            redo ROW if $control eq 'redo';
            last ROW;
        }
        return $calls > 4 ? undef : $calls;
    };
}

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

# A plain sub ends when it returns an empty list.
{
    my @batches = ([1, 2], [undef], [], [99]);
    my $main = async sub () {
        my @values;
        for my $value (iter(sub { @{shift @batches} })) { push @values, $value }
        ok(eq_array(\@values, [1, 2, undef]),
            "iteration in a task ends at an empty list");
        is(scalar @batches, 1, "and stops calling the source");
    };
    run($main->());
}

{
    my $generator = gen { yield 10, 20, 30; cede; yield 40; return };
    my $main = async sub () {
        my @first;
        for my $value (iter($generator)) { push @first, $value; last }
        ok(eq_array(\@first, [10]) && !$generator->completed,
            'last stops pulling before the next generator call');
        my @rest;
        for my $value (iter($generator)) { push @rest, $value }
        ok(eq_array(\@rest, [20, 30, 40]), 'a generator retains surplus values after last');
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
    my $consume = async sub () {
        my @values;
        for my $value (iter($generator)) { push @values, $value }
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
    my $consume = async sub () {
        my @rows;
        for my ($left, $right) (iter($generator)) { push @rows, [$left, $right] }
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

# A source which the task's loop calls cannot leave for a loop outside the
# call, just as one which is called from C cannot. It gets an ordinary
# error, after which the surrounding expression carries on undisturbed.
for my $control (qw(next redo last)) {
    for my $waits (0, 1) {
        my $leaving = sub { async_leaving_source($control, $waits) };
        my $main = async sub () {
            my @seen;
            my @around = ('before',
                do { eval { ROW: for my $item (iter($leaving->(), undef)) { push @seen, $item } }; () },
                'after');
            my $error = $@ =~ s/ at .*//sr;
            my @rows = eval { ROW: for my $pass (1) { push @seen, map { $_ } iter($leaving->(), undef) } };
            my $from_map = $@ =~ s/ at .*//sr;
            my @all = eval { ROW: for my $pass (1) { my @got = iter($leaving->(), undef); push @seen, @got } };
            my $from_list = $@ =~ s/ at .*//sr;
            return join ' | ', "@seen @around", $error, $from_map, $from_list;
        };
        my $refused = qq{Label not found for "$control ROW"};
        is(run($main->()), join(' | ', '1 before after', ($refused) x 3),
            "a source cannot leave its consumer's loop with $control" . ($waits ? ' after waiting' : ''));
    }
}

# A for loop calls a source which is not a generator through the task's own
# loop, so that source can wait too.
{
    package AsyncIterCounter {
        sub CALL ($self) {
            await XPerl::Task->delay(0);
            return ++$self->{n} > 3 ? undef : $self->{n};
        }
    }

    my $main = async sub () {
        my (@events, @got);
        my $peer = (async sub () { for (1 .. 3) { push @events, 'peer'; cede } })->();

        my $n = 0;
        for my $x (iter(sub { await XPerl::Task->delay(0); ++$n > 3 ? undef : $n }, undef)) {
            push @got, $x;
            push @events, "item $x";
        }
        ok(eq_array(\@got, [1, 2, 3]), 'a closure which awaits is a source for a loop in a task');
        ok((grep { $_ eq 'peer' } @events[0 .. $#events - 1]) > 0,
            'and other tasks run while it waits');
        await $peer;

        my $m = 0;
        my $it;
        $it = iterator->new(sub {
            await XPerl::Task->delay(0);
            if (++$m > 3) { $it->set_state(iterator::COMPLETED); return }
            return ($m, -$m);
        });
        @got = ();
        for my $x (iter($it)) { push @got, $x }
        ok(eq_array(\@got, [1, -1, 2, -2, 3, -3]), 'so is an iterator which awaits');

        @got = ();
        for my $x (iter(bless({ n => 0 }, 'AsyncIterCounter'), undef)) { push @got, $x }
        ok(eq_array(\@got, [1, 2, 3]), 'and an object whose CALL method awaits');

        $n = 0;
        @got = ();
        for my ($x, $y) (iter(sub { await XPerl::Task->delay(0); ++$n > 5 ? undef : $n }, undef)) {
            push @got, "$x:" . ($y // 'undef');
        }
        ok(eq_array(\@got, ['1:2', '3:4', '5:undef']), 'a loop over several variables waits between them');

        $n = 0;
        @got = ();
        my $died = !eval {
            for my $x (iter(sub { await XPerl::Task->delay(0); die "source died\n" if ++$n > 2; $n }, undef)) {
                push @got, $x;
            }
            1;
        };
        ok($died && $@ eq "source died\n" && eq_array(\@got, [1, 2]),
            'a source which dies after waiting ends the loop with its exception');

        # Inside a native callback the task's loop cannot make the call.
        $n = 0;
        @got = ();
        my @sorted = sort {
            for my $x (iter(sub { ++$n > 2 ? undef : $n }, undef)) { push @got, $x }
            $a <=> $b
        } 2, 1;
        ok(eq_array(\@got, [1, 2]) && eq_array(\@sorted, [1, 2]),
            'a loop inside a sort block in a task calls its source directly');
    };
    run($main->());
}

# A CALL method which replaces its invocant, beneath a task.
{
    package AsyncIterVanishing {
        sub CALL { my $n = ++$_[0]{n}; $_[0] = undef if $n == 2; return $n }
    }
    my $main = async sub () {
        my @got;
        my $died = !eval {
            for my $x (iter(bless({ n => 0 }, 'AsyncIterVanishing'), 5)) { push @got, $x }
            1;
        };
        ok($died && $@ =~ /Can't call method "CALL" on an undefined value/ && eq_array(\@got, [1, 2]),
            'a CALL method which undefines its invocant gets an ordinary error in a task');
    };
    run($main->());
}

# Nor can it leave without a label, whichever variable the pull was for.
for my $at (1, 2, 3) {
    my $main = async sub () {
        my ($calls, @seen) = (0);
        no warnings 'exiting';
        my $ok = eval {
            for my ($x, $y) (iter(sub {
                next if ++$calls == $at;
                return $calls > 6 ? undef : $calls;
            }, undef)) {
                push @seen, "$x:" . ($y // 'undef');
            }
            1;
        };
        return join ' ', $ok ? 'no error' : $@ =~ s/ at .*//sr, @seen;
    };
    my $expected = q{Can't "next" outside a loop block};
    $expected .= ' 1:2' if $at == 3;
    is(run($main->()), $expected,
        "a source cannot leave at call $at of a loop over two variables");
}

# map and grep have the task's loop run a source which is not a generator,
# as a for loop does, so that it can wait.
{
    package AsyncMapCounter {
        sub CALL ($self) {
            await XPerl::Task->delay(0);
            return ++$self->{n} > 3 ? undef : $self->{n};
        }
    }

    my $main = async sub () {
        my @events;
        my $peer = (async sub () { for (1 .. 3) { push @events, 'peer'; cede } })->();

        my $m = 0;
        my $it;
        $it = iterator->new(sub {
            await XPerl::Task->delay(0);
            if (++$m > 3) { $it->set_state(iterator::COMPLETED); return }
            return ($m, -$m);
        });
        my @got = map { push @events, "item $_"; $_ * 2 } iter($it);
        ok(eq_array(\@got, [2, -2, 4, -4, 6, -6]), 'map over an iterator which awaits');

        $m = 0;
        $it = iterator->new(sub {
            await XPerl::Task->delay(0);
            return $m if ++$m <= 2;
            $it->set_state(iterator::COMPLETED);
            return 'result';
        });
        @got = iter($it);
        ok(eq_array(\@got, [1, 2]), 'what one returns as it ends is not an item in a task either');
        is(scalar($it->result), 'result', 'but its result');

        for my $at (1, 2) {
            my $calls = 0;
            $it = iterator->new(sub {
                die "source died\n" if ++$calls == $at;
                await XPerl::Task->delay(0);
                die "source died\n" if $calls == 2;
                return $calls;
            });
            my $ok = eval { @got = iter($it); 1 };
            ok(!$ok && $@ eq "source died\n", "an iterator which dies on call $at ends the list with its exception");
            ok($it->failed, '... and has failed');
        }

        # One which is abandoned as it waits has not.
        $it = iterator->new(sub { await XPerl::Task->delay(5) });
        my $task = (async sub () { my @items = iter($it) })->();
        await XPerl::Task->delay(0);
        $task->cancel;
        eval { await $task };
        ok($it->running, 'one whose task is cancelled as it waits has not failed');
        ok((grep { $_ eq 'peer' } @events[0 .. $#events - 1]) > 0,
            'and other tasks run while it waits');
        await $peer;

        @got = grep { $_ != 2 } iter(bless({ n => 0 }, 'AsyncMapCounter'), undef);
        ok(eq_array(\@got, [1, 3]), 'grep over an object whose CALL method awaits');

        my $n = 0;
        my $shared = sub { await XPerl::Task->delay(0); ++$n > 6 ? undef : $n };
        @got = ();
        for my $x (iter($shared, undef)) { push @got, $x; last if $x == 2 }
        push @got, map { $_ * 10 } iter($shared, undef);
        ok(eq_array(\@got, [1, 2, 30, 40, 50, 60]), 'a loop and a map take turns at a source which awaits');

        $n = 0;
        @got = ();
        my $died = !eval {
            @got = map { $_ } iter(sub { await XPerl::Task->delay(0); die "source died\n" if ++$n > 2; $n }, undef);
            1;
        };
        ok($died && $@ eq "source died\n", 'a source which dies after waiting ends the map with its exception');

        $n = 0;
        @got = ();
        no warnings 'exiting';
        OUTER: for my $pass (1, 2) {
            push @got, "pass $pass";
            push @got, eval { map { $_ } iter(sub { next OUTER if ++$n == 2; $n > 4 ? undef : $n }, undef) };
        }
        ok(eq_array(\@got, ['pass 1', 'pass 2', 3, 4]),
            'a source in a task cannot leave for a loop around the map');
    };
    run($main->());
}

# A glob source can wait too.
{
    our $glob_calls = 0;
    sub async_glob_source { await XPerl::Task->delay(0); return ++$glob_calls > 3 ? undef : $glob_calls }

    my $main = async sub () {
        my @by_for;
        for my $x (iter(*async_glob_source, undef)) { push @by_for, $x }
        $glob_calls = 0;
        my @by_map = map { $_ } iter(*async_glob_source, undef);
        ok(eq_array(\@by_for, [1, 2, 3]) && eq_array(\@by_map, [1, 2, 3]),
            'for and map over a glob whose sub awaits');
    };
    run($main->());
}

# Whatever else is given the items collects them first, and can wait while
# it does.
{
    my $countdown = sub ($from) {
        gen {
            for my $n (reverse 1 .. $from) { await XPerl::Task->delay(0); yield $n, -$n }
            return 'result';
        };
    };
    package AsyncListCounter {
        sub CALL ($self) {
            await XPerl::Task->delay(0);
            return ++$self->{n} > 3 ? undef : $self->{n};
        }
    }

    my $main = async sub () {
        my @events;
        my $peer = (async sub () { for (1 .. 3) { push @events, 'peer'; cede } })->();

        my @all = ('before', iter($countdown->(2)), 'after');
        push @events, 'collected';
        ok(eq_array(\@all, ['before', 2, -2, 1, -1, 'after']),
            'a list assignment collects from a generator which awaits');
        ok((grep { $_ eq 'peer' } @events[0 .. $#events - 1]) > 0,
            'and other tasks run while it waits');
        await $peer;

        my $g = $countdown->(3);
        my ($x, $y, $z) = iter($g);
        ok(eq_array([$x, $y, $z], [3, -3, 2]), 'a list of scalars takes what it needs from one');
        my @rest = iter($g);
        ok(eq_array(\@rest, [-2, 1, -1]), 'and leaves the rest of a yield for the next consumer');

        push @all, iter($countdown->(1));
        ok(eq_array([@all[-3 .. -1]], ['after', 1, -1]), 'push collects from one');

        my @mapped = map { "<$_>" } iter($countdown->(1)), 'x', iter($countdown->(1));
        ok(eq_array(\@mapped, ['<1>', '<-1>', '<x>', '<1>', '<-1>']),
            'map over a longer list collects from each');
        is(join(',', reverse iter($countdown->(2))), '-1,1,-2,2', 'so does reverse');
        is(join(',', sort { $a <=> $b } iter($countdown->(2))), '-2,-1,1,2', 'and sort');
        is(scalar(() = iter($countdown->(3))), 6, 'and a count of an empty list');
        is(join(',', 'a', iter(gen { await XPerl::Task->delay(0); return 'none' }), 'b'), 'a,b',
            'a generator which waits and yields nothing adds nothing');

        my $n = 0;
        @all = iter(sub { await XPerl::Task->delay(0); ++$n > 3 ? () : ($n, $n * 10) });
        ok(eq_array(\@all, [1, 10, 2, 20, 3, 30]), 'a plain sub which awaits can be collected');

        @all = iter(bless({ n => 0 }, 'AsyncListCounter'), undef);
        ok(eq_array(\@all, [1, 2, 3]), 'and an object whose CALL method awaits');

        $n = 0;
        @all = ('kept');
        my $died = !eval {
            @all = (1, 2, iter(sub { await XPerl::Task->delay(0); die "source died\n" if ++$n > 2; $n }));
            1;
        };
        ok($died && $@ eq "source died\n" && eq_array(\@all, ['kept']),
            'a source which dies after waiting abandons the list');

        my $nested = gen { yield $_ for iter($countdown->(2)); return };
        @all = iter($nested);
        ok(eq_array(\@all, [2, -2, 1, -1]), 'one generator can loop over another which waits');

        my $by_reference = eval { [&{ \&builtin::iter }($countdown->(1))] };
        like($@, qr/Cannot suspend|waiting for a task|await/i, 'a call by reference cannot wait');

        require XPerl::Task::Channel;
        my $channel = XPerl::Task::Channel->new(1);
        my $producer = (async sub () {
            await $channel->send($_) for 1 .. 4;
            $channel->close;
        })->();
        @all = iter($channel);
        ok(eq_array(\@all, [1, 2, 3, 4]), 'a channel can be collected until it closes');
        await $producer;
    };
    run($main->());

    # A task which is dropped in the middle of its list lets go of it.
    my $freed = 0;
    package AsyncListGuard { sub DESTROY { $freed++ } }
    my $waiting = async sub () {
        my @all = (bless([], 'AsyncListGuard'), iter(gen {
            yield bless([], 'AsyncListGuard');
            await XPerl::Task->delay(5);
        }));
    };
    run((async sub () {
        my $task = $waiting->();
        await XPerl::Task->delay(0);
        $task->cancel;
        eval { await $task };
    })->());
    is($freed, 2, 'a cancelled task releases the items it had collected');
}

alarm 0;
done_testing();
