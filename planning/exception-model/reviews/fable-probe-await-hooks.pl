# Cross-review probe for Astra's X1 and X5.
# Run from the probe build: ./perl -Ilib FILE
#
# Which awaits run $SIG{__DIE__}, and what a one-variable catch can
# still reach.  The awaits stay in the sub that localizes the hook,
# because a task started from here does not see that local value.
use xperl;
use builtin qw(refaddr);
use XPerl::Exception ();

my $hooks = 0;

my $main = async sub () {
    local $SIG{__DIE__} = sub { $hooks++ };

    # A task whose body died. The failure was delivered inside the task.
    my $died = (async sub () { await XPerl::Task->delay(0); die "boom\n" })->();
    for my $n (1, 2) {
        my $before = $hooks;
        try { await $died }
        catch ($v, $e) { say "body-died await $n hooks +", $hooks - $before }
    }

    # A task rejected with an exception nobody has thrown.
    my $fresh    = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
    my $rejected = XPerl::Task->rejected($fresh);
    for my $n (1, 2) {
        my $before = $hooks;
        try { await $rejected }
        catch ($v, $e) { say "rejected-fresh await $n hooks +", $hooks - $before }
    }

    # A task cancelled with the default reason.
    my $cancelled = XPerl::Task->delay(10);
    $cancelled->cancel;
    for my $n (1, 2) {
        my $before = $hooks;
        try { await $cancelled }
        catch ($v, $e) { say "cancelled await $n hooks +", $hooks - $before }
    }

    # A one-variable catch: where is the canonical exception?
    my $obj = bless {}, 'My::Err';
    try { die $obj }
    catch ($v) {
        say 'one-var object: v is the object ',
            (refaddr($v) == refaddr($obj) ? 1 : 0),
            ', ERROR_OBJ ', defined ${^ERROR_OBJ} ? 'set' : 'undef';
    }
    try { die "text\n" }
    catch ($v) {
        say 'one-var text: v is ', ref($v),
            ', ERROR_OBJ ', defined ${^ERROR_OBJ} ? 'set' : 'undef';
    }
};
run($main->());
