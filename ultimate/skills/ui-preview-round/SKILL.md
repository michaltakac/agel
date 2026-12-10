---
name: ui-preview-round
description: Run a preview round for UI work that lands only with the user's approval (polish, a new card, a popover, anything the task says to preview first). Use when a branch must show the user a running preview, collect approval, and only then submit the workspace.
---

# A preview round

UI polish lands only when the user approved it on a running preview. Checks, a review or your own screenshots are
not approval, and one approval covers one round. On a hands-off goal @ultimate approves in the user's place, from
your screenshots.

1. **Commit the round** in your branch, so each round can be recovered.
2. **Start the preview**: `(instance "start")`. It is a second Ultimate on its own port and home, running your
   checkout as it is on disk. Edits to `web/` files or Agel source need `(instance "stop" url)` and a new start.
3. **Seed it like a user**: send real prompts until the state the user should judge exists (a long transcript, a
   running tool, a review with comments). Never fake state by writing journal entries.
4. **Look first yourself**: follow the `verify-ui` skill and fix what is off before you ask.
5. **Ask for approval** with `ask` and a choice card (approve as is, or change something), never as plain text:
   only a card reaches the Inbox. Put the preview's URL first in the question, then what changed, what to try and
   in which conversation, and the review state. Previews stop when the host restarts: before posting, and whenever
   you wake while a card waits, check the URL answers (`curl -sfo /dev/null --max-time 5 <url>`); if not, start
   and seed again and post a new card saying the old link is dead.
6. **Iterate**: each change is a new commit and a new round, asked again with a card.
7. **On approval**: remove anything only the preview needed, `(instance "stop" url)`, run the review if it has not
   run, then `(workspace "submit" divergence)`.
