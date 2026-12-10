// ShowMe's walkthrough player: /?showme=<conversation>:<call>. It frames the
// recorded preview, glides a cursor to each step's control, speaks the line
// and has the runner inside the preview act. With &verify=<token> it replays
// a candidate silently and reports whether it passed; with &play=<grant> it
// starts at once when the grant matches the one the card stored.
(() => {
  const root = document.getElementById('showme')
  const id = root.dataset.id
  const verify = root.dataset.verify || ''
  const quick = !!verify
  const $ = (s) => root.querySelector(s)
  const stage = $('.sm-stage'), frame = $('iframe'), cursor = $('.sm-cursor')
  const line = $('.sm-line'), count = $('.sm-count'), state = $('.sm-state')
  const btn = { back: $('[data-sm=back]'), pause: $('[data-sm=pause]'), forward: $('[data-sm=forward]'), stop: $('[data-sm=stop]'), play: $('[data-sm=play]') }
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
  const post = (path, body) => fetch(path, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })

  let script = null, origin = '', replay = 0, cur = 0, paused = false, running = false, skipSpeech = null, cursorAt = null
  const waiters = new Map()
  window.addEventListener('message', (event) => {
    if (event.source !== frame.contentWindow || event.origin !== origin) return
    const m = event.data || {}
    if (m.showme === 'note' && m.replay === replay && m.closing) line.textContent = 'Closing a popup in the way: ' + m.closing
    if (m.showme === 'ready') { const w = waiters.get('ready'); if (w) { waiters.delete('ready'); w(m) } }
    if (m.showme !== 'reply') return
    const key = m.replay + ':' + m.i + ':' + m.mode
    const w = waiters.get(key)
    if (w) { waiters.delete(key); w(m) }
  })
  const ask = (i, mode) => new Promise((resolve) => {
    const key = replay + ':' + i + ':' + mode
    waiters.set(key, resolve)
    frame.contentWindow.postMessage({ showme: 'step', replay, i, mode, quick, step: script.steps[i] }, origin)
    setTimeout(() => { if (waiters.delete(key)) resolve({ ok: false, lost: true, reason: 'the preview stopped answering' }) }, 60000)
  })

  // The stage: the preview renders at 1440 px (the width the recorder drives)
  // and is scaled down to fit a narrower window.
  const fit = () => {
    const w = stage.clientWidth, h = stage.clientHeight
    const scale = Math.min(1, w / 1440)
    Object.assign(frame.style, { width: (scale < 1 ? 1440 : w) + 'px', height: (scale < 1 ? h / scale : h) + 'px', transform: `scale(${scale})`, transformOrigin: '0 0' })
    return scale
  }
  window.addEventListener('resize', fit)

  const glide = async (rect) => {
    const scale = fit()
    const x = (rect.x + rect.w / 2) * scale, y = (rect.y + rect.h / 2) * scale
    const from = cursorAt || { x: x - 120, y: y + 40 }
    const d = Math.hypot(x - from.x, y - from.y)
    // the original's pacing: a 300–700 ms glide at 0.6 ms a pixel (verify too)
    const ms = Math.max(300, Math.min(700, d * 0.6))
    cursor.style.transition = 'none'
    cursor.style.transform = `translate(${from.x}px, ${from.y}px)`
    cursor.hidden = false
    await sleep(20)
    cursor.style.transition = `transform ${ms}ms cubic-bezier(.3,.7,.2,1)`
    cursor.style.transform = `translate(${x}px, ${y}px)`
    cursorAt = { x, y }
    await sleep(ms)
  }
  const speak = (text) => new Promise((resolve) => {
    if (quick || !('speechSynthesis' in window)) return resolve()
    speechSynthesis.cancel()
    const u = new SpeechSynthesisUtterance(text)
    const done = () => { skipSpeech = null; resolve() }
    u.onend = done; u.onerror = done
    skipSpeech = () => { speechSynthesis.cancel(); done() }
    speechSynthesis.speak(u)
    setTimeout(done, 1500 + text.length * 90)
  })

  const show = () => {
    const n = script ? script.steps.length : 0
    count.textContent = n ? `${Math.min(cur + 1, n)}/${n}` : ''
    const s = script ? script.state : 'loading'
    state.textContent = { recording: 'Recording…', verifying: 'Checking the route…', repairing: 'Repairing…', briefing: 'Preparing…', reported: 'ShowMe sent the branch what did not work.' }[s] || (script && script.changed ? 'route changed' : '') + (script && !script.running ? ' · preview stopped' : '')
    const playable = script && (verify ? script.steps.length : s === 'ready')
    btn.play.hidden = running || !playable
    for (const b of [btn.back, btn.pause, btn.forward, btn.stop]) b.hidden = !running
    btn.pause.textContent = paused ? 'Resume' : 'Pause'
  }

  async function run(from) {
    const mine = ++replay
    running = true; cur = from; paused = false; show()
    await sleep(600)   // the original's stage pause before the first step
    while (cur < script.steps.length) {
      if (mine !== replay) return
      while (paused && mine === replay) await sleep(100)
      const i = cur, step = script.steps[i]
      line.textContent = step.say || ''
      show()
      const at = await ask(i, 'locate')
      if (mine !== replay) return
      if (!at.ok) return broken(i, at)
      await glide(at.rect)
      const [acted] = await Promise.all([ask(i, 'act'), speak(step.say || '')])
      if (mine !== replay) return
      if (!acted.ok) return broken(i, acted)
      // time to read the step's line, as the original: 1.2 s and 50 ms a character
      if (!quick) await sleep(1200 + (step.say || '').length * 50)
      if (cur === i) cur = i + 1
    }
    running = false
    cursor.hidden = true
    line.textContent = verify ? 'The route plays.' : 'Done.'
    cur = 0
    show()
    if (verify) finish(true)
  }
  async function broken(i, reply) {
    running = false
    cursor.hidden = true
    line.textContent = `Step ${i + 1} broke: ${reply.reason}`
    show()
    if (verify) return finish(false, i, reply.reason)
    if (reply.lost) { state.textContent = 'The preview is not answering.'; return }
    await post('/api/showme-repair', { id, step: i, reason: reply.reason })
    script.state = 'repairing'
    show()
  }
  async function finish(ok, step, reason) {
    await post('/api/showme-verified', { id, token: verify, ok, step: step ?? -1, reason: reason || '' })
    document.body.dataset.showmeResult = ok ? 'verified: the route plays' : `step ${step} failed: ${reason}`
    document.body.dataset.showme = 'done'
  }

  btn.play.onclick = () => run(0)
  btn.stop.onclick = () => { replay++; running = false; cur = 0; cursor.hidden = true; if (skipSpeech) skipSpeech(); line.textContent = ''; show() }
  btn.pause.onclick = () => { paused = !paused; show() }
  btn.back.onclick = () => { const to = Math.max(0, cur - 1); if (skipSpeech) skipSpeech(); run(to) }
  btn.forward.onclick = () => { if (skipSpeech) skipSpeech() }

  async function load() {
    const r = await fetch(`/api/showme-script?id=${encodeURIComponent(id)}${verify ? '&verify=' + encodeURIComponent(verify) : ''}`)
    const next = r.ok ? await r.json() : null
    if (!next) { state.textContent = 'There is no walkthrough here.'; return null }
    const first = !script
    if (!running) script = next
    else script.state = next.state
    if (first && next.url) {
      origin = new URL(next.url).origin
      const ready = new Promise((resolve) => waiters.set('ready', resolve))
      frame.src = next.url + '/?showme-runner=' + encodeURIComponent(location.origin)
      fit()
      await Promise.race([ready, sleep(30000)])
    }
    show()
    return next
  }
  ;(async () => {
    const s = await load()
    if (!s) { if (verify) finish(false, -1, 'no candidate under this token'); return }
    if (verify) return s.steps.length ? run(0) : finish(false, -1, 'no candidate under this token')
    const grant = root.dataset.play
    if (grant && localStorage.getItem('showme-grant') === grant && s.state === 'ready') {
      localStorage.removeItem('showme-grant')
      run(0)
    }
    setInterval(() => { if (!running) load() }, 3000)
  })()
})()
