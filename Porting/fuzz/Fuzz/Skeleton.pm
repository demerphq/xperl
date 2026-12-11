package Fuzz::Skeleton;

# The part of every test program which is the same whatever is being
# tested: recording the trace, naming exceptions, the invariant checks,
# and printing the result with a marker at the end. A plugin's text goes
# between the two halves and calls the subs defined here.

use xperl;

# Each part is included when the program, or a part already included,
# matches the pattern it is filed under.
my @PARTS = (
    [ qr/^/ => <<'PART' ],
use xperl;

# The trace is the result of the program. Every event names the actor it
# happened in, and values are written without addresses, so that two runs
# can be compared line by line.
my (@TRACE, @BAD);
my $FUEL = 4000;
our ($L1, $L2, $L3) = ('init') x 3;

sub fmt ($value) {
    return 'undef' unless defined $value;
    my $type = ref $value or return length $value ? "$value" : "''";
    return "Obj($value->{tag})" if $type eq 'Obj';
    return '[' . join(',', map { fmt($_) } @$value) . ']' if $type eq 'ARRAY';
    return '{' . join(',', map { "$_=" . fmt($value->{$_}) } sort keys %$value) . '}' if $type eq 'HASH';
    return "<$type>";
}

sub finish ($marker) {
    print "== trace\n", map({ "$_\n" } @TRACE), "== invariants\n", map({ "BAD $_\n" } @BAD), "== $marker\n";
    return;
}

# No signature: a call which arrives with too few arguments is the fault
# being looked for, and must not become an exception which the program
# under test goes on to catch.
sub T {
    my ($actor, $event, @values) = @_;

    # Every call is written with a name for its actor and a word for its
    # event. If either is missing or is one of the values, the list the
    # call was given is not the list which was written.
    bad('a recording call was given (' . join(', ', map { fmt($_) } @_) . '), which does not start with an actor and an event')
        unless defined $actor && defined $event && !ref $actor && !ref $event
            && length $actor && $event =~ /\A[A-Za-z][\w-]*(?: [0-9]+)?\z/;

    push @TRACE, join ' ', fmt($actor) . '|' . fmt($event), map { fmt($_) } @values;

    # A program which runs away says so and stops, from wherever it is.
    if (--$FUEL < 0) {
        finish('FUEL');
        STDOUT->flush;
        require POSIX;
        POSIX::_exit(0);
    }
    return;
}

sub bad ($text) { push @BAD, $text; return }

# The name of an exception: its text if the program threw it, and
# otherwise its diagnostic codes, which do not change with the wording.
sub XO ($exception = ${^ERROR_OBJ}) {
    return 'none' unless defined $exception;
    return 'ref:' . ref $exception unless builtin::blessed($exception) && $exception->can('diagnostics');

    my $found = $exception->diagnostics;
    my @codes = map { $_->code } ref $found eq 'ARRAY' ? @$found : $found;
    return join '+', @codes unless "@codes" eq 'ERROR_USER_TEXT';

    my ($line) = "$exception" =~ /\A([^\n]*)/;
    return 'text:' . $line =~ tr/ /_/r;
}
PART
    [ qr/\bchk\(/ => <<'PART' ],

# Values which sat on the stack on either side of an expression for as
# long as it took to evaluate.
sub chk ($id, @list) {
    my ($first, $last) = (shift @list, pop @list);
    bad("sentinel $id: the values around an expression were disturbed")
        unless defined $first && defined $last && $first eq 'before' && $last eq 'after';
    return @list;
}
PART
    [ qr/\bnum\(/ => <<'PART' ],

sub num ($value) { return defined $value && !ref $value && $value =~ /\A[0-9]+\z/ ? $value : 0 }
PART
    [ qr/\bck_same\(/ => <<'PART' ],

# A value the program can work out for itself, against the one it was
# given. Lists are compared as they would be written in the trace.
sub ck_same ($what, $got, $want) {
    my ($had, $expected) = (fmt($got), fmt($want));
    bad("$what: got $had where $expected was expected") unless $had eq $expected;
    return;
}
PART
    [ qr/\brecorded\(/ => <<'PART' ],

# How many of the events recorded so far match a pattern. A program can
# write a value where nothing should ever receive it, and ask at its end
# whether anything did.
sub recorded ($pattern) { return scalar grep { $_ =~ $pattern } @TRACE }
PART
    [ qr/\bck_local\(/ => <<'PART' ],

sub ck_local ($actor, $name, $got, $want) {
    bad("$actor: \$$name is " . fmt($got) . " inside the scope which set it to $want") unless defined $got && $got eq $want;
    return;
}
PART
    [ qr/\bck_topic\(/ => <<'PART' ],

sub ck_topic ($actor) {
    bad("$actor: \$_ is " . fmt($_) . ' in a body which set its own') unless defined $_ && $_ eq "topic-$actor";
    return;
}
PART
    [ qr/\bck_err\(/ => <<'PART' ],

sub ck_err ($actor, $want) {
    bad("$actor: \$\@ was changed by a call which returned") unless $@ eq $want;
    return;
}
PART
    [ qr/\bObj->new\b/ => <<'PART' ],

# Objects which count their own destruction. Each must be destroyed once,
# and all of them by the time the program has let go of everything.
package Obj {
    my ($made, %tag, %gone) = (0);
    sub new ($class, $tag) {
        $tag{ ++$made } = $tag;
        return bless { tag => $tag, serial => $made }, $class;
    }
    sub DESTROY ($self) { ++$gone{ $self->{serial} }; return }
    sub audit () {
        for my $serial (1 .. $made) {
            my $times = $gone{$serial} // 0;
            main::bad("Obj($tag{$serial}) was never destroyed") if $times == 0;
            main::bad("Obj($tag{$serial}) was destroyed $times times") if $times > 1;
        }
        return;
    }
}

package main;
PART
);

# What runs after the plugin's text: the checks which can only be made
# once the program has finished, and the result.
my $LOCALS_RESTORED = <<'END';

for my $name (qw(L1 L2 L3)) {
    no strict 'refs';
    bad("main: \$$name was left as " . fmt(${"main::$name"})) unless ${"main::$name"} eq 'init';
}
END

# The parts of a list of [PATTERN, TEXT] pairs which TEXT needs, joined in
# the order of the list. A part can need another, so the search goes round
# until nothing is added. Plugins keep helpers of their own in such a list
# and select from it in the same way.
sub select_parts ($parts, $text) {
    my @include = (0) x @$parts;
    my $seen = $text;

    my $added = 1;
    while ($added) {
        $added = 0;
        for my $index (0 .. $#$parts) {
            next if $include[$index] || $seen !~ $parts->[$index][0];
            $include[$index] = $added = 1;
            $seen .= $parts->[$index][1];
        }
    }
    return join '', map { $parts->[$_][1] } grep { $include[$_] } 0 .. $#$parts;
}

# A whole program: comment lines, the helpers the text uses, the plugin's
# text, and the ending.
sub wrap ($text, @header) {
    my $helpers = select_parts(\@PARTS, $text);
    my $ending = $LOCALS_RESTORED;
    $ending .= "Obj::audit();\n" if $helpers =~ /^package Obj /m;
    $ending .= "finish('END');\n";

    return join '', map({ "# $_\n" } @header), "\n", $helpers, "\n", $text, $ending;
}

1;
