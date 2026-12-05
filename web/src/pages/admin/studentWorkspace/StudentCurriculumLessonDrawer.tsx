import {
  ArrowRight,
  BookOpen,
  Calendar,
  CheckCircle2,
  Clock3,
  ExternalLink,
  Eye,
  FileCheck2,
  GitBranch,
  Globe,
  Lock,
  MessageSquareText,
  RefreshCw,
  RotateCcw,
  X,
} from 'lucide-react'
import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { ContentBlockRenderer } from '../../../components/shared/ContentBlockRenderer'
import { FeedbackBody } from '../../../components/shared/FeedbackBody'
import { LessonTitle } from '../../../components/shared/LessonTitle'
import { LoadingSpinner } from '../../../components/shared/LoadingSpinner'
import { RecordLink } from '../../../components/shared/RecordLink'
import { Badge } from '../../../components/ui/Badge'
import { Button, IconButton, LinkButton } from '../../../components/ui/Button'
import { api } from '../../../lib/api'
import { lockBodyScroll } from '../../../lib/bodyScrollLock'
import { formatShortDate, formatShortDateTime } from '../../../lib/format'
import { formatLessonTitle } from '../../../lib/lessonTitle'
import { cohortStudentViewLessonPath, lessonRecordPath, submissionPath } from '../../../lib/routes'
import { sanitizeUrl } from '../../../lib/sanitizeUrl'
import { StudentExperienceProvider, studentExperienceOn } from '../../../lib/studentExperience'
import { isBlankFeedback } from '../../../lib/submissionQueue'
import type { CohortDetail, ContentBlock, Submission } from '../../../types/api'
import { SubmissionStatus } from './presentation'
import type { StudentCurriculumLessonRow, StudentCurriculumStatus } from './studentCurriculumModel'

const ARTIFACT_LINK_CLASS =
  'inline-flex min-h-11 items-center gap-1.5 rounded-xl border border-line bg-surface-sunken ' +
  'px-3 py-1.5 text-xs font-semibold text-ink hover:border-line-strong hover:bg-surface-raised'

function safeHttpUrl(url: string | null | undefined): string | null {
  if (!url?.trim()) return null
  const sanitized = sanitizeUrl(url.trim())
  if (sanitized === '#' || !/^https?:/i.test(sanitized)) return null
  return sanitized
}

export function CurriculumLessonStatusBadge({ status }: { status: StudentCurriculumStatus }) {
  switch (status) {
    case 'redo':
      return (
        <Badge tone="warning" icon={<RotateCcw className="h-3.5 w-3.5" aria-hidden="true" />}>
          Redo
        </Badge>
      )
    case 'awaiting_review':
      return (
        <Badge tone="pending" icon={<Clock3 className="h-3.5 w-3.5" aria-hidden="true" />}>
          Waiting for review
        </Badge>
      )
    case 'graded':
      return (
        <Badge tone="success" icon={<CheckCircle2 className="h-3.5 w-3.5" aria-hidden="true" />}>
          Graded
        </Badge>
      )
    case 'done':
      return (
        <Badge tone="success" icon={<CheckCircle2 className="h-3.5 w-3.5" aria-hidden="true" />}>
          Done
        </Badge>
      )
    case 'in_progress':
      return <Badge tone="info">In progress</Badge>
    case 'not_started':
      return <Badge tone="neutral">Not started</Badge>
  }
}

interface StudentCurriculumLessonDrawerProps {
  row: StudentCurriculumLessonRow | null
  cohort: CohortDetail
  cohortId: number
  studentId: number
  studentName: string
  returnTo: string
  onClose: () => void
}

