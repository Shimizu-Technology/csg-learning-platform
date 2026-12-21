import { ViewerTimeText } from '../../components/shared/ViewerTimeText'
import { PausedLearningBanner } from '../../components/student/PausedLearningBanner'
import { useStudentExperience } from '../../lib/studentExperience'
import { InstructorMessageAction } from '../../components/student/InstructorMessageAction'
import { schoolTimeDescription } from '../../lib/schoolTime'
import { helpPeriodText } from '../../lib/helpPeriod'
import { PreviewLink as Link } from '../../contexts/PreviewNavigationContext'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useLocation, useNavigate, useNavigationType } from 'react-router-dom'
import { urlParsers, useUrlSearch, useUrlState } from '../../lib/useUrlState'
import { listLinkState, shouldRestoreList, useListScrollMemory } from '../../lib/navigationContext'
import { ArrowRight, BookOpen, ChevronDown, ChevronRight, Hourglass, MessageCircle, RefreshCw, RotateCcw, Search, WifiOff } from 'lucide-react'
import { api } from '../../lib/api'
import { useAuthContext } from '../../contexts/AuthContext'
import { useCohortContext } from '../../contexts/CohortContext'
import { EmptyState } from '../../components/shared/EmptyState'
import { LessonTitle } from '../../components/shared/LessonTitle'
import { LoadingSpinner } from '../../components/shared/LoadingSpinner'
import { lessonMatchesSearchQuery } from '../../lib/lessonTitle'
import { ProgressBar } from '../../components/shared/ProgressBar'
import { formatShortDate, formatShortDateTime, formatViewerDateTime } from '../../lib/format'
import { markdownExcerpt } from '../../lib/plainText'
import { LEARNER_STATUS, STATUS_TONE_CLASSES, learnerLessonStatus, lessonStatus as serverLessonStatus } from '../../lib/learningStatus'
import { StatusBadge, StatusIcon } from '../../components/shared/StatusBadge'
import { Badge } from '../../components/ui/Badge'
import { Collapse } from '../../components/ui/Motion'
import { Button, LinkButton } from '../../components/ui/Button'
import type { DashboardData } from '../../types/api'
import { learnerModuleTypeLabel } from '../../lib/learnerLabels'
import { humanize } from '../../lib/glossary'
import { useLearnerPaths } from '../../lib/useRecordPath'
import { RecordLink } from '../../components/shared/RecordLink'

const MATERIAL_FILTERS = ['ready', 'all', 'redo', 'submitted', 'completed', 'locked'] as const
type MaterialFilter = typeof MATERIAL_FILTERS[number]
// Search, filter and the open week live in the URL (L-0.6), so Back from a lesson restores them.
const MATERIALS_URL = { filter: urlParsers.oneOf(MATERIAL_FILTERS, 'ready'), module: urlParsers.id() }

type MaterialsData = DashboardData
type ModuleItem = NonNullable<MaterialsData['modules']>[number]
type LessonItem = ModuleItem['lessons'][number]

interface MaterialsProps {
  previewLessonPath?: (id: number) => string
  previewData?: MaterialsData
  disableStaffRedirect?: boolean
}

function formatDate(dateStr: string | null | undefined): string {
  return formatShortDate(dateStr, 'TBD', { withYear: false })
}

// Learn's filter buckets, read from the server's one status (AS-10, U-0.5).
function lessonStatus(lesson: LessonItem) {
  const status = serverLessonStatus(lesson)
  if (status === 'upcoming') return 'locked'
  if (status === 'awaiting_review') return 'submitted'
  if (status === 'done' || status === 'submitted') return 'completed'
  return 'ready'
}

function formatTypeLabel(value: string) {
  return humanize(value)
}

function readCollapsedModuleIds(cohortId: number | undefined): Set<number> {
  if (!cohortId) return new Set()

  try {
    const raw = localStorage.getItem(`csg-materials-collapsed:${cohortId}`)
    return raw ? new Set(JSON.parse(raw) as number[]) : new Set()
  } catch {
    return new Set()
  }
}

