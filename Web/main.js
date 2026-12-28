import { LooseEnds } from './bridge.js'
import { dur } from './model.js'
import { mountThreads } from './threads.js'
import { mountRooms } from './rooms.js'

const $ = (id) => document.getElementById(id), host = $('view'), views = { threads: mountThreads(host), rooms: mountRooms(host) }
let shown = 'threads', visible = false
const press = (group, on) => { for (const b of group.children) b.setAttribute('aria-pressed', String(on(b))) }

function show(name) {
  if (!(name in views)) return
  shown = name; press($('views'), (b) => b.dataset.view === name)
  for (const [k, v] of Object.entries(views)) { v.el.hidden = k !== name; v.setVisible(visible && k === name) }
  $('zoom').hidden = $('key').hidden = name !== 'threads'
}
$('views').addEventListener('click', (e) => { const name = e.target.dataset?.view; if (name && name !== shown) { show(name); LooseEnds.send('view', { name }) } })
$('zoom').addEventListener('click', (e) => { const far = e.target.dataset?.far; if (far) { press($('zoom'), (b) => b.dataset.far === far); views.threads.setFar(far === 'yes') } })

const NOTHING = $('empty').textContent
const say = (el, text) => { if (el.textContent !== text) el.textContent = text }
LooseEnds.onSnapshot((s) => {
  say($('headline'), s.headline); say($('waited'), s.waitedMinutes ? 'Agents have waited ' + dur(s.waitedMinutes) + ' for you in the last 24 hours' : 'No agent has waited for you in the last 24 hours')
  $('problems').hidden = !s.problems.length; say($('problems'), s.problems.join('. '))
  say($('empty'), s.hidden ? 'You closed everything here. A session comes back when something new happens in it, or from the menu bar.' : NOTHING)
  $('empty').hidden = s.sessions.length > 0; $('view').hidden = !s.sessions.length
  Object.values(views).forEach((v) => v.update(s))
})
LooseEnds.onView(show)
LooseEnds.onVisible((v) => { visible = v; show(shown) })
show(shown)
LooseEnds.send('ready', {})
