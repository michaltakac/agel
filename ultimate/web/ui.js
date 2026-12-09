// Ultimate in Agel: the browser side. It holds no application logic. The
// Agel server renders every piece of HTML; this file only
//   - applies the server's patches from one event stream (replace, inner,
//     append, remove, title, url, toast),
//   - sends clicks, forms and keys back as small JSON posts,
//   - does what only a page can: keyboard shortcuts, the palette filter,
//     scrolling, the theme class, focus and drafts.
"use strict";
(() => {
  let stream = null;
  const handlers = {}, patched = [];
  const $ = (s, r = document) => r.querySelector(s);
  const params = () => Object.fromEntries(new URLSearchParams(location.search));

  // ---- talking to the server
  const tz = (() => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone; } catch (_) { return ""; } })();
  function post(url, body) {
    return fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Ultimate-Stream": stream || "" },
      body: JSON.stringify(Object.assign({ stream, tz }, body || {})),
    }).catch(() => {});
  }
  function dataArgs(el) {
    const out = {};
    for (const [k, v] of Object.entries(el.dataset)) if (k.startsWith("arg")) out[k.slice(3).toLowerCase()] = v;
    return out;
  }

  // ---- patches: "mode selector" on the first data line, HTML after it
  function nearBottom(el) { return el && el.scrollHeight - el.scrollTop - el.clientHeight < 80; }
  function apply(raw) {
    const nl = raw.indexOf("\n");
    const head = nl < 0 ? raw : raw.slice(0, nl), html = nl < 0 ? "" : raw.slice(nl + 1);
    const sp = head.indexOf(" ");
    const mode = sp < 0 ? head : head.slice(0, sp), sel = sp < 0 ? "" : head.slice(sp + 1);
    if (mode === "title") { document.title = html; return; }
    if (mode === "url") { if (location.search !== html) history.pushState(null, "", html || location.pathname); return; }
    if (mode === "toast") { toast(html); return; }
    if (mode === "focus") { const f = $(sel); if (f) f.focus(); return; }
    if (mode === "event") { (handlers[sel] || []).forEach((f) => { try { f(html); } catch (err) { console.error(err); } }); return; }
    const el = sel ? document.getElementById(sel) : null;
    if (!el) return;
    const scroller = $("#scroll"), follow = nearBottom(scroller);
    const keep = captureFocus(el);
    if (mode === "replace") el.outerHTML = html;
    else if (mode === "inner") el.innerHTML = html;
    else if (mode === "append") el.insertAdjacentHTML("beforeend", html);
    else if (mode === "remove") el.remove();
    restoreFocus(keep);
    if (follow && scroller) scroller.scrollTop = scroller.scrollHeight;
    wire();
    patched.forEach((f) => { try { f(el); } catch (err) { console.error(err); } });
  }
  // A patch must not eat what the person is typing.
  function captureFocus(region) {
    const a = document.activeElement;
    if (!a || !a.id || !region.contains(a)) return null;
    return { id: a.id, value: a.value, start: a.selectionStart, end: a.selectionEnd };
  }
  function restoreFocus(k) {
    if (!k) return;
    const el = document.getElementById(k.id);
    if (!el) return;
    if ("value" in el && k.value !== undefined) el.value = k.value;
    el.focus();
    try { el.setSelectionRange(k.start, k.end); } catch (_) {}
  }
  function toast(text) {
    const box = $("#toasts"); if (!box) return;
    const t = document.createElement("div"); t.className = "toast"; t.textContent = text;
    box.appendChild(t); setTimeout(() => t.remove(), 5000);
  }

  // ---- the event stream
  function connect() {
    const es = new EventSource("/events" + location.search);
    es.addEventListener("hello", (e) => { stream = e.data; document.documentElement.dataset.live = "1"; $("#statusbar")?.classList.remove("offline"); });
    es.addEventListener("patch", (e) => apply(e.data));
    es.addEventListener("heartbeat", () => {});
    es.onerror = () => { delete document.documentElement.dataset.live; $("#statusbar")?.classList.add("offline"); const l = $("#conn-label"); if (l) l.textContent = "reconnecting…"; };
  }

  // ---- client-only actions
  const actions = {
    palette() { const o = $("#palette"); if (!o) return; o.hidden = !o.hidden; if (!o.hidden) { const i = $("#palette input"); i.value = ""; filter(i); i.focus(); } },
    close() { document.querySelectorAll(".overlay").forEach((o) => { if (o.id === "palette") o.hidden = true; }); post("/api/dialog", { name: "" }); },
    theme() { const d = document.documentElement.classList.toggle("dark"); localStorage.setItem("ultimate.theme", d ? "dark" : "light"); },
    sidebar() { $(".shell")?.classList.toggle("no-sidebar"); },
    panel() { $(".shell")?.classList.toggle("no-panel"); },
    focus() { $("#composer-text")?.focus(); },
  };
  // Extensions' browser parts (/ext.js) add actions and listen to
  // server events through this one object.
  window.Ultimate = {
    actions, post: (u, b) => post(u, b), run: (c) => run(c),
    on(name, f) { (handlers[name] = handlers[name] || []).push(f); },
    onPatch(f) { patched.push(f); },
  };
  function run(command) {
    if (!command) return;
    if (command.startsWith("action:")) actions[command.slice(7)]?.();
    else if (command.startsWith("post:")) { const [url, q] = command.slice(5).split("?"); post(url, Object.fromEntries(new URLSearchParams(q || ""))); }
    else if (command.startsWith("nav:")) nav(command.slice(4));
  }
  function nav(href) {
    const q = Object.fromEntries(new URLSearchParams(href.startsWith("?") ? href : "?" + (href.split("?")[1] || "")));
    history.pushState(null, "", "?" + new URLSearchParams(q));
    post("/api/view", q);
  }

  // ---- palette filtering, the one list behaviour the page owns
  function filter(input) {
    const list = $(input.dataset.filter); if (!list) return;
    const words = input.value.toLowerCase().split(/\s+/).filter(Boolean);
    let first = null;
    list.querySelectorAll(".item").forEach((it) => {
      const hit = words.every((w) => it.textContent.toLowerCase().includes(w));
      it.hidden = !hit; it.classList.remove("active"); if (hit && !first) first = it;
    });
    list.querySelectorAll(".group").forEach((g) => {
      let n = g.nextElementSibling, any = false;
      while (n && !n.classList.contains("group")) { if (!n.hidden) any = true; n = n.nextElementSibling; }
      g.hidden = !any;
    });
    first?.classList.add("active");
  }
  function moveActive(list, dir) {
    const items = [...list.querySelectorAll(".item:not([hidden])")];
    const i = items.findIndex((x) => x.classList.contains("active"));
    items[i]?.classList.remove("active");
    const next = items[Math.max(0, Math.min(items.length - 1, i + dir))];
    next?.classList.add("active"); next?.scrollIntoView({ block: "nearest" });
  }

  // ---- events
  document.addEventListener("click", (e) => {
    const t = e.target.closest("[data-post],[data-nav],[data-action],[data-run]");
    if (!t) return;
    if (t.hasAttribute("data-nav")) { e.preventDefault(); nav(t.getAttribute("href")); return; }
    if (t.dataset.action) { e.preventDefault(); actions[t.dataset.action]?.(t); return; }
    if (t.dataset.run) { e.preventDefault(); const o = t.closest(".overlay"); if (o?.id === "palette") o.hidden = true; run(t.dataset.run); return; }
    e.preventDefault();
    // A button marked data-collect also sends the named fields of its
    // [data-fields] container: a form inside a dialog, which is a form.
    const g = t.hasAttribute("data-collect") ? t.closest("[data-fields]") : null, fields = {};
    g?.querySelectorAll("[name]").forEach((x) => { if (x.type !== "checkbox" || x.checked) fields[x.name] = x.value; });
    post(t.dataset.post, Object.assign(fields, dataArgs(t)));
  });
  let pendingAnswer = null;
  function flushAnswer() { if (pendingAnswer) { clearTimeout(pendingAnswer.timer); pendingAnswer.fire(); } }
  function undoAnswer() { if (pendingAnswer) { clearTimeout(pendingAnswer.timer); pendingAnswer.f.classList.remove("undo"); pendingAnswer = null; } }
  document.addEventListener("click", (e) => { if (e.target.closest("[data-undo-cancel]")) undoAnswer(); });
  document.addEventListener("keydown", (e) => {
    if (!pendingAnswer) return;
    if (e.key === "Escape") { e.preventDefault(); e.stopImmediatePropagation(); undoAnswer(); }
    else if (e.key === "Enter") { e.preventDefault(); e.stopImmediatePropagation(); flushAnswer(); }
  }, true);
  // A question card's keys, as the original's: a letter (y/n on Yes/No, o
  // for Something else) or a step's number chooses on the first question
  // still unanswered, else the last; on several choice it toggles.
  document.addEventListener("keydown", (e) => {
    if (e.metaKey || e.ctrlKey || e.altKey || e.key.length !== 1) return;
    if (e.target.closest("input, textarea, select, [contenteditable]")) return;
    const cards = [...document.querySelectorAll("form.question")]; const card = cards[cards.length - 1]; if (!card) return;
    const qs = [...card.querySelectorAll("[data-question]")]; if (!qs.length) return;
    const q = qs.find((x) => !x.querySelector("input:checked")) || qs[qs.length - 1];
    const k = e.key.toLowerCase();
    if (k === "o") { const o = q.querySelector('input[type=text][name^="o"]'); if (o) { e.preventDefault(); o.focus(); } return; }
    const opt = [...q.querySelectorAll("label.q-opt")].find((l) => (l.querySelector(".q-letter")?.textContent || l.textContent).trim().toLowerCase() === k);
    const input = opt?.querySelector("input[type=radio], input[type=checkbox]"); if (!input) return;
    e.preventDefault();
    input.checked = input.type === "checkbox" ? !input.checked : true;
    input.dispatchEvent(new Event("change", { bubbles: true }));
  });
  // An option's preview follows the hovered or focused option, and the
  // chosen one when the pointer leaves.
  function showPreview(q, opt) {
    const box = q?.querySelector("[data-previews]"); if (!box) return;
    const opts = [...q.querySelectorAll("label.q-opt")].filter((l) => l.querySelector("input[type=radio], input[type=checkbox]"));
    let i = opts.indexOf(opt);
    if (i < 0) i = opts.findIndex((l) => l.querySelector("input:checked"));
    if (i < 0) return;
    box.querySelectorAll("[data-preview]").forEach((p) => { p.hidden = Number(p.dataset.preview) !== i; });
  }
  for (const ev of ["pointerover", "focusin", "change"]) document.addEventListener(ev, (e) => {
    const opt = e.target.closest?.("label.q-opt"); if (!opt) return;
    showPreview(opt.closest("[data-question]"), ev === "change" ? null : opt);
  });
  document.addEventListener("pointerout", (e) => {
    const q = e.target.closest?.("[data-question]"); if (q && !q.contains(e.relatedTarget)) showPreview(q, null);
  });
  document.addEventListener("submit", (e) => {
    const f = e.target.closest("form[data-form]"); if (!f) return;
    e.preventDefault();
    const body = Object.fromEntries(new FormData(f));
    if (e.submitter?.name) body[e.submitter.name] = e.submitter.value;
    // An answer waits 3 s before it goes, as the original's: Esc or Undo
    // takes it back, Enter or Send again sends it now.
    if (f.dataset.undo !== undefined) {
      if (pendingAnswer) { flushAnswer(); return; }
      const args = Object.assign(dataArgs(f), body);
      const fire = () => { pendingAnswer = null; f.classList.remove("undo"); post(f.dataset.form, args); };
      pendingAnswer = { f, fire, timer: setTimeout(fire, 3000) };
      f.classList.add("undo");
      return;
    }
    post(f.dataset.form, Object.assign(dataArgs(f), body));
    if (f.dataset.clear !== undefined) { f.reset(); localStorage.removeItem("draft." + location.search); }
  });
  document.addEventListener("input", (e) => {
    if (e.target.dataset.filter) filter(e.target);
    if (e.target.id === "composer-text") { localStorage.setItem("draft." + location.search, e.target.value); grow(e.target); }
  });
  function grow(t) { t.style.height = "auto"; t.style.height = Math.min(t.scrollHeight, 260) + "px"; }

  const isMac = /Mac|iPhone|iPad/.test(navigator.platform);
  function keyName(e) {
    const parts = [];
    if (isMac ? e.metaKey : e.ctrlKey) parts.push("mod");
    if (e.altKey) parts.push("alt");
    if (e.shiftKey) parts.push("shift");
    parts.push(e.key.length === 1 ? e.key.toLowerCase() : e.key.toLowerCase());
    return parts.join("+");
  }
  document.addEventListener("keydown", (e) => {
    const t = e.target;
    if (t.dataset?.filter) {
      const list = $(t.dataset.filter);
      if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); moveActive(list, e.key === "ArrowDown" ? 1 : -1); return; }
      if (e.key === "Enter") { e.preventDefault(); list.querySelector(".item.active")?.click(); return; }
      if (e.key === "Escape") { $("#palette").hidden = true; return; }
    }
    if (t.dataset?.enter !== undefined && e.key === "Enter" && !e.shiftKey && !e.isComposing) {
      e.preventDefault();
      const f = t.closest("form"); const mode = f.querySelector("[name=mode]");
      if (mode) mode.value = e.altKey ? "followUp" : "steer";
      if (t.value.trim()) f.requestSubmit();
      return;
    }
    const keys = JSON.parse($("#keys")?.textContent || "{}");
    const name = keyName(e);
    const typing = /INPUT|TEXTAREA|SELECT/.test(t.tagName);
    if (keys[name] && (!typing || name.startsWith("mod+") || name === "escape")) { e.preventDefault(); run(keys[name]); }
  });
  window.addEventListener("popstate", () => post("/api/view", params()));

  // Elements the server just drew may need the page's touch.
  // Tabs: a [data-tabs=name] group of .tab[data-tab] buttons shows the
  // [data-panel-of=name] panel whose data-panel matches; the choice is kept
  // per tab (sessionStorage) and survives patches. The event log's source
  // tabs and "errors only" filter its rows the same way.
  function tabsInit() {
    document.querySelectorAll("[data-tabs]").forEach((box) => {
      const name = box.dataset.tabs;
      const tabs = [...box.querySelectorAll(".tab[data-tab]")].filter((t) => t.closest("[data-tabs]") === box);
      if (!tabs.length) return;
      const saved = sessionStorage.getItem("tab." + name);
      const cur = tabs.some((t) => t.dataset.tab === saved) ? saved : tabs[0].dataset.tab;
      tabs.forEach((t) => { const on = t.dataset.tab === cur; t.classList.toggle("on", on); t.toggleAttribute("data-selected", on); t.toggleAttribute("data-checked", on); });
      document.querySelectorAll('[data-panel-of="' + name + '"]').forEach((p) => { p.hidden = p.dataset.panel !== cur; });
      if (name === "evsrc") { const ev = $("#events"); if (ev) ev.dataset.show = cur; }
    });
    const ev = $("#events"), only = document.querySelector("[data-errors-only]");
    if (ev && only) { only.checked = sessionStorage.getItem("events.errors") === "1"; ev.classList.toggle("errors-only", only.checked); }
  }
  document.addEventListener("click", (e) => {
    const t = e.target.closest(".tab[data-tab]"); if (!t) return;
    const box = t.closest("[data-tabs]"); if (!box) return;
    sessionStorage.setItem("tab." + box.dataset.tabs, t.dataset.tab); tabsInit();
  });
  document.addEventListener("change", (e) => {
    if (e.target.matches("[data-errors-only]")) { sessionStorage.setItem("events.errors", e.target.checked ? "1" : "0"); tabsInit(); }
    const auto = e.target.closest("form[data-autosubmit]"); if (auto) auto.requestSubmit();
  });
  // Inbox keys, as the original's: j/k select the next or previous item,
  // Shift+Enter sends the open card with its picks, Shift+O opens its branch.
  function inboxItems() { return [...document.querySelectorAll(".inbox .inbox-item")]; }
  document.addEventListener("keydown", (e) => {
    const items = inboxItems(); if (!items.length) return;
    const typing = e.target.closest("input, textarea, select, [contenteditable]");
    if (typing && !(e.shiftKey && e.key === "Enter")) return;
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    const at = Math.max(0, items.findIndex((x) => x.classList.contains("current")));
    if (!e.shiftKey && (e.key === "j" || e.key === "k")) { const n = items[Math.max(0, Math.min(items.length - 1, at + (e.key === "j" ? 1 : -1)))]; if (n && n !== items[at]) n.click(); e.preventDefault(); }
    else if (e.shiftKey && e.key === "Enter") { const f = document.querySelector("[data-inbox-item] form.question"); if (f) { e.preventDefault(); f.requestSubmit(); } }
    else if (e.shiftKey && (e.key === "O" || e.key === "o")) { const a = document.querySelector("[data-inbox-item] [data-open-branch]"); if (a) { e.preventDefault(); a.click(); } }
  });
  // Popovers sit above (or below) the control that opened them, as the
  // original's do; a click outside the card or Esc closes them.
  function placePopovers() {
    document.querySelectorAll(".popover-layer").forEach((layer) => {
      const card = layer.querySelector(".popover-card"); if (!card) return;
      const trigger = document.querySelector('[data-popover-trigger="' + layer.dataset.popover + '"]');
      if (!trigger) return;
      const r = trigger.getBoundingClientRect(), w = card.offsetWidth, h = card.offsetHeight;
      const left = Math.max(8, Math.min(innerWidth - w - 8, r.right - w));
      const below = r.top < h + 16;
      card.style.left = (r.left < innerWidth / 2 ? Math.max(8, r.left) : left) + "px";
      card.style.top = (below ? r.bottom + 6 : r.top - h - 6) + "px";
    });
  }
  document.addEventListener("click", (e) => {
    if (e.target.classList?.contains("popover-layer")) { e.preventDefault(); post("/api/dialog", { name: "" }); }
  }, true);
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && document.querySelector(".popover-layer")) { e.preventDefault(); e.stopImmediatePropagation(); post("/api/dialog", { name: "" }); }
  }, true);
  addEventListener("resize", placePopovers);
  // Review diffs: each file's markup sits in a declarative shadow root
  // (pierre's, as the original's). A patch's innerHTML leaves the template
  // inert, so it is attached here; selection and the "+" button work inside.
  function attachDiffs() {
    document.querySelectorAll("diffs-container > template[shadowrootmode]").forEach((t) => {
      const host = t.parentElement;
      const root = host.shadowRoot || host.attachShadow({ mode: "open" });
      root.replaceChildren(t.content.cloneNode(true));
      t.remove();
      wireDiff(host, root);
    });
    document.querySelectorAll("diffs-container").forEach((host) => { if (host.shadowRoot && !host.dataset.wired) wireDiff(host, host.shadowRoot); });
  }
  function rowSide(row) {
    const code = row.closest("code");
    if (code && code.hasAttribute("data-deletions")) return "old";
    if (code && code.hasAttribute("data-additions")) return "new";
    return row.dataset.lineType === "change-deletion" ? "old" : "new";
  }
  function rowsAt(root, index) { return root.querySelectorAll(`[data-line-index="${index}"]`); }
  function wireDiff(host, root) {
    host.dataset.wired = "1";
    const file = host.closest("[data-review-file]")?.dataset.reviewFile;
    let sel = null, hovered = null;
    const paint = () => {
      root.querySelectorAll("[data-selected-line]").forEach((el) => el.removeAttribute("data-selected-line"));
      if (!sel) return;
      const lo = Math.min(sel.a, sel.b), hi = Math.max(sel.a, sel.b);
      root.querySelectorAll("[data-gutter] [data-column-number], [data-content] [data-line]").forEach((el) => {
        const n = +(el.dataset.columnNumber || el.dataset.line);
        if (n >= lo && n <= hi && rowSide(el) === sel.side) el.setAttribute("data-selected-line", "");
      });
    };
    const finish = () => {
      if (!sel) return;
      const s = sel; sel = null;
      post("/api/review-write", { file, start: Math.min(s.a, s.b), end: Math.max(s.a, s.b), side: s.side });
    };
    root.addEventListener("pointerdown", (e) => {
      const num = e.target.closest("[data-gutter] [data-column-number], [data-utility-button]");
      if (!num) return;
      const row = num.closest("[data-column-number]") || hovered;
      if (!row) return;
      e.preventDefault();
      const n = +row.dataset.columnNumber;
      sel = { a: n, b: n, side: rowSide(row) };
      paint();
    });
    root.addEventListener("pointerover", (e) => {
      const row = e.target.closest("[data-gutter] [data-column-number], [data-content] [data-line]");
      if (sel && row && rowSide(row) === sel.side) { sel.b = +(row.dataset.columnNumber || row.dataset.line); paint(); }
      if (!row || row === hovered) return;
      root.querySelectorAll("[data-hovered]").forEach((el) => el.removeAttribute("data-hovered"));
      root.querySelectorAll("[data-gutter-utility-slot]").forEach((el) => el.remove());
      const code = row.closest("code");
      code.querySelectorAll(`[data-line-index="${row.dataset.lineIndex}"]`).forEach((el) => el.setAttribute("data-hovered", ""));
      const gutterRow = code.querySelector(`[data-gutter] [data-line-index="${row.dataset.lineIndex}"]`);
      hovered = gutterRow;
      if (gutterRow) gutterRow.insertAdjacentHTML("beforeend", '<div data-gutter-utility-slot=""><button data-utility-button="" aria-label="Comment on this line"><svg width="16" height="16" viewBox="0 0 16 16"><use href="#diffs-icon-plus"></use></svg></button></div>');
    });
    root.addEventListener("pointerleave", () => {
      root.querySelectorAll("[data-hovered]").forEach((el) => el.removeAttribute("data-hovered"));
      root.querySelectorAll("[data-gutter-utility-slot]").forEach((el) => el.remove());
      hovered = null;
    });
    root.addEventListener("pointerup", finish);
  }
  document.addEventListener("pointerup", () => document.querySelectorAll("diffs-container").forEach((h) => h.shadowRoot?.dispatchEvent(new Event("pointerup"))));
  document.addEventListener("click", (e) => {
    const jump = e.target.closest("[data-review-jump]");
    if (jump) document.getElementById("review-file-" + jump.dataset.reviewJump)?.scrollIntoView({ block: "start" });
  });
  document.addEventListener("keydown", (e) => {
    const f = e.target.closest?.("form[data-enter-submits]");
    if (f && e.key === "Enter" && !e.shiftKey && !e.isComposing) { e.preventDefault(); f.requestSubmit(); }
    if (f && e.key === "Escape") { e.preventDefault(); post("/api/review-cancel", {}); }
  });
  function wire() {
    attachDiffs();
    placePopovers();
    tabsInit();
    const c = $("#composer-text");
    if (c && !c.dataset.wired) { c.dataset.wired = "1"; const d = localStorage.getItem("draft." + location.search); if (d && !c.value) c.value = d; grow(c); }
  }

  if (localStorage.getItem("ultimate.theme") === "light") document.documentElement.classList.remove("dark");
  wire();
  const s = $("#scroll"); if (s) s.scrollTop = s.scrollHeight;
  connect();
})();
