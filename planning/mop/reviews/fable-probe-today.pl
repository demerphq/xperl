# Probe for the MOP plan review: the "What exists today" claims.
# Run from the probe build:  ./perl -Ilib THIS_FILE
use v5.36;
use xperl;
use B ();
use Sub::Util qw(subname);
use mro ();

sub section ($title) { say "\n== $title" }
sub keys_of ($pkg) { no strict 'refs'; join ' ', sort keys %{"${pkg}::"} }
sub entry ($pkg, $name) {
    no strict 'refs';
    my $e = ${"${pkg}::"}{$name};
    return !defined $e ? 'none' : ref(\$e) eq 'GLOB' ? 'glob' : ref $e ? 'ref:' . ref $e : "scalar:$e";
}

role Named {
    field $name :param :reader;
    method greet { "hi $name" }
    method speak;
}
class Animal {
    field $legs :param = 4;
    ADJUST { 1 }
    method legs { $legs }
}
class Dog :isa(Animal) :does(Named) {
    field $breed :param //= 'mutt';
    method speak ($loud = 0) { 'woof' }
    async method fetch ($what) { $what }
}

section 'stash of a class';
say 'Dog: ', keys_of('Dog');
say 'Named: ', keys_of('Named');
say 'new is CONSTRUCT: ', (\&Dog::new == \&Dog::CONSTRUCT ? 'same CV' : 'different'),
    '; subname(new) = ', subname(\&Dog::new);
say 'composed method name: ', subname(\&Dog::greet), '; reader: ', subname(\&Dog::name);
say 'reader is XS: ', (B::svref_2object(\&Dog::name)->XSUB ? 'yes' : 'no');
say 'generated does: ', subname(\&Dog::does);

section 'required method';
say 'Named->can(speak): ', (Named->can('speak') ? 'true' : 'false');
eval { Named->can('speak')->() }; print "calling it: $@";

section 'builtins';
say 'is_class_object(Dog->new): ', (builtin::is_class_object(Dog->new(name => 'x')) ? 1 : 0);
say 'package_does(Dog, Named): ', (builtin::package_does('Dog', 'Named') ? 1 : 0);
eval { die "x\n" };
say 'is_class_object(diagnostic): ', (builtin::is_class_object(${^ERROR_OBJ}->contents->[0]) ? 1 : 0);

section 'method cache entries';
{
    package Par { sub hello { 1 } sub new { bless {}, shift } }
    package Kid { our @ISA = ('Par') }
    say 'before: ', main::keys_of('Kid');
    Kid->can('hello'); Kid->new;
    say 'after can and new: ', main::keys_of('Kid');
    Kid->nosuch if 0;
    eval { Kid->nosuch };
    say 'after a failed call: ', main::keys_of('Kid');
}

section 'compact stash entries';
{
    package K { use constant PI => 3; use constant LIST => (1, 2); sub later; }
    say 'PI: ', main::entry('K', 'PI'), '; LIST: ', main::entry('K', 'LIST'), '; later: ', main::entry('K', 'later');
    # No literal \&K::PI here: compiling one would upgrade the entry early.
    my $pi = K->can('PI');
    say 'PI after can: ', main::entry('K', 'PI'), '; subname: ', Sub::Util::subname($pi);
    my $ghost = do { no strict 'refs'; \&{"No::Such::Pkg::f"} };
    say '\\&No::Such::Pkg::f creates a stash: ', (exists $No::Such::{'Pkg::'} ? 'yes' : 'no');
}

section 'isarev';
{
    @Ghost::Kid::ISA = ('Ghost::Parent');
    no strict 'refs';
    say 'Ghost::Parent stash exists: ', (exists $main::{'Ghost::'} && exists $Ghost::{'Parent::'} ? 'yes' : 'no');
    say 'isarev: ', join ' ', @{ mro::get_isarev('Ghost::Parent') };
    @Ghost::Kid::ISA = ();
    say 'after clearing: ', join ' ', @{ mro::get_isarev('Ghost::Parent') };
    @G::A::ISA = ('G::Top'); @G::B::ISA = ('G::A');
    say 'descendants of G::Top: ', join ' ', sort @{ mro::get_isarev('G::Top') };
    say 'UNIVERSAL isarev: ', scalar @{ mro::get_isarev('UNIVERSAL') };
}

section 'bless creates a stash';
{
    my $o = bless {}, 'Fresh::Pkg';
    say 'Fresh::Pkg keys: [', keys_of('Fresh::Pkg'), ']';
}

section 'overload entries';
{
    package Ov { use overload '+' => sub { 1 }, '""' => sub { 'x' }; }
    say main::keys_of('Ov');
}

section 'multisub and async';
multi sub area (['circle', $r])             { 3 * $r ** 2 }
multi sub area (['rect', $w, $h] if $w > 0) { $w * $h }
multi sub area ($other)                     { die "unknown shape" }
async sub fetcher ($url, :$retries = 3) { $url }
sub plain ($self, $width, $height = $width, :$unit = 'px', %rest) { 1 }
for my $name (qw(area fetcher plain)) {
    my $cv = B::svref_2object(\&{"main::$name"});
    my $start = $cv->XSUB ? undef : $cv->START;
    printf "%-8s xsub=%s line=%s B methods: %s\n", $name, ($cv->XSUB ? 1 : 0),
        ($start && $start->can('line') ? $start->line : 'n/a'),
        join ' ', grep { $cv->can($_) } qw(MULTISUB_SCOPES ASYNC_BODY aux_list);
}
say 'area defined at line ', __LINE__ - 14, ' to ', __LINE__ - 12;
eval q{ multi sub area ($late) { 1 } 1 } or print "late clause: $@";

section 'lexical import';
say 'refaddr in main stash: ', (exists $main::{refaddr} ? 'yes' : 'no');

section 'B::Deparse of named parameters';
require B::Deparse;
say B::Deparse->new->coderef2text(\&plain) =~ s/\n\s*/ /gr;
