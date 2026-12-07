import { Info } from 'lucide-react'
import type { ContentBlockSummary } from '../../types/api'

// The hint helper's place under an exercise. The server decides availability
// per block (study_helper_panel) and rechecks it on every helper request, so
// this only reflects it. A saved copy of the lesson can't authorize anything,
// so it shows no panel area.
export function StudyHelperPanelArea({ block, savedData }: { block: Pick<ContentBlockSummary, 'id' | 'body' | 'study_helper_panel'>; savedData: boolean }) {
  const state = savedData ? undefined : block.study_helper_panel
  if (!state) return null

  if (state === 'available') {
    return (
      <section aria-labelledby={`hint-helper-${block.id}`} data-study-helper-panel="available" className="rounded-2xl border border-line bg-surface-raised p-4">
        <h3 id={`hint-helper-${block.id}`} className="text-sm font-semibold text-ink">Hint helper</h3>
      </section>
    )
  }

  const hasStuckBoxes = /<details\b/i.test(block.body || '')
  return (
    <div data-study-helper-panel="unavailable" className="flex gap-3 rounded-2xl border border-line bg-surface-raised p-4 text-sm text-ink-secondary">
      <Info className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
      <div className="space-y-1">
        <p className="font-medium text-ink">The hint helper isn't available for this exercise.</p>
        {hasStuckBoxes && <p>Try the If you get stuck section in this exercise.</p>}
      </div>
    </div>
  )
}
