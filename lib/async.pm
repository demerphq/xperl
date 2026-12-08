package async;

use v5.40;
use feature ();
use builtin ();
use warnings ();

our $VERSION = '0.01';

sub import {
    feature->import('async', 'defer', 'signatures');
    warnings->unimport('experimental::builtin');
    builtin->import('run', 'collect', 'cede');
    require XPerl::Task;
}

1;

=head1 NAME

async - enable the experimental async task prototype

=head1 SYNOPSIS

    use async;

    async sub answer () {
        await XPerl::Task->delay(0.01);
        return 42;
    }

    print run(answer()), "\n";

=head1 DESCRIPTION

Enables C<async sub>, C<await>, C<defer> blocks and signatures,
and imports the built-in C<run>, C<collect> and C<cede> functions. These
settings apply to the enclosing lexical scope, including disabling the
C<experimental::builtin> warning category. C<use xperl> enables these features
and supporting functions too.
This is a prototype. Start with L<perlasynctut> for a walkthrough or
L<perlasync> for the language and API reference. L<XPerl::Task> describes
the driver and its scheduling limits.

C<cede;> gives other ready tasks a turn without waiting for a timer or
another task. It accepts no arguments. A generator called from a task can
use C<cede> without yielding application values. C<yield> is reserved for
generator values, including an empty value list from C<yield;>.

=cut
