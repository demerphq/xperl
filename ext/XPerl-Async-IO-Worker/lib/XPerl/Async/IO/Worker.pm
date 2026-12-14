package XPerl::Async::IO::Worker;
use v5.40;
our $VERSION = '0.10';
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

The disk and DNS services, and async files, run their jobs on libuv's
process-wide thread pool when L<XPerl::Async::IO::UV> was loaded before
the disk service started, and on a thread of their own otherwise. Each
interpreter keeps a queue per service and runs at most half the pool's
threads at once for disk work and a quarter for lookups, and at least one
of each. Async files keep a notification pipe each but no thread, and
their operations share the disk service's queue and share. A job that
finishes after its interpreter has gone frees what it owns.
C<_debug_state> and C<_file_info> report the mode, C<_prefer_thread> lets
tests select the thread before the first request, and C<_file_hold>
blocks a file's next operation for tests.

=cut
