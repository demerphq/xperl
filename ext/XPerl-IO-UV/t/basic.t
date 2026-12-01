use strict;
use warnings;
use Test::More;
use XPerl::IO::UV;

if (XPerl::IO::UV::_available()) {
    is(XPerl::IO::UV::_libuv_version(), '1.53.0', 'uses the bundled libuv release');
    ok(!XPerl::IO::UV::_has_service(), 'loading the extension creates no event loop');
    my $first = XPerl::IO::UV::_next_id();
    cmp_ok(XPerl::IO::UV::_next_id(), '>', $first, 'native identities increase');
}
else {
    is(XPerl::IO::UV::_libuv_version(), undef, 'unavailable stub loads without libuv');
}
done_testing();
