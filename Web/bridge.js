// The only way in or out of a page. The app calls `receive`; the page posts a few kinds of message.
const waiting = { snapshot: [], visible: [], pointer: [], view: [], places: [] }, last = {}

export const LooseEnds = {
  receive(kind, value) { last[kind] = value; (waiting[kind] ?? []).forEach((f) => f(value)) },
  onSnapshot: (f) => listen('snapshot', f),
  onVisible: (f) => listen('visible', f),
  onPointer: (f) => listen('pointer', f),
  onPlaces: (f) => listen('places', f),
  onView: (f) => listen('view', f),
  send(type, body) { globalThis.webkit?.messageHandlers?.looseEnds?.postMessage({ type, ...body }) },
}
function listen(kind, f) { waiting[kind].push(f); if (kind in last) f(last[kind]) }
globalThis.LooseEnds = LooseEnds
