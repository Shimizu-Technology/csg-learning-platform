import { useCallback, useEffect, useId, useRef, useState } from 'react'
import { Activity, CheckCircle2, CirclePause, History, Info, Send } from 'lucide-react'
import { api } from '../../lib/api'
import { formatShortDateTime } from '../../lib/format'
import { useToast } from '../../contexts/ToastContext'
import { useConfirm } from '../../contexts/ConfirmContext'
import { Badge } from '../ui/Badge'
import { Button } from '../ui/Button'
import type { SchoolSending as SchoolSendingState } from '../../types/api'

const BUDGET_LABELS: Record<SchoolSendingState['budgets'][number]['channel'], string> = {
  email: 'Emails',
  push: 'Push notifications',
  announcements: 'Updates posted',
}
const FAILURE_LABELS: Record<SchoolSendingState['failures'][number]['channel'], string> = {
  email: 'Email',
  push: 'Push',
  message_fanout: 'Message delivery',
  scheduled_task: 'Scheduled tasks',
  github: 'GitHub',
}
const NOTE_LIMIT = 500

/** Admin: the school's send hold, today's send budgets and this hour's delivery failures. */
export function SchoolSending() {
  const toast = useToast()
  const confirmAction = useConfirm()
  const headingId = useId()
  const noteId = useId()
  const [sending, setSending] = useState<SchoolSendingState | null>(null)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [note, setNote] = useState('')
  const [releasing, setReleasing] = useState(false)
  const loadVersionRef = useRef(0)

  const load = useCallback(async () => {
    const version = ++loadVersionRef.current
    setLoadError(null)
    const result = await api.getSchoolSending()
    if (version !== loadVersionRef.current) return
    if (!result.data) {
      setLoadError(result.error || 'Could not load sending status.')
      return
    }
    setSending(result.data.school_sending)
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  const release = async (holdId: number, enforced: boolean) => {
    const confirmed = await confirmAction({
      title: 'Resume sending?',
      description: enforced
        ? 'Emails, push notifications and updates start going out again right away. Anything held while sending was paused is not sent.'
        : 'This clears the pause. Sends already continue, because limits are not enforced for this school yet.',
      confirmLabel: 'Resume sending',
    })
    if (!confirmed) return
    setReleasing(true)
    const result = await api.releaseSchoolSendHold(holdId, note.trim())
    setReleasing(false)
    if (!result.data) {
      toast.error(result.error || 'Could not resume sending.')
      // Another admin may have resumed sending, or a new pause replaced this one.
      if (result.status === 409) void load()
      return
    }
    loadVersionRef.current += 1
    setSending(result.data.school_sending)
    setNote('')
    toast.success('Sending resumed.')
  }

  return (
    <section className="app-surface overflow-hidden" aria-labelledby={headingId}>
      <div className="border-b border-line px-5 py-4 sm:px-6">
        <div className="flex items-center gap-2">
          <Send className="h-4 w-4 text-ink-muted" aria-hidden="true" />
          <h2 id={headingId} className="text-lg font-bold tracking-tight text-ink">Sending</h2>
        </div>
        <p className="mt-1 text-sm leading-6 text-ink-secondary">
          Daily limits on emails, push notifications and updates protect your school&rsquo;s email reputation. If a limit is reached, or too many emails bounce or are marked as spam, sending pauses until an admin resumes it.
        </p>
      </div>

      {loadError ? (
        <div className="px-5 py-4 sm:px-6">
          <div role="alert" className="flex flex-wrap items-center justify-between gap-3 rounded-xl bg-warning-soft px-4 py-3 text-sm text-warning-ink">
            <span>{loadError}</span>
            <Button variant="secondary" size="sm" onClick={() => void load()}>Try again</Button>
          </div>
        </div>
      ) : sending === null ? (
        <p role="status" className="px-5 py-4 text-sm text-ink-muted sm:px-6">Loading sending status…</p>
      ) : (
        <>
          <div className="border-b border-line px-5 py-4 sm:px-6">
            {sending.hold ? (
              <div className={sending.enforced ? 'rounded-2xl border border-danger-line bg-danger-soft p-4' : 'rounded-2xl border border-line bg-surface-sunken p-4'}>
                {sending.enforced ? (
                  <div className="flex gap-3">
                    <CirclePause className="mt-0.5 h-5 w-5 shrink-0 text-danger-ink" aria-hidden="true" />
                    <div className="min-w-0">
                      <p className="text-sm font-semibold text-danger-ink">Sending is paused</p>
                      <p className="mt-1 text-sm leading-6 text-ink">{sending.hold.message}</p>
                      <p className="mt-1 text-xs text-ink-secondary">Paused {formatShortDateTime(sending.hold.created_at)}</p>
                    </div>
                  </div>
                ) : (
                  // A hold only pauses sends while the school's limits are enforced (SendBudget).
                  <div className="flex gap-3">
                    <Info className="mt-0.5 h-5 w-5 shrink-0 text-ink-secondary" aria-hidden="true" />
                    <div className="min-w-0">
                      <p className="text-sm font-semibold text-ink">Pause not enforced</p>
                      <p className="mt-1 text-sm leading-6 text-ink">
                        This school has a pause ({sending.hold.reason_label}) that isn&rsquo;t enforced yet, so sends continue.
                      </p>
                      <p className="mt-1 text-xs text-ink-secondary">Since {formatShortDateTime(sending.hold.created_at)}</p>
                    </div>
                  </div>
                )}
                <div className="mt-4 grid gap-3 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-end">
                  <div className="min-w-0">
                    <label htmlFor={noteId} className="mb-1 block text-sm font-medium text-ink-secondary">Release note (optional)</label>
                    <textarea
                      id={noteId}
                      value={note}
                      maxLength={NOTE_LIMIT}
                      rows={2}
                      onChange={(event) => setNote(event.target.value)}
                      placeholder="Why it is safe to resume"
                      className="app-control block w-full text-sm"
                    />
                  </div>
                  <Button onClick={() => { if (sending.hold) void release(sending.hold.id, sending.enforced) }} disabled={releasing}>
                    {releasing ? 'Resuming…' : 'Resume sending'}
                  </Button>
                </div>
              </div>
            ) : (
              <p role="status" className="flex items-center gap-2 text-sm font-semibold text-success-ink">
                <CheckCircle2 className="h-4 w-4" aria-hidden="true" />
                Sending normally
              </p>
            )}
            {!sending.enforced && (
              <p className="mt-3 flex gap-2 text-xs leading-5 text-ink-secondary">
                <Info className="mt-0.5 h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                Limits are not enforced for this school yet: sends are counted against them, but none are refused.
              </p>
            )}
          </div>

          <div className="grid gap-6 px-5 py-4 sm:px-6 lg:grid-cols-2">
            <div>
              <h3 className="text-sm font-semibold text-ink">Today&rsquo;s limits</h3>
              <ul className="mt-3 space-y-3" aria-label="Today's send limits">
                {sending.budgets.map((budget) => {
                  const percent = Math.min(100, Math.round((budget.used / budget.limit) * 100))
                  return (
                    <li key={budget.channel}>
                      <div className="flex items-baseline justify-between gap-3 text-sm">
                        <span className="text-ink-secondary">{BUDGET_LABELS[budget.channel]}</span>
                        <span className="tabular-nums text-ink">
                          {budget.used.toLocaleString()} <span className="text-ink-muted">of {budget.limit.toLocaleString()}</span>
                        </span>
                      </div>
                      <div className="mt-1.5 h-1.5 overflow-hidden rounded-full bg-line" aria-hidden="true">
                        <div className={`h-full rounded-full ${percent >= 90 ? 'bg-danger' : 'bg-success'}`} style={{ width: `${percent}%` }} />
                      </div>
                    </li>
                  )
                })}
              </ul>
            </div>
            <div>
              <h3 className="flex items-center gap-2 text-sm font-semibold text-ink">
                <Activity className="h-4 w-4 text-ink-muted" aria-hidden="true" />
                Failures this hour
              </h3>
              <ul className="mt-3 divide-y divide-line" aria-label="Delivery failures this hour">
                {sending.failures.map((failure) => (
                  <li key={failure.channel} className="flex items-center justify-between gap-3 py-2 text-sm">
                    <span className="text-ink-secondary">{FAILURE_LABELS[failure.channel]}</span>
                    {failure.count >= failure.threshold ? (
                      <Badge tone="danger">{failure.count} failed</Badge>
                    ) : (
                      <span className="tabular-nums text-ink">{failure.count}</span>
                    )}
                  </li>
                ))}
              </ul>
            </div>
          </div>

          {(sending.recent_holds.length > 0 || sending.recent_alerts.length > 0) && (
            <div className="border-t border-line px-5 py-4 sm:px-6">
              <h3 className="flex items-center gap-2 text-sm font-semibold text-ink">
                <History className="h-4 w-4 text-ink-muted" aria-hidden="true" />
                Recent activity
              </h3>
              <ul className="mt-3 space-y-2" aria-label="Recent pauses and alerts">
                {sending.recent_holds.map((hold) => (
                  <li key={`hold-${hold.id}`} className="rounded-xl bg-surface-sunken px-4 py-3 text-sm">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className="font-semibold text-ink">Paused: {hold.reason_label}</span>
                      <Badge tone={hold.released_at ? 'neutral' : 'danger'}>{hold.released_at ? 'Resumed' : 'Active'}</Badge>
                    </div>
                    <p className="mt-1 text-xs leading-5 text-ink-secondary [overflow-wrap:anywhere]">
                      {formatShortDateTime(hold.created_at)}
                      {hold.released_at && ` · Resumed ${formatShortDateTime(hold.released_at)}${hold.released_by_name ? ` by ${hold.released_by_name}` : ''}`}
                      {hold.release_note && ` · “${hold.release_note}”`}
                    </p>
                  </li>
                ))}
                {sending.recent_alerts.filter((alert) => !alert.kind.startsWith('hold:')).map((alert) => (
                  <li key={`alert-${alert.id}`} className="rounded-xl bg-surface-sunken px-4 py-3 text-sm">
                    <span className="font-semibold text-ink">{alert.title}</span>
                    <p className="mt-1 text-xs leading-5 text-ink-secondary">
                      {formatShortDateTime(alert.created_at)} · {alert.count} failures (alert at {alert.threshold})
                    </p>
                  </li>
                ))}
              </ul>
            </div>
          )}
        </>
      )}
    </section>
  )
}
