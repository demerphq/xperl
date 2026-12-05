package PerlIO::encoding;

use strict;
our $VERSION = '0.35';
our $DEBUG = 0;
$DEBUG and warn __PACKAGE__, " called by ", join(", ", caller), "\n";

#
# Equivalent of this is done in encoding.xs - do not uncomment.
#
# use Encode ();

require XSLoader;
XSLoader::load();

our $fallback = Encode::PERLQQ()|Encode::WARN_ON_ERR()|Encode::ONLY_PRAGMA_WARNINGS();

1;
__END__

=head1 NAME

PerlIO::encoding - encoding layer

=head1 SYNOPSIS

  use PerlIO::encoding;

  open($f, "<:encoding(foo)", "infoo");
  open($f, ">:encoding(bar)", "outbar");

  use Encode qw(:fallbacks);
  $PerlIO::encoding::fallback = FB_PERLQQ;

=head1 DESCRIPTION

This PerlIO layer opens a filehandle with a transparent encoding filter.

On input, it converts the bytes expected to be in the specified
character set and encoding to Perl string data (Unicode and
Perl's internal Unicode encoding, UTF-8).  On output, it converts
Perl string data into the specified character set and encoding.

When the layer is pushed, the current value of C<$PerlIO::encoding::fallback>
is saved and used as the CHECK argument when calling the Encode methods
encode() and decode().

=head2 Native nonblocking operations

The experimental C<PerlIO_nbio_*> interface supports Encode's native
codecs: the built-in UTF-8 codecs, the table-driven single-byte and
multibyte codecs such as ISO-8859-1, cp1252 and Shift_JIS, and the UTF-16
and UTF-32 codecs. Each keeps an incomplete character for the next read.
Codecs written in Perl, codecs that need whole lines, and native codecs
whose encode or decode method has been replaced are rejected before
nonblocking transfer. See L<perliol/Experimental nonblocking operations>.

Input that ends inside a character is an error for the table-driven and
UTF-16 and UTF-32 codecs, as it is for ordinary reads. The UTF-8 codecs
apply the configured fallback to it instead.

Native finish applies the configured fallback to any incomplete internal
UTF-8 input and retains the resulting output across retries. A rejecting
fallback fails finish. Ordinary flush continues to retain incomplete input
for a later write. Once finish starts, native writes cannot append input.

C<PerlIO::encoding::NbioUTF8> is an implementation class used for temporary
codec state during native reads. Its C<renewed> method is a native shim, so
the decoder's partial-input behavior is controlled by the explicit check
flags. It does not own the stream. Direct use is unsupported, the interface
is unstable, and there are no backward-compatibility guarantees.

=head1 SEE ALSO

L<open>, L<Encode>, L<perlfunc/binmode>, L<perluniintro>

=cut
