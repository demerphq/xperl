#!./perl

BEGIN {
    @INC = -f './TestInit.pm' ? ('.') : ('..');
}
use TestInit qw(T);
use strict;
use warnings;
use XPerl::JSON ();
require './t/test.pl';
require './regen/diag.pl';
require './regen/diag_translate.pm';

plan('no_plan');

my $progress_output = '';
open my $progress, '>', \$progress_output or die "Cannot capture translation progress: $!";
# The test helpers print TAP explicitly to STDOUT. Capture the driver's
# default-handle progress and replay it as TAP comments.
my $previous_output = select $progress;

{
    my $opaque = { code => 'OPAQUE_BOUNDARY', number => 1, dynamic => 'text' };
    my $before = Diag::Translation::fingerprint($opaque);
    my $report = Diag::Translation::audit_report( {}, [$opaque], 'fr', { entries => {} } );
    is( $report->{languages}[0]{totals}{diagnostics}, 0, 'translation audit skips opaque text boundaries' );
    is( Diag::Translation::fingerprint($opaque),
        $before, 'translation audit does not create a template on an opaque boundary' );
}

{
    my $provenance_path = tempfile();
    my $original = { version => 1, entries => { fr => { OLD => { workflow => 'repair' } } } };
    Diag::Translation::write_json( $provenance_path, $original );
    my $staged = stage_repair_provenance($provenance_path);
    is( Diag::Translation::json()->encode( Diag::Translation::read_json($provenance_path) ),
        Diag::Translation::json()->encode($original),
        'staging repair provenance leaves the published file untouched' );
    my $updated = { version => 1, entries => { fr => { NEW => { workflow => 'repair' } } } };
    Diag::Translation::write_json( $staged, $updated );
    my $failed_publish = eval { publish_repair_provenance( "$staged.missing", $provenance_path ); 1 };
    ok( !$failed_publish, 'failed provenance publication reports an error' );
    is( Diag::Translation::json()->encode( Diag::Translation::read_json($provenance_path) ),
        Diag::Translation::json()->encode($original),
        'failed provenance publication leaves prior provenance intact' );
    ok( -e $staged, 'failed provenance publication retains the staged recovery file' );
    publish_repair_provenance( $staged, $provenance_path );
    is( Diag::Translation::json()->encode( Diag::Translation::read_json($provenance_path) ),
        Diag::Translation::json()->encode($updated),
        'repair provenance becomes visible only after explicit publication' );
    ok( !-e $staged, 'published repair provenance staging file is renamed away' );
    unlink $provenance_path or die "Cannot remove test provenance $provenance_path: $!\n";
}

