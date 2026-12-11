// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { StudyHelperAskLeon } from './StudyHelperAskLeon'
import { StudyHelperPanelArea } from './StudyHelperPanelArea'

const mocks = vi.hoisted(() => ({ ask: vi.fn(), getPanel: vi.fn() }))
vi.mock('../../lib/api', () => ({ api: { askLeonFromStudyHelper: mocks.ask, getStudyHelperPanel: mocks.getPanel } }))

const PREFILL = "I'm still stuck on Sum a list after the hints."
let host: HTMLDivElement
let root: ReturnType<typeof createRoot>

beforeEach(() => {
  Object.values(mocks).forEach((mock) => mock.mockReset())
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
})

const render = (threadId: number | null) => act(async () => root.render(
  <StudyHelperAskLeon cohortId={3} blockId={7} threadId={threadId} exerciseLabel="Sum a list" openRequestId={null} instructorName="Leon" prominent={false} onSent={vi.fn()} />,
))
const button = (text: string) => [...host.querySelectorAll('button')].find((item) => item.textContent === text)
const box = () => host.querySelector<HTMLTextAreaElement>('#hint-helper-ask-7')!
const submit = () => act(async () => { box().form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })) })
async function type(text: string) {
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
  await act(async () => {
    setter.call(box(), text)
    box().dispatchEvent(new Event('input', { bubbles: true }))
  })
}
const sent = { data: { help_request: { id: 90 }, outcome: 'followed_up', replayed: false }, error: null, status: 201 }

it('focuses the message box inside the tap, with no timer, so mobile Safari opens the keyboard', async () => {
  vi.useFakeTimers()
  const onFieldFocus = vi.fn()
  const onFieldBlur = vi.fn()
  try {
    await act(async () => root.render(
      <StudyHelperAskLeon cohortId={3} blockId={7} threadId={41} exerciseLabel="Sum a list" openRequestId={null} instructorName="Leon" prominent={false} onSent={vi.fn()} onFieldFocus={onFieldFocus} onFieldBlur={onFieldBlur} />,
    ))
    act(() => button('Ask Leon')!.click())
    expect(document.activeElement).toBe(box())
    expect(box().form?.hasAttribute('data-study-helper-form')).toBe(true)
    expect(onFieldFocus).toHaveBeenCalledWith(box())
    act(() => box().blur())
    expect(onFieldBlur).toHaveBeenCalled()
  } finally {
    vi.useRealTimers()
  }
})

it('reuses a lost send\'s id only for the same text from the same conversation', async () => {
  await render(2)
  await act(async () => button('Ask Leon')!.click())
  mocks.ask.mockResolvedValueOnce({ data: null, error: 'timeout', status: 0 })
  await submit()
  await render(3)
  mocks.ask.mockResolvedValueOnce(sent)
  await submit()

  const [first, second] = mocks.ask.mock.calls.map((call) => call[0])
  expect([first.thread_id, first.message, second.thread_id, second.message]).toEqual([2, PREFILL, 3, PREFILL])
  expect(second.client_request_id).not.toBe(first.client_request_id)
})

it('starts the next message from the prefill after an edited one was sent', async () => {
  await render(41)
  await act(async () => button('Ask Leon')!.click())
  await type(`${PREFILL} My total stays 0.`)
  mocks.ask.mockResolvedValueOnce(sent)
  await submit()
  expect(box().value).toBe(`${PREFILL} My total stays 0.`)
  await act(async () => button('Close')!.click())
  await act(async () => button('Ask Leon')!.click())
  expect(box().value).toBe(PREFILL)
})

it('when the helper closes, the closed card keeps Ask Leon, prominent, for the same exercise and conversation', async () => {
  const block = { id: 7, title: 'Sum a list', body: '', study_helper_panel: 'available' as const }
  const support = { mode: 'available', instructor_first_name: 'Leon', ended_on: null, access_ends_on: null, route: 'help_request' }
  mocks.getPanel.mockResolvedValue({
    data: {
      available: false, disclosure: { version: 'v', text: 't', reminder: 'r', acknowledged: true }, message_max: 1500,
      thread: { id: 41, messages: [{ id: 1, role: 'student', kind: 'student', created_at: '2026-12-09T01:00:00Z', body: 'Why 0?', expired: false, redacted: [] }], at_handoff: false },
      earlier_threads: [], ask_leon: { exercise_label: 'Sum a list', exercise_path: '/lessons/2?cohort_id=3#block-7', open_help_request_id: 77, support_instructor_id: null },
      limits: { state: 'open', daily_limit: 30, remaining_today: 20, resets_at: '2026-12-11T00:00:00+10:00', resumes_on: null, support },
    },
    error: null, status: 200,
  })
  await act(async () => root.render(<StudyHelperPanelArea block={block} cohortId={3} savedData={false} helpAt="top" />))
  const card = host.querySelector('[data-study-helper-panel="unavailable"]')!
  expect(card.textContent).toContain("The hint helper isn't available for this exercise.")
  const section = card.querySelector('[data-study-helper-ask-leon]')!
  expect(section.getAttribute('data-study-helper-ask-leon')).toBe('prominent')
  await act(async () => button('Ask Leon')!.click())
  expect(section.textContent).toContain('This adds to your open help request, with this conversation linked.')
  mocks.ask.mockResolvedValueOnce(sent)
  await submit()
  expect(mocks.ask.mock.calls[0][0]).toMatchObject({ cohort_id: 3, content_block_id: 7, thread_id: 41 })
})

it('a closed card without Ask Leon (no Support queue, or no exercise name from the server) shows none', async () => {
  const block = { id: 7, title: 'Sum a list', body: '', study_helper_panel: 'available' as const }
  mocks.getPanel.mockResolvedValue({
    data: {
      available: false, disclosure: { version: 'v', text: 't', reminder: 'r', acknowledged: true }, message_max: 1500, thread: null,
      earlier_threads: [], ask_leon: null,
      limits: { state: 'open', daily_limit: 30, remaining_today: 20, resets_at: '2026-12-11T00:00:00+10:00', resumes_on: null, support: { mode: 'available', instructor_first_name: 'Leon', ended_on: null, access_ends_on: null, route: 'help_request' } },
    },
    error: null, status: 200,
  })
  await act(async () => root.render(<StudyHelperPanelArea block={block} cohortId={3} savedData={false} helpAt="top" />))
  expect(host.querySelector('[data-study-helper-panel="unavailable"]')).not.toBeNull()
  expect(host.querySelector('[data-study-helper-ask-leon]')).toBeNull()
})
