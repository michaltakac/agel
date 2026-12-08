# Ultimate in Agel

`ultimate/` is a rewrite of the core of [Ultimate](https://github.com/HazAT/ultimate)
(a TypeScript coding-agent harness) in Agel. It runs on either Agel host,
Rust (`crates/agel-host`) or Nim (`seeds/nim`), through the
[host contract](host-contract.md). Node is not involved at any point.

```sh
cargo build --release -p agel-host
ultimate/ultimate serve --project .                      # interactive, Rust host
AGEL_HOST="seeds/nim/agel host" ultimate/ultimate serve  # the same on Nim
ultimate/ultimate-supervised serve                       # with core swap and rollback
ultimate/ultimate run --provider claude-code --model haiku --input "..."
```

## What it does

- **Journal.** Every change is one record, `(seq kind ...)`, appended and
  flushed to the drive before it is shown or applied. Boot replays the
  records. A torn last line (a crash in the middle of a write) is cut off.
  A crash at any point resumes from the last record. A tool call left
  unanswered by a crash is rerun if it is replay-safe (`read`, `memory`);
  any other is answered "interrupted" so the model checks its effects.
- **Conversation forest.** The root (#1), the standing agent `@ultimate` (#2),
  coordinator branches, and subagents. Messaging is `note`, `notify`
  (wake or note when a conversation finishes), `conclude` and `resume`,
  plus a tally line on the root.
- **Project memory.** At most 150 slugged entries (decision, fact, lesson
  or archive). Writes are all-or-nothing batches, and only `@ultimate` writes.
- **Tools.** `read`, `write`, `edit`, `bash`, `codemode`, `workspace`,
  `branch`, `subagent`, `remember`, `memory`, `note`, `notify`, `conclude`,
  `resume` and `restart`.
  - `edit` makes exact, unique, non-overlapping replacements, matched
    against the original text.
  - `bash` keeps the last 50 KB of output and saves the full output to a file.
  - `codemode` evaluates Agel in a sandbox that holds the journal and query
    helpers.
- **Isolated branches and the lander.** A branch can get its own git
  worktree. Submissions queue for the lander, which handles them one at a
  time:
  1. merge the target branch in;
  2. run the configured checks, rerunning them once to tell a flaky check
     from a broken one;
  3. fast-forward the target, retrying up to three times;
  4. report to the conversation that started the branch, which wakes.
- **Layers.** Agents, skills and `settings.json` come from three layers:
  the clone, the user directory, then the project's `.ultimate/`. The
  project layer is read only when `--trust` is given. A later agent of the
  same name replaces an earlier one, unless it only has `addTools`; then it
  overlays (adds tools, appends its instructions).
- **Providers.** `claude-code` runs `claude -p --output-format json` with
  tools off; tool calls are Agel forms in fenced `call` blocks. `scripted`
  replays a file of replies for tests. Its position is counted from the
  journal, so a restarted process continues the script.
- **Core swap with rollback** (`supervisor.agel`):
  1. An agent edits Ultimate's own source and calls `(restart)`. The core
     exits with 75.
  2. The supervisor runs `self-test` on the candidate core.
  3. If the self-test passes, the supervisor keeps a copy of the candidate
     as the known-good core and backs up the journal (the newest two backups
     are kept).
  4. If it fails, the supervisor restores the known-good copy over the source.
  5. The core restarts and replays the journal. The conversation that asked
     is told "Build changed" or "Build rolled back".
  6. A core that crashes is restarted with backoff, up to three times.

### Not ported

- The web UI and the TypeScript extensions beyond the core: automations,
  side chat, dream, review, read-aloud, dictation, video, previews, cloud,
  tailscale and others.
- Model-written compaction. When a transcript passes `transcriptBytes`
  (400 000 by default), the oldest entries are left out of the prompt and
  the model is told how to read them with `codemode`.
- Concurrency. Conversations take turns: the lander queue first, then
  round robin at turn boundaries. `serve` reads the next line only after
  the work in flight is done.
- Providers other than `claude-code` and `scripted`.

## Tests

`sh ultimate/tests/all.sh` runs every test on one host. Set
`AGEL_HOST="seeds/nim/agel host"` to run them on Nim. Both hosts pass all
of them:

| Test | What it proves |
|---|---|
| `prelude-test.agel` (26 checks) | List, text and JSON helpers, including 100 000-element lists and UTF-8 escapes |
| `core-test.agel` (50 checks) | Layer overlay and trust, the settings deep merge, memory rules, edit rules, notes, notify, conclude and resume, replay equality, the transcript cache |
| `scenario.sh` | The end-to-end run described below, with a golden transcript |
| `recovery.sh` | `kill -9` in the middle of a tool call (the unsafe call answered "interrupted", the safe one rerun), then a torn journal tail |
| `swap.sh` | Under the supervisor: one swap that passes, then a broken prelude that is rolled back, with the conversation finishing on the restored core |
| `self-test` | What the supervisor runs on a candidate core |

The scenario runs this sequence:

1. `@ultimate` remembers a fact and starts an isolated branch.
2. The coordinator asks a scout subagent, edits a file, commits and submits.
3. The lander runs `check.sh` and lands the change on `main`.
4. `@ultimate` wakes and queries the journal with `codemode`.
5. A second process replays the journal and answers a follow-up.

`AGEL_HOST2` makes the second process run on the other host. Cross-host
replay passes in both directions. The two hosts write byte-identical
journals (54 records, 5054 bytes).

A live run with `--provider claude-code --model haiku` on each host
answered a question by calling `read` and then replying.

## Measurements

Machine: Apple-silicon Mac, macOS 26.2, internal SSD, release builds
(Rust `--release`, Nim `-d:release`). Data comes from `sh bench/ultimate.sh`
(scripted provider), `/usr/bin/time -l` and `bench/micro.agel`. Each number
is one run.

### Journal and boot

| | Rust host | Nim host |
|---|---|---|
| Commit (append and flush), mean over 10 000 | 8.2 ms | 7.7 ms |
| Replay, 1 000 entries (149 KB) | 19 ms | 17 ms |
| Replay, 10 000 entries (1.5 MB) | 168 ms (16 µs/record) | 153 ms (15 µs/record) |
| Boot on the 10 000-entry journal (`bootMs`) | 145 ms | 134 ms |
| Peak RSS, boot on 10 000 entries | 22.8 MiB | 22.4 MiB |

Commit time is the drive flush: `F_FULLFSYNC` on macOS, which both hosts
use. The CPU cost of a commit is about 0.6 ms.

Replay time grows linearly with the journal.

### Harness overhead per model turn

Each turn is one scripted reply with one `read` call, which takes two
commits. The scripted provider answers in about 0.2 ms, so the time below
is the harness itself.

| Turns in one conversation | 51 | 201 | 401 |
|---|---|---|---|
| Rust: wall per turn | 25 ms | 24 ms | 23 ms |
| Rust: CPU per turn | 5.5 ms | 6.7 ms | 7.5 ms |
| Nim: wall per turn | 22 ms | 23 ms | 24 ms |
| Nim: CPU per turn | 4.5 ms | 6.5 ms | 7.2 ms |
| Peak RSS (Rust / Nim) | 4.5 / 3.4 MiB | 5.3 / 4.0 MiB | 6.4 / 4.6 MiB |

About 15 ms of each turn is the two drive flushes. CPU still grows slowly
with conversation length, because the turn limit and the scheduler walk
the conversation's entries.

In the live runs, the harness took about 0.1 s of a 15–18 s turn pair; the
rest was the model.

**What measuring changed.** At 401 turns, prompt building took 4.0 s of
the 6.0 s CPU. The cause: each turn rendered the whole transcript again, at
about 20 µs per entry in the interpreter. Entries are append-only, so
`model.agel` now caches rendered entries and the joined transcript per
conversation. Prompt building at 401 turns fell from 4025 ms to 419 ms, and
CPU per turn from 14.9 ms to 7.5 ms. A check in `core-test.agel` pins the
cached transcript to a fresh render, including the over-budget path.

### Size and dependencies

| | Ultimate in Agel | Ultimate (TypeScript, `c6c568f`) |
|---|---|---|
| Harness source | 1 575 lines of Agel (1 158 without comments and blank lines), plus 42 lines of agent definitions | 6 301 (server) + 5 267 (lib) lines of TypeScript, plus about 24 500 in the extensions that match the ported scope (subagents, lineage, conversations, coding-tools, codemode, workspaces, models). The whole repository, tests included, is 149 686 lines of `.ts` |
| Runtime | One host binary: Rust `agel-host` 1.07 MB, or Nim `agel` 299 KB | Node.js plus `node_modules` (not installed or measured here) |
| Third-party packages | Rust: 4 crates (`libc`, `stacker`, `psm`, `cfg-if`). Nim: none (standard library only) | 42 direct dependencies, 6 dev dependencies, 565 packages in `pnpm-lock.yaml` |
| Host implementation | Rust: 808 lines (`agel-host`) over the shared `agel-core` crate. Nim: 1 322 lines for the whole language and host | — |

The two line counts are not like for like. The TypeScript lines include
features the Agel version leaves out (see Not ported), types, and UI-facing
code inside the matching extensions. Counting only the server and lib, it
is still about ten times the Agel harness.

### Evaluator, before and after persistent lists

`bench/micro.agel` on the Rust host, in µs. Scale 4 means four times the
list and text sizes; `fib 25` is not scaled.

| Benchmark (scale 4) | Before (copying vectors) | After (persistent cons lists) |
|---|---|---|
| list-build-walk 8000 | 1 214 747 | 12 427 |
| list-reverse 8000 | 1 116 218 | 12 455 |
| text-join 8000 | 1 036 371 | 7 858 |
| map-fill-probe 1200 | 41 167 | 13 150 |
| merge-sort 4000 | 1 861 452 | 192 049 |
| fib 25 | 148 351 | 150 716 |

Before, `cons` and `cdr` copied the list, so list code was quadratic. After
the change, they are O(1). Step counts did not change, and call-heavy code
(`fib`) runs at the same speed.

The same benchmark on the Nim host, after the change:

- `fib 25`: 166 743 µs
- `list-build-walk 8000`: 12 968 µs
- `merge-sort 4000`: 186 364 µs

At these sizes, the Nim host runs within about 10% of the Rust host.
