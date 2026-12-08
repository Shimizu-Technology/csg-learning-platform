import { useState } from 'react'
import { ChevronDown, FileCode2, X } from 'lucide-react'
import { formatTime } from '../../lib/format'
import type { HintCard } from '../../lib/hintCard'
import { Button } from '../ui/Button'

/** The card's one-line summary, as the spec words it. */
export function hintCardSummary(card: HintCard) {
  const files = `${card.files.length} ${card.files.length === 1 ? 'file' : 'files'}`
  if (!card.run) return `Your code from Hafa Code · ${files} · Not run yet in this session`
  const when = card.run.at ? `last run ${formatTime(card.run.at, '')}` : 'last run'
  const result = card.run.status === 'ok' ? 'ran with no errors' : card.run.error ?? 'ended with an error'
  return `Your code from Hafa Code · ${files} · ${when}: ${result}`
}

// The code and last run Get a hint brought from Hafa Code, above the message
// box. Opening it shows exactly what Send will attach. Anyone can make a link
// that carries code, so the card is plain text like a paste: React text nodes
// only, never HTML or markdown.
export function HintCodeCard({ blockId, card, disabled, onRemove }: { blockId: number; card: HintCard; disabled?: boolean; onRemove: () => void }) {
  const [open, setOpen] = useState(false)
  const regionId = `hint-helper-card-${blockId}`
  return (
    <div data-hint-card className="mb-3 min-w-0 rounded-xl border border-line bg-surface-sunken p-3 text-sm">
      <div className="flex min-w-0 gap-2">
        <FileCode2 className="mt-0.5 h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
        <div className="min-w-0 flex-1 space-y-1">
          <p data-hint-card-summary className="break-words text-ink [overflow-wrap:anywhere]">{hintCardSummary(card)}</p>
          {card.changedSinceRun && <p data-hint-card-changed className="text-ink-secondary">You changed the code after that run.</p>}
          <p className="text-xs leading-5 text-ink-muted">Sent with your next message.</p>
        </div>
      </div>
      <div className="mt-2 flex flex-wrap items-center justify-between gap-2">
        <Button variant="quiet" aria-expanded={open} aria-controls={regionId} onClick={() => setOpen((value) => !value)}>
          <ChevronDown className={`h-4 w-4 ${open ? 'rotate-180' : ''}`} aria-hidden="true" />{open ? 'Hide code' : 'Show code'}
        </Button>
        <Button variant="quiet" onClick={onRemove} disabled={disabled}>
          <X className="h-4 w-4" aria-hidden="true" />Remove
        </Button>
      </div>
      <div id={regionId} hidden={!open}>
        {open && (
          <div className="mt-2 space-y-3">
            <p className="text-xs leading-5 text-ink-muted">Attached code from a link. Check that it's yours before you send.</p>
            {card.files.map((file) => (
              <section key={file.path} className="min-w-0" aria-label={file.path}>
                <p className="break-all font-mono text-xs text-ink-secondary">{file.path}</p>
                <pre className="mt-1 max-h-64 overflow-auto rounded-lg border border-line bg-surface p-2 font-mono text-xs leading-5 text-ink">{file.content}</pre>
              </section>
            ))}
            {card.omitted.length > 0 && (
              <p className="break-words text-xs leading-5 text-ink-muted [overflow-wrap:anywhere]">Left out to stay under the size limit: {card.omitted.join(', ')}</p>
            )}
            {card.run && (
              <section className="min-w-0" aria-label="Last run output">
                <p className="text-xs text-ink-secondary">Last run output{card.run.outputTrimmed ? ' (the end only)' : ''}</p>
                <pre className="mt-1 max-h-64 overflow-auto rounded-lg border border-line bg-surface p-2 font-mono text-xs leading-5 text-ink">{card.run.output}</pre>
              </section>
            )}
          </div>
        )}
      </div>
    </div>
  )
}
