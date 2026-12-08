import { useCallback, useEffect, useRef, useState } from 'react'
import { ChevronLeft, ChevronRight, ClipboardCheck, Shuffle } from 'lucide-react'
import { Link, useLocation, useSearchParams } from 'react-router-dom'
import { EmptyState } from '../../../components/shared/EmptyState'
import { LoadError } from '../../../components/shared/LoadError'
import { LoadingSpinner } from '../../../components/shared/LoadingSpinner'
import { Badge } from '../../../components/ui/Badge'
import { Button } from '../../../components/ui/Button'
import { FilterChip } from '../../../components/ui/Choice'
import { PageHeader } from '../../../components/ui/PageHeader'
import { api } from '../../../lib/api'
import { formatShortDate, formatShortDateTime } from '../../../lib/format'
import { listLinkState } from '../../../lib/navigationContext'
import { hintReviewConversationPath } from '../../../lib/routes'
import type { components } from '../../../types/api.generated'
import { FLAG_LABELS, FLAG_TONES } from './labels'
import { ReviewMarkEditor, type ReviewMark } from './ReviewMarkEditor'

type Review = components['schemas']['StudyHelperReview']
type Problems = components['schemas']['StudyHelperReviewProblemsResponse']
type View = 'week' | 'problems'

/**
 * The platform owner's weekly review (spec story 53): Sample 10 picks
 * conversations from the past week at every school, each is marked Fine or
 * Problem with a short note, and Problems lists every Problem mark, the
 * evaluation backlog. The view and page live in the address, so coming back
 * from a conversation returns to the same list.
 */
