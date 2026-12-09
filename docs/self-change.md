# Changing itself while it runs: Lisp, Smalltalk and Ultimate in Agel

How the systems that were built to be changed from inside did it, and what
each mechanism is (or is not yet) in Ultimate in Agel on either seed. The
language-design lineage is in [agentic-smalltalk.md](agentic-smalltalk.md);
this page is about the running system changing itself: an agent inside
Ultimate in Agel working on Ultimate, on the seed it runs on, and on the
bootstrap under both.

## What made those systems changeable

**Code is data, and the evaluator is reachable.** LISP 1.5 defined `eval`
in Lisp; every later Lisp kept `eval`, `read` and `print` as ordinary
functions, so a program can build code and run it in its own world. The
REPL is that loop held open. Macros (code that writes code before it runs)
extend the language in itself; Common Lisp's metaobject protocol (Kiczales,
des Rivières, Bobrow, *The Art of the Metaobject Protocol*, 1991) does the
same for the object system.

**Late binding by name.** A Lisp call goes through the symbol's function
cell, a Smalltalk send through the receiver's method dictionary at the
time of the send. Redefining a function (`eval-defun` in Emacs, `compile:`
on a Smalltalk class, "accept" in the browser) changes every later call
without restarting anything.

**Every source is one step away.** Genera's `M-.` opened the source of any
function, the operating system's included; Smalltalk's browser lists the
implementors and senders of any selector; Interlisp's Masterscope answered
who calls whom. Understanding the system from inside is a query, not a
search through files.

**Errors stop, they don't unwind.** Common Lisp's conditions and restarts
and Smalltalk's debugger keep the failing computation alive: you redefine
the broken method in the debugger and proceed. Interlisp's DWIM offered a
repair and asked.

**A log of every change.** Smalltalk-80's changes file records each
definition as it is accepted, so a crashed image is recovered by replaying
it; Pharo's Epicea keeps the same history browsable and revertible.

**Two versions during an upgrade.** Erlang/OTP keeps the old and new code
of a module loaded; processes move to the new one at their next qualified
call, and a supervisor restarts what fails.

