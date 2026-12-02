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
    [
        'both backends decode and encode alike',
        q{use XPerl::JSON;
          my $json = XPerl::JSON->new->allow_nonref;
          my @out = (
              $json->encode($json->decode('1e2')),
              $json->encode(-(0.0)),
              $json->encode(9**9**9),
              $json->decode("\x{feff}[4]")->[0],
              join(',', @{ XPerl::JSON->new->relaxed->decode(
                  "[1,/* two */2 // three\n,# four\n3,]") }),
          );
          print join '|', @out;},
        '100.0|-0.0|null|4|1,2,3',
    ],
    [
        'both backends report errors alike',
        q{use XPerl::JSON;
          my $json = XPerl::JSON->new;
          for my $text ('{"a":1,"a":2}', '[1 2]', "[\"\x01\"]") {
              eval { $json->decode($text) };
              print $@ =~ s/ at \S+ line \d+\.\n\z//r, "\n";
          }},
        join("\n",
            'Duplicate keys not allowed, at character offset 8 (before "a":2}")',
            ', or ] expected while parsing array, at character offset 3 (before "2]")',
            'invalid character 0x1 encountered while parsing JSON string, at character offset 2 (before "\x{1}"]")'),
    ],
);

my $missing_xs = q{BEGIN {
    unshift @INC, sub {
        die "Can't locate Cpanel/JSON/XS.pm\n"
            if $_[1] eq 'Cpanel/JSON/XS.pm';
        return;
    };
}};

for my $mode ('auto', 'missing XS', 'unloadable XS', 'PP already loaded') {
    my $setup = '';
    my $expected_backend = $backend;
    if ($mode eq 'missing XS') {
        $expected_backend = 'JSON::PP';
        $setup = $missing_xs;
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

# Under the JSON::PP fallback, enabling an option only the XS backend has
# fails with a catalog diagnostic. Turning it off and reading it still work.
fresh_perl_is($missing_xs . q{use XPerl::JSON;
    my $json = XPerl::JSON->new;
    print $json->get_binary ? 1 : 0, ' ', ref $json->binary(0), ' ';
    eval { $json->binary };
    my $diagnostic = ${^ERROR_OBJ}->find_diagnostic(
        'ERROR_JSON_BACKEND_OPTION', option => 'binary');
    print $diagnostic
        && $diagnostic->isa('XPerl::Diagnostic::Error::Unsupported::Feature')
        ? 1 : 0, ' ',
        $@ =~ /\AXPerl::JSON: binary needs the Cpanel::JSON::XS backend/ ? 1 : 0;},
    '0 XPerl::JSON 1 1', {}, 'XS-only options fail under JSON::PP');

done_testing();
