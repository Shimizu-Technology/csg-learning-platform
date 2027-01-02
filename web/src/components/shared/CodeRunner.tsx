import { useEffect, useRef, useState } from 'react'
import { ListChecks, Loader2, Play, Square, Terminal } from 'lucide-react'
import { Button } from '../ui/Button'
import { runPython, PYTHON_TIMEOUT_MS } from '../../python/pythonRunner'
import { HAFA_CODE_ORIGIN } from '../../lib/hafaStarterLinks'
import type { CodeRunnerCheck, CodeRunnerLanguage } from '../../lib/codeRunner'
import { useCodeChecks } from '../../lib/useCodeChecks'
import { CodeChecksResults } from './CodeChecksResults'

interface CodeRunnerProps {
  code: string
  language: CodeRunnerLanguage
  filename?: string | null
  timeoutMs: number
  /** The exercise's automated checks: shows Run checks beside Run. */
  checks?: CodeRunnerCheck[]
}

const NO_CHECKS: CodeRunnerCheck[] = []

interface RunResponse {
  id: string
  type: 'result'
  stdout: string
  stderr: string
  durationMs: number
}

interface RunStarted {
  id: string
  type: 'started'
}

type WorkerResponse = RunResponse | RunStarted

interface RunState {
  status: 'idle' | 'running' | 'success' | 'error' | 'timeout'
  stdout: string
  stderr: string
  durationMs: number | null
}

const EMPTY_STATE: RunState = {
  status: 'idle',
  stdout: '',
  stderr: '',
  durationMs: null,
}

