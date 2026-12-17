#!./perl

BEGIN {
    @INC = -f './TestInit.pm' ? ('.') : ('..');
}
use TestInit qw(T);
use strict;
use warnings;
use charnames ':full';
require './t/test.pl';
require './regen/diag_translate.pm';
require './t/porting/diag_fixture.pl';
require './t/porting/diag_model.pl';
our $CONF;

plan('no_plan');

my $progress_output = '';
open my $progress, '>', \$progress_output or die "Cannot capture translation progress: $!";
# The test helpers print TAP explicitly to STDOUT. Capture the driver's
# default-handle progress and replay it as TAP comments.
my $previous_output = select $progress;

my @invalid_cleanup = qw(--repair-translations=fr --cleanup --dry-run);
my $cleanup_options = eval { Diag::Translation::options( \@invalid_cleanup ); 1 };
ok( !$cleanup_options && $@ =~ /--cleanup requires importing a completed repair run/,
    'cleanup rejects dry-run mode during option validation' );
my @invalid_no_import = qw(--translate=fr --no-import);
my $no_import_options = eval { Diag::Translation::options( \@invalid_no_import ); 1 };
ok( !$no_import_options && $@ =~ /--no-import and --cleanup require --repair-translations/,
    'no-import rejects non-repair modes during option validation' );

my @default_profile = qw(--translate=fr);
my $default_profile = Diag::Translation::options( \@default_profile );
is( $default_profile->{model}, 'gpt-6-luna', 'translation defaults to the Luna model' );
is( $default_profile->{reasoning_effort}, 'medium', 'translation defaults to medium reasoning effort' );
my @bad_effort = qw(--translate=fr --reasoning-effort=turbo);
my $bad_effort = eval { Diag::Translation::options( \@bad_effort ); 1 };
ok( !$bad_effort && $@ =~ /Reasoning effort must be one of/,
    'translation rejects an unsupported reasoning effort' );
my @profile_args = qw(--translate=fr --model=gpt-6.1-sol --reasoning-effort=high);
my $profile_options = Diag::Translation::options( \@profile_args );
my @codex_command = Diag::Translation::codex_command(
    'batch', { %$profile_options, work_dir => 'work', codex => 'codex' }
);
is( join( "\0", @codex_command[ 0 .. 2 ] ), join( "\0", 'codex', 'exec', '--sandbox' ),
    'Codex command builder keeps its executable and exec prefix' );
my $config_index;
for my $index ( 0 .. $#codex_command - 1 ) {
    $config_index = $index if $codex_command[$index] eq '--config';
}
is( $codex_command[ $config_index + 1 ], 'model_reasoning_effort="high"',
    'Codex command sets the selected reasoning effort explicitly' );
my $timing_state = {
    batch_timings => [
        { model => 'gpt-6-luna', reasoning_effort => 'low', seconds => 10, cases => 10 },
        { model => 'gpt-6-luna', reasoning_effort => 'medium', seconds => 30, cases => 10 },
        { model => 'gpt-6.1-sol', reasoning_effort => 'high', seconds => 100, cases => 10 },
    ],
};
my ( $medium_estimate, $medium_samples ) = Diag::Translation::estimated_seconds(
    $timing_state, { model => 'gpt-6-luna', reasoning_effort => 'medium' }, 10
);
is( $medium_estimate, 30, 'timing estimates use only samples at the selected reasoning effort' );
is( $medium_samples, 1, 'timing samples at other efforts and models are excluded' );

