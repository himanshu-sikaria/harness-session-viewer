import { TOOLS, MINUTE, reducedMotion, make, sessionTag, drawer, keyed } from './model.js'
import { SPOT, ROOM_W, ROOM_H, drawRoom, forgetRoom } from './people.js'

const sky = (hour) => hour >= 5 && hour < 10 ? 'am' : hour < 17 && hour >= 10 ? 'day' : 'pm'

/// One room for each session that isn't closed, in the snapshot's order.
export function roomsFor(snapshot) {
  const now = snapshot.now ?? Date.now()
  return snapshot.sessions.filter((s) => s.state !== 'closed').map((s) => {
    const wait = s.state === 'needsYou', idle = s.state === 'yourTurn', kind = s.place ?? 'edit'
    return { id: s.tool + s.id, session: s, look: s.look, color: TOOLS[s.tool].c, wait, idle, kind, spot: SPOT[wait ? 'wait' : idle ? 'idle' : kind], crew: s.helpersNow, minutes: (now - s.since) / MINUTE, sky: sky(new Date(now).getHours()) }
  })
}

export function mountRooms(root) {
  const view = make('div', 'rooms'); root.append(view); let order = []
  const cards = keyed(view, () => {
    const el = make('section', 'room'), canvas = make('canvas'), tag = sessionTag(); canvas.width = ROOM_W; canvas.height = ROOM_H
    canvas.setAttribute('role', 'img'); el.append(canvas, tag.el)
    const card = { el, canvas, room: null, stale: true, moves: true, update(s) {
      const room = roomsFor({ now: Date.now(), sessions: [s] })[0], same = (r) => r && [r.look, r.wait, r.idle, r.kind, r.crew, r.minutes >= 15, r.sky].join()
      if (same(room) !== same(card.room)) card.stale = true
      card.room = room; el.setAttribute('aria-label', s.title); canvas.setAttribute('aria-label', s.title + '. ' + s.status); tag.update(s) } }
    return card
  })
  const loop = drawer((now) => {
    const still = reducedMotion(); let next = 0
    for (const c of order) {
      if (!c.stale && !c.moves) continue
      const r = c.el.getBoundingClientRect(); if (r.bottom < 0 || r.top > innerHeight) { c.stale = true; continue }
      c.moves = drawRoom(c.canvas.getContext('2d'), c.room, now / 1000, still); c.stale = false; if (c.moves) next = Math.min(next || c.moves, c.moves)
    }
    return next || null
  })
  const wake = () => loop.wake()
  addEventListener('scroll', wake, { passive: true }); addEventListener('resize', wake)
  return { el: view, update(snapshot) {
    const ids = new Set(order.map((c) => c.room.id)); order = cards.update(snapshot.sessions.filter((s) => s.state !== 'closed'))
    order.forEach((c) => ids.delete(c.room.id)); ids.forEach(forgetRoom); wake()
  }, setVisible(v) { if (v) order.forEach((c) => { c.stale = true }); loop.set(v) }, destroy() { loop.set(false); removeEventListener('scroll', wake); removeEventListener('resize', wake); view.remove() } }
}
