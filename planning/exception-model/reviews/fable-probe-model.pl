# Probe for the exception proposal review: facts claimed in sections 2 and 3.
# Run from the probe build:  ./perl -Ilib THIS_FILE
use v5.36;
use xperl;
use Scalar::Util qw(blessed refaddr);

sub codes ($e) { join ', ', map { $_->code . "/" . $_->severity } @{ $e->contents } }

sub section ($title) { say "\n== $title" }

section 'method sets (2.1)';
for my $class (qw(XPerl::DiagGroup XPerl::Exception XPerl::Diagnostic XPerl::Diagnostic::Catalog)) {
    eval "require $class; 1";
    no strict 'refs';
    my @subs = sort grep { defined &{"${class}::$_"} && !/^\(/ } keys %{"${class}::"};
    say "$class: @subs";
}

section 'die text, die object (2.3)';
eval { die "text\n" };
say 'text: ', codes(${^ERROR_OBJ}), ' $@ is ', ref($@) || 'string';
eval { die bless {}, 'My::Err' };
say 'object: ', codes(${^ERROR_OBJ}), ' $@ is ', ref $@;

section 'BEGIN failure in a string eval: roots';
eval q{ BEGIN { die "boom\n" } 1 };
say codes(${^ERROR_OBJ});
eval q{ BEGIN { die bless {}, 'My::Err' } 1 };
say codes(${^ERROR_OBJ}), ' $@ is ', ref($@) || 'string';

section 'require Missing::Module';
eval { require Missing::Module::Fable };
say codes(${^ERROR_OBJ});
say join ' ', map { ref } @{ ${^ERROR_OBJ}->contents };

section 'require of a file that dies with an object at run time';
{
    require File::Temp;
    my ($fh, $file) = File::Temp::tempfile(SUFFIX => '.pl', UNLINK => 1);
    print $fh "die bless {}, 'My::Err';\n1;\n";
    close $fh;
    eval { require $file };
    say codes(${^ERROR_OBJ}), ' $@ is ', ref($@) || 'string';
    say 'params: ', join ' | ', map { ref($_) ? ref($_) : $_ } ${^ERROR_OBJ}->contents->[0]->params->@*;
}

section 'die $exception appends a root to the same object (3.8)';
eval { die "first\n" };
my $e = ${^ERROR_OBJ};
my $before = refaddr $e;
my $die_hook = 0;
{
    local $SIG{__DIE__} = sub { $die_hook++ };
    eval { die $e };
}
say 'same object: ', (refaddr(${^ERROR_OBJ}) == $before ? 'yes' : 'no'),
    '; roots: ', codes($e), "; __DIE__ ran $die_hook time(s)";

section 'die $e in one-variable catch after die $obj (3.8)';
{
    my $obj = bless {}, 'My::Err';
    my ($inner, $outer);
    eval {
        try { die $obj } catch ($v) { $inner = ${^ERROR_OBJ}; die $v }
    };
    $outer = ${^ERROR_OBJ};
    say 'new exception: ', (refaddr($inner) != refaddr($outer) ? 'yes' : 'no'),
        '; roots: ', codes($outer);
}

section 'does on a diagnostic (3.1)';
{
    eval { die "x\n" };
    my ($d) = @{ ${^ERROR_OBJ}->contents };
    say 'class: ', ref $d;
    role Fable::Probe::Role { }
    say 'does before @ISA push: ', ($d does Fable::Probe::Role) ? 1 : 0;
    {
        no strict 'refs';
        push @{ ref($d) . '::ISA' }, 'Fable::Probe::Role';
    }
    say 'after push: isa=', ($d isa Fable::Probe::Role ? 1 : 0),
        ' does=', ($d does Fable::Probe::Role ? 1 : 0),
        ' DOES=', ($d->DOES('Fable::Probe::Role') ? 1 : 0);
    no strict 'refs';
    pop @{ ref($d) . '::ISA' };
}

section 'label on try (6.6)';
eval q{ L: try { die "x\n" } catch ($e) { last L } 1 } or print "died: $@";
{
    my $n = 0;
    CATCH: {
        try { die "x\n" } catch ($e) { last CATCH; }
        $n++;
    }
    say "labelled bare block idiom: statements after try skipped = ", $n ? 'no' : 'yes';
}

section 'value of try/catch as the last statement';
{
    my $r = do { try { die "x\n" } catch ($e) { 42 } };
    say 'do { try/catch } value: ', $r // 'undef';
    my $s = sub { try { die "x\n" } catch ($e) { 43 } }->();
    say 'sub value: ', $s // 'undef';
}

section 'exception overloads bool';
eval { die "x\n" };
say 'overloads: ', join ' ', grep { overload::Method(${^ERROR_OBJ}, $_) } qw("" bool == eq);
my $a1 = ${^ERROR_OBJ}; eval { die "x\n" }; my $a2 = ${^ERROR_OBJ};
say 'two different exceptions compare == : ', ($a1 == $a2 ? 'true' : 'false');

section 'die $diagnostic (E19)';
{
    eval { die "x\n" };
    my ($d) = @{ ${^ERROR_OBJ}->contents };
    eval { die $d };
    say codes(${^ERROR_OBJ}), ' $@ is ', ref $@;
}

section 'die inside a catch body (3.9)';
eval { try { die "first\n" } catch ($e) { die "second\n" } };
say codes(${^ERROR_OBJ});
