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

    # The text after the group joins the word that every arm ends with.
    q{x(?:a\dneedle|b\wneedle)z} => { anchored => 'needlez', offset => 3 },
    q{(?:a\dneedle|b\wneedle)longsuffix}
        => { anchored => 'needlelongsuffix', offset => 2 },

    # The group stays a loop, and the text of a repeated group is not
    # yet tied to the end anchor that follows it.
    q{^(a+)+$} => { floating => 'a' },
);

require "$dir/opt.pl";
