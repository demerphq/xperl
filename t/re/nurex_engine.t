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

# The engine is selected before the program is compiled. Keep the child
# programs independent of modules whose patterns are still unsupported.
for my $mode (undef, '', qw(0 1 00 0.0 false invalid)) {
    local $ENV{PERL_NUREX};
    if (defined $mode) {
        $ENV{PERL_NUREX} = $mode;
    }
    else {
        delete $ENV{PERL_NUREX};
    }
    my $name = defined $mode ? "'$mode'" : 'unset';
    my $want = $mode ? 1 : 0;
    my $out = runperl(
        prog => q{
            my $constant = qr/abc|def/;
            $ENV{PERL_NUREX} = !$ENV{PERL_NUREX};
            my $source = q{a.end|b.end};
            my $dynamic = qr/$source/;
            my $again = qr/$constant/;
            my $eval = eval q{qr/(?:a(?:cd){30}z|b(?:cd){30}x)/};
            die $@ if $@;
            print 0 + re::_is_nurex($_) for $constant, $dynamic, $again, $eval;
            print q{ matched} if q{abcdef} =~ $constant
                              && q{a3end} =~ $dynamic
                              && q{def} =~ $again
                              && (q{b}.(q{cd} x 30).q{x}) =~ $eval;
        },
        stderr => 1,
    );
    is($out, ($want x 4).' matched', "engine selected at startup with $name");
}

{
    local $ENV{PERL_NUREX} = 1;
    my $trace = runperl(prog => q{
        use re Debug => qw(PARSE OPTIMISE OPTIMISEM DUMP);
        my $rx = qr/(?|cat(?<w>s)|dog(?<w>y))\k<w>/;
        print q{matched} if re::_is_nurex($rx) && q{dogyy} =~ $rx;
    }, stderr => 1);
    like($trace, qr/Nu-regex AST.*physical=1 logical=1.*physical=2 logical=1/s,
         'the tree distinguishes physical captures in a branch reset');
    like($trace, qr/backref .*name=w physical=1,2/,
         'the bound name lists each physical capture');
    like($trace, qr/Nu-regex plan.*2 arms -> jump trie EXACT.*"dog" -> continue at #10.*Final program.*matched/s,
         'debug compilation retains the selected compiler through emission');

    my $cursor = runperl(prog => q{
        use re Debug => qw(CURSOR);
        my $rx = qr/(a+|b)/;
    }, stderr => 1);
    like($cursor, qr/<a\+\|b\)>.*?\|\s*1\|.*?<\+\|b\)>.*?quantifier.*?next alternative.*?close group.*?end pattern/s,
         'the cursor follows input through a quantified alternative');
    like($cursor, qr/#(\d+)\s+open capture physical=1 logical=1.*?#\1\s+close capture/s,
         'the cursor identifies both ends of a capture by the same tree node');
    unlike($cursor, qr/Nu-regex AST|Final program|Nu-regex plan/,
           'the cursor can run on its own');

    my $dump = runperl(prog => q{
        use re q{debug};
        my $rx = qr/cat|dog/;
        print q{matched} if re::_is_nurex($rx) && q{dog} =~ $rx;
    }, stderr => 1);
    like($dump, qr/Nu-regex compiler.*Final program.*TRIE.*matched/s,
         'ordinary debug dumps the Nu-regex program');
    unlike($dump, qr/Nu-regex (?:AST|plan)/, 'ordinary debug omits detailed passes');

    my $before = runperl(prog => q{
        use re Debug => qw(DUMP_PRE_OPTIMIZE);
        my $rx = qr/^(?:a|b)+$/;
        print q{matched} if q{aba} =~ $rx;
    }, stderr => 1);
    like($before, qr/Nu-regex AST.*anchor .*?SBOL.*repeat=\{1,\}.*matched/s,
         'pre-optimization output shows the actual input to the optimizer');
    unlike($before, qr/Final program|Program before optimization|Nu-regex plan/,
           'the pre-optimization dump excludes the emitted program');

    my $plan = runperl(prog => q{
        use re Debug => qw(OPTIMISE);
        my $rx = qr/^(foo|bar)\d+end$/i;
    }, stderr => 1);
    like($plan, qr/Nu-regex plan width=7\.\.inf.*word trie EXACTFU/s,
         'the optimizer explains the folded word choice');
    unlike($plan, qr/Nu-regex AST|Final program|Node widths/,
           'optimizer summaries work without detailed traces');

    my $scope = runperl(prog => q{
        {
            use re Debug => qw(All);
            my $rx = qr/first/;
            print q{on} if re::_is_nurex($rx);
        }
        my $rx = qr/second/;
        print q{off} if re::_is_nurex($rx);
    }, stderr => 1);
    like($scope, qr/EXACT <first>.*onoff/s, 'All preserves engine selection across scopes');
    unlike($scope, qr/EXACT <second>/, 'debugging ends at the lexical boundary');

    is(runperl(prog => q{
        use strict;
        use warnings;
        my $rx = qr/abc/i;
        print q{ok} if re::_is_nurex($rx) && q{ABC} =~ $rx;
    }, stderr => 1), 'ok', 'load strict and warnings with Nu-regex selected');
}

done_testing();
