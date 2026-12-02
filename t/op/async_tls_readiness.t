#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all('requires native SIGPIPE protection and SSL') unless eval {
        require XPerl::Async::IO::Worker;
        require IO::Socket::SSL;
        XPerl::Async::IO::Worker::_sigpipe_available();
    };
}
use v5.40;
use XPerl::Async::IO::TLS;
no warnings 'redefine';
local *XPerl::Async::IO::TLS::_completion_reads = sub ($state) { 0 };
local *XPerl::Async::IO::TLS::_completion_writes = sub ($state) { 0 };
my $result = do './op/async_tls.t';
die ${^ERROR_OBJ} // $@ unless $result;
