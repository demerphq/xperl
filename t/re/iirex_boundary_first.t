#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;
use re 'iirex';

{
    my $text = 'a, x';
    ok($text =~ /\b(?:,|x)/, 'a boundary can precede a non-word character');
    is("$-[0],$+[0]", '1,2', 'the non-word alternative is the first match');
    ok($text =~ /(?i)(?:\b(X|y))/, 'an invisible wrapper before the boundary');
    is("$-[0],$+[0],$1", '3,4,x', 'the wrapper preserves offsets and captures');
}

{
    my $text = 'a';
    my @at;
    push @at, $-[0] while $text =~ /\b(?:x?)/g;
    is("@at", '0 1', 'a nullable suffix keeps both empty boundary matches');
}

{
    my @cases = (
        [ qr/\bs/iu, "\x{17f}", 'long s under /iu' ],
        [ qr/\bk/iu, "\x{212a}", 'Kelvin sign under /iu' ],
        [ qr/\b\x{1c5}/iu, "\x{1c6}", 'titlecase digraph under /iu' ],
        [ qr/\bs/ia, "x\x{17f}", 'long s under /ia' ],
        [ qr/\bk/ia, "x\x{212a}", 'Kelvin sign under /ia' ],
    );
    for my $case (@cases) {
        my ($rx, $text, $name) = @$case;
        ok($text =~ $rx, $name);
    }
    for my $set (
        [ qr/\bs/iu, [ 's', 'S', "\x{17f}" ], 'the s fold set' ],
        [ qr/\bk/iu, [ 'k', 'K', "\x{212a}" ], 'the k fold set' ],
        [ qr/\b\x{1c5}/iu, [ "\x{1c4}", "\x{1c5}", "\x{1c6}" ],
          'the titlecase digraph fold set' ],
    ) {
        my ($rx, $subjects, $name) = @$set;
        is(join('', map { $_ =~ $rx ? '1' : '0' } @$subjects),
           '111', "every member of $name can start after a boundary");
    }
    ok("x\x{17f}" !~ /\bs/iaa, '/aa excludes the long-s fold');
    ok("x\x{212a}" !~ /\bk/iaa, '/aa excludes the Kelvin fold');
}

{
    my $byte = pack('C', 0xe9);
    my $wide = $byte;
    utf8::upgrade($wide);
    for my $text ($byte, $wide) {
        ok($text =~ /\b[\x{e9}]/u, 'a high byte starts a /u class');
        ok($text =~ /\b(?:[\x{e9}]|x)/u, 'a high byte starts an alternative');
        my $rx = qr/\b(?:[\x{e9}]|x)/d;
        is(0 + ($text =~ $rx), 0 + ($text =~ /\b[\x{e9}]/d),
           'a /d alternative agrees with the class in each subject encoding');
    }
    my $wide_rx = qr/\b(?:\x{e9}|\x{100})/u;
    ok($byte =~ $wide_rx, 'a UTF-8 pattern can match a byte subject');
    my $byte_pattern = '\\b(?:' . $byte . '|x)';
    my $byte_rx = qr/$byte_pattern/u;
    ok($wide =~ $byte_rx, 'a byte pattern can match a UTF-8 subject');
}

{
    ok('xfoo' =~ /\Bfoo/, 'negative boundary keeps an interior start');
    ok('foo' !~ /\Bfoo/, 'negative boundary rejects a word start');
    ok('ax' =~ /\b{gcb}x/u, 'grapheme boundaries keep their own search');
    ok('ax' !~ /\b{wb}x/u, 'word break boundaries keep their own search');
    ok('ax' !~ /\b{sb}x/u, 'sentence break boundaries keep their own search');
    ok('ax' !~ /\b{lb}x/u, 'line break boundaries keep their own search');
    ok("a\0x" =~ /\b(?:\0|x)/, 'a NUL can follow a boundary');
    is("$-[0],$+[0]", '1,2', 'the NUL alternative keeps its position');
}

{
    my $text = 'a b';
    ok($text !~ /\b(?:a(*COMMIT)x|b)/, 'a failed branch can commit before a later start');
    our ($REGERROR, $REGMARK);
    'axy' =~ /\b(?:a(*PRUNE:X)bc|y(*PRUNE:Y)z)/;
    is($REGERROR, 'X', 'a failed named verb retains its mark');
    my $result = eval { 'abc' =~ /\b\p{IsIirexNeverDefined}x/; 1 };
    ok(!$result && $@ =~ /Unknown user-defined property/, 'a missing property still throws');
    my $runs = 0;
    ok('x' =~ /\b(?{ $runs++ })x/ && $runs, 'a block on a successful path runs');
    my $bad = eval { 'x' =~ /\b(??{ '(' })x/; 1 };
    ok(!$bad && $@ =~ /Unmatched/, 'a dynamic pattern error is not hidden');
}

{
    my $text = 'xx foo';
    pos($text) = 3;
    ok($text =~ /\b\Gfoo/g, 'a boundary at pos can precede \\G');
    is("$-[0],$+[0]", '3,6', 'the \\G match starts at pos');
    ok('aa' =~ /\b(a)(?1)/, 'a call after a boundary can match');
    ok('aa' =~ /\b(a)\1/, 'a backreference after a boundary can match');
}

