import type { ReactNode } from 'react'
import { LESSON_TITLE_SEPARATOR } from '../../lib/lessonTitle'

export interface LessonTitleProps {
  id: number | string | null | undefined
  /** Optional title prop; falls back to children when omitted. */
  title?: ReactNode
  children?: ReactNode
  /** Optional custom rendering for the lesson number (e.g., search highlighting). */
  renderNumber?: (idText: string) => ReactNode
  /** Styling for the muted number + middle dot prefix. */
  numberClassName?: string
  className?: string
}

/**
 * Renders a lesson as "218 · Create the Organizer React Client":
 * a muted tabular number, a middle dot, then the title.
 */
export function LessonTitle({
  id,
  title,
  children,
  renderNumber,
  numberClassName = 'font-normal tabular-nums text-ink-muted',
  className,
}: LessonTitleProps) {
  const label = title !== undefined ? title : children
  const idText = id == null ? '' : String(id).trim()
  if (!idText) {
    return className ? <span className={className}>{label}</span> : <>{label}</>
  }
  const content = (
    <>
      <span className={numberClassName}>
        {renderNumber ? renderNumber(idText) : idText}
        <span aria-hidden="true">{LESSON_TITLE_SEPARATOR.trimEnd()}</span>
        {' '}
      </span>
      {label}
    </>
  )
  return className ? <span className={className}>{content}</span> : content
}
