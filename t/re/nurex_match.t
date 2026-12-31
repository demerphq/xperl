#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl('miniperl always uses the core engine');
}

use strict;
use warnings;

{
    local $ENV{PERL_NUREX} = 1;
    my $at_limit = 'x' . ('a' x 254) . 'b';
    my $past_limit = 'x' . ('a' x 255) . 'b';
    is(runperl(prog => q{
        my $rx = qr/(?i:[s]s)ab|\N{U+61}/;
        my $s = qq{\N{U+DF}ab};
        utf8::downgrade($s);
        for (0, 1) {
            utf8::upgrade($s) if $_;
            print qq{$-[0]..$+[0] } if $s =~ $rx;
        }
    }, stderr => 1), ($ENV{PERL_FOLD_II} // '') eq '1' ? '1..2 1..2 ' : '0..3 0..3 ',
       'a Unicode name in a later arm keeps the folding mode of the earlier arm');

    is(runperl(prog => q{
        print q{a} if q{a} =~ /(?i)a|(?:b)/;
        print q{B} if q{B} =~ /(?i)a|(?:b)/;
        print q{C} if q{C} =~ /(?i)(?:ab|(?:(?:c)))/;
        print q{AB} if q{AB} =~ /(?i)\A(?:(?:a)|b)+\z/;
    }, stderr => 1), q{aBCAB},
       q{a folded letter in a nested trie arm remains a word});

    my @cases = (
        [q{(?:a\Kb)+#|.}, [ab => '0..1'], ['ab#' => '1..3']],
        [q{(?:a\Kb)+?#|.}, [ab => '0..1'], ['ab#' => '1..3']],
        [q{(?:,\K)?^}, ["," => "0..0"]],
        [q{.X(.+)+X}, ['bbbbXcX'.('a' x 18) => '3..7 c:5..6']],
        [q{^.*(x(a|bc)*y){2,3}}, [xayxay => '0..6 xay:3..6 a:4..5']],
        [q{^.*?(x(a|bc)*y){2,3}Z},
         [xayxayxayxayZ => '0..13 xay:9..12 a:10..11']],
        [q{^(a+)([ab]+)*(\g{1}|cccc)[az]$},
         [aaabbbaa => '0..8 a:0..1 aabbb:1..6 a:6..7']],
        [q{(?i:.[b].)}, [aBc => '0..3'], [acb => 'miss']],
        [q{(?i:[^a-z])}, [AB => 'miss'], [a0 => '1..2']],
        [q{^([\w:]+::)?(\w+)$},
         [Foo => '0..3 - Foo:0..3'], [A_B => '0..3 - A_B:0..3']],
        [q{^[01[:alpha:]]+\z}, [aB1 => '0..3'], [aB2 => 'miss']],
        [q{^_?[^\W_0-9]\w*\z}, [_a1 => '0..3'], [__ => 'miss'], [123 => 'miss']],
        [q{[.\s]+}, ['a.b' => '1..2'], [abc => 'miss']],
        [q{^([[:alpha:]]+)([[:digit:]]+)$},
         [ab12 => '0..4 ab:0..2 12:2..4'], [a1b => 'miss']],
        [q{^[^[:digit:]]+\z}, [abc => '0..3'], [b2 => 'miss']],
        [q{[\w]+[\d]}, [a1 => '0..2'], [ab => 'miss']],
        [q{[^\W]+}, [abc => '0..3']],
        [q{[[:^ascii:]]}, [abc => 'miss']],
        [q{[a][b][d]}, [abd => '0..3'], [acd => 'miss']],
        [q{[a-zA-Z_][a-zA-Z0-9_]*}, ['1Z_9' => '1..4'], [123 => 'miss']],
        [q{([aA])\1}, [AA => '0..2 A:0..1'], [aA => 'miss']],
        [q{(?|([a-c])|([^abc]))\1}, [zz => '0..2 z:0..1'], [bb => '0..2 b:0..1']],
        [q{\A-?[0-9]+(?:\.[0-9]*)?(?:[eE][-+]?[0-9]+)?\z},
         ['1e3' => '0..3'], ['2E' => 'miss']],
        [q{(?:a[01]needle|b(\d)needle)},
         [a0needle => '0..8 -'], [b2needle => '0..8 2:1..2'], [bxneedle => 'miss']],
        [q{^(?|(\d+)|(\w+))\1$}, [1212 => '0..4 12:0..2'], [abab => '0..4 ab:0..2']],
        [q{(?<=\d)\D}, ['1a' => '1..2'], [ab => 'miss']],
        [q{\N{2}c}, [abc => '0..3'], [ac => 'miss']],
        [q{(?i:(a))\1}, [Aa => 'miss'], [AA => '0..2 A:0..1']],
        [q{(?i)(a)\1}, [Aa => '0..2 A:0..1']],
        [q{(?<x>a)(?i:\k<x>)}, [aA => '0..2 a:0..1 x=a x=[a]']],
        [q{(?i:(?|(?<x>a)|(?<y>b))\1)},
         [Bb => '0..2 B:0..1 x=B y=B x=[B] y=[B]']],
        [q{(?i)a(?-i)b}, [Ab => '0..2'], [AB => 'miss']],
        [q{(?i:(?^:a)b)}, [aB => '0..2'], [AB => 'miss']],
        [q{(A(A|B(*ACCEPT)|C)D)(E)},
         [AB => '0..2 AB:0..2 B:1..2 -'], [ACDE => '0..4 ACD:0..3 C:1..2 E:3..4']],
        [q{(?|(?<x>a)|(?<y>b(*ACCEPT)c))(d)},
         [b => '0..1 b:0..1 - x=b y=b x=[b] y=[b]'],
         [ad => '0..2 a:0..1 d:1..2 x=a y=a x=[a] y=[a]']],
        [q{(?:(a(*SKIP)b)){0}(?:(?1)|ac)}, [ac => 'miss'], [ab => '0..2 -']],
        [q{(?<=a(*ACCEPT)b)c}, [ac => '1..2'], [abc => 'miss'], [bc => 'miss']],
        [q{a(*F)|b}, [ab => '1..2']],
        [q{a(*COMMIT)b|c}, [ac => 'miss']],
        [q{a(*PRUNE)b|c}, [ac => '1..2']],
        [q{a(*THEN)b|(?=a)ac}, [ac => '0..2']],
        [q{^(?|(a)|(b))\1$}, [bb => '0..2 b:0..1'], [abb => 'miss']],
        [q{\A(?<x>a+)\k<x>\z},
         [aaaa => '0..4 aa:0..2 x=aa x=[aa]'], [aaa => 'miss']],
        [q{(?<=^)a(?=$)}, [a => '0..1'], [aa => 'miss']],
        [q{(?(?=\b)(a)|(b))}, [xb => '1..2 - b:1..2'], [a => '0..1 a:0..1 -']],
        [q{(?n:(a)(?-n:(b)))(c)}, [abc => '0..3 b:1..2 c:2..3']],
        [q{(?n)(a)(?<x>b)(c)}, [abc => '0..3 b:1..2 x=b x=[b]']],
        [q{(?n:(?^:(a))(b))(c)}, [abc => '0..3 a:0..1 c:2..3']],
        [q{(?:(?n)(a)|(b))(c)}, [ac => '0..2 c:1..2'], [bc => '0..2 c:1..2']],
        [q{(?n:(?|(a)(?<x>b)|(?<y>c)))(d)},
         [abd => '0..3 b:1..2 d:2..3 x=b y=b x=[b] y=[b]'],
         [cd => '0..2 c:0..1 d:1..2 x=c y=c x=[c] y=[c]']],
        [q{(?x) (a) \1}, [aa => '0..2 a:0..1'], [ab => 'miss']],
        [q{(?x: ab + )c}, [abbc => '0..4'], [abac => 'miss']],
        [q{a(?#comment)+b}, [aaab => '0..4']],
        [q{(?x: a (?-x: ) b )}, [ab => 'miss']],
        [q{abc|}, [abc => '0..3'], [xyz => '0..0']],
        [q{(?|()a|(b))}, [a => '0..1 :0..0'], [b => '0..1 b:0..1']],
        [q{((?:a)(b))(c)},
         [xxabcxx => '2..5 ab:2..4 b:3..4 c:4..5']],
        [q{(?|(a)|(b))\1},
         [aa => '0..2 a:0..1'], [bb => '0..2 b:0..1'],
         [ab => 'miss'], [ba => 'miss']],
        [q{(?|(a)|(b))\g{-1}},
         [aa => '0..2 a:0..1'], [bb => '0..2 b:0..1'],
         [ab => 'miss'], [ba => 'miss']],
        [q{(?|(a)|(b)(c))(d)\g{1}\g{3}},
         [bcdbd => '0..5 b:0..1 c:1..2 d:2..3'],
         [adad => '0..4 a:0..1 - d:1..2'], [adbd => 'miss']],
        [q{(?|(a)|(?|(b)|(c)(d))(e))(f)\1\g{-1}},
         [cdefcf => '0..6 c:0..1 d:1..2 e:2..3 f:3..4'],
         [befbf => '0..5 b:0..1 - e:1..2 f:2..3'],
         [afaf => '0..4 a:0..1 - - f:1..2'], [cdefbf => 'miss']],
        [q{(?|(a)\g{-1}|(b)(c)\g{-1})},
         [aa => '0..2 a:0..1 -'], [bcc => '0..3 b:0..1 c:1..2'],
         [bcb => 'miss']],
        [q{(?|(a)(b)x|(a)b)(c)},
         [abxc => '0..4 a:0..1 b:1..2 c:3..4'],
         [abc => '0..3 a:0..1 - c:2..3']],
        [q{(?|(a)(b)x|(a)b)\2},
         [abxb => '0..4 a:0..1 b:1..2'], [abb => 'miss']],
        [q{\g{2}(a)(b)}, [ab => 'miss'], [bab => 'miss']],
        [q{(?|(?<x>a)|(?|(?<x>b)|(?<y>c)))\k<x>},
         [aa => '0..2 a:0..1 x=a y=a x=[a] y=[a]'],
         [bb => '0..2 b:0..1 x=b y=b x=[b] y=[b]'],
         [cc => '0..2 c:0..1 x=c y=c x=[c] y=[c]'], [ab => 'miss']],
        [q{(?|(?<x>a)|(?|(?<x>b)|(?<y>c)))\k<y>},
         [cc => '0..2 c:0..1 x=c y=c x=[c] y=[c]'],
         [aa => '0..2 a:0..1 x=a y=a x=[a] y=[a]'],
         [bb => '0..2 b:0..1 x=b y=b x=[b] y=[b]']],
        [q{(?:(?<x>a)|(?:(?<x>b)|(?<y>c)))\k<x>},
         [aa => '0..2 a:0..1 - - x=a x=[a,-] y=[-]'],
         [bb => '0..2 - b:0..1 - x=b x=[-,b] y=[-]'],
         [cc => 'miss'], [ab => 'miss']],
        [q{(?:(?<x>a)|(?:(?<x>b)|(?<y>c)))\k<y>},
         [cc => '0..2 - - c:0..1 y=c x=[-,-] y=[c]'],
         [aa => 'miss'], [bb => 'miss']],
        [q{(?<x>a(?<x>b))\k<x>},
         [abab => '0..4 ab:0..2 b:1..2 x=ab x=[ab,b]'], [abb => 'miss']],
        [q{(?<x>a(?<y>b))\k<y>},
         [abb => '0..3 ab:0..2 b:1..2 x=ab y=b x=[ab] y=[b]']],
        [q{(?:\k<x>b|(?<x>a)){2}},
         [aab => '0..3 a:0..1 x=a x=[a]'], [ab => 'miss']],
        [q{(?|(a)|(b))(?(1)c|d)},
         [ac => '0..2 a:0..1'], [bc => '0..2 b:0..1'],
         [ad => 'miss'], [bd => 'miss']],
        [q{(?|(a)|(b)(c))(d)(?(3)e|f)},
         [ade => '0..3 a:0..1 - d:1..2'],
         [bcde => '0..4 b:0..1 c:1..2 d:2..3'],
         [adf => 'miss'], [bcdf => 'miss']],
        [q{(?|(a)(b)|(a)b)(?(2)c|d)},
         [abc => '0..3 a:0..1 b:1..2'], [abd => '0..3 a:0..1 -']],
        [q{(?|(?<x>a)|(?|(?<x>b)|(?<y>c)))(?(<x>)d|e)},
         [ad => '0..2 a:0..1 x=a y=a x=[a] y=[a]'],
         [bd => '0..2 b:0..1 x=b y=b x=[b] y=[b]'],
         [ce => 'miss'],
         [cd => '0..2 c:0..1 x=c y=c x=[c] y=[c]'], [ae => 'miss']],
        [q{(?|(?<x>a)|(?<y>b))(?(<x>)c|(?(<y>)d|e))},
         [ac => '0..2 a:0..1 x=a y=a x=[a] y=[a]'],
         [bd => 'miss'],
         [ad => 'miss'], [bc => '0..2 b:0..1 x=b y=b x=[b] y=[b]']],
        [q{(?|(?<x>a)(?<y>b)x|(?<x>a)b)(?(<y>)c|d)},
         [abxc => '0..4 a:0..1 b:1..2 x=a y=b x=[a] y=[b]'],
         [abd => '0..3 a:0..1 - x=a x=[a] y=[-]'], [abc => 'miss']],
        [q{(?:(a)|b)(?(1)|c)d},
         [ad => '0..2 a:0..1'], [bcd => '0..3 -'],
         [acd => 'miss'], [bd => 'miss']],
        [q{(?:(a)|b)(?(1)c|)d},
         [acd => '0..3 a:0..1'], [bd => '0..2 -'],
         [ad => 'miss'], [bcd => 'miss']],
        [q{(?:(a)|b)(?(1)c)d},
         [acd => '0..3 a:0..1'], [bd => '0..2 -'],
         [ad => 'miss'], [bcd => 'miss']],
        [q{a(?R)b|ab}, [aaabbb => '0..6'], [ba => 'miss']],
        [q{a(?0)b|ab}, [aabb => '0..4'], [ba => 'miss']],
        [q{(?+2)(?|(a)|(b))(c)}, [cac => '0..3 a:1..2 c:2..3'], [bac => 'miss']],
        [q{(?+1)(a)},
         [aa => '0..2 a:1..2'], [ab => 'miss'], [ba => 'miss']],
        [q{(?&x)(?<x>a)},
         [aa => '0..2 a:1..2 x=a x=[a]'], [ab => 'miss']],
        [q{(?|(a)|(b))(?1)},
         [aa => '0..2 a:0..1'], [ba => '0..2 b:0..1'],
         [ab => 'miss'], [bb => 'miss']],
        [q{(?|(a)|(b))(?-1)},
         [aa => '0..2 a:0..1'], [ba => '0..2 b:0..1'],
         [ab => 'miss'], [bb => 'miss']],
        [q{(?|(?<x>a)|(?<x>b))(?&x)},
         [aa => '0..2 a:0..1 x=a x=[a]'],
         [ba => '0..2 b:0..1 x=b x=[b]'],
         [ab => 'miss'], [bb => 'miss']],
        [q{(?<x>(a|b))(?&x)\2},
         [aba => '0..3 a:0..1 a:0..1 x=a x=[a]'],
         [bab => '0..3 b:0..1 b:0..1 x=b x=[b]'],
         [abb => 'miss']],
        [q{(?<x>a|ab)c(?&x)d},
         [acabd => '0..5 a:0..1 x=a x=[a]'], [acabc => 'miss']],
        [q{(?<r>a(?&r)b|(c))},
         [aacbb => '0..5 aacbb:0..5 - r=aacbb r=[aacbb]'],
         [c => '0..1 c:0..1 c:0..1 r=c r=[c]'], [aabb => 'miss']],
        [q{(?<outer>(?&x))(?(DEFINE)(?<x>a))},
         [a => '0..1 a:0..1 - outer=a outer=[a] x=[-]'], [b => 'miss']],
        [q{(?(DEFINE)(?<x>(?&y)c)(?<y>b))(?&x)},
         [bc => '0..2 - - x=[-] y=[-]'], [cb => 'miss']],
        [q{(?1)(?(DEFINE)(?|(a)|(b)))},
         [a => '0..1 -'], [b => 'miss']],
        [q{(?<r>(?(R)b|a(?&r)c))},
         [abc => '0..3 abc:0..3 r=abc r=[abc]'], [b => 'miss']],
        [q{a(?(R0)b|(?0))c},
         [aabcc => '0..5'], [abc => 'miss']],
        [q{(?<r>(?(R0)x|(?(R)b|a(?&r)c)))},
         [abc => '0..3 abc:0..3 r=abc r=[abc]'], [axc => 'miss']],
        [q{(?1)((?(R1)a|b))},
         [ab => '0..2 b:1..2'], [ba => 'miss']],
        [q{(?|(a)|(b(?(R2)c|d)))(?-1)},
         [aa => '0..2 a:0..1'], [bda => '0..3 bd:0..2'],
         [abd => 'miss'], [bdbc => 'miss'], [abc => 'miss']],
        [q{(?(DEFINE)(?<a>(?&b))(?<b>(?(R1)x|(?(R2)y|z))))(?&a)},
         [y => '0..1 - - a=[-] b=[-]'], [x => 'miss'], [z => 'miss']],
        [q{(?&x)(?<x>(?(R&x)a|b))},
         [ab => '0..2 b:1..2 x=b x=[b]'], [ba => 'miss']],
        [q{(?|(?<x>a)|(?<x>b(?(R&x)c|d)))(?-1)},
         [aa => '0..2 a:0..1 x=a x=[a]'],
         [bda => '0..3 bd:0..2 x=bd x=[bd]'],
         [abd => 'miss'], [bdbd => 'miss'], [abc => 'miss']],
        [q{(?<r>a(?&r)?b)},
         [ab => '0..2 ab:0..2 r=ab r=[ab]'],
         [aaabbb => '0..6 aaabbb:0..6 r=aaabbb r=[aaabbb]'],
         [aa => 'miss'], [bb => 'miss']],
        [q{(?|(?<x>a)(?<y>b)|(?<x>c)){2,3}d},
         [abcd => '0..4 c:2..3 b:1..2 x=c y=b x=[c] y=[b]'],
         [cabd => '0..4 a:1..2 b:2..3 x=a y=b x=[a] y=[b]'],
         [cccd => '0..4 c:2..3 - x=c x=[c] y=[-]'],
         [cd => 'miss']],
        [q{(?<x>a){2,3}ab},
         [aaab => '0..4 a:1..2 x=a x=[a]'],
         [aaaab => '0..5 a:2..3 x=a x=[a]'], [ab => 'miss']],
        [q{(?<x>ab){2,}c},
         [abababc => '0..7 ab:4..6 x=ab x=[ab]'], [abc => 'miss']],
        [q{\A(?:(a)?b)+\z},
         [abb => '0..3 a:0..1'], [b => '0..1 -']],
        [q{\A(?:(a)??b)+\z},
         [abb => '0..3 a:0..1'], [b => '0..1 -']],
        [q{\A(?:(a){0,10}b)+\z},
         [abb => '0..3 a:0..1'], [b => '0..1 -']],
        [q{\A(?:(?:(a)|)b)+\z},
         [abb => '0..3 a:0..1'], [b => '0..1 -']],
        [q{\A(?:(?:|(a))b)+\z},
         [abb => '0..3 a:0..1'], [b => '0..1 -']],
        [q{((a)|ab)+c},
         [aabc => '0..4 ab:1..3 a:0..1'], [abc => '0..3 ab:0..2 -'],
         [c => 'miss']],
        [q{\A(ab|cd)+cd\z}, [abcdcd => '0..6 cd:2..4']],
        [q{\A(*clear_capture_mode:(ab|cd))+?ab\z},
         [abcdab => '0..6 cd:2..4']],
        [q{(*clear_capture_mode:ab)*},
         [abab => '0..4'], [x => '0..0']],
        [q{(x)(*clear_capture_mode:(?:ab)*)},
         [xabab => '0..5 x:0..1']],
        [q{(*clear_capture_mode:((a)|ab)+)c},
         [aabc => '0..4 ab:1..3 -'], [abc => '0..3 ab:0..2 -'],
         [c => 'miss']],
        [q{(?|(?<x>a)(?<y>b)x|(?<x>a)b)+c},
         [abc => '0..3 a:0..1 - x=a x=[a] y=[-]'],
         [abxabc => '0..6 a:3..4 b:1..2 x=a y=b x=[a] y=[b]']],
        [q{\A(?:(*clear_capture_mode:(?:(a)|b){1}))+\z},
         [ab => '0..2 -'], [ba => '0..2 a:1..2']],
        [q{(?<x>a)*b},
         [aaab => '0..4 a:2..3 x=a x=[a]'], [b => '0..1 - x=[-]']],
        [q{(?<x>a){0}b},
         [b => '0..1 - x=[-]'], [ab => '1..2 - x=[-]']],
        [q{(?<x>a){0}\k<x>b}, [b => 'miss'], [ab => 'miss']],
        [q{(a){0}(?1)}, [a => '0..1 -'], [b => 'miss']],
        [q{a{,2}b}, [aaab => '1..4'], [b => '0..1']],
        [q{a+?a}, [aaaa => '0..2'], [a => 'miss']],
        [q{(a){1,3}?a}, [aaaa => '0..2 a:0..1']],
        [q{(?<x>a)*?b},
         [aaab => '0..4 a:2..3 x=a x=[a]'], [b => '0..1 - x=[-]']],
        [q{(?=(?<x>ab))\k<x>},
         [ab => '0..2 ab:0..2 x=ab x=[ab]'], [ac => 'miss']],
        [q{(?=(?|(a)|(?|(b)|(c)(d))))\1},
         [a => '0..1 a:0..1 -'], [b => '0..1 b:0..1 -'],
         [cd => '0..1 c:0..1 d:1..2'], [c => 'miss']],
        [q{(?!(?<x>a)b)(a)c},
         [ac => '0..2 - a:0..1 x=[-]'], [ab => 'miss']],
        [q{(?=(?<x>a+))\k<x>a}, [aaa => 'miss']],
        [q{(?:(?=(?<x>a))a)+b},
         [aaab => '0..4 a:2..3 x=a x=[a]'], [b => 'miss']],
        [q{(?(?=(?<x>a))\k<x>b|c)},
         [ab => '0..2 a:0..1 x=a x=[a]'], [c => '0..1 - x=[-]'],
         [ad => 'miss']],
        [q{(?(?=(?<x>a)b)ab|ac)},
         [ab => '0..2 a:0..1 x=a x=[a]'], [ac => '0..2 - x=[-]']],
        [q{(?(?!a)b|a)c},
         [ac => '0..2'], [bc => '0..2'], [cc => 'miss']],
        [q{(?(?=(?|(?<x>a)|(?|(?<x>b)|(?<x>c)(?<y>d))))(?(<y>)\k<x>\k<y>|\k<x>)|e)},
         [a => '0..1 a:0..1 - x=a x=[a] y=[-]'],
         [b => '0..1 b:0..1 - x=b x=[b] y=[-]'],
         [cd => '0..2 c:0..1 d:1..2 x=c y=d x=[c] y=[d]'],
         [e => '0..1 - - x=[-] y=[-]'], [c => 'miss']],
        [q{(?(?=a)|b)(a|c)},
         [a => '0..1 a:0..1'], [bc => '0..2 c:1..2'], [c => 'miss']],
        [q{x(?(?=a)a|)c}, [xac => '0..3'], [xc => '0..2'], [xab => 'miss']],
        [q{x(?(?=a)a)c}, [xac => '0..3'], [xc => '0..2'], [xab => 'miss']],
        [q{(?<=ab)c}, [abc => '2..3'], [ac => 'miss']],
        [q{(?<!ab)c}, [ac => '1..2'], [abc => 'miss']],
        [q{(?<=a{1,2})b}, [ab => '1..2'], [aab => '2..3'], [cb => 'miss']],
        [q{(?<!a{1,2})b}, [cb => '1..2'], [ab => 'miss'], [aab => 'miss']],
        [q{(?<=xa{0,254})b}, [$at_limit => '255..256'], [$past_limit => 'miss']],
        [q{(?<!xa{0,254})b}, [$at_limit => 'miss'], [$past_limit => '256..257']],
        [q{(?<=(?<x>a)b)\k<x>},
         [aba => '2..3 a:0..1 x=a x=[a]'], [abb => 'miss']],
        [q{(?<!(a)b)c}, [ac => '1..2 -'], [abc => 'miss']],
        [q{(?:x|ya|z)(?(?<=x|ya)b|c)},
         [xb => '0..2'], [yab => '0..3'], [zc => '0..2'],
         [yac => 'miss'], [zb => 'miss']],
        [q{(?:x|y)(?(?<!x)b|a)},
         [xa => '0..2'], [yb => '0..2'], [xb => 'miss'], [ya => 'miss']],
        [q{(?<=(?&x))b(?(DEFINE)(?<x>a))},
         [ab => '1..2 - x=[-]'], [cb => 'miss']],
        [q{(?<x>a){2}(?<=(?&x))b},
         [aab => '0..3 a:1..2 x=a x=[a]'], [ab => 'miss']],
        [q{(?<x>a){0}(?<=(?&x))b},
         [ab => '1..2 - x=[-]'], [cb => 'miss']],
        [q{(?>a|ab)c}, [ac => '0..2'], [abc => 'miss']],
        [q{(*atomic:a|ab)c}, [ac => '0..2'], [abc => 'miss']],
        [q{(?>(?:a|ab)c)d}, [acd => '0..3'], [abcd => '0..4']],
        [q{(?:(?>(?<x>a))b|ac)},
         [ab => '0..2 a:0..1 x=a x=[a]'], [ac => '0..2 - x=[-]']],
        [q{a?+a}, [aa => '0..2'], [a => 'miss']],
        [q{a*+ab}, [aaab => 'miss'], [b => 'miss']],
        [q{a++ab}, [aaab => 'miss'], [b => 'miss']],
        [q{a{2,3}+ab}, [aaaab => '0..5'], [aaab => 'miss']],
        [q{(?:ab|a){2}+b}, [ababb => '0..5'], [aab => 'miss']],
        [q{(?:a|ab){1}c}, [abc => '0..3']],
        [q{(?:a|ab){1}+c}, [abc => 'miss'], [ac => '0..2']],
        [q{(?<x>a|ab){0}(?&x){1}+c},
         [abc => 'miss'], [ac => '0..2 - x=[-]']],
        [q{a{2,}+ab}, [aaaab => 'miss']],
        [q{(?<x>a){0}(?&x)++ab}, [aaab => 'miss']],
        [q{(?<x>a+){0}(?&x)++b},
         [aaab => '0..4 - x=[-]'], [b => 'miss']],
        [q{(?<x>(?:a|ab)){0}(?&x){2}+c},
         [aac => '0..3 - x=[-]'], [aabc => 'miss']],
        [q{(?<x>a){2}+b(?&x)},
         [aaba => '0..4 a:1..2 x=a x=[a]'], [abaa => 'miss']],
        [q{(*pla:(?<x>ab))\k<x>},
         [ab => '0..2 ab:0..2 x=ab x=[ab]'], [ac => 'miss']],
        [q{(*positive_lookahead:a+)a}, [aa => '0..1'], [b => 'miss']],
        [q{(*nla:(a)b)ac}, [ac => '0..2 -'], [ab => 'miss']],
        [q{(*negative_lookahead:a)b}, [b => '0..1'], [a => 'miss']],
        [q{(*plb:ab)c}, [abc => '2..3'], [ac => 'miss']],
        [q{(*positive_lookbehind:a|bc)d},
         [ad => '1..2'], [bcd => '2..3'], [bd => 'miss']],
        [q{(*nlb:ab)c}, [ac => '1..2'], [abc => 'miss']],
        [q{(*negative_lookbehind:(a)b)c}, [ac => '1..2 -'], [abc => 'miss']],
        [q{(?(*pla:(?<x>a))\k<x>b|c)},
         [ab => '0..2 a:0..1 x=a x=[a]'], [c => '0..1 - x=[-]']],
        [q{(?:x|y)(?(*negative_lookbehind:x)b|a)},
         [xa => '0..2'], [yb => '0..2'], [xb => 'miss'], [ya => 'miss']],
    );

    for my $case (@cases) {
        my ($pattern, @subjects) = @$case;
        my $out = runperl(
            prog => 'my $rx = qr/' . $pattern . '/;' . q{
                die q{wrong engine} unless re::_is_nurex($rx);
                for my $text (@ARGV) {
                    print $text, q{: };
                    if ($text =~ $rx) {
                        print $-[0], q{..}, $+[0];
                        for my $i (1..$#+) {
                            print q{ }, defined $-[$i]
                                ? ${^CAPTURE}[$i-1].q{:}.$-[$i].q{..}.$+[$i]
                                : q{-};
                        }
                        print q{ }, $_, q{=}, $+{$_} for sort keys %+;
                        for my $name (sort keys %-) {
                            print q{ }, $name, q{=[},
                                join(q{,}, map { $_ // q{-} } @{$-{$name}}),
                                q{]};
                        }
                    }
                    else {
                        print q{miss};
                    }
                    print qq{\n};
                }
            },
            args => [map { $_->[0] } @subjects],
            stderr => 1,
        );
        my $want = join '', map { "$_->[0]: $_->[1]\n" } @subjects;
        is($out, $want, "capture results for /$pattern/");
    }
}

{
    use re 'nurex';

    # A written wide point asks for Unicode rules in any group. The
    # other constructs ask only where /d is in force.
    my $word = chr utf8::unicode_to_native(0xe9);
    for my $construct ('\p{L}', '[^\x{100}]', '\N{U+41}', '\b{gcb}',
                       '(?[ \p{L} ])', '(*sr:a)')
    {
        for my $modifier (qw(d a aa u l ^u)) {
            my $group = "(?$modifier:$construct)";
            my $asks = $modifier eq 'd' || $construct eq '[^\x{100}]';
            no warnings 'regexp';   # "Using /u for '\b{gcb}' instead of /a"

            my $after = qr/^\w$|(?!)$group/;
            my $before = qr/(?!)$group|^\w$/;
            like_yn(!$asks, $word, $after, "byte word before $group");
            like_yn(!$asks, $word, $before, "byte word after $group");
            my $prefix = $asks ? '(?^u:' : '(?^:';
            is(index("$after", $prefix), 0, "wrapper before $group");
            is(index("$before", $prefix), 0, "wrapper after $group");
        }
    }

    unlike($word, qr/^\w$|(?!)(?u:x)/, '(?u:x) asks for nothing');
    unlike($word, qr/^(?a:\w)$|(?!)(?u:\p{L})/, '(?a:\w) keeps its rules');
    unlike($word, qr/^\w$|(?!)(?u:\p{L})/a, '/a on the pattern stays');

    # The text of this qr// is (?^u:...)
    my $letter = qr/\p{L}/;
    unlike($word, qr/^\w$letter?$/, 'an interpolated /u property leaves the outer /d alone');
}

{
    # Whether m//g refuses a (*COMMIT) in a called group depends on a \G before
    # it there. Both compilers have to give the same answer, but for a \G that
    # only nurex sees.
    use re 'eval';
    for my $case (
        # pattern, then what m//g matches in "xaabc" from pos() 3, and what
        # it does under the old compiler if that is something else
        [ 'a(?1)(?(DEFINE)(\Gb(*COMMIT)c))',            '2-5' ],
        [ 'a(?1)(?(DEFINE)(\Gb(??{ "c" })))',           '2-5' ],
        [ 'a(?1)(?(DEFINE)((?:(\G)b)(*COMMIT)c))',      '2-5' ],
        [ 'a(?1)(?(DEFINE)((?|\Gb)(*COMMIT)c))',        '2-5' ],
        [ 'a(?1)(?(DEFINE)(\G(?2)c)(b(*COMMIT)))',      '2-5' ],

        # The verb is moved behind the \G first.
        [ 'a(?1)(?(DEFINE)((*COMMIT)\Gbc))',            '2-5' ],
        [ 'a(?1)(?(DEFINE)((?:(*SKIP))(?:\Gb)c))',      '2-5' ],

        # The old compiler does not see a \G in such a group.
        [ 'a(?1)(?(DEFINE)((?:\G){1}b(*COMMIT)c))',     '2-5', 'refused' ],
        [ 'a(?1)(?(DEFINE)((?>\G)b(*COMMIT)c))',        '2-5', 'refused' ],

        # The verb can be reached without the \G, or the \G does not count.
        [ 'a(?1)(?(DEFINE)((*COMMIT)b\Gc))',            'refused' ],
        [ 'a(?1)(?(DEFINE)((\G|y)b(*COMMIT)c))',        'refused' ],
        [ 'a(?!(?1))b(?(DEFINE)(\G(*SKIP)x))',          'refused' ],
        [ 'a(?1)(?(DEFINE)((?<!(?2))\Gb)(\G(*SKIP)x))', 'refused' ],
    ) {
        my ($pattern, $nurex, $old) = @$case;

        # A quantifier on \G alone gives a warning, which is not tested here
        no warnings 'regexp';
        my %regex = (
            'nurex'     => do { use re 'nurex'; qr/$pattern/ },
            'old compiler' => do { no re 'nurex';  qr/$pattern/ },
        );
        for my $compiler (sort keys %regex) {
            pos(my $string = 'xaabc') = 3;
            my $got = eval { $string =~ /$regex{$compiler}/g ? "$-[0]-$+[0]" : '' };
            $got //= $@ =~ /before \\G in regex/ ? 'refused' : $@;
            is($got, $compiler eq 'nurex' ? $nurex : $old // $nurex,
               "$compiler: m/$pattern/g");
        }
    }
}

{
    # The length of a literal is more than a byte can hold
    local $ENV{PERL_NUREX} = 1;
    is(runperl(prog => q{
        for my $length (300, 600) {
            my $text = substr q{abcdefghij} x 60, 0, $length;
            my @regex = (
                qr/$text/i,             qr/$text/iu,
                qr/(?i:$text)\d*XYZ/,   qr/(?iu:$text)\d*XYZ/,
                qr/^(?i:$text)XYZ/m,    qr/^(?iu:$text)XYZ/m,
            );
            for my $offset (0, 1, 44, 255, 256, 700) {
                my $before = q{-} x $offset;
                substr($before, -1) = qq{\n} if $offset;
                for my $digits (q{}, 1 x 300) {
                    my $string = $before . uc($text) . $digits . q{XYZ};
                    for my $i (0 .. $#regex) {
                        next if $digits && $i > 3;
                        my $got = $string =~ $regex[$i] ? $-[0] : q{none};
                        print qq{$length/$offset/$i: $got\n} if $got ne $offset;
                    }
                }
            }
        }
        print q{done};
    }, stderr => 1), 'done', 'literals of 300 and 600 characters match at any offset under /i and /iu');
}

{
    # Two alternatives that are the same word can be matched as one literal.
    # From 128 characters on, its length in bytes does not fit in a byte.
    no warnings 'locale';
    for my $length (127, 128, 129, 250, 600) {
        my $text = substr "\x{101}\x{103}\x{105}" x 200, 0, $length;
        my $upper = $text =~ tr/\x{101}\x{103}\x{105}/\x{100}\x{102}\x{104}/r;
        my %regex = (
            'nurex' => do {
                use re 'nurex';
                [ do { use locale; qr/$text|$text/i },
                  qr/$text|$text/i, qr/$text|$text/iu, qr/$text|$text/iaa ];
            },
            'old compiler' => do {
                no re 'nurex';
                [ do { use locale; qr/$text|$text/i },
                  qr/$text|$text/i, qr/$text|$text/iu, qr/$text|$text/iaa ];
            },
        );
        for my $compiler (sort keys %regex) {
            my @flags = qw(il i iu iaa);
            for my $i (0 .. $#flags) {
                my $got = eval {
                    join ' ', map { $_ =~ $regex{$compiler}[$i] ? "$-[0]-$+[0]" : 'none' }
                              $text, "--$upper--", substr($text, 1), 'x' x $length;
                } // $@;
                is($got, "0-$length 2-" . ($length + 2) . ' none none',
                    "$compiler: the same word of $length characters twice, /$flags[$i]");
            }
        }
    }
}

# A Turkic locale pairs I with U+0131 and i with U+0130. A pattern compiled
# under any other locale has to keep these pairs for when it is matched.
# This uses /ii because PERL_FOLD_II changes what /i means.
SKIP: {
    require './loc_tools.pl';
    skip('no locales', 1) unless locales_enabled('LC_CTYPE');

    require POSIX;
    my $saved = POSIX::setlocale(&POSIX::LC_CTYPE);
    my @candidates = grep { POSIX::setlocale(&POSIX::LC_CTYPE, $_) }
                         qw(tr_TR.UTF-8 tr_TR.utf8);
    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";
    my $turkic = find_utf8_turkic_locale(\@candidates)
              // find_utf8_turkic_locale();
    skip('no Turkic UTF-8 locale', 1) unless defined $turkic;

    my %subject = (
        'I' => 'I', 'i' => 'i', 'U+0130' => "\x{130}", 'U+0131' => "\x{131}",
    );

    # The character, then what it matches in a Turkic locale and in C.
    my @characters = (
        [ '\x{131}',   'I U+0131', 'U+0131' ],
        [ '\N{U+131}', 'I U+0131', 'U+0131' ],
        [ '\x{130}',   'U+0130 i', 'U+0130' ],
        [ '\N{U+130}', 'U+0130 i', 'U+0130' ],
        [ 'I',         'I U+0131', 'I i' ],
        [ 'i',         'U+0130 i', 'I i' ],
    );

    # In each form, _ stands for the character. The second column says how
    # the subject is made, and the third is set for a negated class.
    my @forms = (
        [ '_',              '_' ],
        [ '[_]',            '_' ],
        [ '[_x]',           '_' ],
        [ '[^_]',           '_', 1 ],
        [ '[^_x]',          '_', 1 ],
        [ '_+',             '__' ],
        [ '[_]{2}',         '__' ],
        [ '(?:_|q)',        '_' ],
        [ '(?:qq|_|rr)',    '_' ],
        [ '(?:xqq|x_|xrr)', 'x_' ],
        [ 'x_y',            'x_y' ],
        [ 'x[_]y',          'x_y' ],
    );

    no warnings 'locale';
    for my $compiler ('nurex', 'old compiler') {
        for my $character (@characters) {
            my ($text, $in_turkic, $in_c) = @$character;

            for my $form (@forms) {
                my ($template, $around, $negated) = @$form;
                my $pattern = $template =~ s/_/$text/r;

                POSIX::setlocale(&POSIX::LC_CTYPE, 'C') or die "Can't set C";
                my $regex = do {
                    use locale;
                    $compiler eq 'nurex'
                        ? do { use re 'nurex'; qr/\A$pattern\z/iil }
                        : do { no re 'nurex';  qr/\A$pattern\z/iil };
                };

                for ([ $turkic, $in_turkic ], [ 'C', $in_c ]) {
                    my ($locale, $matches) = @$_;
                    my %expect = map { $_ => 1 } split ' ', $matches;
                    my $expect = join ' ', grep { !$expect{$_} != !$negated }
                                           sort keys %subject;

                    POSIX::setlocale(&POSIX::LC_CTYPE, $locale)
                        or die "Can't set $locale";
                    my $got = join ' ', grep {
                        my $string = $around =~ s/_/$subject{$_}/gr;
                        $string =~ $regex;
                    } sort keys %subject;

                    is($got, $expect, "$compiler: /$pattern/iil in $locale");
                }
            }
        }
    }
    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";
}

# Under /l a property gives its characters as they are. If they are one
# character or one range above 255, nothing depends on the locale, and matching
# has no reason to warn about it. The members written in a class do.
SKIP: {
    skip('no locales', 1) unless locales_enabled('LC_CTYPE');

    my $saved = POSIX::setlocale(&POSIX::LC_CTYPE);
    POSIX::setlocale(&POSIX::LC_CTYPE, 'C') or skip('no C locale', 1);

    no strict 'refs';
    local *{'main::IsKelvin'}     = sub { "212a\n" };
    local *{'main::IsIdeograph'}  = sub { "4e00\n" };
    local *{'main::IsIdeographs'} = sub { "4e00\t4eff\n" };

    my %subject = (
        'k' => 'k', 'U+100' => "\x{100}", 'U+212A' => "\x{212A}",
        'U+4E00' => "\x{4E00}",
    );

    # The pattern, what it matches, and whether it warns.
    my @cases = (
        # One character
        [ '\p{IsKelvin}',                'U+212A',    0 ],
        [ '[\p{IsKelvin}]',              'U+212A',    0 ],
        [ '\p{IsKelvin}+',               'U+212A',    0 ],
        [ '[\p{IsKelvin}\p{IsKelvin}]',  'U+212A',    0 ],
        [ '\p{IsIdeograph}',             'U+4E00',    0 ],

        # One range
        [ '\p{IsIdeographs}',            'U+4E00',    0 ],
        [ '[\p{IsIdeographs}]',          'U+4E00',    0 ],

        # Written characters
        [ '\x{212A}',                    'U+212A',    1 ],
        [ '[\x{212A}]',                  'U+212A',    1 ],
        [ 'k',                           'k',         1 ],
        [ '[k\x{100}]',                  'U+100 k',   1 ],
        [ '[k\p{IsKelvin}]',             'U+212A k',  1 ],
    );

    for my $compiler ('nurex', 'old compiler') {
        for my $flags ('l', 'iil') {
            for my $case (@cases) {
                my ($pattern, $matches, $warns) = @$case;

                # Without /i a literal may be found by searching for its
                # text, which does not warn.
                next if $warns && $flags eq 'l';

                my $regex = $compiler eq 'nurex'
                    ? do { use re 'nurex'; qr/(?$flags:$pattern)/ }
                    : do { no re 'nurex';  qr/(?$flags:$pattern)/ };

                my $wide = 0;
                my $got = do {
                    local $SIG{__WARN__} = sub {
                        $wide++ if $_[0] =~ /^Wide character/;
                    };
                    use warnings 'locale';
                    join ' ', grep { $subject{$_} =~ $regex } sort keys %subject;
                };

                my $name = "$compiler: /$pattern/$flags in C";
                is($got, $matches, "$name matches $matches");

                is($wide ? 1 : 0, $warns,
                   $name . ($warns ? ' warns' : ' does not warn'));
            }
        }
    }

    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";
}

# A class whose members all have one fold is that letter, under /l too, and can
# match part of a longer fold with what is beside it.
SKIP: {
    skip('no locales', 1) unless locales_enabled('LC_CTYPE');

    my $saved = POSIX::setlocale(&POSIX::LC_CTYPE);
    my $utf8_locale = find_utf8_ctype_locale();
    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";

    no strict 'refs';
    local *{'main::IsSmallS'} = sub { sprintf "%x\n", ord 's' };

    for (
        # Folds above 255 are the same in every locale
        [ 'C',          '[\x{3B9}\x{399}]\x{308}\x{301}', "\x{390}" ],
        [ $utf8_locale, '[\x{3B9}\x{399}]\x{308}\x{301}', "\x{390}" ],

        # Those of s are only known in a UTF-8 locale
        [ $utf8_locale, '[s\p{IsSmallS}]s',               "\x{1E9E}" ],
    ) {
        my ($locale, $pattern, $subject) = @$_;

        SKIP: {
            skip('no UTF-8 locale', 2) unless defined $locale;
            POSIX::setlocale(&POSIX::LC_CTYPE, $locale)
                or skip("no $locale locale", 2);

            no warnings 'locale';
            my $nurex = do { use re 'nurex'; qr/\A(?iil:$pattern)\z/ };
            my $old   = do { no re 'nurex';  qr/\A(?iil:$pattern)\z/ };
            my $name  = sprintf '/%s/iil matches U+%04X in %s',
                                $pattern, ord $subject, $locale;

            ok($subject =~ $old, "old compiler: $name");
            ok($subject =~ $nurex, "nurex: $name");
        }
    }
    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";
}

# A POSIX class that covers all the known members of a class above 255 can
# stand for the class under /l, but not when it has a property that is still
# to be defined.
SKIP: {
    skip('no locales', 1) unless locales_enabled('LC_CTYPE');

    my $id = 0;
    for my $compiler ('nurex', 'old compiler') {
        for (
            # The class, where %s is a property with "a" and U+0100, and
            # which of "a", "b", "5" and U+0100 it matches
            [ '[\d%s]',          '1011' ],
            [ '[^\d%s]',         '0100' ],
            [ '[[:^ascii:]%s]',  '1001' ],
            [ '[^[:^ascii:]%s]', '0110' ],
        ) {
            my ($template, $expect) = @$_;

            my $property = 'IsDefinedLater' . ++$id;
            my $pattern  = sprintf $template, "\\p{$property}";
            my $regex    = $compiler eq 'nurex'
                ? do { use re 'nurex'; qr/\A(?l:$pattern)\z/ }
                : do { no re 'nurex';  qr/\A(?l:$pattern)\z/ };

            no strict 'refs';
            local *{"main::$property"} = sub { sprintf "%x\n100\n", ord 'a' };

            no warnings 'locale';
            my $got = join '', map { $_ =~ $regex ? 1 : 0 } 'a', 'b', '5', "\x{100}";
            is($got, $expect, "$compiler: /$pattern/l with a property defined later");
        }
    }
}

# Nor can it when a written character folds to one below 256, which is only
# known in a UTF-8 locale. [:^ascii:] has U+017F and U+212A, but not s and k.
SKIP: {
    skip('no locales', 1) unless locales_enabled('LC_CTYPE');

    my $saved = POSIX::setlocale(&POSIX::LC_CTYPE);
    my $utf8_locale = find_utf8_ctype_locale();
    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";
    skip('no UTF-8 locale', 1) unless defined $utf8_locale;

    no warnings 'locale';
    for my $compiler ('nurex', 'old compiler') {
        for (
            # The class, and which of s, S, k, K, t and U+0100 it matches in
            # the UTF-8 locale and in C
            [ '[[:^ascii:]\x{17F}]',          '110001', '000001' ],
            [ '[[:^ascii:]\x{212A}]',         '001101', '000001' ],
            [ '[^[:^ascii:]\x{17F}]',         '001110', '111110' ],
            [ '[[:^ascii:]\x{17F}\x{212A}]',  '111101', '000001' ],
            [ '[[:^ascii:]]',                 '000001', '000001' ],
        ) {
            my ($pattern, $in_utf8, $in_c) = @$_;

            POSIX::setlocale(&POSIX::LC_CTYPE, 'C') or die "Can't set C";
            my $regex = $compiler eq 'nurex'
                ? do { use re 'nurex'; qr/\A(?iil:$pattern)\z/ }
                : do { no re 'nurex';  qr/\A(?iil:$pattern)\z/ };

            for ([ $utf8_locale, $in_utf8 ], [ 'C', $in_c ]) {
                my ($locale, $expect) = @$_;

                POSIX::setlocale(&POSIX::LC_CTYPE, $locale)
                    or die "Can't set $locale";
                my $got = join '', map { $_ =~ $regex ? 1 : 0 }
                                       qw(s S k K t), "\x{100}";
                is($got, $expect, "$compiler: /$pattern/iil in $locale");
            }
        }
    }
    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";
}

# A class that has every character above 255 needs no list of them. It has to
# say so under /il too, where a match can depend on the folds of the locale.
SKIP: {
    skip('no locales', 1) unless locales_enabled('LC_CTYPE');

    no warnings 'locale';
    for my $compiler ('nurex', 'old compiler') {
        for (
            # The class, which matches U+0100 and U+10FFFF, and what its
            # complement is
            [ '[[:^ascii:]a]',      '[^[:^ascii:]a]' ],
            [ '[\D[:^alpha:]]',     '[^\D[:^alpha:]]' ],
            [ '[[:^ascii:]\xE4-\x{101}]', '[^[:^ascii:]\xE4-\x{101}]' ],
            [ '[\W\w]',             '[^\W\w]' ],
        ) {
            my ($class, $complement) = @$_;

            for my $form ('\A%s\z', '\A%s+\z', '%s') {
                for ([ $class, 1 ], [ $complement, 0 ]) {
                    my ($text, $matches) = @$_;
                    my $pattern = sprintf $form, $text;
                    my $regex   = $compiler eq 'nurex'
                        ? do { use re 'nurex'; qr/(?il:$pattern)/ }
                        : do { no re 'nurex'; no warnings 'regexp';
                               qr/(?il:$pattern)/ };

                    my $got = join '', map { $_ =~ $regex ? 1 : 0 }
                                           "\x{100}", "\x{10FFFF}";
                    is($got, $matches x 2, "$compiler: /$pattern/il above 255");
                }
            }
        }
    }
}

# The POSIX class [:^ascii:] has U+0130 and U+0131, but in a Turkic locale it
# does not match the i and I they pair with. These match only if one of the two
# characters is written in the class.
SKIP: {
    skip('no locales', 1) unless locales_enabled('LC_CTYPE');

    my $saved = POSIX::setlocale(&POSIX::LC_CTYPE);
    my @candidates = grep { POSIX::setlocale(&POSIX::LC_CTYPE, $_) }
                         qw(tr_TR.UTF-8 tr_TR.utf8);
    my $utf8_locale = find_utf8_ctype_locale();
    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";
    my $turkic = find_utf8_turkic_locale(\@candidates)
              // find_utf8_turkic_locale();
    skip('no Turkic UTF-8 locale', 1) unless defined $turkic;

    my %subject = (
        'I' => 'I', 'i' => 'i', 'U+0130' => "\x{130}", 'U+0131' => "\x{131}",
    );

    no warnings 'locale';
    for my $compiler ('nurex', 'old compiler') {
        for (
            # What is in the class, and what it matches in a Turkic locale and
            # in another UTF-8 locale
            [ '\x{130}',               'U+0130 i',          'U+0130' ],
            [ '\x{131}',               'I U+0131',          'U+0131' ],
            [ '\W\x{131}',             'I U+0131',          'U+0131' ],
            [ '\p{Lu}',                'I U+0130 U+0131 i', 'I U+0130 U+0131 i' ],

            [ '[:^ascii:]',            'U+0130 U+0131',     'U+0130 U+0131' ],
            [ '[:^ascii:]a',           'U+0130 U+0131',     'U+0130 U+0131' ],
            [ '[:^ascii:]\d',          'U+0130 U+0131',     'U+0130 U+0131' ],
            [ '[:^ascii:]\x{17F}',     'U+0130 U+0131',     'U+0130 U+0131' ],
            [ '[:^ascii:]\p{Nd}',      'U+0130 U+0131',     'U+0130 U+0131' ],
            [ 'a[:^ascii:]\p{Nd}',     'U+0130 U+0131',     'U+0130 U+0131' ],

            [ '[:^ascii:]\x{130}',     'U+0130 U+0131 i',   'U+0130 U+0131' ],
            [ '[:^ascii:]\x{131}',     'I U+0130 U+0131',   'U+0130 U+0131' ],
            [ '[:^ascii:]i',           'U+0130 U+0131 i',   'I U+0130 U+0131 i' ],
            [ '\x{12F}-\x{132}[:^ascii:]', 'I U+0130 U+0131 i', 'U+0130 U+0131' ],
        ) {
            my ($members, $in_turkic, $in_utf8) = @$_;

            for my $negated (0, 1) {
                my $pattern = $negated ? "[^$members]" : "[$members]";

                POSIX::setlocale(&POSIX::LC_CTYPE, 'C') or die "Can't set C";
                my $regex = $compiler eq 'nurex'
                    ? do { use re 'nurex'; qr/\A(?iil:$pattern)\z/ }
                    : do { no re 'nurex';  qr/\A(?iil:$pattern)\z/ };

                for ([ $turkic, $in_turkic ], [ $utf8_locale, $in_utf8 ]) {
                    my ($locale, $matches) = @$_;
                    next unless defined $locale;

                    my %expect = map { $_ => 1 } split ' ', $matches;
                    my $expect = join ' ', grep { !$expect{$_} != !$negated }
                                           sort keys %subject;

                    POSIX::setlocale(&POSIX::LC_CTYPE, $locale)
                        or die "Can't set $locale";
                    my $got = join ' ', grep { $subject{$_} =~ $regex }
                                             sort keys %subject;
                    is($got, $expect, "$compiler: /$pattern/iil in $locale");
                }
            }
        }
    }
    POSIX::setlocale(&POSIX::LC_CTYPE, $saved) or die "Can't restore $saved";
}

{
    use re 'nurex';
    for my $body ('(?>b(*ACCEPT))', '(?:b(*ACCEPT)){1}+', '(*asr:b(*ACCEPT))') {
        like('ab', qr/(?<=(*COMMIT)${body}c)x|b/,
             "lookbehind counts the suffix after $body");
    }
    unlike('ab', qr/(?<=(*COMMIT)(?:b(*ACCEPT))c)x|b/,
           'ACCEPT in an ordinary group ends the lookbehind');
}

{
    use re 'nurex';
    no warnings 'regexp';
    like('aab', qr/(?<=(*COMMIT)b{2,1})x|b/,
         'a reversed lookbehind count cannot reach COMMIT');
    unlike('aab', qr/(?<=(*COMMIT)(?:(*ACCEPT)b){2,1}c)x|b/,
           'ACCEPT gives a reversed nonzero repeat a possible start');
    like('aab', qr/(?<!(*COMMIT)b{2,1})b/,
         'a negative lookbehind with no starts succeeds');
}

{
    use re 'nurex';
    for my $set ('~~[0-9]', '!![0-9]') {
        my $pattern = "(?<=(*COMMIT)(*fc:(?[ $set ]){2}))|k";
        unlike('xk', qr/$pattern/ii,
               "two folded $set tests can try the preceding character");
    }
}
{
    use re 'nurex';
    like('xk', qr/(?<=(*COMMIT)(*fc:(?[ [0-9] & [0-9] ]){2}))|k/ii,
         'two written digit ranges require two preceding characters');
}

{
    use re 'nurex';
    my $text = "a\nb";
    for my $p ('\N{PERL_EMPTY_STRING}^', 'a{0}^', '(?>)^', '(?||)^') {
        my @fields = split qr/$p/, $text;
        is(join('|', @fields), $p =~ /^\\N/ ? "a\n|b" : $text,
           "split with $p");
    }
    my $empty = qr/(?:)/;
    my $caret = qr/^/;
    is(join('|', split qr/$empty$caret/, $text), "a\n|b",
       'interpolated empty pattern before an interpolated caret');
}

{
    use re 'nurex';
    no warnings 'regexp';
    for my $member ('[:alpha]', '[alpha:]', '[[:alpha]', '[[:^alpha]',
                    '[^^:alpha]', '[:^^alpha]') {
        my $rx = eval { qr/(?[ $member ])/ };
        ok(!$rx && $@, "refuse $member without regexp warnings");
    }
    like('a', qr/(?[ [:alpha:] ])/, 'a POSIX class is a set operand');
    like('a', qr/(?[ [[:alpha:]] ])/, 'a bracket operand may contain a POSIX class');
}

{
    use re 'nurex';
    use warnings 'regexp';
    for my $case (['[:[x:]', 1], ['[:a[:digit:]]', 0]) {
        my ($pattern, $want) = @$case;
        my @outside;
        local $SIG{__WARN__} = sub {
            push @outside, @_ if $_[0] =~ /belongs inside character classes/;
        };
        my $rx = qr/$pattern/;
        is(scalar @outside, $want, "POSIX warning for $pattern");
    }
}

# The name of a POSIX class with a ':' before it, or a ":]" after it, is likely
# a class that was not written in full. The name is the whole run of letters.
{
    use re 'nurex';
    use warnings 'regexp';

    my sub is_near {
        my ($want, @classes) = @_;
        for my $class (@classes) {
            my @near;
            local $SIG{__WARN__} = sub {
                push @near, @_
                    if $_[0] =~ /^(?:POSIX syntax \[|Assuming NOT a POSIX class)/;
            };
            my $rx = eval { qr/$class/ };
            my $name = $class =~ s/\t/<TAB>/gr =~ s/\xa0/<NBSP>/gr;
            ok(defined $rx && !!@near == $want,
               ($want ? "a warning for $name" : "no warning for $name"));
        }
    }

    # What is behind the name can be anything but a letter
    is_near(1, '[:alpha]', '[:alpha4]', '[:alpha;]', '[[:alpha]',
               '[[:alpha;]]', '[[:alpha4]]');
    is_near(1, '[:alpha42]', '[:alpha_42]', '[:word42]', '[:xdigit42]',
               '[[:alpha42]]', '[x[:alpha42]', '[:alpha\x{41}]',
               '[[:alpha42][:digit42]]');

    # Capitals make no difference
    is_near(1, '[:ALpha]', '[[:ALpha]]');
    is_near(1, '[:ALpha42]', '[[:ALPHA42]]');

    # Blanks and '^' can be before the ':' and after it, in any order
    is_near(1, '[^:alpha]', '[ :alpha]', '[: alpha]', '[:^alpha]',
               '[[^:alpha:]]', '[[^^:alpha:]]');
    is_near(1, '[^:alpha42]', '[ :alpha42]', "[\t:alpha42]",
               '[: alpha42]', "[:\talpha42]", '[:^alpha42]',
               '[^^:alpha42]', '[^ ^:alpha42]', '[: ^ ^alpha42]',
               '[[^ :alpha42]]');

    # The name can have the ":]" only
    is_near(1, '[alpha:]', '[^alpha:]', '[ALpha:]', '[ alpha:]');

    # A '[' behind the name begins a member. That does not take the warning
    # away.
    is_near(1, '[:alpha[:digit:]]', '[:alpha[x]');
    is_near(1, '[:alpha42[:digit:]]', '[[:alpha[x]]',
               '[ :alpha[:digit:]]', '[x[^:alpha[:digit:]]');

    # An escaped '[' does not begin a class, but one after an escaped
    # backslash does
    is_near(0, '[\[:alpha42]');
    is_near(1, '[\\\\[:alpha42]');

    # These have no name, or neither of the two beside it
    is_near(0, '[:alphax42]', '[:xalpha42]', '[alpha42]', '[alpha42:]',
               '[alpha4]', '[:4alpha2]', '[:a[:digit:]]',
               "[:\xa0alpha42]", "[\xa0alpha42]");

    # Nor does another delimiter do, or a name that has a mistake in it
    {
        local $::TODO = "nurex still has the rule of the old compiler";
        is_near(0, '[[=alpha]]', '[[.alpha]]', '[[;alpha;]]', '[;upper;]',
                   '[foo:alpha]', '[[alpha]', '[[alpha :]]', '[[:alhpa]]',
                   '[\[:alpha]', '[\[alpha:]');
    }

    # One warning is enough. The class is not a constant, as that would warn
    # when this file is compiled.
    my $class = '[:alpha42]';
    {
        my @warnings;
        local $SIG{__WARN__} = sub { push @warnings, @_ };
        ok(eval { qr/$class\x{100}/ }, '[:alpha42] compiles');
        is(scalar @warnings, 1, '... with one warning');
        local $::TODO = "nurex still has the rule of the old compiler";
        like($warnings[0] // '',
             qr/^\QAssuming NOT a POSIX class since there is no terminating ':' in regex; marked by <-- HERE in m\/[:alpha <-- HERE 42]/,
             '... that marks the end of the name');
    }
    {
        no warnings;
        my @warnings;
        local $SIG{__WARN__} = sub { push @warnings, @_ };
        ok(eval { qr/$class/ }, '[:alpha42] compiles without warnings');
        is(scalar @warnings, 0, '... and gives none');

        # As for any other text of this kind, 'strict' refuses it
        for my $class ('[:alpha42]', '[[:alpha42]]') {
            ok(!eval { use re 'strict'; qr/$class/ },
               "use re 'strict' refuses $class");
        }
    }
}

# A repeat that matches its body no times has the greatest length 0, whatever
# is in the body. So it does not make a lookbehind too long.
{
    use re 'nurex';

    my sub looks_behind {
        my ($pattern, $string, $want) = @_;
        no warnings 'regexp';
        my $rx = eval { qr/$pattern/ };
        is(defined $rx ? $string =~ $rx ? "$-[0]..$+[0]" : 'miss' : $@, $want,
           "/$pattern/ on '$string'");
    }

    # These bodies have a greatest length, or none that counts
    looks_behind('(?<=(?:b{300}){0}a)', 'xa', '2..2');
    looks_behind('(?<=(?:(?=b*)){0}a)', 'xa', '2..2');

    # Each way to write the count and each mode
    looks_behind("(?<=(?:b*)${_}a)", 'xa', '2..2')
        for '{0}', '{0,0}', '{,0}', '{0}?', '{0}+', '{,0}?', '{0,0}+';
    looks_behind('(?<!(?:b*){0}a)', 'a', '0..0');

    # Other bodies without a greatest length
    looks_behind("(?<=(?:$_){0}a)", 'xa', '2..2')
        for 'b+', '\X', '(?:b*c)*', 'b|c*', '(?>b*)';
    looks_behind('(?<=(b*){0}a)', 'xa', '2..2');

    # With a repeat inside or around the {0}
    looks_behind('(?<=(?:(?:b*){2,}){0}a)',    'xa',   '2..2');
    looks_behind('(?<=(?:x(?:b*){0}){2}a)',    'axxa', '4..4');
    looks_behind('(?<=(?:(?:b*){0}|c)a)',      'xa',   '2..2');
    looks_behind('(?<=(?:(?:(?:b*){0}c){0}a))', 'xa',  '2..2');

    # With the {0} in a group that is called, also around a call that
    # leads back to that group
    looks_behind('(?<=(?1))b(?(DEFINE)(a(?:c*){0}))', 'ab', '1..2');
    looks_behind('(?<=(?1))b(?(DEFINE)(a(?1){0}))',   'ab', '1..2');

    # The first start to be tried is the one that is 1 character back
    looks_behind('\Axa(?<=(*COMMIT)(?:b*){0}a)', 'xa', '0..2');

    # Any other count leaves such a body without a greatest length
    my $too_long = qr/^Lookbehind longer than 255 not implemented/;
    for my $pattern ('(?<=(?:b*){0,1}a)', '(?<=(?:b*){1}a)',
                     '(?<=(?:(?:b*){0}a)+)', '(?<=(?:b*){0}a*)',
                     '(?<=(?:b*){0}a{256})')
    {
        ok(!eval { qr/$pattern/ } && $@ =~ $too_long, "/$pattern/ is too long");
    }

    # A lookbehind can't call the group that it is in, not even under {0}
    for my $pattern ('(?<=(?0){0}a)', '(a(?<=(?1){0}a)b)') {
        ok(!eval { qr/$pattern/ } && $@ =~ $too_long, "/$pattern/ is refused");
    }

    # Nor can it have a backreference or a (??{ }) there. A lookahead or a
    # definition in its body can.
    use re 'eval';
    for my $pattern ('(b)(?<=\1{0}b)', '(b)(?<=(?:\1a){0}+b)', '(b)(?<!\1{0}a)',
                     '(?<n>b)(?<=(?|\k<n>){0}b)', '(b)(?<=(*asr:\1){0}b)',
                     '(?<=(??{ "a" }){0}b)', '(?<=(?>(**{ "a" })){0,0}b)',
                     '(b)(?<=(?2){0}b)(?(DEFINE)((?3))(\1))',
                     '(b)(?<=(?(DEFINE)(\1))(?2){0}b)')
    {
        ok(!eval { qr/$pattern/ } && $@ =~ $too_long, "/$pattern/ is refused");
    }
    looks_behind($_, 'b', '0..1')
        for '(b)(?<=(?:(?=\1)){0}b)', '(b)(?<=(?2){0}b)(?(DEFINE)((?=\1)))',
            '(b)(?<=(?(DEFINE)(\1))b)', '(b)(?<=(?(1)b|c){0}b)';
    ok("b" =~ /(?<=(?:(?=(??{ "b" }))){0}b)/, 'a (??{ }) in a lookahead there');
}

{
    no warnings 'regexp';
    my $infinity = "\N{U+221E}";
    my @cases = (
        [ 'a{2,inf}',       'aaa',  '0..3' ],
        [ 'a{2,INF}',       'aaa',  '0..3' ],
        [ 'a{2,iNf}',       'aaa',  '0..3' ],
        [ 'a{2,inF}',       'aaa',  '0..3' ],
        [ 'a{2,iNF}',       'aaa',  '0..3' ],
        [ 'a{2,Inf}',       'aaa',  '0..3' ],
        [ 'a{2,InF}',       'aaa',  '0..3' ],
        [ 'a{2,INf}',       'aaa',  '0..3' ],
        [ 'a{ 2 , Inf }',   'aaa',  '0..3' ],
        [ 'a{,inf}b',       'aab',  '0..3' ],
        [ 'a{,INF}',        'aaa',  '0..3' ],
        [ 'ab{2,inf}',      'abbb', '0..4' ],
        [ '\\d{2,inf}',       '123',  '0..3' ],
        [ 'a{1,inf}?',      'aaa',  '0..1' ],
        [ 'a{1,inf}+a',     'aaa',  'miss' ],
        [ "a{2,$infinity}", 'aaa',  '0..3' ],
        [ "a{,$infinity}b", 'aab',  '0..3' ],
        [ "a{1,$infinity}?", 'aaa', '0..1' ],
        [ '\\N{2,inf}',       'ab',   '0..2' ],
        [ '(?:\\N){2,inf}',   'ab',   '0..2' ],
    );

    for my $case (@cases) {
        my ($pattern, $subject, $want) = @$case;
        my $label = $pattern;
        $label =~ s/\N{U+221E}/<infinity>/g;
        my $rx = eval { use re 'nurex'; qr/$pattern/ };
        my $got = $rx && $subject =~ $rx ? "$-[0]..$+[0]" : 'miss';
        is($got, $want, "nurex /$label/ on $subject");
    }

    for my $pattern ('a{2,inf}', 'a{,inf}', 'a{2,INF}') {
        my $rx = eval { no re 'nurex'; qr/$pattern/ };
        ok($rx && $pattern =~ $rx, "the old compiler reads /$pattern/ as text");
    }

    for my $pattern ('a{inf}', 'a{inf,}', 'a{inf,inf}',
                     'a{2,infinity}', 'a{2,\\x{221E}}', 'a{2,\\N{U+221E}}') {
        my $rx = eval { use re 'nurex'; qr/$pattern/ };
        my $subject = $pattern;
        $subject =~ s/\\x\{221E\}|\\N\{U\+221E\}/$infinity/;
        ok($rx && $subject =~ $rx, "nurex reads /$pattern/ as text");
    }

    my $bytes = "a{2,\xE2\x88\x9E}";
    my $rx = eval { use re 'nurex'; qr/$bytes/ };
    ok($rx && $bytes =~ $rx, 'UTF-8 bytes in a byte pattern are literal');

    my $non_ascii = "a{2,\N{U+0131}nf}";
    $rx = eval { use re 'nurex'; qr/$non_ascii/i };
    ok($rx && $non_ascii =~ $rx, 'a non-ASCII letter does not spell inf');

    my $pattern = 'a{2,inf}';
    $rx = eval { use re 'nurex'; qr/$pattern/ };
    like("$rx", qr/\{2,inf\}/, 'a compiled pattern keeps the written bound');
    my $spelling = "$rx";
    my $old = eval { no re 'nurex'; qr/$spelling/ };
    ok($old && 'a{2,inf}' =~ $old,
       'the old compiler reads the stringified bound as text');
    my $old_spelling = "$old";
    my $again = eval { use re 'nurex'; qr/$old_spelling/ };
    ok($again && 'aaa' =~ $again,
       'nurex reads the stringified old pattern as a count');

    for my $mode ('strict', 'lint') {
        my $error;
        {
            local $SIG{__WARN__} = sub {};
            eval "no warnings 'experimental::re_strict'; use re 'nurex'; "
               . "use re '$mode'; qr/\$pattern/";
            $error = $@;
        }
        is($error, '', "nurex accepts an infinite upper bound under $mode");
    }

    $pattern = 'a{2,inf}{3}';
    my $error = eval { use re 'nurex'; qr/$pattern/; '' } || $@;
    like($error, qr/^Nested quantifiers/, 'a following count is nested');

    for my $bad ('a{inf}', 'a{inf,}', 'a{inf,inf}', 'a{2,infinity}',
                 'a{2,\\x{221E}}', $non_ascii) {
        my $label = $bad;
        $label =~ s/\N{U+0131}/<dotless-i>/g;
        my $rx = eval {
            no warnings 'experimental::re_strict';
            use re 'nurex';
            use re 'strict';
            qr/$bad/i;
        };
        ok(!$rx && $@ =~ /^Unescaped left brace/,
           "strict nurex rejects /$label/");
    }

    for my $literal ('{2,inf}', '[a{2,inf}]', 'a\\{2,inf\\}') {
        local $SIG{__WARN__} = sub {};
        my $rx = eval {
            no warnings 'experimental::re_strict';
            use re 'nurex';
            use re 'strict';
            qr/$literal/;
        };
        ok($rx, "strict nurex accepts /$literal/");
    }

    fresh_perl_is(<<'PROG', 'hash', {},
        use re 'nurex';
        no warnings;
        my %a = (inf => 'b');
        my $a = 'a';
        print 'b' =~ /$a{2,inf}/ ? 'hash' : 'other';
PROG
                  'the tokenizer reads the brace as a hash subscript');

    fresh_perl_is(<<'PROG', 'match', {},
        use re 'nurex';
        no warnings;
        my $a = 'a';
        print 'aaa' =~ /${a}{2,inf}/ ? 'match' : 'miss';
PROG
                  'braces after a delimited variable reach the compiler');
    fresh_perl_like(<<'PROG', qr/Unknown charname/, { stderr => 1 },
        use re 'nurex';
        /\N{2,inf}/;
PROG
                    'the tokenizer reads a literal N brace as a name');
    fresh_perl_like(<<'PROG', qr/Bareword "inf" not allowed/, { stderr => 1 },
        use strict;
        use re 'nurex';
        my $a = 'a';
        my %a;
        /$a{2,inf}/;
PROG
                    'strict subs applies to the hash subscript');
}

done_testing();
