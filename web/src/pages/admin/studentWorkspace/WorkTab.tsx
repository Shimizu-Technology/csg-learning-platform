import { ChevronRight, FileCheck2 } from 'lucide-react'
import { useSearchParams } from 'react-router-dom'
import { EmptyState } from '../../../components/shared/EmptyState'
import { LessonTitle } from '../../../components/shared/LessonTitle'
import { RecordLink } from '../../../components/shared/RecordLink'
import { LinkButton } from '../../../components/ui/Button'
import { PreviewLink as Link } from '../../../contexts/PreviewNavigationContext'
import { formatShortDateTime } from '../../../lib/format'
import type { ReturnContext } from '../../../lib/navigationContext'
import { submissionPath } from '../../../lib/routes'
import { getLatestSubmissionIds } from '../../../lib/submissionQueue'
import type { Submission } from '../../../types/api'
import { SubmissionStatus } from './presentation'

export function WorkTab({
  submissions,
  cohortId,
  studentId,
  returnTo,
  returnState,
}: {
  submissions: Submission[]
  cohortId: number
  studentId: number
  returnTo: string
  returnState?: ReturnContext
}) {
  const [params] = useSearchParams()
  const latestIds = getLatestSubmissionIds(submissions)
  const filter = params.get('filter')
  const statusFiltered = filter === 'ungraded' || filter === 'redo'
  // ?lesson= comes from a Curriculum lesson row: this student's work for that lesson only.
  const lessonId = Number(params.get('lesson')) || null
  const forLesson = lessonId ? submissions.filter((item) => item.lesson_id === lessonId) : submissions
  const filtered = statusFiltered || lessonId !== null
  const visible = statusFiltered
    ? forLesson.filter(
        (item) => latestIds.has(item.id) && (filter === 'redo' ? item.grade === 'R' : item.grade === null),
      )
    : forLesson
  const lesson = lessonId ? forLesson[0] : undefined
  const clearParams = new URLSearchParams(params)
  clearParams.delete('filter')
  clearParams.delete('lesson')
  const clearPath = `${returnTo}${clearParams.size ? `?${clearParams}` : ''}`
  const exactReturn = `${returnTo}${params.size ? `?${params.toString()}` : ''}`
  const empty = (
    <EmptyState
      icon={FileCheck2}
      title={filtered ? 'No matching work' : 'No submitted work yet'}
      description="Work this student submits in this curriculum will appear here."
      action={filtered && !lesson && (
        <LinkButton variant="secondary" to={clearPath} state={returnState ?? null}>
          All submitted work
        </LinkButton>
      )}
    />
  )
  if (!visible.length && !lesson) return empty

  return (
    <section className="app-surface overflow-hidden">
      <div className="border-b border-line px-5 py-4 sm:px-6">
        <h2 className="text-lg font-bold text-ink [overflow-wrap:anywhere]">
          {filter === 'redo' ? 'Redo requested' : filter === 'ungraded' ? 'Waiting for review' : lesson ? 'Submitted work' : 'All submitted work'}
          {lesson && (
            <>
              {': '}
              <RecordLink record={{ type: 'lesson', id: lesson.lesson_id, cohortId }} variant="plain" touchTarget>
                <LessonTitle id={lesson.lesson_id}>{lesson.lesson_title}</LessonTitle>
              </RecordLink>
            </>
          )}
        </h2>
        {visible.length > 0 && <p className="mt-1 text-sm text-ink-muted">Open a submission. Back returns you to this page.</p>}
        {filtered && (
          <Link className="app-link inline-flex min-h-11 items-center text-sm" to={clearPath} state={returnState ?? null}>
            All submitted work
          </Link>
        )}
      </div>
      {visible.length === 0 ? empty : <div className="divide-y divide-line">
        {visible.map((submission) => (
          <Link
            key={submission.id}
            to={submissionPath(submission.id, { cohortId, userId: studentId, returnTo: exactReturn })}
            className="group pressable grid min-h-11 gap-3 px-5 py-4 hover:bg-surface-sunken sm:grid-cols-[minmax(0,1fr)_180px_auto] sm:items-center sm:px-6"
          >
            <div className="min-w-0">
              <p className="font-semibold text-ink [overflow-wrap:anywhere]">
                <LessonTitle id={submission.lesson_id}>{submission.lesson_title}</LessonTitle>
              </p>
              <p className="text-sm text-ink-muted [overflow-wrap:anywhere]">
                {submission.content_block_title} · Attempt {submission.num_submissions}
              </p>
            </div>
            <div>
              <SubmissionStatus submission={submission} />
              <p className="mt-1 text-xs tabular-nums text-ink-muted">{formatShortDateTime(submission.created_at)}</p>
            </div>
            <ChevronRight
              className="h-4 w-4 text-ink-muted transition-colors duration-150 group-hover:text-ink"
              aria-hidden="true"
            />
          </Link>
        ))}
      </div>}
    </section>
  )
}
