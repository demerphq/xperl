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
        my $rx = qr/(a)(?P<x>b)(?<y>c)\g{x}\k{y}(?P=x)\k<y>/n;
        print qq{$1 $2 $#+} if re::_is_nurex($rx) && q{abcbcbc} =~ $rx;
    }, stderr => 1),
       'b c 2', '/n counts only named captures');

    like(runperl(prog => q{qr/\k<absent>(?<x>a)/}, stderr => 1),
         qr/Reference to nonexistent named group/,
         'reject a name still missing at the end of the pattern');

    for my $call (qw((?2) (?-3) (?+1) (?&absent))) {
        my $error = runperl(prog => "qr/(?|(a)|(b))$call/", stderr => 1);
        like($error, qr/Reference to nonexistent (?:named )?group/,
             "reject unresolved call $call after branch reset");
    }

    like(runperl(prog => q{qr/(?(DEFINE)(a)|(b))/}, stderr => 1),
         qr/does not allow branches/, 'DEFINE cannot have an else arm');
    like(runperl(prog => q{qr/(?(R&absent)a|b)/}, stderr => 1),
         qr/Reference to nonexistent named group/,
         'reject an unknown name in a recursion condition');

    is(runperl(prog => q{
        my $source = q{(?&z)} . (q{(a)} x 60) . q{(?<z>b|c)(?61)};
        my $rx = qr/$source/;
        my $text = q{c} . (q{a} x 60) . q{bc};
        print qq{$#+ $-[61] $+{z} $+[0]}
            if re::_is_nurex($rx) && $text =~ $rx;
    }, stderr => 1), '61 61 b 63', 'calls on both sides of a late definition');

    is(runperl(prog => q{
        my $rx = qr/(?=(?<x>ab))|ab|c/;
        die q{wrong engine} unless re::_is_nurex($rx);
        my $s = chr(0x100).q{abc};
        for (1..4) {
            last unless $s =~ /$rx/g;
            print $-[0], q{..}, $+[0], q{:}, $+{x} // q{-}, q{ };
        }
    }, stderr => 1), '1..1:ab 1..3:- 3..4:- ',
       'global lookahead can retry a consuming arm at the same position');

    is(runperl(prog => q{
        my $rx = qr/(?=b)|b|/;
        die q{wrong engine} unless re::_is_nurex($rx);
        my $s = q{ab};
        for (1..5) {
            last unless $s =~ /$rx/g;
            print $-[0], q{..}, $+[0], q{ };
        }
    }, stderr => 1), '0..0 1..1 1..2 2..2 ',
       'global lookahead progresses past empty matches');

    is(runperl(prog => q{
        my $rx = qr/a(?=bc)b|a|b|c/;
        die q{wrong engine} unless re::_is_nurex($rx);
        for my $s (q{abcb}, q{ab}) {
            while ($s =~ /$rx/g) {
                print $-[0], q{..}, $+[0], q{ };
            }
            print qq{\n};
        }
    }, stderr => 1), "0..2 2..3 3..4 \n0..1 1..2 \n",
       'lookahead leaves later input and shorter consuming arms available');

    for my $body ('a{256}', 'xa{0,255}', 'a+', '(?R)') {
        like(runperl(prog => "qr/(?<=$body)b/;", stderr => 1),
             qr/Lookbehind longer than 255 not implemented/,
             "reject lookbehind with width beyond the limit in $body");
    }

    like(runperl(prog => q{
        qr/(?<=(?&x))b(?(DEFINE)(?<x>a(?&y))(?<y>b(?&x)))/;
    }, stderr => 1), qr/Lookbehind longer than 255 not implemented/,
       'a cycle of calls in lookbehind has no finite upper bound');

    like(runperl(prog => q{qr/(?<=(a|aa))b/;}, stderr => 1),
         qr/Variable length positive lookbehind with capturing is experimental/,
         'warn about a capture inside variable length lookbehind');

    is(runperl(prog => q{
        my $rx = qr/ a b # quantify the b
                      + c /x;
        print $& if re::_is_nurex($rx) && q{abbc} =~ $rx;
    }, stderr => 1), 'abbc', '/x skips comments before a quantifier');
}

done_testing();
