// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { StudyHelperPanel } from './StudyHelperPanel'
import type { components } from '../../types/api.generated'

type Limits = components['schemas']['StudyHelperLimits']
type Thread = components['schemas']['StudyHelperThread']

const mocks = vi.hoisted(() => ({ getPanel: vi.fn(), send: vi.fn(), getTurn: vi.fn(), ask: vi.fn() }))
vi.mock('../../lib/api', () => ({
  api: { getStudyHelperPanel: mocks.getPanel, sendStudyHelperMessage: mocks.send, getStudyHelperTurn: mocks.getTurn, askLeonFromStudyHelper: mocks.ask },
}))

const disclosure = { version: '2026-12-07', text: 'This is an AI helper.', reminder: 'AI helper: hints, not answers.', acknowledged: true }
const RESETS_AT = '2026-12-11T00:00:00+10:00'
const guided = { mode: 'available', instructor_first_name: 'Leon', ended_on: null, route: 'help_request' } as const
const limits = (state: Limits['state'] = 'open', support: Limits['support'] = guided): Limits => ({
  state, daily_limit: 30, remaining_today: state === 'daily_limit' ? 0 : 20, resets_at: RESETS_AT, resumes_on: state === 'budget_stop' ? '2027-01-01' : null, support,
})
const message = (id: number, role: 'student' | 'assistant', body: string) => ({ id, role, kind: role === 'student' ? 'student' : 'reply', created_at: '2026-12-09T01:00:00Z', body, expired: false, redacted: [] })
const conversation = (atHandoff = false): Thread => ({ id: 41, messages: [message(1, 'student', 'Why 0?'), message(2, 'assistant', 'What does total hold?')], at_handoff: atHandoff })
const PREFILL = "I'm still stuck on Sum a list after the hints."

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>

beforeEach(() => {
  Object.values(mocks).forEach((mock) => mock.mockReset())
  sessionStorage.clear()
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
  Element.prototype.scrollIntoView = vi.fn()
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
})

async function renderPanel({ limit = limits(), thread = conversation(), openRequest = null }: { limit?: Limits; thread?: Thread | null; openRequest?: number | null } = {}) {
  mocks.getPanel.mockResolvedValue({
    data: { available: true, disclosure, message_max: 1500, thread, earlier_threads: [], limits: limit, ask_leon: { exercise_label: 'Sum a list', open_help_request_id: openRequest } },
    error: null, status: 200,
  })
  await act(async () => root.render(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={vi.fn()} />))
}

const section = () => host.querySelector('[data-study-helper-ask-leon]')
// Buttons in the Ask Leon section (the hint form has its own Send).
const button = (text: string) => [...(section()?.querySelectorAll('button') ?? [])].find((item) => item.textContent === text)
const askBox = () => host.querySelector<HTMLTextAreaElement>('#hint-helper-ask-7')
const askForm = () => askBox()!.form!

async function type(box: HTMLTextAreaElement, text: string) {
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
  await act(async () => {
    setter.call(box, text)
    box.dispatchEvent(new Event('input', { bubbles: true }))
  })
}
const submit = (form: HTMLFormElement) => act(async () => { form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })) })
const asked = (outcome: 'created' | 'followed_up', id = 90) => ({ data: { help_request: { id }, outcome, replayed: false }, error: null, status: 201 })

it('is always in the panel while the course has the Support queue, labelled with the instructor, and quiet until needed', async () => {
  await renderPanel()
  expect(section()?.getAttribute('data-study-helper-ask-leon')).toBe('normal')
  expect(section()?.textContent).toContain('Still stuck? Leon can help with this exercise.')
  expect(button('Ask Leon')?.className).toContain('bg-surface-raised')
})

it('says your instructor when the instructor is unknown', async () => {
  await renderPanel({ limit: limits('open', { ...guided, instructor_first_name: null }) })
  expect(button('Ask your instructor')).toBeTruthy()
  expect(section()?.textContent).toContain('Your instructor can help')
})

it('is prominent at the hand-off step, at a limit and when the helper could not answer', async () => {
  await renderPanel({ thread: conversation(true) })
  expect(section()?.getAttribute('data-study-helper-ask-leon')).toBe('prominent')
  expect(button('Ask Leon')?.className).toContain('bg-action-primary')

  for (const state of ['daily_limit', 'budget_stop'] as const) {
    await act(async () => root.unmount())
    root = createRoot(host)
    await renderPanel({ limit: limits(state) })
    expect(section()?.getAttribute('data-study-helper-ask-leon')).toBe('prominent')
  }

  await act(async () => root.unmount())
  root = createRoot(host)
  await renderPanel()
  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'provider_failed', deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: null, limits: limits() }, error: null, status: 200 })
  await type(host.querySelector('textarea')!, 'Hint?')
  await submit(host.querySelector('form')!)
  expect(section()?.getAttribute('data-study-helper-ask-leon')).toBe('prominent')
})

