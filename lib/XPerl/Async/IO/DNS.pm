package XPerl::Async::IO::DNS;
use v5.40;
use feature qw(async defer);
no warnings qw(experimental::builtin experimental::defer);
use XPerl::Async::IO ();
use XPerl::Async::IO::WorkerService ();
use Socket ();
our $VERSION = '0.01';

sub _text ($value, $name, $maximum) {
    return undef unless defined $value;
    die XPerl::Async::IO::_error('resolve', "$name must be a plain string") if ref($value);
    my $bytes = "$value";
    die XPerl::Async::IO::_error('resolve', "$name must be ASCII without NUL bytes")
        if $bytes =~ /[^\x01-\x7f]/;
    die XPerl::Async::IO::_error('resolve', "$name is too long") if length($bytes) > $maximum;
    return length($bytes) ? $bytes : undef;
}

sub resolve ($class, $host, $service = undef, $hints = {}, $timeout = undef) {
    XPerl::Async::IO::WorkerService->get(1);
    die XPerl::Async::IO::_error('resolve', 'Hints must be a hash reference') unless ref($hints) eq 'HASH';
    my %options = (family => Socket::AF_UNSPEC(), socktype => 0, protocol => 0, flags => 0);
    for my $key (keys %$hints) {
        die XPerl::Async::IO::_error('resolve', "Unknown resolver hint: $key") unless exists $options{$key};
        my $value = $hints->{$key};
        die XPerl::Async::IO::_error('resolve', "Hint $key must be a nonnegative native integer")
            unless defined $value && !ref($value) && $value =~ /\A[0-9]+\z/ && $value <= 2147483647;
        $options{$key} = 0 + $value;
    }
    return _resolve(_text($host, 'Host', 1024), _text($service, 'Service', 256),
        [@options{qw(family socktype protocol flags)}], XPerl::Async::IO::_deadline($timeout));
}

async sub _resolve ($host, $service, $hints, $deadline) {
    my $worker = XPerl::Async::IO::WorkerService->get(1);
    my $request = $worker->request('resolve', $deadline,
        sub { XPerl::Async::IO::Worker::_submit_resolve(@_) }, $host, $service, @$hints);
    defer { $request->cancel unless $request->completed || $request->failed }
    my $row = await $request;
    return $row->[4];
}

sub _resolver_error ($code, $errno) {
    my $message = Socket::gai_strerror($code);
    if ($errno) {
        local $! = $errno;
        $message .= ": $!";
    }
    return XPerl::Async::IO::_make_error('RESOLVER', 'resolve', $message, $errno, 0,
        resolver_code => 0 + $code);
}

1;

=head1 NAME

XPerl::Async::IO::DNS - experimental task-based system name resolution

=head1 SYNOPSIS

    use async;
    use XPerl::Async::IO::DNS;
    use Socket qw(SOCK_STREAM);

    my $addresses = run(XPerl::Async::IO::DNS->resolve(
        'example.org', '443', {socktype => SOCK_STREAM}, 10));

=head1 DESCRIPTION

C<resolve> returns a task whose result is an array reference of address
records, in the order returned by the system resolver. Each record has the
same C<family>, C<socktype>, C<protocol>, C<addr> and C<canonname> fields as
L<Socket/getaddrinfo>. C<addr> contains the packed socket address.
An absent canonical name is undef.

The arguments are host, service, optional hints and optional timeout in
seconds. Hints accept C<family>, C<socktype>, C<protocol> and C<flags>.
The default family is C<AF_UNSPEC>. Either host or service may be undef.
An empty string is treated as absent, as in C<Socket::getaddrinfo>.
Hostnames must be ASCII. Convert international names to their ASCII DNS
form before calling this API. Host, service and hints are saved when the
task is created, so later argument changes cannot redirect the lookup.

Lookups run C<getaddrinfo> on a native thread, preserving the machine's
hosts-file and resolver configuration. Where L<XPerl::Async::IO::UV> is
built, the threads come from libuv's shared pool, and an interpreter runs
at most a quarter of them for lookups at once, and at least one. Otherwise
the interpreter has one resolver thread. A blocked lookup does not stop
Perl tasks or disk requests. Lookups share a bounded queue per interpreter
and use the same completion machinery as L<XPerl::Async::IO::Disk>. This
requires native resolver support in addition to the disk backend's
requirements.

=head1 ERRORS AND CANCELLATION

Resolver failures raise C<XPerl::Exception> containing an
C<XPerl::Diagnostic::Error::IO::Async::Resolver> diagnostic.
Its C<resolver_code> method returns the signed C<EAI_*>
code. Its C<errno> is only meaningful for C<EAI_SYSTEM>. Queue, allocation
and timeout errors use the corresponding async I/O diagnostics instead.

Cancellation stops waiting without promising to interrupt the system
resolver. Its temporary allocations are released when it returns. Retained
results are limited to 128 addresses with canonical names of at most 1024
bytes. An oversized answer fails explicitly. A resolver which never returns
holds its thread, and one of this interpreter's lookup slots,
indefinitely. Fork before starting native services, as described in
L<XPerl::Async::IO::Disk>.

=cut
