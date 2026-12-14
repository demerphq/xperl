package XPerl::Async::IO;

use v5.40;
use feature qw(async defer);
no warnings qw(experimental::builtin experimental::defer);
use builtin qw(blessed refaddr reftype weaken cede);
use IO::Handle ();
use PerlIO ();
use Errno qw(EAGAIN EWOULDBLOCK EINTR EINPROGRESS EALREADY EISCONN);
use Socket qw(SOL_SOCKET SO_ERROR SO_TYPE SOCK_STREAM SOCK_DGRAM);
use Config ();
use XPerl::Task ();
use XPerl::Exception ();
use constant _IO_CHUNK => 65536;
use constant _WRITE_BURST => 8;
use constant _CRLF_TRANSLATION => 0x4000; # PERLIO_F_CRLF in perliol.h
use constant { _NBIO_UNSUPPORTED => -2, _NBIO_WAIT => 0, _NBIO_EOF => 2, _NBIO_DONE => 3 };

our $VERSION = '0.12';
# Without the worker extension, handle states by IO address, held weakly.
# The extension keeps the registry in magic on each IO instead.
our %handles;
my %output_formatters;
my $signal_guard;
my $native_perlio;
my $has_sigpipe = $Config::Config{sig_name} =~ /(?:\A| )PIPE(?: |\z)/;
my $no_signal = do {
    local $@;
    local ${^ERROR_OBJ};
    eval { Socket::MSG_NOSIGNAL() };
};

sub CLONE { %handles = () }

{
    package XPerl::Diagnostic::Error::IO::Async;
    our @ISA = ('XPerl::Diagnostic::Error::IO');

    sub _parameter ($self, $name) {
        for my $parameter (@{$self->params}) {
            return $parameter->{value} if $parameter->{name} eq $name;
        }
        return undef;
    }
    sub operation ($self) { return $self->_parameter('operation') }
    sub message ($self) { return $self->_parameter('message') }
    sub errno ($self) { return 0 + $self->_parameter('errno') }
    sub transferred ($self) {
        return undef unless $self->_parameter('progress_known');
        return 0 + $self->_parameter('transferred');
    }
}
{
    package XPerl::Diagnostic::Error::IO::Async::Resolver;
    sub resolver_code ($self) { return 0 + $self->_parameter(q{resolver_code}) }
}
{
    package XPerl::Diagnostic::Error::IO::Async::Libuv;
    sub uv_status ($self) { return 0 + $self->_parameter('uv_status') }
    sub uv_name ($self) { return $self->_parameter('uv_name') }
}
{
    package XPerl::Diagnostic::Error::IO::Async::Limit;
    sub resource ($self) { return $self->_parameter('resource') }
    sub limit ($self) { return 0 + $self->_parameter('limit') }
    sub used ($self) { return 0 + $self->_parameter('used') }
    sub requested ($self) { return 0 + $self->_parameter('requested') }
    sub message ($self) { return $self->render('legacy') }
}


sub _make_error ($condition, $operation, $message, $errno, $transferred, @extra) {
    return XPerl::Exception->_from_code(qq{ERROR_ASYNC_IO_$condition},
        operation => $operation, message => $message, errno => 0 + $errno,
        transferred => defined $transferred ? 0 + $transferred : 0,
        progress_known => defined $transferred ? 1 : 0, @extra);
}

sub _error ($operation, $message, $errno = 0, $transferred = 0) {
    return _make_error('FAILURE', $operation, $message, $errno, $transferred);
}

sub _timeout_error ($operation, $transferred = 0, $message = 'I/O timed out') {
    return _make_error('TIMEOUT', $operation, $message, 0, $transferred);
}

sub _diagnostic ($exception) {
    return undef unless blessed($exception) && $exception->isa('XPerl::Exception');
    for my $diagnostic (@{$exception->contents}) {
        return $diagnostic if $diagnostic->isa('XPerl::Diagnostic::Error::IO::Async');
    }
    return undef;
}

sub _details ($exception) {
    my $diagnostic = _diagnostic($exception) or return undef;
    my %values = map { $_->{name} => $_->{value} } @{$diagnostic->params};
    for my $context (@{$exception->contents}) {
        next unless $context->isa('XPerl::Diagnostic::Note::Context::AsyncIO');
        $values{$_->{name}} = $_->{value} for @{$context->params};
    }
    $values{transferred} = undef unless $values{progress_known};
    return \%values;
}

