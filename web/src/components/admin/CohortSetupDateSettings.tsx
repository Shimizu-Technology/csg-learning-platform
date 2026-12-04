import { useEffect, useState, type FormEvent } from 'react'
import { useLocation } from 'react-router-dom'
import { api } from '../../lib/api'
import { LoadError } from '../shared/LoadError'
import { UnsavedChangesGuard } from '../shared/UnsavedChangesGuard'
import { Button } from '../ui/Button'
import { useCohortSetupChecklist } from './useCohortSetupChecklist'

export function CohortSetupDateSettings({ cohortId }: { cohortId: number }) {
  const { hash } = useLocation()
  const { setup, setSetup, error, unavailable, retry } = useCohortSetupChecklist(cohortId)
  const [changes, setChanges] = useState<Record<string, string | null>>({})
  const [saving, setSaving] = useState(false)
  const [message, setMessage] = useState<{ error: boolean; text: string }>()
  const dates = setup?.dates.filter(date => date.editable) ?? []
  const hasDates = dates.length > 0
  useEffect(() => {
    if (hasDates && hash === '#cohort-template-dates') {
      document.getElementById('cohort-template-dates')?.scrollIntoView()
    }
  }, [hasDates, hash])

  if (unavailable) return null
  if (error && hash === '#cohort-template-dates') return <LoadError error={error} retry={retry} />
  if (!dates.length) return null

  async function save(event: FormEvent) {
    event.preventDefault()
    setSaving(true)
    setMessage(undefined)
    const result = await api.updateCohortSetupDates(cohortId, { dates: changes })
    setSaving(false)
    if (result.data) {
      setSetup(result.data)
      setChanges({})
      setMessage({ error: false, text: 'Setup dates saved.' })
    } else {
      setMessage({ error: true, text: result.error || 'Could not save setup dates.' })
    }
  }

  return (
    <form id="cohort-template-dates" className="app-surface scroll-mt-24 space-y-4 p-4 sm:p-5" onSubmit={save} aria-labelledby="cohort-template-dates-heading">
      <UnsavedChangesGuard dirty={Boolean(Object.keys(changes).length)} pathnameOnly={false} />
      <h2 className="text-lg font-bold text-ink" id="cohort-template-dates-heading">Template and phase dates</h2>
      <fieldset disabled={saving} className="grid min-w-0 gap-4 sm:grid-cols-2">
        {dates.map(date => (
          <label key={date.key} className="min-w-0 break-words text-sm font-semibold text-ink-secondary">
            {date.label}
            <input type="date" className="app-control mt-1 min-h-11 w-full text-base" value={
              Object.hasOwn(changes, date.key) ? changes[date.key] ?? '' : date.date ?? ''
            } onChange={event => {
              const value = event.target.value || null
              setChanges(current => ({ ...current, [date.key]: value }))
            }} />
          </label>
        ))}
      </fieldset>
      {message && <p role={message.error ? 'alert' : 'status'} className={message.error ? 'text-danger-ink' : 'text-ink-secondary'}>{message.text}</p>}
      <Button type="submit" disabled={saving || !Object.keys(changes).length}>{saving ? 'Saving…' : 'Save setup dates'}</Button>
    </form>
  )
}
