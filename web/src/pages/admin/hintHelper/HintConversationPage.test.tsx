// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { AlertHintConversation, DmCardHintConversation, HelpRequestHintConversation, StaffHintConversation } from './HintConversationPage'

const mocks = vi.hoisted(() => ({ conversation: vi.fn(), transcript: vi.fn(), alertConversation: vi.fn(), alertTranscript: vi.fn(), linkConversation: vi.fn(), linkTranscript: vi.fn(), dmCardConversation: vi.fn(), dmCardTranscript: vi.fn() }))
vi.mock('../../../lib/api', () => ({
  api: {
    getStudyHelperConversation: mocks.conversation,
    getStudyHelperTranscript: mocks.transcript,
    getStudyHelperAlertConversation: mocks.alertConversation,
    getStudyHelperAlertTranscript: mocks.alertTranscript,
    getStudyHelperHelpRequestLink: mocks.linkConversation,
    getStudyHelperHelpRequestLinkTranscript: mocks.linkTranscript,
    getStudyHelperDmCard: mocks.dmCardConversation,
    getStudyHelperDmCardTranscript: mocks.dmCardTranscript,
  },
}))

const VERSIONS = { model_id: 'model-1', prompt_version: 'p1', teaching_guide_version: 'g2', reply_check_version: 'c3', helper_logic_version: '6' }
const message = (id: number, fields: object) => ({
  id, role: 'assistant', kind: 'reply', visibility: 'student', staff_label: null, created_at: '2026-12-09T02:00:00Z', body: 'Hint', expired: false,
  ladder_step: 0, error_turn: false, turn_status: 'completed', redacted: [], code_card: null, version_set: VERSIONS, ...fields,
})
const conversation = {
  id: 41,
  cohort: { id: 3, name: 'Helper Cohort' },
  learner: { id: 11, full_name: 'Ana Cruz' },
  exercise: { content_block_id: 7, title: 'Sum a list', lesson_id: 2, lesson_title: 'Loops' },
  started_at: '2026-12-09T02:00:00Z',
  last_message_at: '2026-12-09T02:07:00Z',
  learner_visible: true,
  ladder_step: 1,
  highest_step: 1,
  answer_request_count: 2,
  flags: [
    { id: 5, kind: 'blocked_reply', message_id: 2, created_at: '2026-12-09T02:01:00Z', alert: null },
    { id: 6, kind: 'worrying', message_id: 4, created_at: '2026-12-09T02:05:00Z', alert: { state: 'failed', attempts: 3, last_error: 'email_rejected' } },
  ],
  messages: [
    message(1, {
      role: 'student', kind: 'student', body: 'My loop prints 0.', error_turn: true, redacted: ['email'],
      code_card: { source: 'handoff', files: [{ path: 'main.py', content: 'total = 0' }], run: { at: '2026-12-09T01:59:00Z', status: 'error', output: 'NameError' } },
    }),
    message(2, { kind: 'blocked', visibility: 'staff_only', staff_label: 'Blocked: never shown to the student', body: 'BLOCKED total = sum(items)' }),
    message(3, { kind: 'corrective', body: 'What does total hold?' }),
  ],
}
const TRANSCRIPT = 'Hint helper conversation\nLearner: Ana Cruz\nExercise: Sum a list (Loops)\nStarted: Dec 9, 2026, 12:00 PM ChST\n\nAna Cruz, Dec 9, 2026, 12:00 PM ChST:\nMy loop prints 0.\n\nHint helper, Dec 9, 2026, 12:01 PM ChST:\nWhat does total hold?\n'

let host: HTMLDivElement
let root: Root

beforeEach(() => {
  Object.values(mocks).forEach((mock) => mock.mockReset())
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
  Reflect.deleteProperty(navigator, 'clipboard')
})

const button = (label: string) => [...host.querySelectorAll('button')].find((item) => item.textContent?.trim() === label)

async function render(path: string | { pathname: string; state: unknown } = '/admin/hint-helper/conversations/41') {
  await act(async () => root.render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path="/admin/hint-helper/conversations/:id" element={<StaffHintConversation />} />
        <Route path="/hint-helper/alerts/:flagId" element={<AlertHintConversation />} />
        <Route path="/admin/hint-helper/help-request-links/:id" element={<HelpRequestHintConversation />} />
        <Route path="/admin/hint-helper/dm-cards/:id" element={<DmCardHintConversation />} />
      </Routes>
    </MemoryRouter>,
  ))
}

