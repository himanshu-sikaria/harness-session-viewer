import { LooseEnds } from './bridge.js'
import { mountLedge } from './ledge.js'

const ledge = mountLedge(document.body)
LooseEnds.onPlaces(ledge.setPlaces)
LooseEnds.onSnapshot(ledge.update)
LooseEnds.onVisible(ledge.setVisible)
LooseEnds.onPointer(ledge.pointer)
LooseEnds.send('ready', {})
