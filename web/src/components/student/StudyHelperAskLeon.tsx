import { useEffect, useRef, useState, type FormEvent, type Ref } from 'react'
import { flushSync } from 'react-dom'
import { AlertCircle, CheckCircle2, LifeBuoy, Send } from 'lucide-react'
import { api } from '../../lib/api'
import { createClientMessageId } from '../../lib/messageComposerState'
import { Button } from '../ui/Button'
import type { components } from '../../types/api.generated'

type AskLeonResponse = components['schemas']['StudyHelperAskLeonResponse']

// The Support queue's limit for a request or follow-up, in characters.
export const ASK_LEON_MAX = 2_000

export function askLeonPrefill(exerciseLabel: string) {
  return `I'm still stuck on ${exerciseLabel} after the hints.`
}

// Still stuck? Ask Leon, for cohorts with the Support queue. The button
// opens a short form in its place, prefilled and editable, that sends a
// help request on the exercise (or a follow-up on the learner's open one)
// with the conversation linked. prominent: the hand-off step, a limit or a
// helper failure. Sending keeps the form where it is and puts "Sent" in the
// row the buttons were in, so nothing around it moves.
export function StudyHelperAskLeon({ cohortId, blockId, threadId, exerciseLabel, openRequestId, instructorName, prominent, onSent, onFieldFocus, onFieldBlur, sectionRef }: {
  cohortId: number
  blockId: number
  threadId: number | null
  exerciseLabel: string
  openRequestId: number | null
  instructorName: string | null
  prominent: boolean
  onSent: (data: AskLeonResponse) => void
  onFieldFocus?: (box: HTMLTextAreaElement) => void
  onFieldBlur?: () => void
  sectionRef?: Ref<HTMLElement>
}) {
  const [phase, setPhase] = useState<'closed' | 'open' | 'sent'>('closed')
  const [draft, setDraft] = useState(() => askLeonPrefill(exerciseLabel))
  const [sending, setSending] = useState(false)
  const [error, setError] = useState<string | null>(null)
  // Whether this form adds to an open request, fixed when it opens, so the
  // note above the buttons doesn't change once it's sent.
  const [followsUp, setFollowsUp] = useState(false)
  // One id per send, kept while the text and the conversation are unchanged:
  // a retry of a send whose answer was lost finds what the first one saved,
  // and the same text from another conversation is a new send.
  const attempt = useRef<{ text: string; threadId: number | null; id: string } | null>(null)
  const boxRef = useRef<HTMLTextAreaElement | null>(null)
  const focusedRef = useRef(false)
  const blurRef = useRef(onFieldBlur)
  useEffect(() => { blurRef.current = onFieldBlur }, [onFieldBlur])
  useEffect(() => {
    if ((sending || phase !== 'open') && focusedRef.current) {
      focusedRef.current = false
      blurRef.current?.()
    }
  }, [phase, sending])
  useEffect(() => () => {
    if (focusedRef.current) {
      focusedRef.current = false
      blurRef.current?.()
    }
  }, [])
  const name = instructorName || 'your instructor'
  const Name = instructorName || 'Your instructor'
  const fieldId = `hint-helper-ask-${blockId}`
  const noteId = `${fieldId}-note`

  // Focus the box inside the tap itself: mobile Safari ignores a focus()
  // that runs after the gesture, which would leave no keyboard open.
  const open = () => {
    flushSync(() => {
      setFollowsUp(openRequestId !== null)
      setError(null)
      setPhase('open')
    })
    boxRef.current?.focus({ preventScroll: true })
  }

  // Closing after a send starts the next message from the prefill again.
  const close = () => {
    if (phase === 'sent') setDraft(askLeonPrefill(exerciseLabel))
    setPhase('closed')
  }

  const send = async (event: FormEvent) => {
    event.preventDefault()
    const text = draft.trim()
    if (!text || sending || Array.from(text).length > ASK_LEON_MAX) return
    const earlier = attempt.current
    const id = earlier && earlier.text === text && earlier.threadId === threadId ? earlier.id : createClientMessageId()
    attempt.current = { text, threadId, id }
    setSending(true)
    setError(null)
    const result = await api.askLeonFromStudyHelper({
      cohort_id: cohortId, content_block_id: blockId, message: text, client_request_id: id,
      ...(threadId ? { thread_id: threadId } : {}),
    })
    setSending(false)
    if (!result.data) {
      setError(result.status && result.status < 500 && result.error ? result.error : "Your message wasn't sent. Try again.")
      return
    }
    attempt.current = null
    setPhase('sent')
    onSent(result.data)
  }

  const linked = threadId ? ', with this conversation linked' : ''
  const note = followsUp ? `This adds to your open help request${linked}.` : `${Name} gets a help request about this exercise${linked}.`
  const count = Array.from(draft).length

  return (
    <section
      ref={sectionRef}
      aria-label={`Ask ${name}`}
      data-study-helper-ask-leon={prominent ? 'prominent' : 'normal'}
      className={`mt-4 ${prominent ? 'rounded-xl border border-action-primary/30 bg-action-primary/5 p-3' : 'border-t border-line pt-3'}`}
    >
      {phase === 'closed' ? (
        <div className="flex flex-wrap items-center justify-between gap-x-3 gap-y-2">
          <p className="flex min-w-0 items-center gap-2 text-sm font-medium text-ink">
            <LifeBuoy className={`h-4 w-4 shrink-0 ${prominent ? 'text-action-primary' : 'text-ink-muted'}`} aria-hidden="true" />
            <span className="min-w-0 break-words">Still stuck? {Name} can help with this exercise.</span>
          </p>
          <Button variant={prominent ? 'primary' : 'secondary'} onClick={open} className="max-w-full">
            <span className="truncate">Ask {name}</span>
          </Button>
        </div>
      ) : (
        <form data-study-helper-form onSubmit={(event) => void send(event)}>
          <div data-study-helper-field>
            <label htmlFor={fieldId} className="text-sm font-medium text-ink">Message to {name}</label>
            <textarea
              ref={boxRef}
              id={fieldId}
              value={draft}
              onChange={(event) => setDraft(event.target.value)}
              onFocus={(event) => {
                focusedRef.current = true
                onFieldFocus?.(event.currentTarget)
              }}
              onBlur={() => {
                focusedRef.current = false
                onFieldBlur?.()
              }}
              readOnly={phase === 'sent'}
              disabled={sending}
              rows={3}
              aria-describedby={noteId}
              className="app-control mt-2 block w-full leading-6 scroll-mb-24 max-lg:scroll-mt-16 max-lg:scroll-mb-[calc(10rem+var(--keyboard-inset,0px)+env(safe-area-inset-bottom,0px))]"
            />
            <div id={noteId} className="mt-1 flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1 text-xs text-ink-muted">
              <p className="min-w-0 break-words">{note}</p>
              <p className={`tabular-nums ${count > ASK_LEON_MAX ? 'text-danger-ink' : ''}`}>{count.toLocaleString()}/{ASK_LEON_MAX.toLocaleString()}</p>
            </div>
          </div>
          <div aria-live="polite">
            {error && (
              <p role="alert" className="mt-2 flex gap-2 text-sm text-ink">
                <AlertCircle className="mt-0.5 h-4 w-4 shrink-0 text-danger-ink" aria-hidden="true" /><span className="min-w-0 break-words">{error}</span>
              </p>
            )}
          </div>
          <div className="mt-3 flex min-h-11 flex-wrap items-center gap-2">
            {phase === 'sent' ? (
              <>
                <p role="status" data-study-helper-ask-leon-sent className="flex min-w-0 flex-1 items-center gap-2 text-sm font-medium text-success-ink">
                  <CheckCircle2 className="h-4 w-4 shrink-0" aria-hidden="true" />
                  <span className="min-w-0 break-words">Sent. {Name} has your question.</span>
                </p>
                <Button variant="quiet" onClick={close}>Close</Button>
              </>
            ) : (
              <>
                <Button variant="quiet" onClick={close} disabled={sending}>Cancel</Button>
                <Button type="submit" className="ml-auto" disabled={sending || !draft.trim() || count > ASK_LEON_MAX}>
                  <Send className="h-4 w-4" aria-hidden="true" />{sending ? 'Sending…' : 'Send'}
                </Button>
              </>
            )}
          </div>
        </form>
      )}
    </section>
  )
}
