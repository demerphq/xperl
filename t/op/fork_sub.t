#!./perl

# Tests for XPerl::Fork::fork_sub() and wait_for_children().

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all('no fork')
        unless $Config::Config{d_fork} || $Config::Config{d_pseudofork};
    skip_all_if_miniperl('XPerl::Fork loads Hash::Util::FieldHash');
}

use strict;
use warnings;

# What the Windows fork emulation cannot do, for the tests that need it.
my %WINDOWS = (
    usr1 => 'Windows has no USR1 signal',
    chld => 'Windows has no SIGCHLD',
);

# Each test runs a fresh perl, since the child table belongs to the
# interpreter.

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'fork_sub runs the body in a child');
use XPerl::Fork;
END { print "END in $$\n" if $$ != $main::parent }
$main::parent = $$;
my $pool;
my $ok = XPerl::Fork::fork_sub($pool, sub { 0 });
my $exit = XPerl::Fork::fork_sub($pool, sub { exit 7 });
my $data = XPerl::Fork::fork_sub($pool, sub { exit $_[0]{code} },
                                 args => { code => 9 });
print ref $pool, " ", scalar @$pool, "\n";
print $pool->[0] == $ok && ref $ok ? "pushed\n" : "not pushed\n";
print "args ", $data->args->{code}, "\n";
XPerl::Fork::wait_for_children($pool);
print join(" ", map { $_->exit_code } $ok, $exit, $data), "\n";
print "left ", scalar @$pool, "\n";
my $lit = XPerl::Fork::fork_sub(undef, sub { 0 });
print ref $lit, "\n";
$lit->wait;
EOT
ARRAY 3
pushed
args 9
0 7 9
left 0
XPerl::Fork::Process
EXPECT

fresh_perl_like(<<'EOT', qr/\Afork_sub body main::__ANON__ failed in the child process\n  boom at - line 4\.\n121 121\nfork_sub body main::__ANON__ failed in the child process\n  Can.t "last" out of a fork_sub body at .*\n121 121\n?\z/, {stderr => 1}, 'a dying body exits with 121');
use XPerl::Fork;
$| = 1;
my $pool = [];
XPerl::Fork::fork_sub($pool, sub { die "boom" });
XPerl::Fork::wait_for_children($pool, callback => sub {
    print $_[0]->exit_code, " ", XPerl::Fork::EXIT_SUB_FAILED(), "\n";
});
for (1) { XPerl::Fork::fork_sub($pool, sub { last }) }
XPerl::Fork::wait_for_children($pool, callback => sub {
    print $_[0]->exit_code, " ", XPerl::Fork::EXIT_SUB_FAILED(), "\n";
});
EOT

fresh_perl_like(<<'EOT', qr/^fork_sub body main::__ANON__ failed in the child process\n  ERROR_USER_REFERENCE Bad=HASH\(0x[0-9a-f]+\) \(\S+ line 4\)/m, {stderr => 1}, 'a body failure whose render dies');
package Bad { use overload '""' => sub { die "render died\n" }, fallback => 1 }
use XPerl::Fork;
my $pool = [];
XPerl::Fork::fork_sub($pool, sub { die bless {}, 'Bad' });
XPerl::Fork::wait_for_children($pool, callback => sub {
    print $_[0]->exit_code, "\n";
});
EOT

SKIP: {
    skip $WINDOWS{usr1}, 1 if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'signal handlers are reset in the child');
use XPerl::Fork;
$SIG{TERM} = sub { print "parent handler in $$\n" };
$SIG{USR1} = 'IGNORE';
my $pool = [];
XPerl::Fork::fork_sub($pool, sub { kill USR1 => $$; kill TERM => $$; sleep 5 },
                      jitter => 0.05);
XPerl::Fork::wait_for_children($pool, callback => sub {
    print $_[0]->state, " ", $_[0]->signal, "\n";
});
EOT
signalled 10
EXPECT
}

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'fork_sub sweeps its pool first');
use XPerl::Fork;
my $pool = [];
my $first = XPerl::Fork::fork_sub($pool, sub { 0 });
sleep 1;
XPerl::Fork::fork_sub($pool, sub { 0 }, auto_sweep => 0);
print $first->exited ? "swept\n" : "running\n";
my $other = [];
my $next = XPerl::Fork::fork_sub($other, sub { 0 });
sleep 1;
XPerl::Fork::fork_sub($pool, sub { 0 });
print $next->exited ? "swept\n" : "not swept\n";
XPerl::Fork::wait_for_children($_) for $pool, $other;
EOT
running
not swept
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'callbacks and the pool');
use XPerl::Fork;
my @log;
my $pool = [];
my $shared = XPerl::Fork::fork_sub($pool, sub { exit 1 },
    callback => sub { push @log, "own " . $_[0]->exit_code });
