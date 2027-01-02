import type { FrameKind, FrameMessage } from '@shimizu/hafa-runtime/frame-protocol'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { createFrameRuntime } from './frameRuntime'

const ASSETS = { indexURL: 'https://class.test/assets/runtime/python/abc/' }
const languageOf = { python: 'python', 'ruby-check': 'ruby', 'ruby-run': 'ruby', javascript: 'javascript' } as const

function request(kind: FrameKind, id: string, extra = {}) {
  return {
    id, language: languageOf[kind], mode: kind === 'ruby-check' ? 'oneshot' : 'interactive', entryPath: 'main', files: [{ path: 'main', content: '1' }],
    limits: { executionMs: 3000, startupMs: 30_000, outputChars: 100 }, ...extra,
  }
}
const run = (kind: FrameKind, id = 'r1', extra = {}) => ({ v: 1, t: 'run', id, request: request(kind, id, extra) })
const check = (kind: FrameKind, id = 'c1') => ({
  v: 1, t: 'check', id, checkId: 'k1', check: { code: 'assert true', readsError: false }, request: request(kind, id, { mode: 'oneshot' }),
})
const event = (id: string, data: object) => ({ v: 1, t: 'event', id, event: { id, ...data } })
const started = (id = 'r1') => event(id, { type: 'started', bootId: 'b' })
const finished = (id = 'r1') => event(id, { type: 'finished', outcome: 'ok', exitCode: 0, stdout: 'hi', stderr: '', durationMs: 1 })
const verdict = (id = 'c1', extra = {}) => ({ v: 1, t: 'check_result', id, checkId: 'k1', verdict: { status: 'pass', message: '' }, stdout: '', ...extra })

async function frame(kind: FrameKind) {
  const sent: FrameMessage[] = []
  const workers: { postMessage: ReturnType<typeof vi.fn>; terminate: ReturnType<typeof vi.fn>; say(data: unknown): void; crash(): void }[] = []
  const runtime = createFrameRuntime({
    kind, assets: ASSETS, post: message => sent.push(message),
    openWorker: async (say, crash) => {
      const worker = { postMessage: vi.fn(), terminate: vi.fn(), say, crash }
      workers.push(worker)
      return worker
    },
  })
  const receive = async (data: unknown) => {
    runtime.receive(data)
    await vi.advanceTimersByTimeAsync(0)
  }
  return { runtime, sent, workers, receive }
}

beforeEach(() => void vi.useFakeTimers())
afterEach(() => void vi.useRealTimers())

it('gives every run and check its own assets, whatever the host sends', async () => {
  for (const message of [run('python', 'r1', { assets: { indexURL: 'https://evil.test/' } }), check('python', 'r1')]) {
    const { receive, workers } = await frame('python')
    await receive(message)
    expect(workers[0].postMessage.mock.calls[0][0].request.assets).toEqual(ASSETS)
  }
})

it('drops and counts messages with extra keys, missing keys, wrong types or an unknown version', async () => {
  const { runtime, receive, workers } = await frame('python')
  const good = run('python')
  const bad = [
    null, 'run', [], { ...good, v: 2 }, { ...good, t: 'eval' }, { ...good, extra: 1 }, { ...good, id: 'other' }, { v: 1, t: 'run', id: 'r1' },
    run('python', 'r1', { language: 'ruby' }), run('python', 'r1', { files: 'main' }), run('python', 'r1', { stdin: 'typed' }),
  ]
  for (const message of bad) await receive(message)
  expect(workers).toHaveLength(0)
  expect(runtime.dropped).toBe(bad.length)
})

it('never lets ruby-run take a check or report a verdict', async () => {
  const { runtime, receive, sent, workers } = await frame('ruby-run')
  await receive(check('ruby-run'))
  expect(workers).toHaveLength(0)
  await receive(run('ruby-run'))
  workers[0].say(started())
  workers[0].say(verdict('r1'))
  workers[0].say({ v: 1, t: 'hello', id: 'r1' })
  expect(sent).toEqual([started()])
  expect(runtime.dropped).toBe(3)
})

it('ends a run once and relays nothing after it', async () => {
  const { receive, sent, workers } = await frame('javascript')
  await receive(run('javascript'))
  workers[0].say(event('r1', { type: 'output', stream: 'stdout', text: 'too early' }))
  workers[0].say(started())
  workers[0].say(started())
  workers[0].say(event('r1', { type: 'output', stream: 'stdout', text: 'hi' }))
  workers[0].say(event('old', { type: 'output', stream: 'stdout', text: 'stale' }))
  workers[0].say(finished())
  workers[0].say(finished())
  workers[0].say(event('r1', { type: 'output', stream: 'stdout', text: 'late' }))
  expect(sent.map(message => message.t === 'event' && message.event.type)).toEqual(['started', 'output', 'finished'])
})

