import { useEffect, useRef, useState, type RefObject } from 'react'
import { ExternalLink, ListChecks, Loader2, Maximize2, Minimize2, Play, RotateCcw, Square } from 'lucide-react'
import { OverflowMenu } from '../ui/OverflowMenu'
import { Button, IconButton } from '../ui/Button'
import { runPython, PYTHON_LOADING, PYTHON_TIMEOUT_MS } from '../../python/pythonRunner'
import { usePythonPreloading } from '../../lib/pythonPreload'
import { HAFA_CODE_ORIGIN } from '../../lib/hafaStarterLinks'
import type { CodeRunnerCheck } from '../../lib/codeRunner'
import { useCodeChecks } from '../../lib/useCodeChecks'
import { CodeChecksResults } from './CodeChecksResults'

export interface PythonWorkspace {
  toggleRef: RefObject<HTMLButtonElement | null>
  fullSize: boolean
  toggleFullSize: () => void
  resetStarter?: () => void
}

interface PythonRunnerProps {
  code: string
  filename?: string | null
  workspace?: PythonWorkspace
  checks?: CodeRunnerCheck[]
}

interface RunState {
  status: 'idle' | 'running' | 'success' | 'error' | 'timeout' | 'stopped'
  stdout: string
  stderr: string
  durationMs: number | null
}

const STATUS_LABELS = {
  idle: 'Ready', loading: 'Loading Python…', running: 'Running', success: 'Finished',
  error: 'Finished with errors', timeout: 'Stopped', stopped: 'Stopped',
}

const EMPTY_STATE: RunState = {
  status: 'idle',
  stdout: '',
  stderr: '',
  durationMs: null,
}

