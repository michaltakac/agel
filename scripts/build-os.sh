#!/bin/sh
# Build Agel OS: UltimateAgel over protection domains on an unmodified seL4
# kernel. Prints the bootable image and the disk made for it.
#
#   scripts/build-os.sh [virt|raspi4]
set -eu

machine=${1:-virt}
config=${MICROKIT_CONFIG:-release}
project_dir=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
crate_dir="$project_dir/boot/os"
build_dir="$project_dir/target/os/$machine"

case "$machine" in
  virt) board=qemu_virt_aarch64; net=net ;;
  # The 2 GiB layout runs on every larger Pi 4 as well.
  raspi4) board=rpi4b_2gb; net=link ;;
  *) printf '%s\n' "usage: build-os.sh [virt|raspi4]" >&2; exit 2 ;;
esac

sdk=$("$project_dir/scripts/microkit-sdk.sh")
board_dir="$sdk/board/$board/$config"
rustup target add aarch64-unknown-none >/dev/null 2>&1
mkdir -p "$build_dir/domains"

invocation() {
  sed -n "s/.*\"$1\": *\([0-9][0-9]*\).*/\1/p" "$board_dir/invocations_all.json"
}
SEL4_IRQ_ACK=$(invocation IRQAckIRQ)
SEL4_TCB_WRITE_REGISTERS=$(invocation TCBWriteRegisters)
export SEL4_IRQ_ACK SEL4_TCB_WRITE_REGISTERS

(
  cd "$crate_dir"
  RUSTFLAGS="-C relocation-model=static -C link-arg=-L$board_dir/lib -C link-arg=-lmicrokit -C link-arg=-T$board_dir/lib/microkit.ld" \
    cargo build --release --quiet --target-dir "$project_dir/target/os/cargo-$machine" \
    --features "board-$machine" \
    --bin clock --bin console --bin disk --bin keeper --bin "$net" --bin world >&2
)
for domain in clock console disk keeper "$net" world; do
  cp "$project_dir/target/os/cargo-$machine/aarch64-unknown-none/release/$domain" \
    "$build_dir/domains/$domain.elf"
done

image="$build_dir/agel-os.img"
"$sdk/bin/microkit" "$crate_dir/systems/$machine.system" \
  --search-path "$build_dir/domains" --board "$board" --config "$config" \
  -o "$image" -r "$build_dir/report.txt" >&2

# QEMU's Pi has no firmware; this stands in for the part a kernel relies on.
if test "$machine" = raspi4; then
  clang=${AGEL_CLANG:-clang}
  if test -z "${AGEL_CLANG:-}" && test -x /opt/homebrew/opt/llvm/bin/clang; then
    clang=/opt/homebrew/opt/llvm/bin/clang
  fi
  "$clang" --target=aarch64-none-elf -nostdlib -fuse-ld=lld -Wl,-Ttext=0,--image-base=0,--oformat=binary \
    -o "$build_dir/firmware.bin" "$crate_dir/firmware/raspi4-stub.S" >&2
fi

# The disk: the core, and how this machine starts it.
(cd "$project_dir" && cargo build --release --quiet -p agel-store >&2)
files="$build_dir/files"
rm -rf "$files"
mkdir -p "$files"
cp -R "$crate_dir/files/." "$files/"
if test -d "$files/$machine"; then cp -R "$files/$machine/." "$files/"; fi
rm -rf "$files/virt" "$files/raspi4"
partition=
if test "$machine" = raspi4; then partition=--partition; fi
disk="$build_dir/disk.img"
# shellcheck disable=SC2086
"$project_dir/target/release/agel-os-disk" make "$disk" 256 $partition \
  "$files=/os" "$crate_dir/home=/home" "$project_dir/ultimate=/ultimate" >&2

printf '%s\n%s\n' "$image" "$disk"
