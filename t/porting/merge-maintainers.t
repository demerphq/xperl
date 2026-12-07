#!./perl -w

# Test Porting/merge_maintainers, the git merge driver for
# Porting/Maintainers.pl, on small synthetic versions of the file and on
# the real one.

BEGIN {
    @INC = '..' if -f '../TestInit.pm';
}
use TestInit qw(T); # T is chdir to the top level
use strict;
use warnings;
use Config;
use File::Temp ();

require './t/test.pl';

skip_all("Cross-compiling, the entire source might not be available")
    if $Config{usecrosscompile};

my $DRIVER = 'Porting/merge_maintainers';
my $tmpdir = File::Temp->newdir();

my $have_git = do {
    my $v = `git --version 2>&1`;
    $? == 0 && $v =~ /^git version/;
};

sub spew {
    my ($file, $text) = @_;
    open my $fh, '>:raw', $file or die "Can't write $file: $!";
    print {$fh} $text;
    close $fh or die "Can't close $file: $!";
}

sub slurp {
    my ($file) = @_;
    open my $fh, '<:raw', $file or die "Can't read $file: $!";
    local $/;
    return scalar <$fh>;
}

sub run_driver {
    my ($base, $ours, $theirs, @opt) = @_;

    my %file;
    for (['base', $base], ['ours', $ours], ['theirs', $theirs]) {
        $file{$_->[0]} = "$tmpdir/$_->[0]";
        spew($file{$_->[0]}, $_->[1]);
    }

    system $^X, '-Ilib', $DRIVER, '--quiet', @opt,
        @file{qw(base ours theirs)}, 'Porting/Maintainers.pl';

    return ($? >> 8, slurp($file{ours}));
}

sub merges {
    my ($name, $base, $ours, $theirs, $want) = @_;

    my ($rc, $got) = run_driver($base, $ours, $theirs, '--no-fallback');
    is($rc, 0, "$name: merged");
    is($got, $want, "$name: result");
}

sub declines {
    my ($name, $base, $ours, $theirs) = @_;

    my ($rc, $got) = run_driver($base, $ours, $theirs, '--no-fallback');
    is($rc, 1, "$name: declined");
    is($got, $ours, "$name: ours left alone");
}

# Build a Maintainers.pl with the given entries, in order. Each entry is
# a name and the text of its fields.
my $PROLOGUE = <<'EOT';
package Maintainers;

use strict;
use warnings;

our @IGNORABLE = qw(README);

our %Modules = (
EOT

my $EPILOGUE = <<'EOT';
);

for (keys %Modules) {
    $Modules{$_}{UPSTREAM} //= 'blead';
}

1;
EOT

sub entry {
    my ($name, $files, @extra) = @_;
    return join '', "\n    '$name' => {\n",
        "        'FILES' => q[$files],\n",
        map({ "        $_\n" } @extra),
        "    },\n";
}

