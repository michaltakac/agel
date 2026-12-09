// The reel player, as the original's (extensions/reel/player.solid.tsx):
// full screen, autoplaying with a crossfade; the left and right thirds step,
// the middle pauses; ←/→ and Space; a swipe on a phone; a filmstrip; a
// remembered speed (1×, 2×, 0.5×); on the last frame the question's card.
(() => {
  const FADE_MS = 300, FRAME_MS = 1600, SPEEDS = [1, 2, 0.5], SWIPE_PX = 40;
  const full = new Map();   // file -> data URI, the last 12 kept
  const thumbs = new Map(); // file -> 192 px blob URL
  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  const icon = {
    left: '<svg class="pointer-events-none absolute top-1/2 left-2 hidden size-6 -translate-y-1/2 text-muted-foreground/60 sm:block" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m15 18-6-6 6-6"/></svg>',
    right: '<svg class="pointer-events-none absolute top-1/2 right-2 hidden size-6 -translate-y-1/2 text-muted-foreground/60 sm:block" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m9 18 6-6-6-6"/></svg>',
    x: '<svg class="size-4" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg>',
    play: '<svg class="size-3.5" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polygon points="6 3 20 12 6 21 6 3"/></svg>',
    pause: '<svg class="size-3.5" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="14" y="4" width="4" height="16" rx="1"/><rect x="6" y="4" width="4" height="16" rx="1"/></svg>',
  };

  async function imageOf(f) {
    if (full.has(f)) return full.get(f);
    const r = await fetch("/api/reel-frame", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ f }) });
    const j = await r.json();
    if (!r.ok || !j.src) throw new Error(j.error || "missing");
    full.set(f, j.src);
    while (full.size > 12) full.delete(full.keys().next().value);
    return j.src;
  }
  async function thumbOf(f) {
    if (thumbs.has(f)) return thumbs.get(f);
    const src = await imageOf(f);
    const blob = await (await fetch(src)).blob();
    const bmp = await createImageBitmap(blob);
    const w = 192, h = Math.max(1, Math.round((bmp.height / bmp.width) * w));
    const canvas = document.createElement("canvas"); canvas.width = w; canvas.height = h;
    canvas.getContext("2d").drawImage(bmp, 0, 0, w, h);
    const url = URL.createObjectURL(await new Promise((ok) => canvas.toBlob(ok, "image/png")));
    thumbs.set(f, url);
    return url;
  }
  function fillThumbs(root) {
    root.querySelectorAll("img[data-reel-thumb]:not([src])").forEach((img) => {
      thumbOf(img.dataset.f).then((u) => { img.src = u; }, () => {});
    });
  }
  fillThumbs(document);
  if (window.Ultimate) Ultimate.onPatch(() => fillThumbs(document));

  function open(chip) {
    const reel = JSON.parse(chip.dataset.reel);
    const frames = reel.frames;
    const card = chip.closest("form.question, [data-ui=message-card-body]");
    let at = 0, playing = true, ended = false, timer = 0, touch = null;
    let speed = Number(localStorage.getItem("ext.reel.speed")) || 1;
    const layer = document.createElement("div");
    layer.className = "fixed inset-0 z-50 bg-black/50";
    layer.setAttribute("data-reel-layer", "");
    layer.innerHTML =
      '<div role="dialog" aria-modal="true" tabindex="-1" data-reel class="fixed inset-0 z-50 flex h-[100dvh] max-h-none w-screen max-w-none flex-col gap-0 rounded-none border-0 bg-background p-0 outline-none">' +
      '<h2 class="sr-only">Reel: ' + esc(reel.title) + '</h2><p class="sr-only">The screenshots this branch took, played in order.</p>' +
      '<header class="flex h-10 shrink-0 items-center gap-2 border-b border-border/60 px-3 font-mono text-[11px] text-muted-foreground">' +
      '<span class="min-w-0 truncate text-foreground/80">' + esc(reel.title) + '</span><span class="shrink-0" data-reel-count></span>' +
      '<button type="button" class="ml-auto shrink-0 rounded px-1.5 py-0.5 hover:text-foreground" aria-label="Change reel playback speed" title="Speed" data-reel-speed></button>' +
      '<button type="button" aria-label="Close reel" class="shrink-0 rounded p-1 hover:text-foreground" data-reel-close>' + icon.x + '</button></header>' +
      '<button type="button" aria-label="Toggle playback on the screenshot" class="relative min-h-0 flex-1 touch-pan-y bg-terminal select-none" data-reel-stage>' +
      '<span class="absolute inset-0 hidden place-items-center font-mono text-[12px] font-normal text-muted-foreground" data-reel-missing>This screenshot is no longer stored.</span>' +
      icon.left + icon.right + '</button>' +
      '<footer class="shrink-0 border-t border-border/60 pb-[env(safe-area-inset-bottom)]">' +
      '<div class="flex min-w-0 items-center gap-2 px-3 pt-2 font-mono text-[11px] text-muted-foreground">' +
      '<button type="button" class="shrink-0 rounded p-1 text-foreground/80 hover:text-foreground" data-reel-toggle></button>' +
      '<span class="shrink-0 text-foreground/70" data-reel-agent></span><span class="min-w-0 truncate" data-reel-step></span><span class="shrink-0" data-reel-times></span></div>' +
      '<div class="flex gap-1.5 overflow-x-auto px-3 py-2" data-reel-strip>' +
      frames.map((fr, i) => '<div class="shrink-0" data-frame="' + i + '"><button type="button" aria-label="Reel frame ' + (i + 1) + ': ' + esc(fr.step) + '" class="h-10 w-16 shrink-0 overflow-hidden rounded-sm border bg-terminal transition-[border-color,opacity]" data-reel-go="' + i + '"><img alt="" class="size-full object-cover object-top" data-reel-thumb decoding="async" data-f="' + esc(fr.f) + '"></button></div>').join("") +
      '</div><div class="max-h-[45dvh] overflow-y-auto border-t border-border/60 bg-card/60" data-reel-answer hidden></div></footer></div>';
    document.body.appendChild(layer);
    const $ = (s) => layer.querySelector(s);
    const stage = $("[data-reel-stage]"), dialog = $("[data-reel]");
    fillThumbs(layer);
    dialog.focus();

    function show(index) {
      const fr = frames[index];
      $("[data-reel-missing]").style.display = "none";
      imageOf(fr.f).then((src) => {
        if (index !== at) return;
        const img = document.createElement("img");
        img.alt = fr.step;
        img.className = "absolute inset-0 size-full bg-terminal object-contain p-2 transition-opacity ease-out";
        img.style.opacity = "0"; img.style.transitionDuration = FADE_MS + "ms";
        img.src = src;
        stage.insertBefore(img, $("[data-reel-missing]"));
        requestAnimationFrame(() => { img.style.opacity = "1"; });
        const layers = stage.querySelectorAll("img");
        for (let i = 0; i < layers.length - 2; i++) layers[i].remove();
        schedule();
      }, () => { if (index === at) { $("[data-reel-missing]").style.display = "grid"; schedule(); } });
      [index + 1, index + 2].forEach((n) => { if (frames[n]) imageOf(frames[n].f).catch(() => {}); });
    }
    function schedule() {
      clearTimeout(timer);
      if (!playing) return;
      timer = setTimeout(() => {
        if (at + 1 < frames.length) { at++; render(); }
        else { playing = false; ended = true; render(false); }
      }, FRAME_MS / speed);
    }
    function render(load = true) {
      const fr = frames[at];
      $("[data-reel-count]").textContent = "· " + (at + 1) + "/" + frames.length + (reel.earlier > 0 ? " · +" + reel.earlier + " earlier" : "");
      $("[data-reel-speed]").textContent = speed + "×";
      const t = $("[data-reel-toggle]");
      t.innerHTML = playing ? icon.pause : icon.play;
      t.setAttribute("aria-label", playing ? "Pause reel" : "Play reel");
      $("[data-reel-agent]").textContent = fr.agent;
      $("[data-reel-step]").textContent = fr.step;
      $("[data-reel-times]").textContent = fr.count > 1 ? "×" + fr.count : "";
      layer.querySelectorAll("[data-reel-go]").forEach((b) => {
        const cur = Number(b.dataset.reelGo) === at;
        b.toggleAttribute("aria-current", cur);
        b.classList.toggle("border-brand", cur); b.classList.toggle("opacity-100", cur);
        b.classList.toggle("border-border/60", !cur); b.classList.toggle("opacity-50", !cur);
      });
      layer.querySelector('[data-frame="' + at + '"]')?.scrollIntoView({ block: "nearest", inline: "center", behavior: "smooth" });
      const answer = $("[data-reel-answer]");
      const last = at === frames.length - 1 && (ended || !playing) && card && document.contains(card);
      if (last && !answer.firstChild) { const copy = card.cloneNode(true); copy.querySelectorAll("[data-reel-chip]").forEach((c) => c.remove()); answer.appendChild(copy); }
      answer.hidden = !last;
      if (load) show(at); else clearTimeout(timer);
    }
    function go(index) { playing = false; ended = false; at = Math.max(0, Math.min(frames.length - 1, index)); render(); }
    function toggle() {
      if (ended) { ended = false; at = 0; playing = true; render(); }
      else { playing = !playing; render(playing); if (!playing) clearTimeout(timer); }
    }
    function close() { clearTimeout(timer); layer.remove(); chip.focus(); }

    layer.addEventListener("click", (e) => {
      if (e.target === layer) return close();
      if (e.target.closest("[data-reel-close]")) return close();
      if (e.target.closest("[data-reel-speed]")) { speed = SPEEDS[(SPEEDS.indexOf(speed) + 1) % SPEEDS.length] || 1; localStorage.setItem("ext.reel.speed", String(speed)); render(false); schedule(); return; }
      if (e.target.closest("[data-reel-toggle]")) return toggle();
      const g = e.target.closest("[data-reel-go]"); if (g) return go(Number(g.dataset.reelGo));
      if (e.target.closest("[data-reel-stage]")) {
        if (!e.detail) return toggle();
        const { left, width } = stage.getBoundingClientRect();
        const third = (e.clientX - left) / width;
        if (third < 1 / 3) go(at - 1); else if (third > 2 / 3) go(at + 1); else toggle();
      }
    });
    stage.addEventListener("touchstart", (e) => { const t = e.touches[0]; if (t) touch = { x: t.clientX, y: t.clientY }; });
    stage.addEventListener("touchend", (e) => {
      const s = touch, t = e.changedTouches[0]; touch = null;
      if (!s || !t) return;
      const dx = t.clientX - s.x;
      if (Math.abs(dx) < SWIPE_PX || Math.abs(dx) < Math.abs(t.clientY - s.y)) return;
      e.preventDefault(); go(dx < 0 ? at + 1 : at - 1);
    });
    dialog.addEventListener("keydown", (e) => {
      if (e.target.closest && e.target.closest("[data-reel-answer]")) return;
      if (e.key === "ArrowRight") go(at + 1);
      else if (e.key === "ArrowLeft") go(at - 1);
      else if (e.key === " ") toggle();
      else if (e.key === "Escape") close();
      else return;
      e.preventDefault(); e.stopPropagation();
    });
    render();
  }

  const LOADER = '<svg class="size-3 motion-safe:animate-spin" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12a9 9 0 1 1-6.219-8.56"/></svg>';
  async function branch(button) {
    if (button.dataset.reel) return open(button);
    const film = button.querySelector("svg").outerHTML;
    button.querySelector("svg").outerHTML = LOADER;
    let reel = null;
    try {
      const r = await fetch("/api/reel-branch", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ conversation: button.dataset.argConversation }) });
      if (r.ok) reel = await r.json();
    } catch {}
    button.querySelector("svg").outerHTML = film;
    if (!reel || !reel.frames || reel.frames.length < 2) {
      button.disabled = true;
      button.classList.add("cursor-default", "hover:text-muted-foreground");
      button.querySelector("span").textContent = "No screenshots to replay";
      return;
    }
    button.dataset.reel = JSON.stringify(reel);
    open(button);
  }
  document.addEventListener("click", (e) => {
    const chip = e.target.closest && e.target.closest("[data-reel-chip]");
    if (chip) { e.preventDefault(); return open(chip); }
    const b = e.target.closest && e.target.closest("[data-reel-branch]");
    if (b && !b.disabled) { e.preventDefault(); branch(b); }
  });
})();
