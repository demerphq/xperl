#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib', '.');
    skip_all_if_miniperl('miniperl cannot load the debug regex engine');
    skip_all_without_unicode_tables();
}

use strict;
use warnings;
use Config;

my $ri = "\x{1F1E6}";
my $other = "\x{1F600}";
my @boundaries = (qr/\b{gcb}/, qr/\b{wb}/);

sub positions {
    my ($subject, $pattern) = @_;
    pos($$subject) = 0;
    my @positions;
    push @positions, pos($$subject) while $$subject =~ /$pattern/g;
    return join ',', @positions;
}

for my $length (1 .. 13) {
    my $s = $ri x $length;
    my @clusters = $s =~ /\X/g;
    is(join('|', @clusters),
       join('|', (map { $ri x 2 } 1 .. int($length / 2)),
                 ($length % 2 ? $ri : ())),
       "RI clusters at length $length");

    # A singleton has no RI pair to cache.  Check its assertions below
    # without relying on the start-class scanner to find the end boundary.
    next if $length == 1;

    my @expected = (map { 2 * $_ } 0 .. int($length / 2));
    push @expected, $length if $length % 2;
    for my $pattern (@boundaries) {
        is(positions(\$s, $pattern), join(',', @expected),
           "$pattern RI boundaries at length $length");
    }
}

{
    my $s = $ri;
    for my $pattern (@boundaries) {
        for my $offset (0, 1) {
            pos($s) = $offset;
            ok($s =~ /\G$pattern/gc,
               "$pattern singleton RI boundary at $offset");
        }
    }
}

{
    my $s = $ri x 12;
    for my $start (5, 9, 3, 7, 1) {
        pos($s) = $start;
        $s =~ /\G(\X)/g;
        is($1, $ri, "cluster at odd RI offset $start");
        for my $pattern (@boundaries) {
            pos($s) = $start;
            ok($s =~ /\G(?!$pattern)/gc,
               "$pattern does not restart pairing at offset $start");
        }
    }
}

for my $ignored ("\x{301}", "\x{200C}", "\x{200D}") {
    my $s = join $ignored, ($ri) x 4;
    is(positions(\$s, $boundaries[0]), '0,2,4,6,7',
       'ignored word characters interrupt the grapheme RI run');
    is(positions(\$s, $boundaries[1]), '0,4,7',
       'word boundaries ignore Extend and ZWJ between indicator letters');
    is(positions(\$s, $boundaries[0]), '0,2,4,6,7',
       'word checkpoint does not change grapheme parity');
}

{
    my $s = join "\x{2060}", ($ri) x 4;
    is(positions(\$s, $boundaries[1]), '0,4,7',
       'word boundaries ignore Format between RIs');
    is(positions(\$s, $boundaries[0]), '0,1,2,3,4,5,6,7',
       'Format is a grapheme Control and interrupts RI pairing');
}

{
    my $s = ($ri x 2) . ' ' . ($ri x 30);
    for my $pattern (@boundaries) {
        pos($s) = 32;
        $s =~ /\G$pattern/gc;
        pos($s) = 1;
        ok($s =~ /\G(?!$pattern)/gc,
           "$pattern near the start after a checkpoint in a later run");
    }
}

