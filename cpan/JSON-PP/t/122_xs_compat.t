# Behaviour that JSON::PP shares with Cpanel::JSON::XS, so that code can
# switch between the two without seeing different values or errors.

use strict;
use warnings;
use Test::More;

BEGIN { $ENV{PERL_JSON_BACKEND} = 0; }

use JSON::PP;

my $json = JSON::PP->new->allow_nonref;

sub decode_error {
    my ($coder, $text) = @_;
    return eval { $coder->decode($text); 1 } ? '' : $@ =~ s/ at \S+ line \d+\.\n\z//r;
}

# Numbers

is($json->encode(3.0),          '3.0',  'an integral float keeps its fraction');
is($json->encode(-(0.0)),       '-0.0', 'negative zero keeps its sign');
is($json->encode(3),            '3',    'an integer has no fraction');
is($json->encode(1e15),         '1e+15', 'an exponent form is kept');
is($json->encode(9**9**9),      'null', 'Inf encodes as null');
is($json->encode(-sin(9**9**9)), 'null', 'NaN encodes as null');
is($json->encode($json->decode('1e5')), '100000.0', 'an exponent decodes as a float');
is($json->encode($json->decode('2.0')), '2.0',      'a fraction decodes as a float');
is($json->encode($json->decode('2')),   '2',        'an integer decodes as an integer');

# Byte order mark

is_deeply($json->decode("\x{feff}[1]"), [1], 'a leading BOM is skipped');
is_deeply(JSON::PP->new->utf8->decode("\xEF\xBB\xBF[1]"), [1],
    'a leading UTF-8 BOM is skipped in utf8 mode');

# Duplicate keys

is(decode_error($json, '{"a":1,"a":2}'),
    'Duplicate keys not allowed, at character offset 8 (before "a":2}")',
    'duplicate keys are rejected at the second key');
is_deeply(JSON::PP->new->allow_dupkeys->decode('{"a":1,"a":2}'), {a => 2},
    'allow_dupkeys keeps the last value');
is_deeply(JSON::PP->new->relaxed->decode('{"a":1,"a":2}'), {a => 2},
    'relaxed allows duplicate keys');

# Relaxed mode also allows bare and single-quoted keys, and turning it off
# turns them off again.

my $relaxed = JSON::PP->new->relaxed;
is_deeply($relaxed->decode(q({a:1,'b':2})), {a => 1, b => 2}, 'relaxed keys');
ok($relaxed->get_allow_barekey && $relaxed->get_allow_singlequote
    && $relaxed->get_allow_dupkeys, 'relaxed enables the key options');
$relaxed->relaxed(0);
ok(!$relaxed->get_allow_barekey && !$relaxed->get_allow_singlequote
    && !$relaxed->get_allow_dupkeys, 'relaxed(0) disables them');

# Comments in relaxed mode

my $loose = JSON::PP->new->relaxed;
is_deeply($loose->decode("[1, // two\n 2, /* three */ 3]"), [1, 2, 3], 'C and C++ comments');
is(decode_error($loose, '[1/*2]'),
    ', or ] expected while parsing array, at character offset 2 (before "/*2]")',
    'an unterminated comment is reported where it starts');

# Errors give the same text and offset as Cpanel::JSON::XS

my @errors = (
    ['',            'malformed JSON string, neither tag, array, object, number, string or atom, at character offset 0'],
    ['[',           'malformed JSON string, neither tag, array, object, number, string or atom, at character offset 1'],
    ['{',           q('"' expected, at character offset 1)],
    ['{a:1}',       q('"' expected, at character offset 1 (before "a:1}"))],
    ['{"a":1,}',    q('"' expected, at character offset 7 (before "}"))],
    ['[1,]',        'malformed JSON string, neither tag, array, object, number, string or atom, at character offset 3 (before "]")'],
    ['[1 2]',       ', or ] expected while parsing array, at character offset 3 (before "2]")'],
    ['[01]',        'malformed number (leading zero must not be followed by another digit), at character offset 2 (before "1]")'],
    ['[tru]',       q('true' expected, at character offset 1 (before "tru]"))],
    ['[fals]',      q('false' expected, at character offset 1 (before "fals]"))],
    ['[1] x',       'garbage after JSON object, at character offset 4 (before "x")'],
    ['"\x"',        'illegal hex character in non-binary string, at character offset 2 (before "x"")'],
    ['"\q"',        'illegal backslash escape sequence in string, at character offset 1 (before "\\\\q"")'],
    ['"\u12"',      'exactly four hexadecimal digits expected, at character offset 3 (before "12"")'],
    ['["\ud800"]',  'missing low surrogate character in surrogate pair, at character offset 8 (before ""]")'],
    ['["\udc00"]',  'missing high surrogate character in surrogate pair, at character offset 8 (before ""]")'],
    ["[\"\x01\"]",  'invalid character 0x1 encountered while parsing JSON string, at character offset 2 (before "\x{1}"]")'],
    ['"abc',        'unexpected end of string while parsing JSON string, at character offset 4'],
);
for my $case (@errors) {
    my ($text, $expected) = @$case;
    is(decode_error($json, $text), $expected, "error for '$text'");
}

is(decode_error(JSON::PP->new->max_depth(2), '[[[1]]]'),
    'json text or perl structure exceeds maximum nesting level (max_depth set too low?), at character offset 3 (before "1]]]")',
    'nesting error points past the bracket');

# Offsets count characters, and bytes in utf8 mode.

is(decode_error($json, qq(["\x{e9}",x])),
    'malformed JSON string, neither tag, array, object, number, string or atom, at character offset 5 (before "x]")',
    'offsets count characters');
is(decode_error(JSON::PP->new->utf8, qq(["\xC3\xA9",x])),
    'malformed JSON string, neither tag, array, object, number, string or atom, at character offset 6 (before "x]")',
    'offsets count bytes in utf8 mode');
is(decode_error(JSON::PP->new->utf8, qq(["a",x\xC3\xA9])),
    qq(malformed JSON string, neither tag, array, object, number, string or atom, at character offset 5 (before "x\\x{e9}]")),
    'utf8 mode shows the context as characters');

done_testing;
