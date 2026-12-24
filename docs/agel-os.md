# Agel OS

UltimateAgel as an operating system: the Rust seed of Agel over an unmodified
seL4 kernel, on QEMU's `virt` machine and on the Raspberry Pi 4. You talk to
it; it grows programs and changes its own source while it runs.

```sh
scripts/build-os.sh virt            # the image and its disk
scripts/agel-model.py               # a model for it: --with claude, codex or ollama
scripts/run-os.sh                   # http://127.0.0.1:4750
scripts/test-os.py virt             # all of the below, with a scripted model
```

`agel-model.py` answers with this computer's Claude Code or Codex login, or
with a model that runs here in Ollama. Any OpenAI-compatible server on port
4800 does instead; the address is in `/home/.ultimate/settings.json` on the
disk.

## What runs

Six protection domains over the kernel the seL4 Foundation published. Each
holds what [`boot/os/systems`](../boot/os/systems) gives it and nothing else.

| Domain | Holds | Does |
|---|---|---|
| `clock` | nothing | wakes the others 100 times a second, on seL4's own scheduling; needs no timer driver |
| `console` | the UART | prints for the world and the keeper, passes on what is typed |
| `disk` | the block device | moves sectors; refuses writes outside the store's two halves |
| `net` | the network device, or a serial link | TCP/IP (smoltcp), DHCP, DNS; the world sees sockets, not packets |
| `world` | no device | Agel, and in it all of UltimateAgel |
| `keeper` | the world's fault capability | restarts the world when it faults, panics or is silent for ten minutes |

The world is the third implementation of the [host contract](host-contract.md),
after `agel-host` and the Nim seed, so UltimateAgel's source is the same here
as on a Mac: the 19 000 lines under `ultimate/`, evaluated from the disk.
What differs is that there are no processes. A program answers 127, as a
shell does for one that is not installed, and callers take the way they have
without it. So `bash`, git, worktrees, the lander, Claude Code's CLI and
everything else that starts a program does not work on Agel OS.

**Files** are in memory over an append-only log (`crates/agel-store`). A
change is on the disk before it is visible. The test cuts the power after
every sector write of a run that crosses several compactions, and each time
the change under way is there whole or not at all, and all before it are.

## How it changes itself

There are three ways, by how much is at stake.

1. **A program** (the `program` tool, [`extensions/programs.agel`](../ultimate/extensions/programs.agel);
   also in UltimateAgel on any other host). For "make me a counter": two pure
   functions over plain data, `view` and `act`. It runs in a fresh world with
   a fuel limit and without file, network or process words, so it can neither
   hang the system nor reach into it. Before it is live, its checks must
   answer `#t`, its first view must draw, each button in it is pressed once,
   and a new version must draw the state the last one left. Then it is on the
   Programs page at once, and `undo` goes back a version. Using it calls no
   model.
2. **The core's own source** (`edit` under `/ultimate`, then `(restart)`).
   The candidate must pass UltimateAgel's self-test in a fresh world. It then
   serves on trial for 20 seconds; only a core that got through its trial
   becomes the good one. A candidate that fails the self-test, fails while
   running, or brings the domain down is replaced by the last good core, and
   the agent that made it is told what happened.
3. **The Rust under it** (drivers, evaluator, keeper) cannot be changed from
   inside: that takes a compiler, which this system does not run. On a
   computer, UltimateAgel already rebuilds and gates its own host
   (`(rebuild-host)`); doing the same for this image, with two image slots on
   the disk, is not started.

What a bad change can and cannot do rests on the kernel, not on the agent's
good behaviour. The seed the disk was made with lies outside what the disk
domain lets the world write, and the keeper is a domain the world has no
capability to. After repeated crashes the keeper's restarts go back to the
last good core, and then to the seed's.

