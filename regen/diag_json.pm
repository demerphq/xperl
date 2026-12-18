package Diag::JSON;
use strict;
use warnings;
use JSON::PP ();
use Encode qw(encode);

# Keep one writer so the availability of XS cannot change a diff.
my $writer = JSON::PP->new->canonical->pretty->space_before(0)->indent_length(2);
my @fields = qw(number severity kind class relation payload tags message args selectors dynamic emit api name type format_str);
my %order;
@order{@fields} = 0 .. $#fields;
$writer->sort_by(sub {
    ($order{$JSON::PP::a} // 100) <=> ($order{$JSON::PP::b} // 100)
        || $JSON::PP::a cmp $JSON::PP::b;
});

my $reader = eval { require Cpanel::JSON::XS; Cpanel::JSON::XS->new->utf8 }
    || JSON::PP->new->utf8;

# Older JSON::PP silently replaces duplicate members. Count keys in
# successfully parsed input and compare with the objects it returned.
my $members;
if ($reader->can('allow_dupkeys')) {
    $reader->allow_dupkeys(0);
}
else {
    $reader->filter_json_object(sub {
        $members += keys %{$_[0]};
        return $_[0];
    });
}

sub read_file {
    my ($path) = @_;
    open my $fh, '<:raw', $path or die "Cannot open $path: $!\n";
    local $/;
    my $bytes = <$fh>;
    $members = 0;
    my $data = eval { $reader->decode($bytes) };
    die "$path: $@" if $@;
    unless ($reader->can('allow_dupkeys')) {
        my $keys = 0;
        while ($bytes =~ /"(?:[^"\\]++|\\.)*"\s*(:?)/g) {
            ++$keys if length $1;
        }
        die "$path: duplicate object key\n" unless $keys == $members;
    }
    return $data;
}

sub escape_char {
    my ($n) = @_;
    return sprintf '\u%04x', $n if $n <= 0xffff;
    $n -= 0x10000;
    return sprintf '\u%04x\u%04x', 0xd800 + ($n >> 10), 0xdc00 + ($n & 1023);
}

sub render {
    my ($value) = @_;
    my $text = $writer->encode($value);
    # A simple argument fits on one line. Restrict this to identifier values.
    $text =~ s!\{\n +("name": "\w+",)\n +("type": "\w+"(?:,\n +"format_str": "\w+")?)\n +\}!{ $1 $2 }!g;
    $text =~ s!(\{ "name": "\w+", "type": "\w+",)\n +!$1 !g;
    # Keep invisible characters distinguishable from ordinary spaces.
    $text =~ s/((?![ \n])[\p{C}\p{Z}\p{Default_Ignorable_Code_Point}])/escape_char(ord $1)/ge;
    return encode('UTF-8', $text);
}

1;
