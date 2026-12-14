import { useCallback, useEffect, useLayoutEffect, useRef, useState, type FormEvent, type ReactNode, type Ref } from 'react'
import { flushSync } from 'react-dom'
import { AlertCircle, ChevronDown, CirclePause, Clock, Code2, History, Info, LifeBuoy, Loader2, MessageSquarePlus, RotateCw, Send, X } from 'lucide-react'
import { api, type ApiResponse } from '../../lib/api'
import { formatShortDate, formatShortDateTime, formatTime } from '../../lib/format'
import { resolveTimeZone } from '../../lib/schoolTime'
import type { HintCard } from '../../lib/hintCard'
import type { HintArrival } from '../../lib/hintHandoff'
import { createClientMessageId, messageCharacterCount } from '../../lib/messageComposerState'
import { prefersReducedMotion } from '../../lib/motion'
import { keepFieldAboveKeyboard, revealElement } from '../../lib/revealAboveKeyboard'
import { PHONE_LAYOUT_QUERY } from '../../lib/useHelperEngagement'
import { CodeBlock } from '../shared/CodeBlock'
import { Button } from '../ui/Button'
import { HintCodeCard } from './HintCodeCard'
import { StudyHelperAskLeon, StudyHelperCourseQuestionAsk, StudyHelperSupportStatus } from './StudyHelperAskLeon'
import type { components } from '../../types/api.generated'

type Panel = components['schemas']['StudyHelperPanelResponse']
type Limits = components['schemas']['StudyHelperLimits']
type Thread = components['schemas']['StudyHelperThread']
type ThreadSummary = components['schemas']['StudyHelperThreadSummary']
type Message = components['schemas']['StudyHelperMessage']
type TurnResponse = components['schemas']['StudyHelperTurnResponse']
type TurnRequest = components['schemas']['StudyHelperTurnRequest']
type TurnStatus = TurnResponse['turn']['status']

const ACTIVE_STATUSES: TurnStatus[] = ['received', 'in_progress']
// The panel shows how many messages are left today once this many or fewer are.
export const FEW_LEFT = 5
// The most code a paste may hold, in characters (code points), the server's
// bound for attached code.
export const PASTE_MAX = 8_000
// While a turn's answer is missing, its status is read back this often. A
// turn the server has found is read until its server deadline, measured from
// the answer that gave it (deadline_ms), plus TURN_SETTLE_MS; a turn the
// server hasn't found yet, until TURN_RECOVERY_MS from the send.
export const TURN_POLL_MS = 2_000
export const TURN_RECOVERY_MS = 95_000
export const TURN_SETTLE_MS = 10_000
// The most a server deadline can hold recovery open.
export const TURN_DEADLINE_MAX_MS = 600_000

// The send still waiting for its answer, kept for this tab so a reload
// mid-turn can pick it up. until: when recovery ends, once the server gave
// the turn's deadline. Storage may be unavailable; the panel works without it.
type PendingTurn = { id: string; at: number; until?: number }

function pendingKey(cohortId: number, blockId: number) {
  return `csg-study-helper-turn:${cohortId}:${blockId}`
}

function recoveryEnds(pending: PendingTurn) {
  return pending.until ?? pending.at + TURN_RECOVERY_MS
}

// The pending send with the deadline from a turn's answer.
function withDeadline(pending: PendingTurn, data: TurnResponse): PendingTurn {
  if (typeof data.turn.deadline_ms !== 'number') return pending
  const left = Math.min(Math.max(data.turn.deadline_ms, 0), TURN_DEADLINE_MAX_MS)
  return { ...pending, until: Date.now() + left + TURN_SETTLE_MS }
}

function readPendingTurn(key: string): PendingTurn | null {
  try {
    const stored = JSON.parse(sessionStorage.getItem(key) || 'null') as PendingTurn | null
    if (stored && typeof stored.id === 'string' && typeof stored.at === 'number' && (stored.until === undefined || typeof stored.until === 'number') &&
        Date.now() < recoveryEnds(stored)) return stored
    sessionStorage.removeItem(key)
  } catch {
    // Unreadable or blocked storage: nothing to recover.
  }
  return null
}

function writePendingTurn(key: string, pending: PendingTurn | null) {
  try {
    if (pending) sessionStorage.setItem(key, JSON.stringify(pending))
    else sessionStorage.removeItem(key)
  } catch {
    // Storage can be unavailable in private browsing or locked-down WebViews.
  }
}

const wait = (ms: number) => new Promise((resolve) => { window.setTimeout(resolve, ms) })

// Runs one request inside what is left of the turn's recovery window. A
// request still out when the window closes is canceled, and the answer is
// null, however long the request's own timeout and retries would have run.
async function withinRecovery<T>(pending: PendingTurn, run: (signal: AbortSignal) => Promise<T>): Promise<T | null> {
  const left = recoveryEnds(pending) - Date.now()
  if (left <= 0) return null
  const controller = new AbortController()
  let timer: number | undefined
  const closed = new Promise<null>((resolve) => {
    timer = window.setTimeout(() => {
      controller.abort()
      resolve(null)
    }, left)
  })
  try {
    return await Promise.race([run(controller.signal), closed])
  } finally {
    window.clearTimeout(timer)
  }
}

// Where the lesson's Ask for help action sits: in the lesson header on the
// lesson page, under the exercise on the older lesson view.
export type HelpPlacement = 'top' | 'below'
const ASK_FOR_HELP: Record<HelpPlacement, string> = {
  top: 'Ask for help at the top of this lesson',
  below: 'Ask for help below',
}

// askName: who Ask Leon reaches when it's in the panel (the instructor's
// first name, or "your instructor"); the notice then points to it. When
// instructor support has ended or is unavailable, point to If you get stuck
// and promise no instructor reply.
function failedNotice(helpAt: HelpPlacement, askName?: string | null, supportMode?: Limits['support']['mode']) {
  if (supportMode === 'ended' || supportMode === 'unavailable') {
    return "The hint helper couldn't answer just now. Your code, Run, Hafa Code and submitting still work. Try again in a moment, or check the If you get stuck section below."
  }
  const next = askName ? `tap Ask ${askName} below` : `use ${ASK_FOR_HELP[helpAt]} to reach your instructor`
  return `The hint helper couldn't answer just now. Your code, Run, Hafa Code and submitting still work. Try again in a moment, or ${next}.`
}

