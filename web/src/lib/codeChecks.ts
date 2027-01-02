import { runPythonSequence } from '../python/pythonRunner'
import { CODE_RUNNER_TIMEOUT_MS, type CodeRunnerCheck, type CodeRunnerLanguage } from './codeRunner'

/**
 * Automated code checks, run in this browser's code runner worker (never on the server).
 *
 * Each check uses fresh globals in Python, or a fresh VM for Ruby and JS. The worker
 * is shared, so runs queue one at a time; a check that runs too long has its worker replaced,
 * and the remaining checks continue on the new one. When the code itself never finishes, every
 * remaining check fails with the same timeout instead of waiting again.
 */
export interface CodeCheckResult {
  id: string
  name: string
  checkError?: boolean
  skipped?: boolean
  traceback?: string
  passed: boolean
  timedOut: boolean
  error: string | null
  stdout: string
  durationMs: number
}

export interface CodeChecksRun {
  passed: number
  failed: number
  total: number
  timedOut: boolean
  results: CodeCheckResult[]
}

export interface RunChecksRequest {
  type: 'run_checks'
  id: string
  language: CodeRunnerLanguage
  code: string
  checks: CodeRunnerCheck[]
  /** The index of checks[0] in the whole run, so results line up after a worker restart. */
  startIndex: number
  timeoutMs: number
}

export type CodeChecksWorkerMessage =
  | { id: string; type: 'checks_started' }
  | { id: string; type: 'check_phase'; index: number; phase: 'student' | 'check' }
  | { id: string; type: 'check_result'; index: number; result: CodeCheckResult }
  | { id: string; type: 'checks_done' }

export interface RunCodeChecksOptions {
  language: CodeRunnerLanguage
  code: string
  checks: CodeRunnerCheck[]
  timeoutMs?: number
  signal?: AbortSignal
  filename?: string
  isolated?: boolean
  onStatus?: (status: string) => void
}

/** Loading the Ruby or JavaScript runtime the first time can take a while on a slow connection. */
const STARTUP_TIMEOUT_MS = 30_000
/** A fresh Ruby VM per check takes a moment to boot before the time limit applies. */
const PHASE_GRACE_MS = 1_000

let worker: Worker | null = null
let queue: Promise<unknown> = Promise.resolve()

function sharedWorker() {
  worker ??= new Worker(new URL('../components/shared/codeRunner.worker.ts', import.meta.url), { type: 'module' })
  return worker
}

function replaceWorker() {
  worker?.terminate()
  worker = null
}

export function summarizeCodeChecks(results: CodeCheckResult[]): CodeChecksRun {
  const passed = results.filter((result) => result.passed).length
  return {
    passed,
    failed: results.filter(result => !result.passed && !result.skipped).length,
    total: results.length,
    timedOut: results.some((result) => result.timedOut),
    results,
  }
}

// A DOMException (say, a message that can't be cloned) carries a message without being an Error.
const errorText = (error: unknown, fallback: string) => {
  const message = error && typeof error === 'object' ? (error as { message?: unknown }).message : null
  return typeof message === 'string' && message ? message : fallback
}

/** Every check failed with `reason`, without running. */
export function failedCodeChecks(checks: CodeRunnerCheck[], reason: string, timedOut = false): CodeChecksRun {
  return summarizeCodeChecks(checks.map((check) => ({ id: check.id, name: check.name, passed: false, timedOut, error: reason, stdout: '', durationMs: 0 })))
}

/** Runs `checks` against `code`. Never rejects: a broken runner fails the checks with its error. */
export function runCodeChecks(options: RunCodeChecksOptions): Promise<CodeChecksRun> {
  if (options.language === 'python') return pythonChecks(options)
  const { language, code, checks, timeoutMs = CODE_RUNNER_TIMEOUT_MS, signal } = options
  if (signal?.aborted) return Promise.resolve(failedCodeChecks(checks, 'Cancelled.'))
  const run = queue
    .then(() => runQueued(language, code, checks, timeoutMs, signal))
    .catch((error: unknown) => {
      replaceWorker()
      return failedCodeChecks(checks, errorText(error, 'The code runner failed.'))
    })
  queue = run
  return run
}

async function pythonChecks({ code, checks, filename, signal, timeoutMs, onStatus, isolated = false }: RunCodeChecksOptions) {
  const results: CodeCheckResult[] = []
  const runs = await runPythonSequence({ code, filename, signal, timeoutMs, onStatus }, checks.map(check => check.code), isolated)
  for (const { stdout, stderr, durationMs, timedOut, stopChecks, skipped, checkError, traceback } of runs) {
    if (signal?.aborted) return failedCodeChecks(checks, 'Cancelled.')
    const { id, name } = checks[results.length]
    results.push({ id, name, skipped, checkError, traceback: stopChecks ? stderr : traceback, passed: !skipped && !stderr, error: stderr || null, stdout, durationMs, timedOut })
    if (stopChecks) {
      results.push(...failedCodeChecks(checks.slice(results.length), stderr, timedOut).results)
      break
    }
  }
  return summarizeCodeChecks(results)
}

