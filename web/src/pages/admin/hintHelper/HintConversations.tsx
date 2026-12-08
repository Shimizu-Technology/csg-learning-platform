import { useCallback, useEffect, useState } from 'react'
import { ChevronLeft, ChevronRight, MessagesSquare } from 'lucide-react'
import { Link, useLocation, useSearchParams } from 'react-router-dom'
import { EmptyState } from '../../../components/shared/EmptyState'
import { LoadError } from '../../../components/shared/LoadError'
import { LoadingSpinner } from '../../../components/shared/LoadingSpinner'
import { Badge } from '../../../components/ui/Badge'
import { Button } from '../../../components/ui/Button'
import { ScrollableNavStrip } from '../../../components/ui/Motion'
import { api, type StudyHelperConversationFilter } from '../../../lib/api'
import { formatShortDateTime } from '../../../lib/format'
import { listLinkState } from '../../../lib/navigationContext'
import { hintConversationPath } from '../../../lib/routes'
import type { components } from '../../../types/api.generated'
import { FLAG_KINDS, FLAG_LABELS, FLAG_TONES, STEP_LABELS } from './labels'

type ConversationsPage = components['schemas']['StudyHelperConversationsResponse']

const FILTERS: Array<{ id: StudyHelperConversationFilter | null; label: string }> = [
  { id: null, label: 'All' },
  { id: 'flagged', label: 'Flagged' },
  ...FLAG_KINDS.map((kind) => ({ id: kind, label: FLAG_LABELS[kind] })),
]

function readFilter(value: string | null): StudyHelperConversationFilter | null {
  return FILTERS.some((filter) => filter.id === value) ? (value as StudyHelperConversationFilter) : null
}

/**
 * A cohort's hint helper conversations for staff: learner, exercise, last
 * message, message count, highest step and flags, newest first, with a filter
 * for any flag and one for each kind. The filter and page live in the address,
 * so going back from a conversation returns to the same view. Only counts and
 * labels here; opening a conversation is a logged read.
 */
