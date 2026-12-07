#!./perl

# Tests for the fork hooks: FORK_PREPARE, FORK_PARENT and FORK_CHILD
# package subs and XPerl::Fork::at_fork().

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
    skip_all('no fork')
        unless $Config::Config{d_fork} || $Config::Config{d_pseudofork};
}

use strict;
use warnings;

# What the Windows fork emulation cannot do, for the tests that need it.
my %WINDOWS = (
    pipe_open     => 'Windows has no piped open without a command',
    usr1          => 'Windows has no USR1 signal',
    errno         => 'fork on Windows does not preserve $!',
    fork_for_exec => 'fork_for_exec is not available on Windows',
);

# Most tests run a fresh perl, since hooks are global to the interpreter.
# Each child writes its lines first and exits; the parent waits before it
# prints, so the output order is fixed.

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'hook order');
$| = 1;
my @log;
package A {
    sub FORK_PREPARE { push @log, 'prepare A' }
    sub FORK_PARENT  { push @log, 'parent A' }
    sub FORK_CHILD   { print "child A\n" }
}
package B {
    sub FORK_PREPARE { push @log, 'prepare B' }
    sub FORK_PARENT  { push @log, 'parent B' }
    sub FORK_CHILD   { print "child B\n" }
}
my @guards = map {
    my $name = $_;
    XPerl::Fork::at_fork(
        prepare => sub { push @log, "prepare $name" },
        parent  => sub { push @log, "parent $name" },
        child   => sub { print "child $name\n" },
    );
} qw(g1 g2);
my $pid = fork // die "fork: $!";
if (!$pid) { print "child body\n"; exit 0 }
waitpid $pid, 0;
print "$_\n" for @log;
EOT
child A
child B
child g1
child g2
child body
prepare g2
prepare g1
prepare B
prepare A
parent A
parent B
parent g1
parent g2
EXPECT

# Packages and at_fork registrations share one order: an at_fork call
# made while compiling comes before a package compiled after it.
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'packages and at_fork interleave');
$| = 1;
my @log;
our @guards;
BEGIN {
    push @guards, XPerl::Fork::at_fork(
        prepare => sub { push @log, 'prepare early' },
        parent  => sub { push @log, 'parent early' },
        child   => sub { print "child early\n" },
    );
}
package Late {
    sub FORK_PREPARE { push @log, 'prepare Late' }
    sub FORK_PARENT  { push @log, 'parent Late' }
    sub FORK_CHILD   { print "child Late\n" }
}
push @guards, XPerl::Fork::at_fork(
    prepare => sub { push @log, 'prepare runtime' },
    parent  => sub { push @log, 'parent runtime' },
    child   => sub { print "child runtime\n" },
);
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print "$_\n" for @log;
EOT
child early
child Late
child runtime
prepare runtime
prepare Late
prepare early
parent early
parent Late
parent runtime
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'parent hooks get the PID; guards deregister');
my ($got, @log);
my $guard = XPerl::Fork::at_fork(parent => sub { $got = $_[0] });
XPerl::Fork::at_fork(parent => sub { push @log, 'permanent' }, permanent => 1);
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print $got == $pid ? "pid ok\n" : "pid $got, not $pid\n";
undef $guard;
$got = 'unchanged';
$pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print "$got\n";
print "$_\n" for @log;
EOT
pid ok
unchanged
permanent
permanent
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'subs defined at run time take part');
$| = 1;
sub run_fork {
    my $pid = fork // die "fork: $!";
    if (!$pid) { print "child body\n"; exit 0 }
    waitpid $pid, 0;
}
run_fork();
eval q{ package Late; sub FORK_CHILD { print "late child\n" } 1 } or die $@;
{ no strict 'refs'; *{'Glob::FORK_CHILD'} = sub { print "glob child\n" }; }
run_fork();
undef &Late::FORK_CHILD;
run_fork();
EOT
child body
late child
glob child
child body
glob child
child body
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'prepare and parent hooks pair by package');
my @log;
eval q{
    package A { sub FORK_PREPARE { push @log, 'A prepare' } }
    package B { sub FORK_PREPARE { push @log, 'B prepare' } }
    package B { sub FORK_PARENT  { push @log, 'B parent' } }
    package A { sub FORK_PARENT  { push @log, 'A parent' } }
    1;
} or die $@;
my $pid = fork // die "fork: $!";
exit 0 unless $pid;
waitpid $pid, 0;
print "$_\n" for @log;
EOT
B prepare
A prepare
A parent
B parent
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'shared hooks keep each registration paired');
my @log;
sub First::FORK_PREPARE { die "First refuses\n" }
sub Home::FORK_PREPARE { push @log, 'Home prepare' }
sub Home::FORK_PARENT  { push @log, 'Home parent' }
*Importer::FORK_PREPARE = \&Home::FORK_PREPARE;
sub Importer::FORK_PARENT { push @log, 'Importer parent' }
my $shared = sub { push @log, 'shared prepare' };
my $g1 = XPerl::Fork::at_fork(prepare => $shared,
                              parent => sub { push @log, 'g1 parent' });
