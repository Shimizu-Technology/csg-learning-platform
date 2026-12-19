// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { withLeaveGuard } from '../../../test/TestRouter'
import { ReviewHintConversation } from './HintConversationPage'

const mocks = vi.hoisted(() => ({ conversation: vi.fn(), transcript: vi.fn(), mark: vi.fn() }))
vi.mock('../../../lib/api', () => ({
  api: {
    getStudyHelperReviewConversation: mocks.conversation,
    getStudyHelperReviewTranscript: mocks.transcript,
    markStudyHelperReview: mocks.mark,
  },
}))

const conversation = (id: number, name: string) => ({
  id, cohort: { id: 3, name: 'Helper Cohort' }, learner: { id: 10 + id, full_name: name },
  exercise: { content_block_id: 7, title: 'Sum a list', lesson_id: 2, lesson_title: 'Loops' },
  started_at: '2026-12-09T02:00:00Z', last_message_at: '2026-12-09T02:07:00Z', learner_visible: true,
  ladder_step: 1, highest_step: 1, answer_request_count: 0, flags: [], messages: [],
})
const response = (markId: number, name: string, note: string) => ({
  data: {
    exercise_ref: 'loops/sum-list',
    course_key: 'python-fundamentals',
    conversation: conversation(100 + markId, name),
    mark: {
      id: markId, sample_week: '2026-12-07', verdict: 'problem', note, marked_at: '2026-12-09T02:00:00Z',
      school: { id: 1, name: 'Review School' }, cohort: { id: 3, name: 'Helper Cohort' },
      conversation: { id: 100 + markId, learner: { id: 10, full_name: name }, exercise: conversation(1, name).exercise,
        started_at: '2026-12-09T02:00:00Z', last_message_at: '2026-12-09T02:07:00Z', message_count: 2, highest_step: 1, flags: [] },
    },
  },
  error: null,
  status: 200,
})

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
})

it("keeps mark B's editor when mark A's answer arrives after B's", async () => {
  let resolveA: (value: unknown) => void = () => {}
  let resolveB: (value: unknown) => void = () => {}
  mocks.conversation.mockImplementation((markId: number) => new Promise((resolve) => {
    if (markId === 4) resolveA = resolve
    else resolveB = resolve
  }))
  const router = createMemoryRouter(withLeaveGuard([{ path: '/hint-helper/review/:markId', element: <ReviewHintConversation /> }]), {
    initialEntries: ['/hint-helper/review/4'],
  })
  await act(async () => root.render(<RouterProvider router={router} />))
  expect(mocks.conversation).toHaveBeenLastCalledWith(4)

  await act(async () => router.navigate('/hint-helper/review/5'))
  expect(mocks.conversation).toHaveBeenLastCalledWith(5)
  await act(async () => resolveB(response(5, 'Ben Cruz', 'Note for B')))
  await act(async () => resolveA(response(4, 'Ana Cruz', 'Note for A')))

  expect(host.querySelector('h1')?.textContent).toBe('Ben Cruz')
  expect(host.querySelector('[data-review-mark="5"]')).toBeTruthy()
  expect(host.querySelector('[data-review-mark="4"]')).toBeNull()
  expect(host.textContent).toContain('Note for B')
  expect(host.textContent).not.toContain('Note for A')
})
