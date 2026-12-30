import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { page, fixture } from './stub.mjs'
page()
const { mountThreads } = await import('../../Web/threads.js'), { mountRooms } = await import('../../Web/rooms.js'), { mountLedge } = await import('../../Web/ledge.js')

// Each question makes an object that WebKit checks again and again until it is thrown away, so asking in every frame is dear.
for (const [name, mount] of [['threads', mountThreads], ['rooms', mountRooms], ['the strip', mountLedge]])
  test(name + ': drawing does not ask the system about motion or colors again', () => {
    const p = page(), v = mount(p.el()); v.update(fixture()); v.setVisible(true); const before = matchMedia.asked
    assert.ok(p.run(5000) > 5); v.update(fixture()); p.run(1000)
    assert.equal(matchMedia.asked, before)
  })
test('a page treats children as the list a browser gives, which is no array', () => {
  const dir = new URL('../../Web/', import.meta.url), wrong = fs.readdirSync(dir).filter((f) => f.endsWith('.js')).filter((f) => /\.children\.(at|map|find|filter|forEach|some|every|slice|flatMap)\(/.test(fs.readFileSync(new URL(f, dir), 'utf8')))
  assert.deepEqual(wrong, [])
})
