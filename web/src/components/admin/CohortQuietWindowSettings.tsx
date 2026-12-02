import { useEffect, useState, type FormEvent } from 'react'
import { api } from '../../lib/api'
import { schoolTimeDescription } from '../../lib/schoolTime'
import type { QuietWindow } from '../../types/api'
import { Button } from '../ui/Button'

const defaults: QuietWindow = { days: [5], start_time: '12:00', end_time: '23:59', ends_next_day: true }
const weekdays = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']

export function CohortQuietWindowSettings({ cohortId }: { cohortId: number }) {
  const [enabled, setEnabled] = useState(false)
  const [draft, setDraft] = useState(defaults)
  const [zone, setZone] = useState<string>()
  const [loading, setLoading] = useState(true)
  const [attempt, setAttempt] = useState(0)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')

  useEffect(() => {
    const controller = new AbortController()
    void api.getCohortQuietWindow(cohortId, {}, controller.signal).then(({ data, error }) => {
      if (controller.signal.aborted) return
      if (data && !error) {
        setZone(data.time_zone)
        setEnabled(Boolean(data.quiet_window))
        setDraft(data.quiet_window || defaults)
      } else setError(error || 'Could not load the quiet window.')
      setLoading(false)
    })
    return () => controller.abort()
  }, [cohortId, attempt])

  async function save(event: FormEvent) {
    event.preventDefault()
    if (!zone || saving) return
    setSaving(true)
    setError('')
    setNotice('')
    const { data, error } = await api.updateCohortQuietWindow(cohortId, enabled ? draft : null)
    if (data && !error) {
      setDraft(data.quiet_window || defaults)
      setNotice(data.quiet_window ? 'Quiet window saved.' : 'Quiet window turned off.')
    } else setError(error || 'Could not save the quiet window.')
    setSaving(false)
  }

  return (
    <section className="app-surface space-y-4 p-5 sm:p-6" aria-labelledby="quiet-window-heading">
      <h2 id="quiet-window-heading" className="text-lg font-bold text-ink">Quiet window</h2>
      <p className="text-sm text-ink-secondary">
        Scheduled updates, lesson release emails, and routine reminders wait until the window ends.
        Deadline reminders may go out before it starts.
      </p>
      {error && <p role="alert" className="text-sm text-danger-ink">{error}</p>}
      {notice && <p role="status" className="text-sm text-ink-secondary">{notice}</p>}
      {loading ? <p className="text-sm text-ink-secondary">Loading quiet window…</p> : !zone ? (
        <Button variant="secondary" onClick={() => { setError(''); setLoading(true); setAttempt(attempt + 1) }}>Retry</Button>
      ) : (
        <form onSubmit={(event) => void save(event)} onChange={() => setNotice('')} className="space-y-4">
          <fieldset disabled={saving} className="space-y-4">
            <label className="flex min-h-11 items-center gap-3 text-sm font-semibold">
              <input type="checkbox" checked={enabled} onChange={(event) => setEnabled(event.target.checked)} />
              Use a quiet window
            </label>
            {enabled && <>
              <fieldset>
                <legend className="text-sm font-semibold">Start days</legend>
                <div className="grid grid-cols-2 gap-x-3 sm:grid-cols-4">
                  {weekdays.map((day, index) => (
                    <label className="flex min-h-11 items-center gap-2 text-sm" key={day}>
                      <input type="checkbox" checked={draft.days.includes(index)} onChange={(event) => {
                        const days = event.target.checked ? [...draft.days, index] : draft.days.filter((value) => value !== index)
                        setDraft({ ...draft, days })
                      }} />
                      {day}
                    </label>
                  ))}
                </div>
              </fieldset>
              <p className="text-sm text-ink-secondary">Times use {schoolTimeDescription(zone)}.</p>
              <div className="grid gap-3 sm:grid-cols-2">
                <label className="min-w-0 text-sm font-semibold">Start time
                  <input required className="app-control mt-1 w-full" type="time" value={draft.start_time}
                    onChange={(event) => setDraft({ ...draft, start_time: event.target.value })} />
                </label>
                <label className="min-w-0 text-sm font-semibold">End time
                  <input required className="app-control mt-1 w-full" type="time" value={draft.end_time}
                    onChange={(event) => setDraft({ ...draft, end_time: event.target.value })} />
                </label>
              </div>
              <label className="flex min-h-11 items-center gap-3 text-sm">
                <input type="checkbox" checked={draft.ends_next_day}
                  onChange={(event) => setDraft({ ...draft, ends_next_day: event.target.checked })} />
                End on the following day
              </label>
            </>}
          </fieldset>
          <Button type="submit" disabled={saving}>{saving ? 'Saving…' : 'Save quiet window'}</Button>
        </form>
      )}
    </section>
  )
}
