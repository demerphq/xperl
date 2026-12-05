use v5.40;
use Test::More;
use Config;
use XPerl::Async::IO::UV;
use XPerl::Task;
use POSIX ();
use FindBin;
use File::Spec;
no warnings qw(experimental::builtin redefine);
plan skip_all => 'requires the native backend' unless XPerl::Async::IO::UV::_available();

sub record ($handle) {
    my @stat = stat($handle);
    return {handle => $handle, fd => fileno($handle), device => $stat[0], inode => $stat[1]};
}

sub compare ($record, $expected, $cache, $description) {
    my $native = \&XPerl::Async::IO::UV::_handle_valid;
    for my $mode (qw(native perl)) {
        local *XPerl::Async::IO::UV::_handle_valid = $mode eq 'native' ? $native : sub { undef };
        my @before = stat(__FILE__);
        my $result = XPerl::Task::_io_valid($record);
        my @after = stat(_);
        is(!!$result, !!$expected, "$description ($mode)");
        is_deeply(\@after, $cache // \@before, "$description preserves stat cache ($mode)");
    }
}

{
    pipe(my $reader, my $writer) or die $!;
    my $record = record($reader);
    my @identity = stat($reader);
    my $fast = XPerl::Async::IO::UV::_handle_valid($record);
    SKIP: {
        skip 'native identities require Perl comparison', 1
            if $Config{st_dev_size} > $Config{uvsize} || $Config{st_ino_size} > $Config{uvsize}
                || ($ENV{PERL_SIGNALS} // '') eq 'unsafe'
                || grep { $_ ne 'unix' && $_ ne 'perlio' } PerlIO::get_layers($reader)
                || join(' ', @Config{qw(ccflags cppflags optimize)}) =~ /NO_PERL_PRESERVE_IVUV/;
        ok(defined($fast) && $fast, 'plain pipe takes the native validation path');
    }
    compare($record, 1, \@identity, 'valid pipe');
    my $io = *{$reader}{IO};
    compare({%$record, handle => $io}, 1, \@identity, 'direct IO reference');
    compare({%$record, fd => $record->{fd} + 1}, 0, undef, 'descriptor mismatch');
    compare({%$record, inode => $record->{inode} + 1}, 0, \@identity, 'identity mismatch');
    compare({%$record, inode => 0}, !$record->{inode}, \@identity, 'zero identity value');
    my $string = {%$record, inode => sprintf('%s', $record->{inode})};
    ok(!defined XPerl::Async::IO::UV::_handle_valid($string), 'string identity uses Perl comparison');
    compare($string, 1, \@identity, 'string identity');
    close $reader or die $!;
    compare($record, 0, undef, 'closed handle');
    local *EmptyValidationHandle;
    compare({%$record, handle => \*EmptyValidationHandle}, 0, undef, 'unopened glob');
}

{
    pipe(my $reader, my $writer) or die $!;
    my $record = record($reader);
    local *main::_;
    my $underscore = \*main::_;
    open $underscore, '<&', $reader or die $!;
    $record->{handle} = $underscore;
    $record->{fd} = fileno($underscore);
    ok(!defined XPerl::Async::IO::UV::_handle_valid($record), 'the underscore glob uses cached stat semantics');
    compare($record, 0, undef, 'underscore glob');
}

SKIP: {
    # Windows stat reports no device or inode number for a pipe, so a
    # replacement at the same descriptor has the same saved identity.
    skip('Windows pipes have no stat identity', 4) if $^O eq 'MSWin32';
    pipe(my $reader, my $writer) or die $!;
    my $record = record($reader);
    pipe(my $replacement, my $peer) or die $!;
    my @identity = stat($replacement);
    POSIX::dup2(fileno($replacement), fileno($reader)) >= 0 or die $!;
    compare($record, 0, \@identity, 'replacement at the same descriptor');
}

{
    package MagicDescriptor;
    our $calls = 0;
    sub TIESCALAR { bless {value => $_[1]}, $_[0] }
    sub FETCH { ++$calls; $_[0]{value} }
}
{
    pipe(my $reader, my $writer) or die $!;
    my $record = record($reader);
    my @identity = stat($reader);
    tie $record->{fd}, 'MagicDescriptor', $record->{fd};
    ok(!defined XPerl::Async::IO::UV::_handle_valid($record), 'magical identity declines native validation');
    is($MagicDescriptor::calls, 0, 'declining does not fetch the magical identity');
    compare($record, 1, \@identity, 'magical descriptor');
}

SKIP: {
    skip 'PerlIO::via is unavailable', 7 unless eval { require PerlIO::via; 1 };
    {
        package PerlIO::via::ValidationCounter;
        our $calls = 0;
        sub PUSHED { bless {}, shift }
        sub FILENO { ++$calls; fileno($_[-1]) }
    }
    pipe(my $reader, my $writer) or die $!;
    my $record = record($reader);
    my @identity = stat($reader);
    binmode($reader, ':via(ValidationCounter):perlio') or die $!;
    $PerlIO::via::ValidationCounter::calls = 0;
    ok(!defined XPerl::Async::IO::UV::_handle_valid($record), 'a lower callback layer declines native validation');
    is($PerlIO::via::ValidationCounter::calls, 0, 'declining does not enter the layer');
    compare($record, 1, \@identity, 'callback layer');
    is($PerlIO::via::ValidationCounter::calls, 4, 'fallback preserves both fileno calls per validation');
}

{
    package TiedValidationHandle;
    our $calls = 0;
    sub TIEHANDLE { bless {fd => $_[1]}, $_[0] }
    sub FILENO { ++$calls; $_[0]{fd} }
}
{
    pipe(my $reader, my $writer) or die $!;
    my $record = record($reader);
    my @identity = stat($reader);
    tie *$reader, 'TiedValidationHandle', $record->{fd};
    ok(!defined XPerl::Async::IO::UV::_handle_valid($record), 'tied handle uses Perl validation');
    is($TiedValidationHandle::calls, 0, 'declining does not enter the tied handle');
    compare($record, 1, \@identity, 'tied handle');
    is($TiedValidationHandle::calls, 2, 'fallback preserves tied FILENO calls');
    untie *$reader;
}

{
    package OverloadedValidationHandle;
    our $calls = 0;
    use overload '*{}' => sub { ++$calls; $_[0]{handle} }, fallback => 1;
}
{
    pipe(my $reader, my $writer) or die $!;
    my $record = record($reader);
    my @identity = stat($reader);
    $record->{handle} = bless {handle => $reader}, 'OverloadedValidationHandle';
    ok(!defined XPerl::Async::IO::UV::_handle_valid($record), 'overloaded handle uses Perl validation');
    is($OverloadedValidationHandle::calls, 0, 'declining does not invoke overload');
    compare($record, 0, [], 'overloaded glob dereference follows Perl stat behavior');
}

{
    pipe(my $reader, my $writer) or die $!;
    my $record = record($reader);
    POSIX::close(fileno($reader)) == 0 or die $!;
    compare($record, 0, [], 'failed fstat');
    close $reader;
}

SKIP: {
    skip 'unsafe-signal subprocess probe requires an untainted invocation', 2 if ${^TAINT};
    local $ENV{PERL_SIGNALS} = 'unsafe';
    my $lib = File::Spec->rel2abs("$FindBin::Bin/../../../lib");
    my $code = q{
        use XPerl::Async::IO::UV;
        pipe(my $reader, my $writer) or die $!;
        my @stat = stat($reader);
        my $record = {handle => $reader, fd => fileno($reader), device => $stat[0], inode => $stat[1]};
        print defined(XPerl::Async::IO::UV::_handle_valid($record)) ? 'wrong' : 'fallback';
    };
    open my $child, '-|', $^X, "-I$lib", '-e', $code or die $!;
    my $output = do { local $/; <$child> };
    close $child;
    is($?, 0, 'unsafe-signal helper check exits normally');
    is($output, 'fallback', 'unsafe signals retain Perl validation');
}

done_testing();
