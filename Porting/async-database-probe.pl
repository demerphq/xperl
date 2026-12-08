use v5.40;
use async;
no warnings 'experimental::builtin';
use Time::HiRes qw(time);
use Test::More;
use XPerl::JSON qw(encode_json);

my @missing;
for my $module (qw(DBI DBD::Pg DBD::mysql)) {
    local $@;
    local ${^ERROR_OBJ};
    my $file = ($module =~ s{::}{/}gr) . '.pm';
    push @missing, $module unless eval { require $file; 1 };
}
if (@missing) {
    print STDERR "$0 requires unavailable modules: ", join(', ', @missing), "\n";
    exit 2;
}

die "Set XPERL_PG_PASSWORD and XPERL_MYSQL_PASSWORD for local xperl_async databases\n"
    unless length($ENV{XPERL_PG_PASSWORD} // '')
        && length($ENV{XPERL_MYSQL_PASSWORD} // '');

$SIG{ALRM} = sub { die "Database probe timed out\n" };
alarm 30;

sub watch_socket ($fd, $mask) {
    # This investigation uses the private readiness primitive because the
    # byte I/O wrapper changes nonblocking flags on the driver's socket.
    open my $socket, '+<&', $fd or die "Cannot duplicate database socket: $!";
    binmode $socket;
    return XPerl::Task::_io_wait($socket, $mask, undef, undef, undef);
}

my $pg = DBI->connect(
    'dbi:Pg:dbname=xperl_async;hostaddr=127.0.0.1',
    'xperl_async', $ENV{XPERL_PG_PASSWORD},
    {RaiseError => 1, PrintError => 0, AutoCommit => 1, pg_async_connect => 1},
);
run((async sub {
    while (my $status = $pg->pg_continue_connect) {
        die "PostgreSQL connect failed: $status" if $status < 0;
        await watch_socket($pg->{pg_socket}, $status);
    }
})->());
is($pg->selectrow_array('SELECT 42'), 42, 'PostgreSQL asynchronous connect');

my $mysql = DBI->connect(
    'dbi:mysql:database=xperl_async;host=127.0.0.1',
    'xperl_async', $ENV{XPERL_MYSQL_PASSWORD},
    {RaiseError => 1, PrintError => 0, AutoCommit => 1, mysql_auto_reconnect => 0},
);
my @measurements;
diag("DBI $DBI::VERSION; DBD::Pg $DBD::Pg::VERSION; DBD::mysql $DBD::mysql::VERSION");

for my $driver (qw(Pg mysql)) {
    my $dbh = $driver eq 'Pg' ? $pg : $mysql;
    my $fd = $driver eq 'Pg' ? $dbh->{pg_socket} : $dbh->mysql_fd;
    my $ready = $driver eq 'Pg' ? 'pg_ready' : 'mysql_async_ready';
    my $result = $driver eq 'Pg' ? 'pg_result' : 'mysql_async_result';
    my $attrs = $driver eq 'Pg' ? {pg_async => DBD::Pg::PG_ASYNC()} : {async => 1};
    my $sql = $driver eq 'Pg'
        ? 'SELECT 7, pg_sleep(0.15)'
        : 'SELECT 7, SLEEP(0.15)';
    my $sth = $dbh->prepare($sql, $attrs);
    my ($ticks, $finished) = (0, 0);

    run((async sub {
        my $ticker = (async sub {
            while (!$finished) {
                await XPerl::Task->delay(0.01);
                ++$ticks;
            }
        })->();
        $sth->execute;
        await watch_socket($fd, 1) until $sth->$ready;
        $sth->$result;
        is($sth->fetchrow_arrayref->[0], 7, "$driver delayed result");
        $sth->finish;
        $finished = 1;
        await $ticker;
    })->());
    ok($ticks > 2, "$driver waiting allows concurrent timer progress");

    $dbh->do('CREATE TEMPORARY TABLE xperl_async_probe (value INTEGER)');
    $dbh->begin_work;
    $dbh->do('INSERT INTO xperl_async_probe VALUES (42)');
    $dbh->rollback;
    is($dbh->selectrow_array('SELECT COUNT(*) FROM xperl_async_probe'),
        0, "$driver rollback on the same connection");
    $dbh->do('DROP TABLE xperl_async_probe');

    my $large_sql = $driver eq 'Pg'
        ? q{SELECT repeat('x', 16384); SELECT pg_sleep(0.3)}
        : q{SELECT REPEAT('x', 8192), SLEEP(0.02) FROM information_schema.columns LIMIT 20};
    my $large = $dbh->prepare($large_sql, $attrs);
    run((async sub {
        $large->execute;
        await watch_socket($fd, 1) until $large->$ready;
        my $start = time;
        $large->$result;
        my $elapsed = time - $start;
        push @measurements, {driver => $driver, result_call_seconds => $elapsed};
        pass("$driver result collection completed after readiness");
        $large->finish;
    })->());
    is($dbh->selectrow_array('SELECT 42'), 42, "$driver connection reusable");

    my $cancel_sql = $driver eq 'Pg' ? 'SELECT pg_sleep(5)'
        : 'SELECT COUNT(*) FROM information_schema.columns a CROSS JOIN information_schema.columns b CROSS JOIN information_schema.columns c';
    my $cancelled = $dbh->prepare($cancel_sql, $attrs);
    my $control = $driver eq 'mysql'
        ? DBI->connect('dbi:mysql:database=xperl_async;host=127.0.0.1',
            'xperl_async', $ENV{XPERL_MYSQL_PASSWORD},
            {RaiseError => 1, PrintError => 0, AutoCommit => 1})
        : undef;
    $dbh->begin_work if $driver eq 'Pg';
    run((async sub {
        $cancelled->execute;
        await XPerl::Task->delay(0.05);
        if ($driver eq 'Pg') {
            ok($dbh->pg_send_cancel, 'PostgreSQL sends cancellation request');
        }
        else {
            my $id = 0 + $dbh->{mysql_thread_id};
            $control->do("KILL QUERY $id");
            pass('MySQL control connection sends cancellation request');
        }
        await watch_socket($fd, 1) until $cancelled->$ready;
        {
            local $dbh->{RaiseError} = 0;
            local $cancelled->{RaiseError} = 0;
            my $rv = $cancelled->$result;
            ok(!defined($rv) || $rv <= 0, "$driver reports interrupted query");
            my $state = $driver eq 'Pg' ? $dbh->state : $cancelled->state;
            is($state, $driver eq 'Pg' ? '57014' : '70100',
                "$driver preserves cancellation SQLSTATE");
        }
    })->());
    $dbh->rollback if $driver eq 'Pg';
    $control->disconnect if $control;
    is($dbh->selectrow_array('SELECT 42'), 42, "$driver reusable after cancellation recovery");
}

diag(encode_json(\@measurements));
$pg->disconnect;
$mysql->disconnect;
done_testing;