export function Materials({ previewData, disableStaffRedirect = false, previewLessonPath }: MaterialsProps = {}) {
  const { v2 } = useStudentExperience()
  const { user, enrollments } = useAuthContext()
  const { selectedCohortId } = useCohortContext()
  const paths = useLearnerPaths(selectedCohortId)
  const selectedEnrollment = enrollments.find((entry) => entry.cohort.id === selectedCohortId)
  const navigate = useNavigate()
  const [data, setData] = useState<MaterialsData | null>(previewData || null)
  const [loading, setLoading] = useState(!previewData)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [showingSavedData, setShowingSavedData] = useState(false)
  const location = useLocation()
  const [query, setQuery] = useUrlSearch('q')
  const [{ filter, module: openModuleId }, setUrlState] = useUrlState(MATERIALS_URL)
  const setFilter = (value: MaterialFilter) => setUrlState({ filter: value })
  // Collapsed modules are this viewer's preference (local storage); the week opened from a link or Back is in the URL.
  const [collapsedModules, setCollapsedModules] = useState<Set<number>>(() => new Set())
  useListScrollMemory(!loading && Boolean(data))
  const lessonLinkState = listLinkState(location, 'Learn')
  // A link to a week opens at that week; Back restores the saved scroll position instead.
  const navigationType = useNavigationType()
  const scrolledToModule = useRef(shouldRestoreList(navigationType, location.state))
  useEffect(() => {
    if (!data || !openModuleId || scrolledToModule.current) return
    scrolledToModule.current = true
    document.getElementById(`learn-module-${openModuleId}`)?.scrollIntoView?.({ block: 'start' })
  }, [data, openModuleId])
  const materialsRequest = useRef(0)
  const courseAccess = data?.course_access || (!previewData && selectedEnrollment ? {
    course_delivery: selectedEnrollment.cohort.course_delivery,
    access_expires_at: selectedEnrollment.access_expires_at || null,
    support_expires_at: selectedEnrollment.support_expires_at || null,
  } : null)

  const selfPaced = data?.capabilities?.live_support === false || courseAccess?.course_delivery === 'self_paced'
  const lessonAccessEnd = data?.capabilities?.access_expires_at ?? courseAccess?.access_expires_at

  const loadMaterials = useCallback(() => {
    const request = ++materialsRequest.current
    if (previewData) {
      setData(previewData)
      setCollapsedModules(readCollapsedModuleIds(previewData.cohort?.id))
      setLoading(false)
      setLoadError(null)
      setShowingSavedData(false)
      return
    }

    if (user?.is_staff && !disableStaffRedirect) {
      navigate('/admin', { replace: true })
      return
    }

    setLoading(true)
    setData(null)
    setLoadError(null)
    setShowingSavedData(false)

    api.getDashboard(selectedCohortId ?? undefined)
      .then((res) => {
        if (request !== materialsRequest.current) return
        if (res.data?.dashboard) {
          const dashboard = res.data.dashboard
          setCollapsedModules(readCollapsedModuleIds(dashboard.cohort?.id))
          setData(dashboard)
          setShowingSavedData(Boolean(res.fromCache))
          setLoadError(res.fromCache ? res.error : null)
        } else {
          setLoadError(res.error || 'Unable to load Learn right now.')
        }
      })
      .catch((error: unknown) => {
        if (request !== materialsRequest.current) return
        setLoadError(error instanceof Error ? error.message : 'Unable to load Learn right now.')
      })
      .finally(() => { if (request === materialsRequest.current) setLoading(false) })
  }, [disableStaffRedirect, navigate, previewData, selectedCohortId, user])

  useEffect(() => {
    loadMaterials()
  }, [loadMaterials])

  const persistCollapsedModules = useCallback((next: Set<number>) => {
    setCollapsedModules(next)
    const cohortId = data?.cohort?.id
    if (!cohortId) return

    try {
      localStorage.setItem(`csg-materials-collapsed:${cohortId}`, JSON.stringify(Array.from(next)))
    } catch {
      // Ignore unavailable storage in private browsing or locked-down WebViews.
    }
  }, [data?.cohort?.id])

  const toggleModuleCollapsed = useCallback((moduleId: number, collapsed: boolean) => {
    const next = new Set(collapsedModules)
    if (collapsed) next.delete(moduleId)
    else next.add(moduleId)
    persistCollapsedModules(next)
    // Opening a week names it in the URL; closing the named week clears it. Replaces: it's like scrolling.
    if (collapsed) setUrlState({ module: moduleId }, { history: 'replace' })
    else if (openModuleId === moduleId) setUrlState({ module: null }, { history: 'replace' })
  }, [collapsedModules, persistCollapsedModules, openModuleId, setUrlState])

  const collapseAllModules = useCallback((moduleIds: number[]) => {
    persistCollapsedModules(new Set(moduleIds))
  }, [persistCollapsedModules])

  const expandAllModules = useCallback(() => {
    persistCollapsedModules(new Set())
  }, [persistCollapsedModules])

  const derived = useMemo(() => {
    const assignedModules = data?.modules || []
    const modules = assignedModules.filter((mod) => mod.lessons.length > 0)
    // Every redo, not just the five newest feedback items the dashboard lists.
    const redoLessonIds = new Set([
      ...(data?.action_items || []).map((item) => item.lesson_id),
      ...modules.flatMap((mod) => mod.lessons.filter((lesson) => serverLessonStatus(lesson) === 'redo').map((lesson) => lesson.id)),
    ])
    const q = query.trim().toLowerCase()
    const hasActiveSearch = q.length > 0

    const visibleModules = modules
      .map((mod) => {
        const lessons = mod.lessons.filter((lesson) => {
          const status = lessonStatus(lesson)
          const matchesQuery = !hasActiveSearch || lessonMatchesSearchQuery(
            lesson,
            query,
            `${mod.name} ${learnerModuleTypeLabel(mod.module_type)} ${formatTypeLabel(lesson.lesson_type)}`,
          )

          if (!matchesQuery) return false
          if (hasActiveSearch || filter === 'all' || ((data?.enrollment_status === 'paused' || data?.cohort?.cohort_type === 'alumni') && filter === 'ready')) return true
          if (filter === 'redo') return redoLessonIds.has(lesson.id)
          if (filter === 'completed') return status === 'completed'
          if (filter === 'submitted') return status === 'submitted'
          if (filter === 'locked') return status === 'locked'
          return status === 'ready' || redoLessonIds.has(lesson.id)
        })

        // Progress counts lessons, never blocks (U-5.6), whatever the filter shows, from the
        // server's counts so Learn and Today agree (U-0.5). Older cached payloads count here.
        return { ...mod, lessons, lessonsDone: mod.completed_lessons ?? mod.lessons.filter((lesson) => lesson.completed).length, lessonTotal: mod.total_lessons ?? mod.lessons.length }
      })
      .filter((mod) => mod.lessons.length > 0)

    const allLessons = modules.flatMap((mod) => mod.lessons)
    const readyCount = allLessons.filter((lesson) => lessonStatus(lesson) === 'ready').length
    const completedCount = allLessons.filter((lesson) => lessonStatus(lesson) === 'completed').length
    const lockedCount = allLessons.filter((lesson) => lessonStatus(lesson) === 'locked').length
    const redoCount = redoLessonIds.size
    const submittedCount = allLessons.filter((lesson) => lessonStatus(lesson) === 'submitted').length
    const readyOrRedoCount = allLessons.filter((lesson) => lessonStatus(lesson) === 'ready' || redoLessonIds.has(lesson.id)).length

    return {
      visibleModules,
      redoLessonIds,
      hasActiveSearch,
      readyCount,
      readyOrRedoCount,
      completedCount,
      lockedCount,
      redoCount,
      submittedCount,
      pausedWithoutLessons: data?.enrollment_status === 'paused' && allLessons.length === 0,
      courseNotOpen: assignedModules.length === 0,
      noLessonsYet: assignedModules.length > 0 && allLessons.length === 0,
      totalLessons: allLessons.length,
    }
  }, [data, filter, query])

  if (loading || (data?.cohort && !previewData && selectedCohortId && data.cohort.id !== selectedCohortId)) return <LoadingSpinner message="Loading Learn…" />

  if (loadError && !data) {
    return (
      <EmptyState headingLevel={1}
        icon={WifiOff}
        title="Could not load Learn"
        description={loadError}
        action={
          <Button onClick={loadMaterials}>
            <RefreshCw className="h-4 w-4" aria-hidden="true" />
            Try again
          </Button>
        }
      />
    )
  }

  if (!data?.enrolled) {
    return (
      <EmptyState headingLevel={1}
        icon={BookOpen}
        title="No lessons yet"
        description="Your modules and lessons will appear here once you are enrolled in a cohort."
        action={v2 ? <Link to="/courses" className="app-link inline-flex min-h-11 items-center">Browse courses</Link> : undefined}
      />
    )
  }

  const filters: Array<{ key: MaterialFilter; label: string; count: number }> = [
    { key: 'ready', label: data.cohort?.cohort_type === 'alumni' || data.enrollment_status === 'paused' ? 'Browse' : 'To do', count: data.cohort?.cohort_type === 'alumni' || data.enrollment_status === 'paused' ? derived.totalLessons : derived.readyOrRedoCount },
    { key: 'all', label: 'All', count: derived.totalLessons },
    { key: 'redo', label: 'Redo', count: derived.redoCount },
    ...(derived.submittedCount > 0 ? [{ key: 'submitted' as const, label: 'In review', count: derived.submittedCount }] : []),
    { key: 'completed', label: data.review_offer ? 'Done or submitted' : 'Done', count: derived.completedCount },
    { key: 'locked', label: 'Locked', count: derived.lockedCount },
  ]

  return (
    <div className="app-page">
      {data.enrollment_status === 'paused' && <PausedLearningBanner cohortId={data.cohort?.id} pausedSince={data.paused_since} />}
      {showingSavedData && (
        <div className="rounded-2xl border border-warning-line bg-warning-soft px-4 py-3 text-sm text-warning-ink">
          Showing saved lessons while your connection catches up.
        </div>
      )}
      <header className="app-surface p-5 sm:p-6">
        {!selfPaced && (courseAccess?.access_expires_at || courseAccess?.support_expires_at) && (
          <p className="mb-4 rounded-xl border border-info-line bg-info-soft px-4 py-3 text-xs font-semibold text-info-ink">
            {courseAccess.access_expires_at && `Lesson access through ${formatShortDate(new Date(new Date(courseAccess.access_expires_at).getTime() - 1))} (${schoolTimeDescription()}). `}
            {data.capabilities?.features?.help_requests !== false && courseAccess.support_expires_at && (new Date(courseAccess.support_expires_at) > new Date()
              ? `You can ask for help through ${formatShortDate(new Date(new Date(courseAccess.support_expires_at).getTime() - 1))} (${schoolTimeDescription()}).`
              : data.review_offer ? 'The help period has ended. Your lessons are still available.' : 'The help period has ended; you can still review lessons during your access period.')}
          </p>
        )}
        {selfPaced && (lessonAccessEnd || data.capabilities?.features?.help_requests !== false) && (
          <p className="mb-4 rounded-xl border border-info-line bg-info-soft px-4 py-3 text-xs font-semibold text-info-ink">
            {lessonAccessEnd && `Self-paced lesson access ends on ${formatShortDateTime(lessonAccessEnd)}. `}
            {data.capabilities?.features?.help_requests !== false && (helpPeriodText(data.capabilities) || helpPeriodText(courseAccess ?? undefined) || 'Your help period starts when you first open the course.')}
          </p>
        )}
        <div className="flex flex-col gap-5 lg:flex-row lg:items-end lg:justify-between">
          <div className="min-w-0">
            <p className="app-eyebrow">{data.cohort ? <RecordLink record={{ type: 'cohort', id: data.cohort.id }} variant="plain" touchTarget className="font-[inherit] text-[inherit]">{data.cohort.name || 'Your cohort'}</RecordLink> : 'Your cohort'}</p>
            <h1 className="app-title mt-2">Learn</h1>
            <p className="app-description mt-2">
              {data.enrollment_status === 'paused' ? `Your enrollment is paused. ${data.review_offer ? 'Open' : 'Review'} your past lessons, submissions and feedback here.` : data.cohort?.cohort_type === 'alumni' ? 'Your learning library. Browse lessons and recordings at your own pace.' : 'Your complete learning path—ready work first, with everything else easy to find.'}
            </p>
          </div>
          {data.cohort?.cohort_type !== 'alumni' && <div className="grid grid-cols-3 gap-2 text-center sm:min-w-[360px]">
            <div className="rounded-xl border border-line bg-surface-sunken px-3 py-2">
              <p className="text-lg font-semibold tabular-nums text-ink">{derived.readyCount}</p>
              <p className="text-xs text-ink-secondary">Ready</p>
            </div>
            <div className="rounded-xl border border-warning-line bg-warning-soft px-3 py-2">
              <p className="text-lg font-semibold tabular-nums text-warning-ink">{derived.redoCount}</p>
              <p className="text-xs text-warning-ink">Redo</p>
            </div>
            <div className="rounded-xl border border-success-line bg-success-soft px-3 py-2">
              <p className="text-lg font-semibold tabular-nums text-success-ink">{derived.completedCount}</p>
              <p className="text-xs text-success-ink">Done</p>
            </div>
          </div>}
        </div>
      </header>

      <div className="flex flex-col gap-3 xl:flex-row xl:items-center xl:justify-between">
        <div className="relative min-w-0 flex-1">
          <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-ink-muted" aria-hidden="true" />
          <input
            type="text"
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            placeholder="Search lessons or modules..."
            aria-label="Search lessons or modules"
            className="app-control w-full pl-10"
          />
        </div>
        <div className="flex flex-wrap gap-2">
          {filters.map((item) => (
            <button
              key={item.key}
              type="button"
              onClick={() => setFilter(item.key)}
              aria-pressed={filter === item.key}
              className={`pressable min-h-11 shrink-0 rounded-full border px-3.5 py-2 text-sm font-semibold ${
                filter === item.key
                  ? 'border-ink bg-surface-sunken text-ink'
                  : 'border-line bg-surface-raised text-ink-secondary hover:bg-surface-sunken hover:text-ink'
              }`}
            >
              {filter === item.key && <span aria-hidden="true" className="mr-1.5 inline-block h-1.5 w-1.5 rounded-full bg-action-primary align-middle" />}
              {item.label}
              <span className="ml-2 text-xs tabular-nums text-ink-muted">{item.count}</span>
            </button>
          ))}
        </div>
      </div>
      {derived.visibleModules.length > 0 && (
        <div className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-line bg-surface-raised px-4 py-3">
          <p className="text-sm tabular-nums text-ink-secondary">
            {derived.visibleModules.length} module{derived.visibleModules.length !== 1 ? 's' : ''} in view
            {derived.hasActiveSearch ? ' · search results expanded' : ''}
          </p>
          <div className="flex items-center gap-2">
            <Button variant="secondary" size="sm" className="lg:min-h-11" onClick={expandAllModules}>
              Expand all
            </Button>
            <Button variant="secondary" size="sm" className="lg:min-h-11" onClick={() => collapseAllModules(derived.visibleModules.map((mod) => mod.id))}>
              Collapse all
            </Button>
          </div>
        </div>
      )}

      {data.action_items && data.action_items.length > 0 && (
        <div className="rounded-2xl border border-warning-line bg-warning-soft p-4">
          <h2 className="flex items-center gap-2 text-sm font-semibold text-warning-ink">
            <RotateCcw className="h-4 w-4 shrink-0" aria-hidden="true" />
            Redo requested
          </h2>
          <div className="mt-3 grid gap-3 md:grid-cols-2">
            {data.action_items.map((item) => (
              <Link
                key={item.submission_id}
                to={previewLessonPath ? `${previewLessonPath(item.lesson_id)}#block-${item.content_block_id}` : paths.lesson(item.lesson_id, `block-${item.content_block_id}`)}
                className="pressable min-w-0 rounded-xl border border-warning-line bg-surface-raised p-4 hover:border-warning-line"
              >
                <p className="text-sm font-semibold text-ink [overflow-wrap:anywhere]">{item.content_block_title}</p>
                <p className="mt-0.5 text-xs text-ink-secondary [overflow-wrap:anywhere]"><LessonTitle id={item.lesson_id}>{item.lesson_title}</LessonTitle></p>
                {item.feedback && <p className="mt-2 line-clamp-3 text-xs leading-5 text-ink-secondary">{markdownExcerpt(item.feedback)}</p>}
              </Link>
            ))}
          </div>
        </div>
      )}

      {derived.pausedWithoutLessons ? (
        <EmptyState
          icon={BookOpen}
          title="Your enrollment is paused"
          description="Only content from before your pause is shown here. Newer content opens when your enrollment resumes."
        />
      ) : derived.courseNotOpen ? (
        <EmptyState
          icon={Hourglass}
          title="Your course isn’t open yet"
          description="Your lessons will appear here as soon as your instructor opens them. If you expected to start already, message your instructor."
          action={v2 ? <InstructorMessageAction /> : <LinkButton to="/messages" variant="secondary"><MessageCircle className="h-4 w-4" aria-hidden="true" />Message your instructor</LinkButton>}
        />
      ) : derived.noLessonsYet ? (
        <EmptyState
          icon={BookOpen}
          title="No lessons published yet"
          description="Your course is set up, but its lessons haven’t been published. Check back soon, or message your instructor if you expected to start."
          action={v2 ? <InstructorMessageAction /> : <LinkButton to="/messages" variant="secondary"><MessageCircle className="h-4 w-4" aria-hidden="true" />Message your instructor</LinkButton>}
        />
      ) : derived.visibleModules.length === 0 ? (
        <EmptyState
          icon={Search}
          title={derived.hasActiveSearch ? 'No matching lessons' : 'Nothing here right now'}
          description={derived.hasActiveSearch ? 'Try a different search. Search includes every lesson in your course.' : 'Switch to “All” to see every lesson in your course.'}
          action={derived.hasActiveSearch
            ? <Button variant="secondary" onClick={() => setQuery('')}>Clear search</Button>
            : filter !== 'all' ? <Button variant="secondary" onClick={() => setFilter('all')}>Show all lessons</Button> : undefined}
        />
      ) : (
        <div className="space-y-4">
          {derived.visibleModules.map((mod) => {
            const isCollapsed = !derived.hasActiveSearch && mod.id !== openModuleId && collapsedModules.has(mod.id)

            return (
            <section key={mod.id} id={`learn-module-${mod.id}`} className="scroll-mt-20 app-surface relative overflow-hidden before:absolute before:inset-y-0 before:left-0 before:w-1 before:bg-line">
              <h2>
              <button
                type="button"
                onClick={() => toggleModuleCollapsed(mod.id, isCollapsed)}
                aria-expanded={!isCollapsed}
                className="flex min-h-14 w-full flex-col gap-3 p-5 pl-6 text-left transition-colors duration-150 hover:bg-surface-sunken active:bg-surface-hover sm:flex-row sm:items-center sm:justify-between"
              >
                <div className="min-w-0">
                  <div className="flex min-w-0 items-center gap-2">
                    {isCollapsed ? (
                      <ChevronRight className="h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
                    ) : (
                      <ChevronDown className="h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
                    )}
                    <span className="min-w-0 font-semibold text-ink [overflow-wrap:anywhere]">{mod.name}</span>
                    {!mod.available && (
                      <Badge>Locked</Badge>
                    )}
                  </div>
                  <p className="mt-0.5 text-sm tabular-nums text-ink-secondary">
                    {learnerModuleTypeLabel(mod.module_type)}
                    {!mod.available && mod.unlock_date ? ` · unlocks ${formatDate(mod.unlock_date)}` : ''}
                  </p>
                </div>
                {data.cohort?.cohort_type !== 'alumni' && <div className="sm:min-w-[220px]">
                  <ProgressBar value={mod.lessonsDone} max={mod.lessonTotal} showPercentage={false} size="sm" />
                  <p className="mt-1 text-right text-xs tabular-nums text-ink-muted">
                    {mod.lessonsDone} of {mod.lessonTotal} {mod.lessonTotal === 1 ? 'lesson' : 'lessons'}
                  </p>
                </div>}
              </button>
              </h2>

              <Collapse open={!isCollapsed}>
              <div className="divide-y divide-line px-5 pb-5">
                {mod.lessons.map((lesson) => {
                  const status = lessonStatus(lesson)
                  const isRedo = derived.redoLessonIds.has(lesson.id)
                  const isPartial = status === 'ready' && lesson.completed_blocks > 0
                  const learnerStatus = lesson.learner_status ?? learnerLessonStatus({
                    completed: lesson.completed,
                    available: lesson.available,
                    submissionsClosed: lesson.submission_window?.submissions_closed,
                    reviewStatus: isRedo ? 'redo_requested' : lesson.review_status,
                    partial: isPartial,
                  })
                  const rowClassName = `flex items-center gap-3 py-3 ${
                    lesson.available ? 'pressable hover:bg-surface-sunken' : 'cursor-not-allowed opacity-70'
                  }`
                  const rowContent = (
                    <>
                      <div className={`flex h-8 w-8 shrink-0 items-center justify-center rounded-lg border ${STATUS_TONE_CLASSES[LEARNER_STATUS[learnerStatus].tone]}`}>
                        <StatusIcon status={learnerStatus} />
                      </div>
                      <div className="min-w-0 flex-1">
                        <p className="truncate text-sm font-medium text-ink"><LessonTitle id={lesson.id}>{lesson.title}</LessonTitle></p>
                        <p className="mt-0.5 text-xs tabular-nums text-ink-secondary">
                          {formatTypeLabel(lesson.lesson_type)}
                          {status === 'locked' ? ` · unlocks ${formatDate(lesson.unlock_date)}` : ''}
                          <ViewerTimeText value={lesson.submission_window?.submissions_close_at && status !== 'locked'
                            ? lesson.submission_window.submissions_closed
                              ? ` · submissions closed ${formatViewerDateTime(lesson.submission_window.submissions_close_at)}`
                              : ` · submissions close ${formatViewerDateTime(lesson.submission_window.submissions_close_at)}`
                            : ''} />
                        </p>
                      </div>
                      <div className="flex shrink-0 items-center gap-2">
                        {learnerStatus !== 'open' && learnerStatus !== 'upcoming' && <StatusBadge status={lesson.submitted_without_review ? 'submitted' : learnerStatus} short />}
                        {lesson.available && <ArrowRight className="h-4 w-4 text-ink-muted" aria-hidden="true" />}
                      </div>
                    </>
                  )

                  return lesson.available ? (
                    <Link
                      key={lesson.id}
                      to={previewLessonPath ? previewLessonPath(lesson.id) : paths.lesson(lesson.id)}
                      state={lessonLinkState}
                      className={rowClassName}
                    >
                      {rowContent}
                    </Link>
                  ) : (
                    <div key={lesson.id} className={rowClassName} aria-disabled="true">
                      {rowContent}
                    </div>
                  )
                })}
              </div>
              </Collapse>
            </section>
          )})}
        </div>
      )}
    </div>
  )
}

export function MaterialsRoute() {
  return <Materials />
}
