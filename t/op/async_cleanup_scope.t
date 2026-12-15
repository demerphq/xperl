#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use xperl;
use builtin qw(refaddr weaken);
use XPerl::Task::CleanupScope;
use XPerl::Exception ();

$SIG{ALRM} = sub { die "cleanup scope test timed out\n" };
alarm 30;

{
    my @events;
    my $main = async sub () {
        my $scope = XPerl::Task::CleanupScope->start(sub ($scope, $answer) {
            $scope->defer_async(sub ($cleanup, $outcome, $label) {
                is($outcome->result, $answer, 'cleanup observes the original body result');
                $cleanup->spawn(sub { cede; push @events, 'cleanup child' });
                await XPerl::Task->delay(0);
                push @events, $label;
            }, 'first');
            $scope->defer_async(sub {
                await XPerl::Task->delay(0);
                push @events, 'second';
            });
            $scope->spawn(sub { cede; push @events, 'body child' });
            return $answer;
        }, args => [42]);
        my $withdrawn = $scope->join;
        $withdrawn->cancel;
        is(await $scope->join, 42, 'joining follows body children and awaited cleanup');
        ok(eq_array([@events[0, 1]], ['body child', 'second'])
            && eq_array([sort @events[2, 3]], ['cleanup child', 'first']),
            'cleanup runs in reverse order after body children and joins its own children');
        ok($withdrawn->failed && $scope->completed, 'join observers withdraw independently');
        ok($scope->finished && $withdrawn->finished,
            'completed scopes and withdrawn observers are finished');
        my $late;
        try { $scope->defer_async(sub {}) }
        catch ($cause, $exception) { $late = $exception }
        ok($late->has_diagnostic('ERROR_ASYNC_SCOPE_CLOSED'), 'finished scopes reject cleanup registration');
    };
    run($main->());
}

{
    my $primary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my $secondary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my @events;
    my $main = async sub () {
        my $scope = XPerl::Task::CleanupScope->start(sub ($scope) {
            $scope->defer_async(sub ($cleanup, $outcome) {
                ok($outcome->failed, 'cleanup observes body failure');
                push @events, 'last';
            });
            $scope->defer_async(sub { cede; die $secondary });
            $scope->spawn(sub { await XPerl::Task->delay(0); die $primary });
            await XPerl::Task->delay(100);
        });
        my $failure;
        try { await $scope->join }
        catch ($cause, $exception) { $failure = $exception }
        is(refaddr($failure), refaddr($primary), 'body failure stays primary after cleanup failure');
        my $failures = $scope->cleanup_failures;
        ok(@$failures == 1 && refaddr($failures->[0]) == refaddr($secondary),
            'cleanup failures retain their canonical exception');
        ok(eq_array(\@events, ['last']), 'later cleanup runs after an earlier handler fails');
    };
    run($main->());
}

{
    my $primary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my $main = async sub () {
        my $scope = XPerl::Task::CleanupScope->start(sub ($scope) {
            $scope->defer_async(sub { die $primary });
            return 'successful body';
        });
        my $failure;
        try { await $scope->join }
        catch ($cause, $exception) { $failure = $exception }
        is(refaddr($failure), refaddr($primary), 'cleanup failure fails an otherwise successful scope');
    };
    run($main->());
}

{
    my ($unwound, $continued, $operation);
    my $main = async sub () {
        my $scope = XPerl::Task::CleanupScope->start(sub ($scope) {
            $scope->defer_async(sub { $continued = 1 });
            $scope->defer_async(sub ($cleanup, $outcome) {
                defer { $unwound = 1 }
                my $work = $cleanup->spawn_task(sub {
                    return $operation = XPerl::Task->delay(100);
                });
                await $work;
            });
            return 42;
        }, cleanup_timeout => 0.05);
        my $failure;
        try { await $scope->join }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_TASK_TIMEOUT'), 'a cleanup handler has its own deadline')
            or diag("$failure");
        ok($unwound && $operation && $operation->failed,
            'deadline escalation retires owned private work and joins unwind');
        ok($continued, 'cleanup after the timed out handler receives its own budget');
    };
    run($main->());
}

