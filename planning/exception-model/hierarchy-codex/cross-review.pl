use strict;
use warnings;
use async;
use Scalar::Util qw(refaddr);
use feature qw(class isa);
no warnings 'experimental::class';

role CrossReviewRole {}
my $reason = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_ABANDONED');
my $task;

async sub stop_here () {
    $task->cancel($reason);
    await XPerl::Task->delay(0);
}

$task = stop_here();
my $ok = eval { run($task); 1 };
my $caught = ${^ERROR_OBJ};
die "custom reason lost" if $ok || refaddr($caught) != refaddr($reason);
print "same reason: ", $caught->contents->[0]->code, "\n";

my $d = $reason->contents->[0];
my $class = ref $d;
{
    no strict 'refs';
    local @{$class . '::ISA'} = (@{$class . '::ISA'}, 'CrossReviewRole');
    printf "isa=%d does=%d DOES=%d\n", ($d isa CrossReviewRole),
        ($d does CrossReviewRole), $d->DOES('CrossReviewRole');
}
