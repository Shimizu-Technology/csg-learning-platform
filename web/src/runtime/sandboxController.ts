import { type FrameKind, type FrameMessage, validateHostMessage } from '@shimizu/hafa-runtime/frame-protocol'
import type { CheckVerdict, RunEvent, RunRequest, RuntimeLanguage } from '@shimizu/hafa-runtime/protocol'
import { type RequestMessage, trackRequest } from './requestLifecycle'
import { SandboxFrame } from './sandboxFrame'

export type SandboxRunRequest = Omit<RunRequest, 'assets'>

export interface SandboxController {
  run(request: SandboxRunRequest, on: (event: RunEvent) => void): { stop(): void; sendInput(value: string): void }
  check(request: SandboxRunRequest, check: { code: string; readsError: boolean }, checkId: string): Promise<{ verdict: CheckVerdict; stdout: string }>
  dispose(): void
}

interface SandboxOptions { language: RuntimeLanguage; instanceId: string; purpose: 'learner' | 'staff' }

export const STAFF_INPUT_MESSAGE = "Typed input isn't available in staff views."
const INVALID_REQUEST = "This program can't be run here."

/**
 * The only place a frame kind is chosen. `ruby-run`, the one kind that allows 'unsafe-eval', is
 * for a learner's own Run. Checks and everything on a staff page use the strict kinds.
 */
function frameKind(language: RuntimeLanguage, purpose: SandboxOptions['purpose'], t: 'run' | 'check'): FrameKind {
  if (language !== 'ruby') return language
  return t === 'run' && purpose === 'learner' ? 'ruby-run' : 'ruby-check'
}

interface Job {
  request: Exclude<RequestMessage, { t: 'warmup' }>
  kind: FrameKind
  deliver(message: FrameMessage): void
  frame?: SandboxFrame
}

/**
 * Runs and checks programs for one exercise instance: one lesson exercise, one submission under
 * review or one preview. Requests run one at a time, in order, and each ends exactly once. Nothing
 * is shared between controllers, so make a new one for each staff submission.
 *
 * `dispose` stops everything and is final. It is also how to stop a check.
 */
export function createSandboxController({ language, instanceId, purpose }: SandboxOptions): SandboxController {
  const queue: Job[] = []
  let current: Job | undefined
  let disposed = false
  /** The frame kept for the next request. On a staff page, only for more checks of the same program. */
  let kept: { frame: SandboxFrame; program: string } | undefined

  const programOf = ({ request }: Job) => JSON.stringify([request.request.entryPath, request.request.files])
  const end = (job: Job, reason: Parameters<ReturnType<typeof trackRequest>['end']>[0]) =>
    job.deliver(trackRequest(job.kind, job.request).end(reason))

  function dropKept() {
    kept?.frame.dispose()
    kept = undefined
  }

  function frameFor(job: Job) {
    if (job.kind === 'ruby-run') return new SandboxFrame(job.kind, instanceId)
    const reusable = kept?.frame.usable
      && (purpose === 'learner' || (job.request.t === 'check' && kept.program === programOf(job)))
    if (!reusable) dropKept()
    const frame = kept?.frame ?? new SandboxFrame(job.kind, instanceId)
    kept = undefined
    return frame
  }

  function next() {
    if (current || disposed) return
    const job = queue.shift()
    if (!job) return
    if (!validateHostMessage(job.request, job.kind)) {
      end(job, { type: 'error', kind: 'validation', message: INVALID_REQUEST })
      return next()
    }
    current = job
    const frame = job.frame = frameFor(job)
    frame.send(job.request, (message, terminal) => {
      if (terminal) {
        current = undefined
        if (frame.usable && !disposed && (purpose === 'learner' || job.request.t === 'check')) kept = { frame, program: programOf(job) }
        else frame.dispose()
      }
      try {
        job.deliver(message)
      } finally {
        if (terminal) next()
      }
    })
  }

  function add(job: Job) {
    if (disposed) end(job, { type: 'stopped' })
    else {
      queue.push(job)
      next()
    }
    return job
  }

  return {
    run(request, on) {
      const kind = frameKind(language, purpose, 'run')
      // A staff page has no typed input for Ruby, so its interactive Run becomes a one-shot run.
      const noInput = kind === 'ruby-check' && request.mode === 'interactive'
      const sent: SandboxRunRequest = noInput ? { ...request, mode: 'oneshot' } : request
      const job = add({
        kind,
        request: { v: 1, t: 'run', id: request.id, request: sent },
        deliver(message) {
          if (message.t !== 'event') return
          const { event } = message
          on(noInput && event.type === 'finished' && event.outcome === 'needs_input'
            ? { type: 'error', id: event.id, kind: 'input_unsupported', message: STAFF_INPUT_MESSAGE }
            : event)
        },
      })
      return {
        stop() {
          const waiting = queue.indexOf(job)
          if (waiting >= 0) {
            queue.splice(waiting, 1)
            end(job, { type: 'stopped' })
          } else if (job === current) job.frame?.stop()
        },
        sendInput(value) { if (job === current) job.frame?.sendInput(value) },
      }
    },

    check(request, check, checkId) {
      return new Promise(resolve => {
        add({
          kind: frameKind(language, purpose, 'check'),
          request: { v: 1, t: 'check', id: request.id, request, checkId, check },
          deliver(message) { if (message.t === 'check_result') resolve({ verdict: message.verdict, stdout: message.stdout }) },
        })
      })
    },

    dispose() {
      if (disposed) return
      disposed = true
      dropKept()
      current?.frame?.dispose()
      for (const job of queue.splice(0)) end(job, { type: 'stopped' })
    },
  }
}
