# Probe for the exception proposal review: section 8.1, a class shape in
# dispatch against the compatibility value of a thrown object.
# Run from the probe build:  ./perl -Ilib THIS_FILE
use v5.36;
use xperl;

class My::Error { field $code :param :reader; }

for my $src (
    q{on (My::Error { code => 404 }) { $out = 'matched' }},
    q{on (My::Error { '$code' => 404 }) { $out = 'matched' }},
) {
    my $r = eval qq{
        my \$out = 'no match';
        try { die My::Error->new(code => 404) }
        catch (\$e) { dispatch (\$e) { $src } }
        \$out;
    };
    say "$src => ", defined $r ? $r : "error: $@" =~ s/\n.*//sr;
}
