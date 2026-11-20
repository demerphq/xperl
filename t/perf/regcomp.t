#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;
use Config;

plan tests => 1;
watchdog(60);

sub peak_memory_kb {
    open my $status, '<', '/proc/self/status' or return;
    while (<$status>) {
        return $1 if /^VmHWM:\s+(\d+)\s+kB/;
    }
    return;
}

SKIP: {
    skip 'ASan quarantine obscures peak live allocation', 1
        if join(' ', @Config{qw(cc ccflags ld ldflags)}) =~ /-fsanitize=\S*address/;
    my $before = peak_memory_kb();
    skip 'peak memory usage is unavailable', 1 unless defined $before;

    my $source = '(' . 'a?' x 1500 . ')' . '(?1)' x 1000;
    my $re = qr/$source/;
    my $growth = peak_memory_kb() - $before;

    # Leave room for allocator overhead without allowing lists for every call.
    my $limit_kb = 128 * 1024;
    cmp_ok($growth, '<', $limit_kb,
           'subpattern study releases scratch lists between calls');
    diag("peak memory grew by $growth kB") if $growth >= $limit_kb;
}

watchdog(0);