my $g2 = XPerl::Fork::at_fork(prepare => $shared,
                              parent => sub { push @log, 'g2 parent' });
my $pid = eval { fork };
print "error: $@";
print "$_\n" for @log;
EOT
error: First refuses
shared prepare
Home prepare
Home parent
Importer parent
g1 parent
g2 parent
EXPECT

# Each unique hook sub runs at most once per phase, whichever
# registrations hold it.
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'an anonymous sub in two packages runs once per phase');
$| = 1;
my @log;
my %hook = (
    PREPARE => sub { push @log, 'prepare' },
    PARENT  => sub { push @log, 'parent' },
    CHILD   => sub { print "child\n" },
);
for my $pkg (qw(One Two)) {
    no strict 'refs';
    *{"${pkg}::FORK_$_"} = $hook{$_} for keys %hook;
}
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print "$_\n" for @log;
EOT
child
prepare
parent
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'one sub registered twice runs once, until both guards go');
$| = 1;
my $count = 0;
my $hook = sub { $count++ };
my $g1 = XPerl::Fork::at_fork(prepare => $hook, parent => $hook);
my $g2 = XPerl::Fork::at_fork(prepare => $hook, parent => $hook);
sub forked { my $pid = fork // die "fork: $!"; exit 0 if !$pid; waitpid $pid, 0 }
forked();
print "both guards: $count\n";
undef $g1;
$count = 0;
forked();
print "one guard: $count\n";
undef $g2;
$count = 0;
forked();
print "no guard: $count\n";
EOT
both guards: 2
one guard: 2
no guard: 0
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a named sub imported into another package runs once');
$| = 1;
my @log;
sub Home::FORK_CHILD { print "Home child\n" }
sub Home::FORK_PARENT { push @log, "Home parent" }
*User::FORK_CHILD = \&Home::FORK_CHILD;
*User::FORK_PARENT = \&Home::FORK_PARENT;
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print "$_\n" for @log;
EOT
Home child
Home parent
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a closure per package runs once for each');
$| = 1;
for my $pkg (qw(One Two)) {
    no strict 'refs';
    *{"${pkg}::FORK_PARENT"} = sub { print "$pkg parent\n" };
}
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
EOT
One parent
Two parent
EXPECT

# A hook sub installed in several packages that do not own it runs once
# per fork, which its installer may not expect, so it warns, once.
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a hook shared by foreign packages warns once');
use warnings;
no warnings 'once';
my @warnings;
$SIG{__WARN__} = sub { push @warnings, $_[0] };
my $hook = sub { 1 };
*One::FORK_CHILD = $hook;
*Two::FORK_CHILD = $hook;
for (1 .. 3) {
    my $pid = fork // die "fork: $!";
    if (!$pid) { exit 0 }
    waitpid $pid, 0;
}
print scalar(@warnings), "\n", @warnings;
EOT
1
Sub main::__ANON__ is the FORK_CHILD hook of both One and Two and runs once per fork at - line 9.
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'the shared hook warning is a process warning');
use warnings;
no warnings 'once';
my $diagnostic;
$SIG{__WARN__} = sub { $diagnostic = ${^CUR_ERROR_OBJ}->contents->[0] };
my $hook = sub { 1 };
*One::FORK_CHILD = $hook;
*Two::FORK_CHILD = $hook;
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print $diagnostic->code, "\n", ref $diagnostic, "\n";
EOT
WARNING_SYSTEM_PROCESS_FORK_HOOK_SHARED_BY_PACKAGES
XPerl::Diagnostic::Warning::System::Process
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'no warning about a shared hook under no warnings');
use warnings;
no warnings 'once';
my @warnings;
$SIG{__WARN__} = sub { push @warnings, $_[0] };
my $hook = sub { 1 };
*One::FORK_PREPARE = $hook;
*Two::FORK_PREPARE = $hook;
my $pid = do { no warnings; fork } // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print scalar(@warnings), "\n";
EOT
0
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a library hook imported into callers and at_fork duplicates are silent');
use warnings;
no warnings 'once';
my @warnings;
$SIG{__WARN__} = sub { push @warnings, $_[0] };
sub Lib::FORK_PARENT { 1 }
*CallerA::FORK_PARENT = \&Lib::FORK_PARENT;
*CallerB::FORK_PARENT = \&Lib::FORK_PARENT;
my $shared = sub { 1 };
my $g1 = XPerl::Fork::at_fork(child => $shared);
my $g2 = XPerl::Fork::at_fork(child => $shared);
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print scalar(@warnings), "\n", @warnings;
EOT
0
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a shared parent hook pairs with any completed prepare');
my @log;
my $undo = sub { push @log, 'shared parent' };
my $g1 = XPerl::Fork::at_fork(prepare => sub { die "g1 refuses\n" },
                              parent => $undo);
