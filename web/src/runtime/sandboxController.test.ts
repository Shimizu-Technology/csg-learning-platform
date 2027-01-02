// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { framePolicy } from './frameDocument'
import { createSandboxController, type SandboxRunRequest } from './sandboxController'

const BASE = 'https://class.test/assets/runtime/x/abc/'
const entry = (language: string, worker: string, wasm?: string) => ({ folder: `assets/runtime/${language}/abc/`, worker, wasm })
const frames = () => [...document.querySelectorAll<HTMLIFrameElement>('iframe[data-runtime-kind]')]
const kinds = () => frames().map(frame => frame.dataset.runtimeKind)

function program(language: SandboxRunRequest['language'], id: string, content = '1', mode: SandboxRunRequest['mode'] = 'interactive'): SandboxRunRequest {
  return { id, language, mode, entryPath: 'main', files: [{ path: 'main', content }], limits: { executionMs: 3000, startupMs: 30_000, outputChars: 1000 } }
}
const CHECK = { code: 'assert true', readsError: false }

function reply(frame: HTMLIFrameElement, data: unknown, source: Window | null = frame.contentWindow, origin = 'null') {
  window.dispatchEvent(new MessageEvent('message', { data, source, origin }))
}
const event = (id: string, data: object) => ({ v: 1, t: 'event', id, event: { id, ...data } })
const finished = (id: string, outcome = 'ok') => event(id, { type: 'finished', outcome, exitCode: 0, stdout: '', stderr: '', durationMs: 1 })
const passed = (id: string, checkId = 'k') => ({ v: 1, t: 'check_result', id, checkId, verdict: { status: 'pass', message: '' }, stdout: '' })

beforeEach(() => {
  vi.stubGlobal('__HAFA_RUNTIME_MANIFEST__', {
    python: entry('python', 'python.mjs'), 'ruby-check': entry('ruby', 'check.mjs', 'ruby.wasm'),
    'ruby-run': entry('ruby', 'run.mjs', 'ruby.wasm'), javascript: entry('javascript', 'js.mjs', 'quickjs.wasm'),
  })
  vi.stubGlobal('__HAFA_RUNTIME_FRAME_SCRIPT__', 'void "</script>"')
})
afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  document.body.replaceChildren()
})

it('gives each kind its exact policy', () => {
  const shared = (script: string) => `default-src 'none'; base-uri 'none'; form-action 'none'; script-src 'nonce-n' 'wasm-unsafe-eval'${script}; connect-src ${BASE}; worker-src blob:`
  expect(framePolicy('python', BASE, 'n')).toBe(shared(` ${BASE}pyodide.asm.mjs`))
  expect(framePolicy('ruby-check', BASE, 'n')).toBe(shared(''))
  expect(framePolicy('ruby-run', BASE, 'n')).toBe(shared(" 'unsafe-eval'"))
  expect(framePolicy('javascript', BASE, 'n')).toBe(shared(''))
})

it('puts only fixed code in a frame that allows scripts and nothing else', () => {
  createSandboxController({ language: 'ruby', instanceId: 'one', purpose: 'learner' }).run(program('ruby', 'r1', 'SECRET_LEARNER_TEXT'), () => {})
  const [frame] = frames()
  expect(frame.getAttribute('sandbox')).toBe('allow-scripts')
  expect(frame.referrerPolicy).toBe('no-referrer')
  expect(frame.srcdoc).not.toContain('SECRET_LEARNER_TEXT')
  expect(frame.srcdoc.match(/<\/script/g)).toHaveLength(1)
})

it('makes ruby-run only for a learner’s own Run', () => {
  for (const purpose of ['learner', 'staff'] as const) {
    for (const language of ['python', 'ruby', 'javascript'] as const) {
      for (const mode of ['interactive', 'oneshot'] as const) {
        for (const action of ['run', 'check'] as const) {
          const controller = createSandboxController({ language, instanceId: 'one', purpose })
          if (action === 'run') controller.run(program(language, 'r1', '1', mode), () => {})
          else void controller.check(program(language, 'r1', '1', mode), CHECK, 'k')
          const allowed = purpose === 'learner' && language === 'ruby' && mode === 'interactive' && action === 'run'
          expect(kinds().includes('ruby-run'), `${purpose} ${language} ${mode} ${action}`).toBe(allowed)
          controller.dispose()
        }
      }
    }
  }
})

it('accepts messages only from its own opaque frame, in the protocol, with its own id', () => {
  const on = vi.fn()
  createSandboxController({ language: 'ruby', instanceId: 'one', purpose: 'learner' }).run(program('ruby', 'r1'), on)
  const [frame] = frames()
  const started = event('r1', { type: 'started', bootId: 'b' })
  reply(frame, started, window)
  reply(frame, started, frame.contentWindow, location.origin)
  for (const bad of [null, { ...started, id: 'old' }, { ...started, extra: 1 }, { ...started, v: 2 }, event('r1', { type: 'started', bootId: 7 }), passed('r1')]) reply(frame, bad)
  expect(on).not.toHaveBeenCalled()
  reply(frame, started)
  expect(on).toHaveBeenCalledExactlyOnceWith(started.event)
})

