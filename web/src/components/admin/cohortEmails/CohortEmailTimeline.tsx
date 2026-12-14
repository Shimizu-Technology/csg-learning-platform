import { useEffect, useRef, useState } from 'react'
import { CalendarClock, Send } from 'lucide-react'
import { api } from '../../../lib/api'
import { COHORT_EMAIL_PROGRESS_FILTER_LABELS, humanize } from '../../../lib/glossary'
import type { components } from '../../../types/api.generated'
import { Button } from '../../ui/Button'
import { sendTimeLabel } from './sendTiming'

type Timeline = components['schemas']['CohortEmailTimeline']
type Entry = Timeline['entries'][number]
type Template = NonNullable<Entry['template']>
type Rule = NonNullable<Entry['trigger']>
type Phase = Timeline['phases'][number]
type ManualSend = NonNullable<Timeline['manual_sends']>[number]

const fixedDateRules = new Set<Rule['kind']>(['date_offset', 'previous_weekday', 'next_weekday', 'phase_weekday'])
const reviewableTimingWarningCodes = new Set<Entry['warnings'][number]['code']>([
  'date_shift',
  'recipient_before_session',
  'recipient_at_or_after_session',
  'recipient_before_phase',
  'recipient_at_or_after_phase',
])
const dateFormat = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeZone: 'UTC' })
const clockFormat = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit', timeZone: 'UTC' })
const approvalFormat = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' })
// One id per confirmation, reused when the same confirmation is retried, so a lost response never queues a second send.
const newManualRequestId = () => (typeof crypto !== 'undefined' && 'randomUUID' in crypto
  ? crypto.randomUUID()
  : `manual-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`)

function dateLabel(date: string | null | undefined) {
  return date ? dateFormat.format(new Date(`${date}T00:00:00Z`)) : '—'
}

function plural(value: number, one: string, many = `${one}s`) {
  return `${value} ${value === 1 ? one : many}`
}

function capitalized(text = '') {
  return text.charAt(0).toUpperCase() + text.slice(1)
}

function anchorLabel(rule: Rule, phases: Phase[]) {
  const phase = phases.find(({ key }) => key === rule.phase_key)?.label ?? rule.phase_key
  return rule.anchor?.startsWith('phase_') ? `${phase} ${rule.anchor.slice(6)}` : rule.anchor?.replace('_', ' ')
}

function ruleLabel(rule: Rule | null, phases: Phase[]) {
  if (!rule) return 'Choose a template'
  const anchor = anchorLabel(rule, phases)
  const weekday = capitalized(rule.weekday)
  switch (rule.kind) {
    case 'date_offset': {
      const offset = rule.offset_days ?? 0
      if (offset === 0) return `On ${anchor}`
      const days = Math.abs(offset)
      return `${days} ${days === 1 ? 'day' : 'days'} ${offset < 0 ? 'before' : 'after'} ${anchor}`
    }
    case 'previous_weekday': return `Previous ${weekday} before ${anchor}`
    case 'next_weekday': return `Next ${weekday} after ${anchor}`
    case 'phase_weekday':
    case 'phase_week_end': {
      const phase = phases.find(({ key }) => key === rule.phase_key)?.label ?? rule.phase_key
      return `${rule.kind === 'phase_week_end' ? 'End of' : `${weekday} of`} week ${rule.week} in ${phase}`
    }
    case 'personal_start': {
      const offset = rule.offset_days ?? 0
      const event = rule.event === 'first_course_open' ? 'first course open' : 'purchase fulfillment'
      if (offset === 0) return `On the day of ${event}`
      return `${offset} ${offset === 1 ? 'day' : 'days'} after ${event}`
    }
    case 'first_enrollment': return 'First qualifying enrollment'
    case 'certificate_issued': return 'Certificate issued'
    case 'first_eligible_day': return 'End of the first eligible day'
    case 'manual': return 'Manual'
  }
}

function timeLabel(time: string | undefined, timeZone: string) {
  return time ? new Intl.DateTimeFormat(undefined, { timeStyle: 'short', timeZone }).format(new Date(time)) : '—'
}

