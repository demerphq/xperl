#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use v5.40;
use strict;
use warnings;
use async;
use builtin qw(refaddr);
use XPerl::Exception ();
use XPerl::Task ();
no warnings 'experimental::builtin';

# Handing a result to its waiters can fail partway if Perl code runs in
# the middle of it. The scheduler core runs none there, except to read a
# tied task field, so these tests tie one and check that a run which loses
# a waiter that way reports it rather than waiting forever.

{
    package FailOnSecondFetch;

    sub TIESCALAR {
        my ($class, $failure) = @_;
        return bless {failure => $failure, value => undef, fetches => 0}, $class;
    }

    sub STORE { $_[0]{value} = $_[1] }

    sub FETCH {
        my ($self) = @_;
        die $self->{failure} if ++$self->{fetches} == 2;
        return $self->{value};
    }
}

async sub fail_normally () {
    die "ordinary task failure\n";
}

async sub catch_normal_failure () {
    my $ok = eval { await fail_normally(); 1 };
    ok(!$ok, 'an ordinary task exception remains catchable');
    like($@, qr/ordinary task failure/,
        'the caught task exception retains its original message');
    isa_ok(${^ERROR_OBJ}, 'XPerl::Exception',
        'the caught task exception remains canonical');
    return await XPerl::Task->resolved('recovered');
}

is(run(catch_normal_failure()), 'recovered',
    'a caught user failure does not poison the task driver');

{
    my ($root, $source, $first, $second);
    my $failure = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $cancel_error = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');

    my $observe_failure = async sub ($task) {
        my $ok = eval { await $task; 1 };
        return $ok ? 'source succeeded' : 'source failed';
    };
    my $cancel_with_tied_fetch = async sub () {
        $source = XPerl::Task->delay(1000);
        XPerl::Task::_has_error($source) or XPerl::Task::_set_error($source, undef);
        tie ${\ XPerl::Task::_get_error($source)}, 'FailOnSecondFetch', $failure;
        $first = $observe_failure->($source);
        $second = $observe_failure->($source);
        await XPerl::Task->delay(0);

        is(scalar(grep { defined } @{XPerl::Task::_get_waiters($source)}), 2,
            'both observers wait before the tied fetch failure');
        my $ok = eval { $source->cancel($cancel_error); 1 };
        my $caught = ${^ERROR_OBJ} // $@;
        ok(!$ok, 'the caller catches the interrupted waiter handoff');
        is(refaddr($caught), refaddr($failure),
            'the caller receives the tied fetch exception');
        return 'root caught the cancellation failure';
    };
    $root = $cancel_with_tied_fetch->();

    my $ok = eval { run($root); 1 };
    my $error = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'run reports a lost live waiter handoff');
    is(refaddr($error), refaddr($failure),
        'run retains the original tied fetch exception');
    is($source->state, 'failed', 'the source remains terminal');
    ok($first->failed && $second->failed,
        'unfinished observers are retired during fatal run cleanup');
}

done_testing();
