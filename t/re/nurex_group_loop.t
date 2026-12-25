#!./perl

# A loop over a group that never gives an iteration back is run by the
# engine without a state for each iteration. These check which loops
# the compiler marks for that, and that they match as the ordinary
# loop does where the two could differ.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('requires the re extension');
}

use strict;
use warnings;
use re 'nurex';

# The variable is read at startup, so it selects the compiler only in
# the interpreters started here.
local $ENV{PERL_NUREX} = 1;

ok(re::_is_nurex(qr/x/), 'patterns in this file are compiled by Nu-regex');

# The loop instruction of a pattern as the dump shows it.
sub loop_of {
    my ($pattern) = @_;
    my $dump = fresh_perl(qq{use re Debug => 'DUMP'; qr'$pattern';},
                          { stderr => 1 });
    my ($loop) = $dump =~ /(CURLY[MX]\S*)/;
    return $loop // 'none';
}

for my $case (
    # Each arm starts with a character no other arm or the exit can.
    [ q{"(?:[^"\\\\]|\\\\.)*"},                 qr/<keeps>/ ],
    [ q{(?:[ab]|cd)+e},                         qr/<keeps>/ ],
    [ q{(?:\w|-(?=\w))+;},                      qr/<keeps>/ ],
    [ q{(?:[ab]|cd){2,5}e},                     qr/<keeps>/ ],

    # A possessive loop, and one that ends a lookahead or atomic group.
    [ q{(?:[ab]|a\d)*+},                        qr/<keeps>/ ],
    [ q{(?:[ab]|a\d)++},                        qr/<keeps>/ ],
    [ q{(?:[ab]|cd){2}+},                       qr/<keeps>/ ],
    [ q{(?:[ab]|cd){2,}+},                      qr/<keeps>/ ],
    [ q{(?=(?:[ab]|a\d)+)\w},                   qr/<keeps>/ ],
    [ q{(?>(?:[ab]|a\d)+)\w},                   qr/<keeps>/ ],

    # At the end of the pattern something follows only when
    # (??{ }) runs it.
    [ q{\G((?:[^A-Z\s>]|[A-Z](?!<)|\s(?!\s*>{2,}))+)}, qr/<keeps-at-end>/ ],
    [ q{^(?:[ab]|a\d)+},                        qr/<keeps-at-end>/ ],
    [ q{x(?:(?:[ab]|a\d)*)},                    qr/<keeps-at-end>/ ],

    # Not these.
    [ q{(?:[ab]|a\d)+e},                        qr/\}$/ ],   # a starts two arms
    [ q{(?:[ab]|a\d){2,}},                      qr/\}$/ ],   # needs two iterations
    [ q{(?:[ab]|a\d){2}+},                      qr/\}$/ ],   # and so does this
    [ q{(?:[ab]|a\d){2,}+},                     qr/\}$/ ],
    [ q{(?>(?:[ab]|a\d){2,})},                  qr/\}$/ ],
    [ q{(?:[ab]|a\d)+$},                        qr/\}$/ ],   # the anchor can fail
    [ q{(?:[ab]|a\d)+?},                        qr/\}$/ ],   # lazy
    [ q{(?:[ab]|(a)\d)+},                       qr/\}$/ ],   # a capture inside
    [ q{(?:[ab]|a\d*)+},                        qr/\}$/ ],   # an arm with two ways
    [ q{(?:[ab]|a\d)+(?1)|(x)},                 qr/\}$/ ],   # something calls a group
) {
    my ($pattern, $expect) = @$case;
    like loop_of($pattern), $expect, "the loop in $pattern";
}

# The caller's pattern follows a pattern run through (??{ }), which
# then has to give iterations back.
{
    my $inner = qr/(?:[ab]|a\d)+/;
    ok "aab"   =~ /^(??{ $inner })ab\z/,  'a loop gives back under (??{ })';
    ok "a1a1b" =~ /^(??{ $inner })1b\z/,  'and takes the other arm there';
    is "aab" =~ $inner ? $& : undef, "aab", 'and keeps it all on its own';

    my $text = qr/\G((?:[^A-Z\s>]|[A-Z](?!<)|\s(?!\s*>{2,}))+)/;
    my @got;
    for my $subject ("plain text here", "see C<code> now", "a >> b", "E<gt>",
                     "caf\x{e9} \x{100} B<x", " >>>", "") {
        for my $copy ($subject, $subject) {
            utf8::upgrade($copy) if @got % 2;
            pos($copy) = 0;
            push @got, $copy =~ /$text/g ? length $1 : '-';
        }
    }
    is "@got", "15 15 4 4 1 1 - - 7 7 - - - -",
       'the tokenizer loop stops where the ordinary loop does';
}

