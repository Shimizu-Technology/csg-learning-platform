// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { PASTE_MAX, ReplyText, StudyHelperPanel, TURN_POLL_MS, TURN_RECOVERY_MS, TURN_SETTLE_MS, clampEdit, clampToLimit, redactionNote, type HelpPlacement } from './StudyHelperPanel'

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
vi.mock('../../lib/clipboard', () => ({ copyText: vi.fn().mockResolvedValue(true) }))

const disclosure = { version: '2026-12-07', text: 'This is an AI helper. Each time you send a message, Hafa Class sends Anthropic: your message.', reminder: 'AI helper: hints, not answers.', acknowledged: false }
const student = { id: 1, role: 'student' as const, kind: 'student', created_at: '2026-12-07T01:00:00Z', body: 'Why is total None?', expired: false }
const reply = { id: 2, role: 'assistant' as const, kind: 'reply', created_at: '2026-12-07T01:00:01Z', body: 'What does `total` hold first?\n```python\nprint(total)\n```', expired: false }

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>
const onUnavailable = vi.fn()

beforeEach(() => {
  Object.values(mocks).forEach((mock) => mock.mockReset())
  analytics.capture.mockReset()
  onUnavailable.mockReset()
  sessionStorage.clear()
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
  Element.prototype.scrollIntoView = vi.fn()
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
  vi.useRealTimers()
})

const completed = (id: string, messages = [student, reply]) => ({ data: { turn: { client_request_id: id, status: 'completed' }, screen_found: [], thread: { id: 5, messages } }, error: null, status: 200 })
const running = (id: string, deadlineMs = 60_000) => ({ data: { turn: { client_request_id: id, status: 'in_progress', deadline_ms: deadlineMs }, screen_found: [], thread: null }, error: null, status: 200 })
const notFound = { data: null, error: "That message wasn't received. Send it again.", errorCode: 'turn_not_found', status: 404 }
const dropped = { data: null, error: 'Network error', errorKind: 'network' }

async function renderPanel(panel: object, helpAt: HelpPlacement = 'top') {
  mocks.getPanel.mockResolvedValue({ data: { available: true, disclosure, message_max: 1500, thread: null, earlier_threads: [], ...panel }, error: null, status: 200 })
  await act(async () => root.render(<StudyHelperPanel blockId={7} cohortId={3} helpAt={helpAt} onUnavailable={onUnavailable} />))
}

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

it('shows the disclosure until the learner accepts it, then the message box with a one-line reminder', async () => {
  await renderPanel({})
  expect(mocks.getPanel).toHaveBeenCalledWith(3, 7)
  expect(host.querySelector('[data-study-helper-disclosure]')?.textContent).toBe(disclosure.text)
  expect(host.querySelector('textarea')).toBeNull()

  mocks.accept.mockResolvedValue({ data: { disclosure: { ...disclosure, acknowledged: true } }, error: null })
  await act(async () => [...host.querySelectorAll('button')].find((button) => button.textContent === 'I understand, use the hint helper')!.click())
  expect(mocks.accept).toHaveBeenCalledWith('2026-12-07')
  expect(host.querySelector('[data-study-helper-disclosure]')).toBeNull()
  expect(host.querySelector('textarea')).not.toBeNull()
  expect(host.textContent).toContain('AI helper: hints, not answers.')
})

it('keeps the message box in view without smooth scrolling under reduced motion', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  vi.useFakeTimers()
  try {
    const original = window.matchMedia
    window.matchMedia = vi.fn((query: string) => ({ matches: query === '(prefers-reduced-motion: reduce)' })) as unknown as typeof window.matchMedia
    act(() => host.querySelector('textarea')!.dispatchEvent(new FocusEvent('focusin', { bubbles: true })))
    act(() => { vi.advanceTimersByTime(300) })
    expect(Element.prototype.scrollIntoView).toHaveBeenLastCalledWith({ block: 'center', behavior: 'auto' })
    window.matchMedia = original
  } finally {
    vi.useRealTimers()
  }
})

it('gives both fields phone scroll room for Send and the tab bar, inside the form the lesson bar steps aside for', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => [...host.querySelectorAll('button')].find((node) => node.textContent === 'Add code or an error')!.click())
  const form = host.querySelector('form')!
  expect(form.hasAttribute('data-study-helper-form')).toBe(true)
  const fields = [...form.querySelectorAll('textarea')]
  expect(fields.map((field) => field.id)).toEqual(['hint-helper-message-7', expect.stringMatching(/./)])
  for (const field of fields) {
    expect(field.classList).toContain('max-lg:scroll-mb-[calc(10rem+var(--keyboard-inset,0px)+env(safe-area-inset-bottom,0px))]')
    expect(field.classList).toContain('max-lg:scroll-mt-16')
    expect(field.classList).toContain('scroll-mb-24')
  }
  expect(form.querySelector('button[type="submit"]')!.textContent).toBe('Send')
})

it('focuses the new code box inside the tap, with no timer, so mobile Safari opens the keyboard', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  vi.useFakeTimers()
  act(() => [...host.querySelectorAll('button')].find((node) => node.textContent === 'Add code or an error')!.click())
  expect(document.activeElement).toBe(host.querySelector('#hint-helper-code-7'))
})

it('says so when accepting the notice fails, and clears it on the next try', async () => {
  await renderPanel({})
  mocks.accept.mockResolvedValueOnce({ data: null, error: 'Network error', status: 0 })
  const button = () => [...host.querySelectorAll('button')].find((node) => node.textContent === 'I understand, use the hint helper')!
  await act(async () => button().click())
  expect(mocks.getPanel).toHaveBeenCalledTimes(2)
  expect(host.querySelector('[data-study-helper-disclosure]')).not.toBeNull()
  expect(host.querySelector('[role="alert"]')?.textContent).toBe("Your answer wasn't saved. Try again.")

  mocks.accept.mockResolvedValueOnce({ data: { disclosure: { ...disclosure, acknowledged: true } }, error: null })
  await act(async () => button().click())
  expect(host.querySelector('[role="alert"]')).toBeNull()
  expect(host.querySelector('textarea')).not.toBeNull()
})

it('keeps acceptance off until the recovery read lands, so a late read can never replace a newer acceptance', async () => {
  await renderPanel({})
  const button = () => [...host.querySelectorAll('button')].find((node) => /I understand|Saving/.test(node.textContent ?? ''))!
  let recovered: (value: unknown) => void = () => {}
  mocks.getPanel.mockReturnValueOnce(new Promise((resolve) => { recovered = resolve }))
  mocks.accept.mockResolvedValueOnce({ data: null, error: 'Network error', status: 0 })
  await act(async () => button().click())

  expect(button().disabled).toBe(true)
  expect(mocks.accept).toHaveBeenCalledTimes(1)
  await act(async () => button().click())
  expect(mocks.accept).toHaveBeenCalledTimes(1)

  await act(async () => recovered({ data: { available: true, disclosure, message_max: 1500, thread: null, earlier_threads: [] }, error: null, status: 200 }))
  expect(button().disabled).toBe(false)
  mocks.accept.mockResolvedValueOnce({ data: { disclosure: { ...disclosure, acknowledged: true } }, error: null })
  await act(async () => button().click())
  expect(host.querySelector('textarea')).not.toBeNull()
})

