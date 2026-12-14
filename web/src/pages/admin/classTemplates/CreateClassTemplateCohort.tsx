import { useEffect, useId, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { Modal } from '../../../components/shared/Modal'
import { LoadingSpinner } from '../../../components/shared/LoadingSpinner'
import { RecordLink } from '../../../components/shared/RecordLink'
import { Button } from '../../../components/ui/Button'
import { api } from '../../../lib/api'
import { formatDateTimeRange, formatShortDate } from '../../../lib/format'
import { TERMS } from '../../../lib/glossary'
import { timeZoneDescriptionWithLabel } from '../../../lib/schoolTime'
import type { components } from '../../../types/api.generated'

type Library = components['schemas']['ClassTemplateLibrary']
type Clone = components['schemas']['AuthoringCloneResult']['clone']
type Template = components['schemas']['ClassTemplate']
type DraftSetup = components['schemas']['ClassTemplateCohortSetup']

export const DELIVERY_LABELS = { program: TERMS.liveProgram, guided: TERMS.smallClassDelivery, self_paced: TERMS.selfPaced }

export interface ClassTemplateCohortDialogProps {
  onClose: (created?: Clone) => void
  onCloned: (cohort: Clone) => Promise<void>
}

export function CreateClassTemplateCohort({ onClose, onCloned }: ClassTemplateCohortDialogProps) {
  const templateInputId = useId()
  const [library, setLibrary] = useState<Library | null>(null)
  const [loadingError, setLoadingError] = useState('')
  const [loadAttempt, setLoadAttempt] = useState(0)
  const [templateId, setTemplateId] = useState(0)
  const [saving, setSaving] = useState(false)
  const [created, setCreated] = useState<Clone | null>(null)
  const resultSummary = useRef<HTMLParagraphElement>(null)
  const submissionsByTemplate = useRef(new Map<number, { signature: string; id: string }>())
  const template = library?.templates.find(item => item.id === templateId)

  function getClientRequestId(forTemplateId: number, signature: string) {
    const existing = submissionsByTemplate.current.get(forTemplateId)
    if (existing?.signature === signature) return existing.id
    const next = { signature, id: crypto.randomUUID() }
    submissionsByTemplate.current.set(forTemplateId, next)
    return next.id
  }

  useEffect(() => {
    let active = true
    void api.getClassTemplates().then(result => {
      if (!active) return
      if (result.data) {
        setLibrary(result.data)
        setTemplateId(result.data.templates[0]?.id ?? 0)
      } else {
        setLoadingError(result.error || 'Could not load class templates.')
      }
    })
    return () => { active = false }
  }, [loadAttempt])

  useEffect(() => {
    if (created) resultSummary.current?.focus()
  }, [created])

  return (
    <Modal open title={created ? 'Draft cohort created' : 'Start from a class template'} onClose={() => { if (!saving) onClose(created ?? undefined) }}>
      {created ? (
        <div className="space-y-5">
          <p ref={resultSummary} tabIndex={-1} className="text-sm text-ink-secondary"><strong className="break-words">{created.name}</strong> starts with an empty roster.</p>
          {created.class_setup && <DraftSetupSummary cohortId={created.id} cohortName={created.name} setup={created.class_setup} />}
          <Button onClick={() => void onCloned(created)}>Open cohort</Button>
        </div>
      ) : !library ? (
        loadingError
          ? <div className="space-y-3"><p role="alert" className="text-danger-ink">{loadingError}</p>
            <Button variant="secondary" onClick={() => { setLoadingError(''); setLoadAttempt(count => count + 1) }}>Retry</Button></div>
          : <LoadingSpinner message="Loading class templates…" />
      ) : !template ? (
        <div className="space-y-3">
          <p className="text-sm text-ink-secondary">Save a template in school settings to start a cohort from it.</p>
          <Link className="app-link inline-flex min-h-11 items-center font-semibold" to="/admin/settings?tab=class-templates" onClick={() => onClose()}>Manage class templates</Link>
        </div>
      ) : (
        <div className="space-y-4">
          <div>
            <label htmlFor={templateInputId} className="block text-sm font-semibold text-ink-secondary">Class template</label>
            <select id={templateInputId} className="app-control mt-1 min-h-11 w-full" disabled={saving} value={template.id} onChange={event => setTemplateId(Number(event.target.value))}>
              {library.templates.map(item => <option key={item.id} value={item.id}>{item.name} · v{item.version}</option>)}
            </select>
          </div>
          <TemplateCohortForm
            key={template.id}
            template={template}
            library={library}
            saving={saving}
            setSaving={setSaving}
            getClientRequestId={getClientRequestId}
            onCreated={setCreated}
            onClose={onClose}
          />
        </div>
      )}
    </Modal>
  )
}

function findChatPreviewIssues(chat: Defaults['chat'], courseDelivery: Defaults['course_delivery']): string[] {
  if (chat.length === 0) {
    return ['No Class chat conversations are configured on this template. Missing defaults will be flagged for review.']
  }

  const groups = new Map<string, Defaults['chat']>()
  for (const row of chat) {
    const label = row.label.trim()
    if (!label) continue
    const key = label.toLowerCase()
    groups.set(key, [...(groups.get(key) ?? []), row])
  }

  const warnings: string[] = []
  let hasSurvivingLearnerChannel = false
  for (const entries of groups.values()) {
    const label = entries[0].label.trim()
    const visibilities = new Set(entries.map(item => item.visibility))
    if (entries.length > 1) {
      if (visibilities.size > 1) {
        warnings.push(`Multiple conversations are configured as "${label}" with conflicting visibility settings and will be flagged for review.`)
        continue
      }
      warnings.push(`Duplicate conversation name "${label}" will create one conversation and be flagged for review.`)
    }
    if (visibilities.has('cohort')) {
      hasSurvivingLearnerChannel = true
    }
  }
  if (courseDelivery === 'self_paced' && hasSurvivingLearnerChannel) {
    warnings.push("Learners can't see Class chat until peer space is turned on in cohort settings for this self-paced cohort.")
  }
  return warnings
}

type Defaults = Template['defaults']

function TemplateCohortForm({ template, library, saving, setSaving, getClientRequestId, onCreated, onClose }: {
  template: Template
  library: Library
  saving: boolean
  setSaving: (saving: boolean) => void
  getClientRequestId: (templateId: number, signature: string) => string
  onCreated: (cohort: Clone) => void
  onClose: () => void
}) {
  const roleInputPrefix = useId()
  const [error, setError] = useState('')
  const [staff, setStaff] = useState<Record<string, number>>({})
  const [confirmed, setConfirmed] = useState(false)
  const inFlight = useRef(false)
  const defaults = template.defaults
  const hasStaff = Object.values(staff).some(Boolean)
  const chatPreviewIssues = findChatPreviewIssues(defaults.chat, defaults.course_delivery)

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (inFlight.current) return

    const form = new FormData(event.currentTarget)
    const end = String(form.get('end_date') || '')
    const options = {
      name: String(form.get('name') || '').trim(),
      start_date: String(form.get('start_date') || ''),
      ...(end && { end_date: end }),
      dates: Object.fromEntries(defaults.date_inputs.flatMap(row => {
        const date = String(form.get(`date:${row.key}`) || '')
        return date ? [[row.key, date]] : []
      })),
      staff: Object.fromEntries(Object.entries(staff).filter(([, id]) => id)),
      staff_confirmed: confirmed,
    }
    const clientRequestId = getClientRequestId(template.id, JSON.stringify(options))
    inFlight.current = true
    setSaving(true)
    setError('')
    try {
      const result = await api.createCohortFromTemplate(template.id, { ...options, client_request_id: clientRequestId })
      if (result.data) onCreated(result.data.clone)
      else setError(result.error || 'Could not create the draft cohort. Try again.')
    } finally {
      inFlight.current = false
      setSaving(false)
    }
  }

  return (
    <form className="space-y-4" onSubmit={submit}>
      <p className="text-sm text-ink-secondary">{DELIVERY_LABELS[defaults.course_delivery]} · {timeZoneDescriptionWithLabel(library.time_zone)}</p>
      {error && <p className="rounded-xl bg-danger-soft p-3 text-sm text-danger-ink" role="alert">{error}</p>}
      <fieldset disabled={saving} className="space-y-4">
        <label className="block text-sm font-semibold text-ink-secondary">
          Cohort name<input className="app-control mt-1 min-h-11 w-full" name="name" maxLength={120} required />
        </label>
        <div className="grid gap-3 sm:grid-cols-2">
          <label className="text-sm font-semibold text-ink-secondary">
            Start date<input className="app-control mt-1 min-h-11 w-full" type="date" name="start_date" required />
          </label>
          <label className="text-sm font-semibold text-ink-secondary">
            {defaults.end ? 'Override end date' : 'End date'}<input className="app-control mt-1 min-h-11 w-full" type="date" name="end_date" />
          </label>
          {defaults.date_inputs.map(row => <label key={row.key} className="break-words text-sm font-semibold text-ink-secondary">
            {row.label}<input className="app-control mt-1 min-h-11 w-full" type="date" name={`date:${row.key}`} />
          </label>)}
        </div>
        {(defaults.date_inputs.some(row => row.required) || defaults.require_end_date) &&
          <p className="text-sm text-ink-secondary">You can leave dates you still need to confirm for setup.</p>}
        {defaults.roles.length > 0 && <div className="space-y-3 rounded-xl border border-line p-3">
          <h3 className="text-sm font-bold text-ink">Teaching team</h3>
          {defaults.roles.map(role => <div key={role.key}>
            <label htmlFor={`${roleInputPrefix}-${role.key}`} className="block break-words text-sm font-semibold text-ink-secondary">
              {role.label}{role.required ? '' : ' (optional)'}
            </label>
            <select id={`${roleInputPrefix}-${role.key}`} className="app-control mt-1 min-h-11 w-full" value={staff[role.key] || 0} onChange={event => {
              setStaff(current => ({ ...current, [role.key]: Number(event.target.value) }))
              setConfirmed(false)
            }}>
              <option value={0}>Assign later</option>
              {library.staff.map(person => <option key={person.id} value={person.id}>{person.name} · {person.role}</option>)}
            </select>
          </div>)}
          {hasStaff && <label className="flex min-h-11 items-center gap-2 text-sm font-medium">
            <input type="checkbox" className="size-4 shrink-0" required checked={confirmed} onChange={event => setConfirmed(event.target.checked)} />
            I confirm the selected staff for this cohort
          </label>}
        </div>}
        <div className="space-y-2 rounded-xl border border-line p-3">
          <h3 className="text-sm font-bold text-ink">Class chat</h3>
          {defaults.chat.length > 0 && (
            <ul className="space-y-1 text-sm text-ink-secondary">
              {defaults.chat.map(row => (
                <li key={row.key} className="flex flex-wrap items-center justify-between gap-2">
                  <span className="min-w-0 break-words font-medium text-ink">{row.label}</span>
                  <span className="text-xs">{row.visibility === 'staff' ? 'Staff only' : 'Learners and staff'}</span>
                </li>
              ))}
            </ul>
          )}
          {chatPreviewIssues.length > 0 && (
            <ul role="status" className="list-disc space-y-1 rounded-xl border border-warning-line bg-warning-soft py-2.5 pr-3 pl-7 text-xs text-warning-ink">
              {chatPreviewIssues.map(issue => <li key={issue} className="break-words">{issue}</li>)}
            </ul>
          )}
        </div>
      </fieldset>
      <div className="flex flex-wrap gap-2">
        <Button disabled={saving || (hasStaff && !confirmed)} type="submit">{saving ? 'Creating…' : 'Create draft cohort'}</Button>
        <Button disabled={saving} variant="secondary" onClick={onClose}>Cancel</Button>
      </div>
    </form>
  )
}

