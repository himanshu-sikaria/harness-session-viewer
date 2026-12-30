import { LooseEnds } from './bridge.js'
import { TOOLS, MINUTE, reducedMotion, make, sessionTag, drawer, keyed } from './model.js'
import { LOOKS, drawPerson, drawGlyph } from './people.js'

const MOST = 6, SIZE = 2, HEIGHT = 460, FLOOR = 448, LEAVES = 60 * MINUTE, CROSS = 15 * MINUTE
const BOX = { w: 52, h: 84 }, ABOVE = 100 // how far up the card sits, as in theme.css
const BRICK = '#B9553F' // the laptop of one that needs you: a softer red than elsewhere, as the strip is always in view
const PAPER = '#FFF8EC', ASK = '#D23B22' // the bubble of one that needs you, and the question mark in it
const HOP = 24 // a waiting agent hops once in this many sixths of a second

/// Who stands on the ledge. Finished sessions leave after an hour.
export function cast(sessions, now) {
  const rank = { needsYou: 0, working: 1, yourTurn: 2 }
  const here = sessions.filter((s) => s.state in rank && (s.state !== 'yourTurn' || now - s.since < LEAVES)).sort((a, b) => rank[a.state] - rank[b.state] || b.since - a.since)
  const shown = here.slice(0, MOST)
  return { shown, rest: here.length - shown.length }
}

// Six fixed places, corners first, with the middle of the screen left free.
const place = (i, width) => { const side = width / 2 - 190, gap = side / 3, fromEdge = gap * (Math.floor(i / 2) + .5); return Math.round(i % 2 ? fromEdge : width - fromEdge) }

