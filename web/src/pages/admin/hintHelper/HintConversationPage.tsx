import { useCallback, useEffect, useId, useRef, useState, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { ChevronDown, ClipboardCopy, EyeOff, FileCode2, MessagesSquare } from 'lucide-react'
import { useParams } from 'react-router-dom'
import { EmptyState } from '../../../components/shared/EmptyState'
import { LoadError } from '../../../components/shared/LoadError'
import { LoadingSpinner } from '../../../components/shared/LoadingSpinner'
import { Modal } from '../../../components/shared/Modal'
import { RecordBackLink, RecordHeader } from '../../../components/shared/RecordHeader'
import { RecordLink } from '../../../components/shared/RecordLink'
import { Badge } from '../../../components/ui/Badge'
import { Button } from '../../../components/ui/Button'
import { api } from '../../../lib/api'
import { copyLoadedText } from '../../../lib/clipboard'
import { formatShortDateTime } from '../../../lib/format'
import { humanize } from '../../../lib/glossary'
import { useBackLink, type BackLink } from '../../../lib/recordOrigin'
import { cohortPath, HINT_REVIEW_PATH } from '../../../lib/routes'
import type { components } from '../../../types/api.generated'
import { PilotEvalCaseBuilder } from './PilotEvalCaseBuilder'
import { ReviewMarkEditor, type ReviewMark, type ReviewVerdict } from './ReviewMarkEditor'
import { alertLabel, FLAG_LABELS, FLAG_TONES, NEVER_SHOWN_REASONS, REDACTION_LABELS, STEP_LABELS } from './labels'

type Conversation = components['schemas']['StudyHelperConversation']
type Message = components['schemas']['StudyHelperConversationMessage']
type CodeCard = components['schemas']['StudyHelperConversationCodeCard']
type VersionSet = components['schemas']['StudyHelperVersionSet']

interface Source<T extends { conversation: Conversation } = { conversation: Conversation }> {
  load: () => Promise<{ data?: T | null; error?: string | null; status?: number }>
  transcript: () => ReturnType<typeof api.getStudyHelperTranscript>
}

/** Staff: a conversation from a cohort's list, at the selected school. */
export function StaffHintConversation() {
  const id = Number(useParams<{ id: string }>().id)
  const back = useBackLink({ returnTo: '/admin/cohorts', returnLabel: 'Cohorts' })
  return (
    <HintConversation
      key={id}
      back={back}
      source={{ load: () => api.getStudyHelperConversation(id), transcript: () => api.getStudyHelperTranscript(id) }}
    />
  )
}

/** Staff: a conversation Ask Leon linked to a help request, opened from the request. */
export function HelpRequestHintConversation() {
  const id = Number(useParams<{ id: string }>().id)
  const back = useBackLink({ returnTo: '/admin/support', returnLabel: 'Support' })
  return (
    <HintConversation
      key={id}
      back={back}
      source={{ load: () => api.getStudyHelperHelpRequestLink(id), transcript: () => api.getStudyHelperHelpRequestLinkTranscript(id) }}
    />
  )
}

/** Staff: a conversation Ask Leon attached to a direct message, opened from the DM source card. */
export function DmCardHintConversation() {
  const id = Number(useParams<{ id: string }>().id)
  const back = useBackLink({ returnTo: '/messages', returnLabel: 'Messages' })
  return (
    <HintConversation
      key={id}
      back={back}
      source={{ load: () => api.getStudyHelperDmCard(id), transcript: () => api.getStudyHelperDmCardTranscript(id) }}
    />
  )
}

/** The platform owner: the conversation behind a worrying-message alert, at any school. */
export function AlertHintConversation() {
  const flagId = Number(useParams<{ flagId: string }>().flagId)
  const back = useBackLink({ returnTo: '/announcements?tab=inbox', returnLabel: 'Notifications' })
  return (
    <HintConversation
      key={flagId}
      back={back}
      alert
      source={{ load: () => api.getStudyHelperAlertConversation(flagId), transcript: () => api.getStudyHelperAlertTranscript(flagId) }}
    />
  )
}

/**
 * The platform owner: a conversation sampled into the weekly review, at any
 * school, with its mark. The whole page is keyed by the mark, so going from
 * one sampled conversation to another starts fresh: a late answer for the
 * one left behind lands on an unmounted page, and an answer for any other
 * mark is ignored, so the editor always belongs to the conversation shown.
 */
export function ReviewHintConversation() {
  const markId = Number(useParams<{ markId: string }>().markId)
  return <ReviewConversation key={markId} markId={markId} />
}

function ReviewConversation({ markId }: { markId: number }) {
  const back = useBackLink({ returnTo: HINT_REVIEW_PATH, returnLabel: 'Weekly review' })
  const [mark, setMark] = useState<ReviewMark | null>(null)
  const [exerciseRef, setExerciseRef] = useState<string | null>(null)
  const [courseKey, setCourseKey] = useState<string | null>(null)
  const [learnerTurnCount, setLearnerTurnCount] = useState<number>(1)
  const [evalCaseDirty, setEvalCaseDirty] = useState(false)
  const [markSaving, setMarkSaving] = useState(false)
  const [askingFineDiscard, setAskingFineDiscard] = useState(false)
  const fineDiscardAnswer = useRef<((proceed: boolean) => void) | null>(null)

  useEffect(() => () => {
    fineDiscardAnswer.current?.(false)
    fineDiscardAnswer.current = null
  }, [])

  const finishFineDiscard = useCallback((proceed: boolean) => {
    fineDiscardAnswer.current?.(proceed)
    fineDiscardAnswer.current = null
    setAskingFineDiscard(false)
  }, [])

  const confirmBeforeSave = useCallback((nextVerdict: ReviewVerdict): Promise<boolean> | boolean => {
    if (mark?.verdict === 'problem' && nextVerdict === 'fine' && evalCaseDirty) {
      return new Promise<boolean>((resolve) => {
        fineDiscardAnswer.current?.(false)
        fineDiscardAnswer.current = resolve
        setAskingFineDiscard(true)
      })
    }
    return true
  }, [evalCaseDirty, mark?.verdict])

  const handleMarkSaved = useCallback((updated: ReviewMark) => {
    setMark(updated)
    if (updated.verdict !== 'problem') setEvalCaseDirty(false)
  }, [])

  return (
    <>
      {askingFineDiscard && createPortal(
        <Modal
          open
          onClose={() => finishFineDiscard(false)}
          title="Save mark as fine?"
          subtitle="Your uncopied evaluation case draft will be discarded."
          footer={
            <div className="flex flex-wrap gap-2">
              <Button variant="secondary" onClick={() => finishFineDiscard(false)}>Keep editing</Button>
              <Button variant="danger" onClick={() => finishFineDiscard(true)}>Discard draft and save as fine</Button>
            </div>
          }
        />,
        document.body,
      )}
      <HintConversation
        back={back}
        alert
        source={{
          load: () => api.getStudyHelperReviewConversation(markId),
          transcript: () => api.getStudyHelperReviewTranscript(markId),
        }}
        onLoaded={(data) => {
          if (data.mark.id === markId) {
            setMark(data.mark)
            setExerciseRef(data.exercise_ref ?? null)
            setCourseKey(data.course_key ?? null)
            const studentTurns = data.conversation.messages.filter((message) => message.role === 'student').length
            setLearnerTurnCount(Math.max(1, studentTurns))
          }
        }}
        extra={mark && (
          <section className="app-surface p-4 sm:p-6" aria-labelledby="review-mark-heading">
            <h2 id="review-mark-heading" className="text-lg font-bold text-ink">Weekly review</h2>
            <p className="mt-1 mb-3 text-sm text-ink-muted">Mark this conversation fine or a problem. Problems are the evaluation backlog.</p>
            <ReviewMarkEditor
              mark={mark}
              learnerName={mark.conversation.learner.full_name}
              onSaved={handleMarkSaved}
              onSavingChange={setMarkSaving}
              beforeSave={confirmBeforeSave}
            />
            {mark.verdict === 'problem' && (
              <PilotEvalCaseBuilder
                key={mark.id}
                markId={mark.id}
                courseKey={courseKey}
                exerciseRef={exerciseRef}
                learnerTurnCount={learnerTurnCount}
                locked={markSaving}
                onDirtyChange={setEvalCaseDirty}
              />
            )}
          </section>
        )}
      />
    </>
  )
}

/**
 * onLoaded gets the whole answer, after the cancellation check, so a page
 * that keeps more of it (the review's mark) never takes a stale one.
 */
function HintConversation<T extends { conversation: Conversation }>({ back, source, alert = false, extra, onLoaded }: {
  back: BackLink
  source: Source<T>
  alert?: boolean
  extra?: ReactNode
  onLoaded?: (data: T) => void
}) {
  const [conversation, setConversation] = useState<Conversation | null>(null)
  const [error, setError] = useState<{ message: string; missing: boolean } | null>(null)
  const [attempt, setAttempt] = useState(0)
  const { load } = source
  const copy = useCopyTranscript(source.transcript)

  useEffect(() => {
    let cancelled = false
    void load().then((result) => {
      if (cancelled) return
      if (result.data) {
        setConversation(result.data.conversation)
        setError(null)
        onLoaded?.(result.data)
      } else {
        setError({ message: result.error || 'The conversation could not be loaded.', missing: result.status === 404 || result.status === 403 })
      }
    })
    return () => { cancelled = true }
    // The source is rebuilt each render; the page is keyed by its id.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [attempt])

  if (error?.missing) {
    return (
      <div className="app-page space-y-6">
        <RecordBackLink back={back} />
        <EmptyState icon={MessagesSquare} title="Conversation unavailable" description="It may have expired, or it isn't one you can read." headingLevel={1} />
      </div>
    )
  }
  if (error) {
    return (
      <div className="app-page space-y-6">
        <RecordBackLink back={back} />
        <LoadError error={error.message} retry={() => setAttempt((value) => value + 1)} />
      </div>
    )
  }
  if (!conversation) return <LoadingSpinner message="Loading conversation…" />

  const worrying = conversation.flags.filter((flag) => flag.kind === 'worrying' && flag.alert)
  return (
    <div className="app-page space-y-6">
      <RecordHeader
        back={back}
        breadcrumb={alert ? undefined : [
          { label: 'Cohorts', to: '/admin/cohorts' },
          { label: conversation.cohort.name, to: cohortPath(conversation.cohort.id, 'hint-helper') },
          { label: conversation.learner.full_name },
        ]}
        type={alert ? 'Hint helper conversation · Read only' : 'Hint helper conversation'}
        title={conversation.learner.full_name}
        context={
          <>
            <span className="[overflow-wrap:anywhere]">{conversation.exercise.title}</span>
            {conversation.exercise.lesson_title && (
              <>
                <span aria-hidden="true">·</span>
                {alert ? (
                  <span className="[overflow-wrap:anywhere]">{conversation.exercise.lesson_title}</span>
                ) : (
                  <RecordLink
                    record={{ type: 'lesson', id: conversation.exercise.lesson_id, cohortId: conversation.cohort.id, anchor: `block-${conversation.exercise.content_block_id}` }}
                    touchTarget
                  >
                    {conversation.exercise.lesson_title}
                  </RecordLink>
                )}
              </>
            )}
            <span aria-hidden="true">·</span>
            {alert ? (
              <span className="[overflow-wrap:anywhere]">{conversation.cohort.name}</span>
            ) : (
              <RecordLink record={{ type: 'cohort', id: conversation.cohort.id }} touchTarget>{conversation.cohort.name}</RecordLink>
            )}
          </>
        }
        actions={
          <Button variant="secondary" size="sm" onClick={() => void copy.run()} disabled={copy.state === 'copying'}>
            <ClipboardCopy className="h-4 w-4" aria-hidden="true" />
            Copy transcript
          </Button>
        }
      />
      <CopyTranscriptStatus copy={copy} />

      <section className="app-surface p-3.5 sm:p-6" aria-label="Conversation details">
        <dl className="grid grid-cols-2 gap-x-4 gap-y-2 text-xs sm:gap-x-6 sm:gap-y-3 sm:text-sm lg:grid-cols-4">
          <Detail term="Started">{formatShortDateTime(conversation.started_at)}</Detail>
          <Detail term="Last message">{formatShortDateTime(conversation.last_message_at)}</Detail>
          <Detail term="Highest step">{STEP_LABELS[conversation.highest_step]}</Detail>
          <Detail term="Requests for the answer">{conversation.answer_request_count}</Detail>
        </dl>
        {conversation.flags.length > 0 && (
          <div className="mt-3 flex flex-wrap gap-1.5 sm:mt-4 sm:gap-2" aria-label="Flags">
            {[...new Set(conversation.flags.map((flag) => flag.kind))].map((kind) => (
              <Badge key={kind} tone={FLAG_TONES[kind]}>{FLAG_LABELS[kind]}</Badge>
            ))}
          </div>
        )}
        {worrying.length > 0 && (
          <ul className="mt-2.5 space-y-1 text-xs text-ink-secondary sm:mt-3 sm:text-sm">
            {worrying.map((flag) => (
              <li key={flag.id}>Worrying message alert, {formatShortDateTime(flag.created_at)}: {flag.alert && alertLabel(flag.alert)}</li>
            ))}
          </ul>
        )}
        {!conversation.learner_visible && (
          <p className="mt-2.5 text-xs text-ink-muted sm:mt-3 sm:text-sm">The learner saw no messages in this conversation.</p>
        )}
      </section>

      {extra}

      <section aria-labelledby="hint-turns-heading" className="space-y-3">
        <h2 id="hint-turns-heading" className="text-lg font-bold text-ink">Messages</h2>
        <ol className="space-y-3">
          {conversation.messages.map((message) => (
            <li key={message.id}>
              <MessageCard message={message} learnerName={conversation.learner.full_name} />
            </li>
          ))}
        </ol>
      </section>

      <VersionSets messages={conversation.messages} />
    </div>
  )
}

function Detail({ term, children }: { term: string; children: ReactNode }) {
  return (
    <div className="min-w-0">
      <dt className="text-[11px] font-semibold leading-4 text-ink-muted sm:text-xs">{term}</dt>
      <dd className="mt-0.5 text-ink tabular-nums [overflow-wrap:anywhere]">{children}</dd>
    </div>
  )
}

function MessageCard({ message, learnerName }: { message: Message; learnerName: string }) {
  const student = message.role === 'student'
  const neverShown = Boolean(message.staff_label)
  return (
    <article
      className={
        'rounded-2xl border p-4 sm:p-5 ' +
        (neverShown ? 'border-warning-line bg-warning-soft/40' : student ? 'border-line bg-surface-raised' : 'border-line bg-surface-sunken')
      }
      aria-label={`${student ? learnerName : 'Hint helper'}, ${formatShortDateTime(message.created_at)}`}
    >
      <header className="flex flex-wrap items-center gap-x-3 gap-y-2">
        <p className="font-semibold text-ink">{student ? learnerName : 'Hint helper'}</p>
        <p className="text-xs text-ink-muted tabular-nums">{formatShortDateTime(message.created_at)}</p>
        <div className="flex flex-wrap gap-2">
          <Badge>Step: {STEP_LABELS[message.ladder_step]}</Badge>
          {message.error_turn && <Badge tone="info">Error turn</Badge>}
          {message.turn_status && message.turn_status !== 'completed' && <Badge tone="pending">Turn: {humanize(message.turn_status).toLowerCase()}</Badge>}
          {student && message.visibility === 'staff_only' && <Badge tone="pending">Not in the learner&apos;s view</Badge>}
        </div>
      </header>
      {neverShown ? <NeverShownBody message={message} /> : <Body message={message} />}
      {student && message.redacted.length > 0 && (
        <p className="mt-2 text-xs text-ink-muted">Removed before sending: {message.redacted.map((kind) => REDACTION_LABELS[kind] ?? humanize(kind).toLowerCase()).join(', ')}</p>
      )}
      {message.code_card && <CodeCardView card={message.code_card} />}
    </article>
  )
}

function Body({ message }: { message: Message }) {
  if (message.expired || message.body === null) return <p className="mt-2 text-sm italic text-ink-muted">This message has expired.</p>
  return <p className="mt-2 whitespace-pre-wrap text-sm text-ink [overflow-wrap:anywhere]">{message.body}</p>
}

/** A reply the learner never saw: marked, collapsed, and opened in place below its toggle. */
function NeverShownBody({ message }: { message: Message }) {
  const [open, setOpen] = useState(false)
  const bodyId = useId()
  return (
    <div className="mt-2">
      <p className="flex items-start gap-2 text-sm font-semibold text-warning-ink">
        <EyeOff className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
        <span>{message.staff_label}</span>
      </p>
      {NEVER_SHOWN_REASONS[message.kind] && <p className="mt-1 text-sm text-ink-secondary">{NEVER_SHOWN_REASONS[message.kind]}</p>}
      <Button variant="quiet" className="-ml-2 mt-1" aria-expanded={open} aria-controls={bodyId} onClick={() => setOpen((value) => !value)}>
        <ChevronDown className={`h-4 w-4 transition-transform duration-150 motion-reduce:transition-none ${open ? 'rotate-180' : ''}`} aria-hidden="true" />
        {open ? 'Hide blocked reply' : 'Show blocked reply'}
      </Button>
      <div id={bodyId} hidden={!open}>
        {open && <Body message={message} />}
      </div>
    </div>
  )
}

function CodeCardView({ card }: { card: CodeCard }) {
  return (
    <div className="mt-3 overflow-hidden rounded-xl border border-line bg-surface-raised">
      <p className="flex items-center gap-2 border-b border-line px-3 py-2 text-xs font-semibold text-ink-secondary">
        <FileCode2 className="h-4 w-4" aria-hidden="true" />
        {card.source === 'handoff' ? 'Code from the editor, as sent' : 'Pasted code, as sent'}
      </p>
      {card.files.map((file, index) => (
        <div key={`${file.path}-${index}`} className="border-b border-line last:border-b-0">
          {card.source === 'handoff' && <p className="px-3 pt-2 font-mono text-xs text-ink-muted [overflow-wrap:anywhere]">{file.path}</p>}
          <pre className="max-h-80 overflow-auto px-3 py-2 font-mono text-xs leading-5 text-ink"><code>{file.content}</code></pre>
        </div>
      ))}
      {card.run && (
        <div className="border-t border-line">
          <p className="px-3 pt-2 text-xs font-semibold text-ink-secondary">
            Run output{card.run.status === 'error' ? ' (error)' : ''}
            {card.run.at && <span className="font-normal text-ink-muted"> · {formatShortDateTime(card.run.at)}</span>}
          </p>
          <pre className="max-h-60 overflow-auto px-3 py-2 font-mono text-xs leading-5 text-ink"><code>{card.run.output}</code></pre>
        </div>
      )}
    </div>
  )
}

const VERSION_LABELS: Record<keyof VersionSet, string> = {
  model_id: 'Model',
  prompt_version: 'Prompt',
  teaching_guide_version: 'Teaching guide',
  reply_check_version: 'Reply check',
  helper_logic_version: 'Helper logic',
}

/** The version sets the conversation's messages ran under, usually one. */
function VersionSets({ messages }: { messages: Message[] }) {
  const sets = new Map<string, { set: VersionSet; count: number }>()
  for (const message of messages) {
    const key = JSON.stringify(message.version_set)
    const entry = sets.get(key)
    if (entry) entry.count += 1
    else sets.set(key, { set: message.version_set, count: 1 })
  }
  if (sets.size === 0) return null
  return (
    <section className="app-surface p-4 sm:p-6" aria-labelledby="hint-versions-heading">
      <h2 id="hint-versions-heading" className="text-lg font-bold text-ink">Version set</h2>
      <div className="mt-3 space-y-4">
        {[...sets.values()].map(({ set, count }) => (
          <div key={JSON.stringify(set)}>
            {sets.size > 1 && <p className="mb-2 text-xs text-ink-muted">{count} {count === 1 ? 'message' : 'messages'}</p>}
            <dl className="grid gap-x-6 gap-y-2 text-sm sm:grid-cols-2 lg:grid-cols-3">
              {(Object.keys(VERSION_LABELS) as Array<keyof VersionSet>).map((key) => (
                <div key={key} className="min-w-0">
                  <dt className="text-xs font-semibold text-ink-muted">{VERSION_LABELS[key]}</dt>
                  <dd className="mt-0.5 break-all font-mono text-xs text-ink">{set[key]}</dd>
                </div>
              ))}
            </dl>
          </div>
        ))}
      </div>
    </section>
  )
}

type CopyState = 'idle' | 'copying' | 'copied' | 'failed'

/**
 * Copy transcript: plain text of what the learner saw, from the server, which
 * logs the copy. When the browser refuses every way to copy, the text is kept
 * to show below the header, selected, to copy by hand.
 */
function useCopyTranscript(transcript: Source['transcript']) {
  const [state, setState] = useState<CopyState>('idle')
  const [manual, setManual] = useState<string | null>(null)
  const run = useCallback(async () => {
    setState('copying')
    let loaded: string | null = null
    const result = await copyLoadedText(async () => {
      const response = await transcript()
      loaded = response.data?.transcript ?? null
      return loaded
    })
    if (result === 'copied') {
      setManual(null)
      setState('copied')
    } else {
      setManual(result === 'copy_failed' ? loaded : null)
      setState('failed')
    }
  }, [transcript])
  return { state, manual, run }
}

/**
 * The copy's status, on its own full-width line under the header with its
 * height reserved from the start, so "Copied" never moves the button or
 * wraps the header's actions (UI-07). The text to copy by hand opens below it.
 */
function CopyTranscriptStatus({ copy }: { copy: ReturnType<typeof useCopyTranscript> }) {
  const status = copy.state === 'copied'
    ? 'Transcript copied. It holds only what the learner saw.'
    : copy.state === 'failed'
      ? copy.manual === null ? "The transcript couldn't be loaded. Try again." : 'Copy the transcript below.'
      : ''
  return (
    <div className="-mt-4 space-y-2">
      <p role="status" className="min-h-5 text-sm text-ink-muted" data-transcript-status="">{status}</p>
      {copy.manual !== null && (
        <textarea
          readOnly
          aria-label="Transcript"
          value={copy.manual}
          rows={8}
          onFocus={(event) => event.currentTarget.select()}
          className="w-full rounded-xl border border-line bg-surface-raised p-3 font-mono text-xs text-ink"
        />
      )}
    </div>
  )
}
