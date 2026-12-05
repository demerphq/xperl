#!./perl
BEGIN {
    chdir q{t} if -d q{t};
    require q{./test.pl};
    set_up_inc(q{../lib});
    skip_all_without_dynamic_extension(q{XPerl/Async/IO/UV});
    skip_all_without_dynamic_extension(q{XPerl/Async/IO/Worker});
    require XPerl::Async::IO::UV;
    skip_all(q{native libuv backend unavailable in this build}) unless XPerl::Async::IO::UV::_available();
    require XPerl::Async::IO::Worker;
    skip_all(q{native SIGPIPE protection required}) unless XPerl::Async::IO::Worker::_sigpipe_available();
}
use v5.40;
use async;
use XPerl::Task::Backend::Libuv;
use XPerl::Async::IO;
use IO::Socket::IP;
use IO::Handle;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC SOL_SOCKET SO_SNDBUF);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
use JSON::PP;
no warnings qw(experimental::builtin redefine);

my $output = shift;
my $samples = shift // 10;
my @observations;
my $block = pack('C*', map { ($_ * 73 + int($_ / 251)) % 256 } 0..65535);
my $payload = $block x 64;
alarm 60;

sub endpoints ($kind) {
    if ($kind eq 'pipe') {
        pipe(my $reader, my $writer) or die $!;
        return ($reader, $writer);
    }
    if ($kind eq 'local') {
        socketpair(my $reader, my $writer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
        setsockopt($writer, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
        return ($reader, $writer);
    }
    my $listener = IO::Socket::IP->new(LocalHost => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1, Type => SOCK_STREAM) or die $!;
    my $reader = IO::Socket::IP->new(PeerHost => '127.0.0.1',
        PeerPort => $listener->sockport, Type => SOCK_STREAM) or die $!;
    my $writer = $listener->accept or die $!;
    setsockopt($writer, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
    return ($reader, $writer);
}

sub through_eof ($reader) {
    IO::Handle::blocking($reader, 1);
    my $received = '';
    while (1) {
        my $count = sysread($reader, my $part, 65536);
        die "read: $!" unless defined $count;
        last unless $count;
        $received .= $part;
    }
    return $received;
}

# The unbuffered adapter is the oracle: its timeout count must match
# the complete kernel-delivered prefix, rather than a single available read.
# That adapter needs a nonblocking pipe, which Perl cannot make on Windows.
for my $kind ($^O eq 'MSWin32' ? qw(tcp local) : qw(pipe tcp local)) {
    my ($reader, $writer) = endpoints($kind);
    binmode($writer, ':raw:pop') or die $!;
    my $ok = eval { run(XPerl::Async::IO->write_all($writer, $payload, .002)); 1 };
    my $error = $@;
    ok(!$ok && XPerl::Async::IO::_diagnostic($error), "$kind baseline write times out");
    close $writer;
    my $received = through_eof($reader);
    is(length($received), XPerl::Async::IO::_details($error)->{transferred}, "$kind old timeout progress matches bytes through EOF");
    is($received, substr($payload, 0, length($received)), "$kind old transport preserves the payload prefix");
    push @observations, {kind => $kind, mode => 'existing', bytes => length($received),
        reported => XPerl::Async::IO::_details($error)->{transferred}};
}

local *XPerl::Task::_new_backend = sub { XPerl::Task::Backend::Libuv->new };
local *XPerl::Task::_existing_backend = sub {
    return XPerl::Task::Backend::Libuv::_has_service() ? XPerl::Task::Backend::Libuv->new : undef;
};

for my $kind (qw(pipe tcp local)) {
    for my $mode (qw(pending pending_pump done zero)) {
        # Prefilling the pipe needs a nonblocking writer, which Windows lacks.
        next if $mode eq 'zero' && ($kind ne 'pipe' || $^O eq 'MSWin32');
        for my $sample (1..($mode eq 'done' || $mode eq 'zero' ? 1 : $samples)) {
            my ($reader, $writer) = endpoints($kind);
            my $prefill = '';
            if ($mode eq 'zero') {
                IO::Handle::blocking($writer, 0);
                while (defined(my $count = syswrite($writer, 'Q' x 4096))) {
                    die 'prefill made no progress' unless $count;
                    $prefill .= 'Q' x $count;
                }
            }
            my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, $kind eq 'pipe');
            pipe(my $side_reader, my $side_writer) or die $!;
            my $side_stream = XPerl::Task::Backend::Libuv::adopt_duplicate($side_reader, 1);
            my $bytes = $mode eq 'done' ? substr($payload, 0, 32) : $payload;
            my ($target, $side, $id, $side_id, $before, $after, $side_published, $seconds);
            my %retirements;
            my $now = 100;
            local *XPerl::Task::_now = sub { $now };
            my $submit = \&XPerl::Task::Backend::Libuv::_submit;
            local *XPerl::Task::Backend::Libuv::_submit = sub ($native_id, @args) {
                $id = $native_id if $args[1] == 2;
                $side_id = $native_id if $args[1] == 1;
                $submit->($native_id, @args);
            };
            my $publish = \&XPerl::Task::Backend::Libuv::publish;
            local *XPerl::Task::Backend::Libuv::publish = sub ($self, $task, $token, $record) {
                my $native_id = $self->{tokens}{$token};
                my $accepted = $publish->($self, $task, $token, $record);
                ++$retirements{$native_id} if $accepted;
                return $accepted;
            };
            my $release = \&XPerl::Task::Backend::Libuv::release;
            local *XPerl::Task::Backend::Libuv::release = sub ($self, $token, $reason) {
                my $native_id = $self->{tokens}{$token};
                ++$retirements{$native_id};
                my $start = clock_gettime(CLOCK_MONOTONIC);
                $release->($self, $token, $reason);
                if ($native_id == $id) {
                    $before = XPerl::Task::Backend::Libuv::_observe_write($id);
                    XPerl::Task::Backend::Libuv::_guard(sub { XPerl::Task::Backend::Libuv::_pump(0) })
                        if $mode eq 'pending_pump' || $mode eq 'zero';
                    $after = XPerl::Task::Backend::Libuv::_observe_write($id);
                    $side_published = $side->completed;
                    $seconds = clock_gettime(CLOCK_MONOTONIC) - $start;
                }
            };
            my $root = async sub () {
                $target = XPerl::Task::Backend::Libuv::write_task($stream, $bytes, 1);
                $side = XPerl::Task::Backend::Libuv::read_task($side_stream, 4);
                syswrite($side_writer, 'side') == 4 or die $!;
                XPerl::Task::Backend::Libuv::_guard(sub { XPerl::Task::Backend::Libuv::_pump(0) })
                    if $mode eq 'done';
                $now = 200;
                my $ok = eval { await $target; 1 };
                my $error = ${^ERROR_OBJ};
                my $diagnostic = $error->find_diagnostic('ERROR_ASYNC_IO_TIMEOUT');
                ok($diagnostic && $diagnostic->code eq 'ERROR_ASYNC_IO_TIMEOUT'
                    && !defined $diagnostic->transferred,
                    "$kind $mode ordinary write timeout does not invent progress");
                my $timeout = !$ok && $error =~ /timeout/;
                return [$timeout, await $side];
            };
            my $result = run($root->());
            ok($result->[0], "$kind $mode deadline wins before delivery");
            if ($mode eq 'done') {
                ok($before->[0] && $before->[1] == length($bytes),
                    "$kind completed native write has an exact full count at withdrawal");
            }
            else {
                ok(!$before->[0] && !defined $before->[1],
                    "$kind callback-pending count is unknown rather than zero");
                is($before->[4], 0, "$kind uv_cancel accepted the pending write");
                is($after->[0] ? 1 : 0, $mode eq 'pending_pump' || $mode eq 'zero' ? 1 : 0,
                    "$kind one nonblocking pump determines callback availability");
            }
            ok(!$side_published && $result->[1] eq 'side', "$kind native-only pump preserves unrelated delivery");
            is($retirements{$side_id}, 1, "$kind unrelated read retires exactly once");
            my $final = XPerl::Task::Backend::Libuv::_observe_write($id);
            ok($final->[0], "$kind callback records final progress by request identity");
            close $writer;
            XPerl::Task::Backend::Libuv::close_stream($stream);
            XPerl::Task::Backend::Libuv::_pump(0);
            my $received = through_eof($reader);
            is(substr($received, 0, length($prefill), ''), $prefill, 'prefilled bytes precede the request')
                if length $prefill;
            is($final->[1], 0, 'withdrawal from a full pipe has a known zero result') if $mode eq 'zero';
            is(length($received), $final->[1], "$kind callback progress matches peer bytes through EOF");
            is($received, substr($bytes, 0, length($received)), "$kind received bytes form the exact payload prefix");
            push @observations, {kind => $kind, mode => $mode, sample => $sample,
                before => $before, after => $after, final => $final,
                peer_bytes => length($received), release_seconds => $seconds};
            XPerl::Task::Backend::Libuv::_reset();
        }
    }
}

# The experiment drains a sibling without blocking. Windows pipes cannot be
# read that way, so it uses TCP there.
my $sibling_kind = $^O eq 'MSWin32' ? 'tcp' : 'pipe';

# The controls disable preparation to reproduce the unsafe per-task pump.
# The prepared variant withdraws both writes before any shared-loop work.
for my $pump_mode (qw(deferred inline prepared)) {
    my $prepare = \&XPerl::Task::Backend::Libuv::prepare_expiry;
    local *XPerl::Task::Backend::Libuv::prepare_expiry = $pump_mode eq 'prepared' ? $prepare : sub {};
    my (@readers, @writers, @streams, @tasks, @ids, @drained);
    for (0..1) {
        my ($reader, $writer) = endpoints($sibling_kind);
        push @readers, $reader;
        push @writers, $writer;
        push @streams, XPerl::Task::Backend::Libuv::adopt_duplicate($writer, $sibling_kind eq 'pipe');
        push @drained, '';
    }
    my $now = 100;
    local *XPerl::Task::_now = sub { $now };
    my $submit = \&XPerl::Task::Backend::Libuv::_submit;
    local *XPerl::Task::Backend::Libuv::_submit = sub ($id, @args) {
        push @ids, $id;
        $submit->($id, @args);
    };
    my ($first, $other, $advanced);
    my $release = \&XPerl::Task::Backend::Libuv::release;
    local *XPerl::Task::Backend::Libuv::release = sub ($self, $token, $reason) {
        my $id = $self->{tokens}{$token};
        $release->($self, $token, $reason);
        unless (defined $first) {
            $first = $id;
            $other = $id == $ids[0] ? 1 : 0;
            IO::Handle::blocking($readers[$other], 0);
            my $count = sysread($readers[$other], my $part, 65536);
            die 'expected the sibling write prefix' unless defined $count && $count;
            $drained[$other] .= $part;
            XPerl::Task::Backend::Libuv::_guard(sub { XPerl::Task::Backend::Libuv::_pump(0) })
                if $pump_mode ne 'deferred';
            my $extra = sysread($readers[$other], my $more, 65536);
            $advanced = defined $extra ? $extra : 0;
            $drained[$other] .= $more if $advanced;
        }
    };
    my $root = async sub () {
        @tasks = map { XPerl::Task::Backend::Libuv::write_task($_, $payload, 1) } @streams;
        $now = 200;
        for my $task (@tasks) { eval { await $task } }
        return $tasks[0]->failed && $tasks[1]->failed;
    };
    ok(run($root->()), "$pump_mode shared-pump experiment expires both writes");
    if ($pump_mode eq 'inline') {
        ok($advanced > 0, 'pumping one withdrawal can advance an already-due sibling');
    }
    else {
        is($advanced, 0, 'withdrawing the entire due batch before pumping avoids that progress');
    }
    for my $index (0..1) {
        close $writers[$index];
        XPerl::Task::Backend::Libuv::close_stream($streams[$index]);
    }
    XPerl::Task::Backend::Libuv::_pump(0);
    for my $index (0..1) {
        $drained[$index] .= through_eof($readers[$index]);
        my $audit = XPerl::Task::Backend::Libuv::_observe_write($ids[$index]);
        is(length($drained[$index]), $audit->[1], "$pump_mode sibling progress matches bytes through EOF");
        is($drained[$index], substr($payload, 0, length($drained[$index])), "$pump_mode sibling preserves the payload prefix");
    }
    push @observations, {mode => "due_batch_$pump_mode", advanced_after_expiry => $advanced,
        sibling => $other, bytes => [map { length $_ } @drained]};
    XPerl::Task::Backend::Libuv::_reset();
}

for my $kind (qw(pipe tcp local)) {
    my ($reader, $writer) = endpoints($kind);
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, $kind eq 'pipe');
    my ($target, $at_publication);
    my $now = 100;
    local *XPerl::Task::_now = sub { $now };
    my $release = \&XPerl::Task::Backend::Libuv::release;
    local *XPerl::Task::Backend::Libuv::release = sub ($self, $token, $reason) {
        $at_publication = [$target->failed ? 1 : 0, XPerl::Async::IO::_details(XPerl::Task::_get_timeout_error($target))->{transferred}];
        $release->($self, $token, $reason);
    };
    my $root = async sub () {
        $target = XPerl::Task::Backend::Libuv::timeout_write_task($stream, $payload, 1);
        $now = 200;
        eval { await $target };
        return $@;
    };
    my $error = run($root->());
    isa_ok($error, 'XPerl::Exception');
    ok(!$at_publication->[0] && defined $at_publication->[1],
        "$kind exact timeout count is determined before terminal publication");
    close $writer;
    XPerl::Task::Backend::Libuv::close_stream($stream);
    XPerl::Task::Backend::Libuv::_pump(0);
    my $received = through_eof($reader);
    is(length($received), XPerl::Async::IO::_details($error)->{transferred}, "$kind typed timeout reports exact peer prefix length");
    is($received, substr($payload, 0, length($received)), "$kind typed timeout preserves prefix content");
    is(XPerl::Async::IO::_details($error)->{transferred}, $at_publication->[1], "$kind published progress remains unchanged after retirement");
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($reader, $writer) = endpoints('pipe');
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, 1);
    my $now = 100;
    local *XPerl::Task::_now = sub { $now };
    my $ok = eval { run(XPerl::Task::Backend::Libuv::timeout_write_task($stream, $payload, 0)); 1 };
    my $error = $@;
    ok(!$ok && XPerl::Async::IO::_details($error)->{transferred} == 0, 'pre-admission timeout has a definite zero count');
    is(XPerl::Task::Backend::Libuv::_stats()->[0], 0, 'pre-admission timeout submits no native write');
    XPerl::Task::Backend::Libuv::_reset();
}