export function mountLedge(root) {
  const view = make('div', 'ledge'), canvas = make('canvas'), folk = make('div', 'folk'), card = make('div', 'card'), tag = sessionTag({ more: true })
  canvas.setAttribute('aria-hidden', 'true'); card.append(tag.el); card.hidden = true; view.append(canvas, folk, card); root.append(view)
  const still = reducedMotion(), slots = new Map(), key = (s) => s.tool + s.id
  const moved = new Map() // where you dragged someone, as a share of the strip's width
  let open = null, closing = 0, sentHits = '', width = innerWidth, drag = null
  const within = (x) => Math.max(50, Math.min(width - 50, Math.round(x)))
  const spot = (s) => moved.has(key(s)) ? within(moved.get(key(s)) * width) : place(slots.get(key(s)), width)

  const people = keyed(folk, () => {
    const el = make('div', 'person'), button = make('button', 'body'); button.setAttribute('type', 'button'); el.append(button)
    const p = { el, button, row: null, update(row) {
      p.row = row; button.setAttribute('aria-label', row.toolName + '. ' + row.status + '. Open') } }
    button.addEventListener('pointerdown', (e) => { p.dropped = false; if (!e.button) { drag = { p, from: e.clientX, x: p.x, on: false }; button.setPointerCapture?.(e.pointerId) } })
    button.addEventListener('pointermove', (e) => {
      if (drag?.p !== p) return; const by = e.clientX - drag.from
      if (!drag.on) { if (Math.abs(by) < 5) return; drag.on = true; hide(true) }
      moved.set(key(p.row), within(drag.x + by) / width); loop.wake()
    })
    const drop = () => { if (drag?.p !== p) return; const on = drag.on; drag = null; if (on) { p.dropped = true; LooseEnds.send('place', { tool: p.row.tool, id: p.row.id, x: moved.get(key(p.row)) }) } }
    button.addEventListener('pointerup', drop); button.addEventListener('pointercancel', drop)
    button.addEventListener('click', () => { if (p.dropped) { p.dropped = false; return } LooseEnds.send('open', { tool: p.row.tool, id: p.row.id }) })
    button.addEventListener('focus', () => show(p.row)); button.addEventListener('blur', () => hide())
    return p
  })
  let order = []

  const loop = drawer((time) => {
    const quiet = still(), t = time / 1000
    if (canvas.width !== width || canvas.height !== HEIGHT) { canvas.width = width; canvas.height = HEIGHT }
    const g = canvas.getContext('2d'); g.clearRect(0, 0, width, HEIGHT); g.imageSmoothingEnabled = false
    if (!order.length) { hits(); return null }
    g.fillStyle = '#6F4A2B'; g.fillRect(0, FLOOR, width, 12); g.fillStyle = '#A9744A'; g.fillRect(0, FLOOR, width, 5)
    let next = Infinity
    for (const p of order) {
      p.x = spot(p.row); const left = p.x + 'px'; if (p.button.style.left !== left) p.button.style.left = left
      next = Math.min(next, draw(g, p.row, p.x, t, time, quiet))
    }
    hits(); if (open) placeCard()
    return next === Infinity ? null : next
  })

  /// Returns how long the drawing can keep, in milliseconds.
  function draw(g, s, x, t, time, quiet) {
    const color = TOOLS[s.tool].c, look = { ...LOOKS[s.look], shirt: color }, works = s.state === 'working', waits = s.state === 'needsYou', rests = s.state === 'yourTurn'
    // Still, unless you point at it. One that needs you gives a small hop every few seconds.
    const bounces = !quiet && key(s) === open, tick = Math.floor(t * 6), hops = !quiet && waits && !bounces, lift = bounces ? (tick % 2 ? 3 : 0) : hops && tick % HOP === 0 ? 2 : 0
    const up = rests ? 0 : 20
    if (waits) drawPerson(g, x, FLOOR - up - lift, SIZE, { ...look, mood: time - s.since >= CROSS ? 'mad' : 'surprise' })
    else if (rests) drawPerson(g, x, FLOOR - lift, SIZE, { ...look, mood: 'neutral', blink: true })
    else drawPerson(g, x, FLOOR - up - lift, SIZE, { ...look, mood: 'smile' })
    if (!rests) { // desk with the screen's back to you; its light is on while the agent works, and the whole of it is red while one needs you
      const put = (c, a, b, w, h) => { g.fillStyle = c; g.fillRect(x + a, FLOOR - b, w, h) }
      put('#211C2B', -32, 24, 64, 24); put('#E2A86C', -30, 22, 60, 6); put('#C98A52', -30, 16, 60, 16); put('#B57A45', -1, 16, 2, 16)
      put('#211C2B', -14, 38, 28, 18); put(waits ? BRICK : '#4A5168', -12, 36, 24, 14); put(waits ? '#FFE3D6' : color, -2, 31, 4, 4) }
    if (waits) { // a small speech bubble by the head, below where the card opens
      const put = (c, a, b, w, h) => { g.fillStyle = c; g.fillRect(x + a, FLOOR - b - lift, w, h) }
      put('#211C2B', 14, 82, 14, 14); put('#211C2B', 16, 84, 10, 18); put('#211C2B', 14, 68, 6, 4)
      put(PAPER, 16, 82, 10, 14); put(PAPER, 16, 68, 2, 2); drawGlyph(g, 'ask', x + 18, FLOOR - 80 - lift, 2, ASK) }
    if (s.tool === 'cloud') drawGlyph(g, 'cloud', Math.round(x) - 11, FLOOR + 2, 2, '#FFFFFF') // on the shelf, below whoever runs in the cloud
    // until the hop is over, or until the next one
    return bounces ? 166 : !hops ? Infinity : ((lift ? 1 - t * 6 % 1 : HOP - t * 6 % HOP) / 6) * 1000 + 10
  }

  // The card, on hover only.
  const body = (p) => ({ x: Math.round(p.x) - BOX.w / 2, y: FLOOR - BOX.h, w: BOX.w, h: BOX.h })
  const inside = (r, at) => at.x >= r.x && at.x <= r.x + r.w && at.y >= r.y && at.y <= r.y + r.h
  let area = null
  function placeCard() {
    const p = order.find((q) => key(q.row) === open); if (!p) return hide(true)
    const w = card.offsetWidth, h = card.offsetHeight, x = Math.round(Math.max(8, Math.min(width - w - 8, p.x - w / 2)))
    card.style.left = x + 'px'
    // above everyone's heads, and down to them, so the pointer can cross to the card
    area = { x, y: HEIGHT - ABOVE - h, w, h: h + ABOVE - (HEIGHT - FLOOR) - BOX.h }; hits()
  }
  function show(s) { if (drag?.on) return; clearTimeout(closing); closing = 0; open = key(s); tag.update(s); card.hidden = false; placeCard(); loop.wake() }
  function hide(at) { const shut = () => { closing = 0; open = null; area = null; card.hidden = true; hits() }; if (at === true) shut(); else if (open && !closing) closing = setTimeout(shut, 250) }
  function pointer(at) {
    if (drag?.on) return
    if (at && open && area && inside(area, at)) { clearTimeout(closing); closing = 0; return }
    const p = at && order.find((q) => q.x !== undefined && inside(body(q), at)); if (p) { if (key(p.row) !== open || closing) show(p.row) } else hide()
  }
  function hits() {
    const rects = order.filter((p) => p.x !== undefined).map(body); if (open && area) rects.push(area)
    const text = JSON.stringify(rects); if (text !== sentHits) { sentHits = text; LooseEnds.send('hits', { rects }) }
  }
  const resize = () => { width = innerWidth; loop.wake() }
  addEventListener('resize', resize)

  return { update(snapshot) {
    const { shown } = cast(snapshot.sessions, snapshot.now ?? Date.now()), keys = shown.map(key)
    for (const k of slots.keys()) if (!keys.includes(k)) slots.delete(k)
    for (const k of keys) if (!slots.has(k)) { // the first free place, away from anyone you put there
      const taken = new Set(slots.values()), free = Array.from({ length: MOST }, (_, i) => i).filter((i) => !taken.has(i)), put = keys.filter((o) => moved.has(o)).map((o) => moved.get(o) * width)
      slots.set(k, free.find((i) => put.every((x) => Math.abs(x - place(i, width)) > 100)) ?? free[0]) }
    order = people.update(shown)
    if (open) { const p = order.find((q) => key(q.row) === open); p ? tag.update(p.row) : hide(true) }
    loop.wake()
  }, setVisible(v) { if (!v) hide(true); loop.set(v) }, pointer, setPlaces(all) { moved.clear(); for (const [k, x] of Object.entries(all)) moved.set(k, x); loop.wake() } }
}
