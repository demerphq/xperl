use strict;
use warnings;

package re::Debugger::Trace;

sub record {
    my ($pattern, $subject, $nurex, $structured, $eval_blocks, $ast) = @_;
    ($nurex, $structured) = (1, 1) if $ast;
    require re;
    require POSIX;
    my $precompiled = re::is_regexp($pattern);
    # The match runs in a child, which a piped open has to fork for.
    require Config;
    die "re::Debugger needs fork, which this perl does not have\n"
        unless $Config::Config{d_fork};
    my $pid = open my $pipe, '-|';
    die "Cannot fork match child: $!\n" unless defined $pid;
    unless ($pid) {
        open STDERR, '>&', \*STDOUT or die "Cannot redirect trace: $!\n";
        select STDOUT;
        STDOUT->autoflush(1);
        delete $ENV{PERL_RE_COLORS};
        alarm 30;
        local $SIG{__WARN__} = sub {
            my ($warning) = @_;
            chomp $warning;
            print STDOUT "\nREDEBUG WARNING ", re::Debugger::display($warning), "\n";
        };
        eval {
            run_child($pattern, $subject, $nurex, $structured, $eval_blocks, $precompiled, $ast);
            1;
        } or do {
            my $error = $@;
            chomp $error;
            print STDOUT "\nREDEBUG ERROR ", re::Debugger::display($error), "\n";
            POSIX::_exit(2);
        };
        # A caller's END blocks belong to the script that opened the viewer.
        POSIX::_exit(0);
    }

    # Bound the text before interpreting it or allocating replay events.
    my $trace = '';
    while (1) {
        my $read = sysread $pipe, my $chunk, 8192;
        if (!defined $read || length($trace) + $read > 4 * 1024 * 1024) {
            my $error = defined $read ? 'Trace exceeded 4 MiB' : "Cannot read trace: $!";
            kill 'KILL', $pid;
            close $pipe;
            die "$error\n";
        }
        last unless $read;
        $trace .= $chunk;
    }
    unless (close $pipe) {
        my $status = $?;
        my ($diagnostic) = $trace =~ /^REDEBUG ERROR (.*)$/m;
        if ($ast && defined $diagnostic && !$precompiled
            && (my $failed = failed_compile($trace, $diagnostic, $pattern)))
        {
            $failed->{subject} = $subject;
            return $failed;
        }
        my $reason = $status & 127 ? 'signal ' . ($status & 127)
                                  : 'exit ' . ($status >> 8);
        die "Match child failed ($reason)" .
            (defined $diagnostic ? " $diagnostic" : '') . "\n";
    }

    my $recording = parse($trace, $subject, $structured);
    die "This Nu-regex build did not record AST snapshots\n"
        if $ast && $recording->{events}[0]{kind} ne 'ast';
    $recording->{subject} = $subject;
    name_edited_nodes($recording, $precompiled ? "(?:$pattern)" : $pattern) if $ast;
    if (defined $recording->{source_packet}) {
        my $source = $precompiled ? "(?:$pattern)" : $pattern;
        $recording->{source} = decode_source(delete $recording->{source_packet}, $source);
    }
    add_source_layout($recording->{source}, $precompiled ? "(?:$pattern)" : $pattern);
    return $recording;
}

