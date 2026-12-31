#!./perl
#
# This is a home for regular expression tests that don't fit into
# the format supported by re/regexp.t.  If you want to add a test
# that does fit that format, add it to re/re_tests, not here.

use strict;
use warnings;
use Config;
use 5.010;


sub run_tests;

$| = 1;


BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
	require './charset_tools.pl';
}

our @global;


run_tests() unless caller;

# test that runtime code without 'use re eval' is trapped

sub norun {
    like($@,
         qr{\AEval-group not allowed at runtime by default \(see perlre\) in regex m/},
         @_);
}

# Run a program that is known to crash in a separate perl. It passes when
# the program is not killed by a signal and reports no failed assertion
# or panic. Ordinary compile or runtime errors are allowed, since these
# tests only record that the program must not crash.
#
# When the shell that runperl uses does not exec the child, a signal shows
# as an exit status of 128 plus the signal number. A die can also exit
# above 128, since it exits with $! when that is set. The END block put
# in front of each program turns any perl-level exit above 128 into 255.
# A program killed by a signal never runs END, so an exit status from 129
# to 192 can then only be a signal reported by the shell.
#
# On Windows a crash is only an exit status and cannot be told apart from
# an ordinary error, so these tests could pass there by accident. Skip them.

sub runs_without_crash {
    my ($prog, $name) = @_;
    local $::Level = $::Level + 1;

    SKIP: {
        skip "a crash cannot be detected reliably on Windows", 1
            if $^O eq 'MSWin32';

        my $out = fresh_perl("END { \$? = 255 if \$? > 128 }\n$prog", {});
        my $status = $?;
        my $signal = $status & 127;
        my $exit = $status >> 8;
        my $crashed = $signal || ($exit > 128 && $exit <= 192);

        ok(!$crashed && $out !~ /Assertion .* failed|\bpanic:/, $name)
            or diag("status $status: $out");
    }
}

