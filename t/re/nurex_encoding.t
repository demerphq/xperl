#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
    skip_all('requires -DPERL_NUREX') unless defined &re::_is_nurex;
}

use strict;
use warnings;

{
    local $ENV{PERL_NUREX} = 1;
    SKIP: {
        skip('requires Encode', 1) unless eval { require Encode; 1 };
        is(runperl(prog => q{
            use Encode ();
            use warnings;
            sub compile { qr/$_[0]/ }
            my $lead = chr(utf8::unicode_to_native(0xe9));
            utf8::encode($lead);
            my $bytes = q{\x{100}(?#} . substr($lead, 0, 1) . q{X)};
            my $previous = $bytes;
            Encode::_utf8_on($previous);
            my $old = compile($previous);
            my $new = compile($bytes);
            print q{ok} if chr(256) =~ $new;
        }, stderr => 1), 'ok', 'cache lookup ignores malformed bytes in an old comment');
    }

    my $wide = runperl(prog => q{
        use re Debug => qw(CURSOR PARSE);
        for my $pattern (q{a\x{100}}, q{[\x{100}]}, q{\N{U+100}}, q{(?i:\x{100})}) {
            my $rx = qr/$pattern/;
            print q{hit} if qq{a\x{100}} =~ $rx;
        }
    }, stderr => 1);
    is(scalar(() = $wide =~ /Nu-regex parser/g), 4,
       'each byte pattern containing a wide escape parses once');
    is(scalar(() = $wide =~ /hit/g), 4,
       'wide literals, classes, named characters and folds match');
    like($wide, qr/literal U\+0100/, 'the cursor shows the decoded code point');

    is(runperl(prog => q{
        my $lead = chr(utf8::unicode_to_native(0xe9));
        for my $ref (q{\k<missing>}, q{\g{2}}) {
            my $pattern = $lead . q{\x{100}} . $ref;
            eval { qr/$pattern/ };
            my $error = $@;
            print q{named} if utf8::is_utf8($error)
                && index($error, q{missing <-- HERE >}) >= 0;
            print q{numbered} if utf8::is_utf8($error)
                && index($error, q{\g{2} <-- HERE }) >= 0;
        }
    }, stderr => 1), 'namednumbered',
       'reference errors retain UTF-8 and mark the upgraded pattern');

    is(runperl(prog => q{
        use re qw(regexp_pattern);
        my $lead = chr(utf8::unicode_to_native(0xe9));
        my $source = $lead . q{\x{100}};
        my $hits = 0;
        my $rx = qr/$source(?{ ++$hits })($lead)/;
        my ($text, $flags) = regexp_pattern($rx);
        my $nested = qr/^$rx$/;
        my $subject = $lead . chr(256) . $lead;
        print q{wide } if utf8::is_utf8($text) && index($text, $source) == 0;
        print q{capture } if $subject =~ $nested && $1 eq $lead;
        print $hits;
    }, stderr => 1), 'wide capture 1',
       'upgrading the published pattern preserves embedded code block offsets');

    is(runperl(prog => q{
        my $label = chr(utf8::unicode_to_native(0xe9));
        my $pattern = qq{(*MARK:$label)} . q{\x{100}};
        my $rx = qr/$pattern/;
        utf8::encode($label);
        print q{ok} if chr(256) =~ $rx && $REGMARK eq $label
                    && !utf8::is_utf8($REGMARK);
    }, stderr => 1), 'ok', 'verb labels follow the published pattern encoding');

    is(runperl(prog => q{
        for my $unit (q{x}, chr(0x101)) {
            for my $len (254, 255, 256, 300, 507, 512) {
                my $text = ($unit x ($len - 1)) . q{b};
                my $rx = qr/\A($text)\1\z/;
                die if ($text x 2) !~ $rx || $1 ne $text;
                die if (($unit x $len) x 2) =~ $rx;
            }
        }
        print q{ok};
    }, stderr => 1), 'ok', 'exact runs retain the last character across literal boundaries');
}

done_testing();
