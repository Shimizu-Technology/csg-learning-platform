import { useCallback, useState } from 'react'
import { Info } from 'lucide-react'
import { StudyHelperPanel, type HelpPlacement } from './StudyHelperPanel'
import type { ContentBlockSummary } from '../../types/api'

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

/**
 * How the learner reached this exercise from Get a hint in Hafa Code
 * (LessonView reads it from the address on arrival):
 * - attached: Hafa Code's code and last run, still undecoded, held in page
 *   memory only. It leaves the page only in the turn sent at Send (the
 *   code card is p1.27);
 * - paste: the code didn't come along (too large, or no fragment);
 * - signin: the learner signed in on the way, which drops the code;
 * - unavailable: the helper isn't available here now, so the code was
 *   discarded unsent.
 */
export type HintArrival = { kind: 'attached'; payload: string } | { kind: 'paste' } | { kind: 'signin' } | { kind: 'unavailable' }

// The hint helper's place under an exercise. The server decides availability
// per block (study_helper_panel) and rechecks it on every helper request, so
// this only reflects it. A saved copy of the lesson can't authorize anything,
// so it shows no panel area.
export function StudyHelperPanelArea({ block, cohortId, savedData, helpAt, arrival, onArrivalClosed, className = '' }: { block: Pick<ContentBlockSummary, 'id' | 'body' | 'study_helper_panel'>; cohortId?: number | null; savedData: boolean; helpAt: HelpPlacement; arrival?: HintArrival; onArrivalClosed?: (blockId: number) => void; className?: string }) {
  // The server can close the helper after the page loaded (a send or the
  // panel read answers unavailable); the panel then shows the closed state,
  // and anything Hafa Code attached is dropped unsent.
  const [closed, setClosed] = useState(false)
  const close = useCallback(() => {
    setClosed(true)
    onArrivalClosed?.(block.id)
  }, [onArrivalClosed, block.id])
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
        <StudyHelperPanel blockId={block.id} cohortId={cohortId} helpAt={helpAt} onUnavailable={close} arrivalNote={arrival?.kind === 'signin' && (
          <p data-hint-arrival="signin" className="mb-3 flex gap-2 rounded-xl border border-line bg-surface-sunken p-3 text-sm text-ink-secondary">
            <Info className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
            <span className="min-w-0 break-words">Your code from Hafa Code wasn't attached because you signed in. Go back to Hafa Code and tap Get a hint again, or paste it below.</span>
          </p>
        )} />
      </section>
    )
  }
  if (state === 'available') return null

  return (
    <div data-study-helper-panel="unavailable" className={`flex gap-3 rounded-2xl border border-line bg-surface-raised p-4 text-sm text-ink-secondary ${className}`}>
      <Info className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
      <div className="space-y-1">
        <p className="font-medium text-ink">The hint helper isn't available for this exercise.</p>
        {hasStuckSection(block.body) && <p>Try the If you get stuck section in this exercise.</p>}
      </div>
    </div>
  )
}
