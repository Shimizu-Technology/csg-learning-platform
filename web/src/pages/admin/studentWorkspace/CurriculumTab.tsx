import {
  BookOpen,
  Calendar,
  ChevronRight,
  Compass,
  ExternalLink,
  FileCheck2,
  GitBranch,
  Globe,
  Lock,
  MessageSquareText,
  Search,
  X,
} from 'lucide-react'
import { useCallback, useEffect, useMemo, useRef } from 'react'
import { useLocation } from 'react-router-dom'
import { EmptyState } from '../../../components/shared/EmptyState'
import { LessonTitle } from '../../../components/shared/LessonTitle'
import { RecordLink } from '../../../components/shared/RecordLink'
import { Badge } from '../../../components/ui/Badge'
import { Button } from '../../../components/ui/Button'
import { PreviewLink as Link } from '../../../contexts/PreviewNavigationContext'
import { api } from '../../../lib/api'
import { formatShortDate } from '../../../lib/format'
import { formatLessonTitle } from '../../../lib/lessonTitle'
import { useListScrollMemory, type ReturnContext } from '../../../lib/navigationContext'
import { cohortStudentPath } from '../../../lib/routes'
import { prefersReducedMotion } from '../../../lib/motion'
import { sanitizeUrl } from '../../../lib/sanitizeUrl'
import { urlParsers, useUrlState } from '../../../lib/useUrlState'
import { requireSection, useSection, type Section } from '../../../lib/useSection'
import type {
  CohortDetail,
  StudentLessonVideoProgress,
  StudentProgressResponse,
  Submission,
} from '../../../types/api'
import { SubmissionStatus } from './presentation'
import {
  CurriculumLessonStatusBadge,
  StudentCurriculumLessonDrawer,
} from './StudentCurriculumLessonDrawer'
import {
  buildStudentCurriculumModel,
  filterStudentCurriculumModules,
  type StudentCurriculumLessonRow,
  type StudentCurriculumStatusFilter,
} from './studentCurriculumModel'

const STATUS_FILTERS: Array<{
  id: StudentCurriculumStatusFilter
  label: string
}> = [
  { id: 'all', label: 'All' },
  { id: 'needs_review', label: 'Needs review' },
  { id: 'redo', label: 'Redo' },
  { id: 'in_progress', label: 'In progress' },
  { id: 'not_started', label: 'Not started' },
  { id: 'done', label: 'Done' },
]

const FILTER_PARAMS = {
  q: urlParsers.text(),
  status: urlParsers.oneOf(STATUS_FILTERS.map((filter) => filter.id), 'all'),
  lesson: urlParsers.id(),
}

const LINK_CHIP_CLASS =
  'inline-flex min-h-11 items-center gap-1 rounded-lg border border-line bg-surface ' +
  'px-2.5 py-1 text-xs font-semibold text-ink-secondary hover:border-line-strong hover:text-ink'

function safeHttpUrl(url: string | null | undefined): string | null {
  if (!url?.trim()) return null
  const sanitized = sanitizeUrl(url.trim())
  if (sanitized === '#' || !/^https?:/i.test(sanitized)) return null
  return sanitized
}

interface CurriculumTabProps {
  progress: StudentProgressResponse
  cohort: CohortDetail
  submissionsSection: Section<Submission[]>
  submissions: Submission[]
  lessonVideos: StudentLessonVideoProgress[]
  cohortId: number
  studentId: number
  returnTo: string
  returnState?: ReturnContext
}

