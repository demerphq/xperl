#!./perl

# Create a thread in the statement that compiles a pattern. The temporaries
# of the compiler are still there at that point, but the new thread has none
# of them, so whatever its copy of the regexp holds must not be marked as one.
# A build with -DDEBUGGING gives a notice on STDERR at thread exit if it is.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_config('useithreads');
    skip_all_if_miniperl("no dynamic loading on miniperl, no threads");
}

use strict;
use warnings;
use Config;

my $debugging = $Config{ccflags} =~ /-DDEBUGGING\b/;

# The notice is still given for these
sub todo {
    my ($name, $nurex, $fold_ii) = @_;

    return unless $debugging;
    return "names of groups"
        if $name =~ /^(?:a named|two groups|a wide name|a wide character|BEGIN|exit)/;
    return unless $nurex;
    return if $name eq "a start class trie";
    return if $fold_ii && $name !~ /^a (?:fixed string|string at the end|verb)/;
    return "strings and labels";
}

# name, pattern, subject, and code that comes before the match
my @tests = (
    # The check strings of the optimizer
    [ 'a fixed string',          'safe signals',     'use safe signals' ],
    [ 'a string at the end',     'ab\z',             'xab' ],
    [ 'a floating string',       '[xy]+abc',         'xyxabc' ],
    [ 'two strings',             'abc[xy]+defg',     'abcxydefg' ],
    [ 'a wide string',           'a\x{100}b',        'a\x{100}b' ],
    [ 'a string under /i',       '(?i)a_1b',         'A_1B' ],

    # Items that need data beside the program
    [ 'a trie',                  '(?:foo|bar|baz)x', 'bazx' ],
    [ 'a start class trie',      '(?:foo|bar|baz)',  'baz' ],
    [ 'a class',                 '[a\x{100}-\x{200}]b', '\x{101}b' ],
    [ 'a negated class',         '[^a\x{100}-\x{200}]b', 'cb' ],
    [ 'a user-defined property', '\p{main::InAB}c',  'bc',
                                 q{sub InAB { sprintf "%X\t%X\n", ord "a", ord "b" }} ],
    [ 'a late property',         '\p{main::InLate}c', 'bc',
                                 q{eval q{sub InLate { sprintf "%X\t%X\n", ord "a", ord "b" }};} ],
    [ 'a code block',            'ab(?{ 1 })c',      'abc',
                                 'use re "eval";' ],
    [ 'a returned pattern',      'a(??{ "b" })c',    'abc',
                                 'use re "eval";' ],
    [ 'a verb with a name',      'a(*MARK:foo)b',    'ab' ],
    [ 'recursion',               '(a(?1)?b)c',       'aabbc' ],

    # Named groups
    [ 'a named group',           '(?<n>[ab])\k<n>',  'aa' ],
    [ 'two groups of one name',  '(?:(?<n>a)|(?<n>b))\k<n>', 'bb' ],
    [ 'a wide name',             '(?<\x{100}\x{101}>[ab])',   'a' ],
    [ 'a wide character after a name', '(?<n>[ab])\x{100}', 'a\x{100}' ],
);

my $check = <<'PROG';
use threads;
use strict;
use warnings;

sub check {
    my ($re, $text) = @_;

    # The second thread clones what is already a clone
    return threads->create(sub {
        my $inner = threads->create(sub { $text =~ $re ? "match" : "none" });
        ($text =~ $re ? "match" : "none") . " " . $inner->join;
    })->join;
}
PROG

for my $nurex (0, 1) {
    local $ENV{PERL_NUREX} = $nurex;

    for my $test (@tests) {
        my ($name, $pattern, $text, $code) = @$test;
        $code //= "";

        my $string = '"' . ($pattern =~ s/([\\"\$\@])/\\$1/gr) . '"';
        # these are escapes of the string, not of the pattern
        $string =~ s/\\\\x\{/\\x{/g;

        for my $fold_ii (0, 1) {
            local $ENV{PERL_FOLD_II} = $fold_ii;

            local $::TODO = todo($name, $nurex, $fold_ii);

            my $flags = $fold_ii ? "ii" : "";
            fresh_perl_is(<<"PROG", "match match", {},
$check
$code
my \$pattern = $string;
print check(qr/\$pattern/$flags, "$text");
PROG
                          "$name, PERL_NUREX=$nurex PERL_FOLD_II=$fold_ii");
        }
    }

    local $::TODO = todo("BEGIN", $nurex);

    # A literal pattern in a BEGIN block, without a qr// object
    fresh_perl_is(<<'PROG', "match", {},
use threads;
BEGIN {
    threads->create(sub {})->join;
    print "match" if "safe signals" =~ /(?<n>safe) signals/;
}
PROG
                  "a match in a BEGIN block, PERL_NUREX=$nurex");

    # A thread that leaves from inside a sub, with the match still current
    fresh_perl_is(<<'PROG', "done", {},
use threads;
my $pattern = '(?<n>safe) signals';
sub leave { "safe signals" =~ /$pattern/ and threads->exit }
my $ok = "safe signals" =~ /$pattern/
            && !defined threads->create(sub { leave(); 1 })->join;
print "done" if $ok;
PROG
                  "a thread that exits in a sub, PERL_NUREX=$nurex");

    local $::TODO = todo("re", $nurex);

    # What the re extension records for a debugger is part of the regexp too
    fresh_perl_is(<<'PROG', "match", {},
use threads;
use re Debug => 'RECORD';
my $pattern = '[xy]c';
print "xc" =~ /$pattern/
        && threads->create(sub { "match" })->join;
PROG
                  "a pattern with a debugger record, PERL_NUREX=$nurex");
}

done_testing();
