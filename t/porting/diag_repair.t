#!./perl

BEGIN {
    @INC = -f './TestInit.pm' ? ('.') : ('..');
}
use TestInit qw(T);
use strict;
use warnings;
require './t/test.pl';
require './regen/diag.pl';
require './regen/diag_translate.pm';
require './t/porting/diag_model.pl';
skip_all('fake model executable test requires a Unix process launcher') if $^O eq 'MSWin32';

plan('no_plan');

my $progress_output = '';
open my $progress, '>', \$progress_output or die "Cannot capture translation progress: $!";
# The test helpers print TAP explicitly to STDOUT. Capture the driver's
# default-handle progress and replay it as TAP comments.
my $previous_output = select $progress;

my $directory = File::Spec->rel2abs(
    File::Temp::tempdir( TMPDIR => 1, CLEANUP => 1 )
);
my $fake_model = fake_model( $directory, <<'FAKE_MODEL' );
print {$response}
  '{"results":[{"code":"ERROR_INTERNAL_LOCALE_OPAQUE_FAILURE",'
  . '"cases":[{"selectors":[],"template":"Erro %{message}"}],'
  . '"requests":[],"review_notes":""}]}';
FAKE_MODEL

my @watched_files = qw(diag/languages/pt/messages.json diag_conf.pl perldiag.h perldiag_data.inc perldiag_helpers.inc);
my $watched_hashes = sub {
    return join "\n", map {
        open my $fh, '<:raw', $_ or die "Cannot read $_: $!\n";
        local $/;
        $_ . '=' . sha256_hex(<$fh>);
    } @watched_files;
};
my $before_hash = $watched_hashes->();
my $command_provenance = "$directory/command-provenance.json";
my $command_original = { version => 1, entries => { pt => { OLD => { workflow => 'repair' } } } };
Diag::Translation::write_json( $command_provenance, $command_original );

# Supply the CLI repair cases with a missing target in memory. Their
# publication checks must not depend on gaps in the shipped catalog.
my $catalog_diagnostics = \&Diag::Migration::diagnostics;
local *Diag::Migration::diagnostics;
*Diag::Migration::diagnostics = sub {
    my $diagnostics = $catalog_diagnostics->(@_);
    for my $diag (@$diagnostics) {
        delete $diag->{message_template}{pt}
          if $diag->{code} eq 'ERROR_INTERNAL_LOCALE_OPAQUE_FAILURE';
    }
    return $diagnostics;
};

my @command_common = (
    '--repair-translations=pt', '--code=ERROR_INTERNAL_LOCALE_OPAQUE_FAILURE', '--batch-size=1',
    "--provenance-file=$command_provenance", "--codex=$fake_model",
);
{
    local @ARGV = ( @command_common, "--work-dir=$directory/command-level-dry", '--dry-run' );
    main();
}
ok( -e "$directory/command-level-dry/batch-0001.prompt",
    'command dry-run prepares work through the real CLI path' );
ok( !-e "$directory/command-level-dry/perldiag_trans_pt_repair.json",
    'command dry-run does not publish a translation worksheet' );
is( Diag::Translation::json()->encode( Diag::Translation::read_json($command_provenance) ),
    Diag::Translation::json()->encode($command_original),
    'command dry-run leaves published provenance unchanged' );
{
    local @ARGV = ( @command_common, "--work-dir=$directory/command-level-no-import", '--no-import' );
    main();
}
ok( -e "$directory/command-level-no-import/perldiag_trans_pt_repair.json",
    'command no-import saves the completed translation worksheet' );
is( Diag::Translation::json()->encode( Diag::Translation::read_json($command_provenance) ),
    Diag::Translation::json()->encode($command_original),
    'command no-import leaves published provenance unchanged' );
is(
    $watched_hashes->(), $before_hash,
    'dry-run and no-import leave the catalog and generated files unchanged'
);

my $generation_provenance = "$directory/generation-error-provenance.json";
Diag::Translation::write_json( $generation_provenance, $command_original );
my $generation_error;
{
    no warnings qw(redefine once);
    local *main::prepare_generation = sub { die "injected generation failure\n" };
    local @ARGV = (
        @command_common, "--work-dir=$directory/generation-error",
        "--output=$directory/generation-error-output.json",
        "--provenance-file=$generation_provenance",
    );
    eval { main(); 1 } or $generation_error = "$@";
}
like( $generation_error, qr/injected generation failure/,
    'command-level generation failure is reported before publication' );
