#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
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

# A scope can choose its compiler, whatever the default is.
for my $default (0, 1) {
    local $ENV{PERL_NUREX} = $default;

    is(runperl(prog => q{
        my @seen;
        sub note { push @seen, re::_is_nurex($_[0]) ? 1 : 0 }
        note(qr/a/);
        {
            use re q{nurex};
            note(qr/a/);
            { no re q{nurex}; note(qr/a/) }
            my $source = q{a.c};
            note(qr/$source/);
            note(eval q{qr/x/});
        }
        note(qr/a/);
        { no re q{nurex}; note(qr/a/) }
        print @seen;
    }, stderr => 1), "${default}1011${default}0",
       "select the compiler lexically with the default $default");

    my $trace = runperl(prog => q{
        use re q{nurex};
        use re Debug => q{COMPILE};
        my $first = qr/ab|cd/;
        { no re q{nurex}; my $second = qr/ef/ }
        no re q{debug};
        my $quiet = qr/gh/;
        print STDERR re::_is_nurex($_) ? 1 : 0 for $first, $quiet;
    }, stderr => 1);
    like($trace, qr/Compiling REx "ab\|cd"\nStarting parse and generation\nNu-regex compiler\n.*Compiling REx "ef"\nStarting parse and generation\n</s,
         "debugging follows the compiler of the scope with the default $default");
    unlike($trace, qr/Compiling REx "gh"/,
           "turning debugging off keeps it off with the default $default");
    like($trace, qr/^11/m,
         "turning debugging off keeps the compiler with the default $default");
}

{
    my $both = runperl(prog => q{
        my $new = do { use re q{nurex}; qr/b+/ };
        my $old = do { no re q{nurex}; qr/a${new}c/ };
        print re::_is_nurex($new) ? 1 : 0, re::_is_nurex($old) ? 1 : 0,
              q{abbc} =~ $old ? 1 : 0;
    }, stderr => 1);
    is($both, q{101}, q{a pattern from one compiler interpolates into the other});
}

for my $default (0, 1) {
    local $ENV{PERL_NUREX} = $default;

    # Debugging requested first still follows a later choice of compiler.
    my $order = runperl(prog => q{
        use re Debug => q{COMPILE};
        use re q{nurex};
        my $new = qr/ab|cd/;
        no re q{nurex};
        my $old = qr/ef/;
        print STDERR re::_is_nurex($_) ? 1 : 0 for $new, $old;
    }, stderr => 1);
    like($order, qr/Compiling REx "ab\|cd"\nStarting parse and generation\nNu-regex compiler\n/,
         "debugging before choosing Nu-regex with the default $default");
    unlike($order, qr/Compiling REx "ef"\nStarting parse and generation\nNu-regex compiler\n/,
           "debugging before choosing the existing compiler with the default $default");
    like($order, qr/^10/m, "both compilers keep debugging with the default $default");

    # A plain "no re" turns everything off, the choice of compiler included.
    is(runperl(prog => q{
        my @seen;
        sub note { push @seen, re::_is_nurex($_[0]) ? 1 : 0 }
        { use re q{nurex}; use re q{debug}; no re; note(qr/a/) }
        { no re q{nurex}; no re; note(qr/a/) }
        print @seen;
    }, stderr => 1), "$default$default",
       "no re returns to the default compiler with the default $default");

    # re.pm inspects patterns from every engine supplied with perl.
    is(runperl(prog => q{
        use re qw(regmust optimization);
        my @rx = (
            do { no re q{nurex}; qr/abc.*xyz/ },
            do { use re q{nurex}; qr/abc.*xyz/ },
            do { no re q{nurex}; use re q{debug}; qr/abc.*xyz/ },
            do { use re q{nurex}; use re q{debug}; qr/abc.*xyz/ },
        );
        for (@rx) {
            my ($anchored, $floating) = regmust($_);
            my $opt = optimization($_);
            print re::_is_nurex($_) ? 1 : 0, qq{:$anchored:$floating:$opt->{minlen} };
        }
    }, stderr => 'devnull'),
       q{0:abc:xyz:6 1:abc:xyz:6 0:abc:xyz:6 1:abc:xyz:6 },
       "regmust and optimization for each engine with the default $default");

    # A Unicode property wildcard is compiled by the compiler of the
    # pattern that contains it.
    my $wild = runperl(prog => q{
        use re Debug => q{COMPILE};
        my $new = do { use re q{nurex}; qr/\p{gc=\/^Lu\/}/ };
        my $old = do { no re q{nurex}; qr/\p{sc=\/^Gree\/}/ };
        print STDERR q{matched} if qq{\x{391}} =~ $old && q{A} =~ $new;
    }, stderr => 1);
    like($wild, qr/Compiling REx "\^Lu"\nStarting parse and generation\nNu-regex compiler\n/,
         "a wildcard in a Nu-regex pattern uses Nu-regex with the default $default");
    unlike($wild, qr/Compiling REx "\^Gree"\nStarting parse and generation\nNu-regex compiler\n/,
           "a wildcard in an existing pattern uses the existing compiler with the default $default");
    like($wild, qr/matched/, "both wildcard patterns match with the default $default");
}

# A new thread keeps the default chosen at startup.
SKIP: {
    require Config;
    skip 'no threads', 2 unless $Config::Config{useithreads};

    for my $default (0, 1) {
        local $ENV{PERL_NUREX} = $default;
        is(runperl(prog => q{
            use threads;
            print threads->create(sub { re::_is_nurex(qr/a/) ? 1 : 0 })->join;
        }, stderr => 1), $default, "a thread inherits the default $default");
    }
}

done_testing();
