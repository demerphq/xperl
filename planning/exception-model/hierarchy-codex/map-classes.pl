#!/usr/bin/env perl
use strict;
use warnings;
use FindBin qw($Bin);

my $path = shift // "$Bin/tree-dump.txt";
die "Usage: $0 [TREE-DUMP]\n" if @ARGV;

my $diagnostic = 'XPerl::Diagnostic';
my %retained = map { ("$diagnostic\::$_", 1) } qw(
    Error Error::Async Error::Async::Timeout Error::Call Error::Call::Binding
    Error::Compilation Error::FatalizedWarning Error::IO Error::Internal
    Error::Load Error::Numeric Error::Regexp Error::Strict Error::Strict::Refs
    Error::Strict::Subs Error::Strict::Vars Error::Syntax Warning Note
);
$retained{$diagnostic} = 1;

my %moved = (
    "$diagnostic\::Error::Async::Cancelled" => "$diagnostic\::Interrupt::Cancelled",
    "$diagnostic\::Error::IO::Async::Timeout" => "$diagnostic\::Error::IO::Timeout",
);
my %role = map { ("$diagnostic\::$_", 'XPerl::Diagnostic::Role::Timeout') }
    qw(Error::Async::Timeout Error::IO::Timeout);

open my $tree, '<', $path or die "Cannot open $path: $!\n";
print "# One row per registered class, including the two collector packages.\n";
print "# Proposed class is a review destination, not a per-code assignment.\n";
print "# Protected Panic moves require producer review. Render-only formats have no class.\n";
print join("\t", qw(today proposed action direct subtree warning_category roles review)), "\n";

my (@parts, %seen);
my ($count, $direct_total) = (0, 0);
while (my $line = <$tree>) {
    chomp $line;
    my ($indent, $name, $direct, $subtree, $annotation) =
        $line =~ /\A( *)(\w+) +\[(\d+)\/(\d+)\](.*)\z/
        or die "Unrecognized tree row at $path line $.: $line\n";
    my $depth = length($indent) / 2;
    die "Invalid indentation at $path line $.\n"
        if $depth != int($depth) || $depth > @parts;
    $parts[$depth] = $name;
    $#parts = $depth;

    my $class = join('::', 'XPerl', @parts);
    die "Duplicate class $class\n" if $seen{$class}++;
    die "Unexpected root $class\n" if !$depth && $class ne $diagnostic;

    my ($category) = $annotation =~ /warnings::(\w+(?:::\w+)*)/;
    my $target = $moved{$class} // $class;
    my $action = $moved{$class} ? 'move' : 'keep';
    my $review = '-';

    unless ($moved{$class} || $retained{$class}) {
        $target =~ s/::\w+\z// until $retained{$target};
        $action = 'collapse';
        $review = 'producer contract and existing isa users';
    }

    if (defined $category && $class ne "$diagnostic\::Warning") {
        $review = 'warning policy metadata and legacy category ancestry';
    }
    elsif ($class =~ /\A\Q$diagnostic\E::Error::Internal(?:::|\z)/) {
        $review = 'audit per-code Panic eligibility';
    }
    elsif ($action eq 'move') {
        $review = 'ancestry break and delivery compatibility';
    }
    elsif ($class =~ /\A\Q$diagnostic\E::Note(?:::|\z)/) {
        $review = 'explicit relation and leaf restriction';
    }

    print join("\t", $class, $target, $action, $direct, $subtree,
        $category // '-', $role{$target} // '-', $review), "\n";
    ++$count;
    $direct_total += $direct;
}
close $tree or die "Cannot close $path: $!\n";

die "Tree omits a class named by the mapping rules\n"
    if grep { !$seen{$_} } keys(%retained), keys(%moved);
die "Expected 542 diagnostic classes and 1683 assigned codes, found $count and $direct_total\n"
    unless $count == 542 && $direct_total == 1683;

# These registered packages own collections rather than diagnostic codes,
# so the diagnostic subtree dump does not contain them.
for my $collector (qw(XPerl::DiagGroup XPerl::Exception)) {
    print join("\t", $collector, $collector, 'keep', '-', '-', '-', '-', 'collector'), "\n";
}
