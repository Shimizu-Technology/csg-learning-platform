import { useEffect, useRef, useState, type FormEvent, type Ref } from 'react'
import { flushSync } from 'react-dom'
import { useNavigate } from 'react-router-dom'
import { AlertCircle, CheckCircle2, Info, LifeBuoy, Send } from 'lucide-react'
import { useAuthContext } from '../../contexts/AuthContext'
import { api } from '../../lib/api'
import { brand } from '../../lib/brand'
import { prefillCourseQuestion } from '../../lib/courseQuestion'
import { formatShortDate } from '../../lib/format'
import { createClientMessageId } from '../../lib/messageComposerState'
import { conversationPath } from '../../lib/routes'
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

// Still stuck? Ask Leon, for self-paced courses using course-question direct
// messages. Opens the existing DM with the support instructor, prefilled with
// the exercise link, message text and the hint conversation attached as the
// draft's source. Nothing is sent, linked or flagged until the learner sends
// the message in Messages.
export function StudyHelperCourseQuestionAsk({ cohortId, threadId, exerciseLabel, exercisePath, supportInstructorId, instructorName, prominent, sectionRef }: {
  cohortId: number
  threadId: number | null
  exerciseLabel: string
  exercisePath: string
  supportInstructorId: number
  instructorName: string | null
  prominent: boolean
  sectionRef?: Ref<HTMLElement>
}) {
  const { user } = useAuthContext()
  const navigate = useNavigate()
  const [opening, setOpening] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const currentContext = `${user?.id}:${cohortId}:${supportInstructorId}:${threadId}:${exerciseLabel}:${exercisePath}`
  const contextRef = useRef(currentContext)
  const mountedRef = useRef(true)
  contextRef.current = currentContext
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      contextRef.current = ''
    }
  }, [])
  useEffect(() => {
    contextRef.current = currentContext
    setOpening(false)
    setError(null)
  }, [currentContext])

  const name = instructorName || 'your instructor'
  const Name = instructorName || 'Your instructor'

  const openQuestion = async () => {
    if (!user || opening) return
    const context = currentContext
    setOpening(true)
    setError(null)
    try {
      const response = await api.createDirectConversation({ cohort_id: cohortId, user_ids: [supportInstructorId] })
      if (!mountedRef.current || context !== contextRef.current) return
      if (!response.data || response.fromCache) {
        throw new Error(response.error || 'Could not open your instructor conversation. Try again.')
      }
      const conversation = response.data.direct_conversation
      if (conversation.cohort_id !== cohortId) {
        throw new Error('Could not open a conversation for this course. Try again.')
      }
      const url = exercisePath.startsWith('/') ? `${window.location.origin}${exercisePath}` : exercisePath
      const source = threadId ? { type: 'study_helper_thread' as const, id: threadId, title: exerciseLabel } : undefined
      if (!prefillCourseQuestion(user.id, conversation.id, exerciseLabel, url, window.localStorage, { message: askLeonPrefill(exerciseLabel), source })) {
        throw new Error(`Could not prepare your question on this device. Please try again or contact ${brand.schoolAbbreviation}.`)
      }
      navigate(conversationPath({ type: 'dm', id: conversation.id }, { cohortId }))
    } catch (failure) {
      if (mountedRef.current && context === contextRef.current) {
        setError(failure instanceof Error ? failure.message : 'Could not open your instructor conversation. Try again.')
      }
    } finally {
      if (mountedRef.current && context === contextRef.current) setOpening(false)
    }
  }

  return (
    <section
      ref={sectionRef}
      aria-label={`Ask ${name}`}
      data-study-helper-ask-leon={prominent ? 'prominent' : 'normal'}
      data-study-helper-ask-route="course_question"
      className={`mt-4 ${prominent ? 'rounded-xl border border-action-primary/30 bg-action-primary/5 p-3' : 'border-t border-line pt-3'}`}
    >
      <div className="flex flex-wrap items-center justify-between gap-x-3 gap-y-2">
        <p className="flex min-w-0 items-center gap-2 text-sm font-medium text-ink">
          <LifeBuoy className={`h-4 w-4 shrink-0 ${prominent ? 'text-action-primary' : 'text-ink-muted'}`} aria-hidden="true" />
          <span className="min-w-0 break-words">Still stuck? {Name} can help with this exercise.</span>
        </p>
        <Button variant={prominent ? 'primary' : 'secondary'} disabled={opening} onClick={() => void openQuestion()} className="max-w-full">
          <span className="truncate">{opening ? 'Opening message…' : `Ask ${name}`}</span>
        </Button>
      </div>
      <div aria-live="polite">
        {error && (
          <p role="alert" className="mt-2 flex gap-2 text-sm text-ink">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0 text-danger-ink" aria-hidden="true" />
            <span className="min-w-0 break-words">{error}</span>
          </p>
        )}
      </div>
    </section>
  )
}

// Replaces the Ask Leon button when instructor support has ended (with or
// without a course access end date) or is unavailable for another reason.
// Never shows an Ask button, never names an instructor, and promises no reply.
export function StudyHelperSupportStatus({ mode, endedOn, accessEndsOn, prominent, sectionRef }: {
  mode: 'ended' | 'unavailable'
  endedOn?: string | null
  accessEndsOn?: string | null
  prominent: boolean
  sectionRef?: Ref<HTMLElement>
}) {
  const message = mode === 'ended' && endedOn
    ? accessEndsOn
      ? `Instructor support for this course ended on ${formatShortDate(endedOn)}. You can keep using the hint helper until your access ends on ${formatShortDate(accessEndsOn)}. The If you get stuck section below has other ways to get unstuck.`
      : `Instructor support for this course ended on ${formatShortDate(endedOn)}. The If you get stuck section below has other ways to get unstuck.`
    : "Instructor help isn't available for this course right now. The If you get stuck section below has other ways to get unstuck."

  return (
    <section
      ref={sectionRef}
      aria-label="Instructor support"
      data-study-helper-support-status={mode}
      className={`mt-4 ${prominent ? 'rounded-xl border border-line bg-surface-sunken p-3' : 'border-t border-line pt-3'}`}
    >
      <p className="flex min-w-0 items-start gap-2 text-sm leading-6 text-ink-secondary">
        <Info className="mt-1 h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
        <span className="min-w-0 break-words">{message}</span>
      </p>
    </section>
  )
}
