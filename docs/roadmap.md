# Roadmap

An item is **done** when the code exists on every surface the row names
and a repository test proves it. **Partial** identifies the remaining work,
and **open** marks work yet to start. The release history and trust model
are maintained separately. [Versioning](versioning.md) · [Threat model](threat-model.md)

## Exo evaluation and OS evolution

The [progress report](exo-progress-report.md) records the benchmark results
through v0.3.223. Recent releases check queued XP before switching
targets, read game updates between replay measurements, restore the
native reader self-rebuild, and score saved goals separately from guest
verdicts. A live fixed guest reported a stalled encounter while its server
save met the full 16 XP melee goal. [Queued XP](release-v0.3.219.md) ·
[Replay observations](release-v0.3.220.md) · [Reader rebuild](release-v0.3.221.md) ·
[Saved goal](release-v0.3.222.md)

The work below is ordered by what the next measured run depends on.

| Work | Status | Evidence required to close |
| --- | --- | --- |
| Reconcile live observations with saved outcomes | Partial | Capture and replay the missing melee updates, then validate the queued-XP and replay-observation changes in both matched 16 XP arms. Preserve separate guest and server verdicts, including failures and timeouts. |
| Measure useful in-session adaptation | Partial | Compare the same starting model, policy and tools with editing enabled or disabled. Require the edit to serve subsequent work and report task-level correctness, elapsed time and cost including retries. Record replay gains separately from live gains. |
| Complete adamant production from a fresh account | Partial | Staged smelting and banking through the anvil passed live. Join smelting and transport to the bank-and-forge route. Add normal-account resource acquisition and Smithing progression. Verify the finished item's provenance in both arms. |
| Scale combat, currency and quests to the Exo workloads | Partial | Train all required combat stats to the objective, measure coin accumulation over a matched active-time window, and run a multi-quest campaign with quest points and cost recorded for both arms. |
| Verify retained-policy transfer at task scale | Partial | Repeat completed tasks on distinct fresh accounts using verified donor lineage. Charge donor learning separately and include recipient recovery in elapsed time. |
| Complete model accounting | Partial | Reconcile provider dispatches, token usage, cached input, prices, retries and interrupted attempts against the protected guest journal. Publish coins per dollar only when the denominator is known and positive. |
| Expand the Agel-owned runtime | Partial | Extend the Agel evaluator and native backend beyond their demonstrated subsets. Verify guarded activation and reboot recovery for cells, programs, domains and kernel slots, then reduce the Rust runtime to the bootstrap and byte boundary. Keep game-specific policies in examples. |
| Compare directly with Exo | Open | Run a matched Exo arm with equivalent objectives, server access, tools, model settings and budgets. Repeat with recorded run order and report correctness, time, total cost and uncertainty. |

## The language and the hosted runtime

The current OSRS and runtime evolution work is tracked in
[`exo-programme.md`](exo-programme.md). Its first step, the Agel-written
version/diff/judge/replay/retry policy, is tested hosted and in an OS process
by `sh scripts/test-evolution.sh`. Protected `judge-log` bytes and an opt-in
Agel dispatch wrapper are tested by `sh scripts/test-judge-log.sh`.
Provider-wide Jev attempt accounting reaches guest storage in v0.3.5;
`sh scripts/test-judge-bridge.sh` checks reboot, resume and full-log denial.
`sh scripts/test-ledger.sh` adds framed recovery, growth beyond 64 KiB and
reserved result capacity in v0.3.6. Complete accounting after in-flight
crashes/device failure, guardian-only append authority
and full game experiments are still open; v0.3.12 adds native program activation
for new child executions, while durable guarded activation remains open.
The private OpenRune world and pre-login/cache wire client are verified
in v0.3.7. v0.3.8 adds Agel password login, game ciphers, movement,
stat/inventory observations and skill/item setup. `sh scripts/test-osrs-game.sh`
checks those live with a normal account and a separate administrator.
A native relay arrives in v0.3.16. v0.3.17 combines polling inference,
Agel stream services and a retained repair actor during a live connection.
The seeded planner probe has real-provider evidence; full task benchmarks remain open;
see [the setup and precise scope](osrs-client.md).
v0.3.18 adds a generic work profiler and a precommit probe for an agent-written
service cadence. The same Agel process records, measures and replays packet
bytes before an existing client uses the new policy. See the
[measured scope](release-v0.3.18.md).
`sh scripts/test-osrs-combat.sh` adds a live rat kill in v0.3.9, using Agel
NPC observations and attack packets, with exact Attack XP and persisted
Hitpoints XP checks. It does not complete the maximum-combat-stats workload.
`sh scripts/test-live-tools.sh` adds replay-gated tool activation in v0.3.10.
One running actor dispatches the new version without losing its mailbox or
history, and a live RuneScape connection survives the edit. Diagnosis and
the judge remain scripted fixtures; this does not measure model understanding.
v0.3.11 adds the application-neutral `agel/repair` actor. Real model-written
tools pass separate text judgments and held-out replay before activation.
Recorded controls, diagnoses, predictions, failures and judge costs are linked
in [the release notes](release-v0.3.11.md). It does not yet rewrite native
services or measure Exo task performance.
v0.3.12 adds Agel program-table management and real compiled program activation.
`sh scripts/test-native-evolution.sh` verifies contained native replay, refusal,
revert and retained executable images after reboot. The controller remains
running during edits. Existing service-domain state migration, canonical
activation recovery remain open. v0.3.13 connects the real model repair loop
to native activation in the same Agel controller. Its scheduler example
improves from 3/6 to 6/6 cases after independent judgment and compiled replay.
Paid attempts reach protected guest storage; complete model costs and Exo
comparisons remain open. See [the evidence and limits](release-v0.3.13.md).