async function runQueued(language: CodeRunnerLanguage, code: string, checks: CodeRunnerCheck[], timeoutMs: number, signal?: AbortSignal): Promise<CodeChecksRun> {
  const results: CodeCheckResult[] = []
  while (results.length < checks.length) {
    if (signal?.aborted) {
      for (const check of checks.slice(results.length)) {
        results.push({ id: check.id, name: check.name, passed: false, timedOut: false, error: 'Cancelled.', stdout: '', durationMs: 0 })
      }
      break
    }
    const outcome = await runOnWorker(language, code, checks, results.length, timeoutMs, signal)
    results.push(...outcome.results)
    const stop = outcome.stop ?? (outcome.results.length ? null : { reason: 'The code runner stopped before running the checks.', timedOut: false })
    if (stop) {
      const { reason, timedOut } = stop
      for (const check of checks.slice(results.length)) {
        results.push({ id: check.id, name: check.name, passed: false, timedOut, error: reason, stdout: '', durationMs: 0 })
      }
    }
  }
  return summarizeCodeChecks(results)
}

interface WorkerOutcome {
  results: CodeCheckResult[]
  /** Set when the remaining checks can't run: they all fail with this reason. */
  stop?: { reason: string; timedOut: boolean }
}

function runOnWorker(
  language: CodeRunnerLanguage,
  code: string,
  checks: CodeRunnerCheck[],
  startIndex: number,
  timeoutMs: number,
  signal?: AbortSignal,
): Promise<WorkerOutcome> {
  return new Promise((resolve) => {
    if (signal?.aborted) {
      resolve({ results: [], stop: { reason: 'Cancelled.', timedOut: false } })
      return
    }
    let runner: Worker
    try {
      runner = sharedWorker()
    } catch (error: unknown) {
      replaceWorker()
      resolve({ results: [], stop: { reason: errorText(error, 'The code runner failed to start.'), timedOut: false } })
      return
    }
    const id = crypto.randomUUID()
    const results: CodeCheckResult[] = []
    let timer: number | undefined
    let settled = false
    let phase: { index: number; phase: 'student' | 'check'; startedAt: number } | null = null

    const finish = (outcome: WorkerOutcome) => {
      if (settled) return
      settled = true
      window.clearTimeout(timer)
      runner.removeEventListener('message', onMessage)
      runner.removeEventListener('error', onError)
      signal?.removeEventListener('abort', onAbort)
      resolve(outcome)
    }
    const onAbort = () => {
      replaceWorker()
      finish({ results, stop: { reason: 'Cancelled.', timedOut: false } })
    }
    const arm = (ms: number, onTimeout: () => void) => {
      window.clearTimeout(timer)
      timer = window.setTimeout(onTimeout, ms)
    }
    const startupFailed = () => {
      replaceWorker()
      finish({ results, stop: { reason: 'The code runner did not start in time. Check your connection and run the checks again.', timedOut: true } })
    }
    const timedOut = () => {
      replaceWorker()
      const index = phase?.index ?? startIndex + results.length
      const check = checks[index]
      const message = `Stopped after ${timeoutMs}ms. The code may be running forever.`
      if (check) {
        results.push({
          id: check.id, name: check.name, passed: false, timedOut: true, error: message, stdout: '',
          durationMs: Math.round(performance.now() - (phase?.startedAt ?? performance.now())),
        })
      }
      // The code itself never finished, so it won't for the next check either.
      finish(phase?.phase === 'student' ? { results, stop: { reason: message, timedOut: true } } : { results })
    }
    function onMessage(event: MessageEvent<CodeChecksWorkerMessage>) {
      const message = event.data
      if (!message || message.id !== id) return
      if (message.type === 'check_phase') {
        if (phase?.index !== message.index) phase = { index: message.index, phase: message.phase, startedAt: performance.now() }
        else phase = { ...phase, phase: message.phase }
        arm(timeoutMs + PHASE_GRACE_MS, timedOut)
      } else if (message.type === 'check_result') {
        results.push(message.result)
        phase = null
        // The next check boots a fresh VM before its first phase message.
        arm(STARTUP_TIMEOUT_MS, timedOut)
      } else if (message.type === 'checks_done') {
        finish({ results })
      }
    }
    function onError(event: ErrorEvent) {
      replaceWorker()
      finish({ results, stop: { reason: event.message || 'The code runner failed to start.', timedOut: false } })
    }

    runner.addEventListener('message', onMessage)
    runner.addEventListener('error', onError)
    signal?.addEventListener('abort', onAbort, { once: true })
    arm(STARTUP_TIMEOUT_MS, startupFailed)
    const request: RunChecksRequest = {
      type: 'run_checks', id, language, code, checks: checks.slice(startIndex), startIndex, timeoutMs,
    }
    try {
      runner.postMessage(request)
    } catch (error: unknown) {
      replaceWorker()
      finish({ results, stop: { reason: errorText(error, 'The code runner failed to start.'), timedOut: false } })
    }
  })
}

/** "3 of 3 checks passed" or "1 of 3 checks failed". */
export function codeChecksSummary(run: Pick<CodeChecksRun, 'passed' | 'failed' | 'total'>, count: 'passed' | 'failed' = 'failed'): string {
  const noun = run.total === 1 ? 'check' : 'checks'
  const skipped = run.total - run.passed - run.failed
  if (skipped) return `${run.passed} of ${run.total} ${noun} passed · ${skipped} not run`
  return run.failed === 0 || count === 'passed' ? `${run.passed} of ${run.total} ${noun} passed` : `${run.failed} of ${run.total} ${noun} failed`
}
