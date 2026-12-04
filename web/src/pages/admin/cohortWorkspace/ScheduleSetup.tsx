import { useEffect, useState, type FormEvent } from 'react'
import { CalendarDays, ExternalLink } from 'lucide-react'
import { EmptyState } from '../../../components/shared/EmptyState'
import { RecordLink } from '../../../components/shared/RecordLink'
import { ViewerTimeText } from '../../../components/shared/ViewerTimeText'
import { AnchorButton, Button } from '../../../components/ui/Button'
import { LoadError } from '../../../components/shared/LoadError'
import { useConfirm } from '../../../contexts/ConfirmContext'
import { useToast } from '../../../contexts/ToastContext'
import { api } from '../../../lib/api'
import { formatViewerDateTimeRange } from '../../../lib/format'
import { schoolWallTimeToIso, timeZoneDescriptionWithLabel } from '../../../lib/schoolTime'
import type { components } from '../../../types/api.generated'

type Setup = components['schemas']['CohortScheduleSetup']
type Draft = Setup['sessions'][number]
type Meetings = NonNullable<Setup['meetings']>

const sessionLabels = { live_class: 'Live class', office_hours: 'Office hours' } satisfies Record<Draft['event_kind'], string>
const recurrenceLabels = { once: 'One time', weekly: 'Weekly' } satisfies Record<Draft['recurrence'], string>
const field = 'app-control mt-1 min-h-11 w-full'
const label = 'block text-sm font-semibold text-ink-secondary'

export function ScheduleSetup({ cohortId, showEmptyState = false, onSessionActivated, onMeetingsActivated, onMeetingsPending }: {
  cohortId: number
  showEmptyState?: boolean
  onSessionActivated: () => void
  onMeetingsActivated: () => void
  onMeetingsPending: (pending: boolean) => void
}) {
  const [setup, setSetup] = useState<Setup>()
  const [loadError, setLoadError] = useState<string>()
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    const controller = new AbortController()
    void api.getCohortScheduleSetup(cohortId, controller.signal).then(({ data, error }) => {
      if (controller.signal.aborted) return
      if (data) {
        setSetup(data)
        onMeetingsPending(Boolean(data.meetings))
      }
      setLoadError(data ? undefined : error || 'Could not load schedule setup.')
    })
    return () => controller.abort()
  }, [cohortId, attempt, onMeetingsPending])

  function removeDraft(id: number) {
    setSetup(current => current && { ...current, sessions: current.sessions.filter(draft => draft.id !== id) })
  }

  if (loadError) return <LoadError error={loadError} retry={() => setAttempt(value => value + 1)} />
  if (!setup) return null
  if (!setup.sessions.length && !setup.meetings) {
    return showEmptyState && <EmptyState icon={CalendarDays} title="No schedule setup needed" headingLevel={2} />
  }
  const timeZone = setup.time_zone

  return (
    <section aria-labelledby="schedule-setup" className="app-surface space-y-4 p-4 sm:p-6">
      <h2 id="schedule-setup" className="text-lg font-bold text-ink">Schedule setup</h2>
      {timeZone && setup.sessions.map(draft => (
        <SessionSetup
          key={draft.id}
          cohortId={cohortId}
          draft={draft}
          timeZone={timeZone}
          onRemoved={() => removeDraft(draft.id)}
          onActivated={() => { removeDraft(draft.id); onSessionActivated() }}
        />
      ))}
      {setup.meetings && <MeetingsSetup cohortId={cohortId} meetings={setup.meetings} onActivated={() => {
        setSetup(current => current && { ...current, meetings: null })
        onMeetingsPending(false)
        onMeetingsActivated()
      }} />}
    </section>
  )
}

function httpJoinLink(input: string) {
  try {
    const url = new URL(input)
    return url.hostname && /^https?:\/\//i.test(input) ? url.href : null
  } catch {
    return null
  }
}