export function HintConversations({ cohortId, cohortName }: { cohortId: number; cohortName: string }) {
  const location = useLocation()
  const [searchParams, setSearchParams] = useSearchParams()
  const filter = readFilter(searchParams.get('flag'))
  const page = Math.max(1, Number.parseInt(searchParams.get('page') || '1', 10) || 1)
  const [data, setData] = useState<ConversationsPage | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [attempt, setAttempt] = useState(0)

  const load = useCallback(async (signal: { cancelled: boolean }) => {
    setError(null)
    const result = await api.getStudyHelperConversations(cohortId, { flag: filter, page })
    if (signal.cancelled) return
    if (result.data) setData(result.data)
    else setError(result.error || 'The conversations could not be loaded.')
  }, [cohortId, filter, page])

  useEffect(() => {
    const signal = { cancelled: false }
    void load(signal)
    return () => { signal.cancelled = true }
  }, [load, attempt])

  function choose(next: { flag?: StudyHelperConversationFilter | null; page?: number }) {
    const params = new URLSearchParams(searchParams)
    const nextFlag = next.flag !== undefined ? next.flag : filter
    if (nextFlag) params.set('flag', nextFlag)
    else params.delete('flag')
    const nextPage = next.page ?? 1
    if (nextPage > 1) params.set('page', String(nextPage))
    else params.delete('page')
    setSearchParams(params, { replace: true, preventScrollReset: true })
  }

  const pages = data ? Math.max(1, Math.ceil(data.total_count / data.per_page)) : 1
  const count = (id: StudyHelperConversationFilter | null) => (id && data ? data.filter_counts[id] : null)
  const linkState = listLinkState(location, `${cohortName} · Hint helper`)

  return (
    <section className="app-surface overflow-hidden" aria-labelledby="hint-conversations-heading">
      <div className="border-b border-line px-4 py-4 sm:px-6">
        <h2 id="hint-conversations-heading" className="text-lg font-bold text-ink">Hint helper conversations</h2>
        <p className="mt-1 text-sm text-ink-muted">
          Every conversation learners in this cohort had with the hint helper. Opening one or copying its transcript is logged.
        </p>
      </div>
      <div className="border-b border-line px-4 py-3 sm:px-6">
        <ScrollableNavStrip label="Filter conversations" activeKey={filter ?? 'all'}>
          {FILTERS.map(({ id, label }) => {
            const active = filter === id
            const total = count(id)
            return (
              <button
                key={id ?? 'all'}
                type="button"
                aria-pressed={active}
                aria-current={active ? 'page' : undefined}
                onClick={() => choose({ flag: id })}
                className={
                  'inline-flex min-h-11 min-w-11 shrink-0 items-center justify-center gap-2 whitespace-nowrap rounded-xl px-3 text-sm font-semibold ' +
                  'transition-colors duration-150 ' +
                  (active ? 'tab-selected' : 'text-ink-secondary hover:bg-surface-sunken hover:text-ink')
                }
              >
                {label}
                {total !== null && <span className="tabular-nums text-xs font-medium opacity-80">{total}</span>}
              </button>
            )
          })}
        </ScrollableNavStrip>
      </div>

      {error && <div className="p-4 sm:p-6"><LoadError error={error} retry={() => setAttempt((value) => value + 1)} /></div>}
      {!error && !data && <LoadingSpinner message="Loading conversations…" fullScreen={false} />}
      {!error && data && data.conversations.length === 0 && (
        <EmptyState
          icon={MessagesSquare}
          title={filter ? 'No conversations with this flag' : 'No conversations yet'}
          description={filter ? 'Try another filter.' : 'Conversations appear here once learners in this cohort use the hint helper.'}
        />
      )}
      {!error && data && data.conversations.length > 0 && (
        <ul className="divide-y divide-line" aria-label="Conversations">
          {data.conversations.map((conversation) => (
            <li key={conversation.id}>
              <Link
                to={hintConversationPath(conversation.id)}
                state={linkState}
                className="block min-h-11 px-4 py-4 transition-colors duration-150 hover:bg-surface-sunken focus-visible:bg-surface-sunken sm:px-6"
              >
                <div className="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1">
                  <p className="min-w-0 font-semibold text-ink [overflow-wrap:anywhere]">{conversation.learner.full_name}</p>
                  <p className="shrink-0 text-xs text-ink-muted tabular-nums">{formatShortDateTime(conversation.last_message_at)}</p>
                </div>
                <p className="mt-0.5 text-sm text-ink-secondary [overflow-wrap:anywhere]">
                  {conversation.exercise.title}
                  {conversation.exercise.lesson_title && <span className="text-ink-muted"> · {conversation.exercise.lesson_title}</span>}
                </p>
                <div className="mt-2 flex flex-wrap items-center gap-2">
                  <Badge>{conversation.message_count} {conversation.message_count === 1 ? 'message' : 'messages'}</Badge>
                  <Badge tone={conversation.highest_step === 4 ? 'warning' : 'neutral'}>Highest step: {STEP_LABELS[conversation.highest_step]}</Badge>
                  {conversation.flags.map((kind) => (
                    <Badge key={kind} tone={FLAG_TONES[kind]}>{FLAG_LABELS[kind]}</Badge>
                  ))}
                </div>
              </Link>
            </li>
          ))}
        </ul>
      )}

      {data && pages > 1 && (
        <nav aria-label="Conversation pages" className="flex items-center justify-between gap-3 border-t border-line px-4 py-3 sm:px-6">
          <Button variant="secondary" onClick={() => choose({ page: page - 1 })} disabled={page <= 1}>
            <ChevronLeft className="h-4 w-4" aria-hidden="true" />Previous
          </Button>
          <p className="text-sm text-ink-muted tabular-nums">Page {page} of {pages}</p>
          <Button variant="secondary" onClick={() => choose({ page: page + 1 })} disabled={page >= pages}>
            Next<ChevronRight className="h-4 w-4" aria-hidden="true" />
          </Button>
        </nav>
      )}
    </section>
  )
}
