import { type FrameKind, type FrameMessage, type HostMessage, validateFrameMessage } from '@shimizu/hafa-runtime/frame-protocol'
import { frameDocument } from './frameDocument'
import { endsFrame, type RequestMessage, START_FAILED, type TrackedRequest, trackRequest } from './requestLifecycle'

/** The frame answers a stop itself. This only covers one that can't, and stays inside 250 ms. */
const STOP_FALLBACK_MS = 200
const WARMUP_LOAD_MS = 30_000

/**
 * The host page's side of one opaque frame. The page has no access to the frame's document,
 * worker or interpreter, and the frame has none to the page: both only post messages.
 */
export class SandboxFrame {
  /** Messages from this frame that failed validation or arrived out of turn. */
  dropped = 0
  /** False once the frame can't take another request. */
  usable = true
  readonly kind: FrameKind
  private readonly element = document.createElement('iframe')
  private loaded = false
  private active?: { tracked: TrackedRequest; onMessage(message: FrameMessage, terminal: boolean): void }
  private timer?: number

  constructor(kind: FrameKind, instanceId: string) {
    this.kind = kind
    const { element } = this
    element.hidden = true
    element.title = 'Code runner sandbox'
    element.dataset.runtimeKind = kind
    element.dataset.runtimeInstance = instanceId
    element.setAttribute('sandbox', 'allow-scripts')
    element.referrerPolicy = 'no-referrer'
    element.srcdoc = frameDocument(kind)
    element.onload = () => {
      // A second load means the document was replaced, so it is no longer ours to trust.
      if (this.loaded) return this.fail()
      this.loaded = true
      window.clearTimeout(this.timer)
      if (this.active) this.post(this.active.tracked.request)
    }
    window.addEventListener('message', this.receive)
    document.body.append(element)
  }

  /** Starts one request. `onMessage` gets its messages in order, and the last has `terminal` set. */
  send(request: RequestMessage, onMessage: (message: FrameMessage, terminal: boolean) => void) {
    if (!this.usable || this.active) throw new Error('This frame is busy or finished.')
    this.active = { tracked: trackRequest(this.kind, request), onMessage }
    if (this.loaded) this.post(request)
    else this.timer = window.setTimeout(() => this.fail(), request.t === 'warmup' ? WARMUP_LOAD_MS : request.request.limits.startupMs)
  }

  sendInput(value: string) {
    if (!this.active?.tracked.waitingForInput) return
    this.active.tracked.inputSent()
    this.post({ v: 1, t: 'stdin', id: this.active.tracked.request.id, value })
  }

  /** Ends the current request. Its terminal message follows within 250 ms, and the frame is finished. */
  stop() {
    const { active } = this
    if (!active || !this.usable) return
    this.usable = false
    const force = () => { if (this.active === active) this.settle(active.tracked.end({ type: 'stopped' })) }
    if (!this.loaded) return force()
    this.post({ v: 1, t: 'stop', id: active.tracked.request.id })
    window.clearTimeout(this.timer)
    this.timer = window.setTimeout(force, STOP_FALLBACK_MS)
  }

  /** Removes the frame now. A request still running gets its stopped message first. */
  dispose() {
    const { active } = this
    this.remove()
    if (active) this.settle(active.tracked.end({ type: 'stopped' }))
  }

  private receive = (event: MessageEvent) => {
    if (!this.element.contentWindow || event.source !== this.element.contentWindow || event.origin !== 'null') return
    const message = validateFrameMessage(event.data, this.kind)
    const result = message && this.active ? this.active.tracked.accept(message) : 'drop'
    if (!message || result === 'drop') {
      this.dropped += 1
    } else if (result === 'terminal') this.settle(message)
    else this.active?.onMessage(message, false)
  }

  private fail() {
    if (this.active) this.settle(this.active.tracked.end({ type: 'error', kind: 'load_failed', message: START_FAILED }))
    else this.remove()
  }

  private settle(message: FrameMessage) {
    const { active } = this
    this.active = undefined
    window.clearTimeout(this.timer)
    if (!this.usable || endsFrame(this.kind, message)) this.remove()
    active?.onMessage(message, true)
  }

  private post(message: HostMessage) {
    // An opaque origin has no address to name here. Only the request itself is sent.
    this.element.contentWindow?.postMessage(message, '*')
  }

  private remove() {
    this.usable = false
    window.clearTimeout(this.timer)
    window.removeEventListener('message', this.receive)
    this.element.remove()
  }
}
