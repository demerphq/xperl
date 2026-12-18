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
{
    my $languages = $conf->{languages};
    is($languages->{is}{cardinal}, 'cardinal_icelandic', 'example names the rule');
    is($languages->{de}{cardinal}, $languages->{en}{cardinal},
        'languages sharing an integer rule share its name');
    is($languages->{tlh}{cardinal}, 'cardinal_other_only',
        'a language outside CLDR can explicitly select other');
    my $russian = $conf->{plural_rules}{$languages->{ru}{cardinal}};
    is(join(' ', @{$russian->{forms}}), 'one few many',
        'Russian translation choices exclude the fractional other form');

    my $model = Diag::Plural::compile();
    my $names = { cardinal => {}, ordinal => {} };
    my ($profiles) = Diag::Plural::catalog_rules($model, { is => {} }, $names);
    is($profiles->{is}{cardinal}, 'cardinal_lang_is',
        'a new rule works without a descriptive name');
    eval { Diag::Plural::catalog_rules($model, { zz => {} }, $names) };
    like($@, qr/No CLDR cardinal rule/, 'unknown languages require an override');
    eval { Diag::Plural::catalog_rules($model, { en => { ordinal => 'typo' } }, $names) };
    like($@, qr/Invalid plural override/, 'reject a misspelled override');
    $names->{cardinal} = { english => 'en', german => 'de' };
    eval { Diag::Plural::catalog_rules($model, { en => {} }, $names) };
    like($@, qr/Duplicate cardinal name/, 'reject two names for one rule');
    $names->{cardinal} = { other_only => 'en' };
    eval { Diag::Plural::catalog_rules($model, { en => {} }, $names) };
    like($@, qr/Invalid cardinal rule name/, 'reserve the single-form rule name');
}

