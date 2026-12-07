#!./perl

# Tests for the child records: XPerl::Fork::reap(), children(), child(),
# report_exit(), the XPerl::Fork::Process objects, FORK_EXIT hooks, and
# how wait, waitpid, close and system use the records.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all('no fork')
        unless $Config::Config{d_fork} || $Config::Config{d_pseudofork};
    skip_all('no waitid with WNOWAIT') if $^O eq 'MSWin32';
}

use strict;
use warnings;
use Config;

# Each test runs a fresh perl, since the table and the hooks belong to the
# interpreter. Children sleep briefly before they exit only where a test
# needs them to end after something the parent does; otherwise the parent
# sleeps to let them end.

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'reap in list context delivers');
my $pid = fork // die "fork: $!";
if (!$pid) { exit 3 }
select undef, undef, undef, 0.3;
my @done = XPerl::Fork::reap();
print scalar(@done), "\n";
print $done[0]->pid == $pid ? "pid\n" : "wrong pid\n";
print $done[0]->status >> 8, "\n";
print $done[0]->delivered ? "delivered\n" : "undelivered\n";
print wait(), "\n";
print scalar(my @left = XPerl::Fork::children()), "\n";
EOT
1
pid
3
delivered
-1
0
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'reap in scalar context leaves the status for wait');
my $pid = fork // die "fork: $!";
if (!$pid) { exit 4 }
select undef, undef, undef, 0.3;
my $count = XPerl::Fork::reap();
print "$count\n";
my $child = XPerl::Fork::child($pid);
print $child->exited ? "exited\n" : "running\n";
print $child->delivered ? "delivered\n" : "undelivered\n";
print waitpid($pid, 0) == $pid ? "replayed\n" : "not replayed\n";
print $? >> 8, "\n";
print $child->delivered ? "delivered\n" : "undelivered\n";
print waitpid($pid, 0), "\n";
EOT
1
exited
undelivered
replayed
4
delivered
-1
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'wait and waitpid(0) replay in creation order');
my @pids = map {
    my $code = $_;
    my $pid = fork // die "fork: $!";
    if (!$pid) { exit $code }
    $pid;
} 5, 6, 7;
select undef, undef, undef, 0.3;
XPerl::Fork::reap(deliver => 0);
print wait() == $pids[0] ? "first\n" : "not first\n";
print $? >> 8, "\n";
print waitpid(0, 0) == $pids[1] ? "second\n" : "not second\n";
print $? >> 8, "\n";
print waitpid(-getpgrp(), 0) == $pids[2] ? "third\n" : "not third\n";
print $? >> 8, "\n";
print wait(), "\n";
EOT
first
5
second
6
third
7
-1
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'reap with a list of children');
my @pids = map {
    my $pid = fork // die "fork: $!";
    if (!$pid) { exit 0 }
    $pid;
} 1, 2;
select undef, undef, undef, 0.3;
my @mine = (XPerl::Fork::child($pids[0])) x 2;
my @done = XPerl::Fork::reap(\@mine);
print scalar(@done), "\n";
print $done[0]->pid == $pids[0] ? "first\n" : "other\n";
print scalar(my @none = XPerl::Fork::reap([])), "\n";
print XPerl::Fork::child($pids[1])->exited ? "exited\n" : "open\n";
print scalar(@done = XPerl::Fork::reap()), "\n";
EOT
1
first
0
open
1
EXPECT

fresh_perl_like(<<'EOT', qr/\A1\n1\n?\z/, {}, 'reap returns each child once');
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
select undef, undef, undef, 0.3;
my $child = XPerl::Fork::child($pid);
my @done = XPerl::Fork::reap([$child, $child]);
print scalar(@done), "\n";
print $done[0] == $child ? "1\n" : "0\n";
EOT

