# Probe for the MOP plan review: which CV an async body sees as itself.
# Run from the probe build:  ./perl -Ilib THIS_FILE
use v5.36;
use xperl;
use B ();
use Sub::Util qw(subname);

my ($inner, @frame);
async sub fetcher ($url) { $inner = __SUB__; @frame = caller(0); $url }
run(fetcher('x'));

my $factory = \&fetcher;
say 'factory is XS: ', (B::svref_2object($factory)->XSUB ? 'yes' : 'no');
say '__SUB__ is the factory: ', ($inner == $factory ? 'yes' : 'no');
say '__SUB__ is XS: ', (B::svref_2object($inner)->XSUB ? 'yes' : 'no'),
    '; name: ', subname($inner);
say 'caller(0) sub name inside the body: ', $frame[3];
say 'ASYNC_BODY of factory is __SUB__: ',
    (${ B::svref_2object($factory)->ASYNC_BODY } == ${ B::svref_2object($inner) } ? 'yes' : 'no');
