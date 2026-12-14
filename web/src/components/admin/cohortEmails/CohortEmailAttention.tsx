import { useEffect, useRef, useState } from 'react'
import { Link, useInRouterContext } from 'react-router-dom'
import { Button } from '../../ui/Button'
import { api } from '../../../lib/api'
import { formatShortDateTime } from '../../../lib/format'
import type { components } from '../../../types/api.generated'

type Attention = components['schemas']['CohortEmailAttention']
type Item = components['schemas']['CohortEmailAttentionItem']
type Resolution = components['schemas']['CohortEmailAttentionResolution']
type Outcome = Resolution['resolution_code']

const reasons: Record<string, string> = {
  reapproval_required: 'Schedule needs reapproval',
  signer_needs_reassignment: 'Signer needs reassignment',
  required_mail_held: 'Required email is on hold',
  required_mail_failed: 'Required email failed',
  required_mail_suppressed: 'Required email was blocked',
  required_mail_uncertain: 'Delivery outcome is uncertain',
  required_mail_at_cutoff: 'Required email reached cutoff',
}

/**
 * An update's email is confirmed again from the update, not the schedule.
 * When it signs as the school, nobody needs reassigning: only the admin who
 * confirmed it lost the authority to send it.
 */
function updateEmailCopy(item: Item, actionable: boolean) {
  const update = item.update_email
  if (!update || !['signer_needs_reassignment', 'reapproval_required'].includes(item.reason_code)) return null
  if (!actionable || !item.can_reconfirm_update) return { heading: 'Update email review', detail: '' }
  if (item.reason_code === 'signer_needs_reassignment') {
    return {
      heading: 'Update email needs a current admin',
      detail: update.school_signed
        ? 'The confirming admin or school signature needs review. It still signs as the school. A current admin confirms it again from the update.'
        : 'The confirming admin or signer for this email needs review. A current admin confirms it again from the update, as the school or as one of their own roles.',
    }
  }
  if (item.reason_code === 'reapproval_required') {
    if (update.no_eligible_tick) {
      return {
        heading: 'No send window fits this update email',
        detail: 'Check the cohort’s allowed send window and quiet hours so a send time fits before cutoff, then preview and confirm the email again from the update.',
      }
    }
    return { heading: 'Update email needs confirming again', detail: 'Review and confirm the current update copy from the update before emailing it.' }
  }
  return null
}

const outcomes: Record<string, string> = {
  failed: 'The send failed.',
  expired: 'The send expired.',
  uncertain: 'The provider may have accepted the email.',
}

const resolutions: Record<string, string> = {
  resolved_separately: 'Resolved separately',
  replaced_with_one_off: 'Replacement recorded',
  reapproved: 'Reapproved',
  cleared_automatically: 'Cleared automatically',
  no_longer_applicable: 'Closed',
}

function UpdateReviewLink({ cohortId, announcementId }: { cohortId: number; announcementId: number }) {
  const inRouter = useInRouterContext()
  const path = `/announcements/${announcementId}?scope=manage&audience=cohort&cohort_id=${cohortId}&edit=1`
  const className = 'app-link inline-flex min-h-11 items-center px-2'
  return inRouter ? (
    <Link
      to={path}
      state={{ returnTo: `/admin/cohorts/${cohortId}?tab=communication#email-attention`, returnLabel: 'Cohort email attention' }}
      className={className}
    >
      Review update
    </Link>
  ) : (
    <a href={path} className={className}>Review update</a>
  )
}