export function StudentCurriculumLessonDrawer({
  row,
  cohort,
  cohortId,
  studentId,
  studentName,
  returnTo,
  onClose,
}: StudentCurriculumLessonDrawerProps) {
  const dialogRef = useRef<HTMLDialogElement>(null)
  const closeRef = useRef<HTMLButtonElement>(null)
  const [lessonBlocks, setLessonBlocks] = useState<ContentBlock[] | null>(null)
  const [loadingLesson, setLoadingLesson] = useState(false)
  const [lessonError, setLessonError] = useState<string | null>(null)
  const [reloadKey, setReloadKey] = useState(0)

  const lessonId = row?.id ?? null
  const available = row?.available ?? false

  useLayoutEffect(() => {
    const dialog = dialogRef.current
    if (!lessonId || !dialog) return

    const opener = document.querySelector<HTMLButtonElement>(`#curriculum-lesson-${lessonId} button`)
    dialog.showModal()
    closeRef.current?.focus()
    const unlockScroll = lockBodyScroll()
    return () => {
      dialog.close()
      unlockScroll()
      if (opener?.isConnected) opener.focus({ preventScroll: true })
    }
  }, [lessonId])

  useEffect(() => {
    if (!lessonId || !available) {
      setLessonBlocks(null)
      setLessonError(null)
      setLoadingLesson(false)
      return
    }
    let active = true
    setLoadingLesson(true)
    setLessonError(null)
    setLessonBlocks(null)

    void api
      .getLesson(lessonId, cohortId, { view: 'student' })
      .then((result) => {
        if (!active) return
        if (result.data) {
          const blocks = result.data.lesson.content_blocks.map((block) => ({
            ...block,
            lesson_id: lessonId,
            solution: null,
            metadata: block.metadata || {},
          }))
          setLessonBlocks(blocks)
        } else {
          setLessonError(result.error || 'Could not load lesson preview.')
        }
      })
      .catch(() => {
        if (active) setLessonError('Could not load lesson preview.')
      })
      .finally(() => {
        if (active) setLoadingLesson(false)
      })

    return () => {
      active = false
    }
  }, [available, cohortId, lessonId, reloadKey])

  if (!row) return null

  const studentViewParams = new URLSearchParams({ student_id: String(studentId), return_to: returnTo })
  const studentViewUrl = `${cohortStudentViewLessonPath(cohortId, row.id)}?${studentViewParams}`
  const primarySubmission = row.reviewSubmission
  const primaryReviewUrl = primarySubmission
    ? submissionPath(primarySubmission.id, { cohortId, userId: studentId, returnTo })
    : lessonRecordPath(row.id, cohortId)
  const primaryReviewLabel = primarySubmission
    ? primarySubmission.grade === null
      ? 'Grade submission'
      : 'Review submission'
    : 'Open staff lesson'

  const previewV2 = studentExperienceOn(cohort.features)
  const multipleBlocks = new Set(row.attempts.map((item) => item.submission.content_block_id)).size > 1

  return createPortal(
    <dialog
      ref={dialogRef}
      data-app-modal
      data-state="open"
      aria-label={formatLessonTitle(row.id, row.title)}
      onCancel={(event) => {
        event.preventDefault()
        onClose()
      }}
      onClick={(event) => {
        if (event.target === event.currentTarget) onClose()
      }}
      onKeyDown={(event) => {
        if (event.key !== 'Tab' || event.defaultPrevented) return
        const controls = Array.from(event.currentTarget.querySelectorAll<HTMLElement>(
          'a[href], button, input, select, textarea, iframe, [tabindex]',
        )).filter((element) => element.tabIndex >= 0 && !element.matches(':disabled') && element.getClientRects().length)
        const first = controls[0]
        const last = controls.at(-1)
        if (event.shiftKey && event.target === first && last) {
          event.preventDefault()
          last.focus()
        } else if (!event.shiftKey && event.target === last && first) {
          event.preventDefault()
          first.focus()
        }
      }}
      className="app-drawer-overlay fixed inset-0 m-0 h-dvh max-h-none w-full max-w-none bg-scrim backdrop:bg-transparent"
    >
      <div className="app-drawer-panel absolute inset-y-0 right-0 flex w-full max-w-3xl flex-col bg-surface-raised shadow-overlay">
        <header className="border-b border-line px-4 py-4 sm:px-6">
          <div className="flex items-start justify-between gap-3">
            <div className="min-w-0 flex-1">
              <p className="app-eyebrow truncate">
                <RecordLink record={{ type: 'module', id: row.moduleId, cohortId }} variant="plain">
                  {row.moduleName}
                </RecordLink>
                {row.groupLabel ? ` · ${row.groupLabel}` : ''} · {studentName}
              </p>
              <h2 className="mt-1 text-lg font-bold text-ink [overflow-wrap:anywhere] sm:text-xl">
                <LessonTitle id={row.id}>{row.title}</LessonTitle>
              </h2>
              <div className="mt-2.5 flex flex-wrap items-center gap-2">
                <CurriculumLessonStatusBadge status={row.status} />
                <Badge tone={row.required ? 'neutral' : 'info'}>
                  {row.required ? 'Required' : 'Optional'}
                  {row.planOverride ? ' (plan)' : ''}
                </Badge>
                {row.dueOn && (
                  <Badge tone="neutral" icon={<Calendar className="h-3.5 w-3.5" aria-hidden="true" />}>
                    Due {formatShortDate(row.dueOn, '', { withYear: false })}
                  </Badge>
                )}
                {row.assigned === false && <Badge tone="neutral">Not currently assigned</Badge>}
                {!row.available && row.assigned !== false && (
                  <Badge tone="neutral" icon={<Lock className="h-3.5 w-3.5" aria-hidden="true" />}>
                    {row.opensOn ? `Opens ${formatShortDate(row.opensOn, '', { withYear: false })}` : 'Locked'}
                  </Badge>
                )}
              </div>
              {row.planOverride?.reason && (
                <p className="mt-2 text-xs text-ink-muted [overflow-wrap:anywhere]">
                  Plan exception: {row.planOverride.reason}
                </p>
              )}
              {row.milestones.length > 0 && (
                <p className="mt-1 text-xs text-ink-muted [overflow-wrap:anywhere]">
                  Milestone: {row.milestones.map((m) => (m.dueOn ? `${m.title} (${formatShortDate(m.dueOn, '', { withYear: false })})` : m.title)).join(', ')}
                </p>
              )}
            </div>
            <IconButton ref={closeRef} label="Close lesson details" onClick={onClose}>
              <X className="h-5 w-5" aria-hidden="true" />
            </IconButton>
          </div>

          <div className="mt-4 flex flex-wrap items-center gap-2">
            <LinkButton to={primaryReviewUrl}>
              <FileCheck2 className="h-4 w-4" aria-hidden="true" />
              {primaryReviewLabel}
              <ArrowRight className="h-4 w-4" aria-hidden="true" />
            </LinkButton>
            <LinkButton to={studentViewUrl} variant="secondary">
              <Eye className="h-4 w-4" aria-hidden="true" />
              View as student
            </LinkButton>
          </div>
        </header>

        <div className="min-h-0 flex-1 space-y-6 overflow-y-auto px-4 py-5 sm:px-6">
          <section aria-labelledby="curriculum-drawer-attempts-heading" className="space-y-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h3 id="curriculum-drawer-attempts-heading" className="flex items-center gap-2 text-sm font-bold text-ink">
                <FileCheck2 className="h-4 w-4 text-ink-muted" aria-hidden="true" />
                Student attempts &amp; feedback
                <span className="font-normal tabular-nums text-ink-muted">({row.attempts.length})</span>
              </h3>
              {row.totalBlocks > 0 && (
                <span className="text-xs font-medium tabular-nums text-ink-muted">
                  {row.completedBlocks}/{row.totalBlocks} checkpoints complete
                </span>
              )}
            </div>

            {row.attempts.length === 0 ? (
              <div className="rounded-2xl border border-line bg-surface-sunken/60 px-4 py-4 text-sm text-ink-muted">
                No submissions recorded for this lesson yet.
              </div>
            ) : (
              <div className="space-y-3">
                {row.attempts.map(({ submission, isLatestForBlock }) => (
                  <AttemptCard
                    key={submission.id}
                    submission={submission}
                    isLatestForBlock={isLatestForBlock}
                    showBlockTitle={multipleBlocks}
                    cohortId={cohortId}
                    studentId={studentId}
                    returnTo={returnTo}
                  />
                ))}
              </div>
            )}
          </section>

          <section aria-labelledby="curriculum-drawer-preview-heading" className="space-y-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h3 id="curriculum-drawer-preview-heading" className="flex items-center gap-2 text-sm font-bold text-ink">
                <BookOpen className="h-4 w-4 text-ink-muted" aria-hidden="true" />
                Lesson as the student sees it
              </h3>
              <span className="text-xs text-ink-muted">Read-only student view</span>
            </div>

            {!row.available && (
              <div className="rounded-2xl border border-warning-line bg-warning-soft px-4 py-3 text-xs font-medium text-warning-ink">
                This lesson is currently locked for {studentName}
                {row.opensOn ? ` (scheduled to open ${formatShortDate(row.opensOn)})` : ''}.
              </div>
            )}

            {loadingLesson && <LoadingSpinner message="Loading lesson content…" />}
            {lessonError && (
              <div
                role="alert"
                className={
                  'flex flex-wrap items-center justify-between gap-3 rounded-2xl border ' +
                  'border-danger-line bg-danger-soft px-4 py-3 text-sm text-danger-ink'
                }
              >
                <p>{lessonError}</p>
                <Button variant="secondary" onClick={() => setReloadKey((value) => value + 1)}>
                  <RefreshCw className="h-4 w-4" aria-hidden="true" />
                  Retry
                </Button>
              </div>
            )}
            {lessonBlocks && lessonBlocks.length === 0 && (
              <p className="rounded-2xl border border-line bg-surface-sunken/60 px-4 py-4 text-sm text-ink-muted">
                This lesson has no content blocks yet.
              </p>
            )}
            {lessonBlocks && lessonBlocks.length > 0 && (
              <StudentExperienceProvider v2={previewV2}>
                <div className="space-y-4">
                  {lessonBlocks.map((block) => (
                    <ContentBlockRenderer key={block.id} block={block} readOnly />
                  ))}
                </div>
              </StudentExperienceProvider>
            )}
          </section>
        </div>
      </div>
    </dialog>,
    document.body,
  )
}