{
    my ($reader, $writer) = endpoints('pipe');
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, 1);
    my ($target, $now) = (undef, 100);
    local *XPerl::Task::_now = sub { $now };
    local *XPerl::Task::Backend::Libuv::_observe_write = sub { [0, undef, 0, 1, 0] };
    my $source_error;
    local $SIG{__EXCEPT__} = sub ($error) {
        $source_error //= $error if $error->has_diagnostic('ERROR_ASYNC_IO_FAILURE');
    };
    my $root = async sub () {
        $target = XPerl::Task::Backend::Libuv::timeout_write_task($stream, $payload, 1);
        $now = 200;
        return await $target;
    };
    my $ok = eval { run($root->()); 1 };
    my $error = ${^ERROR_OBJ};
    ok(!$ok && builtin::blessed($error) && $error->has_diagnostic('ERROR_ASYNC_IO_FAILURE',
        operation => 'write', progress_known => 0),
        'unavailable progress fails preparation rather than publishing a false count');
    is(builtin::refaddr($error), builtin::refaddr($source_error),
        'run preserves the original preparation failure');
    $ok = eval { $target->result; 1 };
    my $published = ${^ERROR_OBJ};
    ok(!$ok && $published->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED'),
        'failed preparation cancels pending work instead of publishing an unfinished timeout');
    is(XPerl::Task::Backend::Libuv::_stats()->[0], 0, 'failed progress preparation releases native registrations');
    XPerl::Task::Backend::Libuv::_reset();
}