is( Diag::Translation::json()->encode( Diag::Translation::read_json($generation_provenance) ),
    Diag::Translation::json()->encode($command_original),
    'generation failure leaves published provenance unchanged' );
ok( -e "$generation_provenance.repair-stage.$$",
    'generation failure retains staged provenance for recovery' );
unlink "$generation_provenance.repair-stage.$$"
  or die "Cannot remove staged command test provenance: $!\n";
is(
    $watched_hashes->(), $before_hash,
    'generation failure leaves catalog and generated files unchanged'
);

my $main_import_provenance = "$directory/import-error-provenance.json";
Diag::Translation::write_json( $main_import_provenance, $command_original );
my $prepare_after_import_error = 0;
my $import_error;
{
    no warnings qw(redefine once);
    no warnings 'once';
    local *main::load_translation_table = sub { die "injected import failure\n" };
    local *main::prepare_generation = sub { ++$prepare_after_import_error; return {} };
    local @ARGV = (
        @command_common, "--work-dir=$directory/import-error",
        "--output=$directory/import-error-output.json",
        "--provenance-file=$main_import_provenance",
    );
    eval { main(); 1 } or $import_error = "$@";
}
like( $import_error, qr/injected import failure/,
    'command-level import failure is reported before generation' );
is( Diag::Translation::json()->encode( Diag::Translation::read_json($main_import_provenance) ),
    Diag::Translation::json()->encode($command_original),
    'import failure leaves published provenance unchanged' );
ok( -e "$main_import_provenance.repair-stage.$$",
    'import failure retains staged provenance for recovery' );
ok( -e "$directory/import-error/checkpoint.json",
    'import failure retains repair checkpoints' );
is( $prepare_after_import_error, 0,
    'generation does not start after an import failure' );
unlink "$main_import_provenance.repair-stage.$$"
  or die "Cannot remove staged import test provenance: $!\n";

my $publication_provenance = "$directory/publication-error-provenance.json";
Diag::Translation::write_json( $publication_provenance, $command_original );
my $generated_attempts = 0;
my $publication_prepare_count = 0;
my $publication_after_prepare = 0;
my $publication_error;
{
    no warnings qw(redefine once);
    no warnings 'once';
    local *main::prepare_generation = sub {
        ++$publication_prepare_count;
        return { documentation_path => 'pod/perldiag.pod' };
    };
    local *main::write_plain_output = sub { };
    local *main::write_generated_output = sub {
        $publication_after_prepare = $publication_prepare_count == 1;
        die "injected generated publication failure\n" if ++$generated_attempts == 2;
    };
    local @ARGV = (
        @command_common, "--work-dir=$directory/publication-error",
        "--output=$directory/publication-error-output.json",
        "--provenance-file=$publication_provenance",
    );
    eval { main(); 1 } or $publication_error = "$@";
}
like( $publication_error, qr/injected generated publication failure/,
    'command-level generated publication failure is reported' );
is( $publication_prepare_count, 1,
    'publication failure prepares generated output exactly once' );
ok( $publication_after_prepare,
    'generated publication starts after generation preparation' );
is( Diag::Translation::json()->encode( Diag::Translation::read_json($publication_provenance) ),
    Diag::Translation::json()->encode($command_original),
    'generated publication failure does not publish new provenance' );
ok( -e "$publication_provenance.repair-stage.$$",
    'generated publication failure retains staged provenance' );
ok( -e "$directory/publication-error/checkpoint.json",
    'generated publication failure retains repair checkpoints' );
unlink "$publication_provenance.repair-stage.$$"
  or die "Cannot remove staged publication test provenance: $!\n";