sub file {
    my (%opt) = @_;
    return ($opt{prologue} // $PROLOGUE) . join('', @{ $opt{entries} })
         . ($opt{epilogue} // $EPILOGUE);
}

my %e = (
    A => entry('A', 'lib/A.pm'),
    B => entry('B', 'lib/B.pm'),
    C => entry('C', 'lib/C.pm'),
    D => entry('D', 'lib/D.pm'),
);
my %changed = (
    A => entry('A', 'lib/A.pm lib/A'),
    B => entry('B', 'lib/B.pm', "'EXCLUDED' => [ qr{^t/} ],"),
    C => entry('C', 'lib/C.pm', "'CUSTOMIZED' => [ 'C.pm' ],"),
);
my $other_b = entry('B', 'lib/B.pm lib/B');
my $base = file(entries => [ @e{qw(A B C)} ]);

# Additions

merges('added on one side',
       $base, $base, file(entries => [ @e{qw(A B C D)} ]),
       file(entries => [ @e{qw(A B C D)} ]));

merges('added on one side, changed next to it on the other',
       $base,
       file(entries => [ @e{qw(A B)}, $changed{C} ]),
       file(entries => [ @e{qw(A B C D)} ]),
       file(entries => [ @e{qw(A B)}, $changed{C}, $e{D} ]));

merges('added identically on both sides',
       $base,
       file(entries => [ @e{qw(A B C D)} ]),
       file(entries => [ @e{qw(A B C D)} ]),
       file(entries => [ @e{qw(A B C D)} ]));

declines('added on both sides with different text',
         $base,
         file(entries => [ @e{qw(A B C D)} ]),
         file(entries => [ @e{qw(A B C)}, entry('D', 'lib/D') ]));

merges('added in different places on each side',
       $base,
       file(entries => [ $e{A}, entry('AA', 'lib/AA.pm'), @e{qw(B C)} ]),
       file(entries => [ @e{qw(A B C D)} ]),
       file(entries => [ $e{A}, entry('AA', 'lib/AA.pm'),
                         @e{qw(B C D)} ]));

my %new = map { $_ => entry($_, "lib/$_.pm") } qw(BA BB BC);

merges('added in the same place on both sides',
       $base,
       file(entries => [ @e{qw(A B C D)} ]),
       file(entries => [ @e{qw(A B C)}, entry('E', 'lib/E.pm') ]),
       file(entries => [ @e{qw(A B C D)}, entry('E', 'lib/E.pm') ]));

merges('added in the same place, ours sorting after theirs',
       $base,
       file(entries => [ @e{qw(A B)}, $new{BC}, $e{C} ]),
       file(entries => [ @e{qw(A B)}, @new{qw(BA BB)}, $e{C} ]),
       file(entries => [ @e{qw(A B)}, @new{qw(BA BB BC)}, $e{C} ]));

merges('added in the same place, interleaved',
       $base,
       file(entries => [ @e{qw(A B)}, @new{qw(BA BC)}, $e{C} ]),
       file(entries => [ @e{qw(A B)}, $new{BB}, $e{C} ]),
       file(entries => [ @e{qw(A B)}, @new{qw(BA BB BC)}, $e{C} ]));

declines('added in the same place, out of alphabetical order',
         $base,
         file(entries => [ @e{qw(A B)}, @new{qw(BC BA)}, $e{C} ]),
         file(entries => [ @e{qw(A B)}, $new{BB}, $e{C} ]));

declines('added in the same place, outside its neighbours',
         $base,
         file(entries => [ @e{qw(A B C)}, $e{D} ]),
         file(entries => [ @e{qw(A B C)}, entry('BZ', 'lib/BZ.pm') ]));

# Removals

merges('removed on one side',
       $base, $base, file(entries => [ @e{qw(A C)} ]),
       file(entries => [ @e{qw(A C)} ]));

declines('removed on one side, changed on the other',
         $base,
         file(entries => [ $e{A}, $changed{B}, $e{C} ]),
         file(entries => [ @e{qw(A C)} ]));

# Changes

merges('changed on each side',
       $base,
       file(entries => [ $changed{A}, @e{qw(B C)} ]),
       file(entries => [ $e{A}, $changed{B}, $e{C} ]),
       file(entries => [ @changed{qw(A B)}, $e{C} ]));

declines('changed differently on both sides',
         $base,
         file(entries => [ $e{A}, $changed{B}, $e{C} ]),
         file(entries => [ $e{A}, $other_b, $e{C} ]));

declines('order changed',
         $base,
         file(entries => [ @e{qw(B A C)} ]),
         file(entries => [ @e{qw(A B)}, $changed{C} ]));

# Comments above an entry travel with it.
{
    my $commented = "\n    # About B\n" . substr $e{B}, 1;
    merges('a comment belongs to the entry below it',
           $base,
           file(entries => [ $e{A}, $commented, $e{C} ]),
           file(entries => [ @e{qw(A B)}, $changed{C} ]),
           file(entries => [ $e{A}, $commented, $changed{C} ]));
}

# The text around %Modules

{
    (my $prologue = $PROLOGUE) =~ s/README/README TODO/;
    (my $epilogue = $EPILOGUE) =~ s/blead/cpan/;

    merges('prologue changed on one side',
           $base,
           file(prologue => $prologue, entries => [ @e{qw(A B C)} ]),
           file(entries => [ $e{A}, $changed{B}, $e{C} ]),
           file(prologue => $prologue,
                entries => [ $e{A}, $changed{B}, $e{C} ]));

    (my $other = $PROLOGUE) =~ s/README/README NEWS/;
    declines('prologue changed differently on both sides',
             $base,
             file(prologue => $prologue, entries => [ @e{qw(A B C)} ]),
             file(prologue => $other, entries => [ @e{qw(A B C)} ]));

    # The epilogue changes every evaluated entry on one side, while the
    # other side changes an entry's text: the evaluated result doesn't
    # match a merge of the evaluated versions.
    declines('evaluated %Modules would not match',
             $base,
             file(epilogue => $epilogue, entries => [ @e{qw(A B C)} ]),
             file(entries => [ $e{A}, $changed{B}, $e{C} ]));
}

# Checks on the merged file

declines('merged result that warns',
         $base, $base,
         file(entries => [ @e{qw(A B C)},
                           entry('D', 'lib/D.pm', "'X' => undef . 'x',") ]));

# Files we don't understand

{
    my $t = file(entries => [ @e{qw(A B C D)} ]);

    declines('duplicate entries',
             $base, file(entries => [ @e{qw(A B C B)} ]), $t);

    (my $bad = $base) =~ s/^    \},\n(?=\);)/    }\n/m;
    declines('an entry without its closing line', $base, $bad, $t);

    (my $odd = $base) =~ s/^    'B' => \{/    B => {/m;
    declines('an unquoted name', $base, $odd, $t);

    (my $outdented = $base) =~ s/^(        'FILES' => q\[lib\/B)/  'FILES' => q[lib\/B/m;
    declines('an outdented line in an entry', $base, $outdented, $t);

    declines('no %Modules', $base, "1;\n", $t);
}

# Line endings

{
    my ($b, $o, $t, $want) = map { s/\n/\r\n/gr }
        $base,
        file(entries => [ $changed{A}, @e{qw(B C)} ]),
        file(entries => [ @e{qw(A B C D)} ]),
        file(entries => [ $changed{A}, @e{qw(B C D)} ]);
    merges('CRLF line endings are kept', $b, $o, $t, $want);
}

# The real file merges with itself and with a simple change.

{
    my $real = slurp('Porting/Maintainers.pl');
    merges('Porting/Maintainers.pl with itself', $real, $real, $real, $real);

    my $new = "\n    'Some::Module' => {\n"
            . "        'FILES' => q[dist/Some-Module],\n    },\n";
    my $added = $real =~ s/^(    \},\n)(\n?\);$)/$1$new$2/mr;
    my ($first) = $real =~ /^    '([^']+)' => \{$/m;
    my $changed = $real =~ s/^(    '\Q$first\E' => \{\n)/$1        'X' => 1,\n/mr;
    my $both = $added =~ s/^(    '\Q$first\E' => \{\n)/$1        'X' => 1,\n/mr;

    merges('Porting/Maintainers.pl with an entry added and another changed',
           $real, $changed, $added, $both);
}

SKIP: {
    skip("git is not available", 2) unless $have_git;

    my ($rc, $got) = run_driver(
        $base,
        file(entries => [ $e{A}, $changed{B}, $e{C} ]),
        file(entries => [ $e{A}, $other_b, $e{C} ]),
    );
    is($rc, 1, 'conflicting changes leave a conflict');
    like($got, qr/^<{7} ours\n.*^={7}\n.*^>{7} theirs$/sm,
         'with the usual conflict markers');
}

done_testing();
