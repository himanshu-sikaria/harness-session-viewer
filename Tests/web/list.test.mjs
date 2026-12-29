import test from 'node:test'
import assert from 'node:assert/strict'
import { page, fixture } from './stub.mjs'
page()
const { mountList } = await import('../../Web/list.js')

const all = (e) => [e, ...e.children.flatMap(all)]
const mount = (sessions, options) => { const p = page(), root = p.el(), list = mountList(root, options), s = { ...fixture(), ...(sessions && { sessions }) }; list.update(s); return { p, root, list, s, groups: () => root.all('section').filter((g) => !g.hidden), named: (text) => root.all('button').filter((b) => b.textContent === text) } }
const titles = (g) => g.all('button').filter((b) => b.className === 'title').map((b) => b.textContent)
const many = (n, state) => Array.from({ length: n }, (_, i) => ({ ...fixture().sessions[3], id: 'n' + i, title: 'Session ' + i, state }))

test('sessions are grouped by what they want from you, and empty groups are left out', () => {
  const { groups, s } = mount(), [wait, query, tests, notes] = s.sessions
  assert.deepEqual(groups().map((g) => [g.all('h2')[0].textContent, titles(g)]), [['Needs you', [wait.title]], ['Working', [query.title, tests.title]], ['Finished', [notes.title]]])
  assert.deepEqual(mount([query]).groups().map((g) => g.all('h2')[0].textContent), ['Working'])
  assert.equal(mount([{ ...notes, state: 'closed' }]).groups().length, 0)
})
test('a session moves to its new group, once', () => {
  const { list, groups, s, root } = mount(), moved = s.sessions.map((r, i) => i ? r : { ...r, state: 'working' })
  list.update({ ...s, sessions: moved })
  assert.deepEqual(groups().map((g) => g.all('h2')[0].textContent), ['Working', 'Finished']); assert.equal(root.all('button').filter((b) => b.className === 'title').length, 4)
})
test('a waiting row has its question and its buttons, and the others do not', () => {
  const { p, groups, s, named } = mount(), [wait] = s.sessions
  assert.ok(all(groups()[0]).some((e) => e.className === 'ask' && e.textContent === wait.question && !e.hidden))
  named('Answer')[0].fire('click'); named('Not now')[0].fire('click'); groups()[1].all('button').find((b) => b.className === 'title').fire('click')
  assert.deepEqual(p.sent.map((m) => [m.type, m.id]), [['open', wait.id], ['notNow', wait.id], ['open', s.sessions[1].id]])
  assert.ok(groups().slice(1).every((g) => g.all('button').filter((b) => ['Answer', 'Not now'].includes(b.textContent)).every((b) => b.parentNode.hidden)))
})
test('progress is said in words and drawn as stitches', () => {
  const s = fixture().sessions[1], stitches = (progress) => { const { root } = mount([{ ...s, progress }]); const box = all(root).find((e) => e.className === 'stitches'); return { words: all(root).find((e) => e.className === 'status').textContent, shown: !box.hidden, done: box.children.filter((c) => c.className === 'done').length, all: box.children.length } }
  assert.deepEqual(stitches({ done: 4, total: 7 }), { words: s.status + ', 4 of 7 steps done', shown: true, done: 4, all: 7 })
  assert.deepEqual([stitches({ done: 15, total: 30 })].map((r) => [r.done, r.all]), [[5, 10]])
  assert.equal(stitches({ done: 29, total: 30 }).done, 9, 'full only when everything is done')
  assert.equal(stitches(undefined).shown, false); assert.equal(stitches(undefined).words, s.status)
})
test('all finished sessions can be closed at once, and no others', () => {
  const { p, named, s } = mount([...many(3, 'yourTurn'), fixture().sessions[0]]); named('Close all')[0].fire('click')
  assert.deepEqual(p.sent.map((m) => [m.type, m.id]), [['close', 'n0'], ['close', 'n1'], ['close', 'n2']])
})
test('a short list folds the finished ones, never the waiting ones', () => {
  const { groups, named, root } = mount([...many(9, 'yourTurn')], { most: 4 })
  assert.equal(titles(groups()[0]).length, 4); named('Show 5 more')[0].fire('click'); assert.equal(titles(groups()[0]).length, 9); assert.equal(named('Show fewer').length, 1)
  assert.equal(titles(mount(many(9, 'needsYou'), { most: 4 }).groups()[0]).length, 9); assert.ok(root)
})
test('closed sessions can be brought back', () => {
  const back = (hidden) => { const m = mount(); m.list.update({ ...m.s, hidden }); return [m, all(m.root).find((e) => e.className === 'back')] }
  assert.equal(back(0)[1].hidden, true); const [m, b] = back(2); assert.equal(b.textContent, 'Bring back 2 closed sessions'); b.fire('click'); assert.deepEqual(m.p.sent, [{ type: 'reopen' }])
  assert.equal(back(1)[1].textContent, 'Bring back 1 closed session')
})
test('the arrow keys walk through the sessions', () => {
  const { root, list } = mount(), names = root.all('button').filter((b) => b.className === 'title'); let at = null
  names.forEach((b) => { b.focus = () => { at = b; document.activeElement = b } })
  list.key({ key: 'ArrowDown', preventDefault() {} }); assert.equal(at, names[0]); list.key({ key: 'ArrowDown', preventDefault() {} }); assert.equal(at, names[1])
  list.key({ key: 'ArrowUp', preventDefault() {} }); list.key({ key: 'ArrowUp', preventDefault() {} }); assert.equal(at, names[0]); list.key({ key: 'q', preventDefault() { throw Error('not ours') } })
})
test('names and questions stay text, and nothing runs by itself', () => {
  const bad = '<img src=x onerror=alert(1)>', { p, root } = mount([{ ...fixture().sessions[0], title: bad, question: bad, folder: bad }])
  assert.ok(all(root).every((e) => !e.sets.includes('innerHTML'))); assert.equal(p.wanted.length, 0)
})
test('N and X act on the row you are on, and leave a working session and shortcuts alone', () => {
  const { p, list, s, root } = mount(), names = root.all('button').filter((b) => b.className === 'title'), press = (i, key, more) => { document.activeElement = names[i]; list.key({ key, preventDefault() {}, ...more }) }
  names.forEach((b) => { b.focus = () => { document.activeElement = b } })
  press(0, 'n'); assert.deepEqual(p.sent.map((m) => [m.type, m.id]), [['notNow', s.sessions[0].id]])
  press(1, 'n'); press(1, 'x'); press(3, 'x', { metaKey: true }); assert.equal(p.sent.length, 1)
  press(3, 'x'); assert.deepEqual(p.sent.slice(1).map((m) => [m.type, m.id]), [['close', s.sessions[3].id]]); assert.equal(document.activeElement, names[2], 'the row above, since this one goes')
  document.activeElement = null; list.key({ key: 'x', preventDefault() {} }); assert.equal(p.sent.length, 2)
})