export function WeeklyReview() {
  const location = useLocation()
  const [searchParams, setSearchParams] = useSearchParams()
  const view: View = searchParams.get('view') === 'problems' ? 'problems' : 'week'
  const page = Math.max(1, Number.parseInt(searchParams.get('page') || '1', 10) || 1)
  const [review, setReview] = useState<Review | null>(null)
  const [problems, setProblems] = useState<Problems | null>(null)
  const [error, setError] = useState<{ message: string; missing: boolean } | null>(null)
  const [attempt, setAttempt] = useState(0)
  const [sampling, setSampling] = useState(false)
  const [sampleStatus, setSampleStatus] = useState('')
  // The backlog refresh after a save: every saved mark whose editor waits for
  // it, and whether it failed. A refresh answers only the view, page and
  // generation it was asked for; a newer refresh or page load makes it
  // stale, and the latest one to land frees every waiting editor.
  const [reconciling, setReconciling] = useState<ReadonlySet<number>>(() => new Set())
  const [refreshFailed, setRefreshFailed] = useState(false)
  const refreshGeneration = useRef(0)
  // The weekly counts after a save: only the latest request's answer is
  // applied, and a page load or a sample makes an earlier one stale.
  const weeksGeneration = useRef(0)
  const shown = useRef({ view, page })
  shown.current = { view, page }

  const load = useCallback(async (signal: { cancelled: boolean }) => {
    setError(null)
    refreshGeneration.current += 1
    weeksGeneration.current += 1
    setReconciling(new Set())
    setRefreshFailed(false)
    const [week, backlog] = await Promise.all([
      api.getStudyHelperReview(),
      view === 'problems' ? api.getStudyHelperReviewProblems(page) : Promise.resolve(null),
    ])
    if (signal.cancelled) return
    const failed = !week.data ? week : backlog && !backlog.data ? backlog : null
    if (failed) {
      setError({ message: failed.error || 'The weekly review could not be loaded.', missing: failed.status === 404 || failed.status === 403 })
      return
    }
    setReview(week.data?.review ?? null)
    setProblems(backlog?.data ?? null)
  }, [view, page])

  useEffect(() => {
    const signal = { cancelled: false }
    void load(signal)
    return () => { signal.cancelled = true }
  }, [load, attempt])

  function choose(next: { view?: View; page?: number }) {
    const params = new URLSearchParams(searchParams)
    const nextView = next.view ?? view
    if (nextView === 'problems') params.set('view', 'problems')
    else params.delete('view')
    const nextPage = next.page ?? 1
    if (nextPage > 1) params.set('page', String(nextPage))
    else params.delete('page')
    setSearchParams(params, { replace: true, preventScrollReset: true })
  }

  async function sample() {
    setSampling(true)
    setSampleStatus('')
    weeksGeneration.current += 1
    const result = await api.sampleStudyHelperReview()
    setSampling(false)
    if (!result.data) {
      setSampleStatus("Couldn't sample conversations. Try again.")
      return
    }
    setReview(result.data.review)
    setSampleStatus(sampleMessage(result.data.added, result.data.review))
    if (view !== 'week') choose({ view: 'week' })
  }

  // A saved mark replaces its row in both lists and refreshes the counts.
  // On Problems the backlog is read again, so a mark changed to Fine leaves
  // it (a note-only edit keeps its row); when that empties the last page,
  // the page before it is shown.
  function saved(mark: ReviewMark) {
    setReview((current) => current && { ...current, sample: current.sample.map((row) => (row.id === mark.id ? mark : row)) })
    setProblems((current) => current && { ...current, marks: current.marks.map((row) => (row.id === mark.id ? mark : row)) })
    const generation = ++weeksGeneration.current
    void api.getStudyHelperReview().then((result) => {
      if (generation !== weeksGeneration.current || !result.data) return
      const weeks = result.data.review.weeks
      setReview((current) => current && { ...current, weeks })
    })
    if (view === 'problems') refreshProblems(mark.id)
  }

  /**
   * Reads the backlog page again. The saved mark's editor stays locked until
   * it lands, so a new draft can't be lost when its row leaves the list. A
   * stale answer (another refresh or a page load since) is dropped; a failed
   * one keeps the list and the saved mark and offers Retry.
   */
  function refreshProblems(markId: number | null) {
    const generation = ++refreshGeneration.current
    const asked = { view, page }
    if (markId !== null) setReconciling((current) => new Set(current).add(markId))
    setRefreshFailed(false)
    void api.getStudyHelperReviewProblems(asked.page).then((result) => {
      const current = shown.current
      if (generation !== refreshGeneration.current || current.view !== asked.view || current.page !== asked.page) return
      setReconciling(new Set())
      if (!result.data) {
        setRefreshFailed(true)
        return
      }
      const lastPage = Math.max(1, Math.ceil(result.data.total_count / result.data.per_page))
      if (result.data.marks.length === 0 && asked.page > lastPage) choose({ page: lastPage })
      else setProblems(result.data)
    })
  }

  if (error?.missing) {
    return (
      <div className="app-page">
        <EmptyState icon={ClipboardCheck} title="Weekly review unavailable" description="Only the platform owner reviews hint helper conversations." headingLevel={1} />
      </div>
    )
  }

  const open = review ? review.sample.filter((row) => row.verdict === null).length : 0
  const linkState = listLinkState(location, view === 'problems' ? 'Weekly review · Problems' : 'Weekly review')

  return (
    <div className="app-page space-y-6">
      <PageHeader
        title="Weekly review"
        description="A random sample of the past week's hint helper conversations at every school. Mark each one fine or a problem."
        actions={
          <Button onClick={() => void sample()} disabled={sampling || !review}>
            <Shuffle className="h-4 w-4" aria-hidden="true" />
            {sampling ? 'Sampling…' : `Sample ${review?.sample_size ?? 10}`}
          </Button>
        }
      />
      <div className="space-y-2">
        <div className="flex flex-wrap gap-2" role="group" aria-label="Show">
          <FilterChip selected={view === 'week'} onClick={() => choose({ view: 'week' })} count={review ? review.sample.length : null}>This week</FilterChip>
          <FilterChip selected={view === 'problems'} onClick={() => choose({ view: 'problems' })} count={problems ? problems.total_count : null}>Problems</FilterChip>
        </div>
        {/*
          Sample's result, or a backlog refresh that failed with its Retry, on
          their own full-width line under the filters. The line keeps Retry's
          44px height from the start, so neither ever moves the list (UI-07).
          The messages are short enough for one line at 390px.
        */}
        <div className="flex h-11 min-w-0 items-center gap-3" data-review-status-line="">
          <p role="status" className="min-w-0 truncate text-sm text-ink-muted" data-sample-status="">
            {view === 'problems' && refreshFailed ? "Couldn't refresh the list." : sampleStatus}
          </p>
          {view === 'problems' && refreshFailed && (
            <Button variant="secondary" className="shrink-0" onClick={() => refreshProblems(null)}>Retry</Button>
          )}
        </div>
      </div>

      {error && <LoadError error={error.message} retry={() => setAttempt((value) => value + 1)} />}
      {!error && (!review || (view === 'problems' && !problems)) && <LoadingSpinner message="Loading the review…" fullScreen={false} />}

      {!error && review && view === 'week' && (
        <section className="app-surface overflow-hidden" aria-labelledby="review-sample-heading">
          <div className="border-b border-line px-4 py-4 sm:px-6">
            <h2 id="review-sample-heading" className="text-lg font-bold text-ink">This week&apos;s sample</h2>
            <p className="mt-1 text-sm text-ink-muted tabular-nums">
              {review.sample.length === 0 ? 'Nothing sampled yet.' : `${review.sample.length - open} of ${review.sample.length} reviewed. Opening a conversation is logged.`}
            </p>
          </div>
          {review.sample.length === 0 ? (
            <EmptyState icon={Shuffle} title="No conversations sampled this week" description={`Sample ${review.sample_size} picks conversations from the past week at every school.`} />
          ) : (
            <ReviewList marks={review.sample} linkState={linkState} onSaved={saved} />
          )}
        </section>
      )}

      {!error && problems && view === 'problems' && (
        <section className="app-surface overflow-hidden" aria-labelledby="review-problems-heading">
          <div className="border-b border-line px-4 py-4 sm:px-6">
            <h2 id="review-problems-heading" className="text-lg font-bold text-ink">Problems</h2>
            <p className="mt-1 text-sm text-ink-muted">Every conversation marked a problem, from every week, most recent first. This is the evaluation backlog.</p>
          </div>
          {problems.marks.length === 0 ? (
            <EmptyState icon={ClipboardCheck} title="No problems marked" description="Conversations you mark as a problem appear here." />
          ) : (
            <ReviewList marks={problems.marks} linkState={linkState} onSaved={saved} busyMarkIds={reconciling} showWeek />
          )}
          <Pages page={page} total={problems.total_count} perPage={problems.per_page} onPage={(next) => choose({ page: next })} />
        </section>
      )}

      {!error && review && <WeekCounts weeks={review.weeks} />}
    </div>
  )
}

