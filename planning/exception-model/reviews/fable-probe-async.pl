# Probe for the exception proposal review: the async claims in 3.8 and 8.3.
# Run from the probe build:  ./perl -Ilib THIS_FILE
use v5.36;
use xperl;
use builtin qw(refaddr);
use XPerl::Task::Group;

sub codes ($e) { join ', ', map { $_->code } @{ $e->contents } }

say 'builtin::does exists: ', defined &builtin::does ? 'yes' : 'no',
    '; builtin::package_does exists: ', defined &builtin::package_does ? 'yes' : 'no';

my $main = async sub () {
    # Two awaiters of one failed task; the first rethrows with die.
    my $task = (async sub () { cede; die "task failed\n" })->();
    my (@seen, @addr);
    my $first = (async sub () {
        try {
            try { await $task } catch ($v, $e) { push @addr, refaddr $e; die $e }
        }
        catch ($v, $e) { }
    })->();
    my $second = (async sub () {
        await $first;
        try { await $task } catch ($v, $e) { push @addr, refaddr $e; push @seen, codes($e) }
    })->();
    await $second;
    say 'same object for both awaiters: ', ($addr[0] == $addr[1] ? 'yes' : 'no');
    say "second awaiter saw: @seen";

    # A cancelled task: what its waiter gets, and whether the body sees it.
    my $body_caught = 0;
    my $victim = (async sub () {
        try { await XPerl::Task->delay(5) } catch ($v, $e) { $body_caught++ }
    })->();
    cede;
    $victim->cancel;
    try { await $victim }
    catch ($v, $e) {
        say 'waiter of a cancelled task: ', codes($e), ' class ', ref $e->contents->[0];
        say 'isa Error: ', ($e->contents->[0] isa XPerl::Diagnostic::Error ? 1 : 0);
    }
    say "catch in the cancelled body ran: $body_caught";

    # Group: one member fails; what a waiter on a sibling receives.
    my ($sibling, $group_error, $sibling_error);
    my $group = XPerl::Task::Group->start(sub ($g) {
        $sibling = $g->spawn(sub { await XPerl::Task->delay(5); 1 });
        $g->spawn(sub { cede; die "member failed\n" });
        return 1;
    });
    try { await $group->join } catch ($v, $e) { $group_error = $e }
    try { await $sibling } catch ($v, $e) { $sibling_error = $e }
    say 'group join: ', $group_error ? codes($group_error) : 'no error';
    say 'sibling waiter: ', $sibling_error ? codes($sibling_error) : 'no error';
    say 'same object: ', ($group_error && $sibling_error
        && refaddr($group_error) == refaddr($sibling_error) ? 'yes' : 'no');
};
$SIG{ALRM} = sub { die "probe timed out\n" };
alarm 20;
run($main->());
