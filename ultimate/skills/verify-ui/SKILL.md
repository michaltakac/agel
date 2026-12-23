---
name: verify-ui
description: Check a UI change in UltimateAgel by looking at it with the screenshot and browser tools, on a preview of your checkout. Use after changing anything a person sees (web.agel, diffs.agel, web/ui.js, web/ui.css, an extension's markup) and before reporting it done or asking for approval.
---

# Look at the change

Never claim a UI change works without an image of it.

## Where to look

- The running host does not see your branch. Start a preview of your checkout: `(instance "start")` answers its URL.
  `web/ui.js` and `web/ui.css` are read when the server starts: after editing them, `(instance "stop" url)` and start
  again. Agel source changes need a fresh preview too.
- In @ultimate's own checkout, `(reload)` redefines changed functions in the running host; `(restart)` swaps to the
  current source for anything else.

## How

- `(screenshot url)` for a still image you see; `(screenshot url width 390 height 844)` for a phone, and
  `selector "…"`, `fullPage #t`, `theme dark` as you need them.
- `(browser url step…)` drives a fresh headless page and answers each step plus a screenshot:
  - `("snapshot")` lists the controls by kind, label and row; act on one with `("act" "Model and thinking")`.
  - `("until" "document.querySelector('[data-popover=limits]')")` waits on state; never a guessed sleep.
  - `("eval" "…")` reads what no control holds (text, layout, a shadow root:
    `document.querySelector('diffs-container').shadowRoot`).
  - `("viewport" 390 844)` for phone width.
- Open a conversation with `?conversation=<id>` and a surface with `?surface=review|inbox|system|memory`.
- Seed real state with real prompts on the preview; do not write journal entries by hand.
- Compare with the original when it matters: the TypeScript Ultimate's markup and classes are the reference for
  how it should look.

## What to check

1. Every state: empty, one item, many, an error, a long title.
2. It matches its neighbours: the same classes as the card or chip beside it.
3. Long content: a long transcript scrolls without jumps; a long diff windows (only rows near the viewport are in
   the page) and keeps its place across a redraw.
4. Phone width.
5. No new console errors (the `browser` result lists them).

Say what you could not reach as unverified, with the reason.
