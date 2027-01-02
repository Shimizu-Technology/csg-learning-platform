import type { RuntimeFile, RuntimeLanguage } from '@shimizu/hafa-runtime'
import type { RuntimeAssetsManifest } from './runtimeAssets'
import { PYTHON_RESULT_TEXT_LIMIT } from '../python/pythonLimits'

declare const __HAFA_RUNTIME_MANIFEST__: RuntimeAssetsManifest

export interface SandboxRequest {
  id: string
  type: 'run' | 'check' | 'warmup'
  code?: string
  entryPath?: string
  files?: RuntimeFile[]
  check?: string
  checkId?: string
  checkName?: string
  authoredInput?: string
  timeoutMs?: number
  startupTimeoutMs?: number
}

export interface SandboxStdinMessage {
  id: string
  type: 'stdin'
  value: string
}

export type SandboxReply = { id: string } & (
  | { type: 'started'; workerBootId?: string }
  | { type: 'checking' | 'input_request' | 'failed' }
  | { type: 'warm'; workerBootId?: string }
  | { type: 'output'; stream: 'stdout' | 'stderr'; text: string }
  | { type: 'output_limit'; text: string }
  | {
      type: 'result'
      stdout: string
      stderr: string
      exitCode?: number
      passed?: boolean
      skipped?: boolean
      checkError?: boolean
      needsInput?: boolean
      timedOut?: boolean
      traceback?: string
      fullTraceback?: string
      visibleExports?: string[]
      workerBootId?: string
    }
)

export function getRuntimeAssetsManifest(): RuntimeAssetsManifest {
  return __HAFA_RUNTIME_MANIFEST__
}

export function validSandboxReply(value: unknown, id: string): value is SandboxReply {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false
  const data = value as Record<string, unknown>
  if (data.id !== id) return false
  const text = (s: unknown) => typeof s === 'string' && s.length <= PYTHON_RESULT_TEXT_LIMIT

  if (data.type === 'checking' || data.type === 'input_request' || data.type === 'failed') {
    return Object.keys(data).length === 2
  }
  if (data.type === 'started' || data.type === 'warm') {
    return Object.keys(data).every((k) => k === 'id' || k === 'type' || k === 'workerBootId')
      && (!('workerBootId' in data) || typeof data.workerBootId === 'string')
  }
  if (data.type === 'output') {
    return (data.stream === 'stdout' || data.stream === 'stderr') && text(data.text)
      && Object.keys(data).every((k) => k === 'id' || k === 'type' || k === 'stream' || k === 'text')
  }
  if (data.type === 'output_limit') {
    return text(data.text) && Object.keys(data).every((k) => k === 'id' || k === 'type' || k === 'text')
  }
  if (data.type === 'result') {
    const allowed = new Set([
      'id', 'type', 'stdout', 'stderr', 'exitCode', 'passed', 'skipped',
      'checkError', 'needsInput', 'timedOut', 'traceback', 'fullTraceback',
      'visibleExports', 'workerBootId',
    ])
    return text(data.stdout)
      && text(data.stderr)
      && Object.keys(data).every((k) => allowed.has(k))
      && (!('exitCode' in data) || typeof data.exitCode === 'number')
      && (!('passed' in data) || typeof data.passed === 'boolean')
      && (!('skipped' in data) || data.skipped === true)
      && (!('checkError' in data) || data.checkError === true)
      && (!('needsInput' in data) || data.needsInput === true)
      && (!('timedOut' in data) || data.timedOut === true)
      && (!('traceback' in data) || text(data.traceback))
      && (!('fullTraceback' in data) || text(data.fullTraceback))
      && (!('workerBootId' in data) || typeof data.workerBootId === 'string')
      && (!('visibleExports' in data) || (Array.isArray(data.visibleExports) && data.visibleExports.every((v) => typeof v === 'string')))
  }
  return false
}