it('is not offered for self-paced courses, when support has ended, or when help is not available', async () => {
  const lines: Limits['support'][] = [
    { ...guided, route: 'course_question' },
    { mode: 'ended', instructor_first_name: null, ended_on: '2026-12-01', route: null },
    { mode: 'unavailable', instructor_first_name: null, ended_on: null, route: null },
  ]
  for (const support of lines) {
    await act(async () => root.unmount())
    root = createRoot(host)
    await renderPanel({ limit: limits('daily_limit', support) })
    expect(section()).toBeNull()
  }
})

it('opens a prefilled, editable form in place and sends it with the exercise and the conversation', async () => {
  await renderPanel()
  await act(async () => button('Ask Leon')!.click())
  expect(button('Ask Leon')).toBeUndefined()
  expect(askBox()?.value).toBe(PREFILL)
  expect(section()?.textContent).toContain('Leon gets a help request about this exercise, with this conversation linked.')

  await type(askBox()!, `${PREFILL} The loop never adds.`)
  mocks.ask.mockResolvedValue(asked('created'))
  await submit(askForm())
  expect(mocks.ask).toHaveBeenCalledWith(expect.objectContaining({ cohort_id: 3, content_block_id: 7, thread_id: 41, message: `${PREFILL} The loop never adds.` }))
  expect(mocks.ask.mock.calls[0][0].client_request_id).toMatch(/^[A-Za-z0-9_-]{8,64}$/)
})

it('shows Sent in the row the buttons were in, keeping the message and note where they were', async () => {
  await renderPanel()
  await act(async () => button('Ask Leon')!.click())
  const row = button('Send')!.parentElement!
  const note = host.querySelector('#hint-helper-ask-7-note')!.textContent
  mocks.ask.mockResolvedValue(asked('created'))
  await submit(askForm())

  const sent = host.querySelector('[data-study-helper-ask-leon-sent]')!
  expect(sent.textContent).toBe('Sent. Leon has your question.')
  expect(sent.parentElement).toBe(row)
  expect(row.className).toContain('min-h-11')
  expect(askBox()?.value).toBe(PREFILL)
  expect(askBox()?.readOnly).toBe(true)
  expect(host.querySelector('#hint-helper-ask-7-note')!.textContent).toBe(note)
})

it('says a send adds to the open request, and the next ask after a send follows it up', async () => {
  await renderPanel({ openRequest: 77 })
  await act(async () => button('Ask Leon')!.click())
  expect(section()?.textContent).toContain('This adds to your open help request, with this conversation linked.')
  await act(async () => button('Cancel')!.click())

  await act(async () => root.unmount())
  root = createRoot(host)
  await renderPanel()
  await act(async () => button('Ask Leon')!.click())
  mocks.ask.mockResolvedValue(asked('created', 91))
  await submit(askForm())
  await act(async () => button('Close')!.click())
  await act(async () => button('Ask Leon')!.click())
  expect(askBox()?.value).toBe(PREFILL)
  expect(section()?.textContent).toContain('This adds to your open help request')
})

it('without a conversation, sends no thread and says nothing is linked', async () => {
  await renderPanel({ thread: null })
  await act(async () => button('Ask Leon')!.click())
  expect(section()?.textContent).toContain('Leon gets a help request about this exercise.')
  mocks.ask.mockResolvedValue(asked('created'))
  await submit(askForm())
  expect(mocks.ask.mock.calls[0][0]).not.toHaveProperty('thread_id')
})

it("keeps the message on a failure, says why, and retries the same text under the same id", async () => {
  await renderPanel()
  await act(async () => button('Ask Leon')!.click())
  mocks.ask.mockResolvedValueOnce({ data: null, error: 'Instructor support has ended for this course', status: 403 })
  await submit(askForm())
  expect(section()?.querySelector('[role="alert"]')?.textContent).toBe('Instructor support has ended for this course')
  expect(askBox()?.value).toBe(PREFILL)

  mocks.ask.mockResolvedValueOnce({ data: null, error: 'timeout', status: 0 })
  await submit(askForm())
  expect(section()?.querySelector('[role="alert"]')?.textContent).toBe("Your message wasn't sent. Try again.")
  mocks.ask.mockResolvedValueOnce(asked('created'))
  await submit(askForm())
  const ids = mocks.ask.mock.calls.map((call) => call[0].client_request_id)
  expect(new Set(ids).size).toBe(1)

  await act(async () => button('Close')!.click())
  await act(async () => button('Ask Leon')!.click())
  mocks.ask.mockResolvedValueOnce(asked('followed_up'))
  await submit(askForm())
  expect(mocks.ask.mock.calls[3][0].client_request_id).not.toBe(ids[0])
})