it('shows every turn: the code card as sent, steps, error turns, flags with the alert state and the version set', async () => {
  mocks.conversation.mockResolvedValue({ data: { conversation }, error: null, status: 200 })
  await render()
  expect(mocks.conversation).toHaveBeenCalledWith(41)
  const text = host.textContent ?? ''
  expect(text).toContain('Ana Cruz')
  expect(text).toContain('My loop prints 0.')
  expect(text).toContain('Error turn')
  expect(text).toContain('Removed before sending: an email address')
  expect(text).toContain('Code from the editor, as sent')
  expect(text).toContain('main.py')
  expect(text).toContain('Run output (error)')
  expect(text).toContain('Worrying message alert')
  expect(text).toContain('Not delivered: email rejected')
  expect(text).toContain('Requests for the answer')
  expect(text).toContain('Version set')
  expect(text).toContain('model-1')
  expect(mocks.transcript).not.toHaveBeenCalled()
})

it('keeps a blocked reply collapsed and marked, and opens it in place below its toggle', async () => {
  mocks.conversation.mockResolvedValue({ data: { conversation }, error: null, status: 200 })
  await render()
  expect(host.textContent).toContain('Blocked: never shown to the student')
  expect(host.textContent).toContain('The reply check blocked it.')
  expect(host.textContent).not.toContain('BLOCKED total = sum(items)')

  const toggle = button('Show blocked reply')!
  expect(toggle.getAttribute('aria-expanded')).toBe('false')
  await act(async () => toggle.click())
  expect(toggle.getAttribute('aria-expanded')).toBe('true')
  expect(toggle.textContent?.trim()).toBe('Hide blocked reply')
  const body = [...host.querySelectorAll('p')].find((item) => item.textContent === 'BLOCKED total = sum(items)')!
  expect(toggle.compareDocumentPosition(body) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  expect(document.getElementById(toggle.getAttribute('aria-controls')!)?.contains(body)).toBe(true)

  await act(async () => toggle.click())
  expect(host.textContent).not.toContain('BLOCKED total = sum(items)')
})

it('copies the exact transcript the server gives, with its status line reserved below the header from the start', async () => {
  mocks.conversation.mockResolvedValue({ data: { conversation }, error: null, status: 200 })
  mocks.transcript.mockResolvedValue({ data: { transcript: TRANSCRIPT }, error: null, status: 200 })
  const writeText = vi.fn(async () => {})
  Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
  await render()

  const status = host.querySelector('[data-transcript-status]')!
  expect(status.textContent).toBe('')
  expect(status.className).toContain('min-h-5')
  expect(status.closest('[data-record-header]')).toBeNull()
  expect(button('Copy transcript')!.closest('[data-record-header]')).not.toBeNull()
  expect(button('Copy transcript')!.getAttribute('class')).toBe(host.querySelector('[data-copy-link]')?.getAttribute('class'))
  await act(async () => button('Copy transcript')!.click())
  expect(mocks.transcript).toHaveBeenCalledWith(41)
  expect(writeText).toHaveBeenCalledWith(TRANSCRIPT)
  expect(host.querySelector('[data-transcript-status]')).toBe(status)
  expect(status.textContent).toBe('Transcript copied. It holds only what the learner saw.')
  expect(TRANSCRIPT).not.toContain('BLOCKED')
})

it('opens the text to copy by hand when the browser refuses every way to copy', async () => {
  mocks.conversation.mockResolvedValue({ data: { conversation }, error: null, status: 200 })
  mocks.transcript.mockResolvedValue({ data: { transcript: TRANSCRIPT }, error: null, status: 200 })
  Object.defineProperty(navigator, 'clipboard', { value: { writeText: vi.fn(async () => { throw new Error('denied') }) }, configurable: true })
  Object.defineProperty(document, 'execCommand', { configurable: true, value: vi.fn(() => false) })
  await render()
  await act(async () => button('Copy transcript')!.click())
  expect(host.querySelector('[data-transcript-status]')?.textContent).toBe('Copy the transcript below.')
  expect(host.querySelector('textarea')?.value).toBe(TRANSCRIPT)
  Reflect.deleteProperty(document, 'execCommand')
})

it('reads the alert route through the flag, read only, and says so when the conversation is unavailable', async () => {
  mocks.alertConversation.mockResolvedValue({ data: { conversation }, error: null, status: 200 })
  await render('/hint-helper/alerts/6')
  expect(mocks.alertConversation).toHaveBeenCalledWith(6)
  expect(mocks.conversation).not.toHaveBeenCalled()
  expect(host.textContent).toContain('Hint helper conversation · Read only')

  await act(async () => root.unmount())
  root = createRoot(host)
  mocks.alertConversation.mockResolvedValue({ data: null, error: 'Not found', status: 404 })
  await render('/hint-helper/alerts/7')
  expect(host.textContent).toContain('Conversation unavailable')
  expect(host.querySelector('[data-back-link]')?.textContent).toContain('Notifications')
})

it('keeps a way back when the conversation fails to load', async () => {
  mocks.conversation.mockResolvedValue({ data: null, error: 'Server error', status: 500 })
  await render()
  expect(host.textContent).toContain('Could not load this view.')
  expect(host.querySelector('[data-back-link]')?.textContent).toContain('Cohorts')
})

it('uses a compact two-column metadata grid at phone width while keeping all details and the alert delivery line', async () => {
  mocks.alertConversation.mockResolvedValue({ data: { conversation }, error: null, status: 200 })
  await render('/hint-helper/alerts/6')
  const details = host.querySelector('section[aria-label="Conversation details"]')!
  const dl = details.querySelector('dl')!
  expect(dl.className).toContain('grid-cols-2')
  expect(dl.className).toContain('lg:grid-cols-4')
  const terms = [...dl.querySelectorAll('dt')].map((node) => node.textContent)
  expect(terms).toEqual(['Started', 'Last message', 'Highest step', 'Requests for the answer'])
  expect(details.textContent).toContain('Worrying message alert')
  expect(details.textContent).toContain('Not delivered: email rejected')
})

it('opens a help request\'s linked conversation through the link, with its transcript, and back to the request', async () => {
  mocks.linkConversation.mockResolvedValue({ data: { conversation }, error: null, status: 200 })
  mocks.linkTranscript.mockResolvedValue({ data: { transcript: TRANSCRIPT }, error: null, status: 200 })
  const writeText = vi.fn(async () => {})
  Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
  await render({ pathname: '/admin/hint-helper/help-request-links/12', state: { returnTo: '/admin/help-requests/90', returnLabel: 'Help request · Ana Cruz' } })
  expect(mocks.linkConversation).toHaveBeenCalledWith(12)
  expect(mocks.conversation).not.toHaveBeenCalled()
  expect(host.textContent).toContain('My loop prints 0.')
  expect(host.querySelector('[data-back-link]')?.textContent).toContain('Help request · Ana Cruz')
  await act(async () => button('Copy transcript')!.click())
  expect(mocks.linkTranscript).toHaveBeenCalledWith(12)
  expect(writeText).toHaveBeenCalledWith(TRANSCRIPT)

  await act(async () => root.unmount())
  root = createRoot(host)
  mocks.linkConversation.mockResolvedValue({ data: null, error: 'Not found', status: 404 })
  await render('/admin/hint-helper/help-request-links/13')
  expect(host.textContent).toContain('Conversation unavailable')
  expect(host.textContent).not.toContain('My loop prints 0.')
})

it('opens a DM source card conversation through dm_cards, copies its transcript, and returns to the DM', async () => {
  mocks.dmCardConversation.mockResolvedValue({ data: { conversation }, error: null, status: 200 })
  mocks.dmCardTranscript.mockResolvedValue({ data: { transcript: TRANSCRIPT }, error: null, status: 200 })
  const writeText = vi.fn(async () => {})
  Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
  await render('/admin/hint-helper/dm-cards/88?return_to=%2Fmessages%2Fdm%2F55')
  expect(mocks.dmCardConversation).toHaveBeenCalledWith(88)
  expect(mocks.conversation).not.toHaveBeenCalled()
  expect(host.textContent).toContain('My loop prints 0.')
  expect(host.querySelector('[data-back-link]')?.textContent).toContain('Back to conversation')
  await act(async () => button('Copy transcript')!.click())
  expect(mocks.dmCardTranscript).toHaveBeenCalledWith(88)
  expect(writeText).toHaveBeenCalledWith(TRANSCRIPT)

  await act(async () => root.unmount())
  root = createRoot(host)
  mocks.dmCardConversation.mockResolvedValue({ data: null, error: 'Not found', status: 404 })
  await render('/admin/hint-helper/dm-cards/89')
  expect(host.textContent).toContain('Conversation unavailable')
  expect(host.textContent).not.toContain('My loop prints 0.')
})