it('drops a panel read that finishes after a newer send, so it can not clear the thread', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  let lateRead: (value: unknown) => void = () => {}
  mocks.getPanel.mockReturnValueOnce(new Promise((resolve) => { lateRead = resolve }))
  mocks.send.mockResolvedValueOnce({ data: null, error: 'Read the notice', errorCode: 'disclosure_required', status: 409 })
  await type('First?')
  await submit()
  expect(mocks.getPanel).toHaveBeenCalledTimes(2)

  mocks.send.mockResolvedValueOnce({ data: { turn: { client_request_id: 'x', status: 'completed' }, screen_found: [], thread: { id: 5, messages: [student, reply] } }, error: null, status: 200 })
  await type('Second?')
  await submit()
  expect(host.querySelectorAll('li')).toHaveLength(2)

  await act(async () => lateRead({ data: { available: true, disclosure, message_max: 1500, thread: null, earlier_threads: [] }, error: null, status: 200 }))
  expect(host.querySelectorAll('li')).toHaveLength(2)
  expect(host.querySelector('[data-study-helper-disclosure]')).toBeNull()
})

it('counts the message limit in characters, not UTF-16 units, when typing and when pasting', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  const box = () => host.querySelector('textarea')!
  expect(box().hasAttribute('maxlength')).toBe(false)

  // 1,499 letters and one emoji are 1,500 characters but 1,501 UTF-16 units: allowed.
  await type(`${'a'.repeat(1499)}\u{1F600}`)
  expect(Array.from(box().value)).toHaveLength(1500)
  expect(host.textContent).toContain('1,500/1,500')
  expect(box().value).toBe(`${'a'.repeat(1499)}\u{1F600}`)

  // One more character is refused, and it is never cut in half.
  await type(`${'a'.repeat(1499)}\u{1F600}b`)
  expect(box().value).toBe(`${'a'.repeat(1499)}\u{1F600}`)

  // A paste that doesn't fit keeps only what does, without splitting an emoji.
  await type('')
  await type(`${'a'.repeat(1499)}\u{1F600}\u{1F600}\u{1F600}`)
  expect(box().value).toBe(`${'a'.repeat(1499)}\u{1F600}`)

  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'completed' }, screen_found: [], thread: { id: 5, messages: [student, reply] } }, error: null, status: 200 })
  await submit()
  expect(mocks.send.mock.calls[0][0].message).toBe(`${'a'.repeat(1499)}\u{1F600}`)
})

it('cuts an overlong paste in the middle at the end of the pasted text', () => {
  const max = 10
  expect(clampToLimit('abcXXXXXXdef', 'abcdef', max)).toBe('abcXXXXdef')
  expect(clampToLimit('abcdefghij', 'abcdefghi', max)).toBe('abcdefghij')
  expect(clampToLimit('abcdefghijk', 'abcdefghij', max)).toBe('abcdefghij')
  expect(clampToLimit('abc\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}', '', max)).toBe('abc\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}')
})

it('keeps the original text when a paste at the limit repeats the draft prefix', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  const box = host.querySelector('textarea')!
  const original = `h${'e'.repeat(1498)}`
  await type(original)

  // Select nothing at the start, as the browser reports just before a paste, then paste "hX".
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
  await act(async () => {
    box.setSelectionRange(0, 0)
    box.dispatchEvent(new Event('beforeinput', { bubbles: true, cancelable: true }))
    setter.call(box, `hX${original}`)
    box.dispatchEvent(new Event('input', { bubbles: true }))
  })
  expect(box.value).toBe(`hh${'e'.repeat(1498)}`)
  expect(box.value.slice(2)).toBe(original.slice(1))
  expect(host.textContent).toContain('1,500/1,500')
})

it('cuts only the pasted text when it overlaps the draft, and replaces a selection', () => {
  const original = `h${'e'.repeat(1498)}`
  expect(clampToLimit(`hX${original}`, original, 1500, { start: 0, end: 0 })).toBe(`hh${'e'.repeat(1498)}`)
  // The replaced "h" frees one slot, so two characters of the pasted "hXYZ" fit.
  expect(clampToLimit(`hXYZ${original.slice(1)}`, original, 1500, { start: 0, end: 1 })).toBe(`hX${'e'.repeat(1498)}`)
  expect(clampEdit(`hX${original}`, original, 1500, { start: 0, end: 0 }).caret).toBe(1)
  // A stale selection that doesn't match the edit falls back to the changed range.
  expect(clampToLimit('abXcd', 'abcd', 4, { start: 0, end: 0 })).toBe('abcd')
})

it('shows Thinking… while a message is sent, then the whole reply in the conversation', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  let answer: (value: unknown) => void = () => {}
  mocks.send.mockReturnValue(new Promise((resolve) => { answer = resolve }))
  await type('Why is total None?')
  await submit()

  expect(host.textContent).toContain('Thinking…')
  expect(host.querySelector('textarea')!.disabled).toBe(true)
  const sent = mocks.send.mock.calls[0][0]
  expect(sent).toMatchObject({ cohort_id: 3, content_block_id: 7, message: 'Why is total None?' })
  expect(sent.client_request_id).toMatch(/\S{8,}/)

  await act(async () => answer({ data: { turn: { client_request_id: sent.client_request_id, status: 'completed' }, screen_found: [], thread: { id: 5, messages: [student, reply] } }, error: null, status: 200 }))
  expect(host.textContent).not.toContain('Thinking…')
  expect(host.querySelectorAll('li')).toHaveLength(2)
  expect(host.querySelector('pre code')?.textContent).toBe('print(total)')
  expect(host.querySelector('textarea')!.value).toBe('')

  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'completed' }, screen_found: [], thread: { id: 5, messages: [student, reply] } }, error: null, status: 200 })
  await type('And then?')
  await submit()
  expect(mocks.send.mock.calls[1][0].thread_id).toBe(5)
})

it('names what the screen found without sending, and keeps the message to edit', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'screen_blocked' }, screen_found: ['a private key or secret'], thread: null }, error: null, status: 200 })
  await type('my key')
  await submit()

  expect(host.querySelector('[role="alert"]')?.textContent).toBe("Your message wasn't sent. It looks like it includes a private key or secret. Remove that part and send it again.")
  expect(host.querySelector('textarea')!.value).toBe('my key')
})

it('a provider failure or timeout stays in the panel with the support option', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  // The timed-out send's turn reads back as interrupted: it ended without a reply.
  mocks.getTurn.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'interrupted' }, screen_found: [], thread: null }, error: null, status: 200 })
  for (const result of [
    { data: { turn: { client_request_id: 'x', status: 'provider_failed' }, screen_found: [], thread: null }, error: null, status: 200 },
    { data: null, error: 'Request timed out. Check your connection and try again.', errorKind: 'timeout' },
  ]) {
    mocks.send.mockResolvedValueOnce(result)
    await type('Why?')
    await submit()
    expect(host.querySelector('[role="alert"]')?.textContent).toContain('Your code, Run, Hafa Code and submitting still work.')
    expect(host.querySelector('[role="alert"]')?.textContent).toContain('use Ask for help at the top of this lesson to reach your instructor')
    expect(host.querySelector('textarea')!.disabled).toBe(false)
  }
  expect(onUnavailable).not.toHaveBeenCalled()
})

it('on the older lesson view the support option points below the exercise', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } }, 'below')
  mocks.send.mockResolvedValueOnce({ data: { turn: { client_request_id: 'x', status: 'provider_failed' }, screen_found: [], thread: null }, error: null, status: 200 })
  await type('Why?')
  await submit()
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('use Ask for help below to reach your instructor')
})

it('hands back to the closed state when the server says the helper is unavailable', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  mocks.send.mockResolvedValue({ data: null, error: "The hint helper isn't available for this exercise.", status: 403 })
  await type('Why?')
  await submit()
  expect(onUnavailable).toHaveBeenCalledTimes(1)
})