export function CodeRunner({ code, language, filename, timeoutMs, checks = NO_CHECKS }: CodeRunnerProps) {
  const [runState, setRunState] = useState<RunState>(EMPTY_STATE)
  const codeChecks = useCodeChecks(language, checks, filename ?? undefined)
  const python = useRef<AbortController | null>(null)
  const [status, setStatus] = useState('')
  const checksAreCurrent = codeChecks.ranCode === code
  const workerRef = useRef<Worker | null>(null)
  const timeoutRef = useRef<number | null>(null)
  const runIdRef = useRef<string | null>(null)

  const stopWorker = () => {
    python.current?.abort()
    python.current = null
    if (timeoutRef.current) {
      window.clearTimeout(timeoutRef.current)
      timeoutRef.current = null
    }
    workerRef.current?.terminate()
    workerRef.current = null
    runIdRef.current = null
  }

  useEffect(() => stopWorker, [])

  const handleRun = () => {
    if (runState.status === 'running') stopWorker()
    if (language === 'python') {
      const controller = new AbortController()
      python.current = controller
      setRunState({ ...EMPTY_STATE, status: 'running' })
      void runPython({ code, filename: filename ?? undefined, signal: controller.signal, onStatus: setStatus })
        .then(({ stdout, stderr, durationMs, timedOut }) => {
          if (controller.signal.aborted) return
          python.current = null
          setRunState({ stdout, stderr, durationMs, status: timedOut ? 'timeout' : stderr ? 'error' : 'success' })
        })
      return
    }
    const runId = crypto.randomUUID()
    const startedAt = performance.now()
    const worker = workerRef.current || new Worker(new URL('./codeRunner.worker.ts', import.meta.url), { type: 'module' })

    workerRef.current = worker
    runIdRef.current = runId
    setRunState({ status: 'running', stdout: '', stderr: '', durationMs: null })

    timeoutRef.current = window.setTimeout(() => {
      stopWorker()
      setRunState({
        status: 'timeout',
        stdout: '',
        stderr: 'Code runner did not start in time.',
        durationMs: Math.round(performance.now() - startedAt),
      })
    }, 30_000)

    worker.onmessage = (event: MessageEvent<WorkerResponse>) => {
      if (event.data.id !== runIdRef.current) return
      if (event.data.type === 'started') {
        if (timeoutRef.current) window.clearTimeout(timeoutRef.current)
        timeoutRef.current = window.setTimeout(() => {
          stopWorker()
          setRunState({
            status: 'timeout',
            stdout: '',
            stderr: `Execution stopped after ${timeoutMs}ms.`,
            durationMs: Math.round(performance.now() - startedAt),
          })
        }, timeoutMs + 250)
        return
      }

      const hasError = event.data.stderr.trim().length > 0
      if (timeoutRef.current) {
        window.clearTimeout(timeoutRef.current)
        timeoutRef.current = null
      }
      runIdRef.current = null
      setRunState({
        status: hasError ? 'error' : 'success',
        stdout: event.data.stdout,
        stderr: event.data.stderr,
        durationMs: event.data.durationMs,
      })
    }

    worker.onerror = (event) => {
      if (runId !== runIdRef.current) return
      if (timeoutRef.current) {
        window.clearTimeout(timeoutRef.current)
        timeoutRef.current = null
      }
      workerRef.current?.terminate()
      workerRef.current = null
      runIdRef.current = null
      setRunState({
        status: 'error',
        stdout: '',
        stderr: event.message || 'Code runner failed to start.',
        durationMs: Math.round(performance.now() - startedAt),
      })
    }

    worker.postMessage({ id: runId, code, language, timeoutMs })
  }

  const handleChecks = async () => {
    const run = await codeChecks.start(code)
    const first = run?.results[0]
    if (language !== 'python' || !first) return
    const stderr = first.traceback || (first.timedOut ? first.error : '') || ''
    setRunState({
      status: first.timedOut ? 'timeout' : stderr ? 'error' : 'success',
      stdout: first.stdout,
      stderr,
      durationMs: first.durationMs,
    })
  }

  const handleStop = () => {
    stopWorker()
    setRunState((current) => ({
      ...current,
      status: 'timeout',
      stderr: current.stderr || 'Execution stopped.',
      durationMs: current.durationMs,
    }))
  }

  const outputIsEmpty = !runState.stdout && !runState.stderr
  const languageLabel = language === 'python' ? 'Python' : language === 'ruby' ? 'Ruby' : 'JavaScript'
  const running = runState.status === 'running'
  const limit = language === 'python' ? PYTHON_TIMEOUT_MS : timeoutMs

  return (
    <div role="group" aria-label={`${filename || languageLabel} code runner`} className="overflow-hidden rounded-xl border border-line bg-surface-raised">
      <div className="flex flex-col gap-3 border-b border-line px-3 py-2 sm:flex-row sm:items-center sm:justify-between">
        <div className="flex items-center gap-2 text-sm font-semibold text-ink">
          <Terminal className="h-4 w-4 text-ink-muted" aria-hidden="true" />
          Try it in your browser
          <span className="rounded-md bg-surface-sunken px-2 py-0.5 text-xs font-normal text-ink-muted">{languageLabel}</span>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <Button data-testid={running ? 'code-stop' : 'code-run'} variant="secondary" size="sm" className="min-h-11 min-w-20" onClick={running ? handleStop : handleRun} disabled={!running && (!code.trim() || codeChecks.running)}>
            {running ? <Square className="h-3.5 w-3.5" aria-hidden="true" /> : <Play className="h-3.5 w-3.5" aria-hidden="true" />}
            {running ? 'Stop' : 'Run'}
          </Button>
          {checks.length > 0 && (
            <Button data-testid="code-run-checks" variant="secondary" size="sm" className="min-h-11" onClick={() => void handleChecks()} disabled={!code.trim() || codeChecks.running || running}>
              {codeChecks.running
                ? <Loader2 className="h-3.5 w-3.5 animate-spin" aria-hidden="true" />
                : <ListChecks className="h-3.5 w-3.5" aria-hidden="true" />}
              {codeChecks.running ? 'Running checks…' : 'Run checks'}
            </Button>
          )}
        </div>
      </div>
      <div data-testid="code-output" role="status" aria-atomic="true" className="min-h-24 bg-code-bg px-3 py-3 font-mono text-xs leading-6 text-code-ink">
        {runState.status === 'running' && (
          <div className="flex items-center gap-2 text-ink-muted">
            <Loader2 className="h-3.5 w-3.5 animate-spin" />
            {language === 'python' ? status : 'Running in browser…'}
          </div>
        )}
        {codeChecks.running && <p>{codeChecks.status || 'Running checks…'}</p>}
        {!running && !codeChecks.running && outputIsEmpty && (
          <p className="text-ink-muted">{runState.status === 'success' ? 'Finished without output.' : 'Output will appear here.'}</p>
        )}
        {runState.stdout && <pre className="whitespace-pre-wrap break-words text-code-ink">{runState.stdout}</pre>}
        {runState.stderr && <pre className="whitespace-pre-wrap break-words text-danger-ink">{runState.stderr}</pre>}
      </div>
      <div className="flex items-center justify-between border-t border-code-line bg-code-header px-3 py-1.5 text-xs tabular-nums text-ink-muted">
        <span data-testid="code-run-status">{running ? 'Running' : runState.status === 'timeout' ? 'Stopped' : runState.status === 'error' ? 'Finished with errors' : runState.status === 'success' ? 'Finished' : 'Ready'}</span>
        <span>{runState.durationMs === null ? `${limit / 1000} s limit` : `${runState.durationMs}ms`}</span>
      </div>
      {language === 'python' && (
        <a href={HAFA_CODE_ORIGIN} target="_blank" rel="noopener noreferrer" className="inline-flex min-h-11 items-center px-3 text-sm text-primary-ink underline">
          Open in Hafa Code
        </a>
      )}
      {codeChecks.run && (
        <div className="space-y-2 border-t border-line px-3 py-3">
          <CodeChecksResults run={codeChecks.run} />
          {!checksAreCurrent && !codeChecks.running && (
            <p className="text-xs text-ink-muted">Your code changed since these checks ran. Run checks again to update them.</p>
          )}
        </div>
      )}
    </div>
  )
}