{
    my $audit_diag = {
        code => 'TRANSLATION_AUDIT_FIXTURE', number => 9100,
        params => [
            { name => 'kind', type => 'text', format_str => 's', selector_values => [qw(alpha beta)] },
            { name => 'value', type => 'text', format_str => 's' },
        ],
        message_selectors => ['kind'],
        selector_definitions => [
            { name => 'kind', source => 'kind', values => [qw(alpha beta)] },
        ],
        message_template => {
            en => { alpha => 'English alpha %{value}', beta => 'English beta %{value}' },
            fr => { '*' => 'French %{value}' },
        },
    };
    my $audit_conf = { languages => {}, plural_rules => {} };
    my $empty_provenance = { version => 1, entries => {} };
    my $audit = Diag::Translation::audit_diagnostic(
        $audit_conf, $audit_diag, 'fr', $empty_provenance
    );
    is( $audit->{coverage}{domain_cases}, 2,
        'translation audit measures the diagnostic selector domain' );
    is( $audit->{coverage}{fallback_cases}, 0,
        'one target wildcard provides effective coverage for all source cases' );
    is( $audit->{provenance}, 'untracked',
        'historical translations without provenance are reported as untracked' );
    $audit_diag->{message_template}{fr} = { alpha => 'Français %{value}' };
    $audit = Diag::Translation::audit_diagnostic(
        $audit_conf, $audit_diag, 'fr', $empty_provenance
    );
    is( $audit->{coverage}{fallback_cases}, 1,
        'translation audit identifies only selector cases that use English fallback' );
    is( $audit->{fallback_cases}[0]{effective_language}, 'en',
        'translation audit names the fallback language for a missing effective case' );
    my $repair_contexts = Diag::Translation::select_contexts(
        $audit_conf, [ $audit_diag ],
        { mode => 'repair', language => 'fr', provenance_file => tempfile() },
    );
    is( scalar @$repair_contexts, 1,
        'repair mode selects diagnostics with actual target-language fallback' );
    my $has_repair_reason = grep { $_ eq 'missing_effective_coverage' }
      @{ $repair_contexts->[0]{repair_reasons} };
    ok( $has_repair_reason, 'repair batch context names its coverage gap' );
    my $merged_repair_cases = Diag::Translation::preserve_repair_cases(
        {
            repair_reasons => ['missing_effective_coverage'],
            source_cases => [
                { selectors => ['alpha'], template => 'English alpha %{value}' },
                { selectors => ['beta'], template => 'English beta %{value}' },
            ],
            existing_cases => [
                { selectors => ['alpha'], template => 'Bonne traduction %{value}' },
                { selectors => ['beta'], template => 'English beta %{value}' },
            ],
        },
        [ { selectors => ['*'], template => 'Texte de secours %{value}' } ],
    );
    is( scalar @$merged_repair_cases, 2,
        'targeted repair keeps good cases and leaves an English-looking phrase for review' );
    is( $merged_repair_cases->[1]{template}, 'Bonne traduction %{value}',
        'targeted repair preserves the existing good translation leaf' );

    $audit_diag->{message_template}{fr} = { '*' => 'French %{value}' };
    my $fingerprint = Diag::Translation::source_fingerprint(
        $audit_conf, $audit_diag, 'fr'
    );
    $audit_diag->{message_template}{fr}{'*'} = 'Texte français %{value}';
    is( Diag::Translation::source_fingerprint( $audit_conf, $audit_diag, 'fr' ),
        $fingerprint, 'target wording is excluded from the source dependency fingerprint' );
    $audit_diag->{message_template}{en}{alpha} = 'Changed English %{value}';
    isnt( Diag::Translation::source_fingerprint( $audit_conf, $audit_diag, 'fr' ),
        $fingerprint, 'English source changes make dependent provenance stale' );

    my $plural_diag = {
        code => 'TRANSLATION_PLURAL_AUDIT_FIXTURE', number => 9101,
        params => [ { name => 'count', type => 'uv', format_str => 'UVuf' } ],
        message_selectors => ['count'],
        selector_definitions => [
            { name => 'count', source => 'count', plural => 'cardinal' },
        ],
        message_template => {
            en => { one => 'One item', '*' => '%{count} items' },
            fr => { one => 'Un élément', '*' => '%{count} éléments' },
        },
    };
    my $plural_conf = {
        languages => {
            en => { cardinal => 'cardinal_rule_1' },
            fr => { cardinal => 'cardinal_rule_2' },
        },
        plural_rules => {
            cardinal_rule_1 => { forms => [qw(one other)], expression => '(n) == 1 ? "one" : "other"' },
            cardinal_rule_2 => { forms => [qw(one other)], expression => '(n) <= 1 ? "one" : "other"' },
        },
    };
    my $plural_fallback_diag = {
        %$plural_diag,
        code => 'TRANSLATION_PLURAL_FALLBACK_FIXTURE', number => 9103,
        message_template => {
            en => { one => 'English singular', '*' => 'English common' },
            fr => { other => 'Texte pluriel' },
        },
    };
    my $plural_fallback_audit = Diag::Translation::audit_diagnostic(
        $plural_conf, $plural_fallback_diag, 'fr', $empty_provenance
    );
    my ($one_fallback) = grep {
        $_->{selectors}{count} eq 'one'
    } @{ $plural_fallback_audit->{fallback_cases} };
    is( scalar @{ $one_fallback->{fallback_candidates} }, 2,
        'plural fallback audit maps target categories through the English rule' );
    is( join( '|', sort map { $_->{template} } @{ $one_fallback->{fallback_candidates} } ),
        'English common|English singular',
        'plural fallback audit reports every English case reachable from target counts' );
    my $plural_fingerprint = Diag::Translation::source_fingerprint(
        $plural_conf, $plural_diag, 'fr'
    );
    $plural_diag->{message_template}{fr}{'0'} = 'Aucun élément';
    isnt( Diag::Translation::source_fingerprint( $plural_conf, $plural_diag, 'fr' ),
        $plural_fingerprint, 'target exact-number overrides are fingerprinted' );
    $plural_fingerprint = Diag::Translation::source_fingerprint(
        $plural_conf, $plural_diag, 'fr'
    );
    $plural_diag->{message_template}{de} = { '21' => 'Einundzwanzig Elemente' };
    is( Diag::Translation::source_fingerprint( $plural_conf, $plural_diag, 'fr' ),
        $plural_fingerprint,
        'unrelated-language exact overrides do not stale target provenance' );
    $plural_conf->{plural_rules}{cardinal_rule_2}{expression} = 'changed rule';
    isnt( Diag::Translation::source_fingerprint( $plural_conf, $plural_diag, 'fr' ),
        $plural_fingerprint, 'language plural-rule changes make provenance stale' );
    my $plural_import_document = {
        target_language => 'fr', workflow => 'repair', reviewed => 0,
        template_sets => [ {
            code => $plural_diag->{code}, number => $plural_diag->{number},
            source_cases => Diag::Migration::template_cases( $plural_diag, 'en' ),
            cases => Diag::Migration::template_cases( $plural_diag, 'fr' ),
        } ],
    };
    $plural_import_document->{source_fingerprints} = {
        $plural_diag->{code} => Diag::Translation::source_fingerprint(
            $plural_conf, $plural_diag, 'fr'
        ),
    };
    my $plural_provenance_path = tempfile();
    is( Diag::Translation::record_import(
            $plural_conf, [ $plural_diag ], $plural_import_document, $plural_provenance_path
        ), 1, 'repair import records plural selector dependencies' );
    my $plural_provenance = Diag::Translation::read_provenance($plural_provenance_path);
    is( Diag::Translation::provenance_status(
            $plural_provenance, $plural_conf, $plural_diag, 'fr'
        ), 'current', 'plural repair provenance starts source-current' );
    $plural_conf->{plural_rules}{cardinal_rule_2}{expression} = 'changed again';
    is( Diag::Translation::provenance_status(
            $plural_provenance, $plural_conf, $plural_diag, 'fr'
        ), 'stale', 'a later plural-rule change makes repair provenance stale' );
    unlink $plural_provenance_path
      or die "Cannot remove plural provenance $plural_provenance_path: $!\n";

    my $import_diag = {
        code => 'TRANSLATION_PROVENANCE_FIXTURE', number => 9102,
        params => [ { name => 'value', type => 'text', format_str => 's' } ],
        message_selectors => [], selector_definitions => [],
        message_template => {
            en => 'English %{value}',
            fr => 'Français %{value}',
        },
    };
    my $import_conf = { languages => {}, plural_rules => {} };
    my $repair_document = {
        target_language => 'fr', workflow => 'repair', reviewed => 0,
        template_sets => [ {
            code => $import_diag->{code}, number => $import_diag->{number},
            source_cases => Diag::Migration::template_cases( $import_diag, 'en' ),
            cases => [ { selectors => [], template => 'Français %{value}' } ],
        } ],
    };
    Diag::Migration::apply_translation_sets( [ $import_diag ], $repair_document );
    $repair_document->{source_fingerprints} = {
        $import_diag->{code} => Diag::Translation::source_fingerprint(
            $import_conf, $import_diag, 'fr'
        ),
    };
    my $repair_provenance_path = tempfile();
    is( Diag::Translation::record_import(
            $import_conf, [ $import_diag ], $repair_document, $repair_provenance_path
        ), 1, 'repair imports record validated per-diagnostic source fingerprints' );
    my $repair_provenance = Diag::Translation::read_provenance($repair_provenance_path);
    is( $repair_provenance->{entries}{fr}{ $import_diag->{code} }{workflow},
        'repair', 'repair provenance keeps its workflow origin' );
    ok( !$repair_provenance->{entries}{fr}{ $import_diag->{code} }{reviewed},
        'repair provenance does not claim linguistic review' );
    my $repair_audit = Diag::Translation::audit_diagnostic(
        $import_conf, $import_diag, 'fr', $repair_provenance
    );
    is( $repair_audit->{provenance}, 'current',
        'a repaired translation is source-current after import' );
    is( $repair_audit->{provenance_workflow}, 'repair',
        'translation audit reports the repair workflow' );
    ok( !$repair_audit->{reviewed},
        'translation audit reports that repair output is unreviewed' );
    open my $repair_before_fh, '<:raw', $repair_provenance_path
      or die "Cannot read repair provenance $repair_provenance_path: $!\n";
    local $/;
    my $repair_before = <$repair_before_fh>;
    close $repair_before_fh
      or die "Cannot close repair provenance $repair_provenance_path: $!\n";
    is( Diag::Translation::record_import(
            $import_conf, [ $import_diag ], $repair_document, $repair_provenance_path
        ), 1, 'repeated repair import remains accepted' );
    open my $repair_after_fh, '<:raw', $repair_provenance_path
      or die "Cannot read repair provenance $repair_provenance_path: $!\n";
    my $repair_after = <$repair_after_fh>;
    close $repair_after_fh
      or die "Cannot close repair provenance $repair_provenance_path: $!\n";
    is( $repair_after, $repair_before,
        'repeated repair import is idempotent' );
    my $repair_output_path = tempfile();
    my $repair_checkpoint_path = tempfile();
    Diag::Translation::save_progress(
        $repair_checkpoint_path,
        {
            completed => {
                $import_diag->{code} => {
                    template_set => $repair_document->{template_sets}[0],
                    source_fingerprint => $repair_document->{source_fingerprints}{
                        $import_diag->{code}
                    },
                },
            },
        },
        { language => 'fr', mode => 'repair', output => $repair_output_path },
    );
    my $saved_repair_output = Diag::Translation::read_json($repair_output_path);
    is( $saved_repair_output->{workflow}, 'repair',
        'repair output records its workflow origin' );
    ok( !$saved_repair_output->{reviewed},
        'repair output keeps linguistic review unset' );
    unlink $repair_output_path, $repair_checkpoint_path
      or die "Cannot remove test repair output: $!\n";

    my $review_document = {
        target_language => 'fr', reviewed => 1,
        template_sets => [ {
            code => $import_diag->{code}, number => $import_diag->{number},
            source_cases => Diag::Migration::template_cases( $import_diag, 'en' ),
            cases => [ { selectors => [], template => 'Français %{value}' } ],
        } ],
    };
    Diag::Migration::apply_translation_sets( [ $import_diag ], $review_document );
    $review_document->{source_fingerprints} = {
        $import_diag->{code} => Diag::Translation::source_fingerprint(
            $import_conf, $import_diag, 'fr'
        ),
    };
    my $unicode_json = Diag::Translation::json()->encode(
        { template => 'Texte français : élément' }
    );
    is( Diag::Translation::json()->decode($unicode_json)->{template},
        'Texte français : élément', 'translation JSON keeps Unicode intact' );
    my $provenance_path = tempfile();
    is( Diag::Translation::record_import(
            $import_conf, [ $import_diag ], $review_document, $provenance_path
        ), 1, 'reviewed imports record per-diagnostic source fingerprints' );
    my $import_provenance = Diag::Translation::read_provenance($provenance_path);
    is( Diag::Translation::provenance_status(
            $import_provenance, $import_conf, $import_diag, 'fr'
        ), 'current', 'reviewed import provenance is current after import' );
    $import_diag->{message_template}{en} = 'Changed source %{value}';
    eval {
        Diag::Translation::record_import(
            $import_conf, [ $import_diag ], $review_document, $provenance_path
        );
    };
    like( $@, qr/source or selector schema changed/,
        'reviewed imports reject source snapshots that have become stale' );
    is( Diag::Translation::provenance_status(
            $import_provenance, $import_conf, $import_diag, 'fr'
        ), 'stale', 'source changes are reported stale after import' );
    is( Diag::Translation::provenance_status(
            $repair_provenance, $import_conf, $import_diag, 'fr'
        ), 'stale', 'source changes make earlier repair provenance stale' );
    $repair_document->{template_sets}[0]{source_cases} =
      Diag::Migration::template_cases( $import_diag, 'en' );
    $repair_document->{source_fingerprints}{ $import_diag->{code} } =
      Diag::Translation::source_fingerprint( $import_conf, $import_diag, 'fr' );
    is( Diag::Translation::record_import(
            $import_conf, [ $import_diag ], $repair_document, $repair_provenance_path
        ), 1, 'a repaired stale translation refreshes its source fingerprint' );
    $repair_provenance = Diag::Translation::read_provenance($repair_provenance_path);
    is( Diag::Translation::provenance_status(
            $repair_provenance, $import_conf, $import_diag, 'fr'
        ), 'current', 'refreshed repair provenance is current' );
    ok( !$repair_provenance->{entries}{fr}{ $import_diag->{code} }{reviewed},
        'refreshing repair provenance does not mark it reviewed' );
    unlink $repair_provenance_path
      or die "Cannot remove test provenance $repair_provenance_path: $!\n";

    my $technical_diag = {
        code => 'TRANSLATION_TECHNICAL_TEXT_FIXTURE', number => 9104,
        params => [ { name => 'value', type => 'text', format_str => 's' } ],
        message_selectors => [], selector_definitions => [],
        message_template => {
            en => 'Set %{value} when a switch is active',
            fr => 'Set %{value} when a switch is active',
        },
    };
    my $technical_fingerprint = Diag::Translation::source_fingerprint(
        $import_conf, $technical_diag, 'fr'
    );
    my $technical_provenance = {
        version => 1,
        entries => {
            fr => {
                $technical_diag->{code} => {
                    fingerprint => $technical_fingerprint,
                    workflow => 'repair', reviewed => XPerl::JSON::false(),
                },
            },
        },
    };
    my $technical_provenance_path = tempfile();
    Diag::Translation::write_json( $technical_provenance_path, $technical_provenance );
    my $technical_contexts = Diag::Translation::select_contexts(
        $import_conf, [ $technical_diag ],
        { mode => 'repair', language => 'fr', provenance_file => $technical_provenance_path },
    );
    is( scalar @$technical_contexts, 0,
        'current provenance prevents requeueing unchanged English-looking text' );
    unlink $technical_provenance_path
      or die "Cannot remove test provenance $technical_provenance_path: $!\n";
    unlink $provenance_path or die "Cannot remove test provenance $provenance_path: $!\n";
}

select $previous_output;
close $progress or die "Cannot close translation progress: $!";
note($progress_output);
