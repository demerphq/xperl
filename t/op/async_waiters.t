#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
    skip_all_without_dynamic_extension('B');
}
use v5.40;
use async;
use Config ();
use builtin qw(weaken);
no warnings 'experimental::builtin';

for my $retain (0, 1) {
    my $source = XPerl::Task::_pending();
    my (@held, @weak);
    my $body = async sub () {
        for (1..4) {
            my @observers = map { (async sub () { await $source })->() } 1..64;
            await XPerl::Task->delay(0);
            is(scalar(grep { $_->state eq 'waiting' } @observers), scalar @observers,
                'observers suspend on their shared source');
            $_->cancel for @observers;
            if ($retain) { push @held, @observers }
            else {
                for my $task (@observers) { push @weak, $task; weaken($weak[-1]) }
            }
            cmp_ok(scalar @{$source->{waiters}}, '<=', 31,
                'cancelled observers leave only a bounded remainder');
        }
        ok(!$source->failed && !$source->completed, 'observer cancellation leaves the source pending');
        XPerl::Task::_finish($source, 2, 'done');
        return await $source;
    };
    is(run($body->()), 'done', 'the shared source remains usable');
    if ($retain) {
        ok(!grep({ !$_->failed } @held), 'externally retained observers stay cancelled');
    }
    else {
        is(scalar(grep { defined } @weak), 0, 'dropped cancelled observers are released');
    }
}

{
    my $source = XPerl::Task::_pending();
    my @seen;
    my $body = async sub () {
        my @observers = map {
            my $index = $_;
            (async sub () {
                my $value = await $source;
                push @seen, $index;
                return $value;
            })->();
        } 0..95;
        await XPerl::Task->delay(0);
        $observers[$_]->cancel for grep { $_ % 2 } 0..$#observers;
        XPerl::Task::_finish($source, 2, 'value');
        my @values;
        push @values, await $observers[$_] for grep { $_ % 2 == 0 } 0..$#observers;
        is(join(',', @values), join(',', ('value') x 48), 'live observers retain their shared result');
        return 1;
    };
    ok(run($body->()), 'compaction preserves the remaining observers');
    is(join(',', @seen), join(',', grep { $_ % 2 == 0 } 0..95), 'live observers wake in registration order');
}

