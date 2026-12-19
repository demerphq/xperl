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
        my $seen = q{};
        my $rx = qr/^(?|(a)|(b))(?{ $seen .= $1 })(??{ $1 })$/;
        print $seen if re::_is_nurex($rx) && q{bb} =~ $rx;
    }, stderr => 1), 'b', 'code and a dynamic subpattern read a reset capture');

    is(runperl(prog => q{
        my $rx = qr/^(?:(?<a>a)|(?<b>b))(?(?{defined $+{a}})b|a)$/;
        print 0 + ($_ =~ $rx) for qw(aa ab ba bb);
    }, stderr => 1), '0110', 'a code condition can inspect a named capture');

    is(runperl(prog => q{
        my $seen = q{};
        my $part = qr/([ab])(?{ $seen .= $^N })/;
        my $rx = qr/^$part$part$/;
        print $seen if re::_is_nurex($rx) && q{ab} =~ $rx;
    }, stderr => 1), 'ab', 'interpolated blocks keep their lexical pad');

    is(runperl(prog => q{
        use re qw(eval);
        my $p = q{(a)(?{ $seen .= $1 })(??{ $1 })};
        my $rx = qr/$p/;
        print $seen if re::_is_nurex($rx) && q{aa} =~ $rx;
    }, stderr => 1), 'a', 're eval authorizes blocks in a runtime string');

    for my $pattern ('(??{0})', 'foo|(?{0})bar') {
        my $out = runperl(prog => 'my $p = q{'.$pattern.'}; qr/$p/;', stderr => 1);
        like($out, qr/Eval-group not allowed at runtime/,
             "reject runtime code in $pattern without re eval");
    }
    my $out = runperl(
        prog => q{
            for my $pat (q{foo|(?{0})bar}, q{foo|bar}) {
                my $re = eval { qr/$pat/ };
                print $@ ? q{error} : re::_is_nurex($re) ? q{tree} : q{core};
            }
        },
        stderr => 1,
    );
    is($out, 'errortree', 'recover after rejecting unauthorized runtime code');

    is(runperl(prog => q{
        my $rx = qr/^(??{ chr 0x100 }).$/;
        print q{ok} if re::_is_nurex($rx) && (chr(0x100) x 2) =~ $rx;
    }, stderr => 1), 'ok', 'compile a wide string returned by a code block');
}

done_testing();
