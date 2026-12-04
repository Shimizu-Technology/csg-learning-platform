import { useEffect, useState, useRef, type FormEvent } from 'react'
import { AlertCircle, Mail } from 'lucide-react'
import { api } from '../../../lib/api'
import { Button } from '../../ui/Button'
import { CohortEmailSequenceEditor } from './CohortEmailSequenceEditor'
import { CohortEmailPhaseEditor } from './CohortEmailPhaseEditor'
import { CohortEmailOptionsEditor } from './CohortEmailOptionsEditor'
import { CohortEmailPreview } from './CohortEmailPreview'
import { CohortEmailSigners } from './CohortEmailSigners'

import type { EmailConfiguration } from './configurationFields'

export function CohortEmailSetupPanel({ cohortId, canEdit, canManageSigners = canEdit, refreshKey = 0, onDraftSaved }: {
  cohortId: number
  canEdit: boolean
  canManageSigners?: boolean
  refreshKey?: number
  onDraftSaved?: () => void
}) {
  const [draft, setDraft] = useState<EmailConfiguration | null>(null)
  const [error, setError] = useState('')
  const [feedback, setFeedback] = useState('')
  const [hidden, setHidden] = useState(false)
  const [saving, setSaving] = useState(false)
  const [loadAttempt, setLoadAttempt] = useState(0)
  const [dirty, setDirty] = useState(false)
  const dirtyRef = useRef(false)

  useEffect(() => {
    const request = new AbortController()
    void api.getCohortEmailConfiguration(cohortId, request.signal).then((result) => {
      if (request.signal.aborted) return
      if (result.data) setDraft((current) => current && dirtyRef.current ? current : result.data)
      else if (result.errorCode === 'cohort_email_unavailable') setHidden(true)
      else setError(result.error || 'Could not open the cohort email draft.')
    })
    return () => request.abort()
  }, [cohortId, loadAttempt, refreshKey])

  function change(fields: Partial<EmailConfiguration>) {
    setDraft((current) => current && { ...current, ...fields })
    dirtyRef.current = true
    setDirty(true)
    setFeedback('')
  }

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!draft || !canEdit || saving) return
    const {
      phase_bindings, field_alias_bindings, sequence_overrides, approved_resource_links,
      class_schedule_override, send_window_override, updated_at,
    } = draft
    setSaving(true)
    setError('')
    const result = await api.saveCohortEmailConfiguration(cohortId, {
      cohort_email_configuration: {
        phase_bindings, field_alias_bindings, sequence_overrides, approved_resource_links,
        class_schedule_override: class_schedule_override?.trim() || null, send_window_override, updated_at,
      },
    })
    setSaving(false)
    if (!result.data) {
      setError(result.error || 'Could not save the cohort email draft.')
      return
    }
    setDraft(result.data)
    dirtyRef.current = false
    setDirty(false)
    onDraftSaved?.()
    setFeedback(result.data.validation_errors.length ? 'Draft saved with setup errors.' : 'Draft saved.')
  }

  if (hidden) return null

  return (
    <section aria-labelledby="cohort-email-heading" className="app-surface min-w-0 space-y-5 p-5 sm:p-6">
      <header className="flex items-start gap-3">
        <Mail className="mt-1 size-5 shrink-0 text-ink-secondary" aria-hidden="true" />
        <div>
          <h2 id="cohort-email-heading" className="text-lg font-bold text-ink">Cohort email setup</h2>
          <p className="mt-1 text-sm text-ink-secondary">Choose the emails, milestones and resources for this cohort’s draft.</p>
        </div>
      </header>
      {!draft && (error ? (
        <div className="space-y-2">
          <p role="alert" className="text-sm text-danger-ink">{error}</p>
          <Button variant="secondary" onClick={() => { setError(''); setLoadAttempt((attempt) => attempt + 1) }}>Retry</Button>
        </div>
      ) : <p role="status" className="text-sm text-ink-muted">Loading email draft…</p>)}
      {canManageSigners && (draft || !canEdit) && <CohortEmailSigners key={cohortId} cohortId={cohortId} onSaved={onDraftSaved} />}
      {draft && (
        <form className="space-y-5" onSubmit={(event) => void save(event)}>
          {draft.validation_errors.length > 0 && (
            <div role="status" className="flex min-w-0 items-start gap-3 rounded-xl bg-danger-soft p-4 text-sm text-danger-ink">
              <AlertCircle className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
              <div className="min-w-0 space-y-1">
                <p className="font-bold">{dirty ? 'Last saved setup errors' : 'Setup errors'}</p>
                <ul className="list-disc space-y-1 pl-4">
                  {draft.validation_errors.map((issue, index) => <li className="break-words" key={`${issue.path}:${issue.code}:${index}`}>{issue.message}</li>)}
                </ul>
              </div>
            </div>
          )}
          <fieldset disabled={!canEdit || saving} className="min-w-0 space-y-5">
            <CohortEmailSequenceEditor draft={draft} onChange={change} />
            <CohortEmailPhaseEditor draft={draft} onChange={change} />
            <CohortEmailOptionsEditor draft={draft} onChange={change} />
          </fieldset>
          {canEdit && (
            <footer className="flex flex-wrap items-center gap-3 border-t border-line pt-4">
              <Button type="submit" className="w-full sm:w-auto" disabled={saving || (!dirty && draft.updated_at !== null)}>
                {saving ? 'Saving draft…' : 'Save draft'}
              </Button>
              {feedback && <p role="status" className="text-sm text-ink-secondary">{feedback}</p>}
              {error && <p role="alert" className="basis-full text-sm text-danger-ink">{error}</p>}
            </footer>
          )}
        </form>
      )}
      {draft && <CohortEmailPreview key={draft.updated_at} cohortId={cohortId} draft={draft} dirty={dirty} canSendTest={canEdit} />}
    </section>
  )
}
