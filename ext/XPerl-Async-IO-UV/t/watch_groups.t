use strict;
use warnings;
use Config;
use Test::More;
use Errno qw(ENOMEM);
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use XPerl::Async::IO::UV ();

sub check_events {
    my $expected = shift;
    my $seen = join ' ', map { join '/', @$_[0,1,3] } @{XPerl::Async::IO::UV::_events()};
    die "Expected [$expected], got [$seen]" unless $seen eq $expected;
}

sub allocation_failure {
    socketpair(my $socket, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    XPerl::Async::IO::UV::_watch(41, fileno($socket), 2);
    XPerl::Async::IO::UV::_pump(0);
    check_events('41/0/ready');
    my $before = XPerl::Async::IO::UV::_stats();
    my $error;
    {
        local $ENV{XPERL_TEST_FAIL_WATCH_GROUP} = 1;
        eval { XPerl::Async::IO::UV::_watch(7, fileno($socket), 1) };
        $error = $@;
    }
    die 'Expected a group allocation exception' unless ref $error;
    my $cause = $error->contents->[0];
    die $error unless $cause->code eq 'ERROR_ASYNC_IO_SYSTEM_FAILURE'
        && $cause->operation eq 'libuv watch group allocation' && $cause->errno == ENOMEM;
    my $after = XPerl::Async::IO::UV::_stats();
    die 'Failed admission changed native ownership'
        unless join(',', @$before[6..9]) eq join(',', @$after[6..9]);
    check_events('41/0/ready');
    XPerl::Async::IO::UV::_watch(7, fileno($socket), 1);
    syswrite($peer, 'x') == 1 or die $!;
    XPerl::Async::IO::UV::_pump(0);
    check_events('7/0/ready 41/0/ready');
}

sub rearm_failure {
    socketpair(my $socket, my $peer, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    # The callback first records writability, then fails to rearm for
    # input. Only subscriptions still pending at that point get ENOMEM.
    my @masks = (0, 3, 1, 2, 3, 1);
    my @ids = (27, 19, 41, 7, 1, 4);
    XPerl::Async::IO::UV::_watch($ids[$_], fileno($socket), $masks[$_]) for 0..$#masks;
    {
        local $ENV{XPERL_TEST_FAIL_WATCH_REARM} = 1;
        XPerl::Async::IO::UV::_pump(0);
    }
    my $status = -ENOMEM;
    my $expected = join ' ', (map { "$_/$status/watch_error" } @ids[0,2,5]),
                              (map { "$_/0/ready" } @ids[1,3,4]);
    check_events($expected);
    XPerl::Async::IO::UV::_watch(99, fileno($socket), 2);
    check_events($expected);
    XPerl::Async::IO::UV::_pump(0);
    check_events("99/0/ready $expected");
}

if (@ARGV) {
    my ($mode) = @ARGV;
    require XPerl::Async::IO;
    alarm 15;
    if ($mode eq 'allocation') { allocation_failure() }
    elsif ($mode eq 'rearm') { rearm_failure() }
    else { die "Unknown readiness probe $mode" }
    XPerl::Async::IO::UV::_reset();
    exit 0;
}

plan skip_all => 'requires the native Linux backend' unless XPerl::Async::IO::UV::_available();
# The harness wraps allocation and libuv calls with the GNU linker.
plan skip_all => 'requires GNU linker symbol wrapping' if $^O eq 'MSWin32';
my $extension = File::Spec->rel2abs("$FindBin::Bin/..");
my $core = "$extension/../..";
my @vendor = glob "$extension/uv_src_*$Config{obj_ext}";
my $xs = "$extension/UV$Config{obj_ext}";
plan skip_all => 'requires native backend build objects' unless -f $xs && @vendor;
require ExtUtils::CBuilder;
my $builder = ExtUtils::CBuilder->new(quiet => 1);
plan skip_all => 'requires a C compiler' unless $builder->have_compiler;

my $directory = File::Spec->rel2abs(tempdir(DIR => '.', CLEANUP => 1));
my $library = "$directory/lib";
my $auto = "$library/auto/XPerl/Async/IO/UV";
make_path($auto, "$library/XPerl/Async/IO");
copy("$extension/lib/XPerl/Async/IO/UV.pm", "$library/XPerl/Async/IO/UV.pm") or die $!;
my $object = $builder->compile(
    source => "$FindBin::Bin/watch_groups.c", include_dirs => ["$extension/libuv/include"],
    object_file => "$directory/watch_groups$Config{obj_ext}",
);
$builder->link(
    objects => [$xs, $object, @vendor], module_name => 'XPerl::Async::IO::UV',
    lib_file => "$auto/UV.$Config{dlext}",
    extra_linker_flags => ['-Wl,-z,nodelete', '-Wl,--wrap=calloc', '-Wl,--wrap=uv_poll_start',
                           '-lpthread', '-ldl', '-lrt', '-lm'],
);
for my $case (
    [allocation => 'failed group allocation preserves ownership, old readiness and retry'],
    [rearm => 'callback rearm failure reaches only the remaining pending groups'],
) {
    my ($mode, $description) = @$case;
    system {$^X} $^X, "-I$library", "-I$core/lib", "$FindBin::Bin/watch_groups.t", $mode;
    is($?, 0, $description);
}
done_testing();
