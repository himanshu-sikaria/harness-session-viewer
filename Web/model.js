import { LooseEnds } from './bridge.js'

export const TOOLS = { claude: { c: '#E9A02C', d: '#9A5F06', l: '#F6CE8A' }, cloud: { c: '#E9A02C', d: '#9A5F06', l: '#F6CE8A' }, codex: { c: '#3C8A84', d: '#1D4D4A', l: '#8CC7C1' }, antigravity: { c: '#4F72C4', d: '#263F7A', l: '#A3B9EA' } }
export const FLAME = '#E4572E', EMBER = '#B23A1B', INK = '#211C17'
export const MINUTE = 60000

// What the canvases draw straight onto the cloth. The rest of the page takes its colors from theme.css.
const LIGHT = { ink: INK, soft: '#5E564C', cloth: '#EFE9DC', shade: 'rgba(33,28,23,.09)', shadow: 'rgba(33,28,23,.11)', slack: '#B4A88F', wait: EMBER, note: INK, noteText: '#FFFFFF', strand: (t) => t.d }
const DARK = { ink: '#F1EBDF', soft: '#B9AFA1', cloth: '#211E24', shade: 'rgba(241,235,223,.1)', shadow: 'rgba(0,0,0,.3)', slack: '#6F6759', wait: '#FF9270', note: '#F1EBDF', noteText: INK, strand: (t) => t.l }
export const isDark = () => matchMedia('(prefers-color-scheme: dark)').matches
export const tones = () => isDark() ? DARK : LIGHT
export const onTheme = (f) => { const m = matchMedia('(prefers-color-scheme: dark)'); m.addEventListener('change', f); return () => m.removeEventListener('change', f) }

export function dur(minutes) {
  const m = Math.max(0, Math.floor(minutes)), h = Math.floor(m / 60), r = m % 60
  return h ? h + '\u00a0h' + (r ? ' ' + r + '\u00a0min' : '') : r + '\u00a0min'
}
export function clock(ms) {
  const t = new Date(ms), h = t.getHours()
  return ((h + 11) % 12 + 1) + ':' + String(t.getMinutes()).padStart(2, '0') + (h < 12 ? ' am' : ' pm')
}
/// One that waits moves for a minute to catch your eye. After that being red is enough.
export const calm = (session, now) => now - session.since >= MINUTE

/// Asks once. The answer it returns stays current by itself.
export const reducedMotion = () => { const asked = matchMedia('(prefers-reduced-motion: reduce)'); return () => asked.matches }

export function make(tag, className, text) {
  const e = document.createElement(tag); if (className) e.className = className; if (text !== undefined) e.textContent = text; return e
}
// Setting the same words again would make a screen reader repeat them.
export const say = (e, text) => { if (e.textContent !== text) e.textContent = text }

export const statusLine = (r) => r.progress ? r.status + ', ' + r.progress.done + ' of ' + r.progress.total + ' steps done' : r.status

/// The words beside a thread, under a room, or in a card. Session names and questions go in as text, never as HTML.
/// `more`: also what it is on, what it did last, and where. Only for a card you asked for by pointing.
export function sessionTag({ more = false } = {}) {
  const el = make('div', 'tag'), tool = make('div', 'tool'), dot = make('span', 'dot'), toolName = make('span')
  const h2 = make('h2'), title = make('button', 'title'), status = make('p', 'status'), ask = make('p', 'ask')
  const actions = make('div', 'actions'), answer = make('button', 'answer'), later = make('button', 'later', 'Not now'), close = make('button', 'close', 'Close')
  let row; const send = (type) => () => row && LooseEnds.send(type, { tool: row.tool, id: row.id })
  for (const b of [title, answer, later, close]) b.setAttribute('type', 'button')
  title.addEventListener('click', send('open')); answer.addEventListener('click', send('open')); later.addEventListener('click', send('notNow')); close.addEventListener('click', send('close'))
  close.setAttribute('title', 'Take it off the list until something new happens')
  dot.setAttribute('aria-hidden', 'true'); tool.append(dot, toolName, close); h2.append(title); actions.append(answer, later); const facts = make('p', 'facts'), told = make('div', 'told'); el.append(tool, h2, status, ask, ...(more ? [told, facts] : []), actions)
  function tell({ lines = [], facts: where = [] }) {
    while (told.children.length > lines.length * 3) told.children[told.children.length - 1].remove()
    while (told.children.length < lines.length * 3) told.append(make('span', ['kind', 'what', 'note'][told.children.length % 3]))
    lines.forEach((l, i) => [l.name === lines[i - 1]?.name ? '' : l.name, l.text, l.note ?? ''].forEach((t, j) => say(told.children[i * 3 + j], t)))
    lines.forEach((l, i) => { told.children[i * 3].dataset.of = l.name })
    told.hidden = !lines.length; facts.hidden = !where.length; say(facts, where.join(', '))
  }
  return { el, update(r) {
    row = r; if (more) tell(r); const waits = r.state === 'needsYou'
    dot.className = r.tool === 'cloud' ? 'dot cloud' : 'dot'; dot.style.background = TOOLS[r.tool].c; say(toolName, r.toolName); say(title, r.title); say(status, statusLine(r))
    title.setAttribute('title', 'Open in ' + r.toolName); el.className = waits ? 'tag waits' : 'tag'
    ask.hidden = !waits || !r.question; say(ask, r.question ?? ''); actions.hidden = !waits; close.hidden = r.state === 'working'
    close.setAttribute('aria-label', 'Close ' + r.title); say(answer, 'Answer in ' + r.toolName)
  } }
}

/// Calls `draw(now)` when it next needs to run. `draw` returns the wait in milliseconds, or null to stop until `wake`.
export function drawer(draw) {
  let on = false, timer = 0, frame = 0, inFrame = false
  const cancel = () => { clearTimeout(timer); cancelAnimationFrame(frame); timer = frame = 0 }
  const ask = () => { timer = 0; frame = requestAnimationFrame(run) }
  const run = () => {
    frame = 0; inFrame = true; const wait = draw(Date.now()); inFrame = false
    if (on && wait !== null && !frame && !timer) timer = setTimeout(ask, Math.max(0, wait - 8))
  }
  return { set(v) { if (v === on) return; on = v; cancel(); if (on) ask() }, wake() { if (on && !inFrame && !frame) { cancel(); ask() } }, get on() { return on } }
}

/// Keeps one entry per session, in the snapshot's order, without rebuilding the ones already there.
export function keyed(parent, build) {
  const kept = new Map()
  return { items: kept, update(rows) {
    const keys = rows.map((r) => r.tool + r.id), want = new Set(keys)
    for (const [k, item] of kept) if (!want.has(k)) { item.el.remove(); kept.delete(k) }
    rows.forEach((r, i) => {
      let item = kept.get(keys[i]); if (!item) kept.set(keys[i], item = build(r))
      if (parent.children[i] !== item.el) parent.insertBefore(item.el, parent.children[i] ?? null)
      item.update(r)
    })
    return keys.map((k) => kept.get(k))
  } }
}