function turnNotice(status: TurnStatus, helpAt: HelpPlacement, askName?: string | null, supportMode?: Limits['support']['mode']) {
  const notices: Partial<Record<TurnStatus, string>> = {
    busy: 'The helper is busy with another student. Try again in a few seconds.',
    too_long: "That's too long for the helper. Shorten your message or the code you attached.",
    another_in_flight: 'Your last message is still being answered. Wait for the reply, then send again.',
    burst_limited: 'The hint helper is getting a lot of messages right now. Wait a minute, then send again.',
  }
  return notices[status] || failedNotice(helpAt, askName, supportMode)
}

// What Ask Leon needs to render (and to stay on the page once the helper
// closes): given only while instructor support is available and the server
// named the exercise for this learner.
export type UnavailableAsk =
  | { route: 'help_request'; exerciseLabel: string; openRequestId: number | null; instructorName: string | null; threadId: number | null }
  | { route: 'course_question'; exerciseLabel: string; exercisePath: string; supportInstructorId: number; instructorName: string | null; threadId: number | null }

export function askLeonContext(panel: Pick<Panel, 'ask_leon'> | null, limits: Limits | null, thread: Thread | null): UnavailableAsk | null {
  const support = limits?.support
  if (!panel?.ask_leon || support?.mode !== 'available') return null
  const threadId = thread && thread.messages.length > 0 ? thread.id : null
  if (support.route === 'help_request') {
    return {
      route: 'help_request',
      exerciseLabel: panel.ask_leon.exercise_label,
      openRequestId: panel.ask_leon.open_help_request_id,
      instructorName: support.instructor_first_name,
      threadId,
    }
  }
  if (support.route === 'course_question' && panel.ask_leon.support_instructor_id) {
    return {
      route: 'course_question',
      exerciseLabel: panel.ask_leon.exercise_label,
      exercisePath: panel.ask_leon.exercise_path,
      supportInstructorId: panel.ask_leon.support_instructor_id,
      instructorName: support.instructor_first_name,
      threadId,
    }
  }
  return null
}

function askLeonName(panel: Pick<Panel, 'ask_leon'> | null, limits: Limits | null) {
  const ask = askLeonContext(panel, limits, null)
  return ask ? ask.instructorName || 'your instructor' : null
}

// When today's messages come back: the server's reset, the next midnight in
// the school's time zone. Said as midnight when it falls there in the
// school time the page shows; otherwise as the exact time with its zone.
function resetPhrase(resetsAt: string) {
  const at = new Date(resetsAt)
  const wall = at.toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23', timeZone: resolveTimeZone() })
  return wall === '00:00' ? 'They reset at midnight.' : `They reset at ${formatTime(at)}.`
}

// What the panel says at the daily limit or the school's monthly stop, or
// null while the learner can send. Never an amount: learners don't see money.
export function limitMessage(limits: Limits): string | null {
  if (limits.state === 'daily_limit') return `You've used today's ${limits.daily_limit} hint ${limits.daily_limit === 1 ? 'message' : 'messages'}. ${resetPhrase(limits.resets_at)}`
  if (limits.state === 'budget_stop') return `The hint helper is taking a break until ${formatShortDate(limits.resumes_on)}.`
  return null
}

// The line under a limit, from the learner's support: who can still help,
// that instructor support has ended (with no promise of a reply), or that
// instructor help isn't available.
export function supportLine(limits: Limits) {
  const { support } = limits
  if (support.mode === 'ended') return `Instructor support for this course ended on ${formatShortDate(support.ended_on)}. The If you get stuck section below has other ways to get unstuck.`
  if (support.mode === 'unavailable') return "Instructor help isn't available for this course right now."
  const name = support.instructor_first_name
  return limits.state === 'budget_stop' ? `${name || 'Your instructor'} can still help.` : `If you're stuck now, ask ${name || 'your instructor'}.`
}

export function messagesLeft(limits: Limits) {
  const left = limits.remaining_today
  return limits.state === 'open' && left > 0 && left <= FEW_LEFT ? `${left} hint ${left === 1 ? 'message' : 'messages'} left today.` : null
}

// The course languages a fence label may name. Any other label is reply
// text, so the block gets no language: it renders as plain code and Copy's
// analytics event says "other", never the label. A Map, so a label such as
// "__proto__" or "constructor" finds nothing inherited.
const COURSE_LANGUAGES = new Map([['python', 'python'], ['py', 'python']])

