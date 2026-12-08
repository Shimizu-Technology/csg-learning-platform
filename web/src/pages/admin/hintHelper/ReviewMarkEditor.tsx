import { useId, useRef, useState } from 'react'
import { AlertTriangle, Check } from 'lucide-react'
import { Button } from '../../../components/ui/Button'
import { SegmentButton, SegmentedControl } from '../../../components/ui/Choice'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'

export type ReviewMark = components['schemas']['StudyHelperReviewMark']
export type ReviewVerdict = components['schemas']['StudyHelperReviewVerdict']

export const NOTE_LIMIT = 500

export const VERDICT_LABELS: Record<ReviewVerdict, string> = { fine: 'Fine', problem: 'Problem' }

/**
 * Fine or Problem, with a short note, for one sampled conversation. Choosing
 * a verdict opens the note and Save below the choice, in place; nothing
 * scrolls the page. The status line under it keeps its height whether or not
 * it says anything, so "Saved" never moves the layout (UI-07).
 */
export function ReviewMarkEditor({ mark, learnerName, onSaved }: { mark: ReviewMark; learnerName: string; onSaved: (mark: ReviewMark) => void }) {
  const [draft, setDraft] = useState<ReviewVerdict | null>(null)
  const [note, setNote] = useState(mark.note ?? '')
  const [saving, setSaving] = useState(false)
  const [status, setStatus] = useState<{ text: string; error: boolean } | null>(null)
  const noteRef = useRef<HTMLTextAreaElement>(null)
  const noteId = useId()
  const hintId = useId()
  const shown = draft ?? mark.verdict

  function choose(verdict: ReviewVerdict) {
    if (draft === null) setNote(mark.note ?? '')
    setDraft(verdict)
    setStatus(null)
    // The note opens right below the choice; focusing it never scrolls.
    requestAnimationFrame(() => noteRef.current?.focus({ preventScroll: true }))
  }

  function cancel() {
    setDraft(null)
    setNote(mark.note ?? '')
    setStatus(null)
  }

  async function save() {
    if (!draft) return
    setSaving(true)
    setStatus(null)
    const result = await api.markStudyHelperReview(mark.id, { verdict: draft, note: note.trim() || null })
    setSaving(false)
    if (result.data) {
      onSaved(result.data.mark)
      setDraft(null)
      setNote(result.data.mark.note ?? '')
      setStatus({ text: 'Saved', error: false })
    } else {
      setStatus({ text: result.error || "The mark couldn't be saved. Try again.", error: true })
    }
  }

  return (
    <div className="min-w-0" data-review-mark={mark.id}>
      <SegmentedControl label={`Mark for ${learnerName}`}>
        <SegmentButton selected={shown === 'fine'} onClick={() => choose('fine')}>
          <Check className="h-4 w-4" aria-hidden="true" />
          Fine
        </SegmentButton>
        <SegmentButton selected={shown === 'problem'} onClick={() => choose('problem')}>
          <AlertTriangle className="h-4 w-4" aria-hidden="true" />
          Problem
        </SegmentButton>
      </SegmentedControl>
      {draft === null && mark.note && (
        <p className="mt-2 whitespace-pre-wrap text-sm text-ink [overflow-wrap:anywhere]">{mark.note}</p>
      )}
      {draft !== null && (
        <div className="mt-3 space-y-2">
          <label htmlFor={noteId} className="block text-sm font-semibold text-ink">Note (optional)</label>
          <textarea
            ref={noteRef}
            id={noteId}
            value={note}
            onChange={(event) => setNote(event.target.value)}
            rows={3}
            maxLength={NOTE_LIMIT}
            aria-describedby={hintId}
            className="app-control w-full font-normal leading-6"
          />
          <p id={hintId} className="text-xs text-ink-muted tabular-nums">
            What went well or wrong, in a sentence or two. {note.length}/{NOTE_LIMIT}
          </p>
          <div className="flex flex-wrap gap-2">
            <Button onClick={() => void save()} disabled={saving}>{saving ? 'Saving…' : `Save as ${VERDICT_LABELS[draft].toLowerCase()}`}</Button>
            <Button variant="quiet" onClick={cancel} disabled={saving}>Cancel</Button>
          </div>
        </div>
      )}
      <p role="status" className={`mt-1 min-h-5 text-sm ${status?.error ? 'text-danger-ink' : 'text-ink-muted'}`}>{status?.text ?? ''}</p>
    </div>
  )
}
