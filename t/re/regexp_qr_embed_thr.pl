require './test.pl';

skip_all_without_config(useithreads);
skip_all_if_miniperl("no dynamic loading on miniperl, no threads");
require threads;

$::qr = 1;
$::qr_embed_thr = 1;

# A literal qr// in the worker could have been compiled in the
# parent. Interpolate the source to force compilation in the clone.
if (defined &re::_is_nurex) {
    my $want = !!re::_is_nurex(qr/x/);
    my $rx = threads->create(sub {
        my $source = shift;
        my $pattern = qr/$source/;
        die "wrong compiler in worker" if !!re::_is_nurex($pattern) != $want;
        return $pattern;
    }, 'a(?:b|c)')->join;
    die "wrong compiler after join" unless defined $rx && !!re::_is_nurex($rx) == $want;
}

require './re/regexp.pl';
