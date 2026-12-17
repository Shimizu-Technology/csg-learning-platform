import { useStudentExperience } from '../../lib/studentExperience'
import { activityDestination as activityPath } from '../../lib/activityDestination'
import { GRADE_EXPORT_ACTIVITY_LABELS } from '../../lib/activityLabels'
import { useCallback, useEffect, useRef, useState } from 'react'
import { Link, useLocation, useSearchParams } from 'react-router-dom'
import { Activity, RefreshCw } from 'lucide-react'
import { api } from '../../lib/api'
import { formatShortDateTime } from '../../lib/format'
import { formatLessonTitle } from '../../lib/lessonTitle'
import { Button } from '../ui/Button'
import { RecordLink } from './RecordLink'
import type { ActivityEvent, Submission } from '../../types/api'

const categories = [
  { value: '', label: 'All' },
  { value: 'account', label: 'Sign-ins' },
  { value: 'learning', label: 'Learning' },
  { value: 'work', label: 'Work' },
] as const

const labels: Record<string, string> = {
  ...GRADE_EXPORT_ACTIVITY_LABELS,
  account_signed_in: 'Signed in',
  checkpoint_completed: 'Marked complete',
  checkpoint_reopened: 'Marked not complete',
  video_started: 'Started a lesson video',
  video_completed: 'Completed a lesson video',
  recording_started: 'Started a class recording',
  recording_completed: 'Completed a class recording',
  submission_created: 'Submitted work',
  submission_updated: 'Updated submitted work',
  submission_graded: 'Graded submitted work',
  help_request_replied: 'Replied to a help request',
}

