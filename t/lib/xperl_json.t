#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;

my $backend = eval { require Cpanel::JSON::XS; 1 }
    ? 'Cpanel::JSON::XS' : 'JSON::PP';

my @cases = (
    [
        'constructor and method chaining',
        q{use XPerl::JSON;
          my $json = XPerl::JSON->new->canonical;
          print ref($json), ' ', $json->encode({b => 2, a => 1});},
        'XPerl::JSON {"a":1,"b":2}',
    ],
    [
        'subclassing',
        q{use XPerl::JSON;
          package MyJSON { our @ISA = ('XPerl::JSON') }
          my $json = MyJSON->new;
          print ref($json), ' ', $json->isa('XPerl::JSON'), ' ',
              $json->decode('[42]')->[0];},
        'MyJSON 1 42',
    ],
    [
        'UTF-8 functions and character string methods',
        q{use XPerl::JSON;
          my $text = "\x{263a}";
          my $bytes = encode_json([$text]);
          my $chars = XPerl::JSON->new->encode([$text]);
          my $expected = qq{["$text"]};
          utf8::encode($expected);
          print $bytes eq $expected ? 1 : 0,
              ' ', utf8::is_utf8($bytes) ? 1 : 0,
              ' ', decode_json($bytes)->[0] eq $text ? 1 : 0,
              ' ', $chars eq qq{["$text"]} ? 1 : 0;},
        '1 0 1 1',
    ],
    [
        'scalar values and null',
        q{use XPerl::JSON;
          print encode_json(42), ' ', decode_json('42'), ' ',
              encode_json(undef), ' ', defined decode_json('null') ? 1 : 0;},
        '42 42 null 0',
    ],
    [
        'native and decoded booleans',
        q{use XPerl::JSON qw(encode_json decode_json true false is_bool);
          my $values = decode_json('[true,false]');
          print encode_json([true, false]), ' ',
              join('', map { is_bool($_) ? 1 : 0 } true, false, @$values),
              ' ', join('', map { is_bool($_) ? 1 : 0 } 0, 1, 'true', undef);},
        '[true,false] 1111 0000',
    ],
    [
        'unblessed decoded booleans',
        q{use XPerl::JSON;
          my $json = XPerl::JSON->new->unblessed_bool;
          my $values = $json->decode('[false,true]');
          print ref($values->[0]) || 'scalar', ' ',
              ref($values->[1]) || 'scalar', ' ',
              $values->[0] ? 1 : 0, ' ', $values->[1] ? 1 : 0;},
        'scalar scalar 0 1',
    ],
    [
        'incremental parsing',
        q{use XPerl::JSON;
          my $json = XPerl::JSON->new;
          $json->incr_parse('[1,');
          my $data = $json->incr_parse('2]');
          print join(' ', @$data);},
        '1 2',
    ],
    [
        'codec settings do not affect functions',
        q{use XPerl::JSON;
          my $json = XPerl::JSON->new->pretty->allow_nonref(0);
          eval { $json->encode(42) };
          print $@ ? 1 : 0, ' ', encode_json(42), ' ', decode_json('42');},
        '1 42 42',
    ],
    [
        'malformed input fails and the codec remains usable',
        q{use XPerl::JSON;
          eval { decode_json('[broken') };
          print $@ ? 1 : 0, ' ', decode_json('[7]')->[0];},
        '1 7',
    ],
    [
        'suppress imports',
        q{use XPerl::JSON ();
          print defined(&encode_json) ? 1 : 0, ' ',
              XPerl::JSON::encode_json([1]);},
        '0 [1]',
    ],
);

for my $mode ('auto', 'missing XS', 'unloadable XS', 'PP already loaded') {
    my $setup = '';
    my $expected_backend = $backend;
    if ($mode eq 'missing XS') {
        $expected_backend = 'JSON::PP';
        $setup = q{BEGIN {
            unshift @INC, sub {
                die "Can't locate Cpanel/JSON/XS.pm\n"
                    if $_[1] eq 'Cpanel/JSON/XS.pm';
                return;
            };
        }};
    }
    elsif ($mode eq 'unloadable XS') {
        $expected_backend = 'JSON::PP';
        $setup = q{BEGIN {
            require XSLoader;
            my $load = \&XSLoader::load;
            no warnings 'redefine';
            *XSLoader::load = sub {
                die "XS object version does not match\n"
                    if $_[0] eq 'Cpanel::JSON::XS';
                goto &$load;
            };
        }};
    }
    elsif ($mode eq 'PP already loaded') {
        $setup = "use JSON::PP ();\n";
    }

    fresh_perl_is($setup . q{use XPerl::JSON;
        print XPerl::JSON->isa('} . $expected_backend . q{') ? 'ok' : 'wrong';},
        'ok', {}, "$mode: backend selection");

    for my $case (@cases) {
        my ($name, $program, $expected) = @$case;
        fresh_perl_is($setup . $program, $expected, {}, "$mode: $name");
    }
}

done_testing();
