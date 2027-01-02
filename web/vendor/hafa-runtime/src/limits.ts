import type { RunEvent, RunLimits } from './protocol.ts'

const FLUSH_INTERVAL_MS = 50
const EVENT_CHARS = 16_384

type Stream = 'stdout' | 'stderr'

/** Thrown into the program once it has printed its limit, so a runaway loop ends. */
export class OutputLimitError extends Error {
  constructor() {
    super('Output limit reached.')
    this.name = 'OutputLimitError'
  }
}

/** Collects a run's output in the worker and sends it on in batches, up to the host's limit. */
export function createRunOutput(id: string, post: (event: RunEvent) => void, { outputChars }: Pick<RunLimits, 'outputChars'>) {
  const captured: Record<Stream, string> = { stdout: '', stderr: '' }
  let pending: { stream: Stream; text: string }[] = []
  let pendingChars = 0
  let remaining = outputChars
  let limited = false
  let lastFlushAt = performance.now()

  const flush = () => {
    const batches = pending
    pending = []
    pendingChars = 0
    lastFlushAt = performance.now()
    for (const { stream, text } of batches) {
      for (let at = 0; at < text.length; at += EVENT_CHARS) post({ type: 'output', id, stream, text: text.slice(at, at + EVENT_CHARS) })
    }
  }

  return {
    flush,
    write(stream: Stream, text: string) {
      if (!text) return
      const kept = text.slice(0, remaining)
      remaining -= kept.length
      captured[stream] += kept
      const last = pending.at(-1)
      if (last?.stream === stream) last.text += kept
      else if (kept) pending.push({ stream, text: kept })
      pendingChars += kept.length
      if (pendingChars >= EVENT_CHARS || performance.now() - lastFlushAt >= FLUSH_INTERVAL_MS) flush()
      if (kept.length === text.length) return
      limited = true
      throw new OutputLimitError()
    },
    get limited() { return limited },
    get stdout() { return captured.stdout },
    get stderr() { return captured.stderr },
  }
}

export type RunOutput = ReturnType<typeof createRunOutput>

export interface ExecutionTimerOptions {
  startupTimeoutMs: number
  executionTimeoutMs: number
  onStartupTimeout: () => void
  onExecutionTimeout: () => void
  now?: () => number
  setTimer?: (callback: () => void, delayMs: number) => ReturnType<typeof setTimeout>
  clearTimer?: (handle: ReturnType<typeof setTimeout>) => void
}

/**
 * Headless startup + execution timeout controller extracted from Hafa Code's RunnerPanel.
 * Pauses the execution budget while waiting for interactive input and resumes the remaining
 * budget once input arrives, so waiting on a prompt never triggers a false timeout while an
 * infinite loop after input still times out.
 */
export function createExecutionTimer(options: ExecutionTimerOptions) {
  const now = options.now ?? (() => performance.now())
  const setTimer = options.setTimer ?? ((cb, ms) => setTimeout(cb, ms))
  const clearTimer = options.clearTimer ?? ((handle) => clearTimeout(handle))

  let handle: ReturnType<typeof setTimeout> | null = null
  let phase: 'idle' | 'startup' | 'executing' | 'input' = 'idle'
  let remainingMs = options.executionTimeoutMs
  let sliceStartedAt: number | null = null
  let pausedCount = 0
  let totalPausedMs = 0
  let pauseStartedAt: number | null = null

  const clear = () => {
    if (handle !== null) {
      clearTimer(handle)
      handle = null
    }
  }

  const armExecution = (budgetMs: number) => {
    clear()
    const effectiveMs = Math.max(1, Math.round(budgetMs))
    remainingMs = effectiveMs
    sliceStartedAt = now()
    phase = 'executing'
    handle = setTimer(() => {
      handle = null
      phase = 'idle'
      options.onExecutionTimeout()
    }, effectiveMs)
  }

  return {
    startStartup() {
      clear()
      remainingMs = options.executionTimeoutMs
      sliceStartedAt = null
      pauseStartedAt = null
      phase = 'startup'
      handle = setTimer(() => {
        handle = null
        phase = 'idle'
        options.onStartupTimeout()
      }, options.startupTimeoutMs)
    },
    startExecution(resetBudget = false) {
      armExecution(resetBudget ? options.executionTimeoutMs : remainingMs)
    },
    pauseForInput() {
      if (phase !== 'executing') return
      clear()
      if (sliceStartedAt !== null) {
        remainingMs = Math.max(1, remainingMs - (now() - sliceStartedAt))
        sliceStartedAt = null
      }
      pauseStartedAt = now()
      pausedCount += 1
      phase = 'input'
    },
    resumeAfterInput() {
      if (phase !== 'input') return
      if (pauseStartedAt !== null) {
        totalPausedMs += now() - pauseStartedAt
        pauseStartedAt = null
      }
      armExecution(remainingMs)
    },
    stop() {
      clear()
      if (pauseStartedAt !== null) {
        totalPausedMs += now() - pauseStartedAt
        pauseStartedAt = null
      }
      sliceStartedAt = null
      phase = 'idle'
    },
    getState() {
      return {
        phase,
        remainingMs: Math.round(remainingMs),
        pausedCount,
        totalPausedMs: Math.round(totalPausedMs),
      }
    },
  }
}
