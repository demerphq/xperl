#!./perl

# An EXACTF node holds at most 255 bytes, and a multi-character fold cannot
# match across two nodes.  That must not show: how a long caseless literal
# matches has to be how a short one with the same letters does, wherever the
# folds fall in it.  Each long case here is compared with the same case at a
# length that no node limit comes near, and the regex compilers with each
# other.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require './charset_tools.pl';
    require './loc_tools.pl';
}

use strict;
use warnings;
no warnings 'locale';

skip_all_without_unicode_tables();

my $sharp_s = uni_to_native("\xDF");

# The letters of a fold and a character that folds to them, or text that has
# folds which start at different letters.  The dotted I is a plain i in a
# Turkic locale.
my @folds = (
    [ "ss",                        $sharp_s,   "sharp s"              ],
    [ "ss",                        "\x{1E9E}", "capital sharp s"      ],
    [ "\x{17F}\x{17F}",            $sharp_s,   "sharp s as long s"    ],
    [ "ff",                        "\x{FB00}", "ligature ff"          ],
    [ "fi",                        "\x{FB01}", "ligature fi"          ],
    [ "fl",                        "\x{FB02}", "ligature fl"          ],
    [ "ffi",                       "\x{FB03}", "ligature ffi"         ],
    [ "ffl",                       "\x{FB04}", "ligature ffl"         ],
    [ "st",                        "\x{FB05}", "ligature long s t"    ],
    [ "st",                        "\x{FB06}", "ligature st"          ],
    [ "i\x{307}",                  "\x{130}",  "I with dot above"     ],
    [ "\x{2BC}n",                  "\x{149}",  "n with apostrophe"    ],
    [ "\x{3B9}\x{308}\x{301}",     "\x{390}",  "iota with two marks"  ],
    [ "\x{3C5}\x{308}\x{301}",     "\x{3B0}",  "upsilon with marks"   ],
    [ "f\x{130}",                  "\x{FB01}", "ligature fi for dotted I" ],
    [ "s${sharp_s}s",              $sharp_s x 2,   "overlapping sharp s" ],
    [ "f\x{FB00}f",                "\x{FB00}" x 2, "overlapping ff"      ],
);

# How the literal is used, and what surrounds the text it has to match.
# Adjacent groups are one literal too.
my %contexts = (
    anchored    => [ '^%s$'                         ],
    unanchored  => [ '%s',            'xx',  '--'   ],
    repeat      => [ 'a*%s$',         'aaa'         ],
    alternation => [ '^(?:%s|b)$'                   ],
    capture     => [ '^(%s)$'                       ],
    lookbehind  => [ '(?<=%s)x',      '',    'x'    ],
    lookahead   => [ '^(?=%s$)'                     ],
    groups      => [ '^(?:%s)(?:%s)$'               ],
);

my @lengths = (127, 128, 254 .. 257, 510 .. 512);

# $length letters, going through those of $fill, but with $unit in place of
# the $size of them that start at $offset
sub literal {
    my ($fill, $length, $offset, $unit, $size) = @_;

    my $after = $length - $offset - $size;
    return if $after < 0;

    return substr($fill x $length, 0, $offset) . $unit
         . substr($fill x $length, 0, $after);
}