sleep 1;
my %args = (callback => sub {
    my ($child, $wait) = @_;
    push @log, "pool " . $child->exit_code . " left " . @{ $wait->{pool} };
    if ($child->exit_code == 1 && !$main::refilled++) {
        XPerl::Fork::fork_sub($wait->{pool}, sub { exit 2 });
    }
});
my @got = XPerl::Fork::wait_for_children($pool, %args, once => 1);
print scalar @got, " delivered, ", scalar @$pool, " added\n";
XPerl::Fork::wait_for_children($pool, %args);
my $second = [$shared];
XPerl::Fork::wait_for_children($second, %args);
print "$_\n" for @log;
EOT
1 delivered, 1 added
own 1
pool 1 left 0
pool 2 left 0
pool 1 left 0
EXPECT

SKIP: {
    skip 'no Sereal', 2 unless eval { require Sereal::Encoder; require Sereal::Decoder; 1 };

    fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'result returns what the body returned');
use XPerl::Fork;
my $pool = [];
my $data = XPerl::Fork::fork_sub($pool, sub {
    return { pid => "child", list => [1 .. 3], text => "caf\x{e9} \x{263a}" };
}, result => 1);
my $list = XPerl::Fork::fork_sub($pool, sub { return (1, "two", [3]) }, result => 1);
my $slow = XPerl::Fork::fork_sub($pool, sub { sleep 1; return "late" }, result => 1);
print "before it ended: ", defined($slow->result) ? "defined" : "undef", "\n";
my $big = XPerl::Fork::fork_sub($pool, sub { return "x" x 1_000_000 }, result => 1);
my $plain = XPerl::Fork::fork_sub($pool, sub { return "ignored" });
XPerl::Fork::wait_for_children($pool);
my $got = $data->result;
print "hash: $got->{pid} @{$got->{list}} ",
    ($got->{text} eq "caf\x{e9} \x{263a}" ? "unicode kept" : "unicode lost"), "\n";
my @l = $list->result;
print "list: $l[0] $l[1] $l[2][0], scalar: ", scalar $list->result, "\n";
print "again: ", join(",", map { ref || $_ } $list->result), "\n";
print "slow: ", $slow->result, "\n";
print "big: ", length $big->result, "\n";
print "without the option: ", defined($plain->result) ? "defined" : "undef", "\n";
EOT
before it ended: undef
hash: child 1 2 3 unicode kept
list: 1 two 3, scalar: 1
again: 1,two,ARRAY
slow: late
big: 1000000
without the option: undef
EXPECT

    fresh_perl_like(<<'EOT', qr/\Afork_sub body main::__ANON__ failed in the child process\n.*\ncode: 121, result: none\nexit: 7, result: none\nfailed: 121, result: none\z/s, {stderr => 1}, 'no result unless the body returned');
