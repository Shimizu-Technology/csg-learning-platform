import { useCallback, useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react'
import { AlertCircle, Loader2, RotateCw, Send } from 'lucide-react'
import { api } from '../../lib/api'
import { createClientMessageId, messageCharacterCount } from '../../lib/messageComposerState'
import { prefersReducedMotion } from '../../lib/motion'
import { CodeBlock } from '../shared/CodeBlock'
import { Button } from '../ui/Button'
import type { components } from '../../types/api.generated'

type Panel = components['schemas']['StudyHelperPanelResponse']
type Thread = components['schemas']['StudyHelperThread']
type Message = components['schemas']['StudyHelperMessage']
type TurnStatus = components['schemas']['StudyHelperTurnResponse']['turn']['status']

// Where the lesson's Ask for help action sits: in the lesson header on the
// lesson page, under the exercise on the older lesson view.
export type HelpPlacement = 'top' | 'below'
const ASK_FOR_HELP: Record<HelpPlacement, string> = {
  top: 'Ask for help at the top of this lesson',
  below: 'Ask for help below',
}

function failedNotice(helpAt: HelpPlacement) {
  return `The hint helper couldn't answer just now. Your code, Run, Hafa Code and submitting still work. Try again in a moment, or use ${ASK_FOR_HELP[helpAt]} to reach your instructor.`
}

function turnNotice(status: TurnStatus, helpAt: HelpPlacement) {
  const notices: Partial<Record<TurnStatus, string>> = {
    busy: 'The helper is busy with another student. Try again in a few seconds.',
    too_long: 'That message is too long for the helper. Shorten it and send it again.',
    another_in_flight: 'Your last message is still being answered. Wait for the reply, then send again.',
    budget_stop: `The hint helper is taking a break. Try again later, or use ${ASK_FOR_HELP[helpAt]}.`,
  }
  return notices[status] || failedNotice(helpAt)
}

// A reply is plain text. Only fenced code blocks and backtick code spans are
// read, and code is shown exactly as written: no HTML, entities, emphasis or
// links, so the learner sees the characters the reply check judged. Fenced
// blocks use the shared code view, which renders code as text.
export function ReplyText({ text }: { text: string }) {
  const parts = text.split(/(```[^\n`]*\n[\s\S]*?```)/g)
  return (
    <div className="min-w-0 space-y-2">
      {parts.map((part, index) => {
        const fenced = part.match(/^```([^\n`]*)\n([\s\S]*?)```$/)
        if (fenced) return <CodeBlock key={index} code={fenced[2]} language={fenced[1]} surface="message" size="compact" className="my-0" />
        const prose = part.replace(/^\n+|\n+$/g, '')
        if (!prose.trim()) return null
        return (
          <p key={index} className="whitespace-pre-wrap break-words [overflow-wrap:anywhere]">
            {prose.split(/(`[^`\n]+`)/g).map((piece, pieceIndex) => (
              /^`[^`\n]+`$/.test(piece)
                ? <code key={pieceIndex} className="rounded bg-surface-sunken px-1 font-mono text-[0.9em] text-ink">{piece.slice(1, -1)}</code>
                : piece
            ))}
          </p>
        )
      })}
    </div>
  )
}

// Where an edit replaced text in the draft before it: UTF-16 offsets, as a
// textarea's selection reports them.
type Replaced = { start: number; end: number }

// The range the edit replaced when no selection was recorded: what lies
// between the draft's common prefix and common suffix with the new text.
function changedRange(next: string, previous: string): Replaced {
  const before = Array.from(previous)
  const after = Array.from(next)
  let start = 0
  while (start < before.length && start < after.length && before[start] === after[start]) start += 1
  let end = 0
  while (end < before.length - start && end < after.length - start && before[before.length - 1 - end] === after[after.length - 1 - end]) end += 1
  return { start: before.slice(0, start).join('').length, end: previous.length - before.slice(before.length - end).join('').length }
}

// The draft after an edit, held to the limit in code points (the unit the
// counter and the server use; the native maxLength counts UTF-16 units). An
// edit that adds text keeps only what fits of the text it added: the text it
// replaced is known from the selection recorded just before the edit, so a
// paste that repeats the draft's own first characters can't be mistaken for
// them. caret is where the cursor belongs afterwards, null when nothing was cut.
export function clampEdit(next: string, previous: string, max: number, replaced?: Replaced) {
  if (Array.from(next).length <= max) return { text: next, caret: null }
  let range = replaced ?? changedRange(next, previous)
  const head = () => previous.slice(0, range.start)
  const tail = () => previous.slice(range.end)
  if (!next.startsWith(head()) || !next.endsWith(tail()) || next.length < head().length + tail().length) range = changedRange(next, previous)
  const room = max - Array.from(head()).length - Array.from(tail()).length
  if (room < 0) return { text: Array.from(next).slice(0, max).join(''), caret: null }
  const inserted = Array.from(next.slice(head().length, next.length - tail().length)).slice(0, room).join('')
  return { text: head() + inserted + tail(), caret: head().length + inserted.length }
}