# A rewrite step names nodes by number. Put the text each one was
# parsed from beside its number, since the node may be gone from the
# tree by the time the step is shown.
sub name_edited_nodes {
    my ($recording, $pattern) = @_;
    my ($parsed) = grep { ($_->{kind} // '') eq 'ast' && $_->{text} eq 'Parsed' }
        @{$recording->{events}};
    return unless $parsed;
    my %span = map { $_->{id} => [ $_->{first}, $_->{last} ] } @{$parsed->{rows}};
    my $utf8 = utf8::is_utf8($pattern);
    my $bytes = $pattern;
    utf8::encode($bytes) if $utf8;

    for my $event (grep { $_->{edit} } @{$recording->{events}}) {
        $event->{text} =~ s{#(\d+)}{
            my ($first, $last) = @{ $span{$1} // [0, 0] };
            my $source = $last > $first && $last <= length $bytes
                       ? substr($bytes, $first, $last - $first) : '';
            utf8::decode($source) if $utf8;
            $source = substr($source, 0, 15) . '...' if length $source > 18;
            length $source ? '`' . re::Debugger::display($source) . "` #$1" : "#$1";
        }ge;
    }
}

sub run_child {
    my ($pattern, $subject, $nurex, $structured, $eval_blocks, $precompiled, $ast) = @_;
    my $has_nurex = re->can('_select');
    die "This Perl has no Nu-regex engine\n" if $nurex && !$has_nurex;
    my $engine = $nurex ? "use re 'nurex';\n"
               : $has_nurex ? "no re 'nurex';\n" : '';
    die "This Perl has no structured regex recorder\n"
        if $structured && !re->can('_record_exec');
    my $debug = $structured ? 'DUMP RECORD' : 'EXECUTE STATE BUFFERS DUMP';
    if (!$structured && $nurex && re->can('_source_map')) {
        $debug .= ' RECORD';
    }
    $debug .= ' AST' if $ast;
    my $flags = "use re Debug => qw($debug);\n";

    my $eval_mode = $eval_blocks ? "use re 'eval';\n" : "no re 'eval';\n";
    # Set the worker's lexical hints before interpolating the pattern.
    my $worker = eval($engine . $flags . $eval_mode . <<'WORKER');
sub {
    my ($pattern, $subject, $structured, $eval_blocks, $precompiled) = @_;
    my $code_can_run = $eval_blocks || $precompiled;
    print STDOUT "REDEBUG COMPILE\n";
    # A bare interpolated qr// can be reused without producing a DUMP.
    # Wrapping it recompiles the program while preserving its code closures.
    my $regex = $precompiled ? qr/(?:$pattern)/ : qr/$pattern/;
    print STDOUT "\n" if $code_can_run;
    if (re->can('_source_map')) {
        my $map = re::_source_map($regex);
        print STDOUT 'REDEBUG SOURCE ', unpack('H*', $map), "\n" if defined $map;
    }
    if (re->can('_rewrite_info')) {
        my ($metadata, $rendered) = re::_rewrite_info($regex);
        if (defined $metadata) {
            print STDOUT 'REDEBUG REWRITE ', unpack('H*', $metadata), "\n";
            if (defined $rendered) {
                my $utf8 = utf8::is_utf8($rendered) ? 1 : 0;
                utf8::encode($rendered) if $utf8;
                print STDOUT "REDEBUG RENDER $utf8 ", unpack('H*', $rendered), "\n";
            }
        }
    }
    if (re->can('_pretty_info')) {
        my ($metadata, $rendered) = re::_pretty_info($regex);
        if (defined $rendered) {
            my $utf8 = utf8::is_utf8($rendered) ? 1 : 0;
            utf8::encode($rendered) if $utf8;
            print STDOUT 'REDEBUG PRETTY_MAP ', unpack('H*', $metadata), "\n";
            print STDOUT "REDEBUG PRETTY_TEXT $utf8 ", unpack('H*', $rendered), "\n";
        }
    }
    print STDOUT "REDEBUG MATCH\n";
    my $result = 'no-match';
    my $run = sub {
        if ($subject =~ $regex) {
            my @start = @-;
            my @end = @+;
            $result = 'match';
            for my $i (0 .. $#end) {
                $result .= defined $start[$i] && defined $end[$i]
                    ? " $start[$i]:$end[$i]" : " -";
            }
        }
    };
    if ($structured) {
        my $buffer = '';
        my $completed = eval { $buffer = re::_record_exec($run, \$buffer); 1 };
        my $error = $@;
        die $error if !$completed && !length $buffer;
        print STDOUT "\n" if $code_can_run;
        print STDOUT 'REDEBUG RECORD ', unpack('H*', $buffer), "\n";
        if (!$completed) {
            chomp $error;
            print STDOUT 'REDEBUG EXCEPTION ', re::Debugger::display($error), "\n";
            return;
        }
    } else {
        $run->();
        print STDOUT "\n" if $code_can_run;
    }
    print STDOUT "REDEBUG RESULT $result\n";
}
WORKER
    die $@ unless $worker;
    $worker->($pattern, $subject, $structured, $eval_blocks, $precompiled);
}

sub parse {
    my ($trace, $subject, $structured) = @_;
    my $program = { listing => [], nodes => {}, search => [] };
    my %programs = (0 => $program);
    my (%block_values, %block_locations);
    my $dump = $program;
    my @lines = split /\n/, $trace;
    my (@events, @warnings, @trie_frames, @dump_tries, @ast);
    my ($snapshot, $emission_line, @emitted, @sent_rows);

    # One entry per compile whose parser is still running. A pattern
    # can compile another one before its own parse is complete.
    my @parses;
    my ($phase, $listing, $compiled, $match_starts) = ('startup', 0, 0, 0);
    my ($trie, $result, $compile_line, $result_line, $dispatch, $binary, $source_packet);
    my ($rewrite_packet, $rendered, $rendered_utf8);
    my ($pretty_packet, $pretty, $pretty_utf8);

    for my $line_number (0 .. $#lines) {
        my $line = $lines[$line_number];
        if ($line eq 'REDEBUG COMPILE') {
            $phase = 'compile';
            $compile_line = $line_number;
            next;
        }
        if ($line eq 'REDEBUG MATCH') {
            $phase = 'match';
            next;
        }
        next if $phase eq 'compile' && parser_line(\@parses, $line, $line_number);
        if ($phase eq 'compile' && @parses && $line !~ /^REDEBUG PARSE /) {
            finish_parser_step($parses[-1]);
        }
        if ($phase eq 'compile' && $line =~ /^REDEBUG AST BEGIN (.+)$/) {
            # A pattern containing Perl code can compile component regexes.
            # The last complete compile supplies the program we replay.
            if ($1 eq 'Parsed') {
                @emitted = ();
                my $parse = pop @parses;
                @ast = $parse ? @{$parse->{steps}} : ();
            }
            my $stage = $1;
            $snapshot = { kind => 'ast', text => $stage, rows => [], trace_line => $line_number };
            @$snapshot{qw(edit text)} = (1, "Rewrite: $1") if $stage =~ /^edit: (.+)$/;
            next;
        }
        if ($phase eq 'compile' && $line =~ /^REDEBUG EMIT (\d+) (\d+) (\d+)$/) {
            push @emitted, { id => $1, first => $2, end => $3, trace_line => $line_number }
                if $3 > $2;
            next;
        }
        # A snapshot repeats rows of the one before by count: KEEP from
        # its start and TAIL from its end.
        if ($snapshot && $line =~ /^REDEBUG AST (KEEP|TAIL) (\d+)$/) {
            my $count = $2 > @sent_rows ? @sent_rows : $2;
            my @same = $1 eq 'KEEP' ? @sent_rows[0 .. $count - 1]
                                    : @sent_rows[@sent_rows - $count .. $#sent_rows];
            push @{$snapshot->{rows}}, map { copy_ast_row($_) } @same;
            next;
        }
        if ($snapshot && $line =~ /^REDEBUG AST NODE (\d+) (\d+) (\d+) (\d+) (.+)$/) {
            push @{$snapshot->{rows}}, { id => $1, first => $2, last => $3,
                                        depth => $4, description => $5 };
            next;
        }
        if ($snapshot && @{$snapshot->{rows}} && $line =~ /^REDEBUG AST RANGE (\d+) (\d+)$/) {
            push @{$snapshot->{rows}[-1]{ranges}}, [$1, $2];
            next;
        }
        if ($snapshot && $line eq 'REDEBUG AST TRUNCATED') {
            $snapshot->{truncated} = 1;
            next;
        }
        if ($snapshot && $line eq 'REDEBUG AST END') {
            @sent_rows = map { copy_ast_row($_) } @{$snapshot->{rows}};
            add_ast_snapshot(\@ast, $snapshot);
            undef $snapshot;
            next;
        }
        if ($line =~ /^REDEBUG PROGRAM (\d+) (.+)$/) {
            $dump = $programs{$1} = { listing => [], nodes => {}, search => [], pattern => $2 };
            $phase = 'program';
            $listing = 1;
            @dump_tries = ();
            next;
        }
        if ($line eq 'REDEBUG END PROGRAM') {
            $phase = 'match';
            next;
        }
        if ($line =~ /^REDEBUG RETURN (\d+) (.+)$/) {
            $block_values{$1} = $2;
            next;
        }
        if ($line =~ /^REDEBUG BLOCK_SOURCE (\d+) (\d+) ((?:[0-9a-f]{2})+)$/) {
            $block_locations{$1} = { file => pack('H*', $3), line => 0 + $2 };
            next;
        }
        if ($line =~ /^REDEBUG WARNING (.*)$/) {
            push @warnings, $1;
            next;
        }
        if ($line =~ /^REDEBUG SOURCE ((?:[0-9a-f]{2})+)$/) {
            $source_packet = pack 'H*', $1;
            next;
        }
        if ($line =~ /^REDEBUG REWRITE ((?:[0-9a-f]{2})*)$/) {
            $rewrite_packet = pack 'H*', $1;
            next;
        }
        if ($line =~ /^REDEBUG RENDER ([01]) ((?:[0-9a-f]{2})*)$/) {
            ($rendered_utf8, $rendered) = ($1, pack('H*', $2));
            next;
        }
        if ($line =~ /^REDEBUG PRETTY_MAP ((?:[0-9a-f]{2})*)$/) {
            $pretty_packet = pack 'H*', $1;
            next;
        }
        if ($line =~ /^REDEBUG PRETTY_TEXT ([01]) ((?:[0-9a-f]{2})*)$/) {
            ($pretty_utf8, $pretty) = ($1, pack('H*', $2));
            next;
        }

        if ($phase eq 'compile' || $phase eq 'program') {
            $dump->{compiler} = 'Nu-regex' if $line eq 'Nu-regex compiler';
            if ($line eq 'Final program:') {
                $emission_line = $line_number if $phase eq 'compile';
                # Runtime code compilation can dump its component patterns
                # before the final listing of the pattern to be matched.
                @{$dump}{qw(listing nodes search)} = ([], {}, []);
                delete $dump->{has_eval};
                @dump_tries = ();
                $compiled = $listing = 1;
            } elsif ($listing) {
                if ($line =~ /^\s*(\d+):( +)(\S.*)[ \t]+\((-?\d+|FAIL)\)\s*$/) {
                    my ($node, $indent, $description, $next) = ($1, $2, $3, $4);
                    my $depth = (length($indent) - 1) / 2;
                    pop @dump_tries while @dump_tries && $dump_tries[-1]{depth} >= $depth;
                    push @{$dump->{listing}}, [$node, $line];
                    $dump->{nodes}{$node} = { description => $description, next => $next };
                    $dump->{has_eval} = 1 if $description =~ /^EVAL\b/;
                    if ($description =~ /^TRIE\b/) {
                        push @dump_tries, { node => $node, depth => $depth };
                    }
                } elsif ($line =~ /^( *)(<.*>|\?\?\?)(\.{3})? +(?:\((\d+)\))?\s*$/) {
                    my ($column, $text, $ellipsis, $target) = (length($1), $2, $3, $4);
                    # dumpuntil prints a word at depth + 3 and can dump its
                    # continuation, including nested tries, before the next word.
                    my @owners = grep { 2 * (($_->{depth} + 3) % 20) == $column } @dump_tries;
                    if (@owners == 1) {
                        my $owner = $owners[0]{node};
                        my $node = $dump->{nodes}{$owner};
                        pop @dump_tries while $dump_tries[-1]{node} != $owner;
                        my $words = $node->{words} //= [];
                        push @$words, { text => $text . ($ellipsis // ''),
                                        continuation => $target // $node->{next} };
                        push @{$dump->{listing}}, [$owner, $line, scalar @$words];
                    } else {
                        # The trace wraps indentation at depth 20. A skipped
                        # word makes later word numbers uncertain for its trie.
                        $dump->{nodes}{$_->{node}}{ambiguous_words} = 1 for @owners;
                        push @{$dump->{listing}}, [undef, $line];
                    }
                } else {
                    $listing = 0;
                }
            }
            if ($compiled && $line =~ /^(?:anchored\b|floating\b|stclass\b|minlen\b|noscan\b)/) {
                push @{$dump->{search}}, $line;
            }
            next;
        }
        next unless $phase eq 'match';

        if (!$structured && $program->{has_eval} && $line =~ /^\s*Matching REx\b/
            && ++$match_starts > 1) {
            $program->{nested_subject} = 1;
        }
        if (!$structured && ($program->{nested_subject}
            || $line =~ /^\s*deferred EVAL: Matching embedded\b/)) {
            # Node numbers in a returned or nested program can collide with
            # the initial listing. The trace has no program IDs to join on.
            $program->{multiple_programs} = 1;
        }
        if ($structured && $line =~ /^REDEBUG RECORD ((?:[0-9a-f]{2})*)$/) {
            $binary = pack 'H*', $1;
            next;
        }
        if ($line =~ /^REDEBUG EXCEPTION (.*)$/) {
            $result = { kind => 'result', outcome => 'exception', text => $1 };
            $result_line = $line_number;
            last;
        }
        if ($line =~ /^REDEBUG RESULT (no-match|match)((?: (?:\d+:\d+|-))*)$/) {
            my ($outcome, $spans) = ($1, $2);
            my @captures = map { $_ eq '-' ? undef : [split /:/, $_] }
                           split ' ', $spans;
            $result = { kind => 'result', outcome => $outcome, captures => \@captures };
            $result_line = $line_number;
            last;
        }

        if ($line =~ /^\s*(?:(-?\d+) (<.*>)[ \t]*)?\s*\|\s*(\d+)\|\s+(.*)$/) {
            my ($offset, $window, $depth, $body) = ($1, $2, $3, $4);
            $#trie_frames = $depth - 1 if @trie_frames > $depth;
            my $event = parse_step($body);
            next unless $event;
            if ($event->{kind} eq 'node') {
                $trie = $event->{description} =~ /^TRIE\b/ ? $event->{node} : undef;
                $dispatch = $event;
            } elsif ($event->{kind} eq 'trie_word') {
                $event->{node} = $trie if defined $trie;
                $dispatch = undef;
            } elsif ($event->{kind} eq 'push') {
                $trie_frames[$event->{slot}] = $trie if $event->{state} =~ /^TRIE_next\b/;
            } elsif ($event->{kind} eq 'pop') {
                # Failure resumes TRIE_next without another TRIE dispatch.
                $trie = $event->{state} =~ /^TRIE_next\b/ && !$event->{reason}
                      ? $trie_frames[$event->{slot}] : undef;
                $#trie_frames = $event->{slot} - 1 if @trie_frames > $event->{slot};
                $dispatch = undef;
            } elsif ($event->{kind} eq 'fail' && $dispatch) {
                $event->{failed_dispatch} = $dispatch;
                $dispatch = undef;
            }
            if (defined $offset) {
                $event->{byte} = 0 + $offset;
                $event->{subject_window} = $window;
            }
            $event->{depth} = 0 + $depth;
            $event->{trace_line} = $line_number;
            push @events, $event;
        } elsif ($line =~ /^(?:Intuit:|Matching REx |Matching stclass |Matches word |Pattern failed\.|regmatch start$|Match (?:failed|successful!))/) {
            $dispatch = undef;
            my $event = { kind => 'engine', text => $line, trace_line => $line_number };
            if ($line =~ /^Match (?:failed|successful!)/) {
                $event->{finished} = 1;
            }
            push @events, $event;
        }
    }

    die "Match child did not report a result\n" unless $result;
    die "Unrecognized regex DUMP trace\n" unless $compiled && @{$program->{listing}};
    if ($structured) {
        die "Match child did not report a structured recording\n" unless defined $binary;
        @events = decode_events($binary, \%programs, $subject, \%block_values, \%block_locations);
        if (!@events && $result->{outcome} eq 'no-match') {
            my ($minimum) = (join ' ', @{$program->{search}}) =~ /\bminlen (\d+)/;
            if (defined $minimum && length($subject) < $minimum) {
                push @events, { kind => 'search', byte => 0, subject_char => 0,
                    subject_window => '<> <' . substr($subject, 0, 12) . '>',
                    text => "Subject is shorter than the minimum match length of $minimum characters",
                    inferred => 1,
                };
            }
        }
    }
    $result->{trace_line} = $result_line;
    push @events, $result;
    if (@ast) {
        unshift @events, @ast, emit_steps($ast[-1], \@emitted),
            { kind => 'emission', text => 'Emitted the regnode program',
              trace_line => $emission_line };
    }
    return {
        program => $program, programs => \%programs, events => \@events, warnings => \@warnings,
        trace_lines => \@lines, compile_line => $compile_line,
        source_packet => $source_packet,
        rewrite => defined $rewrite_packet
            ? decode_rewrite($rewrite_packet, $rendered, $rendered_utf8) : undef,
        pretty => defined $pretty_packet
            ? decode_rewrite($pretty_packet, $pretty, $pretty_utf8, 1) : undef,
    };
}

# One step for each node of the final tree that produced regnodes, in
# program order with a group ahead of what it contains.
sub emit_steps {
    my ($tree, $emitted) = @_;
    my %row = map { $_->{id} => $_ } @{$tree->{rows}};

    # A wrapper that wrote the same regnodes as the node inside it adds
    # nothing, so the innermost node stands for that range.
    my %innermost;
    for my $emit (grep { $row{$_->{id}} } @$emitted) {
        my $kept = \$innermost{"$emit->{first} $emit->{end}"};
        $$kept = $emit if !$$kept || $row{$emit->{id}}{depth} > $row{$$kept->{id}}{depth};
    }
    return map {
        my $row = $row{$_->{id}};
        {
            kind => 'emit', trace_line => $_->{trace_line},
            emit_range => [ $_->{first}, $_->{end} ], row => $row,
            text => "Emit #$row->{id} $row->{description}",
        }
    } sort { $a->{first} <=> $b->{first} || $b->{end} <=> $a->{end} } values %innermost;
}

# The regnodes of the finished program that an emission step wrote. A
# later pass can fold them into an earlier regnode, as a trie does with
# the words of its alternatives. Then that regnode stands for them.
sub emitted_nodes {
    my ($replay, $event) = @_;
    my ($first, $end) = @{$event->{emit_range}};
    my @nodes = map { $_->[0] } grep { defined $_->[0] && !defined $_->[2] }
        @{$replay->{program}{listing}};
    my @written = grep { $_ >= $first && $_ < $end } @nodes;
    return (\@written, 0) if @written;
    my ($holder) = reverse grep { $_ < $first } @nodes;
    return ([ defined $holder ? $holder : () ], 1);
}

# Apply one line of the parser's report to the compile it belongs to.
# Returns true when the line was part of that report.
sub parser_line {
    my ($parses, $line, $line_number) = @_;
    if ($line =~ /^REDEBUG PARSE STEP (\d+) (\d+) (\d+) (.+)$/) {
        my ($cursor, $id, $count, $action) = ($1, $2, $3, $4);
        finish_parser_step($parses->[-1]) if @$parses;
        push @$parses, { rows => [], steps => [] }
            if !@$parses || ($id == 0 && $count == 1 && $action eq 'open group');
        my $parse = $parses->[-1];

        # The count is of the whole tree. Rows stop at the first 256.
        my $total = $count;
        $count = 256 if $count > 256;
        my $removed = ($parse->{total} // 0) - $total;
        $parse->{total} = $total;
        $#{$parse->{rows}} = $count - 1 if @{$parse->{rows}} > $count;
        push @{$parse->{steps}}, {
            ($removed > 0 ? (removed => $removed) : ()),
            ($total > 256 ? (truncated => 1, total => $total) : ()),
            kind => 'ast', parser => 1, text => "Parser: $action", cursor => $cursor,
            node => $id, changed => {}, trace_line => $line_number,
        };
        return 1;
    }
    if (@$parses && $line =~ /^REDEBUG PARSE NODE (\d+) (\d+) (\d+) (\d+|-) (\d+) (.+)$/) {
        my $parse = $parses->[-1];
        $parse->{rows}[$1] = { id => $2, first => $3, depth => $5, description => $6,
                               $4 eq '-' ? (open => 1) : (last => $4) };
        $parse->{steps}[-1]{changed}{$1} = 1;
        return 1;
    }
    return 0;
}

# A pattern that does not compile still has the parser's steps up to
# the error. Replay those, ending at the nodes left open.
sub failed_compile {
    my ($trace, $diagnostic, $pattern) = @_;
    my @lines = split /\n/, $trace;
    my @parses;
    for my $line_number (0 .. $#lines) {
        my $line = $lines[$line_number];
        next if parser_line(\@parses, $line, $line_number);
        finish_parser_step($parses[-1]) if @parses;
        pop @parses if $line eq 'REDEBUG AST BEGIN Parsed';
    }
    my $parse = $parses[-1];
    return unless $parse && @{$parse->{steps}};
    finish_parser_step($parse);

    # Perl marks the position in the message. Use it when the text
    # before the marker is the pattern's own spelling.
    my $utf8 = utf8::is_utf8($pattern) ? 1 : 0;
    my $cursor = $parse->{steps}[-1]{cursor};
    if ($diagnostic =~ m{ in m/(.*) <-- HERE }s && index($pattern, $1) == 0) {
        my $read = $1;
        utf8::encode($read) if $utf8;
        $cursor = length $read;
    }

    my $rows = $parse->{rows};
    my ($deepest) = grep { $rows->[$_]{open} } reverse 0 .. $#$rows;
    my $program = { listing => [], nodes => {}, search => [], compiler => 'Nu-regex' };
    return {
        program => $program, programs => { 0 => $program },
        warnings => [ map { /^REDEBUG WARNING (.*)$/ ? $1 : () } @lines ],
        trace_lines => \@lines, compile_failed => 1,
        source => { %{ pattern_columns($pattern, $utf8) }, ranges => {}, search => {} },
        events => [
            @{$parse->{steps}},
            { kind => 'ast', parser => 1, text => 'Parser: stopped', error => $diagnostic,
              cursor => $cursor, focus => $deepest // 0,
              rows => [ map { $_->{open} ? { %$_, last => $cursor } : $_ } @$rows ] },
        ],
    };
}

# Give the latest parser step its own view of the tree. A node the
# parser is still building ends at the parser's position.
sub finish_parser_step {
    my ($parse) = @_;
    my $step = $parse->{steps}[-1];
    return if !$step || $step->{rows};
    my $changed = delete $step->{changed};
    my $rows = $parse->{rows};
    $step->{rows} = [ map {
        my $row = $rows->[$_];
        $row->{open} || $changed->{$_}
            ? { %$row, last => $row->{last} // $step->{cursor}, changed => $changed->{$_} }
            : $row;
    } 0 .. $#$rows ];
    my $node = delete $step->{node};
    $step->{focus} = $node < @$rows ? $node : $#$rows;
}

sub ast_row_key {
    my ($row) = @_;
    return join "\0", @$row{qw(id first last depth description)},
        map { "@$_" } @{$row->{ranges} // []};
}

sub add_ast_snapshot {
    my ($snapshots, $current) = @_;
    # An edit within a pass is compared with the tree just before it. The
    # checkpoint that closes a pass is compared with the checkpoint before,
    # so it marks everything the pass changed.
    my ($previous) = $current->{edit} ? $snapshots->[-1]
                                      : grep { !$_->{edit} } reverse @$snapshots;

    # The side-by-side view puts each new tree in the pane the last
    # one did not use, so the tree it came from stays where it was.
    # A checkpoint that repeats the tree of its last edit keeps its pane.
    if (my $last = $snapshots->[-1]) {
        my $same = join("\n", map { ast_row_key($_) } @{$last->{rows}})
                eq join("\n", map { ast_row_key($_) } @{$current->{rows}});
        $current->{side} = ($last->{side} // 0) ^ ($same ? 0 : 1);
        $current->{before} = $previous if $previous && !$previous->{parser};
    }
    if ($previous) {
        my @old = map { ast_row_key($_) } @{$previous->{rows}};
        my @new = map { ast_row_key($_) } @{$current->{rows}};
        my $complete = !$previous->{truncated} && !$current->{truncated};
        if ($complete && join("\n", @old) eq join("\n", @new)) {
            return if $current->{edit}
                || ($current->{text} ne 'Optimized' && !$previous->{parser});
            @$current{qw(rows focus display before)} = @$previous{qw(rows focus display before)};
            push @$snapshots, $current;
            return;
        }
        return push @$snapshots, $current if $previous->{parser};
        my %old = map { $_ => 1 } @old;
        my %remaining = map { $_->{id} => 1 } @{$current->{rows}};
        $current->{removed} = grep { !$remaining{$_->{id}} } @{$previous->{rows}} if $complete;
        for my $i (0 .. $#new) {
            next if $old{$new[$i]};
            $current->{rows}[$i]{changed} = 1;
            $current->{focus} //= $i;
        }

        # Keep the rows that went away on view, where they used to be,
        # so a step that names a removed node still shows it.
        if ($current->{removed}) {
            my %place = map { $current->{rows}[$_]{id} => $_ } 0 .. $#{$current->{rows}};
            my ($next, @display) = (0);
            for my $row (@{$previous->{rows}}) {
                my $at = $place{$row->{id}};
                if (!defined $at) {
                    push @display, { %$row, ghost => 1 };
                } elsif ($at >= $next) {
                    push @display, @{$current->{rows}}[$next .. $at];
                    $next = $at + 1;
                }
            }
            push @display, @{$current->{rows}}[$next .. $#{$current->{rows}}];
            $current->{display} = \@display;
        }

        # When rows only went away, select the node that held the first.
        if (!defined $current->{focus} && $current->{removed}) {
            my $rows = $previous->{rows};
            my ($gone) = grep { !$remaining{$rows->[$_]{id}} } 0 .. $#$rows;
            my ($parent) = grep { $rows->[$_]{depth} < $rows->[$gone]{depth} } reverse 0 .. $gone - 1;
            ($current->{focus}) = grep { $current->{rows}[$_]{id} == $rows->[$parent]{id} }
                0 .. $#{$current->{rows}} if defined $parent;
        }
    }
    push @$snapshots, $current;
}

# A pattern written over several lines also gets a view that keeps its
# line breaks, for the pattern pane of the terminal view.
sub add_source_layout {
    my ($source, $pattern) = @_;
    return unless $source && index($pattern, "\n") >= 0;
    $source->{layout} = pattern_columns($pattern, utf8::is_utf8($pattern), 1);
}

# The viewer marks and rearranges the rows of a step, so a row that
# one snapshot shares with the next is copied.
sub copy_ast_row {
    my ($row) = @_;
    return { %$row, ($row->{ranges} ? (ranges => [ map { [@$_] } @{$row->{ranges}} ]) : ()) };
}

sub pattern_columns {
    my ($pattern, $utf8, $multiline) = @_;
    my ($byte, $text) = (0, '');
    my %column;
    for my $char (split //, $pattern) {
        $column{$byte} = length $text;
        $text .= $multiline && $char eq "\n" ? $char : re::Debugger::display($char);
        utf8::encode($char) if $utf8;
        $byte += length $char;
    }
    $column{$byte} = length $text;
    return { text => $text, columns => \%column, size => $byte };
}

my $search_map_node = 0xFFFFFFFF;

sub decode_source {
    my ($packet, $pattern) = @_;
    return if length($packet) < 8 || (length($packet) - 8) % 16;
    my ($utf8, $size, @records) = unpack 'L*', $packet;
    my $view = pattern_columns($pattern, $utf8);
    return unless $view->{size} == $size;
    my $column = $view->{columns};
    my (%ranges, %search);
    for (my $i = 0; $i < @records; $i += 4) {
        my ($node, $word, $first, $last) = @records[$i .. $i + 3];
        if ($first == 0xFFFFFFFF && $last == $first) {
            delete $ranges{$node};
        } elsif ($first <= $last && exists $column->{$first} && exists $column->{$last}) {
            if ($node == $search_map_node) {
                push @{$search{$word}}, [$first, $last];
            } else {
                push @{$ranges{$node}{$word}}, [$first, $last];
            }
        }
    }
    return { %$view, ranges => \%ranges, search => \%search };
}

sub decode_rewrite {
    my ($packet, $rendered, $utf8, $multiline) = @_;
    return if length($packet) % 16;
    my $view;
    if (defined $rendered) {
        my $pattern = $utf8 ? Encode::decode('UTF-8', $rendered, Encode::FB_CROAK()) : $rendered;
        $view = pattern_columns($pattern, $utf8, $multiline);
    }
    my @records = unpack 'L*', $packet;
    my (%nodes, %search);
    for (my $i = 0; $i < @records; $i += 4) {
        my ($node, $flags, $first, $last) = @records[$i .. $i + 3];
        my $valid = $view && $first < $last
                 && exists $view->{columns}{$first} && exists $view->{columns}{$last};
        if ($node == $search_map_node) {
            push @{$search{$flags}}, [$first, $last] if $valid;
            next;
        }
        my $entry = { flags => $flags };
        if ($valid) {
            $entry->{ranges} = [[$first, $last]];
        }
        $nodes{$node} = $entry;
    }
    return { view => $view, nodes => \%nodes, search => \%search };
}

my %search_text = (
    I => 'Searching for required substrings and a candidate start',
    a => 'Found the anchored check string',
    f => 'Found the floating check string',
    u => 'Did not find the anchored check string in range',
    v => 'Did not find the floating check string in range',
    R => 'Search optimizer rejected all candidates',
    N => 'Start-class check rejected all candidates',
    W => 'First literal cannot match at the anchored start',
    b => 'Searching for the character a lookbehind needs',
    w => 'Checking that whitespace covers the whole subject',
    x => 'The search found no match, without executing regnodes',
    E => 'End-class check rejected the subject',
);

my %search_fact = (
    a => ord('a'), u => ord('a'),
    f => ord('f'), v => ord('f'),
    S => ord('s'), C => ord('s'), N => ord('s'),
    E => ord('e'),
);

sub describe_search {
    my ($op, $byte, $value, $state_name) = @_;
    return $search_text{$op} if exists $search_text{$op};
    return 'Search kept this candidate start' if $op eq 'M' && $byte == $value;
    return "Search moved the candidate start from byte $value to $byte" if $op eq 'M';
    return "No legal start with a minimum match length of $value characters" if $op eq 'L';
    return "End constraint moved the candidate start from byte $value to $byte" if $op eq 'T';
    return "\\G moved the candidate start from byte $value to $byte" if $op eq 'P';
    return "\\G at byte $value cannot satisfy the requested start" if $op eq 'p';
    return "Substring checks matched bytes [$byte,$value) without executing regnodes" if $op eq 'A';
    return "The search matched bytes [$byte,$value) without executing regnodes" if $op eq 'D';
    return "The start class matched bytes [$byte,$value) without executing regnodes" if $op eq 'C';
    if ($op eq 'S') {
        my $class = $state_name && $state_name->($value);
        return $class ? "Scanning the start class ($class)" : 'Scanning the start class';
    }
    return 'Search decision';
}

sub decode_events {
    my ($buffer, $programs, $subject, $block_values, $block_locations) = @_;
    my $size = length pack 'j6', (0) x 6;
    die "Invalid structured record length\n" if length($buffer) % $size;
    my %kind_for = (
        A => 'attempt', D => 'node', R => 'resume', P => 'push', B => 'pop',
        T => 'trie_word', O => 'open', C => 'close', K => 'cache',
        F => 'fail', Z => 'attempt_end', '!' => 'truncated',
        E => 'block_enter', L => 'block_return', X => 'block_unwind', G => 'program',
        Q => 'search',
    );
    require re;
    my $state_name = re->can('_record_state_name');
    my (@events, @changes, %utf8_offsets, %states);
    my ($utf8, $history_ended, $program_id) = (0, 0, 0);
    my $fold = 0;
    for (my $i = 0; $i < length $buffer; $i += $size) {
        my ($code, $byte, $depth, $node, $arg, $value) =
            unpack 'j6', substr($buffer, $i, $size);
        my $tag = chr $code;
        if ($tag eq 'V') {
            my $span = $byte < 0 ? undef : {
                start => $value,
                end => $byte,
                char_start => $utf8 ? $utf8_offsets{$value} : $value,
                char_end => $utf8 ? $utf8_offsets{$byte} : $byte,
            };
            push @changes, [$arg, $span];
            next;
        }
        if ($tag eq 'U') {
            $history_ended = 1;
            next;
        }
        if ($tag eq 'Y') {
            $fold = $arg;
            next;
        }

        my $kind = $kind_for{$tag} // die "Unknown regex record tag $tag\n";
        my $event = { kind => $kind };
        push @events, $event;
        if ($tag eq '!') {
            $event->{text} = 'Recording stopped after 32768 engine events';
            last;
        }

        if ($tag eq 'A' || $tag eq 'Q') {
            $program_id = 0;
            $fold = 0;
            $utf8 = $tag eq 'Q' ? $node : $arg;
            $event->{capture_count} = $value - 1 if $tag eq 'A' && $value;
            if ($utf8 && !%utf8_offsets) {
                my ($offset, $char) = (0, 0);
                for my $piece (split //, $subject) {
                    $utf8_offsets{$offset} = $char++;
                    utf8::encode($piece);
                    $offset += length $piece;
                }
                $utf8_offsets{$offset} = $char;
            }
        }
        $program_id = $arg if $tag eq 'G';
        $event->{program_id} = $program_id;
        $event->{capture_changes} = [splice @changes] if @changes;
        $event->{capture_history_ended} = 1 if $history_ended;
        $history_ended = 0;

        $event->{byte} = $byte;
        $event->{fold} = $fold if $fold;
        $event->{depth} = $depth unless $tag eq 'Q';
        $event->{node} = $node if $tag ne 'Q' && $node >= 0;
        my $char = $utf8 ? $utf8_offsets{$byte} : $byte;
        if (defined $char && $char >= 0 && $char <= length $subject) {
            $event->{subject_char} = $char;
            my $start = $char > 12 ? $char - 12 : 0;
            $event->{subject_window} = '<' . substr($subject, $start, $char - $start)
                                     . '> <' . substr($subject, $char, 12) . '>';
        }
        if ($tag eq 'Q') {
            my $operation = chr $arg;
            $event->{text} = describe_search($operation, $byte, $value, $state_name);
            $event->{search_fact} = $search_fact{$operation} if exists $search_fact{$operation};
        } elsif ($tag eq 'D') {
            my $program = $programs->{$program_id};
            my $entry = $program && $program->{nodes}{$node};
            $event->{description} = ($entry && $entry->{description}) // "opcode #$arg";
            $event->{next} = ($entry && $entry->{next}) // '?';
        } elsif ($tag eq 'T') {
            $event->{word} = $arg;
            $event->{continuation} = $value;
        } elsif ($tag eq 'B' || $tag eq 'P') {
            $event->{slot} = $tag eq 'P' ? $depth : $depth - 1;
            $event->{state} = $states{$arg} //=
                ($state_name && $state_name->($arg)) || "state #$arg";
            $event->{reason} = $tag eq 'B' && $value
                ? ($value == 1 ? '(yes)' : '(no final)') : undef;
        } elsif ($tag eq 'O' || $tag eq 'C') {
            $event->{capture} = $arg;
            $event->{start} = $tag eq 'O' ? $byte : $value;
            $event->{end} = $byte if $tag eq 'C';
        } elsif ($tag eq 'R' || $tag eq 'F') {
            my $state = $states{$arg} //=
                ($state_name && $state_name->($arg)) || "state #$arg";
            $event->{text} = $tag eq 'R' ? "Resume $state" : "Failed in $state";
        } elsif ($tag eq 'K') {
            $event->{text} = "Cached failure at regnode $node";
        } elsif ($tag eq 'A' || $tag eq 'Z') {
            $event->{text} = $tag eq 'A' ? 'Match attempt started'
                          : $arg ? 'Match attempt succeeded' : 'Match attempt failed';
        } elsif ($tag eq 'E' || $tag eq 'L' || $tag eq 'X') {
            my @groups = ('(?{ ... })', '(?(?{ ... }) ...)', '(??{ ... })');
            $event->{text} = $tag eq 'E' ? "Enter block #$arg $groups[$value]"
                           : $tag eq 'X' ? "Unwind from block #$arg $groups[$value]"
                           : "Return from block #$arg";
            $event->{text} .= $value ? ' (true)' : ' (false)' if $tag eq 'L' && $value >= 0;
            $event->{return_value} = $block_values->{$arg} if $tag eq 'L' && $value < 0;
            $event->{block_location} = $block_locations->{$arg} if exists $block_locations->{$arg};
            if ($programs->{$arg}) {
                if ($tag eq 'E') {
                    $programs->{$arg}{caller} = [$program_id, $node];
                } elsif ($tag eq 'L') {
                    $event->{returned_program_id} = $arg;
                }
            }
        } elsif ($tag eq 'G') {
            my $pattern = $programs->{$arg} && $programs->{$arg}{pattern};
            $event->{text} = $arg == 0 ? 'Switch to outer program'
                           : $arg < 0 ? 'Returned program listing limit reached'
                           : "Switch to returned program #$arg" . (defined $pattern ? " $pattern" : '');
        }
    }
    return @events;
}

sub parse_step {
    my ($body) = @_;
    if ($body =~ /^(\d+):(.*)\((-?\d+)\)\s*$/) {
        return { kind => 'node', node => 0 + $1, description => $2, next => 0 + $3 };
    }
    if ($body =~ /^(push|pop) #(\d+)\s+(?:(\(yes\)|\(no final\))\s+)?(\w+(?:\s*\[[YM]+\])?)/) {
        return { kind => $1, slot => 0 + $2, reason => $3, state => $4 };
    }
    if ($body =~ /^OPEN: .*?\\(\d+): set (-?\d+) tmp\b/) {
        return { kind => 'open', capture => 0 + $1, start => 0 + $2 };
    }
    if ($body =~ /^CLOSE: .*?\\(\d+): set (-?\d+) \.\. (-?\d+)\b/) {
        return { kind => 'close', capture => 0 + $1, start => 0 + $2, end => 0 + $3 };
    }
    if ($body =~ /^TRIE: matched word #(\d+), continuing/) {
        return { kind => 'trie_word', word => 0 + $1 };
    }
    if ($body =~ /^(?:failed\.\.\.|TRIE failed\.\.\.)/) {
        return { kind => 'fail', text => $body };
    }
    return;
}

package re::Debugger::Replay;

sub new {
    my ($class, $recording) = @_;
    add_group_calls($recording->{events});
    my $group_calls = grep { $_->{calls} } @{$recording->{events}};
    return bless { %$recording, index => 0, group_calls => $group_calls }, $class;
}

# Work out which group calls, such as (?&name) or (?1), are open at
# each step. The matcher pushes an EVAL_postponed_A state when it
# enters a called group and an EVAL_postponed_B state when the group
# has matched and the caller carries on, so the calls still open are
# the A states on the backtracking stack with no B state after them.
# Backtracking pops those states, which reopens or abandons the call.
sub add_group_calls {
    my ($events) = @_;
    my (@frames, $entered);
    my $calls = [];
    for my $event (@$events) {
        my $kind = $event->{kind} // '';
        if ($kind eq 'attempt') {
            @frames = ();
            $calls = [];
        } elsif ($kind eq 'node') {
            $entered = !$event->{program_id}
                && ($event->{description} // '') =~ /^GOSUB(\d*)\[[^\]]*\](?: '([^']*)')?/
                ? { name => $2 // "group $1", node => $event->{node} } : undef;
        } elsif ($kind eq 'push' || $kind eq 'pop') {
            next unless defined $event->{slot};
            $#frames = $event->{slot} - 1 if @frames > $event->{slot};
            if ($kind eq 'push') {
                my $state = $event->{state} // '';
                $frames[$event->{slot}] = $state eq 'EVAL_postponed_A' ? { enter => $entered }
                                        : $state eq 'EVAL_postponed_B' ? { leave => 1 } : {};
                $entered = undef;
            }

            my @open;
            for my $frame (grep { defined } @frames) {
                push @open, $frame->{enter} if exists $frame->{enter};
                pop @open if $frame->{leave};
            }
            @open = grep { defined } @open;

            # States popped on success were finished, not backed into,
            # so the calls they closed stay closed.
            my $unwinding = $kind eq 'pop' && ($event->{reason} // '') eq '(yes)';
            $calls = \@open if !$unwinding && "@open" ne "@$calls";
        }
        $event->{calls} = $calls if @$calls;
    }
}

sub event { return $_[0]{events}[$_[0]{index}] }
sub last_index { return $#{$_[0]{events}} }

sub program_for {
    my ($self, $event) = @_;
    my $id = $event->{program_id} // 0;
    return $self->{program} if $id == 0;
    return $self->{programs}{$id};
}

sub source_ranges {
    my ($self, $event) = @_;
    if ($event->{kind} && $event->{kind} eq 'ast' && $self->{source}) {
        my $row = $self->ast_row($event);
        my $columns = $self->{source}{columns};
        my $spans = $row->{ranges} // [ [@$row{qw(first last)}] ];
        my @ranges = grep { $_->[0] <= $_->[1]
            && exists $columns->{$_->[0]} && exists $columns->{$_->[1]} } @$spans;
        return @ranges ? \@ranges : undef;
    }
    if ($event->{kind} && $event->{kind} eq 'emit') {
        return unless $self->{source};
        my $row = $event->{row};
        my $columns = $self->{source}{columns};
        my @ranges = grep { $_->[0] <= $_->[1]
            && exists $columns->{$_->[0]} && exists $columns->{$_->[1]} }
            @{ $row->{ranges} // [ [@$row{qw(first last)}] ] };
        return @ranges ? \@ranges : undef;
    }
    return if !$self->{source} || $self->{program}{multiple_programs};
    $event = $event->{failed_dispatch} // $event;
    return if $event->{program_id};
    return $self->{source}{search}{$event->{search_fact}} if defined $event->{search_fact};
    return unless defined $event->{node};
    my $node = $self->{source}{ranges}{$event->{node}};
    return $node && $node->{$event->{word} // 0};
}

sub ast_row {
    my ($self, $event) = @_;
    my $cursor = $event == $self->event ? $self->{ast_cursor} : undef;
    return $event->{rows}[$cursor // $event->{focus} // 0];
}

sub rewrite_for {
    my ($self, $event, $format) = @_;
    my $rewrite = $self->{$format // 'rewrite'};
    return if !$rewrite || $self->{program}{multiple_programs};
    $event = $event->{failed_dispatch} // $event;
    return if $event->{program_id};
    if (defined $event->{search_fact}) {
        my $ranges = $rewrite->{search}{$event->{search_fact}};
        return $ranges && { ranges => $ranges };
    }
    return unless defined $event->{node};
    return $rewrite->{nodes}{$event->{node}};
}

sub trace_span {
    my ($self, $index) = @_;
    my $start = $self->{events}[$index]{trace_line};
    return unless defined $start;
    my $after = $self->{events}[$index + 1]{trace_line} // ($start + 1)
        if $index < $self->last_index;
    $after //= $start + 1;
    return ($start, $after - 1);
}

sub step_details {
    my ($self, $index) = @_;
    my ($start, $end) = $self->trace_span($index);
    return unless defined $start && defined $end;
    my $kind = $self->{events}[$index]{kind};
    my @details;
    for my $line (@{$self->{trace_lines}}[$start + 1 .. $end]) {
        if ($line =~ /^\s*\|\s*\d+\|\s+(.*(?: can match .* times out of |TRIE: (?:got |only one match left)).*)$/) {
            push @details, $1;
        } elsif ($kind eq 'engine' && $line =~ /^ {2}(\S.*)$/) {
            push @details, $1;
        }
        last if @details == 4;
    }
    return @details;
}

sub trie_word {
    my ($self, $event) = @_;
    return if $self->{program}{multiple_programs};
    return unless defined $event->{node} && defined $event->{word};
    my $program = $self->program_for($event);
    my $node = $program && $program->{nodes}{$event->{node}};
    my $words = $node && !$node->{ambiguous_words} && $node->{words};
    return $words && $words->[$event->{word} - 1];
}

sub subject_position {
    my ($self, $index) = @_;
    return if $self->{program}{nested_subject};
    my $current = $index;
    while ($index >= 0) {
        my $event = $self->{events}[$index];
        # A search or result event can separate attempts.
        return ($event, $index == $current) if defined $event->{subject_window};
        return unless defined $event->{depth};
        --$index;
    }
    return;
}

sub seek {
    my ($self, $index) = @_;
    return if $index < 0 || $index > $self->last_index;
    $self->{index} = $index;
    delete $self->{ast_cursor};
    return 1;
}

sub find_step {
    my ($self, $direction, $matches) = @_;
    my $index = $self->{index} + $direction;
    while ($index >= 0 && $index <= $self->last_index) {
        my $event = $self->{events}[$index];
        return $self->seek($index) if $matches->($event);
        $index += $direction;
    }
    return;
}

sub stack {
    my ($self) = @_;
    return if $self->event->{kind} eq 'result' || $self->event->{kind} eq 'attempt_end'
        || $self->event->{kind} eq 'search' || $self->event->{finished};
    my $node;
    my @stack;
    for my $i (0 .. $self->{index}) {
        my $event = $self->{events}[$i];
        # A state belongs to the regnode dispatched just before it.
        $node = $event->{node} if $event->{kind} eq 'node';
        next unless defined $event->{depth};
        my $depth = $event->{depth};
        $#stack = $depth - 1 if @stack > $depth;
        if ($event->{kind} eq 'push') {
            $event->{pushed_by} //= $node;
            $stack[$event->{slot}] = $event;
        } elsif ($event->{kind} eq 'pop') {
            $#stack = $event->{slot} - 1;
        }
    }
    return @stack;
}

sub captures {
    my ($self) = @_;
    return if $self->{program}{multiple_programs};
    return if $self->event->{program_id} || $self->event->{kind} eq 'search';
    my $first = $self->{index};
    --$first while $first >= 0 && $self->{events}[$first]{kind} ne 'attempt';
    return if $first < 0 || !defined $self->{events}[$first]{capture_count};

    my %spans;
    for my $i ($first .. $self->{index}) {
        my $event = $self->{events}[$i];
        return if $event->{capture_history_ended} || $event->{kind} eq 'truncated';
        for my $change (@{$event->{capture_changes} // []}) {
            my ($capture, $span) = @$change;
            if ($span) {
                $spans{$capture} = $span;
            } else {
                delete $spans{$capture};
            }
        }
    }
    return \%spans;
}

package re::Debugger;

our $VERSION = '0.01';

use Encode qw(decode encode FB_CROAK);
use Getopt::Long qw(GetOptions);

sub display {
    my ($text) = @_;
    $text =~ s/([^ -~])/sprintf '\\x{%X}', ord $1/ge;
    return $text;
}

sub capture_text {
    my ($subject, $start, $end) = @_;
    return '' if $start > $end;
    my $length = $end - $start;
    my $text = substr($subject, $start, $length > 48 ? 48 : $length);
    $text =~ s/([^ -~]|[\\"])/sprintf '\\x{%X}', ord $1/ge;
    return " \"$text\"" . ($length > 48 ? '...' : '');
}

sub show_rewrite_reason {
    my ($entry) = @_;
    # These bits follow the NU_REWRITE_* values in regcomp_nurex.h.
    my @reason = (
        [1, 'Joined neighbouring literals into one instruction'],
        [2, 'Merged single-character alternatives into a class'],
        [4, 'Combined the bounds of nested repeats'],
        [8, 'Made the repeat possessive'],
        [16, 'Extracted a shared trie prefix during regnode emission'],
        [32, 'Compiled the alternatives as a trie during regnode emission'],
    );
    print "  rewrite  $_->[1]\n" for grep { $entry->{flags} & $_->[0] } @reason;
}

sub show_final_captures {
    my ($subject, $captures) = @_;
    # Three or more unset captures in a row share a line, so a pattern
    # with many groups does not bury the ones that were set.
    for (my $i = 0; $i <= $#$captures; $i++) {
        my $span = $captures->[$i];
        my $label = $i ? "\$$i" : 'whole match';
        if ($span) {
            my ($start, $end) = @$span;
            my $text = capture_text($subject, $start, $end);
            print "  $label chars [$start,$end)$text\n";
            next;
        }
        my $last = $i;
        $last++ while $i && $last < $#$captures && !$captures->[$last + 1];
        if ($last - $i >= 2) {
            print "  \$$i .. \$$last unset\n";
            $i = $last;
        } else {
            print "  $label unset\n";
        }
    }
}

sub show_captures {
    my ($replay) = @_;
    my $event = $replay->event;
    if ($event->{kind} eq 'result') {
        if ($event->{outcome} eq 'exception') {
            print "The match threw before it produced final captures\n";
            return;
        }
        print "Final captures\n";
        show_final_captures($replay->{subject}, $event->{captures});
        print "  No match\n" if $event->{outcome} eq 'no-match';
        return;
    }

    my $spans = $replay->captures;
    unless ($spans) {
        print "Historical captures are unavailable at this step\n";
        return;
    }
    print "Closed captures at step $replay->{index}\n";
    print "  No closed captures\n" unless %$spans;
    for my $group (sort { $a <=> $b } keys %$spans) {
        my $span = $spans->{$group};
        my $text = defined $span->{char_start} && defined $span->{char_end}
            ? capture_text($replay->{subject}, $span->{char_start}, $span->{char_end}) : '';
        print "  \$$group bytes [$span->{start},$span->{end})$text\n";
    }
}

# The full case fold of one subject character.  A character above 0x7F
# folds by Unicode rules only once the string is upgraded.
sub full_fold {
    my ($char) = @_;
    utf8::upgrade($char);
    return CORE::fc($char);
}

# Under /ii a match can stop partway through the fold of one subject
# character, as when "s" has matched the first half of a sharp s.
sub fold_progress {
    my ($replay, $position) = @_;
    my $char = $position->{subject_char};
    my $subject = $replay->{subject};
    return "mid-fold  $position->{fold} matched" unless defined $char && $char < length $subject;
    my $original = substr $subject, $char, 1;
    my $folded = full_fold($original);
    return 'mid-fold  "' . display($original) . '" folds to "' . display($folded)
         . "\", $position->{fold} of " . length($folded) . ' matched';
}

sub show_step {
    my ($replay, $index) = @_;
    $index //= $replay->{index};
    my $event = $replay->{events}[$index];
    my $kind = $event->{kind};
    my $location = defined $event->{byte} ? "  subject byte $event->{byte}" : '';
    $location .= " + $event->{fold} in fold" if $event->{fold};
    $location .= "  trace depth $event->{depth}" if defined $event->{depth};
    print "step $index/", $replay->last_index, "  $kind$location\n";

    my ($position, $is_current) = $replay->subject_position($index);
    if ($position) {
        print '  subject ', display($position->{subject_window});
        print "  (last reported byte $position->{byte})" unless $is_current;
        print "\n";
        print '  ', fold_progress($replay, $position), "\n" if $position->{fold};
    }
    if (my $calls = $event->{calls}) {
        my @names = map { $_->{name} } @$calls;
        splice @names, 0, @names - 6, '...' if @names > 7;
        print '  in ', join(' > ', @names), "\n";
    }

    if ($kind eq 'ast') {
        my $row = $replay->ast_row($event);
        print "  $event->{text}\n";
        print "  parser at pattern byte $event->{cursor}\n" if $event->{parser};
        print "  Compile failed: $event->{error}\n" if defined $event->{error};
        print "  #$row->{id} ", display($row->{description}),
              ($row->{open} ? '  (open)' : ''), "\n" if $row;
        print "  $event->{removed} original ", ($event->{removed} == 1 ? 'node' : 'nodes'),
              " removed since the preceding ", ($event->{edit} ? 'step' : 'checkpoint'), "\n"
            if $event->{removed} && !$event->{parser};
        print "  removed $event->{removed} ", ($event->{removed} == 1 ? 'node' : 'nodes'), "\n"
            if $event->{removed} && $event->{parser};
        print "  Snapshot limited to the first 256 nodes",
              ($event->{total} ? " of $event->{total}" : ''), "\n" if $event->{truncated};
    } elsif ($kind eq 'emit') {
        my ($first, $end) = @{$event->{emit_range}};
        print "  $event->{text}\n";
        print "  regnodes [$first,$end)\n";
        my ($nodes, $folded) = re::Debugger::Trace::emitted_nodes($replay, $event);
        print "  later folded into regnode $nodes->[0]\n" if $folded && @$nodes;
    } elsif ($kind eq 'emission') {
        print "  $event->{text}\n";
        print "  search plan  ", display($_), "\n" for @{$replay->{program}{search}};
    } elsif ($kind eq 'node') {
        print "  regnode $event->{node} ", display($event->{description}),
              " -> $event->{next}\n";
    } elsif ($kind eq 'trie_word') {
        my $owner = defined $event->{node} ? "regnode $event->{node} " : '';
        print "  ${owner}TRIE candidate word #$event->{word}";
        my $word = $replay->trie_word($event);
        my $target = $event->{continuation} // ($word && $word->{continuation});
        print ' ', display($word->{text}) if $word;
        print " -> regnode $target" if defined $target;
        print "\n";
    } elsif ($kind eq 'push' || $kind eq 'pop') {
        print "  #$event->{slot} ", display($event->{state}),
              ($event->{reason} ? " $event->{reason}" : ''), "\n";
    } elsif ($kind eq 'open' || $kind eq 'close') {
        print "  capture \$$event->{capture} wrote byte $event->{start}";
        print " .. $event->{end}" if $kind eq 'close';
        print "\n";
    } elsif ($kind eq 'result') {
        if ($event->{outcome} eq 'exception') {
            print "  Match threw ", $event->{text}, "\n";
        } else {
            print $event->{outcome} eq 'match' ? "  Matched\n" : "  No match\n";
            show_final_captures($replay->{subject}, $event->{captures});
        }
    } elsif ($kind =~ /^block_/) {
        print "  $event->{text} at regnode $event->{node}\n";
        print "  returned $event->{return_value}\n" if defined $event->{return_value};
        if (my $location = $event->{block_location}) {
            print '  Perl block  ', display($location->{file}), ":$location->{line}\n";
        }
    } elsif ($kind eq 'fail' && $event->{failed_dispatch}) {
        my $dispatch = $event->{failed_dispatch};
        print "  failure after regnode $dispatch->{node} ", display($dispatch->{description}), "\n";
    } else {
        print '  ', display($event->{text}), "\n";
    }
    print '  ', display($_), "\n" for $replay->step_details($index);
    if (my $changes = $event->{capture_changes}) {
        my @summary;
        my $last = $#$changes < 2 ? $#$changes : 2;
        for my $i (0 .. $last) {
            my ($group, $span) = @{$changes->[$i]};
            push @summary, $span ? "\$$group bytes [$span->{start},$span->{end})" : "\$$group unset";
        }
        push @summary, '...' if @$changes > 3;
        print "  captures changed  ", join(', ', @summary), "\n";
    }
    print "  Capture history limit reached for this attempt\n" if $event->{capture_history_ended};
    if (my $ranges = $replay->source_ranges($event)) {
        print '  pattern bytes ', join(', ', map { "[$_->[0],$_->[1])" } @$ranges), "\n";
    }
    my $rewrite = $replay->rewrite_for($event);
    show_rewrite_reason($rewrite) if $rewrite && $rewrite->{flags};
}

sub program_path {
    my ($replay, $root) = @_;
    my %expanded;
    while (my $program = $replay->{programs}{$root}) {
        my $caller = $program->{caller} or last;
        my ($parent, $node) = @$caller;
        last if exists $expanded{$parent};
        $expanded{$parent} = [$node, $root];
        $root = $parent;
    }

    return ($root, \%expanded);
}

sub program_rows {
    my ($replay, $event, $marker) = @_;
    $event = {} if $replay->{program}{multiple_programs};
    my ($root, $expanded) = program_path($replay, $event->{returned_program_id} // $event->{program_id} // 0);
    return program_listing_rows($replay, $event, $marker, $expanded, $root, 0);
}

sub program_listing_rows {
    my ($replay, $event, $marker, $expanded, $id, $depth) = @_;
    my $program = $replay->{programs}{$id};
    return unless $program;

    my $active = $id == ($event->{program_id} // 0);
    my $word = $active && $replay->trie_word($event);
    my $target = $active ? $event->{continuation} // ($word ? $word->{continuation} : undef) : undef;
    my @rows;
    my $indent = '    ' x $depth;
    if ($depth || $id) {
        my $heading = "Returned program #$id $program->{pattern}";
        push @rows, [' ', $indent . $heading, $depth, $active && !defined $event->{node}];
    }
    my ($call_node, $child) = @{$expanded->{$id} // []};
    my ($emit, $emitting) = ($active && !$id && $event->{emit_range}
                             ? { map { $_ => 1 } @{ (re::Debugger::Trace::emitted_nodes($replay, $event))[0] } } : undef);
    for my $row (@{$program->{listing}}) {
        my ($node, $line, $number) = @$row;
        my $instruction = defined $node && !defined $number;

        # An emission step marks every row of the regnodes it wrote,
        # including the rows that belong to them, such as trie words.
        if ($emit) {
            $emitting = $emit->{$node} if $instruction;
            push @rows, [$emitting ? '>' : ' ', $indent . $line, $depth, $emitting];
            next;
        }
        my $highlight = $active && defined $event->{node} && defined $node
            && $node == $event->{node} && ($instruction || ($word && $event->{word} == $number));
        my $continuation = defined $target && $instruction && $target eq $node;
        push @rows, [$highlight ? $marker : $continuation ? '*' : ' ',
                     $indent . $line, $depth, $highlight];
        if (defined $call_node && $instruction && $node == $call_node) {
            push @rows, program_listing_rows($replay, $event, $marker, $expanded, $child, $depth + 1);
        }
    }
    return @rows;
}

sub show_program {
    my ($replay) = @_;
    my $event = $replay->event;
    my @rows = program_rows($replay, $event, '>');
    print "Returned program listing is unavailable\n" unless @rows;
    print $_->[0], ' ', display($_->[1]), "\n" for @rows;
}

# One tree row as text, with the node number in a column at the left.
sub ast_row_text {
    my ($row, $number_width) = @_;
    my $indent = $row->{depth} <= 10 ? '  ' x $row->{depth} : ('  ' x 9) . '> ';
    return sprintf('%-*s %s%s  [%d,%d)%s', $number_width, "#$row->{id}", $indent,
                   $row->{description}, $row->{first}, $row->{last}, $row->{open} ? ' open' : '');
}

sub ast_number_width {
    my ($widest) = sort { $b <=> $a } map { length $_->{id} } map { @$_ } @_;
    return 1 + ($widest // 1);
}

# The rows of a step's tree. Rows the step removed stay in place, unless
# 'plain' asks for the tree alone, as the side-by-side view does.
sub ast_rows {
    my ($replay, $event, $plain) = @_;
    my $focus = $replay->ast_row($event);
    my $rows = $plain ? $event->{rows} : $event->{display} // $event->{rows};
    my $width = ast_number_width($rows, $plain && $event->{before} ? $event->{before}{rows} : ());
    return map {
        my $text = ast_row_text($_, $width);
        $_->{ghost} ? ['-', "$text  removed", 0, 0]
                    : [$_ == $focus ? '>' : $_->{changed} ? '*' : ' ', $text, 0, $_ == $focus];
    } @$rows;
}

# The tree a step started from. '-' marks a row the step removed and
# '*' one it changed.
sub ast_before_rows {
    my ($event) = @_;
    my $before = $event->{before}{rows};
    my %kept = map { $_->{id} => 1 } @{$event->{rows}};
    my %same = map { re::Debugger::Trace::ast_row_key($_) => 1 } @{$event->{rows}};
    my $width = ast_number_width($before, $event->{rows});
    my $marked;
    return map {
        my $mark = !$kept{$_->{id}} ? '-' : $same{re::Debugger::Trace::ast_row_key($_)} ? ' ' : '*';
        my $first = $mark ne ' ' && !$marked++;
        [$mark, ast_row_text($_, $width), 0, $first];
    } @$before;
}

# Style the rows of a pane that fit its height, scrolled to keep the
# last highlighted row near the middle.
sub pane_rows {
    my ($rows, $height, $width, $color, $dim) = @_;
    my ($center) = reverse grep { $rows->[$_][3] } 0 .. $#$rows;
    my $start = ($center // 0) - int($height / 2);
    my $max_start = @$rows > $height ? @$rows - $height : 0;
    $start = 0 if $start < 0;
    $start = $max_start if $start > $max_start;
    my $end = $start + $height - 1;
    $end = $#$rows if $end > $#$rows;
    my %style = ('>' => '1;7;36', '*' => '1;35', ':' => '2;36', '-' => '2;31');
    $style{' '} = '2' if $dim;
    my @lines = map {
        my ($mark, $line, $depth) = @{$rows->[$_]};
        screen_style($color, $style{$mark} // ($depth ? '35' : undef),
                     substr("$mark " . display($line), 0, $width));
    } $start .. $end;
    return (\@lines, $start, $end);
}

sub show_nearby_steps {
    my ($replay) = @_;
    my $current = $replay->{index};
    for my $index ($current - 2 .. $current + 2) {
        next if $index < 0 || $index > $replay->last_index;
        my $event = $replay->{events}[$index];
        my $marker = $index == $current ? '>' : ' ';
        my $detail = $event->{description} // $event->{text} // $event->{state}
                  // $event->{outcome} // '';
        $detail = "regnode $event->{node} $detail" if defined $event->{node};
        $detail .= " word #$event->{word}" if defined $event->{word};
        $detail .= " \$$event->{capture}" if defined $event->{capture};
        my $position = defined $event->{byte} ? " byte $event->{byte}" : '';
        printf "%s step %d/%d  %-9s%s %s\n", $marker, $index, $replay->last_index,
            $event->{kind}, $position, substr(display($detail), 0, 72);
    }
}

sub show_trace {
    my ($replay, $all) = @_;
    my $index = $replay->{index};
    my ($first, $last) = $replay->trace_span($index);
    if (!$all && !defined $first) {
        print $replay->event->{inferred}
            ? "Inferred from the subject length and the compiled search plan.\n"
            : "This step comes from the structured recorder.\n";
        return;
    }
    my ($from, $to) = $all
        ? ($replay->{compile_line} + 1, $replay->{events}[-1]{trace_line} - 1)
        : ($first, $last);
    print $all ? "Engine trace\n" : "Engine trace for step $index\n";
    for my $line_number ($from .. $to) {
        my $line = $replay->{trace_lines}[$line_number];
        next if $line =~ /^REDEBUG /;
        print defined $first && $line_number == $first ? '> ' : '  ', display($line), "\n";
    }
    print "  Result is reported by the match child.\n" if !$all && $index == $replay->last_index;
}

sub usage {
    return <<'USAGE';
Usage: redebugger [--nurex] [--utf8] [--structured] [--ast] [--eval] [--line]
                  [--color|--no-color] [--] PATTERN SUBJECT
Reads one replay command per line from a terminal or a pipe.
Press Enter on an empty line to repeat the previous command.
Use inline modifiers such as (?i) in PATTERN.
Use --eval to run trusted regex code blocks in the match child.
Use --ast to begin as the Nu-regex parser starts and step through compilation.

  s, b       step forward or backward
  si, bi     next or previous regnode dispatch
  nb, pb     next or previous failure pop
  nw, pw     next or previous TRIE candidate
  na, pa     next or previous attempt (--structured)
  ns, ps     next or previous search decision (--structured)
  nr, pr     next or previous resume (--structured)
  nc, pc     next or previous capture change (--structured)
  ne, pe     next or previous Perl block boundary (--structured)
  ng, pg     next or previous program switch (--structured)
  nk, pk     next or previous compiler checkpoint, skipping parser and rewrite steps (--ast)
  nph, pph   next or previous phase: parse, optimize, emit, match (--ast)
  nd, pd     next or previous group call or return (--structured)
  /TEXT      next step whose details match TEXT, a regex without regard to case
  ?TEXT      the same, searching backward
  tn N       next dispatch of regnode N
  ts N       next dispatch at subject byte N
  g N, g $   go to step N or the result
  l          list nearby steps
  prog       show the compiled program and active regnode
  ast        list the current compiler snapshot
  an, ap     focus the next or previous AST row
  src        show the pattern and the active source ranges
  opt        show the rewritten pattern and the rewrite at this step
  trace      show the engine's original lines for this step
  trace all  show the recorded compiler and execution trace
  st         show observed pending states
  cap        show closed captures at the cursor (--structured)
  p          show the current step
  h          show help
  [, ]       page the detail pane (terminal view)
  keys       in the terminal view, on an empty prompt: Left and Right step,
             Up and Down move the AST row or the regnode dispatch, Tab and
             Shift-Tab move between compiler checkpoints and then, in the
             match, between group calls or match attempts, Home and End go
             to the first step and the result, PageUp and PageDown page the
             detail pane
  v          switch between optimized and original pattern (terminal view)
  z          give the pattern the upper panes, or give them back (terminal view)
  q          quit
USAGE
}

sub replay_command {
    my ($replay, $command) = @_;
    if ($command eq 'prog') {
        show_program($replay);
    } elsif ($command eq 'ast' || $command eq 'an' || $command eq 'ap') {
        my $event = $replay->event;
        if ($event->{kind} ne 'ast') {
            print "Go to a compiler snapshot to browse the AST\n";
        } elsif ($command eq 'ast') {
            print "AST  $event->{text}\n";
            print $_->[0], ' ', display($_->[1]), "\n" for ast_rows($replay, $event);
            print "  Snapshot limited to the first 256 nodes\n" if $event->{truncated};
        } else {
            my $cursor = ($replay->{ast_cursor} // $event->{focus} // 0)
                + ($command eq 'an' ? 1 : -1);
            if ($cursor >= 0 && $cursor < @{$event->{rows}}) {
                $replay->{ast_cursor} = $cursor;
                show_step($replay);
            } else {
                print "No further AST row\n";
            }
        }
    } elsif ($command eq 'src') {
        my $ranges = $replay->source_ranges($replay->event);
        if ($ranges) {
            my $event = $replay->event;
            my ($text, $marks) = pattern_window($replay->{source}, $ranges, 72,
                                                $event->{parser} ? $event->{cursor} : undef);
            $marks =~ tr/./ /;
            print "Pattern\n  $text\n  $marks\n";
            print "  bytes ", join(', ', map { "[$_->[0],$_->[1])" } @$ranges), "\n";
        } elsif ($replay->event->{program_id} && $replay->program_for($replay->event)) {
            my $program = $replay->program_for($replay->event);
            print "Returned pattern\n  $program->{pattern}\n";
        } else {
            print "No pattern source range for this step\n";
        }
    } elsif ($command eq 'opt') {
        my $rewrite = $replay->event->{program_id} ? undef : $replay->{rewrite};
        my $entry = $replay->rewrite_for($replay->event) // {};
        if ($rewrite && $rewrite->{view}) {
            my ($text, $marks) = pattern_window($rewrite->{view}, $entry->{ranges}, 72);
            print "Rewritten pattern (before regnode emission)\n  $text\n";
            print "  $marks\n" if $entry->{ranges};
        } else {
            print "Rewritten pattern is unavailable\n";
        }
        show_rewrite_reason($entry) if $entry->{flags};
    } elsif ($command eq 'trace' || $command eq 'trace all') {
        show_trace($replay, $command eq 'trace all');
    } elsif ($command eq 'st') {
        print "Pending states from trace\n";
        my @stack = $replay->stack;
        for my $i (0 .. $#stack) {
            my $state = $stack[$i];
            print "#$i ", $state ? display($state->{state}) : 'unknown', "\n";
        }
    } elsif ($command eq 'cap') {
        show_captures($replay);
    } elsif ($command eq 'h') {
        print usage();
    } elsif ($command eq 'p') {
        show_step($replay);
    } elsif ($command eq 'l') {
        show_nearby_steps($replay);
    } elsif ($command =~ /^(s|b|g\s+(\d+|\$))$/) {
        my $target = $command eq 's' ? $replay->{index} + 1
                   : $command eq 'b' ? $replay->{index} - 1
                   : $2 eq '$' ? $replay->last_index : $2;
        $replay->seek($target) ? show_step($replay) : print "No such step\n";
    } elsif ($command eq 'si' || $command eq 'bi') {
        my $direction = $command eq 'si' ? 1 : -1;
        $replay->find_step($direction, sub { $_[0]{kind} eq 'node' })
            ? show_step($replay) : print "No further regnode dispatch\n";
    } elsif ($command eq 'nb' || $command eq 'pb') {
        my $direction = $command eq 'nb' ? 1 : -1;
        $replay->find_step($direction, sub { $_[0]{kind} eq 'pop' && !$_[0]{reason} })
            ? show_step($replay) : print "No further failure pop\n";
    } elsif ($command eq 'nw' || $command eq 'pw') {
        my $direction = $command eq 'nw' ? 1 : -1;
        $replay->find_step($direction, sub { $_[0]{kind} eq 'trie_word' })
            ? show_step($replay) : print "No further TRIE candidate\n";
    } elsif ($command eq 'ne' || $command eq 'pe') {
        my $direction = $command eq 'ne' ? 1 : -1;
        $replay->find_step($direction, sub { $_[0]{kind} =~ /^block_/ })
            ? show_step($replay) : print "No further Perl block boundary\n";
    } elsif ($command eq 'ng' || $command eq 'pg') {
        my $direction = $command eq 'ng' ? 1 : -1;
        $replay->find_step($direction, sub { $_[0]{kind} eq 'program' })
            ? show_step($replay) : print "No further program switch\n";
    } elsif ($command eq 'nk' || $command eq 'pk') {
        my $direction = $command eq 'nk' ? 1 : -1;
        $replay->find_step($direction, sub {
            $_[0]{kind} eq 'emission'
                || ($_[0]{kind} eq 'ast' && !$_[0]{parser} && !$_[0]{edit})
        }) ? show_step($replay) : print "No further compiler checkpoint\n";
    } elsif ($command eq 'nph' || $command eq 'pph') {
        # Forward goes to the first step of the next phase. Backward
        # goes to the start of this phase, or from there to the start
        # of the one before.
        my $events = $replay->{events};
        my $index = $replay->{index};
        my $compiled = $events->[0]{kind} eq 'ast';
        my $phase = sub { event_phase($events->[ $_[0] ]) };
        my $target;
        if ($compiled && $command eq 'nph') {
            ($target) = grep { $phase->($_) ne $phase->($index) } $index + 1 .. $#$events;
        } elsif ($compiled && $index) {
            $target = $index - 1;
            --$target while $target && $phase->($target - 1) eq $phase->($target);
        }
        if (defined $target) {
            $replay->seek($target);
            show_step($replay);
        } else {
            print "No further phase\n";
        }
    } elsif ($command =~ m{^([/?])\s*(.+)$}) {
        # Search the text each step would show, forward or backward.
        my ($direction, $wanted) = ($1 eq '/' ? 1 : -1, $2);
        my $match = eval { qr/$wanted/i };
        if (!$match) {
            print "Cannot use that as a search pattern\n";
            return 0;
        }
        my $from = $replay->{index};
        my $found;
        for (my $index = $from + $direction; $index >= 0 && $index <= $replay->last_index;
             $index += $direction) {
            my $text = '';
            {
                open my $capture, '>', \$text or die "Cannot capture step text: $!\n";
                local *STDOUT = $capture;
                show_step($replay, $index);
            }
            # Leave out the heading line, whose step count matches digits.
            $text =~ s/\A[^\n]*\n//;
            next unless $text =~ $match;
            $found = $index;
            last;
        }
        if (defined $found) {
            $replay->seek($found);
            show_step($replay);
        } else {
            print "No ", ($direction > 0 ? 'later' : 'earlier'), " step shows ", display($wanted), "\n";
        }
    } elsif ($command eq 'nd' || $command eq 'pd') {
        my $direction = $command eq 'nd' ? 1 : -1;
        my $open = $replay->event->{calls} // 0;
        my $found = $replay->find_step($direction, sub { ($_[0]{calls} // 0) != $open });

        # Going back, stop where the earlier set of calls began.
        if ($found && $direction < 0) {
            my $events = $replay->{events};
            my $index = $replay->{index};
            my $earlier = $events->[$index]{calls} // 0;
            --$index while $index && ($events->[$index - 1]{calls} // 0) == $earlier;
            $replay->seek($index);
        }
        $found ? show_step($replay) : print "No further group call or return\n";
    } elsif ($command eq 'ns' || $command eq 'ps') {
        my $direction = $command eq 'ns' ? 1 : -1;
        $replay->find_step($direction, sub { $_[0]{kind} eq 'search' })
            ? show_step($replay) : print "No further search decision\n";
    } elsif ($command eq 'nc' || $command eq 'pc') {
        my $direction = $command eq 'nc' ? 1 : -1;
        $replay->find_step($direction, sub { $_[0]{capture_changes} })
            ? show_step($replay) : print "No further capture change\n";
    } elsif ($command =~ /^([np])([ar])$/) {
        my ($direction, $kind) = ($1 eq 'n' ? 1 : -1, $2 eq 'a' ? 'attempt' : 'resume');
        $replay->find_step($direction, sub { $_[0]{kind} eq $kind })
            ? show_step($replay) : print "No further $kind\n";
    } elsif ($command =~ /^t([ns])\s+(\d+)$/) {
        my ($field, $value) = ($1 eq 'n' ? 'node' : 'byte', $2);
        $replay->find_step(1, sub {
            $_[0]{kind} eq 'node' && defined $_[0]{$field} && $_[0]{$field} == $value
        }) ? show_step($replay) : print "No matching regnode dispatch\n";
    } else {
        print "Unknown command. Type h for help.\n";
        return 0;
    }
    return 1;
}

sub terminal_size {
    my ($rows, $cols) = @ENV{qw(LINES COLUMNS)};
    $rows = 0 unless ($rows // '') =~ /\A\d+\z/;
    $cols = 0 unless ($cols // '') =~ /\A\d+\z/;
    if ((!$rows || !$cols) && open(my $size, '-|', 'stty', 'size')) {
        my $line = <$size> // '';
        close $size;
        if ($line =~ /^(\d+) (\d+)/) {
            $rows ||= $1;
            $cols ||= $2;
        }
    }
    return ($rows || 24, $cols || 80);
}

# The marks under the visible text are '^' for a source range, '+' for
# a zero-width one, '|' for the parser position and '.' for text the
# parser has not read.
sub pattern_window {
    my ($source, $ranges, $width, $cursor) = @_;
    my $text = $source->{text};
    my $columns = $source->{columns};
    my $anchor = $ranges && @$ranges ? $columns->{$ranges->[0][0]} : 0;
    # Leave a column for a zero-width source range at the end.
    $text .= ' ' if $ranges && grep { $columns->{$_->[0]} == length($text) } @$ranges;
    my $room = length($text) > $width ? $width - 6 : $width;
    my $first = $anchor - int($room / 3);
    my $max_start = length($text) > $room ? length($text) - $room : 0;
    $first = 0 if $first < 0;
    $first = $max_start if $first > $max_start;
    my $visible = substr($text, $first, $room);
    my $length = length $visible;
    my $marks = ' ' x $length;
    for my $range (@{$ranges // []}) {
        my ($from, $to) = @{$columns}{@$range};
        if ($from == $to) {
            my $point = $from - $first;
            if ($point >= 0 && $point < $length && substr($marks, $point, 1) eq ' ') {
                substr($marks, $point, 1, '+');
            }
            next;
        }
        my $left = $from > $first ? $from - $first : 0;
        my $right = $to - $first < $length ? $to - $first : $length;
        substr($marks, $left, $right - $left, '^' x ($right - $left)) if $right > $left;
    }
    if (defined $cursor && defined $columns->{$cursor}) {
        my $point = $columns->{$cursor} - $first;
        $point = 0 if $point < 0;
        for my $i ($point .. $length - 1) {
            substr($marks, $i, 1, $i == $point ? '|' : '.') if substr($marks, $i, 1) eq ' ';
        }
    }
    if ($first) {
        $visible = '...' . $visible;
        $marks = '   ' . $marks;
    }
    if ($first + $length < length $text) {
        $visible .= '...';
        $marks .= '   ';
    }
    return ($visible, $marks);
}

sub program_position {
    my ($replay) = @_;
    return ({}, ' ') if $replay->{program}{multiple_programs};
    my $index = $replay->{index};
    my $event = $replay->event;
    return ($event, '>') if defined $event->{node};
    return ($event->{failed_dispatch}, ':') if $event->{failed_dispatch};
    return ($event, ' ') if $event->{kind} =~ /^(?:ast|emit|emission|attempt|program|engine|search)$/;
    for (my $i = $index - 1; $i >= 0; --$i) {
        my $prior = $replay->{events}[$i];
        last if $prior->{kind} =~ /^(?:attempt|program|engine|search)$/;
        return ($prior, ':') if defined $prior->{node};
    }
    return ($event, ' ');
}

sub subject_slice {
    my ($text, $limit, $from_right) = @_;
    my $length = length $text;
    return ('', !!$length) unless $limit > 0;
    my @pieces = split //, $from_right ? substr($text, -$limit) : substr($text, 0, $limit);
    @pieces = reverse @pieces if $from_right;
    my $output = '';
    for my $char (@pieces) {
        my $shown = display($char);
        last if length($output) + length($shown) > $limit;
        $output = $from_right ? $shown . $output : $output . $shown;
        --$length;
    }
    return ($output, $length > 0);
}

sub screen_subject {
    my ($replay, $width, $color) = @_;
    my $subject = $replay->{subject};
    my ($pos, $current) = $replay->subject_position($replay->{index});
    my $result = $replay->event->{captures};
    my ($char, $label);
    if ($pos) {
        $label = $current ? "byte $pos->{byte}" : "last reported byte $pos->{byte}";
        $label .= " + $pos->{fold} in fold" if $pos->{fold};
        $char = $pos->{subject_char};
        if (!defined $char && $replay->{screen_linear_offsets}) {
            $char = $pos->{byte};
        }
    } elsif ($result && $result->[0]) {
        $char = $result->[0][1];
        $label = "match end at character $char";
    }

    $label = defined $label ? "Subject  $label" : 'Subject';
    if (!defined $char || $char < 0 || $char > length $subject) {
        my ($text, $cut) = $pos ? (display($pos->{subject_window}), 0)
                               : subject_slice($subject, $width - 5, 0);
        my $split = $pos ? index($text, '> <') : -1;
        my $mark = $split >= 0 && $split == rindex($text, '> <') && $split + 5 < $width
            ? (' ' x ($split + 5)) . '^' : '';
        return ($label, substr('  ' . $text . ($cut ? '...' : ''), 0, $width), $mark);
    }

    my $budget = $width - 8;
    my $before_count = $char > $budget ? $budget : $char;
    my $before = substr($subject, $char - $before_count, $before_count);
    my $after = substr($subject, $char, $budget);
    my $ahead = length($after) ? substr($after, 1) : '';
    my $cursor = length $after ? display(substr($after, 0, 1)) : ' ';
    $budget -= length $cursor;
    my $left_budget = int($budget / 2);
    my $right_budget = $budget - $left_budget;
    # Give the other side the space available at the start or end.
    my $left_width = length display($before);
    my $right_width = length display($ahead);
    $left_budget = $budget - $right_width if $right_width < $right_budget;
    $right_budget = $budget - $left_width if $left_width < $left_budget;
    my ($left, $left_cut) = subject_slice($before, $left_budget, 1);
    my ($right, $right_cut) = subject_slice($ahead, $right_budget, 0);
    $left = '...' . $left if $left_cut || $char > $before_count;
    $right .= '...' if $right_cut || $char + length($after) < length $subject;
    my $caret = (' ' x (2 + length $left)) . screen_style($color, '1;33', '^');
    if ($pos && $pos->{fold} && length $after) {
        # Say how much of the character under the cursor is used up.
        my $folded = full_fold(substr $after, 0, 1);
        my $note = ' "' . display(substr $folded, 0, $pos->{fold}) . '" of "'
                 . display($folded) . '" matched';
        $caret .= screen_style($color, '2;33', $note)
            if 3 + length($left) + length($note) <= $width;
    }
    my $line = '  ' . screen_style($color, '2;36', $left)
                    . screen_style($color, '1;7;33', $cursor) . $right;
    return ($label, $line, $caret);
}

sub screen_style {
    my ($color, $style, $text) = @_;
    return $color && $style && length($text) ? "\e[${style}m$text\e[0m" : $text;
}

# The frame takes the color of the phase the current step belongs to.
our $frame_style = '36';
my @phases = qw(parse optimize emit match);
my %phase_style = (parse => '33', optimize => '35', emit => '36', match => '32');

# A compiler timeline moves through parsing, the rewrite passes and
# emission before the match. The Parsed checkpoint closes the parse.
sub event_phase {
    my ($event) = @_;
    my $kind = $event->{kind};
    return 'emit' if $kind eq 'emit' || $kind eq 'emission';
    return 'match' if $kind ne 'ast';
    return $event->{parser} || $event->{text} eq 'Parsed' ? 'parse' : 'optimize';
}

my %phase_task = (
    parse    => 'reading the pattern into a syntax tree',
    optimize => 'rewriting the tree',
    emit     => 'writing the regnode program',
    match    => 'running the program on the subject',
);

# The top row of the screen: which of the phases the step is in, in
# that phase's color, and what the phase does where there is room.
sub phase_banner {
    my ($phase, $width, $color, $rule, $vertical) = @_;
    my $frame = sub { screen_style($color, $frame_style, $_[0]) };
    my ($number) = grep { $phases[$_ - 1] eq $phase } 1 .. @phases;
    my $count = @phases;
    my $name = " Phase $number/$count: \U$phase\E ";
    my $line = $frame->($rule x 3 . $vertical)
             . screen_style($color, "1;7;$phase_style{$phase}", $name) . $frame->($vertical);

    my $task = " $phase_task{$phase} ";
    my $room = $width - 5 - length $name;
    return $line if $room <= 0;
    return $line . $frame->($rule x $room) if $room < 4 + length $task;
    return $line . $frame->($rule x 2) . screen_style($color, "1;$frame_style", $task)
         . $frame->($rule x ($room - 2 - length $task));
}

# A heading can end with a piece that is already styled, given with
# the number of columns it takes. It is left out when it does not fit.
sub pane_heading {
    my ($text, $width, $color, $rule, $left, $right, $tail, $tail_width) = @_;
    return screen_style($color, $frame_style, $left)
         . heading_segment($text, $width, $color, $rule, $tail, $tail_width)
         . screen_style($color, $frame_style, $right);
}

sub heading_segment {
    my ($text, $width, $color, $rule, $tail, $tail_width) = @_;
    $text = substr($text, 0, $width - 1);
    my $room = $width - 1 - length $text;
    undef $tail if defined $tail && $tail_width + 4 > $room;
    my $fill = $rule x ($room - (defined $tail ? $tail_width + 2 : 0));
    return screen_style($color, $frame_style, $rule) . ' '
         . screen_style($color, "1;$frame_style", $text) . ' '
         . screen_style($color, $frame_style, $fill)
         . (defined $tail ? " $tail " : '');
}

# Where the current step lies in the whole timeline, as a bar with a
# stretch for each phase in that phase's color. The stretches are in
# proportion to the steps of each phase, and none is narrower than one
# cell. Returns the styled bar and its width.
sub timeline_bar {
    my ($replay, $cells, $color, $box) = @_;
    my $events = $replay->{events};
    my $spans = $replay->{phase_spans} //= do {
        my @spans;
        for my $index (0 .. $#$events) {
            my $phase = event_phase($events->[$index]);
            if (@spans && $spans[-1][0] eq $phase) { $spans[-1][2] = $index }
            else                                    { push @spans, [$phase, $index, $index] }
        }
        \@spans;
    };
    return if $cells < 2 * @$spans;

    my @share = map { $_->[2] - $_->[1] + 1 } @$spans;
    my @size = map { my $part = int($cells * $_ / @$events); $part || 1 } @share;
    my ($largest) = sort { $size[$b] <=> $size[$a] } 0 .. $#size;
    my $used = 0;
    $used += $_ for @size;
    $size[$largest] += $cells - $used;

    my ($done, $here, $ahead) = $box ? ("\x{2501}", "\x{25CF}", "\x{2500}") : ('=', 'o', '-');
    my $bar = '';
    for my $i (0 .. $#$spans) {
        my ($phase, $first, $last) = @{$spans->[$i]};
        my $index = $replay->{index};
        my $at = $index < $first ? -1 : $index > $last ? $size[$i]
               : int(($index - $first) * $size[$i] / ($last - $first + 1));
        my $style = $phase_style{$phase};
        $bar .= screen_style($color, "1;$style", $done x ($at > 0 ? $at : 0));
        $bar .= screen_style($color, '1', $here) if $at >= 0 && $at < $size[$i];
        my $rest = $size[$i] - ($at < 0 ? 0 : $at + 1);
        $bar .= screen_style($color, "2;$style", $ahead x $rest) if $rest > 0;
    }
    return ($bar, $cells);
}

sub pad_pane_text {
    my ($text, $width) = @_;
    my $visible = length($text =~ s/\e\[[0-9;]*m//gr);
    return $text . (' ' x ($width - $visible));
}

sub pane_body {
    my ($text, $width, $rail) = @_;
    return "$rail " . pad_pane_text($text, $width) . " $rail";
}

sub detail_style {
    my ($line) = @_;
    return '1;31' if $line =~ /^\s*(?:No match\b|Match threw\b|Compile failed\b|Failed\b|failure after\b|Cached failure\b)/
        || $line =~ /^step \d+\/\d+  (?:fail|cache|block_unwind)\b/;
    return '1;32' if $line =~ /^\s*(?:Matched|Match attempt succeeded)\b/;
    return '1;33' if $line =~ /^\s*Resume\b/ || $line =~ /^step \d+\/\d+  (?:pop|resume|search)\b/;
    return '35' if $line =~ /^\s*(?:captures changed\b|capture \$|\$\d+\b|rewrite\b)/;
    return undef;
}

sub screen_pattern {
    my ($label, $view, $ranges, $width, $last, $color, $cursor) = @_;
    my $prefix = sprintf '%-11s', $label;
    my ($text, $marks) = pattern_window($view, $ranges, $width - length $prefix, $cursor);
    my $paint = paint_pattern($text, $marks, $color);
    $marks =~ tr/^/~/ if $last;
    $marks =~ tr/./ /;
    return ($prefix . $paint, (' ' x length($prefix)) . screen_style($color, '36', $marks));
}

sub paint_pattern {
    my ($text, $marks, $color) = @_;
    my $paint = '';
    while ($marks =~ /(\^+|\++|\|| +|\.+)/g) {
        my $mark = substr($1, 0, 1);
        my $style = $mark eq '^' ? '1;7;36' : $mark eq '|' ? '1;4;33' : $mark eq '.' ? '2' : undef;
        $paint .= screen_style($color, $style, substr($text, $-[0], length($1)));
    }
    return $paint;
}

# Lay the pattern out in a pane. A pattern with line breaks keeps its
# own lines; one that is too long for the pane is scrolled to the
# marked text. Without color the marks go on a row beneath.
sub wrapped_pattern {
    my ($view, $ranges, $width, $height, $color, $cursor) = @_;
    my $underline = !$color && $view->{columns} && $height >= 2;
    my $multiline = index($view->{text}, "\n") >= 0;
    my $budget = $multiline ? length($view->{text}) + 1
                            : $width * ($underline ? int($height / 2) : $height);
    my ($text, $marks) = pattern_window($view, $ranges, $budget, $cursor);
    my @source = split /\n/, $text, -1;

    # Drop the indentation the lines share. It only uses up the pane.
    # The first line often starts straight after the delimiter.
    my ($margin) = sort { $a <=> $b }
                   map { $source[$_] =~ /^( *)\S/ ? length $1 : () } 1 .. $#source;
    $margin = 0 unless $multiline && defined $margin;

    my (@chunks, $offset);
    $offset = 0;
    for my $line (@source) {
        my $length = length $line;
        my $line_marks = substr($marks, $offset, $length);
        $offset += $length + 1;
        my ($indent) = $line =~ /^( *)/;
        my $skip = length($indent) < $margin ? length $indent : $margin;
        if ($skip) {
            $_ = substr($_, $skip) for $line, $line_marks;
            $length -= $skip;
        }
        push @chunks, ['', ''] unless $length;

        # Break a long line after a space where one is near enough, and
        # indent the rest past the start of the line.
        my $hang = '';
        for (my $start = 0; $start < $length;) {
            my $room = $width - length $hang;
            my $take = $length - $start;
            if ($take > $room) {
                $take = $room;
                my $space = rindex(substr($line, $start, $room), ' ');
                $take = $space + 1 if $multiline && $space >= int($room / 2);
            }
            push @chunks, [$hang . substr($line, $start, $take),
                           $hang . substr($line_marks, $start, $take)];
            $start += $take;
            if ($multiline && !length $hang) {
                $hang = ' ' x (length($indent) - $skip + 4);
                $hang = '    ' if length($hang) > $width / 3;
            }
        }
    }

    my (@lines, $focus, $point);
    for my $chunk (@chunks) {
        my ($slice, $marked) = @$chunk;
        $point //= scalar @lines if $marked =~ /\|/;
        $focus //= scalar @lines if $marked =~ /[\^+]/;
        push @lines, paint_pattern($slice, $marked, $color);
        push @lines, $marked =~ tr/./ /r if $underline && $marked =~ /[^ .]/;
    }

    # Keep the parser position, or else the first marked text, in view.
    if (@lines > $height) {
        my $first = ($point // $focus // 0) - int($height / 2);
        $first = 0 if $first < 0;
        $first = @lines - $height if $first > @lines - $height;
        @lines = @lines[$first .. $first + $height - 1];
    }
    return @lines;
}

# Lay panes side by side under one row of headings. A column can name,
# as its fourth element, a two-character mark to draw down its left
# edge in place of the rail, as the arrow between two trees does.
sub screen_columns {
    my ($columns, $height, $color, $rule, $rail, $left, $join, $right) = @_;
    my $edge = sub { screen_style($color, $frame_style, $_[0]) };
    my ($heading, @body) = ($edge->($left), ("$rail ") x $height);
    for my $index (0 .. $#$columns) {
        my ($title, $width, $lines, $mark) = @{$columns->[$index]};
        if ($index) {
            $heading .= $edge->($join . (defined $mark ? $rule : ''));
            my $between = defined $mark ? screen_style($color, "1;$frame_style", $mark) : $rail;
            $_ .= " $between " for @body;
        }
        $heading .= heading_segment($title, $width, $color, $rule);
        $body[$_] .= pad_pane_text($lines->[$_] // '', $width) for 0 .. $height - 1;
    }
    return ($heading . $edge->($right), map { "$_ $rail" } @body);
}

# Whether the pattern pane shows the pattern as written in place of the
# optimized rendering. 'v' switches between them. A pattern the author
# laid out over several lines starts with the author's text.
sub shows_original {
    my ($replay) = @_;
    return $replay->{screen_original} // !!($replay->{source} && $replay->{source}{layout});
}

sub draw_screen {
    my ($replay, $pattern, $details, $page, $rows, $cols, $color, $box) = @_;
    my $prompt = 'redebugger> ';
    print "\e[H\e[J";
    if ($rows < 12 || $cols < 32) {
        print substr('Resize for program and subject view', 0, $cols - 1), "\r\n" if $rows >= 3;
        print $prompt;
        return;
    }
    my $width = $cols - 5;
    my ($rule, $vertical, $top_left, $top_right, $mid_left, $mid_right, $bottom_left, $bottom_right)
        = $box ? map(chr($_), 0x2500, 0x2502, 0x250C, 0x2510, 0x251C, 0x2524, 0x2514, 0x2518)
               : ('-', '|', ('+') x 6);
    # A session that starts in the compiler shows which phase it is in.
    my $phase = $replay->{events}[0]{kind} eq 'ast' ? event_phase($replay->event) : undef;
    local $frame_style = $phase ? $phase_style{$phase} : '36';
    # The banner naming the phase takes the top row.
    --$rows if $phase;
    # A move the timeline refused shows as one frame in reverse video.
    $frame_style = "7;$frame_style" if $replay->{screen_flash};
    my $rail = screen_style($color, $frame_style, $vertical);
    my ($event, $marker) = program_position($replay);
    my $ast = $replay->event->{kind} eq 'ast' ? $replay->event : undef;
    # The upper panes take half the screen, and on a tall one all but
    # eight rows of details, which page when a step has more to say.
    my $height = int($rows / 2) - 1;
    $height = $rows - 16 if $height < $rows - 16;
    $height = $rows - 9 if $height > $rows - 9;
    # 'z' gives the pattern the upper panes, less a few rows of the
    # program or tree to show where the step is.
    my $zoom = $replay->{screen_zoom} && $height >= 9;
    my $split = !$zoom && $cols >= 96 && $height >= 5;

    # A rewrite step on a wide terminal shows the tree before and after.
    my $pair = $ast && $ast->{before} && $split && $cols >= 120;
    my @program = $ast ? ast_rows($replay, $ast, $pair) : program_rows($replay, $event, $marker);
    my ($center) = reverse grep { $program[$_][3] } 0 .. $#program;
    # The pattern pane keeps one width through every phase, and the two
    # panes beside it share the rest evenly whichever pair they are, so
    # that no separator moves when the view changes.
    my $pattern_width = !$split ? $width : $width < 107 ? 32 : int($width * 3 / 10);
    my $half = int(($width - $pattern_width - 7) / 2);
    my $call_width = !$ast && $split && $cols >= 120 ? $width - $pattern_width - 6 - $half : 0;
    my $program_width = $call_width ? $half : $split ? $width - $pattern_width - 3 : $width;
    my $pretty = $replay->{pretty} && $replay->{pretty}{view};
    my $compact = $replay->{rewrite} && $replay->{rewrite}{view};
    my $optimized = $pretty || $compact;
    my $format = !$ast && $replay->event->{kind} ne 'emit' && !shows_original($replay) && $optimized
        ? ($pretty && ($split || $height >= 7 || !$compact) ? 'pretty' : 'rewrite') : undef;
    my $pattern_label = defined $format ? 'Optimized' : $optimized ? 'Original' : 'Pattern';
    my $view = defined $format ? $replay->{$format}{view}
             : $replay->{source} // { text => display($pattern) };
    # A pattern written over several lines keeps them in a side pane.
    my $layout = !defined $format && ($split || $zoom) && $replay->{source}
        && $replay->{source}{layout};
    $view = $layout if $layout;
    my $multiline = $pretty && $height >= 7;
    my $source_marks = ($replay->{source} || $optimized) && $height >= 5;
    my $pattern_rows = $split ? 0 : $zoom ? $height - 4
                     : $multiline ? int($height / 2) : $source_marks ? 2 : 1;
    $height -= $pattern_rows;
    my $start = ($center // 0) - int($height / 2);
    my $max_start = @program > $height ? @program - $height : 0;
    $start = 0 if $start < 0;
    $start = $max_start if $start > $max_start;
    my $end = $start + $height - 1;
    $end = $#program if $end > $#program;
    my $compiler = $replay->{program}{compiler} // 'classic';
    my $program = $replay->program_for($event);
    $compiler = $program ? "returned #$event->{program_id}" : 'returned pattern'
        if $event->{program_id};
    my $context = $marker eq ':' ? "  last regnode $event->{node}" : '';
    my $program_heading = sprintf('Program  %s  %d-%d/%d%s', $compiler, $start + 1,
                                  $end + 1, scalar @program, $context);
    $program_heading = sprintf('AST %d-%d/%d  %s', $start + 1, $end + 1,
                               scalar @program, $ast->{text}) if $ast;
    my ($root_program, $path) = program_path($replay, $event->{program_id} // 0);
    # Keep the outer pattern focused on the call while the regnode cursor
    # moves through returned programs.
    my $pattern_event = $ast || (!$event->{program_id} ? $event
                      : $path->{0} ? { node => $path->{0}[0] } : {});
    my $entry = defined $format ? $replay->rewrite_for($pattern_event, $format) : undef;
    my $ranges = defined $format ? ($entry && $entry->{ranges}) : $replay->source_ranges($pattern_event);
    my $cursor = $ast && $ast->{parser} ? $ast->{cursor} : undef;
    my @pattern_lines;
    if ($split) {
        @pattern_lines = wrapped_pattern($view, $ranges, $pattern_width, $height, $color, $cursor);
    } elsif ($multiline || $zoom || index($view->{text}, "\n") >= 0) {
        my $label = sprintf('%-11s', $pattern_label);
        @pattern_lines = wrapped_pattern($view, $ranges, $width - length($label), $pattern_rows, $color, $cursor);
        @pattern_lines = ('') unless @pattern_lines;
        $pattern_lines[0] = $label . $pattern_lines[0];
        $_ = ' ' x length($label) . $_ for @pattern_lines[1 .. $#pattern_lines];
        push @pattern_lines, '' while @pattern_lines < $pattern_rows;
    } elsif ($source_marks) {
        my $last = $marker eq ':' && !$event->{program_id};
        @pattern_lines = screen_pattern($pattern_label, $view, $ranges, $width, $last, $color, $cursor);
    } else {
        my ($text) = split /\n/, $view->{text};
        my $line = sprintf('%-11s%s', $pattern_label, $text // '');
        $line = substr($line, 0, $width - 3) . '...' if length($line) > $width;
        push @pattern_lines, $line;
    }
    my @program_lines;
    my %program_style = ('>' => '1;7;36', '*' => '1;35', ':' => '2;36', '-' => '2;31');
    for my $i ($start .. $end) {
        my ($mark, $line, $depth) = @{$program[$i]};
        my $text = substr("$mark " . display($line), 0, $program_width);
        my $style = $program_style{$mark} // ($depth ? '35' : undef);
        push @program_lines, screen_style($color, $style, $text);
    }

    my @lines;
    if ($pair) {
        # The result goes in the pane its step was given. The arrow on
        # the other pane points at it.
        my $room = $width - $pattern_width - 7;
        my @widths = (int($room / 2), $room - int($room / 2));
        my $side = $ast->{side} ? 1 : 0;
        my ($after, $from, $to) = pane_rows(\@program, $height, $widths[$side], $color, 1);
        my ($before) = pane_rows([ ast_before_rows($ast) ], $height, $widths[1 - $side], $color, 1);
        my $arrow = $box ? ($side ? "\x{2500}\x{25B6}" : "\x{25C0}\x{2500}")
                         : ($side ? '->' : '<-');
        my @trees;
        $trees[$side] = [sprintf('After %d-%d/%d  %s', $from + 1, $to + 1, scalar @program, $ast->{text}),
                         $widths[$side], $after];
        $trees[1 - $side] = [$ast->{edit} ? 'Before' : 'Before this pass', $widths[1 - $side], $before];
        $trees[1][3] = $arrow;
        @lines = screen_columns([[$pattern_label, $pattern_width, \@pattern_lines], @trees],
                                $height, $color, $rule, $rail,
                                $top_left, $box ? chr(0x252c) : '+', $top_right);
    } elsif ($split) {
        my @columns = ([$pattern_label, $pattern_width, \@pattern_lines],
                       [$program_heading, $program_width, \@program_lines]);
        if ($call_width) {
            my @calls;
            my $id = $root_program;
            my $depth = 0;
            while (defined $id) {
                my $program = $replay->{programs}{$id};
                my $label = !$id ? 'Outer pattern' : $program ? "#$id $program->{pattern}" : 'Returned pattern';
                my $mark = $id == ($event->{program_id} // 0) ? '>' : ' ';
                my $indent = '  ' x ($depth > 3 ? 3 : $depth);
                my $line = substr("$mark $indent$label", 0, $call_width);
                push @calls, screen_style($color, $mark eq '>' ? '1;36' : '35', $line);
                $id = $path->{$id} && $path->{$id}[1];
                $depth++;
            }
            splice @calls, 0, @calls - $height if @calls > $height;
            # A pattern that calls its own groups shows those calls,
            # outermost first, while the outer program is running.
            my $title = 'Regex calls';
            if (!$event->{program_id} && $replay->{group_calls}) {
                my @open = @{ $replay->event->{calls} // [] };
                my $skipped = @open > $height ? @open - $height + 1 : 0;
                @calls = $skipped ? ("  ... $skipped more") : ();
                for my $level ($skipped .. $#open) {
                    my $indent = ' ' x ($level < 12 ? $level : 12);
                    my $mark = $level == $#open ? '>' : ' ';
                    my $line = substr("$mark $indent$open[$level]{name}", 0, $call_width);
                    push @calls, screen_style($color, $mark eq '>' ? '1;36' : '35', $line);
                }
                $title = 'Group calls  depth ' . scalar @open;
            }

            # The pane is the matcher's stack of pending states, oldest
            # first. Calls in progress take its lower rows.
            my $nested = $depth > 1 || $title ne 'Regex calls';
            my @pending = $replay->stack;
            my @states;
            for my $slot (0 .. $#pending) {
                my $state = $pending[$slot];
                my $mark = $slot == $#pending ? '>' : ' ';
                my $text = $state ? "$state->{state} at $state->{byte}" : 'unknown';
                $text .= "  regnode $state->{pushed_by}" if $state && defined $state->{pushed_by};
                my $line = substr("$mark #$slot $text", 0, $call_width);
                push @states, screen_style($color, $mark eq '>' ? '1;36' : '', $line);
            }
            my $room = $height;
            if ($nested) {
                my $most = int($height / 2) - 1;
                splice @calls, 0, @calls - $most if $most > 0 && @calls > $most;
                $room -= @calls + 1;
            }
            if (@states > $room && $room > 1) {
                my $skipped = @states - $room + 1;
                splice @states, 0, $skipped, "  ... $skipped older";
            }
            if ($nested) {
                push @states, '' while @states < $room;
                push @states, screen_style($color, "1;$frame_style", substr($title, 0, $call_width)),
                    @calls;
            }
            my $stack_title = 'State stack  depth ' . scalar @pending;
            if (defined $phase && $phase ne 'match') {
                $stack_title = 'State stack';
                @states = (screen_style($color, '2', '  empty until the match starts'));
            }
            push @columns, [$stack_title, $call_width, \@states];
        }
        @lines = screen_columns(\@columns, $height, $color, $rule, $rail,
                                $top_left, $box ? chr(0x252c) : '+', $top_right);
    } else {
        @lines = (pane_heading($program_heading, $width, $color, $rule, $top_left, $top_right),
                  map { pane_body($_, $width, $rail) } @pattern_lines, @program_lines);
        push @lines, pane_body('', $width, $rail) while @lines < $height + $pattern_rows + 1;
    }
    my ($subject_heading, @subject_lines) = screen_subject($replay, $width, $color);
    push @lines, pane_heading($subject_heading, $width, $color, $rule, $mid_left, $mid_right),
        map { pane_body($_, $width, $rail) } @subject_lines;

    my @detail = split /\n/, $details;
    # Leave a row below the prompt for the terminal's echoed Enter.
    my $slots = $rows - @lines - 4;
    my $last_page = @detail ? int($#detail / $slots) : 0;
    $$page = $last_page if $$page > $last_page;
    my $heading = 'Details';
    $heading .= sprintf('  page %d/%d  [ ] scroll', $$page + 1, $last_page + 1) if $last_page;
    my @bar = $phase ? timeline_bar($replay, $width >= 120 ? 48 : 24, $color, $box) : ();
    push @lines, pane_heading($heading, $width, $color, $rule, $mid_left, $mid_right, @bar);
    for my $i ($$page * $slots .. ($$page + 1) * $slots - 1) {
        my $text = substr($detail[$i] // '', 0, $width);
        push @lines, pane_body(screen_style($color, detail_style($text), $text), $width, $rail);
    }
    my $footer = $ast ? 'h help  s/b stage  an/ap AST row' : 'h help  s/b step  si/bi regnode';
    if ($replay->{screen_keys}) {
        my ($across, $along) = $box ? ("\x{2190}/\x{2192}", "\x{2191}/\x{2193}")
                                    : ('Left/Right', 'Up/Down');
        $footer = "h help  $across step  $along " . ($ast ? 'AST row' : 'regnode')
                . (event_phase($replay->event) ne 'match'
                    ? '  Tab checkpoint' x !!$replay->{events}[0]{parser}
                    : $replay->{group_calls} ? '  Tab call' : '  Tab attempt');
    }
    $footer .= '  v pattern' if $optimized && !$ast;
    $footer .= '  z zoom';
    push @lines, pane_heading("$footer  q quit",
                              $width, $color, $rule, $bottom_left, $bottom_right);
    my $frame = join("\r\n", (defined $phase ? phase_banner($phase, $cols - 1, $color, $rule, $vertical) : ()), @lines, screen_style($color, "1;$frame_style", $prompt));
    print $box ? encode('UTF-8', $frame) : $frame;
}

# The command a key runs when nothing has been typed at the prompt.
# Up and Down move the AST selection during compilation and step
# between regnode dispatches during the match.
sub key_command {
    my ($replay, $key) = @_;
    my $ast = $replay->event->{kind} eq 'ast';

    # Tab moves by compiler checkpoint while compiling, and from the
    # last one on to the match. There it moves by group call when the
    # pattern makes any, and by match attempt otherwise.
    my $matching = event_phase($replay->event) eq 'match';
    my $checkpoint = sub {
        $_[0]{kind} eq 'emission' || ($_[0]{kind} eq 'ast' && !$_[0]{parser} && !$_[0]{edit})
    };
    my $events = $replay->{events};
    my $ahead = grep { $checkpoint->($events->[$_]) } $replay->{index} + 1 .. $#$events;
    my $behind = grep { ($events->[$_]{calls} // 0) != ($replay->event->{calls} // 0) }
        0 .. $replay->{index};
    my ($tab, $backtab) = !$matching ? ($ahead ? 'nk' : 'nph', 'pk')
                        : $replay->{group_calls} ? ('nd', $behind ? 'pd' : 'pph')
                        : ('na', 'pa');

    my %command = (
        right => 's',  left  => 'b',
        down  => $ast ? 'an' : 'si',
        up    => $ast ? 'ap' : 'bi',
        tab   => $tab, backtab => $backtab,
        home  => 'g 0', end => 'g $',
        pageup => '[', pagedown => ']',
    );
    return $command{$key};
}

# Name the key an escape sequence stands for. 'more' reads the bytes
# that follow the escape and returns nothing once they stop arriving.
sub read_escape {
    my ($more) = @_;
    my $lead = $more->() // return 'escape';
    return 'escape' unless $lead eq '[' || $lead eq 'O';
    my $sequence = '';
    while (defined(my $byte = $more->())) {
        $sequence .= $byte;
        last if $byte =~ /[\x40-\x7E]/;
    }
    my %key = (
        A => 'up', B => 'down', C => 'right', D => 'left', H => 'home', F => 'end',
        Z => 'backtab', '1~' => 'home', '7~' => 'home', '4~' => 'end', '8~' => 'end',
        '5~' => 'pageup', '6~' => 'pagedown',
    );
    return $key{$sequence} // 'unknown';
}

# Read one command from a terminal in raw mode. A navigation key acts
# at once on an empty line. Anything else is typed as a line and
# submitted with Enter. Returns undef at end of input and "\0" when
# the read was interrupted, as by a resize.
sub read_screen_command {
    my ($replay, $next, $more) = @_;
    my $line = '';
    while (1) {
        my $byte = $next->();
        return defined $byte ? "\0" : undef unless defined $byte && length $byte;
        if ($byte eq "\e") {
            my $command = key_command($replay, read_escape($more));
            return $command if defined $command && !length $line;
        } elsif ($byte eq "\t") {
            return key_command($replay, 'tab') unless length $line;
        } elsif ($byte eq "\r" || $byte eq "\n") {
            return $line;
        } elsif ($byte eq "\x04") {
            return undef unless length $line;
        } elsif ($byte eq "\x7F" || $byte eq "\x08") {
            print "\b \b" if length $line;
            chop $line;
        } elsif ($byte eq "\x15") {
            print "\b \b" x length $line;
            $line = '';
        } elsif ($byte ge ' ') {
            $line .= $byte;
            print $byte;
        }
    }
}

# Turn off line buffering and echo on the terminal. Returns the code
# that restores it, or nothing when the terminal cannot be changed.
sub raw_terminal {
    require POSIX;
    my $terminal = POSIX::Termios->new;
    return unless defined $terminal->getattr(0);
    my $saved = $terminal->getlflag;
    $terminal->setlflag($saved & ~(POSIX::ICANON() | POSIX::ECHO()));
    $terminal->setcc(POSIX::VMIN(), 1);
    $terminal->setcc(POSIX::VTIME(), 0);
    return unless defined $terminal->setattr(0, POSIX::TCSANOW());
    return sub {
        $terminal->setlflag($saved);
        $terminal->setattr(0, POSIX::TCSANOW());
    };
}

sub screen_session {
    my ($replay, $pattern, $color) = @_;
    my $copy = $replay->{subject};
    utf8::encode($copy);
    $replay->{screen_linear_offsets} = $copy eq $replay->{subject};
    $color //= !exists $ENV{NO_COLOR};
    my $locale = $ENV{LC_ALL} || $ENV{LC_CTYPE} || $ENV{LANG} || '';
    my $box = $locale =~ /utf-?8/i;
    binmode STDOUT, ':raw';
    my $interrupted;
    local $SIG{INT} = sub { $interrupted = 130; die "\n"; };
    local $SIG{TERM} = sub { $interrupted = 143; die "\n"; };

    # Without raw mode the prompt still takes typed commands.
    my $restore = raw_terminal();
    $replay->{screen_keys} = defined $restore;
    local $SIG{WINCH} = sub { };    # Interrupt the read so the screen is redrawn.
    my $next = sub {
        my $read = sysread STDIN, my $byte, 1;
        return defined $read ? $byte : $!{EINTR} ? '' : undef;
    };
    my $more = sub {
        my $ready = '';
        vec($ready, fileno(STDIN), 1) = 1;
        return unless select($ready, undef, undef, 0.05);
        my $read = sysread STDIN, my $byte, 1;
        return $read ? $byte : undef;
    };

    my $ok = eval {
        print "\e[?1049h";
        my $details = join('', map { "warning $_\n" } @{$replay->{warnings}});
        my ($previous, $page);
        $page = 0;
        {
            open my $view, '>>', \$details or die "Cannot open detail pane: $!\n";
            local *STDOUT = $view;
            show_step($replay);
            # A compiler timeline shows the plan at its emission step.
            print "  search plan  ", display($_), "\n"
                for $replay->event->{kind} eq 'ast' ? () : @{$replay->{program}{search}};
        }
        while (1) {
            # Read the dimensions again after every command, including an
            # empty command after a resize.
            my ($rows, $cols) = terminal_size();
            draw_screen($replay, $pattern, $details, \$page, $rows, $cols, $color, $box);
            my $command = $restore ? read_screen_command($replay, $next, $more) : <STDIN>;
            last unless defined $command;
            next if $command eq "\0";
            $command =~ s/^\s+|\s+$//g;
            $command = $previous unless length $command;
            next unless defined $command;
            last if $command eq 'q';
            if ($command eq 'v') {
                $replay->{screen_original} = !shows_original($replay);
                $previous = $command;
                next;
            }
            if ($command eq 'z') {
                $replay->{screen_zoom} = !$replay->{screen_zoom};
                $previous = $command;
                next;
            }
            if ($command eq '[' || $command eq ']') {
                $page += $command eq ']' ? 1 : -1;
                $page = 0 if $page < 0;
                next;
            }
            my ($shown, $shown_page) = ($details, $page);
            $page = 0;
            {
                open my $view, '>', \$details or die "Cannot open detail pane: $!\n";
                local *STDOUT = $view;
                $previous = $command if replay_command($replay, $command);
            }
            # A move with nowhere to go leaves the screen as it was. The
            # frame flashes to show that the key was seen.
            if ($details =~ /\ANo (?:such step|further |matching )/) {
                ($details, $page) = ($shown, $shown_page);
                $replay->{screen_flash} = 1;
                draw_screen($replay, $pattern, $details, \$page, $rows, $cols, $color, $box);
                delete $replay->{screen_flash};
                STDOUT->flush;
                select undef, undef, undef, 0.12;
            }
        }
        1;
    };
    my $error = $@;
    $restore->() if $restore;
    print "\e[0m\e[?1049l";
    exit $interrupted if $interrupted;
    die $error unless $ok;
}

sub run {
    my ($nurex, $utf8, $structured, $ast, $eval_blocks, $line, $color, $help);
    Getopt::Long::Configure(qw(require_order no_auto_abbrev));
    GetOptions('nurex' => \$nurex, 'utf8' => \$utf8, 'structured' => \$structured, 'ast' => \$ast,
               'eval' => \$eval_blocks, 'line' => \$line,
               'color!' => \$color, 'help|h' => \$help)
        or die usage();
    if ($help) {
        print usage();
        return;
    }
    die usage() unless @ARGV == 2;
    my ($pattern, $subject) = @ARGV;
    if ($utf8) {
        $pattern = decode('UTF-8', $pattern, FB_CROAK);
        $subject = decode('UTF-8', $subject, FB_CROAK);
    }

    re::Debugger::debug($pattern, $subject, nurex => $nurex, structured => $structured,
                    ast => $ast, eval => $eval_blocks, line => $line, color => $color);
}

sub debug {
    my ($pattern, $subject, %options) = @_;
    my $recording = re::Debugger::Trace::record($pattern, $subject,
        @options{qw(nurex structured eval ast)});
    my $replay = re::Debugger::Replay->new($recording);
    my $interactive = -t STDIN && -t STDOUT;
    STDOUT->autoflush(1);
    if ($interactive && !$options{line} && ($ENV{TERM} // 'dumb') !~ /^(?:dumb|)$/) {
        screen_session($replay, "$pattern", $options{color});
        return;
    }
    my $compiler = $replay->{program}{compiler} // 'classic';
    print "compiler $compiler\n",
          'pattern "', display("$pattern"), "\"\n",
          'subject "', display($subject), "\"\n";
    print "warning $_\n" for @{$replay->{warnings}};
    unless ($options{ast}) {
        print "program\n";
        show_program($replay);
        print "  search plan  ", display($_), "\n" for @{$replay->{program}{search}};
    }
    show_step($replay);

    print "Enter repeats  |  h help  |  l nearby steps  |  trace engine details\n"
        if $interactive;
    my $previous;
    while (1) {
        print 'redebugger> ' if $interactive;
        my $command = <STDIN>;
        last unless defined $command;
        $command =~ s/^\s+|\s+$//g;
        $command = $previous unless length $command;
        next unless defined $command;
        last if $command eq 'q';
        $previous = $command if replay_command($replay, $command);
    }
}

1;

__END__

=head1 NAME

re::Debugger - step through a regex compile and match in the terminal

=head1 SYNOPSIS

    use re::Debugger;
    re::Debugger::debug(qr/^(a|ab)c?$/, 'ab');

    redebugger '^(a|ab)c?$' ab

=head1 DESCRIPTION

This module records one match of a pattern against a subject in a
child process, and with the Nu-regex compiler the compile as well,
then replays the recording step by step in either direction. The
L<redebugger> command runs it from the shell, through
C<re::Debugger::run>, which takes the options, pattern and subject
from C<@ARGV>.

    redebugger --nurex '^(a|ab)c?$' ab

In an ANSI terminal, the pattern and compiled program occupy the top
half. At 96 columns the pattern wraps on the left and the program
scrolls on the right to keep the active regnode near the center.
Narrower terminals keep the pattern above the program. The outer
pattern stays in place when execution enters a returned regex.
The pane starts with Nu-regex's indented optimized pattern when it
is available. Press C<v> to switch between optimized and original
text without moving the replay cursor. Short terminal windows use
the compact optimized rendering when there is room for fewer lines.
In the indented rendering, eval groups start on their own lines and
keep the Perl code's original formatting.
At 120 columns a third column shows the matcher's stack of pending
states during the match, oldest first, each with the subject byte it
was pushed at and the newest marked C<< > >>. These are the states the
matcher falls back to when the current path fails. While a returned
regex is running, the lower rows of that column show the active chain
of returned regex calls.
C<< > >> marks the active regnode or candidate, C<*> marks a TRIE
continuation, and C<:> marks the last reported regnode when the event
has none of its own. The subject pane puts a caret under the engine
cursor and uses reverse video at that character. Text before the
cursor is dimmed. A long subject scrolls around the cursor. The
bottom pane shows the step or the latest command output. Use C<[>
and C<]> to page it. The terminal uses UTF-8 box drawing in a UTF-8
locale and ASCII borders in other locales. The active instruction
is cyan, the TRIE continuation magenta, and the subject cursor
amber. Failures are red and successful results are green.
C<NO_COLOR> keeps the borders, caret and row markers and turns off
color and video effects. Use C<--color> to override it or C<--no-color>
for a monochrome session. The panes adjust to a resized terminal on
the next input line.

In the terminal view the arrow keys act at once on an empty
prompt. Left and Right step back and forward. Up and Down move the
selected AST row during compilation and move between regnode
dispatches during the match. Tab and Shift-Tab jump between
compiler checkpoints. From the last checkpoint Tab goes on to the
match, where the two keys move between group calls and returns, or
between match attempts when the pattern calls no groups. C<nph> and
C<pph> go to the first step of the next or previous phase, and C<nd>
and C<pd> to the next or previous group call or return. Home and
End go to the first step and the
result, and PageUp and PageDown page the detail pane. Typed
commands still work and are submitted with Enter. A key pressed
while a command is being typed is ignored.

=head1 Step through compilation

    redebugger --ast '^(a(?:b)c)(?:x{2}){3}$' abcxxxxxx

C<--ast> enables Nu-regex and structured replay and opens at the
parser's first step. Use C<s> and C<b> to move through the parse, the
compiler snapshots, the emitted program, and the match on one
timeline. C<nk> and C<pk> jump between compiler checkpoints and skip
the parser and rewrite steps, so C<nk> from the start lands on
C<Parsed>. Use
C<si> when you want to go straight to the first regnode dispatch.

The frame color follows the phase of the current step: yellow while
parsing, through the C<Parsed> checkpoint, magenta for the rewrite
passes, cyan for emission and green for the match. The top row of
the screen is a rule that names the phase and its place among the four, as in
C<< ---| Phase 2/4: OPTIMIZE |-- rewriting the tree --- >>, with the
name in reverse video and what the phase does where there is room. The pattern pane keeps one width through all
four phases, and at 120 columns the two panes beside it split the
rest evenly, so the separators stay where they are when the view
changes from the tree to the rewrite panes to the program. The
Details heading ends
with a bar that places the current step in the whole timeline. It
has a stretch for each phase in that phase's color, in proportion
to the number of steps, bright up to the current step and dim
after it. A session without
C<--ast> keeps the cyan frame.

Each parser step shows the tree as it stood after one parser
action, with the parser's byte position in the pattern. The actions
are C<open group>, C<begin alternative>, C<add atom>,
C<end alternative>, C<close group> and C<finish group>, the last for a
quantifier read after a group has closed. C<drop empty group> and
C<drop empty alternative> report nodes the parser removed. A node
still being built is marked C<open> and its range extends to the
parser position, so the pattern pane highlights the text read for
it so far. In this example, step 3 opens capture C<$1> at byte 1,
and the C<{3}> after C<(?:x{2})> arrives as a C<finish group> step
once that group has closed.

The pattern pane underlines the character at the parser position
in amber and dims the text after it. Without color, and in C<src>,
a C<|> under the pattern marks the position.

When the pattern does not compile, the timeline holds the parser
steps up to the error and ends at a C<Parser: stopped> step. That
step shows Perl's message, the position it marked, and the nodes
the parser had left open.

The C<Parsed> checkpoint follows the last parser step. From there
the compiler first joins C<a>, C<b>, and C<c> into one literal, then
collapses the nested repeats of C<x> to C<{6}>. The final AST
appears before the emission step.

Inside a rewrite pass each edit is a C<Rewrite:> step and shows the
tree just after that edit. Its label gives each node's number with
the text it was parsed from, as in
C<< fold `(?:x{2}){3}` #10 into a repeat of `x{2}` #12 >>. Nodes the
step removed stay in the AST pane where they were, dimmed red and
marked C<-> and C<removed>, so a node the label names is still on
view. C<an> and C<ap> skip those rows. A pass checkpoint shows
everything its pass removed in the same way.
The checkpoint named after the pass follows its edits and marks
every row the pass changed. The edits covered are literal joins,
dropped C<{1}> quantifiers, repeat sums, products and gap fills,
factored prefixes, possessive repeats, alternatives turned into
classes, constant backreferences, removed assertions and text
distributed into alternatives. A row shows C<keeps-run> for a
repeat allowed to keep its run inside a loop and C<reserves-tail>
for one that leaves room for a terminal run.
Under C</ii>, when the matcher has to track a position inside a fold, a
row shows C<fold-crosses> for a node whose edge a multi-character fold
can cross, as the two C<s> literals of C<s+s> can share one sharp s.

After C<Optimized> come the emission steps, one for each node of
the final tree that wrote regnodes, in program order. An C<Emit>
step shows the finished program with those regnodes marked C<< > >>,
gives their offsets as a half-open range, and highlights the
node's source in the original pattern. A capture marks its C<OPEN>,
body and C<CLOSE>. When a wrapper wrote exactly what the node inside
it wrote, only the inner node has a step. A later pass can fold
regnodes into an earlier one, as a trie does with the words of its
alternatives. The step then marks that regnode and names it. The
C<Emitted the regnode program> checkpoint follows with the search
plan.

A pattern written over several lines keeps them in the side pattern
pane, which needs 96 columns. The indentation the lines share is
dropped, a line too long for the pane breaks after a space with
the rest indented, and the pane scrolls to the parser position or
the marked text. Without color the marks go on a row beneath the
line they belong to. During the match such a pattern starts with
this view in place of the optimized rendering, and C<v> switches
between the two. Line mode and narrower terminals show the
pattern on one line with C<\x{A}> for each line break.

C<z> gives the pattern the full width of the upper panes, so that a
long grammar shows without wrapping, and leaves four rows of the
tree or the program beneath it. C<z> again restores the panes.

C</TEXT> goes to the next step whose details match C<TEXT>, and
C<?TEXT> to the previous one. C<TEXT> is a regex matched without
regard to case against what the step shows below its first line,
so C</CRLF> finds the next step that names that rule and
C</becomes possessive> the next rewrite of that kind. Enter repeats
the search.

At 120 columns or more, a rewrite step shows two trees beside the
pattern: the tree before the step and the tree after it. Each new
tree takes the pane the last one did not use, so the tree it came
from stays where it was and only one pane changes per step. The
panes are headed C<Before> and C<After>, and the C<After> heading
names the step. The line between them is a column of arrows that
point from the before tree to the after tree, so it reverses each
time the two swap sides.
Rows the step left alone are dimmed in both panes. In the
before pane C<-> marks a node the step removes and C<*> one it
changes. The after pane shows the tree alone, with the selected
node and the changed rows marked. A pass checkpoint keeps the pane
of its last edit and puts the tree from the start of the pass in
the other, headed C<Before this pass>. Narrower terminals keep one
pane with the removed rows.

Tree rows start with the node number in its own column, so the
numbers line up whatever the depth.

The AST pane keeps the original node numbers. Magenta or C<*> marks
rows that changed in a step, and the selected row highlights its
source in the original pattern. Use C<an> and C<ap> to move the
selection and C<ast> to print the current tree. Compilation steps
show snapshots at pass boundaries. An unchanged intermediate tree
is omitted. The compiler reports a parser step only when it changed
the tree. Each tree shows up to 256 nodes and up to 16 contributing
source ranges per node. A step on a larger tree says so and gives
the size of the whole tree.

Use C<< ast => 1 >> for the same timeline when launching the viewer
from a Perl script.

=head1 Browse the match

Use C<--line> for a scrolling transcript at a terminal. The
line-oriented view prints the compiled program and search plan
before the first replay step unless the session starts at the AST.
At the prompt, use C<s> and C<b> to step forward and back, C<nb> and
C<pb> to find failure pops, C<prog> to show the program again, C<st>
for pending states observed in the trace, and C<g $> for the result.
C<si> and C<bi> step between regnode dispatches. C<tn N> searches
forward for a regnode and C<ts N> searches forward for a subject byte
offset at a dispatch. C<l> lists the surrounding steps on one line each
without moving.
C<nw> and C<pw> jump between TRIE candidates. On a candidate step,
C<prog> marks the TRIE and selected word with C<< > >> and the word's
continuation with C<*> when the DUMP listing identifies them.
C<h> lists the commands. Press Enter on a blank line to repeat the last
recognized command. C<q> or EOF exits. The same commands work over a
pipe, with no prompts in the output.

Replay steps include search decisions, repeat counts, and TRIE
candidate counts when the trace reports them. C<trace> shows the
engine lines from the current step up to the next step, including
lines such as per-octet TRIE transitions. C<trace all> prints the
recorded compiler and execution output.

    printf '%s\n' nb b s prog 'g $' q |
        redebugger --nurex '^(a|ab)c?$' ab

The classic compiler is the default. Use C<--nurex> on a build that
supports it. Pass the pattern without slash delimiters. Inline
modifiers such as C<(?i)> are accepted. Arguments are byte strings by
default. Use C<--utf8> to decode both as UTF-8. Interpolated regex code
groups are disabled.

The child compiles the pattern and runs one match with C<EXECUTE STATE
BUFFERS DUMP>. Replay starts after recording ends and uses the same
events in both directions. The child has a 30-second limit and the
parent caps the trace at 4 MiB. Hitting either limit yields an error.
The child is forked, so the viewer needs a perl with C<fork> and dies
with a message saying so on one without it.

A positioned step shows the engine's byte offset and its
C<< <before> <after> >> subject window. The split marks the engine cursor.
For long inputs the engine shows only nearby text. When a trace event
has no position of its own, the display labels any carried-forward
window with the last reported offset. The C<open> and C<close> steps
report explicit capture writes only.
Backtracking and optimized loops can change captures without emitting
those writes. The result uses Perl's capture arrays and shows captured
text with character spans. The ends are exclusive. A match can finish
in the search phase and produce no regnode dispatches.

With the classic compiler the viewer shows the original pattern and
the compiled regnode listing, and the trace supplies no mapping
between the two. The trace parser emits plain events for the replay
layer. An aggregate TRIE dispatch has a regnode offset. A candidate has a word number and, when
the trace identifies it, the owning TRIE's offset. The viewer uses
the word's DUMP continuation for a jump TRIE and the shared next
regnode for a flat TRIE. A Nu-regex source map
attaches source ranges to a regnode, or to a
C<(regnode offset, word number)> pair for a specific candidate and its
continuation. Start-class search messages remain text events.

=head1 Pattern source ranges

The debugger build highlights source ranges for Nu-regex programs.
Use C<src> to see the original pattern and its active ranges. The
terminal view puts the same selection above the program. A C<^> marks
source text and a C<+> marks a zero-width source position, such as an
empty suffix after extracting a shared trie prefix.

For C<^(a|ab)c?$>, the compiled C<< EXACT <a> >> points to both copies
of C<a>. The TRIE dispatch shows the aggregate suffixes, and a
candidate narrows the selection to its own suffix. Stepping into a
jump-trie continuation highlights the source for that instruction.

The ranges use the source's byte offsets before any UTF-8 upgrade.
When an extracted prefix cannot be split in the original spelling, the
debugger shows the whole contributing word. Joined literals retain
their separate spellings, including joins across a noncapturing group.
Some other rewrites have covering spans. The map currently covers
selected emitted nodes, so a step without a reliable range can leave
the pattern unmarked.

=head1 Rewrite explanations

The debugger shows a separate C<Rewritten> line when the compiler's
rendered tree differs from the original pattern. C<opt> shows it at
the current replay step. For example, stepping onto the loop in
C<^(?:a{2}){3}$> shows the two original bounds, the rewritten
C<^a{6}$>, and the reason for the change. The debugger also identifies
joined literals, merged character alternatives, and repeats the
compiler made possessive.

The rewritten line describes the tree before regnode emission. Trie
creation and common-prefix extraction happen during emission and
are described on their regnode steps. Those steps still mark the
original source ranges. Their emitted instructions have no range
in the pre-emission rendering.

=head1 Structured recording

C<--structured> records the match through the engine's recorder
in place of its debug text. The child
uses the C<RECORD> debug flag for execution and C<DUMP> for the
listing. This mode reports attempt boundaries, resume states and
super-linear cache hits from the engine. A TRIE candidate carries its
actual end position and continuation. The text mode remains the
default and includes the engine's search and repeat commentary.
Use C<na> and C<pa> to navigate attempt boundaries, and C<nr> and C<pr>
to navigate resume states.

Use C<ns> and C<ps> to move between search decisions. Search steps
show where the matcher looked for an anchored or floating check string,
which byte it tried next, and when its start or end checks ruled
out a match. Some searches can finish without dispatching a regnode.
When Nu-regex can identify the source of a check, the pattern pane
highlights its spelling. Use C<src> to print the original byte ranges
and C<opt> to see the marks in the compact optimized pattern. For
C<(needle)z>, the anchored check for C<needlez> marks C<needle> and C<z>
separately. Shared and assembled checks and inferred classes may
have no marks.
The Perl match operator can reject a short subject before entering
the engine. If the compiled plan gives the minimum length, the
viewer explains that rejection and C<trace> identifies the inference.

C<cap> shows closed captures at the cursor with their logical numbers,
subject byte ranges and text. Use C<nc> and C<pc> to move between changes.
A capture can be unset again after a pop, and an open capture can
still have a closed span from previous work. These are the visible
closed spans at each recorded point. The result step separately
reports the final Perl captures in character units.

    redebugger --nurex --structured '^(a|ab)c?$' ab

The private recording format uses six native Perl IVs per event.
They hold the event tag, subject byte offset, backtrack depth,
regnode offset, and two event-specific operands. Resume states
carry the state number. Candidate events carry the word number and
continuation node. Capture events carry the group number and, for
a close, the captured start, with the end in the subject byte field.
Under C</ii> a change in how much of the current character's fold
has matched is recorded the same way.
Logical capture changes are recorded as deltas before their owning
step, and each attempt starts a new capture history. The recorder
limits capture comparisons per attempt. If that limit is reached,
C<cap> reports the history as unavailable for the rest of the attempt.
The recorder stops storing records at 32768 and adds a truncation
marker. The match still runs to completion.
Search records use the regnode field for the subject encoding. The
operands hold the decision and, when needed, a second byte offset
or a minimum length in characters.

For patterns with Perl code, C<ne> and C<pe> find block entry, return
and unwind events. The events show the invocation's regnode and
subject position. When the block has a Perl source location, the
details also show its file and line. The line belongs to the code
block, including when a returned regex supplies it. Blocks compiled
from CLI text with C<--eval> can show an C<(eval ...)> location.
A return step shows the value stored in C<$^R>
for a literal block, the Boolean outcome for a conditional block,
or the string or compiled regex supplied by a dynamic block.
Long values are abbreviated. Magical values and other references
are described without fetching them or invoking overload.
If the match throws, the recording opens at its first step
and the last step reports the exception. A failure compiling a
returned regex follows the block's normal return.
The entry, return and unwind tags carry the same invocation ID.
A program switch carries the returned program's ID, or zero for
the outer program.

Use C<ng> and C<pg> to move between programs when a dynamic block
returns a regex. The program pane expands its compiled instructions
below the calling C<EVAL> instruction. Returned programs are indented
and shown in magenta when color is enabled. The active instruction
keeps its usual highlight, and C<src> shows the returned pattern text.
Backtracking into a returned regex revisits the same listing.
A fresh invocation gets a
new listing, even if its pattern text is identical. The recorder
keeps up to 32 returned listings per attempt. Precompiled tries can
show their continuations without word labels. Source ranges and
historical captures are currently available for the outer program.

=head1 Open the viewer from a Perl script

Save this as C<example.pl> and run it with C<perl example.pl>.

    use strict;
    use warnings;

    use re::Debugger;

    my $prefix = 'a';
    my $suffix = qr/b/;
    my $subject = 'ab';
    my $pattern = qr/^(\Q$prefix\E)
                    (?{ warn "matched the prefix\n" })
                    (??{ $suffix })$/x;

    re::Debugger::debug($pattern, $subject, nurex => 1, structured => 1);

C<re::Debugger::debug> accepts a string or a compiled C<qr//> pattern.
A compiled pattern can use the script's lexical variables inside
its code blocks. The viewer recompiles a wrapper around it to get
the program listing and runs the match in a child. Changes to
Perl variables in the child stay there. Use C<trace all> to see
recorded output from the blocks. With structured recording, the
viewer follows programs supplied by a dynamic block. Separate
matches run by Perl code inside a block stay outside that recording.
In text replay, C<trace all> also shows returned programs, and the
viewer suppresses highlights when the text lacks program identities.

The optional arguments are C<nurex>, C<structured>, C<line> and
C<color>. Pass decoded Perl strings for Unicode input. Set
C<< eval => 1 >> to run code in a string pattern, or pass C<--eval>
when supplying the pattern on the command line.

    redebugger --structured --eval \
        '^(a)(?{ warn "matched the prefix\n" })b$' ab

Use string evaluation with patterns you trust. Code runs with your
permissions during the recorded match. The replay commands only
move through that recording.

=head1 Inspect regex code blocks in a running Perl program

Use the Perl debugger for a program that contains
C<(?{ ... })> or C<(??{ ... })>.

    perl -d script.pl

Step with C<s> or set a breakpoint on a statement in the block with
C<b LINE> and continue with C<c>. At the stop, C<rx> shows the pattern,
regnode, subject cursor and closed captures as they were when the
block entered. Regular Perl stepping and breakpoints remain available.
If a nested match stops in its own code block, C<rx> displays that
match until it returns or unwinds. This command is part of the Perl
debugger prompt. The terminal replay viewer works from recorded matches.

Use C<rxs> to continue to the next regex code block with a debuggable
statement. Breakpoints can stop you sooner. Once inside a block, use
ordinary Perl stepping, or use C<rxr> to continue out of the block.
The debugger reports its return or unwind and shows the saved regex
context at the next Perl statement stop.

=head1 Group calls

A pattern can call its own groups with C<(?&name)>, C<(?1)> or C<(?R)>,
and a grammar written that way spends the match several calls deep.
The viewer follows those calls. The step details gain an C<in> line
that names the open calls, outermost first, as in
C<< in address > mailbox > name_addr >>. At 120 columns or more the lower
rows of the third pane of the match view are headed C<Group calls>
with the depth, and list them one per line with the innermost marked.

The matcher does not report calls and returns as such. The viewer
reads them from the backtracking states: the matcher pushes an
C<EVAL_postponed_A> state on entering a called group and an
C<EVAL_postponed_B> state when the group has matched and its caller
carries on. A call is open while its A state has no B state above
it. Backtracking that pops the B state puts the matcher back inside
the group, and the call shows as open again. An unnamed group is
listed as C<group N>.


=cut
