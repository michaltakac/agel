---
name: self-improve
description: Run a self-improvement pass over @ultimate's and the branches' conversations since the last pass, and propose harness and memory changes as an assessment. Use when your branch prompt names the self-improve skill or the user asks for a self-improvement pass.
---

# Self-improvement pass

Ultimate reads back over its own recent work to learn from it. You build nothing: you send @ultimate one assessment,
and approved proposals become their own branches or `remember` calls.

## Since when

Find the newest earlier conversation titled "Self-improvement" in codemode `(conversations-of (dict "limit" 1000))`,
other than yours; read from its start. Without one, read the last 14 days.

## What to read, cheapest first

- @ultimate's handoff in your prompt: start from it.
- `(memory)` (the index), then the memories the findings touch with `(memory read slug)`.
- The conversations in that window: titles, owners, concluded or not. Open single ones with
  `(entries-of id (dict "limit" 40))` only where something points at them.
- `(search-in text (dict "limit" 40))` for the user's corrections ("no,", "I said", "again", "why did"), watchdog
  failure reports, failed or rejected landings, and repeated nudges; `(trace (dict "since" "..."))` for failed calls.
- `git log` on the project's target branch for reverts and fix-ups of recent landings.

Read conversation history and project memory yourself. Keep codemode output small: filter in the script and return
conclusions, not dumps. Use parallel `scout`s only for independent questions about files or git history, one each.

## Report

Send @ultimate the usual assessment shape:

1. One line: what this pass found overall.
2. Findings, most important first, each with its evidence (`#conversation/entry`, a commit or `path:line`) and how
   often it happened.
3. Proposals, one per change: a slug, a one-line title, what changes (a prompt, an agent definition, a skill, an
   extension), size (S/M/L) and risk. Prefer deleting or tightening over adding.
4. Memory changes as add, update and delete ops, each with its reason and evidence.
5. A `Decisions:` block: one numbered line per proposal (`1. **slug:** (a) do it; (b) skip.`), then `My picks: …`.

Say what you could not check.