The idea that an application is a running Lisp image grown by talking to it,
where an accepted definition is an ordinary function and calling it needs no
model, is Geoffrey Huntley's ([ghuntley.com/lisp](https://ghuntley.com/lisp/)).
Trial before trust for a new version, one process per device, and an honest
table of what ran where are taken from
[VioletOS](https://github.com/Immortal-Protocols/VioletOS), a phone OS on seL4.

## What has run where

| | QEMU `virt` | QEMU `raspi4b` | Raspberry Pi 4 | A phone |
|---|---|---|---|---|
| Boots, serves UltimateAgel's UI | yes | yes | not tried | no port |
| Sixty connections, half cut off, then a whole page | yes | yes | not tried | |
| A program grown from one sentence, live and pressed | yes | yes | not tried | |
| Changes its own source, restarts on it, proves itself | yes | yes | not tried | |
| Power cut: core, program and state come back | yes | yes | not tried | |
| A change that does not read is refused, and the agent told | yes | yes | not tried | |
| A change that exhausts the domain is rolled back by the keeper | yes | yes | not tried | |
| Network | virtio and TCP/IP | the serial link | the serial link, untried | |
| Restart after ten silent minutes | not tested | not tested | | |

"Yes" is a step of `scripts/test-os.py` with a scripted model, on 2026-12-23.
A frontier model has not been tried on it yet. With Qwen3 30B, a model that ran
on the same Mac, the whole loop worked but the request was not met: asked for
a habit tracker, it wrote Agel with small mistakes, and in seven tries each
was refused with the reason and none went live. What those refusals failed to
say was fixed on the way: the tool now shows a whole example, and a call with
a bracket missing hears which form was left open.

QEMU's `raspi4b` has no firmware, and its interrupt controller no secure side,
which seL4's Raspberry Pi kernel needs. `test-os.py` turns that side on and
runs [`firmware/raspi4-stub.S`](../boot/os/firmware/raspi4-stub.S), which does
what the board's own firmware does before it starts a kernel.

## On a Raspberry Pi 4

```sh
scripts/build-os.sh raspi4
```

prints an image and a disk. The disk has two partitions: the first is for you
to format as FAT32, with the firmware files (`start4.elf`, `fixup4.dat`,
`bcm2711-rpi-4-b.dtb`), the image as `agel-os.img`, and a `config.txt` of

```text
arm_64bit=1
enable_uart=1
dtoverlay=uart3
kernel=agel-os.img
kernel_address=0x10000000
```

The second is the store. Two serial cables (3.3 V) go to the computer:

- the console, GPIO 14 and 15, 115200 baud;
- the network link, GPIO 4 and 5, with `scripts/agel-link.py /dev/cu.usbserial-…`
  running. It carries the sockets, so the UI is on the computer at
  http://127.0.0.1:4747 and the model is the computer's.

A Pi has no calendar clock. The system takes the time from the link before it
starts, and without the link goes on from the last time it knew.

The board's own Ethernet (GENET) and Wi-Fi have no driver yet. An Ethernet
driver is the next piece of work here, and it needs the board: QEMU's model
has no GENET to test one on. The seL4 release this uses has no Raspberry Pi 5
configuration.

## Toward a phone

Nothing here has run on a phone. What a phone needs, in order:

1. **A phone whose bootloader unlocks and whose chip seL4 boots on.** VioletOS
   reports both for the **Motorola Moto G Pure (XT2163DL)** and the **Moto G
   Play 2024 (XT2413-2)**, with drivers under the MIT license. They are the
   phones to buy. The exact model numbers matter; other variants have other
   chips. The installation erases the phone. Xiaomi limits unlocking by
   account, waiting time and region, and we found no seL4 port for its chips.
2. **A Microkit board for the chip**, built from seL4's source: the published
   SDK has none for a phone. That gives up one property of the Pi image, that
   the kernel is the published one byte for byte.
3. **Drivers as domains**, in this order: screen (the bootloader's framebuffer
   first), touch, storage, USB for the link, then Wi-Fi. `console`, `disk`
   and `net` keep their protocols, so `world` does not change.
4. **A way to draw without a browser.** Programs already answer a tree of
   nodes rather than HTML, so a native renderer can draw them; UltimateAgel's
   own pages are HTML, and would need a browser engine or a second renderer.

## What it does not claim

- seL4's proofs cover particular configurations. The Microkit builds used
  here are not one of them, and the domains above the kernel are ordinary
  Rust and Agel, tested, not verified.
- There is no TLS. The model, and anything else on the network, is reached in
  plain text, so today through a computer you trust on the same cable or LAN.
- Whoever may connect may tell the agents what to do. `AGEL_OS_ALLOW` in
  `/os/env` lists who may, by address: by default only the gateway, which
  under an emulator or over the link is the computer itself.
- There is one user, and one world: the agents are not isolated from each
  other by the kernel.
