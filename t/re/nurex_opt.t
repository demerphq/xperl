#!./perl

my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(1);

# The joined fold gives a tighter lower bound. The two nullable
# prefixes also allow more precise initial character tests.
our %opt_expected = (
    q{(?iu)(?1)((?:s)s)} => { minlen => 2 },
    q{(?:(?:(?:|x)|(?:|y))|(?:(?:|z)|w))q} => { stclass => 'ANYOF[qw-z]' },
    q{\A(?=a*)[0-9]a} => { stclass => 'POSIXA[\d]' },
);

require "$dir/opt.pl";
