import { useId, useState } from 'react'
import { Badge } from '../../../components/ui/Badge'
import { Button } from '../../../components/ui/Button'
import { api } from '../../../lib/api'
import { formatShortDate } from '../../../lib/format'
import { schoolDateInputValue } from '../../../lib/schoolTime'
import type { StudyHelperReadiness as Readiness, StudyHelperReadinessStatus } from '../../../types/api'

type Choice = StudyHelperReadinessStatus | 'not_set'

const CHOICES: { value: Choice; label: string }[] = [
  { value: 'adult', label: 'Adult' },
  { value: 'minor_family_notified', label: '13–17, family notified' },
  { value: 'not_set', label: 'Not set' },
]

export function readinessLabel(readiness: Readiness | null | undefined): string {
  if (!readiness) return 'Not set'
  if (readiness.status === 'adult') return 'Adult'
  return `13–17, family notified ${formatShortDate(readiness.family_notified_on)}`
}

/**
 * Study helper readiness on the cohort roster: a staff attestation, per
 * learner per school. No age, birth date or ID is collected, and there is no
 * under-13 value. The server decides who may change it.
 */
export function StudyHelperReadinessControl({
  cohortId,
  userId,
  name,
  readiness,
  onSaved,
}: {
  cohortId: number
  userId: number
  name: string
  readiness: Readiness | null | undefined
  onSaved: () => Promise<boolean>
}) {
  const id = useId()
  const [editing, setEditing] = useState(false)
  const [choice, setChoice] = useState<Choice>(readiness?.status ?? 'not_set')
  const [notifiedOn, setNotifiedOn] = useState(readiness?.family_notified_on ?? '')
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')

  function open() {
    setChoice(readiness?.status ?? 'not_set')
    setNotifiedOn(readiness?.family_notified_on ?? '')
    setError('')
    setEditing(true)
  }

  async function save() {
    if (choice === 'minor_family_notified' && !notifiedOn) {
      setError('Enter the date the family was notified.')
      return
    }
    setSaving(true)
    setError('')
    const result = choice === 'not_set'
      ? await api.clearStudyHelperReadiness(userId, { cohort_id: cohortId })
      : await api.setStudyHelperReadiness(userId, {
        status: choice,
        family_notified_on: choice === 'minor_family_notified' ? notifiedOn : null,
        cohort_id: cohortId,
      })
    if (result.error) {
      setError(result.error)
      setSaving(false)
      return
    }
    const refreshed = await onSaved()
    setSaving(false)
    if (refreshed) setEditing(false)
    else setError('Saved, but the roster could not refresh. Reload to see the change.')
  }

  return (
    <div className="mt-2">
      <div className="flex flex-wrap items-center gap-2">
        <Badge tone={readiness ? 'info' : 'neutral'} multiline className="max-w-full sm:whitespace-nowrap">Study helper: {readinessLabel(readiness)}</Badge>
        {!editing && (
          <Button variant="secondary" size="sm" onClick={open} aria-label={`Change study helper readiness for ${name}`}>
            {readiness ? 'Change' : 'Set readiness'}
          </Button>
        )}
      </div>
      {editing && (
        <fieldset className="mt-2 min-w-0 rounded-xl border border-line bg-surface-sunken p-3" disabled={saving}>
          <legend className="break-words px-1 text-sm font-semibold text-ink-secondary">Study helper readiness for {name}</legend>
          <div className="grid gap-2 sm:grid-cols-3">
            {CHOICES.map((option) => (
              <label
                key={option.value}
                className="flex min-h-11 cursor-pointer items-center gap-2 rounded-xl border border-line bg-surface-raised px-3 py-2
                  text-sm font-semibold text-ink-secondary has-checked:border-line-strong has-checked:text-ink"
              >
                <input
                  type="radio"
                  name={`${id}-readiness`}
                  value={option.value}
                  checked={choice === option.value}
                  onChange={() => {
                    setChoice(option.value)
                    setError('')
                  }}
                  className="size-4 shrink-0 accent-action-primary"
                />
                <span>{option.label}</span>
              </label>
            ))}
          </div>
          {choice === 'minor_family_notified' && (
            <label className="mt-3 block text-sm font-semibold text-ink-secondary" htmlFor={`${id}-notified`}>
              Date the family was notified
              <input
                id={`${id}-notified`}
                type="date"
                value={notifiedOn}
                max={schoolDateInputValue(new Date())}
                onChange={(event) => {
                  setNotifiedOn(event.target.value)
                  setError('')
                }}
                className="app-control mt-1 block w-full sm:w-56"
              />
            </label>
          )}
          <p className="mt-2 text-xs text-ink-muted">Staff attestation only. No age, birth date or ID is recorded.</p>
          {error && (
            <p role="alert" className="mt-2 text-sm text-danger-ink">
              {error}
            </p>
          )}
          <div className="mt-3 flex flex-wrap gap-2">
            <Button size="sm" onClick={() => void save()}>
              {saving ? 'Saving…' : 'Save'}
            </Button>
            <Button variant="secondary" size="sm" onClick={() => setEditing(false)}>
              Cancel
            </Button>
          </div>
        </fieldset>
      )}
    </div>
  )
}