fresh_perl_like(<<'EOT', qr/^odd: .*Odd number of option arguments passed to XPerl::Fork::reap.*\n^unknown: .*Unknown option 'deliverr' passed to XPerl::Fork::reap.*\n^not: .*XPerl::Fork::reap expects an XPerl::Fork::Process object.*\n^report: .*XPerl::Fork::report_exit expects an XPerl::Fork::Process object/m, {}, 'argument errors');
for my $try (
    [ odd     => sub { XPerl::Fork::reap('deliver') } ],
    [ unknown => sub { XPerl::Fork::reap(deliverr => 1) } ],
    [ not     => sub { XPerl::Fork::reap([1]) } ],
    [ report  => sub { XPerl::Fork::report_exit({}, 0) } ],
) {
    eval { $try->[1]->(); 1 } and die "$try->[0] lived";
    print "$try->[0]: $@";
}
EOT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'the process object');
my $pid = fork // die "fork: $!";
if (!$pid) { select undef, undef, undef, 0.3; exit 2 }
my $child = XPerl::Fork::child($pid);
print ref $child, "\n";
print $child == XPerl::Fork::child($pid) ? "same\n" : "different\n";
print $child->kind, "\n";
print $child->is_current ? "current\n" : "inert\n";
print defined $child->status ? "status\n" : "no status\n";
print abs($child->started - time) < 60 ? "started\n" : "wrong time\n";
print $child->pgid == getpgrp() ? "pgid\n" : "other pgid\n";
print defined XPerl::Fork::child(-5) ? "found\n" : "none\n";
waitpid $pid, 0;
print $child->exited && $child->has_status ? "exited\n" : "open\n";
print $child->status >> 8, "\n";
print defined $child->lost_by ? "lost\n" : "not lost\n";
EOT
XPerl::Fork::Process
same
fork
current
no status
started
pgid
none
exited
2
not lost
EXPECT

SKIP: {
    skip 'pidfds are taken on Linux only', 1 unless $^O eq 'linux';

    fresh_perl_like(<<'EOT', qr/\A(?:pidfd|old kernel)\nclosed\n?\z/, {}, 'a pidfd is held while the child runs');
my $pid = fork // die "fork: $!";
if (!$pid) { select undef, undef, undef, 0.3; exit 0 }
my $child = XPerl::Fork::child($pid);
print $child->has_pidfd ? "pidfd\n" : "old kernel\n";
waitpid $pid, 0;
print $child->has_pidfd ? "open\n" : "closed\n";
EOT
}

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'kinds of child');
$| = 1;
my %kind;
my $sub = sub { $kind{$_[0]->kind}++ };
my $guard = XPerl::Fork::at_fork(exit => $sub);
open my $cmd, '-|', 'echo command' or die;
my $cmd_pid = (XPerl::Fork::children())[-1];
print $cmd_pid->kind, "\n";
print scalar <$cmd>;
close $cmd;
my $pid = open my $perl, '-|' // die;
if (!$pid) { print "perl\n"; exit 0 }
print XPerl::Fork::child($pid)->kind, "\n";
print scalar <$perl>;
close $perl;
$pid = XPerl::Fork::fork_for_exec() // die;
if (!$pid) { exec $^X, '-e', 'exit 0' or POSIX::_exit(1) }
print XPerl::Fork::child($pid)->kind, "\n";
waitpid $pid, 0;
$pid = fork // die;
if (!$pid) { exit 0 }
waitpid $pid, 0;
system $^X, '-e', 'exit 0';
my $out = `$^X -e 0`;
XPerl::Fork::children();
print join(',', map "$_=$kind{$_}", sort keys %kind), "\n";
EOT
command_pipe
command
pipe
perl
fork_for_exec
fork=1,pipe=1
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'FORK_EXIT runs once per child, whatever reaps it');
$| = 1;
my @log;
sub FORK_EXIT { push @log, $_[0]->pid . ' ' . ($_[0]->status >> 8) }
my @pids;
for my $code (1 .. 3) {
    my $pid = fork // die "fork: $!";
    if (!$pid) { exit $code }
    push @pids, $pid;
}
select undef, undef, undef, 0.3;
waitpid $pids[0], 0;
my @done = XPerl::Fork::reap([XPerl::Fork::child($pids[1])]);
wait;
XPerl::Fork::reap();
wait;
my %want = map { $pids[$_ - 1] => "$pids[$_ - 1] $_" } 1 .. 3;
print scalar(@log), "\n";
print join(',', map { $_ eq $want{(split ' ', $_)[0]} ? 'ok' : $_ } @log), "\n";
EOT
3
ok,ok,ok
EXPECT

