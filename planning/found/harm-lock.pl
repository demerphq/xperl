# A source which holds a lock for as long as it is alive, and a consumer
# whose defer block needs that lock. The consumer declares the source after
# its defer block, so that the source goes first when the scope is left.
use xperl;
use Fcntl qw(:flock);

my $path = "/tmp/claude-0/s/333605684333/scratchpad/fuzz/iter-lifetime/harm-lock.data";

sub reset_file () {
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} "row $_\n" for 1 .. 3;
    close $fh or die $!;
    return;
}

# Rows of the file, read under an exclusive lock which is held until the
# generator has finished or has been dropped.
sub locked_rows () {
    open my $fh, '<', $path or die "$path: $!";
    flock $fh, LOCK_EX or die "lock: $!";
    return gen {
        defer { close $fh }
        while (defined(my $line = readline $fh)) {
            chomp $line;
            yield $line;
        }
        return;
    };
}

# What the consumer's defer block does: append a trailer under the lock.
sub append_trailer ($note) {
    open my $out, '>>', $path or die "$path: $!";
    if (!flock $out, LOCK_EX | LOCK_NB) {
        say "    defer: cannot lock, the reader still holds it ($note)";
        return;
    }
    print {$out} "trailer\n";
    close $out or die $!;
    say "    defer: trailer written ($note)";
    return;
}

my %consumer = (
    'for (iter($rows))' => sub ($note) {
        defer { append_trailer($note) }
        my $rows = locked_rows();
        for my $row (iter($rows)) { die "bad row\n" if $row eq 'row 2' }
        return;
    },
    'while (my ($row) = iter($rows))' => sub ($note) {
        defer { append_trailer($note) }
        my $rows = locked_rows();
        while (my ($row) = iter($rows)) { die "bad row\n" if $row eq 'row 2' }
        return;
    },
    'step and items' => sub ($note) {
        defer { append_trailer($note) }
        my $rows = locked_rows();
        while ($rows->step) {
            for my $row ($rows->items) { die "bad row\n" if $row eq 'row 2' }
        }
        return;
    },
    'direct calls' => sub ($note) {
        defer { append_trailer($note) }
        my $rows = locked_rows();
        while (my ($row) = $rows->()) { die "bad row\n" if $row eq 'row 2' }
        return;
    },
    'for (iter($rows)), undef $rows first' => sub ($note) {
        my $rows;
        defer { undef $rows; append_trailer($note) }
        $rows = locked_rows();
        for my $row (iter($rows)) { die "bad row\n" if $row eq 'row 2' }
        return;
    },
    'for (iter($rows)) in a do block' => sub ($note) {
        defer { append_trailer($note) }
        eval {
            my $rows = locked_rows();
            for my $row (iter($rows)) { die "bad row\n" if $row eq 'row 2' }
            1;
        } or die $@;
        return;
    },
);

for my $form ('for (iter($rows))', 'while (my ($row) = iter($rows))',
              'step and items', 'direct calls',
              'for (iter($rows)), undef $rows first',
              'for (iter($rows)) in a do block')
{
    say $form;
    reset_file();
    eval { $consumer{$form}->('early exit by die'); 1 } or print "    died: $@";
}
unlink $path;
