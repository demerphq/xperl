package XPerl::Async::IO::File;
use v5.40;
use feature qw(async defer);
no warnings qw(experimental::builtin experimental::defer);
use Fcntl qw(O_RDONLY O_WRONLY O_RDWR O_CREAT O_TRUNC O_APPEND O_ACCMODE F_GETFL SEEK_CUR);
use POSIX ();
use Scalar::Util ();
use XPerl::Async::IO ();
use XPerl::Async::IO::WorkerService ();

our $VERSION = '0.01';

sub _error ($operation, $message) { return XPerl::Async::IO::_error($operation, $message) }

sub _service ($operation) {
    die _error($operation, 'Nonblocking PerlIO support is unavailable')
        unless XPerl::Async::IO::_perlio_available();
    return XPerl::Async::IO::WorkerService->get(0);
}

sub _defaults ($hints, $reading, $writing, $explicit, $operation) {
    return $explicit if defined $explicit;
    my $input = $hints->{'open<'} // '';
    my $output = $hints->{'open>'} // '';
    die _error($operation, 'Read/write files require matching input and output layer defaults')
        if $reading && $writing && $input ne $output;
    return $reading ? $input : $output;
}

# These layers replace the file's own transport rather than sitting above
# it, so they cannot apply to a worker-backed file.
sub _check_file_layers ($layers, $operation) {
    for my $name ($layers =~ /:\s*(\w+)/g) {
        die _error($operation, "The :$name layer cannot be used with async files")
            if $name eq 'stdio' || $name eq 'scalar';
    }
    return $layers;
}

sub _snapshot ($path, $operation) {
    die _error($operation, 'A pathname must be a defined value') unless defined $path;
    my $name = "$path";
    utf8::encode($name) if utf8::is_utf8($name);
    my $snapshot = XPerl::Async::IO::Worker::_file_path_snapshot($name);
    die XPerl::Async::IO::_os_error($operation, XPerl::Async::IO::_errno()) unless $snapshot;
    return $snapshot;
}