fresh_perl_like(<<'EOT', qr/\Awarned: .*boom.*\nrecorded: .*boom.*\nran\n?\z/, {}, 'a failing FORK_EXIT hook warns');
my $warned = '';
$SIG{__WARN__} = sub { $warned .= $_[0] };
my $ran;
my $g1 = XPerl::Fork::at_fork(exit => sub { die "boom\n" });
my $g2 = XPerl::Fork::at_fork(exit => sub { $ran++ });
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
my $child = XPerl::Fork::child($pid);
waitpid $pid, 0;
$warned =~ s/\n(?!\z)/ /g;
print "warned: $warned";
my $failures = $child->exit_hook_failures // 'none';
$failures =~ s/\n(?!\z)/ /g;
$failures =~ s/\n?\z/\n/;
print "recorded: $failures";
print $ran ? "ran\n" : "skipped\n";
EOT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a pipe keeps its status from a SIGCHLD reaper');
my @reaped;
$SIG{CHLD} = sub {
    local ($?, $!);
    while ((my $pid = waitpid(-1, 1)) > 0) { push @reaped, $pid }
};
open my $fh, '-|', 'echo x; exit 5' or die "open: $!";
my @lines = <$fh>;
select undef, undef, undef, 0.3 for 1 .. 5;
print scalar(@reaped), "\n";
print close($fh) ? "closed\n" : "close failed\n";
print $? >> 8, "\n";
EOT
1
close failed
5
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'system and backticks keep their statuses');
my @reaped;
$SIG{CHLD} = sub {
    local ($?, $!);
    while ((my $pid = waitpid(-1, 1)) > 0) { push @reaped, $pid }
};
system $^X, '-e', 'exit 6';
print $? >> 8, "\n";
my $out = `$^X -e "exit 7"`;
print $? >> 8, "\n";
print wait(), "\n";
print scalar(my @left = XPerl::Fork::children()), "\n";
EOT
6
7
-1
0
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'statuses lost to IGNORE');
$SIG{CHLD} = 'IGNORE';
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
my $child = XPerl::Fork::child($pid);
print waitpid($pid, 0), "\n";
print $child->exited ? "complete\n" : "open\n";
print $child->lost_by, "\n";
print eval { $child->status; 1 } ? "lived\n" : "died\n";
print $@ =~ /^The exit status of child process $pid was lost \(ignored\)/
    ? "message\n" : "other: $@";
