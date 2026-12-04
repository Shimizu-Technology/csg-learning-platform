import { useEffect, useId, useState, type FormEvent } from 'react'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { RecordLink } from '../../shared/RecordLink'
import { Button } from '../../ui/Button'

type Signers = components['schemas']['CohortEmailRoleAssignments']
type Role = Signers['roles'][number]
type Selection = { staff_user_id: number | null; title_override: string }
type Update = components['schemas']['CohortEmailRoleAssignmentsUpdate']['assignments']

function savedSelection(role: Role): Selection {
  return { staff_user_id: role.staff_user_id, title_override: role.title_override ?? '' }
}

function SignerRow({ role, staff, draft, onChange }: {
  role: Role
  staff: Signers['staff']
  draft: Selection | undefined
  onChange: (value: Selection) => void
}) {
  const fieldId = useId()
  const schoolRole = role.role_key === 'school'
  const selection = draft ?? savedSelection(role)
  const person = staff.find(({ id }) => id === selection.staff_user_id)
  const signature = draft
    ? person && { name: person.name, title: selection.title_override.trim() || role.default_title }
    : role.signature

  return (
    <div className="min-w-0 space-y-2 border-t border-line py-3">
      {schoolRole ? <p className="text-sm font-semibold text-ink">{role.label}</p> : (
        <div className="grid gap-2 sm:grid-cols-2">
          <div className="min-w-0">
            <label className="mb-1 block break-words text-sm font-semibold text-ink" htmlFor={fieldId}>{role.label}</label>
            <select
              id={fieldId}
              className="app-control min-h-11 w-full"
              value={selection.staff_user_id ?? ''}
              onChange={(event) => onChange(event.target.value
                ? { ...selection, staff_user_id: Number(event.target.value) }
                : { staff_user_id: null, title_override: '' })}
            >
              <option value="">No signer assigned</option>
              {selection.staff_user_id !== null && !person && (
                <option value={selection.staff_user_id} disabled>Unavailable staff member</option>
              )}
              {staff.map((candidate) => <option key={candidate.id} value={candidate.id}>{candidate.name}</option>)}
            </select>
          </div>
          <div className="min-w-0">
            <label className="mb-1 block text-sm font-semibold text-ink" htmlFor={`${fieldId}-title`}>Signature title</label>
            <input
              id={`${fieldId}-title`}
              aria-label={`${role.label} signature title`}
              className="app-control min-h-11 w-full"
              maxLength={120}
              disabled={!person}
              placeholder={role.default_title || 'Optional'}
              value={selection.title_override}
              onChange={(event) => onChange({ ...selection, title_override: event.target.value })}
            />
          </div>
        </div>
      )}
      {signature ? (
        <div className="min-w-0 break-words text-sm text-ink-secondary">
          <p className="text-xs font-semibold">Signature preview</p>
          {person
            ? <RecordLink record={{ type: 'staff', id: person.id }} variant="plain" touchTarget>{signature.name}</RecordLink>
            : <p>{signature.name}</p>}
          {signature.title && <p>{signature.title}</p>}
        </div>
      ) : (
        <p className={`break-words text-sm ${!draft && role.issue?.code === 'unavailable_signer' ? 'text-danger-ink' : 'text-ink-secondary'}`}>
          {draft ? 'No signer assigned.' : role.issue?.message}
        </p>
      )}
    </div>
  )
}

export function CohortEmailSigners({ cohortId, onSaved }: { cohortId: number; onSaved?: () => void }) {
  const [data, setData] = useState<Signers | null>(null)
  const [draft, setDraft] = useState(new Map<string, Selection>())
  const [attempt, setAttempt] = useState(0)
  const [error, setError] = useState('')
  const [saving, setSaving] = useState(false)
  const [saved, setSaved] = useState(false)
  const headingId = useId()

  useEffect(() => {
    const request = new AbortController()
    void api.getCohortEmailRoleAssignments(cohortId, request.signal).then((result) => {
      if (request.signal.aborted) return
      if (result.data) setData(result.data)
      else setError(result.error || 'Could not load signing roles.')
    })
    return () => request.abort()
  }, [cohortId, attempt])

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (saving || !data || !draft.size) return
    setSaving(true)
    setError('')
    const assignments: Update = Object.fromEntries(Array.from(draft, ([role, selection]) => [
      role,
      selection.staff_user_id === null ? null : {
        staff_user_id: selection.staff_user_id, title_override: selection.title_override.trim() || null,
      },
    ]))
    const result = await api.saveCohortEmailRoleAssignments(cohortId, { assignments, revision: data.revision })
    setSaving(false)
    if (!result.data) {
      setError(result.error || 'Could not save signers.')
      return
    }
    setData(result.data)
    setDraft(new Map())
    setSaved(true)
    onSaved?.()
  }

  return (
    <section aria-labelledby={headingId} className="min-w-0 space-y-3 rounded-xl border border-line p-4">
      <header>
        <h3 id={headingId} className="font-bold text-ink">Email signers</h3>
        <p className="mt-1 text-sm text-ink-secondary">Assign staff to signing roles and preview the name and title that appear in email.</p>
      </header>
      {!data ? (error ? (
        <div className="space-y-2">
          <p role="alert" className="text-sm text-danger-ink">{error}</p>
          <Button variant="secondary" onClick={() => { setError(''); setAttempt(attempt + 1) }}>Retry signers</Button>
        </div>
      ) : <p role="status" className="text-sm text-ink-muted">Loading signers…</p>) : (
        <form onSubmit={(event) => void save(event)} className="space-y-3">
          <fieldset disabled={saving} className="min-w-0">
            {data.roles.map((role) => (
              <SignerRow key={role.role_key} role={role} staff={data.staff} draft={draft.get(role.role_key)} onChange={(selection) => {
                const original = savedSelection(role)
                const next = new Map(draft)
                if (selection.staff_user_id === original.staff_user_id && selection.title_override === original.title_override) next.delete(role.role_key)
                else next.set(role.role_key, selection)
                setDraft(next)
                setSaved(false)
              }} />
            ))}
          </fieldset>
          <div className="flex flex-wrap items-center gap-3">
            <Button type="submit" className="w-full sm:w-auto" disabled={saving || !draft.size}>
              {saving ? 'Saving signers…' : 'Save signers'}
            </Button>
            {saved && <p role="status" className="text-sm text-ink-secondary">Signers saved.</p>}
            {error && <p role="alert" className="basis-full text-sm text-danger-ink">{error}</p>}
          </div>
        </form>
      )}
    </section>
  )
}
