import { PythonFrame, type Reply } from './pythonFrame'

export const PYTHON_LOADING = 'Loading Python (first time only, about 6 MB)…'
export const PYTHON_TIMEOUT_MS = 5000

export interface PythonRequest {
  warmup?: boolean
  id: string
  code: string
  filename: string
  check?: string
}

interface Options {
  code: string
  filename?: string
  check?: string
  signal?: AbortSignal
  onStatus?: (status: string) => void
  timeoutMs?: number
}

interface Result {
  skipped?: boolean
  checkError?: boolean
  traceback?: string
  stdout: string
  stderr: string
  durationMs: number
  timedOut: boolean
  stopChecks: boolean
}

const RETRY = 'Python could not start. Check your connection and try again.'
let worker: PythonFrame | undefined
let queue = Promise.resolve()
let warming: Promise<void> | undefined

/** Start only the interpreter. Preloading must never execute the learner’s draft. */
export function warmPython(): Promise<void> | undefined {
  if (warming) return warming
  if (worker) return
  warming = queue.then(() => execute({ code: '', warmup: true })).then(() => {
    // A failed preload has already discarded its worker. Run can retry normally.
    warming = undefined
  })
  queue = warming
  return warming
}

function dispose() {
  worker?.terminate()
  worker = undefined
}

// Hold the queue for the whole submission. Only learner requests can reuse a
// previous frame. Staff work gets a fresh interpreter, even for identical text.
export function runPythonSequence(options: Options, checks: (string | undefined)[], isolated: boolean) {
  options.onStatus?.(warming ? PYTHON_LOADING : 'Waiting for Python…')
  const sequence = queue.then(async () => {
    const results: Result[] = []
    if (isolated) dispose()
    try {
      for (const check of checks) {
        const result = await execute({ ...options, check })
        results.push(result)
        if (result.stopChecks || options.signal?.aborted) break
      }
      return results
    } finally {
      if (isolated) dispose()
    }
  })
  queue = sequence.then(() => undefined, () => undefined)
  return sequence
}

export async function runPython(options: Options, isolated = false): Promise<Result> {
  return (await runPythonSequence(options, [options.check], isolated))[0]
}

function execute({ code, filename = 'main.py', check, signal, onStatus, timeoutMs = PYTHON_TIMEOUT_MS, warmup }: Options & { warmup?: boolean }): Promise<Result> {
  return new Promise(resolve => {
    const id = crypto.randomUUID()
    let timer: number
    let started: number | undefined
    let checking = false
    let finished = false
    function finish(stderr: string, stdout = '', reset = false, timedOut = false, details?: Pick<Result, 'skipped' | 'traceback' | 'checkError'>) {
      if (finished) return
      finished = true
      window.clearTimeout(timer)
      signal?.removeEventListener('abort', cancel)
      if (worker) {
        worker.onmessage = worker.onerror = null
        if (reset) dispose()
      }
      resolve({ checkError: details?.checkError, skipped: details?.skipped, traceback: details?.traceback, stdout, stderr, durationMs: started === undefined ? 0 : Math.round(performance.now() - started),
        timedOut, stopChecks: reset && !(checking && timedOut) })
    }
    const cancel = () => finish('Execution stopped.', '', true)
    const fail = () => finish(RETRY, '', true)
    if (signal?.aborted) return finish('Cancelled.')
    try {
      onStatus?.(worker ? 'Running Python…' : PYTHON_LOADING)
      worker ??= new PythonFrame()
      signal?.addEventListener('abort', cancel, { once: true })
      // Allow a cold download on slow 4G. Only started begins the execution budget.
      timer = window.setTimeout(fail, 120_000)
      worker.onerror = fail
      worker.onmessage = ({ data }: MessageEvent<Reply>) => {
        if (data?.id !== id) return
        if (data.type === 'failed') return fail()
        if (data.type === 'result') return finish(data.stderr, data.stdout, false, false, data)
        if (data.type === 'started' || data.type === 'checking') {
          if (data.type === 'started' ? started !== undefined : started === undefined || checking || check === undefined) return
          checking = data.type === 'checking'
          started ??= performance.now()
          onStatus?.(checking ? 'Running checks…' : 'Running Python…')
          window.clearTimeout(timer)
          timer = window.setTimeout(() => finish(`Your code ran too long and was stopped after ${timeoutMs / 1000} seconds. Check your loop.`, '', true, true), timeoutMs)
        }
      }
      worker.postMessage({ id, code, filename, check, warmup } satisfies PythonRequest)
    } catch {
      fail()
    }
  })
}