export function PythonCodeRunner({ code, filename, workspace, checks = [] }: PythonRunnerProps) {
  const warmingPython = usePythonPreloading()
  const [runState, setRunState] = useState<RunState>(EMPTY_STATE)
  const codeChecks = useCodeChecks('python', checks, filename ?? undefined)
  const python = useRef<AbortController | null>(null)
  const [status, setStatus] = useState('')
  const checksAreCurrent = codeChecks.ranCode === code
  useEffect(() => () => python.current?.abort(), [])

  const handleRun = () => {
    const controller = new AbortController()
    python.current = controller
    setRunState({ ...EMPTY_STATE, status: 'running' })
    void runPython({ code, filename: filename ?? undefined, signal: controller.signal, onStatus: setStatus })
      .then(({ stdout, stderr, durationMs, timedOut }) => {
        if (controller.signal.aborted) return
        python.current = null
        setRunState({ stdout, stderr, durationMs, status: timedOut ? 'timeout' : stderr ? 'error' : 'success' })
      })
  }

  const handleChecks = async () => {
    const run = await codeChecks.start(code)
    const first = run?.results[0]
    if (!first) return
    const stderr = first.traceback || (first.timedOut ? first.error : '') || ''
    setRunState({
      status: first.timedOut ? 'timeout' : stderr ? 'error' : 'success',
      stdout: first.stdout,
      stderr,
      durationMs: first.durationMs,
    })
  }

  const handleStop = () => {
    python.current?.abort()
    python.current = null
    setRunState((current) => ({
      ...current,
      status: 'stopped',
      stderr: current.stderr || 'Execution stopped.',
      durationMs: current.durationMs,
    }))
  }

  const outputIsEmpty = !runState.stdout && !runState.stderr
  const running = runState.status === 'running'
  const active = running || codeChecks.running
  const loading = active ? (running ? status : codeChecks.status) === PYTHON_LOADING : warmingPython && runState.status !== 'stopped'
  const runStatus = loading ? 'loading' : active ? 'running' : runState.status

  return (
    <div role="group" aria-label={`${filename || 'main.py'} code runner`} className="rounded-xl border border-line bg-surface-raised">
      <div className="flex flex-wrap items-center gap-1 border-b border-line p-1.5 sm:p-2">
        <div className="flex items-center gap-1 sm:gap-2">
          <Button data-testid={running ? 'code-workspace-stop' : 'code-workspace-run'} size="sm" className="min-w-18 px-2! sm:min-w-20" onClick={running ? handleStop : handleRun} disabled={!running && (!code.trim() || codeChecks.running)}>
            {running ? <Square className="h-3.5 w-3.5" aria-hidden="true" /> : <Play className="h-3.5 w-3.5" aria-hidden="true" />}
            {running ? 'Stop' : 'Run'}
          </Button>
          {checks.length > 0 && (
            <Button data-testid="code-workspace-run-checks" variant="secondary" size="sm" className="px-2! max-sm:[&_svg]:hidden" onClick={() => void handleChecks()} disabled={!code.trim() || codeChecks.running || running}>
              {codeChecks.running
                ? <Loader2 className="h-3.5 w-3.5 animate-spin" aria-hidden="true" />
                : <ListChecks className="h-3.5 w-3.5" aria-hidden="true" />}
              Run checks
            </Button>
          )}
        </div>
        {loading && (
          <span className="order-last flex w-full items-center gap-1.5 px-1 py-1 text-xs text-ink-muted sm:order-none sm:w-auto">
            <Loader2 aria-hidden="true" className="h-3.5 w-3.5 animate-spin" />
            Getting Python ready…
          </span>
        )}
        {workspace && (
          <div className="ml-auto flex items-center">
            <IconButton
              ref={workspace.toggleRef}
              data-testid="code-workspace-fullsize"
              label={workspace.fullSize ? 'Exit full size' : 'Full size'}
              onClick={workspace.toggleFullSize}
            >
              {workspace.fullSize ? <Minimize2 className="h-4 w-4" /> : <Maximize2 className="h-4 w-4" />}
            </IconButton>
            <OverflowMenu
              label="More"
              testId="code-workspace-more"
              items={[
                { key: 'reset', testId: 'code-workspace-reset', label: 'Reset starter code', icon: <RotateCcw />,
                  disabled: !workspace.resetStarter || running || codeChecks.running, onSelect: () => workspace.resetStarter?.() },
                { key: 'practice', label: 'Open in Hafa Code', icon: <ExternalLink />, to: HAFA_CODE_ORIGIN, newTab: true },
              ]}
            />
          </div>
        )}
      </div>
      <div data-testid="code-workspace-output" role="status" aria-atomic="true" className="min-h-24 max-h-80 overflow-auto bg-code-bg px-3 py-3 font-mono text-xs leading-6 text-code-ink">
        {runState.status === 'running' && (
          <div className="flex items-center gap-2 text-ink-muted">
            <Loader2 className="h-3.5 w-3.5 animate-spin" />
            {status}
          </div>
        )}
        {codeChecks.running && <p>{codeChecks.status || 'Running checks…'}</p>}
        {!active && loading && <p>{PYTHON_LOADING}</p>}
        {!active && !loading && outputIsEmpty && (
          <p className="text-ink-muted">{runState.status === 'success' ? 'Finished without output.' : 'Output will appear here.'}</p>
        )}
        {runState.stdout && <pre className="whitespace-pre-wrap break-words text-code-ink">{runState.stdout}</pre>}
        {runState.stderr && <pre className="whitespace-pre-wrap break-words text-danger-ink">{runState.stderr}</pre>}
      </div>
      <div className="flex items-center justify-between rounded-b-xl border-t border-code-line bg-code-header px-3 py-1.5 text-xs tabular-nums text-ink-muted">
        <span data-testid="code-workspace-status" data-run-state={runStatus} role="status">{STATUS_LABELS[runStatus]}</span>
        <span>{runState.durationMs === null ? `${PYTHON_TIMEOUT_MS / 1000} s limit` : `${runState.durationMs}ms`}</span>
      </div>
      {codeChecks.run && (
        <div className="space-y-2 border-t border-line px-3 py-3">
          <CodeChecksResults run={codeChecks.run} recording />
          {!checksAreCurrent && !codeChecks.running && (
            <p className="text-xs text-ink-muted">Your code changed since these checks ran. Run checks again to update them.</p>
          )}
        </div>
      )}
    </div>
  )
}
