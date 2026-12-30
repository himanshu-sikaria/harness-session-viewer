import test from 'node:test'
import assert from 'node:assert/strict'
import { page, fixture } from './stub.mjs'
page()
const { cast, mountLedge } = await import('../../Web/ledge.js')
const { drawPerson, LOOKS, KIDS } = await import('../../Web/people.js')
const now = 1_800_000_000_000, ago = (m) => now - m * 60000
const s = (id, state, m) => ({ id, tool: 'codex', toolName: 'Codex', title: 'Secret title', question: 'Secret question?', state, since: ago(m), status: '', look: 0, helpersNow: 0, spans: [], steps: [], helpers: [] })

test('eight looks', () => { assert.equal(LOOKS.length, 8); assert.ok(KIDS.length >= 5); assert.equal(typeof drawPerson, 'function') })
test('needs you, then working, then finished', () => {
  assert.deepEqual(cast([s('d', 'yourTurn', 3), s('w', 'working', 1), s('q', 'needsYou', 9)], now).shown.map((r) => r.id), ['q', 'w', 'd'])
})
test('finished sessions leave after an hour, closed ones at once', () => {
  assert.deepEqual(cast([s('in', 'yourTurn', 59), s('out', 'yourTurn', 61), s('c', 'closed', 1)], now).shown.map((r) => r.id), ['in'])
})
test('six at most, and the rest are counted', () => {
  const c = cast(Array.from({ length: 7 }, (_, i) => s('s' + i, 'working', i)), now); assert.equal(c.shown.length, 6); assert.equal(c.rest, 1)
})
test('questions and titles show only on hover', () => {
  const p = page({ now }), root = p.el(), v = mountLedge(root); v.update({ now, sessions: [s('q', 'needsYou', 18)] }); v.setVisible(true); p.run(20000)
  const seen = (e) => e.hidden ? '' : (e.children.length ? e.children.map(seen).join(' ') : e._text ?? '')
  assert.ok(!seen(root).includes('Secret'))
  const hit = p.sent.filter((m) => m.type === 'hits').at(-1).rects[0]
  v.pointer({ x: hit.x + hit.w / 2, y: hit.y + hit.h / 2 }); assert.ok(seen(root).includes('Secret title') && seen(root).includes('Secret question?'))
  assert.equal(p.sent.filter((m) => m.type === 'hits').at(-1).rects.length, 2, 'the card can be clicked too')
  v.pointer(null); p.run(1000); assert.ok(!seen(root).includes('Secret'))
})
test('pointing at someone tells what they are on', () => {
  const p = page({ now }), root = p.el(), v = mountLedge(root); v.update({ now, sessions: [{ ...s('w', 'working', 2), lines: [{ name: 'Now', text: 'Secret step' }], facts: ['secret-shop'] }] }); v.setVisible(true); p.run(500)
  const seen = (e) => e.hidden ? '' : (e.children.length ? e.children.map(seen).join(' ') : e._text ?? ''); assert.ok(!seen(root).includes('ecret'))
  const hit = p.sent.filter((m) => m.type === 'hits').at(-1).rects[0]; v.pointer({ x: hit.x + hit.w / 2, y: hit.y + hit.h / 2 }); assert.ok(seen(root).includes('Secret step') && seen(root).includes('secret-shop'))
})
test('a waiting agent shows no words until you point at it', () => {
  const p = page({ now }), root = p.el(), v = mountLedge(root); v.update({ now, sessions: [s('q', 'needsYou', 18)] }); v.setVisible(true); p.run(5000)
  const seen = (e) => e.hidden ? '' : (e.children.length ? e.children.map(seen).join('') : e._text ?? ''); assert.equal(seen(root), '')
})
test('nobody moving means no frames', () => {
  const p = page({ now }), v = mountLedge(p.el()); v.update({ now, sessions: [s('d', 'yourTurn', 5)] }); v.setVisible(true); p.run(1000); assert.equal(p.run(10000), 0)
})
const settled = (state, opts = {}) => {
  const p = page({ now, ...opts }), root = p.el(), v = mountLedge(root); v.update({ now, sessions: [{ ...s('a', state, 1), helpersNow: 3 }] }); v.setVisible(true); p.run(20000)
  const hit = p.sent.filter((m) => m.type === 'hits').at(-1).rects[0]
  return { p, v, root, hover: () => v.pointer({ x: hit.x + hit.w / 2, y: hit.y + hit.h / 2 }) }
}
test('a working agent keeps still', () => { assert.equal(settled('working').p.run(10000), 0) })
test('an agent that needs you gives a small hop every few seconds and is still in between', () => {
  const { p, root } = settled('needsYou'), c = root.all('canvas')[0], from = c.ops.length, drawn = p.run(12000) / 2
  assert.ok(drawn >= 5 && drawn <= 8, String(drawn))
  const ys = [...new Set(c.ops.slice(from).filter((o) => o[0] === 'drawImage').map((o) => o[3]))]; assert.equal(ys.length, 2); assert.equal(Math.abs(ys[0] - ys[1]), 2)
})
test('anyone bounces while you point at them, then stops', () => {
  for (const state of ['working', 'yourTurn']) {
    const { p, v, hover } = settled(state); hover(); assert.ok(p.run(5000) > 20, state); v.pointer(null); p.run(1000); assert.equal(p.run(10000), 0, state)
  }
})
test('with Reduce Motion nobody bounces', () => { for (const state of ['working', 'needsYou']) { const { p, hover } = settled(state, { still: true }); hover(); p.run(500); assert.equal(p.run(10000), 0) } })
test('a character stays at its desk when it needs you', () => {
  const p = page({ now }), root = p.el(), v = mountLedge(root), x = () => parseFloat(root.all('button')[0].style.left)
  v.update({ now, sessions: [s('q', 'working', 5)] }); v.setVisible(true); p.run(500); const home = x()
  v.update({ now, sessions: [s('q', 'needsYou', 0)] }); p.run(500); assert.equal(x(), home); p.run(15000); assert.equal(x(), home)
})
const strip = (sessions, opts) => {
  const p = page({ now, ...opts }), root = p.el(), v = mountLedge(root); v.update({ now, sessions }); v.setVisible(true); p.run(500)
  const xs = () => root.all('button').filter((b) => b.className === 'body').map((b) => parseFloat(b.style.left)), body = (i = 0) => root.all('button').filter((b) => b.className === 'body')[i]
  const drag = (from, to, i) => { const b = body(i); b.fire('pointerdown', { button: 0, clientX: from, pointerId: 1 }); b.fire('pointermove', { clientX: to, pointerId: 1 }); p.run(50); b.fire('pointerup', { clientX: to, pointerId: 1 }) }
  return { p, v, xs, body, drag, types: () => p.sent.map((m) => m.type) }
}
test('a character goes where you drag it, stays there, and does not open', () => {
  const t = strip([s('a', 'working', 1), s('b', 'working', 2)]), [a, b] = t.xs(); t.drag(a, a - 300); t.body().fire('click'); t.p.run(50)
  assert.deepEqual(t.xs(), [a - 300, b]); assert.ok(!t.types().includes('open'))
  assert.deepEqual(t.p.sent.filter((m) => m.type === 'place'), [{ type: 'place', tool: 'codex', id: 'a', x: (a - 300) / innerWidth }])
  t.v.update({ now, sessions: [s('a', 'needsYou', 0), s('b', 'working', 2)] }); t.p.run(500); assert.equal(t.xs()[0], a - 300)
  t.p.run(50); t.body().fire('click'); assert.ok(t.types().includes('open'), 'a later click opens it as before')
})
test('a click with a shaky hand still opens', () => {
  const t = strip([s('a', 'working', 1)]), [a] = t.xs(); t.drag(a, a + 3); t.body().fire('click'); assert.deepEqual(t.xs(), [a]); assert.ok(t.types().includes('open') && !t.types().includes('place'))
})
test('nobody can be dragged off the strip', () => {
  const t = strip([s('a', 'working', 1)]), [a] = t.xs(); t.drag(a, -500); t.p.run(50); assert.ok(t.xs()[0] >= 45); t.drag(0, 9000); t.p.run(50); assert.ok(t.xs()[0] <= innerWidth - 45)
})
test('places are kept from last time, and a newcomer keeps clear of them', () => {
  const t = strip([s('a', 'working', 1)]), [corner] = t.xs(); t.v.setPlaces({ codexa: .5 }); t.p.run(50); assert.equal(t.xs()[0], innerWidth / 2)
  t.v.setPlaces({ codexa: .95 }); t.v.update({ now, sessions: [s('b', 'working', 2), s('c', 'working', 3), s('a', 'working', 1)] }); t.p.run(50)
  const [x, ...others] = t.xs(); assert.ok(others.every((o) => Math.abs(o - x) > 90), String(t.xs()) + ' ' + corner)
})
test('a finished agent has nothing floating over it', () => {
  const marks = (state) => { const { root } = settled(state), ops = root.all('canvas')[0].ops, wood = 448; return ops.filter((o) => o[0] === 'fillRect' && o[2] < wood).length }
  assert.equal(marks('yourTurn'), 0); assert.ok(marks('needsYou') > 0, 'one that waits keeps its desk')
})
test('an open card covers nobody, and pointing at a neighbour switches to them', () => {
  const p = page({ now }), root = p.el(), v = mountLedge(root); v.update({ now, sessions: ['a', 'b', 'c', 'd', 'e', 'f'].map((id, i) => ({ ...s(id, 'working', i + 1), title: 'Title ' + id })) }); v.setVisible(true); p.run(500)
  const rects = () => p.sent.filter((m) => m.type === 'hits').at(-1).rects, middle = (r) => ({ x: r.x + r.w / 2, y: r.y + r.h / 2 }), people = rects(), title = () => root.all('h2')[0].textContent
  for (const [i, one] of people.entries()) {
    v.pointer(middle(one)); assert.equal(title(), 'Title ' + 'abcdef'[i]); assert.equal(rects().length, 7); const card = rects()[6]
    assert.ok(people.every((r) => r.y >= card.y + card.h || r.x >= card.x + card.w || r.x + r.w <= card.x), 'clear of everyone')
    assert.ok(card.y >= 0 && card.y + card.h >= one.y - 1, 'and no gap to lose the pointer in')
  }
})
test('one that needs you has a red screen and a question mark in a bubble by its head', () => {
  const boxes = (state) => { const { root } = settled(state), ops = root.all('canvas')[0].ops; let color
    return ops.slice(ops.findLastIndex((o) => o[0] === 'clearRect')).flatMap((o) => { if (o[1] === 'fillStyle') color = o[2]; return o[0] === 'fillRect' ? [{ color, y: o[2], w: o[3], h: o[4] }] : [] }) }
  const of = (state, color) => boxes(state).filter((b) => b.color === color), card = 460 - 100
  assert.deepEqual(of('needsYou', '#B9553F'), [{ color: '#B9553F', y: 412, w: 24, h: 14 }])
  const paper = of('needsYou', '#FFF8EC'), mark = of('needsYou', '#D23B22')
  assert.ok(paper.some((b) => b.w >= 10 && b.h >= 14), 'large enough to notice'); assert.ok(paper.every((b) => b.w <= 12 && b.h <= 14), 'and no larger than it needs to be'); assert.equal(mark.length, 7, 'a whole question mark')
  assert.ok(Math.min(...boxes('needsYou').map((b) => b.y)) >= card, 'and clear of the card')
  for (const state of ['working', 'yourTurn']) assert.equal(of(state, '#B9553F').length + of(state, '#FFF8EC').length + of(state, '#D23B22').length, 0, state)
})
test('characters take little room, and every pixel of them is whole', () => {
  for (const state of ['working', 'needsYou', 'yourTurn']) {
    const { p, root } = settled(state), ops = root.all('canvas')[0].ops, last = ops.slice(ops.findLastIndex((o) => o[0] === 'clearRect')).filter((o) => o[0] === 'fillRect' && o[3] < 1000)
    const { w, h } = p.sent.filter((m) => m.type === 'hits').at(-1).rects[0]; assert.ok(w <= 56 && h <= 86, w + ' by ' + h)
    assert.ok(last.every((o) => o.slice(1).every(Number.isInteger)), state); if (state !== 'yourTurn') assert.ok(Math.max(...last.map((o) => o[3])) <= 64, 'the desk too')
  }
})
test('a cloud character has a small cloud on the shelf, whatever it is doing', () => {
  const marks = (tool, state) => { const p = page({ now }), root = p.el(), v = mountLedge(root); v.update({ now, sessions: [{ ...s('a', state, 1), tool }] }); v.setVisible(true); p.run(500)
    const ops = root.all('canvas')[0].ops, last = ops.slice(ops.findLastIndex((o) => o[0] === 'clearRect')); return last.filter((o) => o[0] === 'fillRect' && o[2] >= 448 && o[3] <= 4).map((o) => o[2] + o[4]) }
  for (const state of ['working', 'needsYou', 'yourTurn']) { const cloud = marks('cloud', state); assert.ok(cloud.length > 10, state); assert.ok(Math.max(...cloud) <= 460, 'inside the strip'); assert.equal(marks('claude', state).length, 0) }
})
test('subagents stay off the strip', () => {
  const ops = settled('working').root.all('canvas')[0].ops, last = ops.slice(ops.findLastIndex((o) => o[0] === 'clearRect'))
  assert.equal(last.filter((o) => o[0] === 'drawImage').length, 1, 'one character, though it has three helpers')
})