# An iteration that fails the minimum on the first path can meet it on
# another, so such a loop is not marked at the end of the pattern.
is "ab" =~ /(?:ab|[a-c]){2,}/ ? $& : undef, "ab",
   'a loop that needs two iterations still finds them';

# X{n}+ is (?>X{n}). It commits when the whole repeat has matched, so
# until then an iteration can still be given another arm.
for my $case (
    # Subject, what precedes the repeat, body, count, what follows, match.
    [ 'iit',  '',   '(?:[f-l][a-z]|[f-l])', '{2}',   '',  'iit'  ],
    [ 'iit',  '',   '(?:[f-l][a-z]|[f-l])', '{2,}',  '',  'iit'  ],
    [ 'iit',  '',   '(?:[f-l][a-z]|[f-l])', '{2,3}', '',  'iit'  ],
    [ 'iit',  '',   '(?:[f-l][a-z]|[f-l])', '{1,2}', '',  'ii'   ],
    [ 'iit',  '',   '(?:[f-l][a-z]|[f-l])', '+',     '',  'ii'   ],
    [ 'iit',  '',   '(?:[f-l][a-z]|[f-l])', '*',     '',  'ii'   ],
    [ 'iit',  '',   '(?:[f-l][a-z]|[f-l])', '?',     '',  'ii'   ],
    [ 'abc',  '',   '(?:ab|[a-c])',         '{3}',   '',  'abc'  ],
    [ 'aabc', '',   '(?:a++|[ab])',         '{2}',   'c', 'aabc' ],

    # The repeat can be the body of another one.
    [ 'abc',  '',   '(?:(?:ab|[a-c]){3}+|x)', '+',   '',  'abc'  ],

    # Nothing is given back to what follows.
    [ 'abab', '\A', '(?:ab|[ab])',          '{2}',   'b', undef  ],
    [ 'abb',  '\A', '(?:ab|[ab])',          '{1,2}', 'b', undef  ],
    [ 'abab', '\A', '(?:ab|[ab])',          '{2,}',  'b', undef  ],
) {
    use re 'nurex';
    my ($subject, $before, $body, $count, $after, $expect) = @$case;
    for my $repeat ("$body$count+", "(?>$body$count)") {
        my $pattern = "$before$repeat$after";
        is $subject =~ /$pattern/ ? $& : undef, $expect,
           "/$pattern/ on $subject";
    }
}

# A one-character capture keeps its last iteration in a possessive loop.
{
    is "abc" =~ /\A([ab])++c\z/ ? $1 : undef, 'b',
        'a possessive repeat captures the last character';
    my $wide = "\x{100}";
    is "a${wide}c" =~ /\A([ab$wide]){1,2}+c\z/ ? $1 : undef, $wide,
        'a bounded possessive repeat captures the whole final UTF-8 character';
    ok "ab" !~ /\A([ab])++b\z/, 'the repeat keeps the last character';
    ok "ab" =~ /\A(?:([ab])++c|[ab]+)(?(1)(?!))\z/,
        'a failed branch restores the capture';
    my $recursive = q{\A(a)++x(?1)\z};
    my $dump = fresh_perl("use re Debug => 'DUMP'; qr'$recursive';",
                          { stderr => 1 });
    like $dump, qr/CURLYN\[1\].*<possessive>/,
        'the recursive call targets a possessive CURLYN';
    ok "aaxa" =~ /$recursive/, 'a call to the capture tests one character';
}

# A match of no length is refused after another one, and the loop has
# nothing shorter to offer.
{
    my @at;
    my $subject = "ab1ab";
    push @at, pos($subject) while $subject =~ /(?:[ab]|a\d)*/g;
    is "@at", "2 2 5 5", 'a loop at the end of the pattern under /g';
}

SKIP: {
    use re 'nurex';
    skip 'requires XS::APItest', 1 unless eval { require XS::APItest; 1 };
    my $rx = qr/\A(?:[ab]|a\d)+/;
    my $subject = 'a1';
    ok XS::APItest::callregexec($rx, 0, length($subject), 2, $subject, 0),
       'a minimum match end can need a later arm of a terminal loop';
}

# Text in an arm is compared as bytes, which needs the pattern and the
# string in the same encoding.
{
    my $rx = qr/^(?:\x{e9}t\x{e9}|[a-z])+;/;
    for my $subject ("\x{e9}t\x{e9}a;", "a\x{e9}t\x{e9};") {
        my $wide = $subject;
        utf8::upgrade($wide);
        ok $subject =~ $rx, 'text above ASCII in a loop, on a string of bytes';
        ok $wide =~ $rx,    'and on the same string in UTF-8';
    }
}

done_testing();
