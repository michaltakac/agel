#!/bin/sh
# Stores one image for the model (images.agel):
#   sh image-fit.sh FILE DIR MAXPX MAXBYTES
# Detects PNG, JPEG, GIF or WebP from the bytes, shrinks what is over MAXPX
# on its longest side or over MAXBYTES (sips, else ImageMagick, else ffmpeg),
# and writes DIR/<hash>-<W>x<H>.<ext> and its base64 beside it. Prints
#   NAME WIDTH HEIGHT ORIGINAL-WIDTH ORIGINAL-HEIGHT
# or "none REASON" (exit 0 both ways).
set -eu
src=$1 dir=$2 max=$3 limit=$4
size_of() { perl -e '
  open(F, "<", $ARGV[0]) or exit; binmode F; read F, my $h, 32;
  my ($t, $w, $h2) = ("", 0, 0);
  if ($h =~ /^\x89PNG\r\n\x1a\n/) { $t = "png"; ($w, $h2) = unpack "NN", substr($h, 16, 8) }
  elsif ($h =~ /^GIF8/) { $t = "gif"; ($w, $h2) = unpack "vv", substr($h, 6, 4) }
  elsif ($h =~ /^RIFF....WEBP/s) { $t = "webp"; my $k = substr($h, 12, 4);
    if ($k eq "VP8X") { $w = 1 + unpack("V", substr($h, 24, 3) . "\0"); $h2 = 1 + unpack("V", substr($h, 27, 3) . "\0") }
    elsif ($k eq "VP8L") { my $b = unpack "V", substr($h, 21, 4); $w = 1 + ($b & 0x3fff); $h2 = 1 + (($b >> 14) & 0x3fff) }
    else { ($w, $h2) = map { $_ & 0x3fff } unpack "vv", substr($h, 26, 4) } }
  elsif ($h =~ /^\xff\xd8\xff/) { $t = "jpg"; seek F, 2, 0;
    while (read(F, my $m, 4) == 4) { my ($ff, $c, $n) = unpack "CCn", $m; last if $ff != 255;
      if ($c >= 0xc0 && $c <= 0xcf && $c != 0xc4 && $c != 0xc8 && $c != 0xcc) { read F, my $d, 5; ($h2, $w) = unpack "x n n", $d; last }
      seek F, $n - 2, 1 } }
  print "$t $w $h2\n" if $t && $w && $h2' "$1"; }
bytes_of() { wc -c < "$1" | tr -d ' '; }
[ -f "$src" ] || { echo "none no such file"; exit 0; }
# shellcheck disable=SC2046
set -- $(size_of "$src")
[ $# = 3 ] || { echo "none not a PNG, JPEG, GIF or WebP image"; exit 0; }
ext=$1 ow=$2 oh=$3
mkdir -p "$dir"
tmp=$(mktemp -d "$dir/fit.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cur=$tmp/in.$ext
cp "$src" "$cur"
long=$ow
[ "$oh" -le "$long" ] || long=$oh
shrink() { # px ext
  out=$tmp/out-$1.$2
  fmt=png
  [ "$2" = png ] || fmt=jpeg
  if command -v sips > /dev/null 2>&1; then
    sips -s format $fmt -s formatOptions 80 -Z "$1" "$tmp/in."* --out "$out" > /dev/null 2>&1 || true
  fi
  for m in magick convert; do
    if [ ! -s "$out" ] && command -v $m > /dev/null 2>&1; then
      $m "$(echo "$tmp"/in.*)[0]" -resize "${1}x${1}>" -quality 80 "$out" > /dev/null 2>&1 || true
    fi
  done
  if [ ! -s "$out" ] && command -v ffmpeg > /dev/null 2>&1; then
    ffmpeg -v error -y -i "$(echo "$tmp"/in.*)" -frames:v 1 \
      -vf "scale=w='min($1,iw)':h='min($1,ih)':force_original_aspect_ratio=decrease" "$out" < /dev/null > /dev/null 2>&1 || true
  fi
  [ -s "$out" ] || return 1
  cur=$out ext=$2
}
if [ "$long" -gt "$max" ] || [ "$(bytes_of "$cur")" -gt "$limit" ]; then
  px=$max
  [ "$long" -ge "$px" ] || px=$long
  first=png
  [ "$ext" != jpg ] || first=jpg
  shrink "$px" $first || true
  while [ "$(bytes_of "$cur")" -gt "$limit" ] && [ "$px" -gt 200 ]; do
    shrink "$px" jpg || break
    px=$((px * 3 / 4))
  done
fi
if [ "$(bytes_of "$cur")" -gt "$limit" ]; then
  echo "none too large to send, and no tool here (sips, ImageMagick, ffmpeg) could shrink it"
  exit 0
fi
# shellcheck disable=SC2046
set -- $(size_of "$cur")
name=$({ shasum -a 256 "$cur" 2> /dev/null || sha256sum "$cur"; } | cut -c1-20)-$2x$3.$ext
if [ ! -s "$dir/$name.b64" ]; then
  base64 < "$cur" | tr -d '\n' > "$tmp/b64"
  mv "$cur" "$dir/$name"
  mv "$tmp/b64" "$dir/$name.b64"
fi
echo "$name $2 $3 $ow $oh"
