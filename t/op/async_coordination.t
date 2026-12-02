#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('IO');
    skip_all_without_dynamic_extension('Socket');
    skip_all_without_dynamic_extension('Time::HiRes');
}
use v5.40;
use async;
use XPerl::Async::IO;
use IO::Socket::INET;
use Config ();
use builtin 'refaddr';
use Socket qw(AF_INET SOCK_STREAM pack_sockaddr_in inet_aton SHUT_WR);
no warnings 'experimental::builtin';

$SIG{ALRM} = sub { die "async coordination test timed out\n" };
alarm 30;

my $listener = IO::Socket::INET->new(
    LocalAddr => '127.0.0.1', LocalPort => 0,
    Listen => 5, Proto => 'tcp', ReuseAddr => 1,
) or die $!;
socket(my $client, AF_INET, SOCK_STREAM, 0) or die $!;

my $main = async sub () {
    my $accept = XPerl::Async::IO->accept($listener, 2);
    await XPerl::Async::IO->connect($client,
        pack_sockaddr_in($listener->sockport, inet_aton('127.0.0.1')), 2);
    my $server = await $accept;

    # One transport feeds independent request results. Request cleanup owns
    # its children, while the connection's reader outlives either request.
    my ($first, $publish_first) = XPerl::Task->deferred;
    my ($second, $publish_second) = XPerl::Task->deferred;
    my ($ended, $publish_end) = XPerl::Task->deferred;
    my @cleanup;
    my $original_failure;
    my $pump = (async sub () {
        $publish_first->resolve(await XPerl::Async::IO->read($server, 1, 2));
        $publish_second->resolve(await XPerl::Async::IO->read($server, 1, 2));
    })->();
    my $request_a = (async sub () {
        my ($cleanup_ready, $allow_cleanup) = XPerl::Task->deferred;
        my ($started, $publish_started) = XPerl::Task->deferred;
        my $child = (async sub () {
            $publish_started->resolve;
            await $cleanup_ready;
            await XPerl::Task->delay(0);
            push @cleanup, 'child';
        })->();
        await $started;
        my $ok = eval {
            is(await $first, 'A', 'the first request receives its input');
            die "request failed\n";
        };
        my $error = $original_failure = ${^ERROR_OBJ} // $@;
        is($child->state, 'waiting', 'request failure leaves its owned child active');
        $allow_cleanup->resolve;
        await $child;
        await XPerl::Task->delay(0);
        push @cleanup, 'request';
        $publish_end->resolve;
        die $error unless $ok;
    })->();
    my $request_b = (async sub () { return await $second })->();
    my $observer_a = (async sub () { await $ended; return join(',', @cleanup) })->();
    my $observer_b = (async sub () { await $ended; return join(',', @cleanup) })->();

    is(await XPerl::Async::IO->write_all($client, 'A', 2), 1, 'the connection sends the first request input');
    my $ok = eval { await $request_a; 1 };
    my $caught = ${^ERROR_OBJ} // $@;
    ok(!$ok, 'the first request fails independently');
    like("$caught", qr/request failed/, 'the request keeps its original failure');
    is(refaddr($caught), refaddr($original_failure), 'asynchronous child cleanup preserves the exception envelope');
    is($request_b->state, 'waiting', 'the sibling is still waiting when the first request fails');
    is(await XPerl::Async::IO->write_all($client, 'B', 2), 1, 'the connection accepts the second request input');
    is(await $request_b, 'B', 'a sibling request survives on the same connection');
    is(await $observer_a, 'child,request', 'an end observer sees completed asynchronous cleanup');
    is(await $observer_b, 'child,request', 'end observers have independent waiting relationships');
    await $pump;

    await XPerl::Async::IO->write_all($client, 'C', 2);
    is(await XPerl::Async::IO->read($server, 1, 2), 'C', 'request failure leaves the transport usable');
    ok(shutdown($client, SHUT_WR), 'the caller can half-close its sending direction');
    is(await XPerl::Async::IO->read($server, 1, 2), '', 'the peer observes EOF after the half-close');
    is(await XPerl::Async::IO->write_all($server, 'reply', 2), 5, 'the reverse direction remains writable');
    is(await XPerl::Async::IO->read($client, 5, 2), 'reply', 'the half-closed endpoint receives a response');
    XPerl::Async::IO->close_now($server);
    is(await XPerl::Async::IO->read($client, 1, 2), '', 'final peer close ends the reverse direction');
    XPerl::Async::IO->close_now($client);
    XPerl::Async::IO->close_now($listener);
    return 'finished';
};

is(run($main->()), 'finished', 'public tasks coordinate request and connection lifetimes');

SKIP: {
    skip('requires POSIX pipes', 6) if $^O eq 'MSWin32' || !$Config::Config{d_pipe};
    pipe(my $reader, my $writer) or die $!;
    my $main = async sub () {
        my ($reading, $publish_reading) = XPerl::Task->deferred;
        my ($ended, $publish_end) = XPerl::Task->deferred;
        my $cleaned = 0;
        my $original_failure;
        my $request = (async sub () {
            my ($started, $publish_started) = XPerl::Task->deferred;
            my ($cleanup_ready, $allow_cleanup) = XPerl::Task->deferred;
            my $child = (async sub () {
                $publish_started->resolve;
                await $cleanup_ready;
                await XPerl::Task->delay(0);
                $cleaned = 1;
            })->();
            await $started;
            my $ok = eval {
                my $read = XPerl::Async::IO->read($reader, 1, 2);
                $publish_reading->resolve;
                my $bytes = await $read;
                die "peer disconnected\n" unless length $bytes;
                1;
            };
            my $error = $original_failure = ${^ERROR_OBJ} // $@;
            is($child->state, 'waiting', 'peer disconnect leaves owned child work active');
            $allow_cleanup->resolve;
            await $child;
            $publish_end->resolve($cleaned);
            die $error unless $ok;
        })->();
        my $observer = (async sub () { return await $ended })->();
        await $reading;
        XPerl::Async::IO->close_now($writer);
        my $ok = eval { await $request; 1 };
        my $caught = ${^ERROR_OBJ} // $@;
        ok(!$ok, 'peer disconnect fails its request');
        like("$caught", qr/peer disconnected/, 'asynchronous cleanup preserves the disconnect failure');
        is(refaddr($caught), refaddr($original_failure), 'disconnect cleanup preserves its canonical exception');
        is(await $observer, 1, 'end notification follows asynchronous child cleanup after disconnect');
        XPerl::Async::IO->close_now($reader);
        return $cleaned;
    };
    ok(run($main->()), 'peer disconnect does not force premature run termination');
}

alarm 0;
done_testing();
