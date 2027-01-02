import type { FrameKind, FrameMessage, HostMessage } from '@shimizu/hafa-runtime/frame-protocol'
import type { RunEvent } from '@shimizu/hafa-runtime/protocol'

/** A request that ends with exactly one terminal message. */
export type RequestMessage = Extract<HostMessage, { t: 'warmup' | 'run' | 'check' }>

export const START_FAILED = "The code runner didn't start. Check your connection and try again."
export const STOPPED = 'Stopped.'

type EndReason =
  | { type: 'stopped' }
  | { type: 'error'; kind: 'load_failed' | 'validation' | 'internal'; message: string }
  | { type: 'startup_timeout' | 'execution_timeout'; limitMs: number }
  | { type: 'output_limit' }

/**
 * Follows one request from its start to its single terminal message. The frame uses it on what
 * its worker sends, and the host page uses it again on what the frame sends.
 */
export function trackRequest(kind: FrameKind, request: RequestMessage) {
  const { id } = request
  const printed = { stdout: '', stderr: '' }
  let startedAt: number | undefined
  let waitingForInput = false
  let ended = false

  function acceptEvent(event: RunEvent): 'relay' | 'terminal' | 'drop' {
    // A warm-up has no output. All it can report is that the runtime didn't load.
    if (request.t === 'warmup') return event.type === 'error' ? 'terminal' : 'drop'
    if (request.t !== 'run') return 'drop'
    switch (event.type) {
      case 'started':
        if (startedAt !== undefined) return 'drop'
        startedAt = performance.now()
        return 'relay'
      case 'output':
        if (startedAt === undefined) return 'drop'
        printed[event.stream] += event.text
        return 'relay'
      case 'input_request':
        if (startedAt === undefined || waitingForInput) return 'drop'
        waitingForInput = true
        return 'relay'
      default:
        return 'terminal'
    }
  }

  return {
    request,
    get started() { return startedAt !== undefined },
    get waitingForInput() { return waitingForInput },
    get printedChars() { return printed.stdout.length + printed.stderr.length },
    inputSent() { waitingForInput = false },

    /** What to do with a validated message. After a terminal message, everything is dropped. */
    accept(message: FrameMessage): 'relay' | 'terminal' | 'drop' {
      if (ended || message.id !== id) return 'drop'
      let result: 'relay' | 'terminal' | 'drop'
      if (message.t === 'ready') result = request.t === 'warmup' ? 'terminal' : 'drop'
      else if (message.t === 'check_result') {
        result = request.t === 'check' && kind !== 'ruby-run' && message.checkId === request.checkId ? 'terminal' : 'drop'
      } else result = acceptEvent(message.event)
      if (result === 'terminal') ended = true
      return result
    },

    /** The terminal message for a request that ends without the program's own result. */
    end(reason: EndReason): FrameMessage {
      ended = true
      if (request.t === 'check') {
        const verdict = reason.type === 'stopped' ? { status: 'not_run' as const, message: STOPPED }
          : reason.type === 'execution_timeout' ? { status: 'timeout' as const, message: 'This check ran too long and was stopped.' }
            : { status: 'error' as const, message: reason.type === 'error' ? reason.message : START_FAILED }
        return { v: 1, t: 'check_result', id, checkId: request.checkId, verdict, stdout: '' }
      }
      let event: RunEvent
      if (reason.type === 'error') event = { type: 'error', id, kind: reason.kind, message: reason.message }
      else if (reason.type === 'stopped' || reason.type === 'output_limit') {
        event = {
          type: 'finished', id, outcome: reason.type, exitCode: 1, ...printed,
          durationMs: startedAt === undefined ? 0 : Math.round(performance.now() - startedAt),
        }
      } else event = { type: 'timeout', id, phase: reason.type === 'startup_timeout' ? 'startup' : 'execution', limitMs: reason.limitMs }
      return { v: 1, t: 'event', id, event }
    },
  }
}

export type TrackedRequest = ReturnType<typeof trackRequest>

/**
 * Whether a frame is finished after this terminal message. Both sides use this rule: the frame
 * shuts itself down, and the host makes a new one for the next request.
 */
export function endsFrame(kind: FrameKind, message: FrameMessage): boolean {
  if (message.t === 'ready') return false
  if (kind === 'ruby-run') return true
  if (message.t === 'check_result') return message.verdict.status === 'timeout' || message.verdict.status === 'error'
  const { event } = message
  if (event.type === 'finished') return event.outcome === 'stopped' || event.outcome === 'output_limit'
  return event.type === 'timeout' || (event.type === 'error' && (event.kind === 'load_failed' || event.kind === 'internal'))
}