export function ActivityTimeline({ userId, cohortId, submissions }: {
  userId?: number
  cohortId?: number
  submissions?: Pick<Submission, 'id' | 'lesson_id' | 'lesson_title' | 'content_block_title' | 'num_submissions'>[]
}) {
  const { v2 } = useStudentExperience()
  const [searchParams, setSearchParams] = useSearchParams()
  const location = useLocation()
  const categoryParam = searchParams.get('activity_category') || ''
  const ownLearner = v2 && !userId
  const category = categories.some((option) => option.value === categoryParam) ? categoryParam : ''
  const setCategory = (value: string) => setSearchParams((previous) => {
    const next = new URLSearchParams(previous)
    if (value) next.set('activity_category', value)
    else next.delete('activity_category')
    return next
  }, { replace: true })
  const [rows, setRows] = useState<ActivityEvent[]>([])
  const [nextBeforeId, setNextBeforeId] = useState<number | null>(null)
  const [loading, setLoading] = useState(true)
  const [loadingMore, setLoadingMore] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const generation = useRef(0)

  const load = useCallback(async (beforeId?: number) => {
    const current = ++generation.current
    if (beforeId) setLoadingMore(true)
    else { setLoading(true); setError(null); setRows([]); setNextBeforeId(null) }
    const result = await api.getActivityEvents({ user_id: userId, cohort_id: cohortId, category: category || undefined, before_id: beforeId })
    if (current !== generation.current) return
    if (result.data) {
      setRows((previous) => beforeId ? [...previous, ...result.data!.activity_events] : result.data!.activity_events)
      setNextBeforeId(result.data.next_before_id)
      setError(null)
    } else {
      setError(result.error || 'Could not load activity history.')
    }
    setLoading(false)
    setLoadingMore(false)
  }, [category, cohortId, userId])

  useEffect(() => {
    void load()
    return () => { generation.current++ }
  }, [load])

  const submissionsById = new Map(submissions?.map((submission) => [submission.id, submission]))
  const enhancedChips = v2 || Boolean(userId)

  return <section className="app-surface overflow-hidden">
    <div className="flex flex-wrap items-start justify-between gap-3 border-b border-line px-5 py-5 sm:px-6">
      <div><div className="flex items-center gap-2"><Activity className="h-5 w-5 text-ink-muted" aria-hidden="true" /><h2 className="text-lg font-bold text-ink">Activity history</h2></div><p className="mt-1 text-sm text-ink-muted">Sign-ins, learning progress, and work saved by the app.</p></div>
      <Button variant="quiet" size="sm" onClick={() => void load()} disabled={loading}><RefreshCw className="h-4 w-4" aria-hidden="true" />Refresh</Button>
    </div>
    <div className="flex flex-wrap gap-2 px-5 py-4 sm:px-6" aria-label="Activity filters">{categories.map((option) => <button key={option.value} type="button" aria-pressed={category === option.value} onClick={() => setCategory(option.value)} className={`pressable ${enhancedChips ? 'inline-flex min-h-11 min-w-11 items-center justify-center' : 'min-h-11'} rounded-full border px-3 text-sm font-semibold ${category === option.value ? 'border-ink bg-surface-sunken text-ink' : 'border-line text-ink-secondary hover:bg-surface-sunken'}`}>{option.label}</button>)}</div>
    {error && <div role="alert" className="mx-5 mb-4 rounded-xl border border-warning-line bg-warning-soft px-4 py-3 text-sm text-warning-ink sm:mx-6">{error} <button type="button" onClick={() => void load()} className="inline-flex min-h-11 items-center font-semibold underline">Try again</button></div>}
    {loading ? <p className="px-5 pb-6 text-sm text-ink-muted sm:px-6">Loading activity…</p> : rows.length === 0 ? <p className="px-5 pb-6 text-sm text-ink-muted sm:px-6">{(v2 || Boolean(userId)) && category ? `${{ account: 'No sign-ins recorded yet.', learning: 'No learning activity recorded yet.', work: 'No work activity recorded yet.' }[category]}${ownLearner ? '' : ' Earlier activity was not backfilled.'}` : ownLearner ? 'Your activity will appear here as you learn.' : 'No activity recorded in this category yet. Earlier activity was not backfilled.'}</p> : <ol className="divide-y divide-line border-t border-line">{rows.map((event) => {
      const destination = event.destination
      const submission = destination?.kind === 'submission' && destination.submission_id !== undefined
        ? submissionsById.get(destination.submission_id)
        : undefined
      const label = labels[event.event_type] || 'Activity recorded'
      const path = activityPath(event, `${location.pathname}${location.search}`)
      return (
        <li key={event.id} className="flex gap-3 px-5 py-4 sm:px-6">
          <span className="mt-1 h-2.5 w-2.5 shrink-0 rounded-full bg-ink-disabled" aria-hidden="true" />
          <div className="min-w-0 flex-1">
            <p className="text-sm font-semibold text-ink [overflow-wrap:anywhere]">
              {submission ? (
                <RecordLink record={{ type: 'lesson', id: submission.lesson_id, cohortId }} variant="plain" touchTarget>
                  {formatLessonTitle(submission.lesson_id, submission.lesson_title)}
                </RecordLink>
              ) : (
                `${label}${event.record_label ? ` · ${event.record_label}` : ''}`
              )}
            </p>
            <p className="mt-1 text-xs leading-5 tabular-nums text-ink-muted [overflow-wrap:anywhere]">
              {submission && `${submission.content_block_title} · Attempt ${submission.num_submissions} · ${label} · `}
              {formatShortDateTime(event.created_at)}{event.cohort_name ? ` · ${event.cohort_name}` : ''}{event.actor.id !== event.subject_user_id ? ` · By ${event.actor.name}` : ''}
            </p>
            {event.evidence === 'player_reported' && <p className="mt-1 text-xs text-ink-muted">Player reported progress; this does not verify attention.</p>}
            {path && <Link to={path} className="app-link mt-1 inline-flex min-h-11 items-center text-xs font-semibold">{destination?.kind === 'submission' ? 'Open submission' : destination?.kind === 'recording' ? 'Open recording' : 'Open lesson'}</Link>}
          </div>
        </li>
      )
    })}</ol>}
    {nextBeforeId && !loading && <div className="border-t border-line px-5 py-4 sm:px-6"><Button variant="secondary" disabled={loadingMore} onClick={() => void load(nextBeforeId)}>{loadingMore ? 'Loading…' : 'Show earlier activity'}</Button></div>}
  </section>
}
