import { useCallback, useEffect, useRef, useState } from 'react'
import { Info } from 'lucide-react'
import { StudyHelperPanel, type HelpPlacement, type UnavailableAsk } from './StudyHelperPanel'
import { StudyHelperAskLeon, StudyHelperCourseQuestionAsk } from './StudyHelperAskLeon'
import type { ContentBlockSummary } from '../../types/api'
import type { HintArrival } from '../../lib/hintHandoff'
import { prefersReducedMotion } from '../../lib/motion'
import { keepFieldAboveKeyboard } from '../../lib/revealAboveKeyboard'
import { PHONE_LAYOUT_QUERY } from '../../lib/useHelperEngagement'

// An exercise's own If you get stuck section, as course pages write it: a
// heading ("## If you get stuck", "### Common errors and if you get stuck"),
// a bold lead ("**If you get stuck:**", Python Fundamentals), or the same as
// HTML. Not a passing mention ("use the prompt in If you get stuck"), and not
// any collapsed box: Warm-up, More practice and Stuck? boxes aren't one.
const STUCK_SECTION_PATTERNS = [
  /^ {0,3}#{1,6}[ \t]+(?:[^\n]*\s)?if you get stuck\b/im,
  /^[ \t]*(?:[-*+][ \t]+)?(?:\*\*|__)[ \t]*if you get stuck\b/im,
  /<(h[1-6]|strong|b|summary)\b[^>]*>\s*(?:[^<]*\s)?if you get stuck\b/i,
]

function hasStuckSection(body: string | null | undefined) {
  return STUCK_SECTION_PATTERNS.some((pattern) => pattern.test(body || ''))
}

export type { HintArrival }

// The hint helper's place under an exercise. The server decides availability
// per block (study_helper_panel) and rechecks it on every helper request, so
// this only reflects it. A saved copy of the lesson can't authorize anything,
// so it shows no panel area.
export function StudyHelperPanelArea({ block, cohortId, savedData, helpAt, arrival, requestedThreadId, onArrivalClosed, className = '' }: { block: Pick<ContentBlockSummary, 'id' | 'body' | 'study_helper_panel'>; cohortId?: number | null; savedData: boolean; helpAt: HelpPlacement; arrival?: HintArrival; requestedThreadId?: number | null; onArrivalClosed?: (blockId: number) => void; className?: string }) {
  // The server can close the helper after the page loaded (a send or the
  // panel read answers unavailable); the panel then shows the closed state,
  // and anything Hafa Code attached is dropped unsent. While the course's
  // support goes to the Support queue, Ask Leon stays, prominent.
  const [closed, setClosed] = useState(false)
  const [ask, setAsk] = useState<UnavailableAsk | null>(null)
  const stopKeepInView = useRef<(() => void) | null>(null)
  const endKeepInView = useCallback(() => {
    stopKeepInView.current?.()
    stopKeepInView.current = null
  }, [])
  useEffect(() => endKeepInView, [endKeepInView])
  const keepInView = useCallback((box: HTMLTextAreaElement) => {
    endKeepInView()
    const behavior = prefersReducedMotion() ? 'auto' : 'smooth'
    const group = box.closest<HTMLElement>('[data-study-helper-field]')
    if (group && window.matchMedia?.(PHONE_LAYOUT_QUERY).matches) {
      stopKeepInView.current = keepFieldAboveKeyboard(box, group, box.form?.querySelector<HTMLElement>('button[type="submit"]') ?? null, behavior)
      return
    }
    const timer = window.setTimeout(() => box.scrollIntoView?.({ block: 'center', behavior }), 300)
    stopKeepInView.current = () => window.clearTimeout(timer)
  }, [endKeepInView])
  const close = useCallback((next: UnavailableAsk | null) => {
    setClosed(true)
    setAsk(next)
    onArrivalClosed?.(block.id)
  }, [onArrivalClosed, block.id])
  // Removing Hafa Code's code card drops the arrival, and with it the code.
  const removeAttachment = useCallback(() => onArrivalClosed?.(block.id), [onArrivalClosed, block.id])
  // No server state (a saved copy, or a refresh that dropped the helper)
  // shows nothing, even after the panel closed itself. A Get a hint arrival
  // on a block with no helper state still says the helper isn't available.
  const state = savedData ? undefined
    : !block.study_helper_panel ? (arrival?.kind === 'unavailable' ? 'unavailable' : undefined)
    : closed ? 'unavailable' : block.study_helper_panel
  if (!state) return null

  if (state === 'available' && cohortId) {
    return (
      <section aria-labelledby={`hint-helper-${block.id}`} data-study-helper-panel="available" className={`min-w-0 rounded-2xl border border-line bg-surface-raised p-4 ${className}`}>
        <StudyHelperPanel blockId={block.id} cohortId={cohortId} helpAt={helpAt} onUnavailable={close} arrival={arrival} requestedThreadId={requestedThreadId} onAttachmentRemoved={removeAttachment} />
      </section>
    )
  }
  if (state === 'available') return null

  return (
    <div data-study-helper-panel="unavailable" className={`flex gap-3 rounded-2xl border border-line bg-surface-raised p-4 text-sm text-ink-secondary ${className}`}>
      <Info className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
      <div className="min-w-0 flex-1 space-y-1">
        <p className="font-medium text-ink">The hint helper isn't available for this exercise.</p>
        {hasStuckSection(block.body) && <p>Try the If you get stuck section in this exercise.</p>}
        {closed && ask && cohortId && (
          ask.route === 'help_request' ? (
            <StudyHelperAskLeon
              cohortId={cohortId}
              blockId={block.id}
              threadId={ask.threadId}
              exerciseLabel={ask.exerciseLabel}
              openRequestId={ask.openRequestId}
              instructorName={ask.instructorName}
              prominent
              onSent={(data) => setAsk((current) => current && current.route === 'help_request' ? { ...current, openRequestId: data.help_request.id } : current)}
              onFieldFocus={keepInView}
              onFieldBlur={endKeepInView}
            />
          ) : (
            <StudyHelperCourseQuestionAsk
              cohortId={cohortId}
              threadId={ask.threadId}
              exerciseLabel={ask.exerciseLabel}
              exercisePath={ask.exercisePath}
              supportInstructorId={ask.supportInstructorId}
              instructorName={ask.instructorName}
              prominent
            />
          )
        )}
      </div>
    </div>
  )
}