function AttemptCard({
  submission,
  isLatestForBlock,
  showBlockTitle,
  cohortId,
  studentId,
  returnTo,
}: {
  submission: Submission
  isLatestForBlock: boolean
  showBlockTitle: boolean
  cohortId: number
  studentId: number
  returnTo: string
}) {
  const repoUrl = safeHttpUrl(submission.repo_url)
  const liveUrl = safeHttpUrl(submission.live_url)
  const prUrl = safeHttpUrl(submission.pr_url)
  const codeUrl = safeHttpUrl(submission.github_code_url)
  const hasFeedback = !isBlankFeedback(submission.feedback)
  const reviewHref = submissionPath(submission.id, { cohortId, userId: studentId, returnTo })

  return (
    <article className="rounded-2xl border border-line bg-surface p-4">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0 space-y-1">
          <div className="flex flex-wrap items-center gap-2">
            <span className="text-sm font-semibold tabular-nums text-ink">
              Attempt #{submission.num_submissions}
            </span>
            {isLatestForBlock && <Badge tone="info">Latest</Badge>}
            <SubmissionStatus submission={submission} />
          </div>
          {showBlockTitle && (
            <p className="text-xs font-medium text-ink-secondary [overflow-wrap:anywhere]">
              {submission.content_block_title}
            </p>
          )}
          <p className="text-xs tabular-nums text-ink-muted">
            Submitted {formatShortDateTime(submission.created_at)}
            {submission.graded_at
              ? ` · Graded ${formatShortDateTime(submission.graded_at)}${submission.graded_by ? ` by ${submission.graded_by}` : ''}`
              : ''}
          </p>
        </div>

        <LinkButton to={reviewHref} variant={submission.grade === null ? 'primary' : 'secondary'}>
          {submission.grade === null ? 'Grade' : 'Review'}
          <ArrowRight className="h-4 w-4" aria-hidden="true" />
        </LinkButton>
      </div>

      {(repoUrl || liveUrl || prUrl || codeUrl) && (
        <div className="mt-3 flex flex-wrap gap-2">
          {repoUrl && (
            <a href={repoUrl} target="_blank" rel="noopener noreferrer" className={ARTIFACT_LINK_CLASS}>
              <GitBranch className="h-3.5 w-3.5 text-ink-muted" aria-hidden="true" />
              Repository
              <ExternalLink className="h-3 w-3 text-ink-muted" aria-hidden="true" />
            </a>
          )}
          {liveUrl && (
            <a href={liveUrl} target="_blank" rel="noopener noreferrer" className={ARTIFACT_LINK_CLASS}>
              <Globe className="h-3.5 w-3.5 text-ink-muted" aria-hidden="true" />
              Live site
              <ExternalLink className="h-3 w-3 text-ink-muted" aria-hidden="true" />
            </a>
          )}
          {prUrl && (
            <a href={prUrl} target="_blank" rel="noopener noreferrer" className={ARTIFACT_LINK_CLASS}>
              <GitBranch className="h-3.5 w-3.5 text-ink-muted" aria-hidden="true" />
              Pull request
              <ExternalLink className="h-3 w-3 text-ink-muted" aria-hidden="true" />
            </a>
          )}
          {codeUrl && (
            <a href={codeUrl} target="_blank" rel="noopener noreferrer" className={ARTIFACT_LINK_CLASS}>
              <ExternalLink className="h-3.5 w-3.5 text-ink-muted" aria-hidden="true" />
              GitHub code
            </a>
          )}
        </div>
      )}

      {submission.text?.trim() && (
        <div className="mt-3 rounded-xl border border-line bg-surface-sunken/70 px-3.5 py-2.5">
          <p className="text-xs font-semibold uppercase tracking-wide text-ink-muted">Submission</p>
          <pre className="mt-1 max-h-48 overflow-auto whitespace-pre-wrap break-words font-sans text-sm text-ink">
            {submission.text}
          </pre>
        </div>
      )}

      <div className="mt-3 rounded-xl border border-line bg-surface-sunken/40 px-3.5 py-2.5">
        <p className="flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide text-ink-muted">
          <MessageSquareText className="h-3.5 w-3.5" aria-hidden="true" />
          Feedback
        </p>
        {hasFeedback ? (
          <FeedbackBody feedback={submission.feedback!} className="mt-1 text-ink" />
        ) : (
          <p className="mt-1 text-xs text-ink-muted">No written feedback yet.</p>
        )}
      </div>
    </article>
  )
}
