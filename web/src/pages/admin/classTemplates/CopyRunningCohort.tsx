import { useEffect, useId, useRef, useState } from 'react'
import { LoadingSpinner } from '../../../components/shared/LoadingSpinner'
import { Modal } from '../../../components/shared/Modal'
import { RecordLink } from '../../../components/shared/RecordLink'
import { Button } from '../../../components/ui/Button'
import { api } from '../../../lib/api'
import { timeZoneDescriptionWithLabel } from '../../../lib/schoolTime'
import type { components } from '../../../types/api.generated'
import { DraftSetupSummary, type ClassTemplateCohortDialogProps } from './CreateClassTemplateCohort'

type Library = components['schemas']['ClassTemplateLibrary']
type Clone = components['schemas']['AuthoringCloneResult']['clone']

const roleLabels = { admin: 'Admin', instructor: 'Instructor' }

export function CopyRunningCohort({ source, onClose, onCloned }: ClassTemplateCohortDialogProps & {
  source: { id: number; name: string }
}) {
  const formId = useId()
  const confirmationHintId = useId()
  const [library, setLibrary] = useState<Library | null>(null)
  const [attempt, setAttempt] = useState(0)
  const [loadError, setLoadError] = useState('')
  const [error, setError] = useState('')
  const [staffIds, setStaffIds] = useState<number[]>([])
  const [confirmed, setConfirmed] = useState(false)
  const [saving, setSaving] = useState(false)
  const [created, setCreated] = useState<Clone | null>(null)
  const [startDate, setStartDate] = useState('')
  const resultHeading = useRef<HTMLParagraphElement>(null)
  const inFlight = useRef(false)
  const requestIds = useRef(new Map<string, string>())
  const confirmationHint = staffIds.length
    ? 'Confirm the selected staff to continue.'
    : 'Confirm you’ll assign staff later to continue.'

  useEffect(() => {
    let active = true
    void api.getClassTemplates().then(result => {
      if (!active) return
      if (result.data) setLibrary(result.data)
      else setLoadError(result.error || 'Could not load current staff.')
    }).catch(() => {
      if (active) setLoadError('Could not load current staff.')
    })
    return () => { active = false }
  }, [attempt])

  useEffect(() => {
    if (created) resultHeading.current?.focus()
  }, [created])

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (inFlight.current || !confirmed) return
    const form = new FormData(event.currentTarget)
    const name = String(form.get('name') || '').trim()
    if (!name) {
      setError('Enter a cohort name.')
      return
    }

    const options = {
      name,
      start_date: startDate,
      end_date: String(form.get('end_date') || '') || undefined,
      staff_ids: [...staffIds].sort((a, b) => a - b),
      staff_confirmed: confirmed,
    }
    const signature = JSON.stringify(options)
    const id = requestIds.current.get(signature) ?? crypto.randomUUID()
    requestIds.current.set(signature, id)
    inFlight.current = true
    setSaving(true)
    setError('')
    try {
      const result = await api.cloneAuthoring('cohorts', source.id, { ...options, client_request_id: id })
      if (result.data) setCreated(result.data.clone)
      else setError(result.error || 'Could not copy the cohort. Try again.')
    } catch {
      setError('Could not copy the cohort. Try again.')
    } finally {
      inFlight.current = false
      setSaving(false)
    }
  }

  return (
    <Modal
      open
      title={created ? 'Draft cohort created' : 'Copy cohort setup'}
      onClose={() => { if (!saving) onClose(created ?? undefined) }}
      footer={library && !created && (
        <>
          <p id={confirmationHintId} role="status" className="text-sm text-ink-secondary not-empty:mb-2">
            {!confirmed && confirmationHint}
          </p>
          <div className="flex flex-wrap gap-2">
            <Button type="submit" form={formId} disabled={saving || !confirmed} aria-describedby={!confirmed ? confirmationHintId : undefined}>
              {saving ? 'Copying…' : 'Create draft cohort'}
            </Button>
            <Button variant="secondary" disabled={saving} onClick={() => onClose()}>Cancel</Button>
          </div>
        </>
      )}
    >
      {created ? (
        <div className="space-y-4">
          <p ref={resultHeading} tabIndex={-1} className="break-words text-sm text-ink-secondary">
            <RecordLink record={{ type: 'cohort', id: created.id }} peek={false} onClick={event => {
              if (!event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey) {
                event.preventDefault()
                void onCloned(created)
              }
            }}>{created.name}</RecordLink> starts with an empty roster and checkout off.
          </p>
          {created.class_setup && <DraftSetupSummary cohortId={created.id} cohortName={created.name} setup={created.class_setup} copiedWithEmail={!!library?.email} />}
          <Button onClick={() => void onCloned(created)}>Open cohort</Button>
        </div>
      ) : !library ? (
        loadError
          ? <div className="space-y-3"><p role="alert" className="text-danger-ink">{loadError}</p>
            <Button variant="secondary" onClick={() => { setLoadError(''); setAttempt(value => value + 1) }}>Retry</Button></div>
          : <LoadingSpinner message="Loading current staff…" />
      ) : (
        <form id={formId} className="space-y-4" onSubmit={submit}>
          <p className="text-sm text-ink-secondary">The draft reuses the curriculum and starts with an empty roster, fresh conversations and any session drafts for staff to review.</p>
          {library.email && <p className="text-sm text-ink-secondary">
            Cohort email starts from this cohort’s saved class template email defaults. This cohort’s own email edits aren’t copied, and if its saved template defaults contain no email sequence, no emails are copied.
          </p>}
          {error && <p role="alert" className="rounded-xl bg-danger-soft p-3 text-sm text-danger-ink">{error}</p>}
          <fieldset className="space-y-3" disabled={saving}>
            <label className="block text-sm font-semibold text-ink-secondary">
              New name<input className="app-control mt-1 min-h-11 w-full" name="name" defaultValue={`${source.name.slice(0, 113).trimEnd()} (copy)`} maxLength={120} required />
            </label>
            <p className="text-sm text-ink-secondary">{timeZoneDescriptionWithLabel(library.time_zone)}</p>
            <div className="grid gap-3 sm:grid-cols-2">
              <label className="min-w-0 text-sm font-semibold text-ink-secondary">
                New start date<input className="app-control mt-1 min-h-11 w-full" type="date" value={startDate} onChange={event => setStartDate(event.target.value)} required />
              </label>
              <label className="min-w-0 text-sm font-semibold text-ink-secondary">
                New end date (optional)<input className="app-control mt-1 min-h-11 w-full" type="date" name="end_date" min={startDate || undefined} />
              </label>
            </div>
            <fieldset className="space-y-2 rounded-xl border border-line px-3 pb-3">
              <legend className="px-1 text-sm font-bold">Teaching team</legend>
              <div className="max-h-40 divide-y divide-line overflow-y-auto">
                {library.staff.map(person => (
                  <label key={person.id} className="flex min-h-11 cursor-pointer items-center gap-3 py-1 text-sm">
                    <input type="checkbox" className="size-4 shrink-0" checked={staffIds.includes(person.id)} onChange={event => {
                      const checked = event.target.checked
                      setStaffIds(ids => checked ? [...ids, person.id] : ids.filter(id => id !== person.id))
                      setConfirmed(false)
                    }} />
                    <span className="min-w-0 break-words">{person.name} · {roleLabels[person.role]}</span>
                  </label>
                ))}
              </div>
              <label className="flex min-h-11 cursor-pointer items-center gap-3 rounded-xl bg-surface-sunken px-3 py-2 text-sm">
                <input type="checkbox" className="size-4 shrink-0" checked={confirmed} required onChange={event => setConfirmed(event.target.checked)} />
                <span className="min-w-0">
                  <span className="font-semibold">{staffIds.length ? 'Confirm selected staff' : 'Confirm staff will be assigned later'}</span>
                  <span aria-hidden="true" className="ml-2 text-xs text-ink-secondary">Required</span>
                </span>
              </label>
            </fieldset>
          </fieldset>
        </form>
      )}
    </Modal>
  )
}
