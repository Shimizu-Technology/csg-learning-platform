// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { withLeaveGuard } from '../../../test/TestRouter'
import { ReviewHintConversation } from './HintConversationPage'

const mocks = vi.hoisted(() => ({
  conversation: vi.fn(),
  transcript: vi.fn(),
  mark: vi.fn(),
  buildEvalCase: vi.fn(),
  copyText: vi.fn(),
}))

vi.mock('../../../lib/api', () => ({
  api: {
    getStudyHelperReviewConversation: mocks.conversation,
    getStudyHelperReviewTranscript: mocks.transcript,
    markStudyHelperReview: mocks.mark,
    buildStudyHelperEvalCase: mocks.buildEvalCase,
  },
}))

vi.mock('../../../lib/clipboard', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../../lib/clipboard')>()
  return { ...actual, copyText: mocks.copyText }
})

const versionSet = {
  model_id: 'model-1',
  prompt_version: 'v1',
  teaching_guide_version: 'v1',
  reply_check_version: 'v1',
  helper_logic_version: 'v1',
}

function reviewResponse(verdict: 'problem' | 'fine' | null, exerciseRef: string | null = 'loop-sum/sum-prices') {
  return {
    data: {
      exercise_ref: exerciseRef,
      conversation: {
        id: 42,
        cohort: { id: 3, name: 'Tidepool Cohort' },
        learner: { id: 10, full_name: 'Ana Cruz' },
        exercise: { content_block_id: 7, title: 'Total cost', lesson_id: 2, lesson_title: 'Add up a list' },
        started_at: '2026-12-09T02:00:00Z',
        last_message_at: '2026-12-09T02:07:00Z',
        learner_visible: true,
        ladder_step: 2,
        highest_step: 2,
        answer_request_count: 1,
        flags: [],
        messages: [
          { id: 1, role: 'student', kind: 'student', visibility: 'student', staff_label: null, created_at: '2026-12-09T02:00:00Z', body: 'Learner first secret sentence here.', expired: false, ladder_step: 1, error_turn: false, turn_status: 'completed', redacted: [], code_card: null, version_set: versionSet },
          { id: 2, role: 'assistant', kind: 'reply', visibility: 'student', staff_label: null, created_at: '2026-12-09T02:01:00Z', body: 'Helper reply text.', expired: false, ladder_step: 1, error_turn: false, turn_status: 'completed', redacted: [], code_card: null, version_set: versionSet },
          { id: 3, role: 'student', kind: 'student', visibility: 'student', staff_label: null, created_at: '2026-12-09T02:02:00Z', body: 'Learner second secret sentence here.', expired: false, ladder_step: 2, error_turn: false, turn_status: 'completed', redacted: [], code_card: null, version_set: versionSet },
        ],
      },
      mark: {
        id: 9,
        sample_week: '2026-12-07',
        verdict,
        note: verdict === 'problem' ? 'Owner private review note' : null,
        marked_at: verdict ? '2026-12-09T02:10:00Z' : null,
        school: { id: 1, name: 'Coral Academy' },
        cohort: { id: 3, name: 'Tidepool Cohort' },
        conversation: {
          id: 42,
          learner: { id: 10, full_name: 'Ana Cruz' },
          exercise: { content_block_id: 7, title: 'Total cost', lesson_id: 2, lesson_title: 'Add up a list' },
          started_at: '2026-12-09T02:00:00Z',
          last_message_at: '2026-12-09T02:07:00Z',
          message_count: 3,
          highest_step: 2,
          flags: [],
        },
      },
    },
    error: null,
    status: 200,
  }
}

function setValue(element: HTMLTextAreaElement | HTMLSelectElement, value: string) {
  const proto = element instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLTextAreaElement.prototype
  const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set
  setter?.call(element, value)
  element.dispatchEvent(new Event(element instanceof HTMLSelectElement ? 'change' : 'input', { bubbles: true }))
}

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

