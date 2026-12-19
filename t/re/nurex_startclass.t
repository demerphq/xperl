#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
    skip_all('requires -DPERL_NUREX') unless defined &re::_is_nurex;
}

use strict;
use warnings;

{
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{
        my $s = chr(0x100) . q{xabba2};
        print $-[0], q{ }, $1 if $s =~ /([ab]+)\d/;
        print q{ }, $-[0], q{ }, $1 if $s =~ /x?([ab]+)\d/;
    }, stderr => 1), '2 abba 1 abba',
       'a start class inside a capture cannot skip an optional prefix');

    my $starts = runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/(?iu)(ss)(?1)/;
        my $word = qr/\bword/;
        print $-[0] if qq{x\xDF\xDF} =~ $rx;
    }, stderr => 1);
    like($starts, qr/start class #\d+.*stclass EXACTFUP <ss>.*stclass BOUND.*1/s,
         'folded words before calls and word boundaries can filter starts');

    like(runperl(prog => q{
        use re Debug => qw(OPTIMISE DUMP);
        my $rx = qr/(?=[abc])[bcd]/;
    }, stderr => 1), qr/lookahead #\d+ restricts the start class\n.*stclass ANYOFM\[bc\]/s,
       'a required lookahead intersects the consuming start class');

}

done_testing();
