import { useState } from 'react'
import { ShieldCheck, ShieldOff } from 'lucide-react'
import { useConfirm } from '../../contexts/ConfirmContext'
import {
  clearAiLearnerExclusion,
  setAiLearnerExclusion,
  type AiLearnerExclusion,
} from '../../lib/aiGradingApi'
import { Badge } from '../ui/Badge'
import { Button } from '../ui/Button'

interface ManualGradingOnlyToggleProps {
  learnerName: string | null | undefined
  learnerUserId: number
  cohortId?: number | null
  exclusion: AiLearnerExclusion | null
  isExcluded?: boolean
  loading?: boolean
  loadError?: string | null
  disabled?: boolean
  onExclusionChange: (next: AiLearnerExclusion | null) => void
  onRetryLoad?: () => void
}

/**
 * School-scoped opt-out control for AI grading assistance on a student.
 * Rendered only for permitted cohort graders (admins or assigned instructors).
 */
export function ManualGradingOnlyToggle({
  learnerName,
  learnerUserId,
  cohortId,
  exclusion,
  isExcluded = false,
  loading = false,
  loadError = null,
  disabled = false,
  onExclusionChange,
  onRetryLoad,
}: ManualGradingOnlyToggleProps) {
  const confirm = useConfirm()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const active = Boolean(exclusion?.active) || Boolean(isExcluded)
  const missingExclusionRecord = active && !exclusion
  const displayName = learnerName?.trim() || 'this student'
  const displayedError = error || loadError

  async function handleToggle() {
    if (busy || disabled || loading) return
    setError(null)

    if (active && exclusion) {
      const ok = await confirm({
        title: 'Turn off manual grading only?',
        description: `AI grading suggestions will become available again for ${displayName} across cohorts at this school for future explicit requests.`,
        confirmLabel: 'Turn off manual grading only',
        cancelLabel: 'Keep manual grading only',
      })
      if (!ok) return

      setBusy(true)
      try {
        const result = await clearAiLearnerExclusion(exclusion.id)
        if (!result.data || result.error) {
          setError(result.error || 'Could not update manual grading setting.')
          return
        }
        onExclusionChange(null)
      } catch {
        setError('Could not update manual grading setting.')
      } finally {
        setBusy(false)
      }
      return
    }

    const ok = await confirm({
      title: 'Turn on manual grading only?',
      description: `AI grading suggestions will be hidden and turned off for ${displayName} across all cohorts and submissions at this school. Manual grading stays available.`,
      confirmLabel: 'Turn on manual grading only',
      cancelLabel: 'Cancel',
    })
    if (!ok) return

    setBusy(true)
    try {
      const result = await setAiLearnerExclusion({
        user_id: learnerUserId,
        cohort_id: cohortId,
        feature_key: 'grading',
      })
      if (!result.data || result.error) {
        setError(result.error || 'Could not update manual grading setting.')
        return
      }
      onExclusionChange(result.data.exclusion)
    } catch {
      setError('Could not update manual grading setting.')
    } finally {
      setBusy(false)
    }
  }

  return (
    <div
      data-manual-grading-only={active ? 'active' : 'inactive'}
      className={`rounded-2xl border p-3.5 text-sm ${
        active
          ? 'border-warning-line bg-warning-soft text-warning-ink'
          : 'border-line bg-surface-raised text-ink'
      }`}
    >
      <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <div className="flex min-w-0 items-start gap-2.5">
          {active ? (
            <ShieldOff className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
          ) : (
            <ShieldCheck className="mt-0.5 h-4 w-4 shrink-0 text-ink-secondary" aria-hidden="true" />
          )}
          <div className="min-w-0 space-y-1">
            <div className="flex items-center gap-2">
              <span className="font-semibold">Manual grading only</span>
              {active && <Badge tone="warning">Active</Badge>}
            </div>
            <p className={`text-xs ${active ? 'text-warning-ink' : 'text-ink-secondary'}`}>
              {active
                ? `AI grading suggestions are off for ${displayName} across all cohorts and submissions at this school.`
                : `Turn on if ${displayName} asked to opt out of AI grading across all cohorts and submissions at this school.`}
            </p>
          </div>
        </div>
        {missingExclusionRecord ? (
          onRetryLoad && (
            <Button
              variant="secondary"
              size="sm"
              className="w-full shrink-0 sm:w-auto"
              disabled={loading}
              onClick={onRetryLoad}
            >
              {loading ? 'Checking…' : 'Retry'}
            </Button>
          )
        ) : (
          <Button
            variant="secondary"
            size="sm"
            className="w-full shrink-0 sm:w-auto"
            disabled={busy || disabled || loading}
            onClick={() => void handleToggle()}
          >
            {busy
              ? 'Updating…'
              : active
                ? 'Turn off manual grading only'
                : 'Turn on manual grading only'}
          </Button>
        )}
      </div>
      {displayedError && (
        <p role="alert" className="mt-2 text-xs font-semibold text-danger-ink">
          {displayedError}
        </p>
      )}
    </div>
  )
}
