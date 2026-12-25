#!/usr/local/bin/perl

use Config;
use File::Basename qw(&basename &dirname);
use Cwd;

# List explicitly here the variables you want Configure to
# generate.  Metaconfig only looks for shell variables, so you
# have to mention them as if they were shell variables, not
# %Config entries.  Thus you write
#  $startperl
# to ensure Configure will look for $Config{startperl}.

# This forces PL files to create target in same directory as PL file.
# This is so that make depend always knows where to find PL derivatives.
my $origdir = cwd;
chdir dirname($0);
my $file = basename($0, '.PL');
$file .= '.com' if $^O eq 'VMS';

open OUT, ">", $file or die "Can't create $file: $!";

print "Extracting $file (with variable substitutions)\n";

# In this section, perl variables will be expanded during extraction.
# You can use $Config{...} to use Configure variables.

print OUT <<"!GROK!THIS!";
$Config{startperl}
    eval 'exec $Config{perlpath} -S \$0 \${1+"\$@"}'
	if 0; # ^ Run only under a shell
!GROK!THIS!

# In the following, perl variables are not expanded during extraction.

print OUT <<'!NO!SUBS!';

=head1 NAME

redebugger - step through a regex compile and match in the terminal

=head1 SYNOPSIS

B<redebugger> [B<--nurex>] [B<--ast>] [B<--structured>] [B<--utf8>]
[B<--eval>] [B<--line>] [B<--color>|B<--no-color>] [B<-->]
I<pattern> I<subject>

=head1 DESCRIPTION

B<redebugger> matches I<pattern> against I<subject> once, records what
the regex engine did, and replays the recording step by step in either
direction. Give the pattern without delimiters, with inline modifiers
such as C<(?i)> where it needs them.
It needs a perl that has C<fork>.

    redebugger '^(a|ab)c?$' ab
    redebugger --ast '^(a(?:b)c)(?:x{2}){3}$' abcxxxxxx

At a terminal it opens a full-screen view of the pattern, the compiled
program and the subject. With input from a pipe it reads one replay
command per line and prints each step.

=head1 OPTIONS

=over 4

=item B<--nurex>

Compile the pattern with the Nu-regex compiler.

=item B<--ast>

Start as the Nu-regex parser starts and step through the compile
before the match. Implies B<--nurex> and B<--structured>.

=item B<--structured>

Record the match through the engine's recorder, which adds match
attempts, capture history and search decisions to the replay.

=item B<--utf8>

Decode I<pattern> and I<subject> as UTF-8. They are byte strings
otherwise.

=item B<--eval>

Run code blocks in the pattern. Use it with patterns you trust.

=item B<--line>

Use the scrolling line view at a terminal.

=item B<--color>, B<--no-color>

Turn color on or off. The default follows C<NO_COLOR>.

=back

=head1 SEE ALSO

L<re::Debugger> describes the views and lists the replay commands.
L<perlre>, L<perldebug>.

=cut

use strict;
use warnings;
use re::Debugger;

re::Debugger::run();
!NO!SUBS!

close OUT or die "Can't close $file: $!";
chmod 0755, $file or die "Can't reset permissions for $file: $!\n";
exec("$Config{'eunicefix'} $file") if $Config{'eunicefix'} ne ':';
chdir $origdir;
