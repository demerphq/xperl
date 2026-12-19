#!./perl

my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(0);

require "$dir/opt.pl";
