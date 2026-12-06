import { useEffect, useId, useRef, useState } from 'react'
import { CircleCheck, Flag } from 'lucide-react'
import { api } from '../../../lib/api'
import { Button } from '../../../components/ui/Button'
import type { StudyHelperSetting } from './studyHelperSetting'

/** How long the inline "Saved" stays up after the mark saves. */
const SAVED_VISIBLE_MS = 4000

/*
 * The platform owner's mark for a course's final project: the block the AI
 * study helper checks require to be No AI help. It saves on its own, right
 * away. The mark isn't part of the lesson draft, so toggling it never makes
 * the editor dirty, and saving the lesson never changes it. Marking a block
 * clears any other mark in the course. "Set to No AI help" is different: it
 * changes the block's setting in the lesson draft and saves the lesson, the
 * same as picking it in the select and pressing Save.
 */
export function FinalProjectMark({ blockId, marked, onMarked, studyHelperSetting, onSetNoAiHelp, setNoAiHelpDisabled = false, lessonDirty = false }: {
  blockId: number | null
  marked: boolean
  onMarked: (result: { id: number; marked: boolean; clearedIds: number[] }) => void
  studyHelperSetting?: StudyHelperSetting
  onSetNoAiHelp?: () => void
  setNoAiHelpDisabled?: boolean
  /** The lesson has unsaved edits, which the one-click save would also save. */
  lessonDirty?: boolean
}) {
  const id = useId()
  const [saving, setSaving] = useState(false)
  const [saved, setSaved] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const savedTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  useEffect(() => () => clearTimeout(savedTimer.current), [])

  const toggle = async (next: boolean) => {
    if (blockId === null) return
    setSaving(true)
    setSaved(false)
    clearTimeout(savedTimer.current)
    setError(null)
    const response = await api.setStudyHelperFinalProject(blockId, next)
    setSaving(false)
    if (!response.data || response.error) {
      setError(response.error || 'Couldn\'t update the final project mark. Try again.')
      return
    }
    onMarked({ id: response.data.content_block.id, marked: response.data.content_block.study_helper_final_project, clearedIds: response.data.cleared_block_ids })
    setSaved(true)
    savedTimer.current = setTimeout(() => setSaved(false), SAVED_VISIBLE_MS)
  }

  const noAiHelp = studyHelperSetting === 'no_ai_help'

  const hint = blockId === null
    ? 'Save the lesson before marking this block.'
    : marked
      ? `The hint helper checks treat this block as the course's final project. ${noAiHelp ? 'It is set to No AI help.' : 'Set it to No AI help.'}`
      : 'Mark the one block that is this course\'s final project. Marking it here clears any other mark in the course.'

  return (
    <div className="rounded-xl border border-line bg-surface-sunken/50 px-3 py-2.5" data-final-project-mark="">
      <div className="flex items-center justify-between gap-3">
        <label htmlFor={`${id}-final-project`} className="flex min-h-11 min-w-0 cursor-pointer items-center gap-3">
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
        <span aria-live="polite" className="inline-flex shrink-0 items-center gap-1.5 text-xs font-semibold text-ink-muted sm:text-[13px]">
          {saved && <><CircleCheck className="h-3.5 w-3.5" aria-hidden="true" />Saved</>}
        </span>
      </div>
      <p className="mt-1 text-xs text-ink-muted">{hint}</p>
      {marked && onSetNoAiHelp && (
        <div className="mt-2 flex flex-wrap items-center gap-x-3 gap-y-1">
          <Button variant="secondary" size="sm" onClick={onSetNoAiHelp} disabled={noAiHelp || setNoAiHelpDisabled || saving}>
            Set to No AI help and save
          </Button>
          {lessonDirty && !noAiHelp && <p className="text-xs text-ink-muted">This also saves your other unsaved changes in this lesson.</p>}
        </div>
      )}
      {error && <p role="alert" className="mt-1 text-xs text-danger-ink">{error}</p>}
    </div>
  )
}