for my $kind (qw(pipe tcp local)) {
    my (@readers, @writers, @streams, @tasks);
    for (1..2) {
        my ($reader, $writer) = endpoints($kind);
        push @readers, $reader;
        push @writers, $writer;
        push @streams, XPerl::Task::Backend::Libuv::adopt_duplicate($writer, $kind eq 'pipe');
    }
    my %stream_index = map { $streams[$_]{id} => $_ } 0..$#streams;
    my %native_index;
    my $submit = \&XPerl::Task::Backend::Libuv::_submit;
    local *XPerl::Task::Backend::Libuv::_submit = sub ($id, $stream, @args) {
        $native_index{$id} = $stream_index{$stream};
        $submit->($id, $stream, @args);
    };
    my $cancelled;
    my $reason = XPerl::Exception->_from_code('ERROR_ASYNC_TASK_CANCELLED');
    my $observe = \&XPerl::Task::Backend::Libuv::_observe_write;
    local *XPerl::Task::Backend::Libuv::_observe_write = sub ($id) {
        my $row = $observe->($id);
        if (!defined $cancelled) {
            $cancelled = 1 - $native_index{$id};
            $tasks[$cancelled]->cancel($reason);
        }
        return $row;
    };
    my $now = 100;
    local *XPerl::Task::_now = sub { $now };
    my $root = async sub () {
        @tasks = map { XPerl::Task::Backend::Libuv::timeout_write_task($_, $payload, 1) } @streams;
        $now = 200;
        my @errors;
        for my $task (@tasks) {
            eval { await $task };
            push @errors, $@;
        }
        return \@errors;
    };
    my $errors = run($root->());
    ok(defined $cancelled
        && builtin::refaddr($errors->[$cancelled]) == builtin::refaddr($reason),
        "$kind cancellation during progress collection retains its own result");
    my $survivor = 1 - $cancelled;
    is($errors->[$survivor]->contents->[0]->code, 'ERROR_ASYNC_IO_TIMEOUT',
        "$kind sibling timeout survives cancellation during progress collection");
    close $_ for @writers;
    XPerl::Task::Backend::Libuv::close_stream($_) for @streams;
    XPerl::Task::Backend::Libuv::_guard(sub { XPerl::Task::Backend::Libuv::_pump(0) });
    my @received = map { through_eof($_) } @readers;
    is(length($received[$survivor]), XPerl::Async::IO::_details($errors->[$survivor])->{transferred},
        "$kind surviving timeout retains its exact peer byte count");
    XPerl::Task::Backend::Libuv::_reset();
}

# Exhausting the diagnostic history must lose evidence, not manufacture a
# successful zero-byte write. The production request registry is separate.
{
    my ($reader, $writer) = endpoints('pipe');
    my $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($writer, 1);
    my ($first, $last);
    my $submit = \&XPerl::Task::Backend::Libuv::_submit;
    local *XPerl::Task::Backend::Libuv::_submit = sub ($id, @args) {
        $first //= $id;
        $last = $id;
        $submit->($id, @args);
    };
    for (1..130) {
        run(XPerl::Task::Backend::Libuv::write_task($stream, 'x'));
        sysread($reader, my $byte, 1) == 1 or die $!;
    }
    ok(!defined XPerl::Task::Backend::Libuv::_observe_write($first), 'evicted write evidence is unavailable');
    is(XPerl::Task::Backend::Libuv::_observe_write($last)->[1], 1, 'recent write retains its actual count');
    XPerl::Task::Backend::Libuv::_reset();
}

if (defined $output) {
    open my $file, '>', $output or die $!;
    print {$file} JSON::PP->new->canonical->pretty->encode(\@observations);
    close $file or die $!;
}
alarm 0;
done_testing;
