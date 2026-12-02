#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require XPerl::Task;
    skip_all('requires native completion and SSL') unless eval {
        XPerl::Task::_native_backend() && require IO::Socket::SSL;
    };
}
use v5.40;
use XPerl::Async::IO::TLS;
use XPerl::Task::Backend::Libuv;
no warnings 'redefine';
local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
local *XPerl::Async::IO::TLS::_completion_reads = sub ($state) { 1 };
local *XPerl::Async::IO::TLS::_completion_stream = sub ($state) {
    die 'submission inside the SSL engine' if $state->{engine_depth};
    return XPerl::Task::Backend::Libuv::adopt_duplicate($state->{handle});
};
my $result = do './op/async_tls.t';
die ${^ERROR_OBJ} // $@ unless $result;
