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
import { UsageSummarySection, type UsageSchool } from './UsageSummarySection'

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
  const [usage, setUsage] = useState<UsageSchool[] | null>(null)
  const [usageLoading, setUsageLoading] = useState(true)
  const [usageError, setUsageError] = useState<string | null>(null)
  const [usageAttempt, setUsageAttempt] = useState(0)
  const [sampling, setSampling] = useState(false)
  const [sampleStatus, setSampleStatus] = useState('')
  // The backlog refresh after a save: every saved mark whose editor waits for
  // it, whether it failed, and whether a Retry is waiting on an open draft. A
  // refresh answers only the view, page and generation it was asked for; a
  // newer refresh or page load makes it stale, and the latest one to land
  // frees every waiting editor.
  const [reconciling, setReconciling] = useState<ReadonlySet<number>>(() => new Set())
  const [refreshFailed, setRefreshFailed] = useState(false)
  const [retryDeferred, setRetryDeferred] = useState(false)
  const retryDeferredRef = useRef(false)
  const openDrafts = useRef<Set<number>>(new Set())
  const refreshGeneration = useRef(0)
  // Freshness for full-review snapshots and weekly counts:
  // - `reviewGeneration` advances on every load, sample, refetch, or save.
  // - `snapshotGeneration` advances only on full-review snapshots (load,
  //   sample, refetch).
  // If a full snapshot finishes after a save (snapshotGeneration unchanged,
  // reviewGeneration advanced), keep the acknowledged save and refetch so
  // newly sampled rows still appear without undoing the save.
  const reviewGeneration = useRef(0)
  const snapshotGeneration = useRef(0)
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])
  const shown = useRef({ view, page })
  shown.current = { view, page }

  const refetchReview = useCallback(function refetch(onError?: () => void) {
    const reviewGen = ++reviewGeneration.current
    const snapshotGen = ++snapshotGeneration.current
    void api.getStudyHelperReview().then((result) => {
      if (!mounted.current || snapshotGen !== snapshotGeneration.current) return
      if (!result.data) {
        onError?.()
        return
      }
      if (reviewGen !== reviewGeneration.current) {
        refetch(onError)
        return
      }
      setReview(result.data.review)
    })
  }, [])

  const load = useCallback(async (signal: { cancelled: boolean }) => {
    setError(null)
    const refreshGen = ++refreshGeneration.current
    const reviewGen = ++reviewGeneration.current
    const snapshotGen = ++snapshotGeneration.current
    setReconciling(new Set())
    setRefreshFailed(false)
    retryDeferredRef.current = false
    setRetryDeferred(false)
    const [week, backlog] = await Promise.all([
      api.getStudyHelperReview(),
      view === 'problems' ? api.getStudyHelperReviewProblems(page) : Promise.resolve(null),
    ])
    if (signal.cancelled) return
    const weekFailed = !week.data && snapshotGen === snapshotGeneration.current ? week : null
    const backlogFailed = backlog && !backlog.data && refreshGen === refreshGeneration.current ? backlog : null
    const failed = weekFailed ?? backlogFailed
    if (failed) {
      setError({ message: failed.error || 'The weekly review could not be loaded.', missing: failed.status === 404 || failed.status === 403 })
      return
    }
    if (snapshotGen === snapshotGeneration.current) {
      if (reviewGen !== reviewGeneration.current) {
        refetchReview()
      } else {
        setReview(week.data?.review ?? null)
      }
    }
    if (refreshGen === refreshGeneration.current) {
      setProblems(backlog?.data ?? null)
    }
  }, [view, page, refetchReview])

  useEffect(() => {
    const signal = { cancelled: false }
    void load(signal)
    return () => { signal.cancelled = true }
  }, [load, attempt])

  useEffect(() => {
    let cancelled = false
    setUsageLoading(true)
    setUsageError(null)
    void api.getStudyHelperReviewUsage().then((result) => {
      if (cancelled) return
      setUsageLoading(false)
      if (!result.data) {
        if (result.status === 404 || result.status === 403) {
          setUsage(null)
          setUsageError(null)
          return
        }
        setUsageError(result.error || "Couldn't load this month's hint helper usage.")
        return
      }
      setUsage(result.data.schools)
    })
    return () => { cancelled = true }
  }, [usageAttempt])

  function choose(next: { view?: View; page?: number }) {
    const nextView = next.view ?? shown.current.view
    const nextPage = next.page ?? 1
    setSearchParams((current) => {
      const params = new URLSearchParams(current)
      if (nextView === 'problems') params.set('view', 'problems')
      else params.delete('view')
      if (nextPage > 1) params.set('page', String(nextPage))
      else params.delete('page')
      return params
    }, { replace: true, preventScrollReset: true })
  }

  async function sample() {
    setSampling(true)
    setSampleStatus('')
    const reviewGen = ++reviewGeneration.current
    const snapshotGen = ++snapshotGeneration.current
    const result = await api.sampleStudyHelperReview()
    if (!mounted.current) return
    setSampling(false)
    if (!result.data) {
      setSampleStatus("Couldn't sample conversations. Try again.")
      return
    }
    setSampleStatus(sampleMessage(result.data.added, result.data.review))
    const superseded = reviewGen !== reviewGeneration.current || snapshotGen !== snapshotGeneration.current
    if (shown.current.view !== 'week') choose({ view: 'week' })
    if (superseded) {
      refetchReview(() => setSampleStatus("Couldn't refresh the sample."))
    } else {
      setReview(result.data.review)
    }
  }

  // A saved mark replaces its row in both lists and refreshes the counts.
  // On Problems the backlog is read again, so a mark changed to Fine leaves
  // it (a note-only edit keeps its row); when that empties the last page,
  // the page before it is shown.
  function saved(mark: ReviewMark) {
    openDrafts.current.delete(mark.id)
    setReview((current) => current && { ...current, sample: current.sample.map((row) => (row.id === mark.id ? mark : row)) })
    setProblems((current) => current && { ...current, marks: current.marks.map((row) => (row.id === mark.id ? mark : row)) })
    const generation = ++reviewGeneration.current
    void api.getStudyHelperReview().then((result) => {
      if (!mounted.current || generation !== reviewGeneration.current || !result.data) return
      const weeks = result.data.review.weeks
      setReview((current) => current && { ...current, weeks })
    })
    if (view === 'problems') {
      retryDeferredRef.current = false
      setRetryDeferred(false)
      refreshProblems(mark.id)
    }
  }

  function draftChanged(markId: number, open: boolean, cancelled = false) {
    if (open) {
      openDrafts.current.add(markId)
      return
    }
    openDrafts.current.delete(markId)
    if (cancelled && retryDeferredRef.current && openDrafts.current.size === 0 && shown.current.view === 'problems') {
      retryDeferredRef.current = false
      setRetryDeferred(false)
      refreshProblems(null)
    }
  }

  function retryProblems() {
    if (openDrafts.current.size > 0) {
      retryDeferredRef.current = true
      setRetryDeferred(true)
      return
    }
    retryDeferredRef.current = false
    setRetryDeferred(false)
    refreshProblems(null)
  }

  /**
   * Reads the backlog page again. The saved mark's editor stays locked until
   * it lands, so a new draft can't be lost when its row leaves the list. A
   * stale answer (another refresh or a page load since) is dropped; a failed
   * one keeps the list and the saved mark and offers Retry. If replacing the
   * list would drop an open draft, replacement waits until the draft is saved
   * or discarded.
   */
  function refreshProblems(markId: number | null) {
    const generation = ++refreshGeneration.current
    const asked = { view: shown.current.view, page: shown.current.page }
    if (markId !== null) setReconciling((current) => new Set(current).add(markId))
    setRefreshFailed(false)
    void api.getStudyHelperReviewProblems(asked.page).then((result) => {
      const current = shown.current
      if (!mounted.current || generation !== refreshGeneration.current || current.view !== asked.view || current.page !== asked.page) return
      setReconciling(new Set())
      if (!result.data) {
        setRefreshFailed(true)
        return
      }
      const lastPage = Math.max(1, Math.ceil(result.data.total_count / result.data.per_page))
      const emptiesPage = result.data.marks.length === 0 && asked.page > lastPage
      const presentIds = new Set(result.data.marks.map((row) => row.id))
      const wouldDropDraft =
        (emptiesPage && openDrafts.current.size > 0) ||
        [...openDrafts.current].some((id) => !presentIds.has(id))
      if (wouldDropDraft) {
        retryDeferredRef.current = true
        setRetryDeferred(true)
        setRefreshFailed(true)
        return
      }
      if (emptiesPage) choose({ page: lastPage })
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
            {view === 'problems' && retryDeferred
              ? 'Save or discard your change first.'
              : view === 'problems' && refreshFailed
                ? "Couldn't refresh the list."
                : sampleStatus}
          </p>
          {view === 'problems' && refreshFailed && !retryDeferred && (
            <Button variant="secondary" className="shrink-0" onClick={() => retryProblems()}>Retry</Button>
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
            <ReviewList marks={problems.marks} linkState={linkState} onSaved={saved} onDraftChange={draftChanged} busyMarkIds={reconciling} showWeek />
          )}
          <Pages page={page} total={problems.total_count} perPage={problems.per_page} onPage={(next) => choose({ page: next })} />
        </section>
      )}

      <UsageSummarySection
        schools={usage}
        loading={usageLoading}
        error={usageError}
        onRetry={() => setUsageAttempt((value) => value + 1)}
      />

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

function ReviewList({ marks, linkState, onSaved, onDraftChange, busyMarkIds, showWeek = false }: {
  marks: ReviewMark[]
  linkState: ReturnType<typeof listLinkState>
  onSaved: (mark: ReviewMark) => void
  onDraftChange?: (markId: number, open: boolean, cancelled?: boolean) => void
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
            <ReviewMarkEditor
              mark={mark}
              learnerName={conversation.learner.full_name}
              onSaved={onSaved}
              onDraftChange={onDraftChange ? (open, cancelled) => onDraftChange(mark.id, open, cancelled) : undefined}
              busy={busyMarkIds?.has(mark.id) ?? false}
            />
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