export function DraftSetupSummary({ cohortId, cohortName, setup, copiedWithEmail = false }: {
  cohortId: number
  cohortName: string
  setup: DraftSetup
  // Set when a running cohort was copied while cohort email is on for the school.
  copiedWithEmail?: boolean
}) {
  return (
    <div className="space-y-4 text-sm text-ink-secondary">
      {setup.source && <p>From <strong className="break-words">{setup.source.name}</strong>, version {setup.source.version}.</p>}
      {setup.setup_needed.length > 0 && <div className="rounded-xl border border-line p-3">
        <h3 className="font-bold text-ink">Still needed</h3>
        <ul className="mt-1 list-disc space-y-1 break-words pl-5">{setup.setup_needed.map(item => <li key={item.key}>{item.label}</li>)}</ul>
      </div>}
      {setup.phases.length > 0 && <div>
        <h3 className="font-bold text-ink">Phases</h3>
        <ul className="mt-1 space-y-1">{setup.phases.map(phase => <li key={phase.key} className="break-words">
          {phase.label} · {formatShortDate(phase.start_date, 'Start date needed')}{phase.end_date ? ` – ${formatShortDate(phase.end_date)}` : ''}
        </li>)}</ul>
      </div>}
      {setup.sessions.length > 0 && <div>
        <h3 className="font-bold text-ink">Staff-only draft sessions</h3>
        <ul className="mt-1 divide-y divide-line">{setup.sessions.map(session => <li key={session.id} className="space-y-0.5 break-words py-2">
          <p className="font-semibold text-ink">{session.title}</p>
          <p>{session.event_kind === 'live_class' ? 'Live class' : 'Office hours'} · {session.recurrence === 'weekly' ? 'Weekly' : 'One time'}</p>
          <p>{session.starts_at && session.ends_at ? formatDateTimeRange(session.starts_at, session.ends_at, 'Date and time needed', setup.time_zone) : 'Date and time needed'}</p>
        </li>)}</ul>
      </div>}
      {setup.chat && (setup.chat.channels.length > 0 || setup.chat.issues.length > 0) && (
        <div className="space-y-2">
          <h3 className="font-bold text-ink">Class chat</h3>
          {setup.chat.channels.length > 0 && (
            <ul className="divide-y divide-line rounded-xl border border-line">
              {setup.chat.channels.map(channel => (
                <li key={channel.id} className="flex min-h-11 flex-wrap items-center justify-between gap-2 px-3 py-1">
                  <RecordLink
                    record={{ type: 'channel', id: channel.id, view: 'record' }}
                    returnLabel={cohortName}
                    variant="plain"
                    touchTarget
                    className="min-w-0 break-words font-semibold text-ink"
                  >
                    {channel.name}
                  </RecordLink>
                  <span className="text-xs font-medium text-ink-secondary">
                    {channel.visibility === 'staff_only' ? 'Staff only' : 'Learners and staff'}
                  </span>
                </li>
              ))}
            </ul>
          )}
          {setup.chat.issues.length > 0 && (
            <div role="status" className="rounded-xl border border-warning-line bg-warning-soft p-3 text-warning-ink">
              <p className="font-semibold">Class chat needs review</p>
              <ul className="mt-1 list-disc space-y-1 break-words pl-5">
                {setup.chat.issues.map(issue => (
                  <li key={issue.key}>
                    <span>{issue.reason}</span>
                    {issue.code === 'self_paced_peer_space_disabled' && (
                      <span className="block">
                        <RecordLink
                          record={{ type: 'cohort', id: cohortId, tab: 'settings' }}
                          variant="app"
                          touchTarget
                          className="font-semibold"
                        >
                          Open cohort settings
                        </RecordLink>
                      </span>
                    )}
                  </li>
                ))}
              </ul>
            </div>
          )}
        </div>
      )}
      {(setup.email || copiedWithEmail) && <div className="space-y-1">
        {setup.email ? <p>
          <strong className="text-ink">Cohort email</strong> · {setup.email.emails === 1 ? '1 email' : `${setup.email.emails} emails`} from the template, saved as a draft.
          Choose signers and approve the schedule before anything is sent.
        </p> : <p>
          <strong className="text-ink">Cohort email</strong> · {setup.source
            ? 'Review the email defaults saved with the source’s class template.'
            : 'An ordinary cohort can inherit the school’s default emails.'}
        </p>}
        {copiedWithEmail && <p>The copied cohort’s own email edits weren’t copied.</p>}
        <RecordLink record={{ type: 'cohort', id: cohortId, tab: 'communication' }} variant="app" touchTarget className="font-semibold">
          Review cohort email
        </RecordLink>
      </div>}
      {setup.meetings && <p><strong className="text-ink">Meetings</strong> · {setup.meetings.duration_minutes ? `${setup.meetings.duration_minutes} min · ` : ''}{setup.meetings.weeks ? `${setup.meetings.weeks} weeks · ` : ''}Host needed</p>}
      {setup.attendance.attendance_absence_threshold !== undefined &&
        <p><strong className="text-ink">Attendance</strong> · Absence threshold {setup.attendance.attendance_absence_threshold}</p>}
      {setup.attendance.attendance_lates_per_absence !== undefined &&
        <p><strong className="text-ink">Attendance</strong> · {setup.attendance.attendance_lates_per_absence} lates per absence</p>}
      {setup.reminders.learner_nudges !== undefined &&
        <p><strong className="text-ink">Learner reminders</strong> · {setup.reminders.learner_nudges ? 'On when enabled for the school' : 'Off'}</p>}
    </div>
  )
}
