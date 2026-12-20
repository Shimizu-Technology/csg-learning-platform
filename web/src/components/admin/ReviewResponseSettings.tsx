import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { api, type FeatureSettingsData } from '../../lib/api'
import { courseReviewLine } from '../../lib/reviewCopy'
import { RecordLink } from '../shared/RecordLink'
import { Button } from '../ui/Button'

type Offer = Exclude<FeatureSettingsData['review_offer'], undefined>
export type ReviewDraft = { review_offer?: Offer; review_response_time?: string | null }
export type SavedReviewResponse = { cohortId: number; changes: ReviewDraft }

interface Props {
  cohortId?: number
  onDraftChange?: (changes: ReviewDraft | undefined) => void
  savedResponse?: SavedReviewResponse
  children?: ReactNode
}

export function ReviewResponseSettings({ cohortId, onDraftChange, savedResponse, children }: Props) {
  const [value, setValue] = useState('')
  const [offer, setOffer] = useState<Offer>(null)
  const [saved, setSaved] = useState<ReviewDraft>({})
  const [fallback, setFallback] = useState('')
  const [reviewWorkMarked, setReviewWorkMarked] = useState<boolean | undefined>(undefined)
  const [reviewWorkBlock, setReviewWorkBlock] = useState<FeatureSettingsData['course_review_work_block']>(null)
  const [loaded, setLoaded] = useState(false)
  const [attempt, setAttempt] = useState(0)
  const [saving, setSaving] = useState(false)
  const [message, setMessage] = useState('')
  useEffect(() => {
    let active = true
    api.getFeatureSettings(cohortId).then(r => {
      if (!active) return
      if (!r.data || r.error || r.fromCache) throw new Error()
      const time = cohortId ? r.data.review_response_time_override : r.data.review_response_time
      const review = r.data.review_offer ?? null
      setValue(time || '')
      setOffer(review)
      setSaved({ review_offer: review, review_response_time: time || null })
      setFallback(r.data.review_response_time_default || 'usually reviewed within 2 days')
      setReviewWorkMarked(r.data.course_review_work_marked)
      setReviewWorkBlock(r.data.course_review_work_block ?? null)
      setLoaded(true)
    }).catch(() => { if (active) setMessage('Could not load review settings.') })
    return () => { active = false }
  }, [cohortId, attempt])

  useEffect(() => {
    if (loaded && savedResponse && savedResponse.cohortId === cohortId) {
      setSaved(previous => ({ ...previous, ...savedResponse.changes }))
    }
  }, [cohortId, loaded, savedResponse])

  const changes = useMemo(() => {
    const draft: ReviewDraft = {}
    if (offer !== saved.review_offer) draft.review_offer = offer
    if (offer !== 'none' && value.trim() !== (saved.review_response_time || '').trim()) {
      draft.review_response_time = value.trim() || null
    }
    return Object.keys(draft).length ? draft : undefined
  }, [offer, value, saved])
  useEffect(() => {
    if (loaded) onDraftChange?.(changes)
  }, [loaded, changes, onDraftChange])

  async function save() {
    if (!changes) return
    setSaving(true)
    setMessage('')
    try {
      const r = await api.saveFeatureSettings(changes, cohortId)
      if (!r.data || r.error) throw new Error()
      setSaved({ ...saved, ...changes })
      setMessage('Review settings saved.')
    } catch { setMessage('Could not save review settings. Try again.') }
    finally { setSaving(false) }
  }

  const needsTime = offer === 'project' || offer === 'check_card'
  return <section className="mt-5 space-y-3 border-t border-line pt-5" aria-label="Review response time">
    {!loaded && !message && <p role="status">Loading review settings…</p>}
    {!loaded && message && <>
      <p role="alert" className="text-sm text-ink-secondary">{message}</p>
      <Button variant="secondary" onClick={() => { setMessage(''); setAttempt(n => n + 1) }}>Try again</Button>
    </>}
    {loaded && <>
      {cohortId && <label className="block text-sm font-semibold">Included review
        <select className="app-control mt-2 min-h-11 w-full" disabled={saving} value={offer ?? ''} onChange={e => setOffer((e.target.value || null) as Offer)}>
          <option value="">Standard instructor review</option>
          <option value="project">Project review</option>
          <option value="check_card">One written reply to a check card</option>
          <option value="none">No project review</option>
        </select>
      </label>}
      {offer !== 'none' && <>
        <label className="block text-sm font-semibold">Typical response time
          <input id="course-review-time" aria-describedby="course-review-help" className="app-control mt-2 min-h-11 w-full" maxLength={200} value={value} disabled={saving} onChange={e => setValue(e.target.value)} placeholder={needsTime ? 'within 5 Guam business days' : fallback} />
        </label>
        <p id="course-review-help" className="text-sm text-ink-secondary">{needsTime
          ? 'Save a reply time for this course before enabling checkout. Clearing it stops new checkouts.'
          : cohortId ? `Leave blank to inherit the school default: ${fallback}.` : 'Learners see this while waiting for instructor review. Cohorts can override this default.'}</p>
      </>}
      {cohortId && <p className="text-sm text-ink-secondary [overflow-wrap:anywhere]">
        <span className="font-semibold">Catalog preview</span><br />
        {courseReviewLine({ review_offer: offer, instructor_response_target: value.trim() || (offer ? null : fallback) })}
      </p>}
      {cohortId && needsTime && reviewWorkMarked === false && (
        <div role="status" data-testid="missing-course-review-work" className="rounded-xl border border-warning-line bg-warning-soft px-3.5 py-2.5 text-sm text-warning-ink">
          <p className="font-semibold">No work is marked for review yet</p>
          <p className="mt-1">Open a published lesson in this course’s curriculum and mark the one exercise or code challenge this review covers. Until one is marked, students won’t see a review promise in lessons.</p>
        </div>
      )}
      {cohortId && needsTime && reviewWorkMarked === true && reviewWorkBlock && (
        <p className="text-sm text-ink-secondary [overflow-wrap:anywhere]">
          <span className="font-semibold">Reviewed work:</span> “{reviewWorkBlock.title}” in <RecordLink record={{ type: 'lesson', id: reviewWorkBlock.lesson_id }}>{reviewWorkBlock.lesson_title}</RecordLink>.
        </p>
      )}
      {!onDraftChange && <Button disabled={!changes || saving || (!cohortId && !value.trim())} variant="secondary" onClick={() => void save()}>{saving ? 'Saving…' : cohortId ? 'Save review settings' : 'Save response time'}</Button>}
    </>}
    {children}
    {onDraftChange && <p className="text-sm text-ink-secondary">Use Save settings below to apply your review settings.</p>}
    {loaded && message && <p role="status" className="text-sm text-ink-secondary">{message}</p>}
  </section>
}
