import { useState } from 'react'
import { AlertTriangle, History } from 'lucide-react'
import { formatShortDateTime } from '../../lib/format'
import { gradingDraftText } from '../../lib/gradingDrafts'
import { Button } from '../ui/Button'
import type { StoredReviewDraft } from './useSubmissionReview'

/**
 * Says what happened to a review draft kept in this browser: put back after a reload, or set aside
 * because it no longer matches the work on screen. It sits in the review's normal flow, above the
 * work, so it never covers or pushes away the pinned grade bar.
 */
export function GradingDraftNotice({
  stored,
  studentName,
  criterionTitles,
  canRestore,
  onDiscardRestored,
  onHideRestored,
  onRestoreSetAside,
  onDiscardSetAside,
}: {
  stored: StoredReviewDraft
  studentName: string | null | undefined
  criterionTitles: Record<number, string>
  /** The review on screen has nothing unsaved, so a set-aside draft can replace it. */
  canRestore: boolean
  onDiscardRestored: () => void
  onHideRestored: () => void
  onRestoreSetAside: () => void
  onDiscardSetAside: () => void
}) {
  const [copied, setCopied] = useState<'copied' | 'failed' | null>(null)
  const savedAt = formatShortDateTime(new Date(stored.kind === 'restored' ? stored.savedAt : stored.draft.savedAt))
  if (stored.kind === 'restored') {
    return (
      <div role="status" data-grading-draft="restored" className="flex flex-wrap items-center gap-x-3 gap-y-1 rounded-2xl border border-info-line bg-info-soft px-3 py-2 text-sm text-info-ink">
        <History className="h-4 w-4 shrink-0" aria-hidden="true" />
        <p className="min-w-0 flex-1">
          <span className="font-semibold">Restored your unsaved review</span> from {savedAt}. Save to keep it.
        </p>
        <div className="-my-1 ml-auto flex w-full flex-wrap justify-end gap-1 sm:w-auto">
          <Button variant="quiet" size="sm" onClick={onDiscardRestored}>Discard draft</Button>
          <Button variant="quiet" size="sm" onClick={onHideRestored}>Hide</Button>
        </div>
      </div>
    )
  }
  const learner = studentName?.trim() || 'The student'
  const { draft, reason } = stored
  const message =
    reason === 'new_attempt'
      ? `${learner} submitted again since you started reviewing attempt ${draft.attemptNumber ?? 'before this one'}, so that unsaved review was set aside. This attempt starts a fresh review.`
      : reason === 'previous_attempt'
        ? `${learner} has submitted a newer attempt since you started this review, so it was set aside. Review the latest attempt instead.`
        : 'This submission changed after you started your review (the student edited it, or it was graded), so your unsaved review was set aside. Check the work below before you use it.'
  const text = gradingDraftText(draft, criterionTitles)
  async function copy() {
    try {
      await navigator.clipboard.writeText(text)
      setCopied('copied')
    } catch {
      setCopied('failed')
    }
  }
  return (
    <div role="status" data-grading-draft="set-aside" data-reason={reason} className="space-y-2 rounded-2xl border border-warning-line bg-warning-soft px-3 py-2 text-sm text-warning-ink">
      <div className="flex items-start gap-2">
        <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
        <p className="min-w-0 flex-1 [overflow-wrap:anywhere]">
          <span className="font-semibold">Review from {savedAt} set aside.</span> {message}
          {stored.superseded && ' Your new edits now replace it in this browser, so copy anything you still need before leaving.'}
        </p>
      </div>
      <details className="group">
        <summary className="inline-flex min-h-11 cursor-pointer items-center font-semibold lg:min-h-9">Show the set-aside review</summary>
        <pre className="mt-1 max-h-48 overflow-auto whitespace-pre-wrap rounded-xl border border-line bg-surface-raised p-2 font-sans text-sm text-ink [overflow-wrap:anywhere]">{text || 'Nothing was written.'}</pre>
      </details>
      <div className="flex flex-wrap items-center gap-1">
        {reason === 'changed' && canRestore && (
          <Button variant="secondary" size="sm" onClick={onRestoreSetAside}>Use my draft on this version</Button>
        )}
        {text && <Button variant="quiet" size="sm" onClick={() => void copy()}>{copied === 'copied' ? 'Copied' : 'Copy text'}</Button>}
        <Button variant="quiet" size="sm" onClick={onDiscardSetAside}>{stored.superseded ? 'Hide' : 'Delete draft'}</Button>
        {copied === 'failed' && <span role="alert">Copy didn&apos;t work here. Select the text above instead.</span>}
      </div>
    </div>
  )
}
