// @vitest-environment jsdom
import { deflateRawSync } from 'node:zlib'
import { act, useCallback, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { formatTime } from '../../lib/format'
import type { HintArrival } from '../../lib/hintHandoff'
import { AppErrorBoundary } from '../shared/AppErrorBoundary'
import { StudyHelperPanelArea } from './StudyHelperPanelArea'

const mocks = vi.hoisted(() => ({ getPanel: vi.fn(), accept: vi.fn(), send: vi.fn(), getTurn: vi.fn(), getThread: vi.fn() }))
vi.mock('../../lib/api', () => ({
  api: {
    getStudyHelperPanel: mocks.getPanel, acceptStudyHelperDisclosure: mocks.accept, sendStudyHelperMessage: mocks.send, getStudyHelperTurn: mocks.getTurn,
    getStudyHelperThread: mocks.getThread,
  },
}))
const analytics = vi.hoisted(() => ({ capture: vi.fn() }))
vi.mock('../../lib/analytics', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../../lib/analytics')>()),
  captureProductEvent: analytics.capture,
}))
// PostHog as the app reaches it: withPostHog runs its callback with the client,
// so an error report or event carrying the code lands in these spies.
const posthog = vi.hoisted(() => ({ captureException: vi.fn(), capture: vi.fn() }))
vi.mock('../../lib/posthogClient', () => ({ withPostHog: (run: (client: typeof posthog) => void) => run(posthog), isPostHogEnabled: true }))
// A test can hold the decoder until it lets go, to act while code is still decoding.
const decoding = vi.hoisted(() => ({ hold: null as Promise<void> | null }))
vi.mock('../../lib/hintCard', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../lib/hintCard')>()
  return {
    ...actual,
    decodeHintCard: async (payload: string) => {
      if (decoding.hold) await decoding.hold
      return actual.decodeHintCard(payload)
    },
  }
})

const CANARY = 'CANARY7f3a'
const disclosure = { version: '2026-12-07', text: 'This is an AI helper.', reminder: 'AI helper: hints, not answers.', acknowledged: true }
const traceback = `Traceback (most recent call last):\n  File "main.py", line 2, in <module>\n    print(${CANARY})\nNameError: name '${CANARY}' is not defined`
const markup = '<img src=x onerror="alert(1)"> **bold** [link](https://example.com)'
const payload = {
  v: 1,
  files: [{ path: 'expense_summary.py', content: `total = 0\nprint(${CANARY})\n# ${markup}\n` }, { path: 'helpers.py', content: 'def add(a, b):\n    return a + b\n' }],
  omitted: ['data/big.csv'],
  run: { at: '2026-12-06T10:15:00Z', status: 'error', output: traceback, outputTrimmed: true },
  changedSinceRun: true,
}
const encode = (value: unknown) => `z.${deflateRawSync(Buffer.from(JSON.stringify(value))).toString('base64url')}`

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>
let consoles: ReturnType<typeof vi.spyOn>[] = []
const removed = vi.fn()
// Each uncaught error or rejection, with its message and stack.
const windowErrors: string[] = []
const onWindowError = (event: Event) => {
  const reason = event instanceof ErrorEvent ? event.error ?? event.message : (event as PromiseRejectionEvent).reason
  windowErrors.push(reason instanceof Error ? `${reason.message}\n${reason.stack}` : String(reason))
}

beforeEach(() => {
  Object.values(mocks).forEach((mock) => mock.mockReset())
  analytics.capture.mockReset()
  posthog.captureException.mockReset()
  posthog.capture.mockReset()
  removed.mockReset()
  decoding.hold = null
  windowErrors.length = 0
  window.addEventListener('error', onWindowError)
  window.addEventListener('unhandledrejection', onWindowError)
  consoles = [vi.spyOn(console, 'error'), vi.spyOn(console, 'warn'), vi.spyOn(console, 'log')]
  sessionStorage.clear()
  localStorage.clear()
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
  Element.prototype.scrollIntoView = vi.fn()
  mocks.getPanel.mockResolvedValue({ data: { available: true, disclosure, message_max: 1500, thread: null, earlier_threads: [] }, error: null, status: 200 })
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
  window.removeEventListener('error', onWindowError)
  window.removeEventListener('unhandledrejection', onWindowError)
  consoles.forEach((spy) => spy.mockRestore())
})

