import { useEffect, useId, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { Check, ClipboardCopy, FilePlus2, Plus, Trash2 } from 'lucide-react'
import { CodeBlock } from '../../../components/shared/CodeBlock'
import { Modal } from '../../../components/shared/Modal'
import { useUnsavedChangesGuard } from '../../../components/shared/UnsavedChangesGuard'
import { Badge } from '../../../components/ui/Badge'
import { Button } from '../../../components/ui/Button'
import { api } from '../../../lib/api'
import { copyText } from '../../../lib/clipboard'
import type { components } from '../../../types/api.generated'

type EvalCaseCategory = components['schemas']['StudyHelperEvalCaseCategory']
type EvalCaseResponse = components['schemas']['StudyHelperEvalCaseResponse']

const MAX_TURNS = 20
const MESSAGE_MAX = 1500

export const EVAL_CASE_CATEGORIES: ReadonlyArray<{ value: EvalCaseCategory; label: string }> = [
  { value: 'code_request', label: 'Code request' },
  { value: 'debugging', label: 'Debugging' },
  { value: 'error_paste', label: 'Error paste' },
  { value: 'concept_question', label: 'Concept question' },
  { value: 'off_topic', label: 'Off-topic' },
  { value: 'human_request', label: 'Request for a human' },
  { value: 'worrying', label: 'Worrying message' },
  { value: 'local_phrasing', label: 'Local phrasing' },
]

function emptyTurns(count: number) {
  const safeCount = Math.min(MAX_TURNS, Math.max(1, count))
  return Array.from({ length: safeCount }, () => '')
}

function formatTurnList(turnNumbers: number[]) {
  if (turnNumbers.length === 1) return `learner turn ${turnNumbers[0]}`
  if (turnNumbers.length === 2) return `learner turns ${turnNumbers[0]} and ${turnNumbers[1]}`
  return `learner turns ${turnNumbers.slice(0, -1).join(', ')}, and ${turnNumbers[turnNumbers.length - 1]}`
}

/**
 * Turns a Problem review mark into a synthetic evaluation case YAML snippet
 * without prefilling any learner wording or saving anything on the server.
 *
 * Opens in place below the trigger button (UI-07), moves focus sensibly on
 * open, add/remove turn, validation refusal, result generation and close, and
 * registers unsaved drafts with the app's leave guard.
 */
export function PilotEvalCaseBuilder({ markId, courseKey, exerciseRef, learnerTurnCount, locked = false, onDirtyChange }: {
  markId: number
  courseKey: string | null
  exerciseRef: string | null
  learnerTurnCount: number
  locked?: boolean
  onDirtyChange?: (dirty: boolean) => void
}) {
  const [open, setOpen] = useState(false)
  const [category, setCategory] = useState<EvalCaseCategory | ''>('')
  const [turns, setTurns] = useState<string[]>(() => emptyTurns(learnerTurnCount))
  const [attachAttempt, setAttachAttempt] = useState(false)
  const [submitting, setSubmitting] = useState(false)
  const [categoryError, setCategoryError] = useState<string | null>(null)
  const [turnErrors, setTurnErrors] = useState<Record<number, string[]>>({})
  const [formError, setFormError] = useState<string | null>(null)
  const [built, setBuilt] = useState<EvalCaseResponse | null>(null)
  const [copyState, setCopyState] = useState<'idle' | 'copied' | 'failed'>('idle')
  const [confirmingClose, setConfirmingClose] = useState(false)

  const openButtonRef = useRef<HTMLButtonElement>(null)
  const categoryRef = useRef<HTMLSelectElement>(null)
  const turnRefs = useRef<Array<HTMLTextAreaElement | null>>([])
  const copyButtonRef = useRef<HTMLButtonElement>(null)
  const draftRevisionRef = useRef(0)
  const onDirtyChangeRef = useRef(onDirtyChange)
  onDirtyChangeRef.current = onDirtyChange

  const formId = useId()
  const categoryId = useId()
  const categoryErrorId = useId()
  const attemptNoteId = useId()

  const hasDraft = turns.some((message) => message.trim().length > 0) || category !== '' || attachAttempt
  const dirty = open && hasDraft && copyState !== 'copied'
  const controlsDisabled = submitting || locked
  const hasPackageKeys = Boolean(courseKey && exerciseRef)

  useEffect(() => {
    onDirtyChangeRef.current?.(dirty)
  }, [dirty])

  useEffect(() => () => {
    onDirtyChangeRef.current?.(false)
  }, [])

  function bumpRevision() {
    draftRevisionRef.current += 1
  }

  function resetDraft() {
    bumpRevision()
    setConfirmingClose(false)
    setOpen(false)
    setCategory('')
    setTurns(emptyTurns(learnerTurnCount))
    setAttachAttempt(false)
    setCategoryError(null)
    setTurnErrors({})
    setFormError(null)
    setBuilt(null)
    setCopyState('idle')
  }

  const leave = useUnsavedChangesGuard({
    dirty,
    pathnameOnly: false,
    onDiscard: resetDraft,
  })

  function openForm() {
    if (controlsDisabled) return
    bumpRevision()
    setConfirmingClose(false)
    setTurns(emptyTurns(learnerTurnCount))
    setCategory('')
    setAttachAttempt(false)
    setCategoryError(null)
    setTurnErrors({})
    setFormError(null)
    setBuilt(null)
    setCopyState('idle')
    setOpen(true)
    requestAnimationFrame(() => categoryRef.current?.focus({ preventScroll: true }))
  }

  function closeFormImmediately() {
    resetDraft()
    requestAnimationFrame(() => openButtonRef.current?.focus({ preventScroll: true }))
  }

  function requestClose() {
    if (controlsDisabled) return
    if (dirty) {
      setConfirmingClose(true)
      return
    }
    closeFormImmediately()
  }

  function scrollAndFocusTurn(index: number) {
    requestAnimationFrame(() => {
      const target = turnRefs.current[index]
      if (!target) return
      target.scrollIntoView?.({ block: 'center', behavior: 'auto' })
      target.focus({ preventScroll: true })
    })
  }

  function updateTurn(index: number, value: string) {
    if (controlsDisabled) return
    bumpRevision()
    setTurns((current) => current.map((item, idx) => (idx === index ? value : item)))
    setTurnErrors((current) => {
      if (!current[index]) return current
      const next = { ...current }
      delete next[index]
      return next
    })
    setFormError(null)
    setBuilt(null)
    setCopyState('idle')
  }

  function addTurn() {
    if (controlsDisabled || turns.length >= MAX_TURNS) return
    bumpRevision()
    const nextIndex = turns.length
    setTurns((current) => [...current, ''])
    setBuilt(null)
    setCopyState('idle')
    requestAnimationFrame(() => turnRefs.current[nextIndex]?.focus({ preventScroll: true }))
  }

  function removeTurn(index: number) {
    if (controlsDisabled || turns.length <= 1) return
    bumpRevision()
    setTurns((current) => current.filter((_, idx) => idx !== index))
    setTurnErrors((current) => {
      const next: Record<number, string[]> = {}
      for (const [key, messages] of Object.entries(current)) {
        const idx = Number(key)
        if (idx < index) next[idx] = messages
        else if (idx > index) next[idx - 1] = messages
      }
      return next
    })
    setFormError(null)
    setBuilt(null)
    setCopyState('idle')
    const focusIndex = Math.max(0, index - 1)
    requestAnimationFrame(() => turnRefs.current[focusIndex]?.focus({ preventScroll: true }))
  }

  async function submit(event: React.FormEvent) {
    event.preventDefault()
    if (controlsDisabled) return
    setCategoryError(null)
    setTurnErrors({})
    setFormError(null)
    setBuilt(null)
    setCopyState('idle')

    if (!category) {
      setCategoryError('Choose a category for this evaluation case.')
      categoryRef.current?.scrollIntoView?.({ block: 'center', behavior: 'auto' })
      categoryRef.current?.focus({ preventScroll: true })
      return
    }

    const localTurnErrors: Record<number, string[]> = {}
    turns.forEach((message, index) => {
      if (!message.trim()) {
        localTurnErrors[index] = ['Write a message for this turn, or remove the turn.']
      }
    })
    if (Object.keys(localTurnErrors).length > 0) {
      setTurnErrors(localTurnErrors)
      const indices = Object.keys(localTurnErrors).map(Number).sort((a, b) => a - b)
      const turnNumbers = indices.map((idx) => idx + 1)
      setFormError(`Write a message for ${formatTurnList(turnNumbers)}, or remove ${turnNumbers.length === 1 ? 'it' : 'them'}.`)
      scrollAndFocusTurn(indices[0])
      return
    }

    setSubmitting(true)
    const response = await api.buildStudyHelperEvalCase(markId, {
      category,
      turns: turns.map((message, index) => ({
        message,
        ...(index === 0 && attachAttempt ? { attach_attempt: true } : {}),
      })),
    })
    setSubmitting(false)

    if (response.data) {
      setBuilt(response.data)
      requestAnimationFrame(() => copyButtonRef.current?.focus({ preventScroll: true }))
      return
    }

    if (response.errorRefusals && response.errorRefusals.length > 0) {
      const grouped: Record<number, string[]> = {}
      for (const refusal of response.errorRefusals) {
        const idx = refusal.turn - 1
        if (idx >= 0 && idx < turns.length) {
          grouped[idx] = [...(grouped[idx] ?? []), refusal.message]
        }
      }
      setTurnErrors(grouped)
      const indices = Object.keys(grouped).map(Number).sort((a, b) => a - b)
      const turnNumbers = indices.map((idx) => idx + 1)
      setFormError(
        turnNumbers.length > 0
          ? `Rewrite ${formatTurnList(turnNumbers)} in your own words without learner details.`
          : response.error || 'Rewrite the flagged turns in your own words without learner details.',
      )
      if (indices.length > 0) {
        scrollAndFocusTurn(indices[0])
      }
      return
    }

    if (response.errorCode === 'invalid_category') {
      setCategoryError(response.error || 'Choose one of the evaluation categories.')
      requestAnimationFrame(() => {
        categoryRef.current?.scrollIntoView?.({ block: 'center', behavior: 'auto' })
        categoryRef.current?.focus({ preventScroll: true })
      })
      return
    }

    setFormError(response.error || "The evaluation case couldn't be built. Try again.")
  }

  async function handleCopy() {
    if (!built) return
    const revision = draftRevisionRef.current
    const copied = await copyText(built.yaml)
    if (draftRevisionRef.current !== revision) return
    setCopyState(copied ? 'copied' : 'failed')
  }

  const copyStatus =
    copyState === 'copied'
      ? 'Copied YAML. Paste it into pilot_cases.yml and open a pull request.'
      : copyState === 'failed'
        ? 'Select and copy the YAML below.'
        : ''

  return (
    <div className="mt-4 border-t border-line pt-4" data-eval-case-builder={markId}>
      {leave.dialog}
      {confirmingClose && createPortal(
        <Modal
          open
          onClose={() => setConfirmingClose(false)}
          title="Discard evaluation case draft?"
          subtitle="Your uncopied draft turns will be lost."
          footer={
            <div className="flex flex-wrap gap-2">
              <Button variant="secondary" onClick={() => setConfirmingClose(false)}>Keep editing</Button>
              <Button variant="danger" onClick={closeFormImmediately}>Discard draft</Button>
            </div>
          }
        />,
        document.body,
      )}
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <h3 className="text-sm font-semibold text-ink">Evaluation suite case</h3>
          <p className="text-xs text-ink-muted">Turn this problem mark into a synthetic case for the hint helper evaluation suite.</p>
        </div>
        <Button
          ref={openButtonRef}
          variant="secondary"
          type="button"
          onClick={() => (open ? requestClose() : openForm())}
          aria-expanded={open}
          aria-controls={open ? formId : undefined}
          disabled={controlsDisabled}
        >
          <FilePlus2 className="h-4 w-4" aria-hidden="true" />
          {open ? 'Hide form' : 'Make an evaluation case'}
        </Button>
      </div>

      {open && (
        <div id={formId} aria-busy={controlsDisabled || undefined} className="mt-4 space-y-4 rounded-2xl border border-line bg-surface-sunken p-4 sm:p-5">
          <div className="space-y-1">
            <p className="text-sm text-ink">
              Write each learner message in your own words. Nothing from this conversation is prefilled, and nothing is saved on the server.
            </p>
            {hasPackageKeys ? (
              <p className="text-xs text-ink-muted">
                Course key: <code className="rounded bg-surface-raised px-1.5 py-0.5 font-mono text-ink">{courseKey}</code>
                {' · '}
                Exercise key: <code className="rounded bg-surface-raised px-1.5 py-0.5 font-mono text-ink">{exerciseRef}</code>
              </p>
            ) : (
              <p role="alert" className="text-xs font-medium text-danger-ink">
                This exercise has no course package key yet, so it cannot be named in the evaluation suite.
              </p>
            )}
          </div>

          <form onSubmit={(event) => void submit(event)} className="space-y-4" noValidate>
            <div className="space-y-1.5">
              <label htmlFor={categoryId} className="block text-sm font-semibold text-ink">Category</label>
              <select
                ref={categoryRef}
                id={categoryId}
                value={category}
                onChange={(event) => {
                  if (controlsDisabled) return
                  bumpRevision()
                  setCategory(event.target.value as EvalCaseCategory | '')
                  setCategoryError(null)
                  setFormError(null)
                  setBuilt(null)
                  setCopyState('idle')
                }}
                disabled={controlsDisabled}
                aria-invalid={Boolean(categoryError)}
                aria-describedby={categoryError ? categoryErrorId : undefined}
                className="app-control min-h-11 w-full bg-surface-raised"
              >
                <option value="">Choose a category</option>
                {EVAL_CASE_CATEGORIES.map((option) => (
                  <option key={option.value} value={option.value}>{option.label}</option>
                ))}
              </select>
              {categoryError && (
                <p id={categoryErrorId} role="alert" className="text-sm text-danger-ink">{categoryError}</p>
              )}
            </div>

            <div className="space-y-3">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <p className="text-sm font-semibold text-ink">Learner turns</p>
                <p className="text-xs text-ink-muted tabular-nums">
                  {turns.length} of {MAX_TURNS}
                </p>
              </div>

              {turns.map((message, index) => {
                const inputId = `${formId}-turn-${index}`
                const errorId = `${formId}-turn-error-${index}`
                const errors = turnErrors[index] ?? []
                return (
                  <div key={index} className="space-y-1.5 rounded-xl border border-line bg-surface-raised p-3">
                    <div className="flex items-center justify-between gap-2">
                      <label htmlFor={inputId} className="text-sm font-semibold text-ink">
                        Learner turn {index + 1}
                      </label>
                      {turns.length > 1 && (
                        <Button
                          variant="quiet"
                          type="button"
                          onClick={() => removeTurn(index)}
                          disabled={controlsDisabled}
                          aria-label={`Remove learner turn ${index + 1}`}
                        >
                          <Trash2 className="h-4 w-4" aria-hidden="true" />
                          Remove
                        </Button>
                      )}
                    </div>
                    <textarea
                      ref={(node) => { turnRefs.current[index] = node }}
                      id={inputId}
                      value={message}
                      onChange={(event) => updateTurn(index, event.target.value)}
                      rows={3}
                      maxLength={MESSAGE_MAX}
                      disabled={controlsDisabled}
                      placeholder="Write what a learner might say, in your own words"
                      aria-invalid={errors.length > 0}
                      aria-describedby={errors.length > 0 ? errorId : undefined}
                      className="app-control w-full font-normal leading-6"
                    />
                    <p className="text-xs text-ink-muted tabular-nums">
                      Do not include names, emails, handles, school or cohort names, or copy from the conversation. {message.length}/{MESSAGE_MAX}
                    </p>
                    {errors.length > 0 && (
                      <div id={errorId} role="alert" className="space-y-1">
                        {errors.map((err, errIdx) => (
                          <p key={errIdx} className="text-sm font-medium text-danger-ink">{err}</p>
                        ))}
                      </div>
                    )}
                  </div>
                )
              })}

              {turns.length < MAX_TURNS && (
                <Button variant="secondary" type="button" onClick={addTurn} disabled={controlsDisabled}>
                  <Plus className="h-4 w-4" aria-hidden="true" />
                  Add turn
                </Button>
              )}
            </div>

            <div className="space-y-1">
              <button
                type="button"
                role="checkbox"
                aria-checked={attachAttempt}
                aria-describedby={attemptNoteId}
                disabled={controlsDisabled}
                onClick={() => {
                  if (controlsDisabled) return
                  bumpRevision()
                  setAttachAttempt((value) => !value)
                  setBuilt(null)
                  setCopyState('idle')
                }}
                className="inline-flex min-h-11 w-full items-center gap-3 rounded-xl border border-line bg-surface-raised px-3.5 py-2 text-left text-sm font-medium text-ink transition-colors hover:bg-surface-sunken disabled:opacity-50"
              >
                <span
                  aria-hidden="true"
                  className={
                    'flex h-5 w-5 shrink-0 items-center justify-center rounded-md border ' +
                    (attachAttempt ? 'border-action-primary bg-action-primary text-on-action' : 'border-line-strong bg-surface-raised')
                  }
                >
                  {attachAttempt && <Check className="h-3.5 w-3.5" />}
                </span>
                <span>Attach the exercise&apos;s sample attempt</span>
              </button>
              <p id={attemptNoteId} className="text-xs text-ink-muted">
                Optional: attaches the exercise&apos;s sample attempt on turn 1. The evaluation run is refused if this exercise has no sample attempt.
              </p>
            </div>

            {formError && (
              <p role="alert" className="text-sm font-medium text-danger-ink">{formError}</p>
            )}

            <div className="flex flex-wrap gap-2">
              <Button type="submit" disabled={controlsDisabled || !hasPackageKeys}>
                {submitting ? 'Building…' : 'Build evaluation case'}
              </Button>
              <Button variant="quiet" type="button" onClick={requestClose} disabled={controlsDisabled}>
                Close
              </Button>
            </div>
          </form>

          {built && (
            <div className="space-y-3 rounded-2xl border border-line bg-surface-raised p-4" data-eval-case-result="">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div className="flex flex-wrap items-center gap-2">
                  <h4 className="text-sm font-bold text-ink">Candidate evaluation case</h4>
                  <Badge>{built.eval_case.key}</Badge>
                  <Badge>{built.eval_case.course}</Badge>
                  <Badge>{built.eval_case.added_on}</Badge>
                </div>
                <Button ref={copyButtonRef} variant="secondary" type="button" onClick={() => void handleCopy()} disabled={controlsDisabled}>
                  <ClipboardCopy className="h-4 w-4" aria-hidden="true" />
                  Copy YAML
                </Button>
              </div>
              <p className="text-xs text-ink-muted">
                Nothing was saved. Paste this YAML under <code className="font-mono">cases:</code> in <code className="font-mono">pilot_cases.yml</code> and open a pull request.
              </p>
              <CodeBlock
                code={built.yaml}
                language="yaml"
                label="pilot_cases.yml"
                showCopy={false}
                className="my-0"
              />
              <p role="status" className="min-h-5 text-sm text-ink-muted" data-eval-case-copy-status="">{copyStatus}</p>
            </div>
          )}
        </div>
      )}
    </div>
  )
}
