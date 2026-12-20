import { useEffect, useId, useRef, useState } from 'react'
import { CircleCheck, ClipboardCheck } from 'lucide-react'
import { api } from '../../../lib/api'
import { Button } from '../../../components/ui/Button'
import { RecordLink } from '../../../components/shared/RecordLink'
import type { components } from '../../../types/api.generated'

/** How long the inline "Saved" stays up after the mark saves. */
const SAVED_VISIBLE_MS = 4000

export type CourseReviewWorkBlockSummary = components['schemas']['CourseReviewWorkBlockSummary']

/*
 * Staff-set mark for the one piece of work a course's review covers (project
 * or check card). Saves on its own, right away, outside the lesson draft. If
 * another block in the curriculum is already marked, the server refuses with
 * 409 naming that block so staff can confirm moving the mark on purpose.
 */
export function CourseReviewWorkMark({
  blockId,
  marked,
  currentMarkedBlock,
  disabled = false,
  onMarked,
  onPendingChange,
}: {
  blockId: number | null
  marked: boolean
  currentMarkedBlock?: CourseReviewWorkBlockSummary | null
  disabled?: boolean
  onMarked: (result: { id: number; marked: boolean; clearedIds: number[] }) => void
  /** Told when a mark request starts and ends, so the editor can hold every other mark until it answers. */
  onPendingChange?: (pending: boolean) => void
}) {
  const id = useId()
  const [saving, setSaving] = useState(false)
  const [saved, setSaved] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [conflict, setConflict] = useState<{ message: string; currentBlock: CourseReviewWorkBlockSummary } | null>(null)
  const savedTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  useEffect(() => () => clearTimeout(savedTimer.current), [])

  const apply = async (next: boolean, move = false) => {
    if (blockId === null) return
    const replacing = move ? conflict?.currentBlock.id : undefined
    setSaving(true)
    onPendingChange?.(true)
    setSaved(false)
    clearTimeout(savedTimer.current)
    setError(null)
    if (move || !next) setConflict(null)

    const response = await api.setCourseReviewWork(blockId, next, { move, replaceBlockId: replacing })
    setSaving(false)
    onPendingChange?.(false)
    if (response.status === 409 && response.errorCurrentBlock) {
      setConflict({
        message: response.error || `"${response.errorCurrentBlock.title}" in "${response.errorCurrentBlock.lesson_title}" is already marked as this course's reviewed work.`,
        currentBlock: response.errorCurrentBlock,
      })
      return
    }
    if (!response.data || response.error) {
      setError(response.error || 'Couldn\'t update the course review mark. Try again.')
      return
    }
    setConflict(null)
    onMarked({
      id: response.data.content_block.id,
      marked: response.data.content_block.course_review_work,
      clearedIds: response.data.cleared_block_ids,
    })
    setSaved(true)
    savedTimer.current = setTimeout(() => setSaved(false), SAVED_VISIBLE_MS)
  }

  const otherMarked = !marked && currentMarkedBlock && currentMarkedBlock.id !== blockId ? currentMarkedBlock : null
  const hint = blockId === null
    ? 'Save the lesson before marking this block.'
    : marked
      ? 'Courses with a project or check-card review show their review promise on this block.'
      : otherMarked
        ? <>Currently marked: "{otherMarked.title}" in <MarkedLesson block={otherMarked} />. Marking this block will ask before moving it.</>
        : 'Mark the one exercise or code challenge this course\'s review covers.'

  return (
    <div className="rounded-xl border border-line bg-surface-sunken/50 px-3 py-2.5" data-course-review-work-mark="">
      <div className="flex items-center justify-between gap-3">
        <label htmlFor={`${id}-course-review-work`} className="flex min-h-11 min-w-0 cursor-pointer items-center gap-3">
          <input
            id={`${id}-course-review-work`}
            type="checkbox"
            checked={marked}
            disabled={blockId === null || saving || disabled}
            onChange={(event) => void apply(event.target.checked)}
            className="h-4 w-4 shrink-0 accent-action-primary"
          />
          <span className="flex min-w-0 items-center gap-1.5 text-sm font-semibold text-ink-secondary">
            <ClipboardCheck className="h-4 w-4 shrink-0" aria-hidden="true" />
            Course review work
          </span>
        </label>
        <span aria-live="polite" className="inline-flex shrink-0 items-center gap-1.5 text-xs font-semibold text-ink-muted sm:text-[13px]">
          {saved && <><CircleCheck className="h-3.5 w-3.5" aria-hidden="true" />Saved</>}
        </span>
      </div>
      <p className="mt-1 text-xs text-ink-muted [overflow-wrap:anywhere]">{hint}</p>
      {conflict && (
        <div role="alert" className="mt-2 space-y-2 rounded-xl border border-warning-line bg-warning-soft px-3 py-2.5 text-xs text-warning-ink">
          <p className="[overflow-wrap:anywhere]">{conflict.message}</p>
          <p className="[overflow-wrap:anywhere]">Open <MarkedLesson block={conflict.currentBlock} /></p>
          <div className="flex flex-wrap items-center gap-2">
            <Button variant="secondary" size="sm" disabled={saving || disabled} onClick={() => void apply(true, true)}>
              Move mark here
            </Button>
            <Button variant="quiet" size="sm" disabled={saving} onClick={() => setConflict(null)}>
              Cancel
            </Button>
          </div>
        </div>
      )}
      {error && <p role="alert" className="mt-1 text-xs text-danger-ink">{error}</p>}
    </div>
  )
}

function MarkedLesson({ block }: { block: CourseReviewWorkBlockSummary }) {
  return <RecordLink record={{ type: 'lesson', id: block.lesson_id }}>"{block.lesson_title}"</RecordLink>
}