for my $pattern (@boundaries) {
    for my $case (
        ['lvalue substr replacement',
         sub { substr($_[0], 0, 1) = $other }, '0,1,3,5,6'],
        ['substitution',
         sub { $_[0] =~ s/\A$ri/$other/ }, '0,1,3,5,6'],
        ['four-argument substr replacement',
         sub { substr($_[0], 0, 1, $other) }, '0,1,3,5,6'],
        ['substr insertion',
         sub { substr($_[0], 0, 0, $ri) }, '0,2,4,6,7'],
        ['substr deletion',
         sub { substr($_[0], 0, 1, '') }, '0,2,4,5'],
        ['lvalue substr replacement inside the run',
         sub { substr($_[0], 2, 2) = $other . $ri }, '0,2,3,5,6'],
        ['four-argument substr replacement inside the run',
         sub { substr($_[0], 2, 2, $other . $ri) }, '0,2,3,5,6'],
    ) {
        my ($name, $change, $expected) = @$case;
        my $s = $ri x 6;
        is(positions(\$s, $pattern), '0,2,4,6',
           "$pattern warm the subject cache");
        $change->($s);
        is(positions(\$s, $pattern), $expected,
           "$pattern invalidate after $name");
    }

    my $s = $ri x 6;
    positions(\$s, $pattern);
    my $copy = $s;
    substr($copy, 0, 1) = $other;
    is(positions(\$copy, $pattern), '0,1,3,5,6',
       "$pattern copied subject has independent parity");
    is(positions(\$s, $pattern), '0,2,4,6',
       "$pattern original subject is unchanged");

    utf8::encode($s);
    utf8::decode($s);
    is(positions(\$s, $pattern), '0,2,4,6',
       "$pattern survives encoding conversion");

    Internals::SvREADONLY($s, 1);
    is(positions(\$s, $pattern), '0,2,4,6',
       "$pattern on a read-only subject");
}

{
    my $s = $ri x 6;
    Internals::SvREADONLY($s, 1);
    my $count = () = $s =~ /\X/g;
    is($count, 3, 'match a read-only subject without requiring COW');
}

{
    package BoundarySubject;
    sub TIESCALAR { bless { value => $_[1] }, $_[0] }
    sub FETCH { $_[0]{value} }
    sub STORE { $_[0]{value} = $_[1] }
}

{
    tie my $s, 'BoundarySubject', $ri x 6;
    for my $pattern (@boundaries) {
        is(positions(\$s, $pattern), '0,2,4,6',
           "$pattern on a get-magical subject");
    }
    $s = $other . ($ri x 5);
    for my $pattern (@boundaries) {
        is(positions(\$s, $pattern), '0,1,3,5,6',
           "$pattern after a tied subject changes");
    }
}

{
    our $localized = $ri x 6;
    positions(\$localized, $boundaries[0]);
    {
        local $localized = $other . ($ri x 5);
        is(positions(\$localized, $boundaries[0]), '0,1,3,5,6',
           'localized subject has independent parity');
    }
    is(positions(\$localized, $boundaries[0]), '0,2,4,6',
       'localization restores the original subject cache');
}

{
    my $s = ($ri x 7) . $other;
    ok($s =~ /\A((?:\X)+)(\X)(\X)\z/, 'backtrack across RI clusters');
    is($1, $ri x 6, 'greedy clusters backtrack to a pair boundary');
    is($2, $ri, 'the final unpaired RI is a cluster');
    is($3, $other, 'the non-RI suffix is a cluster');
}

{
    use re 'Debug';
    my $s = $ri x 6;
    for my $case ([qr/\X/, 3], [qr/\b{gcb}/, 4], [qr/\b{wb}/, 4]) {
        my ($pattern, $expected) = @$case;
        my $count = () = $s =~ /$pattern/g;
        is($count, $expected, "$pattern with the debug regex engine");
    }
}

for my $fixture (['GCB', $boundaries[0]], ['WB', $boundaries[1]]) {
    my ($name, $pattern) = @$fixture;
    open my $fh, '<:utf8', "../lib/unicore/auxiliary/${name}Test.txt"
        or die "Cannot read $name boundary fixtures: $!";

    while (my $line = <$fh>) {
        next unless $line =~ /\b1F1[EF][0-9A-F]\b/;
        $line =~ s/#.*//;
        my $s = '';
        my @expected;
        for my $field (split ' ', $line) {
            if ($field eq "\N{DIVISION SIGN}") {
                push @expected, length $s;
            }
            elsif ($field ne "\N{MULTIPLICATION SIGN}") {
                $s .= chr utf8::unicode_to_native(hex $field);
            }
        }

        is(positions(\$s, $pattern), join(',', @expected),
           "$name RI fixture at line $.");

        my %expected = map { $_ => 1 } @expected;
        for my $offset (reverse 0 .. length $s) {
            pos($s) = $offset;
            is(!!($s =~ /\G$pattern/gc), !!$expected{$offset},
               "$name RI fixture at line $. in reverse at $offset");
        }
    }
    close $fh;
}

