#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;

{
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{
        my $seen = q{};
        my $rx = qr/^(?|(a)|(b))(?{ $seen .= $1 })(??{ $1 })$/;
        print $seen if re::_is_nurex($rx) && q{bb} =~ $rx;
    }, stderr => 1), 'b', 'code and a dynamic subpattern read a reset capture');

    is(runperl(prog => q{
        my $rx = qr/^(?:(?<a>a)|(?<b>b))(?(?{defined $+{a}})b|a)$/;
        print 0 + ($_ =~ $rx) for qw(aa ab ba bb);
    }, stderr => 1), '0110', 'a code condition can inspect a named capture');

    is(runperl(prog => q{
        my $seen = q{};
        my $part = qr/([ab])(?{ $seen .= $^N })/;
        my $rx = qr/^$part$part$/;
        print $seen if re::_is_nurex($rx) && q{ab} =~ $rx;
    }, stderr => 1), 'ab', 'interpolated blocks keep their lexical pad');

    is(runperl(prog => q{
        use re qw(eval);
        my $p = q{(a)(?{ $seen .= $1 })(??{ $1 })};
        my $rx = qr/$p/;
        print $seen if re::_is_nurex($rx) && q{aa} =~ $rx;
    }, stderr => 1), 'a', 're eval authorizes blocks in a runtime string');

    for my $pattern ('(??{0})', 'foo|(?{0})bar') {
        my $out = runperl(prog => 'my $p = q{'.$pattern.'}; qr/$p/;', stderr => 1);
        like($out, qr/Eval-group not allowed at runtime/,
             "reject runtime code in $pattern without re eval");
    }
    my $out = runperl(
        prog => q{
            for my $pat (q{foo|(?{0})bar}, q{foo|bar}) {
                my $re = eval { qr/$pat/ };
                print $@ ? q{error} : re::_is_nurex($re) ? q{tree} : q{core};
            }
        },
        stderr => 1,
    );
    is($out, 'errortree', 'recover after rejecting unauthorized runtime code');

    is(runperl(prog => q{
        my $rx = qr/^(??{ chr 0x100 }).$/;
        print q{ok} if re::_is_nurex($rx) && (chr(0x100) x 2) =~ $rx;
    }, stderr => 1), 'ok', 'compile a wide string returned by a code block');
}

{
    local $ENV{PERL_NUREX} = 1;
    local $::TODO = 'skip tokenizer code blocks inside inline x comments';

    fresh_perl_is(<<'PROG', 'N', { stderr => 1 }, 'a comment before a code block');
my $seen = q{};
my $matched = q{ab} =~ /(?x)a# (?{die q{comment block ran}})
b(?{ $seen .= q{N} })/;
print $matched ? $seen : q{miss};
PROG

    fresh_perl_is(<<'PROG', 'D', { stderr => 1 }, 'a comment before a dynamic block');
my $seen = q{};
my $matched = q{ab} =~ /(?x)a# (?{die q{comment block ran}})
(??{ $seen .= q{D}; q{b} })/;
print $matched ? $seen : q{miss};
PROG

    fresh_perl_is(<<'PROG', 'ok', { stderr => 1 }, 'a comment before an optimistic block');
my $matched = q{ab} =~ /(?x)a# (?{die q{comment block ran}})
b(*{ 1 })/;
print $matched ? q{ok} : q{miss};
PROG

    fresh_perl_is(<<'PROG', 'ok', { stderr => 1 }, 'a comment before an optimistic dynamic block');
my $matched = q{ab} =~ /(?x)a# (?{die q{comment block ran}})
(**{ q{b} })/;
print $matched ? q{ok} : q{miss};
PROG

    fresh_perl_is(<<'PROG', 'ok', { stderr => 1 }, 'a comment before a code condition');
my $matched = q{ab} =~ /(?x)a# (?{die q{comment block ran}})
(?(?{ 1 })b|c)/;
print $matched ? q{ok} : q{miss};
PROG

    fresh_perl_is(<<'PROG', 'AB', { stderr => 1 }, 'comments in a scoped x group');
my $seen = q{};
my $matched = q{ab} =~ /a(?{ $seen .= q{A} })(?x:# (?{die q{comment block ran}})
b(?{ $seen .= q{B} }))/;
print $matched ? $seen : q{miss};
PROG

    fresh_perl_is(<<'PROG', 'AB', { stderr => 1 }, 'several comments and code blocks');
my $seen = q{};
my $matched = q{ab} =~ /(?x)# (?{die q{first comment block ran}})
a(?{ $seen .= q{A} })# (?{die q{second comment block ran}})
b(?{ $seen .= q{B} })/;
print $matched ? $seen : q{miss};
PROG

    fresh_perl_is(<<'PROG', 'PE', { stderr => 1 }, 'a comment before an interpolated qr block');
my $seen = q{};
my $part = qr/b(?{ $seen .= q{P} })/;
my $matched = q{ab} =~ /(?x)a# (?{die q{comment block ran}})
$part(?{ $seen .= q{E} })/;
print $matched ? $seen : q{miss};
PROG
}