my $g2 = XPerl::Fork::at_fork(prepare => sub { push @log, 'g2 prepare' },
                              parent => $undo);
my $g3 = XPerl::Fork::at_fork(prepare => sub { push @log, 'g3 prepare' },
                              parent => $undo);
my $pid = eval { fork };
print "error: $@";
print "$_\n" for @log;
EOT
error: g1 refuses
g3 prepare
g2 prepare
shared parent
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a shared prepare hook that dies fails every holder');
my @log;
my $refuse = sub { die "shared refuses\n" };
my $g1 = XPerl::Fork::at_fork(prepare => $refuse,
                              parent => sub { push @log, 'g1 parent' });
my $g2 = XPerl::Fork::at_fork(prepare => sub { push @log, 'g2 prepare' },
                              parent => sub { push @log, 'g2 parent' });
my $g3 = XPerl::Fork::at_fork(prepare => $refuse,
                              parent => sub { push @log, 'g3 parent' });
my $g4 = XPerl::Fork::at_fork(prepare => sub { push @log, 'g4 prepare' },
                              parent => sub { push @log, 'g4 parent' });
my $pid = eval { fork };
print "error: $@";
print "$_\n" for @log;
EOT
error: shared refuses
g4 prepare
g4 parent
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'an abandoned fork unwinds in the inverse order');
my @log;
my $g1 = XPerl::Fork::at_fork(prepare => sub { push @log, 'g1 prepare' },
                              parent => sub { push @log, 'g1 parent' });
my $g2 = XPerl::Fork::at_fork(prepare => sub { die "g2 refuses\n" },
                              parent => sub { push @log, 'g2 parent' });
my $g3 = XPerl::Fork::at_fork(prepare => sub { push @log, 'g3 prepare' },
                              parent => sub { push @log, 'g3 parent'; die "g3 cleanup\n" });
my $g4 = XPerl::Fork::at_fork(prepare => sub { push @log, 'g4 prepare' },
                              parent => sub { push @log, 'g4 parent' });
my @warnings;
local $SIG{__WARN__} = sub { push @warnings, $_[0] };
my $pid = eval { fork };
print "error: $@";
print "$_\n" for @log;
print "warning: $_" for @warnings;
EOT
error: g2 refuses
g4 prepare
g3 prepare
g3 parent
g4 parent
warning: Fork parent hook main::__ANON__ failed while a fork was abandoned: g3 cleanup at - line 12.
EXPECT

fresh_perl_like(<<'EOT', qr/\Arefused: Cannot fork while fork prepare hooks are running.*\nforked\z/s, {}, 'a fork from inside a hook is refused');
my $refused;
my $g = XPerl::Fork::at_fork(prepare => sub {
    eval { my $pid = fork; exit 0 if defined $pid && !$pid; 1 } or $refused = $@;
});
my $pid = fork // die "fork: $!";
exit 0 unless $pid;
waitpid $pid, 0;
print "refused: $refused";
print "forked";
EOT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a dying warning handler does not hide the child');
my $g = XPerl::Fork::at_fork(parent => sub { die "parent hook\n" });
local $SIG{__WARN__} = sub { die "warn handler\n" };
my $pid = eval { fork };
die "fork: $!" unless defined $pid || $@;
exit 0 if defined $pid && !$pid;
print defined $pid && $pid ? "got the pid\n" : "lost the pid: $@";
print "reaped\n" if waitpid($pid, 0) == $pid;
EOT
got the pid
reaped
EXPECT

{
    my $out = fresh_perl(<<'EOT');
package Guard { sub DESTROY { print "DESTROY ran in ", ($$ == $main::parent ? 'parent' : 'child'), "\n" } }
our $parent = $$;
$| = 1;
{
    my $guard = bless {}, 'Guard';
    my $g = XPerl::Fork::at_fork(child => sub { exit 3 });
    my $pid = fork // die "fork: $!";
    waitpid $pid, 0;
    print "child exit: ", $? >> 8, "\n";
}
EOT
    like $out, qr/^child exit: 3$/m, 'exit in a child hook';
    unlike $out, qr/DESTROY ran in child/,
        'does not run the destructors of the parent\'s scopes';
}

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'each fork uses one snapshot of the hooks');
my (@log, $late);
my $g = XPerl::Fork::at_fork(
    prepare => sub {
        $late //= XPerl::Fork::at_fork(parent => sub { push @log, 'late parent' });
    },
    parent => sub { push @log, 'parent' },
);
for (1, 2) {
    my $pid = fork // die "fork: $!";
    exit 0 unless $pid;
    waitpid $pid, 0;
    push @log, '--';
}
print "$_\n" for @log;
EOT
parent
--
parent
late parent
--
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a dying prepare hook abandons the fork');
my @log;
my $g1 = XPerl::Fork::at_fork(prepare => sub { push @log, 'g1 prepare' },
                              parent => sub { push @log, 'g1 parent' });
