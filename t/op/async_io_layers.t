#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Socket');
}
use v5.40;
use XPerl::Async::IO;
use Socket qw(AF_INET SOCK_STREAM SOCK_DGRAM);

{
    socket(my $socket, AF_INET, SOCK_STREAM, 0) or die $!;
    binmode($socket, ':raw') or die $!;
    my $state;
    ok(eval { $state = XPerl::Async::IO::_state($socket); 1 },
        'a raw socket is usable with the platform default buffering layers');
    ok($state->{socket}, 'raw stream sockets are classified as sockets on every platform');
    my $ok = eval { XPerl::Async::IO::_state($socket, SOCK_DGRAM); 1 };
    ok(!$ok, 'a stream socket cannot enter the datagram API');
}

{
    socket(my $socket, AF_INET, SOCK_DGRAM, 0) or die $!;
    binmode($socket, ':raw') or die $!;
    my $state = XPerl::Async::IO::_state($socket, SOCK_DGRAM);
    ok($state->{socket}, 'raw datagram sockets are classified without relying on stat socket bits');
    my $ok = eval { XPerl::Async::IO::_state($socket); 1 };
    ok(!$ok, 'a cached datagram state cannot enter the stream API');
}

# Exercise the Windows layer representation on every platform. These are
# PerlIO flags, not a request to change the socket's actual encoding.
for my $output (0, 1) {
    for my $case (
        ['crlf', 0, 1, 'disabled CRLF translation'],
        ['crlf', 0x4000, 0, 'enabled CRLF translation'],
        ['perlio', PerlIO::F_UTF8(), 0, 'UTF-8 interpretation'],
        ['encoding', 0, 0, 'an encoding layer'],
        ['via', 0, 0, 'a custom via layer'],
        ['custom', 0, 0, 'an unknown layer without text flags'],
        ['stdio', 0, 1, 'byte-oriented stdio buffering'],
    ) {
        my ($name, $flags, $allowed, $label) = @$case;
        socket(my $socket, AF_INET, SOCK_STREAM, 0) or die $!;
        my ($ok, $exception);
        {
            no warnings 'redefine';
            local *PerlIO::get_layers = sub ($handle, %options) {
                return ('unix', undef, 0) if ($options{output} // 0) != $output;
                return ($name, undef, $flags);
            };
            $ok = eval { XPerl::Async::IO::_state($socket); 1 };
            $exception = ${^ERROR_OBJ};
        }
        my $direction = $output ? 'output' : 'input';
        is(!!$ok, !!$allowed, "$direction: $label");
        ok($exception && $exception->has_diagnostic('ERROR_ASYNC_IO_FAILURE'),
            'unsupported layers are rejected through the diagnostic framework')
            unless $allowed;
    }
}

done_testing();