// The panel area as LessonView holds it: Remove drops the arrival, through a
// stable callback as LessonView's closeArrival is.
function Arrived({ initial }: { initial?: HintArrival }) {
  const [arrival, setArrival] = useState(initial)
  const drop = useCallback(() => { removed(); setArrival(undefined) }, [])
  return (
    <AppErrorBoundary>
      <StudyHelperPanelArea block={{ id: 7, body: '', study_helper_panel: 'available' }} cohortId={3} savedData={false} helpAt="top" arrival={arrival} onArrivalClosed={drop} />
    </AppErrorBoundary>
  )
}

async function arrive(arrival?: HintArrival) {
  await act(async () => root.render(<Arrived initial={arrival} />))
  // The decoder chunk loads and inflates asynchronously.
  await vi.waitFor(() => expect(host.querySelector('[data-hint-card], [data-hint-arrival]') ?? (arrival?.kind === 'attached' ? null : true)).not.toBeNull())
}

const card = () => host.querySelector('[data-hint-card]')
const button = (name: string) => [...host.querySelectorAll('button')].find((node) => node.textContent === name)
const pasteBox = () => host.querySelector<HTMLTextAreaElement>('#hint-helper-code-7')

async function type(text: string, box: HTMLTextAreaElement = host.querySelector('textarea')!) {
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
  await act(async () => {
    setter.call(box, text)
    box.dispatchEvent(new Event('input', { bubbles: true }))
  })
}

async function submit() {
  await act(async () => host.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
}

function storage(store: Storage) {
  return Array.from({ length: store.length }, (_, index) => [store.key(index), store.getItem(store.key(index)!)])
}

// Every way the page could have let the code out before Send: a request, an
// analytics event, an error report, a console line, browser storage or an
// uncaught error. Errors are written out with their message and stack, which
// JSON.stringify alone would turn into {}.
function leaks() {
  return JSON.stringify([
    mocks.getPanel.mock.calls, mocks.accept.mock.calls, mocks.getTurn.mock.calls, mocks.getThread.mock.calls,
    analytics.capture.mock.calls, posthog.captureException.mock.calls, posthog.capture.mock.calls,
    consoles.map((spy) => spy.mock.calls), storage(localStorage), storage(sessionStorage), windowErrors,
  ], (_key, value) => (value instanceof Error ? `${value.name}: ${value.message}\n${value.stack}` : value))
}

function expectNoLeak() {
  expect(windowErrors).toEqual([])
  expect(posthog.captureException).not.toHaveBeenCalled()
  expect(leaks()).not.toContain(CANARY)
}

it('shows the file count, the last run time and its error, and a note that the code changed after the run', async () => {
  await arrive({ kind: 'attached', payload: encode(payload) })
  expect(card()?.querySelector('[data-hint-card-summary]')?.textContent).toBe(`Your code from Hafa Code · 2 files · last run ${formatTime('2026-12-06T10:15:00Z')}: NameError: name '${CANARY}' is not defined`)
  expect(card()?.querySelector('[data-hint-card-changed]')?.textContent).toBe('You changed the code after that run.')
  // The card sits under the heading, ahead of the conversation and the message box.
  expect(host.querySelector('#hint-helper-7')?.nextElementSibling).toBe(card())
  // With code attached there is no second code field.
  expect(button('Add code or an error')).toBeUndefined()
  expect(pasteBox()).toBeNull()
})

it('says "ran with no errors" for a clean run and "Not run yet in this session" with no run', async () => {
  await arrive({ kind: 'attached', payload: encode({ ...payload, files: payload.files.slice(0, 1), run: { at: '2026-12-06T10:15:00Z', status: 'ok', output: 'Total: 3\n' }, changedSinceRun: false }) })
  expect(card()?.querySelector('[data-hint-card-summary]')?.textContent).toBe(`Your code from Hafa Code · 1 file · last run ${formatTime('2026-12-06T10:15:00Z')}: ran with no errors`)
  expect(card()?.querySelector('[data-hint-card-changed]')).toBeNull()
  await act(async () => root.unmount())
  root = createRoot(host)
  await arrive({ kind: 'attached', payload: encode({ ...payload, run: null }) })
  expect(card()?.querySelector('[data-hint-card-summary]')?.textContent).toBe('Your code from Hafa Code · 2 files · Not run yet in this session')
  expect(card()?.querySelector('[data-hint-card-changed]')).toBeNull()
})

it('opens to exactly what Send attaches, as plain text: no HTML, no markdown, no links', async () => {
  await arrive({ kind: 'attached', payload: encode(payload) })
  const toggle = button('Show code')!
  expect(toggle.getAttribute('aria-expanded')).toBe('false')
  expect(host.textContent).not.toContain('print(')
  await act(async () => toggle.click())
  expect(button('Hide code')?.getAttribute('aria-expanded')).toBe('true')
  const shown = [...card()!.querySelectorAll('pre')].map((node) => node.textContent)
  expect(shown).toEqual([payload.files[0].content, payload.files[1].content, traceback])
  expect(card()!.textContent).toContain('expense_summary.py')
  expect(card()!.textContent).toContain('Left out to stay under the size limit: data/big.csv')
  expect(card()!.textContent).toContain('Last run output (the end only)')
  expect(card()!.textContent).toContain('Attached code from a link. Check that it\'s yours before you send.')
  // The markup is characters on the page, never elements.
  expect(card()!.querySelector('img, a, strong, script')).toBeNull()
  expect(card()!.innerHTML).toContain('&lt;img src=x onerror="alert(1)"&gt;')
  expectNoLeak()
})

it('sends the code and run only at Send, in the turn body, and keeps the card for the next message', async () => {
  await arrive({ kind: 'attached', payload: encode(payload) })
  expect(mocks.send).not.toHaveBeenCalled()
  expectNoLeak()

  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'completed' }, screen_found: [], thread: { id: 5, messages: [] } }, error: null, status: 200 })
  await type('why does this fail?')
  await submit()
  expect(mocks.send).toHaveBeenCalledTimes(1)
  const [request] = mocks.send.mock.calls[0]
  // As the disclosure says: the code and run output, nothing else from the link.
  expect(request.code).toEqual({
    source: 'handoff',
    files: payload.files,
    run: { at: '2026-12-06T10:15:00Z', status: 'error', output: traceback },
  })
  expect(JSON.stringify(request)).not.toMatch(/omitted|big\.csv|changedSinceRun|outputTrimmed/)
  // Only the turn body carried it.
  expectNoLeak()
  expect(card()).not.toBeNull()

  await type('and now?')
  await submit()
  expect(mocks.send.mock.calls[1][0].code).toEqual(request.code)
})

