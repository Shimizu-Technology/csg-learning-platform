// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { ReplyText, StudyHelperPanel, clampEdit, clampToLimit, type HelpPlacement } from './StudyHelperPanel'

const mocks = vi.hoisted(() => ({ getPanel: vi.fn(), accept: vi.fn(), send: vi.fn() }))
vi.mock('../../lib/api', () => ({
  api: { getStudyHelperPanel: mocks.getPanel, acceptStudyHelperDisclosure: mocks.accept, sendStudyHelperMessage: mocks.send },
}))

const disclosure = { version: '2026-12-07', text: 'This is an AI helper. Each time you send a message, Hafa Class sends Anthropic: your message.', reminder: 'AI helper: hints, not answers.', acknowledged: false }
const student = { id: 1, role: 'student' as const, kind: 'student', created_at: '2026-12-07T01:00:00Z', body: 'Why is total None?', expired: false }
const reply = { id: 2, role: 'assistant' as const, kind: 'reply', created_at: '2026-12-07T01:00:01Z', body: 'What does `total` hold first?\n```python\nprint(total)\n```', expired: false }

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>
const onUnavailable = vi.fn()

beforeEach(() => {
  Object.values(mocks).forEach((mock) => mock.mockReset())
  onUnavailable.mockReset()
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
  Element.prototype.scrollIntoView = vi.fn()
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
})

async function renderPanel(panel: object, helpAt: HelpPlacement = 'top') {
  mocks.getPanel.mockResolvedValue({ data: { available: true, disclosure, message_max: 1500, thread: null, ...panel }, error: null, status: 200 })
  await act(async () => root.render(<StudyHelperPanel blockId={7} cohortId={3} helpAt={helpAt} onUnavailable={onUnavailable} />))
}

async function type(text: string) {
  const box = host.querySelector('textarea')!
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
    window.matchMedia = vi.fn().mockReturnValue({ matches: true }) as unknown as typeof window.matchMedia
    act(() => host.querySelector('textarea')!.dispatchEvent(new FocusEvent('focusin', { bubbles: true })))
    act(() => { vi.advanceTimersByTime(300) })
    expect(Element.prototype.scrollIntoView).toHaveBeenLastCalledWith({ block: 'center', behavior: 'auto' })
    window.matchMedia = original
  } finally {
    vi.useRealTimers()
  }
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

  await act(async () => recovered({ data: { available: true, disclosure, message_max: 1500, thread: null }, error: null, status: 200 }))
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

  await act(async () => lateRead({ data: { available: true, disclosure, message_max: 1500, thread: null }, error: null, status: 200 }))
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
  mocks.send.mockResolvedValueOnce({ data: { turn: { client_request_id: 'x', status: 'budget_stop' }, screen_found: [], thread: null }, error: null, status: 200 })
  await type('Why?')
  await submit()
  expect(host.querySelector('[role="alert"]')?.textContent).toBe('The hint helper is taking a break. Try again later, or use Ask for help below.')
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
