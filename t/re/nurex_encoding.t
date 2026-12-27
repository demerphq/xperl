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
        print q{ok} if chr(256) =~ $rx && $REGMARK eq $label;
    }, stderr => 1), 'ok', 'verb labels follow the published pattern encoding');

    # A code point above 255 makes the pattern UTF-8, so a byte in a later
    # group name is a Latin-1 letter, whichever way the code point is written.
    is(runperl(prog => q{
        my $name = chr(utf8::unicode_to_native(0xe9));
        for my $wide (q{\x{100}?}, q{^\x{100}?}, q{^[\x{100}]?}, q{^\400?},
                      q{^\N{U+100}?}, q{(?i)\x{100}?})
        {
            my $pattern = qq{$wide(?<$name>a)};
            print qq{@-,@+ } if q{a} =~ /$pattern/;
        }
    }, stderr => 1), '0 0,1 1 ' x 6,
       'a Latin-1 group name can follow a wide code point');

    # The name is the same key of %+ in either encoding.
    is(runperl(prog => q{
        my $name = chr(utf8::unicode_to_native(0xe9));
        utf8::upgrade(my $upgraded = $name);
        my $pattern = q{\x{100}?} . qq{(?<$name>a)};
        q{a} =~ /$pattern/ or die;
        print $+{$name}, $+{$upgraded};
        my ($key) = keys %+;
        print q{ key} if $key eq $name && utf8::is_utf8($key);
    }, stderr => 1), 'aa key', 'look up a Latin-1 group name as bytes and as UTF-8');

    is(runperl(prog => q{
        my $pattern = q{(?<name>a)(?<name>b)\x{100}(?<late>c)\k<name>};
        qq{ab\x{100}ca} =~ /$pattern/ or die;
        print join q{ }, map { utf8::is_utf8($_) ? $_ : q{byte} }
                          sort keys %+;
        print q{ }, join q{ }, @{ $-{name} };
    }, stderr => 1), 'late name a b', 'upgrade capture keys on either side of a wide escape');

    # References read the name by the same rule.
    is(runperl(prog => q{
        my $name = chr(utf8::unicode_to_native(0xe9));
        for my $ref (qq{\\\\k<$name>}, qq{\\\\g{$name}}, qq{(?P=$name)},
                     qq{(?&$name)}, qq{(?(<$name>)a|b)})
        {
            my $pattern = q{^\x{100}?} . qq{(?<$name>a)$ref} . q{$};
            print 0 + (q{aa} =~ /$pattern/), 0 + (q{ab} =~ /$pattern/), q{ };
        }
    }, stderr => 1), '10 ' x 5, 'refer to a Latin-1 group name');

    # A digit cannot start a name, and a character that is not a letter
    # ends it. The error marks the same place as for a UTF-8 pattern.
    is(runperl(prog => q{
        my $letter = chr(utf8::unicode_to_native(0xe9));
        my $times  = chr(utf8::unicode_to_native(0xd7));
        for my $name (qq{1$letter}, $times, qq{$letter$times}) {
            my $pattern = q{\x{100}?} . qq{(?<$name>a)};
            utf8::upgrade(my $upgraded = $pattern);
            my @errors = map { eval { qr/$_/ }; $@ } $pattern, $upgraded;
            print q{same } if $errors[0] && $errors[0] eq $errors[1];
        }
    }, stderr => 1), 'same ' x 3, 'reject the names that a UTF-8 pattern rejects');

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

    is(runperl(prog => q{
        my $long = (q{x} x 262131) . chr(0x100) . q{end};
        my $rx = qr/\A($long)!\z/;
        print q{matched} if ($long . q{!}) =~ $rx && $1 eq $long;
        print q{bad} if ($long . q{?}) =~ $rx;
    }, stderr => 1), 'matched', 'a long literal splits only between UTF-8 characters');

    is(runperl(prog => q{
        my $rx = qr/(?x) \b (?i:strict) \.pmc? \z/;
        print q{ok} if re::_is_nurex($rx) && q{lib/Strict.pm} =~ $rx
                    && q{STRICT.pmc} =~ $rx && q{strict.PM} !~ $rx;
    }, stderr => 1), 'ok', 'case folding stays inside the group');

    # Simple /i folds one character at a time, including in lookbehind.
    my $simple_i = ($ENV{PERL_FOLD_II} // '') eq '1';

    is(runperl(prog => q{
        my $sharp_s = chr(223);
        print 0 + ($sharp_s =~ /ss/i), 0 + ($sharp_s =~ /ss/ui);
        utf8::upgrade($sharp_s);
        print 0 + ($sharp_s =~ /ss/i), 0 + ($sharp_s =~ /ss/aai);
        print 0 + (chr(0xfb03) =~ /ffi/i);
    }, stderr => 1), $simple_i ? '00000' : '01101',
       'folded literals against a single character');

    is(runperl(prog => q{
        my $s = chr(0x212a);
        print q{ok} if $s =~ /k/i && $s !~ /k/aai;
    }, stderr => 1), 'ok', '/aa restricts folding across the ASCII boundary');

    is(runperl(prog => q{
        my $a = q{a} x 254;
        my $pat = $a.q{ssb};
        my $rx = qr/$pat/i;
        print 0 + (($a.chr(0x1e9e).q{b}) =~ $rx);
    }, stderr => 1), $simple_i ? 0 : 1,
       'a literal length limit cannot split a multi-character fold');

    is(runperl(prog => q{
        for my $n (250..255) {
            my $prefix = q{z} x $n;
            my $greek = chr(0x3b9).chr(0x308).chr(0x301);
            my $ffi = q{ff\N{U+69}};
            print 0 + (($prefix.chr(0x390)) =~ /^$prefix$greek$/iu),
                  0 + (($prefix.chr(0xfb03)) =~ /^$prefix$ffi$/iu);
        }
    }, stderr => 1), ($simple_i ? '00' : '11') x 6,
       'split folded literals before a three-character fold');

    is(runperl(prog => q{
        my $rx = qr/\0\n\t\r\f\a\e/;
        my $s = qq{\0\n\t\r\f\a\e};
        print q{ok} if re::_is_nurex($rx) && $s =~ $rx;
    }, stderr => 1), 'ok', 'literal escapes include embedded null bytes');

    is(runperl(prog => q{
        my $rx = qr/^(\x{100})\o{400}\400\1$/;
        print q{ok} if re::_is_nurex($rx) && (chr(256) x 4) =~ $rx
                    && (chr(256) x 3) !~ $rx;
    }, stderr => 1), 'ok', 'wide numeric escapes and a numbered backreference');

    is(runperl(prog => q{
        my $rx = qr/(?<=\x{100})\x{101}+/;
        my $s = chr(256).(chr(257) x 2);
        print $-[0], q{ }, $+[0] if $s =~ $rx;
    }, stderr => 1), '1 3', 'wide escapes count characters in lookbehind and repeats');

    is(runperl(prog => q{
        my $rx = qr/(?iu:\x{100}+)b/;
        print q{ok} if re::_is_nurex($rx)
                    && (chr(0x101).chr(0x100).q{b}) =~ $rx && $-[0] == 0;
    }, stderr => 1), 'ok', 'fold a repeated wide numeric escape');

    {
        local $ENV{LC_ALL} = 'C';
        is(runperl(prog => q{
            use warnings;
            my $rx = qr/(?il)\x{100}|\x{fe}/;
            my $s = chr(254);
            print 0 + ($s =~ $rx);
            utf8::upgrade($s);
            print 0 + ($s =~ $rx);
        }, stderr => 1), '11', 'a wide fold can fail without a locale warning');
    }

    is(runperl(prog => q{
        my $s = chr(0x100).q{A};
        my $p = q{[a\N{ U+0100 }]\N{LATIN CAPITAL LETTER A}};
        my $rx = qr/$p/;
        print q{ok} if re::_is_nurex($rx) && $s =~ $rx;
    }, stderr => 1), 'ok', 'resolve named characters in dynamic patterns');

    is(runperl(prog => q{
        my $p = q{^(\N{ U+61.62 }+)$};
        my $rx = qr/$p/i;
        print $1 if q{abAB} =~ $rx;
        print q{bad} if q{abb} =~ $rx;
    }, stderr => 1), 'abAB', 'repeat a named sequence as one atom');

    is(runperl(prog => q{
        my $p = q{[a\N{U+61.62}\N{U+61.62.63}]};
        my $rx = qr/$p/;
        print $& if q{abc} =~ $rx;
        print $& if q{ab} =~ $rx;
        print $& if q{a} =~ $rx;
    }, stderr => 1), 'abcaba', 'try longer named sequences before shorter class arms');

    is(runperl(prog => q{
        my $p = q{\N{U+BEEF.BEAD}};
        print q{ok} if (chr(0xbeef) . chr(0xbead)) =~ /$p/;
    }, stderr => 1), 'ok', 'match both wide characters in a named sequence');

    is(runperl(prog => q{
        my $s = chr(0xc9);
        for my $p (q{\x{e9}\N{U+41}*}, q{\x{e9}\N{U+41.42}*}) {
            print $s =~ /$p/i ? q{y} : q{n};
        }
    }, stderr => 1), q{yy},
       q{a named sequence selects Unicode rules like a single name});

    is(runperl(prog => q{
        use lib q{lib};
        use Cname;
        my $rx = qr/^a\N{EMPTY-STR}[\N{foo}Z]$/;
        print 0 + ($_ =~ $rx) for qw(afoo aZ af);
    }, stderr => 1), '110', 'a name can supply an empty atom or a class alternative');

    is(runperl(prog => q{
        my $s = q{a}.chr(0xe1);
        print q{ok} if $s =~ /\N{U+41}\x{c1}/i && $s =~ /[\N{U+41}\x{c1}]\z/i;
    }, stderr => 1), 'ok', 'an ASCII named character forces Unicode folding');

    like(runperl(prog => q{
        my $p = q{[\N{U+4AG3}]};
        qr/$p/;
    }, stderr => 1), qr/Invalid hexadecimal number/,
        'diagnose an invalid named code point in a bracketed class');

    is(runperl(prog => q{
        my $wide = chr(0x1f341);
        my $rx = qr/^a($wide+)b$/;
        my $s = q{a}.($wide x 3).q{b};
        print $-[1], q{ }, $+[1] if re::_is_nurex($rx) && $s =~ $rx;
    }, stderr => 1), '1 4', 'quantify one wide character and capture its offsets');

    is(runperl(prog => q{
        my $p = chr(0xe9);
        utf8::upgrade($p);
        my $rx = qr/$p/i;
        print q{ok} if re::_is_nurex($rx) && chr(0xc9) =~ $rx;
    }, stderr => 1), 'ok', 'an upgraded pattern folds a Latin-1 byte subject');

    is(runperl(prog => q{
        my $s = chr(0xfb03);
        print 0 + ($s =~ /^(?:f)(?:f)i$/ui), 0 + ($s =~ /^(f)fi$/ui);
    }, stderr => 1), $simple_i ? '00' : '10',
       'a capture interrupts a three-character fold');

    is(runperl(prog => q{
        my $s = chr(0xdf);
        print 0 + ($s =~ /^(?:s)+s$/ui), 0 + ($s =~ /^s(?=s)s$/ui),
              0 + ($s =~ /^(?:s)s$/aai), 0 + ($s =~ /^s(?-i:s)$/ui);
    }, stderr => 1), $simple_i ? '0000' : '1000',
       'a repeat joins, assertions and incompatible folds do not');

    is(runperl(prog => q{
        my $rx = qr/^s\xDF$/ui;
        print 0 + re::_is_nurex($rx), 0 + ((chr(0xdf).q{s}) =~ $rx),
              0 + (q{sss} =~ $rx);
    }, stderr => 1), $simple_i ? '100' : '111',
       'a fold can straddle a literal and a numeric escape');

    is(runperl(prog => q{
        my $s = q{ss};
        print 0 + ($s =~ /\xdf/i);
        utf8::upgrade($s);
        print 0 + ($s =~ /\xdf/i);
        print 0 + ($s =~ /\xdf/aai);
    }, stderr => 1), $simple_i ? '000' : '010',
       'sharp s respects dependent and restricted folding');

    is(runperl(prog => q{
        print 0 + (q{sshbase} =~ /(?<=\xdf)hbase/ui),
              0 + (chr(0xdf) =~ /\x{17f}\x{17f}/ui), 0 + (q{ff} =~ /\x{fb00}/ui);
    }, stderr => 1), $simple_i ? '000' : '111',
       'folded escapes can contract or expand in the subject');

    is(runperl(prog => q{
        my $rx = qr/(?<=\xdf)x/di;
        my $s = q{ssx};
        print 0 + ($s =~ $rx);
        utf8::upgrade($s);
        print 0 + ($s =~ $rx);
        print 0 + ((chr(0xdf).q{x}) =~ $rx);
    }, stderr => 1), $simple_i ? '001' : '011',
       'dependent sharp s in lookbehind can span two characters');

    is(runperl(prog => q{
        my $rx = qr/(?<=\xdf)x/aai;
        my $s = chr(0x17f) x 2 . q{x};
        print 0 + ($s =~ $rx);
        print 0 + (q{ssx} =~ $rx);
        print 0 + ((chr(0xdf).q{x}) =~ $rx);
    }, stderr => 1), $simple_i ? '001' : '101',
       'restricted sharp s can span two non-ASCII letters');

    is(runperl(prog => q{
        my $s = q{s} x 254 . q{x};
        utf8::upgrade($s);
        print $s =~ /(?<=\xdf{127})x/di ? $-[0] : q{miss};
    }, stderr => 1), $simple_i ? 'miss' : '254',
       '127 sharp s characters can span 254 positions');

    like(runperl(prog => q{
        my $rx = qr/(?<=\xdf{128})x/aai;
        print q{hit} if ((chr(0xdf) x 128).q{x}) =~ $rx;
    }, stderr => 1),
         $simple_i ? qr/\Ahit\z/ : qr/Lookbehind longer than 255/,
         'lookbehind width of 128 restricted folds');

    is(runperl(prog => q{
        use lib q{lib};
        use Cname;
        my $rx = eval join chr(39), q{qr}, q{^(?(?=\N{LONG-STR})A|B)}, q{};
        die $@ if $@;
        print 0 + ($_ =~ $rx) for q{A} x 255, q{B}, q{A};
    }, stderr => 1), '110', 'a name can grow the tree inside a conditional test');

    {
        is(runperl(prog => q{
            for my $rx (qr/\xc0+\pL/i, qr/^(?:\xc9T)+\x{100}?z/i, qr/\xc5{2}\p{Lu}/i,
                        qr/\xc0\pL/i, qr/\xc0?\pL\z/i) {
                print 0 + ($_ =~ $rx) for chr(0xe0).q{b}, chr(0xc0).q{B}, chr(0xe9).q{tz},
                                          chr(0xe5) x 2 . q{A}, chr(0xc0).chr(0xe0).q{b};
                print q{ };
            }
        }, stderr => 1), '11001 00100 00010 11001 11111 ',
           'a repeated Latin-1 capital matches both cases under Unicode rules');
    }
    is(runperl(prog => q{
        use warnings;
        for my $cp (0xD800, 0xDFFF, 0xFDD0, 0x10FFFF, 0x110000) {
            my $point = sprintf q{\x{%X}}, $cp;
            for my $pat ($point, $point.q{\x{100}}, q{\x{100}}.$point) {
                my @rx = (qr/$pat/, qr/$pat/i, qr/$pat/ii);
                {
                    no warnings q{experimental::re_strict};
                    use re q{strict};
                    my $strict = qr/$pat/ii;
                }
            }
        }
        print q{ok};
    }, stderr => 1), 'ok', 'fold analysis of unmapped literals is silent');

}

done_testing();