sub _with_progress ($exception, $transferred) {
    my $diagnostic = _diagnostic($exception)
        // die XPerl::Exception->_from_code('ERROR_ASYNC_IO_TIMEOUT_TEMPLATE');
    die XPerl::Exception->_from_code('ERROR_ASYNC_IO_TIMEOUT_TEMPLATE')
        unless $diagnostic->code eq 'ERROR_ASYNC_IO_TIMEOUT'
            && $exception->contents_count == 1 && !@{$exception->stack_trace // []}
            && !defined $exception->origin;
    return _make_error('TIMEOUT', $diagnostic->operation, $diagnostic->message,
        $diagnostic->errno, $transferred);
}

sub _operation_error ($exception, $operation, $transferred) {
    return $exception unless _diagnostic($exception);
    my $context = XPerl::Exception->_from_code('NOTE_ASYNC_IO_OPERATION',
        operation => $operation,
        transferred => defined $transferred ? 0 + $transferred : 0,
        progress_known => defined $transferred ? 1 : 0)->contents->[0];
    return $exception->_with_context($context);
}

sub _wait_error ($exception, $operation, $transferred) {
    my $diagnostic = _diagnostic($exception);
    # Backend setup can fail after a write has made progress. Keep its
    # cause and attach this operation's offset rather than replacing either.
    return $diagnostic && $diagnostic->operation ne $operation
        ? _operation_error($exception, $operation, $transferred) : $exception;
}

# Keep the syscall's errno as a plain number, before later calls change $!.
sub _errno () { return 0 + $! }

sub _os_error ($operation, $errno, $transferred = 0, $context = undef) {
    local $! = $errno;
    my $message = defined $context ? "$context: $!" : "$!";
    return _make_error('SYSTEM_FAILURE', $operation, $message, $errno, $transferred);
}

sub _byte_layers ($handle, $output) {
    my @layers = PerlIO::get_layers($handle, details => 1, output => $output);
    while (@layers) {
        my ($name, $argument, $flags) = splice @layers, 0, 3;
        return 0 unless $name eq 'unix' || $name eq 'perlio'
            || $name eq 'stdio' || $name eq 'crlf' || $name eq 'async_record';
        # On Windows a binary handle keeps its crlf layer, with translation
        # disabled. The flags distinguish that buffer from text conversion.
        return 0 if $name eq 'encoding'
            || ($flags & (PerlIO::F_UTF8() | _CRLF_TRANSLATION));
    }
    return 1;
}

sub _perlio_available () {
    return $native_perlio if defined $native_perlio;
    return $native_perlio = 0
        if $^O eq 'MSWin32' || !$Config::Config{useperlio} || !$Config::Config{d_fcntl};
    local $@;
    local ${^ERROR_OBJ};
    return $native_perlio = eval { require XPerl::Async::IO::Worker; 1 } ? 1 : 0;
}

# A layer that reads or writes while it is being pushed, as PerlIO::gzip
# does to check the gzip header, finds the nonblocking layer below it not
# ready and fails with EAGAIN. That layer can never work on an async
# handle, so say so rather than report a transient condition.
sub _unsupported_stack () {
    return _error('handle', 'The PerlIO stack does not support nonblocking operations');
}

sub _layer_depth ($handle) {
    my @layers = PerlIO::get_layers($handle, details => 1);
    return @layers / 3;
}

sub _push_layers ($handle, $layers, $operation) {
    return 1 if CORE::binmode($handle, $layers);
    my $errno = _errno();
    die _unsupported_stack()
        if $errno == EAGAIN || $errno == EWOULDBLOCK;
    die _os_error($operation, $errno);
}

sub _check_layers ($handle, $perlio) {
    return unless defined $perlio;
    if ($perlio) {
        die _unsupported_stack()
            unless XPerl::Async::IO::Worker::_perlio_supported($handle);
    }
    else {
        die _error('handle', 'Use a byte-oriented handle without text or custom layers')
            unless _byte_layers($handle, 0) && _byte_layers($handle, 1);
        die _error('handle', 'Raw descriptor operations cannot bypass pending PerlIO data')
            if _perlio_available() && !XPerl::Async::IO::Worker::_perlio_raw_safe($handle);
    }
}

# Handles opened on a scalar never wait for input or output space, so their
# operations complete at once with the result the corresponding builtin
# gives. Code written for async IO then also works with in-memory handles,
# for example in tests.
sub _memory_handle ($handle) {
    my $type = reftype($handle) // '';
    return 0 unless $type eq 'GLOB' || $type eq 'IO';
    return 0 if $type eq 'GLOB' && tied(*$handle);
    my @layers = PerlIO::get_layers($handle);
    return @layers && $layers[0] eq 'scalar' ? 1 : 0;
}

sub _memory ($operation, $code) {
    local $@;
    local ${^ERROR_OBJ};
    local $!;
    my $result;
    return XPerl::Task->resolved($result) if eval { $result = $code->(); 1 };
    return XPerl::Task->rejected(${^ERROR_OBJ} // $@);
}

sub _memory_read ($handle, $length, $characters, $operation) {
    return _memory($operation, sub {
        die _error($operation, 'Byte reads require a binary in-memory handle')
            if !$characters && _text_mode($handle, 0);
        if ($operation eq 'getc') {
            my $character = CORE::getc($handle);
            die _os_error($operation, _errno())
                if !defined $character && !CORE::eof($handle);
            return $character;
        }
        my $buffer = '';
        defined CORE::read($handle, $buffer, $length)
            or die _os_error($operation, _errno());
        return $buffer;
    });
}

sub _memory_record ($handle, $separator, $operation) {
    return _memory($operation, sub {
        return CORE::eof($handle) ? 1 : '' if $operation eq 'eof';
        local $/ = $separator;
        return scalar CORE::readline($handle);
    });
}

sub _memory_write ($handle, $data, $characters, $operation) {
    return _memory($operation, sub {
        my $text = _text_mode($handle, 1);
        die _error($operation, 'Byte writes require a binary in-memory handle')
            if !$characters && $text;
        if ($text) {
            die _error($operation, 'The payload must be a defined string')
                unless defined $data && !ref($data);
        }
        else {
            $data = _bytes($data, $operation);
        }
        local ($,, $\);
        CORE::print {$handle} $data or die _os_error($operation, _errno());
        # The print family reports success; writes report their length.
        return $operation =~ /\A(?:print|say|printf)\z/ ? 1 : length $data;
    });
}

sub _state ($handle, $socket_type = SOCK_STREAM, $perlio = 0) {
    die _error('handle', 'Use XPerl::Async::IO::TLS for an SSL socket')
        if blessed($handle) && $handle->isa('IO::Socket::SSL');
    my $type = reftype($handle) // '';
    die _error('handle', 'A real filehandle reference is required')
        unless $type eq 'GLOB' || $type eq 'IO';
    if ($socket_type == SOCK_STREAM && (my $state = _verified_state($handle, $type))) {
        _check_layers($handle, $perlio);
        return $state;
    }
    die _error('handle', 'This operation does not support in-memory handles')
        if _memory_handle($handle);
    die _error('handle', 'Tied handles are not supported')
        if $type eq 'GLOB' && tied(*$handle);
    my $file = _perlio_available() ? XPerl::Async::IO::Worker::_file_info($handle) : undef;
    my ($fd, @identity);
    my ($socket, $pipe) = (0, 0);
    if ($file) {
        die _error('handle', 'The file belongs to another process or interpreter') unless $file->{owned};
        die _error('handle', 'The handle is closed') if $file->{teardown};
        die _error('handle', 'The file is closing') if $file->{phase} && defined $perlio;
        $fd = $file->{fd};
        @identity = (0, 0);
    }
    else {
        $fd = CORE::fileno($handle);
        die _error('handle', 'The handle is closed') unless defined $fd;
        @identity = stat($handle);
        die _os_error('handle', _errno(), 0, 'Cannot identify the handle') unless @identity;
        $socket = -S _;
        $pipe = -p _;
        die _error('handle', 'Only sockets, pipes and async file handles are supported')
            unless $socket || $pipe;
    }
    my $native_type;
    if ($socket || ($^O eq 'MSWin32' && $pipe)) {
        # Windows stat represents Winsock sockets as FIFOs. SO_TYPE
        # distinguishes those sockets from real pipes and checks their kind.
        local $!;
        local $^E;
        $native_type = CORE::getsockopt($handle, SOL_SOCKET, SO_TYPE);
        die _os_error('handle', _errno(), 0, 'Cannot read the socket type')
            if $socket && !defined $native_type;
        $socket = 1 if defined $native_type;
    }
    die _error('handle', 'A datagram socket is required')
        if !$socket && $socket_type == SOCK_DGRAM;
    if ($socket) {
        die _error('handle', $socket_type == SOCK_DGRAM
            ? 'A datagram socket is required' : 'Only stream sockets are supported')
            unless unpack('i', $native_type) == $socket_type;
    }
    my $io = $type eq 'GLOB' ? *{$handle}{IO} : $handle;
    my $key = refaddr($io);
    if (my $state = _registered_state($io)) {
        die _error('handle', 'The socket belongs to its TLS connection') if $state->tls;
        die _error('handle', 'The handle was closed or replaced')
            if $state->closed || ($state->file || $file
                ? !$file || !$state->file || $state->file != $file->{generation}
                : $state->fd != $fd || $state->device != $identity[0]
                    || $state->inode != $identity[1]);
        _check_layers($handle, $perlio);
        _verified($state) if $socket_type == SOCK_STREAM;
        return $state;
    }
    _check_layers($handle, 0) if defined $perlio && !$perlio;
    # The nonblocking mode belongs to the connection, including aliases of
    # its descriptor. Restoring it after one operation could block another.
    die _os_error('handle', _errno(), 0, 'Cannot enable nonblocking I/O')
        unless ($file && $file->{phase}) || defined IO::Handle::blocking($handle, 0);
    _check_layers($handle, 1) if $perlio;
    my $state = _new_state({
        key => $key, handle => $handle, fd => $fd,
        device => $identity[0], inode => $identity[1], socket => $socket,
        file => $file ? $file->{generation} : undef,
        notification_fd => $file ? $file->{notification} : undef,
    });
    _register_state($io, $state);
    _verified($state) if $socket_type == SOCK_STREAM;
    return $state;
}

# Checking a handle's identity costs several syscalls. Perl code closes
# and replaces descriptors through the core, which counts each change, so a
# handle checked since the last change is still the one we checked. C code
# that bypasses the core can replace a descriptor unseen, so check again at
# least once a second. Platforms whose core cannot count changes always
# check. Only stream checks are recorded, so a datagram socket never
# passes for a stream.
# The worker extension keeps the facts on the IO, so a later operation can
# reuse them after this state has gone. See _known_state in Worker.xs.
sub _verified ($state) {
    my $generation = XPerl::Task::_fd_generation();
    return unless defined $generation;
    $state->set_verified($generation, XPerl::Task::_now() + 1);
    XPerl::Async::IO::Worker::_remember_identity($state->handle,
        $state->fd, $state->device, $state->inode, $state->socket ? 1 : 0,
        $state->verified_until)
        if !$state->file && _perlio_available();
}

sub _verified_state ($handle, $type) {
    my $io = $type eq 'GLOB' ? *{$handle}{IO} : $handle;
    my $state = defined $io ? _registered_state($io) : undef;
    return undef unless $state && !$state->closed && !$state->tls && !$state->file
        && !($type eq 'GLOB' && tied(*$handle));
    return _still_verified($state) ? $state : undef;
}

sub _still_verified ($state) {
    return 0 unless defined $state->verified;
    my $generation = XPerl::Task::_fd_generation();
    return defined $generation && $generation == $state->verified
        && XPerl::Task::_now() < $state->verified_until;
}

sub _registered_state ($io) { return $handles{refaddr($io)} }

sub _register_state ($io, $state) { weaken($handles{refaddr($io)} = $state) }

sub _forget ($state) {
    my $key = $state->key;
    delete $handles{$key} unless defined $handles{$key}
        && refaddr($handles{$key}) != refaddr($state);
}

sub _check ($state, $operation, $transferred = 0, $tls = 0) {
    die _error($operation, 'The handle is closing', 0, $transferred)
        if $state->closing && $operation ne 'close';
    die _error($operation, 'The socket belongs to its TLS connection', 0, $transferred)
        if $state->tls && !$tls;
    if ($state->file) {
        my $file = XPerl::Async::IO::Worker::_file_info($state->handle);
        die _error($operation, 'The handle was closed or replaced', 0, $transferred)
            if $state->closed || !$file || !$file->{owned}
                || $file->{generation} != $state->file;
        die _error($operation, 'The file is closing', 0, $transferred)
            if $file->{phase} && $operation ne 'close';
        return;
    }
    return if !$state->closed && _still_verified($state);
    my $fd = CORE::fileno($state->handle);
    my @identity = defined $fd ? stat($state->handle) : ();
    die _error($operation, 'The handle was closed or replaced', 0, $transferred)
        if $state->closed || !defined $fd || $fd != $state->fd || !@identity
        || $identity[0] != $state->device || $identity[1] != $state->inode;
}

sub _deadline ($timeout, $probe = undef) {
    return undef unless defined $timeout;
    # Use the value we validate for both decisions. An overloaded timeout
    # must not change meaning between the deadline and zero-time probe.
    # Keep plain numeric values intact: formatting can round a large finite
    # number past the finite range.
    my $seconds = ref($timeout) ? "$timeout" : $timeout;
    die _error('timeout', 'A timeout must be a nonnegative number')
        unless $seconds =~ /\A(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?\z/;
    my $deadline = XPerl::Task::_now() + $seconds;
    die _error('timeout', 'A timeout must be finite') unless $deadline - $deadline == 0;
    $$probe = $seconds == 0 if defined $probe;
    return $deadline;
}

# A claim is 1 while an async sub holds it, or a weak reference to the
# step task that holds it. A step task has no scope to release its claim
# when it is cancelled or times out, so a settled or freed holder counts as
# released.
sub _busy ($state, $direction) {
    my $claim = $state->claim($direction) or return 0;
    return 1 unless ref $claim && XPerl::Task::_get_state($claim) >= 2;
    $state->set_claim($direction, undef);
    return 0;
}

sub _active ($state) { return _busy($state, 'reader') | _busy($state, 'writer') }

sub _claim ($state, $direction, $operation) {
    _check($state, $operation);
    die _error($operation, 'Another file operation is active')
        if $state->file && _active($state);
    die _error($operation, "Another $direction operation is active") if _busy($state, $direction);
    $state->set_claim($direction, 1);
}

sub _wait ($state, $mask, $deadline, $operation, $transferred = 0) {
    _check($state, $operation, $transferred);
    my $wait = XPerl::Task::_io_wait($state->handle, $mask, $deadline,
        sub () { _error($operation, 'The handle was closed or replaced', 0, $transferred) },
        defined $deadline ? _timeout_error($operation, $transferred) : undef);
    # Only this operation owns the readiness task. Generic task cancellation
    # cannot cancel dependencies, since other tasks may share a dependency.
    defer { $wait->cancel unless $wait->completed || $wait->failed }
    {
        local $@;
        local ${^ERROR_OBJ};
        my $ok = eval { await $wait; 1 };
        die _wait_error(${^ERROR_OBJ} // $@, $operation, $transferred) unless $ok;
    }
    _check($state, $operation, $transferred);
    return;
}

sub _readable ($class, $handle, $timeout = undef) {
    return _ready(_state($handle), XPerl::Task::_READ(), _deadline($timeout), 'readable');
}

sub _writable ($class, $handle, $timeout = undef) {
    return _ready(_state($handle), XPerl::Task::_WRITE(), _deadline($timeout), 'writable');
}

async sub _ready ($state, $mask, $deadline, $operation) {
    _check($state, $operation);
    my ($ready, $errno);
    {
        local $@;
        local ${^ERROR_OBJ};
        my $ok = eval {
            $ready = XPerl::Task::_io_probe($state->handle, $mask);
            $errno = _errno() if $ready < 0;
            1;
        };
        die _wait_error(${^ERROR_OBJ} // $@, $operation, 0) unless $ok;
    }
    if ($ready < 0) {
        die _os_error($operation, $errno) unless $errno == EINTR;
    }
    _check($state, $operation);
    return undef if $ready > 0;
    _wait($state, $mask, $deadline, $operation);
    return undef;
}

sub read ($class, $handle, $length, $timeout = undef) {
    return _read_request($handle, $length, $timeout, 1);
}

sub open ($class, $mode, $path, $timeout = undef) {
    require XPerl::Async::IO::File;
    return XPerl::Async::IO::File->_open($mode, $path, $timeout, (caller(0))[10]);
}

sub sysopen ($class, $path, $flags, $permissions = 0666, $timeout = undef) {
    require XPerl::Async::IO::File;
    return XPerl::Async::IO::File->_sysopen($path, $flags, $permissions, $timeout, (caller(0))[10]);
}

sub adopt ($class, $handle, $timeout = undef) {
    require XPerl::Async::IO::File;
    return XPerl::Async::IO::File->_adopt($handle, $timeout, (caller(0))[10]);
}

sub seek ($class, $handle, $offset, $whence, $timeout = undef) {
    require XPerl::Async::IO::File;
    return XPerl::Async::IO::File->_position($handle, $offset, $whence, $timeout, 'seek');
}

sub tell ($class, $handle, $timeout = undef) {
    require XPerl::Async::IO::File;
    return XPerl::Async::IO::File->_position($handle, 0, 0, $timeout, 'tell');
}

sub read_bytes ($class, $handle, $length, $timeout = undef) {
    return _read_request($handle, $length, $timeout, 0);
}

sub getc ($class, $handle, $timeout = undef) {
    return _read_request($handle, 1, $timeout, 1, 'getc');
}

sub readline ($class, $handle, $timeout = undef) {
    my $separator = $/;
    return _record_request($handle, $separator, $timeout);
}

sub slurp ($class, $handle, $timeout = undef) {
    return _record_request($handle, undef, $timeout, 'slurp');
}

sub eof ($class, $handle, $timeout = undef) {
    return _record_request($handle, \1, $timeout, 'eof', 1);
}

sub fileno ($class, $handle) {
    return CORE::fileno($handle);
}

sub binmode ($class, $handle, $layers = ':raw', $timeout = undef) {
    die _error('binmode', 'A layer specification must be a defined string without NUL bytes')
        unless defined $layers && !ref($layers) && index($layers, "\0") < 0;
    return _memory('binmode', sub {
        CORE::binmode($handle, $layers) or die _os_error('binmode', _errno());
        return 1;
    }) if _memory_handle($handle);
    die _error('binmode', 'Nonblocking PerlIO support is unavailable')
        unless _perlio_available();
    return _binmode(_state($handle, SOCK_STREAM, 1), "$layers", _deadline($timeout));
}

async sub _binmode ($state, $layers, $deadline) {
    _check($state, 'binmode');
    die _error('binmode', 'An I/O operation is active')
        if _active($state) || $state->closing;
    $state->set_reader(1);
    $state->set_writer(1);
    defer { $state->set_reader(undef); $state->set_writer(undef) }
    _drain_perlio($state, $deadline, 'binmode', 0)
        if XPerl::Async::IO::Worker::_perlio_canwrite($state->handle);
    my $handle = $state->handle;
    my $depth = _layer_depth($handle);
    _push_layers($handle, $layers, 'binmode');
    unless (XPerl::Async::IO::Worker::_perlio_supported($handle)) {
        # Leave the handle as it was, so it stays usable and can be closed.
        while (_layer_depth($handle) > $depth) {
            CORE::binmode($handle, ':pop') or last;
        }
        die _unsupported_stack();
    }
    return 1;
}

sub _record_request ($handle, $separator, $timeout, $operation = 'readline', $peek = 0) {
    if (_memory_handle($handle)) {
        die _error($operation, 'A fixed record length must be a positive integer')
            if !$peek && ref($separator)
                && !((reftype($separator) // '') eq 'SCALAR'
                    && defined $$separator && $$separator =~ /\A[0-9]+\z/
                    && $$separator > 0 && $$separator <= 0x7fffffff);
        return _memory_record($handle, $separator, $operation);
    }
    die _error($operation, 'Nonblocking PerlIO support is unavailable')
        unless _perlio_available();
    my $state = _state($handle, SOCK_STREAM, 1);
    my ($mode, $fixed) = (3, 0);
    if (ref($separator)) {
        die _error($operation, 'A fixed record length must be a positive integer')
            unless (reftype($separator) // '') eq 'SCALAR'
                && defined $$separator && $$separator =~ /\A[0-9]+\z/
                && $$separator > 0 && $$separator <= 0x7fffffff;
        ($mode, $fixed) = (2, 0 + $$separator);
        $separator = '';
    }
    elsif (defined $separator) {
        $separator = "$separator";
        $mode = length($separator) ? 0 : 1;
        if (_text_mode($handle, 0)) {
            utf8::upgrade($separator);
            utf8::encode($separator);
        }
        else {
            $separator = _bytes($separator, $operation);
        }
    }
    my $probe = 0;
    my $deadline = _deadline($timeout, \$probe);
    return _read_record($state, $mode, $separator // '', $fixed, $deadline, $probe, $operation, $peek);
}

async sub _read_record ($state, $mode, $separator, $fixed, $deadline, $probe, $operation, $peek) {
    _claim($state, 'reader', $operation);
    defer { $state->set_reader(undef) }
    my $remaining = _WRITE_BURST;
    while (1) {
        _check($state, $operation);
        my $result = _perlio_call($operation, 0, sub {
            return $peek ? XPerl::Async::IO::Worker::_perlio_peek($state->handle)
                : XPerl::Async::IO::Worker::_perlio_record($state->handle, $mode, $separator, $fixed);
        });
        return $peek ? 0 : $result->{data} if exists $result->{data};
        return $peek ? 1 : undef if $result->{status} == _NBIO_EOF;
        _perlio_failure($result, $operation, 0);
        if ($result->{status} == _NBIO_WAIT) {
            _perlio_wait($state, $result, $deadline, $operation);
            $remaining = _WRITE_BURST;
        }
        elsif (!--$remaining && !$probe) {
            die _timeout_error($operation)
                if defined $deadline && XPerl::Task::_now() >= $deadline;
            cede;
            die _timeout_error($operation)
                if defined $deadline && XPerl::Task::_now() >= $deadline;
            $remaining = _WRITE_BURST;
        }
    }
}

sub _text_mode ($handle, $output) {
    my @layers = PerlIO::get_layers($handle, details => 1, output => $output);
    return @layers && ($layers[-1] & PerlIO::F_UTF8()) ? 1 : 0;
}

sub _read_request ($handle, $length, $timeout, $characters, $operation = 'read') {
    die _error('read', 'The length must be a nonnegative integer')
        unless defined $length && $length =~ /\A[0-9]+\z/ && $length <= 0x7fffffff;
    my $perlio = _perlio_available();
    my $state = $perlio ? XPerl::Async::IO::Worker::_known_state($handle) : undef;
    $state //= do {
        return _memory_read($handle, 0 + $length, $characters, $operation)
            if _memory_handle($handle);
        _state($handle, SOCK_STREAM, $perlio);
    };
    return _read_task($state, 0 + $length, _deadline($timeout), $characters, $operation)
        if $perlio && _steppable($state);
    return _read($state, 0 + $length, _deadline($timeout), $perlio,
        $characters && $perlio && _text_mode($handle, 0), $operation);
}

# Reads and writes on pipes and sockets run as step tasks. They need no
# fiber, and a readiness wait parks the operation's own task rather than a
# second one. Files and TLS keep their async subs.
sub _steppable ($state) {
    return !$state->file && !$state->tls && ($has_sigpipe ? _signal_guard_available() : 1);
}

sub _read_task ($state, $length, $deadline, $characters, $operation) {
    return XPerl::Task::_step_task(\&XPerl::Async::IO::Worker::_read_step,
        XPerl::Async::IO::Worker::_read_op($state, $length, $deadline,
            $characters, $operation));
}

# A step task's operation is an XPerl::Async::IO::StepOp, a structure the
# steps in XPerl::Async::IO::Worker read and update on every turn. It is
# an implementation class: direct use is unsupported and its interface
# may change. Perl code reads it through the accessors below.
sub XPerl::Async::IO::StepOp::wait_error ($op, $error) {
    return _wait_error($error, $op->operation, $op->progress);
}

# The steps themselves are in XPerl::Async::IO::Worker. They call these
# helpers for the uncommon cases, so the checks and exceptions are those
# of the async subs.
sub _step_claim ($task, $direction) {
    my $state = XPerl::Task::_get_op($task)->state;
    _claim($state, $direction, XPerl::Task::_get_op($task)->operation);
    $state->set_weak_claim($direction, $task);
}

sub _step_invalid_wait ($operation, $progress) {
    die _error($operation, 'Invalid PerlIO wait dependency', 0, $progress);
}

sub _step_closed_error ($op, $progress) {
    return _error($op->operation, 'The handle was closed or replaced', 0, $progress);
}

sub _step_failure ($operation, $status, $errno, $progress) {
    _perlio_failure({status => $status, error => $errno}, $operation, $progress);
    die _error($operation, 'Invalid PerlIO result', 0, $progress);
}

sub _step_os_error ($operation, $errno, $progress) {
    die _os_error($operation, $errno, $progress);
}

sub _step_timeout ($operation, $progress) {
    die _timeout_error($operation, $progress);
}

async sub _read ($state, $length, $deadline, $perlio = 0, $characters = 0, $operation = 'read') {
    _claim($state, 'reader', $operation);
    defer { $state->set_reader(undef) }
    return '' unless $length;
    # sysread allocates for its requested length before checking the socket.
    # A short read needs a bounded buffer even when the caller asks for more.
    my $size = $length > _IO_CHUNK ? _IO_CHUNK : $length;
    while (1) {
        _check($state, $operation);
        if ($perlio) {
            my $result = _perlio_call($operation, 0, sub {
                return $characters
                    ? XPerl::Async::IO::Worker::_perlio_read($state->handle, $size, 1)
                    : XPerl::Async::IO::Worker::_perlio_read($state->handle, $size);
            });
            # Deliver consumed input before surfacing a retained stream error
            # on the next read. The byte-string result cannot carry both.
            return $result->{data} if $result->{transferred};
            return $operation eq 'getc' ? undef : '' if $result->{status} == _NBIO_EOF;
            _perlio_failure($result, $operation, 0);
            _perlio_wait($state, $result, $deadline, $operation);
            next;
        }
        my $count = CORE::sysread($state->handle, my $bytes, $size);
        return $count || $operation ne 'getc' ? $bytes : undef if defined $count;
        my $errno = _errno();
        next if $errno == EINTR;
        die _os_error($operation, $errno) unless $errno == EAGAIN || $errno == EWOULDBLOCK;
        _wait($state, XPerl::Task::_READ(), $deadline, $operation);
    }
}

sub write ($class, $handle, $bytes, $timeout = undef) {
    return _write_request($handle, $bytes, $timeout, 0, 1);
}

sub write_all ($class, $handle, $bytes, $timeout = undef) {
    return _write_request($handle, $bytes, $timeout, 1, 1);
}

sub write_bytes ($class, $handle, $bytes, $timeout = undef) {
    return _write_request($handle, $bytes, $timeout, 0, 0);
}

sub write_all_bytes ($class, $handle, $bytes, $timeout = undef) {
    return _write_request($handle, $bytes, $timeout, 1, 0);
}

sub print ($class, $handle, $values, $timeout = undef) {
    return _print_request($handle, $values, $timeout, 'print', (caller(0))[8, 9]);
}

sub say ($class, $handle, $values, $timeout = undef) {
    return _print_request($handle, $values, $timeout, 'say', (caller(0))[8, 9]);
}

sub printf ($class, $handle, $format, $values, $timeout = undef) {
    die _error('printf', 'The format must be a defined string')
        unless defined $format && !ref($format);
    die _error('printf', 'The values must be an array reference')
        unless (reftype($values) // '') eq 'ARRAY';
    return _print_request($handle, [$format, @$values], $timeout, 'printf',
        (caller(0))[8, 9]);
}

# The hint bit that "use locale" sets in $^H.
use constant _HINT_LOCALE => 0x00000004;

sub _output_formatter ($hints, $warning_bits) {
    my $locale = ($hints // 0) & _HINT_LOCALE ? 1 : 0;
    my $key = (defined $warning_bits ? "bits:$warning_bits" : 'global') . ":locale:$locale";
    return $output_formatters{$key} if exists $output_formatters{$key};
    local $@;
    local ${^ERROR_OBJ};
    # Compile core output with the caller's warning policy and locale scope.
    # A fixed wrapper would use this module's policy for undefined and
    # wide-character values, and its own number formatting.
    my $formatter = eval q{
        BEGIN {
            ${^WARNING_BITS} = $warning_bits;
            if ($locale) { require locale; locale->import }
        }
        sub ($capture, $values, $operation) {
            if ($operation eq 'say') { CORE::say {$capture} @$values }
            elsif ($operation eq 'printf') { CORE::printf {$capture} @$values }
            else { CORE::print {$capture} @$values }
        }
    };
    die ${^ERROR_OBJ} unless defined $formatter;
    return $output_formatters{$key} = $formatter;
}

sub _print_request ($handle, $values, $timeout, $operation, $hints, $warning_bits) {
    die _error($operation, 'The values must be an array reference')
        unless (reftype($values) // '') eq 'ARRAY';
    my $text = _text_mode($handle, 1);
    my $snapshot = '';
    # Core output supplies stringification, separators and warnings before
    # the task starts. The scalar handle cannot wait for external IO.
    CORE::open(my $capture, $text ? '>:utf8' : '>:raw', \$snapshot)
        or die _os_error($operation, _errno());
    _output_formatter($hints, $warning_bits)->($capture, $values, $operation);
    CORE::close($capture) or die _os_error($operation, _errno());
    utf8::decode($snapshot) if $text;
    return _write_request($handle, $snapshot, $timeout, 1, 1, $operation);
}

sub _write_request ($handle, $bytes, $timeout, $all, $characters, $operation = 'write') {
    my $probe = 0;
    my $perlio = _perlio_available();
    my $state = $perlio ? XPerl::Async::IO::Worker::_known_state($handle) : undef;
    $state //= do {
        return _memory_write($handle, $bytes, $characters, $operation)
            if _memory_handle($handle);
        _state($handle, SOCK_STREAM, $perlio);
    };
    my $text = $characters && $perlio && _text_mode($handle, 1);
    if ($text) {
        die _error('write', 'The payload must be a defined string')
            unless defined $bytes && !ref($bytes);
        utf8::upgrade($bytes);
        utf8::encode($bytes);
    }
    else {
        $bytes = _bytes($bytes);
    }
    my $deadline = _deadline($timeout, \$probe);
    return _write_task($state, $bytes, $deadline, $all, $probe, $text, $operation)
        if $perlio && _steppable($state);
    return _write($state, $bytes, $deadline, $all, $probe, $perlio, $text, $operation);
}

sub _perlio_call ($operation, $progress, $attempt) {
    if ($has_sigpipe && _signal_guard_available()) {
        my ($result) = _guarded_syscall($operation, $progress, $attempt);
        return $result;
    }
    die _error($operation, 'Layered I/O in child threads requires native SIGPIPE protection',
        0, $progress) if $has_sigpipe && $INC{'threads.pm'} && threads->tid;
    local $SIG{PIPE} = 'IGNORE' if $has_sigpipe;
    return $attempt->();
}

sub _perlio_failure ($result, $operation, $progress) {
    return if $result->{status} >= 0;
    die _error($operation, 'The PerlIO stack does not support this nonblocking operation',
        $result->{error}, $progress) if $result->{status} == _NBIO_UNSUPPORTED;
    die _os_error($operation, $result->{error}, $progress);
}

sub _perlio_wait ($state, $result, $deadline, $operation, $progress = 0) {
    die _error($operation, 'Invalid PerlIO wait dependency', 0, $progress)
        unless $result->{status} == _NBIO_WAIT
            && $result->{fd} == ($state->file ? $state->notification_fd : $state->fd)
            && $result->{events} && !($result->{events} & ~3);
    if ($state->file) {
        _check($state, $operation, $progress);
        if (!$state->{notification}) {
            CORE::open(my $notification, '<&', $state->notification_fd)
                or die _os_error($operation, _errno(), $progress);
            CORE::binmode($notification, ':raw') or die _os_error($operation, _errno(), $progress);
            $state->{notification} = $notification;
        }
        _wait(_state($state->{notification}), $result->{events}, $deadline, $operation, $progress);
        _check($state, $operation, $progress);
        return;
    }
    _wait($state, $result->{events}, $deadline, $operation, $progress);
}

sub flush ($class, $handle, $timeout = undef) {
    return _memory('flush', sub { return undef }) if _memory_handle($handle);
    die _error('flush', 'Nonblocking PerlIO support is unavailable')
        unless _perlio_available();
    return _flush(_state($handle, SOCK_STREAM, 1), _deadline($timeout));
}

async sub _flush ($state, $deadline) {
    _claim($state, 'writer', 'flush');
    defer { $state->set_writer(undef) }
    _drain_perlio($state, $deadline, 'flush', 0);
    return undef;
}

sub finish ($class, $handle, $timeout = undef) {
    return _memory('finish', sub { return undef }) if _memory_handle($handle);
    die _error('finish', 'Nonblocking PerlIO support is unavailable')
        unless _perlio_available();
    return _finish(_state($handle, SOCK_STREAM, 1), _deadline($timeout));
}

async sub _finish ($state, $deadline) {
    _claim($state, 'writer', 'finish');
    defer { $state->set_writer(undef) }
    _finish_perlio($state, $deadline, 'finish');
    return undef;
}

sub _finish_perlio ($state, $deadline, $operation) {
    while (1) {
        _check($state, $operation);
        my $result = _perlio_call($operation, 0, sub {
            return XPerl::Async::IO::Worker::_perlio_finish($state->handle);
        });
        return if $result->{status} == _NBIO_DONE;
        _perlio_failure($result, $operation, 0);
        _perlio_wait($state, $result, $deadline, $operation);
    }
}

sub close ($class, $handle, $timeout = undef) {
    return _memory('close', sub {
        CORE::close($handle) or die _os_error('close', _errno());
        return 1;
    }) if _memory_handle($handle);
    die _error('close', 'Nonblocking PerlIO support is unavailable')
        unless _perlio_available();
    my $state = _state($handle, SOCK_STREAM, undef);
    my $info = $state->file
        ? XPerl::Async::IO::Worker::_file_info($handle) : undef;
    _check_layers($handle, 1) unless $info && $info->{phase};
    return _close_async($state, _deadline($timeout));
}

sub _check_close ($state) {
    return unless $state->socket;
    my $result = XPerl::Async::IO::Worker::_perlio_close_check($state->handle);
    _perlio_failure($result, 'close', 0);
}

async sub _close_async ($state, $deadline) {
    _check($state, 'close');
    die _error('close', 'An I/O operation is active')
        if _active($state) || $state->closing;
    _check_close($state);
    $state->set_closing(1);
    $state->set_reader(1);
    $state->set_writer(1);
    defer {
        $state->set_closing(0);
        $state->set_reader(undef);
        $state->set_writer(undef);
    }
    if ($state->file) {
        require XPerl::Async::IO::File;
        return XPerl::Async::IO::File->_close_owned($state, $deadline);
    }
    _finish_perlio($state, $deadline, 'close');
    _check_close($state);
    my $closed = _close_state($state);
    die _os_error('close', _errno()) unless $closed;
    return 1;
}

sub _drain_perlio ($state, $deadline, $operation, $progress) {
    while (1) {
        _check($state, $operation, $progress);
        my $result = _perlio_call($operation, $progress, sub {
            return XPerl::Async::IO::Worker::_perlio_flush($state->handle);
        });
        return if $result->{status} == _NBIO_DONE;
        _perlio_failure($result, $operation, $progress);
        _perlio_wait($state, $result, $deadline, $operation, $progress);
    }
}

sub _bytes ($bytes, $operation = 'write') {
    die _error($operation, 'The payload must be a defined byte string')
        unless defined $bytes && !ref($bytes) && utf8::downgrade($bytes, 1);
    return $bytes;
}

sub _signal_guard_available () {
    return $signal_guard if defined $signal_guard;
    local $@;
    local ${^ERROR_OBJ};
    $signal_guard = eval {
        require XPerl::Async::IO::Worker;
        XPerl::Async::IO::Worker::_sigpipe_available();
    } ? 1 : 0;
    return $signal_guard;
}

sub _guarded_write ($state, $bytes, $offset, $operation = 'write') {
    my $size = length($bytes) - $offset;
    $size = _IO_CHUNK if $size > _IO_CHUNK;
    return _guarded_syscall($operation, $offset, sub {
        return CORE::syswrite($state->handle, $bytes, $size, $offset);
    });
}

sub _guarded_syscall ($operation, $progress, $syscall) {
    local $@;
    local ${^ERROR_OBJ};
    my $guard = XPerl::Async::IO::Worker::_sigpipe_guard();
    die _os_error($operation, _errno(), $progress) unless $guard;
    my ($count, $errno);
    my $ok = eval {
        $count = $syscall->();
        $errno = defined $count ? 0 : _errno();
        1;
    };
    my $failure = $ok ? undef : (${^ERROR_OBJ} // $@);
    # Release before returning to the write loop: its next step may await.
    XPerl::Async::IO::Worker::_sigpipe_release($guard);
    die $failure unless $ok;
    return ($count, $errno);
}

sub _send_datagram_once ($state, $bytes, $address) {
    my $flags = $no_signal // 0;
    my $send = sub {
        return defined $address
            ? CORE::send($state->handle, $bytes, $flags, $address)
            : CORE::send($state->handle, $bytes, $flags);
    };
    if (!defined $no_signal && $has_sigpipe) {
        return _guarded_syscall('udp_send', 0, $send)
            if _signal_guard_available();
        die _error('udp_send', 'Sends in child threads require native SIGPIPE protection')
            if $INC{'threads.pm'} && threads->tid;
        local $SIG{PIPE} = 'IGNORE';
        my $count = $send->();
        return ($count, defined $count ? 0 : _errno());
    }
    my $count = $send->();
    return ($count, defined $count ? 0 : _errno());
}

sub _write_once ($state, $bytes, $offset, $operation = 'write') {
    my $count;
    if ($state->socket && defined $no_signal) {
        # send has no offset argument. Bound the temporary slice instead of
        # repeatedly copying an entire remaining payload after partial writes.
        $count = CORE::send($state->handle, substr($bytes, $offset, _IO_CHUNK), $no_signal);
    }
    else {
        # Blocking SIGPIPE on this thread makes broken pipes safe in ithreads
        # without changing the process-wide signal handler.
        return _guarded_write($state, $bytes, $offset, $operation)
            if $has_sigpipe && _signal_guard_available();
        # Child interpreters cannot change the native signal disposition.
        # Decline writes which could kill the process instead of failing a task.
        die _error($operation, 'Writes in child threads require native SIGPIPE protection', 0, $offset)
            if $has_sigpipe && $INC{'threads.pm'} && threads->tid;
        local $SIG{PIPE} = 'IGNORE' if $has_sigpipe;
        my $size = length($bytes) - $offset;
        $size = _IO_CHUNK if $size > _IO_CHUNK;
        $count = CORE::syswrite($state->handle, $bytes, $size, $offset);
        return ($count, defined $count ? 0 : _errno());
    }
    return ($count, defined $count ? 0 : _errno());
}

my %_print_result = (print => 1, printf => 1, say => 1);

sub _write_task ($state, $bytes, $deadline, $all, $probe, $text, $operation) {
    return XPerl::Task::_step_task(\&XPerl::Async::IO::Worker::_write_step,
        XPerl::Async::IO::Worker::_write_op($state, $bytes, $deadline, $all,
            $probe, $text, $operation, _WRITE_BURST, $_print_result{$operation}));
}

async sub _write ($state, $bytes, $deadline, $all, $probe = 0, $perlio = 0, $characters = 0, $operation = 'write') {
    _claim($state, 'writer', $operation);
    defer { $state->set_writer(undef) }
    if ($state->file && length($bytes)) {
        require XPerl::Async::IO::File;
        XPerl::Async::IO::File->_align_output($state, $deadline, $operation);
    }
    my $offset = 0;
    my $progress = 0;
    my $length = length($bytes);
    my $remaining = _WRITE_BURST;
    while ($offset < $length) {
        # A writable peer can consume a large payload without any readiness
        # wait. Bound each turn, including interrupted writes, so other tasks
        # can run. Each attempt already has a byte cap. Keep suspension here,
        # outside the low-level write helper used by TLS. Zero-time calls
        # keep their immediate probe semantics.
        if (!$remaining && !$probe) {
            die _timeout_error($operation, $progress)
                if defined $deadline && XPerl::Task::_now() >= $deadline;
            cede;
            die _timeout_error($operation, $progress)
                if defined $deadline && XPerl::Task::_now() >= $deadline;
            $remaining = _WRITE_BURST;
        }
        _check($state, $operation, $progress);
        --$remaining;
        if ($perlio) {
            my $result = _perlio_call($operation, $progress, sub {
                return $characters
                    ? XPerl::Async::IO::Worker::_perlio_write($state->handle, $bytes, $offset, 1)
                    : XPerl::Async::IO::Worker::_perlio_write($state->handle, $bytes, $offset);
            });
            $offset += $result->{transferred};
            $progress += $characters ? $result->{characters} : $result->{transferred};
            _perlio_failure($result, $operation, $progress);
            if ($result->{transferred}) {
                last unless $all;
                next;
            }
            _perlio_wait($state, $result, $deadline, $operation, $progress);
            $remaining = _WRITE_BURST;
            next;
        }
        my ($count, $errno) = $operation eq 'write'
            ? _write_once($state, $bytes, $offset)
            : _write_once($state, $bytes, $offset, $operation);
        if (defined $count) {
            die _error($operation, 'Write made no progress', 0, $offset) unless $count;
            $offset += $count;
            $progress = $offset;
            return $offset unless $all;
            next;
        }
        next if $errno == EINTR;
        die _os_error($operation, $errno, $offset)
            unless $errno == EAGAIN || $errno == EWOULDBLOCK;
        _wait($state, XPerl::Task::_WRITE(), $deadline, $operation, $offset);
        $remaining = _WRITE_BURST;
    }
    _drain_perlio($state, $deadline, $operation, $progress) if $perlio && $offset;
    return $operation =~ /\A(?:print|printf|say)\z/ ? 1 : $progress;
}

sub accept ($class, $handle, $timeout = undef) {
    return _accept(_state($handle), _deadline($timeout));
}

async sub _accept ($state, $deadline) {
    _claim($state, 'reader', 'accept');
    defer { $state->set_reader(undef) }
    while (1) {
        _check($state, 'accept');
        my $address = CORE::accept(my $client, $state->handle);
        if (defined $address) {
            my $ok = eval { _state($client); 1 };
            if (!$ok) {
                my $error = ${^ERROR_OBJ} // $@;
                CORE::close($client);
                die $error;
            }
            return $client;
        }
        my $errno = _errno();
        next if $errno == EINTR;
        die _os_error('accept', $errno)
            unless $errno == EAGAIN || $errno == EWOULDBLOCK;
        _wait($state, XPerl::Task::_READ(), $deadline, 'accept');
    }
}

sub connect ($class, $handle, $address, $timeout = undef) {
    return _connect(_state($handle), "$address", _deadline($timeout));
}

async sub _connect ($state, $address, $deadline) {
    _claim($state, 'writer', 'connect');
    defer { $state->set_writer(undef) }
    die _os_error('connect', EISCONN) if defined CORE::getpeername($state->handle);
    return 1 if CORE::connect($state->handle, $address);
    my $errno = _errno();
    die _os_error('connect', $errno)
        unless $errno == EINPROGRESS || $errno == EWOULDBLOCK || $errno == EALREADY || $errno == EINTR;
    _wait($state, XPerl::Task::_WRITE(), $deadline, 'connect');
    _check($state, 'connect');
    my $option = CORE::getsockopt($state->handle, SOL_SOCKET, SO_ERROR);
    die _os_error('connect', _errno(), 0, 'Cannot read connection status') unless defined $option;
    my $error = unpack('i', $option);
    if ($error) {
        die _os_error('connect', $error, 0, 'Connect failed');
    }
    return 1;
}

sub close_now ($class, $handle) {
    return CORE::close($handle) if _memory_handle($handle);
    # A rejected layer change must not prevent closing the original handle.
    return _close_state(_state($handle, SOCK_STREAM, undef));
}

sub _close_state ($state) {
    $state->set_closed(1);
    _forget($state);
    XPerl::Async::IO::Worker::_file_teardown($state->handle) if $state->file;
    XPerl::Task::_io_closed($state->handle);
    XPerl::Task::_io_closed($state->{notification}) if $state->{notification};
    return _perlio_call('close', 0, sub { return CORE::close($state->handle) });
}

# The worker extension starts the usual read or write without Perl: plain
# arguments on a socket or pipe whose identity check still holds. It passes
# anything else to these subs, which validate it and report errors.
if (_perlio_available()) {
    no strict 'refs';
    no warnings 'redefine';
    for my $name (qw(read read_bytes write write_all write_bytes write_all_bytes)) {
        *{"_pp_$name"} = \&$name;
        *$name = \&{"XPerl::Async::IO::Worker::_request_$name"};
    }
    *_new_state = \&XPerl::Async::IO::Worker::_new_state;
    *_registered_state = \&XPerl::Async::IO::Worker::_registered_state;
    *_register_state = \&XPerl::Async::IO::Worker::_register_state;
    *_forget = \&XPerl::Async::IO::Worker::_forget_state;
    # The extension keeps its state accessors in its own package, so loading
    # it for another service cannot replace those of hash states.
    my $accessors = \%XPerl::Async::IO::Worker::HandleState::;
    for my $name (grep { defined &{"XPerl::Async::IO::Worker::HandleState::$_"} } keys %$accessors) {
        *{"XPerl::Async::IO::HandleState::$name"} = \&{"XPerl::Async::IO::Worker::HandleState::$name"};
    }
}
else {
    _hash_state_accessors();
}

# Without the worker extension a handle state keeps every field in its
# hash. The extension's accessors read the same fields from a structure.
sub _new_state ($fields) { return bless $fields, 'XPerl::Async::IO::HandleState' }

sub _hash_state_accessors () {
    no strict 'refs';
    my $package = 'XPerl::Async::IO::HandleState';
    for my $field (qw(closed closing tls reader writer verified verified_until
            handle key fd device inode socket file notification_fd)) {
        *{"${package}::$field"} = sub ($state) { $state->{$field} };
    }
    for my $field (qw(closed closing tls reader writer)) {
        *{"${package}::set_$field"} = sub ($state, $value) {
            if (defined $value) { $state->{$field} = $value }
            else { delete $state->{$field} }
        };
    }
    for my $field (qw(reader writer)) {
        *{"${package}::set_weak_$field"} = sub ($state, $task) {
            weaken($state->{$field} = $task);
        };
    }
    *{"${package}::set_verified"} = sub ($state, $generation, $until) {
        @$state{qw(verified verified_until)} = ($generation, $until);
    };
    *{"${package}::DESTROY"} = sub ($state) { _forget($state) };
}

# XPerl::Async::IO::HandleState is an implementation class: direct use is
# unsupported and its interface may change. A state records a handle's
# identity and the operations that hold it. Its claims name a direction.
package XPerl::Async::IO::HandleState;

# The identity fields as the record XPerl::Task::_io_valid checks.
sub io_record ($state) {
    return { handle => $state->handle, fd => $state->fd,
        device => $state->device, inode => $state->inode };
}

sub claim ($state, $direction) {
    return $direction eq 'reader' ? $state->reader
        : $direction eq 'writer' ? $state->writer
        : die XPerl::Async::IO::_error('handle', "Unknown I/O direction $direction");
}

sub set_claim ($state, $direction, $value) {
    return $direction eq 'reader' ? $state->set_reader($value)
        : $direction eq 'writer' ? $state->set_writer($value)
        : die XPerl::Async::IO::_error('handle', "Unknown I/O direction $direction");
}

sub set_weak_claim ($state, $direction, $task) {
    return $direction eq 'reader' ? $state->set_weak_reader($task)
        : $direction eq 'writer' ? $state->set_weak_writer($task)
        : die XPerl::Async::IO::_error('handle', "Unknown I/O direction $direction");
}

1;

=head1 NAME

XPerl::Async::IO - experimental task-based layered I/O for sockets, pipes and files

=head1 SYNOPSIS

    use async;
    use XPerl::Async::IO;

    async sub echo($socket) {
        while (length(my $bytes = await XPerl::Async::IO->read(
            $socket, 8192,
        ))) {
            await XPerl::Async::IO->write_all($socket, $bytes);
        }
        await XPerl::Async::IO->close($socket);
    }

    run(echo($connected_socket));

=head1 DESCRIPTION

These operations return L<XPerl::Task> objects. A syscall which would block
waits for readiness and retries while other tasks run. The default task
driver waits for sockets, pipes and timers together. Stream operations do
not create worker threads. This is a prototype, not a stable public API.

Pass a real stream-socket or pipe handle reference. On supported Unix
builds, reads, writes and flushes use the native nonblocking PerlIO API.
Audited C<:unix>, C<:perlio>, C<:crlf> and C<:encoding> stacks using one of
Encode's native codecs are supported: UTF-8, the table-driven codecs such
as ISO-8859-1 and Shift_JIS, and UTF-16 and UTF-32. Buffered input is
consumed before waiting for descriptor readiness. Unknown layers,
C<:stdio>, C<:utf8> alone and codecs written in Perl are rejected.
The effective stack is checked again on every native attempt.
C<:via> layers run Perl callbacks that read and write the handle
synchronously, and C<:stdio> buffering hides readiness from the driver, so
neither can wait for IO without blocking every task.

Handles opened on a scalar, as in C<open($fh, '<', \$text)>, never wait.
The read, write, record, position, C<flush>, C<finish>, C<close>,
C<close_now> and C<binmode> methods complete them at once with the result
of the corresponding builtin, honouring the handle's layers, C<$/>, C<$,>
and C<$\>. Code written for async IO can therefore be tested with
in-memory handles. Byte methods require a binary in-memory handle, and
C<accept> and C<connect> reject one.

The default operations follow the handle's string semantics. An encoding
handle accepts and returns Perl character strings; lengths and progress
counts measure characters. Pass text directly to C<write> or C<write_all>
and use returned text directly, without caller-side encoding or decoding.
Binary handles accept and return byte strings and count bytes.

C<read_bytes>, C<write_bytes> and C<write_all_bytes> expose the native byte
representation for protocol adapters. With an encoding layer those bytes
are PerlIO's internal UTF-8 representation. Explicit byte reads can split
a character. Do not mix byte and text access inside an unfinished unit;
text input diagnoses invalid internal UTF-8 and retains it for byte recovery.

C<:crlf> translates newlines while preserving a trailing CR across input
waits. Write counts measure logical input before newline expansion.
Translation can sit below an encoding layer, as in C<:crlf:encoding(UTF-8)>,
or above it, as in C<:encoding(UTF-16LE):crlf>. UTF-16 and UTF-32 need it
above, for blocking I/O too, because their newlines are not single bytes.

Builds without the native adapter retain the raw descriptor path for
byte-oriented C<:unix>, C<:perlio>, C<:stdio> and binary C<:crlf> handles.
That path bypasses buffering; do not mix it with buffered synchronous IO.
The readiness-only, accept and connect methods retain their raw-handle
contract. Raw transport takeover, including a TLS upgrade, rejects retained
PerlIO input or output instead of bypassing it. Consume buffered input and
drain output before switching transports. On a shared duplex PerlIO stack,
socket writes are rejected while unread input or a partial decoder prefix remains;
consume that input before switching direction. Ordinary Perl socket handles
normally use separate input and output stacks.
Tied handles are unsupported. Regular files must be opened through this
module's C<open> or C<sysopen> methods, or taken from an ordinary handle
with C<adopt>. Their native worker transport sits below the buffering and
encoding layers, so the same character and record operations apply.
L<XPerl::Async::IO::DNS> provides system name resolution as a separate adapter.
L<XPerl::Async::IO::TLS> upgrades connected sockets for verified encrypted I/O.
L<XPerl::Async::IO::Disk> provides separate filesystem and positional byte
operations. Both file adapters run filesystem calls on native workers
rather than treating disk readiness as asynchronous IO.
This initial transport requires working nonblocking sockets or pipes.
On Windows that means sockets, since Perl cannot make an anonymous pipe
nonblocking. Supported Linux and Windows MSVC builds use the bundled
libuv event service, with L<IO::Poll> as a fallback. The event backend is
an implementation choice, independent of
task suspension and the public I/O operations.

An operation retains its handle, and a write captures its input string when
requested. Reassigning either argument afterward does not redirect the
operation. Nonblocking mode is enabled when requesting an operation and
is left enabled. This affects aliases of the same underlying descriptor.
The caller remains responsible for closing the handle.

Use C<XPerl::Async::IO-E<gt>close_now> to abandon pending operations. Do not close,
reopen, reconfigure or replace the handle through an alias during an
operation. Descriptor and file-identity checks detect many such changes,
but are not a portable handle-generation mechanism. The native backend
checks each delivered event and each I/O syscall. Quiet handles are
checked by a scan, which runs only after the interpreter has closed or
replaced some descriptor, so a program with many idle operations does not
pay for it on every turn. While tasks are runnable, scans are at least 64
task dispatches apart; blocking waits and explicit probes can scan sooner.
A handle closed or replaced through Perl, including C<POSIX::close> and
C<POSIX::dup2>, can therefore take that many dispatches to be detected.
C code that closes descriptors without going through the interpreter is
noticed only by a fallback scan, made at most once a second while the
driver is busy. Timeout or cancellation can finish the operation first.

=head1 OPERATIONS

These class methods return tasks except for C<close_now> and C<fileno>.
An optional timeout
is expressed in seconds and may be fractional. Omit it, or pass undef, to
wait indefinitely. A timeout uses one deadline established when the
operation is requested, throughout the operation. A zero timeout permits
immediate progress without waiting.

=over 4

=item open($mode, $path, $timeout = undef)

Open a regular file and return a real Perl filehandle. Modes C<E<lt>>,
C<E<gt>>, C<E<gt>E<gt>> and their C<+> variants accept an optional layer
specification, for example C<E<lt>:encoding(UTF-8)>. With no explicit
specification, the caller's lexical C<open> defaults apply. An update file
requires matching input and output defaults. Pathnames are literal and
never interpreted as commands. UTF-8 flagged paths use their UTF-8 bytes.

The request captures the pathname and retains its current directory for a
relative path. Later C<chdir> calls or renaming that directory do not
redirect the request. Opening and data IO run on native threads. Codec
callbacks run on the owning interpreter. Each live file has a notification
pipe. Where the libuv backend is built, its operations run on libuv's
thread pool and share the interpreter's disk share with
L<XPerl::Async::IO::Disk>, one operation per file at a time. Elsewhere
it has a dedicated worker thread. Close files promptly to release them.

The returned handle remains nonblocking. Ordinary synchronous reads can
report C<EAGAIN> while a worker request is pending. The async methods wait
and retry through the same layer state. Use awaited C<close> for graceful
completion of pending output and physical close.
Cancellation does not undo file creation or truncation that a worker has
already started.

Only regular files are accepted. Duplicating a handle with C<open>'s
C<E<lt>&> or C<E<gt>&> modes returns an ordinary synchronous handle on a
new descriptor, starting at the async file's logical position. Wait for
pending output to finish first; a duplicate cannot be made while a worker
request is in flight. Transferring a handle to another interpreter, raw
descriptor IO and external descriptor changes are unsupported. Reads and
writes share one position and cannot run
concurrently on the same file. Switching to output aligns the file at the
logical read position, including buffered read-ahead.

=item sysopen($path, $flags, $permissions = 0666, $timeout = undef)

Open a regular file with C<Fcntl> flags and permission bits, returning the
same worker-backed handle as C<open>. The process umask applies. Caller
lexical layer defaults apply. Append output uses actual C<O_APPEND> writes.

=item adopt($handle, $timeout = undef)

Return a worker-backed handle for an ordinary handle already open on a
regular file, such as STDIN redirected from a file. The new handle starts
at the original handle's logical position and then keeps its own. The
original handle stays open and usable. Its access mode and append flag
follow the original descriptor. Caller lexical layer defaults apply, as
for C<open>; the original handle's layers are not copied.

Input the original handle has read ahead, including bytes an encoding
layer holds, is given back first, so reads through either handle
continue where the original left off. Unwritten output is refused, since
writing it would block; flush it before adopting. Pipes, sockets,
in-memory and tied handles and handles that are already async files are
rejected.

On Linux the adopted file is reopened through F</proc/self/fd> and gets
its own open file description. Elsewhere it is a duplicate descriptor,
which shares the original's file offset: duplicating the adopted file or
appending through it then moves the original handle's position too.

=item seek($handle, $offset, $whence, $timeout = undef)

Move a worker-backed regular file's position and return true. Use
C<SEEK_SET>, C<SEEK_CUR> or C<SEEK_END> from C<Fcntl>. Seeking from the end
prepares file-size metadata on the worker before changing the layered
position. Cancellation or failure during that preparation preserves input.
A subsequent operation issues a fresh metadata request.

Encoding and newline layers use their ordinary seek rules. Use positions
returned by C<tell> as opaque cookies. Arbitrary character offsets and
relative offsets within transformed text are not portable.

=item tell($handle, $timeout = undef)

Return the logical position of a worker-backed regular file, accounting
for buffering and supported encoding/newline layers. This returns a task:
reconciling codec buffers or append output may need to await a worker.
Seek and tell own both IO directions until completion.

An interrupted record read can retain an unreturned prefix in its layer.
Tell and relative seeks stay exact while that prefix is consumed in another
record mode or through ordinary reads, matching synchronous IO at the same
point, including through C<:crlf> and UTF-8 decoding. One case remains: a
prefix that mixes CRLF and LF line endings within one buffer of a
C<:crlf:encoding(UTF-8)> stack, where the CRLF layer no longer holds those
bytes. A position inside such a buffer has no known cookie, so tell and
relative seeks fail until the prefix is drained. An absolute seek to a saved
cookie always works.

=item read($handle, $length, $timeout = undef)

Read at most C<$length> characters from a text handle, or bytes from a
binary handle. Return a Perl string, or an empty string at EOF. Text reads
retain incomplete input in the layer and never return half a character.
A zero length returns an empty string without consuming input.
The length must be an integer from zero through 2147483647.
Reads use bounded buffers. A result can be shorter than requested even
when more input is available. Keep reading to collect a larger message.

=item getc($handle, $timeout = undef)

Return one logical character, or undef at EOF. Binary handles return one
byte. A returned C<"0"> is input, so test definedness when looping.
Cancellation releases the reader direction and leaves incomplete decoder
input with the handle, as for C<read>.

=item eof($handle, $timeout = undef)

Return true when logical input has ended, or false when a character or byte
is available. This operation owns the reader direction and may wait for
input or EOF. It does not interpret temporary lack of input as EOF. Inspected
input stays in the internal record buffer and remains visible to ordinary
and async reads. Repeated probes do not consume it or advance line counts.

=item fileno($handle)

Return the descriptor number immediately, or undef for a closed handle,
following C<CORE::fileno>. This is a query and does not return a task.

=item binmode($handle, $layers = ':raw', $timeout = undef)

Drain pending output, apply the layer specification with C<CORE::binmode>,
and return true. Both directions must be idle and remain owned by this task
until it ends. Await the operation before requesting IO with the new layers.
Input read-ahead stays in its existing buffers beneath newly pushed layers.
The native adapter is required.

A cancelled or timed-out output drain leaves the original configuration
in place, with accepted output still retained. Layer modification itself
runs on the owning interpreter and follows ordinary PerlIO behavior,
including any layer callbacks. A layer that reads or writes while it is
pushed, such as C<:gzip> checking its header, cannot work on a nonblocking
handle and is refused. If the resulting stack is unsupported for
nonblocking IO, the operation diagnoses it after applying the configuration
and pops any layers it added beyond the original depth, so a refused
push leaves the handle usable. This is not a transactional layer
replacement: layers the specification popped or flags it changed stay
changed. Use C<close_now> for cleanup if the changed stack cannot
perform async IO.

=item readline($handle, $timeout = undef)

=item slurp($handle, $timeout = undef)

Return one record, or undef at EOF. C<readline> captures C<$/> when called:
a nonempty string includes the first complete separator in the result,
an empty string selects paragraph mode, a scalar reference selects a
positive fixed record length, and undef reads through EOF. Fixed lengths
count characters on text handles and bytes on binary handles, and must be
at most 2147483647. C<slurp> reads through EOF without consulting C<$/>,
including buffered read-ahead. An empty slurp returns C<""> once and then
undef, matching scalar C<readline> with an undefined separator.

Every call returns a task for one record, including calls made in list
context. Completed records increment the handle's input line number and
select that handle for C<$.>. The native PerlIO adapter is required.

Record reads install an internal C<async_record> layer above the existing
input stack. It retains an unreturned record across timeout or cancellation;
ordinary synchronous C<read>, C<getc> and C<readline> see the same prefix.
Changing separators rescans unconsumed input. An empty binary record layer
does not prevent subsequent raw transport takeover or a TLS upgrade;
retained input continues to prevent takeover.

The layer accumulates a complete record before returning it, using memory
proportional to that record and bounded read-ahead. Slurping accumulates the
remaining stream. A peer that never sends a separator or EOF can therefore
keep growing the buffer until cancellation, timeout or memory exhaustion.
Choose a bounded framing adapter when the protocol requires a hard buffer
limit. Literal separators use an incremental scan rather than rescanning
the retained prefix after every input chunk. Ordinary reads and completed
records release consumed buffer storage.

No input is delivered to the caller before a record completes. Timeout
progress is therefore zero; accumulated input stays with the handle.
Diagnostics identify C<readline> or C<slurp>, respectively.

=item print($handle, \@values, $timeout = undef)

=item say($handle, \@values, $timeout = undef)

    await XPerl::Async::IO->say($socket, ["Hello, ", $name], 5);

Write all formatted values through the handle's layers and return true.
The array reference separates output values from the optional timeout.
Perl's C<print> and C<say> supply stringification, output separators and
warnings. C<say> appends its newline and ignores C<$\>. Both methods honor
C<$,>; C<print> honors C<$\>. An empty array prints no values; C<say> then
emits a newline. Neither method implicitly supplies C<$_>.

Values, overloaded string representations and separators are captured when
the method is called. Later changes do not affect pending output. The
formatted snapshot occupies memory until the task ends. The operation owns
the writer direction throughout its write and drain, preventing output from
other operations on that handle from interleaving.

Timeout and IO failure diagnostics name C<print> or C<say>. Progress counts
the accepted prefix of the formatted snapshot, including separators and
the C<say> newline, in the handle's character or byte units. Accepted output
stays buffered after cancellation or timeout. Use C<flush> to drain it;
repeating the original print would repeat its accepted prefix.

Formatting follows the caller's warnings and C<use locale> scope, so
numbers use the locale's decimal point exactly as core output would.

=item printf($handle, $format, \@values, $timeout = undef)

    await XPerl::Async::IO->printf($fh, "%s %.2f\n", [$name, $cost]);

Format the values with Perl's C<printf> and write the result as C<print>
does, returning true. Like core C<printf>, it ignores C<$,> and C<$\>. The
format and values are captured when the method is called, and the same
warnings, locale, progress, timeout and cancellation rules apply as for
C<print>. Diagnostics name C<printf>.

=item write($handle, $bytes, $timeout = undef)

Accept one input prefix and return its character or byte count after
draining pending output. With buffering, accepted input may exceed the bytes already sent
when a timeout or permanent error occurs.
The result may be less than the payload length. Text input is accepted at
character boundaries so a caller can resume using C<substr($text, $count)>.
An empty payload returns zero without flushing. Binary handles reject
characters outside the byte range.

=item write_all($handle, $bytes, $timeout = undef)

Write the entire payload and return its character or byte length. Partial
writes retain the remaining suffix and wait for space as necessary. Only one writer may
be active per handle, so another task cannot interleave its output through
this API. Awaiting writes provides backpressure without an internal queue
of arbitrarily buffered output.

Successful writes drain the stack's currently encodable output before returning.
This does not finalize an incomplete character or a stateful transform.

Long writes periodically let other tasks run even when the peer keeps
accepting data. Repeated interrupted writes also let other tasks run.
The original deadline applies across these suspensions. A zero timeout
requests immediate progress and skips these voluntary suspensions.

=item read_bytes($handle, $length, $timeout = undef)

=item write_bytes($handle, $bytes, $timeout = undef)

=item write_all_bytes($handle, $bytes, $timeout = undef)

Use the corresponding operation with native byte strings, byte lengths and
byte progress counts even on encoding handles. These methods preserve the
low-level representation used by framing adapters. An explicit byte write
may supply an incomplete UTF-8 prefix, retained by the encoding layer until
later byte input completes it or finish applies its final-input policy.
These operations preserve the layer stack; they do not bypass it with
descriptor IO.

=item flush($handle, $timeout = undef)

Drain retained output through the native nonblocking PerlIO API. Return
undef when drained, waiting as necessary. This operation owns the writer
direction and can resume output retained after a cancelled or timed-out
write. It does not finalize a transform or close the descriptor. Builds
without the native adapter reject this operation.
An incomplete internal UTF-8 prefix can remain after a successful flush.
Supply the rest of that character before closing the stream.

=item finish($handle, $timeout = undef)

Finalize and drain output, then return undef while leaving the descriptor
open. Every output layer must explicitly support finish. UTF-8 encoding
layers apply their configured fallback to incomplete internal input, and
other encoding layers fail on it. A rejecting policy fails rather than
silently dropping the prefix.
Read-only handles have no output to finalize.

Finish owns the writer direction. Once native finalization begins, further
nonempty native writes fail even if finish times out or is cancelled. Retry
C<finish> or C<close>, or abandon the stream with C<close_now>. Completed
layers and their final output are not repeated. Finishing an already finished
open stream succeeds without producing more output. Finish does not perform
socket shutdown or end the reader direction.
Do not append output through synchronous routines or descriptor aliases
after starting finish. The descriptor remains physically open.

=item close($handle, $timeout = undef)

Finalize and drain output with C<finish>, then close the handle and return
true. The task requires both reader and writer directions to be idle and
owns both until it ends. Other consuming operations cannot start while it
is waiting. The native adapter is required.

Timeout or cancellation while waiting for output releases both claims and
leaves the handle open. Finalization cannot be undone, so resume with another
C<close> or C<finish>; new nonempty writes remain prohibited. A codec
failure also leaves the handle open unless a user callback closed it.
C<close_now> can explicitly abandon retained input after failed
finalization and report failure while closing the descriptor.

Only finalization and output draining are resumable. The final descriptor
close is an ordinary synchronous system operation. Its errors propagate,
and timeout or cancellation cannot undo a descriptor close already begun.
An enabled nonzero C<SO_LINGER> interval is rejected through the unsupported
operation diagnostic before finalization and checked again before close.
It could make the descriptor close wait for network progress. The setting
is left unchanged. The caller can disable linger and request close again.
A late rejection can follow completed finalization, so output may already
be finished even though the descriptor remains open. Zero-time linger is
preserved, including its platform-specific abort behavior. Aliases must not
change socket options while close is pending.

=item accept($listener, $timeout = undef)

Accept a connection and return its nonblocking socket handle. This occupies
the listener's reader direction until completion.

=item connect($socket, $packed_address, $timeout = undef)

Connect an existing socket to a packed socket address and return true.
The socket error status is checked after readiness. Hostname resolution
is deliberately separate. This occupies the socket's writer direction
until completion. Await connection completion before using that socket.

=item close_now($handle)

Fail pending readiness waits, then close the handle synchronously with
SIGPIPE protection. Return the result of Perl's C<close>.
Operations which have already been woken
check their saved handle identity before making another syscall.

=back

One consuming reader and one writer may run concurrently on a handle.
A second operation in either occupied direction fails when it starts.
Readiness waits do not acquire either direction. Outside an active driver,
operations stay unstarted until run or awaited, following normal task rules.

=head1 FILE EXAMPLE

This copies decoded lines through ordinary UTF-8 layers. The callers pass
Perl character strings directly. The cleanup block abandons either handle
if an operation fails; the normal path awaits graceful close.

    use xperl;
    use XPerl::Async::IO;

    my $copy = async sub () {
        my ($input, $output);
        defer {
            for my $handle ($output, $input) {
                XPerl::Async::IO->close_now($handle)
                    if $handle && defined fileno($handle);
            }
        }
        $input = await XPerl::Async::IO->open(
            '<:encoding(UTF-8)', 'input.txt');
        $output = await XPerl::Async::IO->open(
            '>:encoding(UTF-8)', 'output.txt');

        while (defined(my $line =
                await XPerl::Async::IO->readline($input))) {
            await XPerl::Async::IO->print($output, [$line]);
        }
        await XPerl::Async::IO->close($output);
        await XPerl::Async::IO->close($input);
    };

    run($copy->());

=head1 ERRORS AND CANCELLATION

I/O failures raise C<XPerl::Exception> objects containing diagnostics below
C<XPerl::Diagnostic::Error::IO::Async>. The diagnostic's C<operation>,
C<errno> and C<transferred> methods identify the operation, numeric system
error if available, and input units accepted before write failure. Text
operations count characters. Binary and explicit byte operations count
bytes. These values are stored as typed diagnostic parameters, so ordinary
exception hooks, rendering and serialization can inspect them. Timeouts have no
system errno. Unknown progress is distinct from a known zero count.
Invalid arguments fail when requesting the operation. Runtime failures
belong to the returned task.

Protocol layers can add an operation-context diagnostic with their own
progress, while retaining the underlying failure and its captured stack.
Each affected operation receives its own exception envelope.
Readiness registration failures use the same context when a write has
already made progress. In these cases, the latest top-level
C<NOTE_ASYNC_IO_OPERATION> diagnostic records the public operation and
its progress. Read its C<operation>, C<transferred> and C<progress_known>
parameters through C<params>. Without a context note, those parameters
belong to the async I/O error diagnostic itself.

A broken pipe fails the task instead of terminating the process. Native
PerlIO attempts and explicit close use the extension's thread-local SIGPIPE
guard when supported, including in ithreads. A layered read can flush
pending output, so its native attempt is protected too. Raw descriptor
socket writes use C<MSG_NOSIGNAL> where available. Other raw writes use
the guard.
It restores the signal mask before any wait and preserves a signal already
pending on entry. If SIGPIPE was already pending, a failed write may leave
an additional signal pending. An explicit SIGPIPE sent during the guarded
syscall can be consumed too. This does not start a native worker thread.

Without that guard, the parent interpreter temporarily ignores SIGPIPE
around the syscall. Child ithreads cannot change its native handler, so
their native PerlIO operations require the guard. Raw socket writes can
instead use C<MSG_NOSIGNAL>. Unsupported operations in those child
interpreters fail before the syscall.

Cancellation unregisters the operation's readiness wait and releases its
reader or writer claim. It does not close the caller's handle or undo bytes
already transferred. A cancelled connect can leave a connection attempt
running in the kernel. Close the socket if abandoning that connection.
The standard task-cancellation exception reports cancellation, rather than
partial-write progress. Applications which cancel a write must assume a
prefix may have reached the peer.

With PerlIO buffering, a failed or cancelled write can leave accepted
output in the layer stack. Timeout and system-failure progress counts include
that accepted input in the operation's logical units. After a timeout,
C<flush> can drain accepted output before retrying the unaccepted suffix.
Do not replay the accepted prefix.
Cancellation supplies no accepted offset: draining retained output does not
tell the caller which suffix, if any, is safe to retry. Recovery then depends
on the application's protocol.

Permanent stream errors remain set. C<flush> does not clear them or promise
recovery from a system failure. Subsequent writes preserve the order of
retained output when the stream is usable. Await C<close> to finalize and
drain pending output before closing. C<close_now> abandons pending operations
and can discard output if flushing would block. Explicitly close abandoned
handles through this API: implicit Perl handle destruction uses ordinary
synchronous PerlIO signal behavior.

If a native read consumes bytes before detecting a permanent stream error,
it returns those bytes first. The retained error fails a later read. Codec
exceptions propagate without being converted to an errno failure.

When the root task finishes, the driver cancels its unfinished I/O work
before returning. Handles remain open until the caller closes them.

=head1 IMPLEMENTATION CLASSES

C<XPerl::Async::IO::HandleState> records a handle's identity and active reader and
writer claims. Its destruction removes the cached record. It is described
here to help with debugging. Direct use is unsupported, and its unstable
interface has no backward-compatibility guarantees.

The private native completion interface uses
C<XPerl::Diagnostic::Error::IO::Async::Limit> for capacity rejections.
Its C<resource>, C<limit>, C<used> and C<requested> methods describe the
capacity check. Retained usage includes requests and buffers awaiting
native retirement. These diagnostic details are experimental and have no
backward-compatibility guarantees.

=cut
