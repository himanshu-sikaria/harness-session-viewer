import { LooseEnds } from './bridge.js'
import { dur, say } from './model.js'
import { mountList } from './list.js'
import { mountThreads } from './threads.js'
import { mountRooms } from './rooms.js'

const $ = (id) => document.getElementById(id), host = $('view'), views = { list: mountList(host), rooms: mountRooms(host), threads: mountThreads(host) }
let shown = 'list', visible = false, last = null
const press = (group, on) => { for (const b of group.children) b.setAttribute('aria-pressed', String(on(b))) }

function show(name) {
  if (!(name in views)) return
  shown = name; press($('views'), (b) => b.dataset.view === name)
  for (const [k, v] of Object.entries(views)) { v.el.hidden = k !== name; v.setVisible(visible && k === name) }
  $('zoom').hidden = $('key').hidden = name !== 'threads'; fill()
}
$('views').addEventListener('click', (e) => { const name = e.target.dataset?.view; if (name && name !== shown) { show(name); LooseEnds.send('view', { name }) } })
document.addEventListener('keydown', (e) => { if (shown === 'list') views.list.key(e) })
$('zoom').addEventListener('click', (e) => { const far = e.target.dataset?.far; if (far) { press($('zoom'), (b) => b.dataset.far === far); views.threads.setFar(far === 'yes') } })

const NOTHING = $('empty').textContent
/// Only the view you see is kept up to date. The others catch up when you open them.
function fill() {
  if (!last) return
  // Threads draws the ones that have closed as well, so only there do they count as something to see.
  const some = last.sessions.some((r) => shown === 'threads' || r.state !== 'closed')
  say($('empty'), last.sessions.length ? 'No open sessions. Threads still shows the last 24 hours.'
    : last.hidden ? 'You closed everything here. A session comes back when something new happens in it, or from the menu bar.' : NOTHING)
  $('empty').hidden = some; $('view').hidden = !some && !(shown === 'list' && last.hidden); views[shown].update(last)
}
LooseEnds.onSnapshot((s) => {
  say($('headline'), s.headline); say($('waited'), s.waitedMinutes ? 'Agents have waited ' + dur(s.waitedMinutes) + ' for you in the last 24 hours' : 'No agent has waited for you in the last 24 hours')
  $('problems').hidden = !s.problems.length; say($('problems'), s.problems.join('. '))
  last = s; fill()
})
LooseEnds.onView(show)
LooseEnds.onVisible((v) => { visible = v; show(shown) })
show(shown)
LooseEnds.send('ready', {})