sub _open ($class, $mode, $path, $timeout, $hints) {
    die _error('open', 'Use a regular-file mode with an optional layer specification')
        unless defined $mode && !ref($mode) && $mode =~ /\A(\+?)(>>|>|<)(:.*)?\z/s;
    my ($update, $direction, $explicit) = ($1, $2, $3);
    my $reading = length($update) || $direction eq '<';
    my $writing = length($update) || $direction ne '<';
    my $flags = length($update) ? O_RDWR : $reading ? O_RDONLY : O_WRONLY;
    $flags |= O_CREAT | ($direction eq '>>' ? O_APPEND : O_TRUNC) if $direction ne '<';
    my $layers = _check_file_layers(
        _defaults($hints // {}, $reading, $writing, $explicit, 'open'), 'open');
    my $service = _service('open');
    my $snapshot = _snapshot($path, 'open');
    return _request($service, $snapshot, $flags, 0666, $layers,
        XPerl::Async::IO::_deadline($timeout), 'open');
}

sub _sysopen ($class, $path, $flags, $permissions, $timeout, $hints) {
    die _error('sysopen', 'Open flags must be a nonnegative integer')
        unless defined $flags && $flags =~ /\A[0-9]+\z/ && $flags <= 0x7fffffff
            && ($flags & (O_WRONLY | O_RDWR)) != (O_WRONLY | O_RDWR);
    die _error('sysopen', 'Permissions must contain only permission bits')
        unless defined $permissions && $permissions =~ /\A[0-9]+\z/ && $permissions <= 07777;
    my $reading = ($flags & (O_WRONLY | O_RDWR)) != O_WRONLY;
    my $writing = ($flags & (O_WRONLY | O_RDWR)) != O_RDONLY;
    my $layers = _check_file_layers(
        _defaults($hints // {}, $reading, $writing, undef, 'sysopen'), 'sysopen');
    my $service = _service('sysopen');
    my $snapshot = _snapshot($path, 'sysopen');
    return _request($service, $snapshot, 0 + $flags, 0 + $permissions, $layers,
        XPerl::Async::IO::_deadline($timeout), 'sysopen');
}

# Adopting gives the worker a duplicate of the handle's descriptor. The
# copy reads and writes at its own position, starting where the handle
# stands, and the handle stays open and usable. Bytes buffered in the
# handle would be lost to the copy, so it must have none.
sub _adopt ($class, $handle, $timeout, $hints) {
    my $type = Scalar::Util::reftype($handle) // '';
    die _error('adopt', 'A filehandle reference is required')
        unless $type eq 'GLOB' || $type eq 'IO';
    die _error('adopt', 'This operation does not support in-memory handles')
        if XPerl::Async::IO::_memory_handle($handle);
    die _error('adopt', 'Tied handles are not supported')
        if $type eq 'GLOB' && tied(*$handle);
    die _error('adopt', 'The handle is already an async file')
        if XPerl::Async::IO::_perlio_available()
            && XPerl::Async::IO::Worker::_file_info($handle);
    my $fd = CORE::fileno($handle);
    die _error('adopt', 'The handle is closed') unless defined $fd && $fd >= 0;
    my @info = stat($handle);
    die XPerl::Async::IO::_os_error('adopt', XPerl::Async::IO::_errno()) unless @info;
    die _error('adopt', 'Only regular files can be adopted') unless -f _;

    my $status = fcntl($handle, F_GETFL, 0);
    die XPerl::Async::IO::_os_error('adopt', XPerl::Async::IO::_errno()) unless defined $status;
    my $flags = $status & (O_ACCMODE | O_APPEND);

    # The copy starts at the descriptor's offset, so input the handle has
    # read ahead is given back first. Unwritten output would need a
    # blocking write, so the caller must flush it.
    my $released = XPerl::Async::IO::Worker::_release_input($handle);
    die XPerl::Async::IO::_os_error('adopt', XPerl::Async::IO::_errno()) unless defined $released;
    die _error('adopt', 'The handle has unwritten output; flush it first') unless $released;
    my $position = sysseek($handle, 0, SEEK_CUR);
    die XPerl::Async::IO::_os_error('adopt', XPerl::Async::IO::_errno()) unless defined $position;

    my $access = $flags & O_ACCMODE;
    my $reading = $access != O_WRONLY;
    my $writing = $access != O_RDONLY;
    my $layers = _check_file_layers(
        _defaults($hints // {}, $reading, $writing, undef, 'adopt'), 'adopt');
    my $service = _service('adopt');

    # Take the descriptor now, while the handle is known to be open on this
    # file; the request may wait for worker capacity before submitting.
    my $copy = XPerl::Async::IO::Worker::_adopt_descriptor($fd);
    die XPerl::Async::IO::_os_error('adopt', XPerl::Async::IO::_errno()) unless defined $copy;
    return _adopt_request($service, $copy, $flags, 0 + $position, $layers,
        XPerl::Async::IO::_deadline($timeout));
}

# Closes the adopted descriptor unless a submitted request took it over.
async sub _adopt_request ($service, $copy, $flags, $position, $layers, $deadline) {
    my $owned = 1;
    defer { POSIX::close($copy) if $owned }
    return await _request($service, $copy, $flags, $position, $layers, $deadline, 'adopt',
        sub {
            my $id = XPerl::Async::IO::Worker::_submit_file_adopt(@_);
            $owned = 0 if defined $id;
            return $id;
        });
}

async sub _request ($service, $source, $flags, $argument, $layers, $deadline, $operation,
                    $submit = sub { XPerl::Async::IO::Worker::_submit_file_open(@_) }) {
    my $request = $service->request($operation, $deadline, $submit,
        $source, $flags, $argument);
    defer { $request->cancel unless $request->completed || $request->failed }
    my $row = await $request;
    my $handle = $row->[4];
    my $published = 0;
    defer {
        if (!$published && defined CORE::fileno($handle)) {
            local $@;
            local ${^ERROR_OBJ};
            eval { XPerl::Async::IO->close_now($handle) };
        }
    }
    if (length($layers)) {
        die XPerl::Async::IO::_os_error($operation, XPerl::Async::IO::_errno())
            unless CORE::binmode($handle, $layers);
    }
    XPerl::Async::IO::_state($handle, Socket::SOCK_STREAM(), 1);
    $published = 1;
    return $handle;
}

sub _close_owned ($class, $state, $deadline) {
    my $info = XPerl::Async::IO::Worker::_file_info($state->handle);
    XPerl::Async::IO::_finish_perlio($state, $deadline, 'close') unless $info->{phase};
    my $failure;
    while (1) {
        my $result = XPerl::Async::IO::Worker::_file_close($state->handle);
        last if $result->{status} == XPerl::Async::IO::_NBIO_DONE();
        if ($result->{status} < 0) {
            my $info = XPerl::Async::IO::Worker::_file_info($state->handle);
            XPerl::Async::IO::_perlio_failure($result, 'close', 0) unless $info && $info->{phase} == 2;
            $failure = XPerl::Async::IO::_os_error('close', $result->{error});
            last;
        }
        XPerl::Async::IO::_perlio_wait($state, $result, $deadline, 'close');
    }
    my $closed = XPerl::Async::IO::_close_state($state);
    die $failure if $failure;
    die XPerl::Async::IO::_os_error('close', XPerl::Async::IO::_errno()) unless $closed;
    return 1;
}

sub _position ($class, $handle, $offset, $whence, $timeout, $operation) {
    die _error($operation, 'An integer file offset is required')
        unless defined $offset && !ref($offset) && $offset =~ /\A-?[0-9]+\z/
            && $offset == int($offset) && abs($offset) <= (~0 >> 1);
    die _error($operation, 'Use SEEK_SET, SEEK_CUR or SEEK_END')
        unless defined $whence && !ref($whence) && $whence =~ /\A[012]\z/;
    return XPerl::Async::IO::_memory($operation, sub {
        if ($operation eq 'tell') {
            my $position = CORE::tell($handle);
            die XPerl::Async::IO::_os_error($operation, XPerl::Async::IO::_errno())
                if $position < 0;
            return $position;
        }
        CORE::seek($handle, $offset, $whence)
            or die XPerl::Async::IO::_os_error($operation, XPerl::Async::IO::_errno());
        return 1;
    }) if XPerl::Async::IO::_memory_handle($handle);
    my $state = XPerl::Async::IO::_state($handle, Socket::SOCK_STREAM(), 1);
    die _error($operation, 'A worker-backed regular file is required') unless $state->file;
    return _position_task($state, 0 + $offset, 0 + $whence,
        XPerl::Async::IO::_deadline($timeout), $operation);
}

sub _align_output ($class, $state, $deadline, $operation) {
    while (1) {
        XPerl::Async::IO::_check($state, $operation);
        my $result = XPerl::Async::IO::_perlio_call($operation, 0, sub {
            return XPerl::Async::IO::Worker::_perlio_seek($state->handle, 0, 1);
        });
        return if $result->{status} == XPerl::Async::IO::_NBIO_DONE();
        XPerl::Async::IO::_perlio_failure($result, $operation, 0);
        XPerl::Async::IO::_perlio_wait($state, $result, $deadline, $operation);
    }
}

async sub _position_task ($state, $offset, $whence, $deadline, $operation) {
    XPerl::Async::IO::_claim($state, 'reader', $operation);
    $state->set_writer(1);
    defer { $state->set_reader(undef); $state->set_writer(undef) }
    if ($operation eq 'seek' && $whence == 2) {
        my $request = 0;
        while (1) {
            XPerl::Async::IO::_check($state, $operation);
            my $result = XPerl::Async::IO::Worker::_file_end($state->handle, $offset, $request);
            $request = $result->{request};
            if ($result->{status} == XPerl::Async::IO::_NBIO_DONE()) {
                $offset = $result->{position};
                $whence = 0;
                last;
            }
            XPerl::Async::IO::_perlio_failure($result, $operation, 0);
            XPerl::Async::IO::_perlio_wait($state, $result, $deadline, $operation);
        }
    }
    while (1) {
        XPerl::Async::IO::_check($state, $operation);
        my $result = XPerl::Async::IO::_perlio_call($operation, 0, sub {
            return $operation eq 'tell'
                ? XPerl::Async::IO::Worker::_perlio_tell($state->handle)
                : XPerl::Async::IO::Worker::_perlio_seek($state->handle, $offset, $whence);
        });
        if ($result->{status} == XPerl::Async::IO::_NBIO_DONE()) {
            return $operation eq 'tell' ? $result->{position} : 1;
        }
        XPerl::Async::IO::_perlio_failure($result, $operation, 0);
        XPerl::Async::IO::_perlio_wait($state, $result, $deadline, $operation);
    }
}

1;

=head1 NAME

XPerl::Async::IO::File - native file transport implementation

=head1 DESCRIPTION

This implementation module supports L<XPerl::Async::IO> file operations.
Use the facade rather than calling this module directly. Its interface is
unstable and has no backward-compatibility guarantees.

A pathname request retains a native directory descriptor for relative paths,
so task scheduling, C<chdir> and directory renaming cannot redirect it.
Native workers open files and perform data IO. PerlIO layers and codec
callbacks run only on the owning interpreter.

=cut
