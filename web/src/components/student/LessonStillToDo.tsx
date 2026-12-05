import { ArrowRight, CheckCircle2, Circle, CircleDot, Clock3, RotateCcw } from 'lucide-react'
import type { MouseEvent } from 'react'
import { LEARNER_STATUS, type LearnerStatus } from '../../lib/learningStatus'
import { buttonClasses } from '../ui/Button'

type BlockState = 'not_started' | 'in_progress' | 'submitted' | 'redo_requested' | 'complete'

export interface LessonStepBlock {
  id: number
  block_type: string
  title?: string | null
  completion_required?: boolean
  learner_state?: BlockState
}

const KIND_LABELS: Record<string, string> = {
  text: 'Reading',
  video: 'Video',
  recording: 'Recording',
  exercise: 'Exercise',
  code_challenge: 'Exercise',
  project: 'Project',
  checkpoint: 'Check',
}

const HANDED_IN: BlockState[] = ['submitted', 'complete']

/**
 * The steps this lesson still needs, in lesson order: the blocks the server
 * counts toward finishing it (`completion_required`) that are not handed in
 * yet by the server's own block state. No completion rule lives here.
 */
export function lessonStepsLeft<T extends LessonStepBlock>(blocks: T[]): T[] {
  return blocks.filter((block) => block.completion_required && block.learner_state && !HANDED_IN.includes(block.learner_state))
}

export function lessonStepLabel(block: LessonStepBlock) {
  const kind = KIND_LABELS[block.block_type] || 'Step'
  const title = block.title?.trim()
  return title && title !== kind ? `${kind}: ${title}` : kind
}

function stateLabel(state: BlockState | undefined) {
  if (state === 'redo_requested') return LEARNER_STATUS.redo.label
  if (state === 'in_progress') return LEARNER_STATUS.in_progress.label
  return null
}

function StepIcon({ state }: { state: BlockState | undefined }) {
  if (state === 'redo_requested') return <RotateCcw className="h-4 w-4 shrink-0 text-warning-ink" aria-hidden="true" />
  if (state === 'in_progress') return <CircleDot className="h-4 w-4 shrink-0 text-primary-ink" aria-hidden="true" />
  return <Circle className="h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
}

/**
 * "Still to do in this lesson" near the top of a lesson, with a jump to the
 * next unfinished step. When nothing is left it says so in Learn's words.
 */
export function LessonStillToDo({
  blocks,
  status,
  onJump,
  showFinished = false,
}: {
  blocks: LessonStepBlock[]
  status: LearnerStatus | undefined
  onJump: (blockId: number) => void
  /** Also say when nothing is left (for layouts without a lesson status badge). */
  showFinished?: boolean
}) {
  if (!status) return null
  const left = lessonStepsLeft(blocks)
  const jump = (blockId: number) => (event: MouseEvent<HTMLAnchorElement>) => {
    event.preventDefault()
    onJump(blockId)
  }

  if (left.length === 0) {
    if (!showFinished || (status !== 'done' && status !== 'awaiting_review')) return null
    const waiting = status === 'awaiting_review'
    return (
      <p
        role="status"
        data-testid="lesson-finished"
        className={`flex items-start gap-2 rounded-xl border px-4 py-3 text-sm ${waiting ? 'border-line bg-surface-sunken text-ink-secondary' : 'border-success-line bg-success-soft text-success-ink'}`}
      >
        {waiting
          ? <Clock3 className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
          : <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />}
        <span>
          <span className="font-semibold">{LEARNER_STATUS[status].label}.</span>{' '}
          {waiting ? 'Nothing else to do in this lesson until your instructor reviews it.' : 'Nothing left to do in this lesson.'}
        </span>
      </p>
    )
  }

  const next = left[0]
  return (
    <section aria-labelledby="lesson-still-to-do" data-testid="lesson-still-to-do" className="rounded-2xl border border-line bg-surface-raised p-4">
      <div className="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1">
        <h2 id="lesson-still-to-do" className="text-sm font-semibold text-ink">Still to do in this lesson</h2>
        <span className="text-xs tabular-nums text-ink-muted">{left.length} {left.length === 1 ? 'step' : 'steps'} left</span>
      </div>
      <ol className="mt-2 divide-y divide-line">
        {left.map((block) => {
          const state = stateLabel(block.learner_state)
          return (
            <li key={block.id}>
              <a
                href={`#block-${block.id}`}
                onClick={jump(block.id)}
                className="flex min-h-11 items-center gap-3 rounded-lg py-2 text-sm text-ink hover:text-primary-ink focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-focus"
              >
                <StepIcon state={block.learner_state} />
                <span className="min-w-0 flex-1 [overflow-wrap:anywhere]">{lessonStepLabel(block)}</span>
                {state && <span className="shrink-0 text-xs text-ink-muted">{state}</span>}
              </a>
            </li>
          )
        })}
      </ol>
      <a href={`#block-${next.id}`} onClick={jump(next.id)} className={buttonClasses({ variant: 'secondary', size: 'sm', className: 'mt-2' })}>
        Go to next step
        <ArrowRight className="h-4 w-4" aria-hidden="true" />
      </a>
    </section>
  )
}