sub matches {
    my ($literal, $subject, $modifier, $context) = @_;

    my ($template, $before, $after) = @{$contexts{$context}};
    my @parts = $literal;
    if ($context eq 'groups') {
        my $half = length($literal) >> 1;
        @parts = (substr($literal, 0, $half), substr($literal, $half));
    }
    my $pattern = sprintf $template, @parts;
    $subject = ($before // '') . $subject . ($after // '');

    my $matched = eval { $subject =~ /(?$modifier:$pattern)/ ? 1 : 0 };
    return $matched // "died: $@";
}

# Try one fold with one modifier.  Returns what failed, how many cases there
# were, and the results in order.
sub try_fold {
    my ($fold, $modifier) = @_;

    my ($letters, $char) = @$fold;
    my $size = length $letters;
    my $results = "";
    my ($cases, @failed) = (0);

    # Repeating the first letter gives runs of 's' or 'f' that can't be split
    # anywhere, and repeating them all gives one that sometimes can
    my %fills = map { $_ => 1 } substr($letters, 0, 1), $letters;

    for my $fill (sort keys %fills) {
        my $period = length $fill;

        for my $length (@lengths) {
            my %offsets = map { $_ => 1 }
                          0 .. 2, $length - $size,
                          map { $_ - 3 .. $_ + 1 } 255, 256, 510, 512;

            for my $offset (sort { $a <=> $b } keys %offsets) {
                my @long = map { literal($fill, $length, $offset, $_, $size) }
                               $letters, $char;
                next unless @long;

                # Keep what is at the edges, and the phase of the fill
                my ($short_before, $short_after)
                    = map { $_ <= 2 ? $_ : 4 * $period + $_ % $period }
                          $offset, $length - $offset - $size;
                my @short = map { literal($fill,
                                          $short_before + $size + $short_after,
                                          $short_before, $_, $size) }
                                $letters, $char;

                for my $direction (0, 1) {
                    for my $encodings (0 .. 3) {
                        my @args;
                        for my $strings (\@long, \@short) {
                            my ($literal, $subject)
                                = @$strings[ $direction, ! $direction ];
                            $encodings & 1
                                ? utf8::upgrade($literal)
                                : utf8::downgrade($literal, 1) || next;
                            $encodings & 2
                                ? utf8::upgrade($subject)
                                : utf8::downgrade($subject, 1) || next;
                            push @args, [ $literal, $subject ];
                        }
                        next unless @args == 2;

                        for my $context (sort keys %contexts) {
                            # A lookbehind can look at 255 characters at most,
                            # and some of these letters can match several
                            next if $context eq 'lookbehind' && $length > 128;

                            # Enough of these to see each side of the limits
                            next if $context ne 'anchored' && $offset > 1
                                    && $offset % 4 != 3;

                            my ($got, $want)
                                = map { matches(@$_, $modifier, $context) }
                                      @args;
                            $cases++;
                            $results .= $got;
                            next if $got eq $want;

                            push @failed, sprintf
                                "%d letters, offset %d, %s in the %s,"
                              . " %s pattern, %s subject, %s: got %s, want %s",
                                $length, $offset,
                                $direction ? ("folded", "subject")
                                           : ("folded", "pattern"),
                                $encodings & 1 ? "UTF-8" : "byte",
                                $encodings & 2 ? "UTF-8" : "byte",
                                $context, $got, $want;
                        }
                    }
                }
            }
        }
    }

    return (\@failed, $cases, $results);
}

# The compiler is selected at process startup, so each has its own process
if (@ARGV && $ARGV[0] eq 'record') {
    my (undef, $locale) = @ARGV;

    if ($locale) {
        POSIX::setlocale(&POSIX::LC_CTYPE, $locale) or die "no $locale";
    }

    for my $modifier ($locale ? 'il' : qw(iu id iaa)) {
        for my $fold (@folds) {
            my ($failed, $cases, $results) = try_fold($fold, $modifier);

            print "# result\t/$modifier $fold->[2]\t$cases\t",
                  unpack("%32C*", $results), ":", $results =~ tr/1//,
                  "\t", scalar(@$failed), "\t",
                  join("; ", splice @$failed, 0, 3) =~ s/\s+/ /gr, "\n";
        }
    }

    print "# complete\n";
    exit;
}

skip_all_if_miniperl('miniperl always uses the core engine');

my %locales = ("" => "no locale");
if (locales_enabled('LC_CTYPE')) {
    my $utf8 = find_utf8_ctype_locale();
    my $turkic = find_utf8_turkic_locale();
    $locales{$utf8} = "UTF-8 locale" if defined $utf8;
    $locales{$turkic} = "Turkic locale" if defined $turkic;
}

for my $locale (sort keys %locales) {
    my @compilers;

    for my $mode (0, 1) {
        local $ENV{PERL_NUREX} = $mode;
        my $out = runperl(progfile => 're/fold_long.t',
                          args => [ 'record', length $locale ? $locale : () ],
                          stderr => 1);
        like($out, qr/# complete\s*\z/,
             "$locales{$locale}, compiler $mode ran to its end");

        my %results;
        while ($out =~ /^# result\t(.*)$/mg) {
            my ($name, $cases, $matched, $failures, $first)
                = split /\t/, $1, -1;

            ok($cases, "$locales{$locale}, compiler $mode, $name: has cases");
            is($failures, 0,
               "$locales{$locale}, compiler $mode, $name: same as when short")
                or diag($first);
            $results{$name} = "$cases $matched";
        }
        push @compilers, \%results;
    }

    is(join("\n", map { "$_ $compilers[1]{$_}" } sort keys %{$compilers[1]}),
       join("\n", map { "$_ $compilers[0]{$_}" } sort keys %{$compilers[0]}),
       "$locales{$locale}: the compilers agree");
}

done_testing();
