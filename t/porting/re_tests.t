#!./perl -w
#
# Check that t/re/re_tests is well formed, using Porting/re-tests.pl, and
# that the tool's edits keep it that way.
#
# A malformed line does not always make t/re/regexp.t fail: a tab typed as
# spaces, or a stray flag in the result column, can quietly change what a
# test checks.  If this fails, run
#
#     ./perl -Ilib Porting/re-tests.pl check
#
# and fix the lines it reports.
#
# The style of this file is determined by:
#
# perltidy -w -ple -bbb -bbc -bbs -nolq -l=80 -noll -nola \
#   -isbc -nolc -otr -kis -ci=4 -se -sot -sct -nsbl -pt=2 -fs \
#   -fsb='#start-no-tidy' -fse='#end-no-tidy'

BEGIN {
    @INC = '..' if -f '../TestInit.pm';
}
use TestInit qw(T);    # T is chdir to the top level
use strict;
use warnings;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);

require './t/test.pl';

skip_all("list-form pipe open is not available on VMS") if $^O eq "VMS";

my $tool = "Porting/re-tests.pl";

my $dir = tempdir(CLEANUP => 1);

# Run the tool and return its combined output and exit status.  The
# arguments include tabs, parentheses and $&, so pass them as a list rather
# than through a shell, whose quoting differs between platforms.
#
# A small script merges the child's STDERR into the pipe, then runs the
# tool with do(), turning an uncaught die into an exit status as perl
# itself would.  The tool always ends by calling exit, so a do() that
# returns at all has failed, perhaps without setting $@ because the file
# could not be read.  The wrapper is a file rather than a -e argument
# because Win32 builds the child's command line itself and would split the
# code at its quotes.
my $wrapper = "$dir/wrapper.pl";
open my $wfh, ">", $wrapper or die "$wrapper: $!";
print $wfh <<'END';
open STDERR, ">&", \*STDOUT or die "redirect STDERR: $!";
$0 = shift @ARGV;
do "./$0";
print STDERR $@ || "could not run $0: $!\n";
exit 255;
END
close $wfh or die "$wrapper: $!";

sub tool {
    open my $fh, "-|", $^X, "-Ilib", $wrapper, $tool, @_
        or die "run $tool: $!";
    my $out = do { local $/; <$fh> }
        // "";
    close $fh;
    return ($out, $? >> 8);
}

sub slurp {
    open my $fh, "<", $_[0] or die "$_[0]: $!";
    local $/;
    return scalar <$fh>;
}

sub spurt {
    my ($file, $text) = @_;
    open my $fh, ">", $file or die "$file: $!";
    print $fh $text;
    close $fh or die "$file: $!";
}

# --- the real file ---------------------------------------------------------

my ($out, $status) = tool("check");
is($status, 0, "t/re/re_tests passes the format check")
    or diag($out);

# --- edits, on a copy ------------------------------------------------------

make_path("$dir/t/re");
my $copy = "$dir/t/re/re_tests";
copy("t/re/re_tests", $copy) or die "copy: $!";
my $orig = slurp($copy);

sub line_at { (split /\n/, slurp($copy))[ $_[0] - 1 ] }
sub line2   { line_at(2) }

($out, $status) = tool(
    -C => $dir,
    "add",    "--after", 1,
    "--pat",  "a(?:)b",  "--subject", "xab", "--result",  "y",
    "--repl", '$&',      "--expect",  "ab",  "--comment", "added by re_tests.t"
);
is($status, 0, "add succeeds") or diag($out);
my $added = "a(?:)b\txab\ty\t\$&\tab\t\tadded by re_tests.t";
is(line2(), $added, "add writes tab-separated columns");

($out, $status) =
    tool(-C => $dir, "find", "--field", "comment", "added by re_tests");
is($status, 0, "find succeeds");
like($out, qr/^2: /m,               "find reports the line number");
like($out, qr/^\s+subject\s+xab$/m, "and names the columns");

($out, $status) = tool(-C => $dir, "todo", "2");
is($status, 0, "todo succeeds") or diag($out);
like(line2(), qr/^a\(\?:\)b\txab\tTy\t/, "todo flags the result column");

