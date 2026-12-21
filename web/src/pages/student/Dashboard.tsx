import { EmailSupportButton } from '../../components/ui/EmailSupportButton'
import { ScheduledSessionCalendar } from '../../components/shared/AddToCalendar'
import { ViewerTimeText } from '../../components/shared/ViewerTimeText'
import { mailtoHref } from '../../lib/mailto'
import { TERMS } from '../../lib/glossary'
import { CourseCompletionStatus } from '../../components/student/CourseCompletionCards'
import { helpPeriodText } from '../../lib/helpPeriod'
import { homeReviewPromise, reviewTiming } from '../../lib/reviewCopy'
import { StartHere } from '../../components/student/StartHere'
import { brand } from '../../lib/brand'
import { PreviewLink as Link } from '../../contexts/PreviewNavigationContext'
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { useNavigate } from 'react-router-dom'
import { ArrowRight, BookOpen, Clock, Lock, CalendarDays, CheckCircle2, RotateCcw, RefreshCw, WifiOff, Link2, ExternalLink, MessageCircle, Hourglass, Pin } from 'lucide-react'
import { api } from '../../lib/api'
import { takeDashboardRequest } from '../../lib/dashboardRequest'
import { useAuthContext } from '../../contexts/AuthContext'
import { useCohortContext } from '../../contexts/CohortContext'
import { LoadingSpinner } from '../../components/shared/LoadingSpinner'
import { EmptyState } from '../../components/shared/EmptyState'
import { formatShortDate, formatViewerDateTime } from '../../lib/format'
import { sanitizeUrl } from '../../lib/sanitizeUrl'
import { WeeklyPlanCard } from '../../components/student/WeeklyPlan'
import { markdownExcerpt } from '../../lib/plainText'
import { lessonStatus } from '../../lib/learningStatus'
import { AnchorButton, Button, LinkButton } from '../../components/ui/Button'
import { Badge } from '../../components/ui/Badge'
import type { DashboardData, WeeklyPlan } from '../../types/api'
import { useLearnerPaths } from '../../lib/useRecordPath'
import { conversationPath } from '../../lib/routes'
import { RecordLink } from '../../components/shared/RecordLink'
import { LessonTitle } from '../../components/shared/LessonTitle'
import { useStudentExperience } from '../../lib/studentExperience'

function formatDate(dateStr: string | null | undefined): string {
  return formatShortDate(dateStr, 'TBD', { withYear: false })
}

interface DashboardProps {
  previewLessonPath?: (id: number) => string
  previewData?: DashboardData
  previewWeeklyPlan?: WeeklyPlan | null
  previewBanner?: ReactNode
  disableStaffRedirect?: boolean
}

