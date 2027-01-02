import type { CheckVerdict, RunEvent, RunRequest } from './protocol.ts'

export type FrameKind = 'python' | 'ruby-check' | 'ruby-run' | 'javascript'
export type HostRunRequest = Omit<RunRequest, 'assets'>

export type HostMessage =
  | { v: 1; t: 'warmup'; id: string }
  | { v: 1; t: 'run'; id: string; request: HostRunRequest }
  | { v: 1; t: 'check'; id: string; request: HostRunRequest; checkId: string; check: { code: string; readsError: boolean } }
  | { v: 1; t: 'stdin'; id: string; value: string }
  | { v: 1; t: 'stop'; id: string }

export type FrameMessage =
  | { v: 1; t: 'ready'; id: string; kind: FrameKind; bootId: string }
  | { v: 1; t: 'event'; id: string; event: RunEvent }
  | { v: 1; t: 'check_result'; id: string; checkId: string; verdict: CheckVerdict; stdout: string }

const ID_CHARS = 200
const STDIN_CHARS = 10_000
const EVENT_CHARS = 16_384
const VERDICT_CHARS = 2_000
/** The widest text any field may hold. Each request's own output limit is tighter. */
const TEXT_CHARS = 1_000_000

type Test = (value: unknown) => boolean
const text = (max: number): Test => value => typeof value === 'string' && value.length <= max
const id: Test = value => text(ID_CHARS)(value) && value !== ''
const oneOf = (...values: unknown[]): Test => value => values.includes(value)
const count: Test = value => typeof value === 'number' && Number.isFinite(value) && value >= 0
const integer: Test = value => Number.isSafeInteger(value)
const positive: Test = value => Number.isSafeInteger(value) && (value as number) > 0
const boolean: Test = value => typeof value === 'boolean'
const listOf = (test: Test): Test => value => Array.isArray(value) && value.every(test)

/** Exact keys: every required field passes, and nothing unlisted is present. */
function shape(required: Record<string, Test>, optional: Record<string, Test> = {}): Test {
  return value => {
    if (!value || typeof value !== 'object' || Array.isArray(value)) return false
    const data = value as Record<string, unknown>
    return Object.keys(required).every(key => Object.hasOwn(data, key) && required[key](data[key]))
      && Object.keys(data).every(key => Object.hasOwn(required, key) || (Object.hasOwn(optional, key) && optional[key](data[key])))
  }
}

const languageOf = { python: 'python', 'ruby-check': 'ruby', 'ruby-run': 'ruby', javascript: 'javascript' } as const
const file = shape({ path: text(TEXT_CHARS), content: text(2_000_000) })
const limits = shape({ executionMs: positive, startupMs: positive, outputChars: value => positive(value) && (value as number) <= TEXT_CHARS })

function request(kind: FrameKind, check: boolean): Test {
  const modes = check || kind === 'ruby-check' ? ['oneshot'] : kind === 'ruby-run' ? ['interactive'] : ['interactive', 'oneshot']
  const valid = shape(
    { id, language: oneOf(languageOf[kind]), mode: oneOf(...modes), entryPath: text(TEXT_CHARS), files: listOf(file), limits },
    { stdin: text(STDIN_CHARS) },
  )
  return value => valid(value) && !((value as HostRunRequest).mode === 'interactive' && 'stdin' in (value as object))
}

const envelope = { v: oneOf(1), id }
const acceptsInput = (kind: FrameKind) => kind === 'python' || kind === 'ruby-run'

/** Returns the message when it is one this kind of frame accepts, otherwise null. */
export function validateHostMessage(value: unknown, kind: FrameKind): HostMessage | null {
  const t = (value as { t?: unknown } | null)?.t
  let valid = false
  if (t === 'warmup' || t === 'stop') valid = shape({ ...envelope, t: oneOf(t) })(value)
  else if (t === 'stdin') valid = acceptsInput(kind) && shape({ ...envelope, t: oneOf(t), value: text(STDIN_CHARS) })(value)
  else if (t === 'run' || t === 'check') {
    const check = t === 'check'
    valid = !(check && kind === 'ruby-run')
      && shape({
        ...envelope, t: oneOf(t), request: request(kind, check),
        ...(check && { checkId: id, check: shape({ code: text(TEXT_CHARS), readsError: boolean }) }),
      })(value)
      && (value as { id: string; request: HostRunRequest }).request.id === (value as { id: string }).id
  }
  return valid ? value as HostMessage : null
}

const events: Record<RunEvent['type'], Test> = {
  started: shape({ type: oneOf('started'), id, bootId: id }),
  output: shape({ type: oneOf('output'), id, stream: oneOf('stdout', 'stderr'), text: text(EVENT_CHARS) }),
  input_request: shape({ type: oneOf('input_request'), id, prompt: text(EVENT_CHARS) }),
  finished: shape(
    {
      type: oneOf('finished'), id, outcome: oneOf('ok', 'program_error', 'stopped', 'output_limit', 'needs_input'),
      exitCode: integer, stdout: text(TEXT_CHARS), stderr: text(TEXT_CHARS), durationMs: count,
    },
    { traceback: text(TEXT_CHARS), fullTraceback: text(TEXT_CHARS), location: shape({ path: text(EVENT_CHARS), line: positive }) },
  ),
  error: shape({ type: oneOf('error'), id, kind: oneOf('load_failed', 'validation', 'input_unsupported', 'internal'), message: text(EVENT_CHARS) }),
  timeout: shape({ type: oneOf('timeout'), id, phase: oneOf('startup', 'execution'), limitMs: count }),
}

const verdict = shape({ status: oneOf('pass', 'fail', 'skip', 'not_run', 'needs_input', 'timeout', 'error'), message: text(VERDICT_CHARS) })

/** Returns the message when it is one this kind of frame may send, otherwise null. */
export function validateFrameMessage(value: unknown, kind: FrameKind): FrameMessage | null {
  const t = (value as { t?: unknown } | null)?.t
  let valid = false
  if (t === 'ready') valid = shape({ ...envelope, t: oneOf(t), kind: oneOf(kind), bootId: id })(value)
  else if (t === 'check_result') {
    valid = kind !== 'ruby-run'
      && shape({ ...envelope, t: oneOf(t), checkId: id, verdict, stdout: text(TEXT_CHARS) })(value)
  } else if (t === 'event') {
    const event = (value as { event?: { type?: unknown; id?: unknown } | null }).event
    const type = event?.type
    valid = typeof type === 'string' && Object.hasOwn(events, type)
      && (type !== 'input_request' || acceptsInput(kind))
      && shape({ ...envelope, t: oneOf(t), event: events[type as RunEvent['type']] })(value)
      && event?.id === (value as { id: unknown }).id
  }
  return valid ? value as FrameMessage : null
}
