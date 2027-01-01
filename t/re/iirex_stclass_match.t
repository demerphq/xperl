#!./perl

my $dir = -d 't' ? './t/re' : './re';
require "$dir/compiler.pl";
select_compiler(1);

# The trie matches the whole word. Both words also require 'a' at
# offset one, so the search can check it before entering the trie.
our %fixed_checks = (q{caf\xB6|na\xB6ve} => ['a', 1]);

require "$dir/stclass_match.pl";