it('renders a reply as plain text: only code spans and fenced blocks are read', async () => {
  await act(async () => root.render(<ReplyText text={'Try <b>this</b> &amp; **that** [link](https://x.test) with `x = 1`.\n```\n<script>alert(1)</script>\n```'} />))
  expect(host.querySelector('b, strong, a, script')).toBeNull()
  expect(host.querySelector('p')?.textContent).toBe('Try <b>this</b> &amp; **that** [link](https://x.test) with x = 1.')
  expect(host.querySelector('p code')?.textContent).toBe('x = 1')
  expect(host.querySelector('pre code')?.textContent).toBe('<script>alert(1)</script>')
})

it('passes a fence label to the code view only when it names a course language, so Copy never reports reply text', async () => {
  await act(async () => root.render(<ReplyText text={'```python secret words\nprint(1)\n```\n```12345\nprint(2)\n```\n```secret python\nprint(3)\n```\n```Python\nprint(4)\n```'} />))
  const blocks = [...host.querySelectorAll('.code-block')]
  expect(blocks.map((block) => block.getAttribute('data-language'))).toEqual([null, null, null, 'python'])
  for (const button of host.querySelectorAll<HTMLButtonElement>('.code-block button')) await act(async () => button.click())

  expect(analytics.capture.mock.calls.map(([event, properties]) => [event, properties.language])).toEqual([
    ['code_block_copied', 'other'], ['code_block_copied', 'other'], ['code_block_copied', 'other'], ['code_block_copied', 'python'],
  ])
  expect(JSON.stringify(analytics.capture.mock.calls)).not.toMatch(/secret|12345/)
})

it('keeps the selection listener after a failed read removes the box and Try again brings it back', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  // The send finds the notice unaccepted; the panel read that follows fails.
  mocks.send.mockResolvedValueOnce({ data: null, error: 'Read the notice', errorCode: 'disclosure_required', status: 409 })
  mocks.getPanel.mockResolvedValueOnce({ data: null, error: 'Network error', status: 0 })
  await type('Why?')
  await submit()
  expect(host.querySelector('textarea')).toBeNull()

  mocks.getPanel.mockResolvedValueOnce({ data: { available: true, disclosure: { ...disclosure, acknowledged: true }, message_max: 1500, thread: null, earlier_threads: [] }, error: null, status: 200 })
  await act(async () => [...host.querySelectorAll('button')].find((button) => button.textContent === 'Try again')!.click())
  const box = host.querySelector('textarea')!
  const original = `h${'e'.repeat(1498)}`
  await type(original)
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
  await act(async () => {
    box.setSelectionRange(0, 0)
    box.dispatchEvent(new Event('beforeinput', { bubbles: true, cancelable: true }))
    setter.call(box, `hX${original}`)
    box.dispatchEvent(new Event('input', { bubbles: true }))
  })
  expect(box.value).toBe(`hh${'e'.repeat(1498)}`)
})

it('keeps the cursor where the learner typed when the draft is already at the limit', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  const box = host.querySelector('textarea')!
  const full = 'e'.repeat(1500)
  await type(full)
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
  await act(async () => {
    box.setSelectionRange(5, 5)
    box.dispatchEvent(new Event('beforeinput', { bubbles: true, cancelable: true }))
    setter.call(box, `${full.slice(0, 5)}X${full.slice(5)}`)
    box.setSelectionRange(6, 6)
    box.dispatchEvent(new Event('input', { bubbles: true }))
  })
  expect(box.value).toBe(full)
  expect([box.selectionStart, box.selectionEnd]).toEqual([5, 5])
})

it('sends once for a double click', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  mocks.send.mockImplementation((request) => Promise.resolve(completed(request.client_request_id)))
  await type('Why is total None?')
  await act(async () => {
    const form = host.querySelector('form')!
    form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  })
  expect(mocks.send).toHaveBeenCalledTimes(1)
  expect(host.querySelectorAll('li')).toHaveLength(2)
})

it('when a send loses its answer, shows Thinking… until the turn ends, then the reply once', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  vi.useFakeTimers()
  mocks.send.mockResolvedValueOnce(dropped)
  mocks.getTurn.mockImplementationOnce((id) => Promise.resolve(running(id))).mockImplementationOnce((id) => Promise.resolve(completed(id)))
  await type('Why is total None?')
  await submit()
  const id = mocks.send.mock.calls[0][0].client_request_id
  expect(mocks.getTurn).toHaveBeenCalledExactlyOnceWith(id, expect.any(AbortSignal))
  expect(host.textContent).toContain('Thinking…')
  expect(host.querySelector('textarea')!.disabled).toBe(true)

  await act(async () => { await vi.advanceTimersByTimeAsync(TURN_POLL_MS) })
  expect(mocks.getTurn).toHaveBeenCalledTimes(2)
  expect(host.textContent).not.toContain('Thinking…')
  expect([...host.querySelectorAll('li')].map((item) => item.textContent)).toEqual([`You:${student.body}`, expect.stringContaining('Hint helper:')])
  expect(mocks.send).toHaveBeenCalledTimes(1)
  expect(sessionStorage.length).toBe(0)
})

it('sends a lost request once more under the same id when the server never received it', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  mocks.send.mockResolvedValueOnce(dropped).mockImplementationOnce((request) => Promise.resolve(completed(request.client_request_id)))
  mocks.getTurn.mockResolvedValueOnce(notFound)
  await type('Why is total None?')
  await submit()

  expect(mocks.send).toHaveBeenCalledTimes(2)
  expect(mocks.send.mock.calls[1][0]).toEqual(mocks.send.mock.calls[0][0])
  expect(host.querySelectorAll('li')).toHaveLength(2)
})

it('after a reload mid-turn, shows Thinking… and then the saved reply once', async () => {
  sessionStorage.setItem('csg-study-helper-turn:3:7', JSON.stringify({ id: 'turn-before-reload', at: Date.now() }))
  mocks.getTurn.mockResolvedValueOnce(running('turn-before-reload'))
  vi.useFakeTimers()
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => { await vi.advanceTimersByTimeAsync(0) })
  expect(mocks.getTurn).toHaveBeenCalledWith('turn-before-reload', expect.any(AbortSignal))
  expect(host.textContent).toContain('Thinking…')

  mocks.getTurn.mockResolvedValueOnce(completed('turn-before-reload'))
  await act(async () => { await vi.advanceTimersByTimeAsync(TURN_POLL_MS) })
  expect(host.textContent).not.toContain('Thinking…')
  expect(host.querySelectorAll('li')).toHaveLength(2)
  expect(mocks.send).not.toHaveBeenCalled()
  expect(sessionStorage.getItem('csg-study-helper-turn:3:7')).toBeNull()
})

it('after a reload, a reply the panel already shows is not shown twice', async () => {
  sessionStorage.setItem('csg-study-helper-turn:3:7', JSON.stringify({ id: 'turn-before-reload', at: Date.now() }))
  mocks.getTurn.mockResolvedValueOnce(completed('turn-before-reload'))
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true }, thread: { id: 5, messages: [student, reply] } })
  expect(mocks.getTurn).toHaveBeenCalledTimes(1)
  expect(host.querySelectorAll('li')).toHaveLength(2)
})

