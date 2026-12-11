# As harm-lock.pl, but the consumer's defer block waits for the lock. With
# the source still alive the process waits for itself; an alarm ends that.
use xperl;
use Fcntl qw(:flock);

my $path = "/tmp/claude-0/s/333605684333/scratchpad/fuzz/iter-lifetime/harm-deadlock.data";
my $form = shift // 'iter';

open my $init, '>', $path or die "$path: $!";
print {$init} "row $_\n" for 1 .. 3;
close $init or die $!;

sub locked_rows () {
    open my $fh, '<', $path or die "$path: $!";
    flock $fh, LOCK_EX or die "lock: $!";
    return gen {
        defer { close $fh }
        while (defined(my $line = readline $fh)) { chomp $line; yield $line }
        return;
    };
}

sub consume () {
    defer {
        open my $out, '>>', $path or die "$path: $!";
        local $SIG{ALRM} = sub { say "$form: defer block still waiting for the lock after 2s"; unlink $path; exit 1 };
        alarm 2;
        flock $out, LOCK_EX or die "lock: $!";
        alarm 0;
        say "$form: defer block got the lock";
    }
    my $rows = locked_rows();
    if ($form eq 'iter') {
        for my $row (iter($rows)) { return if $row eq 'row 2' }
    }
    else {
        while ($rows->step) { for my $row ($rows->items) { return if $row eq 'row 2' } }
    }
    return;
}

consume();
unlink $path;