**The virtual machine in the language.** Squeak's VM is written in Slang,
a subset of Smalltalk: it runs as a simulator inside the image (where it
can be debugged with the image's own tools) and is translated to C for
speed (Ingalls, Kaehler, Maloney, Wallace, Kay, *Back to the Future*,
1997). PyPy does the same with RPython.

**Bootstrapping from source, checked.** SBCL builds itself with any Common
Lisp as the host ("sanely bootstrappable", Rhodes 2008); Pharo rebuilds
its image from source in a fresh kernel; Thompson's *Reflections on
Trusting Trust* (1984) is why a second, independent builder matters, and
Wheeler's diverse double-compiling is the check.

**The reflective tower.** Smith's 3-Lisp (1984) let a program reach the
interpreter running it, and the one running that.

## In Ultimate in Agel

| Mechanism | Ultimate in Agel, both seeds |
| --- | --- |
| Change log, replay after a crash | **Has.** The journal is the changes file: every conversation replays from it after a restart, a core swap or a host swap. Since this change the supervisor also writes `<home>/changes.agel`: one form per core or host swap or rollback, with what changed; `(reflect "changes")` reads it |
| Two versions, supervised upgrade | **Has.** `(restart)` swaps the core after its self-test and keeps the known-good copy; `(rebuild-host)` builds the seed, gates it and swaps, and goes back to the previous host if the new one keeps crashing (`supervisor.agel`) |
| Implementors and senders, every source a query away | **Added.** `(reflect "name")`: its definition in the running core with the source, where each seed's host table and evaluator define it (Rust and Nim), its definition in the standard library, and the core lines that use it. `(reflect)` names the layers and what checks each |
| An independent second builder | **Has, as a gate.** Two seeds (Rust, Nim) must agree on `conformance/core`, the Common Lisp reference must agree with the Rust seed, and Agel evaluating Agel must pass its corpus: `(check-language)`, and the same gate before every host swap |
| The VM in the language | **Partly.** `agel/meta` (Agel evaluating Agel, in `stdlib.agel`) runs on both seeds: the gate compares each seed's `agel/eval` with `meta-eval` and `meta-analyze` on the metacircular corpus (`bootstrap/metacircular-check.agel`; 44 forms equal, 32 refused, on both). It is not yet the source either seed is built from |
| Conditions and restarts | **Has in the language** (`with-handler`, `with-restart`, `invoke-restart`, both seeds); a failing tool comes back to the agent as its result, so the agent repairs and retries. No debugger that keeps a failed turn suspended |
| `eval` in the running world; redefinition without restart | **Added to both seeds and the reference.** `(eval expr)` evaluates `expr`, reads its value as code and evaluates that in the world's global environment (no caller locals), on the caller's fuel and call depth; a `def` inside it defines or replaces a global of the running world, and a value that is not code signals `type`. `conformance/core/11-eval` holds the semantics, `agel/meta` and the Common Lisp reference have it too. The Rust Ultimate wrote it in its seed; the Nim Ultimate then matched it from the corpus. Ultimate uses it for live redefinition: `(reload)`, below |
| Macros | **Rust seed only** (`defmacro`); the Nim seed refuses it as unsupported |
| The reflective tower | **No**, by choice: capabilities, not reflection, decide what code may touch |

## Live redefinition

`(reload)` (`extensions/reload.agel`) is Smalltalk's accept and Lisp's
re-evaluated `defun` for Ultimate. It compares each core file, form by form,
with the known-good copy the supervisor keeps. Changed or new function
definitions (`(def name (fn ...))`) and tools (`(deftool ...)`) are
redefined in the running world with the seeds' `eval`, after the candidate
source passes the same self-test as `(restart)`; callers see the new
definition at their next call, with no new process and no journal replay.
The known-good copy takes the new files and `changes.agel` records the
reload. A changed state variable, hook, top-level call or manifest would
reset or repeat state if evaluated again, so `(reload)` refuses it and
names it; those go through `(restart)`. The two together cover what an
image does with a method change and what it does with a schema change.

## Working on itself, from inside

The way of work this aims at is the one these systems had: the agent works
inside the running Ultimate on the source of every layer, and each change
has a check that runs before it takes effect.

| Layer | Source | Changed with | Checked by |
| --- | --- | --- | --- |
| Ultimate (the core) | `ultimate/*.agel` | `(reload)` for changed functions and tools, `(restart)` for anything else | the self-test on the candidate; for a restart, rollback to the known-good copy |
| This seed | `crates/agel-core`, `crates/agel-host` (Rust) or `seeds/nim/agel.nim` (Nim) | `(rebuild-host)` | build, its conformance run, the language gate, the self-test on the candidate host |
| The other seed | the other seed's source | its own Ultimate's `(rebuild-host)` | the language gate (a change to shared semantics fails until both seeds agree) |
| Agel in Agel | `crates/agel-stdlib/stdlib.agel` | the gate | the metacircular corpus |
| The bootstrap | `bootstrap/`, `conformance/core` | the gate | both seeds and the Common Lisp reference |

Two runs with a real model (Sonnet, through Claude Code) on copies of this
repository, one per seed, were asked to add a conformance case and a
metacircular form, pass the gate and rebuild their host. The Nim run did:
`conformance/core/10-closures.agel` (lexical capture, shadowing,
composition, currying, closures in maps) and a closure-capture form in
`bootstrap/metacircular.forms`, both now in this repository; the gate
passed, and the supervisor rebuilt the Nim host through the gate and the
self-test and continued on host generation 1. The Rust run's branches
wrote Claude's native `<invoke>` tool markup instead of call blocks and
never edited a file; replies like that are now read as the same calls
(`parse-calls` in `model.agel`).

Long self-work keeps conversations waiting (on a branch, a build, a host
rebuild), and Claude Code's prompt cache lasts an hour. Two changes keep
that cache useful: each conversation on `claude-code` now runs in its own
Claude Code session, so a turn sends only the new entries (before, every
turn wrote the whole transcript to the cache again: in the Nim run 406k
tokens written against 50k read), and keep-warm pings any waiting
conversation 55 minutes after its last cache request while you are around
or any agent is working ([ultimate-in-agel.md](ultimate-in-agel.md)).

A second round ran on the native Claude Code transport (Ultimate's tools as
Claude's own tools, one warm process per conversation). The Nim Ultimate
implemented `module`, `export`, `import` and `defprotocol` in its seed (about
a hundred lines of `agel.nim`), so the standard library and `agel/meta` load
on it, and rebuilt its host through the whole gate; on the way it found that
the supervisor skipped the stage that builds the Nim binary and fixed the
filter. The Rust Ultimate added reflective `eval` to its seed with a
conformance file, `agel/meta` support and metacircular forms; the Common
Lisp reference lacked `eval`, which its gate stage caught (added by hand).
Then the Nim Ultimate implemented `eval` from that corpus. All of it is in
this repository, checked again outside the runs.

## Sources

- John McCarthy, *Recursive Functions of Symbolic Expressions and Their Computation by Machine, Part I*, CACM 1960.
- Adele Goldberg and David Robson, *Smalltalk-80: The Language and its Implementation*, 1983 (the changes file, the browser, the debugger).
- Dan Ingalls, Ted Kaehler, John Maloney, Scott Wallace, Alan Kay, *Back to the Future: The Story of Squeak*, OOPSLA 1997.
- Gregor Kiczales, Jim des Rivières, Daniel Bobrow, *The Art of the Metaobject Protocol*, 1991.
- Kent Pitman, *Condition Handling in the Lisp Language Family*, 2001.
- Brian Cantwell Smith, *Reflection and Semantics in Lisp*, POPL 1984.
- Christophe Rhodes, *SBCL: a Sanely-Bootstrappable Common Lisp*, 2008.
- Ken Thompson, *Reflections on Trusting Trust*, CACM 1984; David A. Wheeler, *Fully Countering Trusting Trust through Diverse Double-Compiling*, 2009.
- Joe Armstrong, *Making reliable distributed systems in the presence of software errors*, 2003 (hot code loading, supervisors).
- Warren Teitelman, *Interlisp Reference Manual* (DWIM, Masterscope), 1978.