it('after a reload, keeps reading a turn the server has not admitted yet, without resending, and shows its reply', async () => {
  vi.useFakeTimers()
  sessionStorage.setItem('csg-study-helper-turn:3:7', JSON.stringify({ id: 'still-queued', at: Date.now() }))
  // The original send is still waiting to be admitted: the first reads find nothing.
  mocks.getTurn.mockResolvedValueOnce(notFound).mockResolvedValueOnce(running('still-queued')).mockResolvedValueOnce(completed('still-queued'))
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => { await vi.advanceTimersByTimeAsync(0) })
  expect(host.textContent).toContain('Thinking…')
  expect(host.querySelector('[role="alert"]')).toBeNull()

  await act(async () => { await vi.advanceTimersByTimeAsync(2 * TURN_POLL_MS) })
  expect(mocks.getTurn).toHaveBeenCalledTimes(3)
  expect(host.textContent).not.toContain('Thinking…')
  expect(host.querySelectorAll('li')).toHaveLength(2)
  expect(mocks.send).not.toHaveBeenCalled()
})

it('after a reload, a turn that never appears ends with the failure notice when the window closes, and an old one is not read', async () => {
  vi.useFakeTimers()
  sessionStorage.setItem('csg-study-helper-turn:3:7', JSON.stringify({ id: 'never-arrived', at: Date.now() }))
  mocks.getTurn.mockResolvedValue(notFound)
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => { await vi.advanceTimersByTimeAsync(TURN_RECOVERY_MS - 100) })
  expect(host.textContent).toContain('Thinking…')
  expect(host.querySelector('[role="alert"]')).toBeNull()

  await act(async () => { await vi.advanceTimersByTimeAsync(100) })
  expect(host.textContent).not.toContain('Thinking…')
  expect(host.querySelector('[role="alert"]')?.textContent).toContain("The hint helper couldn't answer just now.")
  expect(mocks.send).not.toHaveBeenCalled()
  expect(sessionStorage.getItem('csg-study-helper-turn:3:7')).toBeNull()

  const reads = mocks.getTurn.mock.calls.length
  await act(async () => root.unmount())
  root = createRoot(host)
  sessionStorage.setItem('csg-study-helper-turn:3:7', JSON.stringify({ id: 'long-ago', at: Date.now() - 96_000 }))
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  expect(mocks.getTurn).toHaveBeenCalledTimes(reads)
})

it('cancels a read still out when the recovery window closes and shows the failure notice', async () => {
  vi.useFakeTimers()
  sessionStorage.setItem('csg-study-helper-turn:3:7', JSON.stringify({ id: 'slow-read', at: Date.now() - (TURN_RECOVERY_MS - 1_000) }))
  let signal: AbortSignal | undefined
  // The read never answers on its own, as a hung connection with retries would.
  mocks.getTurn.mockImplementation((_id: string, given: AbortSignal) => {
    signal = given
    return new Promise(() => {})
  })
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => { await vi.advanceTimersByTimeAsync(999) })
  expect(host.textContent).toContain('Thinking…')
  expect(signal?.aborted).toBe(false)

  await act(async () => { await vi.advanceTimersByTimeAsync(1) })
  expect(signal?.aborted).toBe(true)
  expect(host.textContent).not.toContain('Thinking…')
  expect(host.querySelector('[role="alert"]')?.textContent).toContain("The hint helper couldn't answer just now.")
  expect(host.querySelector('textarea')!.disabled).toBe(false)
})

it('cancels a resend still out when the recovery window closes', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  vi.useFakeTimers()
  let signal: AbortSignal | undefined
  mocks.send.mockResolvedValueOnce(dropped).mockImplementationOnce((_request: object, given: AbortSignal) => {
    signal = given
    return new Promise(() => {})
  })
  mocks.getTurn.mockResolvedValueOnce(notFound)
  await type('Why is total None?')
  await submit()
  expect(mocks.send).toHaveBeenCalledTimes(2)
  expect(host.textContent).toContain('Thinking…')

  await act(async () => { await vi.advanceTimersByTimeAsync(TURN_RECOVERY_MS) })
  expect(signal?.aborted).toBe(true)
  expect(host.querySelector('[role="alert"]')?.textContent).toContain("The hint helper couldn't answer just now.")
  expect(mocks.send).toHaveBeenCalledTimes(2)
})

it("keeps reading a lost answer back until the turn's server deadline, past the fallback window from the send", async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  vi.useFakeTimers()
  const sentAt = Date.now()
  // Admitted at the send with a 125-second deadline; the reply saves at 105 seconds.
  mocks.send.mockResolvedValueOnce(dropped)
  mocks.getTurn.mockImplementation((id: string) => Promise.resolve(Date.now() - sentAt >= 105_000 ? completed(id) : running(id, 125_000 - (Date.now() - sentAt))))
  await type('Why is total None?')
  await submit()
  expect(JSON.parse(sessionStorage.getItem('csg-study-helper-turn:3:7')!).until).toBe(sentAt + 125_000 + TURN_SETTLE_MS)

  await act(async () => { await vi.advanceTimersByTimeAsync(TURN_RECOVERY_MS + 1_000) })
  expect(host.textContent).toContain('Thinking…')
  expect(host.querySelector('[role="alert"]')).toBeNull()

  await act(async () => { await vi.advanceTimersByTimeAsync(10_000) })
  expect(host.textContent).not.toContain('Thinking…')
  expect(host.querySelectorAll('li')).toHaveLength(2)
  expect(sessionStorage.length).toBe(0)
})

it('after a reload, reads a turn until the server deadline it was given, and stops once that has passed', async () => {
  vi.useFakeTimers()
  const until = Date.now() + 20_000
  sessionStorage.setItem('csg-study-helper-turn:3:7', JSON.stringify({ id: 'slow-turn', at: Date.now() - TURN_RECOVERY_MS, until }))
  mocks.getTurn.mockResolvedValue(dropped)
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => { await vi.advanceTimersByTimeAsync(0) })
  expect(mocks.getTurn).toHaveBeenCalledWith('slow-turn', expect.any(AbortSignal))
  expect(host.textContent).toContain('Thinking…')

  await act(async () => { await vi.advanceTimersByTimeAsync(20_000) })
  expect(host.textContent).not.toContain('Thinking…')
  expect(host.querySelector('[role="alert"]')?.textContent).toContain("The hint helper couldn't answer just now.")
  expect(sessionStorage.getItem('csg-study-helper-turn:3:7')).toBeNull()
})

it('keeps reading a turn still missing after its resend, and shows its reply once it is admitted', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  vi.useFakeTimers()
  // The send and its resend both lose their answers while admission waits.
  mocks.send.mockResolvedValue(dropped)
  mocks.getTurn.mockResolvedValueOnce(notFound).mockResolvedValueOnce(notFound).mockResolvedValueOnce(notFound)
    .mockImplementationOnce((id: string) => Promise.resolve(running(id))).mockImplementationOnce((id: string) => Promise.resolve(completed(id)))
  await type('Why is total None?')
  await submit()
  expect(mocks.send).toHaveBeenCalledTimes(2)
  expect(host.querySelector('[role="alert"]')).toBeNull()

  await act(async () => { await vi.advanceTimersByTimeAsync(4 * TURN_POLL_MS) })
  expect(mocks.getTurn).toHaveBeenCalledTimes(5)
  expect(mocks.send).toHaveBeenCalledTimes(2)
  expect(host.querySelector('[role="alert"]')).toBeNull()
  expect(host.querySelectorAll('li')).toHaveLength(2)
})

