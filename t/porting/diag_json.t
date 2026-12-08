#!./perl

# Diag::Translation::read_json() decodes with Cpanel::JSON::XS when it is
# available and with JSON::PP otherwise. The translation tools must see the
# same data either way, so decode every JSON file in the distribution with
# both and compare the results, down to how each scalar is stored.

BEGIN {
    @INC = -f './TestInit.pm' ? ('.') : ('..');
}
use TestInit qw(T);
use strict;
use warnings;
use B            ();
use Scalar::Util qw(blessed reftype);
require './t/test.pl';
require './regen/diag_lib.pm';
require './regen/diag_translate.pm';

skip_all('Cpanel::JSON::XS is not available')
  if !eval { require Cpanel::JSON::XS; 1 };

my $fast = Diag::Translation::json_decoder();
my $pp   = Diag::Translation::json();
is( ref $fast, 'Cpanel::JSON::XS', 'read_json decodes with Cpanel::JSON::XS when it loads' );

# Describe a decoded value with each scalar's stored kinds, so an integer and
# a numeric string, or a byte and a character string, do not compare equal.
sub shape {
    my ($value) = @_;
    no warnings 'recursion';
    return 'null' if !defined $value;
    if ( ref $value ) {
        return blessed($value) . ':' . ( $value ? 'true' : 'false' ) if blessed $value;
        return '[' . join( ',', map { shape($_) } @$value ) . ']' if reftype $value eq 'ARRAY';
        return '{' . join( ',', map { "$_:" . shape( $value->{$_} ) } sort keys %$value ) . '}';
    }
    my $flags = B::svref_2object( \$value )->FLAGS;
    my $kinds = join '',
      ( $flags & B::SVf_IOK  ? 'I' : '' ),
      ( $flags & B::SVf_NOK  ? 'N' : '' ),
      ( $flags & B::SVf_POK  ? 'P' : '' ),
      ( $flags & B::SVf_UTF8 ? 'U' : '' );
    return "$kinds:$value";
}

sub decode_shape {
    my ( $decoder, $bytes ) = @_;
    my $value = eval { $decoder->decode($bytes) };
    return defined $@ && length $@ ? 'error' : shape($value);
}

# Values the translation files hold: booleans, integers and non-ASCII text.
my $sample = qq({"version":1,"reviewed":true,"pending":false,"none":null,)
  . qq("count":-12,"ratio":1.5,"big":12345678901234567890,"text":"caf\xc3\xa9",)
  . qq("escaped":"tab\\t\\u00e9\\ud83d\\ude00","list":[0,"0",[]]});
is( decode_shape( $fast, $sample ), decode_shape( $pp, $sample ),
    'both decoders store booleans, numbers and strings alike' );

open my $manifest, '<', 'MANIFEST' or die "Cannot read MANIFEST: $!\n";
my @files = grep { /\.json\z/ } map { /^(\S+)/ ? $1 : () } <$manifest>;
close $manifest or die "Cannot close MANIFEST: $!\n";

# Cpanel::JSON::XS's own conformance fixtures probe lone surrogates, code
# points past Unicode and UTF-16 or UTF-32 input, where the two decoders
# disagree by design. The translation tools only read JSON that JSON::PP
# wrote, which never contains those.
@files = grep { !m{\Acpan/Cpanel-JSON-XS/t/} } @files;
ok( ( grep { $_ eq 'regen/diag_translation_provenance.json' } @files ),
    'the translation provenance file is among the files compared' );

# Some files are deliberately invalid test fixtures. The decoders word their
# errors differently, so only require that both reject them.
for my $file (@files) {
    open my $in, '<:raw', $file or die "Cannot read $file: $!\n";
    my $bytes = do { local $/; <$in> };
    close $in or die "Cannot close $file: $!\n";
    is( decode_shape( $fast, $bytes ), decode_shape( $pp, $bytes ), "$file decodes alike" );
}

done_testing();
