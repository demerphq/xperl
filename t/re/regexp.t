#!./perl

# The qr, thread and other variants load this file with their own
# settings. Leave their choice of interpreter intact.
my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(0) unless caller;

require "$dir/regexp.pl";
