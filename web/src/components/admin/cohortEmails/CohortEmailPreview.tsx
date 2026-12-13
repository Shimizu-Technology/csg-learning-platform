import DOMPurify from 'dompurify'
import { useEffect, useId, useState, type FormEvent } from 'react'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { RecordLink } from '../../shared/RecordLink'
import { Button } from '../../ui/Button'
import { configControl, configLabel, configSection, type EmailConfiguration } from './configurationFields'
import { CohortEmailTestSend } from './CohortEmailTestSend'
import { sendTimeLabel } from './sendTiming'

type Recipient = components['schemas']['CohortEmailPreviewRecipients']['recipients'][number]
type Preview = components['schemas']['CohortEmailPreview']

type PreviewOption = {
  value: string
  label: string
  name: string
  sourceLabel: string
  version: number
}

function templateOptions(draft: EmailConfiguration): { entries: PreviewOption[]; library: PreviewOption[] } {
  const byId = new Map(draft.templates.map((template) => [template.id, template]))
  const entries = draft.sequence_overrides.entries.flatMap((entry, index) => {
    const version = entry.template_version_id === null ? undefined : byId.get(entry.template_version_id)
    return version ? [{
      value: `entry:${entry.key}`,
      label: `Email ${index + 1} · ${version.name}`,
      name: version.name,
      sourceLabel: `Email ${index + 1}`,
      version: version.version,
    }] : []
  })
  const defaults = new Map<string, EmailConfiguration['templates'][number]>()
  for (const template of draft.templates.filter((version) => version.selectable)) {
    if (!defaults.has(template.template_key) || template.cohort_id !== null) {
      defaults.set(template.template_key, template)
    }
  }
  const library = [...defaults.values()].map((template) => ({
    value: `template:${template.template_key}`,
    label: `v${template.version} · ${template.name}`,
    name: template.name,
    sourceLabel: 'Template library',
    version: template.version,
  }))
  return { entries, library }
}

function selector(choice: string) {
  const [kind, key] = choice.split(':')
  return kind === 'entry' ? { entry_key: key } : { template_key: key }
}

export function CohortEmailPreview({ cohortId, draft, dirty, canSendTest }: {
  cohortId: number
  draft: EmailConfiguration
  dirty: boolean
  canSendTest: boolean
}) {
  const { entries, library } = templateOptions(draft)
  const [choice, setChoice] = useState('')
  const selected = entries.find((item) => item.value === choice) ?? library.find((item) => item.value === choice)
  const selectedDetailId = useId()

  return (
    <section aria-labelledby="cohort-email-preview-heading" className={configSection}>
      <h3 id="cohort-email-preview-heading" className="font-bold text-ink">Preview email</h3>
      {dirty ? <p className="text-sm text-ink-secondary">Save the draft to preview your changes.</p>
        : entries.length || library.length ? (
          <>
            <div className="min-w-0 space-y-2">
              <label className={configLabel}>
                <span>Email to preview</span>
                <select
                  className={configControl}
                  value={choice}
                  aria-describedby={selected ? selectedDetailId : undefined}
                  onChange={(event) => setChoice(event.target.value)}
                >
                  <option value="">Choose an email</option>
                  {entries.length > 0 && <optgroup label="Saved sequence">
                    {entries.map((entry) => <option key={entry.value} value={entry.value}>{entry.label}</option>)}
                  </optgroup>}
                  {library.length > 0 && <optgroup label="Template library">
                    {library.map((template) => <option key={template.value} value={template.value}>{template.label}</option>)}
                  </optgroup>}
                </select>
              </label>
              {selected && (
                <p id={selectedDetailId} className="break-words text-sm text-ink-secondary">
                  <span className="font-medium text-ink">{selected.name}</span>
                  {' · '}
                  {selected.sourceLabel}
                  {' · '}
                  Version {selected.version}
                </p>
              )}
            </div>
            {canSendTest && choice && <CohortEmailTestSend cohortId={cohortId} selection={selector(choice)} />}
            {choice && <LearnerPreview key={choice} cohortId={cohortId} choice={choice} />}
          </>
        ) : <p className="text-sm text-ink-secondary">Add a template to preview an email.</p>}
    </section>
  )
}

