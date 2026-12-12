#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
}

use v5.42;
use feature 'class';
no warnings 'experimental::class';

# Required method - satisfied by class
{
    role Stringable {
        method to_string;
        method display { ">> " . $self->to_string . " <<" }
    }

    class Document :does(Stringable) {
        field $content :param;
        method to_string { "Doc($content)" }
    }

    my $d = Document->new(content => "hello");
    is($d->to_string, 'Doc(hello)',        'class satisfies required method');
    is($d->display,   '>> Doc(hello) <<',  'role method uses satisfied requirement');
}

# Required method - unsatisfied (class)
{
    ok(!eval q{
        use strict;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsToString {
            method to_string;
        }

        class NoToString :does(NeedsToString) {
            field $x :param;
        }
        1;
    }, 'unsatisfied required method croaks');
    like($@, qr/Method 'to_string' is required but not provided by/,
        'correct error for unsatisfied required method');
}

# Required method - unsatisfied roles do NOT croak (propagated)
{
    role NeedsName {
        method name;
    }

    role Greeting :does(NeedsName) {
        method greet { "Hello, " . $self->name }
    }

    ok(1, 'role composing role with required method does not croak');
    ok(Greeting->can('greet'), 'role has its own method');
}

# Transitive required method - propagated through role, unsatisfied at class
{
    ok(!eval q{
        use strict;
        use feature 'class';
        no warnings 'experimental::class';

        role Inner2 {
            method required_method;
        }

        role Outer2 :does(Inner2) {
            method other { "other" }
        }

        class BadClass :does(Outer2) {
            field $x :param;
        }
        1;
    }, 'transitive unsatisfied required method croaks');
    like($@, qr/Method 'required_method' is required but not provided by/,
        'correct error for transitive unsatisfied requirement');
}

# Transitive required method - satisfied by class
{
    role NeedsId {
        method id;
    }

    role Trackable :does(NeedsId) {
        method track { "tracking:" . $self->id }
    }

    class Item :does(Trackable) {
        field $id :param;
        method id { $id }
    }

    my $i = Item->new(id => 42);
    is($i->id,    42,            'class satisfies transitive requirement');
    is($i->track, 'tracking:42', 'intermediate role method uses satisfied requirement');
}

# One role satisfies another role's requirement
{
    role NeedsLabel {
        method label;
    }

    role HasLabel {
        field $label :param;
        method label { $label }
    }

    role NeedsAndUsesLabel :does(NeedsLabel) {
        method display_label { "[" . $self->label . "]" }
    }

    class Widget :does(NeedsAndUsesLabel) :does(HasLabel) {
        field $x :param;
    }

    my $w = Widget->new(x => 1, label => "OK");
    is($w->label,         'OK',   'requirement satisfied by another role');
    is($w->display_label, '[OK]', 'method using cross-role satisfied requirement');
}

# Multiple required methods
{
    role Serializable {
        method serialize;
        method deserialize;
    }

    # Satisfy both
    class Data :does(Serializable) {
        field $value :param;
        method serialize { "s:$value" }
        method deserialize { "d:$value" }
    }

    my $d = Data->new(value => "test");
    is($d->serialize,   's:test', 'first required method satisfied');
    is($d->deserialize, 'd:test', 'second required method satisfied');
}

# Multiple required methods - partial satisfaction fails
{
    ok(!eval q{
        use strict;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsBoth {
            method alpha;
            method beta;
        }

        class OnlyAlpha :does(NeedsBoth) {
            field $x :param;
            method alpha { "a" }
        }
        1;
    }, 'partially satisfied requirements croak');
    like($@, qr/Method 'beta' is required but not provided by/,
        'error names the unsatisfied method');
}

# Required method with :reader satisfying it
{
    role NeedsTitle {
        method title;
    }

    class Book :does(NeedsTitle) {
        field $title :param :reader;
    }

    my $b = Book->new(title => "Perl");
    is($b->title, 'Perl', ':reader satisfies required method');
}

# Deep transitive chain of requirements
{
    role Level3 {
        method deep;
    }

    role Level2 :does(Level3) {
        method mid { "mid:" . $self->deep }
    }

    role Level1 :does(Level2) {
        method top { "top:" . $self->mid }
    }

    class DeepClass :does(Level1) {
        field $x :param;
        method deep { "deep($x)" }
    }

    my $d = DeepClass->new(x => 7);
    is($d->deep, 'deep(7)',               'deeply required method satisfied');
    is($d->mid,  'mid:deep(7)',           'intermediate uses deep requirement');
    is($d->top,  'top:mid:deep(7)',       'top-level traverses full chain');
}

# A requirement is satisfied by whatever ordinary method resolution finds
# on the consuming class, with the class's own subs and @ISA in place.
# AUTOLOAD is not consulted, and a declaration without a body does not
# count.

