#!./perl

# After a subpattern call the captures are as they were before it, those of the
# called group too, and in the call an open group has the value from before it
# opened. The matcher saves and restores no more than it needs for that. These
# look at the captures after a return, on every way back into the call, after a
# call that fails, and in code blocks at each of them, with both compilers.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('requires the re extension');
}

use strict;
use warnings;
use re 'eval';
no warnings qw(regexp uninitialized);

our @log;

# A code block calls this to note its captures.
sub saw { push @log, join '|', map { $_ // '-' } @_; return }

sub spans {
    return join ' ', map { defined $-[$_] ? "$-[$_],$+[$_]" : '-' } 0 .. $#+;
}

my @cases = (
    # A group without groups in it. The call sets nothing, and the outer
    # match of the group is not disturbed by one inside it.
    ['a group that calls itself',
        '^(a(?1)?b)', 'aabb', '0,4 0,4'],
    ['the same, and then what it matched',
        '(a(?1)?b)\1', 'aabbaabb', '0,8 0,4'],
    ['a call between two groups',
        '^(a)(?1)(b)$', 'aab', '0,3 0,1 2,3'],
    ['a call before its group has matched',
        '^(?1)(?1)(a|b)$', 'aba', '0,3 2,3'],
    ['the value of the called group in the call',
        '^(a|b\1)(?1)$', 'aba', '0,3 0,1'],
    ['a condition on the called group in the call',
        '^((?(1)b|a))(?1)$', 'ab', '0,2 0,1'],
    ['a block after the group',
        '^(a(?1)?b)(?{ saw($1) })c?', 'aabbc', '0,5 0,4', 'aabb'],
    ['a block in the group',
        '^(a(?{ saw($1) })(?1)?b)$', 'aabb', '0,4 0,4', '- -'],
    ['a block in a call to a group that is set',
        '^(a|b(?{ saw($1, $+, $^N) }))(?1)(?1)(?{ saw($1, $+, $^N) })$', 'abb', '0,3 0,1',
        'a|a|a a|a|a a|a|a'],
    ['an atomic group around it',
        '(?>(a(?1)?b))(?1)\1', 'abaabbab', '0,8 0,2'],
    ['a call in an atomic group',
        '^(ab?)(?>(?1))(b)$', 'aabb', '0,4 0,1 3,4'],
    ['going back into a call',
        '^(a+)(?1)(a)$', 'aaaa', '0,4 0,2 3,4'],
    ['going back into a call that has a block',
        '^(a+?)(?1)(?{ saw($1, $^N) })(b)$', 'aaab', '0,4 0,1 3,4', 'a|a a|a'],
    ['a repeated group',
        '^(a|b)+(?1)(c)$', 'ababc', '0,5 2,3 4,5'],
    ['a repeated call',
        '^(a|bc)(?1)+(d)$', 'abcabcd', '0,7 0,1 6,7'],
    ['a named group',
        '^(?<x>a|b)(?&x)(?&x)\k<x>$', 'abba', '0,4 0,1'],
    ['a call that fails',
        '^(a(?:(?1)c|(?1)?b))$', 'aabb', '0,4 0,4'],
    ['a call in a lookahead',
        '^(a|b)(?=(?1)(.))b\2$', 'abb', '0,3 0,1 2,3'],
    ['a call in a lookahead, and what follows it',
        '^(a|b)(?=(?1)(.))bc$', 'abc', '0,3 0,1 2,3'],
    ['a call in a negative lookahead',
        '^(a|b)(?!(?1)c)(?1)(b)$', 'abb', '0,3 0,1 2,3'],
    ['a call in a lookbehind',
        '^(a|b)c(?<=(?1)c)(d)$', 'acd', '0,3 0,1 2,3'],
    ['a call to the whole pattern without groups',
        'a(?R)?b', 'xaabb', '1,5'],

    # Groups in the called group
    ['a group that is open around the call',
        '^((a)(?1)?(b))$', 'aabb', '0,4 0,4 0,1 3,4'],
    ['a call to a group in a group that is open',
        '^((a|b)(?2)c)(?2)$', 'abca', '0,4 0,3 0,1'],
    ['a repeat of a group that calls itself, or another',
        '^(?:(a(?1)?b)|(x))+$', 'aabbxab', '0,7 5,7 4,5'],
    ['what the call has captured, on the way back into it',
        '(?(DEFINE)((a)+(?{ saw($2, $^N) })))^(?1)ab$', 'aaab', '0,4 - -', 'a|a a|a'],
    ['the same with two groups',
        '(?(DEFINE)(((a)|b)+?(?{ saw($2, $3, $^N) })))^(?1)c', 'abc', '0,3 - - -',
        'a|a|a b|a|b'],
    ['a call with groups above all that have been open',
        '(?(DEFINE)((a|ab)(c|bcd)?))^(?1)(?1)$', 'abcdab', '0,6 - - -'],
    ['nothing of a call is seen after it',
        '(?(DEFINE)((?:(a)|b){2}))^(?1)(?:\2|c)', 'abc', '0,3 - -'],
    ['nor when an atomic group is given up',
        '(?(DEFINE)((a|aa)(?{ saw($2) })))(?>(?1))b', 'aab', '1,3 - -', 'a a'],
    ['a value from before the call',
        '^((a|b)(c)?)(?1)(?{ saw($1, $2, $3, $+, $^N) })\2$', 'acba', '0,4 0,2 0,1 1,2',
        'ac|a|c|c|ac'],
    ['the value in the call and after it',
        '^((?:(a)|(b))(?{ saw($2, $3) }))(?1)(?{ saw($2, $3) })$', 'ab', '0,2 0,1 0,1 -',
        'a|- a|b a|-'],
    ['a call to the whole pattern',
        '^(?:(a)|(b))(?:(?R)|c)?$|(?!)', 'ac', '0,2 0,1 -'],
    ['a call to the whole pattern, in brackets',
        '\((?:(a)|(b)|(?R))*\)', '(a(b)a)', '0,7 5,6 -'],
    ['a call in the group that it calls',
        '^((a)(?1)?(b)(?{ saw($2, $3, $+, $^N) }))$', 'aabb', '0,4 0,4 0,1 3,4',
        'a|b|b|b a|b|b|b'],

    ['going back into a call that then uses what it has captured',
        '^(?1)x(?(DEFINE)((a|b)(?:|c\2)))', 'acax', '0,4 - -'],
    ['the same with another value outside',
        '^((a|b)(?:|c\2))-(?1)x', 'a-bcbx', '0,6 0,1 0,1'],

    # A (??{ }) next to a call, and a call in one. The two patterns have
    # captures of their own.
    ['a call after a (??{ }) that fails',
        '^((a|b))(?:(??{ "x" })|(?1)c)', 'abc', '0,3 0,1 0,1'],
    ['a call after a (??{ }) that matches',
        '^((a|b))(??{ "b" })(?1)x', 'abbx', '0,4 0,1 0,1'],
    ['a call on the way back into a (??{ })',
        '^(??{ qr/((a|b))(?:|(?1)x(?{ saw($1, $2) }))/ })y', 'abxy', '0,4', 'a|a'],

    # (*ACCEPT)
    ['an ACCEPT in the call and in the group',
        '^((a)(*ACCEPT)c)(?1)b', 'aab', '0,1 0,1 0,1'],
    ['an ACCEPT after the call',
        'x((a)(?1)?(?{ saw($2) })(*ACCEPT)q)y', 'xaay', '0,3 1,3 1,2', 'a a'],
    ['an ACCEPT in a called group without groups',
        '^(?:(?1)b|x(a(*ACCEPT)c))$', 'ab', '0,2 -'],
    ['and in one that is set',
        '^(a|b(*ACCEPT)c)(?1)(d)$', 'abd', '0,3 0,1 2,3'],
    ['and in one that is open',
        '^(a(?1)b|c(*ACCEPT)d)$', 'acb', '0,3 0,3'],
    ['and in an atomic group in it',
        '^(a|(?>b(*ACCEPT)x)c)(?1)(d)$', 'abcd', '0,4 0,1 3,4'],

    ['an ACCEPT in a call while another group is open',
        '(?(DEFINE)(x(a(*ACCEPT)b)))(c(?2)d)\3', 'cadcad', '0,6 - - 0,3'],
    ['and then a reference to the called group, which is not set',
        '(?(DEFINE)(x(a(*ACCEPT)b)))(c(?2))\2?', 'caa', '0,2 - - 0,2'],
    ['and in a call to the group around it',
        '(?(DEFINE)(x(a(*ACCEPT)b)))(c(?1)d)\3\2?', 'cxadcxad', '0,8 - - 0,4'],
    ['and in a call to the whole pattern, from an open group',
        '(?:(a(*ACCEPT)b)|(c(?R)d)\2)', 'cadcad', '0,6 - 0,3'],
    ['and in one to the whole pattern whose first group is open',
        '((c)(?:a(*ACCEPT)b|(?R)d))\2', 'ccadc', '0,5 0,4 0,1'],

    # Groups that share a number
    ['a call in a group that shares its number',
        '(?|(a(?1)?b)|(c)(d))(?1)', 'cdaabb', '0,6 0,1 1,2'],
    ['the latest of the groups with one number',
        '(?(DEFINE)((?|(a)X|(b))(?:(?1)|)))^(?1)(a)Y', 'aXaY', '0,4 - - 2,3'],
    ['the number in and after a call that sets the other group',
        '^((?|(a)|(b))(?{ saw($2) }))(?1)(?{ saw($2) })\2$', 'aba', '0,3 0,1 0,1',
        'a b a'],

    # Clear and retain capture mode
    ['the latest capture after a clear that comes after a call',
        '^((a)(b))(c)(*clear_capture_mode:(?:(d)(?1)|e)+)(?{ saw($+, $^N) })$', 'abcdabe',
        '0,7 0,2 0,1 1,2 2,3 -', 'c|c'],
    ['a repeat in clear mode in the call',
        '(?(DEFINE)((*clear_capture_mode:(?:(a)|(b))+)(?(2)x|)(?(3)|x)))^(?1)(?1)$', 'abab',
        '0,4 - - -'],
    ['a call in a repeat in clear mode',
        '^(*clear_capture_mode:(?:(a)|(b)(?1))+)(?{ saw($1, $2, $+, $^N) })$', 'aba', '0,3 - 1,2',
        '-|b|b|b'],
    ['a call in a repeat in retain mode',
        '^(*retain_capture_mode:(?:(a)|(b)(?1))+)(?{ saw($1, $2, $+, $^N) })$', 'aba', '0,3 0,1 1,2',
        'a|b|b|b'],
    ['a group in a repeat in clear mode that calls itself',
        '^(*clear_capture_mode:(?:(a(?1)?b)|(x))+)$', 'aabbx', '0,5 - 4,5'],
    ['a group in a repeat in retain mode that calls itself',
        '^(*retain_capture_mode:(?:(a(?1)?b)|(x))+)$', 'aabbx', '0,5 0,4 4,5'],
    ['a call to a repeated group in clear mode',
        '^(*clear_capture_mode:(a|b)*)(?1)(c)$', 'abc', '0,3 0,1 2,3'],

    # A repeat in clear mode that finds nothing to clear lowers the last
    # group that is set, and then its call fails.
    ['a failed call after a clear',
        '^(c)(?:(*clear_capture_mode:((?3)x){2})|(?{ saw($1, $2, $+, $^N) })a)'
            . '(?(DEFINE)((*clear_capture_mode:(?:(a)|b){2})))',
        'caaxQQx', '0,2 0,1 - - -', 'c|-|c|c'],
    ['a failed call after a clear, and the other arm in the repeat',
        '^(*clear_capture_mode:((?:(?2)|(?(1)zz|yy)(?{ saw($1, $+, $^N) }))x){1,2})'
            . '(?(DEFINE)((*clear_capture_mode:(?:(a)|b){2})))', 'aaxyyx', '0,6 3,6 - -', '-|-|-'],

    # Patterns from a block
    ['a pattern from a block in the called group',
        '^(a(??{ "(b)?" })c)(?1)$', 'abcac', '0,5 0,3'],
    ['going back into a pattern from a block',
        '^(x)(??{ "(a)+(?{ saw(\$1) })" })a(?{ saw($1, $+, $^N) })b$', 'xaaab', '0,5 0,1',
        'a a x|x|x'],
    ['a pattern from a block that has more groups',
        '^(??{ "(a)(b)(c)?" })(d)(?{ saw($1, $2, $+, $^N) })$', 'abd', '0,3 2,3', 'd|-|d|d'],
    ['a pattern from a block that calls its own group',
        '^(a)(??{ "(b(?1)?c)\\\\1" })(?1)$', 'abcbca', '0,6 0,1'],
    ['a pattern from a block that fails',
        '^(a)(?:(??{ "((b)c)" })x|(?1)?bc(d))$', 'abcd', '0,4 0,1 3,4'],

    # A named reference in the called group saves captures for itself, from the
    # group on that it is in. The call has opened none, so none may be there.
    ['a named reference to a group before the called one',
        '(?{1})(?{1})(?{1})(?<x>a)(?&y)(?(DEFINE)()(?<y>\k<x>))', 'aa', '0,2 0,1 - -'],
    ['the same, and then back into the call',
        '^(?{1})(?{1})(?{1})(?<x>a)(?&y)(b)$(?(DEFINE)()(?<y>\k<x>b?))', 'aab', '0,3 0,1 2,3 - -'],
    ['the same with a group set after the reference',
        '^(?{1})(?{1})(?{1})(?<x>a)(?&y)(b|(a))+$(?(DEFINE)()(?<y>\k<x>+))', 'aaab', '0,4 0,1 3,4 - - -'],
    ['a named reference in a repeated group',
        '^()()()(?<n>xa|=?\k<n>a){2}\z', 'xa=xaaa', 'no match'],

    # \K
    ['a \K in the called group',
        '^(a\Kb)(?1)c$', 'ababc', '3,5 0,2'],
    ['a \K in a call that is given up',
        '^(a|b)(?:(?2)d|bc)(?(DEFINE)(\Kb\Kc))$', 'abc', '0,3 0,1 -'],
);

# A reference by name has to give what the one by number gives, whatever other
# names and blocks are in front of it. The compiled reference holds a place in
# the program's data, which these move, and not the number of a group.
my @references = (
    # pattern with ~ for a reference to <x>, subject, spans without the groups
    # in front
    ['(?<x>a)(?&y)(?(DEFINE)()(?<y>~))', 'aa', '0,1 - -'],
    ['^(?<x>a)(?&y)(b)$(?(DEFINE)()(?<y>~b?))', 'aab', '0,1 2,3 - -'],
    ['^(?<x>a|b)(?&y)(?&y)c$(?(DEFINE)(?<y>(?:~|b)+))', 'abaac', '0,1 -'],
    ['^(?<x>ab?)(?&y)(?<z>b)$(?(DEFINE)(?<y>(~)))', 'aab', '0,1 2,3 - -'],
    ['^(?<x>xa|=?~a){2}\z', 'xa=xaaa', undef],
    ['^(?:(?<x>xa|=?~a)()){2}\z', 'xa=xaaa', undef],
    ['^(?<x>a|~b)+$', 'aab', '1,3'],
    ['^(?<x>a|(?<w>~)b)+$', 'aab', '1,3 1,2'],
    ['^(?:(?<x>a)|b(?&y))+$(?(DEFINE)(?<y>~))', 'aba', '0,1 -'],
);
my @in_front = (
    [groups => sub { '()' x $_[0], 1 }],
    [names  => sub { join('', map "(?<n$_>)", 1 .. $_[0]), 1 }],
    [blocks => sub { '(?{1})' x $_[0], 0 }],
);

sub check_references {
    my ($compiler, $compile) = @_;
    for my $case (@references) {
        my ($pattern, $subject, $spans) = @$case;
        for my $kind (@in_front) {
            for my $count (0 .. 4) {
                my ($front, $groups) = $kind->[1]->($count);
                my $number = $groups * $count + 1;
                my $want = !defined $spans ? 'no match'
                         : join ' ', '0,' . length $subject,
                                     ('0,0') x ($number - 1), $spans;
                for my $reference ('\k<x>', "\\g{$number}") {
                    my $whole = $pattern =~ s/~/$reference/gr;
                    $whole =~ s/^(\^?)/$1$front/;
                    my $rx = eval { $compile->($whole) };
                    my $got = !$rx ? $@
                            : eval { $subject =~ $rx ? spans() : 'no match' } // $@;
                    is($got, $want, "$compiler: $count $kind->[0] in front, /$whole/");
                }
            }
        }
    }
}

sub check {
    my ($compiler, $compile) = @_;
    for my $case (@cases) {
        my ($name, $pattern, $subject, $spans, $log) = @$case;
        for my $wide (0, 1) {
            my $text = $subject;
            $wide ? utf8::upgrade($text) : utf8::downgrade($text);
            my $rx = eval { $compile->($pattern) };
            my $title = "$compiler: $name" . ($wide ? ', UTF-8' : '');
            @log = ();
            my $got = !$rx ? $@ : eval { $text =~ $rx ? spans() : 'no match' } // $@;
            is($got, $spans, $title) or diag("/$pattern/");
            is("@log", $log, "$title, in the blocks") if defined $log;
        }
    }
}

check('old compiler', sub { no re 'nurex';  qr/$_[0]/ });
check_references('old compiler', sub { no re 'nurex'; qr/$_[0]/ });
check('nurex',        sub { use re 'nurex'; qr/$_[0]/ });
check_references('nurex', sub { use re 'nurex'; qr/$_[0]/ });

done_testing();
