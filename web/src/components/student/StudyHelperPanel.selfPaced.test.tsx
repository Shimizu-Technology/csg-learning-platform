// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { composerDestinationKey, readComposerDraft } from '../../lib/messageComposerState'
import { StudyHelperPanel } from './StudyHelperPanel'
import { StudyHelperPanelArea } from './StudyHelperPanelArea'
import type { components } from '../../types/api.generated'

type Limits = components['schemas']['StudyHelperLimits']
type Thread = components['schemas']['StudyHelperThread']

const mocks = vi.hoisted(() => ({
  getPanel: vi.fn(),
  send: vi.fn(),
  getTurn: vi.fn(),
  createDirectConversation: vi.fn(),
  createDirectMessage: vi.fn(),
}))

vi.mock('../../lib/api', () => ({
  api: {
    getStudyHelperPanel: mocks.getPanel,
    sendStudyHelperMessage: mocks.send,
    getStudyHelperTurn: mocks.getTurn,
    createDirectConversation: mocks.createDirectConversation,
    createDirectMessage: mocks.createDirectMessage,
  },
}))

vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ user: { id: 7, full_name: 'Ana Cruz', role: 'student' } }),
}))

const disclosure = { version: '2026-12-07', text: 'This is an AI helper.', reminder: 'AI helper: hints, not answers.', acknowledged: true }
const RESETS_AT = '2026-12-11T00:00:00+10:00'
const selfPacedSupport = { mode: 'available', instructor_first_name: 'Leon', ended_on: null, access_ends_on: null, route: 'course_question' } as const
const limits = (state: Limits['state'] = 'open', support: Limits['support'] = selfPacedSupport): Limits => ({
  state, daily_limit: 30, remaining_today: state === 'daily_limit' ? 0 : 20, resets_at: RESETS_AT, resumes_on: state === 'budget_stop' ? '2027-01-01' : null, support,
})
const askPrefill = {
  exercise_label: 'Sum a list',
  exercise_path: '/lessons/2?cohort_id=3#block-7',
  open_help_request_id: null,
  support_instructor_id: 9,
}
const thread = (atHandoff = false): Thread => ({
  id: 41,
  messages: [
    { id: 1, role: 'student', kind: 'student', created_at: '2026-12-09T01:00:00Z', body: 'Why 0?', expired: false, redacted: [] },
    { id: 2, role: 'assistant', kind: 'reply', created_at: '2026-12-09T01:00:05Z', body: 'Check total.', expired: false, redacted: [] },
  ],
  at_handoff: atHandoff,
})

function LocationDisplay() {
  const loc = useLocation()
  return <div data-location={`${loc.pathname}${loc.search}`} />
}

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>