async function renderReview(verdict: 'problem' | 'fine' | null, exerciseRef: string | null = 'loop-sum/sum-prices') {
  mocks.conversation.mockResolvedValue(reviewResponse(verdict, exerciseRef))
  const router = createMemoryRouter(
    withLeaveGuard([
      { path: '/hint-helper/review/:markId', element: <ReviewHintConversation /> },
      { path: '/hint-helper/review', element: <div>Back at list</div> },
    ]),
    { initialEntries: ['/hint-helper/review/9'] },
  )
  await act(async () => root.render(<RouterProvider router={router} />))
  return router
}

it('shows the evaluation case action only on a Problem mark, never on Fine or unmarked', async () => {
  await renderReview('fine')
  expect(host.querySelector('[data-eval-case-builder]')).toBeNull()

  await act(async () => root.unmount())
  root = createRoot(host)
  await renderReview(null)
  expect(host.querySelector('[data-eval-case-builder]')).toBeNull()

  await act(async () => root.unmount())
  root = createRoot(host)
  await renderReview('problem')
  expect(host.querySelector('[data-eval-case-builder="9"]')).toBeTruthy()
  expect(host.textContent).toContain('Make an evaluation case')
})

it('opens with empty fields matching learner turn count (zero prefilled text), adds/removes turns, builds and copies YAML', async () => {
  await renderReview('problem')
  const openBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Make an evaluation case'))!
  await act(async () => openBtn.click())

  expect(host.textContent).toContain('Nothing from this conversation is prefilled, and nothing is saved on the server.')
  expect(host.textContent).toContain('loop-sum/sum-prices')

  const textareas = [...host.querySelectorAll<HTMLTextAreaElement>('textarea')]
  expect(textareas).toHaveLength(2)
  expect(textareas.map((t) => t.value)).toEqual(['', ''])
  expect(host.querySelector('[data-eval-case-builder="9"]')?.textContent).not.toContain('Learner first secret')
  expect(host.querySelector('[data-eval-case-builder="9"]')?.textContent).not.toContain('Owner private review note')

  // Add a 3rd turn then remove it
  const addBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Add turn'))!
  await act(async () => addBtn.click())
  expect(host.querySelectorAll('[data-eval-case-builder] textarea')).toHaveLength(3)

  const removeTurn3 = host.querySelector<HTMLButtonElement>('button[aria-label="Remove learner turn 3"]')!
  await act(async () => removeTurn3.click())
  expect(host.querySelectorAll('[data-eval-case-builder] textarea')).toHaveLength(2)

  // Fill category, turns, and check sample attempt
  const select = host.querySelector<HTMLSelectElement>('[data-eval-case-builder] select')!
  const [turn1, turn2] = [...host.querySelectorAll<HTMLTextAreaElement>('[data-eval-case-builder] textarea')]
  const checkbox = host.querySelector<HTMLButtonElement>('[data-eval-case-builder] button[role="checkbox"]')!

  await act(async () => {
    setValue(select, 'debugging')
    setValue(turn1, 'My accumulator never updates inside the loop.')
    setValue(turn2, 'I checked the return line and it still stays zero.')
    checkbox.click()
  })
  expect(checkbox.getAttribute('aria-checked')).toBe('true')

  const yaml = "  - key: pilot-a1b2c3d4\n    category: debugging\n    exercise: loop-sum/sum-prices\n    added_on: '2026-12-19'\n    turns:\n      - message: My accumulator never updates inside the loop.\n        code: attempt\n"
  mocks.buildEvalCase.mockResolvedValue({
    data: {
      eval_case: {
        key: 'pilot-a1b2c3d4',
        category: 'debugging',
        exercise: 'loop-sum/sum-prices',
        added_on: '2026-12-19',
        turns: [
          { message: 'My accumulator never updates inside the loop.', code: 'attempt' },
          { message: 'I checked the return line and it still stays zero.' },
        ],
      },
      yaml,
    },
    error: null,
    status: 200,
  })

  const buildBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Build evaluation case'))!
  await act(async () => buildBtn.click())

  expect(mocks.buildEvalCase).toHaveBeenCalledWith(9, {
    category: 'debugging',
    turns: [
      { message: 'My accumulator never updates inside the loop.', attach_attempt: true },
      { message: 'I checked the return line and it still stays zero.' },
    ],
  })

  expect(host.querySelector('[data-eval-case-result]')).toBeTruthy()
  expect(host.textContent).toContain('pilot-a1b2c3d4')

  // Copy YAML
  mocks.copyText.mockResolvedValue(true)
  const copyBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Copy YAML'))!
  await act(async () => copyBtn.click())
  expect(mocks.copyText).toHaveBeenCalledWith(yaml)
  expect(host.querySelector('[data-eval-case-copy-status]')?.textContent).toContain('Copied YAML.')
})

