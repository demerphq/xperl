use strict;
use warnings;
use Test::More;
use XPerl::Async::IO::UV;

if (XPerl::Async::IO::UV::_available()) {
    is(XPerl::Async::IO::UV::_libuv_version(), '1.53.0', 'uses the bundled libuv release');
    ok(!XPerl::Async::IO::UV::_has_service(), 'loading the extension creates no event loop');
    my $first = XPerl::Async::IO::UV::_next_id();
    cmp_ok(XPerl::Async::IO::UV::_next_id(), '>', $first, 'native identities increase');
}
else {
    is(XPerl::Async::IO::UV::_libuv_version(), undef, 'unavailable stub loads without libuv');
}
done_testing();