export function CurriculumTab({
  progress,
  cohort,
  submissionsSection,
  submissions,
  lessonVideos,
  cohortId,
  studentId,
  returnTo,
  returnState,
}: CurriculumTabProps) {
  const { search } = useLocation()
  const [{ q: query, status: statusFilter, lesson: selectedLessonId }, setFilters] = useUrlState(FILTER_PARAMS)
  const scrolledScopeRef = useRef<string | null>(null)

  const scope = `${cohortId}:${studentId}`
  const outlineSection = useSection(
    scope,
    useCallback(
      async () => requireSection(await api.getCourseOutline(cohortId, studentId, { includeUnassigned: true })).outline,
      [cohortId, studentId],
    ),
  )

  const model = useMemo(
    () =>
      buildStudentCurriculumModel({
        progress,
        outline: outlineSection.data ?? null,
        submissions,
        lessonVideos,
      }),
    [progress, outlineSection.data, submissions, lessonVideos],
  )

  const filteredModules = useMemo(
    () => filterStudentCurriculumModules(model.modules, { query, statusFilter }),
    [model.modules, query, statusFilter],
  )
  // Back from a lesson's Work returns to the same place in this list.
  const restoringList = useListScrollMemory(outlineSection.status !== 'loading')

  const selectedRow = selectedLessonId ? (model.lessonsById.get(selectedLessonId) ?? null) : null
  const currentRow = model.currentLessonId ? (model.lessonsById.get(model.currentLessonId) ?? null) : null

  const openLesson = (lessonId: number) => setFilters({ lesson: lessonId })
  const closeLesson = () => setFilters({ lesson: null }, { history: 'replace' })

  const scrollToLesson = useCallback((lessonId: number, behavior: ScrollBehavior = 'smooth') => {
    const element = document.getElementById(`curriculum-lesson-${lessonId}`)
    if (element && typeof element.scrollIntoView === 'function') {
      const effectiveBehavior = behavior === 'smooth' && prefersReducedMotion() ? 'instant' : behavior
      element.scrollIntoView({ block: 'center', behavior: effectiveBehavior })
    }
  }, [])

  // On initial open of this student's Curriculum tab, scroll straight to their current or next lesson.
  useEffect(() => {
    if (outlineSection.status === 'loading') return
    if (scrolledScopeRef.current === scope) return
    scrolledScopeRef.current = scope
    if (restoringList && !selectedLessonId) return
    const targetId = selectedLessonId ?? (!query.trim() && statusFilter === 'all' ? model.currentLessonId : null)
    if (!targetId) return
    const frame = requestAnimationFrame(() => scrollToLesson(targetId, 'instant'))
    return () => cancelAnimationFrame(frame)
  }, [outlineSection.status, scope, model.currentLessonId, selectedLessonId, query, statusFilter, scrollToLesson, restoringList])

  const handleJumpToCurrent = () => {
    if (!model.currentLessonId) return
    if (query.trim() || statusFilter !== 'all') {
      setFilters({ q: '', status: 'all' })
      requestAnimationFrame(() => scrollToLesson(model.currentLessonId!, 'smooth'))
    } else {
      scrollToLesson(model.currentLessonId, 'smooth')
    }
  }

  const visibleCount = filteredModules.reduce(
    (sum, mod) => sum + mod.groups.reduce((groupSum, group) => groupSum + group.lessons.length, 0),
    0,
  )
  const hasFilters = Boolean(query.trim()) || statusFilter !== 'all'
  const drawerReturnTo = `${returnTo}${search}`

  if (model.counts.all === 0) {
    return (
      <EmptyState
        icon={BookOpen}
        title="No curriculum lessons yet"
        description="Lessons in this student's curriculum will appear here in course order."
      />
    )
  }

  return (
    <div className="space-y-5">
      {submissionsSection.error && (
        <div
          role="alert"
          className="app-surface flex flex-wrap items-center justify-between gap-3 border-warning-line p-4 text-sm text-warning-ink"
        >
          <p>Submission history could not be loaded. Lesson progress is shown from the student&apos;s enrollment.</p>
          <Button variant="secondary" onClick={submissionsSection.retry}>
            Retry submissions
          </Button>
        </div>
      )}

      <section className="app-surface space-y-4 p-4 sm:p-5" aria-label="Curriculum filters">
        <div className="flex flex-col gap-3 lg:flex-row lg:items-center lg:justify-between">
          <div className="relative flex-1">
            <Search
              className="pointer-events-none absolute left-3.5 top-1/2 h-4 w-4 -translate-y-1/2 text-ink-muted"
              aria-hidden="true"
            />
            <input
              type="search"
              value={query}
              onChange={(event) => setFilters({ q: event.target.value }, { history: 'replace' })}
              placeholder="Search by lesson number (218, #218, lesson 218) or title…"
              aria-label="Search curriculum by lesson number or title"
              className={
                'min-h-11 w-full rounded-xl border border-line bg-surface pl-10 pr-11 text-sm text-ink ' +
                'placeholder:text-ink-muted focus:border-line-strong focus:outline-none focus:ring-2 focus:ring-action-primary/25'
              }
            />
            {query && (
              <button
                type="button"
                aria-label="Clear lesson search"
                onClick={() => setFilters({ q: '' }, { history: 'replace' })}
                className={
                  'absolute right-0 top-1/2 inline-flex min-h-11 min-w-11 -translate-y-1/2 items-center ' +
                  'justify-center rounded-xl text-ink-muted hover:bg-surface-sunken hover:text-ink'
                }
              >
                <X className="h-4 w-4" aria-hidden="true" />
              </button>
            )}
          </div>

          {currentRow && (
            <Button variant="secondary" onClick={handleJumpToCurrent} className="shrink-0 justify-start lg:justify-center">
              <Compass className="h-4 w-4 shrink-0" aria-hidden="true" />
              <span className="truncate">
                Current: <LessonTitle id={currentRow.id}>{currentRow.title}</LessonTitle>
              </span>
            </Button>
          )}
        </div>

        <div className="flex flex-wrap items-center justify-between gap-3">
          <div className="flex flex-wrap gap-2" role="group" aria-label="Filter lessons by status">
            {STATUS_FILTERS.map((filter) => {
              const count = model.counts[filter.id]
              const active = statusFilter === filter.id
              return (
                <button
                  key={filter.id}
                  type="button"
                  aria-pressed={active}
                  onClick={() => setFilters({ status: filter.id })}
                  className={
                    'inline-flex min-h-11 items-center gap-2 rounded-xl border px-3 text-sm font-semibold transition-colors ' +
                    (active
                      ? 'border-primary-soft-line bg-primary-soft text-primary-soft-ink'
                      : 'border-line bg-surface text-ink-secondary hover:border-line-strong hover:bg-surface-sunken hover:text-ink')
                  }
                >
                  <span>{filter.label}</span>
                  <span
                    className={
                      'rounded-full px-1.5 py-0.5 text-xs tabular-nums ' +
                      (active ? 'bg-surface/80 text-primary-soft-ink' : 'bg-surface-sunken text-ink-muted')
                    }
                  >
                    {count}
                  </span>
                </button>
              )
            })}
          </div>

          <p className="text-xs font-medium tabular-nums text-ink-muted">
            Showing {visibleCount} of {model.counts.all} lessons
          </p>
        </div>
      </section>

      {filteredModules.length === 0 ? (
        <EmptyState
          icon={Search}
          title="No matching lessons"
          description={
            hasFilters
              ? 'No lessons match the current search or status filter.'
              : 'This student has no lessons to display.'
          }
          action={
            hasFilters ? (
              <Button
                variant="secondary"
                onClick={() => setFilters({ q: '', status: 'all' })}
              >
                Clear filters
              </Button>
            ) : undefined
          }
        />
      ) : (
        <div className="space-y-5">
          {filteredModules.map((mod) => {
            const moduleLessons = mod.groups.flatMap((group) => group.lessons)
            const doneCount = moduleLessons.filter(
              (lesson) => lesson.status === 'graded' || lesson.status === 'done',
            ).length
            return (
              <section key={mod.id} className="app-surface overflow-hidden" aria-label={mod.name}>
                <header className="flex flex-wrap items-center justify-between gap-2 border-b border-line px-4 py-3.5 sm:px-6">
                  <div className="min-w-0">
                    <h2 className="text-base font-bold text-ink [overflow-wrap:anywhere]">
                      <RecordLink record={{ type: 'module', id: mod.id, cohortId }} variant="plain" touchTarget>
                        {mod.name}
                      </RecordLink>
                    </h2>
                  </div>
                  <span className="shrink-0 text-xs font-semibold tabular-nums text-ink-muted">
                    {doneCount}/{moduleLessons.length} done
                  </span>
                </header>

                {mod.groups.map((group) => (
                  <div key={group.key}>
                    {group.label && (
                      <div className="flex flex-wrap items-center justify-between gap-2 border-b border-line bg-surface-sunken/70 px-4 py-2 sm:px-6">
                        <div className="flex flex-wrap items-center gap-2">
                          <h3 className="text-xs font-bold uppercase tracking-wide text-ink-secondary">
                            {group.label}
                          </h3>
                          {group.thisWeek && <Badge tone="info">This week</Badge>}
                        </div>
                        {group.opensOn && (
                          <span className="text-xs tabular-nums text-ink-muted">
                            Opens {formatShortDate(group.opensOn, '', { withYear: false })}
                          </span>
                        )}
                      </div>
                    )}

                    <ul className="divide-y divide-line">
                      {group.lessons.map((row) => (
                        <CurriculumLessonRowItem
                          key={row.id}
                          row={row}
                          selected={selectedRow?.id === row.id}
                          onOpen={openLesson}
                          workPath={row.attempts.length ? `${cohortStudentPath(cohortId, studentId, 'work')}?lesson=${row.id}` : null}
                          workState={returnState}
                        />
                      ))}
                    </ul>
                  </div>
                ))}
              </section>
            )
          })}
        </div>
      )}

      <StudentCurriculumLessonDrawer
        row={selectedRow}
        cohort={cohort}
        cohortId={cohortId}
        studentId={studentId}
        studentName={progress.user.full_name}
        submissionsSection={submissionsSection}
        returnTo={drawerReturnTo}
        onClose={closeLesson}
      />
    </div>
  )
}