function warningLabel(warning: Entry['warnings'][number], schoolZone: string) {
  const zone = warning.zone ?? schoolZone
  switch (warning.code) {
    case 'date_shift':
      return `${warning.count} in ${zone} · ${dateLabel(warning.recipient_date)} locally · ${dateLabel(warning.school_date)} at school`
    case 'recipient_before_session':
    case 'recipient_at_or_after_session':
    case 'recipient_before_phase':
    case 'recipient_at_or_after_phase': {
      const phase = warning.code.endsWith('_phase')
      const anchor = phase ? 'phase' : 'session'
      const startAt = phase ? warning.phase_at : warning.session_at
      const format = (instant: string | undefined, targetZone: string) => phase && instant ? sendTimeLabel(instant, targetZone) : timeLabel(instant, targetZone)
      const timing = warning.code.startsWith('recipient_before_') ? `before the ${anchor} starts` : `at or after the ${anchor} starts`
      return `${warning.count} in ${zone} · The local send is ${timing}. Recipient send at ${format(warning.recipient_send_at, zone)} local time, school send at ${format(warning.school_send_at, schoolZone)} and ${anchor} start at ${format(startAt, schoolZone)} school time.`
    }
    case 'no_eligible_tick':
      return `No eligible send time in ${zone}${warning.count ? ` for ${warning.count} ${warning.count === 1 ? 'recipient' : 'recipients'}` : ''}.`
    case 'first_open_access_help':
      return warning.message ?? 'Learners who never open the course will not receive this email from the first course open trigger.'
  }
}

function signerLabel(signer: Entry['signer']) {
  if (!signer?.name) return `${signer?.label ?? 'Signer'} · not assigned`
  // A title often repeats the role label (or a school's name its School label): show each once.
  return [...new Set([signer.name, signer.title, signer.label].filter(Boolean))].join(' · ')
}

// Skipped recipients were addressed but not sent, as the email history shows.
function recipientsLabel(send: ManualSend) {
  const skipped = send.skipped_recipients ?? 0
  const addressed = send.recipients - skipped
  if (!skipped) return `${plural(send.recipients, 'recipient')} addressed`
  const skippedLabel = `${plural(skipped, 'recipient')} skipped (reason in Cohort email history)`
  return addressed ? `${plural(addressed, 'recipient')} addressed · ${skippedLabel}` : skippedLabel
}

function manualSendLabel(send: ManualSend) {
  const when = approvalFormat.format(new Date(send.confirmed_at))
  switch (send.state) {
    case 'planned':
    case 'active': return `Queued ${when}${send.recipients ? ` · ${recipientsLabel(send)}` : ' · Addressed at the next email run'}`
    case 'completed': return `Confirmed ${when} · ${recipientsLabel(send)}`
    case 'review_required': return `Confirmed ${when} · Needs review`
    case 'expired': return `Confirmed ${when} · Expired`
    case 'cancelled': return `Confirmed ${when} · Stopped`
  }
}

// What a confirmation produced. A replay reports the existing send's current state.
function manualSendNotice(name: string | undefined, send: ManualSend, replayed: boolean) {
  const email = name ?? 'This email'
  if (!replayed) return `${email} queued. Each eligible person gets their own email at the next email run in the send window.`
  switch (send.state) {
    case 'planned':
    case 'active': return `${email} was already queued. No second send was created.`
    case 'completed': return `${email} was already confirmed and sent. No second send was created.`
    case 'review_required': return `${email} was already confirmed and needs review before it sends. No second send was created.`
    case 'expired': return `${email} was already confirmed, and its send time has passed. No second send was created.`
    case 'cancelled': return `${email} was already confirmed, and that send was stopped. Confirm again to send the approved version.`
  }
}

// The server refused this request id for good, so the next confirmation needs a new one.
function definitelyRefused(status: number | undefined, code: string | undefined) {
  if (!status || status >= 500) return false
  return status !== 409 || code === 'request_reused'
}

function windowLabel(window: Timeline['send_window']) {
  const { weekdays, start_minute, end_minute } = window
  if (!weekdays || start_minute == null || end_minute == null) return 'Any day or time, subject to quiet hours'
  const time = (minute: number) => minute === 1440 ? 'end of day' : clockFormat.format(new Date(minute * 60_000))
  return `${weekdays.map((day) => capitalized(day.slice(0, 3))).join(', ')} · ${time(start_minute)}–${time(end_minute)}`
}

type SignerRole = NonNullable<Template['signer_role']>

