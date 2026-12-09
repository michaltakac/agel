// ShowMe's runner. Inside a preview that a walkthrough page embeds, it finds
// each saved step's control by what a person sees (label, kind, row; the
// matcher is window.__ui from ext.js) and acts on it. It answers only its
// parent window, from the origin in ?showme-runner=, and each reply carries
// the replay id so a stopped replay's reply cannot finish a later one.
(() => {
  const parentOrigin = new URLSearchParams(location.search).get('showme-runner')
  if (!parentOrigin || window.parent === window) return
  const ui = window.__ui
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
  const popups = () =>
    [...document.querySelectorAll('.overlay, [role=dialog], [role=alertdialog], dialog[open], [popover]:popover-open, .palette')]
      .filter((el) => ui.visible(el))
  const popupLabel = (el) =>
    (el.getAttribute('aria-label') || (el.querySelector('h2,h3,[role=heading]') || {}).innerText || 'a popup').trim().slice(0, 60)
  let openedByLastStep = []
  let ring = null
  const clearRing = () => { if (ring) ring.remove(); ring = null }
  const showRing = (el) => {
    clearRing()
    const r = el.getBoundingClientRect()
    ring = document.createElement('div')
    Object.assign(ring.style, {
      position: 'fixed', left: r.left - 4 + 'px', top: r.top - 4 + 'px', width: r.width + 8 + 'px', height: r.height + 8 + 'px',
      borderRadius: '8px', boxShadow: '0 0 0 9999px rgba(10,10,20,.42)', outline: '2px solid #7c5cff', zIndex: 2147483646, pointerEvents: 'none',
    })
    document.body.append(ring)
  }
  const spec = (step) => ({ label: step.label || '', kind: step.kind || '', row: step.row || '' })
  const describe = (step) => `"${step.label}"` + (step.kind ? ` (${step.kind})` : '') + (step.row ? ` on the row "${step.row}"` : '')

  // Waits for the step's control; closes an onboarding or palette popup in
  // the way (data-showme-dismiss), and breaks the step on any other popup.
  // The surface first: a step acts through the page's event stream, so
  // nothing happens until the stream says hello.
  async function live() {
    const until = Date.now() + 15000
    while (document.documentElement.dataset.live !== '1') {
      if (Date.now() > until) return false
      await sleep(80)
    }
    return true
  }
  async function locate(step, report) {
    if (!(await live())) return { reason: 'the preview page never connected to its server' }
    if (step.action === 'send') {
      const box = document.querySelector('#composer-text')
      if (!box) return { reason: 'there is no message box on the page' }
      return { el: box }
    }
    const until = Date.now() + 30000
    while (Date.now() < until) {
      const el = ui.find(spec(step))
      const blocking = popups().filter((p) => !(el && p.contains(el)) && !openedByLastStep.includes(p))
      if (el && !blocking.length) return { el }
      if (blocking.length) {
        const top = blocking[blocking.length - 1]
        const mayClose = top.matches('[data-showme-dismiss], .palette') || top.querySelector('[data-showme-dismiss]')
        if (!mayClose) return { reason: `${popupLabel(top)} is blocking the page` }
        report({ closing: popupLabel(top) })
        const close = top.querySelector('.close, [data-showme-close], [aria-label=Close]')
        if (close) close.click()
        else document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
        await sleep(300)
        continue
      }
      await sleep(80)
    }
    return { reason: `no control ${describe(step)} on the page` }
  }

  async function expectState(step) {
    if (!step.expect) return null
    const want = step.is || 'visible'
    const until = Date.now() + 10000
    while (Date.now() < until) {
      const el = ui.find({ label: step.expect, kind: step['expect-kind'] || '', row: '' })
      const textHit = !el && [...document.querySelectorAll('body *')].some((n) => n.childElementCount === 0 && ui.visible(n) && n.textContent.trim() === step.expect)
      if (want === 'gone' ? !el && !textHit
        : want === 'checked' ? el && el.checked
        : want === 'unchecked' ? el && !el.checked
        : el || textHit) return null
      await sleep(80)
    }
    return `"${step.expect}" was not ${want} 10 seconds after the step`
  }

  let current = null
  window.addEventListener('message', async (event) => {
    if (event.source !== window.parent || event.origin !== parentOrigin) return
    const m = event.data
    if (!m || m.showme !== 'step') return
    const reply = (extra) => window.parent.postMessage({ showme: 'reply', replay: m.replay, i: m.i, mode: m.mode, ...extra }, parentOrigin)
    current = m.replay
    try {
      const found = await locate(m.step, (x) => window.parent.postMessage({ showme: 'note', replay: m.replay, i: m.i, ...x }, parentOrigin))
      if (current !== m.replay) return
      if (found.reason) return reply({ ok: false, reason: found.reason })
      const el = found.el
      el.scrollIntoView({ block: 'center' })
      if (m.mode === 'locate') {
        const r = el.getBoundingClientRect()
        return reply({ ok: true, rect: { x: r.left, y: r.top, w: r.width, h: r.height } })
      }
      showRing(el)
      await sleep(350)   // the original's dwell on the target, in a verify too
      const before = popups()
      if (m.step.action === 'send') {
        ui.act(el, 'fill', m.step.label)
        if (el.form) el.form.requestSubmit()
      } else ui.act(el, m.step.action || 'click', m.step.value || '')
      await sleep(m.quick ? 50 : 200)
      clearRing()
      openedByLastStep = popups().filter((p) => !before.includes(p))
      const failed = await expectState(m.step)
      if (current !== m.replay) return
      reply(failed ? { ok: false, reason: failed } : { ok: true })
    } catch (e) {
      clearRing()
      reply({ ok: false, reason: String(e && e.message || e) })
    }
  })
  window.parent.postMessage({ showme: 'ready' }, parentOrigin)
})()
