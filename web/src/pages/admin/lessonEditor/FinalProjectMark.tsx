import { useId, useState } from 'react'
import { Flag } from 'lucide-react'
import { api } from '../../../lib/api'

/*
 * The platform owner's mark for a course's final project: the block the AI
 * study helper checks require to be No AI help. It saves on its own, right
 * away. The mark isn't part of the lesson draft, so toggling it never makes
 * the editor dirty, and saving the lesson never changes it. Marking a block
 * clears any other mark in the course.
 */
export function FinalProjectMark({ blockId, marked, onMarked }: {
  blockId: number | null
  marked: boolean
  onMarked: (result: { id: number; marked: boolean; clearedIds: number[] }) => void
}) {
  const id = useId()
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const toggle = async (next: boolean) => {
    if (blockId === null) return
    setSaving(true)
    setError(null)
    const response = await api.setStudyHelperFinalProject(blockId, next)
    setSaving(false)
    if (!response.data || response.error) {
      setError(response.error || 'Couldn\'t update the final project mark. Try again.')
      return
    }
    onMarked({ id: response.data.content_block.id, marked: response.data.content_block.study_helper_final_project, clearedIds: response.data.cleared_block_ids })
  }

  const hint = blockId === null
    ? 'Save the lesson before marking this block.'
    : marked
      ? 'The hint helper checks treat this block as the course\'s final project. Set it to No AI help.'
      : 'Mark the one block that is this course\'s final project. Marking it here clears any other mark in the course.'

  return (
    <div className="rounded-xl border border-line bg-surface-sunken/50 px-3 py-2.5" data-final-project-mark="">
      <label htmlFor={`${id}-final-project`} className="flex min-h-11 cursor-pointer items-center gap-3">
        <input
          id={`${id}-final-project`}
          type="checkbox"
          checked={marked}
          disabled={blockId === null || saving}
          onChange={(event) => void toggle(event.target.checked)}
          className="h-4 w-4 shrink-0 accent-action-primary"
        />
        <span className="flex min-w-0 items-center gap-1.5 text-sm font-semibold text-ink-secondary">
          <Flag className="h-4 w-4 shrink-0" aria-hidden="true" />
          Course final project
        </span>
      </label>
      <p className="mt-1 text-xs text-ink-muted">{hint}</p>
      {error && <p role="alert" className="mt-1 text-xs text-danger-ink">{error}</p>}
    </div>
  )
}