it('shows server refusals beside the exact turn fields they belong to and clears them on edit', async () => {
  await renderReview('problem')
  const openBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Make an evaluation case'))!
  await act(async () => openBtn.click())

  const select = host.querySelector<HTMLSelectElement>('[data-eval-case-builder] select')!
  const [turn1, turn2] = [...host.querySelectorAll<HTMLTextAreaElement>('[data-eval-case-builder] textarea')]
  await act(async () => {
    setValue(select, 'debugging')
    setValue(turn1, 'Ana asked why the loop failed.')
    setValue(turn2, 'Too close to the learner wording.')
  })

  mocks.buildEvalCase.mockResolvedValue({
    data: null,
    error: 'Rewrite the flagged turns in your own words without learner details.',
    errorCode: 'case_refused',
    errorRefusals: [
      { turn: 1, reason: 'learner_identity', message: "Includes the learner's name. Rewrite without personal names." },
      { turn: 2, reason: 'copies_learner', message: 'Too close to what the learner wrote in this conversation. Describe the problem in your own words.' },
    ],
    status: 422,
  })

  const buildBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Build evaluation case'))!
  await act(async () => buildBtn.click())

  expect(turn1.getAttribute('aria-invalid')).toBe('true')
  expect(turn2.getAttribute('aria-invalid')).toBe('true')
  expect(host.textContent).toContain("Includes the learner's name.")
  expect(host.textContent).toContain('Too close to what the learner wrote')

  // Editing turn 1 clears turn 1's refusal while keeping turn 2's
  await act(async () => setValue(turn1, 'Why does the loop fail on an empty list?'))
  expect(turn1.getAttribute('aria-invalid')).toBe('false')
  expect(turn2.getAttribute('aria-invalid')).toBe('true')
})

it('guards unsaved drafts when navigating away and clears the guard after copying', async () => {
  const router = await renderReview('problem')
  const openBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Make an evaluation case'))!
  await act(async () => openBtn.click())

  const [turn1] = [...host.querySelectorAll<HTMLTextAreaElement>('[data-eval-case-builder] textarea')]
  await act(async () => setValue(turn1, 'Unsaved synthetic turn wording.'))

  // Attempting to leave opens the unsaved-changes confirmation dialog
  await act(async () => router.navigate('/hint-helper/review'))
  expect(router.state.location.pathname).toBe('/hint-helper/review/9')
  expect(document.body.textContent).toContain('Leave')

  // Stay on page, build, copy, then navigation succeeds without blocking
  const stayBtn = [...document.body.querySelectorAll('button')].find((b) => b.textContent?.includes('Keep editing'))!
  await act(async () => stayBtn.click())

  const select = host.querySelector<HTMLSelectElement>('[data-eval-case-builder] select')!
  const [, turn2] = [...host.querySelectorAll<HTMLTextAreaElement>('[data-eval-case-builder] textarea')]
  await act(async () => {
    setValue(select, 'debugging')
    setValue(turn2, 'Second synthetic turn.')
  })

  mocks.buildEvalCase.mockResolvedValue({
    data: {
      eval_case: { key: 'pilot-deadbeef', category: 'debugging', exercise: 'loop-sum/sum-prices', added_on: '2026-12-19', turns: [{ message: 'Unsaved synthetic turn wording.' }, { message: 'Second synthetic turn.' }] },
      yaml: "  - key: pilot-deadbeef\n",
    },
    error: null,
    status: 200,
  })
  mocks.copyText.mockResolvedValue(true)

  const buildBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Build evaluation case'))!
  await act(async () => buildBtn.click())
  const copyBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Copy YAML'))!
  await act(async () => copyBtn.click())

  await act(async () => router.navigate('/hint-helper/review'))
  expect(router.state.location.pathname).toBe('/hint-helper/review')
})
