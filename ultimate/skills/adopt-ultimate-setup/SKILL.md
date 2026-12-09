---
name: adopt-ultimate-setup
description: Tour how Agel's own repository configures Ultimate in Agel (project model families, a coordinator family, a review team of three reviewers, a lander that runs checks, worktree setup) and adopt the chosen pieces into the current project's .ultimate/, adapted. Use in the onboarding project setup, or when someone asks how Ultimate is set up, wants a review team "like Ultimate's", or wants to copy its setup.
---

# Adopt Ultimate's own setup

Agel's repository is built with Ultimate in Agel, and its `.ultimate/` is a working example of a project setup. This
skill shows it to the user and copies the pieces they pick into their project, rewritten for that project. The paths
below are relative to the Agel repository, the parent of the Ultimate clone (`../..` from this skill); read the live
files each time, never from memory, since they change.

## 1. Tour

Read `.ultimate/settings.json` and every file in `.ultimate/agents/`. In one `ask`, explain each piece in one or two
plain lines: what it is, why Agel has it, and what it would be here. End with one question listing the pieces below,
plus **None, thanks** (several picks: ask once per piece, or let the user name them in the note).

Each piece below names where it lives; take its current values (families, models, checks, overlays) from those files,
not from this skill.

| Piece             | Agel's files                                                                     | Why it exists                                                                                                                                                          |
| ----------------- | -------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Model families    | `.ultimate/settings.json` `modelFamilies`                                        | Committed families name each model, so every clone runs the team on the same models whatever its own families say; agents name a family, not a model.                  |
| Review team       | `.ultimate/agents/reviewer-*.md` and `.ultimate/agents/adversarial-reviewer.md` | The shipped `reviewer` starts every `reviewer-*` at once and merges one verdict; each has its own focus, on more than one model, so one model's blind spots get caught. |
| Coordinator model | `.ultimate/agents/coordinator.md` (an overlay of the shipped `coordinator`)      | Branches plan, decide and verify; the strongest model pays off there.                                                                                                  |
| Lander            | `.ultimate/settings.json` `lander.checks` (and `lander.push` when set)           | Every landing runs the project's checks on the merged result (an array runs at once); a failure goes back to the submitting branch to fix.                             |
| Worktree setup    | `.ultimate/settings.json` `isolates.worktree.setup`                              | Each branch works in a fresh worktree without ignored files; setup brings what the branch needs before its first tool call.                                            |

Not part of the tour, never copied: `.ultimate/README.md` (about Agel itself) and the coordinator overlay's text about
Agel's two hosts.

## 2. Adapt

Write only the picked pieces into the project's `.ultimate/`, merging into an existing `settings.json` and keeping
files the project already has. Every piece is rewritten for this project: no text about Agel's code, conventions,
commands or people may survive.

- **Logins first.** Before naming any model, list the models the user can run (`(debug "models")`) and use only
  those. Agents name a family (`family:`, keeping their own `thinking` where it differs from it); the models go in the
  project's `modelFamilies`, reusing family names the user already has (`(debug "agents")` and the Families dialog
  show them). With one provider, use different models or thinking levels per reviewer and say the team lost its model
  diversity.
- **Review team.** Keep each reviewer's frontmatter shape (`tools: [read, bash]`), its fixed-range rules, P0–P3 levels
  and report format. Rewrite its focus: correctness names this project's real risks (from its code, tests and docs)
  instead of journal replay and the two hosts; simplicity keeps its rules; architecture is rebuilt from the project's
  own `AGENTS.md`, `CLAUDE.md` or architecture docs, naming the project's patterns and where they live. With no such
  docs, offer to skip the architecture reviewer. Never add a `reviewer.md`: it would replace the lead.
- **Coordinator model.** Recommend the model and thinking of Agel's `lead` family, with its caveat: the Claude Code
  provider depends on Claude Code's protocol and account limits, and subscription coverage is not guaranteed. Use it
  only with a Claude Code login, as its own family like `lead` rather than `default`, which would move every
  conversation of the project; otherwise offer the strongest model they have, or skip the overlay.
- **Lander.** `checks` are the project's own check and test commands, found in its manifests and CI, in order (an
  array runs at once), each with a `timeout` in seconds. Add `push` only after the owner says yes, naming the remote.
- **Worktree setup.** Follow "Worktree setup" in `skills/integrate-ultimate/SKILL.md` (lockfile install, `.env`,
  database, dev port) and prove it in a scratch worktree as it describes.

## 3. Show and commit

Run `git diff` (and `git status` for new files) on `.ultimate/`, show the user the result in your answer, and commit
after they agree. A run of the review team on a recent commit range is a cheap first proof; offer it.
