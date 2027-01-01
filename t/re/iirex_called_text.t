#!./perl

# A text that stands in a called group is required for a match if every way
# through the pattern makes the call and every way through the group has the
# text. Without it the matcher tries all ways of a loop in front of the call,
# as in \A[ac](?:a|aa)*(?&q) with a rule q that needs a "c" that isn't there.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl has no re.pm for optimization()');
}

use strict;
use warnings;
use utf8;
use re qw(iirex eval optimization);

binmode $_, ':utf8' for *STDOUT, *STDERR;

our ($REGMARK, $REGERROR, $runs);

# The longer of the texts that the search looks for
sub required {
    my %plan = %{ optimization($_[0]) };
    my @texts = sort { length $b <=> length $a } map { $_ // '' } @plan{qw(floating anchored)};
    return $texts[0] =~ s/\n\z//r;    # A text at the end can have one
}

sub define { return '(?(DEFINE)' . join('', @_) . ')' }

# Each case has the pattern, the text that it requires, and subjects that match.
{
    my @cases = (
        [ '(?&q)' . define('(?<q>[^z]needle)'), 'needle', ['aneedle', 'zaneedle'],
          'a rule' ],
        [ '\A[ac](?:a|aa)*(?&q)' . define('(?<q>[^z]c)'), 'c', ['aabc', 'cac'],
          'a rule behind a loop' ],
        [ '(?&p)' . define('(?<p>x?(?&q))', '(?<q>[^z]needle)'), 'needle', ['xaneedle'],
          'a rule that calls another' ],
        [ '(?&p)' . define('(?<p>(?&q)y?)', '(?<q>(?:a|b)(?&r))', '(?<r>[^z]needle)'), 'needle',
          ['aaneedle', 'bbneedley'], 'a chain of three rules' ],
        [ '(?&q){2,3}' . define('(?<q>[ab]needle)'), 'needle', ['aneedlebneedle'],
          'a call in a repeat' ],
        [ '(?:x|(?1)y)(?1)([ab]needle){0}', 'needle', ['xaneedle', 'bneedleyaneedle'],
          'a group that is repeated {0}' ],
        [ '(?:([ab]needle)|x)(?1)', 'needle', ['aneedlebneedle', 'xaneedle'],
          'a call behind its group' ],
        [ '((?>(?&q)))' . define('(?<q>((?:[ab](needle))))'), 'needle', ['aneedle'],
          'groups around the call and in the rule' ],
        [ '(?&q)' . define('(?<q>(?:a|bb)(need)l(e))'), 'needle', ['aneedle', 'bbneedle'],
          'a rule with text in several groups' ],
        [ '(?&q)' . define('(?<q>(?:a|bb)(?<r>needle)|(?&r)c)'), '', ['bbneedle', 'needlec'],
          'a rule with a choice' ],
        [ '(?&q)xy' . define('(?<q>[ab]*needle)'), 'needlexy', ['abneedlexy'],
          'text behind the call too' ],
        [ '[ab]+longer text(?&q)' . define('(?<q>[ab]*needle)'), 'longer text',
          ['ablonger textneedle'], 'a longer text in place' ],
        [ '(?&q)[ab]end\z' . define('(?<q>[ab]*needle)'), 'needle', ['aneedleaend'],
          'a shorter text in front of the end' ],
        [ '(?&q)[^z]*ab\z' . define('(?<q>[^z]c)'), 'ab', ['acab', 'bcbbab'],
          'a longer text in front of the end' ],
        # With an anchor at the start only one text is looked for.
        [ '\A(?&q)[ab]*c' . define('(?<q>needle[xy])'), 'c', ['needlexabc'],
          'a fixed text in front of a floating one' ],
        [ '(?&q)[ab]*c' . define('(?<q>needle[xy])'), 'needle', ['needlexabc'],
          'a fixed text without an anchor' ],

        [ '[ab]+(?&q)' . define('(?<q>[^z]{5}needle)'), 'needle', ['abxxxxxneedle'],
          'text at the end of a rule' ],
        [ '[ab]+(?&q)' . define('(?<q>needle[^z]{5})'), 'needle', ['abneedlexxxxx'],
          'text at the beginning of a rule' ],
        [ 'a\K[ab](?&q)' . define('(?<q>[^z]needle)'), 'needle', ['abbneedle'],
          'a call behind \K' ],
        [ '(?&q)' . define('(?<q>[^z]\Kneedle)'), 'needle', ['abbneedle'],
          'a rule with \K' ],

        # Not every way makes the call.
        [ '[ab](?&q)?' . define('(?<q>[^z]needle)'), '', ['a', 'aaneedle'], 'a call that is optional' ],
        [ '[ab](?&q){0,2}' . define('(?<q>[^z]needle)'), '', ['a'], 'a call that is repeated {0,2}' ],
        [ '[ab](?:y(?&q))*' . define('(?<q>[^z]needle)'), '', ['a'], 'a call in a loop' ],
        [ '(?:[ab](?&q)|y)' . define('(?<q>[^z]needle)'), '', ['y'], 'a call in one alternative' ],
        [ '(?(?=[ab])[ab]|(?&q))' . define('(?<q>[^z]needle)'), '', ['a'],
          'a call in a branch of a conditional' ],
        [ '[ab](?!(?&q))' . define('(?<q>[^z]needle)'), '', ['a'], 'a call in a negative lookahead' ],
        [ '[ab](?=(?&q)|)' . define('(?<q>[^z]needle)'), '', ['a'], 'a call in a lookahead' ],
        [ '[ab](?<!(?&q))' . define('(?<q>needle)'), '', ['a'], 'a call in a negative lookbehind' ],
        [ '(?<=(?&q))x' . define('(?<q>needle)'), 'x', ['needlex'], 'a call in a lookbehind' ],
        [ '(?:[ab]|(?&p))' . define('(?<p>[^z](?&q))', '(?<q>needle)'), '', ['a'],
          'a chain that starts in one alternative' ],

        # Not every way through the rule has the text.
        [ '(?&q)' . define('(?<q>[ab](?:needle)?)'), '', ['a'], 'a rule with optional text' ],
        [ '(?&q)' . define('(?<q>[ab](?!needle))'), '', ['a'], 'a rule with text in a lookahead' ],
        [ '(?&q)' . define('(?<q>(?<=needle)[ab])'), '', ['needlea'], 'a rule with text in a lookbehind' ],
        [ '(?&p)' . define('(?<p>[ab](?&q)?)', '(?<q>[^z]needle)'), '', ['a'],
          'a rule with an optional call' ],
        [ '(?&q)' . define('(?<q>[ab](?(DEFINE)(?<r>needle)))'), '', ['a'],
          'a rule with a definition in it' ],
        [ '(?&q)' . define('(?<q>[ab](?<r>needle){0})'), '', ['a'],
          'a rule with a group that is repeated {0}' ],

        # An (*ACCEPT) leaves the group, or the pattern, before the text.
        [ '(?&q)' . define('(?<q>[ab](?:(*ACCEPT)|x)needle)'), '', ['a', 'bxneedle'],
          'a rule with (*ACCEPT) before the text' ],
        [ '[ab](?:(*ACCEPT)|x)(?&q)' . define('(?<q>[^z]needle)'), '', ['a', 'bxbneedle'],
          'a call behind (*ACCEPT)' ],
        [ '(?&p)' . define('(?<p>[ab](?:(*ACCEPT)|x)(?&q))', '(?<q>[^z]needle)'), '', ['a'],
          'a rule with (*ACCEPT) before its call' ],
        [ '(?&q)' . define('(?<q>[^z]needle(?:(*ACCEPT)|x)c)'), 'needle', ['aneedle', 'aneedlexc'],
          'a rule with (*ACCEPT) behind the text' ],

        # A rule that leads back to itself has no text from that call.
        [ '(?&q)' . define('(?<q>[ab]|y(?&q)needle)'), '', ['a', 'ybneedle'],
          'a rule that calls itself in one alternative' ],
        [ '(?&p)' . define('(?<p>[ab](?&q)?)', '(?<q>y(?&p)needle)'), '', ['a', 'ayaneedle'],
          'two rules that call each other' ],
        [ '(?&q)' . define('(?<p>[ab](?&q)?needle)', '(?<q>y(?&p)[ab])'), 'y', ['yaneedlea'],
          'a rule that is called by the rule that it calls' ],
        [ '\A([ab](?:(?1)c)?)', '', ['a', 'abc'], 'an optional recursion' ],
        [ '(?&q)' . define('(?<q>[ab](?:(?&q)|needle))'), '', ['aneedle', 'abneedle'],
          'a rule that calls itself or has the text' ],
        [ '(?&q)' . define('(?<q>[ab](?&q)?needle)'), 'needle', ['abneedleneedle'],
          'a rule with text beside its recursion' ],
    );

    # Each part of the pattern has the modifiers of the place where it stands.
    for my $i ('i', 'ii') {
        push @cases, (
            [ "(?$i:x(?&q))" . define('(?<q>[^z]needle)'), 'needle', ['Xxneedle'],
              "a rule without /$i called under it" ],
            [ '[ab](?&q)' . define("(?$i:(?<q>[^z]needle))"), '', ['axNeeDle', 'bxneedle'],
              "a rule with /$i" ],
            [ '[ab](?&q)' . define("(?$i:(?<q>x--12x))"), '--12', ['aX--12x', 'bx--12X'],
              "text without case in a rule with /$i" ],
        );
    }

    for my $case (@cases) {
        my ($pattern, $text, $subjects, $name) = @$case;
        my $rx = qr/$pattern/;
        is(required($rx), $text, "$name: the text");
        ok($_ =~ $rx, "$name: '$_' matches") for @$subjects;
        ok('bbbbbb' !~ $rx, "$name: no match without the text") if $text ne '';
    }
}

# A call counts as if the group stood in its place, with the same offsets.
{
    my @keys = map { my $slot = $_; map { "$slot$_" } '', ' min offset', ' max offset', ' end shift' }
               qw(anchored floating);
    my $rule = '[^z]{2}needle[ab]';
    for my $case (
        [ '\A(?&q)', "\\A(?:$rule)", 'a call at the start', 'xxneedlea' ],
        [ '[ab]{3}(?&q)', "[ab]{3}(?:$rule)", 'a call at a fixed offset', 'abaxxneedlea' ],
        [ '[ab]{1,3}(?&q)', "[ab]{1,3}(?:$rule)", 'a call at a range of offsets', 'abxxneedlea' ],
        [ '[ab]+(?&q)', "[ab]+(?:$rule)", 'a call without a greatest offset', 'aabbxxneedlea' ],
        [ '[ab](?&q)[xy]+(?&q)', "[ab](?:$rule)[xy]+(?:$rule)", 'a group that is called twice',
          'axxneedleayxxneedleb' ],
        [ '(?&q)[ab]*longer text', "(?:$rule)[ab]*longer text", 'a longer text behind the call',
          'xxneedleabalonger text' ],
        [ '[^z]\G[ab]?(?&q)', "[^z]\\G[ab]?(?:$rule)", 'a call behind \G' ],
    ) {
        my ($call, $place, $name, $subject) = @$case;
        my $rx = qr/$call(?(DEFINE)(?<q>$rule))/;
        my %call = %{ optimization($rx) };
        my %place = %{ optimization(qr/$place/) };
        is(join(',', map { $_ // '' } @call{@keys}), join(',', map { $_ // '' } @place{@keys}),
           "$name: the same as in place");
        next if !$subject;
        my $text = $call =~ m{^\\A} ? $subject : "zz$subject";
        ok($text =~ $rx && $& eq $subject, "$name: it matches");
    }

    my $rx = qr/[^z]\G[ab]?(?&q)(?(DEFINE)(?<q>$rule))/;
    my $subject = 'xneedleaaxxneedleb';
    pos($subject) = 9;
    ok($subject =~ /$rx/g, 'a call behind \G matches');
    is("$-[0] $+[0]", '8 18', 'and begins before pos()');
}

# A search that stops before the attempt must not take away what the attempt
# does: a name in $REGERROR, a run of a block, or an error.
{
    for my $case (
        [ '(?&q)' . define('(?<q>[ab](*PRUNE:n)needle)'), 'n', 'a name in the rule' ],
        [ '[ab](*PRUNE:n)(?&q)' . define('(?<q>needle)'), 'n', 'a name before the call' ],
        [ '(?&q)' . define('(?<q>[ab](*FAIL:n)|needle)'), 'n', '(*FAIL:n) in the rule' ],
        [ '(?&q)' . define('(?<q>[ab](?&r)needle)', '(?<r>(*PRUNE:n))'), 'n',
          'a name in a rule before the text' ],
        [ '(?&r)(?&q)' . define('(?<q>needle)', '(?<r>[ab](*COMMIT:n))'), 'n',
          'a name in another rule before the call' ],
    ) {
        my ($pattern, $error, $name) = @$case;
        my $rx = qr/$pattern/;
        local ($REGMARK, $REGERROR);
        ok('a' !~ $rx, "$name: no match");
        is($REGERROR, $error, "$name: \$REGERROR");
    }

    for my $case (
        [ '(?&q)' . define('(?<q>[ab](?{ $runs++ })needle)'), 'a block in the rule' ],
        [ '[ab](?{ $runs++ })(?&q)' . define('(?<q>[^z]needle)'), 'a block before the call' ],
        [ '(?&q)' . define('(?<q>[ab](??{ $runs++; "" })needle)'), 'a returned pattern in the rule' ],
        [ '[ab](??{ $runs++; "" })(?&q)' . define('(?<q>[^z]needle)'),
          'a returned pattern before the call' ],
        [ '(?&r)(?&q)' . define('(?<q>[^z]needle)', '(?<r>[ab](?{ $runs++ }))'),
          'a block in another rule' ],
    ) {
        my ($pattern, $name) = @$case;
        local $runs = 0;
        my $rx = qr/$pattern/;
        ok(('a' x 20) !~ $rx, "$name: no match");
        cmp_ok($runs, '>', 0, "$name: it runs");
    }

    # The text in front of the block is there, but not the text behind it.
    for my $case (
        [ '(?&q){2}(?&q)?\z' . define('(?<q>a?c(?{ $runs++ }))'), 'bbbac',
          'no room for a second call' ],
        [ '\A(?:a|aa)*(?&q){2}\z' . define('(?<q>[^z]*?cb(*{ $runs++ }))'), 'bacb',
          'no room for a second call at an anchored start' ],
    ) {
        my ($pattern, $subject, $name) = @$case;
        local $runs = 0;
        my $rx = qr/$pattern/;
        ok($subject !~ $rx, "$name: no match");
        cmp_ok($runs, '>', 0, "$name: the block runs");
    }

    for my $case (
        [ '(?&q)' . define('(?<q>\p{IsNeverDefined}needle)'), qr/IsNeverDefined/,
          'a property that is not defined' ],
        [ '(?&q)' . define('(?<q>[ab]?(?&q)needle)'), qr/Infinite recursion/,
          'a rule that calls itself without text' ],
        [ '(?<q>(?:\p{IsNeverDefined}|)needle)\A(?&q)', qr/IsNeverDefined/,
          'a property in a group that is also called' ],
        [ '(?<q>(?&r)needle)\A(?&q)' . define('(?<r>\p{IsNeverDefined}|)'),
          qr/IsNeverDefined/, 'a property in a rule of such a group' ],
        [ '(?<q>(?<r>\p{IsNeverDefined}|)needle)\A(?&q)', qr/IsNeverDefined/,
          'a property in a group inside such a group' ],
    ) {
        my ($pattern, $error, $name) = @$case;
        my $rx = qr/$pattern/;
        is(eval { ('a' x 20) =~ $rx; 1 }, undef, "$name: the match dies");
        like($@, $error, "$name: the error");
    }
}

# A called group can end with text even when it leads back to itself.
{
    my $whole = qr/(?:a|aa)*[ac](?R)c/;
    my $nested = qr/(?&q)c(?(DEFINE)(?<q>(?:[ab]|a(?&q))c))/;
    is(required($whole), 'cc', 'a whole-pattern recursion ends beside its suffix');
    is(required($nested), 'cc', 'a recursive rule ends beside its caller suffix');
    ok('acc' =~ $nested, 'the recursive rule can use its base arm');
    ok('aaccc' =~ $nested, 'the recursive rule can call itself');
    ok('ac' !~ $nested, 'the caller suffix is required');

    my $boundary = qr/(?&q)\Bc(?(DEFINE)(?<q>(?:[ab]|a(?&q))c))/;
    is(required($boundary), 'cc', 'a boundary does not consume between the two texts');
    ok('acc' =~ $boundary, 'the non-boundary matches between the two texts');
    my $reset = qr/(?&q)\Kc(?(DEFINE)(?<q>(?:[ab]|a(?&q))c))/;
    is(required($reset), 'cc', '\K does not consume between the two texts');
    ok('acc' =~ $reset && $-[0] == 2 && $+[0] == 3, '\K keeps the reported match start');

    my $repeated = qr/(?&q){2}(?&q)(?&q)(?(DEFINE)(?<q>ba[abc]{2}e--1[xy]e--1))/;
    my $text = 'baaae--1xe--1' x 4;
    ok($text =~ $repeated, 'a check across a repeated call keeps a matching subject');

    my $backref = qr/\A(?:(ab)|abab)*\1[^z](?&q)c(?(DEFINE)(?<q>(?:[ab]|a(?&q))c))/;
    is(required($backref), 'cc', 'recursive-call text takes precedence over a backreference');
    ok('ababxacc' =~ $backref, 'the recursive call and backreference can both match');

    my $tie = qr/(?:aaaa|(aa))+(?&q)c(?(DEFINE)(?<q>(?:[ab]|a(?&q))c))/;
    is(optimization($tie)->{floating} // '', 'cc',
       'keep call text when an equal fixed and floating check is redundant');
    ok('aaacc' =~ $tie, 'the pattern with the redundant check can match');

    {
        local $ENV{PERL_IIREX} = 1;
        local $ENV{PERL_FOLD_II} = 1;
        is(runperl(prog => q{
            use re q{iirex};
            my $text = q{x} . chr(0xdf);
            utf8::upgrade($text);
            my $rx = qr/(?ii:(?&q)s)(?(DEFINE)(?ii:(?<q>(?:x|a(?&q))s)))/;
            print $text =~ $rx ? join(q{,}, $-[0], $+[0]) : q{no match};
        }, stderr => 1), '0,2', 'a full fold can cross a recursive call boundary');
    }
}

# A new word from a call must not hide an unrelated required word.
{
    my @cases = (
        [ qr/(?:aaaa|(aa))+(?&q)ab(?(DEFINE)(?<q>(?:aa|a(?&q))a))/, 'ab',
          'a fixed check and a floating check' ],
        [ qr/\A(?:a|aa)*ba(?&q)ab(?(DEFINE)(?<q>(?:a|b(?&q)c)c))/, 'ba',
          'a floating check at an anchored start' ],
        [ qr/\A(?:(a)|aa)*\1\b(?&q)+\b(?(DEFINE)(?<q>(?:a|aa(?&q))b))/, 'b',
          'a floating check beside a backreference' ],
    );
    for my $case (@cases) {
        my ($rx, $text, $name) = @$case;
        ok(index(optimization($rx)->{floating} // '', $text) >= 0, $name);
    }
}

# Each rule is looked at once, not once for each way to it.
{
    my $rules = 1000;
    my $pattern = '(?&r1)' . define((map { my $n = $_ + 1; "(?<r$_>(?&r$n)(?&r$n))" } 1 .. $rules - 1),
                                    "(?<r$rules>[^z]needle)");
    watchdog(120);
    my $rx = qr/$pattern/;
    is(required($rx), 'needle', 'the text at the end of a long chain of rules');
}

done_testing();
