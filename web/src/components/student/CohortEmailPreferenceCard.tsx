import { useEffect, useRef, useState } from 'react'
import { Mail } from 'lucide-react'
import { api } from '../../lib/api'
import type { components } from '../../types/api.generated'
import { Button } from '../ui/Button'

type Preference = components['schemas']['CohortEmailPreferenceResponse']

export function CohortEmailPreferenceCard({ schoolSlug, reminderRevision = 0 }: { schoolSlug: string; reminderRevision?: number }) {
  const [preference, setPreference] = useState<Preference | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [saving, setSaving] = useState(false)
  const [unavailable, setUnavailable] = useState(false)
  const [attempt, setAttempt] = useState(0)
  const read = useRef<AbortController | null>(null)
  const saveInProgress = useRef(false)

  useEffect(() => {
    const refresh = async () => {
      if (saveInProgress.current) return
      read.current?.abort()
      const controller = new AbortController()
      read.current = controller
      try {
        const response = await api.getCohortEmailPreference(schoolSlug, controller.signal)
        if (controller.signal.aborted) return
        if (response.data) {
          setPreference(response.data)
          setUnavailable(false)
          setError(null)
        } else if (response.errorCode === 'cohort_email_unavailable') {
          setUnavailable(true)
        } else {
          setError(response.error || 'Could not load this setting.')
        }
      } catch {
        if (!controller.signal.aborted) setError('Could not load this setting.')
      }
    }
    const foreground = () => { if (document.visibilityState === 'visible') void refresh() }
    const restored = (event: PageTransitionEvent) => { if (event.persisted) void refresh() }
    void refresh()
    window.addEventListener('focus', foreground)
    document.addEventListener('visibilitychange', foreground)
    window.addEventListener('pageshow', restored)
    return () => {
      read.current?.abort()
      window.removeEventListener('focus', foreground)
      document.removeEventListener('visibilitychange', foreground)
      window.removeEventListener('pageshow', restored)
    }
  }, [schoolSlug, attempt, reminderRevision])

  const toggle = async () => {
    if (!preference || saveInProgress.current) return
    saveInProgress.current = true
    read.current?.abort()
    setSaving(true)
    setError(null)
    try {
      const response = await api.updateCohortEmailPreference(schoolSlug, !preference.effective_enabled)
      if (response.data) setPreference(response.data)
      else setError(response.error || 'Could not save this setting.')
    } catch {
      setError('Could not save this setting.')
    } finally {
      saveInProgress.current = false
      setSaving(false)
    }
  }

  if (unavailable) return null

  return (
    <div id="cohort-email-preference" className="flex scroll-mt-24 items-start justify-between gap-3 border-t border-line px-5 py-5 sm:px-6">
      <div className="flex min-w-0 gap-3">
        <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-surface-sunken text-ink-secondary">
          <Mail className="h-5 w-5" aria-hidden="true" />
        </span>
        <div className="min-w-0">
          <p className="text-sm font-semibold text-ink">Optional cohort emails</p>
          {preference && <p className="mt-1 break-words text-xs leading-5 text-ink-secondary">
            Get optional updates from {preference.school_name}. You may still receive essential class information.
            {preference.inherited_from_account && ' Currently follows your account’s course reminder setting.'}
          </p>}
          {error && <p role="alert" className="mt-1 text-xs text-danger-ink">{error}</p>}
        </div>
      </div>
      {preference ? (
        <button type="button" role="switch" aria-label={`Optional cohort emails from ${preference.school_name}`}
          aria-checked={preference.effective_enabled} disabled={saving} aria-busy={saving} onClick={() => void toggle()}
          className="relative h-11 w-12 shrink-0 rounded-full disabled:opacity-50">
          <span aria-hidden="true" className={`absolute inset-x-0 top-2 h-7 rounded-full ${preference.effective_enabled ? 'bg-ink' : 'bg-line ring-1 ring-inset ring-line-control'}`} />
          <span aria-hidden="true" className={`absolute top-2.5 h-6 w-6 rounded-full bg-surface-raised shadow-sm ${preference.effective_enabled ? 'right-0.5' : 'left-0.5'}`} />
        </button>
      ) : error ? (
        <Button variant="secondary" onClick={() => { setError(null); setAttempt(current => current + 1) }}>Retry</Button>
      ) : <span role="status" className="shrink-0 py-3 text-xs text-ink-muted">Loading…</span>}
    </div>
  )
}