export function Dashboard({ previewData, previewWeeklyPlan, previewBanner, disableStaffRedirect = false, previewLessonPath }: DashboardProps = {}) {
  const { user, enrollments } = useAuthContext()
  const { selectedCohortId } = useCohortContext()
  const studentExperience = useStudentExperience()
  const paths = useLearnerPaths(selectedCohortId)
  const selectedEnrollment = enrollments.find((entry) => entry.cohort.id === selectedCohortId)
  const navigate = useNavigate()
  const [data, setData] = useState<DashboardData | null>(previewData || null)
  const [loading, setLoading] = useState(!previewData)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [showingSavedData, setShowingSavedData] = useState(false)
  const [weeklyPlan, setWeeklyPlan] = useState<WeeklyPlan | null>(previewWeeklyPlan || null)
  const [weeklyPlanLoaded, setWeeklyPlanLoaded] = useState(Boolean(previewData))
  const dashboardRequest = useRef(0)

  useEffect(() => {
    if (!previewData) return
    setWeeklyPlan(previewWeeklyPlan ?? null)
    setWeeklyPlanLoaded(true)
  }, [previewData, previewWeeklyPlan])

  const announcementTimestamp = (dateStr?: string | null) => {
    if (!dateStr) return 0
    return new Date(dateStr).getTime()
  }

  const loadDashboard = useCallback((refreshInBackground = false) => {
    const request = ++dashboardRequest.current
    if (previewData) {
      setData(previewData)
      setLoading(false)
      return
    }

    if (user?.is_staff && !disableStaffRedirect) {
      navigate('/admin', { replace: true })
      return
    }

    if (!refreshInBackground) {
      setLoading(true)
      setData(null)
      setLoadError(null)
      setShowingSavedData(false)
    }

    const dashboardResult = refreshInBackground
      ? api.getDashboard(selectedCohortId ?? undefined)
      : takeDashboardRequest(selectedCohortId)
    dashboardResult
      .then((res) => {
        if (request !== dashboardRequest.current) return
        if (res.data) {
          // A saved copy can't say what opening the course now would mean.
          const dashboard = res.data.dashboard
          setData(res.fromCache && dashboard.capabilities ? { ...dashboard, capabilities: { ...dashboard.capabilities, support_expires_if_opened_now: undefined } } : dashboard)
          setShowingSavedData(Boolean(res.fromCache))
          setLoadError(res.fromCache ? res.error : null)
          return
        }

        setLoadError(res.error || 'Unable to load Today right now.')
      })
      .catch((error: unknown) => {
        if (request !== dashboardRequest.current) return
        setLoadError(error instanceof Error ? error.message : 'Unable to load Today right now.')
      })
      .finally(() => { if (request === dashboardRequest.current) setLoading(false) })
  }, [disableStaffRedirect, navigate, previewData, selectedCohortId, user])

  useEffect(() => {
    loadDashboard()
  }, [loadDashboard])

  const pendingPurchases = data?.enrolled ? undefined : data?.pending_purchases
  const hasPendingPurchases = Boolean(pendingPurchases?.length)
  useEffect(() => {
    if (previewData || !hasPendingPurchases) return
    const onVisibilityChange = () => {
      if (document.visibilityState === 'visible') loadDashboard(true)
    }
    document.addEventListener('visibilitychange', onVisibilityChange)
    return () => document.removeEventListener('visibilitychange', onVisibilityChange)
  }, [hasPendingPurchases, loadDashboard, previewData])

  useEffect(() => {
    if (!user || previewData || user.is_staff) return
    let active = true
    setWeeklyPlan(null)
    setWeeklyPlanLoaded(false)
    api.getWeeklyPlan(selectedCohortId ?? undefined).then((res) => {
      if (active && res.data?.weekly_plan) setWeeklyPlan(res.fromCache ? { ...res.data.weekly_plan, capabilities: undefined } : res.data.weekly_plan)
    }).catch(() => { /* The dashboard retains its course and redo fallback. */ }).finally(() => { if (active) setWeeklyPlanLoaded(true) })
    return () => { active = false }
  }, [previewData, selectedCohortId, selectedEnrollment?.cohort.course_delivery, user])

  const retryAction = (
    <Button variant="secondary" onClick={() => loadDashboard()}>
      <RefreshCw className="h-4 w-4" aria-hidden="true" />
      Try again
    </Button>
  )

  const derived = useMemo(() => {
    const modules = data?.modules || []
    const availableLessons = modules.flatMap((mod) =>
      mod.lessons
        .filter((lesson) => lesson.available)
        .map((lesson) => ({ ...lesson, moduleId: mod.id, moduleName: mod.name }))
    )
    const incompleteAvailableLessons = availableLessons.filter((lesson) => !lesson.completed)

    // The server names the one next step (AS-10), including "nothing to act on".
    // Payloads cached from older servers carry no learner_status; keep their local pick.
    const serverDecidesNext = modules.some((mod) => mod.lessons.some((lesson) => lesson.learner_status))
    const nextId = data?.personal_plan?.next_lesson?.lesson_id || data?.continue_lesson?.id
    const nextAvailableLesson = incompleteAvailableLessons.find((lesson) => lesson.id === nextId)
      || (serverDecidesNext ? null : incompleteAvailableLessons.find((lesson) => lesson.required)) || null

    const lockedLessons = modules.flatMap((mod) =>
      mod.lessons
        .filter((lesson) => !lesson.available && lesson.required)
        .map((lesson) => ({ ...lesson, moduleId: mod.id, moduleName: mod.name }))
    )

    const nextLockedLesson = lockedLessons
      .sort((a, b) => unlockTime(a.unlock_date) - unlockTime(b.unlock_date))[0] || null

    const completedModules = modules.filter((mod) => mod.total_blocks > 0 && mod.completed_blocks === mod.total_blocks).length
    const activeModules = modules.filter((mod) => mod.available && mod.total_blocks > 0 && mod.completed_blocks < mod.total_blocks).length
    const lessonsWithWindows = modules.flatMap((mod) => mod.lessons.map((lesson) => ({ ...lesson, moduleId: mod.id, moduleName: mod.name })))
    const nextSubmissionDeadline = lessonsWithWindows
      .filter((lesson) => lesson.available && lesson.submission_window?.submissions_close_at && !lesson.submission_window.submissions_closed)
      .sort((a, b) => unlockTime(a.submission_window?.submissions_close_at) - unlockTime(b.submission_window?.submissions_close_at))[0] || null
    const closedSubmissionWindowCount = new Set(
      lessonsWithWindows
        .filter((lesson) => lesson.submission_window?.submissions_closed)
        .map((lesson) => `${lesson.moduleId}:${lesson.submission_window?.week_number}`)
    ).size

    const lessonCount = modules.reduce((sum, mod) => sum + mod.lessons.length, 0)
    const awaitingReviewCount = modules.reduce((sum, mod) => sum + mod.lessons.filter((lesson) => lessonStatus(lesson) === 'awaiting_review').length, 0)

    return {
      courseNotOpen: modules.length === 0 || lessonCount === 0,
      awaitingReviewCount,
      nextAvailableLesson,
      nextLockedLesson,
      nextSubmissionDeadline,
      closedSubmissionWindowCount,
      completedModules,
      activeModules,
      availableLessonsCount: incompleteAvailableLessons.length,
    }
  }, [data])

  if (loading || (data?.cohort && !previewData && selectedCohortId && data.cohort.id !== selectedCohortId)) return <LoadingSpinner message="Loading Today…" />

  if (loadError && !data) {
    return (
      <EmptyState headingLevel={1}
        icon={WifiOff}
        title="Could not load Today"
        description={loadError}
        action={retryAction}
      />
    )
  }

  if (pendingPurchases?.length) {
    return <section className="space-y-4">
      {pendingPurchases.map((purchase, index) => <EmptyState headingLevel={index === 0 ? 1 : 2} key={purchase.id} icon={BookOpen} title={`Confirming your enrollment in ${purchase.course_name}`} description="Your purchase is still being confirmed. Check its status before trying another payment." action={<LinkButton to={`/courses?checkout=return&purchase_id=${purchase.id}&offering_id=${purchase.cohort_id}`}>Check enrollment</LinkButton>} />)}
    </section>
  }

  if (!data?.enrolled) {
    return (
      <EmptyState headingLevel={1}
        icon={BookOpen}
        title="No course yet"
        description={`Choose a course or contact ${brand.schoolName} for help getting started.`}
        action={<>{data?.catalog_enabled && <LinkButton to="/courses">Browse courses</LinkButton>}<EmailSupportButton supportEmail={brand.supportEmail} href={mailtoHref(brand.supportEmail)} /></>}
      />
    )
  }

  const paused = data.enrollment_status === 'paused'
  const library = data.cohort?.cohort_type === 'alumni' && !data.personal_plan
  const libraryLessons = (data.modules || []).flatMap((mod) => mod.lessons).filter((lesson) => lesson.available)
  let lastOpenedId = 0
  try { lastOpenedId = Number(localStorage.getItem(`csg-last-lesson:${data.user.id}:${data.cohort?.id}`)) } catch { /* Storage may be unavailable. */ }
  const lastOpened = libraryLessons.find((lesson) => lesson.id === lastOpenedId)
  const libraryFirst = lastOpened || libraryLessons[0]
  const progress = data.overall_progress
  const showWeeklyFallback = weeklyPlanLoaded && !weeklyPlan?.enrolled
  const courseNotOpen = derived.courseNotOpen

  const cohortQuery = selectedCohortId ? `?cohort_id=${selectedCohortId}` : ''
  // The hero names the server's one next step (AS-10). Redos are feedback in
  // their own card, so a redo never competes with it for the hero.
  const redoItems = data.action_items?.filter((item) => item.type === 'redo') || []
  const showFeedbackCard = !courseNotOpen && redoItems.length > 0
  const canHandIn = !paused && data.capabilities?.can_submit !== false && !data.capabilities?.read_only
  const pausedNext = paused ? derived.nextAvailableLesson : null
  const firstName = data.user.full_name.split(' ')[0]
  const percentage = Math.round(progress?.percentage || 0)
  // Learners count lessons, never blocks (U-5.6), from the server's one count (U-0.5)
  // so Today, Learn, the student page and preview agree. Older cached payloads count here.
  const countedLessons = (data.modules || []).flatMap((mod) => mod.lessons)
  const progressLabel = data.review_offer ? 'done or submitted' : 'done'
  const lessonsDone = progress?.completed_lessons ?? countedLessons.filter((lesson) => lesson.completed).length
  const lessonTotal = progress?.total_lessons ?? countedLessons.length

  return (
    <div className="app-page max-w-5xl">
      {previewBanner}
      {!previewData && !showingSavedData && <CourseCompletionStatus legacyReview={!data.review_offer} completion={data.course_completion} />}
      {data.start_here && !previewData && <StartHere key={data.cohort?.id} data={data} onDismiss={() => setData(current => current && current.cohort?.id === data.cohort?.id ? { ...current, start_here: false } : current)} />}
      {!paused && data.capabilities?.read_only && <p className="rounded-2xl border border-line bg-surface-sunken p-4 font-semibold text-ink">{data.review_offer ? 'Past course · read only' : 'Past course · review only'}</p>}
      {showingSavedData && (
        <div className="rounded-2xl border border-warning-line bg-warning-soft px-4 py-3 text-sm text-warning-ink">
          Showing saved data while your connection catches up.
        </div>
      )}

      {/* One hero: who you are, where you stand, and the single next action. */}
      <section aria-labelledby="dashboard-title" className="app-surface p-5 sm:p-6">
        <h1 id="dashboard-title" className="text-2xl font-bold tracking-[-0.02em] text-ink sm:text-3xl">
          Welcome back, {firstName}
        </h1>
        <p className="mt-1 text-sm text-ink-muted">
          {data.cohort && <RecordLink record={{ type: 'cohort', id: data.cohort.id }} variant="plain" touchTarget linkClassName="min-w-11 sm:min-w-0" className="font-normal text-ink-muted">{data.cohort.name}</RecordLink>}
          {!library && !paused && !courseNotOpen && progress && (
            <> · <span className="tabular-nums">{lessonsDone} of {lessonTotal} {lessonTotal === 1 ? 'lesson' : 'lessons'} {progressLabel}</span></>
          )}
        </p>
        {!(weeklyPlan?.plan_kind === 'self_paced' && !paused && weeklyPlan.enrolled && !courseNotOpen) && (!data.start_here || previewData) && data.capabilities?.live_support === false && data.capabilities.features?.help_requests !== false && helpPeriodText(data.capabilities) && <p className="text-sm text-ink-secondary">{helpPeriodText(data.capabilities)}</p>}
        {!library && !paused && !courseNotOpen && progress && (
          <div className="mt-3 h-1.5 overflow-hidden rounded-full bg-line" role="progressbar" aria-label="Course progress" aria-valuemin={0} aria-valuemax={100} aria-valuenow={percentage} aria-valuetext={`${percentage}% of the course ${progressLabel}`}>
            <div className="h-full origin-left rounded-full bg-action-primary" style={{ transform: `scaleX(${Math.min(Math.max(percentage, 0), 100) / 100})` }} />
          </div>
        )}

        <div className="mt-5" data-region="next-action">
          {paused ? (
            <NextAction
              label={<Badge tone="neutral" icon={<Lock className="h-3.5 w-3.5" aria-hidden="true" />}>Paused · read only</Badge>}
              title={`Your enrollment is paused${data.paused_since ? ` since ${formatShortDate(data.paused_since)}` : ''}. Your work is saved.`}
              detail={`You can read lessons, submissions and feedback, but you can't hand in work while paused. Contact ${brand.schoolAbbreviation} to resume.`}
              note={pausedNext ? <>Next lesson to read: <LessonTitle id={pausedNext.id}>{pausedNext.title}</LessonTitle></> : undefined}
              action={<>{data.support_instructor_id ? <Button onClick={async () => {
                const result = await api.createDirectConversation({ cohort_id: data.cohort!.id, user_ids: [data.support_instructor_id!] })
                if (result.data) navigate(conversationPath({ type: 'dm', id: result.data.direct_conversation.id }))
                else window.location.href = mailtoHref(brand.supportEmail)
              }}>Message staff</Button> : <AnchorButton href={mailtoHref(brand.supportEmail)}>Message staff</AnchorButton>}
              {pausedNext && <LinkButton variant="secondary" to={previewLessonPath ? previewLessonPath(pausedNext.id) : paths.lesson(pausedNext.id)}>Read lesson<ArrowRight className="h-4 w-4" aria-hidden="true" /></LinkButton>}</>}
            />
          ) : library ? (
            <NextAction title={libraryFirst ? <>{lastOpened ? 'Continue' : 'Start with'} <LessonTitle id={libraryFirst.id}>{libraryFirst.title}</LessonTitle></> : 'Explore your learning library'} detail="Browse lessons and recordings at your own pace." action={<LinkButton to={libraryFirst ? (previewLessonPath ? previewLessonPath(libraryFirst.id) : paths.lesson(libraryFirst.id)) : `/materials${cohortQuery}`}>Open library</LinkButton>} />
          ) : courseNotOpen ? (
            <NextAction
              icon={<Hourglass className="h-5 w-5 text-ink-muted" aria-hidden="true" />}
              title="Your course isn’t open yet"
              detail="Your lessons will appear here as soon as your instructor opens them. If you expected to start already, message your instructor."
              action={<LinkButton to="/messages" variant="secondary"><MessageCircle className="h-4 w-4" aria-hidden="true" />Message your instructor</LinkButton>}
            />
          ) : derived.nextAvailableLesson ? (
            <NextAction
              label={<span className="text-xs font-semibold text-ink-muted">Next up</span>}
              title={<LessonTitle id={derived.nextAvailableLesson.id}>{derived.nextAvailableLesson.title}</LessonTitle>}
              detail={derived.nextAvailableLesson.moduleName}
              action={<LinkButton to={previewLessonPath ? previewLessonPath(derived.nextAvailableLesson.id) : paths.lesson(derived.nextAvailableLesson.id)}>Continue learning<ArrowRight className="h-4 w-4" aria-hidden="true" /></LinkButton>}
            />
          ) : derived.awaitingReviewCount > 0 ? (
            <NextAction
              label={<Badge tone="pending" icon={<Clock className="h-3.5 w-3.5" aria-hidden="true" />}>Waiting for review</Badge>}
              title="Everything open is submitted"
              detail={homeReviewPromise(data) || `Your instructor will review ${derived.awaitingReviewCount === 1 ? 'one piece of work' : `${derived.awaitingReviewCount} pieces of work`} — ${reviewTiming(data.review_response_time)}. Feedback will show up on the lesson and here.`}
            />
          ) : derived.nextLockedLesson ? (
            <NextAction
              label={<span className="text-xs font-semibold text-ink-muted">Upcoming</span>}
              title={<LessonTitle id={derived.nextLockedLesson.id}>{derived.nextLockedLesson.title}</LessonTitle>}
              detail={`${derived.nextLockedLesson.moduleName} · unlocks ${formatDate(derived.nextLockedLesson.unlock_date)}`}
            />
          ) : (
            <NextAction
              label={<Badge tone="success" icon={<CheckCircle2 className="h-3.5 w-3.5" aria-hidden="true" />}>Caught up</Badge>}
              title="You’re caught up"
              detail="New lessons will appear here when they open."
            />
          )}
        </div>
      </section>

      {library && <section className="app-surface p-5"><h2 className="font-semibold">Recently added</h2>{[...libraryLessons].sort((a, b) => Date.parse(b.added_at || '') - Date.parse(a.added_at || '')).slice(0, 5).map((lesson) => <Link key={lesson.id} className="app-link block min-h-11 py-3" to={previewLessonPath ? previewLessonPath(lesson.id) : paths.lesson(lesson.id)}><LessonTitle id={lesson.id}>{lesson.title}</LessonTitle></Link>)}</section>}
      {showFeedbackCard && (
        <section aria-labelledby="feedback-title" className="app-surface p-4 sm:p-5" data-region="feedback">
          <h2 id="feedback-title" className="flex items-center gap-2 text-base font-semibold text-ink">
            <RotateCcw className="h-4 w-4 text-warning-ink" aria-hidden="true" />
            {canHandIn ? 'Feedback to act on' : data.review_offer ? 'Feedback' : 'Feedback to review'}
          </h2>
          <ul className="mt-2 divide-y divide-line">
            {redoItems.map((item) => {
              const resubmit = canHandIn && !item.submissions_closed && !['manual_complete', 'prework_github_sync'].includes(item.submission_type || '')
              const note = item.submissions_closed ? 'Submissions are closed for this week' : item.submission_type === 'prework_github_sync' ? (data.review_offer ? 'Update your code on GitHub.' : 'Update your code on GitHub — your instructor will re-check it') : item.submission_type === 'manual_complete' ? (data.review_offer ? 'Read the feedback and update your work.' : 'Read the feedback — your instructor will re-check this') : null
              return (
                <li key={item.submission_id}>
                  <Link to={previewLessonPath ? `${previewLessonPath(item.lesson_id)}#${item.content_block_id ? `block-${item.content_block_id}` : 'redo'}` : paths.redo(item.lesson_id, item.content_block_id)} className="pressable group flex min-h-14 items-center justify-between gap-3 rounded-lg py-3">
                    <span className="min-w-0">
                      <span className="flex flex-wrap items-center gap-2">
                        <span className="truncate text-sm font-semibold text-ink">
                          {item.content_block_title && item.content_block_title !== item.lesson_title
                            ? item.content_block_title
                            : <LessonTitle id={item.lesson_id}>{item.lesson_title}</LessonTitle>}
                        </span>
                        <Badge tone="warning">Redo requested</Badge>
                      </span>
                      {item.content_block_title && item.content_block_title !== item.lesson_title && <span className="mt-0.5 block truncate text-xs text-ink-muted"><LessonTitle id={item.lesson_id}>{item.lesson_title}</LessonTitle></span>}
                      {item.feedback && <span className="mt-1 line-clamp-2 block text-sm text-ink-secondary">{markdownExcerpt(item.feedback)}</span>}
                      {note && <span className="mt-1 block text-xs text-ink-muted">{note}</span>}
                      <span className="mt-1 block text-sm font-semibold text-ink">{resubmit ? 'Read feedback and resubmit' : 'Read feedback'}</span>
                    </span>
                    <ArrowRight className="h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
                  </Link>
                </li>
              )
            })}
          </ul>
        </section>
      )}

      {!paused && weeklyPlan?.enrolled && !courseNotOpen && <WeeklyPlanCard plan={weeklyPlan} hideRedos={showFeedbackCard} />}

      {((!paused && data.capabilities?.features?.private_meetings !== false && data.private_meetings_enabled) || data.has_upcoming_private_meeting) && (
        <Link to={data.cohort?.id ? `/meetings?cohort_id=${data.cohort.id}` : '/meetings'} className="pressable group flex min-h-16 items-center justify-between gap-4 rounded-2xl border border-line bg-surface-raised px-4 py-3 shadow-raised hover:border-line-strong sm:px-5">
          <div className="flex min-w-0 items-center gap-3">
            <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-surface-sunken text-ink-secondary"><CalendarDays className="h-5 w-5" aria-hidden="true" /></span>
            <div className="min-w-0">
              <p className="font-semibold text-ink">Your meetings</p>
              <p className="text-sm text-ink-muted">
                {!paused && data.capabilities?.features?.private_meetings !== false && data.private_meetings_enabled
                  ? 'See your weekly one-to-one schedule and available times.'
                  : 'View, join, or cancel your scheduled one-to-one meeting.'}
              </p>
            </div>
          </div>
          <ArrowRight className="h-5 w-5 shrink-0 text-ink-muted transition-transform duration-[180ms] group-hover:translate-x-0.5" aria-hidden="true" />
        </Link>
      )}

      {!paused && !library && showWeeklyFallback && (derived.nextSubmissionDeadline || derived.closedSubmissionWindowCount > 0) && (
        <div className="app-surface p-4">
          <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
            <div>
              <h3 className="flex items-center gap-2 text-sm font-semibold text-ink">
                <Lock className="h-4 w-4 text-ink-muted" aria-hidden="true" />
                Submission windows
              </h3>
              {derived.nextSubmissionDeadline ? (
                <p className="mt-1 text-sm text-ink-secondary">
                  <RecordLink record={{ type: 'lesson', id: derived.nextSubmissionDeadline.id, cohortId: selectedCohortId, view: 'learn' }} variant="plain" touchTarget linkClassName="min-w-11 sm:min-w-0" className="font-medium">{derived.nextSubmissionDeadline.title}</RecordLink><br />
                  Next close: <span className="tabular-nums"><ViewerTimeText value={formatViewerDateTime(derived.nextSubmissionDeadline.submission_window?.submissions_close_at)} /></span>
                </p>
              ) : (
                <p className="mt-1 text-sm text-ink-secondary">No upcoming submission close times right now.</p>
              )}
            </div>
            {derived.closedSubmissionWindowCount > 0 && (
              <Badge tone="neutral" icon={<Lock className="h-3.5 w-3.5" aria-hidden="true" />}>
                {derived.closedSubmissionWindowCount} closed window{derived.closedSubmissionWindowCount !== 1 ? 's' : ''}
              </Badge>
            )}
          </div>
        </div>
      )}

      {!paused && !library && data.capabilities?.features?.office_hours !== false && showWeeklyFallback && data.office_hours && data.office_hours.length > 0 && (
        <div className="app-surface space-y-3 p-4">
          <h3 className="flex items-center gap-2 text-sm font-semibold text-ink">
            <Clock className="h-4 w-4 text-ink-muted" aria-hidden="true" />
            Live schedule
          </h3>
          <div className="rounded-xl border border-line bg-surface-sunken p-4">
            <p className="text-xs font-semibold text-ink-muted">{data.office_hours[0].optional_check_in ? TERMS.optionalCheckIn : 'Next session'}</p>
            <p className="mt-1 text-base font-semibold text-ink">{data.office_hours[0].title}</p>
            <p className="mt-0.5 text-sm tabular-nums text-ink-secondary">{formatViewerDateTime(data.office_hours[0].starts_at, 'TBD', data.office_hours[0].timezone)}</p>
            {data.office_hours[0].description && <p className="mt-2 text-sm text-ink-secondary">{data.office_hours[0].description}</p>}
            <AnchorButton
              href={sanitizeUrl(data.office_hours[0].meeting_url)}
              target="_blank"
              rel="noopener noreferrer"
              className="mt-3"
            >
              Join session
              <ExternalLink className="h-4 w-4" aria-hidden="true" />
            </AnchorButton>
            <ScheduledSessionCalendar session={data.office_hours[0]} path={`/dashboard${cohortQuery}`} />
          </div>
          {data.office_hours.length > 1 && (
            <div className="grid gap-2 sm:grid-cols-2">
              {data.office_hours.slice(1, 3).map((session) => (
                <ScheduledSessionCalendar session={session} path={`/dashboard${cohortQuery}`} key={`${session.office_hour_id}-${session.starts_at}`}>
                  <a
                    href={sanitizeUrl(session.meeting_url)}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="pressable block rounded-xl border border-line bg-surface-raised px-4 py-3 hover:border-line-strong"
                  >
                    <p className="text-sm font-medium text-ink">{session.title}</p>
                    <p className="mt-0.5 text-xs tabular-nums text-ink-muted"><ViewerTimeText value={formatViewerDateTime(session.starts_at, 'TBD', session.timezone)} /></p>
                  </a>
                </ScheduledSessionCalendar>
              ))}
            </div>
          )}
        </div>
      )}

      {data.capabilities?.features?.announcements !== false && data.cohort?.announcements && data.cohort.announcements.length > 0 && (
        <section className="app-surface space-y-3 p-4">
          <div className="flex items-center justify-between gap-3">
            <h2 className="text-base font-semibold text-ink">Updates</h2>
            <Link to={data.cohort.id ? `/announcements?cohort_id=${data.cohort.id}` : '/announcements'} className="app-link inline-flex min-h-11 items-center px-1 text-sm">
              View all
            </Link>
          </div>
          {data.cohort.announcements
            .slice()
            .sort((a, b) => Number(b.pinned) - Number(a.pinned) || announcementTimestamp(b.published_at) - announcementTimestamp(a.published_at))
            .map((announcement, idx) => (
              <article key={`${announcement.published_at}-${idx}`} className="rounded-xl border border-line bg-surface-raised px-4 py-3">
                <div className="flex flex-wrap items-center gap-2">
                  {announcement.id
                    ? <RecordLink record={{ type: 'announcement', id: announcement.id, cohortId: announcement.cohort_id ?? data.cohort?.id }} returnLabel="Today" variant="unstyled" touchTarget className="text-sm font-semibold text-ink hover:underline">{announcement.title || 'Update'}</RecordLink>
                    : <p className="text-sm font-semibold text-ink">{announcement.title || 'Update'}</p>}
                  {announcement.pinned && <Badge tone="info" icon={<Pin className="h-3 w-3" aria-hidden="true" />}>Pinned</Badge>}
                </div>
                <p className="mt-1 text-xs text-ink-muted">
                  {announcement.author?.full_name || brand.schoolAbbreviation}
                  {/* The cohort is a real link that keeps the learner's cohort (L-1.9, L-2.9). */}
                  {announcement.cohort_name && announcement.cohort_id ? <> · <RecordLink record={{ type: 'cohort', id: announcement.cohort_id }} returnLabel="Today" variant="plain" className="font-normal text-ink-muted">{announcement.cohort_name}</RecordLink></> : null}
                  {' · '}<span className="tabular-nums">{formatDate(announcement.published_at)}</span>
                </p>
                {announcement.body && <p className="mt-1 line-clamp-3 text-sm text-ink-secondary">{markdownExcerpt(announcement.body)}</p>}
              </article>
            ))}
        </section>
      )}

      {data.resources && data.resources.length > 0 && (
        <section className="app-surface space-y-3 p-4">
          <div className="flex items-center justify-between gap-3">
            <h2 className="flex items-center gap-2 text-base font-semibold text-ink">
              <Link2 className="h-4 w-4 text-ink-muted" aria-hidden="true" />
              Class resources
            </h2>
            <Link to={data.cohort?.id ? `/resources?cohort_id=${data.cohort.id}` : '/resources'} className="app-link inline-flex min-h-11 items-center px-1 text-sm">
              View all
            </Link>
          </div>
          <div className="grid gap-2 sm:grid-cols-2">
            {data.resources.slice(0, 4).map((resource) => (
              <a
                key={resource.id}
                href={sanitizeUrl(resource.url)}
                target="_blank"
                rel="noopener noreferrer"
                className="pressable flex min-h-14 items-start justify-between gap-3 rounded-xl border border-line bg-surface-raised px-4 py-3 hover:border-line-strong hover:bg-surface-sunken"
              >
                <span className="min-w-0">
                  <span className="block truncate text-sm font-semibold text-ink">{resource.title}</span>
                  {resource.description && (
                    <span className="mt-0.5 line-clamp-1 block text-xs text-ink-muted">{resource.description}</span>
                  )}
                </span>
                <ExternalLink className="mt-0.5 h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
              </a>
            ))}
          </div>
        </section>
      )}

      {/* Learn is the one course outline in the new student experience (C-2, S-9): Today links to it instead of repeating it. */}
      {!courseNotOpen && data.modules && data.modules.length > 0 && studentExperience.ready && studentExperience.v2 && (
        <Link to={data.cohort?.id ? `/materials?cohort_id=${data.cohort.id}` : `/materials${cohortQuery}`} className="pressable group flex min-h-16 items-center gap-3 rounded-2xl border border-line bg-surface-raised px-4 py-3 shadow-raised hover:border-line-strong sm:px-5" data-testid="today-course-link">
          <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-surface-sunken text-ink-secondary"><BookOpen className="h-5 w-5" aria-hidden="true" /></span>
          <span className="min-w-0 flex-1">
            <span className="block font-semibold text-ink">{library ? 'Learning library' : 'Your course'}</span>
            <span className="block text-sm text-ink-muted">{library
              ? <><span className="tabular-nums">{libraryLessons.length}</span> lessons to browse</>
              : data.overall_progress?.total_lessons !== undefined
                ? <><span className="tabular-nums">{data.overall_progress.completed_lessons} of {data.overall_progress.total_lessons}</span> lessons {progressLabel} · open Learn</>
                : 'Open Learn'}</span>
          </span>
          <ArrowRight className="h-5 w-5 shrink-0 text-ink-muted" aria-hidden="true" />
        </Link>
      )}

      {!courseNotOpen && data.modules && data.modules.length > 0 && studentExperience.ready && !studentExperience.v2 && (
        <section aria-labelledby="learning-path-title" className="space-y-3">
          <h2 id="learning-path-title" className="text-lg font-semibold text-ink">{library ? 'Learning library' : 'Your course'}</h2>
          <ul className="app-surface divide-y divide-line overflow-hidden">
            {data.modules.filter((mod) => mod.lessons.length > 0).map((mod) => {
              const lockedCount = mod.lessons.filter((l) => !l.available).length
              const complete = mod.available && mod.total_blocks > 0 && mod.completed_blocks === mod.total_blocks
              const content = (
                <>
                  <span className="min-w-0 flex-1">
                    <span className="flex flex-wrap items-center gap-2">
                      <span className="font-semibold text-ink">{mod.name}</span>
                      {!mod.available && <Badge tone="neutral" icon={<Lock className="h-3 w-3" aria-hidden="true" />}>Locked</Badge>}
                      {complete && <Badge tone="success" icon={<CheckCircle2 className="h-3 w-3" aria-hidden="true" />}>Complete</Badge>}
                    </span>
                    <span className="mt-0.5 block text-sm text-ink-muted">
                      {library ? `${mod.lessons.length} lessons` : <><span className="tabular-nums">{mod.completed_lessons ?? mod.lessons.filter((lesson) => lesson.completed).length} of {mod.total_lessons ?? mod.lessons.length}</span> lessons {progressLabel}</>}
                      {lockedCount > 0 && <> · <span className="tabular-nums">{lockedCount}</span> locked</>}
                      {!mod.available && mod.unlock_date ? ` · unlocks ${formatDate(mod.unlock_date)}` : ''}
                    </span>
                  </span>
                  {mod.available && <ArrowRight className="h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />}
                </>
              )
              return (
                <li key={mod.id}>
                  {mod.available ? (
                    <Link to={paths.module(mod.id)} className="pressable flex min-h-16 items-center gap-3 px-4 py-3 hover:bg-surface-sunken sm:px-5">
                      {content}
                    </Link>
                  ) : (
                    <div className="flex min-h-16 items-center gap-3 px-4 py-3 text-ink-muted sm:px-5">{content}</div>
                  )}
                </li>
              )
            })}
          </ul>
        </section>
      )}
    </div>
  )
}

interface NextActionProps {
  label?: ReactNode
  icon?: ReactNode
  title: ReactNode
  detail?: string
  excerpt?: string
  note?: ReactNode
  action?: ReactNode
}

/** The dashboard's single next step, on a light well inside the hero. */
function NextAction({ label, icon, title, detail, excerpt, note, action }: NextActionProps) {
  return (
    <div className="rounded-2xl border border-line bg-surface-sunken p-4 sm:p-5">
      {label && <div className="mb-2">{label}</div>}
      <p className="flex items-start gap-2 text-lg font-semibold leading-7 text-ink">{icon}<span className="min-w-0 [overflow-wrap:anywhere]">{title}</span></p>
      {detail && <p className="mt-0.5 text-sm text-ink-secondary">{detail}</p>}
      {excerpt && <p className="mt-2 line-clamp-3 border-l-2 border-warning-line pl-3 text-sm leading-6 text-ink-secondary">{excerpt}</p>}
      {note && <p className="mt-2 text-xs text-ink-muted">{note}</p>}
      {action && <div className="mt-4 flex flex-wrap gap-2">{action}</div>}
    </div>
  )
}

function unlockTime(dateStr: string | null | undefined) {
  return dateStr ? new Date(dateStr).getTime() : Number.POSITIVE_INFINITY
}

export function DashboardRoute() {
  return <Dashboard />
}
