---
name: web-ui
description: Write or review the web UI of Ultimate in Agel (server-rendered HTML in web.agel, diffs.agel and extensions, with web/ui.js and web/ui.css in the browser). Use before changing any markup, popover, card, surface or client script, so it keeps matching the TypeScript Ultimate.
---

# The web UI

The server renders every region as HTML strings in Agel and sends patches over one event stream
(`/events`); `web/ui.js` applies them (`replace`, `inner`, `append`) and wires behaviour. There is no client
framework. The look is the original's: its compiled stylesheet is `web/ref.css`, so the original's Tailwind
classes work as they are, and `web/ui.css` holds the port's own rules.

## Match the original

- Before writing markup, open the original's component (`web/src/…solid.tsx` or `extensions/<name>/…solid.tsx`
  in the TypeScript Ultimate) and copy its element structure, class lists, labels and wording. A class missing from
  `web/ref.css` does nothing: check before relying on it.
- Popovers: `popover-box name extra-classes body`, opened by a control with `data-popover-trigger=name
  data-post="/api/dialog" data-arg-name=name` and listed in `*popover-dialogs*` if it is a `dialog-frame`.
  `ui.js` places it by its trigger and closes it on Esc or an outside click.
- Buttons post with `data-post="/api/<action>"` and `data-arg-<key>="value"` (the body gets `key`); forms use
  `data-form`. Actions are `defaction` in an extension or a branch of `action` in `server.agel`.
- Escape every text from people or models with `e`, attributes with `attr`.
- Icons: `(icon "lucide-name" classes)` from `icons.agel`, the same Lucide set as the original.

## Rules that bite

- `web/ui.js` and `web/ui.css` are cached by the running server: restart it (or the preview) after editing them.
- Review diffs live in a shadow root per file (the original's @pierre/diffs markup, `web/diffs.css`). Files over
  300 rows are windowed: the grid arrives in `<template data-window>`, rows past the first 300 arrive plain and
  get their colours from `/api/review-lines` as they scroll in.
- Long renders block the server (both hosts are single-threaded): keep per-row work linear, avoid `nth` in loops,
  and measure with `clock/ms` on a long input.
- A redraw keeps the scroll of panels that have an id and `overflow-y-auto`; give a new scrolling panel both.

Then follow the `verify-ui` skill.