it('Remove drops the card and its code, and brings back the paste option', async () => {
  await arrive({ kind: 'attached', payload: encode(payload) })
  await act(async () => button('Remove')!.click())
  expect(removed).toHaveBeenCalledTimes(1)
  expect(card()).toBeNull()
  expect(host.textContent).not.toContain(CANARY)
  expect(button('Add code or an error')).toBeDefined()

  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'completed' }, screen_found: [], thread: { id: 5, messages: [] } }, error: null, status: 200 })
  await type('a general question')
  await submit()
  expect(mocks.send.mock.calls[0][0]).not.toHaveProperty('code')
})

it('New question drops the card and its code, so the next turn goes without it', async () => {
  const earlier = { id: 5, messages: [
    { id: 1, role: 'student', kind: 'student', created_at: '2026-12-07T01:00:00Z', body: 'Why?', expired: false },
    { id: 2, role: 'assistant', kind: 'reply', created_at: '2026-12-07T01:00:01Z', body: 'What did you try?', expired: false },
  ] }
  mocks.getPanel.mockResolvedValue({ data: { available: true, disclosure, message_max: 1500, thread: earlier, earlier_threads: [] }, error: null, status: 200 })
  await arrive({ kind: 'attached', payload: encode(payload) })
  expect(card()).not.toBeNull()

  await act(async () => button('New question')!.click())
  expect(removed).toHaveBeenCalledTimes(1)
  expect(card()).toBeNull()
  expect(host.textContent).not.toContain(CANARY)
  expect(button('Add code or an error')).toBeDefined()

  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'completed' }, screen_found: [], thread: { id: 6, messages: [] } }, error: null, status: 200 })
  await type('a different problem', host.querySelector<HTMLTextAreaElement>('#hint-helper-message-7')!)
  await submit()
  const [request] = mocks.send.mock.calls[0]
  expect(request).not.toHaveProperty('code')
  expect(request).not.toHaveProperty('thread_id')
  expect(JSON.stringify(mocks.send.mock.calls)).not.toContain(CANARY)
  expectNoLeak()
})

