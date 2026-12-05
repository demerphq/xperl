package XPerl::Async::IO::TLS;
use v5.40;
use feature qw(async defer);
no warnings qw(experimental::builtin experimental::defer);
use builtin qw(blessed refaddr weaken cede);
use Symbol ();
use Socket ();
use Errno qw(EAGAIN EWOULDBLOCK EINTR EPIPE);
use XPerl::Async::IO ();
use XPerl::Task ();
use IO::Socket::SSL ();
our $VERSION = '0.02';

use constant {
    _INPUT_LIMIT  => 64 * 1024,
    _OUTPUT_LIMIT => 256 * 1024,
    _OUTPUT_BATCH => 112 * 1024,
    _BLOCK_BYTES  => 16 * 1024,
    _WIRE_BYTES   => 32 * 1024,
    _TURN_STEPS   => 16,
};

# OpenSSL opens these files after the options are saved, so a name must
# not depend on the current directory. On Windows that also rules out
# drive-relative names such as "C:x" and "\x".
sub _absolute ($name) {
    return $name =~ m{\A(?:[A-Za-z]:[\\/]|[\\/]{2}[^\\/])} if $^O eq 'MSWin32';
    return substr($name, 0, 1) eq '/';
}

sub _options ($options, $server) {
    require XPerl::Async::IO::Worker;
    die XPerl::Async::IO::_error('TLS', 'Thread-local SIGPIPE protection is unavailable')
        unless XPerl::Async::IO::Worker::_sigpipe_available();
    die XPerl::Async::IO::_error('TLS', 'Options must be a hash reference') unless ref($options) eq 'HASH';
    my %copy;
    for my $name (keys %$options) {
        my $value = $options->{$name};
        if ($name =~ /\ASSL_(?:ca_file|ca_path|cert_file|key_file)\z/) {
            die XPerl::Async::IO::_error('TLS', "$name requires an absolute pathname without NUL bytes")
                unless defined $value && !ref($value) && _absolute($value) && index($value, "\0") < 0;
            $copy{$name} = "$value";
        }
        elsif ($name eq 'SSL_alpn_protocols') {
            die XPerl::Async::IO::_error('TLS', 'ALPN protocols must be an array reference') unless ref($value) eq 'ARRAY';
            my @protocols;
            my $size = 0;
            for my $protocol (@$value) {
                my $bytes = XPerl::Async::IO::_bytes($protocol);
                die XPerl::Async::IO::_error('TLS', 'An ALPN protocol must contain 1 to 255 bytes')
                    unless length($bytes) && length($bytes) <= 255;
                $size += 1 + length($bytes);
                die XPerl::Async::IO::_error('TLS', 'ALPN protocols exceed their wire size limit') if $size > 65535;
                push @protocols, $bytes;
            }
            $copy{$name} = \@protocols;
        }
        elsif ($server && $name eq 'SSL_verify_mode' && defined $value && !ref($value)
            && ($value eq '0' || $value eq '3')) {
            $copy{$name} = 0 + $value;
        }
        else {
            die XPerl::Async::IO::_error('TLS', "Unsupported TLS option: $name");
        }
    }
    if ($server) {
        die XPerl::Async::IO::_error('TLS', 'A server requires certificate and key files')
            unless $copy{SSL_cert_file} && $copy{SSL_key_file};
        $copy{SSL_verify_mode} //= IO::Socket::SSL::SSL_VERIFY_NONE();
    }
    else {
        $copy{SSL_verify_mode} = IO::Socket::SSL::SSL_VERIFY_PEER();
        $copy{SSL_verifycn_scheme} = 'http';
    }
    $copy{SSL_server} = $server;
    $copy{SSL_startHandshake} = 0;
    # We send close notifications through our guarded shutdown operation.
    # The library's automatic reply temporarily ignores SIGPIPE process-wide,
    # which would discard a signal that was already pending on entry.
    $copy{SSL_on_peer_shutdown} = sub { return 0 };
    return \%copy;
}

sub client ($class, $socket, $hostname, $options = {}, $timeout = undef) {
    die XPerl::Async::IO::_error('TLS', 'A nonempty ASCII hostname is required for verification')
        unless defined $hostname && !ref($hostname) && length($hostname) && $hostname !~ /[^\x21-\x7e]/;
    my $copy = _options($options, 0);
    $copy->{SSL_hostname} = "$hostname";
    $copy->{SSL_verifycn_name} = "$hostname";
    return _upgrade(XPerl::Async::IO::_state($socket), $copy, _clock($timeout));
}

sub server ($class, $socket, $options, $timeout = undef) {
    my $copy = _options($options, 1);
    return _upgrade(XPerl::Async::IO::_state($socket), $copy, _clock($timeout));
}

