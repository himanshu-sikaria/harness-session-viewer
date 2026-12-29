import { LooseEnds } from './bridge.js'
import { say } from './model.js'
import { mountList } from './list.js'

const $ = (id) => document.getElementById(id), sheet = $('sheet'); let sent = 0
const size = () => { const h = sheet.offsetHeight; if (h && h !== sent) { sent = h; LooseEnds.send('size', { h }) } }
const list = mountList($('view'), { most: 4, onSize: size })
$('window').addEventListener('click', () => LooseEnds.send('window', {}))
$('menu').addEventListener('click', () => LooseEnds.send('menu', {}))
document.addEventListener('keydown', list.key)
new ResizeObserver(size).observe(sheet)
LooseEnds.onSnapshot((s) => {
  say($('headline'), s.headline); $('problems').hidden = !s.problems.length; say($('problems'), s.problems.join('. '))
  $('empty').hidden = s.sessions.some((r) => r.state !== 'closed'); list.update(s)
})
LooseEnds.send('ready', {})
