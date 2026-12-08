import { useCallback, useEffect, useState } from 'react'
import { RotateCcw } from 'lucide-react'
import { RecordLink } from '../../../components/shared/RecordLink'
import { Badge } from '../../../components/ui/Badge'
import { Button } from '../../../components/ui/Button'
import { api } from '../../../lib/api'
import { formatShortDateTime } from '../../../lib/format'
import type { components } from '../../../types/api.generated'

type Ladder = components['schemas']['StudyHelperLadder']

export const STEP_LABELS = ['Ask', 'Small hint', 'Bigger hint', 'Tiny example', 'Hand-off'] as const

/**
 * Where a learner is on the hint helper's steps for each exercise in this
 * cohort, and a reset that gives them a fresh start on one exercise: every
 * conversation there goes back to the first step and the tiny examples are
 * available again. Shows nothing when the learner hasn't used the helper, or
 * the viewer can't see it. Counts and steps only, never what was said.
 */
export function HintLadders({ cohortId, studentId }: { cohortId: number; studentId: number }) {
  const [ladders, setLadders] = useState<Ladder[]>([])
  const [confirming, setConfirming] = useState<number | null>(null)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState<{ blockId: number; message: string } | null>(null)

  const load = useCallback(async () => {
    const result = await api.getStudyHelperLadders(cohortId, studentId)
    setLadders(result.data?.ladders ?? [])
  }, [cohortId, studentId])

  useEffect(() => { void load() }, [load])

  if (!ladders.length) return null

  async function reset(ladder: Ladder) {
    setSaving(true)
    setError(null)
    const result = await api.resetStudyHelperLadder({ cohort_id: cohortId, user_id: studentId, content_block_id: ladder.content_block_id })
    setSaving(false)
    const updated = result.data?.ladder
    if (!updated) return setError({ blockId: ladder.content_block_id, message: result.error || "The reset wasn't saved. Try again." })
    setLadders((list) => list.map((item) => (item.content_block_id === updated.content_block_id ? updated : item)))
    setConfirming(null)
  }

  return (
    <section className="app-surface overflow-hidden" aria-labelledby="hint-ladders-heading">
      <div className="border-b border-line px-5 py-4 sm:px-6">
        <h2 id="hint-ladders-heading" className="text-lg font-bold text-ink">Hint helper</h2>
        <p className="mt-1 text-sm text-ink-muted">
          The hint step each exercise is on and the tiny examples used. A reset starts the hints over on that exercise.
        </p>
      </div>
      <ul className="divide-y divide-line">
        {ladders.map((ladder) => {
          const label = `${ladder.exercise_title} (${ladder.lesson_title})`
          return (
            <li key={ladder.content_block_id} className="px-5 py-4 sm:px-6">
              <div className="flex flex-wrap items-start justify-between gap-3">
                <div className="min-w-0">
                  <p className="font-semibold text-ink [overflow-wrap:anywhere]">{ladder.exercise_title}</p>
                  <p className="text-sm text-ink-muted [overflow-wrap:anywhere]">
                    <RecordLink record={{ type: 'lesson', id: ladder.lesson_id, cohortId, anchor: `block-${ladder.content_block_id}` }} touchTarget>
                      {ladder.lesson_title}
                    </RecordLink>
                  </p>
                  <div className="mt-2 flex flex-wrap items-center gap-2">
                    <Badge tone={ladder.ladder_step === 4 ? 'warning' : 'neutral'}>Step: {STEP_LABELS[ladder.ladder_step]}</Badge>
                    <Badge>Examples used: {ladder.examples_used} of {ladder.example_budget}</Badge>
                  </div>
                  <p className="mt-2 text-xs text-ink-muted">
                    {ladder.thread_count} {ladder.thread_count === 1 ? 'conversation' : 'conversations'}
                    {ladder.last_message_at && <> · last {formatShortDateTime(ladder.last_message_at)}</>}
                    {ladder.ladder_reset_at && <> · reset {formatShortDateTime(ladder.ladder_reset_at)}</>}
                  </p>
                </div>
                {confirming !== ladder.content_block_id && (
                  <Button
                    variant="secondary"
                    size="sm"
                    onClick={() => {
                      setConfirming(ladder.content_block_id)
                      setError(null)
                    }}
                    aria-label={`Reset hints for ${label}`}
                  >
                    <RotateCcw className="h-4 w-4" aria-hidden="true" />Reset hints
                  </Button>
                )}
              </div>
              {confirming === ladder.content_block_id && (
                <div className="mt-3 rounded-xl border border-line bg-surface-sunken p-3">
                  <p className="text-sm text-ink-secondary">
                    Start the hints over on this exercise? Every conversation goes back to the first step, and both tiny examples are available again.
                  </p>
                  {error?.blockId === ladder.content_block_id && <p role="alert" className="mt-2 text-sm text-danger-ink">{error.message}</p>}
                  <div className="mt-3 flex flex-wrap gap-2">
                    <Button size="sm" onClick={() => void reset(ladder)} disabled={saving}>{saving ? 'Resetting…' : 'Reset hints'}</Button>
                    <Button variant="quiet" size="sm" onClick={() => setConfirming(null)} disabled={saving}>Cancel</Button>
                  </div>
                </div>
              )}
            </li>
          )
        })}
      </ul>
    </section>
  )
}
