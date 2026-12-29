import test from 'node:test'
import assert from 'node:assert/strict'
import { page, fixture } from './stub.mjs'
page()
const { dur, clock, sessionTag } = await import('../../Web/model.js')

test('dur', () => {
  assert.equal(dur(18.9), '18\u00a0min'); assert.equal(dur(109), '1\u00a0h 49\u00a0min'); assert.equal(dur(120), '2\u00a0h'); assert.equal(dur(-3), '0\u00a0min')
})
test('clock', () => {
  const at = (h, m) => new Date(2026, 0, 5, h, m).getTime()
  assert.equal(clock(at(15, 42)), '3:42 pm'); assert.equal(clock(at(0, 5)), '12:05 am'); assert.equal(clock(at(12, 0)), '12:00 pm')
})
test('HTML in a title stays text', () => {
  const bad = '<img src=x onerror=alert(1)>', tag = sessionTag(), all = (e) => [e, ...e.children.flatMap(all)]
  tag.update({ ...fixture().sessions[0], title: bad, question: bad })
  assert.equal(tag.el.all('h2')[0].textContent, bad)
  assert.ok(all(tag.el).every((e) => !e.sets.includes('innerHTML')))
})
test('only a waiting session offers an answer and Not now', () => {
  const { sent, el } = page(), tag = sessionTag(), [wait, work] = fixture().sessions
  tag.update(wait)
  const named = (text) => tag.el.all('button').find((b) => b.textContent === text), title = named(wait.title), answer = named('Answer in Claude Code'), not = named('Not now')
  assert.equal(answer.textContent, 'Answer in Claude Code'); assert.equal(answer.parentNode.hidden, false)
  answer.fire('click'); not.fire('click'); title.fire('click')
  assert.deepEqual(sent.map((m) => [m.type, m.id]), [['open', wait.id], ['notNow', wait.id], ['open', wait.id]])
  tag.update(work); assert.equal(answer.parentNode.hidden, true)
})
test('a cloud session wears a small cloud, and words that say so', () => {
  const tag = sessionTag(), [wait] = fixture().sessions, dot = () => tag.el.all('span')[0].className
  tag.update({ ...wait, tool: 'cloud', toolName: 'Claude cloud' }); assert.equal(dot(), 'dot cloud'); assert.ok(tag.el.all('button').some((b) => b.textContent === 'Answer in Claude cloud'))
  tag.update(wait); assert.equal(dot(), 'dot')
})
test('any session that is not working can be closed', () => {
  const { sent, el } = page(), tag = sessionTag(), [wait, work] = fixture().sessions, close = tag.el.all('button').find((b) => b.textContent === 'Close'), actions = tag.el.children.at(-1)
  const shown = (row) => { tag.update(row); return !close.hidden }
  assert.ok(shown(wait)); assert.ok(!shown(work))
  for (const state of ['yourTurn', 'closed']) { assert.ok(shown({ ...work, state }), state); assert.equal(actions.hidden, true) }
  close.fire('click'); assert.deepEqual(sent.map((m) => [m.type, m.id]), [['close', work.id]])
})