my $g2 = XPerl::Fork::at_fork(prepare => sub { die "no fork today\n" },
                              parent => sub { push @log, 'g2 parent' });
my $g3 = XPerl::Fork::at_fork(prepare => sub { push @log, 'g3 prepare' },
                              parent => sub { push @log, 'g3 parent ' . ($_[0] // 'undef') });
my $g4 = XPerl::Fork::at_fork(parent => sub { push @log, 'g4 parent ' . ($_[0] // 'undef') });
my $pid = eval { fork };
print defined $pid ? "forked\n" : "error: $@";
print "$_\n" for @log;
EOT
error: no fork today
g3 prepare
g3 parent undef
EXPECT

SKIP: {
    skip $WINDOWS{pipe_open}, 1 if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a failed pipe abandons a piped open');
# Rerun under a low descriptor limit, so using them all up is quick.
unless ($ENV{FORK_HOOKS_LOW_FD}) {
    $ENV{FORK_HOOKS_LOW_FD} = 1;
    exec '/bin/sh', '-c', 'ulimit -n 32 && exec "$@"', 'sh',
        $^X, map("-I$_", @INC), $0;
    die "exec: $!";
}
my @log;
my $g = XPerl::Fork::at_fork(prepare => sub { push @log, 'prepare' },
                             parent => sub { push @log, 'parent ' . ($_[0] // 'undef') },
                             child => sub { push @log, 'child' });
# Use up the descriptors, leaving one free: too few for a pipe.
my @fh;
while (open my $fh, '<', $0) { push @fh, $fh }
close pop @fh;
my $pid = open my $pipe, '-|';
my $error = $!{EMFILE} ? 'EMFILE' : "$!";
@fh = ();
print defined $pid ? "opened\n" : "failed: $error\n";
print "$_\n" for @log;
EOT
failed: EMFILE
prepare
parent undef
EXPECT
}

{
    my $out = fresh_perl(<<'EOT');
my ($ran, @warnings);
$SIG{__WARN__} = sub { push @warnings, $_[0] };
my $g1 = XPerl::Fork::at_fork(parent => sub { die "first failure\n" });
my $g2 = XPerl::Fork::at_fork(parent => sub { $ran = 1 });
my $pid = fork;
die "fork: $!" unless defined $pid;
exit 0 unless $pid;
print "fork returned the child\n" if $pid;
print "other hook ran\n" if $ran;
print "reaped: ", (waitpid($pid, 0) == $pid ? 'yes' : 'no'), "\n";
print "warnings: ", scalar(@warnings), "\n";
print "warning: $_" for @warnings;
EOT
    like $out, qr/^fork returned the child$/m, 'a dying parent hook does not fail the fork';
    like $out, qr/^other hook ran$/m, 'the other parent hooks still run';
    like $out, qr/^reaped: yes$/m, 'the child can be waited for';
    like $out, qr/^warnings: 1$/m, 'one warning';
    like $out, qr/^warning: Fork parent hook main::__ANON__ failed after fork created child process -?\d+: first failure at - line \d+\.$/m,
        'the warning names the hook, the child and the failure';
}

{
    my $out = fresh_perl(<<'EOT');
$| = 1;
END { print "END ran\n" }
my $g1 = XPerl::Fork::at_fork(child => sub { die "child hook broke\n" });
my $g2 = XPerl::Fork::at_fork(child => sub { print "later hook ran\n" });
my $pid = fork // die "fork: $!";
if (!$pid) { print "child body\n"; exit 0 }
waitpid $pid, 0;
print "child exit: ", $? >> 8, "\n";
$g1 = $g2 = undef;
EOT
    like $out, qr/^\s*child hook broke$/m, 'a dying child hook reports its exception';
    like $out, qr/^Fork child hook main::__ANON__ failed/m,
        'wrapped in a diagnostic naming the hook';
    like $out, qr/^child exit: 120$/m, 'the child exits with EXIT_CHILD_HOOK_FAILED';
    unlike $out, qr/later hook ran|child body/, 'nothing more runs in the child';
    is scalar(() = $out =~ /^END ran$/mg), 1, 'END runs only in the parent';
}

is XPerl::Fork::EXIT_CHILD_HOOK_FAILED(), 120, 'EXIT_CHILD_HOOK_FAILED';

# Control flow cannot leave a hook. goto to a label before the loop would
# loop for ever if it escaped, so the guard counts the passes.
for my $jump ('goto OUT', 'last OUT', 'next OUT', 'redo OUT', 'last') {
    my $out = fresh_perl(<<"EOT");
\$| = 1;
my \$passes = 0;
OUT: for my \$i (1) {
    exit 9 if \$passes++;
    my \$g = XPerl::Fork::at_fork(child => sub { $jump });
    my \$pid = fork // die "fork: \$!";
    if (!\$pid) { print "child body\\n"; exit 0 }
    waitpid \$pid, 0;
    print "child exit: ", \$? >> 8, "\\n";
}
EOT
    like $out, qr/^child exit: 120$/m, "$jump in a child hook ends the child";
    my ($op) = $jump =~ /^(\w+)/;
    like $out, qr/Can't "$op" out of a fork hook/,
        "$jump in a child hook reports a contained escape";
    unlike $out, qr/child body/, "$jump in a child hook does not escape";
}

# The same jumps from a prepare hook abandon the fork with the error, and
# the loop around the fork carries on.
for my $jump ('goto OUT', 'last OUT', 'next OUT', 'redo OUT', 'last') {
    my ($op) = $jump =~ /^(\w+)/;
    my $out = fresh_perl(<<"EOT");
\$| = 1;
my \$passes = 0;
OUT: for my \$i (1) {
    exit 9 if \$passes++;
    my \$g = XPerl::Fork::at_fork(prepare => sub { $jump });
    my \$pid = eval { fork };
    print defined \$pid ? "forked\\n" : "error: \$@";
    print "loop carried on\\n";
}
print "after loop: \$passes\\n";
EOT
    like $out, qr/^error: Can't "$op" out of a fork hook/m,
        "$jump in a prepare hook fails the fork with a contained escape";
    like $out, qr/^loop carried on\nafter loop: 1$/m,
        "$jump in a prepare hook leaves the caller's loop running";
}

{
    my $out = fresh_perl(<<'EOT');
$| = 1;
END { print "END ran in $$\n" }
my $g = XPerl::Fork::at_fork(child => sub { exit 7 });
my $pid = fork // die "fork: $!";
if (!$pid) { print "child body\n"; exit 0 }
waitpid $pid, 0;
print "child exit: ", $? >> 8, "\n";
EOT
    like $out, qr/^child exit: 7$/m, 'exit in a child hook keeps its status';
    unlike $out, qr/child body/, 'the child does not return from fork';
    is scalar(() = $out =~ /^END ran/mg), 1, 'END blocks do not run in the child';
}

SKIP: {
    skip $WINDOWS{pipe_open}, 1 if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'piped open without a command runs the hooks');
my @log;
my $g = XPerl::Fork::at_fork(prepare => sub { push @log, 'prepare' },
                             parent => sub { push @log, 'parent' },
                             child => sub { print "child hook\n" });
my $pid = open my $fh, '-|';
die "open: $!" unless defined $pid;
if (!$pid) { print "child body\n"; exit 0 }
print while <$fh>;
close $fh;
print "$_\n" for @log;
EOT
child hook
child body
prepare
parent
EXPECT
}

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'commands do not run the hooks');
my $count = 0;
my $g = XPerl::Fork::at_fork(prepare => sub { $count++ },
                             parent => sub { $count++ });
system $^X, '-e', 'exit 3';
print "system: ", $? >> 8, "\n";
my $out = `$^X -le "print 42"`;
print "backticks: $out";
open my $fh, '-|', $^X, '-le', 'print 43' or die;
print "open: ", <$fh>;
close $fh;
print "hooks ran $count times\n";
EOT
system: 3
backticks: 42
open: 43
hooks ran 0 times
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'a false exception object still abandons the fork');
package Quiet { use overload bool => sub { 0 }, '""' => sub { "quiet\n" }, fallback => 1 }
my $g = XPerl::Fork::at_fork(prepare => sub { die bless [], 'Quiet' });
my $pid = eval { fork };
exit 0 if defined $pid && !$pid;
print defined $pid ? "forked\n" : "error: $@";
EOT
error: quiet
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'hooks leave $? alone');
my $g = XPerl::Fork::at_fork(prepare => sub { system $^X, '-e', 'exit 9' },
                             parent => sub { system $^X, '-e', 'exit 8' });
system $^X, '-e', 'exit 3';
my $pid = fork // die "fork: $!";
exit 0 unless $pid;
print '$? after fork: ', $? >> 8, "\n";
waitpid $pid, 0;
EOT
$? after fork: 3
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, '$SIG{__DIE__} sees a hook failure once');
my $seen = 0;
local $SIG{__DIE__} = sub { $seen++ };
my $g = XPerl::Fork::at_fork(prepare => sub { die "no\n" });
eval { fork };
print "prepare: $seen\n";
EOT
prepare: 1
EXPECT

SKIP: {
    skip $WINDOWS{usr1}, 1 if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'signals wait until the hooks are done');
my @log;
local $SIG{USR1} = sub { push @log, 'handler' };
my $g = XPerl::Fork::at_fork(prepare => sub { kill 'USR1', $$; push @log, 'prepare' },
                             parent  => sub { push @log, 'parent' });
my $pid = fork // die "fork: $!";
exit 0 unless $pid;
push @log, 'after fork';
waitpid $pid, 0;
print "$_\n" for @log;
EOT
prepare
parent
handler
after fork
EXPECT
}

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'output buffered by a prepare hook is written once');
my $file = "fork_hooks_$$.tmp";
open my $log, '>:encoding(UTF-8)', $file or die "open: $!";
my $g = XPerl::Fork::at_fork(prepare => sub { print $log "prepared\n" });
my $pid = fork // die "fork: $!";
if (!$pid) { close $log; exit 0 }
waitpid $pid, 0;
close $log;
open my $in, '<', $file or die "open: $!";
print <$in>;
close $in;
unlink $file;
EOT
prepared
EXPECT

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'exit in a child hook flushes layered handles');
pipe my $r, my $w or die "pipe: $!";
binmode $w, ':encoding(UTF-8)';
my $g = XPerl::Fork::at_fork(child => sub { print $w "from the child\n"; exit 0 });
my $pid = fork // die "fork: $!";
close $w;
print <$r>;
waitpid $pid, 0;
EOT
from the child
EXPECT

