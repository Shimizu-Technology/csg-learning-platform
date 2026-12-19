import { useEffect, useId, useRef, useState } from 'react'
import { AlertTriangle, Check } from 'lucide-react'
import { useUnsavedChangesGuard } from '../../../components/shared/UnsavedChangesGuard'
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
 *
 * While a save is in flight the choice, the note and Cancel are disabled, so
 * nothing typed then is overwritten by the saved mark; a refused save keeps
 * the draft. An unsaved draft is registered with the app's leave guard, so
 * following a link, going back or changing the list's filter asks first.
 */
export function ReviewMarkEditor({ mark, learnerName, onSaved, onDraftChange, onSavingChange, beforeSave, busy = false }: {
  mark: ReviewMark
  learnerName: string
  onSaved: (mark: ReviewMark) => void
  /** Called when an unsaved draft opens or closes; `cancelled` is true only when discarded in place. */
  onDraftChange?: (open: boolean, cancelled?: boolean) => void
  /** Called while a mark save request is in flight. */
  onSavingChange?: (saving: boolean) => void
  /** Optional confirmation before saving a verdict; returning false keeps the draft open. */
  beforeSave?: (nextVerdict: ReviewVerdict) => Promise<boolean> | boolean
  /** The list is reconciling after this mark's save: the controls wait for it. */
  busy?: boolean
}) {
  const [draft, setDraft] = useState<ReviewVerdict | null>(null)
  const [note, setNote] = useState(mark.note ?? '')
  const [saving, setSaving] = useState(false)
  const [status, setStatus] = useState<{ text: string; error: boolean } | null>(null)
  const noteRef = useRef<HTMLTextAreaElement>(null)
  const onDraftChangeRef = useRef(onDraftChange)
  onDraftChangeRef.current = onDraftChange
  const onSavingChangeRef = useRef(onSavingChange)
  onSavingChangeRef.current = onSavingChange
  const hasDraftRef = useRef(false)
  hasDraftRef.current = draft !== null
  const noteId = useId()
  const hintId = useId()
  const shown = draft ?? mark.verdict
  const locked = saving || busy
  const dirty = draft !== null && (draft !== mark.verdict || note.trim() !== (mark.note ?? ''))
  const leave = useUnsavedChangesGuard({
    dirty,
    pathnameOnly: false,
    onDiscard: () => {
      if (hasDraftRef.current) {
        hasDraftRef.current = false
        onDraftChangeRef.current?.(false, false)
      }
      setDraft(null)
      setNote(mark.note ?? '')
    },
  })

  useEffect(() => () => {
    if (hasDraftRef.current) {
      hasDraftRef.current = false
      onDraftChangeRef.current?.(false, false)
    }
    onSavingChangeRef.current?.(false)
  }, [])

  function choose(verdict: ReviewVerdict) {
    if (locked) return
    if (draft === null) {
      setNote(mark.note ?? '')
      hasDraftRef.current = true
      onDraftChange?.(true)
    }
    setDraft(verdict)
    setStatus(null)
    // The note opens right below the choice; focusing it never scrolls.
    requestAnimationFrame(() => noteRef.current?.focus({ preventScroll: true }))
  }

  function cancel() {
    if (draft !== null) {
      hasDraftRef.current = false
      onDraftChange?.(false, true)
    }
    setDraft(null)
    setNote(mark.note ?? '')
    setStatus(null)
  }

  async function save() {
    if (!draft) return
    if (beforeSave) {
      const proceed = await beforeSave(draft)
      if (!proceed) return
    }
    setSaving(true)
    onSavingChangeRef.current?.(true)
    setStatus(null)
    let result: Awaited<ReturnType<typeof api.markStudyHelperReview>>
    try {
      result = await api.markStudyHelperReview(mark.id, { verdict: draft, note: note.trim() || null })
    } finally {
      setSaving(false)
      onSavingChangeRef.current?.(false)
    }
    if (result.data) {
      hasDraftRef.current = false
      setDraft(null)
      setNote(result.data.mark.note ?? '')
      setStatus({ text: 'Saved', error: false })
      onSaved(result.data.mark)
      onDraftChange?.(false, false)
    } else {
      setStatus({ text: result.error || "The mark couldn't be saved. Try again.", error: true })
    }
  }

  return (
    <div className="min-w-0" data-review-mark={mark.id}>
      {leave.dialog}
      <SegmentedControl label={`Mark for ${learnerName}`}>
        <SegmentButton selected={shown === 'fine'} onClick={() => choose('fine')} disabled={locked}>
          <Check className="h-4 w-4" aria-hidden="true" />
          Fine
        </SegmentButton>
        <SegmentButton selected={shown === 'problem'} onClick={() => choose('problem')} disabled={locked}>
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
            disabled={locked}
            aria-describedby={hintId}
            className="app-control w-full font-normal leading-6"
          />
          <p id={hintId} className="text-xs text-ink-muted tabular-nums">
            What went well or wrong, in a sentence or two. {note.length}/{NOTE_LIMIT}
          </p>
          <div className="flex flex-wrap gap-2">
            <Button onClick={() => void save()} disabled={locked}>{saving ? 'Saving…' : `Save as ${VERDICT_LABELS[draft].toLowerCase()}`}</Button>
            <Button variant="quiet" onClick={cancel} disabled={locked}>Cancel</Button>
          </div>
        </div>
      )}
      <p role="status" className={`mt-1 min-h-5 text-sm ${status?.error ? 'text-danger-ink' : 'text-ink-muted'}`}>{status?.text ?? ''}</p>
    </div>
  )
}
