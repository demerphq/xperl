#!./perl

BEGIN {
    @INC = -f './TestInit.pm' ? ('.') : ('..');
}
use TestInit qw(T);
use strict;
use warnings;
use File::Temp ();
use Scalar::Util qw(refaddr);
require './t/test.pl';
require './regen/diag_catalog.pm';
plan('no_plan');

my $index = Diag::Catalog::index_data();
my @definitions = sort map { "diag/definitions/$_.json" } @{$index->{definitions}};
is(join(' ', sort glob 'diag/definitions/*.json'), join(' ', @definitions),
    'every definition file is registered exactly once');

my $conf = Diag::Catalog->load();
my $words = Diag::Catalog::operations();
my @mismatches;
for my $path (@definitions) {
    my $entries = Diag::JSON::read_file($path);
    for my $code (sort keys %$entries) {
        my $entry = $entries->{$code};
        my $diag = $conf->{diagnostics}{$entry->{severity}}{$entry->{kind}}{$code};
        my $roundtrip = Diag::Catalog::definition($diag, $conf->{common});
        push @mismatches, $code
            if Diag::JSON::render($roundtrip) ne Diag::JSON::render($entry);
    }
}
is(join(' ', @mismatches), '', 'definitions survive assembly and extraction');

my $diagnostics = Diag::Migration::diagnostics($conf);
my @bindings = map { values %{$_->{operation_words} || {}} } @$diagnostics;
my $domain = $conf->{common}{operation_word_opcodes};
ok(scalar(grep { refaddr($_->{operations}) == refaddr($domain) } @bindings),
    'bindings share the named opcode domain');

my $changes = Diag::Catalog::translation_changes($conf, $words);
is(join(' ', sort keys %$changes), '', 'assembled language files round trip unchanged');

my ($diag) = grep { defined $_->{message_template}{de} && !ref $_->{message_template}{de} } @$diagnostics;
$diag->{message_template}{de} .= '!';
$words->{languages}{fr}{words}{add}{forms}{default} .= '!';
$changes = Diag::Catalog::translation_changes($conf, $words);
is(join(' ', sort keys %$changes), 'diag/languages/de/messages.json diag/languages/fr/operations.json',
    'imports only write the two edited dictionaries');

my $english = Diag::Catalog->load(languages => [], skip_documentation => 1);
ok(!exists $english->{documentation}, 'class queries can omit documentation');
my $entry = $english->{diagnostics}{$diag->{severity}}{$diag->{kind}}{$diag->{code}};
is(join(' ', keys %{$entry->{message}{templates}}), 'en', 'English can load independently');

my ($fh, $path) = File::Temp::tempfile(UNLINK => 1);
print $fh '{"code":1,"c\u006fde":2}';
close $fh or die $!;
eval { Diag::JSON::read_file($path) };
like($@, qr/duplicate/i, 'duplicate object keys are rejected after decoding escapes');

my $text = Diag::JSON::render(["a\x{200b}b", "\x{e9}", '\\u200b']);
is($text, qq{[\n  "a\\u200bb",\n  "\xc3\xa9",\n  "\\\\u200b"\n]\n},
    'escape invisible characters and preserve readable UTF-8 and literal backslashes');
