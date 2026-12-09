# A second Agel seed, in Nim

`agel.nim` implements Agel's core language a second time, independently of
the Rust runtime:

- the Lisp reader;
- values;
- `quote`, `if`, `begin`, `def`, `fn` and `let`;
- the seed builtins for arithmetic, lists, maps and text;
- proper tail calls;
- conditions and restarts;
- transactional top-level evaluation;
- deterministic fuel.

The test of it is the shared corpus in [`conformance/core`](../../conformance/core).
For every transaction there, this seed must produce the same values, the same
step counts and the same condition kinds as the Rust runtime. The Rust runtime
checks itself against the same files in `crates/agel-core/tests/conformance.rs`.

```sh
sh scripts/test-nim-seed.sh            # build and check the corpus
seeds/nim/agel run conformance/core/09-programs.agel
```

It needs Nim 2.x (`brew install nim`). The binary is not committed.

`agel host FILE... [-- ARG...]` runs programs with the [host
contract](../../docs/host-contract.md): files, processes, clock, text search,
read/print/eval, and the event words (sockets, background processes and
`io/wait`, on non-blocking descriptors and `poll` in one thread), under the same names and with the same answers as the
Rust `agel-host`. [Ultimate in Agel](../../docs/ultimate-in-agel.md) runs on
it, and every one of its suites passes here:

```sh
AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/all.sh
```

Lists are cons cells that store their length, so `cons`, `cdr` and `count`
take constant time, as in the Rust runtime.

Modules and `defprotocol` are here. Not yet here: macros, agents, model requests,
capabilities and the surface notation. A program that uses one of the first
six gets the condition `unsupported/seed`. Closures compare by identity here
and by contents in Rust, so the corpus does not compare closures.

Why have two seeds? Agel aims to host itself. Two independent hosts that agree
on a written corpus pin the language down by its behaviour, not by one
implementation's accidents. That includes the fuel model, which every
compiled tier must also match. It is the same move as diverse double-compiling.
