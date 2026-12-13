import DOMPurify from 'dompurify'
import { useEffect, useRef, useState, type FormEvent } from 'react'
import { AlertCircle, Send } from 'lucide-react'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { Button } from '../../ui/Button'
import { UnsavedChangesGuard } from '../../shared/UnsavedChangesGuard'
import { configControl, configLabel } from './configurationFields'

type Options = components['schemas']['CohortEmailOneOffOptions']
type Draft = components['schemas']['CohortEmailOneOffDraft']
type Preview = components['schemas']['CohortEmailOneOffPreview']
type OneOff = components['schemas']['CohortEmailOneOff']
type Signer = components['schemas']['CohortEmailOneOffSigner']

const SUBJECT_LIMIT = 150
const BODY_LIMIT = 5000
const confirmedFormat = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' })
const emptyDraft: Draft = {
  subject: '', body: '', category: 'required_logistics', signer_role_key: 'school', audience: { students: true, staff: false },
}
// One id per confirmation, reused when the same confirmation is retried, so a lost response never queues a second email.
const newRequestId = () => (typeof crypto !== 'undefined' && 'randomUUID' in crypto
  ? crypto.randomUUID()
  : `one-off-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`)

// The server refused this request id for good, so the next confirmation needs a new one.
function definitelyRefused(status: number | undefined, code: string | undefined) {
  if (!status || status >= 500) return false
  return status !== 409 || code === 'request_reused' || code === 'preview_changed'
}

function people(count: number, one: string, many: string) {
  return `${count} ${count === 1 ? one : many}`
}

function signerLabel(signer: Pick<Signer, 'label' | 'name' | 'title'>) {
  // A title often repeats the role label (or a school's name its School label): show each once.
  return [...new Set([signer.label, signer.name, signer.title].filter(Boolean))].join(' · ')
}

function audienceLabel(audience: { students: number; staff: number }, draft: Draft['audience']) {
  return [
    draft.students && people(audience.students, 'learner', 'learners'),
    draft.staff && people(audience.staff, 'staff member', 'staff members'),
  ].filter(Boolean).join(' and ')
}

function statusLabel(item: OneOff) {
  const { queued, sent, needs_review: review, not_sent: notSent } = item.counts
  if (item.needs_confirmation) return `Held · ${people(review || queued, 'email needs', 'emails need')} confirming again`
  return [
    queued > 0 && `${queued} waiting`,
    sent > 0 && `${sent} sent`,
    notSent > 0 && `${notSent} not sent`,
  ].filter(Boolean).join(' · ') || (item.state === 'cancelled' ? 'Stopped' : 'Nobody addressed')
}

function confirmNotice(item: OneOff, replayed: boolean) {
  if (!replayed) return `Queued for ${people(item.counts.queued, 'person', 'people')}. Each person gets their own copy at the next email run in the send window.`
  return 'This email was already queued. No second email was created.'
}

function audienceSummary(audience: OneOff['audience']) {
  return [audience.students && 'learners', audience.staff && 'staff'].filter(Boolean).join(' and ')
}

function ReconfirmControls({ item, signers, disabled, onConfirm }: {
  item: OneOff
  signers: Signer[]
  disabled: boolean
  onConfirm: (signerRoleKey: string) => void
}) {
  const [reviewing, setReviewing] = useState(false)
  const [choice, setChoice] = useState(signers[0]?.role_key ?? '')
  // The signer list reloads (for example after activation changes): fall back to its first choice.
  const signer = signers.some(({ role_key }) => role_key === choice) ? choice : signers[0]?.role_key ?? ''
  return (
    <div className="space-y-3 rounded-xl border border-line bg-surface-sunken p-3" role="group" aria-label={`Confirm ${item.subject ?? 'this email'} again`}>
      <p className="text-ink-secondary">Unsent copies of this email are on hold until a current admin reviews the stored copy and confirms it again.</p>
      {!reviewing ? (
        <Button variant="secondary" disabled={disabled} onClick={() => setReviewing(true)}>Review to confirm again</Button>
      ) : (
        <div className="space-y-3 border-t border-line pt-3">
          <div className="space-y-1">
            <p className="font-semibold text-ink">Stored message</p>
            <p className="whitespace-pre-wrap [overflow-wrap:anywhere] text-ink">{item.body ?? ''}</p>
            <p className="text-ink-secondary">
              {item.category === 'optional' ? 'Optional email' : 'Required class information'} to {audienceSummary(item.audience)}
            </p>
          </div>
          <div className="flex flex-col gap-2 sm:flex-row sm:items-end">
            <label className={`${configLabel} sm:flex-1`}>
              Sign as
              <select className={configControl} value={signer} disabled={disabled} onChange={(event) => setChoice(event.target.value)}>
                {signers.map((option) => <option key={option.role_key} value={option.role_key}>{signerLabel(option)}</option>)}
              </select>
            </label>
            <Button variant="secondary" disabled={disabled || !signer} onClick={() => onConfirm(signer)}>Confirm again</Button>
            <Button variant="secondary" disabled={disabled} onClick={() => setReviewing(false)}>Cancel</Button>
          </div>
        </div>
      )}
    </div>
  )
}