it('a readback that brings back an earlier question takes it out of the list and lists the conversation it replaces', async () => {
  const newer = { id: 9, messages: [{ ...student, id: 11, body: 'A newer question' }, { ...reply, id: 12 }] }
  const older = { id: 5, started_at: '2026-12-07T01:00:00Z', last_message_at: '2026-12-07T01:00:01Z', message_count: 2 }
  sessionStorage.setItem('csg-study-helper-turn:3:7', JSON.stringify({ id: 'older-turn', at: Date.now() }))
  mocks.getTurn.mockResolvedValueOnce(completed('older-turn'))
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true }, thread: newer, earlier_threads: [older] })

  expect([...host.querySelectorAll('li')].map((item) => item.textContent)[0]).toBe(`You:${student.body}`)
  await act(async () => [...host.querySelectorAll('button')].find((button) => button.textContent?.startsWith('Earlier questions'))!.click())
  const listed = host.querySelector('ul[aria-label="Earlier questions"]')!
  expect(host.textContent).toContain('Earlier questions (1)')
  expect(listed.querySelectorAll(':scope > li')).toHaveLength(1)
  mocks.getThread.mockResolvedValueOnce({ data: { thread: newer }, error: null, status: 200 })
  await act(async () => listed.querySelector('button')!.click())
  expect(mocks.getThread).toHaveBeenCalledWith(9)
})

it('a reply whose fence label names an inherited Object property renders as plain code', async () => {
  const labels = ['__proto__', 'constructor', 'toString', 'hasOwnProperty']
  await act(async () => root.render(<ReplyText text={labels.map((label) => `\`\`\`${label}\nprint(1)\n\`\`\``).join('\n')} />))
  const blocks = [...host.querySelectorAll('.code-block')]
  expect(blocks).toHaveLength(4)
  expect(blocks.map((block) => block.getAttribute('data-language'))).toEqual([null, null, null, null])
  expect(blocks.map((block) => block.querySelector('pre code')?.textContent)).toEqual(['print(1)', 'print(1)', 'print(1)', 'print(1)'])
})

const pasteBox = () => host.querySelector<HTMLTextAreaElement>('#hint-helper-code-7')
const buttonNamed = (name: string) => [...host.querySelectorAll('button')].find((button) => button.textContent === name)

it('has a paste field for code or an error, sent with the message as the student\'s code and kept to change and send again', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  expect(pasteBox()).toBeNull()
  await act(async () => buttonNamed('Add code or an error')!.click())
  expect(pasteBox()).not.toBeNull()
  expect(host.querySelector('label[for="hint-helper-code-7"]')?.textContent).toBe('Your code or error')
  expect(buttonNamed('Add code or an error')).toBeUndefined()

  const code = 'total = 0\nfor item in items:\n    total + item\nprint(total)'
  mocks.send.mockImplementation(async (request: { client_request_id: string }) => completed(request.client_request_id))
  await type('Why does it print 0?')
  await type(code, pasteBox()!)
  expect(host.textContent).toContain(`${code.length}/8,000`)
  await submit()

  expect(mocks.send).toHaveBeenCalledWith(expect.objectContaining({
    message: 'Why does it print 0?',
    code: { source: 'paste', files: [{ path: 'pasted', content: code }], run: null },
  }))
  expect(host.querySelector<HTMLTextAreaElement>('#hint-helper-message-7')!.value).toBe('')
  expect(pasteBox()!.value).toBe(code)
})

it('sends no code when the paste field is blank, and Remove clears and closes it', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  mocks.send.mockImplementation(async (request: { client_request_id: string }) => completed(request.client_request_id))
  await act(async () => buttonNamed('Add code or an error')!.click())
  await type('   \n', pasteBox()!)
  await type('Where do I start?')
  await submit()
  expect(mocks.send.mock.calls[0][0]).not.toHaveProperty('code')

  await type('print(total)', pasteBox()!)
  await act(async () => buttonNamed('Remove')!.click())
  expect(pasteBox()).toBeNull()
  await type('And now?')
  await submit()
  expect(mocks.send.mock.calls[1][0]).not.toHaveProperty('code')
})

it('holds a paste to the code bound in characters', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => buttonNamed('Add code or an error')!.click())
  await type('x'.repeat(PASTE_MAX + 50), pasteBox()!)
  expect(Array.from(pasteBox()!.value)).toHaveLength(PASTE_MAX)
  expect(host.textContent).toContain('8,000/8,000')
})

it('says when a long paste was cut at the limit, and the note goes once an edit fits', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => buttonNamed('Add code or an error')!.click())
  const note = () => host.querySelector('[data-study-helper-cut="paste"]')!
  expect(note().getAttribute('role')).toBe('status')
  expect(note().textContent).toBe('')
  // Mounted before any cut and never display:none, so screen readers announce what appears in it.
  expect(note().className).not.toMatch(/hidden/)
  expect(getComputedStyle(note()).display).not.toBe('none')
  const trace = `${'File "main.py", line 3\n'.repeat(400)}TypeError: unsupported operand`
  expect(Array.from(trace).length).toBeGreaterThan(PASTE_MAX)
  await type(trace, pasteBox()!)
  expect(Array.from(pasteBox()!.value)).toHaveLength(PASTE_MAX)
  expect(note().textContent).toBe('That was longer than 8,000 characters, so the end was cut off. If the error is at the end, paste just that part.')
  expect(host.querySelector('[data-study-helper-cut="message"]')!.textContent).toBe('')
  await type('TypeError: unsupported operand', pasteBox()!)
  expect(note().textContent).toBe('')
})

it('says when the message was cut at its limit', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  const note = () => host.querySelector('[data-study-helper-cut="message"]')!
  await type('x'.repeat(1501))
  expect(note().textContent).toBe('That was longer than 1,500 characters, so the end was cut off.')
  await type('Shorter now')
  expect(note().textContent).toBe('')
})

it('Remove clears only the code box note, not the message note', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await type('x'.repeat(1501))
  await act(async () => buttonNamed('Add code or an error')!.click())
  await type('y'.repeat(PASTE_MAX + 1), pasteBox()!)
  expect(host.querySelector('[data-study-helper-cut="paste"]')!.textContent).not.toBe('')
  await act(async () => buttonNamed('Remove')!.click())
  expect(host.querySelector('[data-study-helper-cut="message"]')!.textContent).toBe('That was longer than 1,500 characters, so the end was cut off.')
})

it('cuts a paste into the code field at the cursor, even when it repeats the code\'s first characters', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => buttonNamed('Add code or an error')!.click())
  const box = pasteBox()!
  const original = `h${'e'.repeat(PASTE_MAX - 2)}`
  await type(original, box)

  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
  await act(async () => {
    box.setSelectionRange(0, 0)
    box.dispatchEvent(new Event('beforeinput', { bubbles: true, cancelable: true }))
    setter.call(box, `hX${original}`)
    box.dispatchEvent(new Event('input', { bubbles: true }))
  })
  expect(box.value).toBe(`h${original}`)
  expect(box.selectionStart).toBe(1)
})

it('names the message or code when the screen blocks a send with pasted code, and says when it is too long', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => buttonNamed('Add code or an error')!.click())
  mocks.send.mockResolvedValueOnce({ data: { turn: { client_request_id: 'x', status: 'screen_blocked' }, screen_found: ['a private key or secret'], thread: null }, error: null, status: 200 })
  await type('Why?')
  await type('-----BEGIN RSA PRIVATE KEY-----', pasteBox()!)
  await submit()
  expect(host.querySelector('[role="alert"]')?.textContent).toBe("Your message wasn't sent. It looks like your message or code includes a private key or secret. Remove that part and send it again.")
  expect(pasteBox()!.value).toBe('-----BEGIN RSA PRIVATE KEY-----')

  mocks.send.mockResolvedValueOnce({ data: { turn: { client_request_id: 'y', status: 'too_long' }, screen_found: [], thread: null }, error: null, status: 200 })
  await submit()
  expect(host.querySelector('[role="alert"]')?.textContent).toBe("That's too long for the helper. Shorten your message or the code you attached.")
})

