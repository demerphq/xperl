package XPerl::IO::Worker;
use v5.40;
our $VERSION = '0.04';
require XSLoader;
XSLoader::load(__PACKAGE__, $VERSION);
1;

=head1 NAME

XPerl::IO::Worker - private native completion service for XPerl I/O

=head1 DESCRIPTION

This extension supplies native nonblocking PerlIO bindings for L<XPerl::IO>
and completion services for L<XPerl::IO::Disk> and L<XPerl::IO::DNS>.
The PerlIO bindings run on the calling interpreter thread without starting
a native worker.
Its entry points, request codes and completion records are not a public API.
Each interpreter owns its service. Native threads receive C-owned data and
return results through a notification pipe, without calling Perl.

=cut
