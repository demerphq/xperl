#!./perl

my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(1);
chdir 't' if -d 't';
local $::thread_test_file = './re/pat_rt_report.t';
require './thread_it.pl';
