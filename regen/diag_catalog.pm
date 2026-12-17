package Diag::Catalog;
use strict;
use warnings;
use Scalar::Util qw(refaddr);
require './regen/diag_json.pm';
require './regen/diag_plural.pm';
require './regen/diag_lib.pm';

my %metadata = (
    classes   => 'diagnostic_classes',
    tags      => 'diagnostic_tags',
    selectors => 'common',
    retired   => 'retired_numbers',
);

sub index_data {
    my $index = Diag::JSON::read_file('diag/catalog.json');
    die "Unsupported diagnostic catalog version\n" unless $index->{version} == 1;
    die "Missing English diagnostic profile\n" unless $index->{languages}{en};
    for my $name (@{$index->{definitions}}, keys %{$index->{languages}}) {
        die "Bad catalog file name '$name'\n" unless $name =~ /\A[A-Za-z][A-Za-z0-9_-]*\z/;
    }
    return $index;
}

sub operations {
    my $index = index_data();
    my $data = Diag::JSON::read_file('diag/metadata/operations.json');
    for my $lang (sort keys %{$index->{languages}}) {
        $data->{languages}{$lang} = Diag::JSON::read_file("diag/languages/$lang/operations.json");
    }
    return $data;
}

# Selector order is shared by reference. An inline list with the same
# elements as a named domain must keep its own identity.
sub domains {
    my ($entry, $convert) = @_;
    for my $arg (@{$entry->{args} || []}) {
        $arg->{selector_values} = $convert->($arg->{selector_values})
            if exists $arg->{selector_values};
    }
    for my $binding (values %{$entry->{operation_words} || {}}) {
        $binding->{operations} = $convert->($binding->{operations})
            if exists $binding->{operations};
    }
}

sub translations {
    my ($lang) = @_;
    die "Bad language '$lang'\n" unless $lang =~ /\A[A-Za-z][A-Za-z0-9_-]*\z/;
    return Diag::JSON::read_file("diag/languages/$lang/messages.json");
}

sub load {
    my ($self, %options) = @_;
    my $conf = index_data();
    my $files = delete $conf->{definitions};
    ($conf->{languages}, $conf->{plural_rules}) = Diag::Plural::catalog_rules(
        Diag::Plural::compile(), $conf->{languages},
        Diag::JSON::read_file('diag/metadata/plurals.json'),
    );
    delete $conf->{version};
    for my $name (keys %metadata) {
        $conf->{$metadata{$name}} = Diag::JSON::read_file("diag/metadata/$name.json");
    }
    $conf->{documentation} = Diag::JSON::read_file('diag/documentation/messages.json')
        unless $options{skip_documentation};

    my (%codes, %variants);
    for my $file (@$files) {
        my $entries = Diag::JSON::read_file("diag/definitions/$file.json");
        for my $code (sort keys %$entries) {
            my $entry = $entries->{$code};
            die "Invalid definition for $code in $file\n"
                unless ref($entry) eq 'HASH' && $entry->{severity} && $entry->{kind}
                    && !exists $entry->{code} && !exists $entry->{source_files};
            die "Duplicate diagnostic $code in $file\n" if exists $codes{$code};
            $codes{$code} = $entry;
            $entry->{code} = $code;
            domains($entry, sub {
                my ($value) = @_;
                return $value unless ref($value) eq 'HASH' && exists $value->{domain};
                my $name = $value->{domain};
                die "$code has invalid domain '$name'\n"
                    unless keys(%$value) == 1 && exists $conf->{common}{$name};
                return $conf->{common}{$name};
            });
            my %message;
            $message{templates}{en} = delete $entry->{message} if exists $entry->{message};
            for my $key (qw(args selectors dynamic)) {
                $message{$key} = delete $entry->{$key} if exists $entry->{$key};
            }
            $entry->{message} = \%message;
            for my $name (keys %{$entry->{variants} || {}}) {
                my $values = $entry->{variants}{$name}{values};
                $variants{$name} = $values;
                $values->{$_} = { en => $values->{$_} } for keys %$values;
            }
            $conf->{diagnostics}{$entry->{severity}}{$entry->{kind}}{$code} = $entry;
        }
    }

    my @languages = $options{languages} ? @{$options{languages}} : sort keys %{$conf->{languages}};
    for my $lang (@languages) {
        next if $lang eq 'en';
        die "Unknown language $lang\n" unless exists $conf->{languages}{$lang};
        my $table = translations($lang);
        die "Bad $lang translation table\n"
            unless ref($table) eq 'HASH' && ref($table->{messages}) eq 'HASH'
                && ref($table->{variants}) eq 'HASH' && keys(%$table) == 2;
        for my $code (keys %{$table->{messages}}) {
            my $entry = $codes{$code} or die "Unknown $lang diagnostic $code\n";
            die "Missing English message for $code\n" unless exists $entry->{message}{templates}{en};
            $entry->{message}{templates}{$lang} = $table->{messages}{$code};
        }
        for my $name (keys %{$table->{variants}}) {
            my $values = $variants{$name} or die "Unknown $lang variant $name\n";
            for my $arg (keys %{$table->{variants}{$name}}) {
                die "Unknown $lang binding $name.$arg\n" unless exists $values->{$arg};
                $values->{$arg}{$lang} = $table->{variants}{$name}{$arg};
            }
        }
    }
    return $conf;
}

