import { CheckCircle2, Download, PlayCircle, Settings2 } from 'lucide-react'
import { useState } from 'react'
import { ProgressBar } from '../../../components/shared/ProgressBar'
import { RecordLink } from '../../../components/shared/RecordLink'
import { Badge } from '../../../components/ui/Badge'
import { Button, LinkButton } from '../../../components/ui/Button'
import { PreviewLink as Link } from '../../../contexts/PreviewNavigationContext'
import { useToast } from '../../../contexts/ToastContext'
import { api } from '../../../lib/api'
import { saveBlob } from '../../../lib/saveBlob'
import { cohortModuleGradingPath, cohortPath, cohortSettingsPath, cohortWatchProgressPath } from '../../../lib/routes'
import type { CohortDetail } from '../../../types/api'

type LearningCohort = Pick<CohortDetail, 'id' | 'curriculum_id' | 'curriculum_name' | 'modules' | 'grade_progress_csv_available'>

function DownloadGrades({ cohortId, isAdmin }: { cohortId: number; isAdmin: boolean }) {
  const [downloading, setDownloading] = useState(false)
  const [includeFormerLearners, setIncludeFormerLearners] = useState(false)
  const toast = useToast()

  async function downloadGrades() {
    setDownloading(true)
    try {
      const result = await api.exportCohortGradeProgressCsv(cohortId, isAdmin && includeFormerLearners)
      if (!result.data) throw new Error(result.error || 'Could not download grades.')
      const { blob, filename } = result.data
      const trailer = (await blob.slice(-128).text()).match(/(?:^|\r\n)(Total rows: \d+\r\n)$/)?.[1]
      if (!trailer) throw new Error('The grades CSV was incomplete. Try again.')
      // The trailer only proves the file is complete; drop it so spreadsheets see learner rows only.
      saveBlob(blob.slice(0, blob.size - trailer.length, blob.type), filename)
      setIncludeFormerLearners(false)
      toast.success('Grades CSV downloaded.')
    } catch (error) {
      toast.error(error instanceof Error ? error.message : 'Could not download grades.')
    } finally {
      setDownloading(false)
    }
  }

  return (
    <div className="flex flex-wrap items-center gap-x-3">
      <Button variant="secondary" onClick={() => void downloadGrades()} disabled={downloading} aria-busy={downloading}>
        <Download className="h-4 w-4" aria-hidden="true" />
        {downloading ? 'Downloading grades…' : 'Download grades (CSV)'}
      </Button>
      {isAdmin && (
        <label className={`inline-flex min-h-11 items-center gap-2 text-sm ${downloading ? 'cursor-not-allowed text-ink-muted' : 'text-ink-secondary'}`}>
          <input
            type="checkbox"
            className="size-4 shrink-0 accent-action-primary"
            checked={includeFormerLearners}
            disabled={downloading}
            onChange={(event) => setIncludeFormerLearners(event.target.checked)}
          />
          Include former learners
        </label>
      )}
    </div>
  )
}

export function Learning({ cohort, isAdmin }: { cohort: LearningCohort; isAdmin: boolean }) {
  return (
    <div className="space-y-4">
      <section className="app-surface-muted flex flex-col gap-4 p-5 sm:flex-row sm:items-center sm:justify-between">
        <div className="min-w-0">
          <h2 className="text-lg font-bold text-ink">
            <RecordLink record={{ type: 'curriculum', id: cohort.curriculum_id }} variant="plain" touchTarget>
              {cohort.curriculum_name}
            </RecordLink>
          </h2>
          <p className="mt-1 text-sm text-ink-secondary">
            Review assigned modules, learner progress and work to grade.
          </p>
        </div>
        <div className="flex flex-wrap gap-2 xl:shrink-0">
          {cohort.grade_progress_csv_available === true && <DownloadGrades key={cohort.id} cohortId={cohort.id} isAdmin={isAdmin} />}
          <LinkButton variant="secondary" to={cohortWatchProgressPath(cohort.id)}>
            <PlayCircle className="h-4 w-4" />
            Watch progress
          </LinkButton>
          {isAdmin && (
            <LinkButton to={cohortSettingsPath(cohort.id, 'curriculum')}>
              <Settings2 className="h-4 w-4" />
              Configure learning
            </LinkButton>
          )}
        </div>
      </section>
      {cohort.modules.map((module) => (
        <section key={module.id} className="app-surface space-y-4 p-5" aria-label={module.name}>
          <div className="flex items-start justify-between gap-4">
            <div className="min-w-0">
              <h3 className="text-base font-semibold text-ink">
                <RecordLink record={{ type: 'module', id: module.id, cohortId: cohort.id }} variant="plain" touchTarget>
                  {module.name}
                </RecordLink>
              </h3>
              <div className="flex flex-wrap items-center gap-x-2 text-sm tabular-nums text-ink-muted">
                <span>{module.lessons_count} lessons</span>
                <span aria-hidden="true">·</span>
                <Link
                  to={`${cohortPath(cohort.id, 'students')}&module_id=${module.id}`}
                  className="app-link inline-flex min-h-11 items-center"
                >
                  {module.assigned_count} {module.assigned_count === 1 ? 'student' : 'students'} assigned
                </Link>
              </div>
            </div>
            <Badge tone={module.assigned ? 'success' : 'neutral'}>
              {module.assigned ? 'Assigned' : 'Not assigned'}
            </Badge>
          </div>
          {module.progress_percentage !== undefined ? (
            <div>
              <ProgressBar value={module.progress_percentage} size="sm" />
              <p className="mt-2 text-sm tabular-nums text-ink-secondary">
                {module.completed_lessons} of {module.total_lessons} assigned lessons done or submitted ·{' '}
                {module.progress_percentage}%
              </p>
            </div>
          ) : (
            <p className="text-sm text-ink-muted">Progress unavailable. Reload this cohort to try again.</p>
          )}
          <div className="flex flex-wrap gap-2">
            <LinkButton
              variant="secondary"
              to={`${cohortModuleGradingPath(cohort.id, module.id)}?return_to=${encodeURIComponent(cohortPath(cohort.id, 'learning'))}`}
            >
              <CheckCircle2 className="h-4 w-4" aria-hidden="true" />
              Grade<span className="sr-only"> {module.name}</span>
            </LinkButton>
            <RecordLink record={{ type: 'module', id: module.id, cohortId: cohort.id }} variant="app" touchTarget>
              Lessons<span className="sr-only"> in {module.name}</span>
            </RecordLink>
          </div>
        </section>
      ))}
    </div>
  )
}
