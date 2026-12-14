package XPerl::Async::IO::Disk;
use v5.40;
use feature qw(async defer);
no warnings qw(experimental::builtin experimental::defer);
use XPerl::Async::IO::WorkerService ();
use XPerl::Async::IO ();
use XPerl::Task ();

our $VERSION = '0.01';
my @operation = ('', 'read_at', 'write_at', 'sync', 'stat', 'stat',
    'read_file', 'write_file', 'read_at', 'write_at', '', 'sync', '', 'read_dir');

sub _backend () { return XPerl::Async::IO::WorkerService->get(0) }

sub _path ($path) {
    die XPerl::Async::IO::_error('disk', 'An absolute pathname without NUL bytes is required')
        unless defined $path && !ref($path) && substr($path, 0, 1) eq '/' && index($path, "\0") < 0;
    utf8::encode($path) if utf8::is_utf8($path);
    die XPerl::Async::IO::_error('disk', 'A pathname is limited to one MiB') if length($path) > 1024 * 1024;
    return {path => $path};
}

sub _number ($value, $name) {
    die XPerl::Async::IO::_error('disk', "$name must be a nonnegative integer")
        unless defined $value && $value =~ /\A[0-9]+\z/ && $value <= (~0 >> 1);
    return 0 + $value;
}

sub _length ($length) {
    my $value = _number($length, 'Length');
    die XPerl::Async::IO::_error('disk', 'A request is limited to 64 MiB') if $value > 64 * 1024 * 1024;
    return $value;
}

sub read_at ($class, $source, $offset, $length, $timeout = undef) {
    _backend();
    my $snapshot = _path($source);
    return _request(8, $snapshot,
        _number($offset, 'Offset'), _length($length), undef, XPerl::Async::IO::_deadline($timeout), 0);
}

sub write_at ($class, $source, $offset, $bytes, $timeout = undef) {
    _backend();
    my $snapshot = _path($source);
    my $data = XPerl::Async::IO::_bytes($bytes);
    return _request(9, $snapshot,
        _number($offset, 'Offset'), _length(length($data)), $data, XPerl::Async::IO::_deadline($timeout), 0);
}

sub read_file ($class, $path, $maximum = 16 * 1024 * 1024, $timeout = undef) {
    _backend();
    return _request(6, _path($path), 0, _length($maximum), undef, XPerl::Async::IO::_deadline($timeout), 0);
}

sub write_file ($class, $path, $bytes, $timeout = undef, $mode = 0666) {
    _backend();
    my $data = XPerl::Async::IO::_bytes($bytes);
    my $permissions = _number($mode, 'Mode');
    die XPerl::Async::IO::_error('write_file', 'Mode must contain only permission bits') if $permissions > 07777;
    return _request(7, _path($path), 0, _length(length($data)), $data,
        XPerl::Async::IO::_deadline($timeout), $permissions);
}

sub read_dir ($class, $path, $max_entries = 4096, $max_bytes = 1024 * 1024, $timeout = undef) {
    _backend();
    my $entries = _number($max_entries, 'Entry limit');
    die XPerl::Async::IO::_error('read_dir', 'A directory request is limited to 65536 entries')
        if $entries > 65536;
    return _request(13, _path($path), $entries, _length($max_bytes), undef,
        XPerl::Async::IO::_deadline($timeout), 0);
}

sub sync ($class, $path, $timeout = undef) {
    _backend();
    return _request(11, _path($path), 0, 0, undef, XPerl::Async::IO::_deadline($timeout), 0);
}

sub stat ($class, $source, $timeout = undef) {
    _backend();
    my $snapshot = _path($source);
    return _request(5, $snapshot,
        0, 0, undef, XPerl::Async::IO::_deadline($timeout), 0);
}

async sub _request ($operation, $snapshot, $offset, $length, $bytes, $deadline, $mode) {
    my $service = _backend();
    my $request = $service->request($operation[$operation], $deadline,
        sub { XPerl::Async::IO::Worker::_submit_path(@_) },
        $operation, $snapshot->{path}, $offset, $length, $bytes, $mode);
    defer { $request->cancel unless $request->completed || $request->failed }
    my $row = await $request;
    return $row->[4] if $operation == 1 || $operation == 4 || $operation == 5
        || $operation == 6 || $operation == 8 || $operation == 13;
    return 1 if $operation == 11;
    return $row->[1];
}

1;

=head1 NAME

XPerl::Async::IO::Disk - experimental task-based file and directory I/O

=head1 SYNOPSIS

    use async;
    use XPerl::Async::IO::Disk;

    async sub copy_config($source, $destination) {
        my $bytes = await XPerl::Async::IO::Disk->read_file($source);
        await XPerl::Async::IO::Disk->write_file($destination, $bytes);
        await XPerl::Async::IO::Disk->sync($destination);
    }

    run(copy_config('/srv/config/source', '/srv/config/copy'));

=head1 DESCRIPTION

Disk operations return L<XPerl::Task> objects. Native threads perform
filesystem calls while the existing driver runs other tasks and watches for
completions. Where the libuv backend is built, they share libuv's
process-wide thread pool, and each interpreter runs at most half of its
threads at once, shared with its async files. Requests from one interpreter may then run concurrently and
complete in any order. Elsewhere a lazily created native worker per
interpreter runs them one at a time. Native threads never execute Perl or
use Perl values. A request owns its copied pathnames, bytes and descriptors
until its work has physically finished.

