# Each .t file names its compiler. Start a fresh interpreter only when
# the harness selected the other one. Check the actual engine in the
# child before loading the driver, including when run outside the harness.
sub select_compiler {
    my ($want) = @_;
    if (!defined &re::_is_nurex) {
        return unless $want;
        print "1..0 # SKIP requires -DPERL_NUREX\n";
        exit;
    }
    return if !!re::_is_nurex(qr/x/) == $want;
    if ($want && !defined &DynaLoader::boot_DynaLoader) {
        print "1..0 # SKIP miniperl always uses the core engine\n";
        exit;
    }
    die "could not select regex compiler $want\n"
        if !!$ENV{PERL_NUREX} == $want;
    local $ENV{PERL_NUREX} = $want;
    my $lib = -d 't' ? 'lib' : '../lib';
    exec $^X, "-I$lib", $0, @ARGV or die "exec $^X: $!";
}

1;