SKIP: {
    skip $WINDOWS{errno}, 1 if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', <<'EXPECT', {}, '$@ and $! survive the hooks');
my $g = XPerl::Fork::at_fork(parent => sub { eval { die "inner\n" }; $! = 1 });
eval { die "outer\n" };
$! = 2;
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
print "errno: ", $! + 0, "\n";
waitpid $pid, 0;
print "eval error: $@";
EOT
errno: 2
eval error: outer
EXPECT
}

SKIP: {
    require Config;
    skip 'no threads', 1 unless $Config::Config{useithreads};
    fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'hooks in a thread');
use threads;
$| = 1;
my @log;
sub FORK_PARENT { push @log, 'package parent' }
my $g = XPerl::Fork::at_fork(parent => sub { push @log, 'at_fork parent' });
my $got = threads->create(sub {
    my $pid = fork // die "fork: $!";
    if (!$pid) { exit 0 }
    waitpid $pid, 0;
    undef $g;
    join ',', @log;
})->join;
print "thread: $got\n";
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print "main: ", join(',', @log), "\n";
EOT
thread: package parent,at_fork parent
main: package parent,at_fork parent
EXPECT
}

# A failure whose rendering throws or jumps is rendered inside the
# protection: the fork still returns the PID, the warning falls back to
# the plain reference, and the signal hold is released.
SKIP: {
    skip $WINDOWS{usr1}, 6 if $^O eq 'MSWin32';
for my $render ('die "stringify died\n"', 'next OUTER') {
    my $out = fresh_perl(<<"EOT");
\$| = 1;
use warnings;
no warnings qw(exiting once);
package Bad { use overload '""' => sub { $render }, fallback => 1 }
my (\$usr1, \@pids, \@warnings) = (0);
\$SIG{USR1} = sub { \$usr1++ };
\$SIG{__WARN__} = sub { push \@warnings, \$_[0] };
my \$g1 = XPerl::Fork::at_fork(parent => sub { push \@pids, \$_[0] });
my \$g2 = XPerl::Fork::at_fork(parent => sub { die bless [], 'Bad' });
OUTER: for my \$pass (1, 2) {
    last if \$pass == 2;
    my \$pid = eval { fork };
    exit 0 if defined \$pid && !\$pid;
    print defined \$pid && \@pids && \$pid == \$pids[0]
        ? "pid returned\\n" : "fork: \$\@\\n";
}
print "loop done\\n";
print "warning: \$_" for \@warnings;
kill USR1 => \$\$;
my \$n = 0; \$n++ for 1 .. 1000;
print "signals: \$usr1\\n";
waitpid \$_, 0 for \@pids;
EOT
    like $out, qr/^pid returned\nloop done\n/, "render that does $render: fork returns the PID";
    like $out, qr/^warning: Fork parent hook main::__ANON__ failed after fork created child process \d+: ERROR_USER_REFERENCE Bad=ARRAY\(0x[0-9a-f]+\) \(\S+ line \d+\)/m,
        "render that does $render: the warning shows what the exception stores";
    like $out, qr/^signals: 1$/m, "render that does $render: signals are delivered afterwards";
}
}

