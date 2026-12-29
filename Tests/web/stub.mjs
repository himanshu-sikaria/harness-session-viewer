// Just enough of a page to run the views in Node: elements, a recording canvas, and a clock we move by hand.
import fs from 'node:fs'

export const fixture = () => JSON.parse(fs.readFileSync(new URL('../Fixtures/snapshot.json', import.meta.url), 'utf8'))

class El {
  constructor(tag) { this.tagName = tag.toUpperCase(); this.children = []; this.style = { setProperty: (k, v) => { this.style[k] = v } }; this.attrs = {}; this.on = {}; this.dataset = {}; this.hidden = false; this.className = ''; this.sets = []; this.parentNode = null
    this.clientWidth = 1100; this.clientHeight = 178; this.width = 300; this.height = 150; this.ops = [] }
  set textContent(v) { this.sets.push('textContent'); this._text = String(v); this.children = [] }
  get textContent() { return this._text ?? this.children.map((c) => c.textContent).join('') }
  set innerHTML(_) { this.sets.push('innerHTML') }
  setAttribute(k, v) { this.attrs[k] = String(v) }
  getAttribute(k) { return this.attrs[k] ?? null }
  append(...xs) { xs.forEach((x) => this.insertBefore(x, null)) }
  appendChild(x) { return this.insertBefore(x, null) }
  insertBefore(x, y) { x.remove?.(); const i = y ? this.children.indexOf(y) : -1; i < 0 ? this.children.push(x) : this.children.splice(i, 0, x); x.parentNode = this; return x }
  remove() { if (this.parentNode) this.parentNode.children = this.parentNode.children.filter((c) => c !== this); this.parentNode = null }
  replaceChildren(...xs) { this.children = []; this.append(...xs) }
  addEventListener(k, f) { (this.on[k] ??= []).push(f) }
  removeEventListener(k, f) { this.on[k] = (this.on[k] ?? []).filter((g) => g !== f) }
  fire(k, e = {}) { (this.on[k] ?? []).forEach((f) => f({ currentTarget: this, target: this, preventDefault() {}, ...e })) }
  getBoundingClientRect() { return { left: 0, top: 0, right: this.clientWidth, bottom: this.clientHeight, width: this.clientWidth, height: this.clientHeight } }
  get offsetWidth() { return this.clientWidth }
  get offsetHeight() { return this.clientHeight }
  all(tag) { return this.children.flatMap((c) => [...(c.tagName === tag.toUpperCase() ? [c] : []), ...c.all(tag)]) }
  querySelectorAll(q) { return this.children.flatMap((c) => [...('.' + c.className === q ? [c] : []), ...c.querySelectorAll(q)]) }
  getContext() {
    const ops = this.ops
    return this.ctx ??= new Proxy({ canvas: this }, {
      get: (o, k) => k in o ? o[k] : k === 'measureText' ? () => ({ width: 80 }) : (...a) => { ops.push([k, ...a.map((x) => x instanceof El ? 'canvas' : x?.data ? hash(x.data) : x)]) },
      set: (o, k, v) => { o[k] = v; ops.push(['set', k, v]); return true } })
  }
}
const hash = (d) => { let h = 7; for (let i = 0; i < d.length; i++) h = (h * 31 + d[i]) | 0; return h }

/// Sets up the globals and returns the controls.
export function page({ still = false, dark = false, now = fixture().now } = {}) {
  const wanted = [], sent = []; let id = 0, clock = now
  const later = (f, ms) => { wanted.push({ id: ++id, f, at: clock + ms }); return id }
  const cancel = (n) => { const i = wanted.findIndex((w) => w.id === n); if (i >= 0) wanted.splice(i, 1) }
  globalThis.window = globalThis
  globalThis.document = { createElement: (t) => new El(t), documentElement: new El('html'), activeElement: null }
  globalThis.devicePixelRatio = 1; globalThis.innerWidth = 1440; globalThis.innerHeight = 900
  globalThis.matchMedia = (q) => (globalThis.matchMedia.asked++, { matches: q.includes('dark') ? dark : still, addEventListener() {}, removeEventListener() {} }); globalThis.matchMedia.asked = 0
  globalThis.requestAnimationFrame = (f) => later(f, 1); globalThis.cancelAnimationFrame = cancel
  globalThis.setTimeout = (f, ms = 0) => later(f, ms); globalThis.clearTimeout = cancel
  globalThis.addEventListener = () => {}; globalThis.removeEventListener = () => {}
  globalThis.ImageData = class { constructor(data) { this.data = data } }
  globalThis.webkit = { messageHandlers: { looseEnds: { postMessage: (m) => sent.push(m) } } }
  Date.now = () => clock
  return { el: () => new El('div'), sent, wanted,
    run(ms) { const end = clock + ms; let n = 0; for (;;) { wanted.sort((a, b) => a.at - b.at); if (!wanted.length || wanted[0].at > end) break; const w = wanted.shift(); clock = Math.max(clock, w.at); w.f(clock); if (++n > 5000) throw Error('runaway') } clock = end; return n } }
}
