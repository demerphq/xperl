#!perl
# The builtin DH parameters are loaded for each server context and freed
# once the context holds them, rather than kept as one DH* for the life of
# the program.

use strict;
use warnings;
use Test::More;
use IO::Socket::SSL;

my $cert = 't/certs/server-cert.pem';
my $key  = 't/certs/server-key.pem';

# Ask for a DHE-only cipher so that a handshake succeeds only when the
# server context has DH parameters.
my $cipher = 'DHE-RSA-AES128-GCM-SHA256';
my %tls12 = ( SSL_version => 'TLSv1_2', SSL_cipher_list => $cipher );

my $probe = Net::SSLeay::CTX_new();
my $have_dhe = $probe && Net::SSLeay::CTX_set_cipher_list($probe, $cipher);
Net::SSLeay::CTX_free($probe) if $probe;
plan skip_all => "OpenSSL does not offer $cipher" unless $have_dhe;

sub server_ctx {
    my %args = @_;
    return IO::Socket::SSL::SSL_Context->new(
	SSL_server    => 1,
	SSL_cert_file => $cert,
	SSL_key_file  => $key,
	%tls12,
	%args,
    );
}

# Run a TLS 1.2 handshake between two contexts through memory BIOs and
# return the negotiated cipher, or undef if the handshake fails.
sub handshake {
    my ($server_ctx) = @_;
    my $client_ctx = IO::Socket::SSL::SSL_Context->new(
	SSL_verify_mode => SSL_VERIFY_NONE,
	%tls12,
    ) or die "client context: $SSL_ERROR";

    my %end;
    for ([ server => $server_ctx ], [ client => $client_ctx ]) {
	my ($name, $ctx) = @$_;
	my $ssl = Net::SSLeay::new($ctx->{context}) or die "SSL_new";
	my $in  = Net::SSLeay::BIO_new(Net::SSLeay::BIO_s_mem());
	my $out = Net::SSLeay::BIO_new(Net::SSLeay::BIO_s_mem());
	Net::SSLeay::set_bio($ssl, $in, $out);
	if ($name eq 'server') {
	    Net::SSLeay::set_accept_state($ssl);
	} else {
	    Net::SSLeay::set_connect_state($ssl);
	}
	$end{$name} = { ssl => $ssl, in => $in, out => $out };
    }

    my $done;
    for (1 .. 20) {
	my $ok = 1;
	for my $name (qw(client server)) {
	    my $rv = Net::SSLeay::do_handshake($end{$name}{ssl});
	    $ok = 0 if $rv != 1;
	}
	last if $done = $ok;

	# Move whatever each side wrote to the other side's input.
	my $moved = 0;
	for ([ client => 'server' ], [ server => 'client' ]) {
	    my ($from, $to) = @$_;
	    while (1) {
		my $buf = Net::SSLeay::BIO_read($end{$from}{out});
		last unless defined $buf && length $buf;
		Net::SSLeay::BIO_write($end{$to}{in}, $buf);
		$moved++;
	    }
	}
	last unless $moved;
    }
    my $got = $done ? Net::SSLeay::get_cipher($end{server}{ssl}) : undef;

    Net::SSLeay::free($_->{ssl}) for values %end;
    return $got;
}

# SSL_Context->new merges the defaults into a hash passed by reference,
# which shows what the default SSL_dh is. A plain number there would be
# a DH* that nothing frees.
{
    my %args = (
	SSL_server    => 1,
	SSL_cert_file => $cert,
	SSL_key_file  => $key,
	%tls12,
    );
    my $ctx = IO::Socket::SSL::SSL_Context->new(\%args);
    ok $ctx, 'server context with the builtin DH parameters';
    ok ref $args{SSL_dh}, 'default SSL_dh is not a long-lived DH*';
    is handshake($ctx), $cipher, 'builtin DH parameters allow DHE';
}

# Each context gets usable parameters, not a pointer an earlier context
# freed.
for my $round (1, 2) {
    is handshake(server_ctx()), $cipher,
	"fresh builtin DH parameters, context $round";
}

{
    my $ctx = server_ctx(SSL_dh => undef);
    ok $ctx, 'server context without DH parameters';
    is handshake($ctx), undef, 'SSL_dh => undef disables DHE';
}

# A DH* given by the caller remains the caller's to free.
{
    my $bio = Net::SSLeay::BIO_new(Net::SSLeay::BIO_s_mem());
    Net::SSLeay::BIO_write($bio, <<'DH');
-----BEGIN DH PARAMETERS-----
MIIBCAKCAQEAr8wskArj5+1VCVsnWt/RUR7tXkHJ7mGW7XxrLSPOaFyKyWf8lZht
iSY2Lc4oa4Zw8wibGQ3faeQu/s8fvPq/aqTxYmyHPKCMoze77QJHtrYtJAosB9SY
CN7s5Hexxb5/vQ4qlQuOkVrZDiZO9GC4KaH9mJYnCoAsXDhDft6JT0oRVSgtZQnU
gWFKShIm+JVjN94kGs0TcBEesPTK2g8XVHK9H8AtSUb9BwW2qD/T5RmgNABysApO
Ps2vlkxjAHjJcqc3O+OiImKik/X2rtBTZjpKmzN3WWTB0RJZCOWaLlDO81D01o1E
aZecz3Np9KIYey900f+X7zC2bJxEHp95ywIBAg==
-----END DH PARAMETERS-----
DH
    my $dh = Net::SSLeay::PEM_read_bio_DHparams($bio);
    Net::SSLeay::BIO_free($bio);
    ok $dh, 'read DH parameters';

    is handshake(server_ctx(SSL_dh => $dh)), $cipher, 'caller-supplied DH*';
    is handshake(server_ctx(SSL_dh => $dh)), $cipher,
	'caller-supplied DH* still valid after the first context';
    Net::SSLeay::DH_free($dh);
}

# A server context made in END or during global destruction must still
# get valid parameters; a long-lived DH* freed at exit would be gone.
SKIP: {
    skip 'needs a forking pipe open', 1 if $^O eq 'MSWin32';

    my $code = <<'CODE';
use IO::Socket::SSL;

sub late_context {
    my $ctx = IO::Socket::SSL::SSL_Context->new(
	SSL_server    => 1,
	SSL_cert_file => 't/certs/server-cert.pem',
	SSL_key_file  => 't/certs/server-key.pem',
    );
    print $ctx ? "ok\n" : "failed: $IO::Socket::SSL::SSL_ERROR\n";
}

sub Late::DESTROY { late_context() }
our $late = bless {}, 'Late';
END { late_context() }
CODE

    my @inc = map { "-I$_" } grep { !ref } @INC;
    open my $fh, '-|', $^X, @inc, '-e', $code
	or die "cannot run $^X: $!";
    my $out = do { local $/; <$fh> };
    close $fh;
    is $out, "ok\nok\n", 'server contexts in END and global destruction';
}

done_testing;
