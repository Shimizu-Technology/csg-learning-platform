export const PYTHON_TIMEOUT_MS = 5000

export interface PythonRequest {
  id: string
  code: string
  filename: string
  check?: string
}

type Reply = { id: string } & (
  | { type: 'started' | 'checking' | 'failed' }
  | { type: 'result'; stdout: string; stderr: string; skipped?: boolean; traceback?: string }
)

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
  traceback?: string
  stdout: string
  stderr: string
  durationMs: number
  timedOut: boolean
  stopChecks: boolean
}

const RETRY = 'Python could not start. Check your connection and try again.'
let worker: Worker | undefined
let queue = Promise.resolve()

// All editors, staff review and automated checks on this page share one interpreter.
export function runPython(options: Options): Promise<Result> {
  options.onStatus?.('Waiting for Python…')
  const result = queue.then(() => execute(options))
  queue = result.then(() => undefined, () => undefined)
  return result
}

function execute({ code, filename = 'main.py', check, signal, onStatus, timeoutMs = PYTHON_TIMEOUT_MS }: Options): Promise<Result> {
  return new Promise(resolve => {
    const id = crypto.randomUUID()
    let timer: number
    let started: number | undefined
    let checking = false
    function finish(stderr: string, stdout = '', reset = false, timedOut = false, details?: Pick<Result, 'skipped' | 'traceback'>) {
      window.clearTimeout(timer)
      signal?.removeEventListener('abort', cancel)
      if (worker) {
        worker.onmessage = worker.onerror = worker.onmessageerror = null
        if (reset) {
          worker.terminate()
          worker = undefined
        }
      }
      resolve({ skipped: details?.skipped, traceback: details?.traceback, stdout, stderr, durationMs: started === undefined ? 0 : Math.round(performance.now() - started),
        timedOut, stopChecks: reset && !(checking && timedOut) })
    }
    const cancel = () => finish('Execution stopped.', '', true)
    const fail = () => finish(RETRY, '', true)
    if (signal?.aborted) return finish('Cancelled.')
    try {
      onStatus?.(worker ? 'Running Python…' : 'Loading Python… (first run only)')
      worker ??= new Worker(new URL('./pythonRunner.worker.ts', import.meta.url), { type: 'module' })
      signal?.addEventListener('abort', cancel, { once: true })
      // Allow a cold download on slow 4G. Only started begins the execution budget.
      timer = window.setTimeout(fail, 120_000)
      worker.onerror = worker.onmessageerror = fail
      worker.onmessage = ({ data }: MessageEvent<Reply>) => {
        if (data?.id !== id) return
        if (data.type === 'failed') return fail()
        if (data.type === 'result') return finish(data.stderr, data.stdout, false, false, data)
        if (data.type === 'started' || data.type === 'checking') {
          checking = data.type === 'checking'
          started ??= performance.now()
          onStatus?.(checking ? 'Running checks…' : 'Running Python…')
          window.clearTimeout(timer)
          timer = window.setTimeout(() => finish(`Your code ran too long and was stopped after ${timeoutMs / 1000} seconds. Check your loop.`, '', true, true), timeoutMs)
        }
      }
      worker.postMessage({ id, code, filename, check } satisfies PythonRequest)
    } catch {
      fail()
    }
  })
}
