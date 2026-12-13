import DOMPurify from 'dompurify'
import { useEffect, useRef, useState } from 'react'
import { AlertCircle, CheckCircle2, Mail } from 'lucide-react'
import { useAuthContext } from '../../../contexts/AuthContext'
import { api } from '../../../lib/api'
import { scheduleInstant } from '../../../lib/scheduledUpdates'
import type { components } from '../../../types/api.generated'
import { Button } from '../../ui/Button'
import { configControl, configLabel } from './configurationFields'

type Options = components['schemas']['CohortUpdateEmailOptions']
type Preview = components['schemas']['CohortUpdateEmailPreview']
type Signer = components['schemas']['CohortEmailOneOffSigner']
type Status = components['schemas']['CohortUpdateEmailStatus']
export type UpdateEmailRequest = components['schemas']['CohortUpdateEmailRequest']
type Category = NonNullable<UpdateEmailRequest['category']>
type SendTime = NonNullable<UpdateEmailRequest['send_time']>

/** What the update's save sends about email, and why it can't go yet. */
export interface UpdateEmailChoice {
  /** Sent as `cohort_email`; undefined says nothing, which keeps a confirmation while the words are unchanged. */
  request: UpdateEmailRequest | undefined
  /** Shown instead of saving, or ''. */
  problem: string
}

export const NO_EMAIL_CHOICE: UpdateEmailChoice = { request: undefined, problem: '' }

const clockFormat = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit', timeZone: 'UTC' })

function windowLabel(window: Options['send_window']) {
  const { weekdays, start_minute, end_minute } = window
  if (!weekdays || start_minute == null || end_minute == null) return 'any day or time, outside quiet hours'
  const time = (minute: number) => minute === 1440 ? 'end of day' : clockFormat.format(new Date(minute * 60_000))
  const days = weekdays.map((day) => `${day.slice(0, 1).toUpperCase()}${day.slice(1, 3)}`).join(', ')
  return `${days}, ${time(start_minute)}–${time(end_minute)}`
}

function people(count: number, one: string, many: string) {
  return `${count} ${count === 1 ? one : many}`
}

function signerLabel(signer: Pick<Signer, 'label' | 'name' | 'title'>) {
  // A title often repeats the role label (or a school's name its School label): show each once.
  return [...new Set([signer.label, signer.name, signer.title].filter(Boolean))].join(' · ')
}

/** One line about a posted update's email. */
export function updateEmailStatusLabel(status: Status) {
  const counts = status.counts
  switch (status.state) {
    case 'queued': return `Email queued${counts ? ` · ${people(counts.queued, 'waiting', 'waiting')}${counts.sent ? ` · ${counts.sent} sent` : ''}` : ''}`
    case 'sent': return `Email sent${counts ? ` to ${people(counts.sent, 'learner', 'learners')}` : ''}`
    case 'needs_confirmation':
      if (status.counts) return 'Email held · confirm it again to send'
      return status.cleared_reason === 'authority_lost' ? 'Email needs a current admin to confirm it again' : 'Email needs a new confirmation'
    case 'stopped': return 'Email stopped'
    case 'confirmed': return `Email confirmed${status.confirmed_by ? ` by ${status.confirmed_by}` : ''} · queued when posted`
    default: return ''
  }
}

const keyOf = (cohortId: number | null, title: string, body: string, sendTime: SendTime, scheduledFor: string | null | undefined) =>
  JSON.stringify([cohortId, title, body, sendTime, scheduleInstant(scheduledFor)])

/** Everything a confirmation covers: the words, the cohort, the send time, the type of email and the signer. */
const settingsKeyOf = (key: string, category: string, signer: string) => JSON.stringify([key, category, signer])

interface Confirmed { key: string; category: Category; signer_role_key: string; preview_digest: string; activation_version: number; send_time: SendTime }