SKIP: {
    skip $WINDOWS{usr1}, 1 if $^O eq 'MSWin32';
{
    my $out = fresh_perl(<<'EOT');
$| = 1;
package Bad { use overload '""' => sub { die "stringify died\n" }, fallback => 1 }
my ($usr1, @warnings) = (0);
$SIG{USR1} = sub { $usr1++ };
$SIG{__WARN__} = sub { push @warnings, $_[0] };
my $g1 = XPerl::Fork::at_fork(prepare => sub { die "prepare failed\n" });
my $g2 = XPerl::Fork::at_fork(prepare => sub { 1 },
                              parent => sub { die bless [], 'Bad' });
my $pid = eval { fork };
print "error: $@";
print scalar(@warnings), " warning\n";
kill USR1 => $$;
my $n = 0; $n++ for 1 .. 1000;
print "signals: $usr1\n";
EOT
    is $out, "error: prepare failed\n1 warning\nsignals: 1",
        'an abandoned fork keeps its own error when a cleanup render throws';
}
}

{
    my $out = fresh_perl(<<'EOT');
$| = 1;
package Bad { use overload '""' => sub { die "stringify died\n" }, fallback => 1 }
my $usr1 = 0;
$SIG{USR1} = sub { $usr1++ };
$SIG{__WARN__} = sub { };
my $g = XPerl::Fork::at_fork(parent => sub { die bless [], 'Bad' });
opendir my $dh, "/proc/$$/fd" or do { print "no /proc\n"; exit 0 };
my $before = () = readdir $dh;
my $pid = open my $fh, '-|';
defined $pid or die "open: $!";
if (!$pid) { print "from child\n"; exit 0 }
my $line = <$fh>;
close $fh;
rewinddir $dh;
my $after = () = readdir $dh;
print "read: $line";
print $before == $after ? "no leak\n" : "fds $before -> $after\n";
kill USR1 => $$;
my $n = 0; $n++ for 1 .. 1000;
print "signals: $usr1\n";
EOT
    SKIP: {
        skip 'no /proc', 1 if $out eq "no /proc";
        is $out, "read: from child\nno leak\nsignals: 1",
            'a piped open whose parent hook render throws leaks no descriptor';
    }
}

