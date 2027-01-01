#!./perl

my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(1);

# The joined fold gives a tighter lower bound. The two nullable
# prefixes also allow more precise initial character tests.
our %opt_expected = (
    q{(?=abc)} => { stclass => 'ANYOF[a]' },
    q{(?:(?:(?:a|b)|(?:c|d))|(?:(?:e|f)|(?:g|h)))z}
        => { stclass => q{ANYOFR[a-h]} },
    q{(?iu)(?1)((?:s)s)} => { minlen => 2 },

    # An attempt with less text can still report the name.
    q{aa(*MARK:cut)bc} => { minlen => 2 },

    q{(?:(?:(?:|x)|(?:|y))|(?:(?:|z)|w))q} => { stclass => 'ANYOF[qw-z]' },
    q{\A(?=a*)[0-9]a} => { stclass => 'POSIXA[\d]' },

    # A start that neither arm can open never reaches the verb.
    q{(?:ab(*COMMIT))?xyz}     => { stclass => 'ANYOF[ax]' },
    q{(?:ab(*COMMIT)){0,2}xyz} => { stclass => 'ANYOF[ax]' },

    # The text after the group joins the word that every arm ends with.
    q{x(?:a\dneedle|b\wneedle)z} => { anchored => 'needlez', offset => 3 },
    q{(?:a\dneedle|b\wneedle)longsuffix}
        => { anchored => 'needlelongsuffix', offset => 2 },

    # Text shared by every arm at the same distance from the start.
    q{acde|bcde}         => { todo => 0 },
    q{acdef|bcdeg}       => { todo => 0 },
    q{.?(?:acde|bcde)}   => { todo => 0 },
    q{.?(?:acdef|bcdeg)} => { todo => 0 },

    # Every arm repeats "b", so the group extends the text on each side.
    q{a(b|bb)c}    => { todo => 0 },
    q{a(b|bb){2}c} => { todo => 0 },
);

require "$dir/opt.pl";
