import test from 'node:test'
import assert from 'node:assert/strict'
import { page, fixture } from './stub.mjs'

// The page as main.html lays it out, as far as main.js asks for it.
const p = page(), ids = {}, keys = []
for (const id of ['headline', 'waited', 'problems', 'zoom', 'views', 'view', 'empty', 'key']) ids[id] = p.el()
ids.empty.textContent = 'Nothing yet.'
for (const view of ['list', 'rooms', 'threads']) { const b = p.el(); b.dataset.view = view; ids.views.append(b) }
document.getElementById = (id) => ids[id]; document.addEventListener = (k, f) => keys.push(f)
await import('../../Web/main.js')
const [list, rooms, threads] = ids.view.children, show = (view) => LooseEnds.receive('view', view), tell = (s) => LooseEnds.receive('snapshot', { ...fixture(), hidden: 0, ...s })
const closed = () => fixture().sessions.map((s) => ({ ...s, state: 'closed', status: 'Closed 2 h ago' }))

test('when every session has closed by itself, List and Rooms say so and Threads still draws them', () => {
  tell({ sessions: closed() })
  for (const view of ['list', 'rooms']) { show(view); assert.equal(ids.empty.hidden, false, view); assert.match(ids.empty.textContent, /Threads/, view) }
  show('threads'); assert.equal(ids.empty.hidden, true); assert.equal(ids.view.hidden, false); assert.equal(threads.all('h2').length, 4)
})
test('with nothing at all, the page says how to begin', () => { tell({ sessions: [] }); for (const view of ['list', 'rooms', 'threads']) { show(view); assert.equal(ids.empty.hidden, false); assert.equal(ids.empty.textContent, 'Nothing yet.') } })
test('sessions you closed yourself can be brought back from an empty list', () => {
  show('list'); tell({ sessions: [], hidden: 2 }); assert.match(ids.empty.textContent, /You closed everything/); assert.equal(ids.view.hidden, false)
  assert.equal(list.all('button').find((b) => b.className === 'back').hidden, false)
})
test('only the view you see follows the snapshot, and the others catch up when you open them', () => {
  show('list'); tell({}); const s = fixture().sessions[1]
  tell({ sessions: [{ ...s, title: 'Renamed' }] }); const names = (v) => v.all('button').filter((b) => b.className === 'title').map((b) => b.textContent)
  assert.deepEqual(names(list), ['Renamed']); assert.notDeepEqual(names(rooms), ['Renamed']); show('rooms'); assert.deepEqual(names(rooms), ['Renamed'])
})
