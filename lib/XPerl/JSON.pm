package XPerl::JSON;

use v5.36;
no warnings 'experimental::builtin';
use Exporter 'import';

our $VERSION = '0.01';
our @ISA;

BEGIN {
    local $@;
    if (eval { require Cpanel::JSON::XS; 1 }) {
        @ISA = ('Cpanel::JSON::XS');
    }
    else {
        require JSON::PP;
        @ISA = ('JSON::PP');
    }
}

our @EXPORT = qw(encode_json decode_json);
our @EXPORT_OK = qw(true false is_bool);

my $backend_is_bool = $ISA[0]->can('is_bool');

# The JSON::PP fallback covers the options the two backends share. Enabling
# an option only Cpanel::JSON::XS has would silently change the output, so
# it fails instead. Turning one off, and reading it, are harmless.
if ($ISA[0] eq 'JSON::PP') {
    for my $option (qw(allow_stringify binary dupkeys_as_arrayref
                       require_types stringify_infnan type_all_string)) {
        no strict 'refs';

        *$option = sub ($self, $enable = 1) {
            die XPerl::Exception->_from_code('ERROR_JSON_BACKEND_OPTION',
                option => $option, backend => 'Cpanel::JSON::XS')
                if $enable;
            return $self;
        };

        *{"get_$option"} = sub ($self) { return $option eq 'stringify_infnan' ? 0 : '' };
    }
}

sub encode_json ($value) {
    state $json = __PACKAGE__->new->utf8;
    return $json->encode($value);
}

sub decode_json ($text) {
    state $json = __PACKAGE__->new->utf8;
    return $json->decode($text);
}

sub true () { !!1 }
sub false () { !!0 }

sub is_bool ($value) {
    return builtin::is_bool($value) || $backend_is_bool->($value);
}

1;

__END__

=head1 NAME

XPerl::JSON - JSON encoding with an optional XS backend

=head1 SYNOPSIS

    use XPerl::JSON;

    my $bytes = encode_json({message => 'hello'});
    my $data = decode_json($bytes);

    my $json = XPerl::JSON->new->canonical->pretty;
    my $text = $json->encode($data);

=head1 DESCRIPTION

XPerl::JSON uses L<Cpanel::JSON::XS> when it can be loaded and falls back
to L<JSON::PP> otherwise. The backend is selected once, when you load
XPerl::JSON. No additional CPAN modules are required.

This API is experimental and may change.

=head2 Objects

C<XPerl::JSON-E<gt>new> creates an XPerl::JSON object that inherits the
selected backend's methods. Configure it with chained method calls such
as C<utf8>, C<canonical>, C<pretty>, C<allow_nonref>, C<max_depth> and
C<max_size>. Use C<encode> and C<decode> to convert values. You can subclass
XPerl::JSON.

The bundled copies of the two backends are patched to behave alike for
the options they share. They give the same values and the same error
messages and offsets, reject duplicate object keys unless
C<allow_dupkeys> or C<relaxed> is set, and in relaxed mode accept C<#>,
C<//> and C</* */> comments. Integral floating point values encode with a
fraction, such as C<3.0>, and infinities and NaN encode as C<null>.

The JSON::PP fallback supports only those shared options. Enabling one of
the options only Cpanel::JSON::XS provides (C<allow_stringify>, C<binary>,
C<dupkeys_as_arrayref>, C<require_types>, C<stringify_infnan> and
C<type_all_string>) fails with an C<ERROR_JSON_BACKEND_OPTION> diagnostic.
Decoding errors are the backends' own message strings. XPerl::JSON does
not translate them.

By default, object methods read and write character strings. Enable C<utf8>
to read and write UTF-8 bytes. Both backends accept top-level scalar values
by default. Use C<allow_nonref(0)> to restrict a codec to arrays and objects.

=head2 Functions

C<encode_json($value)> and C<decode_json($bytes)> are exported by default.
They write and read UTF-8 bytes and accept top-level scalar values. Their
codecs are independent of any objects you create. Use C<use XPerl::JSON ()>
to load the module without importing functions.

C<true>, C<false> and C<is_bool> can be imported explicitly:

    use XPerl::JSON qw(encode_json decode_json true false is_bool);

    my $bytes = encode_json({enabled => true, stopped => false});
    my $data = decode_json($bytes);
    say 'boolean' if is_bool($data->{enabled});

C<true> and C<false> return native Perl booleans. C<is_bool($value)>
recognizes native booleans and the selected backend's boolean objects.
Decoding uses the backend's default boolean representation. Use the
C<unblessed_bool> object method to decode booleans as unblessed values.

=head1 SEE ALSO

L<Cpanel::JSON::XS>, L<JSON::PP>,
L<JSON::MaybeXS|https://metacpan.org/pod/JSON::MaybeXS>,
L<JSON|https://metacpan.org/pod/JSON>

=cut
