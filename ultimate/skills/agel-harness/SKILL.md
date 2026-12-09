---
name: agel-harness
description: Find your way in the harness of Ultimate in Agel (the journal, conversations, the agent loop, branches and the lander, model providers, replay, compaction, reload and restart) and in how it maps onto the TypeScript Ultimate's Pi Durable. Use before working on the harness, persistence, child conversations, hooks, replay or the hosts.
---

# The harness

Ultimate in Agel is plain Agel on one of two hosts: Rust (`crates/agel-host`) or Nim (`seeds/nim`), through
`docs/host-contract.md`. `docs/ultimate-in-agel.md` is the map and the record of what matches the original;
`docs/roadmap.md` is the done/partial/open ledger. Read the section you need, not the whole file.

| Concern | Agel | Pi Durable / TypeScript Ultimate |
| --- | --- | --- |
| Load order, every source file | `ultimate/manifest` | `package.json`, imports |
| Persistence | `store.agel`: one append-only `journal.agel` per home; `defrecord` kinds, `commit`; replay rebuilds the world | Durable's SQLite database |
| The original's database, for backups and import | `extensions/durable.agel`, `durable-schema.sql` | `server/db` |
| Conversations, branches, memory | `forest.agel` (`remember`, `memory-problem`, workspaces) | conversations, lineage extension |
| The agent loop | `loop.agel` (`agents` modes, turns, tool calls, steer and follow-up) | Pi's agent loop |
| Tools | `tools.agel` (`deftool`), extensions | server tools |
| Models | `model.agel`, `claude-native.agel` (Claude Code's own protocol), `openai.agel`, `extensions/providers.agel` | Pi providers |
| Landing | `lander.agel`: setup, check groups, merge, push | workspaces extension |
| Web | `server.agel` (routes, actions, the event stream), `web.agel`, `diffs.agel` | `server/`, `web/` |
| Layers | `layers.agel`: user and project `.ultimate/` (settings, agents, skills, extensions) | the same layout |
| Extensions | `extend.agel` (the API at its top) | `defineExtension` |

## Changing it

- `(reload)` redefines changed `(def name (fn …))` and `deftool` forms in the running world after a self-test;
  anything else needs `(restart)`, which swaps to the current source and rolls back if the self-test fails.
- `(rebuild-host)` after editing a host; `(check-language)` after editing the language or `stdlib.agel`.
- Agel facts that bite: `cat` takes two arguments, `str` joins a list, `or2` evaluates both arguments, `let`
  binds in parallel (nest it to use an earlier binding), there is no `text/lower` (`lower-ascii`), and
  `names.sh` forbids one top-level name in two files.

## Proving it

`sh ultimate/tests/all.sh` on Rust and `AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/all.sh` on Nim; both must
pass. Measurements against the original: `REF=<clone> sh bench/ultimate-web.sh`.
