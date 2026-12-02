#!./perl
use v5.40;
use Config;
use Encode qw(encode);
use Errno qw(EINTR);
use IO::Handle ();
use Time::HiRes qw(time);
use XS::APItest ();
use async;
use XPerl::Async::IO ();
no warnings qw(experimental::builtin experimental::defer);
use constant { WAIT => 0, PROGRESS => 1, EOF => 2, DONE => 3 };

die "This prototype requires nonblocking Unix pipes\n"
    unless $Config{useperlio} && $^O ne 'MSWin32' && $Config{d_fcntl};

sub try_read ($handle) {
    my $result = XS::APItest::perlio_nbio_read($handle, 8192);
    die "PerlIO read failed (errno $result->{error})\n" if $result->{status} < 0;
    return $result;
}

sub wait_ready ($handle, $result, $deadline) {
    die "Unexpected native wait descriptor\n"
        unless $result->{status} == WAIT && $result->{fd} == fileno($handle)
            && $result->{events} && !($result->{events} & ~3);
    my $wait = XPerl::Task::_io_wait($handle, $result->{events}, $deadline,
        XPerl::Async::IO::_error('prototype', 'The handle was closed or replaced'),
        XPerl::Async::IO::_timeout_error('prototype'));
    defer { $wait->cancel unless $wait->completed || $wait->failed }
    await $wait;
}

async sub receive ($handle, $stats, $deadline) {
    my $received = '';
    while (1) {
        my $result = try_read($handle);
        return $received if $result->{status} == EOF;
        if ($result->{status} == PROGRESS) {
            $received .= $result->{data};
        }
        else {
            $stats->{read}++;
            wait_ready($handle, $result, $deadline);
        }
    }
}

async sub transmit ($handle, $input, $stats, $deadline) {
    my $offset = 0;
    while ($offset < length($input)) {
        my $result = XS::APItest::perlio_nbio_write($handle, $input, $offset);
        $offset += $result->{transferred};
        die "PerlIO write failed after $offset bytes (errno $result->{error})\n"
            if $result->{status} < 0;
        if ($result->{status} == WAIT) {
            $stats->{write}++;
            wait_ready($handle, $result, $deadline);
        }
    }
    while (1) {
        my $result = XS::APItest::perlio_nbio_flush($handle);
        last if $result->{status} == DONE;
        die "PerlIO flush failed (errno $result->{error})\n"
            if $result->{status} < 0;
        $stats->{write}++;
        wait_ready($handle, $result, $deadline);
    }
    close($handle) or die "close writer: $!";
    return $offset;
}

pipe(my $reader, my $writer) or die "pipe: $!";
for my $handle ($reader, $writer) {
    binmode($handle, ':raw:perlio:encoding(UTF-8)')
        or die "encoding layer: $!";
    defined IO::Handle::blocking($handle, 0) or die "nonblocking: $!";
}

# The XS bindings preserve the native API's byte counts. An encoding layer
# accepts and returns internal UTF-8 bytes, independently of its wire encoding.
my $input = encode('UTF-8', "a\x{20ac}\x{10000}\n" x 131072);
my $received = '';
my ($offset, $writer_open, $waits, $read_waits, $write_waits) = (0, 1, 0, 0, 0);
my $deadline = time() + 10;

if (@ARGV) {
    die "Usage: $0 [--async]\n" unless @ARGV == 1 && $ARGV[0] eq '--async';
    my $stats = {read => 0, write => 0};
    my $root = async sub () {
        my $receiver = receive($reader, $stats, XPerl::Task::_now() + 10);
        await XPerl::Task->delay(0);
        die "The pending layered read blocked the timer\n"
            unless $stats->{read} && !$receiver->completed;
        my $sender = transmit($writer, $input, $stats, XPerl::Task::_now() + 10);
        my $output = await $receiver;
        await $sender;
        return $output;
    };
    my $output = run($root->());
    die "The async layered round trip changed the input\n" unless $output eq $input;
    die "The async adapter did not wait for both directions\n"
        unless $stats->{read} && $stats->{write};
    close($reader) or die "close reader: $!";
    say 'Async PerlIO UTF-8 round trip preserved ', length($input), ' internal UTF-8 bytes';
    say "Readiness waits: read=$stats->{read} write=$stats->{write}; timer completed during read";
    exit 0;
}

while (1) {
    die "Nonblocking prototype timed out\n" if time() >= $deadline;
    my $progress = 0;
    my @pending;
    my $result = try_read($reader);
    if ($result->{status} == PROGRESS) {
        $received .= $result->{data};
        $progress = 1;
    }
    last if $result->{status} == EOF;
    if ($result->{status} == WAIT) {
        $read_waits++;
        push @pending, $result;
    }

    if ($writer_open) {
        if ($offset < length($input)) {
            $result = XS::APItest::perlio_nbio_write($writer, $input, $offset);
            $offset += $result->{transferred};
            $progress = 1 if $result->{transferred};
            die "PerlIO write failed after $offset bytes (errno $result->{error})\n"
                if $result->{status} < 0;
            push @pending, $result if $result->{status} == WAIT;
        }

        $result = XS::APItest::perlio_nbio_flush($writer);
        die "PerlIO flush failed (errno $result->{error})\n" if $result->{status} < 0;
        if ($result->{status} == WAIT) {
            push @pending, $result;
            $write_waits++;
        }
        elsif ($offset == length($input)) {
            close($writer) or die "close writer: $!";
            $writer_open = 0;
            $progress = 1;
        }
    }

    # Attempt the layered operations before sleeping. Read-ahead can leave
    # decoded data available even when the descriptor has no readable bytes.
    next if $progress;
    my ($read_bits, $write_bits) = ('', '');
    die "No progress and no native wait dependency\n" unless @pending;
    for my $wait (@pending) {
        vec($read_bits, $wait->{fd}, 1) = 1 if $wait->{events} & 1;
        vec($write_bits, $wait->{fd}, 1) = 1 if $wait->{events} & 2;
    }
    my $ready = select($read_bits, $write_bits, undef, $deadline - time());
    next if $ready < 0 && $! == EINTR;
    die "select: $!" if $ready < 0;
    die "Nonblocking prototype timed out\n" unless $ready;
    $waits++;
}

die "The layered round trip changed the input\n" unless $received eq $input;
die "The prototype did not encounter input and output backpressure\n"
    unless $read_waits && $write_waits;
close($reader) or die "close reader: $!";
say 'PerlIO UTF-8 round trip preserved ', length($input), ' internal UTF-8 bytes';
say "Would-block observations: read=$read_waits write=$write_waits; select waits=$waits";
