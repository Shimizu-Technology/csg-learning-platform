import { Info } from 'lucide-react'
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

// The hint helper's place under an exercise. The server decides availability
// per block (study_helper_panel) and rechecks it on every helper request, so
// this only reflects it. A saved copy of the lesson can't authorize anything,
// so it shows no panel area.
export function StudyHelperPanelArea({ block, savedData, className = '' }: { block: Pick<ContentBlockSummary, 'id' | 'body' | 'study_helper_panel'>; savedData: boolean; className?: string }) {
  const state = savedData ? undefined : block.study_helper_panel
  if (!state) return null

  if (state === 'available') {
    return (
      <section aria-labelledby={`hint-helper-${block.id}`} data-study-helper-panel="available" className={`rounded-2xl border border-line bg-surface-raised p-4 ${className}`}>
        <h3 id={`hint-helper-${block.id}`} className="text-sm font-semibold text-ink">Hint helper</h3>
      </section>
    )
  }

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