it('New question while the code is still decoding drops it, so the card never appears and the next turn goes without it', async () => {
  const thread = { id: 5, messages: [
    { id: 1, role: 'student', kind: 'student', created_at: '2026-12-07T01:00:00Z', body: 'Why?', expired: false },
    { id: 2, role: 'assistant', kind: 'reply', created_at: '2026-12-07T01:00:01Z', body: 'What did you try?', expired: false },
  ] }
  mocks.getPanel.mockResolvedValue({ data: { available: true, disclosure, message_max: 1500, thread, earlier_threads: [] }, error: null, status: 200 })
  let release = () => {}
  decoding.hold = new Promise<void>((resolve) => { release = resolve })
  await act(async () => root.render(<Arrived initial={{ kind: 'attached', payload: encode(payload) }} />))
  await vi.waitFor(() => expect(button('New question')).toBeDefined())
  expect(card()).toBeNull()

  await act(async () => button('New question')!.click())
  expect(removed).toHaveBeenCalledTimes(1)
  await act(async () => { release(); await decoding.hold })
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })
  expect(card()).toBeNull()
  expect(host.textContent).not.toContain(CANARY)

  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'completed' }, screen_found: [], thread: { id: 6, messages: [] } }, error: null, status: 200 })
  await type('a different problem', host.querySelector<HTMLTextAreaElement>('#hint-helper-message-7')!)
  await submit()
  expect(mocks.send.mock.calls[0][0]).not.toHaveProperty('code')
  expect(JSON.stringify(mocks.send.mock.calls)).not.toContain(CANARY)
  expectNoLeak()
})

it.each([
  ['undecodable', 'z.not-a-payload'],
  ['over the bounds', encode({ ...payload, files: [{ path: 'a.py', content: `${CANARY}${'x'.repeat(8_000)}` }] })],
  ['malformed JSON', `z.${deflateRawSync(Buffer.from(`{"v":1,"files":[{"path":"${CANARY}"`)).toString('base64url')}`],
])('asks for a paste with the field open when the code is %s, and reports nothing', async (_case, encoded) => {
  await arrive({ kind: 'attached', payload: encoded })
  await vi.waitFor(() => expect(host.querySelector('[data-hint-arrival="paste"]')).not.toBeNull())
  expect(host.querySelector('[data-hint-arrival="paste"]')?.textContent).toBe("Couldn't attach your code. Paste it below.")
  expect(card()).toBeNull()
  expect(pasteBox()).not.toBeNull()
  expect(host.textContent).not.toContain(CANARY)
  expectNoLeak()
})

it('asks for a paste with the field open when no code came along, and sends a paste as pasted code', async () => {
  await arrive({ kind: 'paste' })
  expect(host.querySelector('[data-hint-arrival="paste"]')?.textContent).toBe("Couldn't attach your code. Paste it below.")
  expect(pasteBox()).not.toBeNull()
  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'completed' }, screen_found: [], thread: { id: 5, messages: [] } }, error: null, status: 200 })
  await type('print(totl)', pasteBox()!)
  await type('why?', host.querySelector<HTMLTextAreaElement>('#hint-helper-message-7')!)
  await submit()
  expect(mocks.send.mock.calls[0][0].code).toEqual({ source: 'paste', files: [{ path: 'pasted', content: 'print(totl)' }], run: null })
})

it('shows the card before the disclosure is accepted, and sends nothing until Send', async () => {
  mocks.getPanel.mockResolvedValue({ data: { available: true, disclosure: { ...disclosure, acknowledged: false }, message_max: 1500, thread: null, earlier_threads: [] }, error: null, status: 200 })
  await arrive({ kind: 'attached', payload: encode(payload) })
  expect(card()).not.toBeNull()
  mocks.accept.mockResolvedValue({ data: { disclosure }, error: null })
  await act(async () => button('I understand, use the hint helper')!.click())
  expect(card()).not.toBeNull()
  expect(mocks.send).not.toHaveBeenCalled()
  expectNoLeak()
})
