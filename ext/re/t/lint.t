#!./perl

# How "use re 'lint'" is turned on and off, and what it has to do with
# "use re 'strict'".

BEGIN {
    require Config;
    if (($Config::Config{'extensions'} !~ /\bre\b/) ){
        print "1..0 # Skip -- Perl configured without re module\n";
        exit 0;
    }
}

use strict;

use Test::More;
BEGIN { require_ok( 're' ); }

# Compile a pattern after some code.  Returns what "use re 'strict'" makes of
# it: "none" if that is off, "strict" if it is on.  '[\y]' is an error under
# it, and ']' gives a warning in the category 'regexp'.
sub level {
    my ($code) = @_;

    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };

    my $error = eval "no warnings 'experimental::re_strict'; $code; qr/[\\y]/; 1"
                ? "" : $@;
    my $fatal = $error =~ /^Unrecognized escape \\y in character class in regex/;
    is($error, "", "$code: no other error") if ! $fatal;

    @warnings = ();
    eval "no warnings 'experimental::re_strict'; $code; qr/]/; 1" or die $@;
    my $warned = grep /^Unescaped literal ']' in regex/, @warnings;
    is(scalar @warnings, $warned, "$code: no other warnings");
    is($warned, $fatal ? 1 : 0, "$code: the warnings go with the errors");

    return $fatal ? "strict" : "none";
}

for ([ "no warnings"                                      => "none"   ],
     [ "use re 'strict'"                                  => "strict" ],
     [ "use re 'lint'"                                    => "strict" ],
     [ "use re 'lint'; no re 'lint'"                      => "none"   ],
     [ "use re 'lint'; no re 'strict'"                    => "none"   ],
     [ "use re 'lint'; no re"                             => "none"   ],
     [ "use re 'lint'; use re 'lint'; no re 'lint'"       => "none"   ],
     [ "use re 'strict'; use re 'lint'; no re 'lint'"     => "strict" ],
     [ "use re 'lint'; use re 'strict'; no re 'lint'"     => "strict" ],
     [ "use re 'strict', 'lint'; no re 'lint'"            => "strict" ],
     [ "use re 'lint', 'strict'; no re 'lint'"            => "strict" ],
     [ "use re 'strict'; no re 'lint'"                    => "strict" ],
     [ "use re 'strict'; use re 'lint'; no re 'strict'"   => "none"   ],
     [ "no re 'lint'"                                     => "none"   ],
     [ "{ use re 'lint' }"                                => "none"   ],
     [ "use re 'lint'; { no re 'lint' }"                  => "strict" ],
     [ "use re 'lint'; { use re 'strict'; no re 'lint' }" => "strict" ],
     [ "use re 'lint', '/x'; no re '/x'"                  => "strict" ],
     [ "use re 'lint', '/x'; no re 'lint'"                => "none"   ])
{
    my ($code, $want) = @$_;
    is(level($code), $want, "$code is $want");
}

{
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };

    ok(eval "use warnings; use re 'lint'; 1", "use re 'lint' compiles");
    is("@warnings", "", "... and is not experimental");

    @warnings = ();
    eval "use warnings 'regexp'; use re 'lint'; no re 'lint'; qr/a{3,1}/";
    like("@warnings", qr/^Quantifier \{n,m\} with n > m can't match/,
         "no re 'lint' leaves warnings on that were on before");

    @warnings = ();
    eval "no warnings; use re 'lint'; no re 'lint'; qr/a{3,1}/";
    is("@warnings", "", "... and turns off those that it turned on");
}

{
    # The level is not a part of what a pattern looks like
    my $plain = eval q{qr/ab/i};
    my $lint  = eval q{use re 'lint'; qr/ab/i};
    is("$lint", "$plain", "use re 'lint' does not show in a qr//");
    is(join("|", re::regexp_pattern($lint)), join("|", re::regexp_pattern($plain)),
       "... nor in what regexp_pattern() returns");

    ok(eval { "xab]" =~ /x$lint]/ }, "an object from lint is not checked elsewhere");

    my $loose = eval q{no warnings; qr/[\y]/};
    for my $level ('strict', 'lint') {
        my $on = "no warnings 'experimental::re_strict'; use re '$level'";
        ok(eval qq{$on; "y" =~ \$loose}, "$level: an object is used as it is");
        ok(! eval qq{$on; "xy" =~ /x\$loose/; 1},
           "... and checked as a part of another pattern");
        like($@, qr/^Unrecognized escape \\y in character class in regex/,
             "... with the usual message");
    }
}

done_testing();
