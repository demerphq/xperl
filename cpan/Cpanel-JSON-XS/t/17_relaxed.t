use Test::More $] < 5.008 ? (skip_all => "5.6") : (tests => 22);
use Cpanel::JSON::XS;

my $json = Cpanel::JSON::XS->new->relaxed;

is (encode_json ($json->decode (' [1,2, 3]')), '[1,2,3]');
is (encode_json ($json->decode ('[1,2, 4 , ]')), '[1,2,4]');
ok (!eval { $json->decode ('[1,2, 3,4,,]') });
ok (!eval { $json->decode ('[,1]') });

is (encode_json ($json->decode (' {"1":2}')), '{"1":2}' );
is (encode_json ($json->decode ('{"1":2,}')), '{"1":2}');
is (encode_json ($json->decode (q({'1':2}))), '{"1":2}'); # allow_singlequotes
is (encode_json ($json->decode ('{a:2}')),    '{"a":2}'); # allow_barekey
ok (!eval { $json->decode ('{,}') });

is (encode_json ($json->decode ("[1#,2\n ,2,#  ]  \n\t]")), '[1,2]');

is (encode_json ($json->decode ("[\"Hello\tWorld\"]")), '["Hello\tWorld"]');

is (encode_json ($json->decode ('{"a b":2}')),    '{"a b":2}'); # allow_barekey

is (encode_json ($json->decode ('["ha"] #ouch')), '["ha"]'); # allow comments

# C and C++ style comments, as JSON::PP accepts in relaxed mode
is (encode_json ($json->decode ("[1, // two\n 2]")), '[1,2]', '// comment');
is (encode_json ($json->decode ("[1,/* two */2]")), '[1,2]', '/* */ comment');
is (encode_json ($json->decode ("/**/[1/*\n*/]//end")), '[1]', 'comments around values');
is (encode_json ($json->decode ('{"a"/*x*/:/*y*/1}')), '{"a":1}', 'comments inside an object');
is (encode_json ($json->decode ("[1,/* * / **/2]")), '[1,2]', 'stars inside a block comment');

# A lone slash or an unterminated block comment is left for the parser
# to report where it starts.
ok (!eval { $json->decode ('[1/*2]') }, 'unterminated block comment');
like ($@, qr/^, or \] expected while parsing array, at character offset 2 /, '... is reported at the slash');
ok (!eval { $json->decode ('[1/]') }, 'lone slash');

# Comments are still errors without relaxed
ok (!eval { Cpanel::JSON::XS->new->decode ('[1/**/]') }, 'comments need relaxed');