{
    my $cleaned;
    my $main = async sub () {
        my $scope = XPerl::Task::CleanupScope->start(sub ($scope) {
            $scope->defer_async(sub { await XPerl::Task->delay(0); $cleaned = 1 });
            await $scope->token->wait_task;
            return 'acknowledged';
        });
        is(await $scope->shutdown(1), 'acknowledged', 'a cooperative request permits awaited cleanup');
        ok($cleaned, 'shutdown waits for cleanup completion');
    };
    run($main->());
}

{
    my ($entered, $signal) = XPerl::Task->deferred;
    my ($unwound, $remaining, $scope, $weak);
    my $secondary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my $main = async sub () {
        $scope = XPerl::Task::CleanupScope->start(sub ($scope) {
            my $payload = {resource => 'retained by pending handler'};
            $weak = $payload;
            weaken($weak);
            $scope->defer_async(sub { $remaining = $payload });
            $scope->defer_async(sub {
                defer { $unwound = 1; die $secondary }
                $signal->resolve;
                await XPerl::Task->delay(100);
            });
            return 42;
        });
        await $entered;
        $scope->stop;
        try { await $scope->join } catch ($cause, $exception) { }
        ok($scope->failed && $unwound, 'forced scope stop unwinds active cleanup');
        ok(!$remaining, 'forced stop does not start pending asynchronous handlers');
        ok(!defined $weak, 'forced stop releases pending cleanup closures');
        my $failures = $scope->cleanup_failures;
        ok(@$failures == 1 && refaddr($failures->[0]) == refaddr($secondary),
            'forced stop retains synchronous unwind failures without failing unrelated work');
    };
    run($main->());
}

{
    my $main = async sub () {
        my $failure;
        try { XPerl::Task::CleanupScope->start(sub {}, unknown => 1) }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_SCOPE_OPTION'), 'unknown options have a typed diagnostic');
        try { XPerl::Task::CleanupScope->start('not a callback') }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_SCOPE_CALLBACK'), 'callbacks require code references');
    };
    run($main->());
}

{
    my $primary = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my $injected = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my ($factories, $ran, $later);
    my $start = \&XPerl::Task::Group::start;
    no warnings 'redefine';
    local *XPerl::Task::Group::start = sub (@args) {
        my $group = $start->(@args);
        die $injected if ++$factories == 3;
        return $group;
    };
    my $main = async sub () {
        my $scope = XPerl::Task::CleanupScope->start(sub ($scope) {
            $scope->defer_async(sub { $later = 1 });
            $scope->defer_async(sub { $ran = 1 });
            die $primary;
        });
        my $failure;
        try { await $scope->join }
        catch ($cause, $exception) { $failure = $exception }
        is(refaddr($failure), refaddr($primary), 'cleanup factory interruption preserves the body failure');
        my $failures = $scope->cleanup_failures;
        ok(@$failures == 1 && refaddr($failures->[0]) == refaddr($injected),
            'an interrupted cleanup factory remains inspectable');
        ok(!$ran && $later, 'interrupted construction retires its group and continues later cleanup');
    };
    run($main->());
}

SKIP: {
    require Config;
    skip('requires POSIX pipes', 3) if $^O eq 'MSWin32' || !$Config::Config{d_pipe};
    skip('requires IO and B extensions', 3)
        unless $Config::Config{extensions} =~ /\bIO\b/ && $Config::Config{extensions} =~ /\bB\b/;
    require XPerl::Async::IO;
    pipe(my $reader, my $writer) or die $!;
    binmode $reader;
    binmode $writer;
    my $operation;
    my $main = async sub () {
        my $scope = XPerl::Task::CleanupScope->start(sub ($scope) {
            $scope->defer_async(sub ($cleanup, $outcome) {
                my $read = $cleanup->spawn_task(sub {
                    return $operation = XPerl::Async::IO->read($reader, 1);
                });
                await $read;
            });
            return 42;
        }, cleanup_timeout => 0.05);
        my $failure;
        try { await $scope->join }
        catch ($cause, $exception) { $failure = $exception }
        ok($failure->has_diagnostic('ERROR_ASYNC_TASK_TIMEOUT'), 'a cleanup deadline can terminate suspended I/O')
            or diag("$failure");
        ok($operation && $operation->failed, 'cleanup owns and retires its private read task');
        syswrite($writer, 'x') == 1 or die $!;
        is(await XPerl::Async::IO->read($reader, 1), 'x', 'deadline cleanup releases the read claim and borrowed handle');
    };
    run($main->());
    close $reader;
    close $writer;
}

alarm 0;
done_testing();