it('holds the message to the Support queue limit', async () => {
  await renderPanel()
  await act(async () => button('Ask Leon')!.click())
  await type(askBox()!, 'x'.repeat(2001))
  expect(button('Send')!.disabled).toBe(true)
  expect(section()?.textContent).toContain('2,001/2,000')
})

it('points the failure notice to Ask Leon when it is in the panel, and to Ask for help otherwise', async () => {
  const failed = { data: { turn: { client_request_id: 'x', status: 'provider_failed', deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: null, limits: limits() }, error: null, status: 200 }
  await renderPanel()
  mocks.send.mockResolvedValue(failed)
  await type(host.querySelector('textarea')!, 'Hint?')
  await submit(host.querySelector('form')!)
  expect(host.querySelector('[role="alert"]')?.textContent).toBe("The hint helper couldn't answer just now. Your code, Run, Hafa Code and submitting still work. Try again in a moment, or tap Ask Leon below.")

  await act(async () => root.unmount())
  root = createRoot(host)
  const selfPaced = limits('open', { ...guided, route: 'course_question' })
  await renderPanel({ limit: selfPaced })
  mocks.send.mockResolvedValue({ ...failed, data: { ...failed.data, limits: selfPaced } })
  await type(host.querySelector('textarea')!, 'Hint?')
  await submit(host.querySelector('form')!)
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('or use Ask for help at the top of this lesson to reach your instructor.')
})

it('when a send finds the helper unavailable, hands Ask Leon the exercise and the conversation for the closed card', async () => {
  const onUnavailable = vi.fn()
  mocks.getPanel.mockResolvedValue({
    data: { available: true, disclosure, message_max: 1500, thread: conversation(), earlier_threads: [], limits: limits(), ask_leon: { exercise_label: 'Sum a list', open_help_request_id: 5 } },
    error: null, status: 200,
  })
  await act(async () => root.render(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={onUnavailable} />))
  mocks.send.mockResolvedValue({ data: { turn: { client_request_id: 'x', status: 'unavailable', deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: null, limits: limits() }, error: null, status: 200 })
  await type(host.querySelector('textarea')!, 'Hint?')
  await submit(host.querySelector('form')!)
  expect(onUnavailable).toHaveBeenCalledWith({ exerciseLabel: 'Sum a list', openRequestId: 5, instructorName: 'Leon', threadId: 41 })
})

it('scrolls prominent Ask Leon clear of the sticky lesson bar after a hand-off reply or helper failure, without scrolling on load or moving focus', async () => {
  const original = { matchMedia: window.matchMedia, viewport: window.visualViewport, scrollBy: window.scrollBy }
  const scrollBy = vi.fn()
  const rect = (top: number, bottom: number) => ({ top, bottom, height: bottom - top } as DOMRect)
  window.scrollBy = scrollBy as unknown as typeof window.scrollBy
  Object.defineProperty(window, 'visualViewport', { configurable: true, value: { offsetTop: 0, height: 844 } })
  window.matchMedia = vi.fn(() => ({ matches: false })) as unknown as typeof window.matchMedia
  const header = document.createElement('header')
  header.className = 'hide-with-keyboard'
  header.style.position = 'sticky'
  vi.spyOn(header, 'getBoundingClientRect').mockReturnValue(rect(0, 56))
  const bar = document.createElement('nav')
  bar.className = 'lesson-action-bar hide-with-keyboard'
  bar.style.position = 'sticky'
  bar.style.opacity = '0'
  vi.spyOn(bar, 'getBoundingClientRect').mockReturnValue(rect(706, 768))
  document.body.append(header, bar)
  const liSpy = vi.spyOn(HTMLLIElement.prototype, 'getBoundingClientRect').mockReturnValue(rect(400, 500))
  const pSpy = vi.spyOn(HTMLParagraphElement.prototype, 'getBoundingClientRect').mockReturnValue(rect(420, 500))
  const labelSpy = vi.spyOn(HTMLLabelElement.prototype, 'getBoundingClientRect').mockReturnValue(rect(515, 534))
  const boxSpy = vi.spyOn(HTMLTextAreaElement.prototype, 'getBoundingClientRect').mockReturnValue(rect(544, 638))
  let actionsBounds = rect(670, 714)
  const sectionSpy = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    if (this.hasAttribute('data-study-helper-ask-leon')) return rect(730, 840)
    if (this.hasAttribute('data-study-helper-actions')) return actionsBounds
    return rect(0, 0)
  })
  try {
    // Initial load at hand-off must not scroll.
    await renderPanel({ thread: conversation(true) })
    expect(scrollBy).not.toHaveBeenCalled()

    // Hand-off reply: reply (400..500) + prominent Ask Leon (730..840) = 440px <= 634px room -> clears Ask Leon too.
    const focusBefore = document.activeElement
    mocks.send.mockResolvedValueOnce({
      data: { turn: { client_request_id: 'h1', status: 'completed', deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: conversation(true), limits: limits() },
      error: null, status: 200,
    })
    await type(host.querySelector('textarea')!, 'Still stuck')
    await submit(host.querySelector('form')!)
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 840 - (706 - 8), behavior: 'smooth' })
    expect(document.activeElement).toBe(focusBefore)

    // Quiet Ask Leon after an ordinary reply: scrolls to clear the composer action row (714), not quiet Ask Leon (840).
    scrollBy.mockClear()
    mocks.send.mockResolvedValueOnce({
      data: { turn: { client_request_id: 'o1', status: 'completed', deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: conversation(false), limits: limits() },
      error: null, status: 200,
    })
    await type(host.querySelector('textarea')!, 'Another hint')
    await submit(host.querySelector('form')!)
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 714 - (706 - 8), behavior: 'smooth' })

    // Quiet Ask Leon when the composer action row already clears 698: does not scroll.
    scrollBy.mockClear()
    actionsBounds = rect(650, 694)
    mocks.send.mockResolvedValueOnce({
      data: { turn: { client_request_id: 'o2', status: 'completed', deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: conversation(false), limits: limits() },
      error: null, status: 200,
    })
    await type(host.querySelector('textarea')!, 'One more hint')
    await submit(host.querySelector('form')!)
    expect(scrollBy).not.toHaveBeenCalled()

    // Helper failure: reveals the failure notice and prominent Ask Leon clear of the bar, respecting reduced motion.
    scrollBy.mockClear()
    actionsBounds = rect(670, 714)
    window.matchMedia = vi.fn((query: string) => ({ matches: query === '(prefers-reduced-motion: reduce)' })) as unknown as typeof window.matchMedia
    mocks.send.mockResolvedValueOnce({
      data: { turn: { client_request_id: 'f1', status: 'provider_failed', deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: null, limits: limits() },
      error: null, status: 200,
    })
    await type(host.querySelector('textarea')!, 'Try again')
    await submit(host.querySelector('form')!)
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 840 - (706 - 8), behavior: 'auto' })
    expect(document.activeElement).toBe(focusBefore)

    // Tall hand-off reply where reply + Ask Leon exceed 634px, but reply + action row still fit: falls back to the action row.
    scrollBy.mockClear()
    liSpy.mockReturnValue(rect(160, 600))
    labelSpy.mockReturnValue(rect(615, 634))
    boxSpy.mockReturnValue(rect(644, 738))
    actionsBounds = rect(750, 794)
    mocks.send.mockResolvedValueOnce({
      data: { turn: { client_request_id: 'h2', status: 'completed', deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: conversation(true), limits: limits() },
      error: null, status: 200,
    })
    await type(host.querySelector('textarea')!, 'Medium long reply')
    await submit(host.querySelector('form')!)
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 794 - (706 - 8), behavior: 'auto' })

    // Even taller hand-off reply where reply + action row also exceed 634px: falls back to the composer box.
    scrollBy.mockClear()
    liSpy.mockReturnValue(rect(160, 620))
    labelSpy.mockReturnValue(rect(635, 654))
    boxSpy.mockReturnValue(rect(664, 758))
    actionsBounds = rect(790, 834)
    mocks.send.mockResolvedValueOnce({
      data: { turn: { client_request_id: 'h3', status: 'completed', deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: conversation(true), limits: limits() },
      error: null, status: 200,
    })
    await type(host.querySelector('textarea')!, 'Long reply')
    await submit(host.querySelector('form')!)
    expect(scrollBy).toHaveBeenLastCalledWith({ top: 758 - (706 - 8), behavior: 'auto' })
  } finally {
    liSpy.mockRestore()
    pSpy.mockRestore()
    labelSpy.mockRestore()
    boxSpy.mockRestore()
    sectionSpy.mockRestore()
    header.remove()
    bar.remove()
    window.matchMedia = original.matchMedia
    window.scrollBy = original.scrollBy
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: original.viewport })
  }
})