function courseLanguage(label: string) {
  return COURSE_LANGUAGES.get(label.trim().toLowerCase())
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
        if (fenced) return <CodeBlock key={index} code={fenced[2]} language={courseLanguage(fenced[1])} surface="message" size="compact" className="my-0" />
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

// Records a box's selection just before each edit, for clampEdit. Returns
// the function that stops it.
function recordSelection(box: HTMLTextAreaElement, into: { current: Replaced | null }) {
  const remember = () => { into.current = { start: box.selectionStart, end: box.selectionEnd } }
  box.addEventListener('beforeinput', remember)
  return () => box.removeEventListener('beforeinput', remember)
}

// The summary an earlier question is listed by, from a thread the panel
// holds: New question moves the current conversation into the list.
function summarize(thread: Thread): ThreadSummary {
  const first = thread.messages[0]
  const last = thread.messages[thread.messages.length - 1]
  return { id: thread.id, started_at: first.created_at, last_message_at: last.created_at, message_count: thread.messages.length }
}

// What the screen removed from a learner's message, named by kind. The
// server sends only the kinds, never the text.
const REDACTED_KINDS: Record<Message['redacted'][number], string> = {
  secret: 'something that looked like a secret',
  url: 'a link',
  email: 'an email address',
  raw_id: 'an account ID',
  handle: 'a username',
  full_name: 'a name',
}

export function redactionNote(kinds: Message['redacted']) {
  const named = [...new Set(kinds)].map((kind) => REDACTED_KINDS[kind]).filter(Boolean)
  if (!named.length) return null
  const list = named.length === 1 ? named[0] : `${named.slice(0, -1).join(', ')} and ${named[named.length - 1]}`
  return `We removed ${list} before sending.`
}

// The fixed text a worrying message gets in place of a hint: server text with
// a crisis line, set apart from hints so it reads as a person's message.
function WorryingNotice({ body, expired = false, itemRef }: { body: string | null; expired?: boolean; itemRef?: Ref<HTMLLIElement> }) {
  return (
    <li ref={itemRef} className="flex flex-col items-start">
      <div data-study-helper-worrying className="flex min-w-0 max-w-[90%] items-start gap-2 rounded-2xl border border-action-primary/30 bg-action-primary/5 px-3 py-2 text-sm leading-6 text-ink">
        <LifeBuoy aria-hidden="true" className="mt-1 h-4 w-4 shrink-0 text-action-primary" />
        <div className="min-w-0">
          <span className="sr-only">Hint helper:</span>
          {expired || body == null
            ? <p className="italic text-ink-muted">This message has expired.</p>
            : <p className="whitespace-pre-wrap break-words [overflow-wrap:anywhere]">{body}</p>}
        </div>
      </div>
    </li>
  )
}

function MessageBubble({ message, itemRef }: { message: Message; itemRef?: Ref<HTMLLIElement> }) {
  if (message.kind === 'worrying_fixed') return <WorryingNotice body={message.body} expired={message.expired} itemRef={itemRef} />
  const mine = message.role === 'student'
  const note = mine && !message.expired && message.body != null ? redactionNote(message.redacted ?? []) : null
  return (
    <li ref={itemRef} className={`flex flex-col ${mine ? 'items-end' : 'items-start'}`}>
      <div className={`min-w-0 max-w-[90%] rounded-2xl px-3 py-2 text-sm leading-6 ${mine ? 'bg-action-primary/10 text-ink' : 'border border-line bg-surface text-ink-secondary'}`}>
        <span className="sr-only">{mine ? 'You:' : 'Hint helper:'}</span>
        {message.expired || message.body == null
          ? <p className="italic text-ink-muted">This message has expired.</p>
          : mine ? <p className="whitespace-pre-wrap break-words [overflow-wrap:anywhere]">{message.body}</p> : <ReplyText text={message.body} />}
      </div>
      {note && <p data-study-helper-redaction-note className="mt-1 max-w-[90%] text-right text-xs leading-5 text-ink-muted">{note}</p>}
    </li>
  )
}

// The hint helper for one exercise: the disclosure until the learner accepts
// it, then their conversation and the message box. A send shows "Thinking…"
// until the whole reply arrives; replies are never streamed. One send runs at
// a time. When a send's answer is lost (a dropped connection, a reload
// mid-turn), the panel reads the turn back by its request id until it ends,
// and shows the saved conversation once. Whatever goes wrong here stays
// inside the panel, so the editor, Run, Hafa Code and submission on the page
// keep working.
// arrival is how the learner got here from Get a hint in Hafa Code: the code
// card, or a note saying why the code isn't there, sits under the heading
// whatever state the panel is in. onAttachmentRemoved drops the card's code.
export function StudyHelperPanel({ blockId, cohortId, helpAt, onUnavailable, arrival, requestedThreadId, onAttachmentRemoved }: { blockId: number; cohortId: number; helpAt: HelpPlacement; onUnavailable: (ask: UnavailableAsk | null) => void; arrival?: HintArrival; requestedThreadId?: number | null; onAttachmentRemoved?: () => void }) {
  const [panel, setPanel] = useState<Panel | null>(null)
  const [loadError, setLoadError] = useState(false)
  const [thread, setThread] = useState<Thread | null>(null)
  // The conversation shown, for a readback that brings another one back.
  const threadRef = useRef<Thread | null>(null)
  // The learner's other conversations on this exercise, newest first, and
  // the ones opened to reread (loaded on first open).
  const [earlier, setEarlier] = useState<ThreadSummary[]>([])
  const [earlierOpen, setEarlierOpen] = useState(false)
  const [openThreads, setOpenThreads] = useState<Record<number, Thread | 'loading' | 'failed'>>({})
  // The latest open of each earlier conversation: a read answers only the
  // open that made it, so one from before a close can't settle a reopen.
  const openTokens = useRef<Record<number, number>>({})
  const openSeq = useRef(0)
  const [draft, setDraft] = useState('')
  // Code or an error the learner pastes. It stays after a send, so they can
  // change it and ask again; the server sends unchanged code to the model
  // only once.
  const [pasted, setPasted] = useState('')
  const [pasteOpen, setPasteOpen] = useState(false)
  // Which boxes cut an edit at their limit, so the learner knows the end is gone.
  const [cutOff, setCutOff] = useState({ message: false, paste: false })
  // The code card from Hafa Code, decoded from the arrival's payload. Like a
  // paste it stays after a send; Remove drops it. attachFailed: the payload
  // couldn't be read, so the learner is asked to paste instead.
  const attachedPayload = arrival?.kind === 'attached' ? arrival.payload : null
  const [card, setCard] = useState<HintCard | null>(null)
  const [attachFailed, setAttachFailed] = useState(false)
  // Counts decodes and removals: a decode answers only if nothing replaced
  // or removed its code while it ran.
  const decodeSeq = useRef(0)
  const [sending, setSending] = useState(false)
  const [accepting, setAccepting] = useState(false)
  const [acceptFailed, setAcceptFailed] = useState(false)
  const [notice, setNotice] = useState<string | null>(null)
  // The helper couldn't answer the last send (a failure or busy, not
  // something the learner can fix in the message): Ask Leon is prominent.
  const [helperFailed, setHelperFailed] = useState(false)
  // The fixed text of a worrying turn whose conversation couldn't be kept.
  const [worryingText, setWorryingText] = useState<string | null>(null)
  // Incremented when a turn yields a new reply, limit stop or failure notice
  // so the effect reveals it (and the composer / prominent Ask Leon control)
  // clear of the sticky lesson bar without scrolling on initial panel load.
  const [revealReply, setRevealReply] = useState<{ seq: number; target: 'reply' | 'notice' | 'limit' }>({ seq: 0, target: 'reply' })
  const latestReplyRef = useRef<HTMLLIElement | null>(null)
  const noticeRef = useRef<HTMLParagraphElement | null>(null)
  const labelRef = useRef<HTMLLabelElement | null>(null)
  const actionsRef = useRef<HTMLDivElement | null>(null)
  const reminderRef = useRef<HTMLParagraphElement | null>(null)
  const limitRef = useRef<HTMLDivElement | null>(null)
  const askLeonRef = useRef<HTMLElement | null>(null)
  // The fixed text of a new worrying answer, for screen readers, whether it
  // came in the conversation or on its own. Earlier conversations are never
  // announced again.
  const [announcement, setAnnouncement] = useState('')
  // Today's messages and any limit reached, from the panel read and every
  // turn's answer. The message box stays usable at every limit.
  const [limits, setLimits] = useState<Limits | null>(null)
  // Where the cursor goes after an edit that was cut to the limit, in the
  // message box and the paste field. A new object each time, so it applies
  // even when the cut text equals the draft.
  const [caret, setCaret] = useState<{ at: number } | null>(null)
  const [pasteCaret, setPasteCaret] = useState<{ at: number } | null>(null)
  const boxRef = useRef<HTMLTextAreaElement | null>(null)
  const pasteRef = useRef<HTMLTextAreaElement | null>(null)
  // The text each box's next edit replaces: its selection just before it.
  const replacedRef = useRef<Replaced | null>(null)
  const pasteReplacedRef = useRef<Replaced | null>(null)
  const detachBox = useRef<(() => void) | null>(null)
  const detachPaste = useRef<(() => void) | null>(null)
  // Counts panel reads and the answers that supersede them. A read that
  // finishes after a newer read, an acceptance or a send is stale and is
  // dropped, so it can't put back an older disclosure or thread.
  const readSeq = useRef(0)
  // Set from the first Send press until its turn is answered, before any
  // re-render, so a double click sends once.
  const turnBusy = useRef(false)
  // Whether the send being answered carried code, for its notice.
  const sentCode = useRef(false)
  const mounted = useRef(true)
  const headingId = `hint-helper-${blockId}`
  const pasteId = `hint-helper-code-${blockId}`
  const turnKey = pendingKey(cohortId, blockId)

  // Stops the focused box's keep-in-view (its listeners and timers). A box
  // can go away or be disabled without a blur, so it also runs on the next
  // focus, on blur, while sending and on unmount.
  const stopKeepInView = useRef<(() => void) | null>(null)
  const endKeepInView = useCallback(() => {
    stopKeepInView.current?.()
    stopKeepInView.current = null
  }, [])

  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
      stopKeepInView.current?.()
      stopKeepInView.current = null
    }
  }, [])
  useEffect(() => {
    if (sending) {
      stopKeepInView.current?.()
      stopKeepInView.current = null
    }
  }, [sending])
  useEffect(() => { threadRef.current = thread }, [thread])
  // The panel and limits as last shown, for Ask Leon once the helper closes
  // and for failure notices when a request has no fresh limits in its answer.
  const panelRef = useRef<Panel | null>(null)
  const limitsRef = useRef<Limits | null>(null)
  useEffect(() => {
    panelRef.current = panel
    limitsRef.current = limits
  }, [panel, limits])
  const close = useCallback((nextLimits?: Limits | null) => {
    onUnavailable(askLeonContext(panelRef.current, nextLimits ?? limitsRef.current, threadRef.current))
  }, [onUnavailable])
  useEffect(() => {
    if (!revealReply.seq) return
    const primary = revealReply.target === 'notice' ? noticeRef.current
      : revealReply.target === 'limit' ? limitRef.current
      : latestReplyRef.current
    if (!primary) return
    const ask = askLeonRef.current?.dataset.studyHelperAskLeon === 'prominent' ? askLeonRef.current : null
    const extras = revealReply.target === 'reply'
      ? [ask, reminderRef.current, actionsRef.current, boxRef.current, labelRef.current, limitRef.current]
      : [ask, reminderRef.current, actionsRef.current, boxRef.current, labelRef.current]
    revealElement(primary, prefersReducedMotion() ? 'auto' : 'smooth', extras)
  }, [revealReply])

  // Decoding runs in its own chunk, loaded only when code arrived. Any
  // failure, a load error included, becomes the paste note: nothing is
  // rethrown, so no error report can quote the payload.
  useEffect(() => {
    const seq = ++decodeSeq.current
    setCard(null)
    setAttachFailed(false)
    if (!attachedPayload) return
    void import('../../lib/hintCard')
      .then(({ decodeHintCard }) => decodeHintCard(attachedPayload))
      .catch(() => null)
      .then((decoded) => {
        if (seq !== decodeSeq.current) return
        if (decoded) return setCard(decoded)
        setAttachFailed(true)
        setPasteOpen(true)
      })
    return () => { decodeSeq.current += 1 }
  }, [attachedPayload])
  // No code came along: the paste field is open and waiting.
  useEffect(() => {
    if (arrival?.kind === 'paste') setPasteOpen(true)
  }, [arrival?.kind])

  const load = useCallback(async () => {
    const seq = ++readSeq.current
    setLoadError(false)
    const result = requestedThreadId
      ? await api.getStudyHelperPanel(cohortId, blockId, requestedThreadId)
      : await api.getStudyHelperPanel(cohortId, blockId)
    if (seq !== readSeq.current) return
    if (result.status === 403) return onUnavailable(null)
    if (!result.data) return setLoadError(true)
    if (!result.data.available) return onUnavailable(askLeonContext(result.data, result.data.limits, result.data.thread))
    setPanel(result.data)
    setLimits(result.data.limits)
    setThread(result.data.thread)
    setEarlier(result.data.earlier_threads)
  }, [blockId, cohortId, onUnavailable, requestedThreadId])

  useEffect(() => { void load() }, [load])

  // The boxes can unmount and mount again (a failed read shows Try again in
  // their place, Remove closes the paste field), so each selection listener
  // follows the element itself.
  const attachBox = useCallback((box: HTMLTextAreaElement | null) => {
    detachBox.current?.()
    boxRef.current = box
    detachBox.current = box && recordSelection(box, replacedRef)
  }, [])
  const attachPaste = useCallback((box: HTMLTextAreaElement | null) => {
    detachPaste.current?.()
    pasteRef.current = box
    detachPaste.current = box && recordSelection(box, pasteReplacedRef)
  }, [])
  useLayoutEffect(() => {
    if (caret) boxRef.current?.setSelectionRange(caret.at, caret.at)
  }, [caret])
  useLayoutEffect(() => {
    if (pasteCaret) pasteRef.current?.setSelectionRange(pasteCaret.at, pasteCaret.at)
  }, [pasteCaret])

  const fail = useCallback((text: string) => {
    setNotice(text)
    setHelperFailed(true)
    setRevealReply((current) => ({ seq: current.seq + 1, target: 'notice' }))
  }, [])

  const showTurn = useCallback((data: TurnResponse) => {
    const status = data.turn.status
    const currentLimits = data.limits ?? limitsRef.current
    readSeq.current += 1
    setHelperFailed(false)
    if (data.limits) {
      limitsRef.current = data.limits
      setLimits(data.limits)
    }
    setWorryingText(status === 'worrying' && !data.thread ? data.fixed_text : null)
    if (status === 'worrying') {
      const fixed = [...(data.thread?.messages ?? [])].reverse().find((message) => message.kind === 'worrying_fixed')?.body
      setAnnouncement(fixed || data.fixed_text || '')
    }
    if (status === 'limit_reached' || status === 'budget_stop') {
      // The limit box says what happened and when the helper is back.
      setNotice(null)
      setRevealReply((current) => ({ seq: current.seq + 1, target: 'limit' }))
    } else if ((status === 'completed' || status === 'worrying') && data.thread) {
      // A readback can bring back a conversation listed under Earlier
      // questions (another tab went on to a newer one): it leaves the list,
      // and the one it replaces joins it.
      const next = data.thread
      const current = threadRef.current
      setEarlier((list) => {
        const rest = list.filter((item) => item.id !== next.id)
        if (!current || current.id === next.id || !current.messages.length) return rest
        return [summarize(current), ...rest.filter((item) => item.id !== current.id)]
      })
      setThread(next)
      if (next.messages.length > 0) setRevealReply((current) => ({ seq: current.seq + 1, target: 'reply' }))
      setDraft('')
      setCutOff((current) => ({ ...current, message: false }))
    } else if (status === 'worrying') {
      // No conversation could be kept: the fixed text shows on its own.
      if (data.fixed_text) setRevealReply((current) => ({ seq: current.seq + 1, target: 'reply' }))
      setNotice(null)
      setDraft('')
    } else if (status === 'unavailable') {
      close(currentLimits)
    } else if (status === 'screen_blocked') {
      const where = sentCode.current ? 'your message or code includes' : 'it includes'
      setNotice(`Your message wasn't sent. It looks like ${where} ${data.screen_found.join(' and ') || "something the helper can't send"}. Remove that part and send it again.`)
    } else if (status === 'too_long') {
      setNotice(turnNotice(status, helpAt))
    } else {
      fail(turnNotice(status, helpAt, askLeonName(panelRef.current, currentLimits), currentLimits?.support.mode))
    }
  }, [close, fail, helpAt])

  // What a send's answer settles. 'follow' when the turn may still be
  // running or its answer was lost (no response, a timeout, a server error).
  const settleSend = useCallback((result: ApiResponse<TurnResponse>): 'done' | 'follow' => {
    if (result.status === 403) {
      close()
    } else if (result.errorCode === 'disclosure_required') {
      void load()
    } else if (result.data) {
      if (ACTIVE_STATUSES.includes(result.data.turn.status)) return 'follow'
      showTurn(result.data)
    } else if (result.status === 422) {
      setNotice(result.error)
    } else if (result.status && result.status < 500) {
      fail(failedNotice(helpAt, askLeonName(panelRef.current, limitsRef.current), limitsRef.current?.support.mode))
    } else {
      return 'follow'
    }
    return 'done'
  }, [close, fail, helpAt, load, showTurn])

  // Keeps the turn's server deadline, here and for a reload, once an answer
  // says the turn is still running.
  const track = useCallback((pending: PendingTurn, data: TurnResponse | null) => {
    if (!data || !ACTIVE_STATUSES.includes(data.turn.status)) return pending
    const next = withDeadline(pending, data)
    if (mounted.current) writePendingTurn(turnKey, next)
    return next
  }, [turnKey])

  // Reads the turn back until it ends, within the recovery window: the
  // turn's server deadline once an answer gave it, the fallback window from
  // the send until then. A turn the server never received is sent once more
  // under the same id (it can't become a second turn). The send may still be
  // waiting to be admitted, so a missing turn is read again until the window
  // closes.
  const followTurn = useCallback(async (start: PendingTurn, resend?: TurnRequest) => {
    let pending = start
    let again = resend
    while (mounted.current) {
      const result = await withinRecovery(pending, (signal) => api.getStudyHelperTurn(pending.id, signal))
      if (!mounted.current) return
      if (!result) return fail(failedNotice(helpAt, askLeonName(panelRef.current, limitsRef.current), limitsRef.current?.support.mode))
      if (result.status === 403) return close()
      if (result.data && !ACTIVE_STATUSES.includes(result.data.turn.status)) return showTurn(result.data)
      pending = track(pending, result.data)
      if (result.status === 404 && again) {
        const request = again
        again = undefined
        const sent = await withinRecovery(pending, (signal) => api.sendStudyHelperMessage(request, signal))
        if (!mounted.current) return
        if (!sent) return fail(failedNotice(helpAt, askLeonName(panelRef.current, limitsRef.current), limitsRef.current?.support.mode))
        if (settleSend(sent) === 'done') return
        pending = track(pending, sent.data)
        continue
      }
      await wait(Math.min(TURN_POLL_MS, recoveryEnds(pending) - Date.now()))
    }
  }, [close, fail, helpAt, settleSend, showTurn, track])

  const endTurn = useCallback(() => {
    if (!mounted.current) return
    writePendingTurn(turnKey, null)
    turnBusy.current = false
    setSending(false)
  }, [turnKey])

  // A reload mid-turn: show Thinking… and pick up the reply once it's saved.
  const hasBox = Boolean(panel?.disclosure.acknowledged)
  useEffect(() => {
    if (!hasBox || turnBusy.current) return
    const pending = readPendingTurn(turnKey)
    if (!pending) return
    turnBusy.current = true
    setSending(true)
    void followTurn(pending).finally(endTurn)
  }, [endTurn, followTurn, hasBox, turnKey])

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
    if (!message || turnBusy.current || !panel) return
    turnBusy.current = true
    setSending(true)
    setNotice(null)
    setHelperFailed(false)
    setWorryingText(null)
    setAnnouncement('')
    const pending = { id: createClientMessageId(), at: Date.now() }
    writePendingTurn(turnKey, pending)
    // The card's code and run go only here, in the body of the send.
    const code: TurnRequest['code'] = card
      ? { source: 'handoff', files: card.files.map(({ path, content }) => ({ path, content })), run: card.run && { at: card.run.at, status: card.run.status, output: card.run.output } }
      : pasted.trim() ? { source: 'paste', files: [{ path: 'pasted', content: pasted }], run: null } : undefined
    sentCode.current = Boolean(code)
    const request: TurnRequest = {
      cohort_id: cohortId, content_block_id: blockId, client_request_id: pending.id, message,
      ...(thread ? { thread_id: thread.id } : {}),
      ...(code ? { code } : {}),
    }
    try {
      const result = await api.sendStudyHelperMessage(request)
      if (mounted.current && settleSend(result) === 'follow') await followTurn(track(pending, result.data), request)
    } finally {
      endTurn()
    }
  }

  // On a phone the keyboard covers the bottom of the screen: keep the box,
  // its counter and any note above it while the box has focus, and Send too
  // when it fits (it can be scrolled to otherwise). Desktop centres the box.
  const keepInView = (box: HTMLTextAreaElement) => {
    endKeepInView()
    const behavior = prefersReducedMotion() ? 'auto' : 'smooth'
    const group = box.closest<HTMLElement>('[data-study-helper-field]')
    if (group && window.matchMedia?.(PHONE_LAYOUT_QUERY).matches) {
      const submit = box.form?.querySelector<HTMLElement>('button[type="submit"]') ?? null
      const reminder = box.form?.contains(reminderRef.current) ? reminderRef.current : null
      stopKeepInView.current = keepFieldAboveKeyboard(box, group, [reminder, submit], behavior)
      return
    }
    const timer = window.setTimeout(() => box.scrollIntoView?.({ block: 'center', behavior }), 300)
    stopKeepInView.current = () => window.clearTimeout(timer)
  }

  // Focus the new code box inside the tap itself: mobile Safari ignores a
  // focus() that runs after the gesture, which would leave no keyboard open.
  const openPaste = () => {
    flushSync(() => setPasteOpen(true))
    pasteRef.current?.focus()
  }

  const removePaste = () => {
    setPasted('')
    setPasteOpen(false)
    setCutOff((current) => ({ ...current, paste: false }))
  }

  // Shown when an edit was cut at the limit; cleared by the next edit that fits.
  const noteCut = (box: 'message' | 'paste', cut: boolean) => {
    setCutOff((current) => (current[box] === cut ? current : { ...current, [box]: cut }))
  }

  // Drops the card, or the code still being decoded into one.
  const removeCard = () => {
    decodeSeq.current += 1
    setCard(null)
    setAttachFailed(false)
    onAttachmentRemoved?.()
  }

  // New question: the next send starts a new conversation, whose hints start
  // over. The current one moves to the earlier questions.
  const newQuestion = () => {
    if (!thread || turnBusy.current) return
    const current = thread
    readSeq.current += 1
    // A new question is a different problem: Hafa Code's card goes, as Remove drops it.
    if (card || attachedPayload) removeCard()
    setEarlier((list) => [summarize(current), ...list.filter((item) => item.id !== current.id)])
    delete openTokens.current[current.id]
    setOpenThreads((open) => ({ ...open, [current.id]: current }))
    setThread(null)
    setNotice(null)
    // So does a pasted code, and its cut-off note.
    removePaste()
    window.setTimeout(() => boxRef.current?.focus(), 0)
  }

  const toggleEarlierThread = async (id: number) => {
    const state = openThreads[id]
    if (state && state !== 'failed') {
      delete openTokens.current[id]
      return setOpenThreads((open) => Object.fromEntries(Object.entries(open).filter(([key]) => Number(key) !== id)))
    }
    const token = ++openSeq.current
    openTokens.current[id] = token
    setOpenThreads((open) => ({ ...open, [id]: 'loading' }))
    const result = await api.getStudyHelperThread(id)
    if (!mounted.current || openTokens.current[id] !== token) return
    setOpenThreads((open) => ({ ...open, [id]: result.data?.thread ?? 'failed' }))
  }

  const arrivalNote = card ? <HintCodeCard blockId={blockId} card={card} disabled={sending} onRemove={removeCard} />
    : attachFailed || arrival?.kind === 'paste' ? <ArrivalNote kind="paste">Couldn't attach your code. Paste it below.</ArrivalNote>
    : arrival?.kind === 'signin' ? <ArrivalNote kind="signin">Your code from Hafa Code wasn't attached because you signed in. Go back to Hafa Code and tap Get a hint again, or paste it below.</ArrivalNote>
    : null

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
  const stop = limits && limitMessage(limits)
  const left = limits && messagesLeft(limits)
  const hasConversation = Boolean(thread && thread.messages.length > 0)
  const earlierListId = `hint-helper-earlier-${blockId}`
  // Ask Leon when instructor support is available (guided Support queue or
  // self-paced course questions); otherwise the support-ended or unavailable
  // notice in its place. Prominent at the hand-off step, at a limit or when
  // the helper couldn't answer.
  const support = limits?.support
  const ask = askLeonContext(panel, limits, thread)
  const supportStatus = !ask && support?.mode === 'ended' && support.ended_on
    ? 'ended'
    : !ask && support?.mode === 'unavailable'
      ? 'unavailable'
      : null
  const askProminent = Boolean(thread?.at_handoff || (limits && limits.state !== 'open') || helperFailed)
  return (
    <PanelFrame headingId={headingId} arrivalNote={arrivalNote}>
      {(earlier.length > 0 || hasConversation) && (
        <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
          {earlier.length > 0 ? (
            <Button variant="quiet" size="sm" aria-expanded={earlierOpen} aria-controls={earlierListId} onClick={() => setEarlierOpen((open) => !open)}>
              <History className="h-4 w-4" aria-hidden="true" />Earlier questions ({earlier.length})
            </Button>
          ) : <span />}
          {hasConversation && (
            <Button variant="secondary" size="sm" onClick={newQuestion} disabled={sending}>
              <MessageSquarePlus className="h-4 w-4" aria-hidden="true" />New question
            </Button>
          )}
        </div>
      )}
      {earlierOpen && earlier.length > 0 && (
        <ul id={earlierListId} className="mb-3 divide-y divide-line rounded-xl border border-line" aria-label="Earlier questions">
          {earlier.map((item) => {
            const state = openThreads[item.id]
            const open = Boolean(state) && state !== 'failed'
            const regionId = `hint-helper-thread-${blockId}-${item.id}`
            return (
              <li key={item.id}>
                <button
                  type="button"
                  aria-expanded={open}
                  aria-controls={regionId}
                  onClick={() => void toggleEarlierThread(item.id)}
                  className="flex min-h-11 w-full items-center justify-between gap-3 px-3 py-2 text-left text-sm text-ink hover:bg-surface-sunken"
                >
                  <span className="min-w-0">
                    Started {formatShortDateTime(item.started_at)}
                    <span className="text-ink-muted"> · {item.message_count} {item.message_count === 1 ? 'message' : 'messages'}</span>
                  </span>
                  <ChevronDown className={`h-4 w-4 shrink-0 text-ink-muted ${open ? 'rotate-180' : ''}`} aria-hidden="true" />
                </button>
                <div id={regionId}>
                  {state === 'loading' && <p className="px-3 pb-3 text-sm text-ink-muted">Loading…</p>}
                  {state === 'failed' && <p role="alert" className="px-3 pb-3 text-sm text-ink-secondary">That conversation couldn't load. Try again.</p>}
                  {state && typeof state === 'object' && (
                    <ol className="space-y-2 px-3 pb-3" aria-label="Earlier conversation with the hint helper">
                      {state.messages.map((message) => <MessageBubble key={message.id} message={message} />)}
                    </ol>
                  )}
                </div>
              </li>
            )
          })}
        </ul>
      )}
      {thread && thread.messages.length > 0 && (
        <ol className="mb-3 space-y-2" aria-label="Your conversation with the hint helper">
          {thread.messages.map((message, index) => (
            <MessageBubble
              key={message.id}
              message={message}
              itemRef={!worryingText && index === thread.messages.length - 1 ? latestReplyRef : undefined}
            />
          ))}
        </ol>
      )}
      {worryingText && (
        <ol className="mb-3" aria-label="The hint helper's reply">
          <WorryingNotice body={worryingText} itemRef={latestReplyRef} />
        </ol>
      )}
      <p data-study-helper-announcement role="status" aria-live="polite" className="sr-only">{announcement}</p>
      <div aria-live="polite">
        {sending && (
          <p className="mb-3 flex items-center gap-2 text-sm text-ink-secondary">
            <Loader2 className="h-4 w-4 animate-spin motion-reduce:animate-none" aria-hidden="true" />Thinking…
          </p>
        )}
        {notice && (
          <p ref={noticeRef} role="alert" className="mb-3 flex gap-2 rounded-xl border border-warning-line bg-warning-soft p-3 text-sm text-ink">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" /><span className="min-w-0 break-words">{notice}</span>
          </p>
        )}
        {limits && stop && (
          <div ref={limitRef} data-study-helper-limit={limits.state} className="mb-3 flex gap-2 rounded-xl border border-line bg-surface-sunken p-3 text-sm leading-6 text-ink">
            {limits.state === 'budget_stop'
              ? <CirclePause className="mt-1 h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
              : <Clock className="mt-1 h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />}
            <div className="min-w-0 space-y-1 break-words">
              <p>{stop}</p>
              {!supportStatus && <p className="text-ink-secondary">{supportLine(limits)}</p>}
            </div>
          </div>
        )}
        {left && <p data-study-helper-left className="mb-3 text-sm text-ink-secondary">{left}</p>}
      </div>
      <form data-study-helper-form onSubmit={(event) => void send(event)}>
        <label ref={labelRef} htmlFor={`hint-helper-message-${blockId}`} className="text-sm font-medium text-ink">Ask for a hint</label>
        <div data-study-helper-field>
          <textarea
            ref={attachBox}
            id={`hint-helper-message-${blockId}`}
            value={draft}
            onChange={(event) => {
              const replaced = replacedRef.current ?? undefined
              replacedRef.current = null
              const edit = clampEdit(event.target.value, draft, panel.message_max, replaced)
              setCaret(edit.caret === null ? null : { at: edit.caret })
              setDraft(edit.text)
              noteCut('message', edit.text !== event.target.value)
            }}
            onFocus={(event) => keepInView(event.currentTarget)}
            onBlur={endKeepInView}
            rows={3}
            disabled={sending}
            placeholder="What are you stuck on? Say what you tried and what happened."
            className={`app-control mt-2 block w-full leading-6 ${FIELD_SCROLL_MARGIN}`}
          />
          <p className="mt-1 text-xs tabular-nums text-ink-muted">{count.toLocaleString()}/{panel.message_max.toLocaleString()}</p>
          <div role="status" data-study-helper-cut="message">
            {cutOff.message && <p className="mt-1 text-xs leading-5 text-ink-secondary">{cutOffNote(panel.message_max)}</p>}
          </div>
        </div>
        {!card && (pasteOpen || pasted) ? (
          <div className="mt-3">
            <div className="flex items-center justify-between gap-2">
              <label htmlFor={pasteId} className="text-sm font-medium text-ink">Your code or error</label>
              <Button variant="quiet" size="sm" onClick={removePaste} disabled={sending} className="shrink-0">
                <X className="h-4 w-4" aria-hidden="true" />Remove
              </Button>
            </div>
            <div data-study-helper-field>
              <textarea
                ref={attachPaste}
                id={pasteId}
                value={pasted}
                onChange={(event) => {
                  const replaced = pasteReplacedRef.current ?? undefined
                  pasteReplacedRef.current = null
                  const edit = clampEdit(event.target.value, pasted, PASTE_MAX, replaced)
                  setPasteCaret(edit.caret === null ? null : { at: edit.caret })
                  setPasted(edit.text)
                  noteCut('paste', edit.text !== event.target.value)
                }}
                onFocus={(event) => keepInView(event.currentTarget)}
                onBlur={endKeepInView}
                rows={6}
                disabled={sending}
                spellCheck={false}
                autoCapitalize="off"
                autoCorrect="off"
                aria-describedby={`${pasteId}-note`}
                placeholder="Paste your code or the error message here."
                className={`app-control mt-2 block w-full font-mono text-sm leading-6 ${FIELD_SCROLL_MARGIN}`}
              />
              <div id={`${pasteId}-note`} className="mt-1 flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1 text-xs text-ink-muted">
                <p>Sent with your message.</p>
                <p className="tabular-nums">{messageCharacterCount(pasted).toLocaleString()}/{PASTE_MAX.toLocaleString()}</p>
              </div>
              <div role="status" data-study-helper-cut="paste">
                {cutOff.paste && <p className="mt-1 text-xs leading-5 text-ink-secondary">{cutOffNote(PASTE_MAX)} If the error is at the end, paste just that part.</p>}
              </div>
            </div>
          </div>
        ) : null}
        <div ref={actionsRef} data-study-helper-actions className="mt-3 flex flex-wrap items-center gap-2">
          {!pasteOpen && !pasted && !card && (
            <Button variant="secondary" onClick={openPaste} disabled={sending}>
              <Code2 className="h-4 w-4" aria-hidden="true" />Add code or an error
            </Button>
          )}
          <Button type="submit" className="ml-auto" disabled={sending || !draft.trim()}><Send className="h-4 w-4" aria-hidden="true" />Send</Button>
        </div>
        <p ref={reminderRef} data-study-helper-reminder className="mt-2 text-xs leading-5 text-ink-muted">{panel.disclosure.reminder}</p>
      </form>
      {ask?.route === 'help_request' ? (
        <StudyHelperAskLeon
          sectionRef={askLeonRef}
          cohortId={cohortId}
          blockId={blockId}
          threadId={ask.threadId}
          exerciseLabel={ask.exerciseLabel}
          openRequestId={ask.openRequestId}
          instructorName={ask.instructorName}
          prominent={askProminent}
          onSent={(data) => setPanel((current) => current && current.ask_leon && { ...current, ask_leon: { ...current.ask_leon, open_help_request_id: data.help_request.id } })}
          onFieldFocus={keepInView}
          onFieldBlur={endKeepInView}
        />
      ) : ask?.route === 'course_question' ? (
        <StudyHelperCourseQuestionAsk
          sectionRef={askLeonRef}
          cohortId={cohortId}
          threadId={ask.threadId}
          exerciseLabel={ask.exerciseLabel}
          exercisePath={ask.exercisePath}
          supportInstructorId={ask.supportInstructorId}
          instructorName={ask.instructorName}
          prominent={askProminent}
        />
      ) : supportStatus === 'ended' && support?.ended_on ? (
        <StudyHelperSupportStatus
          sectionRef={askLeonRef}
          mode="ended"
          endedOn={support.ended_on}
          accessEndsOn={support.access_ends_on}
          prominent={askProminent}
        />
      ) : supportStatus === 'unavailable' ? (
        <StudyHelperSupportStatus
          sectionRef={askLeonRef}
          mode="unavailable"
          prominent={askProminent}
        />
      ) : null}
    </PanelFrame>
  )
}

// Scroll room around a focused field, for the browser's own focus scrolling
// (keepInView does the exact reveal). On a phone the margin below covers the
// count line, Send, the bottom tab bar (68px plus the safe area) and the
// keyboard inset, and the margin above clears the sticky app header. The
// lesson's sticky "Next" bar steps aside while the learner writes here
// (`data-study-helper-form`, see lib/useHelperEngagement). Desktop keeps its
// original margin.
const FIELD_SCROLL_MARGIN = 'scroll-mb-24 max-lg:scroll-mt-16 max-lg:scroll-mb-[calc(10rem+var(--keyboard-inset,0px)+env(safe-area-inset-bottom,0px))]'

function cutOffNote(max: number) {
  return `That was longer than ${max.toLocaleString()} characters, so the end was cut off.`
}

function ArrivalNote({ kind, children }: { kind: 'paste' | 'signin'; children: ReactNode }) {
  return (
    <p data-hint-arrival={kind} className="mb-3 flex gap-2 rounded-xl border border-line bg-surface-sunken p-3 text-sm text-ink-secondary">
      <Info className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
      <span className="min-w-0 break-words">{children}</span>
    </p>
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