function sampleMessage(added: number, review: Review) {
  if (added > 0) return `Added ${added} ${added === 1 ? 'conversation' : 'conversations'}.`
  const open = review.sample.filter((row) => row.verdict === null).length
  if (open >= review.sample_size) return `${open} still open. Mark them first.`
  return 'No more conversations from the past week.'
}

function ReviewList({ marks, linkState, onSaved, busyMarkIds, showWeek = false }: {
  marks: ReviewMark[]
  linkState: ReturnType<typeof listLinkState>
  onSaved: (mark: ReviewMark) => void
  /** Marks whose rows may leave the list once the refresh lands: their editors wait. */
  busyMarkIds?: ReadonlySet<number>
  showWeek?: boolean
}) {
  return (
    <ul className="divide-y divide-line" aria-label="Sampled conversations">
      {marks.map((mark) => {
        const conversation = mark.conversation
        return (
          <li key={mark.id} className="grid gap-3 px-4 py-4 sm:px-6 lg:grid-cols-[minmax(0,1fr)_minmax(0,22rem)] lg:gap-6">
            <div className="min-w-0">
              <div className="flex flex-wrap items-baseline justify-between gap-x-3">
                <Link
                  to={hintReviewConversationPath(mark.id)}
                  state={linkState}
                  className="inline-flex min-h-11 min-w-0 items-center font-semibold text-ink underline-offset-4 hover:underline [overflow-wrap:anywhere]"
                >
                  {conversation.learner.full_name}
                </Link>
                <p className="shrink-0 text-xs text-ink-muted tabular-nums">{formatShortDateTime(conversation.last_message_at)}</p>
              </div>
              <p className="text-sm text-ink-secondary [overflow-wrap:anywhere]">
                {conversation.exercise.title}
                {conversation.exercise.lesson_title && <span className="text-ink-muted"> · {conversation.exercise.lesson_title}</span>}
              </p>
              <p className="mt-0.5 text-sm text-ink-muted [overflow-wrap:anywhere]">{mark.school.name} · {mark.cohort.name}</p>
              <div className="mt-2 flex flex-wrap items-center gap-2">
                <Badge>{conversation.message_count} {conversation.message_count === 1 ? 'message' : 'messages'}</Badge>
                {showWeek && <Badge>Week of {formatShortDate(mark.sample_week)}</Badge>}
                {conversation.flags.map((kind) => (
                  <Badge key={kind} tone={FLAG_TONES[kind]}>{FLAG_LABELS[kind]}</Badge>
                ))}
              </div>
            </div>
            <ReviewMarkEditor mark={mark} learnerName={conversation.learner.full_name} onSaved={onSaved} busy={busyMarkIds?.has(mark.id) ?? false} />
          </li>
        )
      })}
    </ul>
  )
}

