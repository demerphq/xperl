# Checks for the fixes that follow Astra's check of the applied review.
# Run from the probe build: ./perl -Ilib path/to/fable-probe-apply-fixes.pl
use xperl;
use builtin qw(refaddr);
use XPerl::Exception ();

sub same ($a, $b) { ref $a && ref $b && refaddr($a) == refaddr($b) ? 1 : 0 }

# X4: an exception that was already delivered, stored by rejected() and
# by cancel().  Does the first await run $SIG{__DIE__}?
my $delivered;
try { die "boom\n" }
catch ($v, $e) { $delivered = $e }

my $hooks = 0;

my $main = async sub () {
    local $SIG{__DIE__} = sub { $hooks++ };

    my $rejected = XPerl::Task->rejected($delivered);
    for my $n (1, 2) {
        my $before = $hooks;
        try { await $rejected }
        catch ($v, $e) {
            say "rejected-delivered await $n hooks +", $hooks - $before,
                ' same ', same($e, $delivered);
        }
    }

    my $cancelled = XPerl::Task->delay(10);
    $cancelled->cancel($delivered);
    for my $n (1, 2) {
        my $before = $hooks;
        try { await $cancelled }
        catch ($v, $e) {
            say "cancelled-delivered await $n hooks +", $hooks - $before,
                ' same ', same($e, $delivered);
        }
    }
};
run($main->());

# X1: which appended carrier changes the compatibility value?
my $first  = bless {}, 'First';
my $second = bless {}, 'Second';

my ($first_exception, $second_carrier);
try { die $second }
catch ($v, $e) { $second_carrier = $e->contents->[0] }

# The exception already has a carrier: a second one changes nothing.
try { die $first }
catch ($v, $e) { $first_exception = $e }
$first_exception->append($second_carrier);
try { die $first_exception }
catch ($v, $e) {
    say 'carrier appended after a carrier: value is ', ref $v,
        ', roots ', join ',', map { $_->code } $e->contents->@*;
}

# The exception has no carrier: the appended one becomes the value.
my $text_exception;
try { die "text\n" }
catch ($v, $e) { $text_exception = $e }
$text_exception->append($second_carrier);
try { die $text_exception }
catch ($v, $e) {
    say 'carrier appended to a text failure: value is ', ref $v,
        ', roots ', join ',', map { $_->code } $e->contents->@*;
}

# 7.8: a one-variable catch of a text failure holds the exception.
try { die "text\n" }
catch ($v) { say 'one-variable catch of a text failure: value is ', ref $v }
