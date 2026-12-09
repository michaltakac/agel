---
name: integrate-ultimate
description: Integrate Ultimate into an existing project. First investigate the project and how its people work on it, then suggest a small set of project-specific extensions, surfaces, agents and settings, and build the chosen ones into <project>/.ultimate/. Use when someone wants to "use Ultimate in this project", "set up Ultimate here", asks what Ultimate could do for a repository, or wants a review team or a lander (checks and push on landing) set up for a project.
---

# Integrate Ultimate into a project

Ultimate is meant to be specialized per project. Built-ins give every project the same agent. A project's `.ultimate/`
folder, committed with the repository, adds what only that project needs: settings, agents, skills, and extensions
with tools, panels and full-screen surfaces. Everyone who starts Ultimate in the folder and trusts the project then
gets the specialized agent.

Work in three phases. Do not build anything before the user has chosen.

## 1. Investigate (read-only)

Gather evidence, citing file:line, before forming opinions.

- **Identity:**
  - the remote and whether it is private, since that decides whether to push after building;
  - what the project is;
  - the stack and its real versions (manifests win over docs; READMEs and agent docs are often stale).
- **How it runs:**
  - the dev, build, test and lint commands and the dev server port;
  - deploy;
  - required secrets, by name only (never print or read values; read `.env` keys only by name).
- **The domain model:** what the project's "things" are (posts, services, tickets, datasets), where they live, their
  states, and how they are created and changed.
- **What Ultimate already has:** the clone's `extensions/` (one `.agel` file each). Adapting one into `.ultimate/`
  beats building from scratch; change the clone's core only for a clear-cut fix, since edits there conflict with every
  update.
- **Existing agent assets:** `AGENTS.md`/`CLAUDE.md`, `.claude/`, prompts, and scripts that agents already drive. These
  encode the real workflow; reuse them and don't reinvent them.
- **How people actually work:**
  - `git log` subjects;
  - recent conversations, if any (codemode `(conversations)` and `(search "<text>")`);
  - TODOs and docs.

  Note what they repeat by hand, what they check in a browser, and which steps cost money or are irreversible.

## 2. Suggest

Map the findings to Ultimate's building blocks (the extension API is the header of `extend.agel` in the clone):

| Need                                        | Building block                                                                       |
| ------------------------------------------- | ------------------------------------------------------------------------------------ |
| The agent should know project rules         | `AGENTS.md` (already read), or a skill in `.ultimate/skills/<name>/SKILL.md`         |
| A recurring multi-step workflow             | a skill, driven from the conversation                                                |
| A specialist role                           | an agent definition in `.ultimate/agents/<name>.md`                                  |
| Seeing and acting on the domain's things    | an extension with a **surface** (`defsurface`) or a panel (`defpanel`)               |
| A deterministic operation                   | an extension **action** (`defaction`) or **tool** (`deftool`) that reuses the project's scripts |
| A long-running process (dev server, render) | `proc/spawn` from an action, polled from `(on 'tick ...)`, never blocking the loop   |
| An API key                                  | read it with `(secret "NAME")`, server-side only; the user adds it in the Secrets panel |
| Recurring work                              | an automation                                                                        |
| Review by several models, one verdict       | a review team in `agents/` (see "Review team and lander")                            |
| Checks and a push on every landing          | `lander` settings (see "Review team and lander")                                     |
| Which built-ins are on                      | `.ultimate/settings.json` `extensions.enable` and `extensions.disable`               |

Propose **2–4 ranked suggestions**, not a catalogue. For each, say what the user sees, what it reuses, and what it needs
(secrets, processes, costs). Principles:

- **Reuse:** surfaces call the project's own scripts and skills; the agent does the judgment work in the conversation,
  and the surface shows state and offers one-click entry points.
- **Deliberate costs:** steps that cost money or are irreversible (paid APIs, deploys, publishing) are explicit,
  human-confirmed clicks.
- **Secrets stay server-side:** never in tool output, the transcript, or the browser.
- **Start small:** one or two surfaces that remove the biggest context switch beat a dashboard of everything.
- **Built-ins:** enable the useful ones. `reflect` and `reload` are for developing Ultimate itself; leave them off
  elsewhere. Keep `instance` on when the project has its own extensions: coordinators preview them with it.

Ask the user to choose, offering defaults. Ask only questions whose answers change what gets built.

## Review team and lander

Both work without setup: the shipped `reviewer` reviews alone on the review model family, or leads any `reviewer-*`
definitions, and `(workspace "submit" divergence)` merges and fast-forwards with no checks and no push. Agel's own
repository is the working example: the `adopt-ultimate-setup` skill tours its `.ultimate/` and adapts the chosen
pieces (models, checks, review focus) to the project. Worker reports and submissions state divergence from the task
as given (agreements, approach, scope), or "None".

