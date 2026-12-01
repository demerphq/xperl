use strict;
use warnings;
use Test::More;
use FindBin;
use Digest::SHA qw(sha256_hex);

my $vendor = "$FindBin::Bin/../libuv";
open my $files, '<', "$vendor/FILES" or die $!;
my @paths = map { chomp; $_ } <$files>;
close $files or die $!;
for my $name (qw(UPSTREAM_SHA256SUMS SHA256SUMS)) {
    open my $sums, '<', "$vendor/$name" or die $!;
    my (@listed, %digests);
    while (<$sums>) {
        /^([a-f0-9]{64})  (.+)\n$/ or die "Malformed $name entry";
        push @listed, $2;
        $digests{$2} = $1;
    }
    close $sums or die $!;
    is_deeply(\@listed, \@paths, "$name covers the imported paths");
    next unless $name eq 'SHA256SUMS';
    for my $path (@paths) {
        open my $file, '<:raw', "$vendor/$path" or die $!;
        my $bytes = do {local $/; <$file>};
        close $file or die $!;
        is(sha256_hex($bytes), $digests{$path}, "$path matches the shipped digest");
    }
}
done_testing();
