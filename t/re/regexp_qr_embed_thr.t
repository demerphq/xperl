#!./perl

my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(0);
chdir 't' if -d 't';
require './re/regexp_qr_embed_thr.pl';
