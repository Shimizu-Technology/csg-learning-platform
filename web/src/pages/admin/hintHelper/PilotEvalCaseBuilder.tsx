import { useId, useRef, useState } from 'react'
import { Check, ClipboardCopy, FilePlus2, Plus, Trash2 } from 'lucide-react'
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

/**
 * Turns a Problem review mark into a synthetic evaluation case YAML snippet
 * without prefilling any learner wording or saving anything on the server.
 *
 * Opens in place below the trigger button (UI-07), moves focus sensibly on
 * open, add/remove turn, validation refusal, result generation and close, and
 * registers unsaved drafts with the app's leave guard.
 */
export function PilotEvalCaseBuilder({ markId, exerciseRef, learnerTurnCount }: {
  markId: number
  exerciseRef: string | null
  learnerTurnCount: number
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

  const openButtonRef = useRef<HTMLButtonElement>(null)
  const categoryRef = useRef<HTMLSelectElement>(null)
  const turnRefs = useRef<Array<HTMLTextAreaElement | null>>([])
  const copyButtonRef = useRef<HTMLButtonElement>(null)

  const formId = useId()
  const categoryId = useId()
  const categoryErrorId = useId()
  const attemptNoteId = useId()

  const hasDraft = turns.some((message) => message.trim().length > 0) || category !== '' || attachAttempt
  const dirty = open && hasDraft && copyState !== 'copied'

  function resetDraft() {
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

  function closeForm() {
    resetDraft()
    requestAnimationFrame(() => openButtonRef.current?.focus({ preventScroll: true }))
  }

  function updateTurn(index: number, value: string) {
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
    if (turns.length >= MAX_TURNS) return
    const nextIndex = turns.length
    setTurns((current) => [...current, ''])
    setBuilt(null)
    setCopyState('idle')
    requestAnimationFrame(() => turnRefs.current[nextIndex]?.focus({ preventScroll: true }))
  }

  function removeTurn(index: number) {
    if (turns.length <= 1) return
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
    setCategoryError(null)
    setTurnErrors({})
    setFormError(null)
    setBuilt(null)
    setCopyState('idle')

    if (!category) {
      setCategoryError('Choose a category for this evaluation case.')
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
      const firstIndex = Number(Object.keys(localTurnErrors).sort((a, b) => Number(a) - Number(b))[0])
      turnRefs.current[firstIndex]?.focus({ preventScroll: true })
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
      setFormError(response.error || 'Rewrite the flagged turns in your own words without learner details.')
      const firstIndex = Object.keys(grouped).map(Number).sort((a, b) => a - b)[0]
      if (firstIndex !== undefined) {
        requestAnimationFrame(() => turnRefs.current[firstIndex]?.focus({ preventScroll: true }))
      }
      return
    }

    if (response.errorCode === 'invalid_category') {
      setCategoryError(response.error || 'Choose one of the evaluation categories.')
      requestAnimationFrame(() => categoryRef.current?.focus({ preventScroll: true }))
      return
    }

    setFormError(response.error || "The evaluation case couldn't be built. Try again.")
  }

  async function handleCopy() {
    if (!built) return
    const copied = await copyText(built.yaml)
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
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <h3 className="text-sm font-semibold text-ink">Evaluation suite case</h3>
          <p className="text-xs text-ink-muted">Turn this problem mark into a synthetic case for the hint helper evaluation suite.</p>
        </div>
        {!open && (
          <Button
            ref={openButtonRef}
            variant="secondary"
            onClick={openForm}
            aria-expanded={open}
            aria-controls={formId}
          >
            <FilePlus2 className="h-4 w-4" aria-hidden="true" />
            Make an evaluation case
          </Button>
        )}
      </div>

      {open && (
        <div id={formId} className="mt-4 space-y-4 rounded-2xl border border-line bg-surface-sunken p-4 sm:p-5">
          <div className="space-y-1">
            <p className="text-sm text-ink">
              Write each learner message in your own words. Nothing from this conversation is prefilled, and nothing is saved on the server.
            </p>
            {exerciseRef ? (
              <p className="text-xs text-ink-muted">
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
                  setCategory(event.target.value as EvalCaseCategory | '')
                  setCategoryError(null)
                  setFormError(null)
                  setBuilt(null)
                  setCopyState('idle')
                }}
                disabled={submitting}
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
                          disabled={submitting}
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
                      disabled={submitting}
                      placeholder="Describe the problem in your own words"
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
                <Button variant="secondary" type="button" onClick={addTurn} disabled={submitting}>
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
                disabled={submitting}
                onClick={() => {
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
                Optional: sends the exercise&apos;s fixture attempt on turn 1 if the export includes one.
              </p>
            </div>

            {formError && (
              <p role="alert" className="text-sm font-medium text-danger-ink">{formError}</p>
            )}

            <div className="flex flex-wrap gap-2">
              <Button type="submit" disabled={submitting || !exerciseRef}>
                {submitting ? 'Building…' : 'Build evaluation case'}
              </Button>
              <Button variant="quiet" type="button" onClick={closeForm} disabled={submitting}>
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
                  <Badge>{built.eval_case.added_on}</Badge>
                </div>
                <Button ref={copyButtonRef} variant="secondary" type="button" onClick={() => void handleCopy()}>
                  <ClipboardCopy className="h-4 w-4" aria-hidden="true" />
                  Copy YAML
                </Button>
              </div>
              <p className="text-xs text-ink-muted">
                Nothing was saved. Paste this YAML under <code className="font-mono">cases:</code> in <code className="font-mono">pilot_cases.yml</code> and open a pull request.
              </p>
              <textarea
                readOnly
                wrap="off"
                aria-label="Evaluation case YAML"
                value={built.yaml}
                rows={Math.min(16, Math.max(6, built.yaml.split('\n').length + 1))}
                onFocus={(event) => event.currentTarget.select()}
                className="w-full overflow-x-auto whitespace-pre rounded-xl border border-line bg-surface-sunken p-3 font-mono text-xs leading-5 text-ink"
              />
              <p role="status" className="min-h-5 text-sm text-ink-muted" data-eval-case-copy-status="">{copyStatus}</p>
            </div>
          )}
        </div>
      )}
    </div>
  )
}
