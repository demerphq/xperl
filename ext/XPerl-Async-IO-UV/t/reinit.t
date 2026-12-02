use strict;
use warnings;
use Config;
use Test::More;
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;
use Text::ParseWords qw(shellwords);
use XPerl::Async::IO::UV;

plan skip_all => 'requires a native backend' unless XPerl::Async::IO::UV::_available();
plan skip_all => 'requires simultaneous interpreters' unless $Config{usemultiplicity};
plan skip_all => 'requires the native worker extension' unless eval {
    require XPerl::Async::IO::Worker;
    XPerl::Async::IO::Worker::_sigpipe_available();
};
my $core = File::Spec->rel2abs("$FindBin::Bin/../../..");
my $library = "$core/$Config{libperl}";
plan skip_all => 'requires a static libperl in the core build tree'
    unless $Config{libperl} =~ /\.a\z/ && -f $library && -f "$core/perl.h";
require ExtUtils::CBuilder;
my $builder = ExtUtils::CBuilder->new(quiet => 1);
plan skip_all => 'requires a C compiler' unless $builder->have_compiler;

my $directory = tempdir(DIR => '.', CLEANUP => 1);
my $object = $builder->compile(
    source => "$FindBin::Bin/reinit.c", include_dirs => [$core],
    object_file => "$directory/reinit$Config{obj_ext}",
);
my $executable = $builder->link_executable(
    objects => [$object, $library], exe_file => "$directory/reinit$Config{exe_ext}",
    extra_linker_flags => [shellwords($Config{libs}), shellwords($Config{ccdlflags})],
);
open my $run, '-|', $executable, "-I$core/lib", "-I$core/lib" or die $!;
my $output = do {local $/; <$run>};
close $run;
is($?, 0, 'simultaneous interpreters survive teardown in either order');
is($output, "independent loops survive repeated interpreter teardown\n",
    'the surviving interpreter keeps its own event loop');

SKIP: {
    opendir(my $fds, '/proc/self/fd') or skip 'requires /proc/self/fd to count open descriptors', 2;
    closedir $fds;

    # Leave a write in libuv and a readiness watch on an idle listener.
    # The embedding host keeps the creator alive through each destruction.
    my $setup = <<'PERL';
use IO::Socket::INET;
use Socket qw(SOL_SOCKET SO_RCVBUF SO_SNDBUF);
my $listener = IO::Socket::INET->new(
    LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 1, Proto => 'tcp',
) or die $!;
setsockopt($listener, SOL_SOCKET, SO_RCVBUF, pack('i', 4096)) or die $!;
our $socket = IO::Socket::INET->new(
    PeerAddr => '127.0.0.1', PeerPort => $listener->sockport, Proto => 'tcp',
) or die $!;
our $peer = $listener->accept or die $!;
setsockopt($socket, SOL_SOCKET, SO_SNDBUF, pack('i', 4096)) or die $!;
# Keep the owner alive until the foreign interpreter teardown.
our $output = XPerl::Task::Backend::Libuv::adopt_duplicate($socket);
my $write = XPerl::Task::Backend::Libuv::_next_id();
XPerl::Task::Backend::Libuv::_watch(XPerl::Task::Backend::Libuv::_next_id(), fileno($listener), 1);
XPerl::Task::Backend::Libuv::_guard(sub {
    XPerl::Task::Backend::Libuv::_submit($write, $output->{id}, 2, 'x' x (4 * 1024 * 1024), -1);
    XPerl::Task::Backend::Libuv::_pump(0);
});
my $stats = XPerl::Task::Backend::Libuv::_stats();
die 'expected a pending pipe read, TCP write and readiness watch'
    unless $stats->[1] == 2 && $stats->[6] == 1 && $stats->[7] == 1;
PERL
    system {$executable} $executable, "-I$core/lib", "-I$core/lib", $setup;
    is($?, 0, 'foreign teardown releases descriptors while the creator continues using its other loop');
    system {$executable} $executable, "-I$core/lib", "-I$core/lib", '--paused-owner-exit';
    is($?, 0, 'foreign teardown can remove a middle service while owner exit holds a cleanup reference');
}
done_testing();
