#!./perl

# A general loop can remember the positions where it failed. It may not do so
# if something that can tell two visits apart, such as a backreference, can run
# after a visit. This tests which loops nurex lets do it, by the slots that the
# WHILEM nodes have, and that the answers are the same without the cache.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;
no warnings 'regexp';
use re qw(nurex eval);

# Compile the patterns in one program. For each return the WHILEM nodes in
# program order, an inner loop first: 1 if it has a slot, otherwise 0.
sub slots {
    my @patterns = @_;
    my $dump = fresh_perl(join("\n",
        'use re qw(nurex eval); no warnings; use re Debug => q{DUMP};',
        (map { "BEGIN { print STDERR qq{\\nPATTERN $_\\n} } qr/$patterns[$_]/;" } 0 .. $#patterns)),
        { stderr => 1 });
    my (undef, @dumps) = split /^PATTERN \d+\n/m, $dump;
    return map {
        join '', map { /\[/ ? 1 : 0 } /\b(WHILEM(?:\[\d+\/\d+\])?)/g
    } @dumps;
}

# Where a construct can stand beside (?:a|aa)*
my @places = (
    [ 'before the loop'                   => sub { "\\A(?:(?<n>x)|)$_[0](?:a|aa)*[^a]" } ],
    [ 'in another alternative'            => sub { "\\A(?:(?<n>x)|)(?:$_[0]z|(?:a|aa)*[^a])" } ],
    [ 'in the loop'                       => sub { "\\A(?:(?<n>x)|)(?:a|aa$_[0])*[^a]" } ],
    [ 'behind the loop'                   => sub { "\\A(?:(?<n>x)|)(?:a|aa)*$_[0]" } ],
    [ 'behind the group of the loop'      => sub { "\\A(?:(?<n>x)|)(?:(?:a|aa)*b|)$_[0]" } ],
    [ 'before the loop in an outer loop'  => sub { "\\A(?:(?<n>x)|)(?:$_[0](?:a|aa)*b)*c" } ],
    [ 'beside the loop in an outer loop'  => sub { "\\A(?:(?<n>x)|)(?:$_[0]c|(?:a|aa)*b)*c" } ],
    [ 'behind a lookahead with the loop'  => sub { "\\A(?:(?<n>x)|)(?=(?:a|aa)*b)$_[0]" } ],
    [ 'behind the loop in a lookahead'    => sub { "\\A(?:(?<n>x)|)(?!(?:a|aa)*$_[0])a" } ],
    [ 'behind an atomic group'            => sub { "\\A(?:(?<n>x)|)(?>(?:a|aa)*b)$_[0]" } ],
    [ 'behind the loop in an atomic group' => sub { "\\A(?:(?<n>x)|)(?>(?:a|aa)*$_[0])b" } ],
    [ 'behind a possessive repeat'        => sub { "\\A(?:(?<n>x)|)(?:(?:a|aa)*b)*+$_[0]" } ],
    [ 'in front in a possessive repeat'   => sub { "\\A(?:(?<n>x)|)(?:$_[0](?:a|aa)*b)*+c" } ],
);
my @barred = qw(1 1 0 0 0 00 00 1 0 1 0 10 00);
my @free   = qw(1 1 1 1 1 11 11 1 1 1 1 10 10);

my @constructs = (
    [ \@barred, '\1',                        'a backreference by number' ],
    [ \@barred, '\k<n>',                     'a backreference by name' ],
    [ \@barred, '(?1)',                      'a call by number' ],
    [ \@barred, '(?&n)',                     'a call by name' ],
    [ \@barred, '(?(1)x|y)',                 'a condition on a group' ],
    [ \@barred, '(?(<n>)x|y)',               'a condition on a name' ],
    [ \@barred, '(?(R)x|y)',                 'a condition on a recursion' ],
    [ \@barred, '(?(R1)x|y)',                'a condition on a call of a group' ],
    [ \@barred, '(?{ 1 })',                  'a code block' ],
    [ \@barred, '(*{ 1 })',                  'an optimistic code block' ],
    [ \@barred, '(??{ q{x} })',              'a returned pattern' ],
    [ \@barred, '(**{ q{x} })',              'an optimistic returned pattern' ],
    [ \@barred, '(?(?{ 1 })x|y)',            'a condition with a code block' ],
    [ \@barred, '(?(?=x\1)x|y)',             'a condition with a backreference in its lookahead' ],
    [ \@barred, '(?(?=x)x\1|y)',             'a condition with a backreference in a branch' ],
    [ \@barred, '(?:x(*ACCEPT)|y)',          '(*ACCEPT)' ],
    [ \@barred, '(?:x(*MARK:m)|y)',          '(*MARK:m)' ],
    [ \@barred, '(?:x(*PRUNE)|y)',           '(*PRUNE)' ],
    [ \@barred, '(?:x(*SKIP)|y)',            '(*SKIP)' ],
    [ \@barred, '(?:x(*THEN)|y)',            '(*THEN)' ],
    [ \@barred, '(?:x(*COMMIT)|y)',          '(*COMMIT)' ],
    [ \@barred, '(?:x(*FAIL:m)|y)',          '(*FAIL:m)' ],
    [ \@free,   '(?:x(*FAIL)|y)',            '(*FAIL) without an argument' ],
    [ \@free,   '(?(?=x)x|y)',               'a condition with a lookahead' ],
    [ \@free,   '(?(?<!x)x|y)',              'a condition with a lookbehind' ],
    [ \@free,   '(*sr:x)',                   'a script run' ],
    [ \@free,   '(?(DEFINE)(?<d>x))',        'a DEFINE' ],
    [ \@free,   '(?(DEFINE)(?<d>x\1(?:(?&d)|)(?{ 1 })(*PRUNE)))',
                                             'a DEFINE with such constructs in its rule' ],
);

{
    my @got = slots(map { my $text = $_->[1]; map { $_->[1]->($text) } @places } @constructs);
    is(scalar @got, @places * @constructs, 'there is a dump for each pattern');
    for (@constructs) {
        my ($expect, $text, $name) = @$_;
        my @have = splice @got, 0, scalar @places;
        local $::TODO = 'any such construct takes the cache away'
            if $text ne '(?:x(*FAIL)|y)';
        my @wrong = grep { $have[$_] ne $expect->[$_] } 0 .. $#places;
        ok(!@wrong, "the loops that have a cache beside $name")
            or diag(map { "$places[$_][0]: $have[$_], expected $expect->[$_]\n" } @wrong);
    }
}

{
    my @cases = (
        # The matcher doesn't use the cache in a call, so what follows the
        # call doesn't matter to the loop.
        [ '\A(?:(?1)|)x((?:a|aa)*b)',             1, 'in a group that is called before it' ],
        [ '\A(?:x(?1)\1|((?:a|aa)*b))',           1, 'in a group that another alternative calls' ],
        [ '\A(?:x(?R)y|(?:a|aa)*b)',              1, 'beside a recursion' ],
        [ '\A(?:x(?1)y|((?:x(*ACCEPT)|(?:a|aa)*b)c))z',
                                                  1, 'beside (*ACCEPT) in a group that is called' ],
        [ '\A((?:a|aa)*b)(?1)',                   0, 'in a group that is called behind it' ],
        [ '\A(?:a|aa)*b(?:x(?R)|)',               0, 'before a recursion' ],

        # Here it only runs in calls.
        [ '\A(?(DEFINE)(?<d>(?:a|aa)*b))x(?&d)',  0, 'in a rule of a DEFINE' ],
        [ '\A((?:a|aa)*b){0}x(?1)',               '00', 'in a group that is repeated {0}' ],

        [ '\A(*MARK:m)(?:a|aa)*b',                1, 'behind (*MARK:m)' ],
        [ '\A(*MARK:m)(?:a|aa)*(?:x(*SKIP:m)|b)', 0, 'between (*MARK:m) and (*SKIP:m)' ],
        [ '\A(?=x?(*MARK:m))(?:a|aa)*b',          1, 'behind a lookahead with a verb' ],
        [ '\A(?>x?(*PRUNE))(?:a|aa)*b',           1, 'behind an atomic group with a verb' ],
        [ '\A(?:x(*THEN)(?:a|aa)*b|c)',           1, 'behind (*THEN) in its alternative' ],
        [ '\A(?:(?:a|aa)*b(*THEN)x|c)',           0, 'before (*THEN) in its alternative' ],
    );
    my @got = slots(map { $_->[0] } @cases);
    for (@cases) {
        my ($pattern, $expect, $name) = @$_;
        local $::TODO = $expect eq 1 ? 'any such construct takes the cache away' : undef;
        is(shift @got, $expect, "a loop $name");
    }
}

{
    # Each of these is wrong if every loop has a cache and nothing else stops
    # the matcher from using it, or if a call and a visit in passing share one.
    # The cache is used at once with a delay of 1, and not at all with -1.
    our ($REGMARK, $REGERROR);
    my $unset = 'die qq{unset\n} unless defined $1';
    my @cases = (
        [ '^.*((?|(a)|(b))+a)*\1',            'aaaabc', '0,4 0,2 0,1' ],
        [ '^.*(?<n>(?|(a)|(b))+a)*\k<n>',     'aaaabc', '0,4 0,2 0,1' ],
        [ '\A.*(?:a|(a))*(?&t)(?(DEFINE)(?<t>b\1))',
                                              'aaba',   '0,4 1,2 u' ],

        [ '\A(?:(a)|aa|a)*(?(1)b|c)',         'aac',    '0,3 u' ],
        [ '\A(?:(?<n>a)|aa|a)*(?(<n>)b|c)',   'aac',    '0,3 u' ],
        [ '\A(?:(a)|aa|a)*(?2)(?:x((?(1)b|c)))?',
                                              'aac',    '0,3 u u' ],
        [ '\A(?=(?:(a)|aa|a)*(?(1)b|c))a',    'aac',    '0,1 u' ],
        [ '\A(?>(?:(a)|aa|a)*(?(1)b|c))\z',   'aac',    '0,3 u' ],

        # The condition stands before the inner loop, but the outer loop
        # comes back to it.
        [ '\A(?:(?(1)b|a)(?:a|(a))*c)*\z',    'aacbaac', '0,7 1,2' ],

        [ "\\A(?:(a)|a)*(?{ $unset })[^a]",   'a',      'unset' ],
        [ "\\A(?:(a)|a)*(*{ $unset })[^a]",   'a',      'unset' ],
        [ "(*clear_capture_mode:(?:(a)?b?)*a(?{ $unset }).)",
                                              'babaaba', 'unset' ],
        [ "(*clear_capture_mode:(?:(a)?b?)*a(*{ $unset }).)",
                                              'babaaba', 'unset' ],
        [ '^.*?(?:(a)|aa|a)*(?(?{ defined $1 })b|a)$',
                                              'aaaa',   '0,4 u' ],
        [ '^a*(?:(a|b)|a)*?(??{ defined $1 ? q{a} : q{b} })\z',
                                              'aaaa',   '0,4 2,3' ],
        [ '(?:(a)|a)*b(**{ defined $1 ? q{b} : q{a} })',
                                              'aabaa',  '0,4 u' ],

        [ '(*:Y)(?:a?)*(*:X)b',               'aa',     'no match, X' ],
        [ '(?:(?:|(*MARK:X))(?:a?)*(*SKIP:X)b|a+)',
                                              'aa',     'no match, X' ],

        # What follows the group differs between the call and its place.
        [ '\A(?:(?1)b|((?:a|aa)*)c)',         'aaac',   '0,4 0,3' ],
        [ '\A(?:((?:a|aa)*)b|(?1)c)',         'aaac',   '0,4 u' ],
        [ '\A(?:((?:a|aa)*)b|a(?R)|(?1)c)',   'aaac',   '0,4 u' ],
        [ '\A(?:(?1)b|((?:x(*ACCEPT)|(?:a|aa)*)d?)c)',
                                              'aaac',   '0,4 0,3' ],
    );
    for (@cases) {
        my ($pattern, $text, $expect) = @$_;
        my $rx = eval "qr/$pattern/" or die "$pattern: $@";
        for my $delay (-1, 1) {
            local ${^RE_SUPERLINEAR_CACHE_DELAY} = $delay;
            local ($REGMARK, $REGERROR);
            my $got = eval {
                $text =~ $rx
                    ? join ' ', map { defined $-[$_] ? "$-[$_],$+[$_]" : 'u' } 0 .. $#+
                    : 'no match' . ($REGERROR ? ", $REGERROR" : '');
            } // $@;
            chomp $got;
            is($got, $expect, "$pattern on $text "
                              . ($delay > 0 ? 'with the cache' : 'without it'));
        }
    }
}

done_testing();