- **Review team:** agent definitions, so it can live in `<project>/.ultimate/agents/` or, for every project, in
  `~/.ultimate/agents/` (a project's file wins by name). Add one `reviewer-<name>.md` per reviewer; the shipped
  `reviewer` then starts them all at once (`(subagent ("reviewer-a" "reviewer-b") task)`) and merges their reports,
  so never override `reviewer` itself. Each runs on a different model the user is logged in to (a model family, or a
  `model` pin) and is named after what it checks (`reviewer-correctness.md`, `reviewer-simplicity.md`,
  `reviewer-architecture.md`). An `adversarial-reviewer.md` fact-checks blocking findings.
- **Project tools or settings for a built-in agent** (@ultimate, the coordinator): never copy its definition. Add an
  overlay, a file of the same name with `addTools: [tool]` (`[]` when it only changes settings) and no `tools`. It may
  override any setting (`model`, `thinking`, `description`, …) and its body is appended to the built-in instructions
  as project additions; a copy stops following the built-in.
- **Lander:** checks and push are per project, in `<project>/.ultimate/settings.json`:
  `"lander": { "checks": ["make lint", [{"command": "make test", "timeout": 300}, "make e2e"]], "push": "origin" }`
  lists the project's own check commands in order (an array runs at once; `timeout` in seconds, 10 minutes by default)
  and the remote to push to; push only with the owner's consent. The lander's checkout runs the worktree setup below
  first. The lander runs no model: a conflict or a failing check goes back to the submitting branch, which fixes it and
  submits again.

## Worktree setup

Coordinators and the lander each work in a fresh `git worktree`, without the project's ignored files (dependencies,
`.env`, database, generated files). Always check what the project needs there and propose it.

- **Write** `isolates.worktree.setup` in `.ultimate/settings.json`: shell commands run in order in the new worktree,
  with `ULTIMATE_SOURCE` set to the source checkout. Longer lists go into `.ultimate/worktree-setup.sh`, run as
  `["sh -e .ultimate/worktree-setup.sh"]`. Each command must be safe to repeat and finish within 120 seconds. Until
  setup passes, a branch's tools other than `ask` are refused with its output, and each tool call retries it.
- **Typical steps:** install from the lockfile (`pnpm install --frozen-lockfile --prefer-offline`, `npm ci`); copy
  `.env` (`[ -f .env ] || cp "$ULTIMATE_SOURCE/.env" .env`); clone a SQLite file, only when the worktree has none yet,
  with `cp --reflink=auto` (`cp -c` on macOS); give the dev server its own port from the worktree's conversation id
  (the worktree's folder name). The lander's checkout needs only what the checks need.
- **Ask** before Postgres, MySQL or anything needing credentials, and never copy production data without the owner's
  yes.
- **Prove it:** create a scratch worktree the way Ultimate will (`git worktree add --detach <tmp>/1 HEAD`), run the
  setup there with `ULTIMATE_SOURCE` set and the project's checks, remove it (`git worktree remove --force <tmp>/1`),
  then commit the settings and any script.

Definitions are reread on every start.

## 3. Build and verify

- **Configuration, written directly:** `.ultimate/settings.json`; `.ultimate/README.md`, a short explainer; agent
  definitions; skills with their small helper scripts.
- **Extensions go to a coordinator branch** (as @ultimate, start one per picked extension with the user's words; a
  coordinator builds it): one file per extension in `.ultimate/extensions/<name>.agel`, starting with
  `(defextension "<name>" "<what it adds>" #t)`. Follow the extension API at the top of `extend.agel` and the built-in
  extensions in the clone's `extensions/` as examples. Every `.agel` file there loads after the built-ins once the
  project is trusted; a file that does not read, or a form that fails, shows as a load error in the Extensions panel
  and in `(debug "extensions")`, and the rest still load.
  - Top-level names share one namespace with the built-ins: prefix the extension's helpers with its name so they
    never replace a built-in function.
  - A worktree's `.ultimate/` does not reach the running host. Preview it with `(instance "start")`: an instance that
    runs the worktree as its project and loads its `.ultimate/extensions`.
- **Verify against the real project**, not a copy of Ultimate: the preview above, or `ultimate/ultimate web --project
  <project> --trust --port 0 --no-open` with a temporary `--home`.
  - Check the Extensions panel for load errors.
  - Call the actions.
  - Open the surfaces in a browser and take screenshots (`screenshot`, `browser`).
  - Never spend money or deploy while verifying.
- **Commit** in the project repository: push if it is private and the owner's policy is to push; ask first if it is
  public or shared.
- **Hand off:**
  - how to start it;
  - what each surface does;
  - which secrets to add in the Secrets panel.