const button = (label: string) => [...host.querySelectorAll('button')].find((item) => item.textContent?.includes(label))

it('New question clears the pasted code, so it does not go with a different problem', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true }, thread: { id: 5, messages: [student, reply] } })
  await act(async () => buttonNamed('Add code or an error')!.click())
  await type('x'.repeat(PASTE_MAX + 1), pasteBox()!)
  expect(host.querySelector('[data-study-helper-cut="paste"]')!.textContent).not.toBe('')
  await act(async () => {
    button('New question')!.click()
    await new Promise((resolve) => setTimeout(resolve, 0))
  })
  expect(pasteBox()).toBeNull()
  expect(buttonNamed('Add code or an error')).toBeDefined()
  expect(host.querySelector('[data-study-helper-cut="paste"]')).toBeNull()

  mocks.send.mockImplementation(async (request: { client_request_id: string }) => completed(request.client_request_id))
  await type('A different problem now')
  await submit()
  expect(mocks.send.mock.calls[0][0]).not.toHaveProperty('code')
})

it('on a phone, keeps the focused box with its counter above the keyboard, and Send too when it fits', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  const original = { matchMedia: window.matchMedia, viewport: window.visualViewport, scrollBy: window.scrollBy }
  const scrollBy = vi.fn()
  const listeners: Record<string, () => void> = {}
  const viewport = { offsetTop: 0, height: 380, addEventListener: (type: string, fn: () => void) => { listeners[type] = fn }, removeEventListener: vi.fn() }
  window.matchMedia = vi.fn((query: string) => ({ matches: query === '(max-width: 1023.98px)' })) as unknown as typeof window.matchMedia
  Object.defineProperty(window, 'visualViewport', { configurable: true, value: viewport })
  window.scrollBy = scrollBy as unknown as typeof window.scrollBy
  const box = host.querySelector<HTMLTextAreaElement>('#hint-helper-message-7')!
  const group = box.closest('[data-study-helper-field]')!
  expect(group.contains(host.querySelector('[data-study-helper-cut="message"]'))).toBe(true)
  const send = host.querySelector('button[type="submit"]')!
  const place = (top: number, bottom: number) => ({ top, bottom, left: 0, right: 300, width: 300, height: bottom - top, x: 0, y: top, toJSON() {} }) as DOMRect
  vi.spyOn(group, 'getBoundingClientRect').mockReturnValue(place(500, 620))
  vi.spyOn(send, 'getBoundingClientRect').mockReturnValue(place(636, 680))
  vi.useFakeTimers()
  try {
    act(() => box.focus())
    act(() => { vi.advanceTimersByTime(300) })
    // Box and Send fit in 380px: Send's bottom lands 8px above the keyboard line.
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 680 - (380 - 8), behavior: 'smooth' })
    expect(Element.prototype.scrollIntoView).not.toHaveBeenCalled()

    // A shorter visible area (the keyboard grew): the box wins over Send.
    viewport.height = 200
    vi.spyOn(group, 'getBoundingClientRect').mockReturnValue(place(150, 300))
    vi.spyOn(send, 'getBoundingClientRect').mockReturnValue(place(316, 360))
    act(() => { listeners.resize(); vi.advanceTimersByTime(20) })
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 300 - (200 - 8), behavior: 'smooth' })

    // After the box loses focus nothing moves the page.
    scrollBy.mockClear()
    act(() => box.blur())
    act(() => { listeners.resize(); vi.advanceTimersByTime(20) })
    expect(scrollBy).not.toHaveBeenCalled()
  } finally {
    vi.useRealTimers()
    window.matchMedia = original.matchMedia
    window.scrollBy = original.scrollBy
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: original.viewport })
  }
})

// A phone layout with a 380px visible area, a ResizeObserver the test can fire,
// and counts of the listeners left attached.
function phoneStage() {
  const original = { matchMedia: window.matchMedia, viewport: window.visualViewport, scrollBy: window.scrollBy, ResizeObserver: globalThis.ResizeObserver }
  const resizeListeners = new Set<() => void>()
  const viewport = {
    offsetTop: 0, height: 380,
    addEventListener: (_type: string, fn: () => void) => { resizeListeners.add(fn) },
    removeEventListener: (_type: string, fn: () => void) => { resizeListeners.delete(fn) },
  }
  const observers: { callback: () => void; targets: Element[]; connected: boolean }[] = []
  class FakeResizeObserver {
    entry: { callback: () => void; targets: Element[]; connected: boolean }
    constructor(callback: () => void) { this.entry = { callback, targets: [], connected: true }; observers.push(this.entry) }
    observe(target: Element) { this.entry.targets.push(target) }
    disconnect() { this.entry.connected = false }
  }
  const scrollBy = vi.fn()
  window.matchMedia = vi.fn((query: string) => ({ matches: query === '(max-width: 1023.98px)' })) as unknown as typeof window.matchMedia
  Object.defineProperty(window, 'visualViewport', { configurable: true, value: viewport })
  window.scrollBy = scrollBy as unknown as typeof window.scrollBy
  globalThis.ResizeObserver = FakeResizeObserver as unknown as typeof ResizeObserver
  return {
    scrollBy, resizeListeners, observers,
    restore() {
      window.matchMedia = original.matchMedia
      window.scrollBy = original.scrollBy
      globalThis.ResizeObserver = original.ResizeObserver
      Object.defineProperty(window, 'visualViewport', { configurable: true, value: original.viewport })
    },
  }
}
const rect = (top: number, bottom: number) => ({ top, bottom, left: 0, right: 300, width: 300, height: bottom - top, x: 0, y: top, toJSON() {} }) as DOMRect

it('reveals a cut-off note that appears while the box has focus, and never moves the page for the learner scrolling', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  const stage = phoneStage()
  vi.useFakeTimers()
  try {
    const box = host.querySelector<HTMLTextAreaElement>('#hint-helper-message-7')!
    const group = box.closest('[data-study-helper-field]')!
    const send = host.querySelector('button[type="submit"]')!
    const groupRect = vi.spyOn(group, 'getBoundingClientRect').mockReturnValue(rect(250, 364))
    // Send doesn't fit with the box, so the box sits just above the keyboard line (380 - 8).
    vi.spyOn(send, 'getBoundingClientRect').mockReturnValue(rect(580, 624))
    act(() => box.focus())
    act(() => { vi.advanceTimersByTime(300) })
    expect(stage.scrollBy).not.toHaveBeenCalled()
    expect(stage.observers).toHaveLength(1)
    expect(stage.observers[0].targets).toEqual([group])

    // An overlong message: the note mounts under the counter, 40px of it below the line.
    await type('x'.repeat(1501), box)
    expect(group.querySelector('[data-study-helper-cut="message"]')!.textContent).not.toBe('')
    groupRect.mockReturnValue(rect(250, 404))
    act(() => { stage.observers[0].callback(); vi.advanceTimersByTime(20) })
    expect(stage.scrollBy).toHaveBeenLastCalledWith({ top: 404 - (380 - 8), behavior: 'smooth' })

    // The learner scrolls: the group moves but doesn't grow, so nothing follows.
    stage.scrollBy.mockClear()
    groupRect.mockReturnValue(rect(400, 554))
    act(() => { stage.observers[0].callback(); vi.advanceTimersByTime(20) })
    expect(stage.scrollBy).not.toHaveBeenCalled()
  } finally {
    vi.useRealTimers()
    stage.restore()
  }
})