it('sends a check no events and exactly one result, for its own checkId', async () => {
  const { receive, sent, workers } = await frame('ruby-check')
  await receive(check('ruby-check'))
  workers[0].say({ t: 'check_started', id: 'c1' })
  workers[0].say(started('c1'))
  workers[0].say(verdict('c1', { checkId: 'other' }))
  workers[0].say(verdict('c1', { stdout: 'x'.repeat(150) }))
  workers[0].say(verdict())
  expect(sent).toEqual([verdict('c1', { stdout: 'x'.repeat(100) })])
})

it('stops a run or a check at once, then takes no more requests', async () => {
  const running = await frame('python')
  await running.receive(run('python'))
  running.workers[0].say(started())
  running.workers[0].say(event('r1', { type: 'output', stream: 'stdout', text: 'partial' }))
  await running.receive({ v: 1, t: 'stop', id: 'another' })
  expect(running.workers[0].terminate).not.toHaveBeenCalled()
  await running.receive({ v: 1, t: 'stop', id: 'r1' })
  expect(running.workers[0].terminate).toHaveBeenCalledOnce()
  expect(running.sent.at(-1)).toMatchObject({ t: 'event', event: { type: 'finished', outcome: 'stopped', stdout: 'partial' } })
  const count = running.sent.length
  running.workers[0].say(finished())
  await running.receive(run('python', 'r2'))
  expect(running.sent).toHaveLength(count)
  expect(running.workers).toHaveLength(1)

  const checking = await frame('javascript')
  await checking.receive(check('javascript'))
  await checking.receive({ v: 1, t: 'stop', id: 'c1' })
  expect(checking.workers[0].terminate).toHaveBeenCalledOnce()
  expect(checking.sent).toEqual([verdict('c1', { verdict: { status: 'not_run', message: 'Stopped.' } })])
})

it('times the program, not the download, and pauses while it waits for input', async () => {
  const { receive, sent, workers } = await frame('ruby-run')
  await receive(run('ruby-run'))
  await vi.advanceTimersByTimeAsync(29_000)
  workers[0].say(started())
  await vi.advanceTimersByTimeAsync(2000)
  await receive({ v: 1, t: 'stdin', id: 'r1', value: 'too early' })
  workers[0].say(event('r1', { type: 'input_request', prompt: '' }))
  await vi.advanceTimersByTimeAsync(60_000)
  expect(sent).toHaveLength(2)
  await receive({ v: 1, t: 'stdin', id: 'r1', value: 'Lina' })
  expect(workers[0].postMessage.mock.calls.slice(1)).toEqual([[{ v: 1, t: 'stdin', id: 'r1', value: 'Lina' }]])
  await vi.advanceTimersByTimeAsync(999)
  expect(sent).toHaveLength(2)
  await vi.advanceTimersByTimeAsync(2)
  expect(sent.at(-1)).toMatchObject({ event: { type: 'timeout', phase: 'execution', limitMs: 3000 } })
  expect(workers[0].terminate).toHaveBeenCalledOnce()
})

it('reports a runtime that never starts, and a check that never ends', async () => {
  const slow = await frame('python')
  await slow.receive(run('python'))
  await vi.advanceTimersByTimeAsync(30_000)
  expect(slow.sent).toMatchObject([{ event: { type: 'timeout', phase: 'startup', limitMs: 30_000 } }])

  const endless = await frame('javascript')
  await endless.receive(check('javascript'))
  endless.workers[0].say({ t: 'check_started', id: 'c1' })
  await vi.advanceTimersByTimeAsync(6000)
  expect(endless.sent).toMatchObject([{ t: 'check_result', verdict: { status: 'timeout' } }])
})

it('enforces the output limit itself when the worker does not', async () => {
  const { receive, sent, workers } = await frame('ruby-run')
  await receive(run('ruby-run'))
  workers[0].say(started())
  for (let i = 0; i < 3; i += 1) workers[0].say(event('r1', { type: 'output', stream: 'stdout', text: 'x'.repeat(50) }))
  expect(sent.at(-1)).toMatchObject({ event: { type: 'finished', outcome: 'output_limit' } })
  expect(workers[0].terminate).toHaveBeenCalledOnce()
})

it('reports a worker that fails, then starts a new one only if the frame is still usable', async () => {
  const { receive, sent, workers } = await frame('python')
  await receive(run('python'))
  workers[0].crash()
  expect(sent).toMatchObject([{ event: { type: 'error', kind: 'load_failed' } }])

  const idle = await frame('python')
  await idle.receive({ v: 1, t: 'warmup', id: 'w1' })
  idle.workers[0].say({ v: 1, t: 'ready', id: 'w1', kind: 'python', bootId: 'b' })
  expect(idle.sent).toMatchObject([{ t: 'ready' }])
  idle.workers[0].crash()
  await idle.receive(run('python'))
  expect(idle.workers).toHaveLength(2)
})
