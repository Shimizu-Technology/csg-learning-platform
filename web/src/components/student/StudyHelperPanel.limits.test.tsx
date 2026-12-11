// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { StudyHelperPanel } from './StudyHelperPanel'
import type { components } from '../../types/api.generated'

type Limits = components['schemas']['StudyHelperLimits']

const mocks = vi.hoisted(() => ({ getPanel: vi.fn(), accept: vi.fn(), send: vi.fn(), getTurn: vi.fn(), getThread: vi.fn() }))
vi.mock('../../lib/api', () => ({
  api: {
    getStudyHelperPanel: mocks.getPanel, acceptStudyHelperDisclosure: mocks.accept, sendStudyHelperMessage: mocks.send, getStudyHelperTurn: mocks.getTurn,
    getStudyHelperThread: mocks.getThread,
  },
}))

const disclosure = { version: '2026-12-07', text: 'This is an AI helper.', reminder: 'AI helper: hints, not answers.', acknowledged: true }
// Midnight in the school's time zone (the page's school time, UTC+10).
const RESETS_AT = '2026-12-11T00:00:00+10:00'
const available = { mode: 'available', instructor_first_name: 'Leon', ended_on: null, access_ends_on: null, route: 'help_request' } as const
const open = (remaining: number, support: Limits['support'] = available): Limits => ({
  state: 'open', daily_limit: 30, remaining_today: remaining, resets_at: RESETS_AT, resumes_on: null, support,
})
const atLimit = (support: Limits['support'] = available, dailyLimit = 30): Limits => ({ ...open(0, support), state: 'daily_limit', daily_limit: dailyLimit })
const atCap = (support: Limits['support'] = available): Limits => ({ ...open(12, support), state: 'budget_stop', resumes_on: '2027-01-01' })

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

async function renderPanel(limits: Limits) {
  mocks.getPanel.mockResolvedValue({ data: { available: true, disclosure, message_max: 1500, thread: null, earlier_threads: [], limits, ask_leon: { exercise_label: 'Sum a list', exercise_path: '/lessons/2?cohort_id=3#block-7', open_help_request_id: null, support_instructor_id: null } }, error: null, status: 200 })
  await act(async () => root.render(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={vi.fn()} />))
}