it('keeps one keep-in-view at a time, and leaves no timer or listener behind after unmount', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  const stage = phoneStage()
  vi.useFakeTimers()
  try {
    const box = host.querySelector<HTMLTextAreaElement>('#hint-helper-message-7')!
    expect(vi.getTimerCount()).toBe(0)
    act(() => box.focus())
    act(() => { box.dispatchEvent(new FocusEvent('focusin', { bubbles: true })) })
    act(() => { vi.advanceTimersByTime(0) }) // React's own scheduler tick, not ours
    expect(stage.resizeListeners.size).toBe(1)
    expect(stage.observers.filter((observer) => observer.connected)).toHaveLength(1)
    expect(vi.getTimerCount()).toBe(1)

    // Unmounted while focused, with no blur and no wait.
    await act(async () => root.unmount())
    expect(vi.getTimerCount()).toBe(0)
    expect(stage.resizeListeners.size).toBe(0)
    expect(stage.observers.filter((observer) => observer.connected)).toHaveLength(0)
  } finally {
    root = createRoot(host)
    vi.useRealTimers()
    stage.restore()
  }
})

it('cancels the desktop centring when the box goes away first', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  vi.useFakeTimers()
  try {
    act(() => host.querySelector<HTMLTextAreaElement>('#hint-helper-message-7')!.focus())
    act(() => { vi.advanceTimersByTime(0) }) // React's own scheduler tick, not ours
    expect(vi.getTimerCount()).toBe(1)
    await act(async () => root.unmount())
    expect(vi.getTimerCount()).toBe(0)
    vi.advanceTimersByTime(300)
    expect(Element.prototype.scrollIntoView).not.toHaveBeenCalled()
  } finally {
    root = createRoot(host)
    vi.useRealTimers()
  }
})

it('keeps Send in normal flow: no sticky row', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  const row = host.querySelector('button[type="submit"]')!.parentElement!
  expect(row.className).not.toMatch(/sticky|bottom-/)
})

it('New question sends the next message without the current thread, and lists the current one under earlier questions', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true }, thread: { id: 5, messages: [student, reply] } })
  expect(button('Earlier questions')).toBeUndefined()

  await act(async () => {
    button('New question')!.click()
    await new Promise((resolve) => setTimeout(resolve, 0))
  })
  expect(host.querySelector('[aria-label="Your conversation with the hint helper"]')).toBeNull()
  expect(button('New question')).toBeUndefined()
  expect(button('Earlier questions')?.textContent).toBe('Earlier questions (1)')
  expect(document.activeElement).toBe(host.querySelector('textarea'))

  const fresh = { ...student, id: 8, body: 'A different problem now' }
  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'completed' }, screen_found: [], thread: { id: 6, messages: [fresh, { ...reply, id: 9 }] } }, error: null, status: 200 })
  await type('A different problem now')
  await submit()
  expect(mocks.send.mock.calls[0][0]).not.toHaveProperty('thread_id')
  expect(host.textContent).toContain('A different problem now')
  expect(button('Earlier questions')?.textContent).toBe('Earlier questions (1)')

  // The next message continues the new thread.
  await type('And then?')
  await submit()
  expect(mocks.send.mock.calls[1][0]).toMatchObject({ thread_id: 6 })
})

it('lists earlier questions and opens one to reread, loading it once', async () => {
  const earlier = { id: 3, started_at: '2026-12-06T01:00:00Z', last_message_at: '2026-12-06T01:05:00Z', message_count: 2 }
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true }, thread: { id: 5, messages: [student, reply] }, earlier_threads: [earlier] })
  const toggle = button('Earlier questions (1)')!
  expect(toggle.getAttribute('aria-expanded')).toBe('false')
  await act(async () => toggle.click())
  expect(toggle.getAttribute('aria-expanded')).toBe('true')
  const item = button('Started')!
  expect(item.textContent).toContain('2 messages')

  mocks.getThread.mockResolvedValueOnce({ data: null, error: 'Network error', status: 0 })
  await act(async () => item.click())
  expect(host.textContent).toContain("That conversation couldn't load.")

  const old = { ...student, id: 11, body: 'My first question' }
  mocks.getThread.mockResolvedValueOnce({ data: { thread: { id: 3, messages: [old] } }, error: null, status: 200 })
  await act(async () => item.click())
  expect(mocks.getThread).toHaveBeenLastCalledWith(3)
  expect(item.getAttribute('aria-expanded')).toBe('true')
  expect(host.querySelector('[aria-label="Earlier conversation with the hint helper"]')?.textContent).toContain('My first question')

  await act(async () => item.click())
  expect(host.textContent).not.toContain('My first question')
  expect(mocks.getThread).toHaveBeenCalledTimes(2)
})

it('a read from before an earlier question was closed never settles its reopening', async () => {
  const earlier = { id: 3, started_at: '2026-12-06T01:00:00Z', last_message_at: '2026-12-06T01:05:00Z', message_count: 2 }
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true }, thread: { id: 5, messages: [student, reply] }, earlier_threads: [earlier] })
  await act(async () => button('Earlier questions (1)')!.click())
  const item = button('Started')!
  let failFirst: (value: unknown) => void = () => {}
  let answerSecond: (value: unknown) => void = () => {}
  mocks.getThread.mockReturnValueOnce(new Promise((resolve) => { failFirst = resolve }))
  mocks.getThread.mockReturnValueOnce(new Promise((resolve) => { answerSecond = resolve }))

  await act(async () => item.click())
  await act(async () => item.click())
  await act(async () => item.click())
  expect(mocks.getThread).toHaveBeenCalledTimes(2)

  await act(async () => failFirst({ data: null, error: 'Network error', status: 0 }))
  expect(host.textContent).not.toContain("That conversation couldn't load.")
  await act(async () => answerSecond({ data: { thread: { id: 3, messages: [{ ...student, id: 11, body: 'My first question' }] } }, error: null, status: 200 }))
  expect(host.querySelector('[aria-label="Earlier conversation with the hint helper"]')?.textContent).toContain('My first question')
})

it('notes under the learner\'s own message what the screen removed, by kind and never the text', async () => {
  const redacted = { ...student, body: 'Why does this fail? [REDACTED_SECRET]', redacted: ['secret'] }
  const expired = { ...student, id: 3, body: null, expired: true, redacted: ['url'] }
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true }, thread: { id: 5, messages: [redacted, { ...reply, redacted: [] }, expired] } })

  const notes = [...host.querySelectorAll('[data-study-helper-redaction-note]')]
  expect(notes.map((note) => note.textContent)).toEqual(['We removed something that looked like a secret before sending.'])
  expect(notes[0].closest('li')?.textContent).toContain('[REDACTED_SECRET]')
})

it('names several kinds in one sentence and nothing for none', () => {
  expect(redactionNote(['url', 'email', 'url'])).toBe('We removed a link and an email address before sending.')
  expect(redactionNote(['secret', 'url', 'full_name'])).toBe('We removed something that looked like a secret, a link and a name before sending.')
  expect(redactionNote([])).toBeNull()
})

it('lays out the message box and paste field as blocks, so no baseline gap sits under them', async () => {
  await renderPanel({ disclosure: { ...disclosure, acknowledged: true } })
  await act(async () => [...host.querySelectorAll('button')].find((item) => item.textContent?.includes('Add code or an error'))!.click())
  const boxes = [...host.querySelectorAll('textarea')]
  expect(boxes).toHaveLength(2)
  for (const box of boxes) expect(box.classList.contains('block')).toBe(true)
})