function SessionSetup({ cohortId, draft, timeZone, onRemoved, onActivated }: {
  cohortId: number
  draft: Draft
  timeZone: string
  onRemoved: () => void
  onActivated: () => void
}) {
  const confirm = useConfirm()
  const toast = useToast()
  const [editing, setEditing] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string>()
  const [url, setUrl] = useState('')
  const [verified, setVerified] = useState(false)
  const [starts, setStarts] = useState('')
  const [ends, setEnds] = useState('')
  const needsTimes = !draft.starts_at || !draft.ends_at
  const startsAt = schoolWallTimeToIso(starts, timeZone)
  const endsAt = schoolWallTimeToIso(ends, timeZone)
  const testLink = httpJoinLink(url.trim())

  async function activate(event: FormEvent) {
    event.preventDefault()
    if (!testLink || !verified) return
    if (needsTimes && (!startsAt || !endsAt || endsAt <= startsAt)) {
      setError('Enter a valid start and end time, with the end after the start.')
      return
    }

    setBusy(true)
    setError(undefined)
    const result = await api.activateCohortSetupSession(cohortId, draft.id, {
      meeting_url: url.trim(), verified,
      ...(needsTimes && startsAt && endsAt ? { starts_at: startsAt, ends_at: endsAt } : {}),
    })
    setBusy(false)
    if (!result.data) return setError(result.error || 'Could not activate this session.')
    toast.success('Session added to the schedule.')
    onActivated()
  }

  async function discard() {
    const approved = await confirm({
      title: 'Remove this draft session?',
      description: 'This removes the proposed session from schedule setup.',
      confirmLabel: 'Remove draft',
      tone: 'danger',
    })
    if (!approved) return

    setBusy(true)
    setError(undefined)
    const result = await api.discardCohortSetupSession(cohortId, draft.id)
    setBusy(false)
    if (result.error) return setError(result.error)
    toast.success('Draft session removed.')
    onRemoved()
  }

  return (
    <article className="space-y-3 rounded-xl border border-line p-4">
      <div className="space-y-1">
        <p className="text-sm text-ink-muted">{sessionLabels[draft.event_kind]} · {recurrenceLabels[draft.recurrence]} · Draft</p>
        <h3 className="break-words font-semibold text-ink">{draft.title}</h3>
        {draft.description && <p className="whitespace-pre-wrap break-words text-sm text-ink-secondary">{draft.description}</p>}
        <p className="text-sm text-ink-muted">
          {draft.starts_at && draft.ends_at
            ? <ViewerTimeText value={formatViewerDateTimeRange(draft.starts_at, draft.ends_at, 'Date and time needed', timeZone)} />
            : 'Date and time needed'}
        </p>
      </div>
      {editing ? (
        <form className="space-y-3" onSubmit={event => void activate(event)}>
          <fieldset disabled={busy} className="min-w-0 space-y-3">
            {needsTimes && <>
              <p className="text-sm text-ink-muted">Enter times in {timeZoneDescriptionWithLabel(timeZone)}.</p>
              <div className="grid gap-3 sm:grid-cols-2">
                <label className={label}>Starts
                  <input className={field} type="datetime-local" required value={starts} onChange={event => setStarts(event.target.value)} />
                </label>
                <label className={label}>Ends
                  <input className={field} type="datetime-local" required value={ends} onChange={event => setEnds(event.target.value)} />
                </label>
              </div>
            </>}
            <label className={label}>New join link
              <input className={field} type="url" required value={url} onChange={event => {
                setUrl(event.target.value)
                setVerified(false)
              }} />
            </label>
            {testLink && (
              <AnchorButton variant="secondary" href={testLink} target="_blank" rel="noopener noreferrer">
                Test join link <ExternalLink aria-hidden="true" className="size-4" />
              </AnchorButton>
            )}
            <label className="flex min-h-11 items-center gap-3 text-sm text-ink-secondary">
              <input className="size-4" type="checkbox" checked={verified} disabled={!testLink} onChange={event => setVerified(event.target.checked)} />
              I’m hosting this session and verified the new link.
            </label>
            <div className="flex flex-wrap gap-2">
              <Button type="submit" disabled={!verified || !testLink}>{busy ? 'Activating…' : 'Activate session'}</Button>
              <Button variant="quiet" onClick={() => { setEditing(false); setError(undefined) }}>Cancel</Button>
            </div>
          </fieldset>
        </form>
      ) : (
        <div className="flex flex-wrap gap-2">
          <Button variant="secondary" disabled={busy} onClick={() => { setEditing(true); setError(undefined) }}>Set up session</Button>
          <Button variant="quiet" disabled={busy} onClick={() => void discard()}>Remove draft</Button>
        </div>
      )}
      {error && <p role="alert" className="text-sm text-danger-ink">{error}</p>}
    </article>
  )
}

function MeetingsSetup({ cohortId, meetings, onActivated }: { cohortId: number; meetings: Meetings; onActivated: () => void }) {
  const toast = useToast()
  const [hostId, setHostId] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string>()
  const host = meetings.eligible_hosts.find(candidate => String(candidate.id) === hostId)

  async function activate(event: FormEvent) {
    event.preventDefault()
    if (!host) return

    setBusy(true)
    setError(undefined)
    const result = await api.configurePrivateMeetings(cohortId, host.id, true)
    setBusy(false)
    if (!result.data) return setError(result.error || 'Could not activate Meetings.')
    toast.success('Meetings are on for this cohort.')
    onActivated()
  }

  return (
    <article className="space-y-3 rounded-xl border border-line p-4">
      <h3 className="font-semibold text-ink">Meetings setup</h3>
      {meetings.eligible_hosts.length ? (
        <form className="space-y-3" onSubmit={event => void activate(event)}>
          <label className={label}>Assigned host
            <select className={field} required value={hostId} disabled={busy} onChange={event => setHostId(event.target.value)}>
              <option value="">Choose a host</option>
              {meetings.eligible_hosts.map(candidate => <option key={candidate.id} value={candidate.id}>{candidate.name}</option>)}
            </select>
          </label>
          {host && <RecordLink record={{ type: 'staff', id: host.id }} touchTarget>{host.name}</RecordLink>}
          <Button type="submit" disabled={!host || busy}>{busy ? 'Activating…' : 'Activate Meetings'}</Button>
        </form>
      ) : <p className="text-sm text-ink-secondary">Assign an instructor in Teaching team to activate Meetings.</p>}
      {error && <p role="alert" className="text-sm text-danger-ink">{error}</p>}
    </article>
  )
}
