use strict; use warnings; no warnings 'portable';
# AES-256-GCM as node's createCipheriv('aes-256-gcm') with a 12-byte nonce:
# openssl does the AES (the CTR stream from counter 2, E(0) for H, E(J0)
# for the tag); GHASH is here, 4 bits at a time (Shoup's tables).
#   perl cloud-gcm.pl key <info>              HKDF-SHA256 (secret on stdin, salt CLOUD_SALT) -> 32-byte key, hex
#   perl cloud-gcm.pl enc <keyhex> <aad> <in> <out>   out: nonce | ciphertext | tag
#   perl cloud-gcm.pl dec <keyhex> <aad> <in> <out>   exit 3: failed verification
use Digest::SHA qw(hmac_sha256);
my $cmd = shift @ARGV;
if ($cmd eq 'key') {
  my $secret = <STDIN>; $secret = '' unless defined $secret; chomp $secret;
  my $prk = hmac_sha256($secret, $ENV{CLOUD_SALT});
  print unpack('H*', hmac_sha256($ARGV[0] . chr(1), $prk)); exit 0;
}
my ($keyhex, $aad, $in, $out) = @ARGV;
sub slurp { local $/; open my $f, '<', $_[0] or die "$_[0]: $!"; binmode $f; my $d = <$f>; defined $d ? $d : '' }
sub spit { open my $f, '>', $_[0] or die "$_[0]: $!"; binmode $f; print $f $_[1]; close $f or die }
sub ecb { # AES-256 of 16-byte blocks
  my $t = "$out.blk"; spit($t, $_[0]);
  system('openssl', 'enc', '-aes-256-ecb', '-nopad', '-K', $keyhex, '-in', $t, '-out', "$t.o") == 0 or die 'openssl ecb';
  my $r = slurp("$t.o"); unlink $t, "$t.o"; $r
}
sub ctr { # the GCM stream: counter block nonce|00000002 onward
  my ($nonce, $from, $to) = @_;
  system('openssl', 'enc', '-aes-256-ctr', '-K', $keyhex, '-iv', unpack('H*', $nonce . pack('N', 2)), '-in', $from, '-out', $to) == 0 or die 'openssl ctr';
}
my (@th, @tl);
my @rem = map { $_ << 48 } (0x0000,0x1C20,0x3840,0x2460,0x7080,0x6CA0,0x48C0,0x54E0,0xE100,0xFD20,0xD940,0xC560,0x9180,0x8DA0,0xA9C0,0xB5E0);
sub init_h {
  my ($vh, $vl) = unpack('Q>Q>', $_[0]);
  @th = (0) x 16; @tl = (0) x 16;
  ($th[8], $tl[8]) = ($vh, $vl);
  for my $i (4, 2, 1) {
    my $t = ($vl & 1) ? 0xE100000000000000 : 0;
    $vl = (($vh << 63) & 0xFFFFFFFFFFFFFFFF) | ($vl >> 1); $vh = ($vh >> 1) ^ $t;
    ($th[$i], $tl[$i]) = ($vh, $vl);
  }
  for my $i (3, 5, 6, 7) { my ($a, $b) = $i == 3 ? (2, 1) : $i == 5 ? (4, 1) : $i == 6 ? (4, 2) : (4, 3); $th[$i] = $th[$a] ^ $th[$b]; $tl[$i] = $tl[$a] ^ $tl[$b] }
  for my $i (1 .. 7) { $th[8 + $i] = $th[8] ^ $th[$i]; $tl[8 + $i] = $tl[8] ^ $tl[$i] }
}
my ($xh, $xl) = (0, 0);
sub ghash_block { # X = (X ^ block) * H
  my ($bh, $bl) = unpack('Q>Q>', $_[0]);
  my @x = unpack('C16', pack('Q>Q>', $xh ^ $bh, $xl ^ $bl));
  my $n = $x[15]; my ($zh, $zl) = ($th[$n & 15], $tl[$n & 15]); my $hi = $n >> 4;
  for (my $c = 15; ; ) {
    my $r = $zl & 15; $zl = (($zh << 60) & 0xFFFFFFFFFFFFFFFF) | ($zl >> 4); $zh = ($zh >> 4) ^ $rem[$r];
    $zh ^= $th[$hi]; $zl ^= $tl[$hi];
    last if --$c < 0;
    $n = $x[$c]; $hi = $n >> 4;
    $r = $zl & 15; $zl = (($zh << 60) & 0xFFFFFFFFFFFFFFFF) | ($zl >> 4); $zh = ($zh >> 4) ^ $rem[$r];
    $zh ^= $th[$n & 15]; $zl ^= $tl[$n & 15];
  }
  ($xh, $xl) = ($zh, $zl);
}
sub ghash_data { my $d = $_[0]; my $n = length $d; for (my $i = 0; $i < $n; $i += 16) { my $b = substr($d, $i, 16); $b .= "\0" x (16 - length $b) if length $b < 16; ghash_block($b) } }
sub tag { # over aad and ciphertext, with E(J0)
  my ($nonce, $ct) = @_;
  my $blocks = ecb(("\0" x 16) . $nonce . pack('N', 1));
  init_h(substr($blocks, 0, 16)); ($xh, $xl) = (0, 0);
  ghash_data($aad); ghash_data($ct);
  ghash_block(pack('Q>Q>', length($aad) * 8, length($ct) * 8));
  pack('Q>Q>', $xh, $xl) ^ substr($blocks, 16, 16)
}
if ($cmd eq 'enc') {
  open my $r, '<', '/dev/urandom' or die; binmode $r; read($r, my $nonce, 12) == 12 or die; close $r;
  ctr($nonce, $in, "$out.ct");
  my $ct = slurp("$out.ct"); unlink "$out.ct";
  spit($out, $nonce . $ct . tag($nonce, $ct)); exit 0;
}
if ($cmd eq 'dec') {
  my $d = slurp($in);
  exit 3 if length($d) < 28;
  my ($nonce, $ct, $t) = (substr($d, 0, 12), substr($d, 12, length($d) - 28), substr($d, -16));
  exit 3 unless tag($nonce, $ct) eq $t;
  spit("$out.ct", $ct); ctr($nonce, "$out.ct", $out); unlink "$out.ct"; exit 0;
}
die "gcm.pl: $cmd?";
