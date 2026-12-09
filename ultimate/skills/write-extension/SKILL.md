---
name: write-extension
description: Build or change an Ultimate-in-Agel extension (a status item, panel tab, dialog or popover, tool, prompt section, palette command, key, hook or journal record) in ultimate/extensions/, a project's .ultimate/extensions/ or ~/.ultimate/extensions/. Use before writing a new extension file or adding a registration to one; not for small fixes inside an existing renderer.
---

# Write an extension

The API is the comment at the top of `ultimate/extend.agel`: read it first. An extension is one `.agel` file
that calls `(defextension name description on-by-default)` and then registers what it adds; everything after
the `defextension` belongs to it, so the Extensions panel can turn it off.

## 1. Place it

- A built-in feature: `ultimate/extensions/<name>.agel`, and its path in `ultimate/manifest` (order matters:
  after what it uses).
- One project's tool: `<project>/.ultimate/extensions/<name>.agel` (loaded at boot when the project is trusted).
- Personal, every project: `~/.ultimate/extensions/<name>.agel`.

Layer extensions that fail to load are listed in the Extensions panel instead of stopping the rest.

## 2. Copy the closest one

| You build | Copy |
| --- | --- |
| a status-line chip with a popover | `extensions/limits.agel`, `extensions/keep-warm.agel` |
| a composer control with a popover | `extensions/models.agel` |
| a right-panel tab | `extensions/info.agel`, `extensions/tasks.agel` |
| a tool | `extensions/browser.agel` (`deftool name read-only? doc (fn (args ctx) …))`) |
| journal records that survive a restart | `extensions/limits.agel` (`defrecord`, then `commit`) |
| hooks | `extensions/keep-warm.agel` (`on 'turn-end`, `'input`, `'boot`, `'tick`) |

## 3. Rules that bite

- Names are global: `sh ultimate/tests/names.sh` fails on a top-level name defined in two files. Prefix yours.
- Markup is the original's: copy class lists from the TypeScript Ultimate's component (`web/ref.css` has its
  compiled Tailwind, so its classes work). Popovers use `popover-box`; dialogs `dialog-frame`. Follow the
  `web-ui` skill.
- Text from users or models goes through `e` (escape) or `attr`; never concatenate it raw into HTML.
- State that must survive a restart is a journal record (`defrecord`, `commit`), not a global.
- Prompt sections (`defprompt`) stay the same between turns; changing text breaks the prompt cache.
- An item that must stay visible while its extension is off (its control turns it back on) uses
  `defstatus-always`.

## 4. Verify

1. Unit checks in `ultimate/tests/core-test.agel` (`check name expected actual`), run with
   `ultimate/tests/all.sh` or alone with the manifest files plus `tests/check.agel tests/core-test.agel`.
2. `sh ultimate/tests/names.sh`.
3. Behaviour behind HTTP: a scenario in `tests/web.sh` or `tests/ext.sh` (curl the page, `post /api/<action>`).
4. Run the suites on both hosts: `sh ultimate/tests/all.sh` and `AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/all.sh`.
5. Look at it: the `verify-ui` skill.