my $command_output = "$directory/command-level-output.json";
my $command_success_provenance = "$directory/command-success-provenance.json";
my $prepare_count = 0;
my @plain_publications;
my @generated_publications;
{
    no warnings qw(redefine once);
    no warnings 'once';
    local *main::prepare_generation = sub {
        ++$prepare_count;
        return { documentation_path => 'pod/perldiag.pod' };
    };
    local *main::write_plain_output = sub { push @plain_publications, $_[0] };
    local *main::write_generated_output = sub { push @generated_publications, $_[0] };
    local @ARGV = (
        @command_common, "--work-dir=$directory/command-level-success",
        "--output=$command_output", "--provenance-file=$command_success_provenance", '--cleanup',
    );
    main();
}
is( $prepare_count, 1, 'completed command repairs prepare generation exactly once' );
is( join( ',', sort @plain_publications ),
    'diag/languages/pt/messages.json,diag_conf.pl,diag_op_conf.pl,pod/perldiag.pod',
    'completed command publishes the repaired language, assembled catalogs and POD' );
is( join( ',', sort @generated_publications ),
    join( ',', sort qw(perldiag.h perldiag_data.inc perldiag_helpers.inc perldiag_plural.inc) ),
    'completed command publishes each generated output once' );
ok( -e $command_output, 'cleanup preserves a completed output outside the work directory' );
ok( !-e "$directory/command-level-success/checkpoint.json",
    'cleanup runs after successful provenance and output publication' );
ok( Diag::Translation::read_provenance($command_success_provenance)
        ->{entries}{pt}{ERROR_INTERNAL_LOCALE_OPAQUE_FAILURE},
    'successful command publication records the imported diagnostic' );
is(
    $watched_hashes->(), $before_hash,
    'isolated publication callbacks leave source catalog files unchanged'
);

my $all_command_provenance = "$directory/all-command-provenance.json";
Diag::Translation::write_json( $all_command_provenance, $command_original );
my $all_prepare_count = 0;
{
    no warnings qw(redefine once);
    no warnings 'once';
    local *main::prepare_generation = sub { ++$all_prepare_count; return {} };
    local *main::write_plain_output = sub { };
    local *main::write_generated_output = sub { };
    local @ARGV = (
        '--repair-translations=all', '--code=ERROR_INTERNAL_LOCALE_OPAQUE_FAILURE', '--batch-size=1',
        "--work-dir=$directory/command-level-all/./",
        "--provenance-file=$all_command_provenance", "--codex=$fake_model", '--cleanup',
    );
    main();
}
is( $all_prepare_count, 1,
    'completed all-language CLI repair regenerates the catalog exactly once' );
ok( Diag::Translation::read_provenance($all_command_provenance)->{entries}{pt}{ERROR_INTERNAL_LOCALE_OPAQUE_FAILURE},
    'all-language CLI import publishes the language with repaired fallback' );
ok( !-e "$directory/command-level-all/pt/checkpoint.json",
    'all-language cleanup handles custom directory spelling after publication' );
is(
    $watched_hashes->(), $before_hash,
    'all-language command publication callbacks leave catalog inputs unchanged'
);

my $cleanup_directory = "$directory/cleanup-error";
mkdir $cleanup_directory or die "Cannot create cleanup error fixture: $!\n";
Diag::Translation::write_json(
    "$cleanup_directory/checkpoint.json",
    { mode => 'repair', target_language => 'fr' },
);
my $cleanup_artifact = "$cleanup_directory/batch-0001.prompt";
open my $cleanup_file, '>', $cleanup_artifact or die "Cannot create cleanup artifact: $!\n";
close $cleanup_file or die "Cannot close cleanup artifact: $!\n";
chmod 0500, $cleanup_directory or die "Cannot restrict cleanup fixture: $!\n";
my $cleanup_error = eval {
    Diag::Translation::cleanup_repairs([
        { work_dir => $cleanup_directory, output => "$directory/outside-output.json", language => 'fr' },
    ]);
    1;
};
my $cleanup_failure = "$@";
chmod 0700, $cleanup_directory or die "Cannot restore cleanup fixture permissions: $!\n";
ok( !$cleanup_error && $cleanup_failure =~ /Cannot remove repair artifact/,
    'cleanup reports an artifact removal failure' );
ok( -e $cleanup_artifact, 'cleanup failure leaves the unremoved recovery artifact' );
unlink $cleanup_artifact, "$cleanup_directory/checkpoint.json"
  or die "Cannot remove cleanup fixture files: $!\n";
rmdir $cleanup_directory or die "Cannot remove cleanup fixture directory: $!\n";

select $previous_output;
close $progress or die "Cannot close translation progress: $!";
note($progress_output);
