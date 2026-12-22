#!./perl

# Results of m//g that hold only under the rules a perl built with
# -DPERL_LEGACY_GLOBAL_MATCH_PROGRESS keeps: a match that begins before
# pos() may end at it, and counts as empty when its length equals the
# fixed width of the text before \G. These assertions came from
# t/re/pat.t and t/re/nurex_search.t. See t/re/global_progress.t for
# the rules of a default build.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;
use Config;

skip_all('needs a perl built with PERL_LEGACY_GLOBAL_MATCH_PROGRESS')
    unless grep { $_ eq 'PERL_LEGACY_GLOBAL_MATCH_PROGRESS' }
        Config::non_bincompat_options();

{
    my $s = '123';
    pos($s) = 1;
    my @a = $s =~ /(\d)\G/g; # this infinitely looped up till 5.19.1
    is("@a", "1", '\G looping');
}

{
    my $s = 'abc';
    pos($s) = 1;
    my @got;
    push @got, $1 if $s =~ /(.)\G/g;
    push @got, 'again' if $s =~ /(.)\G/g;
    is("@got", 'a', 'text before \G does not count as progress under /g');
}

{
    my $subject = 'xxx';
    our $REGMARK;
    local $REGMARK;
    pos($subject) = 1;
    ok($subject =~ /x(*ACCEPT:skipped)|.\G/g,
       'a later alternative can match before pos through \G');
    is($REGMARK, 1, 'a rejected ACCEPT does not leave its mark');
}

{
    my $subject = 'ABC';
    pos($subject) = 1;
    my @got;
    while ($subject =~ /(.\G)/g) {
        push @got, "$-[0]-$+[0]";
        last if @got == 6;
    }
    is("@got", '0-1', 'a branch using \G can start before pos');
}

done_testing();