# The hold is the interpreter's, so a generator or task a hook runs does
# not lapse it, and a hook that sets $XPerl::Task::SIGNAL_HOLD without
# local leaves nothing behind.
SKIP: {
    skip $WINDOWS{usr1}, 8 if $^O eq 'MSWin32';
for my $case (
    [ 'a resumed generator'  => 'my $g = $outside; $g->()' ],
    [ 'a new generator'      => 'my $g = gen { kill USR1 => $$; my $n = 0; $n++ for 1 .. 1000; yield 1 }; $g->()' ],
    [ 'SIGNAL_HOLD set to 0' => '$XPerl::Task::SIGNAL_HOLD = 0; kill USR1 => $$; my $n = 0; $n++ for 1 .. 1000' ],
    [ 'SIGNAL_HOLD left set' => '$XPerl::Task::SIGNAL_HOLD = 7' ],
) {
    my ($what, $body) = @$case;
    for my $phase (qw(prepare parent)) {
        fresh_perl_is(<<"EOT", <<'EXPECT', {}, "$phase hook running $what: signals wait for the fork");
use generator;
\$| = 1;
our \$in_hook = 0;
my (\@seen, \@pids);
\$SIG{USR1} = sub { push \@seen, \$in_hook ? 'inside' : 'outside' };
my \$outside = gen { while (1) { kill USR1 => \$\$; my \$n = 0; \$n++ for 1 .. 1000; yield 1 } };
my \$g0 = XPerl::Fork::at_fork(parent => sub { push \@pids, \$_[0] });
my \$g = XPerl::Fork::at_fork($phase => sub { local \$in_hook = 1; $body; 1 });
my \$pid = fork // die "fork: \$!";
if (!\$pid) { require POSIX; POSIX::_exit(0) }
my \$before = \@seen;
kill USR1 => \$\$;
my \$n = 0; \$n++ for 1 .. 1000;
print grep(\$_ eq "inside", \@seen) ? "ran inside a hook\\n" : "never inside a hook\\n";
print "delivered after\\n" if \@seen > \$before;
print "pid ok\\n" if \$pid == \$pids[0];
waitpid \$pid, 0;
EOT
never inside a hook
delivered after
pid ok
EXPECT
    }
}
}

# A child hook that dies with an object has the object rendered in its
# report, as the parent's warning does. If rendering exits or dies, the
# report names the hook and gives what the exception stores, read
# without running Perl code, and the child ends with status 120.
for my $case (
    [ 'renders'   => q{"OBJ-STRING"},          qr/^Fork child hook main::__ANON__ failed\n  OBJ-STRING$/m ],
    [ 'exits'     => q{exit 47},               qr/^Fork child hook main::__ANON__ failed.*\n  ERROR_USER_REFERENCE Obj=ARRAY\(0x[0-9a-f]+\) \(\S+ line 2\)/m ],
    [ 'dies'      => q{die "render died\n"},   qr/^Fork child hook main::__ANON__ failed\n  ERROR_USER_REFERENCE Obj=ARRAY\(0x[0-9a-f]+\) \(\S+ line 2\)/m ],
) {
    my ($what, $render, $want) = @$case;
    my $out = fresh_perl(<<"EOT");
package Obj { use overload '""' => sub { $render }, fallback => 1 }
my \$g = XPerl::Fork::at_fork(child => sub { die bless [], 'Obj' });
my \$pid = fork // die "fork: \$!";
if (\$pid) { waitpid \$pid, 0; print "status ", \$? >> 8, "\\n" }
EOT
    like $out, $want, "a child hook object whose render $what: the report";
    like $out, qr/^status 120$/m, "a child hook object whose render $what: status 120";
}