export function CohortEmailAttention({ cohortId, refreshKey, onDeliveryChanged }: {
  cohortId: number
  refreshKey: number
  onDeliveryChanged?: () => void
}) {
  const [data, setData] = useState<Attention | null>(null)
  const [revision, setRevision] = useState(0)
  const [notice, setNotice] = useState('')
  const [error, setError] = useState('')
  const [working, setWorking] = useState(false)
  const [review, setReview] = useState<{ item: Item; outcome: Outcome } | null>(null)
  const [reviewed, setReviewed] = useState(false)
  const [evidence, setEvidence] = useState<'reconciled' | 'acknowledged' | ''>('')
  const activeRead = useRef<AbortController | null>(null)

  useEffect(() => {
    const request = new AbortController()
    activeRead.current = request
    void api.getCohortEmailAttention(cohortId, request.signal).then((result) => {
      if (request.signal.aborted) return
      setData(result.data)
      setError(result.data ? '' : result.error || 'Could not load cohort email attention.')
      setReview((current) => {
        if (!current || !result.data?.actionable) return null
        const item = result.data.items.find((row) => row.id === current.item.id)
        if (!item || item.resolved_at || item.outcome_version !== current.item.outcome_version) return null
        const allowed = current.outcome === 'replaced_with_one_off' ? item.can_record_replacement : item.can_resolve_separately
        return allowed ? { ...current, item } : null
      })
    })
    return () => request.abort()
  }, [cohortId, revision, refreshKey])

  async function setPause(pause: boolean) {
    setWorking(true)
    setNotice('')
    setError('')
    const result = await api.setCohortEmailPause(cohortId, pause)
    setWorking(false)
    if (!result.data) {
      setError(result.error || 'Could not update the cohort email pause.')
      return
    }
    const { paused_at, in_flight_count } = result.data
    activeRead.current?.abort()
    setData((current) => current && { ...current, paused_at })
    setRevision((current) => current + 1)
    const inProgress = in_flight_count === 1 ? '1 send had already started and can finish.' :
      `${in_flight_count} sends had already started and can finish.`
    setNotice(pause ? `Cohort email paused. ${inProgress}` : 'Cohort email resumed. Approved email still follows school holds, send windows, and other delivery checks.')
  }

  function beginReview(item: Item, outcome: Outcome) {
    setReviewed(false)
    setEvidence('')
    setError('')
    setReview({ item, outcome })
  }

  async function resolve() {
    if (!review || working) return
    const { item, outcome } = review
    const replaces = outcome === 'replaced_with_one_off'
    if (replaces && (!item.outcome_version || !reviewed || (item.requires_duplicate_ack && !evidence))) return
    const input: Resolution = replaces && item.outcome_version ? {
      resolution_code: outcome,
      outcome_version: item.outcome_version,
      reconciled_prior_outcome: evidence === 'reconciled',
      acknowledge_duplicate_risk: evidence === 'acknowledged',
    } : { resolution_code: 'resolved_separately' }
    setWorking(true)
    setError('')
    setNotice('')
    const result = await api.resolveCohortEmailAttention(cohortId, item.id, input)
    setWorking(false)
    if (!result.data) {
      setError(result.error || 'Could not save this resolution.')
      return
    }
    const updated = result.data
    activeRead.current?.abort()
    setData((current) => current && { ...current, items: current.items.map((row) => row.id === item.id ? updated : row) })
    setReview(null)
    setRevision((current) => current + 1)
    if (!replaces) onDeliveryChanged?.()
    setNotice(replaces ? 'Replacement recorded.' : 'Outside resolution recorded.')
  }

  return (
    <section id="email-attention" tabIndex={-1} aria-labelledby="email-attention-heading"
      className="app-surface min-w-0 scroll-mt-20 space-y-4 p-5 sm:p-6">
      <header className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 id="email-attention-heading" className="text-lg font-bold text-ink">Cohort email attention</h2>
          {data && <p className="mt-1 text-sm text-ink-secondary">
            {data.actionable ? (data.paused_at ? 'Dispatch paused' : 'Cohort pause is off') : 'Read-only review history'}
          </p>}
        </div>
        {data?.actionable && <Button variant="secondary" disabled={working} onClick={() => void setPause(!data.paused_at)}>
          {data.paused_at ? 'Resume cohort email' : 'Pause cohort email'}
        </Button>}
      </header>
      {notice && <p role="status" className="text-sm text-ink">{notice}</p>}
      {error && <div role="alert" className="space-y-2 text-sm text-danger-ink">
        <p>{error}</p>
        <Button variant="secondary" disabled={working} onClick={() => setRevision((value) => value + 1)}>Refresh attention</Button>
      </div>}
      {!data && !error && <p role="status" className="text-sm text-ink-muted">Loading cohort email attention…</p>}
      {data?.items.length === 0 && <p className="text-sm text-ink-muted">No email issues to review.</p>}
      {!!data?.items.length && <ul className="space-y-3">
        {data.items.map((item) => { const updateCopy = updateEmailCopy(item, data.actionable); return (
          <li key={item.id} className="space-y-3 rounded-xl border border-line p-4 text-sm">
            <h3 className="font-semibold text-ink">{updateCopy?.heading || reasons[item.reason_code] || 'Cohort email needs review'}</h3>
            {updateCopy?.detail && <p className="text-ink-secondary">{updateCopy.detail}</p>}
            {(item.template_name || item.recipient_name) && <p className="break-words text-ink-secondary">
              {[item.template_name, item.recipient_name].filter(Boolean).join(' · ')}
            </p>}
            {item.cutoff_at && <p className="text-ink-secondary">Cutoff <time dateTime={item.cutoff_at}>{formatShortDateTime(item.cutoff_at, 'TBD', data.school_time_zone)}</time></p>}
            {item.resolved_at ? <p className="text-ink-secondary">{resolutions[item.resolution_code || ''] || 'Resolved'}</p> :
              data.actionable && review?.item.id !== item.id && <div className="flex flex-wrap gap-2">
                {item.can_reapprove && <a href="#email-timeline" className="app-link inline-flex min-h-11 items-center px-2">Review schedule</a>}
                {item.can_reconfirm_one_off && <a href="#cohort-email-one-off" className="app-link inline-flex min-h-11 items-center px-2">Review one-off email</a>}
                {item.can_reconfirm_update && item.announcement_id != null && <UpdateReviewLink cohortId={cohortId} announcementId={item.announcement_id} />}
                {item.can_resolve_separately && <Button variant="secondary" disabled={working} onClick={() => beginReview(item, 'resolved_separately')}>Save outside resolution</Button>}
                {item.can_record_replacement && <Button variant="secondary" disabled={working} onClick={() => beginReview(item, 'replaced_with_one_off')}>
                  Review replacement
                </Button>}
              </div>}
            {review?.item.id === item.id && <div className="space-y-3" aria-label="Confirm resolution">
              {review.outcome === 'replaced_with_one_off' ? <>
                <p className="text-ink-secondary">{outcomes[item.prior_state || '']}</p>
                <label className="flex min-h-11 items-center gap-2">
                  <input type="checkbox" checked={reviewed} onChange={(event) => setReviewed(event.target.checked)} />
                  I reviewed the prior outcome and arranged a separate one-off replacement.
                </label>
                {item.requires_duplicate_ack && <fieldset className="space-y-1">
                  <legend className="font-semibold">How did you handle possible duplicate delivery?</legend>
                  <label className="flex min-h-11 items-center gap-2">
                    <input type="radio" name="replacement-evidence" checked={evidence === 'reconciled'} onChange={() => setEvidence('reconciled')} />
                    I reconciled the prior outcome and confirmed a replacement was needed.
                  </label>
                  <label className="flex min-h-11 items-center gap-2">
                    <input type="radio" name="replacement-evidence" checked={evidence === 'acknowledged'} onChange={() => setEvidence('acknowledged')} />
                    I acknowledge that the recipient may get a duplicate email.
                  </label>
                </fieldset>}
              </> : <p className="text-ink-secondary">Confirm that you handled this issue outside the cohort email schedule.</p>}
              <div className="flex flex-wrap gap-2">
                <Button disabled={working || (review.outcome === 'replaced_with_one_off' && (!reviewed || (item.requires_duplicate_ack && !evidence)))}
                  onClick={() => void resolve()}>Confirm resolution</Button>
                <Button variant="secondary" disabled={working} onClick={() => setReview(null)}>Cancel</Button>
              </div>
            </div>}
          </li>
        ) })}
      </ul>}
    </section>
  )
}
