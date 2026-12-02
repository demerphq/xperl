package XPerl::Async::IO::Worker;
use v5.40;
our $VERSION = '0.09';
require XSLoader;
XSLoader::load(__PACKAGE__, $VERSION);
1;

=head1 NAME

XPerl::Async::IO::Worker - private native completion service for XPerl I/O

=head1 DESCRIPTION

This extension supplies native nonblocking PerlIO bindings for L<XPerl::Async::IO>
and completion services for L<XPerl::Async::IO::Disk> and L<XPerl::Async::IO::DNS>.
The PerlIO bindings run on the calling interpreter thread without starting
a native worker.
Its entry points, request codes and completion records are not a public API.
Each interpreter owns its service. Native threads receive C-owned data and
return results through a notification pipe, without calling Perl.

=cut
