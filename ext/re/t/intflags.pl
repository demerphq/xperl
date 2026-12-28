use re 'Debug' => qw(DUMP FLAGS);
our $count;
my $code= '(?{$count++})';
my @p= (
    qr/(foo)(?1)?/,
    qr/(??{ "a" })/,
    qr/(foo)(?=(?1))/,
    qr/\Gfoo/,
    qr/.*foo/,
    qr/^foo/,
    qr/foo$/,
    qr/(foo(*THEN)bar|food)/,
    qr/a.*b.*/,
    qr/a+\Gfoo/,
    qr/a(*COMMIT)b\Gc/,
    qr/a+/,
    qr/[ab]/,
    qr/[ \t\n]+/u,
    qr/\r\n?/,
    qr/(?<=\n)/,
    qr/^(\s*)$/s,
    do { use re 'eval'; qr/a$code/},
);

'a' =~ /(*clear_capture_mode:(??{ 'a' }))/;

print STDERR "-OK-\n";
