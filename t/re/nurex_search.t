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
        use re qw(regmust);
        for my $rx (qr/abc(*COMMIT)longer/, qr/(a(*ACCEPT)){2}longer/,
                    qr/(?:a(*SKIP))?longer/, qr/aa(*THEN)longer/) {
            print q{[}, join(q{|}, regmust($rx)), q{]};
        }
    }, stderr => 1), '[abc|][a|][|][aa|]',
       'only required text before a cut or early success can filter starts');

    is(runperl(prog => q{
        use re qw(regmust);
        for my $rx (qr/.*foo/, qr/..foo/, qr/foo\d+bar/, qr/^(bar)+/,
                    qr/^(a|b)foo/, qr/(foo)?/, qr/(foo|bar)/, qr/(*ACCEPT)foo/) {
            print q{[}, join(q{|}, regmust($rx)), q{]};
        }
    }, stderr => 1), '[|foo][foo|][foo|bar][bar|][foo|][|][|][|]',
       'fixed and floating checks come from required paths only');

}

done_testing();