function CurriculumLessonRowItem({
  row,
  selected,
  onOpen,
  workPath,
  workState,
}: {
  row: StudentCurriculumLessonRow
  selected: boolean
  onOpen: (lessonId: number) => void
  /** This student's Work, filtered to the lesson, when they have submitted any. */
  workPath: string | null
  workState?: ReturnContext
}) {
  const preview = row.submissionPreview
  const repoUrl = safeHttpUrl(preview?.repoUrl)
  const liveUrl = safeHttpUrl(preview?.liveUrl)
  const prUrl = safeHttpUrl(preview?.prUrl)
  const codeUrl = safeHttpUrl(preview?.codeUrl)
  const hasPreviewLinks = Boolean(repoUrl || liveUrl || prUrl || codeUrl)

  return (
    <li
      id={`curriculum-lesson-${row.id}`}
      data-current-lesson={row.isCurrent ? 'true' : undefined}
      data-unassigned={row.assigned === false ? 'true' : undefined}
      className={
        'scroll-mt-24 transition-colors ' +
        (row.isCurrent
          ? 'border-l-4 border-l-action-primary bg-primary-soft/30'
          : selected
            ? 'bg-surface-sunken/80'
            : row.assigned === false
              ? 'bg-surface-sunken/40 hover:bg-surface-sunken/70'
              : 'hover:bg-surface-sunken/50')
      }
    >
      <div className="px-4 py-3.5 sm:px-6">
        <button
          type="button"
          onClick={() => onOpen(row.id)}
          aria-haspopup="dialog"
          aria-label={`Open ${formatLessonTitle(row.id, row.title)}`}
          aria-describedby={`curriculum-lesson-${row.id}-status`}
          className="group flex min-h-11 w-full flex-col gap-3 text-left lg:flex-row lg:items-center lg:justify-between"
        >
          <div className="min-w-0 flex-1 space-y-1.5">
            <div className="flex flex-wrap items-center gap-2">
              <span
                className={
                  'font-semibold group-hover:text-primary-ink [overflow-wrap:anywhere] ' +
                  (row.assigned === false ? 'text-ink-muted' : 'text-ink')
                }
              >
                <LessonTitle id={row.id}>{row.title}</LessonTitle>
              </span>
              {row.isCurrent && <Badge tone="info">Current</Badge>}
              <Badge tone={row.required ? 'neutral' : 'info'}>
                {row.required ? 'Required' : 'Optional'}
                {row.planOverride ? ' · Plan' : ''}
              </Badge>
              {row.assigned === false && <Badge tone="neutral">Not assigned to this student</Badge>}
              {!row.available && row.assigned !== false && (
                <Badge tone="neutral" icon={<Lock className="h-3 w-3" aria-hidden="true" />}>
                  {row.opensOn ? `Opens ${formatShortDate(row.opensOn, '', { withYear: false })}` : 'Locked'}
                </Badge>
              )}
            </div>

            {(row.planOverride?.reason || row.milestones.length > 0 || row.dueOn) && (
              <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-ink-muted">
                {row.milestones.length > 0 ? (
                  <span className="inline-flex items-center gap-1 [overflow-wrap:anywhere]">
                    <Calendar className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                    {row.milestones
                      .map((milestone) =>
                        milestone.dueOn
                          ? `${milestone.title} · Due ${formatShortDate(milestone.dueOn, '', { withYear: false })}`
                          : milestone.title,
                      )
                      .join(', ')}
                  </span>
                ) : row.dueOn ? (
                  <span className="inline-flex items-center gap-1 tabular-nums">
                    <Calendar className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                    Due {formatShortDate(row.dueOn, '', { withYear: false })}
                  </span>
                ) : null}
                {row.planOverride?.reason && (
                  <span className="[overflow-wrap:anywhere]">Plan note: {row.planOverride.reason}</span>
                )}
              </div>
            )}

            {preview?.textPreview && (
              <p className="line-clamp-1 text-xs text-ink-secondary [overflow-wrap:anywhere]">
                “{preview.textPreview}”
              </p>
            )}
          </div>

          <div id={`curriculum-lesson-${row.id}-status`} className="flex flex-wrap items-center gap-2 lg:shrink-0 lg:justify-end">
            <CurriculumLessonStatusBadge status={row.status} />

            {row.latestSubmission?.grade && row.latestSubmission.grade !== 'R' && (
              <SubmissionStatus submission={row.latestSubmission} />
            )}

            {row.latestSubmission && (
              <span
                className={
                  'inline-flex items-center gap-1 text-xs font-medium ' +
                  (row.hasFeedback ? 'text-ink-secondary' : 'text-ink-muted')
                }
              >
                <MessageSquareText className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                {row.hasFeedback ? 'Feedback' : 'No feedback'}
              </span>
            )}

            {row.attempts.length > 1 && (
              <span className="text-xs font-medium tabular-nums text-ink-muted">
                {row.attempts.length} attempts
              </span>
            )}

            <span className="min-w-[5.25rem] text-left text-xs tabular-nums text-ink-muted lg:text-right">
              {row.lastActivityAt
                ? formatShortDate(row.lastActivityAt, '—', { withYear: false })
                : 'No activity'}
            </span>

            <ChevronRight
              className="hidden h-4 w-4 shrink-0 text-ink-muted transition-colors group-hover:text-ink lg:block"
              aria-hidden="true"
            />
          </div>
        </button>

        {(workPath || hasPreviewLinks) && (
          <div className="mt-2 flex flex-wrap items-center gap-2">
            {workPath && (
              <Link
                to={workPath}
                state={workState ?? null}
                aria-label={`Submitted work for ${formatLessonTitle(row.id, row.title)}`}
                className={LINK_CHIP_CLASS}
              >
                <FileCheck2 className="h-3.5 w-3.5 text-ink-muted" aria-hidden="true" />
                Submitted work
              </Link>
            )}
            {repoUrl && (
              <a href={repoUrl} target="_blank" rel="noopener noreferrer" className={LINK_CHIP_CLASS}>
                <GitBranch className="h-3.5 w-3.5 text-ink-muted" aria-hidden="true" />
                Repo
                <ExternalLink className="h-3 w-3 text-ink-muted" aria-hidden="true" />
              </a>
            )}
            {liveUrl && (
              <a href={liveUrl} target="_blank" rel="noopener noreferrer" className={LINK_CHIP_CLASS}>
                <Globe className="h-3.5 w-3.5 text-ink-muted" aria-hidden="true" />
                Live
                <ExternalLink className="h-3 w-3 text-ink-muted" aria-hidden="true" />
              </a>
            )}
            {prUrl && (
              <a href={prUrl} target="_blank" rel="noopener noreferrer" className={LINK_CHIP_CLASS}>
                <GitBranch className="h-3.5 w-3.5 text-ink-muted" aria-hidden="true" />
                PR
                <ExternalLink className="h-3 w-3 text-ink-muted" aria-hidden="true" />
              </a>
            )}
            {codeUrl && (
              <a href={codeUrl} target="_blank" rel="noopener noreferrer" className={LINK_CHIP_CLASS}>
                <ExternalLink className="h-3.5 w-3.5 text-ink-muted" aria-hidden="true" />
                Code
              </a>
            )}
          </div>
        )}
      </div>
    </li>
  )
}
