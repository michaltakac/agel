---
name: archive
description: Shelve a feature the user may not continue (an unlanded branch, a tabled spike or assessment) as an archive memory holding the whole entry plus a local git ref, then conclude it; or look an archived feature up later with what changed since. Use when the user says "archive this", agrees to archiving you suggested, or asks about an archived feature.
---

# Archive

An archive entry is a reference, not a revival: it keeps why a feature was wanted, where it stopped, the conversations
behind it and its last commit, so a later rebuild starts informed. Never replay the old branch or conversation onto
the target.

Each archived feature has two parts:

- An `archive` memory `<slug>` in the project memory: its line is the index entry, its body the whole entry (at most
  10000 characters). It shows under Archived in the Memory tab, `memory` finds it, and a new chapter carries it like
  every memory. Nothing goes into the repository.
- `refs/archive/<slug>`, a local ref that keeps the branch's last commit reachable. It is never pushed: an unlanded
  branch never passed the lander's checks.

## Archiving a branch

1. **Gather.** Read the branch's own words rather than retelling them:
   - its report and history: codemode `(recent <id> 40)` and `(entries <id>)`;
   - its checkout: an isolated branch works in `<home>/worktrees/<id>` on branch `ultimate/<id>`, started from the
     lander's target (settings `lander.target`, `main` by default); `(debug "conv" <id>)` shows its `workspace`
     record (`dir`, `branch`, `base`, `target`). A branch without a workspace has no isolated branch: skip the status,
     ref and delta steps, write `Ref: none, no isolated branch` in the entry (describe any changes its report names in
     the shared checkout);
   - its subagents and earlier branches on the same feature: codemode `(conversations)` and `(search "<name>")`;
   - the active chapter's name: `active` in `chapters.json` in the home directory (a home without it is
     `the-beginning`).
2. **Check for uncommitted work** when the worktree still exists: `git -C <dir> status --porcelain`. When it shows
   changes, ask the user whether to commit them on the branch first; otherwise the entry says plainly that uncommitted
   work is not in the archive.
3. **Pick a slug**: kebab-case, at most 48 characters, the feature's name (`whiteboard`). Before writing anything, check
   `(memory "<slug>")` and `git rev-parse --verify -q refs/archive/<slug>` in the project. Reuse the slug only when the
   memory, if it exists, is of kind `archive` and archives this feature, and the ref, if it exists, is this feature's
   (then update them). Any other memory with that slug, even a decision about the same feature, stays untouched:
   choose another slug (`<slug>-archive`).
4. **Keep the commit.** Resolve the tip from the named branch, never from the worktree's `HEAD`:
   `tip=$(git rev-parse --verify -q refs/heads/ultimate/<id>)`; when the branch is gone, keep an existing
   `refs/archive/<slug>` of this feature as it is, or else write `Ref: none, branch gone`. When the branch has no
   commits beyond its base (`git rev-list --count <base>..<tip>` is 0), skip the ref and write
   `Ref: none, nothing committed`. Otherwise `git update-ref refs/archive/<slug> <tip>`, and check it with
   `git rev-parse`. Never push it.
5. **Write the entry** as the memory's body, in this shape:

   ```markdown
   Archived <YYYY-MM-DD> · ref `refs/archive/<slug>` (<short sha>) · base `<short base sha>` on `<target>`

   ## Why

   What the user wanted and why, in their words where they gave them.

   ## Where it stopped

   What exists, what works, what was left open (and any uncommitted work not archived), and why it was shelved.

   ## Decisions

   The decisions taken and the alternatives rejected, one line each.

   ## Touched

   The files and dependencies it changed (`git diff --stat <base>..refs/archive/<slug>`), and libraries with their
   versions.

   ## Conversations

   - `<chapter>#<id>` title: what happened there.
   ```

   Link to conversations; never copy transcripts. Keep it to what someone needs months later, within 10000 characters.

6. **Remember it.** `(remember ((add "<slug>" archive "<Feature>: <why, where it stopped>" "<the entry>")))`; use
   `update` only when step 3 found this feature's own `archive` memory. Only @ultimate writes memory: any other agent
   sends it the slug, line and entry with `note` and waits for its confirmation before step 7.
7. **Conclude** the branch: `(conclude <id>)`. Its branch stays; the archive ref keeps the commit after the branch is
   gone.
8. Tell the user in one line: what was archived, the memory and the ref.

## Looking an archived feature up

Read the entry with `(memory "<slug>")`. Only when the user wants to pick it up again or asks what changed, compute the
delta from its base to today's target (the branch the entry names after `on`):

```bash
git log --oneline <base>..<target> -- <touched paths>
git diff --stat <base>..<target> -- <touched paths>
git diff <base>..<target> -- <the project's own manifests and lockfiles>
git show refs/archive/<slug>:<path>                        # the archived code, read-only
```

For a library it used, compare the version in the entry with today's and read the library's changelog for that range.
Open the linked conversations with codemode `(entries <id>)`. A rebuild starts fresh from the target as a new branch,
with the entry and the delta in its prompt.

## Dropping it for good

When the user no longer wants it: delete the memory (`(remember ((delete "<slug>")))`, or its trash icon in the Memory
tab) and `git update-ref -d refs/archive/<slug>`.