#
# Tests start here.
#
sub run_tests {
    {
        my $message =  "Call code from qr //";
        local $_ = 'var="foo"';
        $a = qr/(?{++$b})/;
        $b = 7;
        ok(/$a$a/ && $b eq '9', $message);

        my $c="$a";
        ok(/$a$a/ && $b eq '11', $message);

        undef $@;
        eval {/$c/};
	norun("$message norun 1");


        {
	    eval {/$a$c$a/};
	    norun("$message norun 2");
	    use re "eval";
	    /$a$c$a/;
	    is($b, '14', $message);
	}

        our $lex_a = 43;
        our $lex_b = 17;
        our $lex_c = 27;
        my $lex_res = ($lex_b =~ qr/$lex_b(?{ $lex_c = $lex_a++ })/);

        is($lex_res, 1, $message);
        is($lex_a, 44, $message);
        is($lex_c, 43, $message);

        undef $@;
        my $d = '(?{1})';
        my $match = eval { /$a$c$a$d/ };
        ok($@ && $@ =~ /Eval-group not allowed/ && !$match, $message);
        is($b, '14', $message);

        $lex_a = 2;
        $lex_a = 43;
        $lex_b = 17;
        $lex_c = 27;
        $lex_res = ($lex_b =~ qr/17(?{ $lex_c = $lex_a++ })/);

        is($lex_res, 1, $message);
        is($lex_a, 44, $message);
        is($lex_c, 43, $message);

    }

    {
        our $a = bless qr /foo/ => 'Foo';
        ok 'goodfood' =~ $a,     "Reblessed qr // matches";
        is($a, '(?^:foo)', "Reblessed qr // stringifies");
        my $x = "\x{3fe}";
        my $z = my $y = byte_utf8a_to_utf8n("\317\276");  # Byte representation
                                                          # of $x
        $a = qr /$x/;
        ok $x =~ $a, "UTF-8 interpolation in qr //";
        ok "a$a" =~ $x, "Stringified qr // preserves UTF-8";
        ok "a$x" =~ /^a$a\z/, "Interpolated qr // preserves UTF-8";
        ok "a$x" =~ /^a(??{$a})\z/,
                        "Postponed interpolation of qr // preserves UTF-8";


        is(length qr /##/x, 9, "## in qr // doesn't corrupt memory; Bug 17776");

        {
            ok "$x$x" =~ /^$x(??{$x})\z/,
               "Postponed UTF-8 string in UTF-8 re matches UTF-8";
            ok "$y$x" =~ /^$y(??{$x})\z/,
               "Postponed UTF-8 string in non-UTF-8 re matches UTF-8";
            ok "$y$x" !~ /^$y(??{$y})\z/,
               "Postponed non-UTF-8 string in non-UTF-8 re doesn't match UTF-8";
            ok "$x$x" !~ /^$x(??{$y})\z/,
               "Postponed non-UTF-8 string in UTF-8 re doesn't match UTF-8";
            ok "$y$y" =~ /^$y(??{$y})\z/,
               "Postponed non-UTF-8 string in non-UTF-8 re matches non-UTF8";
            ok "$x$y" =~ /^$x(??{$y})\z/,
               "Postponed non-UTF-8 string in UTF-8 re matches non-UTF8";

            $y = $z;  # Reset $y after upgrade.
            ok "$x$y" !~ /^$x(??{$x})\z/,
               "Postponed UTF-8 string in UTF-8 re doesn't match non-UTF-8";
            ok "$y$y" !~ /^$y(??{$x})\z/,
               "Postponed UTF-8 string in non-UTF-8 re doesn't match non-UTF-8";
        }
    }
    {
        our $this_counter;
        ok( "ABDE" =~ /(A(A|B(*ACCEPT)|C)+D)(E)(?{ $this_counter++ })/,
            "ACCEPT/CURLYX/EVAL - pattern should match");
        is( "$1-$2", "AB-B",
            "Make sure that ACCEPT works in CURLYX by using EVAL");
    }
    {
        ok( "AB"=~/(A)(?(*{ 1 })B|C)/, "(?(*{ ... })yes|no) works as expected");
        ok( "AC"=~/(A)(?(*{ 0 })B|C)/, "(?(*{ ... })yes|no) works as expected");
    }

    {
        # Test if $^N and $+ work in (*{ }) (optimistic eval)
        our @ctl_n = ();
        our @plus = ();
        my $nested_tags = qr{
          (?<nested_tags>
            <
                ((\w)+)
                (*{
                       push @ctl_n, (defined $^N ? $^N : "undef");
                       push @plus, (defined $+ ? $+ : "undef");
                })
            >
            (?&nested_tags)*
            </\s* \w+ \s*>
          )
        }x;

        # note the results of this may change from perl to perl as different optimisations
        # are added or enabled. It is testing that things *work*, not that they produce
        # a specific output. The whole idea of optimistic eval is to have an eval that
        # does not disable optimizations in the way a normal eval does.
        my $c = 0;
        for my $test (
            # Test structure:
            #  [ Expected result, Regex, Expected value(s) of $^N, Expected value(s) of $+, "note" ]
            [ 1, qr#^$nested_tags$#, "bla blubb <bla><blubb></blubb></bla>", "a b a" ],
            [ 1, qr#^($nested_tags)$#, "bla blubb <bla><blubb></blubb></bla>", "a b a" ],
            [ 1, qr#^(|)$nested_tags$#, "bla blubb <bla><blubb></blubb></bla>", "a b a" ],
            [ 1, qr#^(?:|)$nested_tags$#, "bla blubb <bla><blubb></blubb></bla>", "a b a" ],
            [ 1, qr#^<(bl|bla)>$nested_tags<(/\1)>$#, "blubb /bla", "b /bla" ],
        ) { #"#silence vim highlighting
            $c++;
            @ctl_n = ();
            @plus = ();
            my $match = (("<bla><blubb></blubb></bla>" =~ $test->[1]) ? 1 : 0);
            push @ctl_n, (defined $^N ? $^N : "undef");
            push @plus, (defined $+ ? $+ : "undef");
            ok($test->[0] == $match, "(*{ ... }) match $c");
            if ($test->[0] != $match) {
              # unset @ctl_n and @plus
              @ctl_n = @plus = ();
            }
            my $note = $test->[4] ? " - $test->[4]" : "";
            is("@ctl_n", $test->[2], "(*{ ... }) ctl_n $c$note");
            is("@plus", $test->[3], "(*{ ... }) plus $c$note");
        }
    }

    {
        # Test if $^N and $+ work in (?{})
        our @ctl_n = ();
        our @plus = ();
        our $nested_tags;
        $nested_tags = qr{
            <
               ((\w)+)
               (?{
                       push @ctl_n, (defined $^N ? $^N : "undef");
                       push @plus, (defined $+ ? $+ : "undef");
               })
            >
            (??{$nested_tags})*
            </\s* \w+ \s*>
        }x;


        my $c = 0;
        for my $test (
            # Test structure:
            #  [ Expected result, Regex, Expected value(s) of $^N, Expected value(s) of $+ ]
            [ 1, qr#^$nested_tags$#, "bla blubb bla", "a b a" ],
            [ 1, qr#^($nested_tags)$#, "bla blubb <bla><blubb></blubb></bla>", "a b a" ],
            [ 1, qr#^(|)$nested_tags$#, "bla blubb bla", "a b a" ],
            [ 1, qr#^(?:|)$nested_tags$#, "bla blubb bla", "a b a" ],
            [ 1, qr#^<(bl|bla)>$nested_tags<(/\1)>$#, "blubb /bla", "b /bla" ],
            [ 1, qr#(??{"(|)"})$nested_tags$#, "bla blubb bla", "a b a" ],
            [ 1, qr#^(??{"(bla|)"})$nested_tags$#, "bla blubb bla", "a b a" ],
            [ 1, qr#^(??{"(|)"})(??{$nested_tags})$#, "bla blubb undef", "a b undef" ],
            [ 1, qr#^(??{"(?:|)"})$nested_tags$#, "bla blubb bla", "a b a" ],
            [ 1, qr#^((??{"(?:bla|)"}))((??{$nested_tags}))$#, "bla blubb <bla><blubb></blubb></bla>", "a b <bla><blubb></blubb></bla>" ],
            [ 1, qr#^((??{"(?!)?"}))((??{$nested_tags}))$#, "bla blubb <bla><blubb></blubb></bla>", "a b <bla><blubb></blubb></bla>" ],
            [ 1, qr#^((??{"(?:|<(/?bla)>)"}))((??{$nested_tags}))\1$#, "bla blubb <bla><blubb></blubb></bla>", "a b <bla><blubb></blubb></bla>" ],
            [ 0, qr#^((??{"(?!)"}))?((??{$nested_tags}))(?!)$#, # changed in perl 5.37.7
                 "bla blubb blub blu bl b bl b <bla><blubb></blubb></bla>",
                 "a b b u l b l b <bla><blubb></blubb></bla>" ],

        ) { #"#silence vim highlighting
            $c++;
            @ctl_n = ();
            @plus = ();
            my $match = (("<bla><blubb></blubb></bla>" =~ $test->[1]) ? 1 : 0);
            push @ctl_n, (defined $^N ? $^N : "undef");
            push @plus, (defined $+ ? $+ : "undef");
            ok($test->[0] == $match, "match $c");
            if ($test->[0] != $match) {
              # unset @ctl_n and @plus
              @ctl_n = @plus = ();
            }
            is("@ctl_n", $test->[2], "ctl_n $c");
            is("@plus", $test->[3], "plus $c");
        }
    }

    {
        our $f;
        local $f;
        $f = sub {
            defined $_[0] ? $_[0] : "undef";
        };

        like("123", qr/^(\d)(((??{1 + $^N})))+$/, 'Bug 56194');

        our @ctl_n;
        our @plus;

        my $re  = qr#(1)((??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1}))*(?{$^N})#;
        my $re2 = qr#(1)((??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1}))*(?{$^N})(|a(b)c|def)(??{"$^R"})#;
        my $re3 = qr#(1)((??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1})){2}(?{$^N})(|a(b)c|def)(??{"$^R"})#;
        our $re5;
        local $re5 = qr#(1)((??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1})){2}(?{$^N})#;
        my $re6 = qr#(??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1})#;
        my $re7 = qr#(??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1})#;
        my $re8 = qr/(\d+)/;
        my $c = 0;
        for my $test (
             # Test structure:
             #  [
             #    String to match
             #    Regex too match
             #    Expected values of $^N
             #    Expected values of $+
             #    Expected values of $1, $2, $3, $4 and $5
             #  ]
             [
                  "1233",
                  qr#^(1)((??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1}))+(??{$^N})$#,
                  "1 2 3 3",
                  "1 2 3 3",
                  "\$1 = 1, \$2 = 3, \$3 = undef, \$4 = undef, \$5 = undef",
             ],
             [
                  "1233",
                  qr#^(1)((??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1}))+(abc|def|)?(??{$+})$#,
                  "1 2 3 3",
                  "1 2 3 3",
                  "\$1 = 1, \$2 = 3, \$3 = undef, \$4 = undef, \$5 = undef",
             ],
             [
                  "1233",
                  qr#^(1)((??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1}))+(|abc|def)?(??{$+})$#,
                  "1 2 3 3",
                  "1 2 3 3",
                  "\$1 = 1, \$2 = 3, \$3 = undef, \$4 = undef, \$5 = undef",
             ],
             [
                  "1233",
                  qr#^(1)((??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1}))+(abc|def|)?(??{$^N})$#,
                  "1 2 3 3",
                  "1 2 3 3",
                  "\$1 = 1, \$2 = 3, \$3 = undef, \$4 = undef, \$5 = undef",
             ],
             [
                  "1233",
                  qr#^(1)((??{ push @ctl_n, $f->($^N); push @plus, $f->($+); $^N + 1}))+(|abc|def)?(??{$^N})$#,
                  "1 2 3 3",
                  "1 2 3 3",
                  "\$1 = 1, \$2 = 3, \$3 = undef, \$4 = undef, \$5 = undef",
              ],
              [
                  "123abc3",
                   qr#^($re)(|a(b)c|def)(??{$^R})$#,
                   "1 2 3 abc",
                   "1 2 3 b",
                   "\$1 = 123, \$2 = 1, \$3 = 3, \$4 = abc, \$5 = b",
              ],
              [
                  "123abc3",
                   qr#^($re2)$#,
                   "1 2 3 123abc3",
                   "1 2 3 b",
                   "\$1 = 123abc3, \$2 = 1, \$3 = 3, \$4 = abc, \$5 = b",
              ],
              [
                  "123abc3",
                   qr#^($re3)$#,
                   "1 2 123abc3",
                   "1 2 b",
                   "\$1 = 123abc3, \$2 = 1, \$3 = 3, \$4 = abc, \$5 = b",
              ],
              [
                  "123abc3",
                   qr#^(??{$re5})(|abc|def)(??{"$^R"})$#,
                   "1 2 abc",
                   "1 2 abc",
                   "\$1 = abc, \$2 = undef, \$3 = undef, \$4 = undef, \$5 = undef",
              ],
              [
                  "123abc3",
                   qr#^(??{$re5})(|a(b)c|def)(??{"$^R"})$#,
                   "1 2 abc",
                   "1 2 b",
                   "\$1 = abc, \$2 = b, \$3 = undef, \$4 = undef, \$5 = undef",
              ],
              [
                  "1234",
                   qr#^((\d+)((??{push @ctl_n, $f->($^N); push @plus, $f->($+);$^N + 1}))((??{push @ctl_n, $f->($^N); push @plus, $f->($+);$^N + 1}))((??{push @ctl_n, $f->($^N); push @plus, $f->($+);$^N + 1})))$#,
                   "1234 123 12 1 2 3 1234",
                   "1234 123 12 1 2 3 4",
                   "\$1 = 1234, \$2 = 1, \$3 = 2, \$4 = 3, \$5 = 4",
              ],
              [
                   "1234556",
                   qr#^(\d+)($re6)($re6)($re6)$re6(($re6)$re6)$#,
                   "1234556 123455 12345 1234 123 12 1 2 3 4 4 5 56",
                   "1234556 123455 12345 1234 123 12 1 2 3 4 4 5 5",
                   "\$1 = 1, \$2 = 2, \$3 = 3, \$4 = 4, \$5 = 56",
              ],
              [
                  "12345562",
                   qr#^((??{$re8}))($re7)($re7)($re7)$re7($re7)($re7(\2))$#,
                   "12345562 1234556 123455 12345 1234 123 12 1 2 3 4 4 5 62",
                   "12345562 1234556 123455 12345 1234 123 12 1 2 3 4 4 5 2",
                   "\$1 = 1, \$2 = 2, \$3 = 3, \$4 = 4, \$5 = 5",
              ],
        ) {
            $c++;
            @ctl_n = ();
            @plus = ();
            undef $^R;
            my $match = $test->[0] =~ $test->[1];
            my $str = join(", ", '$1 = '.$f->($1), '$2 = '.$f->($2), '$3 = '.$f->($3), '$4 = '.$f->($4),'$5 = '.$f->($5));
            push @ctl_n, $f->($^N);
            push @plus, $f->($+);
            ok($match, "match $c; Bug 56194");
            if (not $match) {
                # unset $str, @ctl_n and @plus
                $str = "";
                @ctl_n = @plus = ();
            }
            is("@ctl_n", $test->[2], "ctl_n $c; Bug 56194");
            is("@plus", $test->[3], "plus $c; Bug 56194");
            is($str, $test->[4], "str $c; Bug 56194");
        }

        {
            @ctl_n = ();
            @plus = ();

            our $re4;
            local $re4 = qr#(1)((??{push @ctl_n, $f->($^N); push @plus, $f->($+);$^N + 1})){2}(?{$^N})(|abc|def)(??{"$^R"})#;
            undef $^R;
            my $match = "123abc3" =~ m/^(??{$re4})$/;
            my $str = join(", ", '$1 = '.$f->($1), '$2 = '.$f->($2), '$3 = '.$f->($3), '$4 = '.$f->($4),'$5 = '.$f->($5),'$^R = '.$f->($^R));
            push @ctl_n, $f->($^N);
            push @plus, $f->($+);
            ok($match, 'Bug 56194');
            if (not $match) {
                # unset $str
                @ctl_n = ();
                @plus = ();
                $str = "";
            }
            is("@ctl_n", "1 2 undef", 'Bug 56194');
            is("@plus", "1 2 undef", 'Bug 56194');
            is($str,
               "\$1 = undef, \$2 = undef, \$3 = undef, \$4 = undef, \$5 = undef, \$^R = 3",
               'Bug 56194 ($^R tweaked by 121070)');
       }
       {
            undef $^R;
            "abcd"=~/(?<Char>.)(?&Char)(?{ 42 })/;
            is("$^R", 42, 'Bug 121070 - use of (?&Char) should not clobber $^R');
            "abcd"=~/(?<Char>.)(?&Char)(?{ 42 })(?{ 43 })/;
            is("$^R", 43, 'related to 121070 - use of (?&Char) should not clobber $^R');
       }
    }

    {
	# re evals within \U, \Q etc shouldn't be seen by the lexer
	local our $a  = "i";
	local our $B  = "J";
	ok('(?{1})' =~ /^\Q(?{1})\E$/,   '\Q(?{1})\E');
	ok('(?{1})' =~ /^\Q(?{\E1\}\)$/, '\Q(?{\E1\}\)');
	eval {/^\U(??{"$a\Ea"})$/ }; norun('^\U(??{"$a\Ea"})$ norun');
	eval {/^\L(??{"$B\Ea"})$/ }; norun('^\L(??{"$B\Ea"})$ norun');
	use re 'eval';
	ok('Ia' =~ /^\U(??{"$a\Ea"})$/,  '^\U(??{"$a\Ea"})$');
	ok('ja' =~ /^\L(??{"$B\Ea"})$/,  '^\L(??{"$B\Ea"})$');
    }

    {
	# Comprehensive (hopefully) tests of closure behaviour:
	# i.e. when do (?{}) blocks get (re)compiled, and what instances
	# of lexical vars do they close over?

	# if the pattern string gets utf8 upgraded while concatenating,
	# make sure a literal code block is still detected (by still
	# compiling in the absence of use re 'eval')

	{
	    my $s1 = "\x{80}";
	    my $s2 = "\x{100}";
	    ok("\x{80}\x{100}" =~ /^$s1(?{1})$s2$/, "utf8 upgrade");
	}

	my ($cr1, $cr2, $cr3, $cr4);

	for my $x (qw(a b c)) {
	    my $bc = ($x ne 'a');
	    my $c80 = chr(0x80);

	    # the most basic: literal code should be in same scope
	    # as the parent

	    ok("A$x"       =~ /^A(??{$x})$/,       "[$x] literal code");
	    ok("\x{100}$x" =~ /^\x{100}(??{$x})$/, "[$x] literal code UTF8");

	    # the "don't recompile if pattern unchanged" mechanism
	    # shouldn't apply to code blocks - recompile every time
	    # to pick up new instances of variables

	    my $code1  = 'B(??{$x})';
	    my $code1u = $c80 . "\x{100}" . '(??{$x})';

	    eval {/^A$code1$/};
	    norun("[$x] unvarying runtime code AA norun");
	    eval {/^A$code1u$/};
	    norun("[$x] unvarying runtime code AU norun");
	    eval {/^$c80\x{100}$code1$/};
	    norun("[$x] unvarying runtime code UA norun");
	    eval {/^$c80\x{101}$code1u$/};
	    norun("[$x] unvarying runtime code UU norun");

	    {
		use re 'eval';
		ok("AB$x" =~ /^A$code1$/, "[$x] unvarying runtime code AA");
		ok("A$c80\x{100}$x" =~ /^A$code1u$/,
					    "[$x] unvarying runtime code AU");
		ok("$c80\x{100}B$x" =~ /^$c80\x{100}$code1$/,
					    "[$x] unvarying runtime code UA");
		ok("$c80\x{101}$c80\x{100}$x" =~ /^$c80\x{101}$code1u$/,
					    "[$x] unvarying runtime code UU");
	    }

	    # mixed literal and run-time code blocks

	    my $code2  = 'B(??{$x})';
	    my $code2u = $c80 . "\x{100}" . '(??{$x})';

	    eval {/^A(??{$x})-$code2$/};
	    norun("[$x] literal+runtime AA norun");
	    eval {/^A(??{$x})-$code2u$/};
	    norun("[$x] literal+runtime AU norun");
	    eval {/^$c80\x{100}(??{$x})-$code2$/};
	    norun("[$x] literal+runtime UA norun");
	    eval {/^$c80\x{101}(??{$x})-$code2u$/};
	    norun("[$x] literal+runtime UU norun");

	    {
		use re 'eval';
		ok("A$x-B$x" =~ /^A(??{$x})-$code2$/,
					    "[$x] literal+runtime AA");
		ok("A$x-$c80\x{100}$x" =~ /^A(??{$x})-$code2u$/,
					    "[$x] literal+runtime AU");
		ok("$c80\x{100}$x-B$x" =~ /^$c80\x{100}(??{$x})-$code2$/,
					    "[$x] literal+runtime UA");
		ok("$c80\x{101}$x-$c80\x{100}$x"
					    =~ /^$c80\x{101}(??{$x})-$code2u$/,
					    "[$x] literal+runtime UU");
	    }

	    # literal qr code only created once, naked

	    $cr1 //= qr/^A(??{$x})$/;
	    ok("Aa" =~ $cr1, "[$x] literal qr once naked");

	    # literal qr code only created once, embedded with text

	    $cr2 //= qr/B(??{$x})$/;
	    ok("ABa" =~ /^A$cr2/, "[$x] literal qr once embedded text");

	    # literal qr code only created once, embedded with text + lit code

	    $cr3 //= qr/C(??{$x})$/;
	    ok("A$x-BCa" =~ /^A(??{$x})-B$cr3/,
			    "[$x] literal qr once embedded text + lit code");

	    # literal qr code only created once, embedded with text + run code

	    $cr4 //= qr/C(??{$x})$/;
	    my $code3 = 'A(??{$x})';

	    eval {/^$code3-B$cr4/};
	    norun("[$x] literal qr once embedded text + run code norun");
	    {
		use re 'eval';
		ok("A$x-BCa" =~ /^$code3-B$cr4/,
			    "[$x] literal qr once embedded text + run code");
	    }

	    # literal qr code, naked

	    my $r1 = qr/^A(??{$x})$/;
	    ok("A$x" =~ $r1, "[$x] literal qr naked");

	    # literal qr code, embedded with text

	    my $r2 = qr/B(??{$x})$/;
	    ok("AB$x" =~ /^A$r2/, "[$x] literal qr embedded text");

	    # literal qr code, embedded with text + lit code

	    my $r3 = qr/C(??{$x})$/;
	    ok("A$x-BC$x" =~ /^A(??{$x})-B$r3/,
				"[$x] literal qr embedded text + lit code");

	    # literal qr code, embedded with text + run code

	    my $r4 = qr/C(??{$x})$/;
	    my $code4 = '(??{$x})';

	    eval {/^A$code4-B$r4/};
	    norun("[$x] literal qr embedded text + run code");
	    {
		use re 'eval';
		ok("A$x-BC$x" =~ /^A$code4-B$r4/,
				"[$x] literal qr embedded text + run code");
	    }

	    # nested qr in different scopes

	    my $code5 = '(??{$x})';
	    my $r5 = qr/C(??{$x})/;

	    my $r6;
	    eval {qr/$code5-C(??{$x})/}; norun("r6 norun");
	    {
		use re 'eval';
		$r6 = qr/$code5-C(??{$x})/;
	    }

	    my @rr5;
	    my @rr6;

	    for my $y (qw(d e f)) {

		my $rr5 = qr/^A(??{"$x$y"})-$r5/;
		push @rr5, $rr5;
		ok("A$x$y-C$x" =~ $rr5,
				"[$x-$y] literal qr + r5");

		my $rr6 = qr/^A(??{"$x$y"})-$r6/;
		push @rr6, $rr6;
		ok("A$x$y-$x-C$x" =~ $rr6,
				"[$x-$y] literal qr + r6");
	    }

	    for my $i (0,1,2) {
		my $y = 'Y';
		my $yy = (qw(d e f))[$i];
		my $rr5 = $rr5[$i];
		ok("A$x$yy-C$x" =~ $rr5, "[$x-$yy] literal qr + r5, outside");
		ok("A$x$yy-C$x-D$x" =~ /$rr5-D(??{$x})$/,
				"[$x-$yy] literal qr + r5 + lit, outside");


		my $rr6 = $rr6[$i];
		push @rr6, $rr6;
		ok("A$x$yy-$x-C$x" =~ $rr6,
				"[$x-$yy] literal qr + r6, outside");
		ok("A$x$yy-$x-C$x-D$x" =~ /$rr6-D(??{$x})/,
				"[$x-$yy] literal qr + r6 +lit, outside");
	    }
	}

	# recursive subs should get lexical from the correct pad depth

	sub recurse {
	    my ($n) = @_;
	    return if $n > 2;
	    ok("A$n" =~ /^A(??{$n})$/, "recurse($n)");
	    recurse($n+1);
	}
	recurse(0);

	# for qr// containing run-time elements but with a compile-time
	# code block, make sure the run-time bits are executed in the same
	# pad they were compiled in
	{
	    my $a = 'a'; # ensure outer and inner pads don't align
	    my $b = 'b';
	    my $c = 'c';
	    my $d = 'd';
	    my $r = qr/^$b(??{$c})$d$/;
	    ok("bcd" =~ $r, "qr with run-time elements and code block");
	}

	# check that cascaded embedded regexes all see their own lexical
	# environment

	{
	    my ($r1, $r2, $r3, $r4);
	    my ($x1, $x2, $x3, $x4) = (5,6,7,8);
	    { my $x1 = 1; $r1 = qr/A(??{$x1})/; }
	    { my $x2 = 2; $r2 = qr/$r1(??{$x2})/; }
	    { my $x3 = 3; $r3 = qr/$r2(??{$x3})/; }
	    { my $x4 = 4; $r4 = qr/$r3(??{$x4})/; }
	    ok("A1234" =~ /^$r4$/, "cascaded qr");
	}

	# and again, but in a loop, with no external references
	# being maintained to the qr's

	{
	    my $r = 'A';
	    for my $x (1..4) {
		$r = qr/$r(??{$x})/;
	    }
	    my $x = 5;
	    ok("A1234" =~ /^$r$/, "cascaded qr loop");
	}


	# and again, but compiling the qrs in an eval so there
	# aren't even refs to the qrs from any ops

	{
	    my $r = 'A';
	    for my $x (1..4) {
		$r = eval q[ qr/$r(??{$x})/; ];
	    }
	    my $x = 5;
	    ok("A1234" =~ /^$r$/, "cascaded qr loop");
	}

	# have qrs with either literal code blocks or only embedded
	# code blocks, but not both

	{
	    my ($r1, $r2, $r3, $r4);
	    my ($x1, $x3) = (7,8);
	    { my $x1 = 1; $r1 = qr/A(??{$x1})/; }
	    {             $r2 = qr/${r1}2/; }
	    { my $x3 = 3; $r3 = qr/$r2(??{$x3})/; }
	    {             $r4 = qr/${r3}4/; }
	    ok("A1234"  =~   /^$r4$/,    "cascaded qr mix 1");
	    ok("A12345" =~   /^${r4}5$/, "cascaded qr mix 2");
	    ok("A1234"  =~ qr/^$r4$/   , "cascaded qr mix 3");
	    ok("A12345" =~ qr/^${r4}5$/, "cascaded qr mix 4");
	}

	# and make sure things are freed at the right time
	{
	    sub Foo99::DESTROY { $Foo99::d++ }
	    $Foo99::d = 0;
	    my $r1;
	    {
	        my $x = bless [1], 'Foo99';
	        $r1 = eval 'qr/(??{$x->[0]})/';
	    }
	    my $r2 = eval 'qr/a$r1/';
	    my $x = 2;
	    ok(eval '"a1" =~ qr/^$r2$/', "match while in scope");
	    # make sure PL_reg_curpm isn't holding on to anything
	    "a" =~ /a(?{1})/;
	    is($Foo99::d, 0, "before scope exit");
	}
	::is($Foo99::d, 1, "after scope exit");

	# forward declared subs should Do The Right Thing with any anon CVs
	# within them (i.e. pad_fixup_inner_anons() should work)

	sub forward;
	sub forward {
	    my $x = "a";
	    my $A = "A";
	    ok("Aa" =~ qr/^A(??{$x})$/,  "forward qr compiletime");
	    ok("Aa" =~ qr/^$A(??{$x})$/, "forward qr runtime");
	}
	forward;
    }

    # test that run-time embedded code, when re-fed into toker,
    # does all the right escapes

    {
	my $enc;
        $enc = eval 'use Encode; find_encoding("ascii")' unless $::IS_EBCDIC;

	my $x = 0;
	my $y = 'bad';

	# note that most of the strings below are single-quoted, and the
	# things within them, like '$y', *aren't* intended to interpolate

	my $s1 =
	    'a\\$y(?# (??{BEGIN{$x=1} "X1"})b(?# \Ux2\E)c\'d\\\\e\\\\Uf\\\\E';

	ok(q{a$ybc'd\e\Uf\E} =~ /^$s1$/, "reparse");
	is($x, 0, "reparse no BEGIN");

	my $s2 = 'g\\$y# (??{{BEGIN{$x=2} "X3"}) \Ux3\E'  . "\nh";

	ok(q{a$ybc'd\\e\\Uf\\Eg$yh} =~ /^$s1$s2$/x, "reparse /x");
	is($x, 0, "reparse /x no BEGIN");

	my $b = '\\';
	my $q = '\'';

	#  non-ascii in string as "<0xNNN>"
	sub esc_str {
	    my $s = shift;
	    $s =~ s{(.)}{
			my $c = ord($1);
			(utf8::native_to_unicode($c)< 32
                         || utf8::native_to_unicode($c) > 127)
                        ? sprintf("<0x%x>", $c) : $1;
		}ge;
	    $s;
	}
	sub  fmt { sprintf "hairy backslashes %s [%s] =~ /^%s/",
			$_[0], esc_str($_[1]), esc_str($_[2]);
	}


	for my $u (
	    [ '',  '', 'blank ' ],
	    [ "\x{100}", '\x{100}', 'single' ],
	    [ "\x{100}", "\x{100}", 'double' ])
	{
	    for my $pair (
		    [ "$b",        "$b$b"               ],
		    [ "$q",        "$q"                 ],
		    [ "$b$q",      "$b$b$b$q"           ],
		    [ "$b$b$q",    "$b$b$b$b$q"         ],
		    [ "$b$b$b$q",  "$b$b$b$b$b$b$q"     ],
		    [ "$b$b$b$b$q","$b$b$b$b$b$b$b$b$q" ],
	    ) {
		my ($s, $r) = @$pair;
		$s = "9$s";
		my $ss = "$u->[0]$s";

		my $c = '9' . $r;
		my $cc = "$u->[1]$c";

		ok($ss =~ /^$cc/, fmt("plain      $u->[2]", $ss, $cc));

		no strict;
		$nine = $nine = "bad";
                $ss = "$u->[0]\t${q}\x41${b}x42$s" if $::IS_ASCII;
                $ss = "$u->[0]\t${q}\xC1${b}xC2$s" if $::IS_EBCDIC;
		for my $use_qr ('', 'qr') {
		    $c =  qq[(??{my \$z='{';]
			. (($::IS_ASCII)
                           ? qq[$use_qr"$b${b}t$b$q$b${b}x41$b$b$b${b}x42"]
                           : qq[$use_qr"$b${b}t$b$q$b${b}xC1$b$b$b${b}xC2"])
			. qq[. \$nine})];
		    # (??{ qr/str/ }) goes through one less interpolation
		    # stage than  (??{ qq/str/ })
		    $c =~ s{\\\\}{\\}g if ($use_qr eq 'qr');
		    $c .= $r;
		    $cc = "$u->[1]$c";
		    my $nine = 9;

		    eval {/^$cc/}; norun(fmt("code   norun $u->[2]", $ss, $cc));
		    {
			use re 'eval';
			ok($ss =~ /^$cc/, fmt("code         $u->[2]", $ss, $cc));
		    }
		}
	    }
	}

	my $code1u = "(??{qw(\x{100})})";
	eval {/^$code1u$/}; norun("reparse embedded unicode norun");
	{
	    use re 'eval';
	    ok("\x{100}" =~ /^$code1u$/, "reparse embedded unicode");
	}
    }

    # a non-pattern literal won't get code blocks parsed at compile time;
    # but they must get parsed later on if 'use re eval' is in scope
    # also check that unbalanced {}'s are parsed ok

    {
	eval q["a{" =~ '^(??{"a{"})$'];
	norun("non-pattern literal code norun");
	eval {/^${\'(??{"a{"})'}$/};
	norun("runtime code with unbalanced {} norun");

	use re 'eval';
	ok("a{" =~ '^a(??{"{"})$', "non-pattern literal code");
	ok("a{" =~ /^a${\'(??{"{"})'}$/, "runtime code with unbalanced {}");
    }

    # make sure warnings come from the right place

    {
	use warnings;
	my ($s, $t, $w);
	local $SIG{__WARN__} = sub { $w .= "@_" };

	$w = ''; $s = 's';
	my $r = qr/(?{$t=$s+1})/;
	"a" =~ /a$r/;
	like($w, qr/pat_re_eval/, "warning main file");

	# do it in an eval to get predictable line numbers
	eval q[

	    $r = qr/(?{$t=$s+1})/;
	];
	$w = ''; $s = 's';
	"a" =~ /a$r/;
	like($w, qr/ at \(eval \d+\) line 3/, "warning eval A");

	$w = ''; $s = 's';
	eval q[
	    use re 'eval';
	    my $c = '(?{$t=$s+1})';
	    "a" =~ /a$c/;
	    1;
	];
	like($w, qr/ at \(eval \d+\) line 1/, "warning eval B");
    }

    # jumbo test for:
    # * recursion;
    # * mixing all the different types of blocks (literal, qr/literal/,
    #   runtime);
    # * backtracking (the Z+ alternation ensures CURLYX and full
    #   scope popping on backtracking)

    {
        sub recurse2 {
            my ($depth)= @_;
	    return unless $depth;
            my $s1 = '3-LMN';
            my $r1 = qr/(??{"$s1-$depth"})/;

	    my $s2 = '4-PQR';
            my $c1 = '(??{"$s2-$depth"})';
            use re 'eval';
	    ok(   "<12345-ABC-$depth-123-LMN-$depth-1234-PQR-$depth>"
	        . "<12345-ABC-$depth-123-LMN-$depth-1234-PQR-$depth>"
		=~
		  /^<(\d|Z+)+(??{"45-ABC-$depth-"})(\d|Z+)+$r1-\d+$c1>
		    <(\d|Z+)+(??{"45-ABC-$depth-"})(\d|Z+)+$r1-\d+$c1>$/x,
		"recurse2($depth)");
	    recurse2($depth-1);
	}
	recurse2(5);
    }

    # nested (??{}) called from various levels of a recursive function

    {
	sub recurse3 {
	    my ($n) = @_;
	    return if $n > 3;
	    ok("A$n" =~ m{^A(??{ "0123" =~ /((??{$n}))/; $1 })$},
		"recurse3($n)");
	    ok("A$n" !~ m{^A(??{ "0123" =~ /((??{$n}))/; "X" })$},
		"recurse3($n) nomatch");
	    recurse3($n+1);
	}
	recurse3(0);
    }

    # nested (??{}) being invoked recursively via a function

    {
	my $s = '';
	our $recurse4;
	my @alpha = qw(A B C D E);
	$recurse4 = sub {
	    my ($n) = @_;
	    $s .= "(n=$n:";
	    if ($n < 4) {
		my $m = ("$alpha[$n]" . substr("0123", 0, $n+1)) =~
		    m{^([A-Z])
		      (??{
			    $s .= "1=$1:";
			    "$n-0123" =~ m{^(\d)-(((??{$recurse4->($n+1)})))};
			    $s .= "i1=$1:<=[$2]";
			    $3; # NB - not stringified
		       })
		       $
		     }x;
		$s .= "1a=$1:";
		$s .= $m ? 'M' : '!M';
	    }
	    my $ret =  '.*?' . ($n-1);
	    $s .= "<=[$ret])";
	    return $ret;
	};
	$recurse4->(0);
	my $exp =   '(n=0:1=A:(n=1:1=B:(n=2:1=C:(n=3:1=D:(n=4:<=[.*?3])'
		  . 'i1=3:<=[0123]1a=D:M<=[.*?2])i1=2:<=[012]1a=C:M<=[.*?1])'
		  . 'i1=1:<=[01]1a=B:M<=[.*?0])i1=0:<=[0]1a=A:M<=[.*?-1])';
	is($s, $exp, 'recurse4');
    }

    # single (??{}) being invoked recursively via a function

    {
	my $s = '';
	our $recurse5;
	my @alpha = qw(A B C D E);
	$recurse5 = sub {
	    my ($n) = @_;
	    $s .= "(n=$n:";
	    if ($n < 4) {
		my $m = ("$alpha[$n]" . substr("0123", 0, $n+1)) =~
		    m{^([A-Z])
		      ((??{
			    $s .= "1=$1:";
			    $recurse5->($n+1);
		       }))
		       $
		     }x;
		$s .= "1a=$1:2=$2:";
		$s .= $m ? 'M' : '!M';
	    }
	    my $ret =  '.*?' . ($n-1);
	    $s .= "<=[$ret])";
	    return $ret;
	};
	$recurse5->(0);
	my $exp =   '(n=0:1=A:(n=1:1=B:(n=2:1=C:(n=3:1=D:(n=4:<=[.*?3])'
		  . '1a=D:2=0123:M<=[.*?2])1a=C:2=012:M<=[.*?1])'
		  . '1a=B:2=01:M<=[.*?0])1a=A:2=0:M<=[.*?-1])';
	is($s, $exp, 'recurse5');
    }


    # make sure that errors during compiling run-time code get trapped

    {
	use re 'eval';

	my $code = '(?{$x=})';
	eval { "a" =~ /^a$code/ };
	like($@, qr/syntax error at \(eval \d+\) line \d+/, 'syntax error');

	$code = '(?{BEGIN{die})';
	eval { "a" =~ /^a$code/ };
	like($@,
	    qr/BEGIN failed--compilation aborted at \(eval \d+\) line \d+/,
	    'syntax error');
        
        use utf8;
        $code = '(?{Ｆｏｏ::$bar})';
        eval { "a" =~ /^a$code/ };
        like($@, qr/Bad name after Ｆｏｏ:: at \(eval \d+\) line \d+/, 'UTF8 syntax error');
    }

    # make sure that 'use re eval' is propagated into compiling the
    # pattern returned by (??{})

    {
	use re 'eval';
	my $pat = 'B(??{1})C';
	my $A = 'A';
	# compile-time outer code-block
	ok("AB1CD" =~ /^A(??{$pat})D$/, "re eval propagated compile-time");
	# run-time outer code-block
	ok("AB1CD" =~ /^$A(??{$pat})D$/, "re eval propagated run-time");
    }

    # returning a ref to something that had set magic but wasn't
    # PERL_MAGIC_qr triggered a false positive assertion failure
    # The test is not so much concerned with it not matching,
    # as with not failing the assertion

    {
	ok("a" !~ /^(a)(??{ \$1 })/, '(??{ ref })');
    }

    # Make sure the uninit warning from returning an undef var
    # in (??{...}) displays the right line and doesn't display
    # the wrong var. In an ideal world it would display $u2 as the
    # undef return value, but that information is no longer available,
    # so displaying nothing is better than displaying something wrong
    # like $u1. Similarly, the op being executed is no longer available.

    {
	my ($u1, $u2);
	my @warn;
	local $SIG{__WARN__} = sub {  push @warn, $_[0]; };
        my $l = __LINE__;
        my $l1 = $l + 3;
        my $l2 = $l + 6;
	$u1 =~ /(??{
                # padding to make final expression be on a different line
                my $x = 1;
                $u2;
                })/ or die;
	like($warn[0],
             qr{uninitialized value \$u1 in pattern match \Q(m//)\E at .* line $l1},
             'uninit1');
	like($warn[1],
             qr/uninitialized value at .* line $l2/,
             'uninit2');
    }

    # test that code blocks are called in scalar context

    {
	my @a = (0);
	ok("" =~ /^(?{@a})$/, '(?{}) in scalar context');
	is($^R, 1, '(?{}) in scalar context: $^R');
	ok("1" =~ /^(??{@a})$/, '(??{}) in scalar context');
	ok("foo" =~ /^(?(?{@a})foo|bar)$/, '(?(?{})|) in scalar context');
    }

    # BEGIN in compiled blocks shouldn't mess with $1 et al
    # Related: GH #16952, RT #134026, GH #24338.

    {
	use re 'eval';
	my $code1 = '(B)(??{ BEGIN { "X" =~ /X/ } $1})(C)';
	ok("ABBCA" =~ /^(.)(??{$code1})\1$/, '(?{}) BEGIN and $1');
	my $code2 = '(B)(??{ BEGIN { "X" =~ /X/ } $1 =~ /(.)/ ? $1 : ""})(C)';
	ok("ABBCA" =~ /^(.)(??{$code2})\1$/, '(?{}) BEGIN and $1 mark 2');

        fresh_perl_is(<<'CODE', "foo-o\nfoo-o\n", {}, '[perl #16952] failed (?{}) branch keeps prior captures');
use re 'eval';
for ("foo", "bar") {
    /f(o)o|(?{})baz/;
    print "$&-$1\n";
}
CODE

        fresh_perl_is(<<'CODE', "bb", {}, '[perl #16952] failed (?{}) branch does not assert fetching $&');
use re 'eval';
my ($good, $bad) = qw(ab c);
for ($good, $bad) {
    /b|(?{})d/;
    print $&;
}
CODE

        fresh_perl_is(<<'CODE', "a: b\ncd: b\n", {}, '[perl #16952] substitution form does not assert fetching $&');
use re 'eval';
my ($good, $bad) = qw(ab cd);
for ($good, $bad) {
    s/ b | (?{ 1; }) e //x;
    print "$_: $&\n";
}
CODE
    }

    {
        # The match op inside the code block holds a copy of the qr//,
        # which in turn holds the CV that contains the op, so freeing
        # the qr// at global destruction frees the op too. This can fail
        # only on threaded builds, where the op's regexp lives in a
        # PL_regex_padav slot, and perl_destruct() frees those slots
        # only at a nonzero destruct level. Set the level here rather
        # than rely on the test driver: t/TEST sets it, t/harness does
        # not.
        local $ENV{PERL_DESTRUCT_LEVEL} = 2;
        fresh_perl_is(<<'CODE', "ran", {},
our $qr;
$qr = qr/a(?{ "b" =~ $qr; print "ran" })/;
"a" =~ $qr;
CODE
            'qr// matched against in its own code block frees cleanly');
    }

    # check that the optimiser is applied to code blocks: see if aelem has
    # been converted to aelemfast

    {
	my $out;
	for my $prog (
	    '/(?{$a[0]})/',
	    'q() =~ qr/(?{$a[0]})/',
	    'use re q(eval); q() =~ q{(?{$a[0]})}',
	    'use re q(eval); $c = q{(?{$a[0]})}; /$c/',
	    'use re q(eval); $c = q{(?{$a[0]})}; /(?{1;})$c/',
	) {
	    $out = runperl(switches => ["-Dt"], prog => $prog, stderr => 1);
	    like($out, qr/aelemfast|Recompile perl with -DDEBUGGING/,
		"optimise: '$prog'");
	}
    }

    #  [perl #115080]
    #  Ensure that ?pat? matches exactly once, even when the run-time
    #  pattern changes, and even when the presence of run-time (?{}) affects
    #  how and when patterns are recompiled

    {
	my $m;

	$m = '';
	for (qw(a a a)) {
	    $m .= $_ if m?$_?;
	}
	is($m, 'a', '?pat? with a,a,a');

	$m = '';
	for (qw(a b c)) {
	    $m .= $_ if m?$_?;
	}
	is($m, 'a', '?pat? with a,b,c');

	use re 'eval';

	$m = '';
	for (qw(a a a)) {
	my $e = qq[(??{"$_"})];
	    $m .= $_ if m?$e?;
	}
	is($m, 'a', '?pat? with (??{a,a,a})');

	$m = '';
	for (qw(a b c)) {
	my $e = qq[(??{"$_"})];
	    $m .= $_ if m?$e?;
	}
	is($m, 'a', '?pat? with (??{a,b,c})');
    }

    {
	# this code won't actually fail, but it used to fail valgrind,
	# so its here just to make sure valgrind doesn't fail again
	# While examining the ops of the secret anon sub wrapped around
	# the qr//, the pad of the sub was in scope, so cSVOPo_sv
	# got the const from the wrong pad. By having lots of $s's
	# (aka gvsv(*s), this forces the targs of the consts which have
	# been moved to the pad, to have high indices.

	sub {
	    local our $s = "abc";
	    my $qr = qr/^(?{1})$s$s$s$s$s$s$s$s$s$s$s$s$s$s$s$s$s$s$s$s$s$s$s/;
	}->();
	pass("cSVOPo_sv");
    }

    # [perl #115004]
    # code blocks in qr objects that are interpolated in arrays need
    # handling the same as if they were interpolated from scalar vars
    # (before this code would need 'use re "eval"')

    {
	use Tie::Array;

	local @global;
	my @array;
	my @refs = (0, \@array, 2);
	my @tied;
	tie @tied, 'Tie::StdArray';
	{
	    my $bb = 'B';
	    my $dd = 'D';
	    @array = ('A', qr/(??{$bb})/, 'C', qr/(??{$dd})/, 'E');
	    @tied  = @array;
	    @global = @array;
	}
	my $bb = 'X';
	my $dd = 'Y';
	ok("A B C D E=" =~ /@array/, 'bare interpolated array match');
	ok("A B C D E=" =~ qr/@array/, 'qr bare interpolated array match');
	ok("A B C D E=" =~ /@global/, 'bare interpolated global array match');
	ok("A B C D E=" =~ qr/@global/,
				    'qr bare interpolated global array match');
	ok("A B C D E=" =~ /@{$refs[1]}/, 'bare interpolated ref array match');
	ok("A B C D E=" =~ qr/@{$refs[1]}/,
					'qr bare interpolated ref array match');
	ok("A B C D E=" =~ /@tied/,  'bare interpolated tied array match');
	ok("A B C D E=" =~ qr/@tied/,  'qr bare interpolated tied array match');
	ok("aA B C D E=" =~ /^a@array=$/, 'interpolated array match');
	ok("aA B C D E=" =~ qr/^a@array=$/, 'qr interpolated array match');
	ok("aA B C D E=" =~ /^a@global=$/, 'interpolated global array match');
	ok("aA B C D E=" =~ qr/^a@global=$/,
					'qr interpolated global array match');
	ok("aA B C D E=" =~ /^a@{$refs[1]}=$/, 'interpolated ref array match');
	ok("aA B C D E=" =~ qr/^a@{$refs[1]}=$/,
					    'qr interpolated ref array match');
	ok("aA B C D E=" =~ /^a@tied=$/,  'interpolated tied array match');
	ok("aA B C D E=" =~ qr/^a@tied=$/,  'qr interpolated tied array match');

	{
	    local $" = '-';
	    ok("aA-B-C-D-E=" =~ /^a@{array}=$/,
			'interpolated array match with local sep');
	    ok("aA-B-C-D-E=" =~ qr/^a@{array}=$/,
			'qr interpolated array match with local sep');
	    ok("aA-B-C-D-E=" =~ /^a@{global}=$/,
			'interpolated global array match with local sep');
	    ok("aA-B-C-D-E=" =~ qr/^a@{global}=$/,
			'qr interpolated global array match with local sep');
	    ok("aA-B-C-D-E=" =~ /^a@{tied}=$/,
			'interpolated tied array match with local sep');
	    ok("aA-B-C-D-E=" =~ qr/^a@{tied}=$/,
			'qr interpolated tied array match with local sep');
	}

	# but don't handle the array ourselves in the presence of \Q etc

	@array  = ('A', '(?{})');
	@global = @array;
	@tied   = @array;
	ok("aA (?{})=" =~ /^a\Q@{array}\E=$/,
				'interpolated array match with \Q');
	ok("aA (?{})=" =~ qr/^a\Q@{array}\E=$/,
				'qr interpolated array match with \Q');
	ok("aA (?{})=" =~ /^a\Q@{global}\E=$/,
				'interpolated global array match with \Q');
	ok("aA (?{})=" =~ qr/^a\Q@{global}\E=$/,
				'qr interpolated global array match with \Q');
	ok("aA (?{})=" =~ /^a\Q@{$refs[1]}\E=$/,
				'interpolated ref array match with \Q');
	ok("aA (?{})=" =~ qr/^a\Q@{$refs[1]}\E=$/,
				'qr interpolated ref array match with \Q');
	ok("aA (?{})=" =~ /^a\Q@{tied}\E=$/,
				'interpolated tied array match with \Q');
	ok("aA (?{})=" =~ qr/^a\Q@{tied}\E=$/,
				'qr interpolated tied array match with \Q');

	# and check it works with an empty array

	@array = ();
	@global = ();
	@tied = ();
	ok("a=" =~ /^a@array=$/, 'empty array match');
	ok("a=" =~ qr/^a@array=$/, 'qr empty array match');
	ok("a=" =~ /^a@global=$/, 'empty global array match');
	ok("a=" =~ qr/^a@global=$/, 'qr empty global array match');
	ok("a=" =~ /^a@tied=$/,  'empty tied array match');
	ok("a=" =~ qr/^a@tied=$/,  'qr empty tied array match');
	ok("a=" =~ /^a\Q@{array}\E=$/, 'empty array match with \Q');
	ok("a=" =~ /^a\Q@{array}\E=$/, 'empty array match with \Q');
	ok("a=" =~ qr/^a\Q@{global}\E=$/,
				    'qr empty global array match with \Q');
	ok("a=" =~ /^a\Q@{tied}\E=$/, 'empty tied array match with \Q');
	ok("a=" =~ qr/^a\Q@{tied}\E=$/, 'qr empty tied array match with \Q');

	# NB: these below are empty patterns, so they happen to use the
	# successful match from the line above

	ok("a=" =~ /@array/, 'empty array pattern');
	ok("a=" =~ qr/@array/, 'qr empty array pattern');
	ok("a=" =~ /@global/, 'empty global array pattern');
	ok("a=" =~ qr/@global/, 'qr empty global array pattern');
	ok("a=" =~ /@tied/, 'empty tied pattern');
	ok("a=" =~ qr/@tied/, 'qr empty tied pattern');
	ok("a=" =~ /\Q@array\E/, 'empty array pattern with \Q');
	ok("a=" =~ qr/\Q@array\E/, 'qr empty array pattern with \Q');
	ok("a=" =~ /\Q@global\E/, 'empty global array pattern with \Q');
	ok("a=" =~ qr/\Q@global\E/, 'qr empty global array pattern with \Q');
	ok("a=" =~ /\Q@tied\E/, 'empty tied pattern with \Q');
	ok("a=" =~ qr/\Q@tied\E/, 'qr empty tied pattern with \Q');
	ok("a=" =~ //, 'completely empty pattern');
	ok("a=" =~ qr//, 'qr completely empty pattern');
    }

    {
	{ package o; use overload '""'=>sub { "abc" } }
	my $x = bless [],"o";
	my $y = \$x;
	(my $y_addr = "$y") =~ y/()//d; # REF(0x7fcb9c02) -> REF0x7fcb9c02
	# $y_addr =~ $y should be true, as should $y_addr =~ /(??{$y})/
	"abc$y_addr" =~ /(??{$x})(??{$y})/;
	is "$&", "abc$y_addr",
	   '(??{$x}) does not leak cached qr to (??{\$x}) (match)';
	is scalar "abcabc" =~ /(??{$x})(??{$y})/, "",
	   '(??{$x}) does not leak cached qr to (??{\$x}) (no match)';
    }

    {
	sub ReEvalTieTest::TIESCALAR {bless[], "ReEvalTieTest"}
	sub ReEvalTieTest::STORE{}
	sub ReEvalTieTest::FETCH { "$1" }
	tie my $t, "ReEvalTieTest";
	$t = bless [], "o";
	"aab" =~ /(a)((??{"b" =~ m|(.)|; $t}))/;
	is "[$1 $2]", "[a b]",
	   '(??{$tied_former_overload}) sees the right $1 in FETCH';
    }

    {
	my @matchsticks;
	my $ref = bless \my $o, "o";
	my $foo = sub { push @matchsticks, scalar "abc" =~ /(??{$ref})/ };
	&$foo;
	bless \$o;
	() = "$ref"; # flush AMAGIC flag on main
	&$foo;
	is "@matchsticks", "1 ", 'qr magic is not cached on refs';
    }

    {
	my ($foo, $bar) = ("foo"x1000, "bar"x1000);
	"$foo$bar" =~ /(??{".*"})/;
	is "$&", "foo"x1000 . "bar"x1000,
	    'padtmp swiping does not affect "$a$b" =~ /(??{})/'
    }

    {
        # [perl #129140]
        # this used to cause a double-free of the code_block struct
        # when re-running the compilation after spotting utf8.
        # This test doesn't catch it, but might panic, or fail under
        # valgrind etc

        my $s = '';
        /$s(?{})\x{100}/ for '', '';
        pass "RT #129140";
    }

    # RT #130650 code blocks could get double-freed during a pattern
    # compilation croak

    {
        # this used to panic or give ASAN errors
        eval 'qr/(?{})\6/';
        like $@, qr/Reference to nonexistent group/, "RT #130650";
    }

    # RT #129881
    # on exit from a pattern with multiple code blocks from different
    # CVs, PL_comppad wasn't being restored correctly

    sub {
        # give first few pad slots known values
        my ($x1, $x2, $x3, $x4, $x5) = 101..105;
        # these vars are in a separate pad
        my $r = qr/((?{my ($y1, $y2) = 201..202; 1;})A){2}X/;
        # the first alt fails, causing a switch to this anon
        # sub's pad
        "AAA" =~ /$r|(?{my ($z1, $z2) = 301..302; 1;})A/;
        is $x1, 101, "RT #129881: x1";
        is $x2, 102, "RT #129881: x2";
        is $x3, 103, "RT #129881: x3";
    }->();


    # RT #126697
    # savestack wasn't always being unwound on EVAL failure
    {
        local our $i = 0;
        my $max = 0;

        'ABC' =~ m{
            \A
            (?:
                (?: AB | A | BC )
                (?{
                    local $i = $i + 1;
                    $max = $i if $max < $i;
                })
            )*
            \z
        }x;
        is $max, 2, "RT #126697";
    }

    # RT #132772
    #
    # Ensure that optimisation of OP_CONST into OP_MULTICONCAT doesn't
    # leave any freed ops in the execution path. This is associated
    # with rpeep() being called before optimize_optree(), which causes
    # gv/rv2sv to be prematurely optimised into gvsv, confusing
    # S_maybe_multiconcat when it tries to reorganise a concat subtree
    # into a multiconcat list

    {
        my $a = "a";
        local $b = "b"; # not lexical, so optimised to OP_GVSV
        local $_ = "abc";
        ok /^a(??{ $b."c" })$/,  "RT #132772 - compile time";
        ok /^$a(??{ $b."c" })$/, "RT #132772 - run time";
        my $qr = qr/^a(??{ $b."c" })$/;
        ok /$qr/,  "RT #132772 - compile time qr//";
        $qr = qr/(??{ $b."c" })$/;
        ok /^a$qr$/,  "RT #132772 -  compile time qr// compound";
        $qr = qr/$a(??{ $b."c" })$/;
        ok /^$qr$/,  "RT #132772 -  run time qr//";
    }

    # RT #133687
    # mixing compile-time (?(?{code})) with run-time code blocks
    # was failing, because the second pass through the parser
    # (which compiles the runtime code blocks) was failing to adequately
    # mask the compile-time code blocks to shield them from a second
    # compile: /X(?{...})Y/ was being correctly masked as /X________Y/
    # but /X(?(?{...}))Y/ was being incorrectly masked as
    # /X(?________)Y/

    {
        use re 'eval';
        my $runtime_re = '(??{ "A"; })';
        ok "ABC" =~ /^ $runtime_re (?(?{ 1; })BC)    $/x, 'RT #133687 yes';
        ok "ABC" =~ /^ $runtime_re (?(?{ 0; })xy|BC) $/x, 'RT #133687 yes|no';
    }

    # RT #134208
    # when the string being matched was an SvTEMP and the re_eval died,
    # the SV's magic was being restored after the SV was freed.
    # Give ASan something to play with.

    {
        my $a;
        no warnings 'uninitialized';
        eval { "$a $1" =~ /(?{ die })/ };
        pass("SvTEMP 1");
        eval { sub { " " }->() =~ /(?{ die })/ };
        pass("SvTEMP 2");
    }

    # GH #19680 "panic: restartop in perl_run"
    # The eval block embedded within the (?{}) - but with no more code
    # following it - causes the next op after the OP_LEAVETRY to be NULL
    # (not even an OP_LEAVE). This confused the exception-catching and
    # rethrowing code: it was incorrectly rethrowing the exception rather
    # than just stopping at that point.

    ok("test" =~ m{^ (?{eval {die "boo!"}}) test $}x, "GH #19680");

    # GH #19390 Segmentation fault with use re 'eval'
    # Similar to  GH #19680 above, but exiting the eval via a syntax error
    # rather than throwing an exception

    ok("" =~ m{^ (?{eval q{$x=}})}x, "GH #19390");

    # GH #22869 "Perl crash with recursive sub and regex with code eval".
    #
    # A recursive call to a match op with a run-time pattern and which
    # contained a code block, led to to the temporary rex stored in the
    # OP_MATCH and PL_reg_curpm ops getting prematurely freed when updated
    # within the inner match's OP_MATCH op.

    {
        my @got;

        my $f = sub {
            my ($s, $re) = @_;
            $s =~ $re;
            push @got, ',', $1, $2, ']';
        };

        my $pat;
        $pat = qr{^
                    (.)
                    (?{
                        push @got, '[', $1, $2;
                        $f->('XY', $pat) if $1 eq 'A';
                        push @got, ',', $1, $2;
                    })
                    (.)
                    (?{
                        push @got, ',', $1, $2;
                    })
                    $
                }x;

        $f->('AB',$pat);

        my $got = join '', map defined ? $_ : '-', @got;
        is($got, "[A-[X-,X-,XY,XY],A-,AB,AB]", "GH22869");
    }

    # GH #17052: a code block inside a quantified group calls a sub that
    # runs a different pattern containing a code block. $1 and $^N in the
    # later iterations used to see the inner match ("A") instead of the
    # outer one.

    {
        my $inner = sub { "A" =~ /(.)(?{})/ };

        my (@one, @caret_n);
        "xyz" =~ /(?:(.)(?{ push @one, $1; push @caret_n, $^N; $inner->() }))*/;

        is("@one",     "x y z", 'GH #17052: $1 after a nested match');
        is("@caret_n", "x y z", 'GH #17052: $^N after a nested match');
    }

    # A code block can assign to the string being matched, or get-magic
    # can replace its buffer. The match must keep reading the string it
    # started with.

    # The reproducer from the ticket. It reads freed memory without
    # crashing, so only valgrind or ASan show the problem; the tests
    # after it check the match results.
    fresh_perl_is(<<~'PROG', "done", {}, 'GH #16731: smoke test for valgrind and ASan, code block matches against $^');
        $_ = "";
        m{(?{ m{.?}x; s{}{}; })}x;
        $^ =~ s{}{};
        print "done";
        PROG

    # The subject has an offset from the substr() and cannot be laid out
    # again while the outer match runs, so the scalar //g match runs on
    # a private copy and must not borrow it for the captures.
    fresh_perl_is(<<~'PROG', "bc-b-c", {}, 'GH #16731: scalar //g inside a code block on a subject its own code block replaces');
        my $s = "xabcd";
        substr($s, 0, 1, "");
        my $r;
        my $t = "x";
        $t .= "yz";
        $t =~ /y(?{ $r = $s =~ m{(b)(?{ $s = "z" x 100 })(c)}g ? "$&-$1-$2" : "no" })/;
        print $r;
        PROG

    fresh_perl_is(<<~'PROG', "aX", {}, 'GH #16731: s/// with a constant replacement after a code block replaces the subject');
        my $u = "abc";
        $u =~ s/(b)(?{ $u = "z" x 100 })c/X/;
        print $u;
        PROG

    # Under 'use bytes' the engine matches the octets of a UTF-8 subject,
    # and the recorded encoding must not change that.
    fresh_perl_is(<<~'PROG', "100.62.100.62", {}, 's///ge under use bytes on a UTF-8 subject with a code block');
        my $s = "\x{100}a\x{100}a";
        {
            use bytes;
            $s =~ s/a(?{ 1 })/ "b" /ge;
        }
        printf "%vX", $s;
        PROG

    fresh_perl_is(<<~'PROG', "C4,80,61,C4,80,61", {}, 'list m//g under use bytes on a UTF-8 subject with a code block');
        my $s = "\x{100}a\x{100}a";
        my @m;
        {
            use bytes;
            @m = $s =~ /(.)(?{ 1 })/g;
        }
        print join ",", map { sprintf "%vX", $_ } @m;
        PROG

    fresh_perl_is(<<~'PROG', "C4.80,C4.80", {}, 'split under use bytes on a UTF-8 subject with a code block');
        my $s = "\x{100}a\x{100}a";
        my @p;
        {
            use bytes;
            @p = split /(?{ 1 })a/, $s;
        }
        print join ",", map { sprintf "%vX", $_ } @p;
        PROG

    # Overloading supplies the string, so the match runs on a private
    # copy of it.
    fresh_perl_is(<<~'PROG', "bc-b-c", {}, 'GH #16731: overloaded subject whose code block changes the string');
        package O { use overload q("") => sub { $::str } }
        $::str = "a";
        $::str .= "bcd";
        my $o = bless [], "O";
        print $o =~ /(b)(?{ $::str = "z" x 100 })(c)/ ? "$&-$1-$2" : "no";
        PROG

    # The replacement code of s///ger can change the target, but the
    # result is built from the string the match started with.
    fresh_perl_is(<<~'PROG', "a[b]ca[b]c|XYZXYZXYZ", {}, 's///ger with a code block whose replacement replaces the subject');
        my $s = "abcabc";
        my $r = $s =~ s/b(?{ 1 })/ $s = "XYZXYZXYZ"; "[b]" /ger;
        print "$r|$s";
        PROG

    fresh_perl_is(<<~'PROG', "61.5B.E9.5D.5B.62.5D.5B.E9.5D.63|100", {}, 's///ger with a code block whose replacement changes the encoding of the subject');
        my $s = "a[\xe9]b[\xe9]c";
        my $r = $s =~ s/b(?{ 1 })/ $s = "\x{100}"; "[b]" /ger;
        printf "%vX|%vX", $r, $s;
        PROG

    fresh_perl_is(<<~'PROG', "61.5B.E9.5D.5B.62.5D.5B.E9.5D.63|100", {}, 's///ger whose replacement changes the encoding of the subject');
        my $s = "a[\xe9]b[\xe9]c";
        my $r = $s =~ s/b/ $s = "\x{100}"; "[b]" /ger;
        printf "%vX|%vX", $r, $s;
        PROG

    {
        fresh_perl_is(<<~'PROG', "bc-b-c", {}, 'GH #16731: captures after a code block replaces the subject');
            my $s = "a";
            $s .= "bcd";
            $s =~ /(b)(?{ $s = "z" x 100 })(c)/;
            print "$&-$1-$2";
            PROG

        fresh_perl_is(<<~'PROG', "a[bc]d", {}, 'GH #16731: s/// after a code block replaces the subject');
            my $s = "a";
            $s .= "bcd";
            $s =~ s/(b)(?{ $s = "z" x 100 })(c)/[$1$2]/;
            print $s;
            PROG

        # The replacement code runs after pp_subst has returned, so the
        # string has to stay valid until the substitution ends.
        fresh_perl_is(<<~'PROG', "ab[cd][cd][cd]ef", {}, 'GH #16731: s///ge after a code block replaces the subject');
            my $s = "a";
            $s .= "bcdcdcdef";
            $s =~ s/(c)(?{ $s = "z" x 100 })(d)/"[$1$2]"/ge;
            print $s;
            PROG

        # s///r builds the result in a new scalar and leaves the target
        # alone, but still matches the target's string.
        fresh_perl_is(<<~'PROG', "a[b]ca[b]c|XYZXYZXYZ", {}, 'GH #16731: s///gr after a code block replaces the subject');
            my $n = 0;
            my $s = "abcabc";
            my $r = $s =~ s/b(?{ $s = "XYZXYZXYZ" if !$n++ })/[$&]/gr;
            print "$r|$s";
            PROG

        fresh_perl_is(<<~'PROG', "61.5B.E9.5D.5B.62.5D.5B.E9.5D.63|100", {}, 'GH #16731: s///gr after a code block changes the encoding of the subject');
            my $n = 0;
            my $s = "a[\xe9]b[\xe9]c";
            my $r = $s =~ s/b(?{ $s = "\x{100}" if !$n++ })/[$&]/gr;
            printf "%vX|%vX", $r, $s;
            PROG

        fresh_perl_is(<<~'PROG', "c d e|be", {}, 'GH #16731: list m//g after a code block replaces the subject');
            my $s = "a";
            $s .= "bcbdbe";
            my @m = $s =~ /b(?{ $s = "z" x 100 })(.)/g;
            print "@m|$&";
            PROG

        # A code block can assign a string of the other encoding to the
        # subject. Matching must go on over the old string in its own
        # encoding, and the results must come from it.
        fresh_perl_is(<<~'PROG', "E9/1,E9/1,100/1,100/1", {}, 'GH #16731: list m//g after a code block changes the encoding of the subject');
            my $s = "a\xe9b\xe9c";
            my @m = $s =~ /(\xe9)(?{ $s = "\x{100}" })/g;
            my $w = "a\x{100}b\x{100}c";
            my @n = $w =~ /(\x{100})(?{ $w = "xyz" })/g;
            print join ",", map { sprintf "%vX/%d", $_, utf8::valid($_) } @m, @n;
            PROG

        fresh_perl_is(<<~'PROG', "61.5B.5D.62.5B.5D.63|61.5B.5D.62.5B.5D.63", {}, 'GH #16731: s///g after a code block changes the encoding of the subject');
            my $s = "a\xe9b\xe9c";
            $s =~ s/(\xe9)(?{ $s = "\x{100}" })/[]/g;
            my $w = "a\x{100}b\x{100}c";
            $w =~ s/(\x{100})(?{ $w = "xyz" })/[]/g;
            printf "%vX|%vX", $s, $w;
            PROG

        fresh_perl_is(<<~'PROG', "61.5B.E9.5D.62.5B.E9.5D.63|61.5B.100.5D.62.5B.100.5D.63", {}, 'GH #16731: s///ge after a code block changes the encoding of the subject');
            my $s = "a\xe9b\xe9c";
            $s =~ s/(\xe9)(?{ $s = "\x{100}" })/"[$1]"/ge;
            my $w = "a\x{100}b\x{100}c";
            $w =~ s/(\x{100})(?{ $w = "xyz" })/"[$1]"/ge;
            printf "%vX|%vX", $s, $w;
            PROG

        fresh_perl_is(<<~'PROG', "61,E9,62,E9,63|61,100,62,100,63", {}, 'GH #16731: split after a code block changes the encoding of the subject');
            my $s = "a\xe9b\xe9c";
            my @r = split /(\xe9)(?{ $s = "\x{100}" })/, $s;
            my $w = "a\x{100}b\x{100}c";
            my @q = split /(\x{100})(?{ $w = "xy" })/, $w;
            print join(",", map { sprintf "%vX", $_ } @r), "|",
                  join(",", map { sprintf "%vX", $_ } @q);
            PROG

        fresh_perl_is(<<~'PROG', "ab x y", {}, 'GH #16731: split after a code block replaces the subject');
            my $s = "a";
            $s .= "bcdxcdy";
            # reuse the freed buffer so that a stale read shows
            my @r = split /c(?{ $s = "y" x 1000; $::j = "QQQQQQQQ" . "QQ" })d/, $s;
            print "@r";
            PROG

        # The buffer has an offset from the substr() and cannot be laid
        # out again while the outer match runs, so the inner match runs
        # on a private copy of the string.
        fresh_perl_is(<<~'PROG', "bc-b-c", {}, 'GH #16731: match inside a code block whose own code block replaces the subject');
            my $s = "xabcd";
            substr($s, 0, 1, "");
            my $r;
            my $t = "x";
            $t .= "yz";
            $t =~ /y(?{ $r = $s =~ m{(b)(?{ $s = "z" x 100 })(c)} ? "$&-$1-$2" : "no" })/;
            print $r;
            PROG

        # This only faults where the allocator returns a freed buffer
        # this large to the system, as glibc does for blocks above its
        # mmap threshold. That threshold rises after large blocks are
        # freed, which is why the subject is several megabytes; at 1MB
        # the fault did not show. Elsewhere the test passes whether or
        # not the old buffer is kept. Without copy-on-write the match
        # copies the string, which doubles the memory the test needs for
        # no extra coverage.
        SKIP: {
            skip "only detects the problem on Linux", 2
                if $^O ne 'linux';
            skip "needs copy-on-write", 2
                if $Config{ccflags} =~ /PERL_NO_COW/;

            fresh_perl_is(<<~'PROG', "match", {}, 'GH #16731: m// whose code block frees a large subject');
                my $s = "a";
                $s .= "a" x 4_000_000;
                $s .= "b";
                print $s =~ /a(?{ undef $s })a*b/ ? "match" : "no match";
                PROG

            # s!!! modifies $_, the subject of the running match. Running
            # it at every position would take quadratic time, and twice
            # is enough to fault.
            fresh_perl_is(<<~'PROG', "done", {}, 'GH #15811: s!!! in a code block of a match on a large $_');
                my $n = 0;
                $_ = "x";
                $_ .= "x" x 4_000_000;
                /0|$}(?{ s!!! if $n++ < 2 })(0@{s!!{s!})/;
                print "done";
                PROG
        }
    }

    # GH #16197
    # A subpattern, i.e. (??{...}) or (?&...), when combined with
    # a cut, (?>...), caused the savestack to be prematurely unwound,
    # resulting in localisations within (?{...}) being undone before
    # the end of the match.

    {
        my ($match, @vals);

        # The first six permutations do no backtracking, but are: with or
        # without a cut; and match a digit via either a simple \d,
        # or via a sub-pattern - (??{}) or (?&).
        # The next six permutations add some backtracking.
        #
        # Previously the combination of a cut and a subpattern returned
        # "101 101 101 101 101".

        for my $bt ('', '[a-z]*') { # trigger a backtrack?
            for my $cut ('', '?>') {
                for my $subpat (q{\d}, q{(??{ '\d' })}, q{(?&DIGIT)} ) {

                    my $desc = "bt=$bt cut=$cut subp=$subpat";
                    @vals = ();
                    local our $x99 = 100;

                    use re 'eval';
                    $match = 
                        "a1b2c3d4e5" =~
                        /^ (
                            [a-z]
                            ($cut
                                    $subpat
                                    (?{ local $x99 = $x99 + 1; push @vals, $x99 })
                            )
                            $bt
                            ){5}

                            (?(DEFINE) (?<DIGIT> \d ) )
                        /x;
                    ok($match, "GH 16197: match; $desc");
                    is("@vals", "101 102 103 104 105",
                                "GH 16197: local vals; $desc");
                }
            }
        }
    }

    # Slices interpolated into patterns.

    {
        # An interpolated slice in a pattern is joined with $", as in a
        # string. Without the join, a pattern used only the last element
        # of a slice, or with code blocks pushed every element, which the
        # regex compiler cannot match up with the ops of the pattern.

        fresh_perl_is(<<~'PROG', "(?^:<x y>(?{}))", {}, 'GH #15051: an array slice before a code block');
            my @a = qw(x y z);
            my ($i, $j) = (0, 1);
            print qr/<@a[$i,$j]>(?{})/, "\n";
            PROG

        fresh_perl_is(<<~'PROG', "match", {}, 'GH #15051: a slice in a pattern with a code block uses $"');
            my %h = (a => 1, b => 2);
            my @k = qw(a b);
            local $" = "-";
            print "<1-2>" =~ /^<@h{@k}>(?{ $ok = 1 })$/ && $ok
                ? "match\n" : "no match\n";
            PROG

        fresh_perl_is(<<~'PROG', "(?^:<x y>(?{})) (?^:<1 2>(?{}))", {}, 'GH #15051: slices through references before a code block');
            my $r = [qw(x y z)];
            my $h = { a => 1, b => 2 };
            my ($i, $j, @k) = (0, 1, qw(a b));
            print qr/<@$r[$i,$j]>(?{})/, " ", qr/<@{$h}{@k}>(?{})/, "\n";
            PROG

        # A slice is handed to the regex engine as an array, as /@a/ is,
        # so qr// objects in it keep their code blocks and need no
        # use re 'eval', which these tests must not have in effect.

        fresh_perl_is(<<~'PROG', "match 1", {}, 'GH #15051: a slice of qr// with code blocks runs them');
            our $n = 0;
            my %g = (x => qr/a(?{ $n++ })/, y => qr/b/);
            print "a b" =~ /^@g{qw(x y)}$/ ? "match $n\n" : "no match\n";
            PROG
    }

    {
        # Without code blocks, a pattern used only the last element.

        my %h = (a => 1, b => 2);
        my @k = qw(a b);
        is(qr/<@h{@k}>/, "(?^:<1 2>)", 'GH #15051: a hash slice in a pattern is joined with $"');
        is(qr/@h{@k}/, "(?^:1 2)", 'GH #15051: a hash slice as the whole pattern');

        my @a = qw(x y z);
        my ($i, $j) = (0, 1);
        is(qr/@a[$i,$j]/, "(?^:x y)", 'GH #15051: an array slice as the whole pattern');

        (my $t = "a1 2b") =~ s/@h{@k}/-/;
        is($t, "a-b", 'GH #15051: s/// on a slice uses $"');

        my $hr = \%h;
        is(qr/@$hr{@k} @{$hr}{qw(a b)}/, "(?^:1 2 1 2)", 'GH #15051: slices through references');

        my %g = (x => qr/a/, y => qr/b/);
        ok("a b" =~ /^@g{qw(x y)}$/, 'GH #15051: a slice of qr// objects matches all of them');

        {
            local $" = "|";
            is(join(",", split /@a[$i,$j]/, "axbyc"), "a,b,c", 'GH #15051: split on a slice uses $"');
        }
    }

    {
        # A one-element slice always worked, and must keep the code
        # blocks of a qr// in it.

        fresh_perl_is(<<~'PROG', "match 1", {}, 'GH #15051: a one-element slice of a qr// with code blocks runs them');
            our $n = 0;
            my %g = (x => qr/a(?{ $n++ })/);
            print "a" =~ /^@g{x}$/ ? "match $n\n" : "no match\n";
            PROG
    }

    {
        # Inside \Q...\E the lexer joins a slice itself, as it does a
        # postfix slice anywhere, so pmruntime() must leave it alone.

        my @a = qw(x y z);
        my ($i, $j) = (0, 1);
        {
            local $" = "-";
            is(qr/<\Q@a[$i,$j]\E>/, '(?^:<x\-y>)', 'GH #15051: a slice inside \Q...\E is joined once');
        }

        use feature 'postderef_qq';
        my $r = \@a;
        is(qr/<$r->@[0,1]>/ . " " . qr/$r->@[0,1]/, "(?^:<x y>) (?^:x y)", 'GH #15051: a postfix slice is joined once');
    }

    {
        # A constant subscript after @a is still read as a character
        # class, not a slice, so this is unchanged.
        my @a = qw(x y z);
        is(qr/^@a[0,1]$/, '(?^:^x y z[0,1]$)',
            'GH #15051: @a[0,1] is an array and a class, not a slice');
    }

    # GH #25235, GH #25240
    # The code blocks of a qr// run with the qr//'s own CV and pad.
    # Lexical lookups that go through the running CV, such as a literal
    # code block in a nested match, a closure or a string eval, used
    # the CV of the sub that called the match instead. Each case runs
    # in its own process, as the wrong pad can hold any type of value.

    {
        fresh_perl_is(<<'CODE', "y=Y", {},
my $y = "OUTER";
my $qr = do { my $y = "Y"; qr/(?{ "z" =~ m{(?{ print "y=$y" })} })/ };
"a" =~ $qr;
CODE
            'GH #25235: nested code block sees the qr// lexicals');

        fresh_perl_is(<<'CODE', "y=Y", {},
my $y = "OUTER";
my $qr = do { my $y = "Y"; qr/(?{ "z" =~ m{(?{ print "y=$y" })} })/ };
"xa" =~ /x$qr/;
CODE
            'GH #25235: nested code block of an interpolated qr//');
    }

    {
        fresh_perl_is(<<'CODE', "42", {},
my $qr = qr/a(?{ my $x = 42; my $c = sub { $x }; print $c->() })/;
"a" =~ $qr;
CODE
            'GH #25240: closure in a qr// code block');

        fresh_perl_is(<<'CODE', "1 2 3", {},
sub f { my $qr = shift; "a" =~ $qr }
f(qr/a(?{ my @a = (1, 2, 3); my $c = sub { "@a" }; print $c->() })/);
CODE
            'GH #25240: closure over an array in a qr// called from a sub');
    }

    {
        fresh_perl_is(<<'CODE', "r=Y", {},
my $y = "OUTER";
my $qr = do { my $y = "Y"; qr/a(?{ my $z = $y; print "r=", eval q{$y} })/ };
"a" =~ $qr;
CODE
            'string eval in a qr// code block sees the qr// lexicals');
    }

    # Other lookups through the running CV. A warning about an
    # undefined value names the variable from the qr//'s pad, and
    # &CORE::shift() picks @_ rather than @ARGV in a qr// at file
    # scope, as a plain shift compiled in the code block does.

    {
        fresh_perl_is(<<'CODE', 'Use of uninitialized value $u in string at - line 2.', {},
use warnings;
my $qr = qr/a(?{ my $u; my $z = "$u" })/;
"a" =~ $qr;
CODE
            'uninitialized warning in a qr// code block names its variable');
    }

    {
        fresh_perl_is(<<'CODE', "core=undef plain=undef", {},
@ARGV = ("argv1", "argv2");
my $qr = qr/a(?{ my $c = &CORE::shift(); my $s = shift;
    print "core=", defined $c ? $c : "undef",
        " plain=", defined $s ? $s : "undef" })/;
"a" =~ $qr;
CODE
            '&CORE::shift() in a file-scope qr// code block shifts @_');
    }

    # A match on a qr// inside one of its own code blocks enters the
    # qr//'s CV again, so each level needs its own pad. A literal code
    # block in such a match still runs in the pad of the level that
    # started the match.

    {
        fresh_perl_is(<<'CODE', "x=d1\nx=d0", {},
our $d = 0; our $qr;
$qr = qr/a(?{ my $x = "d$d"; $d++; "a" =~ $qr if $d < 2; print "x=$x\n" })/;
"a" =~ $qr;
CODE
            'qr// matched inside its own code block keeps each pad');

        fresh_perl_is(<<'CODE', "x=d2\nx=d1\nx=d0", {},
our $d = 0; our $qr;
$qr = qr/a(?{ my $x = "d$d"; $d++; "a" =~ m{$qr} if $d < 3; print "x=$x\n" })/;
"a" =~ $qr;
CODE
            'qr// interpolated inside its own code block, three levels');
    }

    {
        fresh_perl_is(<<'CODE', "lit x=d0\nx=d1\nx=d0", {},
our $d = 0; our $qr;
$qr = qr/a(?{ my $x = "d$d"; $d++;
    "aa" =~ m{a(?{ print "lit x=$x\n" })$qr} if $d < 2;
    print "x=$x\n" })/;
"a" =~ $qr;
CODE
            'literal block and qr// block of the same CV in one match');

        # The qr// block runs first, and backtracking runs the literal
        # block again after it.
        fresh_perl_is(<<'CODE', "x=d1,x=d2,lit x=d0,lit x=d0,x=d0", {},
our $d = 0; our $qr; our @log;
$qr = qr/a(?{ my $x = "d$d"; $d++;
    "aab" =~ m{(?:$qr)+(?{ push @log, "lit x=$x" })ab} if $d == 1;
    push @log, "x=$x" })/;
"a" =~ $qr;
print join(",", @log);
CODE
            'qr// block then literal block of the same CV, with backtracking');
    }

    {
        # An eval from package DB is compiled in the scope of the
        # first caller outside DB, here the qr// code block.
        fresh_perl_is(<<'CODE', "v=V", {},
package DB; sub ev { eval $_[0] }
package main;
my $v = "OUTER";
my $qr = do { my $v = "V"; qr/a(?{ my $z = $v; print "v=", DB::ev('$v') })/ };
"a" =~ $qr;
CODE
            'eval from package DB in a qr// code block sees the qr// lexicals');
    }

    # Ops that look up their own pad names through the running CV

    {
        fresh_perl_is(<<'CODE', "1 2=x;3=y;", {},
use experimental qw(refaliasing declared_refs for_list);
sub f { my @pad1 = (9); my %pad2; "a" =~ $_[0] }
f(qr/a(?{ my $out = "";
    foreach my (\@a, \$s) ([1, 2], \"x", [3], \"y") { $out .= "@a=$s;" }
    print $out })/);
CODE
            'refaliasing foreach over several variables in a qr// code block');
    }

    # A pattern returned by (??{ }) is compiled through a string eval,
    # in the scope of the code block that returned it.

    {
        fresh_perl_is(<<'CODE', "v=V\nv=V", {},
use re 'eval';
my $v = "OUTER";
my $qr = do { my $v = "V"; qr/a(??{ my $z = $v; '(?{ print "v=$v\n" })' })/ };
"a" =~ $qr;
sub f { my $v = "SUB"; "a" =~ $qr }
f();
CODE
            'code block returned by (??{ }) in a qr// sees the qr// lexicals');
    }

    # Open bugs in code blocks. Each is marked TODO until it is fixed.

    {
        # A code block interpolated at run time under use re 'eval' must
        # see the compile-time hints, here the \N{} name lookup.
        use re 'eval';
        use charnames ':full';

        our $gh20950 = "";
        my $block = q<(?{ $gh20950 = "\N{COMMA}" })>;

        local $::TODO = "GH #20950";
        my $ok = eval { "a" =~ /a$block/; 1 };
        ok($ok, 'GH #20950: \N{} in a runtime code block compiles')
            or diag("error: $@");
        is($gh20950, ",", 'GH #20950: \N{} in a runtime code block resolves');
    }

    # The empty pattern reuses the last successful pattern. Literal code
    # blocks are compiled into the pad of the sub, eval or file that
    # holds the pattern, so they cannot run from another scope. A
    # pattern that is still executing cannot be run again either.
    # These used to crash or fail assertions.

    {
        my $other_scope =
            qr/^Can't use the empty pattern to run code blocks from another scope at /;

        fresh_perl_like(<<~'PROG', $other_scope, {}, 'GH #15906: m// in a sub reuses a code block from file scope');
            $_ = "";
            my $test = 1;
            /(?{ "$test\n" })/;
            sub f { m//; }
            f();
            print "survived\n";
            PROG

        fresh_perl_like(<<~'PROG', $other_scope, {}, 'GH #16470: m// in an eval reuses a code block from file scope');
            my $a = "";
            m/(?{"A$a"})/;
            eval "m//";
            print $@;
            PROG

        fresh_perl_like(<<~'PROG', $other_scope, {}, 'GH #16866: // in a sub reuses a code block that calls caller');
            s/((?{caller}))//;
            foreach $_ (0) { foo() }
            sub foo { // }
            print "survived\n";
            PROG

        # Inside a code block the empty pattern reuses the last match
        # from before the running one. Here that is the file-scope
        # pattern, although the empty pattern runs in f().
        fresh_perl_like(<<~'PROG', $other_scope, {}, 'm// in a sub called from a code block reuses a code block from file scope');
            our $x;
            my $t = "T";
            "a" =~ /a(?{ $x = "t=$t" })/;
            $x = "";
            sub f { my ($u, $v) = ("U", "V"); "a" =~ // }
            "x" =~ /x(?{ f() })/;
            print "x=$x\n";
            PROG

        # The running pattern belongs to f, whose frame saved the file
        # scope pattern on entry, so the search for its owner has to go
        # on past f.
        fresh_perl_like(<<~'PROG', $other_scope, {}, 'm// in a sub called from a code block in a sub reuses a code block from file scope');
            my $t = "T";
            "a" =~ /a(?{ $t })/;
            sub g { my ($u, $v) = ("U", "V"); "a" =~ // }
            sub f { "x" =~ /x(?{ g() })/ }
            f();
            print "survived\n";
            PROG

        # The engine calls a user-defined property defined after the
        # pattern was compiled when the match first needs it, before any
        # code block has run.
        fresh_perl_like(<<~'PROG', qr/^(?:Error ")?Can't use the empty pattern to run code blocks from another scope at /, {}, 'm// in a user-defined property reuses a code block from file scope');
            my $t = "T";
            my $re = qr/\p{main::IsLate}(?{ 1 })/;
            "a" =~ /a(?{ $t })/;
            sub IsLate { my ($u, $v) = ("U", "V"); "a" =~ //; return "0061\n" }
            "a" =~ $re;
            print "survived\n";
            PROG

        # The code block from $qr could run anywhere, but the literal one
        # still needs the pad of the file scope.
        fresh_perl_like(<<~'PROG', $other_scope, {}, 'm// in a sub reuses a literal code block next to one from a qr//');
            my $t = 1;
            my $qr = qr/a(?{ 1 })/;
            "xa" =~ /x(?{ $t })$qr/;
            sub g { "xa" =~ // }
            g();
            print "survived\n";
            PROG

        # The same with the literal block after the qr//, whose blocks
        # take the data slots before it.
        fresh_perl_like(<<~'PROG', $other_scope, {}, 'm// in a sub reuses a literal code block after one from a qr//');
            our $x;
            my $t = "T";
            my $qr = qr/a(?{ 1 })/;
            "ax" =~ /${qr}x(?{ $x = "t=$t" })/;
            $x = "";
            sub g { my ($u, $v) = ("U", "V"); "ax" =~ // }
            g();
            print "x=$x\n";
            PROG

        fresh_perl_like(<<~'PROG', $other_scope, {}, 's/// in a sub reuses a code block from file scope');
            my $t = "T";
            $_ = "a";
            /a(?{ $t })/;
            sub f { s//x/ }
            f();
            print "survived $_\n";
            PROG

        # A runtime code block could run anywhere, but the literal one
        # still needs the pad of the file scope.
        fresh_perl_like(<<~'PROG', $other_scope, {}, 'm// in a sub reuses a literal code block next to a runtime one');
            use re 'eval';
            my $t = "T";
            my $code = '(?{ 1 })';
            "xa" =~ /x(?{ $t })a$code/;
            sub g { my ($u, $v) = ("U", "V"); "xa" =~ // }
            g();
            print "survived\n";
            PROG

        # A file run by do has its own pad.
        my $inc = tempfile();
        open my $fh, ">", $inc or die "Can't open $inc: $!";
        print $fh qq{"a" =~ //;\n1;\n};
        close $fh or die "Can't close $inc: $!";
        fresh_perl_like(<<~"PROG", $other_scope, {}, 'm// in a file run by do reuses a code block from the calling file');
            my \$t = "T";
            "a" =~ /a(?{ \$t })/;
            do "./$inc" or print \$@;
            PROG

        # So does a format.
        fresh_perl_like(<<~'PROG', $other_scope, {}, 'm// in a format reuses a code block from file scope');
            my $t = "T";
            "a" =~ /a(?{ $t })/;
            format STDOUT =
            @<<<<<<
            scalar("a" =~ //)
            .
            write;
            print "survived\n";
            PROG
    }

    # goto &g restores the last match from before f was called, so the
    # empty pattern in g does not see f's pattern and its code block
    # does not run.
    fresh_perl_is(<<~'PROG', "n=1 r=1 1=u", {}, 'empty pattern after goto &sub does not reuse the caller\'s code block');
        our $n = 0;
        sub f {
            my $x = 1;
            "ab" =~ /(b)(?{ $n++; $x })/;
            goto &g;
        }
        sub g {
            my ($p, $q) = (7, 8);
            my $r = "zb" =~ //;
            print "n=$n r=$r 1=", (defined $1 ? $1 : "u");
        }
        f();
        PROG

    fresh_perl_is(<<~'PROG', "r=x", {}, 'empty pattern reuses a code block from the same sub');
        our $r;
        sub f {
            my $t = "x";
            "a" =~ /(?{ $r = $t })/;
            $r = "";
            "b" =~ //;
            print "r=$r";
        }
        f();
        PROG

    fresh_perl_is(<<~'PROG', "r=T", {}, 'empty pattern reuses a code block from the same string eval');
        our $r;
        eval q{
            my $t = "T";
            "a" =~ /a(?{ $r = $t })/;
            $r = "";
            "a" =~ //;
            print "r=$r";
        };
        print $@;
        PROG

    fresh_perl_is(<<~'PROG', "r=Y", {}, 'empty pattern in a sub reuses a qr// code block');
        our $r;
        my $qr = do { my $y = "Y"; qr/(?{ $r = $y })/ };
        "a" =~ $qr;
        sub g { "b" =~ // }
        $r = "";
        g();
        print "r=$r";
        PROG

    # The empty pattern runs in a code block of a pattern matched in the
    # same sub, so the reused code block is in the right pad.
    fresh_perl_is(<<~'PROG', "r=T", {}, 'empty pattern in a code block reuses a code block from the same sub');
        our $r;
        sub f {
            my $t = "T";
            "a" =~ /a(?{ $r = $t })/;
            $r = "";
            "x" =~ /x(?{ "a" =~ m## })/;
            print "r=$r";
        }
        f();
        PROG

    # A code block from a qr// keeps its own CV when the qr// is
    # interpolated into a larger pattern.
    fresh_perl_is(<<~'PROG', "ok", {}, 'empty pattern in a sub reuses a pattern with an interpolated qr// code block');
        my $qr = qr/a(?{ 1 })/;
        "xa" =~ /x$qr/;
        sub g { "xa" =~ // }
        print g() ? "ok" : "no";
        PROG

    # Closures of the same sub have pads with the same layout, so the
    # code block runs with the variables of the closure that reuses it.
    fresh_perl_is(<<~'PROG', "v=1\nv=2\n", {}, 'empty pattern in one closure reuses a code block from another');
        my @c;
        for my $v (1, 2) {
            push @c, sub {
                if ($_[0]) {
                    "a" =~ /(?{ print "v=$v\n" })/;
                    $c[1]->(0);
                }
                else {
                    "b" =~ //;
                }
            };
        }
        $c[0]->(1);
        PROG

    # Each call of a recursive sub matched the same op, so the code block
    # belongs to the sub that runs the empty pattern.
    fresh_perl_is(<<~'PROG', "d=0: match\nd=1: match\n", {}, 'empty pattern in a recursive sub after each call matched');
        sub r {
            my $d = shift;
            "a" =~ /(?{ $d })/;
            r($d - 1) if $d;
            print "d=$d: ", ("b" =~ // ? "match" : "no"), "\n";
        }
        r(1);
        PROG

    # The pattern is still running in the outer call, but the empty
    # pattern is not inside its code block.
    fresh_perl_is(<<~'PROG', "d=0: match\nd=0: match\nd=1: match\n", {}, 'empty pattern in a sub called from a code block of the same pattern');
        sub f {
            my $d = shift;
            "a" =~ /a(?{ f(0) if $d })/;
            print "d=$d: ", ("a" =~ // ? "match" : "no"), "\n";
        }
        f(1);
        PROG

    SKIP: {
        skip_without_dynamic_extension('re', 1);
        my $trace = runperl(stderr => 1, prog => <<~'PROG');
            use re Debug => qw(STACK);
            sub nested_match {
                my ($subject) = @_;
                return $subject =~ /\A(?&A)\z
                    (?(DEFINE)(?<A>a(?{ die q{inner mismatch} unless nested_match(q{b}) })(?&A)|b))
                /x;
            }
            print qq{matched\n} if nested_match(q{ab});
            PROG
        my @ranges = $trace =~ /\bGOSUB: GOSUB1\b[^\n]*recurse_locinput = (\S+?)\.\.(\S+)/g;
        ok($trace =~ /^matched$/m && @ranges == 6
           && $ranges[4] eq $ranges[0] && $ranges[4] ne $ranges[5],
           'a nested match keeps the older open call in the outer range')
            or diag($trace);
    }

    # A match started inside a code block has the running pattern's
    # stand-in as its last match, so an empty pattern in its own code
    # block would rerun it.
    fresh_perl_like(<<~'PROG', qr/^Infinite recursion via empty pattern at /, {}, 'empty pattern in a code block of a match started in a code block');
        "x" =~ /x(?{ "y" =~ m{y(?{ "z" =~ m@@ })} })/;
        print "survived\n";
        PROG

    # The code block of a pattern run by (??{}) is entered after the
    # (??{}) block has run, so its last match is the stand-in for the
    # running pattern rather than the outer s///g op.
    fresh_perl_like(<<~'PROG', qr/^Infinite recursion via empty pattern at /, {}, 's{}{} in a code block of a pattern run by (??{}) inside s///g');
        $_ = "aa";
        my $q = qr/(?{ s{}{x} })/;
        s{ x | (??{ $q }) }{}gx;
        print "survived\n";
        PROG

    {
        my $running =
            qr/^Can't use the empty pattern to rerun a pattern that is still running at /;

        # A number would also do, but the inner s{}{x} then frees the
        # string the outer match is reading (GH #15811).
        fresh_perl_like(<<~'PROG', $running, {}, 'GH #16876: s{}{} in a code block of s///g on undef');
            my $x;
            $x =~ s{ x | (?{ s{}{x} }) }{}gx;
            print "survived\n";
            PROG

        fresh_perl_like(<<~'PROG', $running, {}, 'GH #16876: s{}{} in a code block of s///g on $_');
            $_ = "a";
            s{ x | (?{ s{}{x} }) }{}gx;
            print "survived\n";
            PROG

        fresh_perl_like(<<~'PROG', $running, {}, 'm{} in a code block of list m//g after its first match');
            $_ = "ab";
            my @m = /(?{ m{} if pos() == 1 })(.)/g;
            print "survived\n";
            PROG

        # The last match before the second pass is the same op, which is
        # running when its code block reaches the empty pattern.
        fresh_perl_like(<<~'PROG', $running, {}, 'm## in a code block of a pattern that matched on the previous pass');
            my $n = 0;
            for my $i (1 .. 2) {
                "a" =~ m{a(?{ "a" =~ m## if $i == 2 && !$n++ })};
            }
            print "survived\n";
            PROG

        # The (??{}) pattern has finished before the later code block
        # runs, so the empty pattern would rerun the s///g pattern.
        fresh_perl_like(<<~'PROG', $running, {}, 's{}{} in a code block after a (??{}) in s///g');
            $_ = "aa";
            s{ x | (??{ "" })(?{ s{}{x} }) }{}gx;
            print "survived\n";
            PROG
    }

    # Inside a code block the empty pattern reuses the last match from
    # before the running pattern started, here /q/, unless an earlier
    # code block of the running pattern made a match. An earlier code
    # block that made no match must leave that alone. Reusing /q/ gives
    # "1,", since "z" does not match it.

    {
        our $er;

        "q" =~ /q/;
        $er = eval {
            "a" =~ /(?{ 1 })a(?{ $er = ("q" =~ m{}) . "," . ("z" =~ m{}) })/;
            $er;
        } // $@;
        is($er, "1,", 'm{} in a code block after an earlier code block');

        "q" =~ /q/;
        $er = eval {
            "a" =~ /(?{ 1 })(?{ 2 })a(?{ $er = ("q" =~ m{}) . "," . ("z" =~ m{}) })/;
            $er;
        } // $@;
        is($er, "1,", 'm{} in a code block after two earlier code blocks');

        "q" =~ /q/;
        $er = eval {
            my ($s, $t) = ("q", "z");
            "a" =~ /(?{ 1 })a(?{ $s =~ s{}{x}; $t =~ s{}{x}; $er = "$s,$t" })/;
            $er;
        } // $@;
        is($er, "x,z", 's{}{} in a code block after an earlier code block');

        "q" =~ /q/;
        $er = eval {
            "a" =~ /a(??{ "b" })|a(?{ $er = ("q" =~ m{}) . "," . ("z" =~ m{}) })/;
            $er;
        } // $@;
        is($er, "1,", 'm{} in a code block after a (??{}) in a failed branch');

        # The failed match has a code block of its own, so it runs as a
        # match started inside a code block.
        "q" =~ /q/;
        $er = eval {
            "a" =~ /(?{ "zqzq" =~ m{z(?{ 1 })(?!q)} })a(?{ $er = ("q" =~ m{}) . "," . ("z" =~ m{}) })/;
            $er;
        } // $@;
        is($er, "1,", 'm{} in a code block after a failed match with a code block');

        "q" =~ /q/;
        $er = eval {
            use re 'eval';
            my $inner = '(?{ $er = ("q" =~ m{}) . "," . ("z" =~ m{}) })b';
            "ab" =~ /a(??{ $inner })/;
            $er;
        } // $@;
        is($er, "1,", 'm{} in a code block of a pattern returned by (??{})');
    }

    {
        our $er;

        # A match made in an earlier code block is the last match.
        "q" =~ /q/;
        $er = eval {
            "a" =~ /(?{ "z" =~ m{z} })a(?{ $er = ("q" =~ m{}) . "," . ("z" =~ m{}) })/;
            $er;
        } // $@;
        is($er, ",1", 'm{} in a code block after a match in an earlier code block');

        # split treats an empty pattern as splitting into characters.
        "q" =~ /q/;
        $er = eval {
            "a" =~ /(?{ 1 })a(?{ $er = join ",", split m{}, "zq" })/;
            $er;
        } // $@;
        is($er, "z,q", 'split m{} in a code block after an earlier code block');
    }

    # A runtime code block is compiled into a CV of its own, so the empty
    # pattern can reuse it from anywhere.
    fresh_perl_is(<<~'PROG', "ok 1", {}, 'empty pattern in a sub reuses a runtime code block');
        use re 'eval';
        our $t;
        my $code = '(?{ $t++ })';
        "xa" =~ /a$code/;
        sub f { "ya" =~ // }
        $t = 0;
        print f() ? "ok" : "no", " $t";
        PROG

    # Crashes, assertion failures and panics, each run in its own perl.

    {
        # The empty pattern used to run these code blocks with the pad of
        # the sub or eval that reused them. It now dies instead.
        runs_without_crash(<<~'PROG', 'GH #15906: m// in another sub reuses a pattern with a code block');
            $_ = "";
            my $test = 1;
            /(?{ "$test\n" })/;
            sub f { m//; }
            f();
            PROG

        runs_without_crash(<<~'PROG', 'GH #16470: m// in an eval reuses a pattern with a code block');
            my $a = "";
            m/(?{"A$a"})/;
            eval "m//";
            PROG

        runs_without_crash(<<~'PROG', 'GH #16866: // in a sub reuses a pattern whose code block calls caller');
            s/((?{caller}))//;
            foreach $_ (0) { foo() }
            sub foo { // }
            PROG
    }

    {
        # A run-time qr// with literal code blocks evaluates its
        # interpolated expressions inside a hidden sub. Leaving that sub
        # with return or goto &sub would hand the regex compiler an
        # arbitrary list in place of the pattern's parts.
        my $err = qr/^Can't "return" out of an interpolation in a qr\/\/ with code blocks at - line 1\.$/;

        fresh_perl_like(<<~'PROG', $err, {}, 'GH #15841: return in an interpolation of a qr// with a code block');
            qr!@{return%0}0[(?{!;
            print "not reached\n";
            PROG

        fresh_perl_like(<<~'PROG', $err, {}, 'GH #15841: return a scalar in an interpolation of a qr// with a code block');
            sub f { qr/0(?{})${return ""}/ } f();
            print "not reached\n";
            PROG

        fresh_perl_like(<<~'PROG', qr/^Can't "goto &sub" out of an interpolation in a qr\/\/ with code blocks at - line 1\.$/, {}, 'GH #15841: goto &sub in an interpolation of a qr// with a code block');
            sub g { ("a", "b") } sub f { qr/(?{})@{[ goto &g ]}x/ } f();
            print "not reached\n";
            PROG

        # Taint checking and /o add ops around the pattern's parts.
        # The hidden sub must still be recognised.
        SKIP: {
            skip "No taint support", 1
              if exists $Config{taint_support} && !$Config{taint_support};

            fresh_perl_like(<<~'PROG', $err, { switches => ['-T'] }, 'GH #15841: return in an interpolation of a qr// under taint checks');
                sub f { qr/0(?{})${return ""}/ } f();
                print "not reached\n";
                PROG
        }

        fresh_perl_like(<<~'PROG', $err, {}, 'GH #15841: return in an interpolation of a qr//o with a code block');
            sub f { qr/0(?{})${return ""}/o } f();
            print "not reached\n";
            PROG

        # A return from inside a loop must unwind the loop as well.
        fresh_perl_like(<<~'PROG', $err, {}, 'GH #15841: return from a loop in an interpolation of a qr// with a code block');
            sub f { my $r = qr/(?{})@{[ do { for (1) { return 7 } } ]}/; 9 } f();
            print "not reached\n";
            PROG

        fresh_perl_is(<<~'PROG', "5", {}, 'GH #15841: return in an interpolation of m// with a code block leaves the sub');
            sub f { "a" =~ /@{[ return 5 ]}(?{})/ } print f(), "\n";
            PROG

        fresh_perl_is(<<~'PROG', "5", {}, 'GH #15841: return in an interpolation of a qr// without code blocks leaves the sub');
            sub f { my $r = qr/@{[ return 5 ]}/; 9 } print f(), "\n";
            PROG

        fresh_perl_is(<<~'PROG', "ok", {}, 'GH #15841: last in an interpolation of a qr// with a code block leaves the loop');
            for (1) { qr/@{[ last ]}(?{})/; print "not reached\n" }
            print "ok\n";
            PROG

        fresh_perl_is(<<~'PROG', "(?^:xyz(?{}))", {}, 'GH #15841: return from a nested sub or eval in an interpolation of a qr//');
            sub f { qr/x@{[ sub { return "y" }->() ]}@{[ eval { return "z" } ]}(?{})/ }
            print f(), "\n";
            PROG

        fresh_perl_is(<<~'PROG', "ok", {}, 'GH #15841: goto LABEL in an interpolation of a qr// with a code block');
            qr/@{[ goto OUT ]}(?{})/;
            print "not reached\n";
            OUT: print "ok\n";
            PROG

        # A return in a defer block is refused at compile time, with the
        # error for defer blocks.
        fresh_perl_like(<<~'PROG', qr/^Can't "return" out of a "defer" block/, {}, 'GH #15841: return in a defer block in an interpolation of a qr//');
            use feature "defer"; no warnings;
            sub f { qr/0(?{})@{[ do { defer { return 1 } 1 } ]}/ } f();
            print "not reached\n";
            PROG
    }

    {
        # The same under the debugger, whose DB::sub must not be taken
        # for the hidden sub. Each program sets up its own DB::sub on its
        # first line, as a change to %ENV in a thread does not reach the
        # environment of a child process.
        my $db = 'BEGIN { package DB; sub sub { goto &$DB::sub } } ';
        my $opts = { switches => ['-Ilib', '-d:switchd_empty'] };

        fresh_perl_is($db . <<~'PROG', "(?^:a(?{}))", $opts, 'GH #15841: a qr// with a code block under a DB::sub that uses goto');
            my $x = "a";
            print qr/$x(?{})/, "\n";
            PROG

        fresh_perl_like($db . <<~'PROG', qr/^Can't "return" out of an interpolation in a qr\/\/ with code blocks at - line 1\.$/, $opts, 'GH #15841: return in an interpolation of a qr// under DB::sub');
            sub f { qr/0(?{})${return ""}/ } f();
            print "not reached\n";
            PROG

        fresh_perl_like($db . <<~'PROG', qr/^Can't "goto &sub" out of an interpolation in a qr\/\/ with code blocks at - line 1\.$/, $opts, 'GH #15841: goto &sub in an interpolation of a qr// under DB::sub');
            sub g { ("a", "b") } sub f { qr/(?{})@{[ goto &g ]}x/ } f();
            print "not reached\n";
            PROG
    }

    {
        # The hidden sub is not called through DB::sub at all.
        my $db = 'BEGIN { package DB; sub sub { $DB::calls++; &$DB::sub } } ';
        my $opts = { switches => ['-Ilib', '-d:switchd_empty'] };

        fresh_perl_is($db . <<~'PROG', "0", $opts, 'GH #15841: DB::sub does not see the hidden sub of a qr//');
            my $x = "a";
            my $before = $DB::calls;
            my @r = (qr/$x(?{})/, qr/x$x(?{})/);
            print $DB::calls - $before, "\n";
            PROG
    }

    {
        # A code block that declares a lexical sub starts with the ops
        # that introduce the sub, wherever the declaration appears, not
        # with a nextstate.

        fresh_perl_is(<<~'PROG', "ok", {}, 'GH #16867: a code block that declares a lexical sub');
            s((?{my sub f})())00;
            print "ok\n";
            PROG

        fresh_perl_is(<<~'PROG', "42", {}, 'GH #16867: a code block runs on after declaring a lexical sub');
            "a" =~ /(?{ my sub f { 1 } $r = 42 })a/;
            print "$r\n";
            PROG

        fresh_perl_is(<<~'PROG', "match", {}, 'GH #16867: a lexical sub in (??{}) and in a condition');
            print "ab" =~ /^(?(?{ my sub g; 1 })a|x)(??{ my sub f { 1 } "b" })$/
                ? "match\n" : "no match\n";
            PROG

        fresh_perl_is(<<~'PROG', "w at - line 3.", {}, 'GH #16867: a warning after a lexical sub reports its own line');
            "a" =~ /(?{
                my sub f { 1 }
                warn "w";
            })/;
            PROG

        fresh_perl_is(<<~'PROG', "ok", {}, 'GH #16867: a lexical sub declared after another statement');
            "a" =~ /(?{ 1; my sub f { 1 } })a/ and print "ok\n";
            PROG

        fresh_perl_is(<<~'PROG', "42", {}, 'GH #16867: a code block that declares two lexical subs');
            "a" =~ /(?{ my sub f { 1 } my sub g { 2 } $r = 42 })a/;
            print "$r\n";
            PROG

        # Calling the sub from this block is GH #25240, tested below.
        # Here it only has to run without crashing.
        fresh_perl_is(<<~'PROG', "ok", {}, 'GH #16867: a lexical sub in a code block compiled at run time');
            use re "eval";
            my $c = q{(?{ my sub f { 1 } f() })};
            eval { "a" =~ /a$c/ };
            print "ok\n";
            PROG
    }

    {
        # A code block that holds nothing but the declaration of a
        # lexical sub is a SCOPE rather than a LEAVE, and starts with
        # the ops that introduce the sub. A qr// code block must skip
        # them, as find_runcv() does not return the qr//'s CV.

        fresh_perl_is(<<~'PROG', "ok", {}, 'GH #16867: a qr// code block that only declares a lexical sub');
            my $r = qr/a(?{ my sub f { 1 } })/;
            "a" =~ $r and print "ok\n";
            PROG

        fresh_perl_is(<<~'PROG', "ok", {}, 'GH #16867: a code block compiled at run time that only declares a lexical sub');
            use re "eval";
            my $c = q{(?{ my sub f { 1 } })};
            "a" =~ /a$c/ and print "ok\n";
            PROG
    }

    {
        # A lexical sub declared in a code block can be called from it.
        fresh_perl_is(<<~'PROG', "called", {}, 'GH #25239: call a lexical sub declared in a code block');
            "a" =~ /a(?{ my sub f { "called" } print f(), "\n" })/;
            PROG

        fresh_perl_is(<<~'PROG', "closed z", {}, 'GH #25239: a lexical sub in a code block closes over lexicals');
            my $y = "closed";
            "a" =~ /a(?{ my $z = "z"; my sub f { "$y $z" } print f(), "\n" })/;
            PROG
    }

    {
        # The same in a qr//, whose code blocks run in the qr//'s own
        # CV, and in a code block compiled at run time, which is
        # compiled as a qr//. find_runcv() does not return that CV,
        # so the ops that introduce the sub are still skipped.
        local $::TODO = "GH #25240";

        fresh_perl_is(<<~'PROG', "called", {}, 'GH #25239: call a lexical sub declared in a code block of a qr//');
            my $x = "a";
            my $r = qr/$x(?{ my sub f { "called" } print f(), "\n" })/;
            "a" =~ $r;
            PROG

        fresh_perl_is(<<~'PROG', "called", {}, 'GH #25239: call a lexical sub declared in a code block of a literal qr//');
            my $r = qr/a(?{ my sub f { "called" } print f(), "\n" })/;
            "a" =~ $r;
            PROG

        fresh_perl_is(<<~'PROG', "called", {}, 'GH #25239: call a lexical sub declared in a code block compiled at run time');
            use re "eval";
            my $c = q{(?{ my sub f { "called" } print f(), "\n" })};
            "a" =~ /a$c/;
            PROG
    }

    {
        # A qr// object can be assigned to, which turns it into a plain
        # scalar. Neither the code blocks borrowed from it nor a running
        # (??{}) match may depend on it staying a regexp.

        fresh_perl_is(<<~'PROG', "ok", {}, 'GH #16878: (??{}) assigns a new qr// through the REGEXP of another');
            $t = qr{(?{ })};
            /(??{ $$t = qr{$t-} })/;
            print "ok\n";
            PROG

        fresh_perl_is(<<~'PROG', "match 1", {}, 'GH #16878: assign to a qr// whose code block another pattern uses');
            $t = qr{(?{ $x++ })};
            $q = qr{$t-};
            $$t = 1;
            print "-" =~ $q ? "match $x\n" : "no match\n";
            PROG

        fresh_perl_is(<<~'PROG', "match 1", {}, 'GH #16878: undef a qr// whose code block is used by a nested pattern');
            $t = qr{(?{ $x++ })};
            $q = qr{$t-};
            undef $$t;
            $z = qr{$q=};
            print "-=" =~ $z ? "match $x\n" : "no match\n";
            PROG

        fresh_perl_is(<<~'PROG', "1 2", {}, 'GH #16878: borrowed code blocks keep their closures');
            my @r;
            for my $i (1, 2) {
                my $t = qr{(?{ push @r, $i })};
                my $q = qr{x$t};
                $$t = 0;
                "x" =~ $q;
            }
            print "@r\n";
            PROG

        fresh_perl_is(<<~'PROG', "match", {}, 'GH #16878: assign to the qr// that (??{}) returned while it matches');
            $t = qr{a};
            print "a" =~ /(??{ $t })(?{ $$t = 2 })/ ? "match\n" : "no match\n";
            PROG

        fresh_perl_is(<<~'PROG', "match", {}, 'GH #16878: assign to the qr// that a qr overload in (??{}) returned');
            package O { use overload qr => sub { $main::t } }
            $t = qr{a};
            $o = bless [], "O";
            print "a" =~ /(??{ $o })(?{ $$t = 2 })/ ? "match\n" : "no match\n";
            PROG
    }

    # These only fail an assertion, and a perl built without DEBUGGING
    # runs them silently. Skip them there so they cannot pass by accident.

    SKIP: {
        skip "assertion failures need a DEBUGGING perl", 2
            unless $Config{ccflags} =~ /(?<!\S)-DDEBUGGING(?!\S)/;

        runs_without_crash(<<~'PROG', 'GH #16876: empty-pattern s/// in a code block of s///g on a number');
            $x = 0;
            $x =~ s{ x | (?{ s{}{x} }) }{}gx;
            PROG

        runs_without_crash(<<~'PROG', 'GH #15051: qr// with a code block and a slice of @0');
            qr/(?{})@0{()}@0/;
            PROG
    }

    {
        # A quantifier with min > max never enters what it applies to.
        no warnings 'regexp';
        my $ran = 0;
        ok("a" =~ /(?:(a)(?{ $ran++ })){3,1}|a/, 'code block in {3,1}');
        ok("a" =~ /(?:(a)(?{ $ran++ })){3,1}?|a/, 'code block in {3,1}?');
        ok("a" =~ /(?:(a)(??{ $ran++; "" })){3,1}+|a/, 'code block in {3,1}+');
        is($ran, 0, 'none of them ran');
    }

    {
        # An optimistic code block in a pattern built at run time is
        # compiled like an ordinary one, and needs "use re 'eval'" too.
        fresh_perl_is(<<~'PROG', "ab 1", {}, 'optimistic code block in a run-time pattern');
            use re 'eval';
            my $n = 0;
            my $pat = 'a(*{ $n++ })b';
            print "zabz" =~ /$pat/ ? "$& $n" : "no match";
            PROG

        fresh_perl_is(<<~'PROG', "x 111", {}, 'literal and run-time optimistic code blocks together');
            use re 'eval';
            our $n = 1;
            my $pat = 'x(*{ $n += 10 })';
            print "zx" =~ /a?$pat(*{ $n += 100 })/ ? "$& $n" : "no match";
            PROG

        fresh_perl_like(<<~'PROG', qr/^Eval-group not allowed at runtime/, {},
            my $pat = 'a(*{ print "ran" })b';
            "ab" =~ /$pat/;
            PROG
            'optimistic code block in a run-time pattern needs use re eval');
    }

    {
        # (**{ ... }) is a postponed pattern whose code is optimistic.
        # It has to match exactly what (??{ ... }) matches. How often
        # the code runs is unspecified, and it can be more often than for
        # (??{ ... }), so these do not look at that.
        our $inner;
        $inner = qr/b+/;
        our $nested;
        $nested = '<(\w+)>(?:[^<>]|$$nested)*</\1>';
        my @tests = (
            # pattern with %s for the block opener, subject
            [ 'a(%s{ $inner })c',               'xabbc' ],
            [ 'a(%s{ "b+" })c',                 'xabbc' ],
            [ 'a(%s{ "z" })c',                  'xabbc' ],
            [ 'a(%s{ "" })',                    'ba' ],
            [ '^(?:a+)+(%s{ "" })[bc]$',        'aaaaaaaa' ],
            [ '^(a+)+(%s{ "" })[bc]$',          'aaaaaab' ],
            [ 'a+(%s{ "" })\d',                 'aaaac aa7' ],
            [ '.*(%s{ "b" })c',                 "ab\nabc" ],
            [ '\d+abc(%s{ "" })def',            '12abcdxx 3abcdeq' ],
            [ '\d+abc(%s{ "x?" })def',          '12abcxdef' ],
            [ '.?a(%s{ "(*SKIP)" })b',          'aaabc' ],
            [ 'ab(%s{ "(*COMMIT)" })x|\w',      'abc' ],
            [ '(a|b)(%s{ $1 eq "a" ? "x" : "y" })', 'bxay' ],
            [ '(?:a(%s{ "b" }))+c',             'ababac ababc' ],
            # A later start gives the group another value for the code.
            [ '(.*)(%s{ quotemeta $1 })$',      'xaa' ],
            [ '(?<p>.*)(%s{ quotemeta $+{p} })$', 'xaa' ],
            [ '(?:(.*))(%s{ quotemeta $1 })$',  "ab\nxaa" ],
            [ '((?s:.)*)(%s{ quotemeta $1 })$', "ab\nxaa" ],
            [ '(\w+)(%s{ quotemeta $1 })$',     'xaa' ],
            [ '(?:(\w+))b?(%s{ quotemeta $1 })', 'xabab' ],
            # So can the way that a nested repeat divides the text.
            [ '([ab]+)+(%s{ quotemeta $1 })$',  'baa' ],
            [ '(%s{ "(?:foo|bar)" })baz',       'foobar barbaz' ],
            [ '\A(?:(%s{ "a" })|b)*\z',         'abba' ],
            [ '(%s{ $nested })',                '<a>x<b>y</b></a>' ],
            [ '(?i)A(%s{ "B" })',               'xab' ],
            [ 'x(%s{ "\x{100}+" })y',          "x\x{100}\x{100}y" ],
        );
        for my $test (@tests) {
            my ($template, $subject) = @$test;
            my @result;
            for my $opener ('??', '**') {
                my $re = eval 'qr/' . sprintf($template, $opener) . '/';
                die $@ unless $re;
                my @all;
                while ($subject =~ /$re/g) {
                    push @all, join ':', "$-[0]-$+[0]",
                        map { defined $-[$_] ? "$-[$_]-$+[$_]" : 'u' } 1 .. $#+;
                }
                push @result, "@all";
            }
            my $name = sprintf $template, '**';
            is($result[1], $result[0], "/$name/ matches like (??{ ... })");
        }

        # It is recognised in a run-time pattern, with the usual rule.
        fresh_perl_is(<<~'PROG', "abc", {}, 'optimistic postponed pattern in a run-time pattern');
            use re 'eval';
            my $pat = 'a(**{ "b" })c';
            print "zabcz" =~ /$pat/ ? $& : "no match";
            PROG

        fresh_perl_like(<<~'PROG', qr/^Eval-group not allowed at runtime/, {},
            my $pat = 'a(**{ print "ran"; "b" })c';
            "abc" =~ /$pat/;
            PROG
            'optimistic postponed pattern in a run-time pattern needs use re eval');

        # It is not a condition, any more than (??{ ... }) is.
        eval 'qr/(?(**{ 1 })a|b)/';
        like($@, qr/Unknown switch condition/, '(**{ ... }) is not a condition');
    }

    {
        # An optimistic block as a condition can read $1 too.
        for my $opener ('?', '*') {
            use re 'eval';
            for my $lead ('(\w+)', '(.*)', '(?:(\w+))', '((?s:.)*)', '([xa]+)+') {
                my $pat = sprintf '%s(?(%s{ $1 eq "a" })$|z)', $lead, $opener;
                is("xaa" =~ /$pat/ ? $1 : 'no match', 'a', "'xaa' =~ /$pat/");
            }
        }
    }

    {
        # A count means that the body is written that many times, also when
        # it can only match the empty string. Without a maximum the repeat
        # ends after an iteration that takes no text.
        no warnings 'regexp';
        use re 'eval';
        our $n;
        for my $test (
            [ '(?{ $n++ }){3}',                               3 ],
            [ '(?{ $n++ }){2,}',                              2 ],
            [ '(?{ $n++ })*',                                 1 ],
            [ '((?{ $n++ })){3}',                             3 ],
            [ '(?:(?{ $n++ }))*',                             1 ],
            [ '(?:(?{ $n++ })){0}',                           0 ],
            [ '(?:(?=a)(?{ $n++ })){3}a',                     3 ],
            [ '(?:(?{ $n++ })|(?!)){3}a',                     3 ],
            [ '(?:(?(?{ $n++ })|)){3}a',                      3 ],
            [ '(?:(?{ $n++ }){3}){3}a',                       9 ],
            [ '(?:x{0}(?{ $n++ })){3}a',                      3 ],

            # The same in a lookaround, or beside a DEFINE or a {0}
            [ '(?=(?{ $n++ })){3}a',                          3 ],
            [ '(?=(?1)){3}a(?(DEFINE)(a(?{ $n++ })))',        3 ],
            [ '(?!(?1)){3}a(?(DEFINE)((?{ $n++ })(*FAIL)))',  3 ],
            [ '(?=(??{ $n++; "a" })){3}a',                    3 ],
            [ '(?:(?(DEFINE)(b))(?{ $n++ })){3}a',            3 ],
            [ '(?:(?1){0}(?{ $n++ })){3}a(?(DEFINE)(x))',     3 ],

            # These can match text, or their width is not known until
            # the match
            [ '(?:(?{ $n++ })|x){3}',                         3 ],
            [ '(?:a??(?{ $n++ })){3}',                        3 ],
            [ '(?1){3}a(?(DEFINE)((?=a)(?{ $n++ })))',        3 ],
            [ '()(?:\1(?{ $n++ })){3}a',                      3 ],
            [ '(??{ $n++; "" }){3}a',                         3 ],
        ) {
            my ($pat, $runs) = @$test;
            $n = 0;
            ok("a" =~ /$pat/, "/$pat/ matches");
            is($n, $runs, "/$pat/ runs its code block this often: $runs");
        }
    }

    {
        # The pattern that a postponed block returns is matched as (?:...)
        # is. Each entry has a template with %s for the block opener, the
        # subject, and the expected offsets of $&.
        for my $test (
            # A (*THEN) in it goes to its own alternation.
            [ '(%s{ "a(*THEN)x|ab" })',              'ab',  '0-2' ],
            [ '(%s{ "[a](*THEN)x|ab" })',            'ab',  '0-2' ],
            [ '(%s{ qr/a(*THEN)x|ab/ })',            'ab',  '0-2' ],
            [ '^a(%s{ "[bx](*THEN)c|b" })$',         'ab',  '0-2' ],
            [ '^(%s{ q((??{ "a(*THEN)x|ab" })) })$', 'ab',  '0-2' ],
            [ '(%s{ "a(*THEN)x|ab" })|z(*THEN)y',    'ab',  '0-2' ],
            [ '^(?:(%s{ "a(*THEN)x|ab" })c|a)',      'abd', '0-1' ],

            # The other verbs in it act on the whole match, but (*ACCEPT)
            # ends the returned pattern only.
            [ 'a(%s{ "a(*COMMIT)b" })|aac',          'aac', 'no match' ],
            [ 'a(%s{ "a(*PRUNE)b" })|aac',           'aac', 'no match' ],
            [ 'a(%s{ "a(*SKIP)b" })|aac|c',          'aac', '2-3' ],
            [ '(%s{ "a(*ACCEPT)x" })bc',             'abc', '0-3' ],
            [ '(%s{ "a(*ACCEPT)x" })c|b',            'abc', '1-2' ],

            # A \K in it moves the start of the match, unless it is undone
            # by backtracking or was reached in a lookaround.
            [ 'x(%s{ q(a\Kb) })',                    'xab', '2-3' ],
            [ 'x(%s{ qr/a\Kb/ })',                   'xab', '2-3' ],
            [ 'x(%s{ q((??{ q(a\Kb) })) })',         'xab', '2-3' ],
            [ 'x(?:(%s{ q(a\K) }))+b',               'xaab', '3-4' ],
            [ 'x(?:(%s{ q(a\K) }))+ab',              'xaab', '2-4' ],
            [ 'x(?>(%s{ q(a\Kb) }))',                'xab', '2-3' ],
            [ 'x(%s{ q(a\Kb) })z|xab',               'xab', '0-3' ],
            [ 'x(?:(%s{ q(a\Kb) })z|ab)',            'xab', '0-3' ],
            [ 'x(?>(%s{ q(a\Kb) }))z|xab',           'xab', '0-3' ],
            [ 'x(?:(%s{ q(a\K(*THEN)z|ab) }))',      'xab', '0-3' ],
            [ 'x(?=(%s{ q(a\Kb) }))ab',              'xab', '0-3' ],
            [ 'x(?!(%s{ q(a\Kc) }))ab',              'xab', '0-3' ],
            [ 'x(?(?=(%s{ q(a\Kb) }))ab|z)',         'xab', '0-3' ],
        ) {
            my ($template, $subject, $want) = @$test;
            for my $opener ('??', '**') {
                use re 'eval';
                my $pat = sprintf $template, $opener;
                my $got = $subject =~ /$pat/ ? "$-[0]-$+[0]" : "no match";
                is($got, $want, "'$subject' =~ /$pat/");
            }
        }

        # A verb that it returns acts on the loop around it
        for my $test (
            [ '(?:(?=(%s{ "(*PRUNE)a" }))\w)+',      'ab',  'no match' ],
            [ '(?:(?=(%s{ "(*COMMIT)a" }))\w)+?b',   'aab', '0-3' ],
        ) {
            my ($template, $subject, $want) = @$test;
            for my $opener ('??', '**') {
                use re 'eval';
                my $pat = sprintf $template, $opener;
                my $got = $subject =~ /$pat/ ? "$-[0]-$+[0]" : "no match";
                is($got, $want, "'$subject' =~ /$pat/");
            }
        }

        # A start that cannot match may be skipped, and then a (**{ ... })
        # there never runs and the verb it would have returned cuts nothing.
        # So the optimistic form may match where the strict one does not,
        # and either answer is right for it.
        for my $test (
            [ 'b|(?=(%s{ "(*COMMIT)" })c)c', 'xc',    '1-2' ],
            [ '(?=(%s{ "(*COMMIT)" })c)c|b', 'xc xb', '1-2' ],
        ) {
            my ($template, $subject, $skipped) = @$test;
            use re 'eval';

            my $strict = sprintf $template, '??';
            is($subject =~ /$strict/ ? "$-[0]-$+[0]" : "no match", "no match",
               "'$subject' =~ /$strict/");

            my $optimistic = sprintf $template, '**';
            my $got = $subject =~ /$optimistic/ ? "$-[0]-$+[0]" : "no match";
            like($got, qr/\A(?:no match|\Q$skipped\E)\z/,
                 "'$subject' =~ /$optimistic/ gives one of the two answers");
        }

        # A match that cannot succeed need not be tried at all, and then no
        # block in it runs. The subject has no ";", so this can never match.
        # Parts of an attempt that is made are not skipped; the attempt as
        # a whole may be. The assertions of a test must not sit in such a
        # block.
        {
            my $n = 0;
            ok("aa" !~ /\A(?&x)\Z(?{ $n++ })(?(DEFINE)(?<x>a+));/,
               "no match without the text the pattern needs");
            like($n, qr/\A[01]\z/,
                 "the block ran in one attempt or in none");

            use re "nurex";
            $n = 0;
            ok("aa" !~ /\A(?&x)\Z(?{ $n++ })(?(DEFINE)(?<x>a+));/,
               "no match without the needed text under nurex");
            is($n, 0, "nurex makes no attempt, so the block does not run");
        }

        for my $opener ('??', '**') {
            my $pat = "(?<=($opener" . "{ 'a' }))b";
            use re 'eval';
            is(eval { qr/$pat/ }, undef, "/$pat/ is refused");
            like($@, qr/^Lookbehind longer than 255 not implemented/,
                 '... as its length is not known');
        }

        {
            use re 'eval';
            my $body = 'a|(??{ $main::inner })b';
            local $main::make = sub {
                my $n = shift;
                return qr/a|(??{ $n && $main::inner })b/;
            };
            for my $case (
                [ 'string', 'ab', 'a|(??{ $main::outer })b', undef ],
                [ 'different return sites', 'ab', $body, $body ],
                [ 'compiled pattern', 'ab', qr/a|(??{ $main::inner })b/,
                  qr/a|(??{ $main::inner })b/ ],
                [ 'string and compiled pattern', 'ab', $body,
                  qr/a|(??{ $main::inner })b/ ],
                [ 'modifier group', 'abb', 'a|(?i:(??{ $main::inner })b)',
                  'a|(?i:(??{ $main::inner })b)' ],
                [ 'negative lookahead', 'ab', 'a|(?!(??{ $main::inner }))|ab',
                  'a|(?!(??{ $main::inner }))|ab' ],
                [ 'string within a closure', 'abb', $main::make->(1), $body ],
                [ 'intervening closure', 'abb', $main::make->(1),
                  '(??{ $main::make->(1) })' ],
            ) {
                my ($name, $subject, $first, $next) = @$case;
                local $main::outer = $first;
                local $main::inner = $next;
                eval { $subject =~ /^(??{ $main::outer })$/ };
                like($@, qr/^Infinite recursion in regex/, $name);
            }

            my $n = 1;
            my $maker = sub { qr/a|(??{ $n && $main::inner })b/ };
            for my $make_pair ($maker, $main::make) {
                local $main::outer = $make_pair->(1);
                local $main::inner = $make_pair->(1);
                my $matched = eval { 'ab' =~ /^(??{ $main::outer })$/ };
                if ($make_pair == $maker) {
                    like($@, qr/^Infinite recursion in regex/,
                         'patterns close over the same variable');
                }
                else {
                    ok($matched, 'patterns close over different variables with equal values');
                }
            }
            {
                local $main::outer = qr/a|(??{ $main::inner })b/;
                local $main::inner = qr/a|(??{ $main::inner })b/i;
                ok('ab' =~ /^(??{ $main::outer })$/,
                   'returned patterns have different modifiers');
            }
            {
                local $main::outer = $body;
                utf8::upgrade($main::outer);
                local $main::inner = qr/a|(??{ $main::inner })b/u;
                eval { 'ab' =~ /^(??{ $main::outer })$/ };
                like($@, qr/^Infinite recursion in regex/,
                     'Unicode rules from UTF-8 and explicit /u agree');
            }
            {
                local $main::inner = 'a|(*clear_capture_mode:(??{ $main::inner })b)';
                ok('ab' =~ /^(??{ $main::inner })$/,
                   'returned strings are compiled in different capture modes');
            }
        }

        # Returned patterns can be nested without using up any text, but
        # only so far.
        for my $opener ('??', '**') {
            use re 'eval';
            my $open = "($opener" . "{";
            our $re;
            my $nested = 'b';
            for my $i (1 .. 12) {
                my $inner = $nested;
                $nested = qr/(??{ $inner })(?{ $i })/;
            }
            my $pat = "a$open \$nested })";
            is('ab' =~ /$pat/ ? $& : 'no match', 'ab',
               "/$pat/ with 12 patterns nested in it");

            # Each enclosing pattern captures a different variable.
            $re = 'a';
            for (1 .. 999) {
                my $next = $re;
                $re = qr/(??{ $next })/;
            }
            $pat = "$open \$re })";
            is('a' =~ /$pat/ ? $& : 'no match', 'a',
               '1000 returned patterns open at one position');
            my $next = $re;
            $re = qr/(??{ $next })/;
            is(eval { 'a' =~ /$pat/; 1 }, undef, '... and 1001');
            like($@, qr/^Infinite recursion in regex at /, '... is an error');

            $pat = "a$open \$re })|b";
            $re = qr/$pat/;
            my $long = 'a' x 5000 . 'b';
            is($long =~ $re ? length $& : 'no match', 5001,
               '... but not if each one matches some text');

            # Nothing that comes in between makes the count start again.
            for my $test (
                "$open \$re })",
                "(?{ 1 })$open \$re })",
                "(?(?{ 1 })$open \$re })|x)",
                "(?1)(?(DEFINE)((?{ 1 })$open \$re })))",
                "(?=a(?{ 1 })|b)(?=$open \$re }))a",
            ) {
                $re = qr/$test/;
                # Without the limit this can use up all memory.
                is(eval { 'a' =~ $re; 1 }, undef, "/$test/ in itself");
                like($@, qr/^Infinite recursion in regex at /, '... is an error');
            }
        }
        {
            my $groups = join '', map { "((?" . ($_ + 1) . "))" } 1 .. 14;
            my $pat = "a(?1)(?(DEFINE)$groups(b))";
            is('ab' =~ /^(??{ $pat })/ ? $& : 'no match', 'ab',
               'a postponed pattern with 15 nested calls at one position');
        }

        # A \G in it is at pos(), whether or not the pattern around it
        # has one. It does not change where the search begins.
        for my $test (
            [ '(%s{ q(\Gb) })',         'ab',         1, 1, '1-2' ],
            [ '(%s{ q(\Gb) })',         'ab',         1, 0, '1-2' ],
            [ '(%s{ q(\Gb) })',         "\x{100}ab",  2, 1, '2-3' ],
            [ '(?:\G|z)(%s{ q(\Gb) })', 'ab',         1, 1, '1-2' ],
            [ '(%s{ q((??{ q(\Gb) })) })', 'ab',      1, 1, '1-2' ],
            [ '(%s{ q(\Ga) })',         'ab',     undef, 1, '0-1' ],
            [ '(%s{ q(a\Gb) })',        'ab',         1, 0, '0-2' ],
            [ '(%s{ q(a\Gb) })',        'ab',         1, 1, 'no match' ],
        ) {
            my ($template, $subject, $pos, $global, $want) = @$test;
            for my $opener ('??', '**') {
                my $pat = sprintf $template, $opener;
                use re 'eval';
                pos($subject) = $pos;
                my $matched = $global ? $subject =~ /$pat/g : $subject =~ /$pat/;
                my $got = $matched ? "$-[0]-$+[0]" : 'no match';
                is($got, $want, "/$pat/" . ($global ? 'g' : '')
                                . ' at pos ' . ($pos // 'undef'));
            }
        }
        (my $chained = 'aaba') =~ s/(??{ '\Ga' })/x/g;
        is($chained, 'xxba', 's///g with \G in a postponed pattern');
        is(join('|', split /(??{ '\Ga' })/, 'aaab'), '|||b',
           'split with \G in a postponed pattern');

        (my $subst = 'xabxab') =~ s/x(??{ 'a\K' })/-/g;
        is($subst, 'xa-bxa-b', 's///g with \K in a postponed pattern');

        use re 'eval';
        our @match = ();
        "zxab" =~ /x(??{ '(?{ push @match, $& })a\K(?{ push @match, $& })b' })(?{ push @match, $& })/;
        is("@match", 'x  b', '... and what $& holds in the blocks');
    }

    {
        # The compiled form of a returned string is kept with the string.
        # That must not show when another pattern returns the same string.
        my $str = 'b';
        my @got = map { $_ ? 1 : 0 } scalar("aB" =~ /a(??{ $str })/i),
                                     scalar("aB" =~ /a(??{ $str })/),
                                     scalar("aB" =~ /a(**{ $str })/i);
        is("@got", "1 0 1", 'returned string takes /i from each pattern');
        ok("aBB" !~ /a(?i:(??{ $str }))(??{ $str })/,
           '... and from around each block');

        $str = 'a b';
        @got = map { $_ ? 1 : 0 } scalar("ab" =~ /^(??{ $str })$/x),
                                  scalar("a b" =~ /^(??{ $str })$/);
        is("@got", "1 1", 'returned string takes /x from each pattern');

        $str = 'b';
        my $qr = qr/b/;
        @got = map { $_ ? 1 : 0 } scalar("aB" =~ /a(??{ $qr })/i),
                                  scalar("aB" =~ /a(??{ $qr })/);
        is("@got", "0 0", 'returned qr// keeps its own modifiers');

        use re 'eval';

        # The capture mode around the block counts like a modifier.
        $str = '(?:(a)|b)*\1';
        @got = map { $_ ? 1 : 0 }
            scalar("aba" =~ /^(??{ $str })$/),
            scalar("aba" =~ /^(*clear_capture_mode:(??{ $str }))$/),
            scalar("aba" =~ /^(*clear_capture_mode:(**{ $str }))$/),
            scalar("aba" =~ /^(*clear_capture_mode:(??{ '(??{ $str })' }))$/),
            scalar("aba" =~ /^(*clear_capture_mode:(*retain_capture_mode:(??{ $str })))$/),
            scalar("aba" =~ /^(*clear_capture_mode:x*)(??{ $str })$/);
        is("@got", "1 0 0 0 1 1",
           'returned string is compiled in the capture mode of the block');
        $qr = qr/(?:(a)|b)*\1/;
        ok("aba" =~ /^(*clear_capture_mode:(??{ $qr }))$/,
           'returned qr// keeps its own capture mode');

        # Code blocks in the string see the variables of each match.
        our @seen;
        my $code = '(?{ push @seen, $x })a';
        for my $x (1, 2) {
            "a" =~ /(??{ $code })/;
        }
        is("@seen", "1 2", 'code in a returned string sees current variables');

        {
            no re 'eval';
            is(eval { "a" =~ /(??{ $code })/; 1 }, undef,
               'code in a returned string needs use re eval in each pattern');
            norun('... with the usual error');
        }

        my $nested;
        $nested = '<(?:a|(??{ $nested }))*>';
        ok('<a<a<a>>>' =~ /^(??{ $nested })$/, 'string that returns itself');
        ok('<a<a<a>>' !~ /^(??{ $nested })$/, '... and does not match');
        undef $nested;
    }

    {
        our $scoped_property;
        {
            package RxDeferredPropertyA;
            sub IsCacheLetter { "0041\n" }
            sub matches { $_[0] =~ /(??{ $main::scoped_property })/ }
        }
        {
            package RxDeferredPropertyB;
            sub IsCacheLetter { "0042\n" }
            sub matches { $_[0] =~ /(??{ $main::scoped_property })/ }
        }
        for my $case (['\p{IsCacheLetter}', 'A', 'B'],
                      ['\P{IsCacheLetter}', 'B', 'A']) {
            my ($pattern, $first, $second) = @$case;
            local $scoped_property = $pattern;
            ok(RxDeferredPropertyA::matches($first), "$pattern in first package");
            ok(RxDeferredPropertyB::matches($second), "$pattern in second package");
            ok(!RxDeferredPropertyB::matches($first), 'second package uses its own property');
        }
    }

    {
        # A strict block runs each time that the search gets to it, even
        # when the text after it shows that this way cannot match.
        my @runs;
        my $run = sub { push @runs, "$_[0]\@" . pos; "" };

        my @cases = (
            # A repeat in front of the block.
            ["abcab",  qr/(?{$run->(1)})(?:c{1,2}c*?(?{$run->(2)}))b/,
             "1\@2 2\@3"],
            ["cababb",
             qr/(?{$run->(1)})(?:(?{$run->(2)})[bc]*(?{$run->(3)})|(?{$run->(4)}))b/,
             "1\@0 2\@0 3\@1 3\@0 4\@0 1\@1 2\@1 3\@1 4\@1 1\@2 2\@2 3\@3 3\@2"],
            ["aaxb",   qr/^a*(?{$run->(1)})b/,     "1\@2 1\@1 1\@0"],
            ["aaxb",   qr/^a*?(?{$run->(1)})b/,    "1\@0 1\@1 1\@2"],
            ["aaxb",   qr/^a{1,2}(?{$run->(1)})b/, "1\@2 1\@1"],
            ["aaxb",   qr/^(a)*(?{$run->(1)})b/,   "1\@2 1\@1 1\@0"],
            ["aaxb",   qr/^(a)*?(?{$run->(1)})b/,  "1\@0 1\@1 1\@2"],
            ["aaxb",   qr/^a*((?{$run->(1)})b)/,   "1\@2 1\@1 1\@0"],
            ["aaxb",   qr/^a*(??{$run->(1)})b/,    "1\@2 1\@1 1\@0"],

            # A block in a lookaround after the repeat.
            ["aaxb",   qr/^a*(?=(?{$run->(1)})b)/, "1\@2 1\@1 1\@0"],
            ["aaxb",   qr/^a*(?<=(?{$run->(1)})a)b/, "1\@1 1\@0"],

            # Alternatives that are the same text.
            ["aaxb",   qr/^(?:aa|aa)(?{$run->(1)})[bc]/, "1\@2 1\@2"],
            ["wordsx", qr/^(?:word|word|word)(?{$run->(1)})[xyz]/,
             "1\@4 1\@4 1\@4"],
        );
        for my $case (@cases) {
            my ($str, $re, $expect) = @$case;
            my $name = $re =~ s/\$run->\((\d)\)/$1/gr;
            @runs = ();
            $str =~ $re;
            is("@runs", $expect, "runs of the blocks in $name on $str");
        }

        # The optimistic form does not stop the look ahead.
        @runs = ();
        ok("aaxb" !~ /^a*(*{$run->(1)})b/, 'optimistic block, no match');
        is("@runs", "", '... and the block did not run');
    }

    {
        # A string that a block returns joins the pattern as (?:...) would,
        # so a strict block runs once for each way through it, even when two
        # ways end at the same position.
        use re 'eval';
        my @runs;
        my $run = sub { push @runs, pos; "c" };
        our $inner;

        # The strings have room for the text after the block, or the match
        # would be ruled out before it began.
        my @cases = (
            ["ad",  '[ab]|a',         "1 1"],
            ["a",   'a*a*',           "1 1 0"],
            ["a",   'a?a*',           "1 1 0"],
            ["abd", 'ab|ab',          "2 2"],
            ["aa",  '(?:a*)*',        "2 2 2 2 1 1 0 0"],
            ["a",   '(??{"a*a*"})',   "1 1 0"],
            ["a",   '(**{"a*a*"})',   "1 1 0"],
            ["abd", '(**{"ab|ab"})',  "2 2"],
        );
        for my $case (@cases) {
            my ($str, $text, $expect) = @$case;
            my %pattern = (
                'in place'       => qr/^(?:$text)(?{$run->()})[bc]/,
                'from (??{ })'   => qr/^(??{$inner})(?{$run->()})[bc]/,
                'from (**{ })'   => qr/^(**{$inner})(?{$run->()})[bc]/,
                'before (??{ })' => qr/^(**{$inner})(??{$run->()})/,
                'after a block'  => qr/^(?{1})(**{$inner})(?{$run->()})[bc]/,
            );
            for my $name (sort keys %pattern) {
                @runs = ();
                local $inner = $text;
                ok($str !~ $pattern{$name}, "$text $name on $str, no match");
                is("@runs", $expect, "... and the runs of the block");
            }
        }

        # The compiled string is kept on the scalar. A pattern without a
        # strict block compiles it another way, and must not leave that
        # behind for one that has such a block.
        our $shared = 'a*a*';
        for my $round (1, 2) {
            ok("a" =~ /^(**{$shared})$/, "shared string, no strict block");
            @runs = ();
            ok("a" !~ /^(??{$shared})(?{$run->()})[bc]/,
               "shared string, strict block");
            is("@runs", "1 1 0", "... and the runs of the block");
        }
    }

    {   # When the body of a negative condition matches, the "no" branch goes
        # on from it, and so has the $^R that a block in the body set
        use re 'eval';
        my @tests = (
            # pattern, string, $^R after the match
            [ qr/(?(?!(?{5}))a|b)/,                      'b',  '5' ],
            [ qr/(?{1})(?(?!(?{5}))a|b)/,                'b',  '5' ],
            [ qr/(?(?!(?{5})b)a|b)/,                     'b',  '5' ],
            [ qr/(?(?<!(?{5})a)c|b)/,                    'ab', '5' ],
            [ qr/(?(?!(?{5}))a|(?(?!(?{"$^R-6"}))a|b))/, 'b',  '5-6' ],
            [ qr/(?(?!(?{5}))a|b(?{"$^R-6"}))/,          'b',  '5-6' ],
            [ qr/(?(?!(b)(?{$1}))a|b)/,                  'b',  'b' ],
            [ qr/(?(?!(??{'(?{5})'}))a|b)/,              'b',  '5' ],
            [ qr/(?:(?(?!(?{5}))a|b)|c)+/,               'bcb', '5' ],
        );
        for my $test (@tests) {
            my ($re, $string, $want) = @$test;
            undef $^R;
            ok($string =~ $re, "$re matches");
            is($^R, $want, '... and leaves $^R as the block set it');
        }
    }

    {   # The value goes when the match goes back past the condition
        undef $^R;
        ok('bc' =~ /(?{1})(?:(?(?!(?{5}))a|b)x|b)c/, 'a condition that is given up');
        is($^R, 1, '... leaves the $^R from before it');

        ok('bc' =~ /(?{1})(?>(?(?!(?{5}))a|b)x|b)c/, 'the same in an atomic group');
        is($^R, 1, '... leaves the $^R from before it');

        ok('bc' =~ /(?{1})(?!(?(?!(?{5}))a|b)x)bc/, 'one in a negative lookahead');
        is($^R, 1, '... leaves the $^R from before it');
    }

    {   # Other lookarounds
        undef $^R;
        ok('b' =~ /(?{1})(?!(?{5})a)b/, 'a negative lookahead that is no condition');
        is($^R, 1, '... leaves $^R alone');

        ok('a' =~ /(?{1})(?(?!(?{5})b)a|b)/, 'a negative condition whose body fails');
        is($^R, 1, '... leaves $^R alone');

        ok('b' =~ /(?{1})(?(?=(?{5})b)b|a)/, 'a positive condition that holds');
        is($^R, 5, '... leaves $^R as the block set it');

        ok('b' =~ /(?{1})(?(?=(?{5})a)a|b)/, 'a positive condition that does not');
        is($^R, 1, '... leaves $^R alone');
    }

    {   # A run-time pattern is a string, and "use utf8" where the match is
        # written says nothing about how to read it. With a code block in it
        # the pattern is compiled as source code, and must still mean the
        # same as it does without the pragma. Only the code itself is read
        # under the pragma, as it is in string eval.
        use utf8;
        use re 'eval';

        my $sharp_s = uni_to_native("\xDF");
        my $e_acute = uni_to_native("\xE9");
        my $octets  = byte_utf8a_to_utf8n("\xC3\xA9");
        my $wide    = "\x{100}";
        our $seen;

        # Each test gives the value that the code leaves in $seen, or undef
        # if the pattern should not match.
        my @tests = (
            # name, pattern, string, $seen

            # Bytes that are not valid UTF-8
            [ 'byte before a class',
              "$sharp_s\[a](?{ \$seen = 1 })", "${sharp_s}a", 1 ],
            [ 'byte before a letter',
              "${sharp_s}a(?{ \$seen = 1 })", "${sharp_s}a", 1 ],

            # Bytes that would also be valid UTF-8 for a single character
            [ 'two bytes match themselves',
              "^$octets(?{ \$seen = 1 })\$", $octets, 1 ],
            [ 'two bytes do not match one character',
              "^$octets(?{ \$seen = 1 })\$", $e_acute, undef ],
            [ 'two bytes in the code are one character',
              "a(?{ \$seen = '$octets' })", 'a', $e_acute ],
            [ 'two bytes before the code and in it',
              "^$octets(?{ \$seen = '$octets' })\$", $octets, $e_acute ],
            [ 'two bytes in a postponed pattern match one character',
              "^(??{ \$seen = '$octets' })\$", $e_acute, $e_acute ],
            [ 'two bytes in a postponed pattern do not match themselves',
              "^(??{ \$seen = '$octets' })\$", $octets, undef ],
            [ 'two bytes in a pattern that \x{100} makes UTF-8',
              "^$octets\\x{100}(?{ \$seen = 1 })\$", "$octets$wide", 1 ],

            # Both kinds, before, between and after blocks
            [ 'bytes around two blocks',
              "^$sharp_s$octets(?{ \$seen = '1$octets' })$octets$sharp_s(?{ \$seen .= '2$octets' })$sharp_s\$",
              "$sharp_s$octets$octets$sharp_s$sharp_s", "1${e_acute}2$e_acute" ],
            [ 'bytes around two blocks, in a pattern that \x{100} makes UTF-8',
              "^$sharp_s$octets(?{ \$seen = '1$octets' })$octets$sharp_s(?{ \$seen .= '2$octets' })$sharp_s\\x{100}\$",
              "$sharp_s$octets$octets$sharp_s$sharp_s$wide", "1${e_acute}2$e_acute" ],
            [ 'bytes around a here-doc in a block',
              "^$sharp_s(?{ \$seen = <<E =~ tr,\\n,,dr;\n$octets\nE\n})$octets$sharp_s(?{ \$seen .= '$octets' })\$",
              "$sharp_s$octets$sharp_s", $e_acute x 2 ],
            [ 'bytes around string eval in the code',
              "^$sharp_s(?{ \$seen = eval q['$octets'] })$sharp_s\$",
              "$sharp_s$sharp_s", $e_acute ],
            [ 'bytes around a pattern in the code',
              "^$sharp_s(?{ '$octets' =~ /^(.)(?{ \$seen = \"\$1$octets\" })\$/ })$octets$sharp_s(?{ \$seen .= '$octets' })\$",
              "$sharp_s$octets$sharp_s", $e_acute x 3 ],

            # The same characters in a UTF-8 pattern
            [ 'UTF-8 pattern',
              "^$wide$octets(?{ \$seen = 1 })\$", "$wide$octets", 1 ],
            [ 'UTF-8 pattern with characters in the code',
              "a(?{ \$seen = '$wide$octets' })", 'a', "$wide$octets" ],
        );

        my $show = sub { defined $_[0] ? sprintf("%vX", $_[0]) : 'no match' };

        for my $test (@tests) {
            my ($name, $pat, $string, $want) = @$test;

            for my $how ('match', 'qr') {
                # The lexer warns before it dies for malformed UTF-8
                my $warnings = '';
                local $SIG{__WARN__} = sub { $warnings .= "@_" };
                local $seen;

                my $got = eval {
                    my $re = $how eq 'qr' ? qr/$pat/ : $pat;
                    $show->($string =~ /$re/ ? $seen : undef);
                } // "died: $@";

                is($warnings . $got, $show->($want),
                   "run-time pattern under use utf8: $name ($how)");
            }
        }
    }

    {   # The scope where a run-time pattern is compiled says how to read the
        # code in it, as it does for string eval. Under use utf8 the code in
        # an octet string is UTF-8, unless the feature unicode_eval turns
        # that off. A character string has its characters in any case.
        my $wide = "\x{20AC}";
        utf8::encode(my $octets = $wide);
        my $byte = uni_to_native("\xDF");
        my $died = 'Malformed UTF-8 character';
        our $seen;

        my @scopes  = ('no utf8', 'use utf8', 'use utf8; use feature "unicode_eval"');
        my @strings = (
            # name, text in the code, its value in each scope
            [ 'a character string', $wide,   $wide,   $wide, $wide ],
            [ 'an octet string',    $octets, $octets, $wide, $octets ],
            [ 'a string that is not valid UTF-8', $byte, $byte, $died, $byte ],
        );

        for my $test (@strings) {
            my ($name, $text, @want) = @$test;
            my $code = "\$seen = '$text'";

            for my $scope (@scopes) {
                my $want = shift @want;
                my %run  = (
                    'a pattern'   => eval "$scope; use re 'eval'; sub { 'a' =~ /a\$_[0]/ }",
                    'string eval' => eval "$scope; sub { eval \$_[1]; die \$@ if \$@ }",
                );

                for my $how (sort keys %run) {
                    local $SIG{__WARN__} = sub {};
                    local $seen;
                    my $got = eval { $run{$how}->("(?{ $code })", $code); $seen }
                              // $@ =~ s/^$died\K.*//sr;
                    is(sprintf('%vX', $got), sprintf('%vX', $want),
                       "code in $name, run by $how under $scope");
                }
            }
        }
    }

    {   # A UTF-8 run-time pattern can have wide characters both outside a
        # code block and in it. The text of the block must keep its length
        # when the pattern is compiled as source code, or the end of the
        # block is looked for in the wrong place.
        use re 'eval';

        my $wide = "\x{20AC}";
        our @seen;

        my @tests = (
            # name, pattern, string, what the blocks put in @seen
            [ 'before a block and in it',
              "$wide(?{ push \@seen, '1$wide' })",
              $wide, "1$wide" ],
            [ 'in a group',
              "(?:$wide(?{ push \@seen, '1$wide' }))",
              $wide, "1$wide" ],
            [ 'more than one block',
              "$wide(?{ push \@seen, '1$wide' })$wide(?{ push \@seen, '2$wide$wide' })b(?{ push \@seen, 3 })",
              "$wide${wide}b", "1$wide 2$wide$wide 3" ],
            [ 'a postponed pattern',
              "$wide(??{ '$wide' })b(?{ push \@seen, 1 })",
              "$wide${wide}b", '1' ],
            [ 'a code condition',
              "$wide(?(?{ '$wide' eq chr 0x20AC })b(?{ push \@seen, '1$wide' })|c)",
              "${wide}b", "1$wide" ],
            [ 'a here-doc in a block',
              "$wide(?{ push \@seen, <<E =~ tr/\\n//dr;\n1$wide\nE\n})b",
              "${wide}b", "1$wide" ],
        );

        # Show wide characters as numbers
        my $run = sub {
            my ($match) = @_;
            local @seen;
            my $warnings = '';
            local $SIG{__WARN__} = sub { $warnings .= "@_" };
            my $result = eval { $match->() ? "@seen" : 'no match' }
                         // "died: $@";
            return "$warnings$result" =~ s/([^\x20-\x7E])/sprintf '<%X>', ord $1/ger;
        };

        for my $test (@tests) {
            my ($name, $pat, $string, $want) = @$test;
            $want =~ s/$wide/<20AC>/g;

            # The pattern on its own, then twice as part of another
            my $got = $run->(sub { $string =~ /^$pat\z/ });
            my $got_twice = $run->(sub {
                my $qr = qr/$pat/;
                "$string$string" =~ /^$qr$qr\z/;
            });

            is("$got, $got_twice", "$want, $want $want",
               "wide characters in a run-time pattern: $name");
        }

        {
            # The blocks of the qr come before those of the string, and a
            # literal block after them
            my $byte = uni_to_native("\xE9");
            my $qr   = qr/$byte(?{ push @seen, 'qr' })/;
            my $pat  = "$byte(?{ push \@seen, '$wide' })";
            is($run->(sub { "$byte$byte$wide" =~ /^$qr$pat$wide(?{ push @seen, 'last' })\z/ }),
               'qr <20AC> last', 'blocks of a qr, a string and a literal in one pattern');
        }
    }

    {   # A pattern that is not UTF-8 becomes UTF-8 when it is joined to one
        # that is, and the characters above 127 in it then take more bytes.
        # The offsets of its code blocks have to follow.
        use re 'eval';

        my $wide = "\x{20AC}";
        my $byte = uni_to_native("\xE9");
        our @seen;

        my $before = qr/$byte(?{ push @seen, 1 })/;
        my $two    = qr/$byte(?{ push @seen, 1 })$byte(?{ push @seen, 2 })/;
        my $in     = eval "qr/a(?{ push \@seen, '$byte' })b(?{ push \@seen, 2 })/"
                     or die $@;
        my $run_time      = '(?{ push @seen, "last" })';
        my $wide_run_time = "\\x{20AC}$run_time";
        my $literal       = eval "sub { \$_[0] =~ /^a(?{ push \@seen, '$byte' })\$wide_run_time\\z/ }"
                            or die $@;

        my @tests = (
            # name, code that matches, what the blocks put in @seen
            [ 'a qr with a high byte',
              sub { "$wide$byte" =~ /^$wide$before\z/ }, '1' ],
            [ 'the same before a literal block',
              sub { "$wide$byte" =~ /^$wide$before(?{ push @seen, 'last' })\z/ }, '1 last' ],
            [ 'the same before run-time code',
              sub { "$wide$byte" =~ /^$wide$before$run_time\z/ }, '1 last' ],
            [ 'a qr with two blocks, twice',
              sub { "$wide$byte$byte$byte$byte" =~ /^$wide$two$two\z/ }, '1 2 1 2' ],
            [ 'a qr with a high byte in the code',
              sub { "${wide}ab" =~ /^$wide$in(?{ push @seen, 'last' })\z/ }, '<E9> 2 last' ],
            [ 'a qr in an array',
              sub { my @qr = ($in, $before);
                    local $" = '';
                    "${wide}ab$byte" =~ /^$wide@qr(?{ push @seen, 'last' })\z/ },
              '<E9> 2 1 last' ],
            [ 'a literal block before run-time code that makes the pattern UTF-8',
              sub { $literal->("a$wide") }, '<E9> last' ],
        );

        for my $test (@tests) {
            my ($name, $match, $want) = @$test;
            local @seen;
            my $got = eval { $match->() ? "@seen" : 'no match' } // "died: $@";
            $got =~ s/([^\x20-\x7E])/sprintf '<%X>', utf8::native_to_unicode(ord $1)/ge;
            is($got, $want, "blocks in a pattern that becomes UTF-8: $name");
        }

        {
            # The other way round, where the qr makes the pattern UTF-8
            my $utf8_qr = qr{$wide(?{ push @seen, 1 })};
            local @seen;
            my $got = eval {
                "$byte$wide" =~ m{^$byte$utf8_qr(?{ push @seen, 'last' })\z}
                    ? "@seen" : 'no match';
            } // 'died';
            is($got, '1 last', 'a UTF-8 qr with a block after a high byte');
        }
    }

    {   # Under "use utf8" the text of a literal block is UTF-8, and a qr//
        # must show its characters, so that the string works as a pattern too.
        use re 'eval';

        my $wide = "\x{20AC}";
        my $byte = uni_to_native("\xE9");
        our $in_wide;

        # Compile source code as it would be read from a file
        my $compile = sub {
            my ($pragma, $code) = @_;
            utf8::encode($code);
            my $value = eval "$pragma; $code";
            die $@ if $@;
            return $value;
        };

        my $show = sub {
            my ($text) = @_;
            return $text =~ s/([^\x20-\x7E])/sprintf '<%X>', utf8::native_to_unicode(ord $1)/ger;
        };

        my @tests = (
            # name, pattern, string, $^R after the match
            [ 'before a block and in it', "$wide(?{ '$wide' })",  $wide,  $wide ],
            [ 'after a block and in it',  "a(?{ '$wide' })$wide", "a$wide", $wide ],
            [ 'in a block, with \x{100} after it',
              "a(?{ '$wide' })\\x{100}", "a\x{100}", $wide ],
            [ 'in two blocks',
              "a(?{ '$wide' })$wide(?{ \"\$^R$wide$byte\" })", "a$wide", "$wide$wide$byte" ],
            [ 'in a postponed pattern',
              "$wide(??{ '$wide' })(?{ '$wide' })", "$wide$wide", $wide ],
            [ 'in an optimistic block', "$wide(*{ '$wide' })", $wide, $wide ],
            [ 'in a here-doc in a block',
              "$wide(?{ <<E =~ tr,\\n,,dr;\n$wide\nE\n})", $wide, $wide ],
            [ 'below 256 in a block', "a(?{ '$byte' })", 'a', $byte ],
            [ 'below 256 in the only element', "(?{ '$byte' })", 'a', $byte ],
            [ 'below 256 in a postponed pattern',
              "(??{ '$byte' })(?{ 1 })", $byte, 1 ],
            [ 'below 256 in a here-doc in a block',
              "a(?{ <<E =~ tr,\\n,,dr;\n$byte\nE\n})", 'a', $byte ],
            [ 'below 256 in a block before a wide one',
              "a(?{ '$byte' })$wide", "a$wide", $byte ],
        );

        for my $test (@tests) {
            my ($name, $pat, $string, $want) = @$test;

            my $qr = $compile->('use utf8', "qr/$pat/");
            my $modifiers = utf8::is_utf8("$qr") ? '^u' : '^';
            is($show->("$qr"), $show->("(?$modifiers:$pat)"), "text of a qr: characters $name");

            # Both the qr and its string
            my $string_of_qr = "$qr";
            my $got = join ' ', map {
                undef $^R;
                $string =~ /^$_/ ? $show->($^R) : 'no match';
            } $qr, $string_of_qr;
            is($got, join(' ', ($show->($want)) x 2), '... and its string runs the same code');
        }

        {
            # A qr with wide characters only in its code, in a pattern that
            # has them elsewhere too
            local $in_wide = $compile->('use utf8', "qr/a(?{ '$wide' })/");
            my %pat = (
                'before a wide character' => ["\$in_wide$wide", "a$wide"],
                'after a wide character'  => ["$wide\$in_wide", "${wide}a"],
                'twice'                   => ["\$in_wide\$in_wide$wide", "aa$wide"],
            );
            for my $where (sort keys %pat) {
                my ($pat, $string) = @{ $pat{$where} };
                my $qr   = $compile->('use utf8', "qr/$pat/");
                my $want = "(?^u:$pat)" =~ s/\$in_wide/(?^u:a(?{ '$wide' }))/gr;
                is($show->("$qr"), $show->($want), "text of a qr with another in it $where");

                my $string_of_qr = "$qr";
                undef $^R;
                my $got = $string =~ /^$string_of_qr\z/ ? $show->($^R) : 'no match';
                is($got, $show->($wide), '... and its string runs the same code');
            }
        }

        # Only the code has characters above 255
        my @wide_code = (
            # name, pattern, string, $^R after the match
            [ 'in a block',            "a(?{ '$wide' })", 'a', $wide ],
            [ 'in the only element',   "(?{ '$wide' })",  '', $wide ],
            [ 'in a postponed pattern',
              "a(??{ '$wide' })(?{ '1$wide' })", "a$wide", "1$wide" ],
            [ 'in an optimistic block', "a(*{ '$wide' })", 'a', $wide ],
            [ 'in a condition',
              "a(?(?{ '$wide' eq chr 0x20AC })b(?{ '1$wide' })|c)", 'ab', "1$wide" ],
            [ 'in a here-doc in a block',
              "a(?{ <<E =~ tr,\\n,,dr;\n$wide\nE\n})", 'a', $wide ],
            [ 'in a block with one below 256', "a(?{ '$byte$wide' })", 'a', "$byte$wide" ],
            [ 'in a block after one with a character below 256',
              "a(?{ '$byte' })b(?{ \"\$^R$wide\" })", 'ab', "$byte$wide" ],
        );

        for my $test (@wide_code) {
            my ($name, $pat, $string, $want) = @$test;
            my $qr           = $compile->('use utf8', "qr/$pat/");
            my $string_of_qr = "$qr";
            is($show->($string_of_qr), $show->("(?^u:$pat)"),
               "text of a qr: wide characters only $name");
            is($show->("$wide$qr"), $show->("$wide(?^u:$pat)"),
               '... and its text in a string');
            is($show->(qr/a?$qr/), $show->("(?^u:a?(?^u:$pat))"),
               '... and its text in another qr');
            is($show->((re::regexp_pattern($qr))[0]), $show->($pat),
               '... and its text from regexp_pattern()');

            my $again = $compile->('no utf8', 'sub { $_[0] =~ /^$_[1]\z/ }');
            my $again_utf8 = $compile->('use utf8', 'sub { $_[0] =~ /^$_[1]\z/ }');
            my $got = join ' ', map {
                undef $^R;
                $_->($string, $string_of_qr) ? $show->($^R) : 'no match';
            } $again, $again_utf8;
            is($got, join(' ', ($show->($want)) x 2),
               '... and its string runs the same code');

            undef $^R;
            $got = $string =~ /^$qr\z/ ? $show->($^R) : 'no match';
            is($got, $show->($want), '... and so does the qr in another pattern');
        }

        # Without the pragma the source is bytes, and so is the text
        my $octets = $wide;
        utf8::encode($octets);
        is($show->($compile->('no utf8', "qr/a(?{ '$wide' })/")),
           $show->("(?^:a(?{ '$octets' }))"), 'text of a qr without use utf8');

        # A character in a comment or in code makes the pattern UTF-8, and so
        # gives it Unicode rules, as the same character elsewhere does
        my $upper  = sprintf '(?i:\x%02X)', ord uni_to_native("\xC9");
        my @places = (
            # name, pattern, modifiers, value of its block
            [ 'in an alternative',        "\\w|%s",           '' ],
            [ 'in a comment',             "\\w(?#%s)",        '' ],
            [ 'in a comment at the end',  "\\w # %s",         'x' ],
            [ 'in an /x comment',         "\\w # %s\n",       'x' ],
            [ 'in a comment, after an escape', "\\w(?#%s)\\x41?", '' ],
            [ 'in a block',               "\\w(?{ '%s' })",   '', 1 ],
            [ 'in an optimistic block',   "\\w(*{ '%s' })",   '', 1 ],
            [ 'in a postponed pattern',   "\\w(??{ '|%s' })", '' ],
            [ 'in a condition',           "\\w(?(?{ '%s' })|b)", '' ],
            [ 'in the second block',      "\\w(?{ 1 })(?{ '%s' })", '', 1 ],
            [ 'in a block, with a class', "[[:alpha:]](?{ '%s' })", '', 1 ],
            [ 'in a comment, with a caseless letter', "$upper(?#%s)", '' ],
            [ 'in a comment in single quotes', "\\w(?#%s)",   q(') ],
        );
        for my $char ($byte, $wide) {
            for my $test (@places) {
                my ($where, $format, $mod, $has_value) = @$test;
                my $pat   = sprintf $format, $char;
                my $quote = $mod eq q(') ? q(') : '/';
                $mod = '' if $quote eq q(');

                my $name = $show->("'$char' $where: /$pat/$mod");
                my $code = "qr$quote$pat$quote$mod";
                my $qr   = $compile->('use utf8', $code);
                my $text = "(?^u$mod:$pat" . ($where =~ /at the end/ ? "\n)" : ')');

                is($show->("$qr"), $show->($text), "text of $name");

                undef $^R;
                ok($byte =~ /^(?:$qr)\z/, '... and it matches a high byte');
                is($show->($^R // ''), $show->($char), '... and runs its code')
                    if $has_value;

                for my $pragma ('no utf8', 'use utf8') {
                    my $again = $compile->("$pragma; use re 'eval'", 'sub { qr/$_[0]/ }');
                    my $copy  = $again->("$qr");
                    is($show->("$copy"), $show->("(?^u:$text)"),
                       "... and its string compiles to the same with $pragma");
                    undef $^R;
                    ok($byte =~ /^(?:$copy)\z/, '... and that matches a high byte');
                    is($show->($^R // ''), $show->($char), '... and runs the same code')
                        if $has_value;
                }

                # Only the pattern itself can limit it to ASCII
                next if $where =~ /caseless/;
                for my $ascii ('a', 'aa') {
                    ok($byte !~ $compile->('use utf8', "$code$ascii"),
                       "a high byte does not match with /$ascii") if $where !~ /alternative/;
                }
            }

            # Without the pragma the characters are octets, and there is
            # nothing to make the pattern UTF-8
            utf8::encode(my $octets = $char);
            for my $test (@places) {
                my ($where, $format, $mod) = @$test;
                next if $mod eq q(');
                my $pat = sprintf $format, $char;
                my $qr  = $compile->('no utf8', "qr/$pat/$mod");
                my $text = "(?^$mod:" . sprintf($format, $octets)
                           . ($where =~ /at the end/ ? "\n)" : ')');
                is($show->("$qr"), $show->($text), "text without use utf8: '" . $show->($char) . "' $where");
                ok(!utf8::is_utf8("$qr"), '... is not UTF-8');
                ok($byte !~ /^(?:$qr)\z/, '... and it does not match a high byte');
            }
        }

        {
            # An escape can make the pattern UTF-8 before or after the comment
            for my $pat ("\\N{U+100}?(?#$byte)a", "(?#$byte)\\N{U+100}?a") {
                my $octets = $pat =~ s/$byte/sprintf '\\x%02X', ord $byte/er;
                my $qr = eval "no utf8; qr/" . $pat . "/" or die $@;
                is($show->("$qr"), $show->("(?^u:$pat)"), 'text of a byte in a comment: ' . $show->($pat));
                ok("\x{100}a" =~ /^$qr\z/, '... and it matches');
            }
        }

        {
            # No use re 'eval' is needed for the blocks of a qr, but it is for
            # those of its string. Each has operators of its own.
            my $byte_escape = sprintf '\x%02X', ord $byte;
            my ($match_qr, $match_string) = map { $compile->("no re 'eval'; no utf8",
                "[ map { my \$pre = \$_; sub { \$_[0] =~ /^\$pre\$_[1]\\z/ } } '', qq($byte_escape?), qq(\\x{100}?) ]") } 1, 2;
            for my $char ($byte, $wide) {
                my $qr = $compile->('use utf8', "qr/\\w(?{ '$char' })/");
                for my $n (0 .. $#$match_qr) {
                    undef $^R;
                    my $got = eval { $match_qr->[$n]->($byte, $qr) ? $show->($^R) : 'no match' } // $@;
                    is($got, $show->($char), $show->("a qr with '$char' in a block, in another pattern ($n)"));
                    is(eval { $match_string->[$n]->($byte, "$qr"); 1 }, undef, '... and its string');
                    like($@, qr/^Eval-group not allowed at runtime/, '... is refused');
                }
            }
        }

        {
            # The blocks of a qr are found again in a pattern that is not
            # UTF-8, and has a character that takes more bytes when it is
            my $qr = $compile->('use utf8', "qr/a(?{ '$wide' })b(?{ \"\$^R$byte\" })/");
            undef $^R;
            my $got = "${byte}ab$byte" =~ /^\w?$byte$qr$byte\z/ ? $show->($^R) : 'no match';
            is($got, $show->("$wide$byte"), 'a qr with wide characters in its code after a high byte');

            undef $^R;
            $got = "${byte}ab$wide" =~ /^$byte$qr$wide\z/ ? $show->($^R) : 'no match';
            is($got, $show->("$wide$byte"), '... and before a wide character');

            undef $^R;
            my $matched = do { use bytes; "${byte}ab$byte" =~ /^$byte$qr$byte\z/ };
            $got = $matched ? $show->($^R) : 'no match';
            is($got, $show->("$wide$byte"), '... and under use bytes');
        }

        {
            # The same operator gets the same text, once as bytes and once as
            # UTF-8. The character in the code decides the rules for both.
            my $match = $compile->('use utf8',
                                   "sub { \$_[0] =~ /^\\w\$_[1](?{ '$wide' })\\z/ }");
            utf8::upgrade(my $utf8_b = 'b');
            my $got = join ' ', map { $match->("${byte}b", $_) ? 1 : 0 }
                                    'b', 'b', $utf8_b, $utf8_b, 'b';
            is($got, '1 1 1 1 1', 'rules of a pattern with wide characters in its code');
        }
    }

    {   # An overloaded "." can return anything, so the literal blocks joined
        # so far are compiled again from its result. Their characters must
        # still be the same.
        use re 'eval';

        package ConcatString {
            use overload
                '""' => sub { ${$_[0]} },
                '.'  => sub {
                    my ($left, $right, $swapped) = @_;
                    ($left, $right) = ($right, $left) if $swapped;
                    return join '', map { ref $_ ? $$_ : $_ } $left, $right;
                };
        }

        package ConcatObject {
            our @ISA = 'ConcatString';
            use overload
                '.' => sub {
                    my $string = ConcatString->can('(.')->(@_);
                    return bless \$string;
                };
        }

        my $wide  = "\x{20AC}";
        my $other = "\x{100}";
        my $byte  = uni_to_native("\xE9");
        our (@seen, $obj);

        my @tests = (
            # pattern, string, what the blocks put in @seen
            [ "a(?{ push \@seen, '$byte' })\$obj",  'ab', $byte ],
            [ "a(?{ push \@seen, '$other' })\$obj", 'ab', $other ],
            [ "a(?{ push \@seen, '$wide' })\$obj",  'ab', $wide ],
            [ "\$obj(?{ push \@seen, '$wide' })a",  'ba', $wide ],
            [ "(?{ push \@seen, '$wide' })a(?{ push \@seen, '$byte$other' })\$obj",
              'ab', "$wide $byte$other" ],
            [ "a(?{ push \@seen, '$wide' })\$obj(?{ push \@seen, '$other' })c",
              'abc', "$wide $other" ],
            [ "a(?{ push \@seen, '$wide' })\$obj(?{ push \@seen, 1 })\\x{100}",
              "ab$other", "$wide 1" ],
            [ "a(??{ '$wide' })\$obj", "a${wide}b", '' ],

            # The characters in the code give \w Unicode rules
            [ "\\w(?{ push \@seen, '$wide' })\$obj", "${byte}b", $wide ],

            # The object can put the text where it is not code
            [ "\$comment(?{ push \@seen, '$wide' })b\$obj(?{ push \@seen, '$other' })",
              'bb', $other ],
        );

        for my $class ('ConcatString', 'ConcatObject') {
            $obj         = bless \(my $text = 'b'), $class;
            our $comment = bless \(my $open = '(?#'), $class;

            for my $test (@tests) {
                my ($pat, $string, $want) = @$test;

                my $code = "use utf8; [ sub { \$_[0] =~ /^$pat\\z/ }, sub { \$_[0] =~ qr/^$pat\\z/ } ]";
                utf8::encode($code);
                my $match = eval $code or die $@;

                my @got = map {
                    local @seen;
                    my $sub = $_;
                    eval { $sub->($string) ? "@seen" : 'no match' } // "died: $@";
                } @$match;

                my ($got, $expect, $name) = map {
                    s/([^\x20-\x7E])/sprintf '<%X>', utf8::native_to_unicode(ord $1)/ger
                } "@got", "$want $want", "$class: $pat";
                is($got, $expect, $name);
            }
        }
    }

    {   # The text of a literal block can also be in the result of an
        # overloaded "." where it is not that block, such as in a string in
        # the code of a run-time block. Only the block itself is the literal.
        use re 'eval';
        use feature 'state';

        package ConcatText {
            use overload
                '""' => sub { ${$_[0]} },
                '.'  => sub {
                    my ($left, $right, $swapped) = @_;
                    ($left, $right) = ($right, $left) if $swapped;
                    return join '', map { ref $_ ? $$_ : $_ } $left, $right;
                };
        }

        my $wide  = "\x{20AC}";
        my $block = "(?{ push \@seen, '$wide' })";
        my $count = "(?{ state \$n = 0; push \@seen, ++\$n . '$wide' })";
        our (@seen, $obj1, $obj2);

        # The text of an object has no UTF-8 flag, and holds the characters
        # of the blocks as the bytes of their encoding
        my ($block_text, $count_text, $wide_text) = map {
            utf8::encode(my $text = $_);
            $text;
        } $block, $count, $wide;

        my $byte         = uni_to_native("\xE9");
        my $quoted       = "(?{ push \@seen, q[$block_text] })";
        my $quoted_count = "(?{ push \@seen, q[$count_text] })";

        my @tests = (
            # name, pattern, texts of $obj1 and $obj2, string, @seen
            [ 'in a string after the block', "a$block\$obj1",
              ["b$quoted"], 'ab', $wide, $block_text ],
            [ 'in a string before the block', "\$obj1$block\$obj2",
              ["a$quoted", 'b'], 'ab', $block_text, $wide ],
            [ 'in strings on both sides of the block', "\$obj1$block\$obj2",
              ["a$quoted", "b$quoted"], 'ab', $block_text, $wide, $block_text ],
            [ 'twice in one string', "a$block\$obj1",
              ["b(?{ push \@seen, q[$block_text$block_text] })"], 'ab', $wide, $block_text x 2 ],
            [ 'in a string, in a pattern that becomes UTF-8', "a$block\$obj1",
              ["b(?{ push \@seen, q[$block_text] . '$byte' })\\x{100}"],
              "ab\x{100}", $wide, "$block_text$byte" ],
            [ 'in a string after a high byte, before a \\x{100}', "\$obj1$block\$obj2",
              ["$byte$quoted", 'b\x{100}'], "${byte}b\x{100}", $block_text, $wide ],
            [ 'in a match in the code', "a$block\$obj1",
              ["b(?{ 'c' =~ /c$block_text/ })"], 'ab', $wide, $wide_text ],
            [ 'in a comment in the code', "a$block\$obj1",
              ["b(?{ push \@seen, 1; # $block_text\n})"], 'ab', $wide, 1 ],
            [ 'at the start of a longer string', "a$block\$obj1",
              ["b(?{ push \@seen, q[$block_text and more] })"], 'ab',
              $wide, "$block_text and more" ],

            # Text that is not code
            [ 'in a comment', "\$obj1${block}a$block\$obj2",
              ['(?#', 'b'], 'ab', $wide ],
            [ 'in a class', "\$obj1$block]a$block\$obj2",
              ['[', 'b'], '{ab', $wide ],
            [ 'after a backslash', "\$obj1$block\$obj2",
              ['(a\\', 'b'], "a({ push \@seen, '$wide' }b" ],

            # Blocks with the same text are still different blocks
            [ 'in two blocks', "a$count$count\$obj1",
              ['b'], 'ab', "1$wide", "1$wide" ],
            [ 'in two blocks and a string before them', "\$obj1$count$count\$obj2",
              ["a$quoted_count", 'b'], 'ab', $count_text, "1$wide", "1$wide" ],
            [ 'in two blocks and a string between them', "a$count\$obj1$count\$obj2",
              ["b$quoted_count", 'c'], 'abc', "1$wide", $count_text, "1$wide" ],
            [ 'in two blocks and a comment before them', "\$obj1$count$count$count\$obj2",
              ['(?#', 'b'], 'b', "1$wide", "1$wide" ],
        );

        for my $test (@tests) {
            my ($name, $pat, $texts, $string, @want) = @$test;

            ($obj1, $obj2) = map { my $text = $_; bless \$text, 'ConcatText' } @$texts;

            my $code = "use utf8; sub { \$_[0] =~ /^$pat\\z/ }";
            utf8::encode($code);
            my $match = eval $code or die $@;

            local @seen;
            my $matched = eval { $match->($string) ? 'match' : 'no match' } // "died: $@";
            my ($got, $want) = map {
                join '|', map { s/([^\x20-\x7E])/sprintf '<%X>', ord $1/ger } @$_
            } [$matched, @seen], ['match', @want];
            is($got, $want, "text of a literal block $name");
        }

        {
            # The text of the literal block can also end the string that it
            # is in
            my $list = "(?{ push \@seen, '$wide],q' })";
            utf8::encode(my $list_text = "a(?{ push \@seen, q[$list' })");
            $obj1 = bless \$list_text, 'ConcatText';
            my $code = "use utf8; sub { \$_[0] =~ /^$list\$obj1\\z/ }";
            utf8::encode($code);
            my $match = eval $code or die $@;

            local @seen;
            is(eval { $match->('a') ? scalar @seen : 'no match' } // "died: $@", 3,
               'text of a literal block that ends a string in the code');
        }

        {
            # Code is compiled once also if it has that text in it
            our $begun = 0;
            my $begin_text = "a(?{ BEGIN { \$begun++ } push \@seen, q[$block_text] })";
            $obj1 = bless \$begin_text, 'ConcatText';
            my $code = "use utf8; sub { \$_[0] =~ /^$block\$obj1\\z/ }";
            utf8::encode($code);
            my $match = eval $code or die $@;

            local @seen;
            ok(eval { $match->('a') }, 'BEGIN in code with the text of a literal block');
            is($begun, 1, '... is run once');
        }
    }

    {
        # A failed or finished call, a block and an abandoned repeat put back
        # the captures of before. In a pattern with many groups most of them
        # lie above any that is set at the time.
        use re 'eval';
        my $many = '(.)' x 40;
        my $define = "(?(DEFINE)(?<fails>${many}z)(?<passes>$many))";
        my $string = 'a' x 45;

        local our @seen;
        my $captures = sub {
            join ' ', map {
                defined $-[$_] || defined $+[$_]
                    ? "$_:" . ($-[$_] // '?') . '-' . ($+[$_] // '?') : ()
            } 0 .. $#+;
        };
        our $note = sub { push @seen, $captures->() . ' $^N=' . ($^N // '') };
        my $block = '(?{ $note->() })';

        # The groups from $first on, each with one of the characters from $start on
        my $row = sub {
            my ($first, $last, $start) = @_;
            join ' ', map { "$_:" . ($start + $_ - $first) . '-'
                            . ($start + $_ - $first + 1) } $first .. $last;
        };

        my $check = sub {
            my ($pattern, $subject, $want, $name) = @_;
            @seen = ();
            push @seen, $subject =~ $pattern ? $captures->() : 'no match';
            local $::Level = $::Level + 1;
            is(join(' | ', @seen), $want, $name);
        };

        $check->(qr/^(?:(?&fails)|(a))$block$define/, $string,
                 '0:0-1 1:0-1 $^N=a'
                 . ' | 0:0-1 1:0-1',
                 'captures after a failed call');
        $check->(qr/^(a)(?&passes)$block(b)?$define/, $string,
                 '0:0-41 1:0-1 $^N=a'
                 . ' | 0:0-41 1:0-1',
                 'captures after a call that returned');
        $check->(qr/^(?:(?>(a)(?&passes))${block}z|(a)$block)$define/, $string,
                 '0:0-41 1:0-1 $^N=a'
                 . ' | 0:0-1 2:0-1 $^N=a'
                 . ' | 0:0-1 2:0-1',
                 'captures after a call is abandoned with its atomic group');
        $check->(qr/^(?:(a)(?>(?&passes))|(a))*$block(?:${many}z|a$block)$define/,
                 $string,
                 '0:0-45 1:0-1 2:44-45 $^N=a'
                 . ' | 0:0-44 1:0-1 2:43-44 $^N=a'
                 . ' | 0:0-45 1:0-1 2:43-44 $^N=a'
                 . ' | 0:0-45 1:0-1 2:43-44',
                 'captures after a failed repeat with a call');

        our $inner = qr/$many(?:z|$block)/;
        our $failing = qr/${many}z/;
        $check->(qr/^(a)(b)?(??{ $inner })$block(a)/, $string,
                 '0:0-41 ' . $row->(1, 40, 1) . ' $^N=a'
                 . ' | 0:0-41 1:0-1 $^N=a'
                 . ' | 0:0-42 1:0-1 3:41-42',
                 'captures after a postponed pattern with more groups');
        $check->(qr/^(a)(b)?(?:(??{ $failing })|(a))$block$many?/, $string,
                 '0:0-2 1:0-1 3:1-2 $^N=a'
                 . ' | 0:0-42 1:0-1 3:1-2 ' . $row->(4, 43, 2),
                 'captures after a postponed pattern fails');

        # The block runs the same match operator, which sets the groups after
        # the one that is set here before it ends
        my %nested = (
            matches => [ 'xyzb', '0:0-4 2:0-1 3:1-2 4:2-3 $^N=z | ' ],
            fails   => [ 'xyzc', '' ],
            dies    => [ 'xyzd', '' ],
        );
        for my $last ('that match', 'another match') {
            for my $how (sort keys %nested) {
                my ($subject, $seen) = @{ $nested{$how} };
                my $running = 0;
                my $match;
                my $again = sub {
                    return if $running++;
                    'xx' =~ /(x)(x)/ if $last eq 'another match';
                    eval { $match->($subject) };
                };
                $match = sub {
                    $_[0] =~ /^(?:(?=a)(b)?(?{ $again->() })|)
                               (?:(x)(y)(z)(?:b|d(?{ die "stop\n" }))
                                 |(a)(?{ $note->() }))
                               (?{ $note->() })/x;
                    push @seen, $captures->() if $_[0] eq 'aaac';
                };
                @seen = ();
                $match->('aaac');
                is(join(' | ', @seen),
                   "${seen}0:0-1 5:0-1 \$^N=a | 0:0-1 5:0-1 \$^N=a | 0:0-1 5:0-1",
                   "captures after a block in which the same match $how,"
                   . " when the last match was $last");
            }
        }
    }

    # A block in a pattern that a (??{ }) returns sees characters, as one in
    # place does
    {
        use re 'eval';

        my @seen;
        my $show = sub {
            my ($text) = @_;
            return 'undef' if !defined $text;
            return join '.', map { sprintf '%X', ord } split //, $text;
        };
        local our $see = sub {
            push @seen, join ' ',
                (map { $show->($_) } $`, $&, $', $1, $+, $^N, ${^CAPTURE}[0],
                    $+{n}),
                "starts @-", "ends @+", 'pos ' . pos,
                'lengths ' . join ',', map { length } $`, $&, $', $1;
        };

        my $e_acute = uni_to_native("\xe9");
        my $text    = ".$e_acute(?<n>.)(?{ \$::see->() })";
        local our $object = qr/.$e_acute(?<n>.)(?{ $see->() })/;
        my $upgraded = "zab${e_acute}cd$e_acute";
        utf8::upgrade($upgraded);

        for (
            [ 'characters above 255',  "\x{103}\x{101}\x{100}$e_acute\x{102}d$e_acute" ],
            [ 'an upgraded string',    $upgraded ],
            [ 'a string of bytes',     "zab${e_acute}cd$e_acute" ],
        ) {
            my ($name, $subject) = @$_;

            @seen = ();
            ok($subject =~ /.(?:.$e_acute(?<n>.)(?{ $see->() }))/,
               "a block in place matches $name");
            my @want = @seen;

            for (
                [ 'a string',        sub { $subject =~ /.(??{ $text })/ } ],
                [ 'the same string', sub { $subject =~ /.(??{ $text })/ } ],
                [ 'a qr object',     sub { $subject =~ /.(??{ $object })/ } ],
                [ 'a pattern that returns another',
                  sub { $subject =~ /.(??{ '(??{ $::object })' })/ } ],
            ) {
                my ($how, $match) = @$_;

                @seen = ();
                ok($match->(), "$how returned to a match on $name");
                local $::TODO = 'offsets and text in a returned pattern are in bytes'
                    if utf8::is_utf8($subject);
                is("@seen", "@want", "... and what its block sees");
            }
        }

        # The last pattern that matched is the one of that match itself, so it
        # still has what belongs to a subject of the other kind
        my $wide = "\x{100}$e_acute";
        my $byte = "x$e_acute";
        for ([ 'UTF-8, then bytes', $wide, $byte ],
             [ 'bytes, then UTF-8', $byte, $wide ])
        {
            my ($name, $first, $second) = @$_;

            $first =~ /($e_acute)(?{ push @seen, $show->($1) . " $-[1]" })/
                or die 'no match';
            my $last = ${^LAST_SUCCESSFUL_PATTERN};
            {
                @seen = ();
                ok($second =~ /^.(??{ $last })/, "the last pattern on $name");
                local $::TODO = 'offsets and text in a returned pattern are in bytes';
                is("@seen", $show->($e_acute) . ' 1',
                   '... and what its block sees');
            }
            is($show->($1) . " $-[1]", $show->($e_acute) . ' 1',
               '... and the first match has its captures still');
        }

        # A pattern that returns itself, and an outer block after it
        {
            my $self;
            $self = qr/(.)(?{ push @seen, $show->($1) . " $-[1],$+[1]" })
                       (?:\z|(??{ $self }))/x;
            @seen = ();
            ok("\x{100}$upgraded" =~ /^(.)(??{ $self })
                    (?{ push @seen, 'outer ' . $show->($1) . " $-[1],$+[1]" })/x,
               'a pattern that returns itself');
            local $::TODO = 'offsets and text in a returned pattern are in bytes';
            is(join(' | ', @seen),
               join(' | ', (map { $show->(substr $upgraded, $_ - 1, 1)
                                  . " $_," . ($_ + 1) } 1 .. 7),
                    'outer 100 0,1'),
               '... and what each block sees');
        }

        # The code leaves the match in the returned pattern
        for (
            [ 'UTF-8, then bytes', $wide, $byte ],
            [ 'bytes, then UTF-8', $byte, $wide ],
        ) {
            my ($name, $first, $second) = @$_;
            my $die;
            my $inner = qr/(.)(?{ push @seen, $show->($1) . " $-[1]";
                                  die "stop\n" if $die })/;
            my $match;
            $match = sub {
                my ($subject, $next) = @_;

                $subject =~ /^.(??{ $inner })/ or die 'no match';
                return if !defined $next;
                $die = 1;
                eval { $match->($next) };
                is($@, "stop\n", "a returned pattern dies on $name");
                is($show->($&) . " $+[0]", $show->($first) . ' 2',
                   '... and the match before has its text still');
            };
            @seen = ();
            $match->($first, $second);
            local $::TODO = 'offsets and text in a returned pattern are in bytes';
            is("@seen", join(' ', ($show->($e_acute) . ' 1') x 2),
               '... and what the blocks see');
        }

        # The last pattern also knows that its captures were tainted
        SKIP: {
            skip('needs taint support and Scalar::Util', 1)
                if !$Config{taint_support} || is_miniperl();
            local $::TODO = 'the taint of an earlier match reaches the block';
            fresh_perl_is(<<'EOP', "tainted\nnot tainted", { switches => ['-T'] },
use strict;
use warnings;
use Scalar::Util 'tainted';

my @seen;
my $see = sub { push @seen, tainted($1) ? 'tainted' : 'not tainted' };
use re 'taint';
my $tainted = substr($^X, 0, 0) . 'ab';
$tainted =~ /(a)(?{ $see->() })/ or die 'no match';
print tainted($1) ? "tainted\n" : "not tainted\n";

my $last = ${^LAST_SUCCESSFUL_PATTERN};
@seen = ();
'ab' =~ /^(??{ $last })/ or die 'no match';
print "@seen\n";
EOP
                'a block in the last pattern on another subject');
        }
    }

    done_testing();
} # End of sub run_tests

1;
