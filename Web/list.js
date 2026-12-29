import { LooseEnds } from './bridge.js'
import { TOOLS, make, say, statusLine, keyed } from './model.js'
import { LOOKS, drawPerson } from './people.js'

const GROUPS = [['needsYou', 'Needs you'], ['working', 'Working'], ['yourTurn', 'Finished']], MOST_STITCHES = 10
const MOOD = { needsYou: { mood: 'surprise' }, working: { mood: 'smile' }, yourTurn: { mood: 'neutral', blink: true } }
const button = (name, text, press) => { const b = make('button', name, text); b.setAttribute('type', 'button'); b.addEventListener('click', press); return b }

/// Every open session as one line, in the menu bar's panel and in the window. Nothing here moves.
/// `most`: how many finished sessions to show before the rest are folded away.
export function mountList(root, { most = Infinity, onSize = () => {} } = {}) {
  const view = make('div', 'list'); root.append(view); let last = null, open = false
  const groups = GROUPS.map(([state, name]) => {
    const el = make('section', 'group ' + state), head = make('div', 'head'), rows = make('div', 'rows'); head.append(make('h2', '', name)); el.append(head)
    const group = { el, state, kept: keyed(rows, line) }; el.append(rows)
    if (state === 'yourTurn') {
      head.append(button('quiet', 'Close all', () => { for (const r of group.rows) LooseEnds.send('close', { tool: r.tool, id: r.id }) }))
      el.append(group.more = button('quiet more', '', () => { open = !open; update(last) }))
    }
    view.append(el); return group
  })
  const back = button('back', '', () => LooseEnds.send('reopen', {})); view.append(back)

  function update(snapshot) {
    last = snapshot
    for (const g of groups) {
      g.rows = snapshot.sessions.filter((s) => s.state === g.state); g.el.hidden = !g.rows.length
      const folds = g.more && g.rows.length > most; g.kept.update(folds && !open ? g.rows.slice(0, most) : g.rows)
      if (g.more) { g.more.hidden = !folds; say(g.more, open ? 'Show fewer' : 'Show ' + (g.rows.length - most) + ' more') }
    }
    back.hidden = !snapshot.hidden; say(back, 'Bring back ' + snapshot.hidden + ' closed ' + (snapshot.hidden === 1 ? 'session' : 'sessions')); onSize()
  }
  return { el: view, update, setVisible() {}, key(e) {
    if (e.metaKey || e.ctrlKey || e.altKey) return
    const step = { ArrowDown: 1, ArrowUp: -1 }[e.key], act = { n: 'notNow', x: 'close' }[e.key]; if (!step && !act) return
    const names = [...view.querySelectorAll('.title')], at = names.indexOf(document.activeElement); if (!names.length) return
    if (act) {
      const row = at >= 0 && groups.flatMap((g) => [...g.kept.items.values()]).find((l) => l.title === names[at]).row
      if (!row || (act === 'notNow' ? row.state !== 'needsYou' : row.state === 'working')) return
      e.preventDefault(); LooseEnds.send(act, { tool: row.tool, id: row.id }); names[at ? at - 1 : 1]?.focus(); return // this row goes
    }
    e.preventDefault(); names[Math.max(0, Math.min(names.length - 1, at < 0 ? 0 : at + step))].focus()
  } }
}

function line() {
  const el = make('article', 'line'), face = make('canvas', 'face'), words = make('div', 'words'), side = make('div', 'side')
  const name = make('h3'), status = make('p', 'status'), stitches = make('div', 'stitches'), ask = make('p', 'ask'), actions = make('div', 'actions')
  const tool = make('p', 'tool'), dot = make('span', 'dot'), toolName = make('span'), folder = make('p', 'folder')
  let row, drawn; const send = (type) => () => LooseEnds.send(type, { tool: row.tool, id: row.id })
  const title = button('title', '', send('open')), close = button('close', 'Close', send('close'))
  face.width = 44; face.height = 40; for (const e of [face, stitches, dot]) e.setAttribute('aria-hidden', 'true')
  close.setAttribute('title', 'Take it off the list until something new happens (X)')
  const later = button('later', 'Not now', send('notNow')); later.setAttribute('title', 'Stop waiting for me (N)')
  name.append(title); actions.append(button('answer', 'Answer', send('open')), later); tool.append(dot, toolName); side.append(tool, folder)
  words.append(name, status, stitches, ask, actions); el.append(face, words, side, close)
  return { el, title, get row() { return row }, update(r) {
    row = r; const waits = r.state === 'needsYou', p = r.progress
    say(title, r.title); title.setAttribute('title', r.title); say(status, statusLine(r)); say(toolName, r.toolName); say(folder, r.folder ?? ''); folder.setAttribute('title', r.folder ?? '')
    dot.className = r.tool === 'cloud' ? 'dot cloud' : 'dot'; dot.style.background = TOOLS[r.tool].c
    ask.hidden = !waits || !r.question; say(ask, r.question ?? ''); actions.hidden = !waits; close.hidden = r.state === 'working'; close.setAttribute('aria-label', 'Close ' + r.title)
    stitches.hidden = !p
    if (p) { const all = Math.min(MOST_STITCHES, p.total), done = Math.floor(p.done / p.total * all)
      if (stitches.children.length !== all) stitches.replaceChildren(...Array.from({ length: all }, () => make('span')));
      [...stitches.children].forEach((s, i) => { const c = i < done ? 'done' : ''; if (s.className !== c) s.className = c }); stitches.style.color = TOOLS[r.tool].c }
    const looks = [r.look, r.tool, r.state].join(); if (looks === drawn) return; drawn = looks
    const g = face.getContext('2d'); g.clearRect(0, 0, 44, 40); drawPerson(g, 22, 58, 2, { ...LOOKS[r.look], shirt: TOOLS[r.tool].c, ...MOOD[r.state] })
  } }
}
