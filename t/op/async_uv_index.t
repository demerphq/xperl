#!./perl
BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('XPerl/Async/IO/UV');
    require XPerl::Async::IO::UV;
    skip_all('native libuv backend unavailable') unless XPerl::Async::IO::UV::_available();
}
use v5.40;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use XPerl::Async::IO::UV ();

alarm 60;

sub snapshot () {
    return join ',', sort {$a <=> $b} map { $_->[0] } @{XPerl::Async::IO::UV::_events()};
}

my (@readers, @peers, @ids, %ready);
for my $index (0..7) {
    socketpair(my $reader, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    push @readers, $reader;
    push @peers, $peer;
    for (1..36) {
        my $id = XPerl::Async::IO::UV::_next_id();
        XPerl::Async::IO::UV::_watch($id, fileno($reader), 1);
        push @ids, $id;
        $ready{$id} = 1 if $index == 0 || $index == 3 || $index == 6;
    }
}
is(XPerl::Async::IO::UV::_stats()->[6], scalar @readers, 'subscriptions share their endpoint watch');
is(XPerl::Async::IO::UV::_stats()->[7], scalar @ids, 'native ownership accounts for every live subscription');
CORE::syswrite($peers[$_], 'x') // die $! for (0, 3, 6);
XPerl::Async::IO::UV::_pump(0);
ok(XPerl::Async::IO::UV::_ready(), 'sparse notifications make the service ready');
my $expected = join ',', sort {$a <=> $b} keys %ready;
is(snapshot(), $expected, 'sparse events include only the ready endpoints');
is(snapshot(), $expected, 'taking another snapshot does not consume readiness');

# Grow the indexes while the earlier ready subscriptions await delivery.
for (1..128) {
    my $id = XPerl::Async::IO::UV::_next_id();
    XPerl::Async::IO::UV::_watch($id, fileno($readers[1]), 1);
    push @ids, $id;
}
is(snapshot(), $expected, 'index growth preserves pending event snapshots');

srand(1729);
for (my $i = $#ids; $i > 0; --$i) {
    my $j = int(rand($i + 1));
    @ids[$i, $j] = @ids[$j, $i];
}
my @remaining;
for my $index (0..$#ids) {
    my $id = $ids[$index];
    if ($index % 3) { push @remaining, $id; next }
    XPerl::Async::IO::UV::_release($id, 0);
    XPerl::Async::IO::UV::_release($id, 0);
    delete $ready{$id};
}
is(snapshot(), join(',', sort {$a <=> $b} keys %ready),
    'shuffled cancellation removes only its own pending notifications');
XPerl::Async::IO::UV::_release($_, 0) for @remaining;
ok(!XPerl::Async::IO::UV::_ready(), 'removing all interests empties the ready list');
is(snapshot(), '', 'cancelled events cannot reappear in a later snapshot');
is(XPerl::Async::IO::UV::_stats()->[7], 0, 'cancellation releases all subscription storage');
XPerl::Async::IO::UV::_pump(0);
is(XPerl::Async::IO::UV::_stats()->[6], 0, 'shuffled native close callbacks retire every watch');

{
    socketpair(my $reader, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    my @shared;
    for (1..1000) {
        my $id = XPerl::Async::IO::UV::_next_id();
        XPerl::Async::IO::UV::_watch($id, fileno($reader), 1);
        push @shared, $id;
    }
    is(XPerl::Async::IO::UV::_stats()->[6], 1, 'many subscribers retain a single native socket watch');
    CORE::syswrite($peer, 'y') // die $!;
    XPerl::Async::IO::UV::_pump(0);
    is(scalar @{XPerl::Async::IO::UV::_events()}, scalar @shared, 'one event wakes every matching subscriber');
    XPerl::Async::IO::UV::_release($shared[$_], 1) for grep { $_ % 2 == 0 } 0..$#shared;
    is(snapshot(), join(',', @shared[grep { $_ % 2 } 0..$#shared]),
        'acknowledging alternate subscribers keeps the others ready');
    XPerl::Async::IO::UV::_release($_, 0) for @shared;
    XPerl::Async::IO::UV::_pump(0);
    is(XPerl::Async::IO::UV::_stats()->[6], 0, 'the shared watch retires after its final subscriber');
    CORE::sysread($reader, my $bytes, 1) // die $!;
    is($bytes, 'y', 'readiness snapshots and acknowledgments leave the payload untouched');
}

{
    socketpair(my $reader, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    my $both = XPerl::Async::IO::UV::_next_id();
    my $read = XPerl::Async::IO::UV::_next_id();
    XPerl::Async::IO::UV::_watch($both, fileno($reader), 3);
    XPerl::Async::IO::UV::_watch($read, fileno($reader), 1);
    XPerl::Async::IO::UV::_pump(0);
    is(snapshot(), "$both", 'writability wakes a combined subscription while its reader remains pending');
    XPerl::Async::IO::UV::_release($both, 1);
    CORE::syswrite($peer, 'z') // die $!;
    XPerl::Async::IO::UV::_pump(0);
    is(snapshot(), "$read", 'acknowledging both interests preserves the separate pending reader');
    XPerl::Async::IO::UV::_release($read, 0);
    XPerl::Async::IO::UV::_pump(0);
}

{
    socketpair(my $reader, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    my @ids = map { XPerl::Async::IO::UV::_next_id() } 1..10;
    # Submit IDs out of numeric order. A single observation publishes
    # matches in admission order even when read and write masks differ.
    my @early = @ids[5, 3, 0, 7, 1, 8];
    my @late = @ids[9, 2, 6, 4];
    my @masks = (3, 1, 2, 1, 3, 2);
    my $rows = sub { join ',', map { $_->[0] } @{XPerl::Async::IO::UV::_events()} };
    CORE::syswrite($peer, 'x') == 1 or die $!;
    XPerl::Async::IO::UV::_watch($early[$_], fileno($reader), $masks[$_]) for 0..$#early;
    XPerl::Async::IO::UV::_pump(0);
    is($rows->(), join(',', @early), 'mixed ready interests retain admission order');
    XPerl::Async::IO::UV::_watch($late[$_], fileno($reader), $masks[$_]) for 0..$#late;
    is($rows->(), join(',', @early), 'late same-mask subscribers wait for another observation');
    XPerl::Async::IO::UV::_pump(0);
    XPerl::Async::IO::UV::_release($late[3], 0);
    is($rows->(), join(',', @late[0..2], @early),
        'the next snapshot puts the new observation first and omits a cancelled member');
    XPerl::Async::IO::UV::_release($_, 0) for $late[2], @early[0, 4, 2, 5];
    is($rows->(), join(',', @late[0, 1], @early[1, 3]),
        'cancelling whole mask groups keeps separate observations in order');
    XPerl::Async::IO::UV::_release($_, 1) for @ids;
    ok(!XPerl::Async::IO::UV::_ready(), 'acknowledgment retires the remaining observations');
    XPerl::Async::IO::UV::_pump(0);
    XPerl::Async::IO::UV::_watch($early[$_], fileno($reader), $masks[$_]) for 0..$#early;
    XPerl::Async::IO::UV::_pump(0);
    ok(XPerl::Async::IO::UV::_ready(), 'the service reports readiness before the first snapshot');
    XPerl::Async::IO::UV::_watch($late[$_], fileno($reader), $masks[$_]) for 0..$#late;
    XPerl::Async::IO::UV::_reset();
    ok(!XPerl::Async::IO::UV::_has_service(), 'reset retires ready and pending groups on the same watch');
}

{
    my @live;
    for (1..2) {
        socketpair(my $reader, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
        push @live, [$reader, $peer];
        my $id = XPerl::Async::IO::UV::_next_id();
        XPerl::Async::IO::UV::_watch($id, fileno($reader), 1);
    }
    CORE::syswrite($live[0][1], 'q') // die $!;
    XPerl::Async::IO::UV::_pump(0);
    is(scalar @{XPerl::Async::IO::UV::_events()}, 1, 'ready and idle subscriptions coexist before reset');
    XPerl::Async::IO::UV::_reset();
    ok(!XPerl::Async::IO::UV::_has_service(), 'reset retires a service with live subscriptions');
    my $id = XPerl::Async::IO::UV::_next_id();
    XPerl::Async::IO::UV::_watch($id, fileno($live[1][0]), 1);
    is(snapshot(), '', 'a fresh service has no events left by reset');
    XPerl::Async::IO::UV::_release($id, 0);
    XPerl::Async::IO::UV::_reset();
}
done_testing();
