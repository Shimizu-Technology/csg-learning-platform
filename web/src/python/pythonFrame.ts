import { PYTHON_RESULT_TEXT_LIMIT } from './pythonLimits'
import type { PythonRequest } from './pythonRunner'

declare const __HAFA_PYODIDE_ASSET_DIRECTORY__: string
declare const __HAFA_PYTHON_WORKER__: string

export type Reply = { id: string } & (
  | { type: 'started' | 'checking' | 'failed' }
  | { type: 'result'; stdout: string; stderr: string; skipped?: boolean; checkError?: boolean; traceback?: string }
)

export function validReply(value: unknown, id: string): value is Reply {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false
  const data = value as Record<string, unknown>
  if (data.id !== id) return false
  const keys = Object.keys(data)
  if (data.type === 'started' || data.type === 'checking' || data.type === 'failed') return keys.length === 2
  const text = (s: unknown) => typeof s === 'string' && s.length <= PYTHON_RESULT_TEXT_LIMIT
  return data.type === 'result' && text(data.stdout) && text(data.stderr)
    && keys.every(key => ['type', 'id', 'stdout', 'stderr', 'traceback', 'skipped', 'checkError'].includes(key))
    && (!('traceback' in data) || text(data.traceback))
    && (!('skipped' in data) || data.skipped === true)
    && (!('checkError' in data) || data.checkError === true)
    && !(data.skipped && data.checkError)
}

// Only this fixed bootstrap runs on the frame's UI thread. A blob worker inherits
// the frame's opaque origin and CSP. Never interpolate learner text into srcdoc.
function frameDocument() {
  const base = new URL(import.meta.env.BASE_URL + __HAFA_PYODIDE_ASSET_DIRECTORY__, location.origin).href
  const nonce = crypto.randomUUID()
  const policy = `default-src 'none'; base-uri 'none'; form-action 'none'; script-src 'nonce-${nonce}' 'wasm-unsafe-eval' ${base}pyodide.asm.mjs; connect-src ${base}; worker-src blob:`
  return `<!doctype html><meta http-equiv="Content-Security-Policy" content="${policy}">
<script nonce="${nonce}">
const base = ${JSON.stringify(base)}
let worker, active
function fail() {
  if (active) parent.postMessage({type: 'failed', id: active}, '*')
}
function stop() {
  worker?.terminate()
  worker = active = undefined
}
addEventListener('pagehide', stop)
onmessage = async ({source, origin, data}) => {
  if (source !== parent || origin !== new URL(base).origin || !data || typeof data.id !== 'string') return
  if (data.type === 'stop') return stop()
  if (active || typeof data.code !== 'string' || typeof data.filename !== 'string') return
  active = data.id
  try {
    if (!worker) {
      const response = await fetch(base + ${JSON.stringify(__HAFA_PYTHON_WORKER__)}, {credentials: 'omit', redirect: 'error'})
      if (!response.ok) throw Error()
      const url = URL.createObjectURL(new Blob([await response.text()], {type: 'text/javascript'}))
      // Classic workers can start from opaque blob URLs in all three browser engines.
      worker = new Worker(url)
      worker.onerror = worker.onmessageerror = fail
      worker.onmessage = ({data: reply}) => {
        URL.revokeObjectURL(url)
        if (!active || reply?.id !== active) return
        // Never relay arbitrary worker messages to other app message listeners.
        const {type, stdout, stderr, skipped, checkError, traceback} = reply
        if (type === 'result') {
          if (typeof stdout !== 'string' || typeof stderr !== 'string') return fail()
          parent.postMessage({id: active, type, stdout, stderr,
            ...(skipped === true && {skipped}), ...(checkError === true && {checkError}),
            ...(typeof traceback === 'string' && {traceback})}, '*')
        } else if (type === 'started' || type === 'checking' || type === 'failed') {
          parent.postMessage({id: active, type}, '*')
        }
        if (type === 'result' || type === 'failed') active = undefined
      }
    }
    worker.postMessage({...data, indexURL: base})
  } catch { fail() }
}
</script>`
}

/** The parent has no direct worker or interpreter access. Each instance owns one opaque document. */
export class PythonFrame {
  private readonly frame = document.createElement('iframe')
  private ready = false
  private request?: PythonRequest
  onmessage: ((event: MessageEvent<Reply>) => void) | null = null
  onerror: (() => void) | null = null

  constructor() {
    const frame = this.frame
    frame.hidden = true
    frame.title = 'Python runtime'
    frame.setAttribute('sandbox', 'allow-scripts')
    frame.referrerPolicy = 'no-referrer'
    frame.srcdoc = frameDocument()
    frame.onload = () => {
      if (this.ready) return this.onerror?.()
      this.ready = true
      if (this.request) this.postMessage(this.request)
    }
    frame.onerror = () => this.onerror?.()
    window.addEventListener('message', this.receive)
    document.body.append(frame)
  }

  private receive = (event: MessageEvent) => {
    if (!this.request || !this.frame.contentWindow || event.source !== this.frame.contentWindow || event.origin !== 'null') return
    if (!validReply(event.data, this.request.id)) return
    this.onmessage?.(event)
  }

  postMessage(request: PythonRequest) {
    this.request = request
    // Opaque origins have no addressable targetOrigin. Send only the execution request.
    if (this.ready) this.frame.contentWindow?.postMessage(request, '*')
  }

  terminate() {
    window.removeEventListener('message', this.receive)
    // pagehide also terminates the worker if removal beats delivery of stop.
    this.frame.contentWindow?.postMessage({ type: 'stop', id: this.request?.id }, '*')
    this.frame.remove()
  }
}