it('scrolls newly arrived worrying and ordinary replies clear of a sticky lesson bar, without scrolling on initial load or moving focus', async () => {
  const original = { matchMedia: window.matchMedia, viewport: window.visualViewport, scrollBy: window.scrollBy }
  const scrollBy = vi.fn()
  window.scrollBy = scrollBy as unknown as typeof window.scrollBy
  Object.defineProperty(window, 'visualViewport', { configurable: true, value: { offsetTop: 0, height: 844 } })
  window.matchMedia = vi.fn((query: string) => ({ matches: query === '(max-width: 1023.98px)' })) as unknown as typeof window.matchMedia
  const bar = document.createElement('nav')
  bar.className = 'lesson-action-bar hide-with-keyboard'
  bar.style.position = 'sticky'
  bar.style.opacity = '0'
  vi.spyOn(bar, 'getBoundingClientRect').mockReturnValue(rect(706, 768))
  document.body.append(bar)
  const rectSpy = vi.spyOn(HTMLLIElement.prototype, 'getBoundingClientRect').mockReturnValue(rect(565, 727))
  try {
    // Initial load with an existing thread must not scroll.
    await renderPanel({ disclosure: { ...disclosure, acknowledged: true }, thread: { id: 5, messages: [student, reply] } })
    expect(scrollBy).not.toHaveBeenCalled()

    // New worrying reply inside a thread: scrolls 29px down (727 - (706 - 8)) without moving focus.
    const worrying = { id: 10, role: 'assistant' as const, kind: 'worrying_fixed', created_at: '2026-12-07T01:00:02Z', body: 'Crisis line notice.', expired: false, redacted: [] }
    mocks.send.mockResolvedValueOnce({ data: { turn: { client_request_id: 'w1', status: 'worrying' }, screen_found: [], thread: { id: 5, messages: [student, worrying] }, fixed_text: worrying.body }, error: null, status: 200 })
    const focusBefore = document.activeElement
    await type('I need help')
    await submit()
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 727 - (706 - 8), behavior: 'smooth' })
    expect(document.activeElement).toBe(focusBefore)

    // Standalone worrying reply (when no conversation could be kept) also scrolls clear, respecting reduced motion.
    scrollBy.mockClear()
    window.matchMedia = vi.fn((query: string) => ({ matches: query === '(prefers-reduced-motion: reduce)' })) as unknown as typeof window.matchMedia
    mocks.send.mockResolvedValueOnce({ data: { turn: { client_request_id: 'w2', status: 'worrying' }, screen_found: [], thread: null, fixed_text: 'Standalone crisis line notice.' }, error: null, status: 200 })
    await type('Still struggling')
    await submit()
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 727 - (706 - 8), behavior: 'auto' })

    // Ordinary reply also scrolls clear of the sticky bar.
    scrollBy.mockClear()
    rectSpy.mockReturnValue(rect(627, 717))
    mocks.send.mockResolvedValueOnce(completed('c1', [student, { ...reply, id: 11 }]))
    await type('Why does my loop stop early?')
    await submit()
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 717 - (706 - 8), behavior: 'auto' })

    // When the composer and its action row sit under the bar after a reply, scrolls far enough to clear Send too.
    scrollBy.mockClear()
    const header = document.createElement('header')
    header.className = 'hide-with-keyboard'
    header.style.position = 'sticky'
    vi.spyOn(header, 'getBoundingClientRect').mockReturnValue(rect(0, 56))
    document.body.append(header)
    const labelSpy = vi.spyOn(HTMLLabelElement.prototype, 'getBoundingClientRect').mockReturnValue(rect(713, 732))
    const boxSpy = vi.spyOn(HTMLTextAreaElement.prototype, 'getBoundingClientRect').mockReturnValue(rect(742, 836))
    let actionsBounds = rect(868, 912)
    const actionsSpy = vi.spyOn(HTMLDivElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLDivElement) {
      if (this.hasAttribute('data-study-helper-actions')) return actionsBounds
      return rect(0, 0)
    })
    try {
      rectSpy.mockReturnValue(rect(536, 698))
      mocks.send.mockResolvedValueOnce({ data: { turn: { client_request_id: 'w3', status: 'worrying' }, screen_found: [], thread: { id: 5, messages: [student, { ...worrying, id: 12 }] }, fixed_text: worrying.body }, error: null, status: 200 })
      await type('Still feeling stuck')
      await submit()
      expect(scrollBy).toHaveBeenLastCalledWith({ top: 912 - (706 - 8), behavior: 'auto' })

      // Tall reply where reply + action row exceed the 634px reading room: falls back to clearing the box.
      scrollBy.mockClear()
      rectSpy.mockReturnValue(rect(200, 698))
      boxSpy.mockReturnValue(rect(742, 834))
      actionsBounds = rect(866, 910)
      mocks.send.mockResolvedValueOnce(completed('c2', [student, { ...reply, id: 13 }]))
      await type('Longer question')
      await submit()
      expect(scrollBy).toHaveBeenLastCalledWith({ top: 834 - (706 - 8), behavior: 'auto' })

      // Very tall reply that fills the reading room on its own: reply wins and keeps its top in view.
      scrollBy.mockClear()
      rectSpy.mockReturnValue(rect(120, 780))
      labelSpy.mockReturnValue(rect(795, 814))
      boxSpy.mockReturnValue(rect(824, 918))
      actionsBounds = rect(950, 994)
      mocks.send.mockResolvedValueOnce(completed('c3', [student, { ...reply, id: 14 }]))
      await type('Very long reply')
      await submit()
      expect(scrollBy).toHaveBeenLastCalledWith({ top: 120 - (56 + 8), behavior: 'auto' })

      // When the 3-line reminder under Send fits with the reply, scrolls far enough to clear the reminder above the sticky bar;
      // when reply + reminder exceed the 634px reading room, falls back to clearing Send (actions row).
      let reminderBounds = rect(920, 980)
      const reminderSpy = vi.spyOn(HTMLParagraphElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLParagraphElement) {
        if (this.hasAttribute('data-study-helper-reminder')) return reminderBounds
        return rect(0, 0)
      })
      try {
        scrollBy.mockClear()
        rectSpy.mockReturnValue(rect(536, 698))
        labelSpy.mockReturnValue(rect(713, 732))
        boxSpy.mockReturnValue(rect(742, 836))
        actionsBounds = rect(868, 912)
        reminderBounds = rect(920, 980)
        mocks.send.mockResolvedValueOnce(completed('c4', [student, { ...reply, id: 15 }]))
        await type('Short reply with reminder')
        await submit()
        expect(scrollBy).toHaveBeenLastCalledWith({ top: 980 - (706 - 8), behavior: 'auto' })

        // Reply + reminder (980 - 300 = 680 > 634) does not fit, but reply + actions (912 - 300 = 612 <= 634) fits: falls back to Send.
        scrollBy.mockClear()
        rectSpy.mockReturnValue(rect(300, 698))
        mocks.send.mockResolvedValueOnce(completed('c5', [student, { ...reply, id: 16 }]))
        await type('Medium reply where reminder overflows')
        await submit()
        expect(scrollBy).toHaveBeenLastCalledWith({ top: 912 - (706 - 8), behavior: 'auto' })
      } finally {
        reminderSpy.mockRestore()
      }
    } finally {
      header.remove()
      labelSpy.mockRestore()
      boxSpy.mockRestore()
      actionsSpy.mockRestore()
    }
  } finally {
    rectSpy.mockRestore()
    bar.remove()
    window.matchMedia = original.matchMedia
    window.scrollBy = original.scrollBy
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: original.viewport })
  }
})