SKIP: {
    skip 'XS::APItest unavailable', 7
        unless eval { require XS::APItest; 1 };

    for my $pattern (@boundaries) {
        for my $setter (0 .. 2) {
            my $s = $ri x 6;
            substr($s, 0, 1) = $ri;
            pos($s) = 3;
            $s =~ /\G$pattern/gc;

            XS::APItest::sv_set_deref(\$s, $other . ($ri x 5), $setter);
            pos($s) = 3;
            ok($s =~ /\G$pattern/gc,
               "$pattern invalidated by XS setter $setter without set-magic");
        }
    }

    my $s = $ri x 6;
    pos($s) = 3;
    $s =~ /\G\b{gcb}/gc;
    is(XS::APItest::Magic::mg_copy_count(\$s), 0,
       'boundary cache does not copy as element magic');
}

SKIP: {
    skip 'XS::APItest unavailable', 20
        unless eval { require XS::APItest; 1 };

    for my $borrowed (0, 1) {
        my $kind = $borrowed ? 'borrowed buffer' : 'exact-size buffer';
        my $can_grow = !$borrowed && $Config{ccflags} !~ /PERL_NO_COW/;
        my $subject = XS::APItest::new_uncowable_string($ri x 7, $borrowed);
        my $inspect = eval { require B; 1 };
        my $before = $inspect ? B::svref_2object($subject)->LEN : undef;

        ok(!XS::APItest::SvIsCOW($$subject), "$kind is not COW");
        ok(!XS::APItest::SvCANCOW($$subject), "$kind cannot become COW");
        my $count = () = $$subject =~ /\X/g;
        is($count, 4, "RI clusters with $kind");

        for my $pattern (@boundaries) {
            is(positions($subject, $pattern), '0,2,4,6,7',
               "$pattern with $kind");
        }
        is(!!XS::APItest::SvIsCOW($$subject), !!$can_grow,
           "$kind COW state after matching");
        is(!!XS::APItest::SvCANCOW($$subject), !!$can_grow,
           "$kind COW eligibility after matching");
        is(!!XS::APItest::Magic::has_regex_boundary_cache($$subject),
           !!$can_grow, "$kind boundary cache after matching");

        SKIP: {
            skip 'B unavailable', 2 unless $inspect;
            my $pv = B::svref_2object($subject);
            my $expected_len = $borrowed ? 0 : $pv->CUR + 1;
            is($before, $expected_len, "$kind starts with the required LEN");
            if ($can_grow) {
                cmp_ok($pv->LEN, '>', $expected_len, "$kind grows for COW");
            }
            else {
                is($pv->LEN, $expected_len, "$kind retains its LEN");
            }
        }
    }
}

SKIP: {
    skip 'no ithreads', 2 unless $Config{useithreads};
    fresh_perl_is(<<'PROG', '4:3', {}, 'cloned subjects own their caches');
use threads;
my $s = "\x{1F1E6}" x 6;
my $n = () = $s =~ /\X/g;
my $thread = threads->create(sub {
    substr($s, 0, 1) = "\x{1F600}";
    return scalar(() = $s =~ /\X/g);
});
print $thread->join(), ':', scalar(() = $s =~ /\X/g);
PROG

    skip 'XS::APItest unavailable', 1
        unless eval { require XS::APItest; 1 };
    fresh_perl_is(<<'PROG', '1:4', {}, 'borrowed fixtures stay in their interpreter');
use threads;
use XS::APItest ();
my $subject = XS::APItest::BorrowedString->new("\x{1F1E6}" x 7);
my $thread = threads->create(sub { !defined $$subject });
print $thread->join(), ':', scalar(() = $$subject =~ /\X/g);
PROG
}

done_testing();
