#!./perl

use strict;
use warnings;

my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(1);
chdir 't' if -d 't';
require './test.pl';
set_up_inc('../lib');

# Run the driver twice so the debugger sees the original source and
# the patterns we compile from its output never enter the trace.
our $check_pattern;
if (@ARGV && $ARGV[0] eq 'record') {
    shift;
    $check_pattern = sub {
        my ($id, $pat) = @_;
        no warnings;
        print STDERR "\n# begin pattern $id\n";
        my $rx = eval 'use re Debug => qw(DEPARSE PRETTY); qr' . $pat;
        print STDERR "\n# end pattern $id\n";
        return;
    };
    require './re/regexp.pl';
    print STDERR "\n# complete\n";
    exit;
}

sub value {
    return '-' unless defined $_[0];
    return '[' . join(',', unpack 'W*', $_[0]) . ']';
}

sub snapshot {
    my ($rx, $text, $global) = @_;
    no warnings qw(uninitialized regexp);
    pos($text) = 0 if $global;
    return 'miss' unless $global ? scalar($text =~ /$rx/g) : $text =~ /$rx/;
    my @fields = map { defined $_ ? $_ : '-' } @-, '/', @+, pos($text);
    push @fields, value($^N), value($+);
    for my $name (sort keys %-) {
        push @fields, value($name), map { value($_) } @{$-{$name}};
    }
    return join ' ', @fields;
}

my $trace = runperl(progfile => 're/iirex_roundtrip.t', args => ['record'],
                    stderr => 1);
die "incomplete printer run" if $? || $trace !~ /^# complete$/m;
my %printed = $trace =~ /^# begin pattern (\d+)\n(.*?)\n# end pattern \1$/msg;

$check_pattern = sub {
    my ($id, $pat, $text, $repl, $result) = @_;
    no warnings;
    my $rx = eval 'qr' . $pat;
    return if !$rx && $result eq 'c';  # Nothing to print for a syntax error.
    return "original failed to compile: $@" unless $rx;

    # Embedded Perl can compile a regex of its own before the outer one.
    my $out = $printed{$id} // '';
    $out =~ s/\A.*\n(?=  Deparsed:   )//s;
    my @forms = $out =~ /^  Deparsed:   (.*?)\n  Pretty:     (.*)\n\z/ms;
    return 'missing printer output' unless @forms;

    # A bare (?i) can change the flags reported by regexp_pattern at
    # the end of parsing. Use the modifiers on the input delimiters.
    my ($flags) = $pat =~ /([a-z]*)\z/;
    my ($source) = re::regexp_pattern($rx);
    my $wide = $text;
    utf8::upgrade($wide);
    my $global = $repl eq 'pos';
    my @expected = map { snapshot($rx, $_, $global) } $text, $wide;
    for my $mode (qw(DEPARSE PRETTY optimize)) {
        my $copy;
        if ($mode eq 'optimize') {
            # Stringification supplies a scoped pattern, as a pattern
            # quote would. Only this interface rejects embedded Perl.
            my $form = eval { re::optimize("$rx") };
            next if $@ =~ /Eval-group not allowed/;
            return "optimizer failed: $@" if $@;
            $copy = eval { qr/$form/ };
        }
        else {
            my $form = shift @forms;
            if (utf8::is_utf8($source)) {
                utf8::decode($form) or return "$mode produced invalid UTF-8";
                utf8::upgrade($form);
            }
            # The corpus includes trusted Perl code blocks.
            use re 'eval';
            $copy = eval 'qr/$form/' . $flags;
        }
        return "$mode failed to compile" unless $copy;
        my $i = 0;
        for my $input ($text, $wide) {
            my $got = snapshot($copy, $input, $global);
            my $kind = $i ? 'upgraded' : 'original';
            return "$mode ($kind) expected $expected[$i], got $got"
                if $got ne $expected[$i];
            $i++;
        }
    }
    return;
};
require './re/regexp.pl';
