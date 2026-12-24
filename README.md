<h1 align="center">Agel</h1>

<p align="center">
  <b>A Lisp for agents that change their own code while they run.</b><br>
  Live like Smalltalk, homoiconic like Lisp, built from messages between agents instead of objects.
</p>

<p align="center">
  <a href="#ultimateagel-a-coding-agent-written-in-agel">UltimateAgel</a> ·
  <a href="#language-ideas">Language ideas</a> ·
  <a href="#seeds-four-languages-one-agel">Seeds</a> ·
  <a href="#an-operating-system-for-agents">Agentic OS</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#roadmap">Roadmap</a>
</p>

![UltimateAgel on the Rust host and on the Nim host, side by side, with branches, reviewers and their states in each sidebar](docs/images/ultimate-rust-nim.jpg)

<p align="center"><sub>The same UltimateAgel on two independent Agel hosts, Rust on the left and Nim on the right, building two features in parallel branches with reviewer agents.</sub></p>

Agel is a small Lisp whose programs are agents: isolated heaps, typed messages, explicit permissions and a journal of everything they did. An agent can read its own source, change it, test the change and switch to it without stopping. Every change is checked before it goes live, and the previous version stays available to roll back to.

## UltimateAgel: a coding agent written in Agel

[Ultimate](https://github.com/HazAT/ultimate) is a TypeScript coding-agent harness. UltimateAgel (`ultimate/`) rewrites it in Agel, browser UI included, and runs on either Agel host. Node is not involved.

You talk to it in plain English. These requests come from the launch recording, run on both hosts with Claude through a Claude subscription:

| You say | UltimateAgel does |
| --- | --- |
| "The tests in tinyledger fail. Find the bug, fix it, and show me they pass." | Reads the code, fixes `totals`, runs the tests and shows the passing run. |
| "Grow tinyledger with a small team working in parallel: one agent adds a monthly report command, another adds CSV export in its own module... land both when the tests pass." | Opens a branch per feature, each in its own git worktree with its own agents. A reviewer checks each branch, and the lander merges one at a time once the tests pass. |
| "How do you turn a message into what I see on screen? Look in your own source." | Reads its own Agel source and answers from it, naming the host it runs on. |
| "When my to-do list is empty, say 'nothing to do'. Change yourself to do that right now, without restarting." | Edits its own `todo` tool, reloads that one definition after its self-test passes, and shows the new answer. |
| "Add a small violet note at the bottom of your window. Commit it, have a reviewer check it, then restart into the new version." | Writes an extension for itself, gets it reviewed, and restarts through the supervisor, which self-tests the new core before swapping it in. |

This is the extension UltimateAgel wrote for itself in that last request, on the Nim host:

```lisp
; signature: a small violet note in the status line at the bottom of the window.
(defextension "signature" "Shows a small violet \"∞ built by @ultimate\" note in the status line." #t)
(defstatus (fn () "<span style=\"color:#8b5cf6;font-size:0.85em\">∞ built by @ultimate</span>"))
```

![Both UltimateAgel instances after restarting into versions they wrote themselves, with the violet note in each window](docs/images/ultimate-self-change.jpg)

UltimateAgel has the original's conversation forest, journal, memory, tools, lander, inbox, review surface, multi-agent sidebar and more than 60 extensions. The extensions cover the Claude, ChatGPT and Copilot subscriptions, ACP agents, scripted headless Chrome, Web Push, cloud backups and ShowMe walkthroughs. It also does things the original cannot: it swaps its own core with rollback, rebuilds and swaps the Agel host it runs on, and runs unchanged on two independent hosts. The [parity audit](docs/ultimate-parity-audit.md) lists what is still partial.

Measured against the TypeScript original on the same scripted model endpoint (median of 4 runs, [method](docs/ultimate-in-agel.md#against-the-typescript-ultimate)):

| | Agel, Rust host | Agel, Nim host | TypeScript Ultimate |
| --- | --- | --- | --- |
| Boot until the page answers | 361 ms | 299 ms | 6,678 ms |
| Memory of the process tree, idle | 26.6 MiB | 24.5 MiB | 488 MiB |
| Prompt sent to the model per call | 25.5 KB | 25.5 KB | 55.8 KB |
| State directory after 40 turns | 48 KB | 48 KB | 58 MB |

```sh
cargo build --release -p agel-host
ultimate/ultimate-supervised web --project .           # Rust host, with core and host swap
AGEL_HOST="seeds/nim/agel host" ultimate/ultimate web  # Nim host
```

The first run opens a Get ready dialog where you pick a provider and sign in with your own subscription or API key.

## Language ideas

### From Lisp: code is data, and so is the agent's work

Agel's grammar fits on a [postcard](docs/language-postcard.md): atoms, lists and quote. Tool calls, transcripts, settings, extensions and the journal are all Agel forms, so an agent reads them with the same reader it uses for code, queries them as lists and writes new ones.

```lisp
; what the model asked for
(bash "python3 -m unittest -q")

; what the journal keeps: one record per change, on disk before it is shown
(57 entry-at 1797376766 2 tool "bash" "OK")
```

Evaluation is transactional. A failing form leaves the world as it was, so an agent's half-finished change never lands. Macros, modules, conditions and restarts, and a [metacircular evaluator](docs/agel-in-agel.md) written in Agel complete the Lisp inheritance.

### From Smalltalk: a live system changed from inside

Smalltalk programmers changed a running image from its own debugger. Agents now do the same thing all day, so Agel makes it the normal way to work ([design notes](docs/agentic-smalltalk.md)):

- The running world is the program. `(reload)` redefines functions in place after a self-test, and the next call uses them.
- Names bind late, so a conversation picks up new code at its next message.
- `(reflect)` describes the system's layers and `(reflect "name")` answers where something is defined and who uses it. An agent explores the system it is part of instead of searching files.
- The journal replaces the saved image. Every change is appended and flushed before it is shown, and boot replays it.

### Messages between agents instead of objects

Alan Kay has said the important idea in object-oriented programming was messaging. An agent fits that description better than a class does: private state, a mailbox, and behaviour that may be code, a model call or a person. Agel builds on that instead of on classes and inheritance.

```lisp
(defprotocol counter-protocol
  (add int)
  (read agent)
  (reset))

(spawn "counter"
       (fn (self heap message) ...new-heap...)  ; a turn returns the new private heap
       0 counter-protocol)
```

- An agent's heap is private. Another agent can only send it a message, and messages that don't match the protocol are rejected before they reach the mailbox.
- Effects need capabilities, and an agent can hand on a weaker copy of its own. Nothing is ambient.
- Supervisors restart failed agents, as in Erlang, and every turn is recorded so it can be replayed.
- Scheduling is deterministic and every turn has a fuel budget, so a replay reproduces the same steps.

In UltimateAgel the same idea runs at a larger scale: @ultimate hands work to branch coordinators, which start workers, scouts and reviewers. Each is a conversation with its own history that the others reach only through messages.

### Darwin Gödel Machine ideas

A Gödel machine rewrites itself only with a proof that the rewrite helps. The Darwin Gödel Machine replaces the proof with empirical tests and keeps an archive of agent variants to branch from. Agel takes the testable half today:

- every self-change is validated before it goes live, by self-tests, a shared conformance corpus and judged replays of recorded cases;
- known-good versions are kept: A/B images, core swap with rollback, and host rebuilds that are refused if the new host disagrees with the corpus;
- two independent hosts must agree, so a change that breaks either one fails.

An open archive of variants, explored in parallel and scored on real work, is not built yet.

### What you can build

- Coding agents that improve themselves, such as UltimateAgel.
- Agents that play a live game and edit their own policies mid-session. The [RuneScape benchmark](docs/exo-progress-report.md) runs an Agel client against a private world, checking each edit with replay.
- Desktop programs and tools an agent writes for itself, installed through a checked effect and reverted if they fail ([DOOM](docs/doom.md), [agents on the desktop](docs/agentic-desktop.md)).
- Services that are replaced while running, with their mailbox and history intact ([live runtime](docs/live-runtime.md)).

## Seeds: four languages, one Agel

Agel is defined by a shared [conformance corpus](conformance/core): every implementation must produce the same values, step counts and condition kinds. Independent seeds that agree on it pin the language down by behaviour rather than by one implementation's accidents, the same move as diverse double-compiling.

| Seed | Idea | Strong at | Weak at |
| --- | --- | --- | --- |
| **Rust** ([`crates/`](crates), [`boot/`](boot)) | The full runtime and the operating system | Everything runs here: agents, capabilities, macros, model requests, the JIT, three research kernels and seL4. `no_std` builds run inside the OS. | The largest trusted base, about 67,000 lines. Slow to compile and the hardest for an agent to change safely. |
| **Nim** ([`seeds/nim`](seeds/nim)) | A second, independent host in one file | About 1,900 lines. Implements the core language and the whole host contract, runs every UltimateAgel suite, and boots UltimateAgel faster with less memory than the Rust host. | No macros, agents, model requests, capabilities or surface notation yet. Closures compare by identity. Needs a Nim toolchain. |
| **Common Lisp** ([`bootstrap/`](bootstrap)) | A reference evaluator written apart from the others | 360 lines on SBCL, checked byte for byte against Rust on the functional kernel. | Only the functional kernel: no agents, host words or effects. |
| **Agel** ([`stdlib.agel`](crates/agel-stdlib/stdlib.agel), [Agel in Agel](docs/agel-in-agel.md)) | The language hosting itself | A metacircular evaluator, the standard library, and a reader and compiler that run inside the OS and emit x86-64 code. | The native evaluator is small (96 globals, 4,096 heap cells, 16 KiB of text) and emitted code has no collector yet. Rust still supplies the bootstrap. |

## An operating system for agents

![Agel OS desktop with its workshop, terminal and a running Sketch application](docs/images/native-desktop-v0.2.74.png)

Agel also boots as its own operating system on x86-64, AArch64 and RISC-V research kernels, with a second implementation of the kernel contract on seL4. Each driver and program runs in its own protection domain and restarts on failure. The workspace survives a power cut at any write, and the desktop runs several programs at once.

The aim is one live, durable system where language, agents, tools and OS are improved by people and agents together, and every change can be explained and undone. Agents on the desktop already declare what they need, act through command lines and change their own cells under review. Programs can be installed, replayed in a canary and reverted from inside. Replacing a running domain, and finally the kernel image, through the same checked proposals is the open part.

**UltimateAgel is also the whole system on seL4.** Six protection domains sit over the kernel the seL4 Foundation publishes; one of them, without any device, runs all of UltimateAgel. "Make me a counter for glasses of water" becomes a checked program that is live at once. "Call yourself Agel OS" makes it edit its own source, test the result and restart on it. A change that fails, or takes its whole domain down, is rolled back by a domain it cannot reach. It runs under QEMU today, and is being brought to the Raspberry Pi 4 and then to a phone: [Agel OS](docs/agel-os.md).

```sh
scripts/build-os.sh virt && scripts/run-os.sh   # http://127.0.0.1:4750
```

[Architecture](docs/architecture.md) · [Kernel contract](docs/kernel-contract.md) · [Threat model](docs/threat-model.md)

## Quick start

The hosted Lisp needs Rust and a C compiler:

```sh
cargo run -p agel-cli
```

```lisp
(def square (fn (x) (* x x)))
(square 12)   ; => 144
```

`(def answer 42) (def broken (/ answer 0))` on one line leaves both definitions uncommitted. `:help` lists REPL commands, and `-- --image PATH` keeps the world across sessions.

The Nim seed needs Nim 2.x:

```sh
nim c -d:release -o:seeds/nim/agel seeds/nim/agel.nim
sh scripts/test-nim-seed.sh
```

Agel OS needs QEMU, Clang and GNU binutils:

```sh
./scripts/run-graphics.sh
```

Open the Workshop from the desktop, or run `./scripts/run-qemu.sh` for the serial workshop. [Desktop guide](docs/native-graphics.md) · [Serial workshop](docs/native-workshop.md) · [Raspberry Pi](docs/raspberry-pi.md)

## Development

```sh
cargo fmt --all -- --check
cargo test --workspace --locked
cargo clippy --workspace --all-targets -- -D warnings
sh ultimate/tests/all.sh                                  # UltimateAgel on the Rust host
AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/all.sh  # and on Nim
```

The platform lives in [`crates/`](crates), [`boot/`](boot) and [`bootstrap/`](bootstrap); start with the [architecture](docs/architecture.md) and the [bootstrap guide](docs/bootstrap.md). Workloads and their scripts live in [`examples/`](examples) and [`scripts/`](scripts). Release history is in [docs/versioning.md](docs/versioning.md).

## License

[MIT](LICENSE).

## Roadmap

The full ledger, with the proof for each line, is [docs/roadmap.md](docs/roadmap.md).

**Done**

- Transactional Lisp with closures, hygienic macros, modules, conditions and restarts.
- Agents with isolated heaps, typed protocols, capabilities, supervision and replay.
- Evidence-carrying upgrades: proposals run in a zero-authority canary and are promoted or discarded atomically.
- UltimateAgel on two hosts, with core and host swap and rollback.
- Research kernels on three architectures and the kernel contract on seL4.
- UltimateAgel as an operating system on seL4, changing itself on request, with rollback.
- A desktop that runs several programs, and a workspace that survives power cuts.

**In progress**

- Full functional parity with the original Ultimate: 6 of 106 audited gaps are still partial, and 20 of the 73 changes it has made since.
- The Nim seed: macros, agents and capabilities.
- Persistent, structurally shared collections so a transaction's copy of the world is cheap.
- Changing the OS from inside: running domains replaced by checked proposals, then the kernel image.
- The RuneScape benchmark: measured in-session adaptation, complete model accounting and a matched comparison with Exo.

**Next**

- An archive of agent and UltimateAgel variants, explored in parallel and scored on real work.
- A collector for code emitted by the Agel-written backend, and a larger native evaluator.
- A store of claims with provenance: who asserts a fact, since when, on what evidence.
- Window snapping, keyboard shortcuts and the workshop as a desktop window.
- The Raspberry Pi 4 and 5 on hardware, an Ethernet driver and TLS for Agel OS.
- Agel OS on a phone: a Moto G that seL4 already boots on.

**Not started**

- Local inference over quantized weights inside a protection domain.
- Changing the drivers and the kernel image of Agel OS from inside it.
