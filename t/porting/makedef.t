#!./perl -w

use TestInit qw(T);
use strict;

require './t/test.pl';

my $exports = runperl(
    switches => ['-Ilib'],
    progfile => './makedef.pl',
    args => ['PLATFORM=win32', 'CONFIG_H=win32/config_H.vc', 'CCTYPE=MSVC143'],
    nolib => 1,
    stderr => 1,
);

is($?, 0, 'makedef.pl generates the Windows export list') or diag $exports;
like($exports, qr/^\s+Perl_diag_append_alien_digit_warning$/m,
    'the regex extension helper is exported from the guarded entry');

done_testing();
