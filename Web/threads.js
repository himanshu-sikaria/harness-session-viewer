import { TOOLS, FLAME, EMBER, INK, MINUTE, dur, clock, calm, reducedMotion, make, sessionTag, drawer, keyed, tones, onTheme } from './model.js'

const GAP = 58, NEAR = 40, FAR = 24 * 60, MONO = 'ui-monospace, Menlo, monospace', SANS = '-apple-system, system-ui, sans-serif'
const VERB = { run: 'Ran a command', read: 'Read a file', edit: 'Changed a file', app: 'Used an app' }
const mix = (a, b, k) => { const f = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16)), A = f(a), B = f(b); return 'rgb(' + A.map((v, i) => Math.round(v + (B[i] - v) * k)).join(',') + ')' }

export const sag = (minutes) => Math.min(72, 8 + 13 * Math.sqrt(Math.min(minutes, 60)))
// Past 12 helpers at once the strands squeeze together, so one busy session can't fill the window.
const pitch = (slots) => Math.min(9.5, 114 / Math.max(1, slots))
const rise = (slots) => 30 + slots * pitch(slots)
export const laneHeight = (slots) => Math.max(178, Math.round(rise(slots) + 104))

export function mountThreads(root) {
  const view = make('div', 'threads'), axisRow = make('div', 'lane axis'), axisBox = make('div', 'cloth'), axis = make('canvas'), list = make('div', 'lanes')
  axis.setAttribute('aria-hidden', 'true'); axisBox.append(axis); axisRow.append(axisBox, make('div', 'tag')); view.append(axisRow, list); root.append(view)

  let far = false, span = NEAR, hover = null, stale = true, lastFull = 0, lastFrame = 0
  const still = reducedMotion(); let paint = tones()
  const lanes = keyed(list, () => {
    const el = make('section', 'lane'), box = make('div', 'cloth'), canvas = make('canvas'), tag = sessionTag(), lane = { el, canvas, row: null, slots: 0, seen: true }
    canvas.setAttribute('role', 'img'); box.append(canvas); el.append(box, tag.el)
    canvas.addEventListener('pointermove', (e) => { const r = canvas.getBoundingClientRect(); hover = { lane, x: e.clientX - r.left }; lane.stale = true; loop.wake() })
    canvas.addEventListener('pointerleave', () => { hover = null; lane.stale = true; loop.wake() })
    lane.update = (row) => { lane.row = row; el.setAttribute('aria-label', row.title); canvas.setAttribute('aria-label', row.title + '. ' + row.status); tag.update(row) }
    return lane
  })
  let order = []

  const loop = drawer((now) => {
    const goal = far ? FAR : NEAR, dt = Math.min(200, now - lastFrame) / 1000; lastFrame = now
    const zooming = span !== goal
    if (zooming) { span = still() ? goal : span * Math.pow(goal / span, Math.min(1, dt * 7)); if (Math.abs(span / goal - 1) < .004) span = goal }
    // Time moves everything left by a pixel now and then. Looking at a whole day, that takes minutes, but the words still count on.
    const each = Math.min(20000, Math.max(1000, span * MINUTE / Math.max(1, axis.clientWidth - GAP))), full = stale || zooming || now - lastFull >= each - 16; let lively = false
    if (full) { stale = false; lastFull = now; measure(now); drawAxis(now) }
    for (const lane of order) {
      const moves = !still() && (lane.row.state === 'working' || lane.row.state === 'needsYou' && !calm(lane.row, now)); lively ||= moves && lane.seen
      if (lane.seen && (full || lane.stale)) drawLane(lane, now, null)
      else if (lane.seen && moves) drawLane(lane, now, lane.movesFrom ?? 0)
      lane.stale = false
    }
    return span !== goal ? 16 : lively ? 100 : each
  })

  function measure(now) {
    const since = now - span * MINUTE
    for (const lane of order) {
      const r = lane.el.getBoundingClientRect(); lane.seen = r.bottom >= 0 && r.top <= innerHeight
      lane.slots = lane.row.helpers.reduce((n, h) => (h.end ?? now) > since ? Math.max(n, h.slot + 1) : n, 0)
      const h = laneHeight(lane.slots) + 'px'; if (lane.canvas.style.height !== h) lane.canvas.style.height = h
    }
  }
  function fit(el, now) {
    const r = Math.min(2, devicePixelRatio || 1), w = el.clientWidth, h = el.clientHeight
    if (el.width !== Math.round(w * r) || el.height !== Math.round(h * r)) { el.width = Math.round(w * r); el.height = Math.round(h * r) }
    const g = el.getContext('2d'); g.setTransform(r, 0, 0, r, 0, 0); g.lineCap = 'round'; g.lineJoin = 'round'
    const nx = w - GAP, ppm = nx / span; return { g, w, h, nx, ppm, now, x: (t) => nx - (now - t) / MINUTE * ppm }
  }
  function ticks(v) {
    const each = ([5, 10, 15, 30, 60, 120].find((m) => m * v.ppm >= 78) || 180) * MINUTE, zone = new Date(v.now).getTimezoneOffset() * MINUTE, out = []
    for (let t = Math.ceil((v.now - span * MINUTE - zone) / each) * each + zone; t <= v.now; t += each) out.push(t)
    return out
  }
  function drawAxis(now) {
    const v = fit(axis, now), g = v.g; g.clearRect(0, 0, v.w, v.h); g.font = '500 13px ' + MONO; g.fillStyle = paint.soft; g.textAlign = 'center'
    ticks(v).forEach((t) => { const x = v.x(t); if (x > 34 && x < v.nx - 62) g.fillText(clock(t), x, 17) })
    g.font = '700 13px ' + MONO; g.fillStyle = paint.ink; g.fillText('Now', v.nx, 17)
  }

  /// `from`: redraw only what lies to the right of it, because everything to the left is still.
  function drawLane(lane, now, from) {
    const s = lane.row, v = fit(lane.canvas, now), { g, x, nx } = v, sway = still() ? 0 : Math.max(0, Math.min(1, (s.since + MINUTE - now) / 5000)), tool = TOOLS[s.tool], y0 = rise(lane.slots), step = pitch(lane.slots), wall = still() ? 0 : now / 1000
    let moves = nx - 100
    if (from !== null) { g.save(); g.beginPath(); g.rect(from, 0, v.w - from, v.h); g.clip() }
    g.clearRect(from ?? 0, 0, v.w, v.h)
    g.fillStyle = paint.shade; ticks(v).forEach((m) => g.fillRect(Math.round(x(m)), 0, 1, v.h)); g.fillRect(nx, 0, 1, v.h)
    const near = Math.max(0, Math.min(1, (v.ppm - 9) / 6)), left = from ?? 0
    const spans = s.spans.filter((q) => q.state !== 'closed' && x(q.end ?? now) > left - 60)

    // helpers: thin strands that fray off the thread and rejoin it
    s.helpers.forEach((h) => {
      const live = h.end === undefined || h.end === null, xa = x(h.start), xb = live ? nx : x(h.end); if (xb < left - 40) return
      const up = y0 - 22 - h.slot * step, bend = Math.min(30, (xb - xa) * .4), tip = live ? up + Math.sin(wall * 5 + h.slot * 1.7) * 1.4 : up
      if (live) moves = Math.min(moves, xa - 4)
      g.beginPath(); g.moveTo(xa, y0); g.bezierCurveTo(xa + bend * .6, y0, xa + bend * .4, up, xa + bend, up)
      if (live) g.lineTo(xb - 1, tip); else { g.lineTo(xb - bend, up); g.bezierCurveTo(xb - bend * .4, up, xb - bend * .6, y0, xb, y0) }
      g.lineWidth = Math.min(2.4, step * .6); g.strokeStyle = mix(tool.c, paint.strand(tool), .2 + (h.slot % 3) * .32); g.stroke()
      if (live) { g.fillStyle = paint.strand(tool); g.beginPath(); g.arc(xb, tip, 2.8, 0, 7); g.fill() }
    })

    const marks = []
    spans.forEach((q) => {
      const open = q.end === undefined || q.end === null, end = open ? now : q.end, minutes = (end - q.start) / MINUTE
      const xa = x(q.start), xb = open ? nx : x(end), L = Math.max(1, xb - xa), work = q.state === 'working', wait = q.state === 'needsYou'
      const drop = wait ? sag(minutes) * Math.min(1, L / 60 + .15) * (open ? 1 + .05 * sway * Math.sin(wall * 1.5) : 1) : 0
      if (wait && open && sway) moves = Math.min(moves, xa - 8)
      const yAt = (X) => { const u = Math.max(0, Math.min(1, (X - xa) / L)); return y0 + drop * 4 * u * (1 - u) + (work && open && !still() ? Math.sin(X * .05 - wall * 9) * .8 * Math.max(0, 1 - (xb - X) / 90) : 0) }
      const start = Math.max(-12, left - 12, xa), pts = []; for (let X = start; X < xb; X += 3) pts.push([X, yAt(X)]); pts.push([xb, yAt(xb)])
      const line = (dy) => { g.beginPath(); pts.forEach((p, i) => i ? g.lineTo(p[0], p[1] + dy) : g.moveTo(p[0], p[1] + dy)) }
      const wd = work ? 6 + 6 * near : wait ? 4 + 3 * near : 2.4
      line(4); g.lineWidth = wd; g.strokeStyle = paint.shadow; g.stroke()
      line(0); g.lineWidth = wd; g.strokeStyle = work ? tool.c : wait ? FLAME : paint.slack; g.stroke()
      if (q.state !== 'yourTurn' && wd > 5) { // the twist in the yarn
        const o = x(0) % 6.5, e = 6.5; g.lineWidth = 1.5; g.strokeStyle = work ? tool.d : EMBER; g.globalAlpha = .62; g.beginPath()
        for (let X = start + (((o - start) % e) + e) % e; X < xb - 1; X += e) { const y = yAt(X), k = yAt(X + 1) - y, n = Math.hypot(1, k), h = wd / 2 - .8, tx = 1 / n, ty = k / n; g.moveTo(X - tx * 2.6 + ty * h, y - ty * 2.6 - tx * h); g.lineTo(X + tx * 2.6 - ty * h, y + ty * 2.6 + tx * h) }
        g.stroke(); g.globalAlpha = 1
      }
      if (wait) { marks.push({ x: (Math.max(0, xa) + xb) / 2, a: xa, b: xb, y: y0 + drop, text: 'Waited ' + dur(minutes) + ' for you, from ' + clock(q.start) })
        const a = Math.max(0, xa), mid = (a + xb) / 2 // of the part you can see
        if (xb - a > 58) { g.font = '700 14px ' + MONO; g.fillStyle = paint.wait; g.textAlign = 'center'; g.fillText(dur(minutes), mid, Math.min(v.h - 3, yAt(mid) + 22)) } }
      if (work && near > .02) s.steps.forEach((p) => { if (p.at < q.start || p.at > end) return; const X = x(p.at); if (X < left - 10 || (q.byUser && X - xa < 13)) return
        const age = now - p.at, pop = still() ? 1 : Math.min(1, age / 400), y = yAt(X); if (age < 1500) moves = Math.min(moves, X - 10)
        g.globalAlpha = near; stitch(g, p.kind, X, y, .5 + .5 * pop); g.globalAlpha = 1; marks.push({ x: X, a: X - 5, b: X + 5, y, text: VERB[p.kind] + ', ' + clock(p.at) }) })
      if (q.byUser && xa > left - 14) { const r = 5 + 4.5 * near; g.fillStyle = '#FFFFFF'; g.strokeStyle = INK; g.lineWidth = 1.6 + near; g.beginPath(); g.arc(xa, y0, r, 0, 7); g.fill(); g.stroke()
        if (near > .3) { g.fillStyle = INK; [-2.8, 2.8].forEach((d) => { g.beginPath(); g.arc(xa + d, y0, 1.6, 0, 7); g.fill() }) } marks.push({ x: xa, a: xa - 10, b: xa + 10, y: y0, top: true, text: 'You, ' + clock(q.start) }) }
    })

    // the needle is the agent: sewing, or hanging while it waits
    if (s.state !== 'closed') { const waits = s.state === 'needsYou', rests = s.state === 'yourTurn', sew = s.state === 'working' && !still() ? Math.sin(wall * 7 + s.look) : 0
      g.save(); g.translate(nx + sew * 2.5, y0); g.rotate(waits ? 1.05 + sway * Math.sin(wall * 1.5) * .06 : rests ? .16 : sew * .05)
      g.fillStyle = rests ? '#9A8F7C' : paint.ink; g.beginPath(); g.moveTo(-5, 0); g.quadraticCurveTo(-3, -4.6, 8, -3.6); g.lineTo(46, 0); g.lineTo(8, 3.6); g.quadraticCurveTo(-3, 4.6, -5, 0); g.fill()
      g.fillStyle = waits ? FLAME : paint.cloth; g.beginPath(); g.ellipse(4, 0, 4.6, 1.5, 0, 0, 7); g.fill(); g.restore() }

    if (hover?.lane === lane) { let m = null, best = 1e9; marks.forEach((k) => { if (hover.x < k.a - 3 || hover.x > k.b + 3) return; const d = Math.abs(hover.x - k.x) + (k.top ? -20 : 0); if (d < best) { best = d; m = k } })
      if (m) { g.font = '600 14px ' + SANS; const w = g.measureText(m.text).width + 20, X = Math.max(2, Math.min(v.w - w - 2, m.x - w / 2)), Y = Math.max(2, m.y - 48); g.fillStyle = paint.note; g.fillRect(X, Y, w, 30); g.fillRect(m.x - 1, Y + 30, 2, 8); g.fillStyle = paint.noteText; g.textAlign = 'left'; g.fillText(m.text, X + 10, Y + 20) }
      moves = 0 }
    lane.movesFrom = Math.max(0, Math.floor(moves))
    if (from !== null) g.restore()
  }
  function stitch(g, kind, x, y, k) {
    g.strokeStyle = INK; g.fillStyle = kind === 'edit' ? INK : '#FFFFFF'; g.lineWidth = 2.1; g.beginPath()
    if (kind === 'run') { g.strokeStyle = '#FFFFFF'; g.lineWidth = 2.4; g.moveTo(x - 1.6, y + 4 * k); g.lineTo(x + 1.6, y - 4 * k); g.stroke(); return }
    if (kind === 'read') { g.ellipse(x, y, 4.2 * k, 4.2 * k, 0, 0, 7) }
    else if (kind === 'edit') g.rect(x - 4.2 * k, y - 4.2 * k, 8.4 * k, 8.4 * k)
    else { const r = 6 * k; g.moveTo(x, y - r); g.lineTo(x + r, y); g.lineTo(x, y + r); g.lineTo(x - r, y); g.closePath() }
    g.fill(); g.stroke()
  }

  const redraw = () => { stale = true; loop.wake() }; onTheme(() => { paint = tones(); redraw() })
  addEventListener('resize', redraw); addEventListener('scroll', redraw, { passive: true })
  return { el: view, update(snapshot) { order = lanes.update(snapshot.sessions); redraw() }, setVisible(v) { stale = true; loop.set(v) },
    setFar(v) { far = v; redraw() },
    redraw() { const now = Date.now(); measure(now); order.forEach((l) => drawLane(l, now, null)) } }
}
