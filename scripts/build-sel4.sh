#!/bin/sh
# Build the Agel kernel contract as a Microkit system on an unmodified seL4
# kernel, and print the path to the bootable image.
#
# The Microkit SDK is a 66 MiB third-party download and is deliberately not
# vendored: scripts/microkit-sdk.sh finds it, or fetches the pinned release.
#
# Nothing here builds seL4 itself. That is the point: the kernel is the one the
# seL4 Foundation published, byte for byte, and ./scripts/sel4-manifest.sh
# records which one.
set -eu

board=${MICROKIT_BOARD:-qemu_virt_aarch64}
config=${MICROKIT_CONFIG:-release}

project_dir=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
crate_dir="$project_dir/boot/microkit"
build_dir="$project_dir/target/sel4"
mkdir -p "$build_dir"

sdk=$("$project_dir/scripts/microkit-sdk.sh")

board_dir="$sdk/board/$board/$config"
if ! test -d "$board_dir"; then
  printf '%s\n' "no such board configuration: $board_dir" >&2
  exit 1
fi

rustup target add aarch64-unknown-none-softfloat >/dev/null

# Each protection domain is linked by the SDK's own script against its prebuilt
# `libmicrokit`. The link arguments come last, so the archive resolves `_start`
# and `main` after the domain's own objects have already defined `init` and
# `notified`.
RUSTFLAGS="-C relocation-model=static \
 -C link-arg=-L$board_dir/lib \
 -C link-arg=-lmicrokit \
 -C link-arg=-T$board_dir/lib/microkit.ld"
export RUSTFLAGS

(cd "$crate_dir" && cargo build --release "$@")

# The system description names each program image with a `.elf` suffix, which
# is what the Microkit tool searches for; cargo does not add one.
domains="$build_dir/domains"
mkdir -p "$domains"
for domain in agel-serial agel-broker agel-recovery agel-world; do
  cp "$crate_dir/target/aarch64-unknown-none-softfloat/release/$domain" \
     "$domains/$domain.elf"
done

image="$build_dir/agel-sel4.img"
report="$build_dir/agel-sel4-report.txt"

"$sdk/bin/microkit" "$crate_dir/agel.system" \
  --search-path "$domains" \
  --board "$board" \
  --config "$config" \
  -o "$image" \
  -r "$report" >&2

printf '%s\n' "$image"
