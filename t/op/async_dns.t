#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all('requires native resolver workers') unless eval {
        require XPerl::Async::IO::Worker;
        XPerl::Async::IO::Worker::_available(1);
    };
}
use strict;
use warnings;
use async;
use XPerl::Async::IO::DNS;
use XPerl::Async::IO::Disk;
use Socket qw(SOCK_STREAM AF_INET AF_INET6 AI_NUMERICHOST AI_NUMERICSERV getaddrinfo);
use Time::HiRes ();
use File::Spec ();
no warnings 'experimental::builtin';
$SIG{ALRM} = sub { die "async DNS test timed out\n" };
alarm 60;

sub addresses_are ($got, $want, $description) {
    my $same = @$got == @$want;
    if ($same) {
        for my $index (0..$#$got) {
            $same &&= eq_hash($got->[$index], $want->[$index]);
        }
    }
    ok($same, $description);
}

my %hints = (socktype => SOCK_STREAM, flags => AI_NUMERICHOST | AI_NUMERICSERV);
my ($error, @expected) = getaddrinfo('127.0.0.1', '443', \%hints);
is(0 + $error, 0, 'numeric reference lookup succeeds');
my $addresses = run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints));
addresses_are($addresses, \@expected, 'numeric records preserve Socket fields, bytes and order');
my ($ipv6_error, @ipv6) = getaddrinfo('::1', '80', \%hints);
SKIP: {
    skip 'system resolver has no IPv6 support', 1 if $ipv6_error;
    addresses_are(run(XPerl::Async::IO::DNS->resolve('::1', '80', \%hints)), \@ipv6,
        'IPv6 socket addresses retain their full packed representation');
}
my ($null_error, @null_host) = getaddrinfo(undef, '80', \%hints);
addresses_are(run(XPerl::Async::IO::DNS->resolve(undef, '80', \%hints)), \@null_host,
    'an absent host follows the system resolver rules');
addresses_are(run(XPerl::Async::IO::DNS->resolve('', '80', \%hints)), \@null_host,
    'an empty host is treated as absent, as in Socket');
my ($empty_error, @empty_service) = getaddrinfo('127.0.0.1', '', \%hints);
addresses_are(run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '', \%hints)), \@empty_service,
    'an empty service is treated as absent, as in Socket');

sub failure ($task) {
    return undef if eval { run($task); 1 };
    return $@;
}
my ($bad_code) = getaddrinfo('not-a-numeric-address', '80', \%hints);
my $bad = failure(XPerl::Async::IO::DNS->resolve('not-a-numeric-address', '80', \%hints));
isa_ok($bad, 'XPerl::Exception');
is(XPerl::Async::IO::_details($bad)->{resolver_code}, 0 + $bad_code, 'resolver errors preserve their signed EAI code');
is(XPerl::Async::IO::_details($bad)->{errno}, 0, 'resolver errors are not mistaken for errno values');
is(XPerl::Async::IO::_details($bad)->{operation}, 'resolve', 'resolver errors identify the operation');
like("$bad", qr/resolve:/, 'resolver diagnostics have a readable message');

{
    my $exception = bless {}, 'FormatterFailure';
    no warnings 'redefine';
    local *XPerl::Async::IO::DNS::_resolver_error = sub { die $exception };
    my $work = async sub () {
        my $bad = XPerl::Async::IO::DNS->resolve('not-numeric', '80', \%hints);
        my $good = XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints);
        my $ok = eval { await $bad; 1 };
        my $error = $@;
        my $records = await $good;
        return [$ok, $error, $records];
    };
    my $result = run($work->());
    ok(!$result->[0] && $result->[1] == $exception, 'a formatter exception reaches its waiting task');
    addresses_are($result->[2], \@expected, 'a formatter exception does not lose other completions');
}

for my $arguments (
    ["host\0other", '80'], ["\x{100}", '80'], [[], '80'],
    ['127.0.0.1', "80\0"], ['127.0.0.1', '80', []],
    ['127.0.0.1', '80', {unknown => 1}], ['127.0.0.1', '80', {flags => -1}],
) {
    my $ok = eval { XPerl::Async::IO::DNS->resolve(@$arguments); 1 };
    ok(!$ok && XPerl::Async::IO::_diagnostic($@), 'invalid resolver input fails before submission');
}
my ($host, $service, $options) = ('127.0.0.1', '443', {%hints});
my $saved = XPerl::Async::IO::DNS->resolve($host, $service, $options);
$host = 'not-numeric';
$service = 'not-a-service';
$options->{flags} = 0;
addresses_are(run($saved), \@expected, 'task creation snapshots host, service and hints');
my $expired = failure(XPerl::Async::IO::DNS->resolve('127.0.0.1', '80', \%hints, 0));
isa_ok($expired, 'XPerl::Exception');
like("$expired", qr/timed out/, 'an expired task does not start a lookup');

# Hold the resolver thread in a known syscall. DNS deadlines and disk work
# must remain responsive without waiting for that syscall to return.
pipe(my $reader, my $writer) or die $!;
my $barrier = XPerl::Async::IO::Worker::_submit_fd(10, fileno($reader), 0, 1, undef, -1, 1) // die $!;
my $end = Time::HiRes::time() + 3;
while (XPerl::Async::IO::Worker::_debug_state(1)->{active} != $barrier) {
    die 'resolver barrier did not start' if Time::HiRes::time() > $end;
    Time::HiRes::sleep(.001);
}
async sub independent () {
    my $lookup = XPerl::Async::IO::DNS->resolve('127.0.0.1', '80', \%hints, .01);
    my $disk = XPerl::Async::IO::Disk->read_at(File::Spec->rel2abs('op/async_dns.t'), 0, 8);
    my $bytes = await $disk;
    my $ok = eval { await $lookup; 1 };
    return [$bytes, !$ok && XPerl::Async::IO::_diagnostic($@)];
}
my $result;
my $ok = eval { $result = run(independent()); 1 };
syswrite($writer, 'x') == 1 or die $!;
die $@ unless $ok;
is($result->[0], '#!./perl', 'a blocked resolver does not occupy the disk service');
ok($result->[1], 'lookup timeout does not join the blocked resolver');
addresses_are(run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints)), \@expected,
    'a later run drains abandoned lookup completions');

async sub crowded () {
    my @lookups = map { XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints) } 1..300;
    for my $lookup (@lookups) {
        my $answers = await $lookup;
        die 'lookup lost its address' unless @$answers && $answers->[0]{addr} eq $expected[0]{addr};
    }
    return 1;
}
ok(run(crowded()), 'bounded resolver queues apply backpressure without dropping tasks');
is(XPerl::Async::IO::Worker::_debug_state(1)->{outstanding}, 0, 'collected lookups release request credits');
is(XPerl::Async::IO::Worker::_debug_state(1)->{bytes}, 0, 'collected lookups release native result storage');

SKIP: {
    skip 'requires ithreads', 2 unless $Config::Config{useithreads};
    require threads;
    my $a = threads->create(sub { run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints))->[0]{addr} });
    my $b = threads->create(sub { run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443', \%hints))->[0]{addr} });
    is($a->join, $expected[0]{addr}, 'a cloned interpreter owns its resolver queue');
    is($b->join, $expected[0]{addr}, 'another interpreter cannot collect its sibling results');
}
alarm 0;
done_testing();
