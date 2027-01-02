// The opaque frame's only script. `frameDocument` inlines it, with its settings, under a nonce.
import type { FrameKind } from '@shimizu/hafa-runtime/frame-protocol'
import { createFrameRuntime, type FrameAssets } from './frameRuntime'

export interface FrameSettings { kind: FrameKind; hostOrigin: string; workerUrl: string; assets: FrameAssets }

declare const HAFA_FRAME: FrameSettings

const { kind, hostOrigin, workerUrl, assets } = HAFA_FRAME

const runtime = createFrameRuntime({
  kind,
  assets,
  // An opaque origin has no address to name here. The host checks the sending window instead.
  post: message => parent.postMessage(message, '*'),
  async openWorker(onMessage, onError) {
    const response = await fetch(workerUrl, { credentials: 'omit', redirect: 'error' })
    if (!response.ok) throw new Error(`HTTP ${response.status}`)
    // A blob worker keeps this frame's opaque origin and policy. Classic workers start from
    // opaque blob URLs in all three browser engines.
    const url = URL.createObjectURL(new Blob([await response.text()], { type: 'text/javascript' }))
    const worker = new Worker(url)
    worker.onmessage = ({ data }) => {
      URL.revokeObjectURL(url)
      onMessage(data)
    }
    worker.onerror = worker.onmessageerror = onError
    return worker
  },
})

addEventListener('pagehide', runtime.dispose)
addEventListener('message', ({ source, origin, data }) => {
  if (source === parent && origin === hostOrigin) runtime.receive(data)
})
