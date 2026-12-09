#!/bin/sh
# The desktop on QEMU's Raspberry Pi 4: the graphics kernel as a flat image,
# a card holding the desktop's fonts, sprites and a C program, the frame
# read back through QEMU's screendump.
set -eu
if ! qemu-system-aarch64 -machine help | grep -q '^raspi4b'; then
  printf '%s\n' 'Agel desktop on the Raspberry Pi 4: skipped, this QEMU has no raspi4b machine'
  exit 0
fi
image=$(./scripts/build-kernel.sh raspi4 --features native-graphics | tail -n 1)
hello=$(./scripts/build-c-program.sh hello aarch64 | tail -n 1)
card=$(mktemp "${TMPDIR:-/tmp}/agel-pi-card.XXXXXX")
trap 'rm -f "$card"' EXIT HUP INT TERM
dd if=/dev/zero of="$card" bs=1048576 count=64 2>/dev/null
for asset in boot/desktop/assets/*; do
  name=$(basename "$asset")
  python3 ./scripts/install-asset.py "$card" "${name%.*}" "$asset" >/dev/null
done
python3 ./scripts/install-program.py "$card" c-hello "$hello" >/dev/null
test -s "$image" || { printf '%s\n' "Agel desktop on the Raspberry Pi 4: no kernel image built" >&2; exit 1; }
if ! python3 ./scripts/test-raspi4-desktop.py "$image" "$card"; then
  # Say where it stopped: the image, then 20 s of the board's own serial
  # output and QEMU's guest errors, then the CPU's registers.
  printf '%s\n' "--- diagnostics: $(qemu-system-aarch64 --version | head -n 1)" >&2
  ls -l "$image" >&2; (sha256sum "$image" 2>/dev/null || shasum -a 256 "$image") >&2
  log=$(mktemp "${TMPDIR:-/tmp}/agel-pi-log.XXXXXX")
  (sleep 20; printf 'info registers\nquit\n') | qemu-system-aarch64 -machine raspi4b -display none \
    -serial file:"$log" -monitor stdio -d guest_errors,unimp \
    -drive "file=$card,if=sd,format=raw" -kernel "$image" 2>&1 | grep -v "^Q[0-9]\|^FPCR\|^ *$" | tail -n 120 >&2
  printf '%s\n' "--- serial (first 2000 bytes)" >&2; head -c 2000 "$log" >&2; rm -f "$log"
  exit 1
fi