This is a prototype. It requires POSIX threads, positional I/O and a
monotonic clock. It does not require Perl's ithreads feature. On threaded
builds each interpreter starts its own service. Builds which unload native
extensions during interpreter destruction cannot use this backend.

All paths must be absolute. A request captures its pathname and write bytes
when requested, but opens the named file when its task runs. Absolute names
prevent another task's C<chdir> from redirecting queued work. Whole-file and
positional operations open and close their descriptors on the worker too.
There is no public borrowed-filehandle interface in this prototype.

File contents are bytes. Wide characters require explicit encoding before
writing. Tagged Unicode pathnames use UTF-8 on these POSIX systems, following
Perl's normal filename representation. Ordinary Perl I/O is unchanged.

=head1 OPERATIONS

All methods below return tasks. An optional timeout is a nonnegative number
of seconds, including fractions, measured from the request. Omit it or pass
undef to wait indefinitely.

=over 4

=item read_file($path, $maximum = 16 * 1024 * 1024, $timeout = undef)

Read a whole regular file and return its bytes. Reject a file larger than
C<$maximum>, rather than returning truncated data. The maximum may be zero
for an empty file and may not exceed 64 MiB.

=item write_file($path, $bytes, $timeout = undef, $mode = 0666)

Create or truncate a regular file, write the whole byte string, close it,
and return the byte count. An empty string produces an empty file. This is
not an atomic replacement operation. A write error or interruption can leave
partial contents. New-file permissions use C<$mode> and the process umask
when the worker opens the file. Do not change the process umask while
creation requests are pending.

=item read_at($path, $offset, $length, $timeout = undef)

Read at most C<$length> bytes from a nonnegative offset. Return an empty
string at EOF. A request is limited to 64 MiB. Each call opens the named file
independently, so this does not pin an inode across multiple requests.

=item write_at($path, $offset, $bytes, $timeout = undef)

Write at a nonnegative offset in an existing regular file and return the
number of bytes written. A short write is possible. Other bytes are left
alone, and writing beyond EOF may extend the file. A request is limited to
64 MiB. Append mode is not used for positional operations.

=item stat($path, $timeout = undef)

Return an array reference with the fields in the same order as Perl's
C<stat>. The operation follows symbolic links. Metadata errors fail the task.

=item sync($path, $timeout = undef)

Open the regular file for writing, run C<fsync>, close it, and return true.
Successful C<write_file> does not itself promise durable storage. Use this
operation when the file must be synchronized explicitly.

=item read_dir($path, $max_entries = 4096, $max_bytes = 1024 * 1024, $timeout = undef)

Enumerate a directory and return an array reference of entry names, excluding
C<.> and C<..>. Names are byte strings, without a directory prefix, in the
filesystem's enumeration order. The operation does not sort, recurse, fetch
metadata or decode filenames. Symbolic links to directories are followed.
Concurrent directory changes can affect the result; enumeration is not an
atomic snapshot.

The worker opens, reads and closes the directory before publishing a result.
The whole result must fit both limits. C<$max_entries> may not exceed 65536,
and C<$max_bytes> may not exceed 64 MiB. The byte budget counts the bytes of
each name plus a terminating NUL. Zero limits accept an empty directory.
Exceeding either limit fails with a structured I/O error retaining C<EFBIG>,
without returning a partial listing. This bounded operation does not retain
a cursor for later batches.

For example, inside a task:

    my $names = await XPerl::Async::IO::Disk->read_dir('/srv/config');
    for my $name (sort @$names) {
        say $name;
    }

=back

=head1 CANCELLATION AND OWNERSHIP

Cancellation or timeout finishes the waiting task promptly. Queued jobs
which expire before starting do not begin filesystem work. Native deadlines
are checked independently of Perl timer delivery. The worker receives a
remaining duration, so a wall-clock fallback in the Perl driver cannot be
mistaken for a native monotonic timestamp.

Once a syscall has started, cancellation cannot promise to stop it. A file
may have been created, truncated or partly written before a timeout is
observed.

Directory enumeration checks its deadline between entries and closes the
directory on success or failure. Cancellation can finish the waiting task
before an active filesystem call returns; the worker closes the directory
when that call returns and enumeration finishes or reaches its deadline.

Errors use the structured diagnostics described in L<XPerl::Async::IO>.
Their C<transferred> value records
known write progress for a system error, including expiry detected by the
worker. A timeout delivered by the Perl driver reports undef there because
the native operation may still be running.

Ending a C<run> cancels its tasks without joining an active filesystem
syscall. The native service keeps responsibility for its remaining C data
and descriptors. A later disk run collects abandoned completions and starts
requests still waiting for a share of the pool. During interpreter
destruction waiting requests are discarded, and running ones finish
independently after their syscalls return. They never access the destroyed
interpreter, and process exit does not wait for them.

The service bounds both outstanding requests and retained native bytes,
including completed results awaiting collection. Producers await capacity
when those limits are reached. Cancelled work may retain resources until
physical completion and collection. A filesystem syscall which never returns
occupies its thread indefinitely, and on the libuv pool it counts against
its interpreter's share until then. The pool has four threads unless
C<UV_THREADPOOL_SIZE> sets another size before the process first uses it, so
hung calls in several interpreters can stall disk work for the whole
process.

Fork before the service is first used. A process cannot inherit an already
running native worker, and using that inherited service is rejected.

=cut