# Capture the library result and retry status. Restore the native signal
# guard before returning to task code.
sub _attempt ($action) {
    local $@;
    local ${^ERROR_OBJ};
    my $guard = XPerl::Async::IO::Worker::_sigpipe_guard();
    die XPerl::Async::IO::_os_error('TLS signal guard', XPerl::Async::IO::_errno()) unless $guard;
    my ($value, $mask, $message, $errno);
    my $ok = eval {
        $value = $action->();
        my $error = $IO::Socket::SSL::SSL_ERROR;
        $mask = defined $error && $error eq IO::Socket::SSL::SSL_WANT_READ() ? XPerl::Task::_READ()
            : defined $error && $error eq IO::Socket::SSL::SSL_WANT_WRITE() ? XPerl::Task::_WRITE() : 0;
        $message = defined $error ? "$error" : 'TLS operation failed';
        $errno = XPerl::Async::IO::_errno();
        1;
    };
    my $failure = $ok ? undef : (${^ERROR_OBJ} // $@);
    XPerl::Async::IO::Worker::_sigpipe_release($guard);
    die $failure unless $ok;
    return [$value, $mask, $message, $errno];
}

sub _abandon ($state) {
    local $@;
    local ${^ERROR_OBJ};
    eval { _close($state) };
}

# OpenSSL uses memory BIOs, never the real socket. The virtual handle only
# collects ciphertext. A transport task handles readiness for both directions,
# so socket backpressure cannot stop the SSL reader from processing input.
sub _active ($state) { return $state->reader || $state->writer }

sub _map_error ($failure, $operation, $transferred) {
    return XPerl::Async::IO::_operation_error($failure, $operation, $transferred);
}

# Preserve canonical diagnostics and their captured stack during transport
# error handling. Each public operation adds its own context later.
sub _caught () {
    return ${^ERROR_OBJ} // $@;
}

# Signal handlers and SSL callbacks can close the connection. Delay freeing
# its native objects until this SSL or BIO access returns. These callbacks
# must not await while the native owner is borrowed.
sub _engine ($state, $action, $operation = 'TLS transport', $transferred = 0) {
    local $@;
    local ${^ERROR_OBJ};
    die _transport_error($state, $operation, $transferred) if $state->closed;
    ++$state->{engine_depth};
    my $result;
    my $ok = eval { $result = $action->(); 1 };
    my $failure = $ok ? undef : _caught();
    --$state->{engine_depth};
    if (!$state->{engine_depth} && exists $state->{close_requested}) {
        my $requested = delete $state->{close_requested};
        eval { _close($state, $requested) };
        die _map_error($failure // $requested, $operation, $transferred);
    }
    die _map_error($failure, $operation, $transferred) unless $ok;
    return $result;
}

# Use the native data calls because we already move ciphertext ourselves.
# The socket wrappers would run a second BIO transport around each record.
# SSL_get_error must run before any other OpenSSL call after a failure.
sub _data_failure ($ssl, $rv, $operation, $errno) {
    my $error = Net::SSLeay::get_error($ssl, $rv);
    if ($error == Net::SSLeay::ERROR_WANT_READ()) {
        $IO::Socket::SSL::SSL_ERROR = IO::Socket::SSL::SSL_WANT_READ();
    }
    elsif ($error == Net::SSLeay::ERROR_WANT_WRITE()) {
        $IO::Socket::SSL::SSL_ERROR = IO::Socket::SSL::SSL_WANT_WRITE();
    }
    else {
        my $why = Net::SSLeay::ERR_get_error();
        $IO::Socket::SSL::SSL_ERROR = "SSL $operation error ($error)"
            . ($why ? ': ' . Net::SSLeay::ERR_error_string($why) : '');
    }
    return (undef, $errno);
}

sub _data_read ($state, $bytes_ref, $length) {
    my $ssl = $state->{ssl_id};
    $length = _BLOCK_BYTES if $length > _BLOCK_BYTES;
    $IO::Socket::SSL::SSL_ERROR = undef;
    $! = 0;
    Net::SSLeay::ERR_clear_error();
    my ($bytes, $rv) = Net::SSLeay::read($ssl, $length);
    return _data_failure($ssl, $rv, 'read', XPerl::Async::IO::_errno()) unless defined $bytes;
    $$bytes_ref = $bytes;
    return (length($bytes), 0);
}

sub _data_write ($state, $bytes, $length, $offset) {
    my $ssl = $state->{ssl_id};
    # The Net::SSLeay offset is a C int.
    if ($offset > 0x7fff_ffff) {
        $bytes = substr($bytes, $offset, $length);
        $offset = 0;
    }
    $IO::Socket::SSL::SSL_ERROR = undef;
    $! = 0;
    Net::SSLeay::ERR_clear_error();
    my $rv = Net::SSLeay::write_partial($ssl, $offset, $length, $bytes);
    return ($rv, 0) if $rv > 0;
    return _data_failure($ssl, $rv, 'write', XPerl::Async::IO::_errno());
}

sub _ssl_call ($state, $direction, $action, $transferred = 0) {
    my $operation = 'TLS ' . ($direction eq 'reader' ? 'read' : $direction eq 'writer' ? 'write' : $direction);
    my $data = $direction eq 'reader' || $direction eq 'writer';
    _checkpoint($state, $operation, $transferred);
    _access($state, $direction, $state->{clocks}{$operation}{deadline}, $operation, $transferred)
        if $data;
    return _engine($state, sub {
        my $attempt;
        if ($data) {
            # _engine already owns exception cleanup. These calls only touch
            # memory BIOs. The raw socket writer handles SIGPIPE separately.
            my ($value, $errno) = $action->();
            my $error = $IO::Socket::SSL::SSL_ERROR;
            my $mask = defined $error && $error eq IO::Socket::SSL::SSL_WANT_READ() ? XPerl::Task::_READ()
                : defined $error && $error eq IO::Socket::SSL::SSL_WANT_WRITE() ? XPerl::Task::_WRITE() : 0;
            $attempt = [$value, $mask, defined $error ? "$error" : 'TLS operation failed', $errno];
        }
        else {
            $attempt = _attempt($action);
        }
        _after_ssl($state, $attempt, $direction);
        return $attempt;
    }, $operation, $transferred);
}

# Zero explicitly requests a bounded nonblocking probe. A positive timeout
# which expired while queued must not become a probe when its task starts.
sub _clock ($timeout) {
    my $probe = 0;
    my $deadline = XPerl::Async::IO::_deadline($timeout, \$probe);
    return {deadline => $deadline, turns => 0, probe => $probe};
}

# Check time and yield even while I/O keeps moving, so a fast stream cannot
# evade its deadline or monopolize the driver. This runs outside SSL calls.
sub _checkpoint ($state, $operation, $transferred) {
    my $clock = $state->{clocks}{$operation};
    if (defined $clock->{deadline} && XPerl::Task::_now() >= $clock->{deadline}) {
        die XPerl::Async::IO::_timeout_error($operation, $transferred, 'TLS I/O timed out')
            unless $clock->{probe} && $clock->{turns} < _TURN_STEPS;
    }
    if (++$clock->{turns} % _TURN_STEPS == 0 && !$clock->{probe}) {
        cede;
        die XPerl::Async::IO::_timeout_error($operation, $transferred, 'TLS I/O timed out')
            if defined $clock->{deadline} && XPerl::Task::_now() >= $clock->{deadline};
    }
}

# Reads can generate control traffic. The last active operation drains it
# before returning. While a writer is active, readers keep consuming input
# instead of waiting behind that writer's socket backpressure.
sub _finish_output ($state, $direction, $deadline, $operation, $transferred = 0) {
    my $other = $direction eq 'reader' ? 'writer' : 'reader';
    while (!$state->claim($other) && length($state->{out})) {
        _flush($state, _output_target($state), $deadline, $operation, $transferred);
    }
}

sub _notify ($state) {
    my @wake = grep { $_->{generation} != $state->{generation} }
        values %{$state->{waiters} // {}};
    for my $entry (@wake) {
        my $future = $entry->{future};
        XPerl::Task::_finish($future, 2, undef) unless $future->completed || $future->failed;
    }
    my $wait = $state->{pump_wait};
    if ($wait && $state->{pump_generation} != $state->{generation}) {
        XPerl::Task::_finish($wait, 2, undef) unless $wait->completed || $wait->failed;
    }
}

sub _changed ($state) {
    if (!_active($state) && !$state->closed && $state->{completion_read}) {
        # The last operation already has its result. If idle cleanup fails,
        # close now rather than carrying a half-cancelled read into reuse.
        local $@;
        local ${^ERROR_OBJ};
        my $ok = eval { _idle_input($state); 1 };
        unless ($ok) {
            my $failure = _caught();
            eval { _close($state, $failure) };
            die $failure;
        }
    }
    ++$state->{generation};
    _notify($state);
}

sub _append_output ($state, $bytes) {
    die XPerl::Async::IO::_error('TLS transport', 'Ciphertext output exceeds its buffer limit')
        if length($state->{out}) + length($bytes) > _OUTPUT_LIMIT;
    $state->{out} .= $bytes;
    ++$state->{generation} if length($bytes);
}

sub _output_target ($state) {
    return $state->{sent} + length($state->{out});
}

sub _drain_output ($state) {
    return unless $state->{wbio};
    my $pending = Net::SSLeay::BIO_pending($state->{wbio});
    die XPerl::Async::IO::_error('TLS transport', 'Ciphertext output exceeds its buffer limit')
        if $pending + length($state->{out}) > _OUTPUT_LIMIT;
    while ($pending) {
        my $length = $pending > _BLOCK_BYTES ? _BLOCK_BYTES : $pending;
        my $bytes = Net::SSLeay::BIO_read($state->{wbio}, $length);
        die XPerl::Async::IO::_error('TLS transport', 'Cannot drain the write BIO')
            unless defined $bytes && length($bytes);
        _append_output($state, $bytes);
        $pending = Net::SSLeay::BIO_pending($state->{wbio});
    }
}

sub _after_ssl ($state, $attempt, $direction) {
    # A failed library handshake may free SSL.
    # Validate its owner before refreshing any borrowed BIO handles.
    my $ssl = $state->{ssl}->_get_ssl_object;
    if (!$ssl) {
        delete $state->{rbio};
        delete $state->{wbio};
        delete $state->{ssl_id};
        $state->{input} = 0;
        $state->{ssl_ended} = 1;
        _changed($state);
        die XPerl::Async::IO::_error('TLS transport', 'SSL session ended during a data call')
            if $direction eq 'reader' || $direction eq 'writer';
        return;
    }
    die XPerl::Async::IO::_error('TLS transport', 'SSL session changed during an operation')
        if defined $state->{ssl_id} && $state->{ssl_id} != $ssl;
    $state->{ssl_id} = $ssl;
    $state->{rbio} = Net::SSLeay::get_rbio($ssl);
    $state->{wbio} = Net::SSLeay::get_wbio($ssl);
    $state->{received_close} = !!(Net::SSLeay::get_shutdown($ssl) & IO::Socket::SSL::SSL_RECEIVED_SHUTDOWN())
        if $direction eq 'reader' && defined $attempt->[0] && !$attempt->[0];
    my $input = Net::SSLeay::BIO_pending($state->{rbio});
    if ($input != $state->{input}) {
        $state->{input} = $input;
        ++$state->{generation};
    }
    if ($attempt->[1] == XPerl::Task::_WRITE() && !defined $attempt->[0]) {
        $state->{retry_owner} = $direction;
    }
    elsif (defined $attempt->[0] && ($state->{retry_owner} // '') eq $direction) {
        delete $state->{retry_owner};
        ++$state->{generation};
    }
    _drain_output($state);
    _notify($state);
}

sub _close ($state, $failure = undef) {
    return 1 if $state->closed;
    if ($state->{engine_depth}) {
        $state->{close_requested} = $failure // XPerl::Async::IO::_error('TLS', 'TLS connection closed');
        return 1;
    }
    $state->set_closed(1);
    $state->{failure} = $failure // XPerl::Async::IO::_error('TLS', 'TLS connection closed');
    local $@;
    local ${^ERROR_OBJ};
    my $retired = eval { _close_completion($state); 1 };
    my $cleanup_error = $retired ? undef : _caught();
    XPerl::Async::IO::_forget($state);
    my $identified = eval {
        XPerl::Task::_io_closed($state->handle) if XPerl::Task::_io_valid($state->io_record);
        1;
    };
    $cleanup_error //= _caught() unless $identified;
    my @waiting = values %{$state->{waiters} // {}};
    $state->{waiters} = {};
    for my $entry (@waiting) {
        my $future = $entry->{future};
        XPerl::Task::_finish($future, 3, $state->{failure}) unless $future->completed || $future->failed;
    }
    my $pump = $state->{pump};
    $pump->cancel if $pump && !$pump->running && !$pump->completed && !$pump->failed;
    delete $state->{rbio};
    delete $state->{wbio};
    my $ssl = delete $state->{ssl};
    my $ok = eval { $ssl->close(SSL_no_shutdown => 1) if $ssl; 1 };
    $cleanup_error //= _caught() unless $ok;
    $state->{out} = '';
    # A reopened handle no longer belongs to this connection. In particular,
    # a native duplicate can keep the old socket alive after replacement.
    my $closed = 1;
    $identified = eval {
        $closed = CORE::close($state->handle) if XPerl::Task::_io_valid($state->io_record);
        1;
    };
    $cleanup_error //= _caught() unless $identified;
    die $cleanup_error if defined $cleanup_error;
    return $closed;
}

sub _transport_error ($state, $operation, $transferred) {
    my $failure = $state->{failure};
    return XPerl::Async::IO::_operation_error($failure, $operation, $transferred)
        if XPerl::Async::IO::_diagnostic($failure);
    return $failure // XPerl::Async::IO::_error($operation, 'TLS connection closed', 0, $transferred);
}

sub _wire_read ($state, $length) {
    if ($state->{completion_input_selected}) {
        my $read = $state->{completion_read};
        if ($read && ($read->completed || $read->failed)) {
            my $bytes = $read->result;
            die XPerl::Async::IO::_error('TLS transport', 'Native input has an invalid byte result')
                unless defined($bytes) && !ref($bytes) && utf8::downgrade($bytes, 1)
                    && length($bytes) <= $state->{completion_read_size} && length($bytes) <= $length;
            return (length($bytes), $bytes, 0);
        }
        $state->{read_needed} = $length unless $read;
        $state->{read_probe_needed} = $read if $read;
        return (undef, '', EAGAIN);
    }
    my $bytes = '';
    my $count = CORE::sysread($state->handle, $bytes, $length);
    return ($count, $bytes, defined $count ? 0 : XPerl::Async::IO::_errno());
}

# Choose once at upgrade. Keep that transport as capacity changes, so raw
# input and native read-ahead never disagree about the next ciphertext byte.
sub _completion_stream ($state) {
    XPerl::Async::IO::_check_layers($state->handle, 0);
    return XPerl::Task::Backend::Libuv::try_adopt_duplicate($state->handle, 0,
        [$state->fd, $state->device, $state->inode]);
}

sub _completion_reads ($state) {
    return 0 unless XPerl::Task::_native_backend();
    return 0 unless XPerl::Async::IO::UV::_identity_supported();
    my $backend = XPerl::Task::_sched_get_backend($XPerl::Task::SCHEDULER) // do {
        XPerl::Task::_sched_set_backend($XPerl::Task::SCHEDULER, XPerl::Task::_new_backend());
        XPerl::Task::_sched_get_backend($XPerl::Task::SCHEDULER);
    };
    return 0 unless blessed($backend) && $backend->isa('XPerl::Task::Backend::Libuv');
    my $family = _completion_family($state);
    return 0 unless $family == Socket::AF_INET() || $family == Socket::AF_INET6()
        || $family == Socket::AF_UNIX();
    return !!_completion_owner($state);
}

sub _completion_family ($state) {
    my $address = CORE::getpeername($state->handle);
    die XPerl::Async::IO::_os_error('TLS handshake', XPerl::Async::IO::_errno()) unless defined $address;
    return Socket::sockaddr_family($address);
}

sub _completion_writes ($state) { return !!$state->{completion_input_selected} }

sub _idle_input ($state) {
    my $read = $state->{completion_read} or return;
    return if $read->completed || $read->failed;
    # Publication can win while cancel is being entered. Keep bytes, EOF
    # and genuine failures for the next run. Drop only our own cancellation.
    my $cancel = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    $read->cancel($cancel);
    return unless $read->failed && (refaddr(XPerl::Task::_get_error($read)) // 0) == refaddr($cancel);
    my $held = $state->{completion_read};
    return unless $held && refaddr($held) == refaddr($read);
    delete $state->{completion_read};
    delete $state->{completion_read_size};
    my $observer = delete $state->{completion_read_observer};
    $observer->cancel if $observer && !$observer->running && !$observer->completed && !$observer->failed;
}

sub _close_completion ($state) {
    my @tasks = delete @{$state}{qw(
        completion_observer completion_write completion_read_observer completion_read
    )};
    delete $state->{completion_size};
    delete @{$state}{qw(completion_read_size read_probe_needed read_needed write_blocked)};
    my $stream = delete $state->{completion_stream};
    my $failure;
    local $@;
    local ${^ERROR_OBJ};
    for my $task (@tasks) {
        next unless $task && !$task->running && !$task->completed && !$task->failed;
        my $ok = eval { $task->cancel; 1 };
        $failure //= _caught() unless $ok;
    }
    if ($stream) {
        my $ok = eval { XPerl::Task::Backend::Libuv::close_stream($stream); 1 };
        $failure //= _caught() unless $ok;
    }
    die $failure if defined $failure;
    return;
}

async sub _observe_completion ($state, $source) {
    eval { await $source };
    # Only wake the pump. It retains the result until the input is fed to
    # the BIO or the completed output is accounted for.
    _changed($state) unless $state->closed;
    return;
}

sub _drive_once ($state, $operation = 'TLS transport', $transferred = 0) {
    _checkpoint($state, $operation, $transferred) if exists $state->{clocks}{$operation};
    delete $state->{write_blocked};
    delete $state->{read_needed};
    delete $state->{read_probe_needed};
    my $progress = _engine($state, sub { _drive_core($state) }, $operation, $transferred);
    my $blocked = delete $state->{write_blocked};
    my $needed = delete $state->{read_needed};
    my $pending_probe = delete $state->{read_probe_needed};
    my $probe = ($blocked || defined($needed) || $pending_probe)
        && grep { $_->{probe} } values %{$state->{clocks}};
    if (($blocked && !$probe) || defined($needed) || ($probe && $pending_probe)) {
        local $@;
        local ${^ERROR_OBJ};
        my $started;
        my $ok = eval {
            $started = _start_completion($state) if $blocked && !$probe;
            if (defined $needed) {
                _start_input($state, $needed);
                $started = 1;
            }
            my $read = $state->{completion_read};
            if ($probe && $read) {
                # A zero-time read must give an existing native request a
                # nonblocking turn too. Settle through the driver so other
                # tokens retain their ordinary delivery and deadline rules.
                XPerl::Task::_poll_io(0, 1) unless $read->completed || $read->failed;
                my $held = $state->{completion_read};
                _changed($state) if $held && refaddr($held) == refaddr($read)
                    && ($read->completed || $read->failed);
            }
            1;
        };
        die _map_error(_caught(), $operation, $transferred) unless $ok;
        return 1 if $started;
    }
    return $progress;
}

sub _completion_owner ($state) {
    die _transport_error($state, 'TLS transport', 0) if $state->closed;
    my $stream = $state->{completion_stream} //= _completion_stream($state);
    if ($state->closed) {
        _close_completion($state);
        die _transport_error($state, 'TLS transport', 0);
    }
    return unless $stream;
    XPerl::Async::IO::_check($state, 'TLS transport', 0, 1);
    return $stream;
}

sub _start_input ($state, $length) {
    my $stream = _completion_owner($state)
        // die XPerl::Async::IO::_error('TLS transport', 'Native input requires a stream owner');
    my $read = XPerl::Task::Backend::Libuv::read_task($stream, $length);
    $state->{completion_read} = $read;
    $state->{completion_read_size} = $length;
    if ($state->closed) {
        _close_completion($state);
        die _transport_error($state, 'TLS transport', 0);
    }
    $state->{completion_read_observer} = _observe_completion($state, $read);
}

sub _start_completion ($state) {
    return unless _completion_writes($state);
    my $stream = _completion_owner($state) or return;
    my $size = length $state->{out};
    my $write = XPerl::Task::Backend::Libuv::write_task($stream, $state->{out});
    $state->{completion_write} = $write;
    $state->{completion_size} = $size;
    if ($state->closed) {
        _close_completion($state);
        die _transport_error($state, 'TLS transport', 0);
    }
    $state->{completion_observer} = _observe_completion($state, $write);
    return 1;
}

sub _drive_core ($state) {
    return if $state->closed;
    XPerl::Async::IO::_check($state, 'TLS transport', 0, 1);
    # Each SSL call already drained its pending output before returning.
    my $stamp = $state->{generation};
    my $wrote = 0;
    if (my $write = $state->{completion_write}) {
        if ($write->completed || $write->failed) {
            my $count = $write->result;
            die XPerl::Async::IO::_error('TLS transport', 'Ciphertext completion has an invalid byte count')
                unless $count == $state->{completion_size} && $count <= length($state->{out});
            delete $state->{completion_write};
            delete $state->{completion_size};
            delete $state->{completion_observer};
            substr($state->{out}, 0, $count, '');
            $state->{sent} += $count;
            $wrote = $count;
            ++$state->{generation};
        }
    }
    elsif (length($state->{out})) {
        my ($count, $errno) = XPerl::Async::IO::_write_once($state, $state->{out}, 0);
        if (defined $count) {
            die XPerl::Async::IO::_error('TLS transport', 'Ciphertext write made no progress') unless $count;
            substr($state->{out}, 0, $count, '');
            $state->{sent} += $count;
            $wrote = $count;
            ++$state->{generation};
        }
        elsif ($errno != EAGAIN && $errno != EWOULDBLOCK && $errno != EINTR) {
            die XPerl::Async::IO::_os_error('TLS transport', $errno);
        }
        elsif ($errno == EAGAIN || $errno == EWOULDBLOCK) { $state->{write_blocked} = 1 }
    }
    # SSL calls and raw feeds update this count. A writer which made progress
    # need not probe input unless an application reader is active too.
    my $input = $state->{input};
    if ((!$wrote || $state->reader) && !$state->{wire_eof} && $state->{rbio} && $input < _INPUT_LIMIT) {
        my $room = _INPUT_LIMIT - $input;
        my $read = $state->{completion_read};
        # A full plaintext record grows when TLS adds its framing. Leave room
        # for that framing so one ready record need not take two socket reads.
        my ($count, $bytes, $errno) = _wire_read($state, $room > _WIRE_BYTES ? _WIRE_BYTES : $room);
        if (defined $count) {
            if ($count) {
                die XPerl::Async::IO::_error('TLS transport', 'Cannot feed the read BIO')
                    unless Net::SSLeay::BIO_write($state->{rbio}, $bytes) == $count;
                $state->{input} = $input + $count;
            }
            else { $state->{wire_eof} = 1 }
            # Keep ownership through the BIO handoff. A failed or interrupted
            # feed closes the connection rather than replaying this prefix.
            if ($read && refaddr($state->{completion_read}) == refaddr($read)) {
                delete $state->{completion_read};
                delete $state->{completion_read_size};
                delete $state->{completion_read_observer};
            }
            ++$state->{generation};
        }
        elsif ($errno != EAGAIN && $errno != EWOULDBLOCK && $errno != EINTR) {
            die XPerl::Async::IO::_os_error('TLS transport', $errno);
        }
    }
    _notify($state);
    return $state->{generation} != $stamp;
}

sub _start_pump ($state) {
    return if $state->closed;
    my $pump = $state->{pump};
    return if $pump && !$pump->completed && !$pump->failed;
    $state->{pump} = _pump($state);
    weaken($state->{pump});
}

async sub _pump ($state) {
    # Root cleanup may cancel an idle pump after its operation completed.
    # Keep that connection usable by a later run(). Active operations still
    # own cleanup if the pump fails or is abandoned.
    my $finished = 0;
    defer {
        delete $state->{pump_wait};
        _close($state) if !$finished && !$state->closed && _active($state);
    }
    my $ok = eval {
        my $turns = 0;
        while (!$state->closed && _active($state)) {
            if (_drive_once($state)) {
                if (++$turns == _TURN_STEPS) {
                    cede;
                    $turns = 0;
                }
                next;
            }
            my $mask = length($state->{out}) && !$state->{completion_write} ? XPerl::Task::_WRITE() : 0;
            $mask |= XPerl::Task::_READ() if !$state->{completion_input_selected}
                && $state->{rbio} && !$state->{wire_eof} && $state->{input} < _INPUT_LIMIT;
            my $error = XPerl::Async::IO::_error('TLS transport', 'TLS connection closed');
            my $wait = $mask || $state->{completion_write} || $state->{completion_read}
                ? XPerl::Task::_io_wait($state->handle, $mask, undef, $error, $error)
                : XPerl::Task::_pending();
            $state->{pump_wait} = $wait;
            $state->{pump_generation} = $state->{generation};
            my $write = $state->{completion_write};
            _changed($state) if $write && ($write->completed || $write->failed);
            my $read = $state->{completion_read};
            _changed($state) if $read && ($read->completed || $read->failed)
                && $state->{rbio} && !$state->{wire_eof} && $state->{input} < _INPUT_LIMIT;
            {
                defer {
                    delete $state->{pump_wait};
                    $wait->cancel unless $wait->completed || $wait->failed;
                }
                await $wait;
            }
        }
        1;
    };
    _close($state, _caught()) if !$ok && !$state->closed;
    $finished = 1;
    return;
}

sub _wait_change ($state, $stamp, $deadline, $operation, $transferred = 0) {
    die _transport_error($state, $operation, $transferred) if $state->closed;
    _checkpoint($state, $operation, $transferred);
    die _transport_error($state, $operation, $transferred) if $state->closed;
    return if $stamp != $state->{generation};
    my $future = XPerl::Task::_pending($deadline,
        XPerl::Async::IO::_timeout_error($operation, $transferred, 'TLS I/O timed out'));
    my $key = refaddr($future);
    $state->{waiters}{$key} = {future => $future, generation => $stamp};
    defer {
        delete $state->{waiters}{$key};
        $future->cancel unless $future->completed || $future->failed;
    }
    _start_pump($state);
    my $ok = eval { await $future; 1 };
    # Progress can queue a wakeup before the pump discovers a failure.
    # Preserve that failure even when the earlier wakeup succeeded.
    die _transport_error($state, $operation, $transferred) if $state->closed;
    die ${^ERROR_OBJ} // $@ unless $ok;
}

sub _wait_ssl ($state, $attempt, $stamp, $deadline, $operation, $transferred = 0) {
    die XPerl::Async::IO::_error($operation, $attempt->[2], $attempt->[3], $transferred) unless $attempt->[1];
    _drive_once($state, $operation, $transferred);
    die XPerl::Async::IO::_error($operation, 'Peer closed without a TLS close notification', 0, $transferred)
        if $attempt->[1] == XPerl::Task::_READ() && $state->{wire_eof} && !$state->{input};
    _wait_change($state, $stamp, $deadline, $operation, $transferred);
}

sub _flush ($state, $target, $deadline, $operation, $transferred = 0) {
    die _transport_error($state, $operation, $transferred) if $state->closed;
    while ($state->{sent} < $target) {
        my $stamp = $state->{generation};
        _drive_once($state, $operation, $transferred);
        last if $state->{sent} >= $target;
        _wait_change($state, $stamp, $deadline, $operation, $transferred);
    }
}

sub _access ($state, $direction, $deadline, $operation, $transferred = 0) {
    die XPerl::Async::IO::_error($operation, 'TLS session has ended', 0, $transferred) if $state->{ssl_ended};
    while (defined $state->{retry_owner} && $state->{retry_owner} ne $direction) {
        my $stamp = $state->{generation};
        _drive_once($state, $operation, $transferred);
        _wait_change($state, $stamp, $deadline, $operation, $transferred);
    }
    die _transport_error($state, $operation, $transferred) if $state->closed;
    die XPerl::Async::IO::_error($operation, 'TLS session has ended', 0, $transferred) if $state->{ssl_ended};
}

async sub _upgrade ($state, $options, $clock) {
    my $deadline = $clock->{deadline};
    XPerl::Async::IO::_check($state, 'TLS handshake');
    XPerl::Async::IO::_check_layers($state->handle, 0);
    die XPerl::Async::IO::_error('TLS handshake', 'A connected stream socket is required')
        unless $state->socket && defined CORE::getpeername($state->handle);
    die XPerl::Async::IO::_error('TLS handshake', 'A raw I/O operation is active')
        if XPerl::Async::IO::_active($state);
    $state->set_tls(1);
    $state->set_reader(1);
    $state->set_writer(1);
    $state->{generation} = $state->{sent} = $state->{input} = 0;
    $state->{out} = '';
    $state->{waiters} = {};
    $state->{clocks}{'TLS handshake'} = $clock;
    my $ready = 0;
    defer {
        $state->set_reader(undef);
        $state->set_writer(undef);
        _abandon($state) unless $ready;
        _changed($state);
        delete $state->{clocks}{'TLS handshake'};
    }
    _checkpoint($state, 'TLS handshake', 0);
    {
        local $@;
        local ${^ERROR_OBJ};
        my $ok = eval { $state->{completion_input_selected} = !!_completion_reads($state); 1 };
        die _map_error(_caught(), 'TLS handshake', 0) unless $ok;
    }
    XPerl::Async::IO::_check($state, 'TLS handshake', 0, 1);
    XPerl::Async::IO::_check_layers($state->handle, 0);
    my $transport = XPerl::Async::IO::TLS::Transport->new($state);
    $options->{SSL_usebio} = 1;
    $options->{SSL_keepSocketOnError} = 0;
    $options->{PeerHost} = $options->{SSL_hostname} if defined $options->{SSL_hostname};
    my $setup = _engine($state, sub { _attempt(sub { IO::Socket::SSL->start_SSL($transport, %$options) }) });
    die XPerl::Async::IO::_error('TLS setup', $setup->[2], $setup->[3]) unless $setup->[0];
    $state->{ssl} = $setup->[0];
    my $method = $options->{SSL_server} ? 'accept_SSL' : 'connect_SSL';
    while (1) {
        my $stamp = $state->{generation};
        my $attempt = _ssl_call($state, 'handshake', sub { $state->{ssl}->$method() });
        last if $attempt->[0];
        _wait_ssl($state, $attempt, $stamp, $deadline, 'TLS handshake');
    }
    _flush($state, _output_target($state), $deadline, 'TLS handshake');
    my $connection = bless {state => $state}, __PACKAGE__;
    $ready = 1;
    return $connection;
}

sub _claim ($self, $direction, $operation) {
    my $state = $self->{state};
    XPerl::Async::IO::_check($state, $operation, 0, 1);
    die XPerl::Async::IO::_error($operation, "Another TLS $direction operation is active") if $state->claim($direction);
    $state->set_claim($direction, 1);
    _changed($state);
    return $state;
}

sub read ($self, $length, $timeout = undef) {
    die XPerl::Async::IO::_error('TLS read', 'Length must be a nonnegative native integer')
        unless defined $length && !ref($length) && $length =~ /\A[0-9]+\z/ && $length <= 0x7fffffff;
    return _read($self, 0 + $length, _clock($timeout));
}

async sub _read ($self, $length, $clock) {
    my $deadline = $clock->{deadline};
    my $state = $self->_claim('reader', 'TLS read');
    $state->{clocks}{'TLS read'} = $clock;
    my $done = 0;
    defer {
        $state->set_reader(undef);
        delete $state->{clocks}{'TLS read'};
        _abandon($state) unless $done;
        _changed($state);
    }
    _checkpoint($state, 'TLS read', 0);
    if (!$length || $state->{eof}) { $done = 1; return '' }
    while (1) {
        XPerl::Async::IO::_check($state, 'TLS read', 0, 1);
        my $bytes = '';
        my $stamp = $state->{generation};
        my $attempt = _ssl_call($state, 'reader', sub { _data_read($state, \$bytes, $length) });
        if (defined $attempt->[0]) {
            if (!$attempt->[0]) {
                die XPerl::Async::IO::_error('TLS read', 'Peer closed without a TLS close notification')
                    unless $state->{received_close};
                # A later read can report EOF without entering OpenSSL again.
                $state->{eof} = 1;
            }
            _finish_output($state, 'reader', $deadline, 'TLS read');
            $done = 1;
            return $bytes;
        }
        _wait_ssl($state, $attempt, $stamp, $deadline, 'TLS read');
    }
}

sub write ($self, $bytes, $timeout = undef) {
    return _write($self, XPerl::Async::IO::_bytes($bytes), _clock($timeout), 0);
}
sub write_all ($self, $bytes, $timeout = undef) {
    return _write($self, XPerl::Async::IO::_bytes($bytes), _clock($timeout), 1);
}

async sub _write ($self, $bytes, $clock, $all) {
    my $deadline = $clock->{deadline};
    my $state = $self->_claim('writer', 'TLS write');
    $state->{clocks}{'TLS write'} = $clock;
    my ($done, $written) = (0, 0);
    defer {
        $state->set_writer(undef);
        delete $state->{clocks}{'TLS write'};
        _abandon($state) unless $done;
        _changed($state);
    }
    _checkpoint($state, 'TLS write', 0);
    # Group records to reduce socket work. Every public write still drains
    # its ciphertext before returning, and each chunk checks its deadline.
    while ($written < length($bytes)) {
        XPerl::Async::IO::_check($state, 'TLS write', $written, 1);
        _flush($state, _output_target($state), $deadline, 'TLS write', $written)
            if !$all || length($state->{out}) >= _OUTPUT_BATCH;
        my $remaining = length($bytes) - $written;
        my $length = $remaining > _BLOCK_BYTES ? _BLOCK_BYTES : $remaining;
        my $stamp = $state->{generation};
        my $attempt = _ssl_call($state, 'writer', sub { _data_write($state, $bytes, $length, $written) }, $written);
        if (defined $attempt->[0] && $attempt->[0] > 0) {
            $written += $attempt->[0];
            _flush($state, _output_target($state), $deadline, 'TLS write', $written)
                if !$all || length($state->{out}) >= _OUTPUT_BATCH;
            last unless $all;
            _checkpoint($state, 'TLS write', $written) if $written < length($bytes);
        }
        else {
            _wait_ssl($state, $attempt, $stamp, $deadline, 'TLS write', $written);
        }
    }
    _flush($state, _output_target($state), $deadline, 'TLS write', $written);
    _finish_output($state, 'writer', $deadline, 'TLS write', $written);
    $done = 1;
    return $written;
}

sub shutdown ($self, $timeout = undef) {
    return _shutdown($self, _clock($timeout));
}

async sub _shutdown ($self, $clock) {
    my $deadline = $clock->{deadline};
    my $state = $self->{state};
    XPerl::Async::IO::_check($state, 'TLS shutdown', 0, 1);
    die XPerl::Async::IO::_error('TLS shutdown', 'A TLS I/O operation is active')
        if $state->reader || $state->writer;
    $state->set_reader(1);
    $state->set_writer(1);
    $state->{clocks}{'TLS shutdown'} = $clock;
    defer {
        $state->set_reader(undef);
        $state->set_writer(undef);
        delete $state->{clocks}{'TLS shutdown'};
        _abandon($state);
    }
    _checkpoint($state, 'TLS shutdown', 0);
    while (!$state->{ssl_ended}) {
        my $stamp = $state->{generation};
        my $attempt = _ssl_call($state, 'shutdown', sub { _shutdown_once($state->{ssl}) });
        last if $attempt->[0];
        _wait_ssl($state, $attempt, $stamp, $deadline, 'TLS shutdown');
    }
    _flush($state, _output_target($state), $deadline, 'TLS shutdown');
    return 1;
}

sub _shutdown_once ($socket) {
    my $ssl = $socket->_get_ssl_object;
    return 1 unless $ssl;
    Net::SSLeay::ERR_clear_error();
    my $result = Net::SSLeay::shutdown($ssl);
    # Zero means our notification was sent. Retry once before polling, since
    # the peer's notification may already be buffered inside OpenSSL.
    $result = Net::SSLeay::shutdown($ssl) if $result == 0;
    return 1 if $result > 0;
    my $error = $result < 0 ? Net::SSLeay::get_error($ssl, $result) : Net::SSLeay::ERROR_WANT_READ();
    $IO::Socket::SSL::SSL_ERROR = $error == Net::SSLeay::ERROR_WANT_READ()
        ? IO::Socket::SSL::SSL_WANT_READ()
        : $error == Net::SSLeay::ERROR_WANT_WRITE()
        ? IO::Socket::SSL::SSL_WANT_WRITE() : "TLS shutdown failed (SSL error $error)";
    return undef;
}

sub close ($self) { return _close($self->{state}) }
sub DESTROY ($self) { _abandon($self->{state}) if $self->{state} }
sub CLONE_SKIP { return 1 }

package XPerl::Async::IO::TLS::Transport;
sub new ($class, $state) {
    my $handle = Symbol::gensym();
    tie *$handle, 'XPerl::Async::IO::TLS::Bytes', $state;
    return bless $handle, $class;
}
sub blocking ($self, @) { return 0 }
sub fileno ($self) { return tied(*$self)->FILENO() }
sub close ($self, @) { return CORE::close($self) }

package XPerl::Async::IO::TLS::Bytes;
sub TIEHANDLE ($class, $state) {
    my $self = bless {state => $state}, $class;
    builtin::weaken($self->{state});
    return $self;
}
# The driver feeds raw fragments straight into the read BIO. This callback
# never supplies input, so the library's separate record buffer stays empty.
sub READ ($self, @) {
    my $state = $self->{state};
    return 0 if !$state || $state->{wire_eof} || $state->closed;
    $! = Errno::EAGAIN();
    return undef;
}
# Accept the whole slice or fail. A short write would leave ciphertext in
# the library's private buffer, outside the driver's accounting.
sub WRITE ($self, $bytes, $length, $offset = 0) {
    my $state = $self->{state};
    if (!$state || $state->closed) { $! = Errno::EPIPE(); return undef }
    XPerl::Async::IO::TLS::_append_output($state, substr($bytes, $offset, $length));
    return $length;
}
sub FILENO ($self) {
    my $state = $self->{state};
    return $state ? CORE::fileno($state->handle) : undef;
}
sub CLOSE ($self) { return 1 }
sub BINMODE ($self, @) { return 1 }

package XPerl::Async::IO::TLS;

1;

=head1 NAME

XPerl::Async::IO::TLS - experimental task-based TLS connections

=head1 SYNOPSIS

    use async;
    use XPerl::Async::IO::TLS;

    async sub request($connected_socket) {
        my $tls = await XPerl::Async::IO::TLS->client(
            $connected_socket, 'example.org', {}, 10);
        my $request = "GET / HTTP/1.0\r\nHost: example.org\r\n\r\n";
        await $tls->write_all($request, 10);
        while (length(my $bytes = await $tls->read(8192, 10))) {
            print $bytes;
        }
        $tls->close;
    }

=head1 DESCRIPTION

This adapter drives L<IO::Socket::SSL> through memory BIOs. OpenSSL
encrypts and decrypts in memory, while a cooperative transport task moves
ciphertext over the nonblocking socket. A connection can read and write
concurrently without leaving a native SSL call suspended.

Handshakes, reads, writes and shutdown return L<XPerl::Task> objects.
On supported libuv runs, the connection uses native stream input and
output. Other runs use socket readiness and nonblocking Perl I/O.
Ciphertext callbacks never await.

C<client($socket, $hostname, $options, $timeout)> upgrades an already
connected stream socket. It verifies the certificate chain and hostname,
using IO::Socket::SSL's HTTP hostname rules and default TLS version policy.
C<server($socket, $options, $timeout)> upgrades an accepted socket and
requires certificate and private-key files. Both tasks return a TLS
connection object. Name resolution and TCP connection setup are separate
operations provided by L<XPerl::Async::IO::DNS> and L<XPerl::Async::IO>.

Options accept C<SSL_ca_file>, C<SSL_ca_path>, C<SSL_cert_file>,
C<SSL_key_file> and C<SSL_alpn_protocols>. File options require absolute
paths, which on Windows means a drive letter and root or a UNC path. The server may set C<SSL_verify_mode> to zero, the default, or three
to require a verified client certificate. Clients cannot disable chain or
hostname verification. Options are saved when the task is created.
Loading certificates and configuring the SSL context happen synchronously
on the interpreter. The network operations are cooperative.

=head1 CONNECTION OPERATIONS

C<read($length, $timeout)> returns bytes, or an empty string at EOF.
EOF requires a TLS close notification. An abrupt transport close is an error.
C<write($bytes, $timeout)> returns a possibly short byte count.
C<write_all($bytes, $timeout)> continues until all bytes are written and
returns their count. The timeout is optional and measured in seconds for
the whole operation. One reader and one writer may run concurrently.
Another operation in an occupied direction fails without disturbing its
owner. Independent connections run concurrently too.

Positive deadlines are checked when a task starts and between SSL and
transport steps, including while data keeps moving. A zero timeout permits
bounded immediate progress without waiting for the peer. Native SSL calls
and synchronous certificate loading cannot be preempted. Long transfers
yield periodically so other ready tasks can run.

The transport accepts plaintext in bounded chunks and flushes their
ciphertext before completing a write. Unconsumed input in the read BIO is
limited to 64 KiB. Retained ciphertext output is limited to 256 KiB. An SSL
flight larger than the output limit fails the operation. An SSL call can
allocate more transient memory, especially for a certificate flight; these
limits do not bound OpenSSL's own allocations during a call.

C<shutdown($timeout)> exchanges TLS close notifications and closes the
transport. It requires that no read or write is active. C<close> closes
immediately without waiting for the peer and is safe to repeat. Destruction
closes an abandoned connection. There is no plaintext downgrade operation.

=head1 OWNERSHIP AND ERRORS

Once the upgrade task starts, it takes ownership of the transport. An active
raw read or write prevents upgrade. Raw tasks created earlier cannot use
the socket after upgrade starts. Do not use descriptor aliases or call
I/O methods on the underlying socket outside this adapter.
Upgrade rejects pending PerlIO input or output, including data retained
between task creation and execution. Consume buffered input and drain
output before requesting a transport change.
Connections belong to their creating interpreter and are not cloned into
ithreads. Do not share a live TLS connection across fork.

Network errors use the structured diagnostics described in L<XPerl::Async::IO>.
An underlying wire failure retains its diagnostic and stack. The latest
top-level C<NOTE_ASYNC_IO_OPERATION> diagnostic records the public TLS
operation and its plaintext progress. Read its C<operation>, C<transferred>
and C<progress_known> parameters through the normal C<params> accessor.
Without an operation-context note, the async I/O error diagnostic itself
holds those values. Wire byte counts and plaintext byte counts may differ.
Exceptions from certificate loading and SSL context configuration propagate
from IO::Socket::SSL. Once an operation starts using the connection, failure,
cancellation or timeout closes the transport. In
particular, abandoning an SSL write cannot leave a later operation trying
to complete that write with different data. Partial writes cannot be undone.
C<transferred> counts plaintext accepted by OpenSSL. It does not report
how much reached the socket or the peer. A timed-out write can report the
whole payload as accepted while ciphertext remains unsent.

Raw ciphertext writes use L<XPerl::Async::IO>'s SIGPIPE protection, so a broken
peer fails the task instead of terminating the process, including in
ithreads. Library setup, handshakes and shutdown use the native extension's
thread-local SIGPIPE guard. Data calls only touch memory BIOs. The guard
blocks SIGPIPE on its OS thread, discards a newly pending signal and
restores the mask before awaiting.
If SIGPIPE was already pending, a failed write may leave an additional
signal pending.
An explicit SIGPIPE sent to that thread during the call can be consumed too.
No user SSL callbacks are exposed by this adapter.

=head1 IMPLEMENTATION CLASSES

C<XPerl::Async::IO::TLS::Transport> presents the handle interface used by the TLS
library. C<XPerl::Async::IO::TLS::Bytes> supplies its tied-handle callbacks and
holds a weak reference to the connection state. Ciphertext output enters
the connection's bounded buffers. Input goes directly to the memory BIO.

The transport is selected once when the handshake starts. Native stream
capacity, socket support and reliable descriptor identification are required.
If any is unavailable, the connection uses readiness for its lifetime.
Allocation and socket errors fail the handshake rather than silently
changing transports. Native adoption checks the original socket identity
after PerlIO callbacks, before duplicating its descriptor.

The native transport retains each input result until
the ciphertext reaches the read BIO. It preserves completed input across
idle cleanup and later runs, and never returns to raw reads after selection.
The native stream has a separate 64 KiB read buffer. A completed input task
can retain up to 32 KiB outside the BIO's own input limit. OpenSSL and Perl
temporaries can retain additional storage.

Native output keeps an immutable prefix in the TLS queue until completion.
Its native request owns an additional copy until physical retirement. The
Perl submission releases its snapshot after native admission. The pump can
decrypt peer input while output is pending. There is no public transport
selection option.

These classes are documented to help with debugging. Direct use is
unsupported. Their interfaces are unstable and have no backward-compatibility
guarantees.

=cut