function frameDocument(language: RuntimeLanguage) {
  const manifest = __HAFA_RUNTIME_MANIFEST__
  const entry = manifest[language]
  const base = new URL(import.meta.env.BASE_URL + entry.assetDir, location.origin).href
  const wasmFile = 'wasmFile' in entry ? entry.wasmFile : null
  const nonce = crypto.randomUUID()
  const extraScriptSrc = language === 'python'
    ? ` ${base}pyodide.asm.mjs`
    : language === 'ruby'
      ? " 'unsafe-eval'"
      : ''
  const policy = `default-src 'none'; base-uri 'none'; form-action 'none'; script-src 'nonce-${nonce}' 'wasm-unsafe-eval'${extraScriptSrc}; connect-src ${base}; worker-src blob:`

  return `<!doctype html><meta http-equiv="Content-Security-Policy" content="${policy}">
<script nonce="${nonce}">
const base = ${JSON.stringify(base)}
const workerFile = ${JSON.stringify(entry.workerFile)}
const wasmFile = ${JSON.stringify(wasmFile)}
const language = ${JSON.stringify(language)}
let worker, active, blobUrl
function fail() {
  if (active) {
    const id = active
    active = undefined
    parent.postMessage({type: 'failed', id}, '*')
  }
}
function stop() {
  worker?.terminate()
  worker = active = undefined
  if (blobUrl) {
    URL.revokeObjectURL(blobUrl)
    blobUrl = undefined
  }
}
addEventListener('pagehide', stop)
onmessage = async ({source, origin, data}) => {
  if (source !== parent || origin !== new URL(base).origin || !data || typeof data.id !== 'string') return
  if (data.type === 'stop') return stop()
  if (data.type === 'stdin') {
    if (active && data.id === active && typeof data.value === 'string' && worker) {
      worker.postMessage({type: 'stdin', id: active, value: data.value})
    }
    return
  }
  if (active || (data.type !== 'run' && data.type !== 'check' && data.type !== 'warmup')) return
  active = data.id
  try {
    if (!worker) {
      const response = await fetch(base + workerFile, {credentials: 'omit', redirect: 'error'})
      if (!response.ok) throw Error('Worker fetch failed: ' + response.status)
      blobUrl = URL.createObjectURL(new Blob([await response.text()], {type: 'text/javascript'}))
      // Classic workers can start from opaque blob URLs in Chromium, WebKit, and Firefox.
      worker = new Worker(blobUrl)
      worker.onerror = worker.onmessageerror = fail
      worker.onmessage = ({data: reply}) => {
        if (blobUrl) {
          URL.revokeObjectURL(blobUrl)
          blobUrl = undefined
        }
        if (!active || !reply || reply.id !== active) return
        const {type} = reply
        if (type === 'result') {
          if (typeof reply.stdout !== 'string' || typeof reply.stderr !== 'string') return fail()
          const out = {
            id: active,
            type: 'result',
            stdout: reply.stdout,
            stderr: reply.stderr,
          }
          if (typeof reply.exitCode === 'number') out.exitCode = reply.exitCode
          if (typeof reply.passed === 'boolean') out.passed = reply.passed
          if (reply.skipped === true) out.skipped = true
          if (reply.checkError === true) out.checkError = true
          if (reply.needsInput === true) out.needsInput = true
          if (reply.timedOut === true) out.timedOut = true
          if (typeof reply.traceback === 'string') out.traceback = reply.traceback
          if (typeof reply.fullTraceback === 'string') out.fullTraceback = reply.fullTraceback
          if (typeof reply.workerBootId === 'string') out.workerBootId = reply.workerBootId
          if (Array.isArray(reply.visibleExports)) out.visibleExports = reply.visibleExports
          active = undefined
          parent.postMessage(out, '*')
        } else if (type === 'output') {
          if ((reply.stream === 'stdout' || reply.stream === 'stderr') && typeof reply.text === 'string') {
            parent.postMessage({id: active, type: 'output', stream: reply.stream, text: reply.text}, '*')
          }
        } else if (type === 'output_limit') {
          if (typeof reply.text === 'string') {
            parent.postMessage({id: active, type: 'output_limit', text: reply.text}, '*')
          }
        } else if (type === 'started' || type === 'warm') {
          const out = {id: active, type}
          if (typeof reply.workerBootId === 'string') out.workerBootId = reply.workerBootId
          if (type === 'warm') active = undefined
          parent.postMessage(out, '*')
        } else if (type === 'checking' || type === 'input_request' || type === 'failed') {
          const id = active
          if (type === 'failed') active = undefined
          parent.postMessage({id, type}, '*')
        }
      }
    }
    const payload = {...data}
    if (language === 'python') payload.indexURL = base
    else if (wasmFile) payload.wasmUrl = base + wasmFile
    worker.postMessage(payload)
  } catch { fail() }
}
</script>`
}

/**
 * Generalized #882 opaque-origin sandbox frame (`sandbox="allow-scripts"`, `origin === 'null'`).
 * Owns one isolated iframe + one classic blob worker for a single language.
 */
export class OpaqueSandboxFrame {
  readonly frameInstanceId = crypto.randomUUID()
  readonly language: RuntimeLanguage
  private readonly frame = document.createElement('iframe')
  private ready = false
  private pendingMessage?: SandboxRequest
  private activeRequestId?: string
  onmessage: ((event: MessageEvent<SandboxReply>) => void) | null = null
  onerror: (() => void) | null = null

  constructor(language: RuntimeLanguage) {
    this.language = language
    const frame = this.frame
    frame.hidden = true
    frame.title = `${language} runtime sandbox`
    frame.dataset.runtimeLanguage = language
    frame.dataset.frameInstanceId = this.frameInstanceId
    frame.setAttribute('sandbox', 'allow-scripts')
    frame.referrerPolicy = 'no-referrer'
    frame.srcdoc = frameDocument(language)
    frame.onload = () => {
      if (this.ready) return this.onerror?.()
      this.ready = true
      if (this.pendingMessage) {
        const msg = this.pendingMessage
        this.pendingMessage = undefined
        this.frame.contentWindow?.postMessage(msg, '*')
      }
    }
    frame.onerror = () => this.onerror?.()
    window.addEventListener('message', this.receive)
    document.body.append(frame)
  }

  private receive = (event: MessageEvent) => {
    if (!this.activeRequestId || !this.frame.contentWindow || event.source !== this.frame.contentWindow || event.origin !== 'null') {
      return
    }
    if (!validSandboxReply(event.data, this.activeRequestId)) return
    this.onmessage?.(event)
  }

  postRequest(request: SandboxRequest) {
    this.activeRequestId = request.id
    if (this.ready) {
      this.frame.contentWindow?.postMessage(request, '*')
    } else {
      this.pendingMessage = request
    }
  }

  sendStdin(id: string, value: string) {
    if (!this.ready || this.activeRequestId !== id) return
    const message: SandboxStdinMessage = { id, type: 'stdin', value }
    this.frame.contentWindow?.postMessage(message, '*')
  }

  terminate() {
    window.removeEventListener('message', this.receive)
    this.frame.contentWindow?.postMessage({ type: 'stop', id: this.activeRequestId ?? '' }, '*')
    this.frame.remove()
  }
}