export function clampToLimit(next: string, previous: string, max: number, replaced?: Replaced) {
  return clampEdit(next, previous, max, replaced).text
}

function MessageBubble({ message }: { message: Message }) {
  const mine = message.role === 'student'
  return (
    <li className={`flex ${mine ? 'justify-end' : 'justify-start'}`}>
      <div className={`min-w-0 max-w-[90%] rounded-2xl px-3 py-2 text-sm leading-6 ${mine ? 'bg-action-primary/10 text-ink' : 'border border-line bg-surface text-ink-secondary'}`}>
        <span className="sr-only">{mine ? 'You:' : 'Hint helper:'}</span>
        {message.expired || message.body == null
          ? <p className="italic text-ink-muted">This message has expired.</p>
          : mine ? <p className="whitespace-pre-wrap break-words [overflow-wrap:anywhere]">{message.body}</p> : <ReplyText text={message.body} />}
      </div>
    </li>
  )
}

// The hint helper for one exercise: the disclosure until the learner accepts
// it, then their conversation and the message box. A send shows "Thinking…"
// until the whole reply arrives; replies are never streamed. Whatever goes
// wrong here stays inside the panel, so the editor, Run, Hafa Code and
// submission on the page keep working.
// arrivalNote says how the learner got here from Get a hint in Hafa Code; it
// sits under the heading whatever state the panel is in.
export function StudyHelperPanel({ blockId, cohortId, helpAt, onUnavailable, arrivalNote }: { blockId: number; cohortId: number; helpAt: HelpPlacement; onUnavailable: () => void; arrivalNote?: ReactNode }) {
  const [panel, setPanel] = useState<Panel | null>(null)
  const [loadError, setLoadError] = useState(false)
  const [thread, setThread] = useState<Thread | null>(null)
  const [draft, setDraft] = useState('')
  const [sending, setSending] = useState(false)
  const [accepting, setAccepting] = useState(false)
  const [acceptFailed, setAcceptFailed] = useState(false)
  const [notice, setNotice] = useState<string | null>(null)
  const boxRef = useRef<HTMLTextAreaElement>(null)
  // The text the next edit replaces (the selection just before it) and where
  // the cursor goes after an edit that was cut to the limit.
  const replacedRef = useRef<Replaced | null>(null)
  const caretRef = useRef<number | null>(null)
  // Counts panel reads and the answers that supersede them. A read that
  // finishes after a newer read, an acceptance or a send is stale and is
  // dropped, so it can't put back an older disclosure or thread.
  const readSeq = useRef(0)
  const headingId = `hint-helper-${blockId}`

  const load = useCallback(async () => {
    const seq = ++readSeq.current
    setLoadError(false)
    const result = await api.getStudyHelperPanel(cohortId, blockId)
    if (seq !== readSeq.current) return
    if (result.status === 403) return onUnavailable()
    if (!result.data) return setLoadError(true)
    if (!result.data.available) return onUnavailable()
    setPanel(result.data)
    setThread(result.data.thread)
  }, [blockId, cohortId, onUnavailable])

  useEffect(() => { void load() }, [load])

  const hasBox = Boolean(panel?.disclosure.acknowledged)
  useEffect(() => {
    const box = boxRef.current
    if (!box) return
    const remember = () => { replacedRef.current = { start: box.selectionStart, end: box.selectionEnd } }
    box.addEventListener('beforeinput', remember)
    return () => box.removeEventListener('beforeinput', remember)
  }, [hasBox])
  useEffect(() => {
    if (caretRef.current !== null) boxRef.current?.setSelectionRange(caretRef.current, caretRef.current)
    caretRef.current = null
  }, [draft])

  const accept = async () => {
    if (!panel) return
    setAccepting(true)
    setAcceptFailed(false)
    const result = await api.acceptStudyHelperDisclosure(panel.disclosure.version)
    const disclosureAnswer = result.data?.disclosure
    if (disclosureAnswer) {
      readSeq.current += 1
      setAccepting(false)
      return setPanel((current) => current && { ...current, disclosure: disclosureAnswer })
    }
    // The answer may have been saved before the response was lost: reread the
    // panel, and say so if the notice still needs accepting. Accepting stays
    // off until the reread lands, so no later acceptance can be overwritten.
    setAcceptFailed(true)
    await load()
    setAccepting(false)
  }

  const send = async (event: FormEvent) => {
    event.preventDefault()
    const message = draft.trim()
    if (!message || sending || !panel) return
    setSending(true)
    setNotice(null)
    const result = await api.sendStudyHelperMessage({
      cohort_id: cohortId, content_block_id: blockId, client_request_id: createClientMessageId(), message,
      ...(thread ? { thread_id: thread.id } : {}),
    })
    setSending(false)
    if (result.status === 403) return onUnavailable()
    if (result.errorCode === 'disclosure_required') return void load()
    const data = result.data
    if (!data) return setNotice(result.status === 422 ? result.error : failedNotice(helpAt))

    const status = data.turn.status
    readSeq.current += 1
    if (status === 'completed' && data.thread) {
      setThread(data.thread)
      setDraft('')
    } else if (status === 'unavailable') {
      onUnavailable()
    } else if (status === 'screen_blocked') {
      setNotice(`Your message wasn't sent. It looks like it includes ${data.screen_found.join(' and ') || "something the helper can't send"}. Remove that part and send it again.`)
    } else {
      setNotice(turnNotice(status, helpAt))
    }
  }

  // On a phone the keyboard covers the bottom of the screen: keep the box in
  // view once it opens.
  const keepBoxInView = () => {
    window.setTimeout(() => boxRef.current?.scrollIntoView({ block: 'center', behavior: prefersReducedMotion() ? 'auto' : 'smooth' }), 300)
  }

  if (loadError) {
    return (
      <PanelFrame headingId={headingId} arrivalNote={arrivalNote}>
        <p className="text-sm text-ink-secondary">The hint helper couldn't load.</p>
        <Button variant="secondary" className="mt-3" onClick={() => void load()}><RotateCw className="h-4 w-4" aria-hidden="true" />Try again</Button>
      </PanelFrame>
    )
  }
  if (!panel) {
    return <PanelFrame headingId={headingId} arrivalNote={arrivalNote}><p className="text-sm text-ink-muted">Loading the hint helper…</p></PanelFrame>
  }

  if (!panel.disclosure.acknowledged) {
    return (
      <PanelFrame headingId={headingId} arrivalNote={arrivalNote}>
        <p className="text-sm font-medium text-ink">Before you start</p>
        <p data-study-helper-disclosure className="mt-2 break-words text-sm leading-6 text-ink-secondary">{panel.disclosure.text}</p>
        {acceptFailed && (
          <p role="alert" className="mt-3 flex gap-2 rounded-xl border border-warning-line bg-warning-soft p-3 text-sm text-ink">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" /><span className="min-w-0 break-words">Your answer wasn't saved. Try again.</span>
          </p>
        )}
        <Button className="mt-3 w-full sm:w-auto" onClick={() => void accept()} disabled={accepting}>
          {accepting ? 'Saving…' : 'I understand, use the hint helper'}
        </Button>
      </PanelFrame>
    )
  }

  const count = messageCharacterCount(draft)
  return (
    <PanelFrame headingId={headingId} arrivalNote={arrivalNote}>
      {thread && thread.messages.length > 0 && (
        <ol className="mb-3 space-y-2" aria-label="Your conversation with the hint helper">
          {thread.messages.map((message) => <MessageBubble key={message.id} message={message} />)}
        </ol>
      )}
      <div aria-live="polite">
        {sending && (
          <p className="mb-3 flex items-center gap-2 text-sm text-ink-secondary">
            <Loader2 className="h-4 w-4 animate-spin motion-reduce:animate-none" aria-hidden="true" />Thinking…
          </p>
        )}
        {notice && (
          <p role="alert" className="mb-3 flex gap-2 rounded-xl border border-warning-line bg-warning-soft p-3 text-sm text-ink">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" /><span className="min-w-0 break-words">{notice}</span>
          </p>
        )}
      </div>
      <form onSubmit={(event) => void send(event)}>
        <label htmlFor={`hint-helper-message-${blockId}`} className="text-sm font-medium text-ink">Ask for a hint</label>
        <textarea
          ref={boxRef}
          id={`hint-helper-message-${blockId}`}
          value={draft}
          onChange={(event) => {
            const replaced = replacedRef.current ?? undefined
            replacedRef.current = null
            const edit = clampEdit(event.target.value, draft, panel.message_max, replaced)
            caretRef.current = edit.caret
            setDraft(edit.text)
          }}
          onFocus={keepBoxInView}
          rows={3}
          disabled={sending}
          placeholder="What are you stuck on? Say what you tried and what happened."
          className="app-control mt-2 w-full scroll-mb-24 leading-6"
        />
        <div className="mt-2 flex flex-wrap items-center justify-between gap-2">
          <p className="text-xs tabular-nums text-ink-muted">{count.toLocaleString()}/{panel.message_max.toLocaleString()}</p>
          <Button type="submit" disabled={sending || !draft.trim()}><Send className="h-4 w-4" aria-hidden="true" />Send</Button>
        </div>
        <p className="mt-2 text-xs leading-5 text-ink-muted">{panel.disclosure.reminder}</p>
      </form>
    </PanelFrame>
  )
}

function PanelFrame({ headingId, arrivalNote, children }: { headingId: string; arrivalNote?: ReactNode; children: ReactNode }) {
  return (
    <>
      <h3 id={headingId} className="mb-3 text-sm font-semibold text-ink">Hint helper</h3>
      {arrivalNote}
      {children}
    </>
  )
}