function signerRoleDisplay(role: SignerRole): string {
  return role.label?.trim() || role.key
}

function signerRolesCollide(current?: SignerRole | null, available?: SignerRole | null): boolean {
  if (!current || !available || current.key === available.key) return false
  return signerRoleDisplay(current).toLowerCase() === signerRoleDisplay(available).toLowerCase()
}

function signerRoleLabel(role: SignerRole, disambiguate: boolean): string {
  const display = signerRoleDisplay(role)
  if (!disambiguate || display === role.key) return display
  return `${display} (${role.key})`
}

function TemplateVersion({ version, phases, current, disambiguateSignerRole = false }: {
  version: Template
  phases: Phase[]
  current: boolean
  disambiguateSignerRole?: boolean
}) {
  const audience = version.audience_rule
  return (
    <section className="min-w-0 space-y-2 rounded-xl border border-line bg-surface p-3">
      <h4 className="font-bold text-ink">{current ? 'Current' : 'Available'} · Version {version.version}</h4>
      <p className="break-words font-semibold text-ink">{version.subject}</p>
      <p className="max-h-48 overflow-auto break-words whitespace-pre-wrap text-sm text-ink-secondary">{version.body}</p>
      {version.trigger && <p className="text-sm">{ruleLabel(version.trigger, phases)}</p>}
      {version.cutoff_rule && <p className="text-sm">Cutoff · {ruleLabel(version.cutoff_rule, phases)}</p>}
      {audience && <p className="text-sm">{[
        audience.students && 'Learners', audience.include_pending_students && 'Pending learners', audience.staff && 'Staff',
        humanize(audience.progress_filter, COHORT_EMAIL_PROGRESS_FILTER_LABELS),
        audience.threshold_percent && `${audience.threshold_percent}% threshold`,
      ].filter(Boolean).join(' · ')}</p>}
      {version.signer_role && <p className="break-words text-sm">Sender role · {signerRoleLabel(version.signer_role, disambiguateSignerRole)}</p>}
      {version.category && <p className="text-sm">{version.category === 'optional' ? 'Optional' : 'Required logistics'}</p>}
      <p className="text-sm">{version.recipient_local ? 'Recipient’s local time for learners' : 'School time'}</p>
      {Boolean(version.variant_keys?.length) && <p className="break-words text-sm">Variants · {version.variant_keys?.join(', ')}</p>}
    </section>
  )
}

function ManualSendControls({ entry, sends, sendable, reviewing, disabled, onReview, onConfirm }: {
  entry: Entry
  sends: ManualSend[]
  sendable: boolean
  reviewing: boolean
  disabled: boolean
  onReview: (open: boolean) => void
  onConfirm: () => void
}) {
  const audience = entry.audience
  // An estimate of nobody leaves nothing to send, so there is nothing to confirm.
  const nobody = audience ? audience.students + audience.pending_students + audience.staff === 0 : false
  return (
    <div className="space-y-3 text-sm">
      {entry.signer && <p className="break-words text-ink-secondary">Signed by {signerLabel(entry.signer)}</p>}
      {sendable && !reviewing && <Button variant="secondary" disabled={disabled} onClick={() => onReview(true)}>
        <Send className="size-4" aria-hidden="true" /> Review and send
      </Button>}
      {sendable && reviewing && <div className="space-y-3 rounded-xl border border-line bg-surface-sunken p-3" role="group" aria-label={`Confirm ${entry.template?.name ?? 'manual email'}`}>
        {nobody ? <>
          <p className="font-bold text-ink">No one is eligible for {entry.template?.name ?? 'this email'} right now</p>
          <p className="text-ink-secondary">
            This email’s audience has 0 learners and 0 staff today, so there is nothing to send. Check the audience and progress
            settings, or try again after learners join or make progress.
          </p>
          <div className="flex flex-col gap-2 sm:flex-row">
            <Button variant="secondary" disabled={disabled} onClick={() => onReview(false)}>Close</Button>
          </div>
        </> : <>
          <p className="font-bold text-ink">Send {entry.template?.name ?? 'this email'} now?</p>
          <ul className="list-disc space-y-1 pl-5 text-ink-secondary">
            <li className="break-words">Signed by {signerLabel(entry.signer)}</li>
            <li>{audience
              ? `About ${plural(audience.students, 'learner')}${audience.pending_students ? `, ${plural(audience.pending_students, 'pending learner')}` : ''} and ${audience.staff} staff, including learners already enrolled`
              : 'Everyone eligible in this email’s audience, including learners already enrolled'}</li>
            <li>Each person gets their own copy of the approved email at the next email run in the send window.</li>
          </ul>
          <div className="flex flex-col gap-2 sm:flex-row">
            <Button disabled={disabled} onClick={onConfirm}>Confirm send</Button>
            <Button variant="secondary" disabled={disabled} onClick={() => onReview(false)}>Cancel</Button>
          </div>
        </>}
      </div>}
      {sends.length > 0 && <ul className="space-y-1 text-ink-secondary" aria-label="Confirmed sends">
        {sends.map((send) => <li key={send.id}>{manualSendLabel(send)}</li>)}
      </ul>}
    </div>
  )
}