export function CohortEmailOneOff({ cohortId, onChanged }: { cohortId: number; onChanged?: () => void }) {
  const [options, setOptions] = useState<Options | null>(null)
  const [hidden, setHidden] = useState(false)
  const [loadError, setLoadError] = useState('')
  const [load, setLoad] = useState(0)
  const [draft, setDraft] = useState<Draft>(emptyDraft)
  const [preview, setPreview] = useState<Preview | null>(null)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [working, setWorking] = useState(false)
  const attempts = useRef(new Map<string, string>())
  const previewRequest = useRef<AbortController | null>(null)

  useEffect(() => {
    const request = new AbortController()
    void api.getCohortEmailOneOffs(cohortId, request.signal).then((result) => {
      if (request.signal.aborted) return
      if (result.data) {
        const loaded = result.data
        setOptions(loaded)
        setLoadError('')
        setDraft((current) => loaded.signers.some(({ role_key }) => role_key === current.signer_role_key)
          ? current : { ...current, signer_role_key: loaded.signers[0]?.role_key ?? 'school' })
      } else if (result.errorCode === 'cohort_email_unavailable' || result.status === 403) {
        setHidden(true)
      } else {
        setLoadError(result.error || 'Could not open the email composer.')
      }
    })
    return () => request.abort()
  }, [cohortId, load])

  useEffect(() => () => previewRequest.current?.abort(), [])

  // Activation changed since the composer loaded: reload its settings so the next try uses the current ones.
  function refreshAfter(errorCode: string | undefined, message: string) {
    if (errorCode !== 'activation_changed') return message
    setLoad((value) => value + 1)
    return `${message} The composer now has the current settings.`
  }

  function change(fields: Partial<Draft>) {
    previewRequest.current?.abort()
    setDraft((current) => ({ ...current, ...fields }))
    setPreview(null)
    setNotice('')
    setError('')
  }

  async function showPreview(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (working) return
    previewRequest.current?.abort()
    const request = new AbortController()
    previewRequest.current = request
    setWorking(true)
    setError('')
    setNotice('')
    const result = await api.previewCohortEmailOneOff(cohortId, draft, request.signal)
    if (request.signal.aborted) return
    setWorking(false)
    if (result.data) setPreview(result.data)
    else setError(result.error || 'Could not preview the email.')
  }

  async function confirm() {
    if (!options || !preview || working) return
    const attemptKey = preview.preview_digest
    const requestId = attempts.current.get(attemptKey) ?? newRequestId()
    attempts.current.set(attemptKey, requestId)
    setWorking(true)
    setError('')
    const result = await api.confirmCohortEmailOneOff(cohortId, {
      ...draft, client_request_id: requestId, activation_version: options.activation_version, preview_digest: preview.preview_digest,
    })
    setWorking(false)
    if (!result.data) {
      setError(refreshAfter(result.errorCode, result.error || 'Could not queue the email.'))
      // Keep the id unless the server refused it for good, so a retry after a lost response reuses the queued email.
      if (definitelyRefused(result.status, result.errorCode)) attempts.current.delete(attemptKey)
      if (result.status === 409) setPreview(null)
      return
    }
    attempts.current.delete(attemptKey)
    const item = result.data.one_off
    setOptions((current) => current && { ...current, one_offs: [item, ...current.one_offs.filter(({ id }) => id !== item.id)] })
    setNotice(confirmNotice(item, result.data.replayed))
    onChanged?.()
    setPreview(null)
    setDraft((current) => ({ ...emptyDraft, signer_role_key: current.signer_role_key }))
  }

  async function reconfirm(item: OneOff, signerRoleKey: string) {
    if (!options || working || !item.message_digest) return
    setWorking(true)
    setError('')
    setNotice('')
    const result = await api.reconfirmCohortEmailOneOff(cohortId, item.id, {
      signer_role_key: signerRoleKey, activation_version: options.activation_version,
      message_digest: item.message_digest,
    })
    setWorking(false)
    if (!result.data) {
      if (result.errorCode === 'preview_changed' || result.errorCode === 'one_off_closed') setLoad((value) => value + 1)
      setError(refreshAfter(result.errorCode, result.error || 'Could not confirm the email again.'))
      return
    }
    const updated = result.data.one_off
    setOptions((current) => current && { ...current, one_offs: current.one_offs.map((row) => row.id === updated.id ? updated : row) })
    onChanged?.()
    setNotice(result.data.replayed ? 'Nothing was waiting on a new signer.' : 'Confirmed again. Waiting emails go at the next email run in the send window.')
  }

  if (hidden) return null

  const audience = options?.audience
  const nobody = !draft.audience.students && !draft.audience.staff
  return (
    <section id="cohort-email-one-off" tabIndex={-1} aria-labelledby="cohort-email-one-off-heading" className="app-surface min-w-0 scroll-mt-20 space-y-5 p-5 sm:p-6">
      <UnsavedChangesGuard dirty={Boolean(draft.subject || draft.body)} pathnameOnly={false} />
      <header className="flex items-start gap-3">
        <Send className="mt-1 size-5 shrink-0 text-ink-secondary" aria-hidden="true" />
        <div className="min-w-0">
          <h2 id="cohort-email-one-off-heading" className="text-lg font-bold text-ink">Email this cohort</h2>
          <p className="mt-1 text-sm text-ink-secondary">Send a one-off email outside the schedule. It doesn’t post an Update in the app.</p>
        </div>
      </header>
      {loadError && (
        <div className="space-y-2">
          <p role="alert" className="text-sm text-danger-ink">{loadError}</p>
          <Button variant="secondary" onClick={() => { setLoadError(''); setLoad((value) => value + 1) }}>Retry</Button>
        </div>
      )}
      {!options && !loadError && <p role="status" className="text-sm text-ink-muted">Loading the email composer…</p>}
      {options?.archived && <p className="text-sm text-ink-secondary">Archived cohorts cannot send email.</p>}
      {options && !options.archived && (
        <form className="min-w-0 space-y-4" onSubmit={(event) => void showPreview(event)}>
          <fieldset disabled={working} className="min-w-0 space-y-4">
            <label className={configLabel}>
              Subject
              <input className={configControl} required maxLength={SUBJECT_LIMIT} value={draft.subject}
                onChange={(event) => change({ subject: event.target.value })} />
            </label>
            <label className={configLabel}>
              Message
              <textarea className={`${configControl} min-h-36 resize-y py-2`} required maxLength={BODY_LIMIT} value={draft.body}
                aria-describedby="cohort-email-one-off-fields" onChange={(event) => change({ body: event.target.value })} />
            </label>
            <p id="cohort-email-one-off-fields" className="break-words text-sm text-ink-secondary">
              Plain text. You can add {options.fields.map((field) => `{${field}}`).join(', ')}.
            </p>
            <fieldset className="min-w-0 space-y-2">
              <legend className="text-sm font-semibold text-ink">Type of email</legend>
              {([
                ['required_logistics', 'Required class information', 'Goes to everyone in the audience, even if they turned off optional email.'],
                ['optional', 'Optional', 'Skips anyone who turned off optional school email.'],
              ] as const).map(([value, label, help]) => (
                <label key={value} className="flex min-h-11 items-start gap-3 text-sm text-ink">
                  <input type="radio" name="cohort-email-one-off-category" className="mt-1 size-4" checked={draft.category === value}
                    onChange={() => change({ category: value })} />
                  <span><span className="font-semibold">{label}</span><span className="block text-ink-secondary">{help}</span></span>
                </label>
              ))}
            </fieldset>
            <fieldset className="min-w-0 space-y-2">
              <legend className="text-sm font-semibold text-ink">Send to</legend>
              {([['students', 'Learners'], ['staff', 'Staff']] as const).map(([key, label]) => (
                <label key={key} className="flex min-h-11 items-center gap-3 text-sm text-ink">
                  <input type="checkbox" className="size-4" checked={draft.audience[key]}
                    onChange={(event) => change({ audience: { ...draft.audience, [key]: event.target.checked } })} />
                  <span>{label}{audience && <span className="text-ink-secondary"> · {audience[key]}</span>}</span>
                </label>
              ))}
              {nobody && <p className="text-sm text-danger-ink">Choose learners, staff or both.</p>}
            </fieldset>
            <label className={configLabel}>
              Sign as
              <select className={configControl} value={draft.signer_role_key} onChange={(event) => change({ signer_role_key: event.target.value })}>
                {options.signers.map((signer) => <option key={signer.role_key} value={signer.role_key}>{signerLabel(signer)}</option>)}
              </select>
              <span className="block font-normal text-ink-secondary">The school, or a role in this cohort that is mapped to you.</span>
            </label>
          </fieldset>
          {!preview && <Button variant="secondary" type="submit" className="w-full sm:w-auto"
            disabled={working || nobody || !draft.subject.trim() || !draft.body.trim()}>
            {working ? 'Preparing preview…' : 'Preview email'}
          </Button>}
        </form>
      )}
      {preview && options && (
        <div aria-live="polite" className="min-w-0 space-y-3 rounded-xl border border-line bg-surface-sunken p-4 text-sm text-ink" role="group" aria-label="Review before sending">
          <p className="font-bold">Review before sending</p>
          <p className="break-words"><span className="font-semibold">Subject</span> <span
            dangerouslySetInnerHTML={{ __html: DOMPurify.sanitize(preview.preview.subject, { ALLOWED_TAGS: [], ALLOWED_ATTR: [] }) }}
          /></p>
          <div className="whitespace-pre-wrap [overflow-wrap:anywhere] [&_a]:inline-flex [&_a]:min-h-11 [&_a]:max-w-full [&_a]:items-center [&_a]:underline"
            dangerouslySetInnerHTML={{ __html: DOMPurify.sanitize(preview.preview.body, { ALLOWED_TAGS: ['a'], ALLOWED_ATTR: ['href'] }) }}
          />
          {(preview.preview.signature.name || preview.preview.signature.title) && (
            <div className="whitespace-pre-wrap [overflow-wrap:anywhere]">
              {preview.preview.signature.name && <p>{preview.preview.signature.name}</p>}
              {preview.preview.signature.title && <p>{preview.preview.signature.title}</p>}
            </div>
          )}
          <div className="[overflow-wrap:anywhere] text-ink-secondary [&_a]:inline-flex [&_a]:min-h-11 [&_a]:items-center [&_a]:underline"
            dangerouslySetInnerHTML={{ __html: DOMPurify.sanitize(preview.preview.footer, { ALLOWED_TAGS: ['p', 'a'], ALLOWED_ATTR: ['href'] }) }}
          />
          <ul className="list-disc space-y-1 border-t border-line pt-3 pl-5 text-ink-secondary">
            <li className="break-words">Shown for a sample learner. Each person sees their own name.</li>
            <li className="break-words">Signed by {signerLabel(preview.preview.signer)}</li>
            <li>{preview.preview.category === 'optional' ? 'Optional email' : 'Required class information'} to {audienceLabel(preview.audience, draft.audience)}</li>
            <li>
              {preview.preview.category === 'optional'
                ? `Each person gets their own copy at the next email run in the send window. If cohort email is paused, it waits up to ${options.validity_days} days; if school sending is on hold or at its limit, optional email is skipped.`
                : `Each person gets their own copy at the next email run in the send window. If sending is paused or on hold, it waits up to ${options.validity_days} days.`}
            </li>
          </ul>
          <div className="flex flex-col gap-2 sm:flex-row">
            <Button disabled={working} onClick={() => void confirm()}>{working ? 'Queueing…' : 'Confirm and queue'}</Button>
            <Button variant="secondary" disabled={working} onClick={() => setPreview(null)}>Edit</Button>
          </div>
        </div>
      )}
      {error && (
        <p role="alert" className="flex min-w-0 items-start gap-2 text-sm text-danger-ink">
          <AlertCircle className="mt-0.5 size-4 shrink-0" aria-hidden="true" /><span className="min-w-0 break-words">{error}</span>
        </p>
      )}
      {notice && <p role="status" className="text-sm text-ink-secondary">{notice}</p>}
      {options && options.one_offs.length > 0 && (
        <div className="min-w-0 space-y-3 border-t border-line pt-4">
          <h3 className="font-bold text-ink">Recent one-off emails</h3>
          <ul className="space-y-3 text-sm" aria-label="Recent one-off emails">
            {options.one_offs.map((item) => (
              <li key={item.id} className="min-w-0 space-y-2">
                <p className="break-words font-semibold text-ink">{item.subject ?? 'One-off email'}</p>
                <p className="break-words text-ink-secondary">
                  {confirmedFormat.format(new Date(item.confirmed_at))} · {item.category === 'optional' ? 'Optional' : 'Required'} · {statusLabel(item)}
                </p>
                {item.needs_confirmation && options.signers.length > 0 && (
                  item.message_digest ? (
                    <ReconfirmControls key={item.message_digest} item={item} signers={options.signers}
                      disabled={working} onConfirm={(signer) => void reconfirm(item, signer)} />
                  ) : <p className="text-ink-secondary">This email’s stored copy could not be opened for confirmation.</p>
                )}
              </li>
            ))}
          </ul>
        </div>
      )}
    </section>
  )
}