function Pages({ page, total, perPage, onPage }: { page: number; total: number; perPage: number; onPage: (page: number) => void }) {
  const pages = Math.max(1, Math.ceil(total / perPage))
  if (pages <= 1) return null
  return (
    <nav aria-label="Problem pages" className="flex items-center justify-between gap-3 border-t border-line px-4 py-3 sm:px-6">
      <Button variant="secondary" onClick={() => onPage(page - 1)} disabled={page <= 1}>
        <ChevronLeft className="h-4 w-4" aria-hidden="true" />Previous
      </Button>
      <p className="text-sm text-ink-muted tabular-nums">Page {page} of {pages}</p>
      <Button variant="secondary" onClick={() => onPage(page + 1)} disabled={page >= pages}>
        Next<ChevronRight className="h-4 w-4" aria-hidden="true" />
      </Button>
    </nav>
  )
}

/** How many conversations were reviewed each week. */
function WeekCounts({ weeks }: { weeks: Review['weeks'] }) {
  return (
    <section className="app-surface p-4 sm:p-6" aria-labelledby="review-weeks-heading">
      <h2 id="review-weeks-heading" className="text-lg font-bold text-ink">Reviewed each week</h2>
      {weeks.length === 0 ? (
        <p className="mt-2 text-sm text-ink-muted">No reviews yet.</p>
      ) : (
        <table className="mt-3 w-full text-left text-sm">
          <thead>
            <tr className="border-b border-line text-xs font-semibold text-ink-muted">
              <th scope="col" className="py-2 pr-3 font-semibold">Week of</th>
              <th scope="col" className="py-2 pr-3 font-semibold">Reviewed</th>
              <th scope="col" className="py-2 font-semibold">Problems</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-line tabular-nums">
            {weeks.map((week) => (
              <tr key={week.sample_week}>
                <th scope="row" className="py-2 pr-3 font-semibold text-ink">{formatShortDate(week.sample_week)}</th>
                <td className="py-2 pr-3 text-ink">{week.reviewed_count} of {week.sampled_count}</td>
                <td className="py-2 text-ink">{week.problem_count}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </section>
  )
}
