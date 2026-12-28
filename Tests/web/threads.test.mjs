import test from 'node:test'
import assert from 'node:assert/strict'
import { page, fixture } from './stub.mjs'
page()
const { mountThreads, sag, laneHeight } = await import('../../Web/threads.js')

test('sag grows, then stops at an hour', () => { assert.equal(sag(0), 8); assert.equal(sag(60), sag(600)); assert.ok(sag(20) > sag(5)); assert.ok(sag(60) <= 72) })
test('lane height', () => { assert.equal(laneHeight(0), 178); assert.equal(laneHeight(8), 210); assert.ok(laneHeight(40) <= laneHeight(12), 'a crowd of helpers squeezes together') })
test('one lane per session, in order, kept when the order changes', () => {
  const p = page(), root = p.el(), v = mountThreads(root), s = fixture(); v.update(s); v.setVisible(true)
  const titles = () => root.all('h2').map((h) => h.textContent)
  assert.deepEqual(titles(), s.sessions.map((r) => r.title))
  const canvas = root.all('canvas')[1]
  v.update({ ...s, sessions: [...s.sessions].reverse() })
  assert.deepEqual(titles(), s.sessions.map((r) => r.title).reverse()); assert.ok(root.all('canvas').includes(canvas))
  v.update({ ...s, sessions: s.sessions.slice(0, 1) }); assert.equal(titles().length, 1)
})
test('a hidden view asks for no frames', () => {
  const p = page(), v = mountThreads(p.el()); v.update(fixture()); assert.equal(p.wanted.length, 0)
  v.setVisible(true); assert.ok(p.run(1000) > 10); v.setVisible(false); assert.equal(p.wanted.length, 0)
  v.update(fixture()); assert.equal(p.wanted.length, 0)
})
test('quiet threads draw about once a second', () => {
  const p = page(), v = mountThreads(p.el()), s = fixture(); v.update({ ...s, sessions: s.sessions.slice(3) }); v.setVisible(true)
  p.run(500); assert.ok(p.run(5000) <= 12)
})
// The clock and the session move on together, by one twist of the yarn, so anything that differs is motion.
const twoFrames = (still) => {
  const p = page({ still }), root = p.el(), v = mountThreads(root), s = fixture(), now = s.now
  const frames = [0, 6.5 * 40 * 60000 / 1042].map((d) => {
    const on = (o) => ({ ...o, ...(o.at && { at: o.at + d }), ...(o.start && { start: o.start + d }), ...(o.end && { end: o.end + d }) })
    Date.now = () => now + d; v.update({ ...s, sessions: s.sessions.map((r) => ({ ...r, spans: r.spans.map(on), steps: r.steps.map(on), helpers: r.helpers.map(on) })) })
    return root.all('canvas').slice(1).map((c) => { c.ops.length = 0; v.redraw(); return c.ops.filter((o) => o[0] !== 'fillRect').flat().filter((x) => typeof x === 'number') })
  })
  // the furthest any one number moved, for each lane
  return frames[0].map((a, i) => a.length === frames[1][i].length ? Math.max(...a.map((x, k) => Math.abs(x - frames[1][i][k]))) : Infinity)
}
test('with Reduce Motion nothing moves between frames', () => {
  const still = twoFrames(true), moving = twoFrames(false); assert.equal(still.length, 4)
  assert.ok(still.every((d) => d < .01), 'still: ' + still); assert.deepEqual(moving.map((d) => d > .1), [true, true, true, false], 'without it, all but the finished one move: ' + moving)
})
test('a shirt button only where you started the turn', () => {
  const draw = (byUser) => { const p = page({ still: true }), root = p.el(), v = mountThreads(root), s = fixture(), r = structuredClone(s.sessions[2])
    r.spans.forEach((x) => { x.byUser = byUser }); r.steps = []; v.update({ ...s, sessions: [r] }); v.setVisible(true); p.run(5); return root.all('canvas')[1].ops.filter((o) => o[0] === 'arc').length }
  assert.equal(draw(false), 0); assert.ok(draw(true) >= 3)
})
test('a working thread draws ten times a second', () => {
  const p = page(), root = p.el(), v = mountThreads(root), s = fixture()
  v.update({ ...s, sessions: [{ ...s.sessions[1], state: 'working' }] }); v.setVisible(true); p.run(1000)
  const c = root.all('canvas').at(-1), count = () => c.ops.filter((o) => o[0] === 'clearRect').length, before = count(); p.run(5000)
  const drawn = count() - before; assert.ok(drawn >= 40 && drawn <= 56, String(drawn))
})