export function CohortEmailTimeline({ cohortId, canEdit, refreshKey = 0, onTemplateAdopted, onApproved }: {
  cohortId: number
  canEdit: boolean
  refreshKey?: number
  onTemplateAdopted?: () => void
  onApproved?: () => void
}) {
  const [timeline, setTimeline] = useState<Timeline | null>(null)
  const [load, setLoad] = useState(0)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState<{ message: string; approvedRevision?: number } | null>(null)
  const [hidden, setHidden] = useState(false)
  const [working, setWorking] = useState(false)
  const [needsReload, setNeedsReload] = useState(false)
  const [acknowledged, setAcknowledged] = useState<string | null>(null)
  const [comparison, setComparison] = useState<string | null>(null)
  const [manualReview, setManualReview] = useState<string | null>(null)
  const manualAttempts = useRef(new Map<string, string>())
  const requestGeneration = useRef(0)

  useEffect(() => {
    const generation = ++requestGeneration.current
    const request = new AbortController()
    void api.getCohortEmailTimeline(cohortId, request.signal).then((result) => {
      if (request.signal.aborted || generation !== requestGeneration.current) return
      setTimeline(result.data)
      if (result.data) {
        const currentApproval = !result.data.needs_reapproval && result.data.last_approval?.active ? result.data.last_approval.revision : undefined
        setNotice((current) => current?.approvedRevision !== undefined && current.approvedRevision !== currentApproval ? null : current)
      }
      setError(result.data || result.errorCode === 'cohort_email_unavailable' ? '' : result.error || 'Could not load the email timeline.')
      setHidden(result.errorCode === 'cohort_email_unavailable')
      setNeedsReload(false)
      setAcknowledged(null)
      setComparison(null)
      setManualReview(null)
    })
    return () => request.abort()
  }, [cohortId, load, refreshKey])

  async function confirmManualSend(entry: Entry) {
    const revision = timeline?.last_approval?.revision
    if (!timeline || revision === undefined || working || needsReload || !canEdit) return
    // Each entry keeps its own unresolved confirmation, so retrying one after confirming another reuses its id.
    const attemptKey = `${cohortId}:${entry.key}`
    const requestId = manualAttempts.current.get(attemptKey) ?? newManualRequestId()
    manualAttempts.current.set(attemptKey, requestId)

    setWorking(true)
    setError('')
    setNotice(null)
    const result = await api.confirmCohortEmailManualSend(cohortId, {
      entry_key: entry.key, client_request_id: requestId, revision, activation_version: timeline.activation_version,
    })
    setWorking(false)
    if (!result.data) {
      setError(result.error || 'Could not queue the email.')
      // Keep the id unless the server definitively refused it. A changed schedule (409 draft_changed) can
      // follow a confirmation whose response was lost, and the server replays that one for the same id.
      if (definitelyRefused(result.status, result.errorCode)) manualAttempts.current.delete(attemptKey)
      if (result.status === 409 || result.errorCode === 'cohort_email_unavailable') setNeedsReload(true)
      return
    }
    manualAttempts.current.delete(attemptKey)
    const send = result.data.manual_send
    // An older load still in flight must not replace the confirmed history.
    requestGeneration.current += 1
    setManualReview(null)
    setTimeline((current) => current && {
      ...current, manual_sends: [send, ...(current.manual_sends ?? []).filter(({ id }) => id !== send.id)],
    })
    setNotice({ message: manualSendNotice(entry.template?.name, send, result.data.replayed) })
  }

  async function updateSchedule(entry?: Entry) {
    if (!timeline?.draft_fingerprint || working || needsReload || !canEdit) return
    const review = { draft_fingerprint: timeline.draft_fingerprint, activation_version: timeline.activation_version }
    if (entry && !entry.newer_template) return

    setWorking(true)
    setError('')
    setNotice(null)
    const result = entry?.newer_template
      ? await api.adoptCohortEmailTemplate(cohortId, { ...review, entry_key: entry.key, template_version_id: entry.newer_template.id })
      : await api.approveCohortEmailSchedule(cohortId, { ...review, acknowledge_date_shift_warnings: acknowledged === review.draft_fingerprint })
    setWorking(false)
    if (!result.data) {
      setError(result.error || 'Could not save the email schedule.')
      if (result.status === 409 || result.errorCode === 'cohort_email_unavailable') setNeedsReload(true)
      return
    }
    requestGeneration.current += 1
    const updated = result.data
    setTimeline((current) => ({ ...updated, manual_sends: updated.manual_sends ?? current?.manual_sends }))
    setError('')
    setHidden(false)
    setNeedsReload(false)
    setAcknowledged(null)
    setComparison(null)
    if (entry) {
      setNotice({ message: 'Template adopted. Review the updated timeline before approving.' })
      onTemplateAdopted?.()
    } else {
      onApproved?.()
      const revision = result.data.last_approval?.revision
      if (revision !== undefined) setNotice({ message: `Revision ${revision} approved.`, approvedRevision: revision })
    }
  }

  function reload() {
    setTimeline(null)
    setError('')
    setLoad((attempt) => attempt + 1)
  }

  if (hidden) return null
  const timingWarnings = timeline?.entries.flatMap(({ warnings }) => warnings) ?? []
  const timingWarning = timingWarnings.some(({ code }) => reviewableTimingWarningCodes.has(code))
  const hasUnreachableWindow = timingWarnings.some(({ code }) => code === 'no_eligible_tick')
  const approval = timeline?.last_approval

  return (
    <section id="email-timeline" tabIndex={-1} aria-labelledby="email-timeline-heading" className="app-surface min-w-0 scroll-mt-20 space-y-5 p-5 sm:p-6">
      <header className="flex flex-wrap items-start justify-between gap-3">
        <div className="flex items-start gap-3">
          <CalendarClock className="mt-1 size-5 shrink-0 text-ink-secondary" aria-hidden="true" />
          <div>
            <h2 id="email-timeline-heading" className="text-lg font-bold text-ink">Cohort email timeline</h2>
            {timeline && <p className="mt-1 text-sm text-ink-secondary">
              {approval?.active ? `Revision ${approval.revision} approved` : timeline.needs_reapproval ? 'Needs reapproval' : 'Awaiting approval'}
              {!canEdit && ' · Read only'}
            </p>}
          </div>
        </div>
        {timeline && <Button variant="secondary" onClick={reload} disabled={working}>Refresh timeline</Button>}
      </header>

      {error && <div role="alert" className="space-y-3 rounded-xl bg-danger-soft p-3 text-sm text-danger-ink">
        <p>{error}</p>
        {(!timeline || needsReload) && <Button variant="secondary" onClick={reload}>Review latest timeline</Button>}
      </div>}
      {timeline && notice && <p role="status" className="rounded-xl border border-line px-3 py-2 text-sm font-semibold text-ink">{notice.message}</p>}
      {!timeline && !error && <p role="status" className="text-sm text-ink-muted">Loading email timeline…</p>}

      {timeline && <>
        <div className="grid gap-3 rounded-xl border border-line bg-surface-sunken p-4 text-sm sm:grid-cols-2">
          <div>
            <p className="font-semibold text-ink">Cohort dates</p>
            <p className="mt-1 text-ink-secondary">{dateLabel(timeline.cohort_start)} – {dateLabel(timeline.cohort_end)}</p>
          </div>
          <div>
            <p className="font-semibold text-ink">School calendar · {timeline.school_time_zone}</p>
            <p className="mt-1 text-ink-secondary">{windowLabel(timeline.send_window)}</p>
          </div>
          {timeline.phases.map((phase) => <div key={phase.key} className="min-w-0">
            <p className="break-words font-semibold text-ink">{phase.label}</p>
            <p className="mt-1 text-ink-secondary">{dateLabel(phase.start_date)} – {dateLabel(phase.end_date)}</p>
          </div>)}
        </div>

        {timeline.inactivity_reminder_overlap && <p className="rounded-xl border border-line p-4 text-sm text-ink-secondary">
          Inactivity reminders and the progress follow-up email both run. Each keeps its own settings and copy.
        </p>}

        {timeline.changes.length > 0 && <div className="space-y-2 rounded-xl border border-line p-4 text-sm">
          <h3 className="font-bold text-ink">Changes since last approval</h3>
          <ul className="space-y-2">
            {timeline.changes.map((change) => <li key={change.key} className="break-words text-ink-secondary">
              <span className="font-semibold text-ink">{change.name}</span> · {capitalized(change.kind)}
              {change.previous_date !== change.date && ` · ${dateLabel(change.previous_date)} → ${dateLabel(change.date)}`}
              {change.previous_version !== change.version && ` · v${change.previous_version ?? '—'} → v${change.version ?? '—'}`}
              {change.kind === 'changed' && change.previous_date === change.date && change.previous_version === change.version && ' · Schedule inputs changed'}
            </li>)}
          </ul>
        </div>}

        {timeline.validation_errors.length > 0 && <div className="space-y-2 rounded-xl bg-danger-soft p-4 text-sm text-danger-ink">
          <h3 className="font-bold">Resolve before approval</h3>
          <ul className="list-disc space-y-1 pl-5">
            {timeline.validation_errors.map((issue, index) => <li key={`${issue.path}:${issue.code}:${index}`}>{issue.message}</li>)}
          </ul>
        </div>}

        <ol className="divide-y divide-line border-y border-line">
          {timeline.entries.map((entry) => <li key={entry.key} className="grid min-w-0 gap-3 py-4 sm:grid-cols-[8rem_minmax(0,1fr)]">
            <p className="text-sm font-semibold text-ink">
              {entry.date ? dateLabel(entry.date) : entry.trigger && fixedDateRules.has(entry.trigger.kind) ? 'Date unresolved' : 'Event based'}
            </p>
            <div className="min-w-0 space-y-2">
              <h3 className="break-words font-bold text-ink">{entry.template?.name ?? entry.key}
                {entry.template && <span className="ml-2 text-sm font-medium text-ink-muted">v{entry.template.version}</span>}
              </h3>
              <p className="text-sm text-ink-secondary">{ruleLabel(entry.trigger, timeline.phases)}</p>
              {entry.template && entry.trigger?.kind !== 'manual' && <dl className="grid gap-2 text-sm sm:grid-cols-2">
                <div><dt className="font-semibold text-ink">Send time</dt><dd className="text-ink-secondary">
                  {entry.recipient_local ? `Recipient’s local time for learners · ${timeline.school_time_zone} fallback` : timeline.school_time_zone}
                </dd></div>
                <div><dt className="font-semibold text-ink">Cutoff</dt><dd className="text-ink-secondary">
                  {entry.cutoff ? `End of ${dateLabel(entry.cutoff)} on the school calendar` : entry.template.cutoff_rule?.kind === 'first_eligible_day' || !entry.template.cutoff_rule
                    ? 'End of the first eligible day' : 'Date required'}
                  {timeline.cohort_start && (entry.template.audience_rule?.include_pending_students || Boolean(entry.audience?.pending_students)) &&
                    <p>Pending learners can receive this email only before {dateLabel(timeline.cohort_start)}.</p>}
                </dd></div>
                {entry.late_joiner_policy && <div><dt className="font-semibold text-ink">Late enrollments</dt><dd className="text-ink-secondary">
                  {entry.late_joiner_policy === 'catch_up' ? 'Catch up before the cutoff' : 'Skip if enrollment is at or after the scheduled send'}
                </dd></div>}
                <div><dt className="font-semibold text-ink">Estimated audience</dt><dd className="text-ink-secondary">{entry.audience
                  ? `${plural(entry.audience.students, 'learner')} · ${entry.audience.pending_students} pending · ${entry.audience.staff} staff`
                  : 'Unavailable'}</dd></div>
                <div><dt className="font-semibold text-ink">Category</dt><dd className="break-words text-ink-secondary">
                  {entry.category === 'optional' ? 'Optional' : 'Required logistics'}
                  {Boolean(entry.variants?.length) && ` · Variants ${entry.variants?.join(', ')}`}
                </dd></div>
              </dl>}
              {Boolean(entry.send_projections?.some(({ send_at }) => send_at)) && <details className="text-sm text-ink-secondary">
                <summary className="min-h-11 cursor-pointer py-3 font-semibold text-ink">Projected send times</summary>
                <ul className="space-y-2 py-2">
                  {entry.send_projections?.map(({ zone, count, send_at }) => send_at && <li className="break-words" key={zone}>
                    <span className="font-semibold text-ink">{zone} · {count} {count === 1 ? 'recipient' : 'recipients'}</span>
                    <p><time dateTime={send_at}>{sendTimeLabel(send_at, zone)}</time> local</p>
                    {zone !== timeline.school_time_zone && <p><time dateTime={send_at}>{sendTimeLabel(send_at, timeline.school_time_zone)}</time> at school</p>}
                  </li>)}
                </ul>
              </details>}
              {entry.warnings.map((warning, index) => <p key={`${warning.code}:${warning.zone ?? index}`} className="rounded-xl bg-surface-sunken p-3 text-sm text-ink-secondary">
                {warningLabel(warning, timeline.school_time_zone)}
              </p>)}
              {entry.template && entry.trigger?.kind === 'manual' && <ManualSendControls entry={entry}
                sends={(timeline.manual_sends ?? []).filter(({ entry_key }) => entry_key === entry.key)}
                sendable={canEdit && Boolean(approval?.active) && !timeline.changes.some(({ key }) => key === entry.key)}
                reviewing={manualReview === entry.key} disabled={working || needsReload}
                onReview={(open) => {
                  setManualReview(open ? entry.key : null)
                }}
                onConfirm={() => void confirmManualSend(entry)} />}
              {canEdit && entry.template && entry.newer_template && <>
                <Button variant="secondary" aria-expanded={comparison === entry.key} disabled={working || needsReload}
                  onClick={() => setComparison(comparison === entry.key ? null : entry.key)}>
                  {comparison === entry.key ? 'Close comparison' : `Compare version ${entry.newer_template.version}`}
                </Button>
                {comparison === entry.key && (() => {
                  const disambiguateSignerRole = signerRolesCollide(entry.template.signer_role, entry.newer_template.signer_role)
                  return (
                    <div className="space-y-3 rounded-xl bg-surface-sunken p-3 text-ink-secondary">
                      <div className="grid gap-3 md:grid-cols-2">
                        <TemplateVersion version={entry.template} phases={timeline.phases} current disambiguateSignerRole={disambiguateSignerRole} />
                        <TemplateVersion version={entry.newer_template} phases={timeline.phases} current={false} disambiguateSignerRole={disambiguateSignerRole} />
                      </div>
                      <Button variant="secondary" disabled={working || needsReload} onClick={() => void updateSchedule(entry)}>
                        Adopt version {entry.newer_template.version}
                      </Button>
                    </div>
                  )
                })()}
              </>}
            </div>
          </li>)}
        </ol>

        {timeline.entries.length === 0 && <p className="text-sm text-ink-secondary">No emails are in this cohort’s sequence.</p>}

        {(approval || (canEdit && timeline.can_approve)) && <footer className="flex flex-col gap-3 sm:items-start">
          {approval && <p className="text-sm text-ink-secondary">
            Revision {approval.revision} approved {approvalFormat.format(new Date(approval.approved_at))}
          </p>}
          {canEdit && timeline.can_approve && <>
            {hasUnreachableWindow && <p className="text-sm text-ink-secondary">
              Review the send windows above. Some zones have no eligible send time under the current rules.
            </p>}
            {timingWarning && <label className="flex min-h-11 items-center gap-2 text-sm font-semibold text-ink">
              <input type="checkbox" checked={acknowledged === timeline.draft_fingerprint} onChange={(event) => setAcknowledged(event.target.checked ? timeline.draft_fingerprint : null)} />
              I reviewed how recipient time zones affect delivery timing.
            </label>}
            <Button disabled={working || needsReload || (timingWarning && acknowledged !== timeline.draft_fingerprint)}
              onClick={() => void updateSchedule()}>
              Approve reviewed schedule
            </Button>
          </>}
        </footer>}
      </>}
    </section>
  )
}