function LearnerPreview({ cohortId, choice }: { cohortId: number; choice: string }) {
  const [recipientId, setRecipientId] = useState('')
  const [recipients, setRecipients] = useState<Recipient[] | null>(null)
  const [listError, setListError] = useState('')
  const [preview, setPreview] = useState<Preview | null>(null)
  const [previewError, setPreviewError] = useState('')
  const [loading, setLoading] = useState(false)
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    const request = new AbortController()
    void api.getCohortEmailPreviewRecipients(cohortId, selector(choice), request.signal).then((result) => {
      if (request.signal.aborted) return
      if (result.data) setRecipients(result.data.recipients)
      else setListError(result.error || 'Could not load eligible learners.')
    })
    return () => request.abort()
  }, [attempt, choice, cohortId])

  const recipient = recipients?.find((item) => String(item.user_id) === recipientId)

  async function renderPreview(event: FormEvent) {
    event.preventDefault()
    if (!recipient || loading) return
    setLoading(true)
    setPreview(null)
    setPreviewError('')
    const result = await api.previewCohortEmail(cohortId, { ...selector(choice), recipient_user_id: recipient.user_id })
    setLoading(false)
    if (result.data) setPreview(result.data)
    else setPreviewError(result.error || 'Could not preview the email.')
  }

  if (listError) return (
    <div className="space-y-2">
      <p role="alert" className="text-sm text-danger-ink">{listError}</p>
      <Button variant="secondary" onClick={() => { setListError(''); setAttempt((value) => value + 1) }}>Retry learners</Button>
    </div>
  )
  if (!recipients) return <p role="status" className="text-sm text-ink-muted">Loading eligible learners…</p>
  if (!recipients.length) return <p className="text-sm text-ink-secondary">No eligible learners for this email.</p>

  return (
    <form onSubmit={(event) => void renderPreview(event)} className="min-w-0 space-y-4">
      <label className={configLabel}>
        <span>Learner</span>
        <select className={configControl} value={recipientId} disabled={loading} onChange={(event) => {
          setRecipientId(event.target.value)
          setPreview(null)
          setPreviewError('')
        }}>
          <option value="">Choose a learner</option>
          {recipients.map((item) => <option key={item.user_id} value={item.user_id}>
            {item.name}{item.pending ? ' (pending invitation)' : ''}
          </option>)}
        </select>
      </label>
      <Button variant="secondary" type="submit" disabled={!recipient || loading}>{loading ? 'Preparing preview…' : 'Preview for learner'}</Button>
      {previewError && <p role="alert" className="break-words text-sm text-danger-ink">{previewError}</p>}
      {preview && recipient && (
        <div aria-live="polite" className="space-y-3 rounded-xl border border-line bg-surface-sunken p-4 text-sm text-ink">
          <p className="break-words text-ink-secondary">
            Preview for <RecordLink record={{ type: 'student', id: recipient.user_id, cohortId }} returnLabel="Cohort email setup" touchTarget peek={false}>{recipient.name}</RecordLink>
            {recipient.pending && ' (pending invitation)'}
          </p>
          {preview.timing && <PreviewTiming timing={preview.timing} />}
          <p className="break-words"><span className="font-semibold">Subject</span> <span
            dangerouslySetInnerHTML={{ __html: DOMPurify.sanitize(preview.subject, { ALLOWED_TAGS: [], ALLOWED_ATTR: [] }) }}
          /></p>
          <div className="whitespace-pre-wrap [overflow-wrap:anywhere] [&_a]:inline-flex [&_a]:min-h-11 [&_a]:max-w-full [&_a]:items-center [&_a]:underline"
            dangerouslySetInnerHTML={{ __html: DOMPurify.sanitize(preview.body, { ALLOWED_TAGS: ['a'], ALLOWED_ATTR: ['href'] }) }}
          />
          {(preview.signature.name || preview.signature.title) && (
            <div className="whitespace-pre-wrap [overflow-wrap:anywhere]">
              {preview.signature.name && <p>{preview.signature.name}</p>}
              {preview.signature.title && <p>{preview.signature.title}</p>}
            </div>
          )}
          <div className="[overflow-wrap:anywhere] [&_a]:inline-flex [&_a]:min-h-11 [&_a]:items-center [&_a]:underline"
            dangerouslySetInnerHTML={{ __html: DOMPurify.sanitize(preview.footer, { ALLOWED_TAGS: ['p', 'a'], ALLOWED_ATTR: ['href'] }) }}
          />
        </div>
      )}
    </form>
  )
}

const dateFormat = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeZone: 'UTC' })

function formatCalendarDate(date: string) {
  return dateFormat.format(new Date(`${date}T00:00:00Z`))
}

function PreviewTiming({ timing }: { timing: NonNullable<Preview['timing']> }) {
  const {
    send_at, send_zone, school_zone, school_fallback, status, linked_lesson_access,
    trigger_event, trigger_date, trigger_zone, personal_start_date,
  } = timing
  if (status === 'unresolved_date') {
    return <p className="text-ink-secondary">The send date is unresolved.</p>
  }
  if (!send_at && status === 'awaiting_event' && !trigger_event) {
    return <p className="text-ink-secondary">Send time is calculated after the triggering event.</p>
  }

  const triggerEventLabel = trigger_event === 'first_course_open' ? 'First course open' : 'Purchase fulfillment'
  const heading = status === 'frozen' ? 'Saved send plan' : status === 'awaiting_event' ? 'Awaiting personal start event' : 'Projected send'

  return (
    <div className="space-y-2 break-words border-y border-line py-3">
      <p className="font-semibold">{heading}</p>
      {trigger_event && (
        <dl className="grid gap-2 sm:grid-cols-2">
          <div>
            <dt className="font-semibold">{triggerEventLabel} trigger · {trigger_zone ?? send_zone}</dt>
            <dd>{trigger_date ? formatCalendarDate(trigger_date) : `Awaiting ${triggerEventLabel.toLowerCase()}`}</dd>
          </div>
          <div>
            <dt className="font-semibold">In-app personal start · {school_zone}</dt>
            <dd>{personal_start_date ? formatCalendarDate(personal_start_date) : 'Not set'}</dd>
          </div>
        </dl>
      )}
      {school_fallback && <p className="text-ink-secondary">Using school time ({school_zone}) because no valid learner time zone is saved for this plan.</p>}
      {send_at ? (
        <dl className="grid gap-2 sm:grid-cols-2">
          <div>
            <dt className="font-semibold">Local time · {send_zone}</dt>
            <dd><time dateTime={send_at}>{sendTimeLabel(send_at, send_zone)}</time></dd>
          </div>
          <div>
            <dt className="font-semibold">School time · {school_zone}</dt>
            <dd><time dateTime={send_at}>{sendTimeLabel(send_at, school_zone)}</time></dd>
          </div>
        </dl>
      ) : status === 'awaiting_event' ? (
        <p className="text-ink-secondary">Send time is calculated after the triggering event.</p>
      ) : <p>No eligible send time under this window.</p>}
      {linked_lesson_access && <p>The linked lesson will be {linked_lesson_access} at the planned send time.</p>}
    </div>
  )
}