it('keeps two exercises on one page apart', () => {
  const [one, two] = [vi.fn(), vi.fn()]
  const first = createSandboxController({ language: 'python', instanceId: 'one', purpose: 'learner' })
  const second = createSandboxController({ language: 'python', instanceId: 'two', purpose: 'learner' })
  // Even the same request id can't cross from one to the other.
  first.run(program('python', 'same'), one)
  second.run(program('python', 'same'), two)
  const [firstFrame, secondFrame] = frames()
  expect([firstFrame.dataset.runtimeInstance, secondFrame.dataset.runtimeInstance]).toEqual(['one', 'two'])
  reply(firstFrame, event('same', { type: 'started', bootId: 'b' }))
  expect(one).toHaveBeenCalledOnce()
  expect(two).not.toHaveBeenCalled()
  first.dispose()
  expect(one).toHaveBeenLastCalledWith(expect.objectContaining({ type: 'finished', outcome: 'stopped' }))
  expect(secondFrame.isConnected).toBe(true)
  reply(secondFrame, finished('same'))
  expect(two).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ outcome: 'ok' }))
})

it('reuses a learner’s frame, except for interactive Ruby', () => {
  const python = createSandboxController({ language: 'python', instanceId: 'one', purpose: 'learner' })
  python.run(program('python', 'r1'), () => {})
  const [frame] = frames()
  reply(frame, finished('r1'))
  python.run(program('python', 'r2', 'changed'), () => {})
  expect(frames()).toEqual([frame])
  python.dispose()

  const ruby = createSandboxController({ language: 'ruby', instanceId: 'two', purpose: 'learner' })
  ruby.run(program('ruby', 'r1'), () => {})
  const [rubyFrame] = frames()
  reply(rubyFrame, finished('r1'))
  expect(frames()).toEqual([])
})

it('gives staff a new frame for every run and every program', async () => {
  const staff = createSandboxController({ language: 'python', instanceId: 'one', purpose: 'staff' })
  staff.run(program('python', 'r1', 'same'), () => {})
  const [first] = frames()
  reply(first, finished('r1'))
  expect(first.isConnected).toBe(false)
  staff.run(program('python', 'r2', 'same'), () => {})
  const [second] = frames()
  expect(second).not.toBe(first)
  reply(second, finished('r2'))

  const check = async (id: string, content: string) => {
    const result = staff.check(program('python', id, content, 'oneshot'), CHECK, 'k')
    const [frame] = frames()
    reply(frame, passed(id))
    await result
    return frame
  }
  const one = await check('c1', 'submission one')
  expect(await check('c2', 'submission one')).toBe(one)
  expect(await check('c3', 'submission two')).not.toBe(one)
  expect(frames()).toHaveLength(1)
})

it('tells staff that interactive Ruby has no typed input', () => {
  const on = vi.fn()
  createSandboxController({ language: 'ruby', instanceId: 'one', purpose: 'staff' }).run(program('ruby', 'r1'), on)
  expect(kinds()).toEqual(['ruby-check'])
  reply(frames()[0], finished('r1', 'needs_input'))
  expect(on).toHaveBeenCalledExactlyOnceWith({ type: 'error', id: 'r1', kind: 'input_unsupported', message: "Typed input isn't available in staff views." })
})

it('runs requests in order and ends each one when stopped or disposed', async () => {
  const controller = createSandboxController({ language: 'javascript', instanceId: 'one', purpose: 'learner' })
  const events: string[] = []
  const on = (name: string) => (data: { type: string; outcome?: string }) => events.push(`${name}:${data.outcome ?? data.type}`)
  controller.run(program('javascript', 'r1'), on('r1'))
  const second = controller.run(program('javascript', 'r2'), on('r2'))
  controller.run(program('javascript', 'r3'), on('r3'))
  expect(frames()).toHaveLength(1)
  second.stop()
  reply(frames()[0], finished('r1'))
  const pending = controller.check(program('javascript', 'c1', '1', 'oneshot'), CHECK, 'k')
  controller.dispose()
  expect(events).toEqual(['r2:stopped', 'r1:ok', 'r3:stopped'])
  expect(await pending).toEqual({ verdict: { status: 'not_run', message: 'Stopped.' }, stdout: '' })
  expect(frames()).toEqual([])
  controller.run(program('javascript', 'r4'), on('r4'))
  expect(events.at(-1)).toBe('r4:stopped')
  expect(frames()).toEqual([])
})

it('ends a stopped run within 250 ms even if its frame never answers', () => {
  vi.useFakeTimers()
  const on = vi.fn()
  const controller = createSandboxController({ language: 'python', instanceId: 'one', purpose: 'learner' })
  const run = controller.run(program('python', 'r1'), on)
  const [frame] = frames()
  frame.onload!(new Event('load'))
  reply(frame, event('r1', { type: 'started', bootId: 'b' }))
  run.stop()
  vi.advanceTimersByTime(249)
  expect(on).toHaveBeenLastCalledWith(expect.objectContaining({ type: 'finished', outcome: 'stopped' }))
  expect(frame.isConnected).toBe(false)
})

it('reports a frame that never loads or is replaced', () => {
  vi.useFakeTimers()
  const on = vi.fn()
  createSandboxController({ language: 'ruby', instanceId: 'one', purpose: 'learner' }).run(program('ruby', 'r1'), on)
  vi.advanceTimersByTime(30_000)
  expect(on).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ type: 'error', kind: 'load_failed' }))
  const replaced = vi.fn()
  createSandboxController({ language: 'ruby', instanceId: 'two', purpose: 'learner' }).run(program('ruby', 'r2'), replaced)
  const [frame] = frames()
  frame.onload!(new Event('load'))
  frame.onload!(new Event('load'))
  expect(replaced).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ type: 'error', kind: 'load_failed' }))
  expect(frame.isConnected).toBe(false)
})

it('refuses a request its frame could not take, without making one', () => {
  const on = vi.fn()
  createSandboxController({ language: 'ruby', instanceId: 'one', purpose: 'learner' }).run(program('ruby', 'r1', '1', 'oneshot'), on)
  expect(on).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ type: 'error', kind: 'validation' }))
  expect(frames()).toEqual([])
})
