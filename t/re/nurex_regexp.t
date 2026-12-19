#!./perl

my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(1);

require "$dir/regexp.pl";