SKIP: {
    my $code = 'FAKE_TRANSLATION_DRIVER';
    my $second_code = 'FAKE_TRANSLATION_DRIVER_SECOND';
    my $definition = fixture_diagnostic( $code, 65000, 'value' );
    my $second_definition = fixture_diagnostic( $second_code, 65001, 'value' );
    my $fake_conf = {
        severities      => $CONF->{severities},
        exception_kinds => $CONF->{exception_kinds},
        languages       => $CONF->{languages},
        plural_rules    => $CONF->{plural_rules},
        documentation   => $CONF->{documentation},
        diagnostics     => {
            FATAL_ERROR => { CORE_RUNTIME => { $code => $definition, $second_code => $second_definition } },
        },
    };
    my $fake_diagnostics = Diag::Migration::diagnostics($fake_conf);
    my ($selected_source) = grep { $_->{code} eq $code } @$fake_diagnostics;
    my $accept_context = Diag::Translation::diagnostic_context(
        $fake_conf, $selected_source, 'fr', Diag::Translation::documentation_index($fake_conf)
    );
    my $source_before_accept = Diag::Translation::json()->encode($selected_source);
    my @encoded_diagnostic_codes;
    my $json_encode = \&JSON::PP::encode;
    my $accept_with_encode_trace = sub {
        local *JSON::PP::encode = sub {
            my ($json, $value, @rest) = @_;
            if (ref($value) eq 'HASH'
                && exists $value->{code} && exists $value->{severity} && exists $value->{message_template})
            {
                push @encoded_diagnostic_codes, $value->{code};
            }
            elsif (ref($value) eq 'ARRAY') {
                push @encoded_diagnostic_codes,
                  map { $_->{code} }
                  grep {
                      ref($_) eq 'HASH'
                        && exists $_->{code} && exists $_->{severity} && exists $_->{message_template}
                  } @$value;
            }
            return $json_encode->(@_);
        };
        return Diag::Translation::accept_response(@_);
    };
    my $single_response = {
        results => [{
            code => $code,
            cases => [{ selectors => [], template => 'Valeur %{value}' }],
            requests => [],
            review_notes => '',
        }],
    };
    my @accepted = $accept_with_encode_trace->(
        [$accept_context], $single_response, $fake_diagnostics, $fake_conf, 'fr'
    );
    is( join( ',', @encoded_diagnostic_codes ), $code,
        'batch acceptance clones only the selected diagnostic' );
    is( Diag::Translation::json()->encode($selected_source), $source_before_accept,
        'successful batch acceptance leaves the source diagnostic unchanged' );

    @encoded_diagnostic_codes = ();
    my $request_response = {
        results => [{
            code => $code,
            cases => [],
            requests => [{
                kind => 'selector', name => 'opcode', proposed_value => 'new_value',
                justification => 'a distinct case is required', example => 'operation for new_value',
            }],
            review_notes => '',
        }],
    };
    my ( $request_sets, $request_updates ) = $accept_with_encode_trace->(
        [$accept_context], $request_response, $fake_diagnostics, $fake_conf, 'fr'
    );
    is( scalar @$request_sets, 0, 'selector request does not produce a translation set' );
    is( scalar @$request_updates, 1, 'selector request is returned for manual review' );
    is( join( ',', @encoded_diagnostic_codes ), '',
        'selector request does not clone any source diagnostic' );
    is( Diag::Translation::json()->encode($selected_source), $source_before_accept,
        'selector request leaves the source diagnostic unchanged' );

    @encoded_diagnostic_codes = ();
    my $invalid_response = { results => [{ code => 'UNEXPECTED_CODE' }] };
    my $invalid_accept = eval {
        $accept_with_encode_trace->(
            [$accept_context], $invalid_response, $fake_diagnostics, $fake_conf, 'fr'
        );
        1;
    };
    ok( !$invalid_accept && $@ =~ /Unexpected or duplicate result/,
        'invalid batch result is rejected before source cloning' );
    is( join( ',', @encoded_diagnostic_codes ), '',
        'invalid batch result does not clone any source diagnostic' );
    is( Diag::Translation::json()->encode($selected_source), $source_before_accept,
        'failed batch acceptance leaves the source diagnostic unchanged' );

    @encoded_diagnostic_codes = ();
    my $invalid_template = {
        results => [{
            %{ $single_response->{results}[0] },
            cases => [{ selectors => [], template => 'Valeur %{unknown_parameter}' }],
        }],
    };
    my $valid_template = eval {
        $accept_with_encode_trace->(
            [$accept_context], $invalid_template, $fake_diagnostics, $fake_conf, 'fr'
        );
        1;
    };
    ok( !$valid_template && $@ =~ /invalid translation/,
        'batch acceptance validates the cloned translation template' );
    is( join( ',', @encoded_diagnostic_codes ), $code,
        'invalid template is checked against only its selected diagnostic' );
    is( Diag::Translation::json()->encode($selected_source), $source_before_accept,
        'template validation failure leaves the source diagnostic unchanged' );

    my $selected_code = 'FAKE_TRANSLATION_SELECTOR';
    my $selected_definition = fixture_diagnostic( $selected_code, 65002, 'value' );
    unshift @{ $selected_definition->{message}{args} }, {
        name => 'mode', type => 'text', format_str => 's', selector_values => [qw(alpha beta)],
    };
    $selected_definition->{message}{templates}{en} = {
        '*' => 'Value %{value}', alpha => 'Alpha %{value}', beta => 'Beta %{value}',
    };
    my $selected_conf = {
        %$fake_conf,
        diagnostics => { FATAL_ERROR => { CORE_RUNTIME => { $selected_code => $selected_definition } } },
    };
    my $selected_diagnostics = Diag::Migration::diagnostics($selected_conf);
    my $selected_diag = $selected_diagnostics->[0];
    my $producer_before = main::render_diag_helper($selected_diag);
    my $producer_signature_before = main::helper_signature($selected_diag);
    my $canonical_before = Diag::Migration::template_parameter_layout($selected_diag);
    my ( $english_display, $english_projection ) =
      Diag::Migration::template_case_parameter_layout( $selected_diag, 'Value %{value}' );
    my %foreign_templates = %{ $selected_diag->{message_template} };
    $foreign_templates{fr} = {
        '*' => 'Mot %{mode} %{value}',
        alpha => 'Alfa %{mode} %{value}',
        beta => 'Bêta %{mode} %{value}',
    };
    my %foreign_diag = ( %$selected_diag, message_template => \%foreign_templates );
    my $producer_after = main::render_diag_helper(\%foreign_diag);
    my $producer_signature_after = main::helper_signature(\%foreign_diag);
    my $canonical_after = Diag::Migration::template_parameter_layout(\%foreign_diag);
    my ( $foreign_display, $foreign_projection ) =
      Diag::Migration::template_case_parameter_layout(
        \%foreign_diag, 'Mot %{mode} %{value}' );
    is( $producer_after, $producer_before,
        'adding a foreign selector placeholder leaves generated producer capture unchanged' );
    is( $producer_signature_after, $producer_signature_before,
        'adding a foreign selector placeholder leaves producer names and parameter order unchanged' );
    is( join( ',', map { $_->{name} } @{ $canonical_after->{canonical_params} } ),
        join( ',', map { $_->{name} } @{ $canonical_before->{canonical_params} } ),
        'foreign placeholders leave the canonical captured schema unchanged' );
    is( join( ',', @$english_projection ), '1',
        'English display projection uses the canonical source index' );
    is( join( ',', @$foreign_projection ), '0,1',
        'foreign projection adds the selector source in canonical order' );
    is( join( ',', map { $_->{name} } @$english_display ), 'value',
        'English case keeps its own dense display parameters' );
    is( join( ',', map { $_->{name} } @$foreign_display ), 'mode,value',
        'foreign case displays the existing selector parameter when requested' );
    my $selected_context = Diag::Translation::diagnostic_context(
        $selected_conf, $selected_diagnostics->[0], 'fr', Diag::Translation::documentation_index($selected_conf)
    );
    skip( 'fake model executable test requires a Unix process launcher', 39 ) if $^O eq 'MSWin32';
    my $directory = File::Spec->rel2abs(
        File::Temp::tempdir( TMPDIR => 1, CLEANUP => 1 )
    );
    my $resume_marker = "$directory/allow-exhausted-resume";
    my $fake_model = fake_model( $directory, <<"FAKE_MODEL" );
my \$response_code = \$output =~ /batch-000[2-9]/ ? '$second_code' : '$code';
if (\$output =~ /requests/) {
    print {\$response}
      '{"results":[{"code":"' . \$response_code . '","cases":[],'
      . '"requests":[{"kind":"selector","name":"opcode",'
      . '"proposed_value":"new_value","justification":"a distinct case is required",'
      . '"example":"operation for new_value"}],"review_notes":""}]}';
}
elsif (\$output =~ /exhausted/ && \$output =~ /batch-000[2-9]/ && !-e '$resume_marker') {
    print {\$response} '{"results":[]}';
}
elsif (\$output =~ /retry/) {
    print {\$response}
      '{"results":[{"code":"' . \$response_code . '",'
      . '"cases":[{"selectors":[],"template":"Valeur \\u00e9 %{value}"}],'
      . '"requests":[],"review_notes":""}]}';
}
else {
    print {\$response} '{"results":[]}';
}
FAKE_MODEL
    my $options = {
        mode            => 'translate',
        language        => 'fr',
        work_dir        => "$directory/work",
        output          => "$directory/output.json",
        provenance_file => "$directory/provenance.json",
        codex           => $fake_model,
        batch_size      => 1,
        code            => $code,
    };
    my $runs = Diag::Translation::run( $fake_conf, $fake_diagnostics, $options );
    is( scalar @$runs, 1, 'translation driver completes through a fake model process' );
    ok( $runs->[0]{complete}, 'fake-process translation run reports completion' );
    is( Diag::Translation::read_json( $options->{output} )->{template_sets}[0]{cases}[0]{template},
        "Valeur \N{LATIN SMALL LETTER E WITH ACUTE} %{value}",
        'fake-process Unicode response is validated and saved by the driver' );
    ok( -e "$directory/work/batch-0001.response.json", 'rejected first response is retained' );
    ok( -e "$directory/work/batch-0001-retry-1.prompt", 'validation retry has a distinct prompt artifact' );
    open my $retry_prompt, '<:raw', "$directory/work/batch-0001-retry-1.prompt"
      or die "Cannot read retry prompt: $!\n";
    local $/;
    my $retry_text = <$retry_prompt>;
    close $retry_prompt or die "Cannot close retry prompt: $!\n";
    like( $retry_text, qr/"previous_validation_error"\s*:\s*"Missing Codex results/,
        'validation error feedback is included in the retry prompt' );
    my $context = Diag::Translation::diagnostic_context(
        $fake_conf, $fake_diagnostics->[0], 'fr', Diag::Translation::documentation_index($fake_conf)
    );
    my $import_diagnostics = Diag::Translation::json()->decode(
        Diag::Translation::json()->encode($fake_diagnostics)
    );
    my $failed_import_document = Diag::Translation::read_json( $options->{output} );
    $failed_import_document->{source_fingerprints}{$code} = 'obsolete';
    my $failed_import_path = "$directory/failed-import.json";
    {
        local $failed_import_document->{target_language} = 'unregistered';
        Diag::Translation::write_json( $failed_import_path, $failed_import_document );
        eval { load_translation_table( $fake_conf, $import_diagnostics, $failed_import_path ) };
        like( $@, qr/registered non-English language/,
            'reject imports with no destination dictionary before recording provenance' );
    }
    Diag::Translation::write_json( $failed_import_path, $failed_import_document );
    my $import_provenance = "$directory/import-provenance.json";
    my $import_provenance_original = { version => 1, entries => { fr => { OLD => { workflow => 'repair' } } } };
    Diag::Translation::write_json( $import_provenance, $import_provenance_original );
    my $staged_import_provenance = stage_repair_provenance($import_provenance);
    my $imported = eval {
        load_translation_table( $fake_conf, $import_diagnostics, $failed_import_path,
            $staged_import_provenance );
        1;
    };
    ok( !$imported, 'stale source fingerprint fails translation import' );
    is( Diag::Translation::json()->encode( Diag::Translation::read_json($import_provenance) ),
        Diag::Translation::json()->encode($import_provenance_original),
        'failed import leaves published provenance unchanged' );
    ok( -e $staged_import_provenance, 'failed import retains staged provenance for recovery' );
    unlink $staged_import_provenance, $failed_import_path, $import_provenance
      or die "Cannot clean failed-import test files: $!\n";
    my $bad_placeholders = {
        results => [{ code => $code, cases => [{ selectors => [], template => 'Valeur %{missing}' }],
            requests => [], review_notes => '' }],
    };
    my $valid_placeholders = eval {
        Diag::Translation::accept_response( [ $context ], $bad_placeholders, $fake_diagnostics, $fake_conf, 'fr' );
        1;
    };
    ok( !$valid_placeholders, 'response with the wrong placeholder name is rejected' );
    my $duplicate_zero_selector = {
        results => [{ code => $code, cases => [
            { selectors => [], template => 'Valeur %{value}' },
            { selectors => [], template => 'Autre %{value}' },
        ], requests => [], review_notes => '' }],
    };
    my $valid_zero_selector = eval {
        Diag::Translation::accept_response( [ $context ], $duplicate_zero_selector, $fake_diagnostics,
            $fake_conf, 'fr' );
        1;
    };
    ok( !$valid_zero_selector, 'zero-selector response with multiple cases is rejected' );
    my $missing_result = eval {
        Diag::Translation::accept_response( [ $context ], { results => [] }, $fake_diagnostics,
            $fake_conf, 'fr' );
        1;
    };
    ok( !$missing_result && $@ =~ /Missing Codex results/,
        'response with missing diagnostic results is rejected' );
    my $duplicate_result = eval {
        Diag::Translation::accept_response(
            [ $context ],
            { results => [ map { { code => $code, cases => [], requests => [], review_notes => '' } } 1 .. 2 ] },
            $fake_diagnostics, $fake_conf, 'fr'
        );
        1;
    };
    ok( !$duplicate_result && $@ =~ /Unexpected or duplicate result/,
        'response with duplicate diagnostic results is rejected' );
    my $duplicate_pattern = eval {
        Diag::Translation::accept_response(
            [ $selected_context ],
            { results => [{
                code => $selected_code,
                cases => [
                    { selectors => ['alpha'], template => 'Premier %{value}' },
                    { selectors => ['alpha'], template => 'Autre %{value}' },
                    { selectors => ['*'], template => 'Valeur %{value}' },
                ],
                requests => [], review_notes => '',
            }] },
            $selected_diagnostics, $selected_conf, 'fr'
        );
        1;
    };
    ok( !$duplicate_pattern,
        'conflicting duplicate selector patterns are rejected before import' );

    my $request_options = {
        mode => 'translate', language => 'fr', work_dir => "$directory/requests",
        output => "$directory/request-output.json", provenance_file => "$directory/request-provenance.json",
        codex => $fake_model, batch_size => 1, code => $code,
    };
    my $request_error;
    eval { Diag::Translation::run( $fake_conf, $fake_diagnostics, $request_options ); 1 }
      or $request_error = "$@";
    like( $request_error, qr/manual selector changes/,
        'valid selector request stops for manual work without a validation retry' );
    ok( -e "$directory/requests/batch-0001.response.json", 'selector request response is retained' );
    ok( !-e "$directory/requests/batch-0001-retry-1.prompt",
        'selector request does not create a validation retry' );

    my $transport_options = {
        mode => 'translate', language => 'fr', work_dir => "$directory/transport",
        output => "$directory/transport-output.json", provenance_file => "$directory/transport-provenance.json",
        codex => $fake_model, batch_size => 1, code => $code,
    };
    my $transport_error;
    eval { Diag::Translation::run( $fake_conf, $fake_diagnostics, $transport_options ); 1 }
      or $transport_error = "$@";
    like( $transport_error, qr/batch failed.*batch-0001\.log/s,
        'process failure reports its original log path without validation retry' );
    ok( -e "$directory/transport/batch-0001.log", 'transport failure log is preserved' );
    ok( !-e "$directory/transport/batch-0001-retry-1.prompt",
        'transport failure does not create a validation retry' );

    my $dry_options = {
        mode => 'translate', language => 'fr', work_dir => "$directory/dry-run",
        output => "$directory/dry-output.json", codex => $fake_model,
        provenance_file => "$directory/dry-provenance.json",
        batch_size => 1, code => $code, dry_run => 1,
    };
    my $dry_runs = Diag::Translation::run( $fake_conf, $fake_diagnostics, $dry_options );
    ok( !$dry_runs->[0]{complete}, 'dry-run does not report a completed translation' );
    ok( -e "$directory/dry-run/batch-0001.prompt", 'dry-run prepares its prompt' );
    ok( !-e $dry_options->{output}, 'dry-run does not write a translation output' );

    my %repair_languages = map { $_ => $CONF->{languages}{$_} } qw(en fr it);
    my $all_conf = { %$fake_conf, languages => \%repair_languages };
    my $all_options = {
        mode            => 'repair',
        language        => 'all',
        work_dir        => "$directory/all",
        provenance_file => "$directory/all-provenance.json",
        codex           => $fake_model,
        batch_size      => 1,
        max_batches     => 1,
        code            => $code,
    };
    my $all_runs = Diag::Translation::run( $all_conf, $fake_diagnostics, $all_options );
    is( join( ',', map { $_->{language} } @$all_runs ), 'fr,it',
        'all-language repair runs languages in sorted order' );
    ok( $all_runs->[0]{complete} && $all_runs->[1]{complete},
        'max-batches is applied independently to each language' );
    isnt( $all_runs->[0]{output}, $all_runs->[1]{output},
        'all-language repair writes separate outputs' );
    for my $run (@$all_runs) {
        my $unrelated = "$run->{work_dir}/keep.txt";
        open my $keep, '>', $unrelated or die "Cannot create unrelated repair file: $!\n";
        print {$keep} "keep\n";
        close $keep or die "Cannot close unrelated repair file: $!\n";
        $run->{unrelated} = $unrelated;
    }
    Diag::Translation::cleanup_repairs($all_runs);
    ok( -e $_->{unrelated}, 'cleanup preserves unrelated work-directory files' ) for @$all_runs;

    my $resume_options = {
        mode            => 'translate',
        language        => 'fr',
        work_dir        => "$directory/resume",
        output          => "$directory/resume-output.json",
        provenance_file => "$directory/resume-provenance.json",
        codex           => $fake_model,
        batch_size      => 1,
        max_batches     => 1,
    };
    my $partial = Diag::Translation::run( $fake_conf, $fake_diagnostics, $resume_options );
    ok( !$partial->[0]{complete}, 'max-batches leaves a multi-batch run incomplete' );
    $resume_options->{resume} = 1;
    my $resume_checkpoint = "$resume_options->{work_dir}/checkpoint.json";
    my $saved_state = Diag::Translation::read_json($resume_checkpoint);
    delete @{$saved_state}{qw(model reasoning_effort)};
    Diag::Translation::write_json( $resume_checkpoint, $saved_state );
    my $legacy_error;
    eval { Diag::Translation::run( $fake_conf, $fake_diagnostics, $resume_options ); 1 }
      or $legacy_error = "$@";
    like( $legacy_error, qr/no recorded model and reasoning effort.*fresh --work-dir/s,
        'resume refuses a legacy checkpoint with an unknown execution profile' );
    $saved_state->{model} = 'gpt-6-luna';
    $saved_state->{reasoning_effort} = 'medium';
    Diag::Translation::write_json( $resume_checkpoint, $saved_state );
    $resume_options->{reasoning_effort} = 'high';
    my $profile_error;
    eval { Diag::Translation::run( $fake_conf, $fake_diagnostics, $resume_options ); 1 }
      or $profile_error = "$@";
    like( $profile_error, qr/Checkpoint model or reasoning effort differs.*fresh --work-dir/s,
        'resume refuses to combine batches from another execution profile' );
    $resume_options->{reasoning_effort} = 'medium';
    my $resumed = Diag::Translation::run( $fake_conf, $fake_diagnostics, $resume_options );
    ok( $resumed->[0]{complete}, 'resume processes the remaining batch' );
    is( scalar @{ Diag::Translation::read_json( $resume_options->{output} )->{template_sets} }, 2,
        'resume preserves the completed batch and adds the remaining translation' );
    ok( -e "$directory/resume/batch-0002-retry-1.prompt",
        'resumed retry artifacts continue at the next batch number' );

    my $exhausted_options = {
        mode => 'translate', language => 'fr', work_dir => "$directory/exhausted",
        output => "$directory/exhausted-output.json", provenance_file => "$directory/exhausted-provenance.json",
        codex => $fake_model, batch_size => 1,
    };
    my $exhausted_error;
    eval { Diag::Translation::run( $fake_conf, $fake_diagnostics, $exhausted_options ); 1 }
      or $exhausted_error = "$@";
    like( $exhausted_error, qr/batch-0002-retry-2\.response\.json/,
        'exhausted validation retries name the final response artifact' );
    is( scalar @{ Diag::Translation::read_json( $exhausted_options->{output} )->{template_sets} }, 1,
        'successful batch remains saved after the next batch exhausts retries' );
    open my $marker, '>', $resume_marker or die "Cannot create resume marker: $!\n";
    close $marker or die "Cannot close resume marker: $!\n";
    $exhausted_options->{resume} = 1;
    my $exhausted_resume = Diag::Translation::run( $fake_conf, $fake_diagnostics, $exhausted_options );
    ok( $exhausted_resume->[0]{complete}, 'run resumes after exhausted retries are corrected' );
    is( scalar @{ Diag::Translation::read_json( $exhausted_options->{output} )->{template_sets} }, 2,
        'resume retains the earlier success after exhausted retries' );
}

select $previous_output;
close $progress or die "Cannot close translation progress: $!";
note($progress_output);