EOT
-1
complete
ignored
died
message
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'foreign and unknown losses are found by probing');
my $foreign = fork // die "fork: $!";
if (!$foreign) { select undef, undef, undef, 0.3; exit 0 }
$SIG{CHLD} = 'IGNORE';
my $unknown = fork // die "fork: $!";
if (!$unknown) { select undef, undef, undef, 0.3; exit 0 }
my ($f, $u) = map XPerl::Fork::child($_), $foreign, $unknown;
select undef, undef, undef, 0.3 for 1 .. 3;
$SIG{CHLD} = 'DEFAULT';
my @all = XPerl::Fork::children();
print scalar(@all), "\n";
print $f->lost_by, "\n";
print $u->lost_by, "\n";
print scalar(@all = XPerl::Fork::children()), "\n";
EOT
2
foreign
unknown
0
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'each fork probes for lost statuses');
my $first = fork // die "fork: $!";
if (!$first) { select undef, undef, undef, 0.2; exit 0 }
my $child = XPerl::Fork::child($first);
$SIG{CHLD} = 'IGNORE';
select undef, undef, undef, 0.3 for 1 .. 3;
$SIG{CHLD} = 'DEFAULT';
print $child->exited ? "complete\n" : "open\n";
my $next = fork // die "fork: $!";
if (!$next) { exit 0 }
print $child->lost_by // 'open', "\n";
waitpid $next, 0;
EOT
open
foreign
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'wait without children completes open records as lost');
$SIG{CHLD} = 'IGNORE';
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
my $child = XPerl::Fork::child($pid);
print wait(), "\n";
print $child->lost_by, "\n";
EOT
-1
ignored
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'report_exit');
$SIG{CHLD} = 'IGNORE';
my $pid = fork // die "fork: $!";
if (!$pid) { select undef, undef, undef, 0.5; exit 0 }
my $child = XPerl::Fork::child($pid);
$SIG{CHLD} = 'DEFAULT';
print XPerl::Fork::report_exit($child, 9 << 8) ? "reported\n" : "refused\n";
print XPerl::Fork::report_exit($child, 0) ? "reported\n" : "refused\n";
print $child->status >> 8, "\n";
print waitpid($pid, 0) == $pid ? "replayed\n" : "not replayed\n";
print $? >> 8, "\n";
EOT
reported
refused
9
replayed
9
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a forked child inherits records only as inert objects');
$| = 1;
my $first = fork // die "fork: $!";
if (!$first) { select undef, undef, undef, 0.5; exit 0 }
my $child = XPerl::Fork::child($first);
my $pid = fork // die "fork: $!";
if (!$pid) {
    print "child current: ", ($child->is_current ? 1 : 0), "\n";
    print "child table: ", scalar(my @c = XPerl::Fork::children()), "\n";
    print "child report: ",
        (XPerl::Fork::report_exit($child, 0) ? 1 : 0), "\n";
    exit 0;
}
waitpid $pid, 0;
waitpid $first, 0;
print "parent current: ", ($child->is_current ? 1 : 0), "\n";
print "parent status: ", $child->status, "\n";
EOT
child current: 0
child table: 0
child report: 0
parent current: 1
parent status: 0
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'state and the status helpers');
my @kids = map {
    my $how = $_;
    my $pid = fork // die "fork: $!";
    if (!$pid) {
        exit 7 if $how eq 'exit';
        $SIG{TERM} = 'DEFAULT';
        sleep 10;
        exit 0;
    }
    XPerl::Fork::child($pid);
} qw(exit signal);
print $kids[1]->state, "\n";
print defined $kids[1]->exit_code ? "code\n" : "no code\n";
kill 'TERM', $kids[1];
waitpid $_, 0 for @kids;
for my $child (@kids) {
    print join(' ', $child->state, $child->exit_code // 'undef',
               $child->signal // 'undef', $child->core_dumped ? 1 : 0), "\n";
}
$SIG{CHLD} = 'IGNORE';
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
my $lost = XPerl::Fork::child($pid);
waitpid $pid, 0;
print $lost->state, "\n";
for my $method (qw(status exit_code signal core_dumped)) {
    print eval { $lost->$method; 1 } ? "$method lived\n" : "$method died\n";
}
EOT
running
no code
exited 7 undef 0
signalled undef 15 0
lost
status died
exit_code died
signal died
core_dumped died
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'an object reads as its PID');
use Config;
my $pid = fork // die "fork: $!";
if (!$pid) { sleep 10; exit 0 }
my $child = XPerl::Fork::child($pid);
print $child == $pid ? "==\n" : "!=\n";
print "$child" eq $pid ? "eq\n" : "ne\n";
print sprintf('%d', $child) == $pid ? "%d\n" : "not %d\n";
my %seen = ($child => 1);
print exists $seen{$pid} ? "key\n" : "no key\n";
print $child->TO_JSON == $pid && !ref $child->TO_JSON ? "json\n" : "no json\n";
print kill(0, $child) ? "kill\n" : "no kill\n";
if ($^O eq 'linux' && $Config::Config{archname} =~ /^x86_64/) {
    # SYS_kill on x86_64 Linux
    print syscall(62, $child, 0) == 0 ? "syscall\n" : "no syscall: $!\n";
}
else {
    print "syscall\n";
}
require Storable;
my $copy = Storable::thaw(Storable::freeze([$child]))->[0];
print $copy == $pid ? "copy\n" : "no copy\n";
print eval { $copy->state; 1 } ? "copy works\n" : "copy is inert\n";
print defined $child->args ? "args\n" : "no args\n";
kill 'KILL', $child;
waitpid $pid, 0;
EOT
==
eq
%d
key
json
kill
syscall
copy
copy is inert
no args
EXPECT


fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'wait and waitpid return process objects');
use POSIX ();
my $pid = fork // die "fork: $!";
if (!$pid) { exit 3 }
my $got = waitpid($pid, 0);
print ref $got, "\n";
print $got == $pid ? "pid\n" : "not pid\n";
print $got->exit_code, " ", $? >> 8, "\n";
my $none = wait;
print defined ref $none && !ref $none ? "$none plain\n" : "object\n";
$pid = fork // die "fork: $!";
if (!$pid) { sleep 10; exit 0 }
my $poll = waitpid($pid, POSIX::WNOHANG());
print ref $poll ? "object\n" : "$poll plain\n";
kill 'STOP', $pid;
my $stopped = waitpid($pid, POSIX::WUNTRACED());
print ref $stopped ? "stop object\n" : ($stopped == $pid ? "stop plain\n" : "stop $stopped\n");
kill 'KILL', $pid;
kill 'CONT', $pid;
my $killed;
$killed = waitpid($pid, 0);
print ref $killed, " ", $killed->signal, "\n";
my $lexical;
$pid = fork // die "fork: $!";
if (!$pid) { exit 5 }
$lexical = wait;
print ref $lexical, " ", $lexical->exit_code, "\n";
$pid = fork // die "fork: $!";
if (!$pid) { exit 6 }
select undef, undef, undef, 0.3;
XPerl::Fork::reap(deliver => 0);
my $replayed = waitpid(-1, 0);
print ref $replayed, " ", $replayed->exit_code, "\n";
EOT
XPerl::Fork::Process
pid
3 3
-1 plain
0 plain
stop plain
XPerl::Fork::Process 9
XPerl::Fork::Process 5
XPerl::Fork::Process 6
EXPECT

SKIP: {
    skip 'needs the x86_64 Linux fork system call', 1
        unless $^O eq 'linux' && $Config{archname} =~ /^x86_64/;

    fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a child with no record gets a status-only object');
use POSIX ();
# SYS_fork on x86_64 Linux: a child the interpreter does not know about.
my $pid = syscall(57);
if ($pid == 0) { POSIX::_exit(8) }
die "fork: $!" if $pid < 0;
print defined XPerl::Fork::child($pid) ? "recorded\n" : "unrecorded\n";
my $got = waitpid($pid, 0);
print ref $got, "\n";
print join(' ', $got->kind, $got->state, $got->exit_code,
           defined $got->started ? 'started' : 'no start',
           $got->delivered ? 'delivered' : 'undelivered'), "\n";
EOT
unrecorded
XPerl::Fork::Process
unknown exited 8 no start delivered
EXPECT
}

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'returned objects in existing idioms');
my %kids;
for my $code (1 .. 3) {
    my $pid = fork // die "fork: $!";
    if (!$pid) { exit $code }
    $kids{$pid} = $code;
}
my @order;
while ((my $pid = wait) > 0) {
    push @order, delete $kids{$pid};
    print "bad\n" unless $pid == $pid->pid;
}
print join(',', sort @order), "\n";
print scalar(keys %kids), "\n";
require JSON::PP;
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
my $done = waitpid $pid, 0;
my $json = JSON::PP->new->convert_blessed->canonical;
print $json->encode({ pid => $done }) eq qq({"pid":$pid}) ? "json\n" : "no json\n";
print eval { JSON::PP->new->encode([$done]); 1 } ? "plain json\n" : "plain json refuses\n";
print sprintf('%05d', 7) eq '00007' && sprintf('%d', $done) == $pid ? "sprintf\n" : "no sprintf\n";
EOT
1,2,3
0
json
plain json refuses
sprintf
EXPECT


fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'kill, wait and try_wait methods');
my $pid = fork // die "fork: $!";
if (!$pid) { $SIG{TERM} = 'DEFAULT'; sleep 10; exit 0 }
my $child = XPerl::Fork::child($pid);
print defined $child->try_wait ? "ended\n" : "running\n";
print $child->kill ? "sent\n" : "not sent: $!\n";
my $got = $child->wait;
print $got == $child && ref $got ? "same object\n" : "other\n";
print $child->state, " ", $child->signal, " ", $? & 127, "\n";
print $child->delivered ? "delivered\n" : "undelivered\n";
print $child->kill('KILL') ? "sent\n" : "refused\n";
print $!{ESRCH} ? "ESRCH\n" : "errno $!\n";
print waitpid($pid, 0), "\n";
print $child->wait == $pid ? "wait again\n" : "no wait\n";
print eval { $child->kill('NOSUCHSIGNAL'); 1 } ? "lived\n" : "bad name\n";
$pid = fork // die "fork: $!";
if (!$pid) { exit 4 }
$child = XPerl::Fork::child($pid);
select undef, undef, undef, 0.3;
print $child->try_wait ? "try " . $child->exit_code . " " . ($? >> 8) . "\n" : "still running\n";
EOT
running
sent
same object
signalled 15 15
delivered
refused
ESRCH
-1
wait again
bad name
try 4 4
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'on_exit callbacks');
$| = 1;
my @log;
sub FORK_EXIT { push @log, "hook " . $_[0]->exit_code }
my $pid = fork // die "fork: $!";
if (!$pid) { exit 2 }
my $child = XPerl::Fork::child($pid);
$child->on_exit(sub { push @log, "first " . $_[0]->exit_code });
$child->on_exit(sub {
    push @log, 'second';
    $_[0]->on_exit(sub { push @log, 'added by a callback' });
});
waitpid $pid, 0;
print "$_\n" for @log;
@log = ();
$child->on_exit(sub { push @log, 'late' });
print "@log\n";
my $out = `$^X -e "exit 3"`;
my ($bt) = grep { $_->kind eq 'backticks' } XPerl::Fork::children();
print defined $bt ? "kept\n" : "not kept\n";
my $warned = '';
local $SIG{__WARN__} = sub { $warned .= $_[0] };
$pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
$child = XPerl::Fork::child($pid);
$child->on_exit(sub { die "callback failed\n" });
$child->on_exit(sub { push @log, 'after the failure' });
waitpid $pid, 0;
print $warned =~ /callback failed/ ? "warned\n" : "no warning: $warned\n";
print defined $child->exit_hook_failures ? "recorded\n" : "not recorded\n";
print "$log[-1]\n";
print eval { $child->on_exit('not code'); 1 } ? "lived\n" : "not code\n";
EOT
hook 2
first 2
second
added by a callback
late
not kept
warned
recorded
after the failure
not code
EXPECT


SKIP: {
    skip_if_miniperl('threads need XS', 1);
    skip 'no ithreads', 1 unless $Config::Config{useithreads};

    fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a thread gets inert copies of the records');
use threads;
my $pid = fork // die "fork: $!";
if (!$pid) { select undef, undef, undef, 0.3; exit 0 }
my $child = XPerl::Fork::child($pid);
threads->create(sub {
    print "thread current: ", ($child->is_current ? 1 : 0), "\n";
    print "thread pid: ", ($child->pid == $pid ? 1 : 0), "\n";
    print "thread table: ", scalar(my @c = XPerl::Fork::children()), "\n";
    print "thread report: ",
        (XPerl::Fork::report_exit($child, 0) ? 1 : 0), "\n";
})->join;
waitpid $pid, 0;
print "parent current: ", ($child->is_current ? 1 : 0), "\n";
print "parent status: ", $child->status, "\n";
EOT
thread current: 0
thread pid: 1
thread table: 0
thread report: 0
parent current: 1
parent status: 0
EXPECT
}

done_testing();