/** When a learner's copy goes, for the confirmed preview. */
function timingLabel(sendTime: SendTime | undefined, scheduling: boolean, window: string) {
  if (!scheduling) return `Each learner gets their own copy at the next email run after posting (${window}).`
  return sendTime === 'learner_local'
    ? `Each learner gets their own copy at the first email run after the update posts, ${window} in their own time zone. Learners without a time zone get it in the school’s.`
    : `Each learner gets their own copy at the first email run after the update posts, ${window} in the school’s time zone.`
}

/**
 * "Also email" for a cohort update (school admins, while the school's cohort
 * email is on; it renders nothing otherwise). It starts unchecked. Checking it
 * shows the email for a sample learner and asks for confirmation; the save
 * carries that confirmation. Changing the title, body or cohort afterwards
 * needs a fresh confirmation. A scheduled update queues its email when the
 * hourly run posts it, by default in each learner's own time zone.
 */
export function UpdateEmailOption({ cohortId, title, body, posted, scheduling, scheduledFor = null, persistedScheduledFor, persistedCohortId, status, disabled, reload = 0, submittedEmail = false, onChange }: {
  /** The update's cohort, or null for everyone or staff. */
  cohortId: number | null
  /** The title and body exactly as the save sends them. */
  title: string
  body: string
  posted: boolean
  scheduling: boolean
  /** ISO 8601 scheduled publication time while scheduling, or null. */
  scheduledFor?: string | null
  /** Actual persisted scheduled publication time as loaded from the server, when editing a scheduled draft. */
  persistedScheduledFor?: string | null
  /** Stored cohort while the current cohort choices are loading. */
  persistedCohortId?: number | null
  /** The saved update's email state, when it has one. */
  status?: Status
  disabled: boolean
  /** Bumped when a save is refused because activation, the email or its confirmation changed: drop the confirmation, reload and ask for a new one. */
  reload?: number
  /** True after an uncertain create with email enabled so unchecking emits an explicit opt-out on replay. */
  submittedEmail?: boolean
  onChange: (choice: UpdateEmailChoice) => void
}) {
  // Only school admins can email a cohort; instructors keep in-app updates.
  const isAdmin = Boolean(useAuthContext()?.user?.is_admin)
  const stored = status && (status.consent || status.state === 'queued' || status.state === 'needs_confirmation') ? status : undefined
  const [options, setOptions] = useState<Options | null>(null)
  const [hidden, setHidden] = useState(false)
  const [loadError, setLoadError] = useState('')
  const [retryLoad, setRetryLoad] = useState(0)
  const [checked, setChecked] = useState(Boolean(stored))
  const [category, setCategory] = useState<Category>((status?.category as Category | null) ?? 'required_logistics')
  const [signer, setSigner] = useState(status?.signer_role_key ?? '')
  // Only a scheduled update offers the choice. Email posted now uses the school's window;
  // a posted update's email keeps the time it was confirmed with.
  const [chosenTime, setChosenTime] = useState<SendTime>(stored?.send_time === 'school' ? 'school' : 'learner_local')
  const sendTime: SendTime = scheduling ? chosenTime : posted ? stored?.send_time ?? 'school' : 'school'
  // The preview on screen and the words, send time, type and signer it shows.
  const [shown, setShown] = useState<{ key: string; preview: Preview } | null>(null)
  const [confirmed, setConfirmed] = useState<Confirmed | null>(null)
  const [error, setError] = useState('')
  const [working, setWorking] = useState(false)
  const previewRequest = useRef<AbortController | null>(null)
  const activeSchedule = scheduling ? scheduledFor : null
  const savedSchedule = persistedScheduledFor !== undefined ? persistedScheduledFor : activeSchedule
  // What the stored confirmation covers: the update, send time, persisted schedule instant, type and signer as loaded.
  const [initialKey] = useState(() => settingsKeyOf(
    keyOf(persistedCohortId === undefined ? cohortId : persistedCohortId, title, body, stored?.send_time ?? (scheduling ? 'learner_local' : 'school'), savedSchedule),
    status?.category ?? 'required_logistics', status?.signer_role_key ?? '',
  ))
  // A save refused since this loaded: the stored confirmation can't be used as it is.
  const [initialReload] = useState(reload)
  const refused = reload !== initialReload
  const key = settingsKeyOf(keyOf(cohortId, title, body, sendTime, activeSchedule), category, signer)
  const changed = key !== initialKey
  const scheduleChangedFromSaved = scheduling && persistedScheduledFor != null && scheduleInstant(persistedScheduledFor) !== scheduleInstant(activeSchedule)
  // A confirmation or preview counts only for the exact words, type and signer it covered.
  const fresh = confirmed && confirmed.key === key ? confirmed : null
  const preview = shown && shown.key === key ? shown.preview : null
  const unavailable = !isAdmin || hidden || cohortId === null

  useEffect(() => {
    setOptions(null)
    setLoadError('')
    setConfirmed(null)
    setShown(null)
    if (cohortId === null || !isAdmin) return
    const request = new AbortController()
    void api.getCohortUpdateEmail(cohortId, request.signal).then((result) => {
      if (request.signal.aborted) return
      if (result.data) {
        const loaded = result.data
        setHidden(false)
        setOptions(loaded)
        setSigner((current) => loaded.signers.some(({ role_key }) => role_key === current) ? current : loaded.signers[0]?.role_key ?? '')
      } else if (result.errorCode === 'cohort_email_unavailable' || result.status === 403) {
        setHidden(true)
      } else {
        setLoadError(result.error || 'Could not check email for this update.')
      }
    })
    return () => request.abort()
  }, [cohortId, isAdmin, reload, retryLoad])

  useEffect(() => () => previewRequest.current?.abort(), [])
  // New words, type or signer: a preview still loading is for the old ones.
  useEffect(() => { previewRequest.current?.abort() }, [key])

  // Report what the save should send.
  const choice: UpdateEmailChoice = (() => {
    if (unavailable) return NO_EMAIL_CHOICE
    // A posted update without email, or whose email is finished, only shows its state.
    if (posted && (!status || status.state === 'sent' || status.state === 'stopped' || status.state === 'off')) return NO_EMAIL_CHOICE
    if (!checked) return stored || submittedEmail ? { request: { enabled: false }, problem: '' } : NO_EMAIL_CHOICE
    if (fresh) {
      const { category: chosen, signer_role_key, preview_digest, activation_version, send_time } = fresh
      const request: UpdateEmailRequest = { enabled: true, category: chosen, signer_role_key, preview_digest, activation_version }
      return { request: scheduling || send_time !== 'school' ? { ...request, send_time } : request, problem: '' }
    }
    if (refused) return { request: undefined, problem: 'Preview and confirm the email again, or turn off “Also email”.' }
    // Saving changes nothing about email while the confirmation still covers the update.
    if (!changed && posted && status?.state === 'queued') return NO_EMAIL_CHOICE
    if (!changed && status?.state === 'confirmed') return NO_EMAIL_CHOICE
    if (posted && status?.state === 'needs_confirmation') return { request: undefined, problem: 'This update’s email is held. Preview and confirm it again, or turn off “Also email” to stop it.' }
    if (posted && status?.state === 'queued') return { request: undefined, problem: 'You changed the update or its email after the email was confirmed. Preview and confirm the email again, or turn email off.' }
    if (!posted && status?.state === 'confirmed' && scheduleChangedFromSaved) {
      return { request: undefined, problem: 'The schedule time differs from the saved time. Preview and confirm the email for the new time, or turn off “Also email”.' }
    }
    return { request: undefined, problem: 'Preview and confirm the email, or turn off “Also email”.' }
  })()
  const choiceKey = JSON.stringify(choice)
  useEffect(() => {
    onChange(JSON.parse(choiceKey) as UpdateEmailChoice)
  }, [choiceKey, onChange])

  if (!isAdmin || hidden || cohortId === null) return null
  // A posted update without email can't add it, and finished email only shows its state.
  if (posted && (!status || status.state === 'sent' || status.state === 'stopped' || status.state === 'off')) {
    const line = status ? updateEmailStatusLabel(status) : ''
    return line ? <p className="flex items-center gap-2 text-sm text-ink-secondary" data-testid="update-email-status"><Mail className="size-4 shrink-0" aria-hidden="true" />{line}</p> : null
  }

  function reset() {
    previewRequest.current?.abort()
    setShown(null)
    setError('')
  }

  // A new send time, type or signer needs its own preview and confirmation.
  function changeSettings(update: () => void) {
    update()
    setConfirmed(null)
    reset()
  }

  async function showPreview() {
    if (!options || cohortId === null || working) return
    if (!title.trim() || !body.trim()) return setError('Write the title and update before previewing the email.')
    if (scheduling && !scheduledFor) return setError('Choose the day and time before previewing the email.')
    reset()
    const request = new AbortController()
    previewRequest.current = request
    setWorking(true)
    const previewed = key
    const draft: components['schemas']['CohortUpdateEmailDraft'] = {
      title,
      body,
      category,
      signer_role_key: signer,
      ...(scheduling && scheduledFor ? { scheduled_for: scheduledFor } : {}),
      ...(scheduling || sendTime !== 'school' ? { send_time: sendTime } : {}),
    }
    const result = await api.previewCohortUpdateEmail(cohortId, draft, request.signal)
    // A newer preview owns the spinner; one dropped for new words releases it.
    if (previewRequest.current === request) setWorking(false)
    if (request.signal.aborted) return
    if (result.data) setShown({ key: previewed, preview: result.data })
    else setError(result.error || 'Could not preview the email.')
  }

  function confirm() {
    if (!preview) return
    setConfirmed({ key, category, signer_role_key: signer, preview_digest: preview.preview_digest, activation_version: preview.activation_version,
      send_time: preview.send_time })
    setShown(null)
  }

  const learners = options ? people(options.audience.students, 'learner', 'learners') : 'learners'
  return (
    <div className="min-w-0 space-y-3 rounded-xl border border-line p-3" data-testid="update-email-option">
      <label className="flex min-h-11 items-center gap-2 text-sm font-semibold text-ink">
        <input
          type="checkbox"
          checked={checked}
          disabled={disabled || (!options && !stored)}
          onChange={(event) => { setChecked(event.target.checked); reset() }}
          className="h-4 w-4 rounded border-line-strong accent-action-primary"
        />
        Also email
        <span className="font-normal text-ink-secondary">{options ? `to ${learners} in this cohort` : ''}</span>
      </label>
      {status && status.state !== 'off' && <p className="text-sm text-ink-secondary" data-testid="update-email-status">{updateEmailStatusLabel(status)}</p>}
      {loadError && <div role="alert" className="flex flex-wrap items-center gap-2 text-sm text-danger-ink">
        <p>{loadError}</p>
        <Button type="button" variant="secondary" disabled={disabled} onClick={() => setRetryLoad((value) => value + 1)}>Retry</Button>
      </div>}
      {!checked && (stored || submittedEmail) && (
        <p role="status" className="text-sm text-ink-secondary">
          {posted ? 'Saving stops email that hasn’t gone out yet.' : 'Saving turns email off for this update.'}
        </p>
      )}
      {checked && posted && stored && !fresh && (
        <p className="text-sm text-ink-secondary">Uncheck to stop email that hasn’t gone out. Confirm again to send new words or a new signer.</p>
      )}
      {checked && !posted && status?.state === 'confirmed' && !fresh && scheduleChangedFromSaved && (
        <p role="status" className="text-sm text-ink-secondary">
          Saving will reschedule this update to the hourly time above. Preview and confirm the email for the new time, or turn off “Also email”.
        </p>
      )}
      {checked && options && !options.archived && (
        <fieldset disabled={disabled || working} className="min-w-0 space-y-3">
          <legend className="sr-only">Email settings</legend>
          <div className="grid gap-3 sm:grid-cols-2">
            <label className={configLabel}>
              Type of email
              <select className={configControl} value={category} onChange={(event) => { const next = event.target.value as Category; changeSettings(() => setCategory(next)) }}>
                <option value="required_logistics">Required class information</option>
                <option value="optional">Optional</option>
              </select>
            </label>
            <label className={configLabel}>
              Sign as
              <select className={configControl} value={signer} onChange={(event) => { const next = event.target.value; changeSettings(() => setSigner(next)) }}>
                {options.signers.map((option) => <option key={option.role_key} value={option.role_key}>{signerLabel(option)}</option>)}
              </select>
            </label>
            {scheduling && (
              <label className={`${configLabel} sm:col-span-2`}>
                Send each copy
                <select className={configControl} value={chosenTime} onChange={(event) => { const next = event.target.value as SendTime; changeSettings(() => setChosenTime(next)) }}>
                  <option value="learner_local">In each learner’s time zone</option>
                  <option value="school">In the school’s time zone</option>
                </select>
              </label>
            )}
          </div>
          {fresh ? (
            <p role="status" className="flex items-start gap-2 text-sm text-success-ink">
              <CheckCircle2 className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
              {posted ? 'Email confirmed. Save changes to send these words to anyone still waiting.'
                : scheduling ? 'Email confirmed. It’s queued when the update posts.' : 'Email confirmed. It’s queued when you post.'}
            </p>
          ) : !preview && (
            <Button type="button" variant="secondary" onClick={() => void showPreview()} disabled={working || !signer}>
              {working ? 'Preparing preview…' : 'Preview email'}
            </Button>
          )}
        </fieldset>
      )}
      {checked && options?.archived && <p className="text-sm text-ink-secondary">Archived cohorts cannot send email.</p>}
      {preview && (
        <div className="min-w-0 space-y-3 rounded-xl bg-surface-sunken p-3 text-sm text-ink" role="group" aria-label="Review the email">
          <p className="break-words"><span className="font-semibold">Subject</span> <span
            dangerouslySetInnerHTML={{ __html: DOMPurify.sanitize(preview.preview.subject, { ALLOWED_TAGS: [], ALLOWED_ATTR: [] }) }}
          /></p>
          <div className="max-h-72 overflow-auto whitespace-pre-wrap [overflow-wrap:anywhere] [&_a]:underline"
            dangerouslySetInnerHTML={{ __html: DOMPurify.sanitize(preview.preview.body, { ALLOWED_TAGS: ['a'], ALLOWED_ATTR: ['href'] }) }}
          />
          {(preview.preview.signature.name || preview.preview.signature.title) && (
            <div className="whitespace-pre-wrap [overflow-wrap:anywhere]">
              {preview.preview.signature.name && <p>{preview.preview.signature.name}</p>}
              {preview.preview.signature.title && <p>{preview.preview.signature.title}</p>}
            </div>
          )}
          <ul className="list-disc space-y-1 border-t border-line pt-3 pl-5 text-ink-secondary">
            <li className="break-words">{preview.preview.category === 'optional' ? 'Optional email' : 'Required class information'} to {people(preview.audience.students, 'learner', 'learners')}, signed by {signerLabel(preview.preview.signer)}.</li>
            <li>{timingLabel(preview.send_time, scheduling || preview.send_time === 'learner_local', windowLabel(preview.send_window))} If sending is paused, it waits up to {options?.validity_days ?? 7} days.</li>
            <li>The update posts in the app as usual. Markdown shows as typed in the email.</li>
          </ul>
          <div className="flex flex-col gap-2 sm:flex-row">
            <Button type="button" onClick={confirm}>Confirm email</Button>
            <Button type="button" variant="secondary" onClick={() => setShown(null)}>Change</Button>
          </div>
        </div>
      )}
      {error && (
        <p role="alert" className="flex min-w-0 items-start gap-2 text-sm text-danger-ink">
          <AlertCircle className="mt-0.5 size-4 shrink-0" aria-hidden="true" /><span className="min-w-0 break-words">{error}</span>
        </p>
      )}
    </div>
  )
}
