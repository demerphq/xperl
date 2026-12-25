#!./perl

BEGIN {
    require Config;
    if ($Config::Config{extensions} !~ /\bre\b/) {
        print "1..0 # Skip -- Perl configured without re module\n";
        exit 0;
    }
    # The viewer runs each match in a forked child.
    if (!$Config::Config{d_fork}) {
        print "1..0 # Skip -- no fork\n";
        exit 0;
    }
}

use strict;
use warnings;
use IPC::Open3 qw(open3);
use Symbol qw(gensym);
use Test::More;

use re::Debugger;

# The viewer exports nothing. Borrow the functions the tests call directly.
BEGIN {
    no strict 'refs';
    *$_ = \&{"re::Debugger::$_"}
        for qw(ast_rows draw_screen event_phase key_command program_rows
               read_screen_command replay_command show_step);
}

sub cli {
    my ($commands, @args) = @_;
    return run_perl($commands, '-Mre::Debugger', '-e', 're::Debugger::run()', '--', @args);
}

sub run_perl {
    my ($commands, @args) = @_;
    my $errors = gensym();
    my $pid = open3(my $input, my $output, $errors,
                    $^X, (map { "-I$_" } grep { !ref } @INC),
                    @args);
    print {$input} $commands;
    close $input;
    local $/;
    my $stdout = <$output> // '';
    my $stderr = <$errors> // '';
    waitpid $pid, 0;
    return ($stdout, $stderr, $?);
}

my $commands = "nb\nb\nb\ns\ns\nst\nprog\ng \$\nst\nq\n";
my ($output, $errors, $status) = cli($commands, '^(a|ab)c?$', 'ab');
is $status, 0, 'scripted replay exits successfully';
is $errors, '', 'scripted replay has clean stderr';
my (undef, $pop, $previous, $before, $forward, $replayed) = $output =~ /^step (\d+)\//mg;
ok defined $replayed && $previous == $pop - 1 && $before == $pop - 2
    && $forward == $previous && $replayed == $pop,
    'back followed by step returns to the same failure pop';
like $output, qr/^step .*\bnode\b.*subject byte \d+/m, 'dispatch reports the subject offset';
like $output, qr/^     \d+: /m, 'program listing is available';
like $output, qr/Matched\n  whole match chars \[0,2\) "ab"\n  \$1 chars \[0,2\) "ab"/,
    'final spans reflect the successful path after backtracking';
like $output, qr/Pending states from trace\n\z/, 'result clears pending states';
unlike $output, qr/redebugger>/, 'pipe input has no prompts';

($output, $errors, $status) = cli("g \$\n", '(a)?(b)?', 'a');
is $errors, '', 'optional captures emit no diagnostics';
like $output, qr/\$2 unset/, 'trailing unmatched capture is reported as unset';

($output, $errors, $status) = cli("g \$\n", 'abcdef', '');
is $status, 0, 'no executor dispatch can still produce a replay';
like $output, qr/No match/, 'short subject has an explicit result';
unlike $output, qr/\bregnode\b/, 'no dispatch is invented';
like $output, qr/^program\n(?: +\d+: [^\n]+\n)+(?:  search plan  [^\n]+\n)*step 0\//m,
    'compiled program is shown before replay even without a prog command';

