import test from 'node:test'
import assert from 'node:assert/strict'
import { page, fixture } from './stub.mjs'
page()
const { mountRooms, roomsFor } = await import('../../Web/rooms.js')
const { SPOT, edgeColor, drawnHelpers } = await import('../../Web/people.js')

test('closed sessions have no room, and the order is kept', () => {
  const s = fixture(); s.sessions[1].state = 'closed'
  assert.deepEqual(roomsFor(s).map((r) => r.session.id), [s.sessions[0].id, s.sessions[2].id, s.sessions[3].id])
})
test('31 helpers draw 12, and the line still says 31', () => {
  const s = fixture(), r = s.sessions[1]; r.helpersNow = 31; r.status = 'Running a command, with 31 helpers'
  const [room] = roomsFor({ sessions: [r] }); assert.equal(drawnHelpers(room.crew), 12)
  const p = page(), root = p.el(), v = mountRooms(root); v.update({ ...s, sessions: [r] }); v.setVisible(true); p.run(50)
  assert.ok(root.all('p').some((e) => e.textContent.includes('31 helpers')))
})
test('each kind of work has its own spot', () => {
  const spots = ['read', 'run', 'edit', 'app'].map((place) => roomsFor({ sessions: [{ ...fixture().sessions[1], place }] })[0].spot)
  assert.deepEqual(spots, [SPOT.read, SPOT.run, SPOT.edit, SPOT.app]); assert.equal(new Set(spots.map(String)).size, 4)
})
test('the red edge is steady with Reduce Motion and flashes without', () => {
  const [r] = roomsFor(fixture()), at = (still) => new Set(Array.from({ length: 20 }, (_, i) => edgeColor(r, i / 5, still)))
  assert.deepEqual([...at(true)], ['#E4572E']); assert.equal(at(false).size, 2)
})
test('only the visible view draws, and a dark room draws once', () => {
  const p = page(), root = p.el(), v = mountRooms(root), s = fixture(); v.update(s); assert.equal(p.wanted.length, 0)
  const puts = (c) => c.ops.filter((o) => o[0] === 'putImageData').length
  v.setVisible(true); p.run(3000); const [wait, work, , dark] = root.all('canvas')
  assert.equal(puts(dark), 1); assert.ok(puts(work) > 10); assert.ok(puts(work) <= 40, 'at most 12 a second'); assert.equal(puts(wait), 1, 'waiting for longer than a minute')
  v.setVisible(false); assert.equal(p.wanted.length, 0)
})
test('a waiting room flashes for a minute, then stays red without moving', () => {
  const p = page(), root = p.el(), v = mountRooms(root), s = fixture(), puts = (ms) => { const c = root.all('canvas')[0], n = () => c.ops.filter((o) => o[0] === 'putImageData').length, before = n(); p.run(ms); return n() - before }
  v.update({ ...s, sessions: [{ ...s.sessions[0], since: s.now }] }); v.setVisible(true); assert.ok(puts(5000) > 20); puts(60000); assert.equal(puts(5000), 0)
  const old = page(), other = old.el(), w = mountRooms(other); w.update(s); w.setVisible(true); old.run(3000); assert.equal(other.all('canvas')[0].ops.filter((o) => o[0] === 'putImageData').length, 1, 'one that has long been waiting is drawn once')
})
test('a room draws six times a second once its agent is standing at work', () => {
  const p = page(), root = p.el(), v = mountRooms(root), s = fixture(), one = { ...s.sessions[1], state: 'working', place: 'run' }
  v.update({ ...s, sessions: [one] }); v.setVisible(true); p.run(5000)
  const c = root.all('canvas')[0], before = c.ops.filter((o) => o[0] === 'putImageData').length; p.run(5000)
  const drawn = c.ops.filter((o) => o[0] === 'putImageData').length - before
  assert.ok(drawn >= 24 && drawn <= 32, String(drawn))
})
