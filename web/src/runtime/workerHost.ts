// The shared shell of the frame workers. It loads the language runtime, removes what learner code
// has no use for, and reports in the frame protocol. Nothing it holds reaches the host page.
import type { FrameKind, FrameMessage, HostMessage } from '@shimizu/hafa-runtime/frame-protocol'
import type { CheckVerdict, RunEvent, RunRequest } from '@shimizu/hafa-runtime/protocol'
import type { StdinBridge } from '@shimizu/hafa-runtime/stdin'
import type { FrameAssets } from './frameRuntime'
import { type RequestMessage, START_FAILED } from './requestLifecycle'

export interface CheckResult { verdict: CheckVerdict; stdout: string }
export interface AuthoredCheck { code: string; readsError: boolean }

interface WorkerLanguage<Runtime> {
  kind: FrameKind
  load(assets: FrameAssets): Promise<Runtime>
  run(runtime: Runtime, request: RunRequest, context: {
    post(event: RunEvent): void
    onInputBridge(bridge: StdinBridge): void
  }): Promise<void>
  check?(runtime: Runtime, request: RunRequest, check: AuthoredCheck): Promise<CheckResult>
}

type WithAssets<T> = T extends { t: 'warmup' } ? T & { assets: FrameAssets }
  : T extends { request: unknown } ? Omit<T, 'request'> & { request: RunRequest } : never
type WorkerMessage = WithAssets<RequestMessage> | Extract<HostMessage, { t: 'stdin' }>

const MESSAGE_CHARS = 2_000

export function randomHex(bytes: number) {
  return Array.from(crypto.getRandomValues(new Uint8Array(bytes)), byte => byte.toString(16).padStart(2, '0')).join('')
}

// The frame's policy already blocks all of these. Removing them too means a program that reaches
// JavaScript finds no network, no storage and no way to start another worker.
const UNUSED_GLOBALS = [
  'Worker', 'SharedWorker', 'importScripts', 'fetch', 'XMLHttpRequest', 'WebSocket', 'WebSocketStream', 'WebTransport',
  'EventSource', 'BroadcastChannel', 'indexedDB', 'caches',
]

function removeUnusedGlobals() {
  for (const name of UNUSED_GLOBALS) {
    for (let owner: object | null = self; owner; owner = Object.getPrototypeOf(owner)) Reflect.deleteProperty(owner, name)
  }
}

export function serveLanguage<Runtime>({ kind, load, run, check }: WorkerLanguage<Runtime>) {
  const bootId = randomHex(16)
  // Bound now, so a program that replaces postMessage changes nothing here.
  const post = self.postMessage.bind(self) as (message: FrameMessage | { t: 'check_started'; id: string }) => void
  let runtime: Promise<Runtime> | undefined
  let input: { id: string; bridge: StdinBridge } | undefined

  async function serve(message: Exclude<WorkerMessage, { t: 'stdin' }>) {
    const { id } = message
    const fail = (errorKind: 'load_failed' | 'validation' | 'internal', text: string) => {
      const reason = text.slice(0, MESSAGE_CHARS)
      if (message.t === 'check') post({ v: 1, t: 'check_result', id, checkId: message.checkId, verdict: { status: 'error', message: reason }, stdout: '' })
      else post({ v: 1, t: 'event', id, event: { type: 'error', id, kind: errorKind, message: reason } })
    }
    let loaded: Runtime
    try {
      runtime ??= load(message.t === 'warmup' ? message.assets : message.request.assets)
      loaded = await runtime
    } catch {
      runtime = undefined
      return fail('load_failed', START_FAILED)
    }
    removeUnusedGlobals()
    if (message.t === 'warmup') return post({ v: 1, t: 'ready', id, kind, bootId })
    try {
      if (message.t === 'check') {
        if (!check) return fail('validation', "This runner can't check programs.")
        post({ t: 'check_started', id })
        const { verdict, stdout } = await check(loaded, message.request, message.check)
        post({
          v: 1, t: 'check_result', id, checkId: message.checkId, stdout,
          verdict: { status: verdict.status, message: verdict.message.slice(0, MESSAGE_CHARS) },
        })
      } else {
        await run(loaded, message.request, {
          post: event => post({ v: 1, t: 'event', id, event: event.type === 'started' ? { ...event, bootId } : event }),
          onInputBridge: bridge => { input = { id, bridge } },
        })
      }
    } catch (error) {
      const refused = error instanceof Error && error.name === 'RunnerValidationError'
      fail(refused ? 'validation' : 'internal', refused ? error.message : 'The code runner stopped unexpectedly. Try again.')
    }
  }

  self.onmessage = ({ data }: MessageEvent<WorkerMessage>) => {
    if (data.t !== 'stdin') void serve(data)
    else if (input?.id === data.id) input.bridge.write(data.value)
  }
}
