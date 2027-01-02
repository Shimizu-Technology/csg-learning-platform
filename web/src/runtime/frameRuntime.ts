// Runs inside the opaque frame's document, between the host page and the language worker.
// Learner code never runs here: it runs in the worker, which this code starts, times and ends.
import { type FrameKind, type FrameMessage, validateFrameMessage, validateHostMessage } from '@shimizu/hafa-runtime/frame-protocol'
import { createExecutionTimer } from '@shimizu/hafa-runtime/limits'
import { endsFrame, type RequestMessage, START_FAILED, type TrackedRequest, trackRequest } from './requestLifecycle'

/** The frame's own assets for its language. Nothing the host sends can change them. */
export interface FrameAssets { indexURL?: string; wasmUrl?: string }

export interface FrameWorker { postMessage(message: unknown): void; terminate(): void }

interface FrameRuntimeOptions {
  kind: FrameKind
  assets: FrameAssets
  openWorker(onMessage: (data: unknown) => void, onError: () => void): Promise<FrameWorker>
  post(message: FrameMessage): void
}

const WARMUP_MS = { python: 120_000, 'ruby-check': 30_000, 'ruby-run': 30_000, javascript: 30_000 }
/** A Ruby check starts a new VM after its limit has begun, so its budget includes that start. */
const RUBY_START_MS = 4_000

function budgets(kind: FrameKind, message: RequestMessage) {
  if (message.t === 'warmup') return { startupMs: WARMUP_MS[kind], executionMs: WARMUP_MS[kind] }
  const { startupMs, executionMs } = message.request.limits
  // A check runs the program and then the check, and each gets the full limit.
  return { startupMs, executionMs: message.t === 'check' ? executionMs * 2 + (kind === 'ruby-check' ? RUBY_START_MS : 0) : executionMs }
}

/** A host never supplies assets. Drop the field so the frame's own are the only ones in use. */
function withoutAssets(data: unknown) {
  const request = (data as { request?: unknown } | null)?.request
  if (!request || typeof request !== 'object' || !('assets' in request)) return data
  return { ...data as object, request: Object.fromEntries(Object.entries(request).filter(([key]) => key !== 'assets')) }
}

export function createFrameRuntime({ kind, assets, openWorker, post }: FrameRuntimeOptions) {
  let worker: FrameWorker | undefined
  let active: { tracked: TrackedRequest; timer: ReturnType<typeof createExecutionTimer> } | undefined
  let disposed = false
  let dropped = 0

  function dispose() {
    disposed = true
    active?.timer.stop()
    active = undefined
    worker?.terminate()
    worker = undefined
  }

  /** Every request leaves through here, once. */
  function finish(message: FrameMessage) {
    active?.timer.stop()
    active = undefined
    if (endsFrame(kind, message)) dispose()
    post(message)
  }

  /** Ends the worker at once, whatever it is doing. The frame can't be used again. */
  function stop({ tracked }: { tracked: TrackedRequest }) {
    dispose()
    post(tracked.end({ type: 'stopped' }))
  }

  function fromWorker(data: unknown) {
    if (!active) return
    const { tracked, timer } = active
    const { request } = tracked
    if (request.t === 'check' && isCheckStart(data, request.id)) return timer.startExecution(true)
    const message = validateFrameMessage(data, kind)
    const result = message ? tracked.accept(message) : 'drop'
    if (!message || result === 'drop') {
      dropped += 1
      return
    }
    if (result === 'terminal') {
      return finish(message.t === 'check_result' && request.t === 'check'
        ? { ...message, stdout: message.stdout.slice(0, request.request.limits.outputChars) }
        : message)
    }
    if (message.t === 'event') {
      if (message.event.type === 'started') timer.startExecution(true)
      if (message.event.type === 'input_request') timer.pauseForInput()
    }
    // The worker limits its own output. This holds even if the program takes the worker over.
    if (request.t === 'run' && tracked.printedChars > request.request.limits.outputChars) return finish(tracked.end({ type: 'output_limit' }))
    post(message)
  }

  async function start(message: RequestMessage) {
    const tracked = trackRequest(kind, message)
    const { startupMs, executionMs } = budgets(kind, message)
    const timer = createExecutionTimer({
      startupTimeoutMs: startupMs,
      executionTimeoutMs: executionMs,
      onStartupTimeout: () => finish(tracked.end({ type: 'startup_timeout', limitMs: startupMs })),
      onExecutionTimeout: () => finish(tracked.end({ type: 'execution_timeout', limitMs: message.t === 'run' ? message.request.limits.executionMs : executionMs })),
    })
    const current = active = { tracked, timer }
    timer.startStartup()
    const fail = () => {
      if (!active) {
        // It failed between requests. The next one starts a new worker.
        worker?.terminate()
        worker = undefined
        return
      }
      finish(active.tracked.end(active.tracked.started
        ? { type: 'error', kind: 'internal', message: 'The code runner stopped unexpectedly. Try again.' }
        : { type: 'error', kind: 'load_failed', message: START_FAILED }))
    }
    try {
      if (!worker) {
        const opened = await openWorker(fromWorker, fail)
        // Stopped or timed out while the worker was downloading.
        if (active !== current) return opened.terminate()
        worker = opened
      }
      worker.postMessage(message.t === 'warmup' ? { ...message, assets } : { ...message, request: { ...message.request, assets } })
    } catch {
      if (active === current) fail()
    }
  }

  return {
    get dropped() { return dropped },
    dispose,
    receive(data: unknown) {
      if (disposed) return
      const message = validateHostMessage(withoutAssets(data), kind)
      if (!message) {
        dropped += 1
      } else if (message.t === 'stop') {
        if (active?.tracked.request.id === message.id) stop(active)
      } else if (message.t === 'stdin') {
        if (active?.tracked.request.id !== message.id || !active.tracked.waitingForInput) return
        active.tracked.inputSent()
        active.timer.resumeAfterInput()
        worker?.postMessage(message)
      } else if (!active) void start(message)
    },
  }
}

/** The worker's note that its runtime has loaded and a check is starting. It stays in the frame. */
function isCheckStart(data: unknown, id: string) {
  const note = data as { t?: unknown; id?: unknown } | null
  return note?.t === 'check_started' && note.id === id
}