($output, $errors, $status) = cli('', '[', '');
ok $status, 'invalid pattern fails';
like $errors, qr/Unmatched \[/, 'the compile error reaches the caller';

($output, $errors, $status) = cli('', '(?{ die "unexpected" })', '');
ok $status, 'regex code evaluation is disabled';
like $errors, qr/Eval-group not allowed/, 'code-group rejection is reported';

($output, $errors, $status) = cli("si\nb\nsi\nts 1\nprog\ng \$\ntrace all\nq\n", '--eval',
    '^(a)(?{ print "code ", 40 + 2 })(??{ "b" })$', 'ab');
is $status, 0, 'opt-in code blocks work from the command line';
is $errors, '', 'the code block trace and result stay in the replay';
like $output, qr/^  Matched\n/m, 'the dynamic block supplies the rest of the match';
unlike $output, qr/^>\s+\d+:/m, 'a dynamic program does not highlight the initial listing';
my @invocations = $output =~ /^  code 42\b/mg;
is scalar @invocations, 1, 'forward and backward replay use the same code block invocation';

($output, $errors, $status) = cli('', '--eval', 'a(?{ print "partial"; die "block died\n" })', 'a');
ok $status, 'an exception aborts opt-in recording';
like $errors, qr/Match child failed \(exit 2\) block died/, 'block exception follows partial output';

($output, $errors, $status) = run_perl("si\nb\ng \$\ntrace all\nq\n", '-e', <<'SCRIPT');
use re::Debugger;
my $script_pid = $$;
my $count = 0;
my $suffix = 'B';
my $pattern = qr/^(a)(?{ print "closure ", ++$count })(??{ qr{$suffix}i })$/i;
END {
    die "END ran in the match child\n" if $$ != $script_pid;
    print "script end\n";
}
re::Debugger::debug($pattern, 'Ab');
print "parent counter $count\n";
SCRIPT
is $status, 0, 'a script can launch the viewer with a compiled regex';
is $errors, '', 'the script opens replay without diagnostics';
like $output, qr/^  \$1 chars \[0,1\) "A"$/m,
    'the compiled regex retains modifiers, captures and the dynamic closure';
like $output, qr/^  closure 1\b/m, 'the literal block can use a script lexical';
like $output, qr/^parent counter 0\nscript end\n\z/m, 'the match runs in the child';

my $utf8 = re::Debugger::Trace::record("(\x{E9})", "\x{E9}\x{100}", 0);
ok grep({ $_->{kind} eq 'node' && ($_->{byte} // 0) == 2 } @{$utf8->{events}}),
    'executor offsets count UTF-8 bytes';
is_deeply $utf8->{events}[-1]{captures}, [[0, 1], [0, 1]],
    'final capture offsets count Perl characters';
($output, $errors, $status) = cli("g \$\n", '--utf8', "(\xC3\xA9)", "\xC3\xA9\xC4\x80");
is $errors, '', 'UTF-8 result renders without warnings';
like $output, qr/\$1 chars \[0,1\) "\\x\{E9\}"/,
    'final capture text uses character offsets and escapes non-ASCII';

my $retry = re::Debugger::Trace::record('^(a|ab)c?$', 'ab', 0);
my @candidates = grep { $_->{kind} eq 'trie_word' } @{$retry->{events}};
is_deeply [map { $_->{word} } @candidates], [1, 2], 'TRIE records both candidates';
ok defined $candidates[0]{node} && defined $candidates[1]{node}
    && $candidates[0]{node} == $candidates[1]{node},
    'retry keeps the original TRIE node identity';
my $trie_replay = re::Debugger::Replay->new($retry);
my ($first_word, $second_word) = map { scalar $trie_replay->trie_word($_) } @candidates;
is $second_word->{text}, '<b>', 'flat TRIE identifies the second word';
is $first_word->{continuation}, $second_word->{continuation},
    'flat TRIE words share a continuation';
($output, $errors, $status) = cli("nw\nnw\nprog\npw\nq\n", '^(a|ab)c?$', 'ab');
is $status, 0, 'TRIE candidate navigation works over a pipe';
is $errors, '', 'TRIE candidate navigation has clean stderr';
my @words = $output =~ /TRIE candidate word #(\d+)/g;
is_deeply \@words, [1, 2, 1], 'candidate search works in both directions';
like $output, qr/^>\s+<b>\s*$/m, 'program listing marks the selected word';
like $output, qr/^\*\s+\Q$second_word->{continuation}\E:/m, 'listing marks its continuation';
ok grep({ $_->{kind} eq 'open' && $_->{capture} == 1 } @{$retry->{events}}),
    'temporary OPEN write is recorded';
ok grep({ $_->{kind} eq 'close' && $_->{capture} == 1 && $_->{end} == 2 } @{$retry->{events}}),
    'CLOSE write on the second candidate is recorded';

my $assertion = re::Debugger::Replay->new(re::Debugger::Trace::record('^(?=(a|ab))(ab)$', 'ab', 0));
ok grep({ $_->{kind} eq 'pop' && ($_->{reason} // '') eq '(yes)' } @{$assertion->{events}}),
    'trace includes successful assertion unwinds';
{
    my ($output, $errors) = cli("nb\n", '^(?=(a|ab))(ab)$', 'ab');
    is $errors, '', 'assertion replay has clean stderr';
    like $output, qr/No further failure pop/, 'backtrack command skips successful unwinds';
}

my @dispatch = grep { $retry->{events}[$_]{kind} eq 'node' } 0 .. $#{$retry->{events}};
my ($first, $second) = @dispatch;
my $node = $retry->{events}[$second]{node};
my ($at_byte_1) = grep { ($retry->{events}[$_]{byte} // -1) == 1 } @dispatch;
($output, $errors, $status) = cli("si\nsi\nbi\nbi\ntn $node\ng 0\nts 1\nl\np\nts 999\n",
                                 '^(a|ab)c?$', 'ab');
is $status, 0, 'regnode navigation works over a pipe';
is $errors, '', 'regnode navigation has clean stderr';
my @visited = $output =~ /^step (\d+)\//mg;
is_deeply \@visited, [0, $first, $second, $first, $second, 0, $at_byte_1, $at_byte_1],
    'dispatch stepping, searches and nearby listing preserve cursor semantics';
like $output, qr/^> step $at_byte_1\//m, 'nearby listing marks the current step';
like $output, qr/^No matching regnode dispatch$/m, 'no hit reports a search miss';
like $output, qr/^  subject <> <ab>$/m, 'the subject window shows the initial cursor';
like $output, qr/^  subject <a> <b>$/m, 'the window splits at the current subject byte';
($output, $errors, $status) = cli("g $second\ns\n", '^(a|ab)c?$', 'ab');
like $output, qr/^  subject <> <ab>  \(last reported byte 0\)$/m,
    'an event without its own position labels the carried-forward window';

my ($repeat) = grep { ($_->{description} // '') =~ /^CURLY/ } @{$retry->{events}};
($output, $errors, $status) = cli("s\nts 1\ntrace\ntn $repeat->{node}\nnb\nb\ng 0\ntrace all\np\nq\n",
                                 '^(a|ab)c?$', 'ab');
is $status, 0, 'engine detail commands work over a pipe';
is $errors, '', 'engine details have clean stderr';
like $output, qr/^  search plan  anchored "a".*minlen 1/m, 'startup shows the search plan';
like $output, qr/^  Looking for anchored substr at fixed offset 0/m,
    'search step includes its engine decision';
like $output, qr/^  TRIE: got 2 possible matches$/m, 'TRIE step explains how many candidates were found';
like $output, qr/^  .*\bTRIE: Octet:.*\bCP:/m, 'local trace retains the per-octet TRIE output';
like $output, qr/^  EXACT <c> can match 0 times out of 1/m, 'repeat dispatch includes its count';
like $output, qr/^  failure after regnode \d+ SEOL$/m, 'failure shows the preceding dispatch';
like $output, qr/^Engine trace\n  Compiling REx .*\n  Final program:/m,
    'whole trace includes the compiler output';
like $output, qr/EXACT <c> can match 0 times out of 1/, 'whole trace includes repeat decisions';
like $output, qr/step 0\/\d+  engine\n  Matching REx [^\n]+\n\z/,
    'trace inspection leaves the replay cursor in place';

($output, $errors, $status) = cli("ts 3\np\nbi\n", '--utf8', "(\xC3\xA9)(.)",
                                 "x\xC3\xA9\xE4\xB8\xAD");
is $status, 0, 'Unicode subject window is available over a pipe';
is $errors, '', 'Unicode subject window renders without warnings';
my @windows = $output =~ /^  subject (.*)$/mg;
is_deeply \@windows, ['<x%x{e9}> <%x{4e2d}>', '<x%x{e9}> <%x{4e2d}>', '<x> <%x{e9}>'],
    'the engine window follows the byte cursor when seeking and stepping back';

($output, $errors, $status) = cli("\ns\n\nb\nunknown\n\nq\n", '^(a|ab)c?$', 'ab');
is $status, 0, 'blank command lines work over a pipe';
is $errors, '', 'repeated commands have clean stderr';
my @repeated = $output =~ /^step (\d+)\//mg;
is_deeply \@repeated, [0, 1, 2, 1, 0],
    'blank input repeats the previous recognized command';

my $screen_pattern = '\A' . ('(a)' x 20) . '\z';
my $screen_replay = re::Debugger::Replay->new(re::Debugger::Trace::record($screen_pattern, 'a' x 20, 0));
$screen_replay->{screen_linear_offsets} = 1;
my ($middle) = grep {
    my $event = $screen_replay->{events}[$_];
    $event->{kind} eq 'node' && $event->{byte} == 10;
} 0 .. $screen_replay->last_index;
$screen_replay->seek($middle);
my $frame = '';
my $page = 1;
{
    open my $view, '>', \$frame or die $!;
    local *STDOUT = $view;
    draw_screen($screen_replay, $screen_pattern, "first\nsecond\nthird\nfourth\nfifth\n",
                \$page, 16, 54, 0);
}
$frame =~ s/\e\[[0-9;?]*[A-Za-z]//g;
my @screen_lines = split /\r\n/, $frame;
is scalar @screen_lines, 15, 'the prompt leaves the last terminal row blank';
ok !grep(length($_) > 53, @screen_lines), 'the panes fit the terminal columns';
like $screen_lines[0], qr/^\+- Program  classic  [2-9]\d*-\d+\/\d+/,
    'a long program scrolls to the middle of the listing';
like $screen_lines[1], qr/^\| Pattern +\\A/, 'classic replay puts the pattern on the first row';
my $active_node = $screen_replay->event->{node};
like $screen_lines[5], qr/^\| >\s+\Q$active_node\E:/, 'the active node is centered below the pattern';
like $screen_lines[8], qr/^\+- Subject  byte 10 -+\+$/, 'the subject pane shows the engine offset';
is index($screen_lines[10], '^'), 14, 'the subject marker follows the processed text';
like $frame, qr/Details  page 2\//, 'long detail output can be paged without scrolling the program';
unlike $frame, qr/first/, 'paging changes only the detail output';

my $short_frame = '';
{
    open my $view, '>', \$short_frame or die $!;
    local *STDOUT = $view;
    $page = 0;
    draw_screen($screen_replay, $screen_pattern, "step detail\n", \$page, 12, 54, 0);
}
my @short_lines = split /\r\n/, $short_frame;
is scalar @short_lines, 11, 'the last row stays clear on a short terminal';
like $short_frame, qr/^\| step detail +\|\r?$/m, 'a short terminal still shows step details';

my $color_frame = '';
{
    open my $view, '>', \$color_frame or die $!;
    local *STDOUT = $view;
    $page = 0;
    draw_screen($screen_replay, $screen_pattern, "  Matched\n", \$page, 16, 54, 1, 1);
}
like $color_frame, qr/\e\[1;7;36m> /, 'active instruction has its own highlight';
like $color_frame, qr/\e\[1;7;33ma/, 'subject cursor uses a different highlight';
like $color_frame, qr/\e\[1;32m  Matched/, 'success has a result color';
my $box_frame = Encode::decode('UTF-8', $color_frame, Encode::FB_CROAK());
$box_frame =~ s/\e\[[0-9;?]*[A-Za-z]//g;
my @box_lines = split /\r\n/, $box_frame;
like $box_lines[0], qr/^\x{250C}\x{2500} Program .*\x{2510}$/, 'UTF-8 top corners enclose the program';
like $box_lines[8], qr/^\x{251C}\x{2500} Subject .*\x{2524}$/, 'subject divider joins the frame';
ok !grep(length($_) != 53, @box_lines[0 .. $#box_lines - 1]),
    'UTF-8 box borders align in terminal columns';

require re;
SKIP: {
    skip 'Perl has no structured regex recorder', 12 unless re->can('_record_exec');
    ($output, $errors, $status) = cli("na\nnw\nnb\nnr\nnw\ntrace\npa\ng \$\nq\n", '--structured',
                                     '^(a|ab)c?$', 'ab');
    is $status, 0, 'structured recording is usable over a pipe';
    is $errors, '', 'structured recording has clean stderr';
    like $output, qr/^step \d+\/\d+  attempt  subject byte 0/m, 'the first attempt has the reported offset';
    like $output, qr/^  Resume (?:TRIE_next|CURLY_B_max)_fail$/m,
        'resume identifies the engine state by name';
    like $output, qr/^  subject <ab> <>\n  regnode \d+ TRIE candidate word #2 <b> -> regnode \d+/m,
        'retry carries its actual subject position and continuation';
    like $output, qr/^This step comes from the structured recorder\.$/m,
        'trace reports the source of a structured step';
    my @attempts = $output =~ /^step (\d+)\/\d+  attempt /mg;
    is_deeply \@attempts, [($attempts[0]) x 2], 'previous-attempt command returns to the attempt boundary';
    like $output, qr/^  \$1 chars \[0,2\) "ab"$/m, 'structured replay preserves final captures';

    ($output, $errors, $status) = cli("ts 3\ng \$\n", '--structured', '--utf8', "(\xC3\xA9)(.)",
                                     "x\xC3\xA9\xE4\xB8\xAD");
    is $errors, '', 'structured UTF-8 input emits no diagnostics';
    like $output, qr/^  subject <x\\x\{E9\}> <\\x\{4E2D\}>$/m,
        'structured byte offsets locate the correct UTF-8 character boundary';

    ($output, $errors, $status) = cli("trace\ng \$\n", '--structured', 'abcdef', '');
    is $status, 0, 'structured recording accepts a match without executor attempts';
    my $short = qr/minimum match length of 6 characters.*?Inferred from the subject length/s;
    like $output, qr/^step 0\/1  search .*?$short.*?^step 1\/1  result\n  No match$/ms,
        'short subjects explain the pre-engine rejection and still show the result';
}

SKIP: {
    skip 'Perl has no Nu-regex AST recorder', 87 unless re->can('_source_map');
    my $pattern = '^(a(?:b)c)(?:x{2}){3}$';
    my $subject = 'abcxxxxxx';
    ($output, $errors, $status) = cli("nk\nast\nnk\nast\nnk\nast\nnk\nast\nnk\nsi\ng \$\nq\n",
        '--ast', $pattern, $subject);
    is $status, 0, 'AST navigation works with the same piped commands as replay';
    is $errors, '', 'the compile and execution timeline emits no diagnostics';
    like $output, qr/^step \d+\/\d+  ast\n  Parsed\n/m, 'nk skips the parser steps to the parsed input tree';
    like $output, qr/^  #8 +literal EXACT "b"  \[6,7\)$/m, 'the input tree retains the separate literal';
    like $output, qr/Join adjacent literals.*?literal EXACT "abc".*?pattern bytes \[2,3\), \[6,7\), \[8,9\)/s,
        'joining preserves all of the spellings that supplied the literal';
    like $output, qr/Apply repeat plans and splice joined literals.*?literal EXACT "x" \{6\}/s,
        'repeat folding appears at the rewrite stage';
    like $output, qr/Optimized.*?emission\n  Emitted the regnode program.*?\bnode  subject byte 0.*?\bMatched\n/s,
        'the optimized tree leads to emission, regnode dispatch, and a result';
    like $output, qr/^  \$1 chars \[0,3\) "abc"$/m, 'compilation and replay retain normal matching behavior';

    ($output, $errors, $status) = cli("nk\nan\nap\nnk\npk\nq\n", '--ast', '(?:a|z)+', 'zz');
    like $output, qr/^  Combine alternatives into classes$/m, 'character class folding has its own stage';
    like $output, qr/Parsed\n  #0 choice.*?Parsed\n  #1 sequence.*?Parsed\n  #0 choice/s,
        'AST row navigation keeps the same stage and reverses the selection';

    ($output, $errors, $status) = cli("nk\nast\nnk\nast\nq\n", '--ast', '\x{100}', "\xC4\x80");
    like $output, qr/^.*literal EXACT U\+0100\b/m, 'the raw parsed tree shows an unencoded code point';
    like $output, qr/^  Resolve captures and normalize literals$/m, 'normalizing the point is visible';

    my $recording = re::Debugger::Trace::record($pattern, $subject, 1, 1, 0, 1);
    my $viewer = re::Debugger::Replay->new($recording);
    $viewer->find_step(1, sub { $_[0]{text} eq 'Join adjacent literals' });
    my ($frame, $page) = ('', 0);
    {
        open my $view, '>', \$frame or die $!;
        local *STDOUT = $view;
        draw_screen($viewer, $pattern, '', \$page, 24, 132, 1, 0);
    }
    like $frame, qr/After .*Join adjacent literals/,
        'the terminal replaces the program with the selected AST during compilation';
    like $frame, qr/\e\[1;7;36ma\e\[0m\(\?:\e\[1;7;36mb\e\[0m\)\e\[1;7;36mc\e\[0m/,
        'the terminal highlights disjoint AST source in the original pattern';

    # The parser's steps come before the Parsed checkpoint.
    ($output, $errors, $status) = cli("s\ns\ns\nast\nq\n", '--ast', $pattern, $subject);
    is $status, 0, 'parser steps use the same piped commands';
    is $errors, '', 'the parser timeline emits no diagnostics';
    like $output, qr/^step 0\/\d+  ast\n  Parser: open group\n  parser at pattern byte 0\n  #0 choice  \(open\)\n/m,
        'replay starts where the parser opens the root';
    like $output, qr/^[* ] #0 +choice  \[0,2\) open\n.*^> #3 +capture \$1  \[1,2\) open$/ms,
        'a node under construction extends to the parser position';

    my $parsed = $recording;
    my @stages = map { $_->{text} } grep { ($_->{kind} // q()) eq q(ast) } @{$parsed->{events}};
    my ($checkpoint) = grep { $stages[$_] eq 'Parsed' } 0 .. $#stages;
    ok $checkpoint && !grep({ !/^Parser: / } @stages[0 .. $checkpoint - 1]),
        'every step before the Parsed checkpoint belongs to the parser';
    is_deeply [ map { [@$_{qw(id first last depth description)}] } @{$parsed->{events}[$checkpoint - 1]{rows}} ],
              [ map { [@$_{qw(id first last depth description)}] } @{$parsed->{events}[$checkpoint]{rows}} ],
        'the last parser step holds the tree of the Parsed checkpoint';
    my ($repeat) = grep { ($_->{text} // '') eq 'Parser: finish group' } @{$parsed->{events}};
    is $repeat && $repeat->{rows}[$repeat->{focus}]{description}, 'choice {3}',
        'a quantifier read after a group closes is its own step';

    ($output, $errors, $status) = cli("g 6\nast\nq\n", '--ast', 'a(?:)b', 'ab');
    like $output, qr/^  Parser: drop empty group\n.*^  removed 2 nodes$/ms,
        'dropping an empty group removes its rows';

    # Each edit inside a rewrite pass is a step before the pass's checkpoint.
    ($output, $errors, $status) = cli("nk\ns\ns\ns\ns\ns\ns\nq\n", '--ast', $pattern, $subject);
    my $first_join = qr/^  Rewrite: join literal `b` #8 into `a` #5\n  #5 literal EXACT "ab"\n  pattern bytes \[2,3\), \[6,7\)\n/m;
    my $second_join = qr/^  Rewrite: join literal `c` #9 into `a` #5\n  #5 literal EXACT "abc"\n/m;
    like $output, qr/$first_join.*$second_join.*^  Join adjacent literals\n/ms,
        'each join is a step and the pass checkpoint follows them';
    like $output, qr/^  Rewrite: remove `\(\?:b\)` #6, used up by a join\n  #4 sequence\n  3 original nodes removed since the preceding step$/m,
        'a removal selects the node that held the removed rows';
    my @edits = grep { $_->{edit} } @{$recording->{events}};
    my ($fold) = grep { $_->{text} eq 'Rewrite: fold `(?:x{2}){3}` #10 into a repeat of `x{2}` #12' } @edits;
    is $fold && $fold->{rows}[$fold->{focus}]{description}, 'literal EXACT "x" {6}',
        'folding the nested repeat is one rewrite step';
    is_deeply [ map { "$_->{id}" . ($_->{ghost} ? ' removed' : '') } @{$fold->{display}}[-4 .. -1] ],
        [ '10 removed', '11 removed', '12', '13' ],
        'a step that removes nodes keeps them on view where they were';
    $viewer->seek((grep { $recording->{events}[$_] == $fold } 0 .. $viewer->last_index)[0]);
    like join("\n", map { "$_->[0] $_->[1]" } ast_rows($viewer, $fold)),
        qr/^- #10 +choice \{3\}  \[10,21\)  removed\n- #11 +sequence  \[13,17\)  removed\n> #12 +literal EXACT "x" \{6\}  \[13,17\)/m,
        'the removed rows are marked and the surviving node is selected';

    # A wide terminal shows the tree before and after a rewrite step,
    # and each new tree takes the pane the last one did not use.
    my $pair_frame = sub {
        my ($step, $cols) = @_;
        $viewer->seek((grep { $recording->{events}[$_] == $step } 0 .. $viewer->last_index)[0]);
        my ($shown, $at) = ('', 0);
        open my $view, '>', \$shown or die $!;
        local *STDOUT = $view;
        draw_screen($viewer, $pattern, '', \$at, 31, $cols, 0, 0);
        return $shown;
    };
    my ($join_b, $absorb) = @edits[0, 1];
    like $pair_frame->($join_b, 150), qr/\+- Before -+\+-- After 1-14\/14  /,
        'the first rewrite step puts its result in the right pane';
    like $pair_frame->($join_b, 150),
        qr/^\|[^|]*\| \* #5 +literal EXACT "a"  \[2,3\) +-> > #5 +literal EXACT "ab"  \[2,3\) +\|\r$/m,
        'the changed node lines up in both panes';
    like $pair_frame->($absorb, 150), qr/\+- After 1-14\/14  Rewrite: absorb [^+]*\+-- Before -.*^\|[^|]*\| > #6 +choice \(absorbed\)  \[3,8\) +<- \* #6 +choice  \[3,8\) +\|\r$/ms,
        'the next step leaves that tree in place and puts its result on the left';
    like $pair_frame->($fold, 150),
        qr/<- - #10 +choice \{3\}  \[10,21\) +\|\r\n[^\r]*<- - #11 +sequence  \[13,17\) +\|\r\n[^\r]*<- \* #12 +literal EXACT "x" \{2\}/,
        'the before pane marks the nodes a step removes and the one it changes';
    unlike $pair_frame->($fold, 150), qr/removed/, 'the result pane shows the tree alone';
    like $pair_frame->($fold, 100), qr/- #10 +choice \{3\}  \[10,21\)  removed/,
        'a narrower terminal keeps one pane with the removed rows';
    my ($joined) = grep { ($_->{text} // '') eq 'Join adjacent literals' } @{$recording->{events}};
    like $pair_frame->($joined, 150), qr/\+- Before this pass -+\+-- After 1-14\/14  Join adjacent literals.*\[0,22\) +-> /s,
        'a pass checkpoint keeps the pane of its last edit and compares with the pass start';
    is scalar(grep { $_->{changed} } @{$joined->{rows}}), 4,
        'a checkpoint marks every row its pass changed';

    # Emission is a step for each node that wrote regnodes.
    my $emit_pattern = '^(a(?:b)c)(?:x{2}){3}(foo|bar)+$';
    my $emitted = re::Debugger::Replay->new(
        re::Debugger::Trace::record($emit_pattern, 'abcxxxxxxfoo', 1, 1, 0, 1));
    my @emits = grep { ($emitted->{events}[$_]{kind} // '') eq 'emit' } 0 .. $emitted->last_index;
    my %emit = map { $emitted->{events}[$_]{row}{description} => $_ } @emits;
    is $emitted->{events}[$emits[-1] + 1]{kind}, 'emission',
        'the emission steps lead to the finished program';
    ok !grep({ $emitted->{events}[$_]{row}{id} == 4 } @emits), 'a wrapper with the regnodes of its only child has no step';

    $emitted->seek($emit{'capture $1'});
    is_deeply [ map { $_->[1] =~ /^\s*(\d+):/ } grep { $_->[3] } program_rows($emitted, $emitted->event, ' ') ],
        [2, 4, 6], 'a capture marks its OPEN, body and CLOSE in the program';
    is_deeply $emitted->source_ranges($emitted->event), [[1, 10]],
        'an emission step highlights the source of its node';

    $emitted->seek($emit{'literal EXACT "x" {6}'});
    is_deeply $emitted->source_ranges($emitted->event), [[13, 17], [18, 21]],
        'a folded repeat keeps both of its source ranges at emission';

    $emitted->seek($emit{'literal EXACT "bar"'});
    my @marked = grep { $_->[3] } program_rows($emitted, $emitted->event, ' ');
    like $marked[0][1], qr/TRIE/, 'a word folded into a trie marks the trie';
    {
        my $text = '';
        open my $view, '>', \$text or die $!;
        my $old = select $view;
        show_step($emitted);
        select $old;
        like $text, qr/^  Emit #\d+ literal EXACT "bar"\n  regnodes \[\d+,\d+\)\n  later folded into regnode \d+$/m,
            'the step says which regnode took over';
    }

    # A pattern written over several lines keeps them in the pattern
    # pane, without their shared indentation, and long lines wrap at a
    # space with the rest indented.
    {
        my $long = join ' ', ('(?: b | c )') x 6;
        my $lines = "(?x)\n    a\n      $long\n    d";
        my $laid = re::Debugger::Replay->new(re::Debugger::Trace::record($lines, 'abbbbbbd', 1, 1, 0, 1));
        $laid->find_step(1, sub { $_[0]{kind} eq 'ast' && $_[0]{text} eq 'Parsed' });
        my ($shown, $at) = ('', 0);
        {
            open my $view, '>', \$shown or die $!;
            local *STDOUT = $view;
            draw_screen($laid, $lines, '', \$at, 30, 145, 0, 0);
        }
        like $shown, qr/^\| \(\?x\) +\|.*\r\n(?:\| \^+ +\|.*\r\n)?\| a +\|.*\r\n(?:\| \^+ +\|.*\r\n)?\|   \(\?: b \| c \) \(\?: b \| c \) \(\?: b \| c \) \(\?:  \|.*\r\n(?:\| \^+ +\|.*\r\n)?\|       b \| c \) /m,
            'the pattern pane keeps the lines of the pattern and wraps a long one at a space';
        unlike $shown, qr/\\x\{A\}/, 'line breaks are not shown as escapes there';

        my ($found) = grep { ($_->{text} // '') =~ /^Emit .*"d"/ } @{$laid->{events}};
        $laid->seek((grep { $laid->{events}[$_] == $found } 0 .. $laid->last_index)[0]);
        $shown = '';
        {
            open my $view, '>', \$shown or die $!;
            local *STDOUT = $view;
            draw_screen($laid, $lines, '', \$at, 30, 110, 0, 0);
        }
        like $shown, qr/^\| d +\|.*\r\n\| \^ +\|/m, 'the marks sit under the text on its own line';

        $laid->find_step(1, sub { $_[0]{kind} eq 'node' });
        my $frame = sub {
            my $drawn = '';
            open my $view, '>', \$drawn or die $!;
            local *STDOUT = $view;
            draw_screen($laid, $lines, '', \$at, 30, 110, 0, 0);
            return $drawn;
        };
        like $frame->(), qr/\+- Original /, 'the match starts with the pattern as it was laid out';
        $laid->{screen_original} = !re::Debugger::shows_original($laid);
        like $frame->(), qr/\+- Optimized /, 'and v still switches to the optimized rendering';
    }

    # Parser steps report the first 256 nodes. Later steps still
    # appear and say how large the tree has grown.
    {
        my $wide = join '|', map { "a${_}b" } 1 .. 200;
        my $big = re::Debugger::Trace::record($wide, 'a7b', 1, 1, 0, 1);
        my @parsing = grep { $_->{kind} eq 'ast' && $_->{parser} } @{$big->{events}};
        my @cut = grep { $_->{truncated} } @parsing;
        ok @cut > 100, 'the parser keeps reporting steps once the tree passes the limit';
        is scalar(grep { @{$_->{rows}} > 256 } @parsing), 0, 'no parser step holds more than 256 rows';
        is $cut[-1]{total}, 401, 'the last parser step gives the size of the whole tree';
        ok !$parsing[10]{truncated}, 'steps before the limit are complete';
    }

    # A repeat made possessive says which test allowed it.
    {
        my %why;
        for my $case ([ '\w+\s+x', 'what follows cannot start with a character it matched' ],
                      [ '(?>a+b*)c', 'nothing returns to the end of its group' ]) {
            my ($source, $reason) = @$case;
            my $made = re::Debugger::Trace::record($source, 'x', 1, 1, 0, 1);
            my @said = map { $_->{text} } grep { $_->{edit} } @{$made->{events}};
            ok scalar(grep { /^Rewrite: `[^`]+` #\d+ becomes possessive, since \Q$reason\E$/ } @said),
                "a possessive rewrite in $source gives its reason";
        }
    }

    # Snapshots arrive as differences, so a pattern with hundreds of
    # rewrites on a large tree stays within the trace limit, and each
    # step still has its whole tree.
    {
        my $many = join ',', ('\w+\s+\d+') x 150;
        my $long = eval { re::Debugger::Trace::record($many, 'a 1', 1, 1, 0, 1) };
        ok $long, 'a pattern with hundreds of rewrite steps records within the trace limit';
        my @steps = grep { $_->{edit} } @{ $long ? $long->{events} : [] };
        ok @steps >= 300, 'each of its rewrites is a step';
        is scalar(grep { @{$_->{rows}} != 256 } @steps), 0, 'and every step has a full tree';
        my ($first, $last) = @steps[0, -1];
        isnt join('|', map { $_->{description} } @{$first->{rows}}),
             join('|', map { $_->{description} } @{$last->{rows}}),
             'whose rows follow the rewrites';
    }

    # The frame color and the banner on the top row follow the timeline.
    my %seen;
    for my $index (0 .. $emitted->last_index) {
        my $phase = event_phase($emitted->{events}[$index]);
        next if $seen{$phase}++;
        $emitted->seek($index);
        my ($shown, $at) = ('', 0);
        {
            open my $view, '>', \$shown or die $!;
            local *STDOUT = $view;
            draw_screen($emitted, $emit_pattern, '', \$at, 24, 100, 1, 0);
        }
        my %style = (parse => 33, optimize => 35, emit => 36, match => 32);
        my $name = uc $phase;
        like $shown, qr/\A\e\[H\e\[J[^\r]*\e\[1;7;$style{$phase}m[^\r]*\r\n\e\[$style{$phase}m\+/,
            "the $phase phase has its own frame color and is named in the banner";
        like $shown, qr/\A\e\[H\e\[J[^\r]*\e\[1;7;$style{$phase}m Phase \d\/4: $name \e\[0m/, "the banner counts $phase among the four";
    }
    is join(' ', sort keys %seen), 'emit match optimize parse', 'a compiler timeline has four phases';

    # Without color the banner is a rule the width of the frame, which
    # says what the phase does when there is room.
    {
        $emitted->seek(0);
        my %banner;
        for my $cols (110, 60) {
            my ($shown, $at) = ('', 0);
            open my $view, '>', \$shown or die $!;
            local *STDOUT = $view;
            draw_screen($emitted, $emit_pattern, '', \$at, 24, $cols, 0, 0);
            $shown =~ s/\A\e\[H\e\[J//;
            @{$banner{$cols}} = (split /\r\n/, $shown)[0, 1];
        }
        like $banner{110}[0], qr/\A---\| Phase 1\/4: PARSE \|-- reading the pattern into a syntax tree -+\z/,
            'the banner names the phase and what it does';
        is $banner{60}[0], '---| Phase 1/4: PARSE |' . '-' x 36, 'a narrow screen keeps the name alone';
        is_deeply [ map { length $banner{$_}[0] } 110, 60 ], [ map { length $banner{$_}[1] } 110, 60 ],
            'the banner is as wide as the frame';
    }

    # The panes keep their widths from one phase to the next.
    my (%pattern_edge, %second_edge);
    for my $index (0 .. $emitted->last_index) {
        my $event = $emitted->{events}[$index];
        my $phase = event_phase($event);
        next if $phase eq 'optimize' && !$event->{before};
        next if $pattern_edge{$phase};
        $emitted->seek($index);
        my ($shown, $at) = ('', 0);
        {
            open my $view, '>', \$shown or die $!;
            local *STDOUT = $view;
            draw_screen($emitted, $emit_pattern, '', \$at, 30, 150, 0, 0);
        }
        my (undef, $heading) = split /\r\n/, $shown;
        my @edges;
        push @edges, pos($heading) while $heading =~ /\G.+?[+<-](?=[-<>]? [A-Z])/g;
        @edges = grep { $_ > 1 } @edges;
        $pattern_edge{$phase} = $edges[0];
        $second_edge{$phase} = $edges[1] if $phase ne 'parse';
    }
    ok $pattern_edge{parse} && $second_edge{optimize}, 'each phase shows where its panes divide';
    is_deeply [ @pattern_edge{qw(optimize emit match)} ], [ ($pattern_edge{parse}) x 3 ],
        'the pattern pane is the same width in every phase';
    is_deeply [ @second_edge{qw(emit match)} ], [ ($second_edge{optimize}) x 2 ],
        'the two panes beside it divide at the same column';

    # /TEXT and ?TEXT search the details of the steps, and z gives the
    # pattern the upper panes.
    {
        my $run = sub {
            my ($command) = @_;
            my $said = '';
            open my $view, '>', \$said or die $!;
            local *STDOUT = $view;
            replay_command($emitted, $command);
            return $said;
        };
        $emitted->seek(0);
        like $run->('/join literal'), qr/^  Rewrite: join literal /m, 'a search finds the next step that shows the text';
        my $first = $emitted->{index};
        $run->('/JOIN LITERAL');
        ok $emitted->{index} > $first, 'repeating it goes on to the next one, without regard to case';
        $run->('?join literal');
        is $emitted->{index}, $first, 'a backward search returns to the earlier one';
        like $run->('/no such text here'), qr/^No later step shows no such text here$/m,
            'a search that finds nothing says so';
        is $emitted->{index}, $first, 'and stays on the step';
        like $run->('/('), qr/^Cannot use that as a search pattern$/m, 'a broken search pattern is refused';

        my ($shown, $at) = ('', 0);
        local $emitted->{screen_zoom} = 1;
        {
            open my $view, '>', \$shown or die $!;
            local *STDOUT = $view;
            draw_screen($emitted, $emit_pattern, '', \$at, 40, 150, 0, 0);
        }
        unlike $shown, qr/\+- (?:Before|After) /, 'the zoomed view sets the side panes aside';
        like $shown, qr/^\| Original +\S.*\|\r\n(?:.*\r\n)+?\| [>*] #\d+ /m,
            'the pattern has the upper panes with a few tree rows beneath';
    }

    # The Details heading ends with a bar that places the step in the
    # timeline, one stretch for each phase.
    {
        $emitted->seek(0);
        $emitted->find_step(1, sub { $_[0]{kind} eq 'emit' });
        my ($bar, $cells) = re::Debugger::timeline_bar($emitted, 24, 1, 0);
        is $cells, 24, 'the timeline bar takes the cells it was given';
        (my $plain = $bar) =~ s/\e\[[0-9;]*m//g;
        like $plain, qr/\A=+o-+\z/, 'it marks the current step between the steps done and those ahead';
        is length($plain), 24, 'and is exactly that wide';
        my @styles = $bar =~ /\e\[([0-9;]+)m/g;
        is join(' ', grep { $_ ne '0' } @styles), '1;33 1;35 1 2;36 2;32',
            'each phase has its color, bright when done and dim when ahead';
        is_deeply [ re::Debugger::timeline_bar($emitted, 6, 1, 0) ], [], 'a bar too short for the phases is left out';
    }

    # nph and pph move between the phases, and Tab carries on from the
    # last compiler checkpoint into the match.
    {
        $emitted->seek(0);
        my @entered;
        open my $view, '>', \my $unused or die $!;
        local *STDOUT = $view;
        for my $command (qw(nph nph nph pph pph)) {
            replay_command($emitted, $command);
            push @entered, event_phase($emitted->event)
                . ($emitted->{index} && event_phase($emitted->{events}[$emitted->{index} - 1])
                    eq event_phase($emitted->event) ? ' (inside)' : '');
        }
        is_deeply \@entered, [qw(optimize emit match emit optimize)],
            'nph and pph land on the first step of each phase';

        $emitted->seek(0);
        is key_command($emitted, 'tab'), 'nk', 'Tab moves by checkpoint while compiling';
        $emitted->find_step(1, sub { $_[0]{kind} eq 'emission' });
        is key_command($emitted, 'tab'), 'nph', 'and goes on to the match from the last checkpoint';
        my @typed = ("\t");
        is re::Debugger::read_screen_command($emitted, sub { shift @typed }, sub { }), 'nph',
            'the Tab key itself follows the same rule';
    }

    # Keys act on an empty prompt and typed commands still need Enter.
    my $typed = sub {
        my @bytes = split //, shift;
        my $out = '';
        open my $echo, '>', \$out or die $!;
        my $old = select $echo;
        my $read = sub { shift @bytes };
        my @commands;
        push @commands, read_screen_command($viewer, $read, $read) while @bytes;
        select $old;
        return \@commands;
    };
    is_deeply $typed->("\e[C\e[D\e[B\t\e[Z\e[H\e[F\e[5~\e[6~"),
        [ 's', 'b', 'an', 'nk', 'pk', 'g 0', 'g $', '[', ']' ],
        'navigation keys map to the replay commands';
    is_deeply $typed->("g 1x\x7F2\r\rts\x15an\n"), [ 'g 12', '', 'an' ],
        'typed commands are edited at the prompt and submitted with Enter';
    is_deeply $typed->("a\e[Cn\r"), ['an'], 'a key pressed while typing does not submit the line';

    # A pattern that does not compile replays the parse up to the error.
    ($output, $errors, $status) = cli("g \$\nast\nsrc\nq\n", '--ast', 'a(b|c{2}+*d', 'abc');
    is $status, 0, 'a failed compile still opens the parser timeline';
    like $output, qr/^  Parser: stopped\n  parser at pattern byte 10\n  Compile failed: Nested quantifiers/m,
        'the last step reports the error at the position Perl marked';
    like $output, qr/^  #3 +capture \$1  \[1,10\) open\n.*^> #6 +sequence  \[4,10\) open$/ms,
        'the nodes the parser left open extend to the error';
    like $output, qr/^  a\(b\|c\{2\}\+\*d\n      \^{6}\|$/m, 'src marks the parser position';

    my $frame_view = re::Debugger::Replay->new(re::Debugger::Trace::record($pattern, $subject, 1, 1, 0, 1));
    $frame_view->seek(6);
    ($frame, $page) = ('', 0);
    {
        open my $view, '>', \$frame or die $!;
        local *STDOUT = $view;
        draw_screen($frame_view, $pattern, '', \$page, 24, 132, 1, 0);
    }
    like $frame, qr/\e\[1;7;36m\(\?:\e\[0m\e\[1;4;33mb\e\[0m\e\[2m\)c\)/,
        'the terminal marks the parser position and dims the unread pattern';
}

SKIP: {
    skip 'Perl has no structured regex recorder', 8 unless re->can('_record_exec');
    ($output, $errors, $status) = cli("ns\nns\nps\nna\nq\n", '--structured',
        '(needle)z', 'abcneedlezy');
    is $status, 0, 'search navigation is usable over a pipe';
    is $errors, '', 'search replay has clean stderr';
    my $found = qr/search  subject byte 3\n  subject <abc> <needlezy>\n  Found the anchored check string/;
    my $moved = qr/Search moved the candidate start from byte 0 to 3/;
    like $output, qr/$found.*?$moved.*?$found.*?attempt  subject byte 3/s,
        'the required substring, start shift, reverse jump and first attempt agree';
    ($output, $errors, $status) = cli("ns\nns\ng \$\nq\n", '--structured', '(needle)z', 'nothing to see');
    like $output, qr/Search optimizer rejected all candidates.*?No match/s,
        'the optimizer can reject a subject before any attempt';
    unlike $output, qr/^step .*\battempt\b/m, 'a search rejection does not invent an attempt';
    my $anchored = re::Debugger::Trace::record('^a.*foobar', 'axzzzzzz', !!re->can('_select'), 1);
    my @found = map { [$_->{byte}, $_->{text}] }
                grep { ($_->{text} // '') =~ /^Found the .* check string/ } @{$anchored->{events}};
    is_deeply \@found, [[0, 'Found the anchored check string']],
        'the anchored shortcut does not claim an absent floating substring was found';
    my $class = re::Debugger::Trace::record('[abc]', 'xxby', !!re->can('_select'), 1);
    ok grep({ $_->{kind} eq 'search' && $_->{byte} == 2 && $_->{text} =~ /without executing regnodes/ }
            @{$class->{events}}), 'a start-class shortcut records the byte it matched';
    my $utf = re::Debugger::Trace::record('(needle)z', "\x{100}needlezy", 0, 1);
    ok grep({ $_->{kind} eq 'search' && $_->{byte} == 2 && $_->{subject_char} == 1 }
            @{$utf->{events}}), 'search events locate a UTF-8 cursor before any attempt';
}

SKIP: {
    skip 'Perl has no search source metadata', 16 unless re->can('_source_map');
    ($output, $errors, $status) = cli("ns\nopt\nsrc\nq\n", '--nurex', '--structured',
        '(needle)z', 'abcneedlezy');
    is $status, 0, 'search provenance is available over a pipe';
    is $errors, '', 'search provenance has clean stderr';
    like $output, qr/^  Found the anchored check string\n  pattern bytes \[1,7\), \[8,9\)$/m,
        'the required string retains its disjoint original spellings';
    like $output, qr/^Rewritten pattern .*\n  \(needle\)z\n   \^{6} \^$/m,
        'the compact optimized view marks both pieces of the check';
    like $output, qr/^Pattern\n  \(needle\)z\n   \^{6} \^\n  bytes \[1,7\), \[8,9\)$/m,
        'the source command marks both pieces of the check';

    my $pattern = '(needle)z';
    my $recording = re::Debugger::Trace::record($pattern, 'abcneedlezy', 1, 1);
    my $viewer = re::Debugger::Replay->new($recording);
    my ($hit) = grep { $recording->{events}[$_]{text} eq 'Found the anchored check string' }
                grep { $recording->{events}[$_]{kind} eq 'search' } 0 .. $viewer->last_index;
    $viewer->seek($hit);
    my $frame = '';
    {
        open my $view, '>', \$frame or die $!;
        local *STDOUT = $view;
        my $page = 0;
        draw_screen($viewer, $pattern, '', \$page, 23, 80, 1, 0);
    }
    like $frame, qr/\e\[1;7;36mneedle\e\[0m.*\e\[1;7;36mz\e\[0m/s,
        'the terminal highlights both pieces in the indented optimized view';

    for my $case (
        ['(needle)z', 'nothing to see', qr/Did not find the anchored/, [[1, 7], [8, 9]]],
        ['(?:abc)?(needle)z', 'xxabcneedlezy', qr/Found the floating/, [[9, 15], [16, 17]]],
        ['\d+---abc', 'zzzzzzzzzz', qr/Did not find the floating/, [[3, 4], [4, 5], [5, 6], [6, 9]]],
        ['^[ab].', 'zx', qr/Start-class check rejected/, [[1, 5]]],
        ['\A..[ab]\z', 'zzx', qr/End-class check rejected/, [[4, 8]]],
        ['[abc]', 'xxby', qr/start class matched/, [[0, 5]]],
        ['(?:a|z)+', 'zz', qr/Scanning the start class/, [[3, 4], [5, 6]]],
        ["(\x{100})z", "xx\x{100}zy", qr/Found the anchored/, [[1, 3], [4, 5]]],
    ) {
        my ($pattern, $subject, $search, $ranges) = @$case;
        my $recording = re::Debugger::Trace::record($pattern, $subject, 1, 1);
        my ($event) = grep { $_->{kind} eq 'search' && $_->{text} =~ $search } @{$recording->{events}};
        is_deeply $event && re::Debugger::Replay->new($recording)->source_ranges($event), $ranges,
            "expected pattern bytes for $search";
    }

    # A match the search finishes on its own still leaves steps to read.
    for my $case (
        ["(?<=\n)", "ab\ncd", qr/character a lookbehind needs/, qr/search matched bytes \[3,3\) without/],
        ['(?<=q)', 'abc', qr/character a lookbehind needs/, qr/search found no match/],
        ['^\s*$', '   ', qr/whitespace covers the whole subject/, qr/search matched bytes \[0,3\) without/],
        ['^\s*$', ' x ', qr/whitespace covers the whole subject/, qr/search found no match/],
        ['^abc', 'xbc', qr/First literal cannot match at the anchored start/, qr/First literal/],
    ) {
        my ($pattern, $subject, $first, $last) = @$case;
        my $recording = re::Debugger::Trace::record($pattern, $subject, 1, 1);
        my @texts = map { $_->{text} } grep { $_->{kind} eq 'search' } @{$recording->{events}};
        ok @texts && $texts[0] =~ $first && $texts[-1] =~ $last,
            "the search shortcut for " . re::Debugger::display($pattern) . " on " . re::Debugger::display($subject) . ' is recorded'
            or diag join "\n", @texts;
    }
    my $shared = re::Debugger::Trace::record('(?:qfoo|zfoo)', 'qfoo', 1, 1);
    my ($shared_hit) = grep { $_->{kind} eq 'search' && $_->{text} =~ /^Found the anchored/ }
                       @{$shared->{events}};
    ok $shared_hit, 'the shared check was used';
    ok $shared_hit && !re::Debugger::Replay->new($shared)->source_ranges($shared_hit),
        'a shared check without complete provenance attributes neither arm';
}

SKIP: {
    skip 'Perl has no structured regex recorder', 23 unless re->can('_record_exec');
    ($output, $errors, $status) = cli("ne\nne\nne\nne\nprog\nng\nsi\nprog\nsrc\ng \$\ntrace all\nq\n",
        '--structured', '--eval', '^a(?{ print "code ", 40 + 2; 42 })(??{ "b" })$', 'ab');
    is $status, 0, 'structured replay accepts code output without a trailing newline';
    is $errors, '', 'structured replay of code blocks emits no diagnostics';
    like $output, qr/^  Matched$/m, 'structured replay preserves the result of the dynamic match';
    like $output, qr/^>\s+\d+: EVAL \(\d+\)\n {6}Returned program #\d+ "b"\n/m,
        'the return step expands the returned listing below the calling instruction';
    like $output, qr/^ +\d+: EVAL \(\d+\)\n {6}Returned program #\d+ "b"\n> {8}\d+: EXACT <b>/m,
        'the inlined listing highlights the active instruction and keeps its caller visible';
    like $output, qr/Returned pattern\n  "b"/, 'src displays the returned pattern';
    my @blocks = $output =~ /^step \d+\/\d+  (block_\w+)  subject byte 1/mg;
    is_deeply \@blocks, [qw(block_enter block_return block_enter block_return)],
        'block navigation visits opening and return boundaries at their subject cursor';
    like $output, qr/Return from block #\d+ at regnode \d+\n  returned 42\n/,
        'the literal return shows the value assigned to $^R';
    like $output, qr/Return from block #\d+ at regnode \d+\n  returned "b"\n/,
        'the dynamic return shows the string before entering its program';

    ($output, $errors, $status) = cli("ne\nne\ng \$\ncap\npe\nq\n",
        '--structured', '--eval', '^a(?{ die "block died\n" })b$', 'ab');
    is $status, 0, 'an unfinished match opens for replay';
    like $output, qr/block_unwind.*?Match threw block died.*?block_unwind/s,
        'replay can move backward from the exception to the unwind event';

    ($output, $errors, $status) = cli("ne\nne\nne\ng \$\nq\n",
        '--structured', '--eval', '^(??{ "[" })$', 'ab');
    like $output, qr/block_return.*?Match threw Unmatched \[/s,
        'a dynamic pattern compilation error follows a normal block return';
    unlike $output, qr/block_unwind/, 'compilation failure does not unwind an already returned block';

    ($output, $errors, $status) = cli(("ng\n" x 7) . "g \$\nq\n",
        '--structured', '--eval', '^(??{ qr{a|ab} })(??{ qr{c} })$', 'abc');
    my @programs = $output =~ /^  Switch to returned program #(\d+) "([^"]+)"$/mg;
    is_deeply [@programs[1, 3, 5, 7]], ['a|ab', 'c', 'a|ab', 'c'],
        'the outer tail retries the first returned program before invoking its sibling again';
    ok @programs == 8 && $programs[0] == $programs[4] && $programs[2] != $programs[6],
        'retry keeps its program identity and a subsequent invocation gets a fresh one';

    my $retry = re::Debugger::Trace::record('^(??{ qr{a|ab} })(??{ qr{c} })$', 'abc', 0, 1, 1);
    my @trie_programs = map { $_->{program_id} }
                        grep { $_->{kind} eq 'trie_word' } @{$retry->{events}};
    ok @trie_programs == 2 && $trie_programs[0] > 0 && $trie_programs[0] == $trie_programs[1],
        'both TRIE candidates belong to the same returned program, including on retry';

    my $viewer = re::Debugger::Replay->new($retry);
    $viewer->find_step(1, sub { $_[0]{kind} eq 'node' && $_[0]{program_id} });
    for my $color (0, 1) {
        my $screen = '';
        my $page = 0;
        {
            open my $view, '>', \$screen or die $!;
            local *STDOUT = $view;
            draw_screen($viewer, 'dynamic example', '', \$page, 28, 90, $color);
        }
        if ($color) {
            like $screen, qr/\e\[35m +Returned program #\d+/,
                'the returned listing uses its own terminal color';
        } else {
            like $screen, qr/^\| +\d+: EVAL .*\r\n\| {7}Returned program #\d+/m,
                'the returned listing stays indented without color';
        }
    }

    ($output, $errors, $status) = run_perl("ng\nne\nne\nng\nsi\nprog\nng\ng \$\nq\n",
        '-e', <<'SCRIPT');
use re::Debugger;
my $leaf = qr/b|bc/;
my $middle = qr/(??{ $leaf })/;
my $outer = qr/^a(??{ $middle })$/;
re::Debugger::debug($outer, 'ab', structured => 1);
SCRIPT
    is $status, 0, 'nested precompiled returned programs are replayable';
    my $switch = qr/Switch to returned program/;
    like $output, qr/$switch #(\d+) .*?$switch #\d+ "b\|bc".*?$switch #\1\b/s,
        'leaving the nested returned program restores its caller, not the root';
    like $output, qr/^ {6}Returned program .*\n(?:[^\n]*\n)*? {10}Returned program #\d+ "b\|bc"\n> {12}\d+: EXACT <b>/m,
        'a second returned program is indented under its own caller';
    like $output, qr/Return from block #\d+ at regnode \d+\n  returned qr "b\|bc"\n/,
        'the return step identifies a precompiled regex value';

    ($output, $errors, $status) = run_perl("ne\nne\ng \$\nq\n",
        '-e', <<'SCRIPT');
use re::Debugger;
{
    package DebuggerTestValue;
    use overload '""' => sub { die "unexpected stringification\n" };
}
my $value = bless {}, 'DebuggerTestValue';
re::Debugger::debug(qr/^a(?{ $value })b$/, 'ab', structured => 1);
SCRIPT
    like $output, qr/returned <object>\n.*?  Matched\n/s,
        'inspecting the returned object does not invoke string overload';
}

SKIP: {
    skip 'Perl has no structured regex recorder', 4 unless re->can('_record_exec');
    ($output, $errors, $status) = run_perl("ne\nne\nne\nne\ng \$\nq\n",
        '-e', <<'SCRIPT');
use re::Debugger;
#line 420 "inner fixture.pl"
my $inner = qr/b(?{
    die "nested block died";
})/;
#line 710 "outer fixture.pl"
my $outer = qr/^a(??{
    $inner
})$/;
re::Debugger::debug($outer, 'ab', structured => 1);
SCRIPT
    is $status, 0, 'a nested exception with source locations opens for replay';
    is $errors, '', 'the source locations do not leak to stderr';
    my @locations = $output =~ /^  Perl block  (.+)$/mg;
    is_deeply \@locations, ['outer fixture.pl:711', 'outer fixture.pl:711',
                             'inner fixture.pl:421', 'inner fixture.pl:421'],
        'entry, return and unwind point to the source of their respective blocks';
    like $output, qr/^  Match threw nested block died at inner fixture\.pl line 421\.$/m,
        'recording preserves the original exception location';
}

SKIP: {
    skip 'Perl has no structured capture history', 10 unless re->can('_record_exec');
    ($output, $errors, $status) = cli("na\ncap\nnc\ncap\nnc\ncap\npc\ncap\nnc\nnc\ncap\ng \$\ncap\nq\n",
                                     '--structured', '^(a|ab)c?$', 'ab');
    is $status, 0, 'capture history is available over a pipe';
    is $errors, '', 'capture history emits no diagnostics';
    my @history = $output =~ /^Closed captures at step \d+\n  ([^\n]*)$/mg;
    is_deeply \@history, ['No closed captures', '$1 bytes [0,1) "a"', 'No closed captures',
                          '$1 bytes [0,1) "a"', '$1 bytes [0,2) "ab"'],
        'capture values follow the first alternative, its unwind and the retry in both directions';
    like $output, qr/^  captures changed  \$1 unset$/m, 'a visible rollback is called out on the step';
    like $output, qr/^Final captures\n  whole match chars \[0,2\) "ab"\n  \$1 chars \[0,2\) "ab"$/m,
        'the final result uses the Perl capture arrays';

    ($output, $errors, $status) = cli("nc\nnc\ncap\nq\n", '--structured', '^(?|(a)|(b))+$', 'ab');
    is $status, 0, 'branch reset capture replay succeeds';
    like $output, qr/^Closed captures at step \d+\n  \$1 bytes \[1,2\) "b"$/m,
        'branch-reset alternatives use the same logical capture number';
    unlike $output, qr/\$2 wrote/, 'close steps use logical numbering too';

    ($output, $errors, $status) = cli("nc\ncap\nq\n", '--structured', '--utf8', "(\xC3\xA9)(.)",
                                     "x\xC3\xA9\xE4\xB8\xAD");
    is $errors, '', 'UTF-8 capture history renders without diagnostics';
    like $output, qr/^  \$1 bytes \[1,3\) "\\x\{E9\}"$/m,
        'capture preview decodes byte spans on character boundaries';
}

SKIP: {
    skip 'Perl has no Nu-regex engine', 8 unless re->can('_select');
    my $recording = re::Debugger::Trace::record('(foo\b\d+|bar\w+|bop\s+)', 'bar1', 1);
    is $recording->{program}{compiler}, 'Nu-regex', 'Nu-regex compiler selected';
    my ($word) = grep { $_->{kind} eq 'trie_word' } @{$recording->{events}};
    is $word->{word}, 2, 'selected TRIE word keeps its number';
    like $recording->{program}{nodes}{$word->{node}}{description}, qr/^TRIE/,
        'word refers to the aggregate TRIE node';
    ok grep({ $_->[1] =~ /<bar> \(\d+\)/ } @{$recording->{program}{listing}}),
        'DUMP retains the per-word continuation listing';
    my $replay = re::Debugger::Replay->new($recording);
    my $bar = $replay->trie_word($word);
    is $bar->{text}, '<bar>', 'jump TRIE candidate shows its DUMP word';
    my ($dispatch) = grep { $_->{kind} eq 'node' && $_->{byte} == 3 } @{$recording->{events}};
    is $bar->{continuation}, $dispatch->{node}, 'jump target agrees with execution';

    my $nested = re::Debugger::Trace::record('^(?:foo(?:cat|dog)\d+|bar\w+|bop\s+)$', 'foodog1', 1);
    $replay = re::Debugger::Replay->new($nested);
    my ($outer, $inner) = grep { $_->{kind} eq 'trie_word' } @{$nested->{events}};
    is $replay->trie_word($outer)->{continuation}, $inner->{node},
        'outer word continues at the nested TRIE';
    is $replay->trie_word($inner)->{text}, '<dog>', 'word numbers belong to their own TRIE';
}

SKIP: {
    skip 'Perl has no Nu-regex capture history', 2
        unless re->can('_select') && re->can('_record_exec');
    ($output, $errors, $status) = cli("nc\nnc\ncap\nq\n", '--nurex', '--structured',
                                     '\A(*clear_capture_mode:(a)?b)+\z', 'abb');
    is $errors, '', 'clear capture mode emits no replay diagnostics';
    like $output, qr/^  captures changed  \$1 unset\nClosed captures at step \d+\n  No closed captures$/m,
        'capture history observes a repeat clearing a group without a backtrack';
}

SKIP: {
    skip 'Perl has no debugger source map', 14 unless re->can('_source_map');
    my $pattern = '^(a|ab)c?$';
    my $recording = re::Debugger::Trace::record($pattern, 'ab', 1, 1);
    my $viewer = re::Debugger::Replay->new($recording);
    my ($prefix, $trie, @words);
    for my $event (@{$recording->{events}}) {
        $prefix = $event if ($event->{description} // '') eq 'EXACT <a>';
        $trie = $event if ($event->{description} // '') =~ /^TRIE/;
        push @words, $event if $event->{kind} eq 'trie_word';
    }
    is_deeply $viewer->source_ranges($prefix), [[2, 3], [4, 5]],
        'factored prefix maps to both original copies';
    is_deeply $viewer->source_ranges($trie), [[3, 3], [5, 6]],
        'aggregate TRIE maps to the remaining suffixes';
    is_deeply $viewer->source_ranges($words[0]), [[3, 3]], 'empty candidate has its source boundary';
    is_deeply $viewer->source_ranges($words[1]), [[5, 6]], 'retry maps to its own suffix';

    ($output, $errors, $status) = cli("nw\nsrc\nsi\nsrc\nq\n", '--nurex', '--structured',
                                     '(foo\b\d+|bar\w+|bop\s+)', 'bar1');
    is $errors, '', 'jump-trie source view has clean stderr';
    like $output, qr/^  bytes \[10,13\)$/m, 'jump-trie word maps to bar';
    like $output, qr/^  bytes \[13,16\)$/m, 'jump-trie continuation maps to its own expression';

    ($output, $errors, $status) = cli("nw\nsrc\nq\n", '--nurex', '^(foo|bar|\d+|baz|quux)$', 'quux');
    like $output, qr/^  bytes \[18,22\)$/m, 'partial trie keeps its individual word range in text mode';
    is $errors, '', 'partial-trie source view has clean stderr';

    ($output, $errors, $status) = cli("si\nsi\nsi\nsrc\nq\n", '--nurex', '--structured', '--utf8',
                                     "^(\xC3\xA9|\xC3\xA9b)\$", "\xC3\xA9b");
    like $output, qr/^  bytes \[2,4\), \[5,7\)$/m, 'UTF-8 prefix retains both source byte ranges';
    like $output, qr/^    \^{6} \^{6} +$/m, 'the display underlines whole escaped characters';

    my $spelling = chr(0xE9) . '\x{100}';
    my $upgraded = re::Debugger::Trace::record("($spelling)", "\x{E9}\x{100}", 1, 1);
    my ($literal) = grep { ($_->{description} // '') =~ /^EXACT/ } @{$upgraded->{events}};
    is_deeply(re::Debugger::Replay->new($upgraded)->source_ranges($literal),
        [[1, 2], [2, 1 + length $spelling]], 'upgraded pattern offsets still index the original bytes');

    my $joined = re::Debugger::Trace::record('^(f(?:oo))$', 'foo', 1, 1);
    my ($joined_word) = grep { ($_->{description} // '') eq 'EXACT <foo>' } @{$joined->{events}};
    is_deeply(re::Debugger::Replay->new($joined)->source_ranges($joined_word),
        [[2, 3], [6, 8]], 'joined literals retain disjoint spellings across a group');

    my $nested_pattern = '^(?:foo(?:cat|dog)\d+|bar\w+|bop\s+)$';
    my $nested = re::Debugger::Trace::record($nested_pattern, 'foodog1', 1, 1);
    my $nested_viewer = re::Debugger::Replay->new($nested);
    my @spellings;
    for my $candidate (grep { $_->{kind} eq 'trie_word' } @{$nested->{events}}) {
        my $parts = $nested_viewer->source_ranges($candidate) // [];
        push @spellings, join('', map { substr($nested_pattern, $_->[0], $_->[1] - $_->[0]) } @$parts);
    }
    is_deeply \@spellings, ['foo', 'dog'], 'a nested trie leaves both continuation maps intact';
}

SKIP: {
    skip 'Perl has no debugger rewrite metadata', 25 unless re->can('_pretty_info');
    ($output, $errors, $status) = cli("si\nsi\nopt\nq\n", '--nurex', '--structured',
                                     '^(?:a{2}){3}$', 'aaaaaa');
    is $status, 0, 'rewrite view works over a pipe';
    is $errors, '', 'rewrite view has clean stderr';
    like $output, qr/^  rewrite  Combined the bounds of nested repeats$/m,
        'the loop explains its combined bounds';
    like $output, qr/^  \^a\{6\}\$\n   \^{4} *$/m, 'the rewritten pattern marks the folded repeat';
    like $output, qr/^  pattern bytes \[4,8\), \[9,12\)$/m, 'the repeat keeps the two original bounds';

    ($output, $errors, $status) = cli("si\nsi\nopt\nq\n", '--nurex', '--structured', '^(?:a|b)$', 'b');
    like $output, qr/^  rewrite  Merged single-character alternatives into a class$/m,
        'class merge explains the character class';
    like $output, qr/^  pattern bytes \[4,5\), \[6,7\)$/m,
        'original pattern marks the alternatives individually';

    my $pattern = '^(a|ab)c?$';
    my $recording = re::Debugger::Trace::record($pattern, 'ab', 1, 1);
    my $viewer = re::Debugger::Replay->new($recording);
    my ($prefix, $loop);
    for my $i (0 .. $#{$recording->{events}}) {
        my $description = $recording->{events}[$i]{description} // '';
        $prefix //= $i if $description eq 'EXACT <a>';
        $loop //= $i if $description =~ /^CURLY/;
    }
    $viewer->seek($prefix);
    my $prefix_rewrite = $viewer->rewrite_for($viewer->event);
    is $prefix_rewrite->{flags}, 16, 'emitted shared prefix has its own rewrite tag';
    ok !$prefix_rewrite->{ranges}, 'emitted prefix has no span in the pre-emission rendering';
    $viewer->seek($loop);
    my $frame = '';
    {
        open my $view, '>', \$frame or die $!;
        local *STDOUT = $view;
        my $page = 0;
        draw_screen($viewer, $pattern, "step detail\n", \$page, 23, 80, 1, 0);
    }
    like $frame, qr/Optimized {5,}a +[^\n]*\n[^\n]* {5,}\| ab /,
        'the optimized view preserves the renderer indentation for alternatives';
    like $frame, qr/\e\[1;7;36m[ ]*c\?\+\e\[0m/,
        'terminal marks the corresponding construct in the indented optimized pattern';
    my $original = '';
    {
        open my $view, '>', \$original or die $!;
        local *STDOUT = $view;
        local $viewer->{screen_original} = 1;
        my $page = 0;
        draw_screen($viewer, $pattern, "step detail\n", \$page, 23, 80, 1, 0);
    }
    like $original, qr/Original +\^\(a\|ab\)\e\[1;7;36mc\?\e\[0m\$/,
        'the original view has its own source highlight';
    is scalar(() = $original =~ /\r\n/g), scalar(() = $frame =~ /\r\n/g),
        'switching pattern views keeps the terminal frame height';

    my $explicit = re::Debugger::Trace::record('^(a|ab)c?+$', 'ab', 1, 1);
    my ($explicit_loop) = grep { ($_->{description} // '') =~ /^CURLY/ } @{$explicit->{events}};
    my $explicit_info = re::Debugger::Replay->new($explicit)->rewrite_for($explicit_loop);
    ok !($explicit_info->{flags} & 8), 'an explicit possessive repeat has no automatic rewrite tag';

    my $eval_pattern = '^a(?{42})(??{qr{b}})c$';
    my $eval_recording = re::Debugger::Trace::record($eval_pattern, 'abc', 1, 1, 1);
    my $eval_viewer = re::Debugger::Replay->new($eval_recording);
    my @blocks;
    for my $event (grep { ($_->{description} // '') eq 'EVAL' } @{$eval_recording->{events}}) {
        my $entry = $eval_viewer->rewrite_for($event, 'pretty');
        push @blocks, map { substr($eval_recording->{pretty}{view}{text}, $_->[0], $_->[1] - $_->[0]) }
            @{$entry->{ranges} // []};
    }
    is_deeply \@blocks, ['(?{42})', '(??{qr{b}})'],
        'pretty highlights cover the eval groups without their line breaks or indentation';

    my $joined_recording = re::Debugger::Trace::record('^a(?:b)c$', 'abc', 1, 1);
    my $joined_viewer = re::Debugger::Replay->new($joined_recording);
    my ($joined_node) = grep { ($_->{description} // '') eq 'EXACT <abc>' } @{$joined_recording->{events}};
    my @joined_spellings;
    for my $format (qw(rewrite pretty)) {
        my $entry = $joined_viewer->rewrite_for($joined_node, $format);
        push @joined_spellings, map { substr($joined_recording->{$format}{view}{text}, $_->[0], $_->[1] - $_->[0]) }
            @{$entry->{ranges} // []};
    }
    is_deeply \@joined_spellings, ['abc', 'abc'],
        'joined literals keep separate offsets in compact and indented patterns';

    my $dynamic = '\A(?:a{2}){25}' . ('(x)' x 20) . '(??{ qr{b} })\z';
    my $recorded = re::Debugger::Trace::record($dynamic, ('a' x 50) . ('x' x 20) . 'b', 1, 1, 1);
    my $dynamic_viewer = re::Debugger::Replay->new($recorded);
    for my $cols (80, 112, 150) {
        my (@patterns, $screen);
        $dynamic_viewer->seek(0);
        for my $kind (qw(block_return program node)) {
            $dynamic_viewer->find_step(1, sub { $_[0]{kind} eq $kind });
            $screen = '';
            {
                open my $view, '>', \$screen or die $!;
                local *STDOUT = $view;
                my $page = 0;
                draw_screen($dynamic_viewer, $dynamic, '', \$page, 28, $cols, 0, 0);
            }
            $screen =~ s/\e\[[0-9;?]*[A-Za-z]//g;
            my @lines = split /\r\n/, $screen;
            push @patterns, $cols == 80 ? join("\n", @lines[1 .. 6])
                : join("\n", map { /^(\|[^|]*\|)/; $1 } @lines[1 .. 13]);
        }
        is_deeply \@patterns, [($patterns[0]) x 3],
            "the optimized pattern stays fixed across the dynamic switch at $cols columns";
        like $screen, qr/\| >\s+\d+: EXACT <b>/,
            "the returned instruction remains marked at $cols columns";
        my $layout = $cols == 80 ? qr/^\| Optimized /m
                   : $cols == 112 ? qr/^\+- Optimized .*\+- Program /
                   : qr/^\+- Optimized .*\+- Program .*\+- State stack  depth 2 .*\| Regex calls .*\r\n.*Outer pattern.*>.*"b"/s;
        like $screen, $layout, "the terminal chooses the expected layout at $cols columns";
    }
}

# Calls to groups of the pattern itself are followed through the
# backtracking states, so the open calls are known at every step.
SKIP: {
    skip 'Perl has no structured regex recorder', 11 unless re->can('_record_exec');

    my $grammar = '^(?&pair)$(?(DEFINE)(?<pair>(?&item)(?&item))(?<item>\d+))';
    my $called = re::Debugger::Replay->new(re::Debugger::Trace::record($grammar, '12', 0, 1));
    my $stack = sub { join '>', map { $_->{name} } @{ $_[0]{calls} // [] } };
    my (%seen, @order);
    for my $event (@{$called->{events}}) {
        my $open = $stack->($event);
        push @order, $open unless $seen{$open}++;
    }
    is_deeply \@order, [ '', 'pair', 'pair>item' ], 'the open calls nest as the groups call each other';

    my @states = map { $stack->($_) } @{$called->{events}};
    my ($backed) = grep { $states[$_] eq 'pair' && $states[$_ - 1] eq 'pair>item'
        && $called->{events}[$_]{kind} eq 'push' } 1 .. $#states;
    ok defined $backed, 'a call closes when the group has matched and its caller carries on';
    my ($reopened) = grep { $states[$_] eq 'pair>item' && $states[$_ - 1] eq 'pair'
        && $called->{events}[$_]{kind} eq 'pop' } 1 .. $#states;
    ok defined $reopened, 'backtracking into a matched group reopens its call';
    is $states[-1], '', 'no call is open once the match has succeeded';

    $called->seek((grep { $states[$_] eq 'pair>item' } 0 .. $#states)[0]);
    my ($text, $screen, $page) = ('', '', 0);
    {
        open my $view, '>', \$text or die $!;
        local *STDOUT = $view;
        re::Debugger::show_step($called);
    }
    like $text, qr/^  in pair > item$/m, 'the step details name the open calls';
    {
        open my $view, '>', \$screen or die $!;
        local *STDOUT = $view;
        draw_screen($called, $grammar, $text, \$page, 30, 150, 0, 0);
    }
    like $screen, qr/\| Group calls  depth 2 +\|\r\n[^\r]*\|   pair +\|\r\n[^\r]*\| >  item +\|/,
        'a wide terminal lists them in the calls pane with the innermost marked';
    like $screen, qr/\+- State stack  depth 2 -+\+\r\n[^\r]*\|   #0 EVAL_postponed_A at 0  regnode 2 +\|\r\n[^\r]*\| > #1 EVAL_postponed_A at \d+  regnode 12 +\|/,
        'the same pane lists the pending states above them with the newest marked';

    # nd and pd move between calls and returns, and Tab does the same
    # during the match of a pattern that calls its groups.
    $called->seek(0);
    my @visited;
    {
        open my $view, '>', \my $unused or die $!;
        local *STDOUT = $view;
        for (1 .. 3) {
            re::Debugger::replay_command($called, 'nd');
            push @visited, $stack->($called->event);
        }
    }
    is_deeply \@visited, [ 'pair', 'pair>item', 'pair' ], 'nd stops at each call and return';
    is re::Debugger::key_command($called, 'tab'), 'nd', 'Tab moves by group call during such a match';
    {
        open my $view, '>', \my $unused or die $!;
        local *STDOUT = $view;
        re::Debugger::replay_command($called, 'pd');
    }
    is $stack->($called->event), 'pair>item', 'pd goes back to the earlier call';
    isnt $stack->($called->{events}[$called->{index} - 1]), 'pair>item', 'at the step where it began';
    my $plain = re::Debugger::Replay->new(re::Debugger::Trace::record('a+b', 'aab', 0, 1));
    is re::Debugger::key_command($plain, 'tab'), 'na', 'and by match attempt when the pattern calls nothing';
}

# A run of unset captures in the result takes one line.
{
    my $said = '';
    {
        open my $view, '>', \$said or die $!;
        local *STDOUT = $view;
        re::Debugger::show_final_captures('abcd', [ [0, 4], undef, undef, [1, 2], undef, undef, undef, undef ]);
    }
    is $said, <<'EXPECT', 'runs of three or more unset captures are joined';
  whole match chars [0,4) "abcd"
  $1 unset
  $2 unset
  $3 chars [1,2) "b"
  $4 .. $7 unset
EXPECT
}

# A move past either end of the timeline keeps the screen as it was and
# flashes the frame.

{
    local @ENV{qw(COLUMNS LINES)} = (100, 30);
    my $session = q{
        my $replay = re::Debugger::Replay->new(re::Debugger::Trace::record("ab", "ab", 1, 1));
        re::Debugger::screen_session($replay, "ab", 1);
    };
    ($output, $errors, $status) = run_perl("g \$\ns\nb\nq\n", '-Mre::Debugger', '-e', $session);
    is $errors, '', 'a screen session driven from a pipe has clean stderr';

    my (undef, $session_text) = split /\e\[\?1049[hl]/, $output;
    my @frames = split /(?=\e\[H)/, $session_text // '';
    my @steps = map { /step (\d+)\/\d+/ ? $1 : -1 } @frames;
    my @flashes = map { /\e\[7;/ ? 1 : 0 } @frames;
    my $last = $steps[1];

    is_deeply \@steps, [ 0, $last, $last, $last, $last - 1 ],
        'stepping past the last step stays on it';
    is_deeply \@flashes, [ 0, 0, 1, 0, 0 ], 'the refused step flashes the frame once';
    unlike $output, qr/No such step/, 'the refused step replaces no details';
}

# A position under /ii is a subject offset and a distance into the fold
# of the character there.

SKIP: {
    local @ENV{qw(PERL_FOLD_II PERL_FOLD_SPIKE PERL_NUREX)} = (1, 1, 1);
    my $sharp_s = "\xC3\x9F";
    ($output, $errors, $status) = cli("si\n" x 8 . "g \$\nq\n", '--utf8', '--nurex', '--structured',
        '(?ii)^s+t?s*$', $sharp_s);
    skip 'Perl has no pending-fold matcher', 9
        unless $status == 0 && $output =~ /^  Matched$/m && $output =~ /^program\n(?:.*\n)*?.*EXACTFU <s>/m;

    is $errors, '', 'a match that stops inside a fold replays cleanly';
    like $output, qr/^step \d+\/\d+  node  subject byte 0  trace depth \d+\n.*\n  regnode \d+ EXACTFU <s>/m,
        'the first s is tried at the start of the sharp s';
    like $output, qr/^step \d+\/\d+  node  subject byte 0 \+ 1 in fold  trace depth \d+\n.*\n.*\n  regnode \d+ EXACTFU <s>/m,
        'the second s is tried one character into its fold';
    like $output, qr/^  mid-fold  "\\x\{DF\}" folds to "ss", 1 of 2 matched$/m,
        'the step says how much of the fold has matched';
    like $output, qr/in fold.*\n(?:.*\n)*?step \d+\/\d+  node  subject byte 2  trace depth/,
        'the offset is gone once the fold is complete';

    # A trie word can end inside a fold, and the next one can start there.
    ($output, $errors, $status) = cli("g 2\n" . "s\n" x 4 . "q\n", '--utf8', '--nurex',
        '--structured', '(?ii)^(?:s|x)(?:st|sb)$', $sharp_s . 'b');
    like $output, qr/^step \d+\/\d+  trie_word  subject byte 0 \+ 1 in fold  .*\n.*\n.*\n.* word #1 <s>/m,
        'a trie word that stops inside a fold says so';
    like $output, qr/^step \d+\/\d+  trie_word  subject byte 3  .*\n.*\n.* word #2 <sb>/m,
        'the word that takes the rest of the fold ends on a character';

    # The tree says which nodes a fold can cross.
    ($output, $errors, $status) = cli("s\n" x 40 . "q\n", '--utf8', '--nurex', '--structured',
        '--ast', '(?ii)^x(?:s|a)s+t$', 'x');
    like $output, qr/^  Find where a fold can cross a node edge\n  #\d+ choice fold-crosses$/m,
        'a rewrite step marks the nodes a fold can cross';
    unlike $output, qr/literal EXACTFU "x".*fold-crosses/,
        'a literal that takes part in no fold is left unmarked';
}

# The subject pane marks how much of the fold under the cursor is used.

{
    my $replay = bless {
        subject => "a\x{DF}b", index => 0, program => {},
        events => [ { kind => 'node', depth => 1, byte => 1, fold => 1, subject_char => 1,
                      subject_window => '<a> <\x{DF}b>' } ],
    }, 're::Debugger::Replay';
    is_deeply [ re::Debugger::screen_subject($replay, 60, 0) ],
        [ 'Subject  byte 1 + 1 in fold', '  a\x{DF}b', '   ^ "s" of "ss" matched' ],
        'the subject pane shows a half-matched fold under the cursor';
    is +(re::Debugger::screen_subject($replay, 20, 0))[2], '   ^',
        'the fold note is dropped when the pane is too narrow for it';
}

done_testing();