SKIP: {
    require './loc_tools.pl';
    skip('no LC_CTYPE locales', 1) unless locales_enabled('LC_CTYPE');
    require POSIX;
    my $utf8 = find_utf8_ctype_locale();
    skip('no UTF-8 locale', 1) unless defined $utf8;
    my $saved = POSIX::setlocale(&POSIX::LC_CTYPE);
    POSIX::setlocale(&POSIX::LC_CTYPE, 'C') or die 'cannot set C locale';
    my $before = qr/\b(?:[a-z]|\w)/li;
    POSIX::setlocale(&POSIX::LC_CTYPE, $utf8) or die 'cannot set UTF-8 locale';
    my $after = qr/\b(?:[a-z]|\w)/li;
    my $text = "\x{e9}";
    utf8::upgrade($text);
    my $old_result = 0 + ($text =~ $before);
    my $new_result = 0 + ($text =~ $after);
    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die 'cannot restore locale';
    is($old_result, $new_result, 'a locale change after compiling a boundary pattern');
}

SKIP: {
    require Config;
    skip('no threads', 1) unless $Config::Config{useithreads};
    require threads;
    my $rx = qr/\b(?:cat|dog)/;
    my $thread = threads->create(sub { 'xx dog' =~ $rx ? $& : 'none' });
    is($thread->join, 'dog', 'a cloned regexp retains its boundary search');
}

{
    local $ENV{PERL_FOLD_II} = 1;
    local $ENV{PERL_IIREX} = 1;
    is(runperl(prog => q{
        use re q{iirex};
        my $rx = qr/(?iiu)\bss/;
        print map { /$rx/ ? 1 : 0 } qq{ss}, qq{sS}, qq{Ss}, qq{SS},
            qq{\x{df}}, qq{\x{1e9e}}, qq{\x{17f}s}, qq{s\x{17f}},
            qq{\x{17f}S}, qq{S\x{17f}}, qq{\x{17f}\x{17f}};
    }, stderr => 1), '11111111111', 'a full fold after the boundary keeps the sharp-s fold set');
}

{
    local $ENV{PERL_IIREX} = 1;
    my $trace = runperl(prog => q{
        use re q{debug};
        my $rx = qr/\b(?:cat|dog)/;
        q{xx yy dog} =~ $rx;
    }, stderr => 1);
    my @starts = $trace =~ /^\s*(\d+) .*\|\s*0\|\s*1:BOUND\(/mg;
    is("@starts", '6', 'the matcher tries only the boundary with an eligible first byte');

    my $broad = runperl(prog => q{
        use re q{debug};
        my $rx = qr/\b(?:[a-zA-Z ](?:[0-9]|_))/;
        q{0x ax } =~ $rx;
    }, stderr => 1);
    my @broad_starts = $broad =~ /^\s*(\d+) .*\|\s*0\|\s*1:BOUND\(/mg;
    is("@broad_starts", '0 2 3 5', 'a set containing every ASCII letter keeps the ordinary scan');
}


# A boundary after a lookahead need not be the only start filter.
{
    use re qw(optimization);
    for my $boundary (q{\b}, q{\b{gcb}}, q{\b{wb}}, q{\B{gcb}}) {
        my $pattern = q{(?=(?:(a)|aa)*\1[^a])} . $boundary . q{[bd]};
        my $plan = optimization(qr/$pattern/);
        like($plan->{stclass} // '', qr/^ANYOF/, "$boundary keeps the first-character check");
        ok('aaaa' !~ /$pattern/, "$boundary rejects the all-a subject");
    }

    {
        local $ENV{PERL_IIREX} = 1;
        local $ENV{PERL_FOLD_II} = 1;
        is(runperl(prog => q{
            use re q{iirex};
            my $text = chr(0xdf);
            utf8::upgrade($text);
            if ($text =~ /(?=.)\b(?ii:s)(?ii:s)/) {
                print join(q{,}, $-[0], $+[0]);
            } else {
                print q{no match};
            }
        }, stderr => 1), '0,1', 'a full fold can cross pieces after a boundary');
    }

    my $positive = qr/(?=.)\b{gcb}[bd]/;
    like(optimization($positive)->{stclass} // '', qr/^ANYOF/,
         'a simple lookahead keeps the first-character check');
    ok('d' =~ $positive && $-[0] == 0, 'a grapheme-boundary start still matches');
    my $prepend = "\x{600}d";
    ok($prepend =~ /(?=.)\B{gcb}[bd]/ && $-[0] == 1,
       'a non-boundary inside a grapheme cluster can match');
    ok('a' =~ /(?=.)\b{gcb}[bd]?/ && $-[0] == 0 && $+[0] == 0,
       'a nullable continuation can match without consuming a first character');
    my $at = 'ad';
    pos($at) = 1;
    ok($at =~ /(?=.)\b{gcb}\G[bd]/g && $-[0] == 1,
       'a boundary and GPOS use the supplied position');
    my $runs = 0;
    my $after = qr/(?=.)\b{gcb}[bd](?{ $runs++ })/;
    like(optimization($after)->{stclass} // '', qr/^BOUND/,
         'a block after the boundary keeps the existing start check');
    ok('d' =~ $after && $runs, 'a block after the boundary runs on a match');
    my $late = !eval { 'aa' =~ /(?=a\p{IsIirexNeverDefined})\b{gcb}[bd]/; 1 };
    ok($late && $@ =~ /Unknown user-defined property/,
       'a late property in the lookahead can throw');
    my $died = !eval { 'a' =~ /(?{ die "block\n" })(?=.)\b{gcb}[bd]/; 1 };
    ok($died && $@ =~ /^block\n/, 'a preceding code block can throw');
}

done_testing();
