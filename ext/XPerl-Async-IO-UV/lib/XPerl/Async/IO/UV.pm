package XPerl::Async::IO::UV;
use v5.40;
use Exporter 'import';
our $VERSION = '0.01';
our @EXPORT_OK = qw(
    _handle_valid
    _next_id _publish_read _adopt _submit _release _withdraw _watch _has_service _usable
    _pump_unless_writing _wait_events
    _observe_write _pending _pump _ready _events _stats _close _reset
    _test_pause_owner_exit _test_owner_exit_state _test_release_owner_exit
);
require XSLoader;
XSLoader::load(__PACKAGE__, $VERSION);
1;

=head1 NAME

XPerl::Async::IO::UV - native event service for the XPerl libuv backend

=head1 DESCRIPTION

This extension builds the bundled libuv and supplies the native service for
L<XPerl::Task::Backend::Libuv>.

This documentation is for debugging. Direct use is unsupported. The
interface is unstable and has no backward-compatibility guarantees.

The native backend supports Linux dynamic-extension builds and 64-bit
MSVC builds on Windows. Other configurations load an unavailable stub
without a system-libuv dependency. C<_available> reports whether this
build supplies the backend. C<_process_available> reports whether it can
also capture child processes, which Windows builds cannot yet do.

=head1 OWNERSHIP

The service owns an explicit native loop for one interpreter on one OS
thread. It survives separate task-driver runs so cancelled requests can
retire later. Native callbacks record completion information. The task
driver decides which Perl tasks to run after the loop returns.

Native requests and their buffers can outlive logical task cancellation.
The service releases them after the required completion and close callbacks.
Interpreter shutdown and owner-thread exit coordinate final native cleanup.
The service is not transferred when an interpreter is cloned or forked.

=head1 DEBUGGING PROBES

C<_libuv_version> reports the bundled library version. The Perl module's
C<$VERSION> identifies the extension, rather than the upstream library.

C<_usable> checks whether the current context can use the backend.
C<_has_service> checks for an existing usable service without creating one.
Check availability before calling native entry points on an unsupported
build.

C<_stats> reports request counts, active work, retained output, buffered
input, retirement, readiness-watch storage and retained stream owners.
Its layout is private.
It initializes a service if needed, so check C<_has_service> first when
inspecting an idle interpreter.

C<_handle_valid> checks a saved handle identity without constructing a full
C<stat> result list. It returns an undefined value when the Perl validator
must handle callbacks, unusual layers or identity values. The checked path
preserves the file-test cache updates of C<stat(handle)>.

C<_events> snapshots current observations without acknowledging them.
C<_pump> advances the native loop and can execute queued writes. The driver
supplies SIGPIPE protection around those writes, so calling C<_pump>
directly is not a passive inspection operation.

C<_reset> closes the interpreter's native service and requires that no
task-driver run is active.

=cut
