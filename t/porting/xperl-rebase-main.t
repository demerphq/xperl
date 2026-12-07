#!./perl -w

# Drive Porting/xperl-rebase-main against synthetic repositories: a fake
# blead, a fake xperl/main on it with commits that later go upstream in
# several ways, and branches on current and older mains. A scripted
# resolver stands in for the agents, which are never called here.

BEGIN {
    @INC = '..' if -f '../TestInit.pm';
}
use TestInit qw(T); # T is chdir to the top level
use strict;
use warnings;

require './t/test.pl';

find_git_or_skip('all');

use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);

my $version = `git --version`;
my ($major, $minor) = ($version // '') =~ /(\d+)\.(\d+)/;
skip_all('git 2.40 or later is needed')
    unless $major && ($major > 2 || ($major == 2 && $minor >= 40));

my $TOP  = abs_path('.');
my $TOOL = "$TOP/Porting/xperl-rebase-main";

# The built perl needs its own lib; any other perl must not see it.
my $PERL = abs_path($^X);
my @PERL = ($PERL);
push @PERL, "-I$TOP/lib" if -e "$TOP/perl" && $PERL eq abs_path("$TOP/perl");

# Keep the user's Git configuration, hooks and identity out of the test.
my $TMP = tempdir('xperl-rebase-XXXXXX', TMPDIR => 1, CLEANUP => 1);
delete @ENV{qw(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
               GIT_OBJECT_DIRECTORY GIT_CEILING_DIRECTORIES)};
$ENV{HOME}                = $TMP;
$ENV{XDG_CONFIG_HOME}     = "$TMP/.config";
$ENV{GIT_CONFIG_NOSYSTEM} = 1;
$ENV{GIT_AUTHOR_NAME}     = $ENV{GIT_COMMITTER_NAME}  = 'Test Author';
$ENV{GIT_AUTHOR_EMAIL}    = $ENV{GIT_COMMITTER_EMAIL} = 'author@example.com';

my $REPO    = "$TMP/repo";
my $SCRATCH = "$TMP/scratch";

#
# Helpers
#

# Run a command, returning its exit status and combined output.
sub run {
    my ($dir, @cmd) = @_;
    my $pid = open(my $out, '-|') // die "fork: $!";
    if (!$pid) {
        chdir $dir or die "chdir $dir: $!";
        open STDERR, '>&', \*STDOUT or die;
        exec { $cmd[0] } @cmd;
        die "exec $cmd[0]: $!";
    }
    my $output = do { local $/; <$out> } // '';
    close $out;
    return ($? >> 8, $output);
}

sub g {
    my ($dir, @args) = @_;
    my ($status, $out) = run($dir, 'git', @args);
    die "git @args failed in $dir:\n$out" if $status;
    chomp $out;
    return $out;
}

sub tool {
    my (@args) = @_;
    return run($REPO, @PERL, $TOOL, @args);
}

my $clock = 1_700_000_000;

sub write_file {
    my ($path, $text) = @_;
    open my $fh, '>', $path or die "write $path: $!";
    print {$fh} $text;
    close $fh or die;
}

sub read_file {
    my ($path) = @_;
    open my $fh, '<', $path or die "read $path: $!";
    local $/;
    return scalar <$fh>;
}

sub lines { my ($prefix, $n) = @_; join '', map { "$prefix $_\n" } 1 .. $n }

# Replace line $n of a file in a worktree.
sub edit_line {
    my ($dir, $file, $n, $text) = @_;
    my @lines = split /^/, read_file("$dir/$file");
    $lines[ $n - 1 ] = "$text\n";
    write_file("$dir/$file", join '', @lines);
}

# Commit everything in a worktree at a chosen author date. Returns the
# new commit. The message is kept verbatim.
sub commit {
    my ($dir, $message, $date) = @_;
    $date //= ++$clock;
    local $ENV{GIT_AUTHOR_DATE}    = "\@$date +0000";
    local $ENV{GIT_COMMITTER_DATE} = '@' . ++$clock . ' +0000';
    g($dir, qw(add -A));
    write_file("$TMP/message", $message);
    g($dir, qw(commit -q --cleanup=verbatim -F), "$TMP/message");
    return g($dir, qw(rev-parse HEAD));
}

sub refs_snapshot {
    return g($REPO, qw(for-each-ref --format=%(refname)%20%(objectname)
                       refs/heads refs/remotes));
}

sub copy_ref { my ($run, $name) = @_; "refs/xperl-rebase/runs/$run/heads/$name" }

sub map_of {
    my ($ref, $path) = @_;
    my %map;
    for my $line (split /\n/, g($REPO, qw(cat-file -p), "$ref:$path")) {
        my ($key, $old, $new, $base, $status) = split /\t/, $line;
        $map{$old} = { new => $new, base => $base, status => $status }
            if $key eq 'map';
    }
    return \%map;
}

sub message_of {
    my ($sha) = @_;
    my $raw = g($REPO, qw(cat-file commit), $sha);
    my ($headers, $message) = split /\n\n/, $raw, 2;
    my ($author) = $headers =~ /^(author .*)$/m;
    return ($author, $message);
}

#
# The scripted resolver
#
# It reads one action per call from the actions file, keyed by the
# subject of the commit being replayed, and records what it was given.

my $RESOLVER = "$TMP/resolver.pl";
my $ACTIONS  = "$TMP/actions";
my $RLOG     = "$TMP/resolver.log";
write_file($RESOLVER, <<'END_RESOLVER');
use strict;
use warnings;

my ($actions_file, $log_file) = @ARGV;
my $commit = $ENV{XPERL_REBASE_COMMIT};
chomp(my $subject = `git log -1 --format=%s $commit`);

open my $in, '<', $actions_file or die;
my @actions = <$in>;
close $in;
my ($action, @rest);
for my $line (@actions) {
    my ($s, $a) = split /\t/, $line;
    if (!defined $action && $s eq $subject) { chomp($action = $a) }
    else { push @rest, $line }
}
open my $out, '>', $actions_file or die;
print {$out} @rest;
close $out;
$action //= 'fail';

my $prompt = do { local $/; open my $p, '<', $ENV{XPERL_REBASE_PROMPT} or die; <$p> };
my $stdin  = do { local $/; <STDIN> };
my $prompt_ok = $prompt eq $stdin
    && $prompt =~ /XPERL-REBASE-DECISION/ && $prompt =~ /Add no attribution/
    ? 'prompt-ok' : 'prompt-bad';
my @files = split /\n/, $ENV{XPERL_REBASE_CONFLICTS};
open my $log, '>>', $log_file or die;
print {$log} "$subject|$action|@files|$prompt_ok\n";
close $log;

# Take the replayed commit's side of every conflict.
sub theirs {
    for my $file (@files) {
        open my $fh, '<', $file or die;
        my $text = do { local $/; <$fh> };
        close $fh;
        $text =~ s/^<{7}[^\n]*\n.*?^={7}\n(.*?)^>{7}[^\n]*\n/$1/msg;
        open $fh, '>', $file or die;
        print {$fh} $text;
        close $fh;
    }
}

if ($action eq 'drop') {
    print "XPERL-REBASE-DECISION: drop already upstream in another form\n";
}
elsif ($action eq 'markers') {
    print "XPERL-REBASE-DECISION: resolved (but markers left behind)\n";
}
elsif ($action eq 'extra') {
    theirs();
    open my $fh, '>>', 'other.txt' or die;
    print {$fh} "unrelated\n";
    close $fh;
    print "XPERL-REBASE-DECISION: resolved with an extra edit\n";
}
elsif ($action eq 'theirs') {
    theirs();
    print "XPERL-REBASE-DECISION: resolved\n";
}
else {
    print "XPERL-REBASE-DECISION: fail no idea\n";
}
END_RESOLVER

# The resolver runs under the same perl, with the same library path.
my $RESOLVER_OPT = '--resolver=command:'
    . join ' ', map { "'$_'" } @PERL, $RESOLVER, $ACTIONS, $RLOG;

sub actions {
    my (%pairs) = @_;
    write_file($ACTIONS, join '', map { "$_\t$pairs{$_}\n" } sort keys %pairs);
}

#
# Build the synthetic history
#

make_path($REPO);
g($REPO, qw(init -q -b blead));
g($REPO, qw(config core.autocrlf false));

write_file("$REPO/core.c",    lines('core', 40));
write_file("$REPO/docs.txt",  lines('doc', 10));
write_file("$REPO/lib.pm",    lines('lib', 10));
write_file("$REPO/other.txt", lines('other', 10));
my $B0 = commit($REPO, "blead start\n");

# A main from before the tool, and a branch left on it.
g($REPO, qw(checkout -q -b old-main), $B0);
write_file("$REPO/xperl.txt", "xperl\n");
my $m1_date = ++$clock;
my $m2_date = ++$clock;
my $M1_MESSAGE = "M1 add the XPerl marker file\n\nBody with a trailing space \n\n\nand odd spacing.\n";
commit($REPO, $M1_MESSAGE, $m1_date);
edit_line($REPO, 'core.c', 10, 'core 10 xperl');
commit($REPO, "M2 change core line 10\n", $m2_date);
g($REPO, qw(checkout -q -b xperl/early));
edit_line($REPO, 'docs.txt', 5, 'doc 5 early');
commit($REPO, "early branch change\n");

# Blead moves on, and main is rebased onto it as it was before the tool.
g($REPO, qw(checkout -q blead));
edit_line($REPO, 'other.txt', 1, 'other 1 blead');
my $BX = commit($REPO, "blead progress\n");

# Main starts with a portable fix, which a Perl5 branch also uses.
g($REPO, qw(checkout -q -b xperl/main));
edit_line($REPO, 'other.txt', 9, 'other 9 portable');
my $M0 = commit($REPO, "M0 portable fix\n");
g($REPO, qw(branch yves/on-portable), $M0);
g($REPO, qw(worktree add -q), "$TMP/wt-p", 'yves/on-portable');
edit_line("$TMP/wt-p", 'lib.pm', 7, 'lib 7 perl5');
commit("$TMP/wt-p", "P1 Perl5 work on the portable fix\n");
g($REPO, qw(worktree remove), "$TMP/wt-p");

write_file("$REPO/xperl.txt", "xperl\n");
my $M1 = commit($REPO, $M1_MESSAGE, $m1_date);
edit_line($REPO, 'core.c', 10, 'core 10 xperl');
my $M2 = commit($REPO, "M2 change core line 10\n", $m2_date);
edit_line($REPO, 'lib.pm', 2, 'lib 2 xperl');
my $M3 = commit($REPO, "M3 change lib line 2\n");
edit_line($REPO, 'docs.txt', 5, 'doc 5 xperl');
my $M4 = commit($REPO, "M4 change doc line 5\n");
edit_line($REPO, 'core.c', 30, 'core 30 xperl');
my $M5 = commit($REPO, "M5 change core line 30\n");
write_file("$REPO/feature.c", "feature\n");
my $M6 = commit($REPO, "M6 add feature\n");
g($REPO, qw(branch -q -D old-main));

# Branches on the current main.
g($REPO, qw(branch xperl/feat-a), $M6);
g($REPO, qw(worktree add -q), "$TMP/wt-a", 'xperl/feat-a');
open my $fa, '>>', "$TMP/wt-a/feature.c" or die;
print {$fa} "a1\n";
close $fa;
commit("$TMP/wt-a", "A1 extend feature\n");
open $fa, '>>', "$TMP/wt-a/feature.c" or die;
print {$fa} "a2\n";
close $fa;
my $A2 = commit("$TMP/wt-a", "A2 extend feature again\n");

g($REPO, qw(branch xperl/feat-c), $A2);
g($REPO, qw(worktree add -q --detach), "$TMP/wt-c", 'xperl/feat-c');
write_file("$TMP/wt-c/c.txt", "c\n");
my $C1 = commit("$TMP/wt-c", "C1 stacked on feat-a\n");
g($REPO, qw(worktree remove), "$TMP/wt-c");
g($REPO, qw(update-ref refs/heads/xperl/feat-c), $C1);

g($REPO, qw(branch xperl/feat-b), $M4);
g($REPO, qw(worktree add -q), "$TMP/wt-b", 'xperl/feat-b');
write_file("$TMP/wt-b/b.txt", "b\n");
my $B1 = commit("$TMP/wt-b", "B1 add b\n");
write_file("$TMP/wt-b/b.txt", "b uncommitted\n");       # dirty

g($REPO, qw(branch yves/perl5-fix), $BX);
g($REPO, qw(branch backup/feat-a-old), $A2);

# The published XPerl repository.
g($TMP, qw(init -q --bare xperl.git));
g($REPO, qw(remote add xperl), "$TMP/xperl.git");
g($REPO, qw(worktree add -q -b xperl/gone), "$TMP/wt-gone", $M5);
write_file("$TMP/wt-gone/gone.txt", "gone\n");
commit("$TMP/wt-gone", "G1 published only\n");
g($REPO, qw(worktree remove), "$TMP/wt-gone");
g($REPO, qw(push -q xperl xperl/main xperl/feat-a xperl/gone));
g($REPO, qw(branch -q -D xperl/gone));
g($REPO, qw(fetch -q xperl));

# Blead now takes some of main's changes: M3 and M2 identically but in
# the opposite order, M5 and M4 in other forms.
g($REPO, qw(worktree add -q), "$TMP/wt-blead", 'blead');
my $UP = "$TMP/wt-blead";
edit_line($UP, 'other.txt', 3, 'other 3 blead');
commit($UP, "U1 unrelated\n");
g($UP, qw(cherry-pick), $M3);
my $U2 = g($UP, qw(rev-parse HEAD));
edit_line($UP, 'core.c', 30, 'core 30 upstream');
commit($UP, "U3 core line 30 the upstream way\n");
g($UP, qw(cherry-pick), $M2);
my $U4 = g($UP, qw(rev-parse HEAD));
edit_line($UP, 'docs.txt', 5, 'doc 5 upstream');
my $U5 = commit($UP, "U5 doc line 5 the upstream way\n");

my @COMMON = ('--upstream=blead', "--scratch-dir=$SCRATCH");

#
# Plan
#

my $before = refs_snapshot();
my ($status, $out) = tool(@COMMON);
is($status, 0, 'plan runs') or diag($out);
like($out, qr/already upstream \(dropped by patch-id\): 2/,
     'plan finds the identical upstream copies');
like($out, qr/xperl\/feat-a\s+current main .*-> migrate with main/,
     'a branch on the current main moves with main');
like($out, qr/xperl\/feat-c\s.*stacked on xperl\/feat-a/, 'stacking is found');
like($out, qr/xperl\/feat-b\s.*DIRTY.*accept refused until clean/,
     'a dirty worktree is reported');
like($out, qr/xperl\/early\s+unrecorded old main .*needs --include-unrecorded/,
     'a branch on a pre-tool main needs --include-unrecorded');
like($out, qr/evidence: 2 leading commits match main \(2 by author\+date, 0 by patch-id\)/,
     'the evidence for that match is shown');
like($out, qr/fork point shares 2 main commits and has 1 file main added, 1 named for XPerl, e\.g\. xperl\.txt/,
     'the XPerl-named file is shown');
like($out, qr/yves\/on-portable\s+current main .*-> needs --include-uncertain/,
     'a branch on main\'s portable start is uncertain');
like($out, qr/fork point shares 1 main commit and has 0 files main added, 0 named for XPerl\n/,
     '... with its evidence');
like($out, qr/xperl\/gone\s.*report \(no local branch\)/,
     'a remote-only branch is reported');
like($out, qr/Perl5 or unrelated branches skipped: [1-9]/, 'Perl5 branches are skipped');
like($out, qr/excluded by pattern: 1/, 'backup branches are excluded');
unlike($out, qr/yves\/perl5-fix\s/, 'the Perl5 branch is not listed as XPerl');
is(refs_snapshot(), $before, 'plan changes no refs');

($status, $out) = tool(@COMMON, '--run');
isnt($status, 0, '--run without a resolver is refused');
like($out, qr/needs --resolver/, '... with a reason');

($status, $out) = run($REPO, @PERL, $TOOL, '--help');
like($out, qr/rebase xperl\/main onto blead/, '--help shows the documentation');

#
# Main phase, with a stop for a human
#

actions('M4 change doc line 5' => 'markers', 'M5 change core line 30' => 'drop');
($status, $out) = tool(@COMMON, '--run', '--phase=main', $RESOLVER_OPT);
is($status, 3, 'the run stops when the resolver leaves markers') or diag($out);
like($out, qr/conflict markers left in docs\.txt/, '... and says why');
my ($RUN) = $out =~ /Started run (\S+)/;
ok($RUN, 'a run was started');
my ($scratch) = $out =~ /Scratch worktree: (.*)/;
ok($scratch && -d $scratch, 'the scratch worktree exists while stopped');
like($scratch, qr/^\Q$SCRATCH\E\//, '... under --scratch-dir');
is(refs_snapshot(), $before, 'no real ref moved');

write_file("$scratch/docs.txt", lines('doc', 4) . "doc 5 xperl+upstream\n"
    . join('', map { "doc $_\n" } 6 .. 10));
($status, $out) = tool('--continue');
is($status, 0, '--continue finishes main') or diag($out);
ok(!-d $scratch, 'the scratch worktree is removed afterwards');

my $main_copy = g($REPO, qw(rev-parse), copy_ref($RUN, 'xperl/main'));
my $runmaps = "refs/xperl-rebase/runs/$RUN/maps";
my $map = map_of($runmaps, "$RUN/main/xperl/main.tsv");
is($map->{$M1}{status}, 'clean', 'M1 replays cleanly');
is($map->{$M2}{status}, 'dropped-upstream', 'M2 drops by patch-id');
is($map->{$M3}{status}, 'dropped-upstream', 'M3 drops by patch-id');
is($map->{$M4}{status}, 'resolved', 'M4 was resolved by hand');
is($map->{$M5}{status}, 'dropped-resolver', 'M5 was dropped by the resolver');
is($map->{$M6}{status}, 'clean', 'M6 replays cleanly');
is($map->{$M6}{new}, $main_copy, 'the copy ends at the image of M6');
is($map->{$M5}{base}, $map->{$M4}{new}, 'a dropped commit hands on its predecessor');
is(g($REPO, qw(rev-parse), "$map->{$M0}{new}^"), $U5, 'the copy sits on blead');
is(join('', message_of($map->{$M1}{new})), join('', message_of($M1)),
   'author and message are kept byte for byte');
is(g($REPO, qw(show -s --format=%B), $map->{$M4}{new}), "M4 change doc line 5\n",
   'a resolved commit keeps its message');
is((run($REPO, qw(git grep -n -e ^<<<<<<<), $main_copy))[0], 1,
   'no conflict markers in the copy');
is(g($REPO, qw(rev-parse xperl/main)), $M6, 'the real main has not moved');
isnt((run($REPO, qw(git rev-parse --verify -q refs/xperl-rebase/maps)))[0], 0,
   'nothing is published before accept');

my $rlog = read_file($RLOG);
like($rlog, qr/^M4 change doc line 5\|markers\|docs\.txt\|prompt-ok$/m,
     'the resolver got the prompt and conflict list');

($status, $out) = tool('--status');
like($out, qr/dropped-resolver \S+ \(no upstream match\)/, 'status lists drops for review');
like($out, qr/reordered upstream: \S+ \(upstream \S+\) went in before/,
     'status reports reordered upstream commits');
like($out, qr/git push --force-with-lease=xperl\/main:\w+ xperl xperl\/main:xperl\/main   # after accept/,
     'status shows the push accept will need');
like($out, qr/checked out in \Q$REPO\E: prints git -C/, 'status previews a worktree accept');

#
# Branch phase
#

actions('early branch change' => 'extra');
($status, $out) = tool(@COMMON, '--run', '--phase=branches', '--include-unrecorded',
                       $RESOLVER_OPT);
is($status, 3, 'a branch conflict stops the run') or diag($out);
like($out, qr/files outside the conflict changed: other\.txt/,
     'edits outside the conflict are refused');
is(refs_snapshot(), $before, 'still no real ref moved');

($status, $out) = tool('--discard', 'xperl/early');
is($status, 0, 'one branch copy can be discarded') or diag($out);
($status, $out) = tool('--continue');
is($status, 0, 'the run continues with the other branches') or diag($out);

my $a_copy = g($REPO, qw(rev-parse), copy_ref($RUN, 'xperl/feat-a'));
my $b_copy = g($REPO, qw(rev-parse), copy_ref($RUN, 'xperl/feat-b'));
my $c_copy = g($REPO, qw(rev-parse), copy_ref($RUN, 'xperl/feat-c'));
is(g($REPO, qw(rev-parse), "$a_copy~2"), $main_copy, 'feat-a sits on the new main');
is(g($REPO, qw(rev-parse), "$c_copy^"), $a_copy, 'feat-c sits on the new feat-a');
is(g($REPO, qw(rev-parse), "$b_copy^"), $map->{$M4}{new},
   'feat-b sits on the image of its fork point');
is(read_file("$TMP/wt-b/b.txt"), "b uncommitted\n", 'the dirty worktree is untouched');
is(g("$TMP/wt-a", qw(rev-parse HEAD)), $A2, 'the clean worktree is untouched');
is(refs_snapshot(), $before, 'no real ref moved during the branch phase');

#
# Accept
#

($status, $out) = tool('--accept', 'xperl/feat-c');
is($status, 1, 'a branch cannot be accepted before main');
like($out, qr/accept main first/, '... and says so');

($status, $out) = tool('--accept', 'main');
is($status, 0, 'accepting a checked-out main succeeds') or diag($out);
my ($cmd) = $out =~ /^  (git -C .* reset --keep \w+)$/m;
ok($cmd, 'it prints the command for the worktree');
is(g($REPO, qw(rev-parse xperl/main)), $M6, '... without running it');
ok(g($REPO, qw(rev-parse), "refs/xperl-rebase/backup/$RUN/xperl/main") eq $M6,
   'the backup is written first');
run($REPO, 'sh', '-c', $cmd);

# Land a fix-up on the accepted main first: a ref fast-forwarded past the
# copy's tip still counts as accepted.
my ($main_wt) = $cmd =~ /^git -C (\S+)/;
write_file("$main_wt/fixup.txt", "fix-up\n");
run($main_wt, qw(git add fixup.txt));
run($main_wt, qw(git commit -q -m fixup));
($status, $out) = tool('--status');
like($out, qr/accepted xperl\/main/, 'status records the accept done by hand');
ok(map_of('refs/xperl-rebase/maps', "$RUN/main/xperl/main.tsv")->{$M4},
   'the main map is published');

($status, $out) = tool('--accept', 'xperl/feat-b');
is($status, 1, 'a dirty worktree blocks accept');
like($out, qr/dirty/, '... and says so');

g($REPO, qw(update-ref refs/heads/xperl/feat-c), $A2);
($status, $out) = tool('--accept', 'xperl/feat-c');
is($status, 1, 'a moved ref blocks accept');
like($out, qr/has moved since the run started/, '... and says so');
g($REPO, qw(update-ref refs/heads/xperl/feat-c), $C1);

($status, $out) = tool('--accept', 'xperl/feat-c');
is($status, 0, 'an unchecked-out branch is accepted') or diag($out);
is(g($REPO, qw(rev-parse xperl/feat-c)), $c_copy, '... and moved');
is(g($REPO, qw(rev-parse), "refs/xperl-rebase/backup/$RUN/xperl/feat-c"), $C1,
   '... with a backup of the old tip');

($status, $out) = tool('--accept', 'xperl/feat-a', '--update-worktrees');
is($status, 0, '--update-worktrees accepts a clean checked-out branch') or diag($out);
is(g("$TMP/wt-a", qw(rev-parse HEAD)), $a_copy, '... and updates its worktree');

($status, $out) = tool('--discard');
is($status, 0, 'the rest of the run is discarded') or diag($out);
is(g($REPO, qw(rev-parse xperl/feat-b)), $B1, 'the discarded branch is unchanged');
is((run($REPO, qw(git for-each-ref), "refs/xperl-rebase/runs/$RUN"))[1], '',
   'the run leaves no copies or maps behind');

#
# A second rebase follows the maps of the first
#

edit_line($UP, 'other.txt', 7, 'other 7 blead');
my $U6 = commit($UP, "U6 more blead\n");
# The accepted main is published before the next rebase.
g($REPO, qw(push -q --force xperl xperl/main));
g($REPO, qw(fetch -q xperl));
my $before2 = refs_snapshot();

($status, $out) = tool(@COMMON);
like($out, qr/xperl\/feat-b\s+main of run \Q$RUN\E /,
     'a branch on the old main is found through the published map');

($status, $out) = tool(@COMMON, '--run', $RESOLVER_OPT);
is($status, 0, 'the second run completes') or diag($out);
my ($RUN2) = $out =~ /Started run (\S+)/;
my $map2 = map_of("refs/xperl-rebase/runs/$RUN2/maps", "$RUN2/main/xperl/main.tsv");
my $b_copy2 = g($REPO, qw(rev-parse), copy_ref($RUN2, 'xperl/feat-b'));
is(g($REPO, qw(rev-parse), "$b_copy2^"), $map2->{ $map->{$M4}{new} }{new},
   'feat-b moves through both rebases in one step');
is(g($REPO, qw(rev-parse), "$map2->{ $map->{$M0}{new} }{new}^"), $U6,
   'the second copy of main sits on the new blead');

($status, $out) = tool('--discard');
is($status, 0, 'the second run is discarded');
is(refs_snapshot(), $before2, 'discarding restores every ref');
ok(!-d "$SCRATCH/xperl-rebase-$RUN2", 'and removes the scratch worktree');

done_testing();