beforeEach(() => {
  Object.values(mocks).forEach((mock) => mock.mockReset())
  localStorage.clear()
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

const renderInRouter = async (ui: React.ReactNode) => {
  await act(async () => {
    root.render(
      <MemoryRouter initialEntries={['/lessons/2?cohort_id=3']}>
        <Routes>
          <Route path="/lessons/:id" element={ui} />
          <Route path="/messages/dm/:dmId" element={<LocationDisplay />} />
        </Routes>
      </MemoryRouter>,
    )
  })
}

it('opens the course-question DM prefilled with the exercise link, text and attached conversation, without sending anything', async () => {
  mocks.getPanel.mockResolvedValue({
    data: { available: true, disclosure, message_max: 1500, thread: thread(true), earlier_threads: [], limits: limits(), ask_leon: askPrefill },
    error: null, status: 200,
  })
  mocks.createDirectConversation.mockResolvedValue({
    data: { direct_conversation: { id: 55, cohort_id: 3 } }, error: null, status: 200,
  })

  await renderInRouter(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={vi.fn()} />)
  const section = host.querySelector('[data-study-helper-ask-leon="prominent"]')!
  expect(section.getAttribute('data-study-helper-ask-route')).toBe('course_question')
  expect(section.textContent).toContain('Still stuck? Leon can help with this exercise.')

  const askButton = [...section.querySelectorAll('button')].find((b) => b.textContent === 'Ask Leon')!
  await act(async () => { askButton.click() })

  expect(mocks.createDirectConversation).toHaveBeenCalledWith({ cohort_id: 3, user_ids: [9] })
  expect(mocks.createDirectMessage).not.toHaveBeenCalled()
  expect(host.querySelector('[data-location]')?.getAttribute('data-location')).toBe('/messages/dm/55?cohort_id=3')

  const draft = readComposerDraft(composerDestinationKey(7, { type: 'dm', id: 55 }, null), localStorage)!
  expect(draft.body).toBe(`Question about: [Sum a list](${window.location.origin}/lessons/2?cohort_id=3#block-7)\n\nI'm still stuck on Sum a list after the hints.`)
  expect(draft.source).toEqual({
    type: 'study_helper_thread',
    id: 41,
    title: 'Sum a list',
    destination: `${window.location.origin}/lessons/2?cohort_id=3#block-7`,
  })
})

it('keeps self-paced Ask Leon on the closed card when the helper becomes unavailable', async () => {
  const block = { id: 7, title: 'Sum a list', body: '', study_helper_panel: 'available' as const }
  mocks.getPanel.mockResolvedValue({
    data: { available: false, disclosure, message_max: 1500, thread: thread(false), earlier_threads: [], limits: limits(), ask_leon: askPrefill },
    error: null, status: 200,
  })
  mocks.createDirectConversation.mockResolvedValue({
    data: { direct_conversation: { id: 56, cohort_id: 3 } }, error: null, status: 200,
  })

  await renderInRouter(<StudyHelperPanelArea block={block} cohortId={3} savedData={false} helpAt="top" />)
  const card = host.querySelector('[data-study-helper-panel="unavailable"]')!
  const section = card.querySelector('[data-study-helper-ask-leon="prominent"]')!
  expect(section.getAttribute('data-study-helper-ask-route')).toBe('course_question')

  const askButton = [...section.querySelectorAll('button')].find((b) => b.textContent === 'Ask Leon')!
  await act(async () => { askButton.click() })
  expect(host.querySelector('[data-location]')?.getAttribute('data-location')).toBe('/messages/dm/56?cohort_id=3')
  const draft = readComposerDraft(composerDestinationKey(7, { type: 'dm', id: 56 }, null), localStorage)!
  expect(draft.source).toEqual({
    type: 'study_helper_thread',
    id: 41,
    title: 'Sum a list',
    destination: `${window.location.origin}/lessons/2?cohort_id=3#block-7`,
  })
})

it('without a conversation, prefills the exercise link and text with no source attached', async () => {
  mocks.getPanel.mockResolvedValue({
    data: { available: true, disclosure, message_max: 1500, thread: null, earlier_threads: [], limits: limits(), ask_leon: askPrefill },
    error: null, status: 200,
  })
  mocks.createDirectConversation.mockResolvedValue({
    data: { direct_conversation: { id: 57, cohort_id: 3 } }, error: null, status: 200,
  })

  await renderInRouter(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={vi.fn()} />)
  const askButton = [...host.querySelectorAll('button')].find((b) => b.textContent === 'Ask Leon')!
  await act(async () => { askButton.click() })

  const draft = readComposerDraft(composerDestinationKey(7, { type: 'dm', id: 57 }, null), localStorage)!
  expect(draft.body).toContain("I'm still stuck on Sum a list after the hints.")
  expect(draft.source).toBeUndefined()
})

it('shows support-ended and unavailable sentences once at the daily limit without duplicating them in the limit box', async () => {
  mocks.getPanel.mockResolvedValue({
    data: {
      available: true,
      disclosure,
      message_max: 1500,
      thread: thread(false),
      earlier_threads: [],
      limits: limits('daily_limit', { mode: 'ended', instructor_first_name: null, ended_on: '2026-12-01', access_ends_on: '2027-10-15', route: null }),
      ask_leon: null,
    },
    error: null, status: 200,
  })
  await renderInRouter(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={vi.fn()} />)
  expect(host.querySelector('[data-study-helper-limit]')?.textContent).toBe("You've used today's 30 hint messages. They reset at midnight.")
  expect(host.querySelector('[data-study-helper-support-status="ended"]')?.textContent).toContain('Instructor support for this course ended on Dec 1, 2026. You can keep using the hint helper until your access ends on Oct 15, 2027.')
  expect(host.textContent?.match(/Instructor support for this course ended on/g)).toHaveLength(1)

  await act(async () => root.unmount())
  root = createRoot(host)
  mocks.getPanel.mockResolvedValue({
    data: {
      available: true,
      disclosure,
      message_max: 1500,
      thread: thread(false),
      earlier_threads: [],
      limits: limits('daily_limit', { mode: 'unavailable', instructor_first_name: null, ended_on: null, access_ends_on: null, route: null }),
      ask_leon: null,
    },
    error: null, status: 200,
  })
  await renderInRouter(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={vi.fn()} />)
  expect(host.querySelector('[data-study-helper-limit]')?.textContent).toBe("You've used today's 30 hint messages. They reset at midnight.")
  expect(host.querySelector('[data-study-helper-support-status="unavailable"]')?.textContent).toContain("Instructor help isn't available for this course right now.")
  expect(host.textContent?.match(/Instructor help isn't available/g)).toHaveLength(1)
})

it('does not show unavailable support wording when support is available but ask_leon prefill is null', async () => {
  mocks.getPanel.mockResolvedValue({
    data: {
      available: true,
      disclosure,
      message_max: 1500,
      thread: thread(false),
      earlier_threads: [],
      limits: limits('open', { mode: 'available', instructor_first_name: 'Leon', ended_on: null, access_ends_on: null, route: 'help_request' }),
      ask_leon: null,
    },
    error: null, status: 200,
  })
  await renderInRouter(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={vi.fn()} />)
  expect(host.querySelector('[data-study-helper-ask-leon]')).toBeNull()
  expect(host.querySelector('[data-study-helper-support-status]')).toBeNull()
  expect(host.textContent).not.toContain("Instructor help isn't available")
})

it('forwards requestedThreadId to getStudyHelperPanel so a learner DM card opens the exact attached conversation', async () => {
  mocks.getPanel.mockResolvedValue({
    data: { available: true, disclosure, message_max: 1500, thread: thread(false), earlier_threads: [], limits: limits(), ask_leon: askPrefill },
    error: null, status: 200,
  })
  await renderInRouter(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" requestedThreadId={41} onUnavailable={vi.fn()} />)
  expect(mocks.getPanel).toHaveBeenCalledWith(3, 7, 41)
})

it('resets Opening message when New question changes context mid-flight and ignores the stale DM response', async () => {
  mocks.getPanel.mockResolvedValue({
    data: { available: true, disclosure, message_max: 1500, thread: thread(true), earlier_threads: [], limits: limits(), ask_leon: askPrefill },
    error: null, status: 200,
  })
  let resolveDm!: (value: { data: { direct_conversation: { id: number; cohort_id: number } }; error: null; status: number }) => void
  mocks.createDirectConversation.mockImplementation(() => new Promise((resolve) => { resolveDm = resolve }))

  await renderInRouter(<StudyHelperPanel blockId={7} cohortId={3} helpAt="top" onUnavailable={vi.fn()} />)
  const askButton = () => [...host.querySelectorAll('[data-study-helper-ask-leon] button')][0] as HTMLButtonElement
  expect(askButton().textContent).toBe('Ask Leon')

  await act(async () => { askButton().click() })
  expect(askButton().disabled).toBe(true)
  expect(askButton().textContent).toBe('Opening message…')

  // Clicking New question changes threadId from 41 to null while the DM request is pending.
  const newQuestionButton = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('New question'))!
  await act(async () => { newQuestionButton.click() })
  expect(askButton().disabled).toBe(false)
  expect(askButton().textContent).toBe('Ask Leon')

  // When the stale DM response resolves later, it must not write a draft or navigate.
  await act(async () => {
    resolveDm({ data: { direct_conversation: { id: 88, cohort_id: 3 } }, error: null, status: 200 })
  })
  expect(host.querySelector('[data-location]')).toBeNull()
  expect(readComposerDraft(composerDestinationKey(7, { type: 'dm', id: 88 }, null), localStorage)).toBeNull()
})