{
    use builtin qw(cardinal_plural_form ordinal_plural_form);
    no warnings 'experimental::builtin';
    require './regen/diag.pl';
    require './regen/diag_translate.pm';

    my @counts = (0 .. 200, 800, 999999, 1000000, 1000001, 2000000);
    for my $lang (sort keys %{$conf->{languages}}) {
        for my $kind (qw(cardinal ordinal)) {
            my $query = $kind eq 'cardinal'
                ? \&cardinal_plural_form : \&ordinal_plural_form;
            my $resolve = Diag::Translation::compiled_plural_rule($conf, $lang, $kind);
            my $override = $index->{languages}{$lang}{$kind};
            my @wrong = grep {
                $resolve->($_) ne ($override // $query->($lang, $_))
            } @counts;
            is(join(' ', @wrong), '', "$lang $kind translation categories agree with CLDR or override");
        }
    }
}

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
{
    my %by_code = map { $_->{code} => $_ } @$diagnostics;
    my $relation = sub { Diag::Migration::diagnostic_relation($conf, $_[0]) };
    my $carrier = $by_code{ERROR_USER_REFERENCE};
    is($relation->($carrier), 'wrapper', 'a thrown reference has a carrier');
    is($carrier->{payload}, 'object', 'the carrier names the original object');
    is($relation->($by_code{ERROR_FATALIZED_WARNING_WRAPPER}), 'wrapper',
        'a fatalized warning wraps its contents');
    is($relation->($by_code{ERROR_USER_TEXT}), 'condition',
        'a text exception is a condition despite its opaque payload tag');
    is($relation->($by_code{ERROR_OBJECT_COMPOSITION_FAILED}), 'context',
        'the composition summary introduces the individual errors');
    is($relation->($by_code{ERROR_PROPAGATION_RETHROW_CONTEXT}), 'annotation',
        'a rethrow location explains the original failure');
    my $note = $by_code{NOTE_CONTEXT_LOCATION};
    is($relation->($note), 'annotation', 'a render-only Note can have fatal severity');
    my $hint = $by_code{NOTE_HINT_STACK_UNWIND_DEFERRED};
    is($relation->($hint), 'annotation',
        'NOTE severity suffices without an explicit class');

    # The same property name can be a suffix or the owner of the cause.
    eval q{qr'\p{NoSuchPropertyNameForTest}'};
    my $pattern = ${^ERROR_OBJ}->contents->[0];
    is($relation->($by_code{$pattern->code}), 'context',
        'the pattern location exposes the property error');
    my $suffix = $pattern->find_diagnostic('ERROR_UNICODE_PROPERTY_CONTEXT_NAME');
    is($relation->($by_code{$suffix->code}), 'annotation',
        'the property name following a compile error is a suffix');

    eval q{my $p = qr/\p{IsNoSuchPropertyForTest}/; "a" =~ $p};
    my $runtime = ${^ERROR_OBJ}->contents->[0];
    is($runtime->code, 'ERROR_UNICODE_PROPERTY_CONTEXT_RUNTIME_NAME',
        'a deferred property lookup reports its name at runtime');
    is($relation->($by_code{$runtime->code}), 'context',
        'the runtime name exposes the underlying failure');
    is($relation->($by_code{$runtime->contents->[0]->code}), 'condition',
        'a missing property definition is a condition');

    # A parser suggestion can be promoted even alongside a syntax error.
    eval q{use warnings FATAL => 'syntax'; m/$0[
==0/};
    my $wrapper = ${^ERROR_OBJ}->find_diagnostic('ERROR_FATALIZED_WARNING_WRAPPER');
    my $suggestion = $wrapper->contents->[0]->code;
    is($suggestion, 'WARNING_SYNTAX_RUNAWAY_MULTILINE_STRING_SUGGESTION',
        'the runaway string suggestion can be fatalized');
    is($relation->($by_code{$suggestion}), 'condition',
        'a fatalized suggestion remains eligible for selection');

    for my $code (qw(
        ERROR_LOAD_CONTEXT_H2PH_HINT ERROR_LOAD_CONTEXT_HEADER_SUFFIX_HINT
        ERROR_LOAD_CONTEXT_INC_ENTRIES_CHECKED ERROR_LOAD_CONTEXT_MODULE_INSTALL_HINT
        ERROR_OBJECT_COMPOSITION_INHERITANCE_C3_MERGE_RESULT_CONTEXT
        ERROR_OBJECT_COMPOSITION_INHERITANCE_C3_PARENT_CONFLICT_CONTEXT
        ERROR_PROPAGATION_EVAL_CONTEXT ERROR_UNICODE_PROPERTY_CONTEXT_EXPANSION
    )) {
        is($relation->($by_code{$code}), 'annotation', "$code explains another failure");
    }
    for my $code (qw(
        ERROR_PHASE_CALL_QUEUE_ABORTED ERROR_COMPILATION_FILE_HAS_ERRORS
        ERROR_COMPILATION_TOO_MANY_ERRORS ERROR_UNICODE_CHARACTER_NAME_FAILURE_AT_PATTERN
    )) {
        is($relation->($by_code{$code}), 'context', "$code reports a higher-level failure");
    }
    for my $code (qw(
        ERROR_COMPILATION_UNCLASSIFIED_PARSER_CONTEXT ERROR_COMPILATION_FAILED
        WARNING_SYNTAX_CONTROL_ESCAPE_PRINTABLE_RESULT
    )) {
        is($relation->($by_code{$code}), 'condition', "$code can stand alone");
    }

    for my $case (
        [$carrier, {relation => 'cause'}, qr/invalid relation/],
        [$carrier, {relation => 'condition'}, qr/needs a wrapper/],
        [$carrier, {payload => 'missing'}, qr/must name an sv parameter/],
        [$carrier, {params => [{name => 'object', type => 'text'}]}, qr/must name an sv parameter/],
        [$note, {relation => 'context'}, qr/must be an annotation/],
        [$hint, {emit => {api => 'CROAK'}}, qr/annotation via CROAK/],
        [$hint, {emit => {api => 'APPEND_EXCEPTION', aliases => ['DIE']}}, qr/annotation via DIE/],
    ) {
        my ($base, $changes, $error) = @$case;
        my $bad = { %$base, %$changes };
        my $entries = { $bad->{severity} => { $bad->{kind} => { $bad->{code} => $bad } } };
        eval { Diag::Migration::diagnostics({ %$conf, diagnostics => $entries }) };
        like($@, qr/\Q$bad->{code}\E.*$error/, "reject $bad->{code} with $error");
    }
}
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

# Check the stamp outside the checkout so this test cannot prime the
# next regeneration or interfere with a concurrent --tap run.
{
    require './regen/diag_stamp.pm';
    require Cwd;
    my $root = Cwd::getcwd();
    my $dir = File::Temp::tempdir(CLEANUP => 1);
    chdir $dir or die $!;
    mkdir 'regen' or die $!;
    my $write = sub {
        open my $fh, '>:raw', $_[0] or die $!;
        print $fh $_[1];
        close $fh or die $!;
    };
    $write->('input', 'one');
    $write->('output', 'first');
    my $state = {
        inputs => ['input'], outputs => ['output'],
        before => Diag::Stamp::fingerprint('input'),
    };
    ok(!Diag::Stamp::matches($state), 'missing stamp requires regeneration');
    Diag::Stamp::save($state);
    ok(Diag::Stamp::matches($state), 'unchanged inputs and outputs match');
    $write->('input', 'two');
    Diag::Stamp::save($state);
    $state->{before} = Diag::Stamp::fingerprint('input');
    ok(!Diag::Stamp::matches($state), 'an edit during generation invalidates the stamp');
    Diag::Stamp::save($state);
    ok(Diag::Stamp::matches($state), 'a successful rebuild updates the stamp');
    $write->('output', 'other');
    ok(!Diag::Stamp::matches($state), 'same-size output edits require regeneration');
    unlink 'output' or die $!;
    ok(!Diag::Stamp::matches($state), 'missing outputs require regeneration');
    chdir $root or die $!;
}
