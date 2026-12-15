# Probe for response-to-codex.md. It shows who sees a task cancellation
# today, and what an exception looks like when a cancellation passes
# through BEGIN and require.
#
# Run from a built checkout:
#
#     ./perl -Ilib /path/to/probe-cancel.pl

use v5.40;
use async;
use feature qw(try defer);
use builtin qw(refaddr);
use XPerl::Task::Group;
no warnings qw(experimental::builtin experimental::defer);

# The diagnostics of an exception, one per line, indented by depth.
sub tree ($group, $depth = 0) {
    my @lines;

    for my $diagnostic (@{ $group->contents }) {
        my $class = ref($diagnostic) =~ s/^XPerl::Diagnostic:://r;
        push @lines, ('  ' x $depth) . $diagnostic->code . " [$class]";
        push @lines, tree($diagnostic, $depth + 1);
    }

    return @lines;
}

sub report ($title, @lines) {
    say "== $title";
    say "   $_" for @lines;
}

# 1. Cancel a suspended task. Its own catch does not run. Its waiter
#    gets the exception.
{
    my @log;

    run(async sub () {
        my $worker = async sub () {
            defer { push @log, 'worker: defer ran' }
            try { await XPerl::Task->delay(5) }
            catch ($cause, $exception) { push @log, 'worker: catch ran' }
            push @log, 'worker: continued after try';
        }->();

        await XPerl::Task->delay(0);
        $worker->cancel;

        try { await $worker }
        catch ($cause, $exception) {
            push @log, map { "waiter: $_" } tree($exception);
        }
    }->());

    report('cancel a suspended task', @log);
}

# 2. The same with a reason supplied by the caller.
{
    my @log;

    run(async sub () {
        my $worker = async sub () { await XPerl::Task->delay(5) }->();
        await XPerl::Task->delay(0);

        eval { die "disk full\n" };
        my $reason = ${^ERROR_OBJ};
        $worker->cancel($reason);

        try { await $worker }
        catch ($cause, $exception) {
            my $same = refaddr($exception) == refaddr($reason) ? 'yes' : 'no';
            my $code = 'ERROR_ASYNC_TASK_CANCELLED';
            my $has  = $exception->has_diagnostic($code) ? 'yes' : 'no';

            push @log, map { "waiter: $_" } tree($exception);
            push @log, "waiter: the exception is the reason object: $same";
            push @log, "waiter: it holds $code: $has";
        }
    }->());

    report('cancel with a caller-supplied reason', @log);
}

# 3. A group member fails and the group terminates its sibling.
{
    my @log;

    run(async sub () {
        my $sibling;

        my $group = XPerl::Task::Group->start(sub ($group) {
            $sibling = $group->spawn(sub {
                try { await XPerl::Task->delay(5) }
                catch ($cause, $exception) { push @log, 'sibling: catch ran' }
                return 1;
            });

            $group->spawn(sub {
                await XPerl::Task->delay(0.01);
                die "member failed\n";
            });

            return 0;
        });

        try { await $group->join }
        catch ($cause, $exception) {
            push @log, map { "group waiter: $_" } tree($exception);
        }

        try { await $sibling }
        catch ($cause, $exception) {
            push @log, map { "sibling waiter: $_" } tree($exception);
        }
    }->());

    report('a group member fails', @log);
}

# 4. A cancellation thrown while a file is being compiled or loaded.
{
    my $throw  = q{die XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');};
    my %source = (
        'Probe/Body.pm'  => "package Probe::Body; $throw 1;",
        'Probe/Begin.pm' => "package Probe::Begin; BEGIN { $throw } 1;",
    );

    # Serve the two modules from memory.
    unshift @INC, sub ($self, $file) {
        my $text = $source{$file} // return;
        return \$text;
    };

    eval "BEGIN { $throw } 1";
    report('BEGIN block throws a cancellation', tree(${^ERROR_OBJ}));

    eval { require Probe::Body };
    report('require of a file whose body throws a cancellation',
        tree(${^ERROR_OBJ}));

    eval { require Probe::Begin };
    report('require of a file whose BEGIN throws a cancellation',
        tree(${^ERROR_OBJ}));
}
