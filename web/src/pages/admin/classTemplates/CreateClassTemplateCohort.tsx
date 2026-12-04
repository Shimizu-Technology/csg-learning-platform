import { useEffect, useId, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { Modal } from '../../../components/shared/Modal'
import { LoadingSpinner } from '../../../components/shared/LoadingSpinner'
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
  const template = library?.templates.find(item => item.id === templateId)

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
          {created.class_setup && <DraftSetupSummary setup={created.class_setup} />}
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
          <TemplateCohortForm key={template.id} template={template} library={library} saving={saving} setSaving={setSaving} onCreated={setCreated} onClose={onClose} />
        </div>
      )}
    </Modal>
  )
}

function TemplateCohortForm({ template, library, saving, setSaving, onCreated, onClose }: {
  template: Template
  library: Library
  saving: boolean
  setSaving: (saving: boolean) => void
  onCreated: (cohort: Clone) => void
  onClose: () => void
}) {
  const roleInputPrefix = useId()
  const [error, setError] = useState('')
  const [staff, setStaff] = useState<Record<string, number>>({})
  const [confirmed, setConfirmed] = useState(false)
  const submission = useRef<{ signature: string; id: string } | null>(null)
  const inFlight = useRef(false)
  const defaults = template.defaults
  const hasStaff = Object.values(staff).some(Boolean)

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
    const signature = JSON.stringify(options)
    if (submission.current?.signature !== signature) submission.current = { signature, id: crypto.randomUUID() }
    inFlight.current = true
    setSaving(true)
    setError('')
    try {
      const result = await api.createCohortFromTemplate(template.id, { ...options, client_request_id: submission.current.id })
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
      </fieldset>
      <div className="flex flex-wrap gap-2">
        <Button disabled={saving || (hasStaff && !confirmed)} type="submit">{saving ? 'Creating…' : 'Create draft cohort'}</Button>
        <Button disabled={saving} variant="secondary" onClick={onClose}>Cancel</Button>
      </div>
    </form>
  )
}

function DraftSetupSummary({ setup }: { setup: DraftSetup }) {
  return (
    <div className="space-y-4 text-sm text-ink-secondary">
      <p>From <strong className="break-words">{setup.source.name}</strong>, version {setup.source.version}.</p>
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