($out, $status) = tool(-C => $dir, "todo", "2");
is($status, 0, "todo on a TODO line succeeds") or diag($out);
like($out,    qr/^=2: already TODO/m,    "and says the line is already TODO");
like(line2(), qr/^a\(\?:\)b\txab\tTy\t/, "without adding a second T");

($out, $status) = tool(-C => $dir, "untodo", "/added by re_tests.t/");
is($status, 0, "untodo succeeds") or diag($out);
like(line2(), qr/^a\(\?:\)b\txab\ty\t/, "untodo removes the flag");

# --- edits that must be refused --------------------------------------------

($out, $status) = tool(-C => $dir, "set", "2", "subject=a\tb");
isnt($status, 0, "set refuses a value containing a tab");
like($out, qr/contains a tab/, "and says why");

# regexp.t splits at most seven columns, so the comment can hold a tab.
($out, $status) = tool(-C => $dir, "set", "2", "comment=has\ta tab");
is($status, 0, "set allows a tab in the comment") or diag($out);
($out, $status) = tool(-C => $dir, "set", "2", "comment=added by re_tests.t");
is(line2(), $added, "and the comment can be restored") or diag($out);

($out, $status) = tool(-C => $dir, "set", "2", "result=yz");
isnt($status, 0, "set refuses an edit that breaks the result column");
like($out, qr/unknown flag 'z'/, "and says why");
unlike($out, qr/uninitialized/, "without warnings of its own");

($out, $status) = tool(
    -C => $dir,
    "add",   "--after", 1,
    "--pat", "a", "--subject", "a", "--result", "y"
);
isnt($status, 0, "add refuses a y result without repl and expect");
like($out, qr/needs --repl and --expect/, "and says why");

($out, $status) = tool(-C => $dir, "set", "2-3", "result=n");
isnt($status, 0, "set refuses a selector matching several lines");
like($out, qr/selects 2/, "and says why");

($out, $status) = tool(-C => $dir, "todo", "1");
isnt($status, 0, "edits refuse comment lines");
like($out, qr/line 1 is not a test/, "and says why");

# regexp.t would skip such a line and report it as passing.
($out, $status) = tool(-C => $dir, "set", "2", "pat=#a");
isnt($status, 0, "set refuses to turn a test into a comment");
like($out, qr/would not be a test line/, "and says why");

is(line2(), $added, "refused edits leave the line alone");

# --- edits that only warn are written ---------------------------------------

($out, $status) = tool(-C => $dir, "set", "2", "subject=xyab");
is($status, 0, "set succeeds") or diag($out);
like(line2(), qr/^a\(\?:\)b\txyab\ty\t/, "and changes only that column");

($out, $status) = tool(-C => $dir, "set", "2", "pat=a(?:)b ");
is($status, 0, "an edit that adds only a warning is written") or diag($out);
like(
    $out,
    qr/warning: pattern starts or ends with a space/,
    "and the warning is shown"
);
($out, $status) = tool(-C => $dir, "set", "2", "pat=a(?:)b", "subject=xab");
is($status, 0,      "set can change several columns at once") or diag($out);
is(line2(), $added, "and changes them all");

($out, $status) = tool(-C => $dir, "set", "2", "comment=");
is($status, 0, "clearing the comment succeeds") or diag($out);
is(line2(), "a(?:)b\txab\ty\t\$&\tab", "and leaves no empty columns behind");
($out, $status) = tool(-C => $dir, "set", "2", "comment=added by re_tests.t");
is(line2(), $added, "setting the comment again restores the line")
    or diag($out);