v0.3.14 adds an Agel-written subset evaluator with versioned form dispatch.
A real model repairs a language form inside the OS; an existing closure sees
the new form while retaining its lexical value. Refusal/retry, runtime replay,
equivalent versions and guarded revert are verified. The version store is
archived in protected OS storage, without automatic canonical recovery.
See [the runtime contract](live-runtime.md) and [real evidence](release-v0.3.14.md).

v0.3.15 adds inert source-store checkpoints and explicit recovery in Agel.
Three native processes across three boots preserve active forms and old
versions, refuse a torn successor and an unsafe revert, then commit a safe
successor and guarded revert. This bounded example does not provide automatic
service discovery or domain/kernel recovery. See [the API](checkpoints.md) and
[native evidence and limits](release-v0.3.15.md).

v0.3.16 runs the Agel wire client inside its OS over a general TCP byte relay.
A fresh normal account logs in, observes skills/inventory and saves a walk at
1× XP. Agel owns buffering, keepalive policy and reusable standard crypto;
Rust supplies bootstrap memory and byte transport. This is a headless scripted
smoke, not an integrated model episode or Exo comparison. See
[the evidence](release-v0.3.16.md) and [byte-stream API](byte-stream.md).

| Line | Status | Proof and limits |
|---|---|---|
| Homoiconic reader, evaluator, atomic batches, versioned worlds with rollback | done | `cargo test --workspace`, `scripts/test-bootstrap.sh` |
| Lexical closures, hygienic template macros, modules, conditions and restarts | done | [`language-core.md`](language-core.md) |
| Capability-scoped effects with deterministic budgets | done | [`effect-sandbox.md`](effect-sandbox.md) |
| Agents with isolated heaps, typed protocols, supervision, event history, snapshots and replay | done | [`agent-runtime.md`](agent-runtime.md) |
| Transactional model requests to external providers with an audit log | done | [`model-agents.md`](model-agents.md); external providers only |
| Ed25519-signed portable images with a tamper-evident chain | done | `cargo run -q -p agel-image --example portable_image` |
| Evidence-carrying upgrades: a proposal runs in a zero-authority canary and is promoted or discarded atomically | done | `cargo run -q -p agel-verify --example safe_upgrade`; since v0.2.81 the digest binding evidence to a world state is SHA-256 over a canonical, versioned, length-delimited encoding of the state (`crates/agel-core/src/canon.rs`), pinned by a test vector |
| Standard library, metacircular evaluator, UI model, layout engine and vector renderer written in Agel | done | `scripts/test-kitchensink.sh`, `scripts/test-fixed-point.sh` |
| Managed JIT with an opt-in integer path | done | `cargo run --release -p agel-jit --example self_host` |
| The hosted agent runtime running inside a protection domain | done | `scripts/test-agel-process.sh`: `agel-core` without `std` and the standard library run as a loaded process (`:exec agel -- FILE`) with the desktop's effect words (`file-read`, `file-write`, `file-append`, `file-list`, `clock`, `console-log`, `exec`) over the process protocol, each behind a capability the evaluator checks, so an agent spawned without one cannot write a file; model requests stay pending for a host bridge as the desktop's do, and images remain a host tool |
| Room in the native evaluator for programs of kilobytes: 96 globals, 4,096 heap cells, 16 KiB of text, 10,000 steps, 48 call levels, 32 agents | done | `scripts/test-native-repl.sh`: recursion past the old depth, text of thousands of bytes, more globals than a postcard held; the evaluator domain keeps its own 4 MiB stack, moved clear of the shared page |
| Programs from files: the desktop loads Agel from its own filesystem (`:load-file`, `:load NAME` as `/NAME.agel`, `/init.agel` at boot), and an Agel form can write a program and load it | done | `scripts/test-programs.sh`: a form writes `tool.agel`, `:load-file` runs it, a failing form stops a load with the forms before it kept, and `/init.agel` runs at the next boot |
| A session in the OS: the loaded runtime reads the console line by line, each line a transaction in one world, until `:eof`; with `--world NAME` the world is kept in a file and continued by the next run | done | `scripts/test-agel-process.sh`: `:exec agel` answers `PROCESS READING`, lines typed at the desktop's prompt are the program's, a failed transaction leaves the world as it was, `:eof` ends it; `--world kept.agel` writes a delta over the library after every transaction and the next run reads it back at its revision, agent and mailbox included |
| Programs installed from files: `:install NAME PATH` puts hex text the OS can read into the program region, where `:exec NAME` runs it | done | `scripts/test-install.sh`: the hello program's ELF as hex in the data region becomes `hello2`, runs with its status, is replaced in place, and a missing file, a bad name or text that is not hex is refused before the table changes |
| A backend written in Agel, in the guest: the native IR's integer subset to x86-64 machine code in a static ELF the OS installs and runs | done | `scripts/test-agel-process.sh`: `agel/native-x86` compiles fib, a `let`, a tail-recursive sum and a division by zero in the loaded runtime, `:install` puts each image in the program region and `:exec` runs it with the printed result and status; not the JIT's coverage (no lists, texts or maps), supported tail calls now reuse frames (see the next row) |
| Proper tail calls in the hosted evaluator: a call in tail position — an `if` branch, the last form of `begin`, `let` or a body — runs in the caller's frame; call depth counts non-tail nesting only, fuel bounds loops | done | `crates/agel-core/tests/language_core.rs` (`proper_tail_calls`): a hundred-thousand-step loop, mutual recursion, tail calls through `begin` and `let`, a handler catching what a tail call signals, non-tail recursion still bounded at 256, identical fuel accounting |
| Real tail calls in the backend written in Agel: a tail call through a parameter reuses the frame, a `let` is slots of the frame it appears in, so a loop runs in constant stack | done | `scripts/test-agel-process.sh`: `agel/native-x86` compiles a million-iteration tail loop through a `let` (`(loop 1000000 0)` → 500000500000) and the OS runs it in one frame; the callee pops its own block (`ret 8(arity+1)`), and a tail call whose callee takes more arguments than the frame is a plain call ([`research/decisions-2026-09.md`](research/decisions-2026-09.md)) |
| Owned closure captures and bounded allocation in the Agel-written backend | done | `scripts/test-agel-process.sh`: returned/transitive/independent captures, captured arguments across tail reuse, exact arena bounds, checked dynamic calls and numeric operands; a bounded bump arena, no collector ([v0.2.90](release-v0.2.90.md)) |
| A collector for the backend's emitted code: a Cheney semispace per agent with a shadow stack for roots, at safepoints and commit, and with it lists and texts in the IR the guest compiles | open | the backend is integer-only with a bump arena; this is what lets the guest compile `agel/meta` ([`research/gc.md`](research/gc.md)) |
| Fuel inside emitted code, with an independent IR-interpreter conformance corpus | done | `scripts/test-agel-process.sh`: fourteen exact-budget/N−1 comparisons, infinite tail loops, and fault ordering; `native-x86-emit-limited` sets the budget, the existing entry point defaults to 50 million, exhaustion exits 112 ([v0.2.89](release-v0.2.89.md)) |
| A surface notation that reads into the canonical forms: indented, Nim-like, with a printer back and a Lisp printer | done | `crates/agel-core/tests/surface_corpus.rs`: all 126 `.agel` files in the repository (1,499 forms) print in both notations and read back identical; `agel-cli --surface`, `--to-surface`, `--to-lisp`. Comments are not forms and are lost on conversion; it saves 0.9% of tokens on the standard library ([`agentic-smalltalk.md`](agentic-smalltalk.md#411-surface-syntax)) |
| A shared conformance corpus: transactions with the values, step counts and condition kinds every implementation must produce | done | `conformance/core`, checked for Rust by `crates/agel-core/tests/conformance.rs`; core language only, no macros, modules or agents yet |
| A second seed in Nim that matches the Rust runtime on the corpus, step counts included | partial | `sh scripts/test-nim-seed.sh`: 9/9 cases; no macros, modules, protocols, agents, capabilities or surface reader yet, and not in CI ([`seeds/nim`](../seeds/nim/README.md)) |
| One host contract on both implementations: files, processes, clock, text search, read/print/eval, sockets and processes that run alongside (`net/*`, `proc/spawn` …, `io/wait`), with the same names and answers | done | `crates/agel-host` and `seeds/nim` (`agel host`); `events-test.agel` (40 checks) and Ultimate's suites pass on both, journals are byte-identical and replay across hosts in both directions ([`host-contract.md`](host-contract.md)) |
| Ultimate's harness core rewritten in Agel: journal, forest, memory, tools, lander, layers, codemode, core swap with rollback, operations in flight across conversations | done | `sh ultimate/tests/all.sh` on each host, in CI for both (`ultimate`, `ultimate-nim`): 110 unit checks, the end-to-end scenario, `kill -9` and torn-tail recovery, swap and rollback, the web server. No model-written compaction ([`ultimate-in-agel.md`](ultimate-in-agel.md)) |
| UltimateAgel develops its own host: `(rebuild-host)` builds the Rust or Nim seed from source, gates it on the conformance corpus and the self-test, swaps it under the supervisor, and refuses a host that does not build or does not conform | done | `sh ultimate/tests/host-swap.sh` on each host, in CI for both: one accepted rebuild (the core's process is the new binary), one refused by the corpus, one refused at build ([`ultimate-in-agel.md`](ultimate-in-agel.md)) |
| Ultimate's web UI and extensions in Agel: server-rendered regions over one event stream, and 57 extensions on one registry (the Claude, ChatGPT and Copilot subscriptions with their usage limits, ACP agents and Antigravity, TypeSafe classification and the Jev phase, the page-driving `ui` tool, scripted headless Chrome, Web Push with VAPID, cloud backups on the original's Worker protocol with restore, ShowMe walkthroughs recorded and verified on a branch's preview, dreams that fall asleep into seeded chapters, model-written sidebar summaries, per-person sender lines and places over Tailscale, extension documents, the UI change log, models and effort per conversation, model families, goal, pause, compaction, MCP, the Claude API, Bedrock, Vertex and Pi's 33 API-key providers, and more) | done | `web.sh`, `ext.sh`, `cloud.sh`, `showme.sh`, `providers.sh`, `families.sh` and `web-swap.sh` on both hosts; the 76-extension ledger in [`ultimate-in-agel.md#web-ui`](ultimate-in-agel.md#web-ui) |
| Complete functional parity with the original Ultimate | partial | [The audit](ultimate-parity-audit.md): of 106 gaps against `c6c568f`, 85 closed, 6 partial, 15 moot; of 73 changes up to `a67c6034`, 51 closed, 16 partial, 4 not done. Each closed line names its test |
| Programs grown on request inside UltimateAgel: pure functions over plain data, run without files, network or the system's words, checked and pressed through before they are live, undoable | done | `ultimate/tests/programs-test.agel` on both hosts; `scripts/test-os.py virt` on seL4 |
| Measurements of the Agel Ultimate | done | `sh bench/ultimate.sh`: 10 000-entry replay in 168 ms (Rust) / 153 ms (Nim), about 7 ms harness CPU per turn at 400 turns, 4–7 MiB peak RSS; the first measurement found and removed a quadratic prompt render ([`ultimate-in-agel.md#measurements`](ultimate-in-agel.md#measurements)) |
| UltimateAgel against the TypeScript Ultimate | done | `REF=… sh bench/ultimate-web.sh` with a shared scripted endpoint: boot 327 ms (Rust) / 272 ms (Nim) vs 6.8 s, 24 / 22 MiB vs 491 MiB idle, 77 / 75 vs 112 ms per one-reply turn, 13.1 KB vs 55.8 KB per model request, `GET /` 2.5 / 2.3 ms vs 3.1 ms (medians of 4 runs, after the popovers, long-diff windowing, the port's skills and the page-render caches); a live Haiku task at 1.9k vs 20k prompt tokens per call; found `claude -p` loading MCP servers on every call ([`ultimate-in-agel.md#against-the-typescript-ultimate`](ultimate-in-agel.md#against-the-typescript-ultimate)) |
| Portable source-level fuel accounting between the hosted evaluator and compiled execution | open | IR metering counts lowered nodes, including synthetic `begin` and `fn` nodes; it is not the hosted source evaluator's `steps_used` or the managed Rust JIT's cost model |
| Persistent, structurally shared collections for the hosted runtime, so a transaction's copy of the world is cheap | partial | lists are shared cons cells with O(1) `cons`/`cdr`/`count` and texts are shared (`crates/agel-core/src/list.rs`; `bench/micro.agel` list-build-walk 8000: 1.21 s → 12 ms, step counts unchanged); maps are still a shared vector copied on update, and the world is still cloned per transaction (cheaply for its lists and texts) |
| A claims/wishes/`when` store with provenance — who asserts a fact, since when, on what evidence — as an Agel library over agents | open | the event log records what happened, not who currently claims what ([`research/realtalk-live-systems.md`](research/realtalk-live-systems.md)) |
| Agel Slang: a restricted subset in which the evaluator itself is written, run interpreted, compiled by the guest backend, boot-imaged, each step proven by byte-equal digests against the Rust reference | open | the frontend and backend run in the guest; the evaluator is Rust ([`research/ai-native-rust-selfhosting.md`](research/ai-native-rust-selfhosting.md)) |
| The compiler and reader running in the guest | done | `scripts/test-agel-process.sh`: the loaded runtime reads a module bundle from the data region with `native-read`, links it with `native-link`, compiles it with `native-compile` to the native IR, and writes the linked definition, which the desktop's evaluator loads and runs; the adapted definition is byte-equal to the host toolchain's. The machine-code backend (Cranelift) stays on the host, and the fixed native evaluator still cannot hold the compiler: the loaded runtime can |

## The kernel contract and its backends

| Line | Status | Proof and limits |
|---|---|---|
| Contract v1.1 (`core`, `capability`, `endpoint`, `notification`, `clock`, `memory`) with a reference model and a 118-step corpus | done | `scripts/test-kernel-contract.sh` |
| Three research kernels (x86-64, AArch64, RISC-V) answering the corpus byte-identically from ring 3 | done | `scripts/test-isolation.sh` |
| A second, independent implementation of the contract on an unmodified seL4 under Microkit | done | `scripts/test-sel4.sh`; publishes v1.0 (no `memory` group under Microkit's static mappings) |
| The `domain` and `interrupt` groups | open | declared in the contract, in no backend's profile |
| Timers, networking and model brokering as contract operations | open | today these are the supervisor's |
| UltimateAgel as the system on seL4: six protection domains, all of UltimateAgel in one without a device, its own source changed on request with self-test, trial and rollback, files that survive a power cut, a keeper that restarts it | done | `scripts/test-os.py virt`, `cargo test -p agel-store` ([Agel OS](agel-os.md)); under QEMU, with a scripted model |
| The same on the Raspberry Pi 4: mini UART, SD card, sockets over a serial cable | partial | `scripts/test-os.py raspi4` passes on QEMU's `raspi4b` with a stand-in for the board's firmware; never run on a board. No Ethernet or Wi-Fi driver ([Agel OS](agel-os.md)) |
| Agel OS on a phone | open | needs a Microkit board built from seL4's source and drivers for the screen, touch, storage and USB; the Moto G Pure and Moto G Play 2024 are the phones seL4 is known to boot on |
| TLS in Agel OS, and changing its drivers and image from inside | open | the model is reached through a computer on the same link; two image slots and a compiler that runs on the system are missing |
| Running a verified seL4 configuration | open | Microkit ships MCS kernels whose proofs are ongoing |

## Isolation, drivers and recovery

| Line | Status | Proof and limits |
|---|---|---|
| Per-domain address spaces, write-xor-execute, trap gate, preemption timer; containment of worlds that fault, run privileged instructions, touch ungranted devices or never yield | done | `scripts/test-isolation.sh` on three machines |
| Restartable driver domains with generations and fail-closed stale handles | done | console, serial, keyboard, disk, filesystem, clock, compositor |
| Storage drivers in domains: ATA, virtio-blk, SD host controller | done | `scripts/test-native-persistence.sh`, `scripts/test-raspi4.sh` |
| Workspace saved to alternating checksummed disk slots, replayed after reboot, surviving a power cut at any write | done | `scripts/test-power-cut.sh` on three machines |
| A/B kernel slots with signed candidates, a three-boot budget, watchdog rollback | partial | `scripts/test-kernel-rollback.sh`; x86-64 only, and only candidate kernels are signed: the trusted slot, the selector, workspace generations and the recovery record are not, and there is no root of trust before the BIOS stage |
| A signed seL4 manifest and program region | open | the manifest is regenerated and diffed in CI but unsigned; the program region has a CRC only |

## The workshop

| Line | Status | Proof and limits |
|---|---|---|
| Serial workshop on three machines: named cells, `:save`, replay after reboot | done | `scripts/test-native-repl.sh [ARCH]` |
| Graphical workshop with the host-side console for layout composition and paste | done | `scripts/test-graphical-workshop.sh`, `scripts/test-live-keyboard.sh` |
| Native agents with mailboxes, deterministic scheduling and contained faults | done | `scripts/test-native-agents.sh` |
| Native modules loaded at runtime | done | `scripts/test-native-modules.py` |
| The workshop as one window among others on the desktop | open | it is a fixed terminal panel |

## The desktop

| Line | Status | Proof and limits |
|---|---|---|
| 1920×1080 compositor domain holding the framebuffer as its only device mapping | done | `scripts/test-graphics.sh` (frozen digest); x86-64 and the Pi 4 under QEMU |
| COSMIC palette, radii and spacing; Fira Sans and Fira Mono from disk atlases; surfaces with soft shadows and edges | done | `scripts/test-desktop-process.sh`; the shadow is a radial sum, not a Gaussian; no translucency |
| Panel with launcher and clock, dock, hover and press states, terminal panel | done | `scripts/test-native-dock.py`, `scripts/test-native-workbench.py` |
| Windows a process asks for and draws into through checked records; move, stack, minimize, maximize, corner resize; press, key, motion, release and resize events | done | `scripts/test-desktop-process.sh` |
| Keyboard shortcuts and window snapping | open | |
| More than one running program at a time on the desktop | done | `scripts/test-desktop-process.sh`: two sketches and a chart; the table holds four processes in all; a program that only computes is handed the prompt back after 256 passes and stepped between inputs (v0.2.71) |
| A Gaussian blur and translucent panels | open | needs the compositor to read back what is beneath |
| SIMD or accelerated rendering | open | every pixel is written by safe Rust in a domain |

## The POSIX personality

Strata are defined in [`posix-personality.md`](posix-personality.md); the
tests run on all three research machines unless a line says otherwise.

| Line | Status | Proof and limits |
|---|---|---|
| Processes loaded from the disk into protection domains | done | `scripts/test-process.sh` |
| Files through a namespace granted per process, served by an unprivileged filesystem service; a path is never authority | done | `scripts/test-files.sh` |
| Descriptors that fail closed after a service restart (`ESTALE`) | done | `scripts/test-stale.sh`: the `stale` program holds a descriptor while the desktop's `:fs-restart` replaces the service; its next read answers 116 and it exits 116, and the file is read again by a fresh descriptor |
| `agel-libc` so C programs build from source and run; stdio with a full integer formatter and scanner; `getopt`; a free-list heap that grows at the break | done | `scripts/test-libc.sh`, `scripts/test-breadth.sh` |
| `spawn` with an explicit capability set (no `fork`), pipes, `wait`, `kill` of a child | done | `scripts/test-spawn.sh` |
| `stat`, `rename`, `unlink`, `mkdir`, directories, `chdir`, `truncate`, files up to 64 KiB | done | `scripts/test-libc.sh` |
| Monotonic clock, `sleep`, `setjmp`, environment | done | `scripts/test-libc.sh` |
| A window protocol for C programs | done | `scripts/test-desktop-process.sh` on x86-64; `-ENODEV` without a display |
| Calendar time, signal handlers, `alarm` | open | only `SIGKILL` to a child exists |
| Floating point in the library and `math.h` | done | `scripts/test-libc.sh` on x86-64 and AArch64; not on RISC-V (no unit); no floating point in `printf` or `scanf` |
| `mmap`, shared memory, threads, locale, `%[` in the scanner | open | |
| A filesystem region larger than 256 KiB, files larger than 64 KiB | open | sectors 1536–2047, 63 blocks of 4 KiB, 16 blocks per file |
| Binary compatibility with Linux ELF programs | open | not planned; source compatibility is the target |

## Boards

| Line | Status | Proof and limits |
|---|---|---|
| Raspberry Pi 4 under QEMU: flat image at 0x80000, EL2 entry, SD card, workshop and desktop | done | `scripts/test-raspi4.sh`, `scripts/test-raspi4-desktop.sh`; skipped where QEMU lacks `raspi4b` |
| Raspberry Pi 4 on hardware | open | never run on a board |
| Raspberry Pi 5 | partial | `kernel_2712.img` builds and lints from documented addresses; never run, no emulator models it |
| USB keyboard and mouse on the Pi | open | no host controller driver; input on the board is the serial console |
| One image serving both boards from the device tree | open | addresses are compiled in per board |

## Does it run DOOM?

The programme in [`doom.md`](doom.md): the game as a POSIX process on
Agel's kernel, an agent that plays it, the data it leaves and a model
trained on it.

| Line | Status | Proof and limits |
|---|---|---|
| A canvas: a window record backed by pages a process draws and the compositor blits, scaled | done | `scripts/test-desktop-process.sh` reads the program's pixels back; one canvas per window, 640×400 at most, no partial damage |
| Key press and release events with key codes | done | `scripts/test-desktop-process.sh` reads `keys.c`; the serial console remains characters only |
| Room: a bitmap frame ledger and pool, a 32 MiB disk, a 4 MiB program region, a data region of large read-only files under `/data` | done | `scripts/test-isolation.sh` counts the frames back; `scripts/test-libc.sh` reads a 100 KB data file by digest on three machines; `agelfs` files stay 64 KiB |
| The C library's missing functions (`strcasecmp`, `fseek`/`ftell`, `remove`, `atof`, `math.h`) and floating point for processes | done | `scripts/test-libc.sh` runs `float.c` on x86-64 and AArch64; RISC-V has no unit here and stays soft-float |
| DOOM runs on the desktop, keyboard-playable, `-timedemo` frame rate reported | done | `scripts/test-doom.sh`: the shareware demo timed at 170 frames per second under TCG, on CI's toolchain as well as Homebrew's since v0.2.73; x86-64 and AArch64 only, no sound |
| Agel plays it: the perceive-decide-act loop an Agel program in the OS, stepping the game through the window and the engine's state | done | `scripts/test-play.sh`: the desktop loads `doom-agent.agel` into its native evaluator and `:play 8` steps the game through it, the player moving and firing, with no host policy or model in the path |
| Effects for Agel in the OS: files in the region, the clock, the console, starting a program | done | `scripts/test-play.sh`: `doom-agent.agel` appends its own `play.log` with `file-append` each step, and the test reads it back with `file-read` and `file-list`; `exec` is exercised by the workshop, not yet by a test |
| A model decides for the in-OS loop, reached through a host bridge | done | `scripts/test-play-bridge.sh`: `agel-play` boots the desktop, loads `doom-agent-model.agel` and answers every `model-request` the program makes with a policy through the bridge — the echo policy in CI, a stand-in provider on the same path the Claude and Codex providers take — for a whole episode, each step's request, reply and state recorded in `steps.jsonl`; a real model needs credentials and is run by hand on that path |
| A System One model judges for the in-OS loop, policy in the program | done | `scripts/test-play-bridge.sh`: `agel-play --policy jev` loads `doom-agent-judge.agel`, whose steps send typed `(judge ...)` questions; the bridge adds the state line and window, asks the `jev` provider and types back an answer line the program reads with `text-field`/`text-int`, gating on confidence; in CI the provider's curl is a stand-in answering as the endpoint does, the live endpoint is by hand with a key |
| Typed judgments from a program on the OS, through its own console | done | `scripts/test-agel-process.sh`: `agel/judgment` prints the request, `model-request` sends the block on the process console and reads `:model-reply N ...` given to it; `judge-locally` answers the same questions by rules without leaving the process |
| A program drives the desktop from inside the OS by judgment | done | `scripts/test-drive.sh`: `:drive` shows the loaded program the desktop's own state in the look line and types the command line it decides on, refusing the loops and the halt; `desktop-agent` asks two typed questions a step; `scripts/test-play-bridge.sh`: `agel-play --scene desktop --task TEXT` carries them with the task and the run's history to the provider (a stand-in in CI); live, one three-part task completed in four steps, by hand |
| Perception of window contents as text, actions beyond the desktop's command lines | open | the status line and the focused window's shades are what a driving program sees; command lines are all it types |
| A browser on the OS whose accessibility tree is a state and whose actions are a choice | done | `crates/agel-stdlib/tests/browse.rs`, `scripts/test-browse.sh`, `scripts/test-play-bridge.sh`: `agel/browse`, written in Agel, parses a reader's subset of HTML into numbered elements, acts as a reader, and asks a judge which of the page's links and fields comes next; on the OS a process of the hosted runtime over pages in the data region; through the bridge with `--scene browse`; live, one task on the example site, by hand — no network, no window, no HTML beyond the subset ([`browser.md`](browser.md)) |
| A fetch for the browser through the host, and a window for it | partial | v0.3.1: `(fetch URL NAME)` through the bridge lands a page's text in a file on the OS, and `(plan NAME GOAL)` a model's typed steps; the browser itself still reads the data region, and has no window; a page behind a bot check comes back as the interstitial |
| The desktop usable by a person: clicks that never roll back, a region ready at boot, a sentence that summons the agent | done | `scripts/test-native-workbench.py`: a click on the empty desktop opens the workbench with no rollback, a sentence joins the agent's six cells beside the workbench's nine and drives with the sentence as the request's task; `scripts/test-drive.sh`: `:fs-ls` answers on a fresh boot, Tab and a lone word are told what to do, a sentence drives to the judge's done; `agel-play --attach` and `run-graphics.sh --agent` by hand with the live judge ([`computer-use.md`](computer-use.md)) |
| A larger cell table for more programs at once | done | v0.2.99: forty cells; v0.2.100: sixty-four, of 896 bytes, in a 15.5 KiB workspace slot |
| The pointer the host's own, no capture; a frame never seen half-drawn | done | `scripts/test-desktop-process.py`, `test-native-workbench.py`, `test-play.py`: absolute pointer events through QEMU's `vmmouse` land on the pixel named; `test-native-dock.py`: the device shows what was presented from the back buffer, across a compositor replacement and a reboot ([`native-graphics.md`](native-graphics.md)) |
| The summoned agent starts the game and hands the desktop to its player | done | `:handover NAME STEPS`, the agent's `start-doom` and `play-doom`, `run-graphics.sh`'s persistent disk with the game installed; by hand with the live judge ([`computer-use.md`](computer-use.md)) |
| Kernel image headroom | done | v0.2.100: disk layout v3, a 2 MiB slot loaded above the real-mode megabyte; the image is 283 KiB of 2 MiB |
| An agent asks a judge and reads the answer in the language | done | `crates/agel-stdlib/tests/judgment.rs`: `judge-request` puts the printed request into the outbox under the agent's `model/infer` capability, `judgment-of` reads the `system/model-result` message into groups, `judgment-failure` the error; `examples/judged-gate.agel` |
| Judgments as gates on effect approval, recorded beside the decision | done | `crates/agel-cli`: `--gate agel` evaluates `(effect-gate REQUEST)` in the world before dispatch (a committed input, in the image's log), `--gate jev` asks the model one yes/no question under its own audit; a denial is the request's journaled completion `effect/denied` with the judge's line, `:effects` lists every verdict; the judged gate's allowances are audited in the session only, and no effect on the OS is gated |
| A learned judge of Agel's own behind `judge-locally`'s contract | open | the judge written in Agel is rules |
| A run window on the desktop drawing the agent's state, frame time and hardware use | partial | v0.3.2: a chart a model wrote, admitted through the judged gate, paints the route's last ten lengths and the seen share as rectangles from the player's summary; frame time and hardware use are not drawn |
| A recorded episode judged after the fact by a System One model, and scored | done | `scripts/test-play-bridge.sh`: `agel-play --judge-dataset steps.jsonl` asks the provider, per step, whether the move was good and how the player fared, into `judged.jsonl` (a stand-in in CI); `scripts/doom-score.py` reads distance, stillness, kills, health and ammo off a dataset; one scripted and one judged 40-step run scored by hand in [`doom.md`](doom.md) |
| A trained policy from the dataset; a world model for predictions | open | training is orchestrated through a provider, never performed by the OS; the judged dataset is not used by anything yet |
| Speech and steering of the run | open | |
| A goal for the game: the engine walks its map and reports the next waypoint on a route to the exit, the route's length and the seen map; the judged agent steers, checks the automap on Tab, keeps metrics on the OS | done | `scripts/test-play-bridge.sh`: every state line carries `goal`, `dist`, `path`, `seen`, `free` and `door`, and the judged agent goes forward firing at what the judge reports; one live run of 120 judged steps halved the route to the exit (4416 → 2304 map units), opening the first door on the way ([`parallel-agents.md`](parallel-agents.md)) |
| A tool the agent builds for itself: a metrics window painted from its own file | open | ([`parallel-agents.md`](parallel-agents.md)) |
| A lookup through the host and a plan of typed steps from a page, through a model once; a tool written by a model through the judged gate | open | the OS has no network; the model is used for free text only ([`parallel-agents.md`](parallel-agents.md)) |
| A plan followed step by step by typed questions; a tool written by a model, admitted cell by cell through the judged gate, joined and run as an agent | done | v0.3.2: `:join-file`, `(write ...)`, the builder and the chart; `scripts/test-drive.sh`, `test-play-bridge.sh` ([`release-v0.3.2.md`](release-v0.3.2.md)) |
| A sentence said while agents run is a fact (`task`) and a task line; the DOOM agent asks the judge what it asks for; the reviewer learns from its notes; `:handover ... agents` | done | v0.3.0: `scripts/test-drive.sh`, the film in [`release-v0.3.0.md`](release-v0.3.0.md) |
| The drive loop asks again after a judge's error reply | done | `scripts/test-drive.sh`: an error reply is waited on and the next step asks again; the programs' `number` checks a field exists before reading it |
| The agent reads its own metrics and changes its own cells by typed questions, nobody at the keyboard | done | v0.2.99: `review` beside `doom-agent-judge` under `:agents`: one live run, six reviews, two typed questions, the judge chose `nothing` twice; the apply path is tested in `scripts/test-drive.sh` ([`parallel-agents.md`](parallel-agents.md)) |
| Agents side by side on the desktop, each declaring what it needs, a second sentence heard while the first plays | done | v0.2.99: `:agents STEPS`, `NAME-needs` facts (file, window, process, done, after), `scripts/test-drive.sh` |
| Changing the OS from inside: a program installed through a gated effect, a domain replaced by a gated proposal, the kernel image last | partial | v0.3.12 adds Agel-managed ELF installation, canary replay, activation and revert; running-domain and kernel-image replacement remain open ([`parallel-agents.md`](parallel-agents.md)) |

## Not started

- **Local inference.** CPU inference over quantized weights in a domain, in
  safe Rust, with no proprietary kernel-mode driver. External providers are
  the only model access today.
- **A network stack.** No driver, no protocol, no socket in the POSIX
  personality.
- **Firecracker as an outer envelope** for hosted deployment.
- **Training.** Out of scope for the operating system by decision; see
  [`deployment-targets.md`](deployment-targets.md).