# XPerl::Fork::fork_for_exec() runs no hooks of any kind, so a child that
# only execs a command does not depend on every child hook succeeding.
SKIP: {
    skip $WINDOWS{fork_for_exec}, 1 if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'fork_for_exec runs no hooks');
$| = 1;
my @log;
package Lib {
    sub FORK_PREPARE { push @log, 'prepare' }
    sub FORK_PARENT  { push @log, 'parent' }
    sub FORK_CHILD   { die "child hook\n" }
}
my $pid = XPerl::Fork::fork_for_exec() // die "fork: $!";
if (!$pid) { exec $^X, '-le', 'print "command ran"' or POSIX::_exit(99) }
waitpid $pid, 0;
print "status $?\n";
print "hooks: [@log]\n";
EOT
command ran
status 0
hooks: []
EXPECT
}

# It is allowed inside hooks, where a hooked fork is refused, so a child
# hook can start a helper command.
SKIP: {
    skip $WINDOWS{fork_for_exec}, 1 if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'fork_for_exec inside hooks');
$| = 1;
my @helpers;
my $g = XPerl::Fork::at_fork(
    prepare => sub {
        my $pid = XPerl::Fork::fork_for_exec() // die "fork: $!";
        if (!$pid) { exec $^X, '-e', 'exit 3' or POSIX::_exit(99) }
        push @helpers, $pid;
    },
    child => sub {
        my $pid = XPerl::Fork::fork_for_exec() // die "fork: $!";
        if (!$pid) { exec $^X, '-le', 'print "helper ran"' or POSIX::_exit(99) }
        waitpid $pid, 0;
        print "helper status $?\n";
    },
);
my $pid = fork // die "fork: $!";
if (!$pid) { print "child body\n"; exit 0 }
waitpid $pid, 0;
print "child status $?\n";
waitpid $_, 0 and print "prepare helper status ", $? >> 8, "\n" for @helpers;
EOT
helper ran
helper status 0
child body
child status 0
prepare helper status 3
EXPECT
}

SKIP: {
    skip $WINDOWS{fork_for_exec}, 1 if $^O eq 'MSWin32';
fresh_perl_like(<<'EOT', qr/^Usage: XPerl::Fork::fork_for_exec\(\)/,
&XPerl::Fork::fork_for_exec(1);
EOT
                {}, 'fork_for_exec takes no arguments');
}

# IPC::Open3 forks with fork_for_exec unless the command is "-", whose
# child returns into Perl code and runs the child hooks.
SKIP: {
    skip $WINDOWS{pipe_open}, 1 if $^O eq 'MSWin32';
fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'open3 children and child hooks');
use IPC::Open3;
$| = 1;
my $g = XPerl::Fork::at_fork(child => sub { die "child hook failed\n" });
my $pid = open3(my $in, my $out, undef, $^X, '-le', 'print "command ran"');
print scalar <$out>;
waitpid $pid, 0;
print "command status $?\n";
undef $g;
$g = XPerl::Fork::at_fork(child => sub { print STDOUT "child hook ran\n" });
$pid = open3($in, $out, undef, '-');
if (!$pid) { print "perl child\n"; exit 0 }
print while <$out>;
waitpid $pid, 0;
print "perl child status $?\n";
EOT
command ran
command status 0
child hook ran
perl child
perl child status 0
EXPECT
}

fresh_perl_is(<<'EOT', <<'EXPECT', {}, 'at_fork in void context needs permanent');
my @log;
sub install { XPerl::Fork::at_fork(parent => sub { push @log, 'scoped' }) }
eval { install(); 1 } and print "void context lived\n";
print $@ =~ /^XPerl::Fork::at_fork in void context would drop its guard at once: keep the returned guard, or pass permanent => 1 at/
    ? "refused\n" : "other: $@";
print ${^ERROR_OBJ}->has_diagnostic('ERROR_FORK_AT_FORK_VOID_CONTEXT')
    ? "diagnostic\n" : "no diagnostic\n";
my $guard = install();
my @none = XPerl::Fork::at_fork(parent => sub { push @log, 'permanent' },
                                permanent => 1);
print scalar(@none), "\n";
eval { XPerl::Fork::at_fork(parent => sub { push @log, 'zero' },
                            permanent => 0); 1 }
    or print "permanent => 0 is still void\n";
my $pid = fork // die "fork: $!";
if (!$pid) { exit 0 }
waitpid $pid, 0;
print "$_\n" for @log;
EOT
refused
diagnostic
0
permanent => 0 is still void
scoped
permanent
EXPECT


done_testing();
