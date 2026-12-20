package Model;
use xperl;
use Scalar::Util qw(blessed refaddr);

require './regen/diag_catalog.pm';
my $catalog = do './diag_conf.pl' or die $@ || $!;
my %metadata = map {
    $_->{code} => [Diag::Migration::diagnostic_relation($catalog, $_), $_->{payload}]
} @{Diag::Migration::diagnostics($catalog)};

# The proposed protected families have no registered classes yet.
# Tests can supply a classification for existing diagnostic records.
sub candidates ($failure, $family = undef) {
    my (@out, %seen, %emitted, %protected);
    my $emit = sub ($item, $diagnostic) {
        my $id = refaddr($item);
        unless (exists $emitted{$id}) {
            push @out, $emitted{$id} = { item => $item };
        }
        # A diagnostic thrown as a payload may also appear as a real root.
        $emitted{$id}{code} = $item->code if $diagnostic;
    };
    my @todo = map { [$_, 0, 0] } reverse @{$failure->contents};
    while (@todo) {
        my ($d, $wrapped, $finish) = @{pop @todo};
        if ($finish) {
            $emit->($d, 1);
            next;
        }
        next if $seen{refaddr($d)}{$wrapped}++;
        my ($relation, $payload) = @{$metadata{$d->code} // ['condition']};
        my $severity = $d->severity;
        next if $severity eq 'NOTE' || $relation eq 'annotation';
        my $eligible = $wrapped || $severity eq 'FATAL_ERROR' || $severity eq 'INTERNAL_ERROR';
        if ($relation eq 'wrapper') {
            if ($eligible) {
                if (!$family && defined $payload) {
                    for my $p (@{$d->params}) {
                        $emit->($p->{value}, 0) if $p->{name} eq $payload && ref $p->{value};
                    }
                }
                push @todo, [$d, 0, 1];
                $wrapped = 1;
            }
        }
        else {
            $emit->($d, 1) if $eligible;
            next if $relation eq 'condition' && !$family;
        }
        push @todo, map { [$_, $wrapped, 0] } reverse @{$d->contents};
    }
    # This walk includes closed contents. Only actual diagnostic occurrences
    # can confer protection, even when a payload is itself a diagnostic.
    if ($family) {
        for my $candidate (@out) {
            next unless exists $candidate->{code};
            my $kind = $family->($candidate->{item});
            push @{$protected{$kind}}, $candidate if defined $kind;
        }
        return $protected{Panic} // $protected{Interrupt} // [];
    }
    return \@out;
}

sub snapshot ($failure, $family = undef) {
    if ($family) {
        my $protected = candidates($failure, $family);
        return $protected if @$protected;
    }
    return candidates($failure);
}

sub match ($items, $op, $target) {
    for my $entry (@$items) {
        my $d = $entry->{item};
        return $d if $op eq 'is' && defined $entry->{code} && $entry->{code} eq $target;
        return $d if $op eq 'isa' && blessed($d) && UNIVERSAL::isa($d, $target);
        if ($op eq 'does' && $target eq 'XPerl::Kind::Timeout') {
            return $d if blessed($d) && (
                UNIVERSAL::isa($d, 'XPerl::Diagnostic::Error::Async::Timeout')
                || UNIVERSAL::isa($d, 'XPerl::Diagnostic::Error::IO::Async::Timeout'));
        }
    }
    return undef;
}

class Model::Group {
    field $heading :param :reader;
    field $members :param;
    ADJUST { $members = [@$members] }
    method members { return [@$members] }
    method member_count { return scalar @$members }
}

# An ordinary clause never searches group members.
sub select_one ($input, $selectors, $family = undef) {
    my $items = ref($input) eq 'Model::Group'
        ? [{item => $input}] : snapshot($input, $family);
    for my $i (keys @$selectors) {
        return [$i, $input] unless defined $selectors->[$i];
        my $binding = match($items, @{$selectors->[$i]});
        return [$i, $input, $binding] if defined $binding;
    }
    return undef;
}

sub group ($heading, @members) {
    die "empty group\n" unless @members;
    for my $member (@members) {
        next if ref($member) eq 'Model::Group';
        die "expected a failure\n" unless blessed($member)
            && UNIVERSAL::isa($member, 'XPerl::Exception') && $member->has_errors;
    }
    return Model::Group->new(heading => $heading, members => \@members);
}

# A repeated reference occupies a separate slot each time. Rebuild by slot,
# never by the identity of the exception or a diagnostic inside it.
sub leaves ($tree) {
    my @paths;
    my @todo = ([$tree]);
    while (@todo) {
        my $path = pop @todo;
        my $node = $path->[-1];
        if (ref($node) eq 'Model::Group') {
            push @todo, map { [@$path, $_] } reverse @{$node->members};
        }
        else {
            push @paths, $path;
        }
    }
    return @paths;
}

sub project ($tree, $keep) {
    my @todo = ([$tree, undef]);
    my (@result, $slot);
    $slot = 0;
    while (@todo) {
        my ($node, $start) = @{pop @todo};
        if (defined $start) {
            my @members = splice @result, $start;
            push @result, group($node->heading, @members) if @members;
        }
        elsif (ref($node) eq 'Model::Group') {
            push @todo, [$node, scalar @result];
            push @todo, map { [$_, undef] } reverse @{$node->members};
        }
        elsif ($keep->[$slot++]) {
            push @result, $node;
        }
    }
    return $result[0];
}

sub split_group ($tree, $test) {
    die "split needs list context\n" unless wantarray;
    my @keep = map { $test->($_->[-1]) ? 1 : 0 } leaves($tree);
    return (project($tree, \@keep), project($tree, [map { !$_ } @keep]));
}

sub subgroup ($tree, $test) {
    my ($selected) = split_group($tree, $test);
    return $selected;
}

# Each clause supplies a selector and a handler. The handler returns undef
# for handled, 'forward' for a neutral rethrow, or a new failure.
sub dispatch ($tree, $clauses, $family = undef) {
    my @items = map { snapshot($_->[-1], $family) } leaves($tree);
    my (@claimed, @forward, @new);
    for my $i (keys @$clauses) {
        die "unreachable clause\n" if !$clauses->[$i][0] && $i < $#$clauses;
    }
    for my $clause (@$clauses) {
        my ($selector, $handle) = @$clause;
        my (@selected, @bindings);
        for my $i (keys @items) {
            next if $claimed[$i];
            if ($selector) {
                my $item = match($items[$i], @$selector);
                next unless defined $item;
                push @bindings, $item;
            }
            $selected[$i] = $claimed[$i] = 1;
        }
        next unless @selected;
        my $part = project($tree, \@selected);
        $part = group(undef, $part) unless ref($part) eq 'Model::Group';
        my $action;
        try { $action = $handle->($part, \@bindings) }
        catch ($value, $exception) { $action = $exception }
        next unless defined $action;
        if (!ref($action) && $action eq 'forward') {
            $forward[$_] = 1 for grep { $selected[$_] } keys @selected;
        }
        else {
            die "invalid handler result\n" unless ref($action) eq 'Model::Group'
                || (blessed($action) && UNIVERSAL::isa($action, 'XPerl::Exception')
                    && $action->has_errors);
            push @new, $action;
        }
    }
    my $rest = project($tree, [map { !$claimed[$_] || $forward[$_] } keys @items]);
    push @new, $rest if defined $rest;
    return @new > 1 ? group(undef, @new) : $new[0];
}

1;