{
    role NeedsSound {
        method sound;
        method speak { "says " . $self->sound }
    }

    class ModernAnimal {
        method sound { "moo" }
    }

    class ModernCow :isa(ModernAnimal) :does(NeedsSound) { }

    is(ModernCow->new->speak, 'says moo',
        'requirement satisfied by a method inherited from a modern parent');

    class PlainSubAnimal {
        sub sound { "baa" }
    }

    class Sheep :isa(PlainSubAnimal) :does(NeedsSound) { }

    is(Sheep->new->speak, 'says baa',
        'requirement satisfied by a plain sub inherited from a modern parent');
}

{
    my $ok = eval q{
        use v5.42;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsOwnSound {
            method sound;
            method speak { "says " . $self->sound }
        }

        class Duck :does(NeedsOwnSound) {
            sub sound { "quack" }
        }

        Duck->new->speak;
    };
    is($ok, 'says quack',
        'requirement satisfied by a plain sub in the class itself')
        or diag($@);
}

{
    package ConvAnimal {
        sub new { bless {}, shift }
        sub sound { "oink" }
    }

    my $ok = eval q{
        use v5.42;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsConvSound {
            method sound;
            method speak { "says " . $self->sound }
        }

        class Pig :isa(ConvAnimal) :does(NeedsConvSound) { }

        Pig->new->speak;
    };
    is($ok, 'says oink',
        'requirement satisfied by a sub from a conventional parent')
        or diag($@);
}

{
    class ModernRoot {
        method sound { "neigh" }
    }

    package ConvMiddle {
        BEGIN { our @ISA = ('ModernRoot') }
    }

    my $ok = eval q{
        use v5.42;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsDeepSound {
            method sound;
            method speak { "says " . $self->sound }
        }

        class Horse :isa(ConvMiddle) :does(NeedsDeepSound) { }

        Horse->new->speak;
    };
    is($ok, 'says neigh',
        'requirement satisfied through a conventional intermediate package')
        or diag($@);
}

# UNIVERSAL is part of method resolution, so its methods satisfy a
# requirement in every class.
{
    role NeedsCan {
        method can;
        method has_sound { $self->can('sound') ? 1 : 0 }
    }

    class NoOwnCan :does(NeedsCan) {
        method sound { "hiss" }
    }

    is(NoOwnCan->new->has_sound, 1,
        'requirement for can is satisfied through UNIVERSAL');
}

# Things that must not satisfy a requirement

{
    ok(!eval q{
        use v5.42;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsStubbed {
            method stubbed;
        }

        class Stubbed :does(NeedsStubbed) {
            sub stubbed;
        }
        1;
    }, 'a forward declaration without a body does not satisfy a requirement');
    like($@, qr/Method 'stubbed' is required but not provided by 'Stubbed'/,
        'forward declaration reports the missing method');
}

{
    ok(!eval q{
        use v5.42;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsShadowed {
            method shadowed;
        }

        class ShadowParent {
            sub shadowed { "parent" }
        }

        class ShadowChild :isa(ShadowParent) :does(NeedsShadowed) {
            sub shadowed;
        }
        1;
    }, 'a bodiless declaration hides an inherited sub, as in method calls');
    like($@, qr/Method 'shadowed' is required but not provided by 'ShadowChild'/,
        'bodiless declaration in front of an inherited sub reports it missing');
}

{
    ok(!eval q{
        use v5.42;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsAutoloaded {
            method autoloaded;
        }

        class Autoloader :does(NeedsAutoloaded) {
            sub AUTOLOAD { "autoloaded" }
        }
        1;
    }, 'AUTOLOAD does not satisfy a requirement');
    like($@, qr/Method 'autoloaded' is required but not provided by 'Autoloader'/,
        'AUTOLOAD-only class reports the missing method');
}

{
    ok(!eval q{
        use v5.42;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsLate {
            method late;
        }

        class LateSub :does(NeedsLate) { }

        sub LateSub::late { "too late" }
        1;
    }, 'a sub defined after the class block does not satisfy a requirement');
    like($@, qr/Method 'late' is required but not provided by 'LateSub'/,
        'sub defined after the class block reports the missing method');
}

{
    ok(!eval q{
        use v5.42;
        use feature 'class';
        no warnings 'experimental::class';

        role NeedsNothing {
            method absent;
        }

        class EmptyParent { }

        class Unprovided :isa(EmptyParent) :does(NeedsNothing) { }
        1;
    }, 'a requirement that nothing provides croaks');

    my $e = ${^ERROR_OBJ};
    ok($e && $e->has_diagnostic(
            'ERROR_OBJECT_COMPOSITION_METHOD_IMPLEMENTATION_REQUIRED',
            method => 'absent', class => 'Unprovided'),
        'missing requirement is reported with a structured diagnostic');
}

done_testing;
