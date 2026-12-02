#!./perl

# Perl signal handlers and the async scheduler. Handlers must not run in
# the middle of the scheduler's bookkeeping: an exception from one would be
# caught by an internal eval, and a handler that calls back into the
# scheduler would see half-updated state.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all('no fork') unless $Config::Config{d_fork};
}

use v5.40;

# The signal is raised from inside the scheduler while it registers the
# read's I/O, by wrapping the backend constructor it calls at that point.
my $interrupt_registration = <<'PERL';
use async;
no warnings qw(experimental::builtin redefine once);
use XPerl::Async::IO;
pipe(my $r, my $w) or die $!;
my $original = \&XPerl::Task::_new_backend;
my $sent;
*XPerl::Task::_new_backend = sub {
    kill 'USR1', $$ unless $sent++;
    goto &$original;
};
local $SIG{ALRM} = sub { print 'hung'; exit 1 };
alarm 10;
PERL

fresh_perl_is($interrupt_registration . <<'PERL', 'boom', {},
my $read = XPerl::Async::IO->read($r, 1);
local $SIG{USR1} = sub { die "boom\n" };
eval { run($read) };
print $@ eq "boom\n" ? 'boom' : "other: $@";
PERL
    'an exception from a handler reaches the interrupted task, not the scheduler');

fresh_perl_is($interrupt_registration . <<'PERL', 'cancelled', {},
my $read = XPerl::Async::IO->read($r, 1);
local $SIG{USR1} = sub { $read->cancel };
eval { run($read) };
print $read->failed && ${^ERROR_OBJ}->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED')
    ? 'cancelled' : 'other';
PERL
    'a handler that cancels a task runs after the scheduler finishes its update');

fresh_perl_is(<<'PERL', 'stopped', {},
use async;
no warnings 'experimental::builtin';
local $SIG{USR1} = sub { die "stop\n" };
local $SIG{ALRM} = sub { print 'hung'; exit 1 };
alarm 10;
my $parent = $$;
my $pid = fork // die $!;
if (!$pid) {
    select undef, undef, undef, 0.1;
    kill 'USR1', $parent;
    exit 0;
}
eval { run(XPerl::Task->delay(5)) };
waitpid $pid, 0;
print $@ eq "stop\n" ? 'stopped' : "other: $@";
PERL
    'an exception from a handler run while the driver waits ends the run');

fresh_perl_is(<<'PERL', 'body', {},
use async;
no warnings 'experimental::builtin';
local $SIG{USR1} = sub { die "body\n" };
async sub interrupted () {
    kill 'USR1', $$;
    1 for 1 .. 10;
    return 'missed';
}
my $result = eval { run(interrupted()) };
print $@ eq "body\n" ? 'body' : "other: " . ($result // $@);
PERL
    'a handler interrupting a task body is not held by the driver');

done_testing();