sub language_tables {
    my ($conf) = @_;
    my %tables = map { $_ => { messages => {}, variants => {} } }
        grep { $_ ne 'en' } keys %{$conf->{languages}};
    for my $kinds (values %{$conf->{diagnostics}}) {
        for my $group (values %$kinds) {
            for my $entry (values %$group) {
                my $templates = exists $entry->{message} ? $entry->{message}{templates} : $entry->{message_template};
                for my $lang (grep { $_ ne 'en' } keys %$templates) {
                    $tables{$lang}{messages}{$entry->{code}} = $templates->{$lang};
                }
                for my $name (keys %{$entry->{variants} || {}}) {
                    my $values = $entry->{variants}{$name}{values};
                    for my $arg (keys %$values) {
                        my $texts = $values->{$arg};
                        for my $lang (grep { $_ ne 'en' } keys %$texts) {
                            $tables{$lang}{variants}{$name}{$arg} = $texts->{$lang};
                        }
                    }
                }
            }
        }
    }
    return \%tables;
}

# Return encoded files so import can finish validation before the first write.
sub translation_changes {
    my ($conf, $words) = @_;
    my $tables = language_tables($conf);
    my %changes;
    for my $lang (sort keys %{$conf->{languages}}) {
        my %files;
        $files{messages} = $tables->{$lang} unless $lang eq 'en';
        $files{operations} = $words->{languages}{$lang} if $words;
        for my $type (keys %files) {
            my $path = "diag/languages/$lang/$type.json";
            my $bytes = Diag::JSON::render($files{$type});
            next if $bytes eq Diag::Migration::read_source($path);
            # Preserve local formatting when the import changed another language.
            next if $bytes eq Diag::JSON::render(Diag::JSON::read_file($path));
            $changes{$path} = $bytes;
        }
    }
    return \%changes;
}

# Bulk conversion can add an alias to an existing definition. Keep the
# author's choice of file and collect new codes in misc for later review.
sub write_definitions {
    my ($conf, $changed) = @_;
    my (%files, %owner);
    for my $file (@{index_data()->{definitions}}) {
        my $entries = Diag::JSON::read_file("diag/definitions/$file.json");
        $files{$file} = $entries;
        $owner{$_} = $file for keys %$entries;
    }
    my %dirty;
    for my $code (keys %$changed) {
        my $file = $owner{$code} || 'misc';
        my $entry = Diag::Migration::canonical_diagnostic_schema($changed->{$code});
        $files{$file}{$code} = definition($entry, $conf->{common});
        $dirty{$file} = 1;
    }
    for my $file (sort keys %dirty) {
        my $path = "diag/definitions/$file.json";
        my $bytes = Diag::JSON::render($files{$file});
        open my $out, '>:raw', "$path.tmp" or die "Cannot open $path.tmp: $!\n";
        print {$out} $bytes or die "Cannot write $path.tmp: $!\n";
        close $out or die "Cannot close $path.tmp: $!\n";
        rename "$path.tmp", $path or die "Cannot publish $path: $!\n";
    }
}

sub definition {
    my ($diag, $common) = @_;
    my %entry = %$diag;
    my %domains = map { refaddr($common->{$_}) => $_ } keys %$common;
    my $macro = delete $entry{macro};
    $entry{macro} = $macro if defined $macro && $macro ne Diag::Migration::macro_name(\%entry);
    delete @entry{qw(code source_files)};
    my $message = delete $entry{message};
    $entry{message} = $message->{templates}{en} if exists $message->{templates};
    for my $key (qw(args selectors dynamic)) {
        $entry{$key} = $message->{$key} if exists $message->{$key};
    }
    $entry{args} = [map { +{%$_} } @{$entry{args}}] if exists $entry{args};
    if (my $words = $entry{operation_words}) {
        $entry{operation_words} = {map { $_ => { %{$words->{$_}} } } keys %$words};
    }
    domains(\%entry, sub {
        my ($value) = @_;
        my $name = $domains{refaddr($value)};
        return defined $name ? { domain => $name } : $value;
    });
    if (exists $entry{variants}) {
        my %variants;
        for my $name (keys %{$entry{variants}}) {
            my %variant = %{$entry{variants}{$name}};
            my $values = $variant{values};
            $variant{values} = { map { $_ => $values->{$_}{en} } keys %$values };
            $variants{$name} = \%variant;
        }
        $entry{variants} = \%variants;
    }
    return \%entry;
}

1;