($out, $status) = tool(-C => $dir, "todo", "//");
isnt($status, 0, "an empty /TEXT/ is refused");
like($out, qr/empty \/TEXT\//, "and says why");

($out, $status) = tool(-C => $dir, "check", "2");
isnt($status, 0, "check refuses arguments");

($out, $status) = tool(-C => $dir, "show", "2");
is($status, 0, "show succeeds") or diag($out);
like($out, qr/^2: a\(\?:\)b\t/m,                     "show prints the line");
like($out, qr/^\s+comment\s+added by re_tests\.t$/m, "and names its columns");

($out, $status) = tool(-C => $dir, "show", "3-2");
isnt($status, 0, "a backwards range is refused");
like($out, qr/runs backwards/, "and says why");

($out, $status) = tool(-C => $dir, "frobnicate");
isnt($status, 0, "an unknown command is refused");

# --- positions for add ------------------------------------------------------

my @new = ("--pat", "q", "--subject", "x", "--result", "n");

($out, $status) = tool(-C => $dir, "add", "--before", 2, @new);
is($status,    0,               "add --before succeeds") or diag($out);
is(line_at(2), "q\tx\tn\t-\t-", "and inserts before that line");
is(line_at(3), $added,          "moving it down");
($out, $status) = tool(-C => $dir, "delete", 2);
is($status, 0, "and the inserted line can be deleted again") or diag($out);

($out, $status) =
    tool(-C => $dir, "add", "--after-text", "added by re_tests.t", @new);
is($status,    0,               "add --after-text succeeds") or diag($out);
is(line_at(3), "q\tx\tn\t-\t-", "and inserts after the matching line");
($out, $status) = tool(-C => $dir, "delete", 3);
is($status, 0, "and that line can be deleted again") or diag($out);

($out, $status) = tool(-C => $dir, "add", "--before-text", "abc", @new);
isnt($status, 0, "add refuses text that matches several lines");
like($out, qr/matches \d+ lines, not one/, "and says why");

# --- dry runs and deletion -------------------------------------------------

($out, $status) = tool(-C => $dir, "delete", "2", "-n");
is($status, 0, "a dry run succeeds");
like($out,         qr/dry run/,              "and says so");
like(slurp($copy), qr/added by re_tests\.t/, "and leaves the file alone");

($out, $status) = tool(-C => $dir, "find", "no test has this text");
is($status, 1, "find without a match returns 1");

($out, $status) = tool(-C => $dir, "delete", "/added by re_tests.t/");
is($status,      0,     "delete succeeds");
is(slurp($copy), $orig, "and restores the original file");

# --- CRLF line endings ------------------------------------------------------

# A checkout may have CRLF line endings, which t/re/regexp.t reads without
# trouble; the tool must accept them and keep them.
my $crlf_dir = tempdir(CLEANUP => 1);
make_path("$crlf_dir/t/re");
my $crlf = "$crlf_dir/t/re/re_tests";
open my $cfh, ">:raw", $crlf or die "$crlf: $!";
print $cfh map { "$_\r\n" } split /\n/, $orig;
close $cfh or die "$crlf: $!";

# Only Windows reads such a file correctly, so check reports it elsewhere.
($out, $status) = tool(-C => $crlf_dir, "check");
if ($^O eq "MSWin32") {
    is($status, 0, "check accepts CRLF line endings on Windows") or diag($out);
}
else {
    isnt($status, 0, "check reports CRLF line endings off Windows");
    like($out, qr/CRLF line endings/, "and says why");
}

($out, $status) = tool(-C => $crlf_dir, "todo", "/abc\tabc\ty\t/");
is($status, 0, "an edit succeeds on a CRLF file") or diag($out);
open $cfh, "<:raw", $crlf or die "$crlf: $!";
my $raw = do { local $/; <$cfh> };
close $cfh;
unlike($raw, qr/(?<!\r)\n/, "and keeps CRLF on every line");

# A CRLF line in an LF file, as a paste from a Windows editor leaves it,
# keeps its CR in the last column when regexp.t reads it off Windows.
# The line is found by content, since the header of the file can grow.
my @mixed     = split /\n/, $orig, -1;
my ($cr_line) = grep { $mixed[ $_ - 1 ] =~ /^abc\tabc\ty\t/ } 1 .. @mixed;
$mixed[ $cr_line - 1 ] .= "\r";
open $cfh, ">:raw", $crlf or die "$crlf: $!";
print $cfh join "\n", @mixed;
close $cfh or die "$crlf: $!";

($out, $status) = tool(-C => $crlf_dir, "check");
isnt($status, 0, "check reports a CRLF line in an LF file");
like(
    $out,
    qr/^line $cr_line: \w+ contains a carriage return/m,
    "and names the line"
);

# --- the check itself ------------------------------------------------------

# A line typed with spaces instead of tabs, a line with too few columns,
# a result with two outcomes, a result using the threads-only t flag, and
# results with a flag that regexp.t would remove only once.
open my $fh, ">>", $copy or die "$copy: $!";
print $fh "abc    abc    y\n";
print $fh "abc\tabc\tn\n";
print $fh "abc\tabc\tyn\t\$&\tabc\n";
print $fh "abc\tabc\ttn\t-\t-\n";
print $fh "abc\tabc\tTTn\t-\t-\n";
print $fh "abc\tabc\tsSn\t-\t-\n";
print $fh "abc\tabc\tT\t-\t-\n";
close $fh or die "$copy: $!";

($out, $status) = tool(-C => $dir, "check");
isnt($status, 0, "check fails on malformed lines");
like($out, qr/no tab/,                      "it reports a line without tabs");
like($out, qr/only 3 columns/,              "it reports a short line");
like($out, qr/more than one of y, n and c/, "it reports a doubled outcome");
like($out, qr/combines t with n or c/,      "it reports t with n");
like($out, qr/repeats the flag 'T'/,        "it reports a repeated flag");
like($out, qr/repeats the flag 'S'/,        "and counts s and S as one");
like($out, qr/has none of y, n and c/,      "it reports a missing outcome");

# --- running tests ---------------------------------------------------------

# Run a plain test from the real file, found by content since line numbers
# change as tests are added.
my @real    = split /\n/, slurp("t/re/re_tests");
my ($plain) = grep { $real[ $_ - 1 ] =~ /^abc\tabc\ty\t/ } 1 .. @real;

SKIP: {
    skip("no plain abc test in t/re/re_tests", 2) unless $plain;
    ($out, $status) = tool("run", $plain);
    is($status, 0, "run succeeds") or diag($out);
    like($out, qr/^ok $plain\b/m, "and reports regexp.t's result");
}

# A copy has no regexp.t of its own, so it is run by this tree's.  Each
# added test matches where it should not, so it fails; marked TODO, the
# failure is expected and run succeeds.
my $fail_dir = "$dir/fail";
make_path("$fail_dir/t/re");
my @fail_lines = split /\n/, $orig;
push @fail_lines, "abc\tabc\tn\t-\t-\t\tdeliberately wrong",
    "abc\tabc\tTn\t-\t-\t\tdeliberately todo";
spurt("$fail_dir/t/re/re_tests", join "\n", @fail_lines, "");

($out, $status) = tool(-C => $fail_dir, "run", "/deliberately todo/");
is($status, 0, "run does not fail on a failing TODO test") or diag($out);
like($out, qr/^not ok \d+.*# TODO/m, "and shows it failing as TODO");

($out, $status) = tool(-C => $fail_dir, "run", "/deliberately wrong/");
isnt($status, 0, "run fails on a failing test");
like($out, qr/^not ok \d+/m, "and shows regexp.t's result");
unlike($out, qr/^1\.\.\d+/m, "but not the plan printed after the test");

# --- a file that already has an error ---------------------------------------

# An edit that only changes the text of an existing problem is allowed:
# marking a test with an unknown flag as TODO leaves that flag unknown.
my $bad_dir = "$dir/bad";
make_path("$bad_dir/t/re");
spurt("$bad_dir/t/re/re_tests", join "\n", @fail_lines,
    "abc\tabc\tyz\t-\t-\t\tunknown flag", "");

($out, $status) = tool(-C => $bad_dir, "todo", "/unknown flag/");
is($status, 0, "an edit that keeps an existing error is allowed")
    or diag($out);
like($out, qr/^\+\d+: abc\tabc\tTyz\t/m, "and the flag is added");

done_testing();
