import { CheckCircle2, Clock, MinusCircle, RotateCcw, XCircle } from 'lucide-react'
import { codeChecksSummary, type CodeChecksRun } from '../../lib/codeChecks'

/** One line per check: pass, fail or timed out, with the failure message. */
export function CodeChecksList({ run, className = '', recording }: { run: CodeChecksRun; className?: string; recording?: boolean }) {
  return (
    <ul aria-label="Check results" className={`divide-y divide-line rounded-xl border border-line bg-surface-sunken ${className}`}>
      {run.results.map((result) => (
        <li
          key={result.id}
          data-testid={recording ? 'code-workspace-check' : undefined}
          data-check-id={recording ? result.id : undefined}
          data-check-status={!recording ? undefined : result.skipped ? 'not-run' : result.checkError ? 'error' : result.passed ? 'passed' : 'failed'}
          data-check-result={result.skipped ? 'skipped' : result.passed ? 'passed' : result.timedOut ? 'timed_out' : 'failed'}
          className="flex min-w-0 items-start gap-2 px-3 py-2 text-sm"
        >
          {result.skipped ? (
            <MinusCircle className="mt-0.5 h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
          ) : result.passed ? (
            <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0 text-success-ink" aria-hidden="true" />
          ) : result.timedOut ? (
            <Clock className="mt-0.5 h-4 w-4 shrink-0 text-warning-ink" aria-hidden="true" />
          ) : (
            <XCircle className="mt-0.5 h-4 w-4 shrink-0 text-danger-ink" aria-hidden="true" />
          )}
          <div className="min-w-0 flex-1">
            <p className="font-semibold text-ink [overflow-wrap:anywhere]">
              <span className="sr-only">{result.skipped ? '' : result.passed ? 'Passed: ' : result.timedOut ? 'Timed out: ' : 'Failed: '}</span>
              {result.name}
            </p>
            {result.skipped && <p className="mt-0.5 text-xs text-ink-secondary">Not run: fix the error first</p>}
            {result.error && <p className="mt-0.5 whitespace-pre-wrap font-mono text-xs leading-5 text-ink-secondary [overflow-wrap:anywhere]">{result.error}</p>}
          </div>
        </li>
      ))}
    </ul>
  )
}

/** The summary line ("3 of 3 checks passed") with the per-check list under it. */
export function CodeChecksResults({ run, recording, stale }: { run: CodeChecksRun; recording?: boolean; stale?: boolean }) {
  const allPassed = run.passed === run.total
  const summary = codeChecksSummary(run, recording ? 'passed' : 'failed')
  const Icon = stale ? RotateCcw : allPassed ? CheckCircle2 : XCircle
  const tone = stale ? 'border-line bg-surface-sunken text-ink-secondary'
    : allPassed ? 'border-success-line bg-success-soft text-success-ink' : 'border-danger-line bg-danger-soft text-danger-ink'
  return (
    <div className="space-y-2" data-code-checks={allPassed ? 'passed' : 'failed'}>
      <p role={recording ? undefined : 'status'} className={`flex items-center gap-2 rounded-xl border px-3 py-2 text-sm font-semibold ${tone}`}>
        <Icon className="h-4 w-4 shrink-0" aria-hidden="true" />
        {stale ? 'Code changed. Rerun checks.' : summary}
      </p>
      <CodeChecksList run={run} recording={recording} />
    </div>
  )
}