async function send(text: string) {
  const box = host.querySelector('textarea')!
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
  await act(async () => {
    setter.call(box, text)
    box.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await act(async () => host.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
}

const limitBox = () => host.querySelector('[data-study-helper-limit]')
const left = () => host.querySelector('[data-study-helper-left]')?.textContent ?? null
const sendButton = () => [...host.querySelectorAll('button')].find((button) => button.textContent === 'Send')!
const turn = (status: string, limits: Limits) => ({ data: { turn: { client_request_id: 'x', status, deadline_at: RESETS_AT, deadline_ms: 0 }, screen_found: [], thread: null, limits }, error: null, status: 200 })

it('shows how many messages are left only once five or fewer are', async () => {
  await renderPanel(open(6))
  expect(left()).toBeNull()
  await act(async () => root.unmount())
  root = createRoot(host)
  await renderPanel(open(5))
  expect(left()).toBe('5 hint messages left today.')
  await act(async () => root.unmount())
  root = createRoot(host)
  await renderPanel(open(1))
  expect(left()).toBe('1 hint message left today.')
  expect(limitBox()).toBeNull()
})

it('at the daily limit says when the messages reset and asks the instructor, and the message box stays usable', async () => {
  await renderPanel(atLimit())
  expect(limitBox()?.getAttribute('data-study-helper-limit')).toBe('daily_limit')
  expect(limitBox()?.textContent).toBe("You've used today's 30 hint messages. They reset at midnight.If you're stuck now, ask Leon.")
  expect(left()).toBeNull()
  const box = host.querySelector('textarea')!
  expect(box.disabled).toBe(false)
  mocks.send.mockResolvedValue(turn('limit_reached', atLimit()))
  await send('One more?')
  expect(mocks.send).toHaveBeenCalledTimes(1)
  expect(sendButton().disabled).toBe(false)
})

it('says message, not messages, at a daily limit of 1', async () => {
  await renderPanel(atLimit(available, 1))
  expect(limitBox()?.textContent).toContain("You've used today's 1 hint message. They reset at midnight.")
})

it('a worrying message at the daily limit shows the fixed text, and the box stays usable', async () => {
  await renderPanel(atLimit())
  const fixed = { id: 8, role: 'assistant' as const, kind: 'worrying_fixed', created_at: '2026-12-07T01:00:01Z', body: 'Fixed text with the crisis line. Leon has been told about your message.', expired: false, redacted: [] }
  const mine = { id: 7, role: 'student' as const, kind: 'student', created_at: '2026-12-07T01:00:00Z', body: 'Something worrying', expired: false, redacted: [] }
  mocks.send.mockResolvedValue({ ...turn('worrying', atLimit()), data: { ...turn('worrying', atLimit()).data, thread: { id: 4, messages: [mine, fixed] } } })
  await send('Something worrying')
  const notice = host.querySelector('[data-study-helper-worrying]')
  expect(notice?.textContent).toContain('Leon has been told about your message.')
  expect(host.querySelector('textarea')!.disabled).toBe(false)
})

it('a worrying turn whose conversation couldn\'t be kept still shows the fixed text on its own', async () => {
  await renderPanel(open(30))
  mocks.send.mockResolvedValue({ ...turn('worrying', open(30)), data: { ...turn('worrying', open(30)).data, fixed_text: 'Fixed text. Leon has been told about your message.' } })
  await send('Something worrying')
  expect(host.querySelector('[data-study-helper-worrying]')?.textContent).toContain('Leon has been told about your message.')
  expect(host.querySelector('[role="alert"]')).toBeNull()
  expect(host.querySelector('textarea')!.value).toBe('')
})

it('announces a new worrying answer to screen readers in either shape, and never an earlier conversation', async () => {
  const announced = () => host.querySelector('[data-study-helper-announcement]')
  const fixed = { id: 8, role: 'assistant' as const, kind: 'worrying_fixed', created_at: '2026-12-07T01:00:01Z', body: 'Fixed text with the crisis line. Leon has been told about your message.', expired: false, redacted: [] }
  const mine = { id: 7, role: 'student' as const, kind: 'student', created_at: '2026-12-07T01:00:00Z', body: 'Something worrying', expired: false, redacted: [] }
  mocks.getPanel.mockResolvedValue({ data: { available: true, disclosure, message_max: 1500, thread: { id: 4, messages: [mine, fixed], at_handoff: false }, earlier_threads: [], limits: open(30), ask_leon: { exercise_label: 'Sum a list', exercise_path: '/lessons/2?cohort_id=3#block-7', open_help_request_id: null, support_instructor_id: null } }, error: null, status: 200 })
  await act(async () => root.render(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={vi.fn()} />))
  expect(announced()?.getAttribute('aria-live')).toBe('polite')
  expect(announced()?.textContent).toBe('')

  mocks.send.mockResolvedValueOnce({ ...turn('worrying', open(30)), data: { ...turn('worrying', open(30)).data, thread: { id: 4, messages: [mine, fixed, mine, { ...fixed, id: 9 }] }, fixed_text: fixed.body } })
  await send('Something worrying')
  expect(announced()?.textContent).toBe(fixed.body)

  mocks.send.mockResolvedValueOnce(turn('completed', open(29)))
  await send('Another question')
  expect(announced()?.textContent).toBe('')

  mocks.send.mockResolvedValueOnce({ ...turn('worrying', open(29)), data: { ...turn('worrying', open(29)).data, fixed_text: 'Fixed text on its own.' } })
  await send('Something worrying')
  expect(announced()?.textContent).toBe('Fixed text on its own.')
  expect(host.querySelectorAll('[aria-live="polite"] [data-study-helper-worrying]')).toHaveLength(0)
})

it('names no one when the instructor is unknown or blocked', async () => {
  await renderPanel(atLimit({ mode: 'available', instructor_first_name: null, ended_on: null, access_ends_on: null, route: 'help_request' }))
  expect(limitBox()?.textContent).toContain("If you're stuck now, ask your instructor.")
})

it('once support has ended, gives the date and points to the If you get stuck section once, with no reply promised', async () => {
  await renderPanel(atLimit({ mode: 'ended', instructor_first_name: null, ended_on: '2026-12-01', access_ends_on: null, route: null }))
  const status = host.querySelector('[data-study-helper-support-status="ended"]')
  expect(status?.textContent).toContain('Instructor support for this course ended on Dec 1, 2026. The If you get stuck section below has other ways to get unstuck.')
  expect(limitBox()?.textContent).not.toContain('Instructor support for this course ended on')
  expect(host.textContent?.match(/Instructor support for this course ended on/g)).toHaveLength(1)
  expect(status?.textContent ?? '').not.toMatch(/ask|reply|will get back/i)
})

it('says instructor help is not available once when there is no support for another reason', async () => {
  await renderPanel(atLimit({ mode: 'unavailable', instructor_first_name: null, ended_on: null, access_ends_on: null, route: null }))
  const status = host.querySelector('[data-study-helper-support-status="unavailable"]')
  expect(status?.textContent).toContain("Instructor help isn't available for this course right now.")
  expect(limitBox()?.textContent).not.toContain("Instructor help isn't available")
  expect(host.textContent?.match(/Instructor help isn't available/g)).toHaveLength(1)
})

it('uses the lowered limit of a test cohort in the message', async () => {
  await renderPanel(atLimit(available, 6))
  expect(limitBox()?.textContent).toContain("You've used today's 6 hint messages.")
})

it('at the monthly stop says when the helper is back, with the same support line and never any money', async () => {
  await renderPanel(atCap())
  expect(limitBox()?.getAttribute('data-study-helper-limit')).toBe('budget_stop')
  expect(limitBox()?.textContent).toBe('The hint helper is taking a break until Jan 1, 2027.Leon can still help.')
  expect(host.textContent).not.toMatch(/\$|dollar|budget|spend/i)
  expect(host.querySelector('textarea')!.disabled).toBe(false)
})

it('shows the stop a turn ran into instead of a failure notice', async () => {
  await renderPanel(open(1))
  mocks.send.mockResolvedValue(turn('budget_stop', atCap({ mode: 'ended', instructor_first_name: null, ended_on: '2026-12-01', access_ends_on: null, route: null })))
  await send('Hint?')
  expect(host.querySelector('[role="alert"]')).toBeNull()
  expect(limitBox()?.textContent).toContain('The hint helper is taking a break until Jan 1, 2027.')
  expect(limitBox()?.textContent).not.toContain('Instructor support for this course ended on')
  expect(host.querySelector('[data-study-helper-support-status="ended"]')?.textContent).toContain('Instructor support for this course ended on Dec 1, 2026.')
})

it('says the helper is busy and counts nothing when the slot is taken', async () => {
  await renderPanel(open(3))
  mocks.send.mockResolvedValue(turn('busy', open(3)))
  await send('Hint?')
  expect(host.querySelector('[role="alert"]')?.textContent).toBe('The helper is busy with another student. Try again in a few seconds.')
  expect(left()).toBe('3 hint messages left today.')
})

it('updates the count from each reply', async () => {
  await renderPanel(open(6))
  mocks.send.mockResolvedValue({ ...turn('completed', open(5)), data: { ...turn('completed', open(5)).data, thread: { id: 5, messages: [] } } })
  await send('Hint?')
  expect(left()).toBe('5 hint messages left today.')
})
