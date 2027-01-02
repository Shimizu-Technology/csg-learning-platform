import { useEffect, useRef, useState, type RefObject } from 'react'
import { ExternalLink, Keyboard, ListChecks, Loader2, Maximize2, Minimize2, Play, RotateCcw, Square } from 'lucide-react'
import { OverflowMenu } from '../ui/OverflowMenu'
import { Button, IconButton } from '../ui/Button'
import { PYTHON_OUTPUT_LIMIT_MESSAGE } from '../../python/pythonLimits'
import { runPython, PYTHON_LOADING } from '../../python/pythonRunner'
import { usePythonPreloading } from '../../lib/pythonPreload'
import { HAFA_CODE_ORIGIN } from '../../lib/hafaStarterLinks'
import type { CodeRunnerCheck } from '../../lib/codeRunner'
import { useCodeChecks } from '../../lib/useCodeChecks'
import { CodeChecksResults } from './CodeChecksResults'

export interface PythonWorkspace {
  toggleRef: RefObject<HTMLButtonElement | null>
  fullSize: boolean
  toggleFullSize: () => void
  exerciseName: string
  tabMovesFocus: boolean
  toggleTabMode: () => void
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
}

const STATUS_LABELS = {
  idle: 'Ready', loading: 'Loading Python…', running: 'Running', success: 'Finished',
  error: 'Finished with errors', timeout: 'Stopped', stopped: 'Stopped',
}

const EMPTY_STATE: RunState = {
  status: 'idle',
  stdout: '',
  stderr: '',
}

export function PythonCodeRunner({ code, filename, workspace, checks = [] }: PythonRunnerProps) {
  const warmingPython = usePythonPreloading()
  const [runState, setRunState] = useState<RunState>(EMPTY_STATE)
  const codeChecks = useCodeChecks('python', checks, filename ?? undefined, !workspace)
  const python = useRef<AbortController | null>(null)
  const [status, setStatus] = useState('')
  const checksAreCurrent = codeChecks.ranCode === code
  useEffect(() => () => python.current?.abort(), [])

  const handleRun = () => {
    const controller = new AbortController()
    python.current = controller
    setRunState({ ...EMPTY_STATE, status: 'running' })
    void runPython({ code, filename: filename ?? undefined, signal: controller.signal, onStatus: setStatus }, !workspace)
      .then(({ stdout, stderr, timedOut }) => {
        if (controller.signal.aborted) return
        python.current = null
        setRunState({ stdout, stderr, status: timedOut ? 'timeout' : stderr ? 'error' : 'success' })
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
    })
  }

  const handleStop = () => {
    python.current?.abort()
    python.current = null
    setRunState((current) => ({
      ...current,
      status: 'stopped',
      stderr: current.stderr || 'Execution stopped.',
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
          <Button variant="secondary" data-testid={running ? 'code-workspace-stop' : 'code-workspace-run'} size="sm" className="min-w-16 gap-1! px-2! sm:min-w-20" onClick={running ? handleStop : handleRun} disabled={!running && (!code.trim() || codeChecks.running)}>
            {running ? <Square className="h-3.5 w-3.5" aria-hidden="true" /> : <Play className="h-3.5 w-3.5" aria-hidden="true" />}
            {running ? 'Stop' : 'Run'}
          </Button>
          {checks.length > 0 && (
            <Button data-testid="code-workspace-run-checks" variant="secondary" size="sm" className="gap-1! px-1.5! sm:px-2!" onClick={() => void handleChecks()} disabled={!code.trim() || codeChecks.running || running}>
              {codeChecks.running
                ? <Loader2 className="h-3.5 w-3.5 animate-spin" aria-hidden="true" />
                : <ListChecks className="h-3.5 w-3.5" aria-hidden="true" />}
              Run checks
            </Button>
          )}
        </div>
        {workspace && (
          <div className="ml-auto flex items-center gap-1">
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
                { key: 'tab', label: workspace.tabMovesFocus ? 'Use Tab to indent' : 'Use Tab to move focus',
                  icon: <Keyboard />, onSelect: workspace.toggleTabMode },
                { key: 'practice', label: 'Open in Hafa Code', icon: <ExternalLink />, to: HAFA_CODE_ORIGIN, newTab: true },
              ]}
            />
          </div>
        )}
      </div>
      <div data-testid="code-workspace-output" role="region" aria-label={`Output for ${filename || 'main.py'}${workspace ? ', ' + workspace.exerciseName : ''}`} tabIndex={0} className="h-36 overflow-auto bg-code-bg px-3 py-3 font-mono text-sm leading-6 text-code-ink">
        {runState.status === 'running' && (
          <div className="flex items-center gap-2 text-ink-muted">
            <Loader2 className="h-3.5 w-3.5 animate-spin" />
            {status}
          </div>
        )}
        {codeChecks.running && <p className="text-ink-muted">{codeChecks.status || 'Running checks…'}</p>}
        {!active && loading && <p className="text-ink-muted">{PYTHON_LOADING}</p>}
        {!active && !loading && outputIsEmpty && (
          <p className="text-ink-muted">{runState.status === 'success' ? 'Finished without output.' : 'Output will appear here.'}</p>
        )}
        {runState.stdout && <pre className="whitespace-pre-wrap break-words text-code-ink">{runState.stdout}</pre>}
        {runState.stderr && <pre className="whitespace-pre text-danger-ink">{runState.stderr}</pre>}
      </div>
      <div className={`border-t border-code-line bg-code-header px-3 py-1.5 text-xs text-ink-muted${codeChecks.run ? '' : ' rounded-b-xl'}`}>
        <span data-testid="code-workspace-status" data-run-state={runStatus} role="status">
          {runStatus === 'error' && runState.stderr.startsWith(PYTHON_OUTPUT_LIMIT_MESSAGE)
            ? PYTHON_OUTPUT_LIMIT_MESSAGE
            : STATUS_LABELS[runStatus]}
          {!active && codeChecks.run && checksAreCurrent && (
            <span className="sr-only"> · {codeChecks.run.passed} of {codeChecks.run.total} checks passed</span>
          )}
        </span>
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
