#!/bin/sh
# Run Agel OS under QEMU: UltimateAgel's web UI on http://127.0.0.1:PORT, its
# console on this terminal. ctrl-a x quits.
#
#   scripts/run-os.sh [PORT]                  build if needed, keep the disk
#   AGEL_OS_DISK=FILE scripts/run-os.sh       another disk
set -eu
port=${1:-4750}
project_dir=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
built="$project_dir/target/os/virt"
image="$built/agel-os.img"
disk=${AGEL_OS_DISK:-$project_dir/target/os/my-disk.img}
test -f "$image" || "$project_dir/scripts/build-os.sh" virt >/dev/null
test -f "$disk" || cp "$built/disk.img" "$disk"
printf 'UltimateAgel: http://127.0.0.1:%s (a few seconds after "Ultimate:" below)\n' "$port" >&2
exec qemu-system-aarch64 \
  -machine virt,virtualization=on -cpu cortex-a53 -m 2G \
  -global virtio-mmio.force-legacy=false \
  -display none -monitor none -serial "${AGEL_OS_SERIAL:-mon:stdio}" -no-reboot \
  -device "loader,file=$image,addr=0x70000000,cpu-num=0" \
  -drive "if=none,format=raw,id=disk,cache=${AGEL_OS_CACHE:-writeback},file=$disk" \
  -device virtio-blk-device,drive=disk,bus=virtio-mmio-bus.0 \
  -netdev "user,id=net,hostfwd=tcp:127.0.0.1:$port-:4747" \
  -device virtio-net-device,netdev=net,bus=virtio-mmio-bus.8