{
    my $source = XPerl::Task::_pending();
    my (@all, @seen);
    srand(1729);
    my $body = async sub () {
        for (1..8) {
            for (1..32) {
                my $index = @all;
                push @all, (async sub () {
                    my $value = await $source;
                    push @seen, $index;
                    return $value;
                })->();
            }
            await XPerl::Task->delay(0);
            my @order = grep { !$all[$_]->failed } 0..$#all;
            for (my $i = $#order; $i > 0; --$i) {
                my $j = int(rand($i + 1));
                @order[$i, $j] = @order[$j, $i];
            }
            $all[$_]->cancel for grep { rand() < .7 } @order;
            my $live = grep { !$_->failed } @all;
            cmp_ok(scalar @{$source->{waiters}}, '<=', 2 * $live + 31,
                'random observer churn keeps registration storage bounded');
        }
        XPerl::Task::_finish($source, 2, 'shared');
        for my $task (@all) {
            next if $task->failed;
            is(await $task, 'shared', 'a surviving random observer receives its result');
        }
        return 1;
    };
    ok(run($body->()), 'random cancellation interleavings complete');
    is(join(',', @seen), join(',', grep { !$all[$_]->failed } 0..$#all),
        'random cancellations preserve surviving observer order');
}

SKIP: {
    skip('requires SIGUSR1', 1) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
    fresh_perl_is(<<'PERL', 'failed failed cancelled cleared', {}, 'signal cancellation during result fetch remains terminal');
use async;
no warnings 'experimental::builtin';
package SignalOnFetch {
    sub TIESCALAR { bless {}, shift }
    sub STORE { $_[0]{value} = $_[1] }
    sub FETCH {
        my ($self) = @_;
        kill 'USR1', $$ unless $self->{sent}++;
        return $self->{value};
    }
}
our ($observer, $during);
local $SIG{USR1} = sub {
    $observer->cancel("cancelled by signal\n");
    $during = $observer->state;
};
async sub produce () { await XPerl::Task->delay(0); return 'done' }
async sub observe ($source) { await $source; return 'resumed' }
async sub example () {
    my $source = produce();
    tie $source->{value}, 'SignalOnFetch';
    $observer = observe($source);
    eval { await $observer };
    return join ' ', $during // 'nosignal', $observer->state,
        $@ =~ /cancelled by signal/ ? 'cancelled' : 'unexpected',
        !exists $observer->{resume_value} && !exists $observer->{resume_error} ? 'cleared' : 'retained';
}
print run(example());
PERL
}

{
    package FalseTask;
    our @ISA = ('XPerl::Task');
    use overload bool => sub { 0 }, fallback => 1;
}
{
    my $source = FalseTask->delay(60);
    my $body = async sub () {
        my $observer = (async sub () { await $source; return 'incorrectly resumed' })->();
        await XPerl::Task->delay(0);
        is($observer->state, 'waiting', 'a false-valued task remains a real dependency');
        $source->cancel("false task cancelled\n");
        my $ok = eval { await $observer; 1 };
        ok(!$ok && $observer->failed, 'cancelling a false-valued source fails its observer');
        like("$@", qr/false task cancelled/, 'the observer retains the source failure');
        return 1;
    };
    ok(run($body->()), 'false-valued task dependencies complete normally');
}

{
    my $source = FalseTask->delay(60);
    my $body = async sub () {
        my @observers = map { (async sub () { await $source })->() } 1..64;
        await XPerl::Task->delay(0);
        $_->cancel for @observers;
        cmp_ok(scalar @{$source->{waiters}}, '<=', 31,
            'cancelled observers detach from a false-valued source');
        ok(!$source->failed, 'detaching observers leaves a false-valued source pending');
        return 1;
    };
    ok(run($body->()), 'false-valued sources support observer cleanup');
}

SKIP: {
    skip('requires SIGUSR1', 1) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
    fresh_perl_is(<<'PERL', 'released', {}, 'cancellation while queueing does not reacquire registry ownership');
use async;
use builtin qw(weaken refaddr);
no warnings 'experimental::builtin';
our ($observer, $armed);
package SignalOnQueued {
    sub TIESCALAR { bless {value => 0}, shift }
    sub STORE { $_[0]{value} = $_[1] }
    sub FETCH {
        my ($self) = @_;
        if ($main::armed) { $main::armed = 0; kill 'USR1', $$ }
        return $self->{value};
    }
}
local $SIG{USR1} = sub { $observer->cancel("cancelled while queueing\n") };
my $root = async sub () {
    my $source = XPerl::Task::_pending();
    $observer = (async sub () { await $source })->();
    await XPerl::Task->delay(0);
    my $address = refaddr($observer);
    my $weak = $observer;
    weaken($weak);
    tie $observer->{queued}, 'SignalOnQueued';
    $armed = 1;
    XPerl::Task::_finish($source, 2, 'done');
    die 'observer resumed after cancellation' unless $observer->failed;
    undef $observer;
    await XPerl::Task->delay(0);
    return !defined($weak) && !exists($XPerl::Task::SCHEDULER->{tasks}{$address});
};
print run($root->()) ? 'released' : 'retained';
PERL
}

SKIP: {
    skip('requires SIGUSR1', 1) unless $Config::Config{sig_name} =~ /\bUSR1\b/;
    fresh_perl_is(<<'PERL', 'failed done', {}, 'cancellation during dependency fetch leaves sibling delivery intact');
use async;
no warnings 'experimental::builtin';
our $observer;
package SignalOnDependency {
    sub TIESCALAR { bless {value => $_[1]}, $_[0] }
    sub FETCH {
        my ($self) = @_;
        kill 'USR1', $$ unless $self->{sent}++;
        return $self->{value};
    }
}
local $SIG{USR1} = sub { $observer->cancel("cancelled during dependency fetch\n") };
local $SIG{__WARN__} = sub { die @_ };
my $root = async sub () {
    my $source = XPerl::Task::_pending();
    $observer = (async sub () { await $source })->();
    my $sibling = (async sub () { await $source })->();
    await XPerl::Task->delay(0);
    tie $observer->{dependency}, 'SignalOnDependency', $source;
    XPerl::Task::_finish($source, 2, 'done');
    return join ' ', $observer->state, await $sibling;
};
print run($root->());
PERL
}

done_testing();