{
    local $ENV{PERL_NUREX} = 1;
    fresh_perl_is(<<'PROG', 'rejected', { stderr => 1 },
my $bad = q{(?{ 1 })};
my $ok = eval { q{ab} =~ /(?x)a# (?{1})
$bad/; 1 };
print !$ok && $@ =~ /Eval-group not allowed at runtime/ ? q{rejected} : q{accepted};
PROG
                  'a comment does not authorize a runtime block');

    fresh_perl_is(<<'PROG', 'rejected', { stderr => 1 },
my $bad = q{(?{ 1 })};
my $ok = eval { q{ab} =~ /(?x)a# (?{1})
$bad(?{ 1 })b/; 1 };
print !$ok && $@ =~ /Eval-group not allowed at runtime/ ? q{rejected} : q{accepted};
PROG
                  'a later literal block does not authorize a runtime block');
}

# A (*fold_classes:...) around a block holds for a string that the block
# returns, as a modifier does. A qr// object keeps the rules it was
# compiled with.
for my $fold_ii (0, 1) {
    local $ENV{PERL_NUREX} = 1;
    local $ENV{PERL_FOLD_II} = $fold_ii;

    fresh_perl_is(<<'PROG', "ok\n", {},
use re 'eval';
our ($text, $inner, $runs);
my $sharp_s = "\xDF";
$inner = '\w+s';
my @failed;

for my $case (
    # pattern, what the block returns, string, whether it matches
    [ '^(*fc:(??{ $text }))$',          '\w+s',  $sharp_s, 1 ],
    [ '^(*fc:(**{ $text }))$',          '\w+s',  $sharp_s, 1 ],
    [ '^(*fc:a|(?:(??{ $text })))$',    '\w+s',  $sharp_s, 1 ],
    [ '^(*fc:(??{ $text }))$',          '\w\w',  $sharp_s, 1 ],
    [ '^(?&g)$(?(DEFINE)(*fc:(?<g>(??{ $text }))))',
                                        '\w+s',  $sharp_s, 1 ],

    # with blocks in the string
    [ '^(*fc:(??{ $text }))$',          '(??{ $inner })',      $sharp_s, 1 ],
    [ '^(*fc:(??{ $text }))$',          '\w+s(?{ $runs++ })',  $sharp_s, 1 ],

    # the group does not ask for /i, but the string can
    [ '^(*fc:(?-i:(??{ $text })))$',    '\w+s',       $sharp_s, 0 ],
    [ '^(*fc:(?-i:(??{ $text })))$',    '(?ii)\w+s',  $sharp_s, 1 ],

    # outside the group
    [ '^(??{ $text })$',                '\w+s',  $sharp_s, 0 ],
    [ '^(*fc:)(??{ $text })$',          '\w+s',  $sharp_s, 0 ],
    [ '^(*fc:(?^iiu:(??{ $text })))$',  '\w+s',  $sharp_s, 0 ],
    [ '^(*fc:(??{ $text }))$',          '(?^iiu:\w+s)',  $sharp_s, 0 ],

    # the same string inside the group and outside
    [ '^(*fc:(??{ $text })),(??{ $text })$',  '\w+s',  "$sharp_s,as",       1 ],
    [ '^(*fc:(??{ $text })),(??{ $text })$',  '\w+s',  "$sharp_s,$sharp_s", 0 ],
    [ '^(??{ $text }),(*fc:(??{ $text }))$',  '\w+s',  "as,$sharp_s",       1 ],
    [ '^(??{ $text }),(*fc:(??{ $text }))$',  '\w+s',  "$sharp_s,$sharp_s", 0 ],

    # an object
    [ '^(*fc:(??{ $text }))$',          qr/\w+s/iiu,        $sharp_s, 0 ],
    [ '^(??{ $text })$',                qr/(*fc:\w+s)/iiu,  $sharp_s, 1 ],
) {
    (my $pattern, $text, my $string, my $want) = @$case;
    my $got = eval { $string =~ /$pattern/iiu ? 1 : 0 } // $@;
    push @failed, sprintf "%s with %s on %vX: %s\n", $pattern, $text, $string, $got
        if $got ne $want;
}

# What the group refuses, it refuses in the string too.
for my $case (
    [ '(?l:a)',        qr/^Locale rules are not allowed in/ ],
    [ '\p{IsNotYet}',  qr/^A property resolved at match time is not allowed in/ ],
) {
    ($text, my $error) = @$case;
    my $lived = eval { 'a' =~ /(*fc:(??{ $text }))/iiu; 1 };
    push @failed, "$text: " . ($lived ? "accepted\n" : $@)
        if $lived || $@ !~ $error;
}
print @failed ? @failed : "ok\n";
PROG
                  "a string returned in (*fold_classes:...), PERL_FOLD_II=$fold_ii");
}

done_testing();