use XPerl::Fork;
my $pool = [];
my $code = XPerl::Fork::fork_sub($pool, sub { return sub { 1 } }, result => 1);
XPerl::Fork::wait_for_children($pool);
my $exit = XPerl::Fork::fork_sub($pool, sub { exit 7 }, result => 1);
XPerl::Fork::wait_for_children($pool);
my $failed = XPerl::Fork::fork_sub($pool, sub { die "no\n" }, result => 1);
XPerl::Fork::wait_for_children($pool);
for (['code', $code], ['exit', $exit], ['failed', $failed]) {
    my ($what, $child) = @$_;
    print "$what: ", $child->exit_code, ", result: ",
        (defined $child->result ? "some" : "none"), "\n";
}
EOT
}
# A failure to write the result must report the I/O error, not a usage
# message from the exception constructor the reporting path calls.
SKIP: {
    skip "no Sereal", 2
        unless eval { require Sereal::Encoder; require Sereal::Decoder; 1 };
    local $::TODO = "_from_code does not accept ERROR_FORK_SUB_RESULT_IO";

    fresh_perl_is(<<'EOT', <<'EXPECT', {}, "a result write failure reports its I/O error");
use XPerl::Fork;
use Errno ();
$! = Errno::ENOSPC();
my $want = "$!";
eval { XPerl::Fork::_result_failed() };
my $e = ${^ERROR_OBJ};
my $d = $e && $e->find_diagnostic("ERROR_FORK_SUB_RESULT_IO");
print $d ? "diagnostic\n" : "no diagnostic: $@";
print "$@" =~ /\QCannot pass the fork_sub result to the parent: $want\E/
    ? "message\n" : "wrong message: $@";
EOT
diagnostic
message
EXPECT

    # On Linux the child can swap /dev/full in for its result file, so
    # the write fails for real when the handle is closed.
    skip "needs /dev/full and /proc/self/fd", 1
        unless -w "/dev/full" && -d "/proc/self/fd";

    fresh_perl_like(<<'EOT', qr/\QCannot pass the fork_sub result to the parent: \E.*\ncode: [1-9]\d*, result: none\z/s, {stderr => 1}, "a full disk fails the body with the I/O error");
use XPerl::Fork;
use POSIX ();
my $pool = [];
my $child = XPerl::Fork::fork_sub($pool, sub {
    opendir my $dir, "/proc/self/fd" or die "opendir: $!";
    my ($fd) = grep { (readlink("/proc/self/fd/$_") // "") =~ /\(deleted\)\z/ }
        grep { /\A\d+\z/ } readdir $dir;
    defined $fd or die "no result file found\n";
    open my $full, ">", "/dev/full" or die "open /dev/full: $!";
    POSIX::dup2(fileno $full, $fd) or die "dup2: $!";
    return "x";
}, result => 1);
XPerl::Fork::wait_for_children($pool);
print "code: ", $child->exit_code, ", result: ",
    (defined $child->result ? "some" : "none"), "\n";
EOT
}

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'undef with all waits for every child');
use XPerl::Fork;
my ($one, $two) = ([], []);
XPerl::Fork::fork_sub($one, sub { exit 3 });
XPerl::Fork::fork_sub($two, sub { exit 4 });
my $raw = fork // die "fork: $!";
exit 5 unless $raw;
my $late;
my @got = XPerl::Fork::wait_for_children(undef, all => 1, callback => sub {
    $late //= XPerl::Fork::fork_sub(undef, sub { exit 6 });
});
print join(" ", sort map { $_->exit_code } @got), "\n";
print "late child not in the snapshot\n" unless grep { $_ == $late } @got;
print "pools still hold their own: ", scalar(@$one) + scalar(@$two), "\n";
XPerl::Fork::wait_for_children($_) for $one, $two;
print "late ", $late->wait->exit_code, "\n";
EOT
3 4 5
late child not in the snapshot
pools still hold their own: 2
late 6
EXPECT

fresh_perl_like(<<'EOT', qr/\Asecond failed at - line \d+\.\nfirst failed at - line \d+\.\n.*all 3 delivered\n?\z/s, {stderr => 1}, 'a dying callback does not stop the others');
use XPerl::Fork;
$| = 1;
my $pool = [];
my $n = 0;
XPerl::Fork::fork_sub($pool, sub { 0 }) for 1 .. 3;
sleep 1;
my @fail = ('first failed', 'second failed');
my $ok = eval {
    XPerl::Fork::wait_for_children($pool, callback => sub {
        $n++;
        die shift @fail if @fail;
    });
    1;
};
print STDERR $@ unless $ok;
print "all $n delivered\n";
EOT

# On Windows child_timeout sends KILL, since TERM would end the parent too.
my $escalated = <<'EXPECT';
0 delivered, 1 left, timed out
0 past the deadline
signalled 15
signalled 9 in time
signalled 9
EXPECT
# On Windows that KILL ends the pseudo-process with exit code 9.
$escalated =~ s/^signalled (?:15|9)/exited 9/mg if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', $escalated, {}, 'timeouts and escalation');
use XPerl::Fork;
use Time::HiRes qw(time);
my $pool = [];
my $sleeper = XPerl::Fork::fork_sub($pool, sub { sleep 30 });
my $start = time;
my $n = XPerl::Fork::wait_for_children($pool, timeout => 0.3);
my $took = time - $start;
print "$n delivered, ", scalar @$pool, " left, ",
    ($took >= 0.25 && $took < 5 ? "timed out\n" : "took $took\n");
$n = XPerl::Fork::wait_for_children($pool, deadline => time - 1);
print "$n past the deadline\n";
XPerl::Fork::wait_for_children($pool, child_timeout => 0.2);
print $sleeper->state, " ", $sleeper->signal // $sleeper->exit_code, "\n";
my $stubborn = XPerl::Fork::fork_sub($pool, sub {
    $SIG{TERM} = 'IGNORE';
    sleep 30;
});
$start = time;
XPerl::Fork::wait_for_children($pool, child_timeout => 0.2, kill_after => 0.2);
print $stubborn->state, " ", $stubborn->signal // $stubborn->exit_code, " ",
    (time - $start < 10 ? "in time\n" : "late\n");
my $polled = XPerl::Fork::fork_sub($pool, sub {
    $SIG{TERM} = 'IGNORE';
    sleep 30;
});
$start = time;
until (!@$pool || time - $start > 20) {
    XPerl::Fork::wait_for_children($pool, once => 1, child_timeout => 0.2,
                                   kill_after => 0.3);
    select undef, undef, undef, 0.05;
}
print $polled->state, " ", $polled->signal // $polled->exit_code, "\n";
EOT

SKIP: {
    skip $WINDOWS{chld}, 1 if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'waiting without pidfds');
use XPerl::Fork;
use Time::HiRes qw(time);
my $handled = 0;
$SIG{CHLD} = sub { $handled++ };
my $pool = [];
XPerl::Fork::fork_sub($pool, sub { select undef, undef, undef, 0.2; 0 });
my $start = time;
my $woke = XPerl::Fork::_wait_any($pool, 10, 0);
my $took = time - $start;
print $woke ? "woke" : "timed out", ", ", ($took < 0.9 ? "early\n" : "took $took\n");
select undef, undef, undef, 0.01 for 1 .. 10;
print $handled ? "handler ran\n" : "handler did not run\n";
print ref $SIG{CHLD}, "\n";
XPerl::Fork::wait_for_children($pool);
print XPerl::Fork::_wait_any($pool, 10, 0) ? "woke\n" : "nothing to wait for\n";
EOT
woke, early
handler ran
CODE
nothing to wait for
EXPECT
}

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'argument errors');
use XPerl::Fork;
sub check { my ($code) = @_; eval { $code->(); 1 } and return print "lived\n";
    my $e = "$@"; $e =~ s/ at .*//s; print "$e\n" }
check(sub { XPerl::Fork::fork_sub([], sub {}, bogus => 1) });
check(sub { XPerl::Fork::fork_sub([], sub {}, 'args') });
check(sub { XPerl::Fork::fork_sub([], 'not code') });
check(sub { XPerl::Fork::fork_sub({}, sub {}) });
check(sub { XPerl::Fork::fork_sub([], sub {}, callback => 1) });
check(sub { XPerl::Fork::fork_sub([], sub {}, jitter => -1) });
check(sub { XPerl::Fork::wait_for_children(undef) });
check(sub { XPerl::Fork::wait_for_children(undef, all => 0) });
check(sub { XPerl::Fork::wait_for_children([], all => 1) });
check(sub { XPerl::Fork::wait_for_children("pool") });
check(sub { XPerl::Fork::wait_for_children([], timeout => 'soon') });
check(sub { XPerl::Fork::wait_for_children([], 1) });
check(sub { XPerl::Fork::wait_for_children([1]) });
eval { XPerl::Fork::fork_sub([], sub {}, bogus => 1) };
print "$@" =~ / at \S+ line 17\./ ? "caller's line\n" : "wrong line: $@";
EOT
Unknown option 'bogus' passed to XPerl::Fork::fork_sub
Odd number of option arguments passed to XPerl::Fork::fork_sub
XPerl::Fork::fork_sub expects a code reference
XPerl::Fork::fork_sub expects an array reference or undef for the pool
Invalid value for option 'callback' passed to XPerl::Fork::fork_sub
Invalid value for option 'jitter' passed to XPerl::Fork::fork_sub
XPerl::Fork::wait_for_children waits for every child only with all => 1 when the pool is undef
XPerl::Fork::wait_for_children waits for every child only with all => 1 when the pool is undef
Invalid value for option 'all' passed to XPerl::Fork::wait_for_children
XPerl::Fork::wait_for_children expects an array reference or undef for the pool
Invalid value for option 'timeout' passed to XPerl::Fork::wait_for_children
Odd number of option arguments passed to XPerl::Fork::wait_for_children
XPerl::Fork::reap expects an XPerl::Fork::Process object
caller's line
EXPECT

done_testing();
