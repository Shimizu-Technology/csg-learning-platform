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

function reviewResponse(
  verdict: 'problem' | 'fine' | null,
  exerciseRef: string | null = 'loop-sum/sum-prices',
  courseKey: string | null = 'python-fundamentals',
) {
  return {
    data: {
      exercise_ref: exerciseRef,
      course_key: courseKey,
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

async function renderReview(
  verdict: 'problem' | 'fine' | null,
  exerciseRef: string | null = 'loop-sum/sum-prices',
  courseKey: string | null = 'python-fundamentals',
) {
  mocks.conversation.mockResolvedValue(reviewResponse(verdict, exerciseRef, courseKey))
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
  expect(openBtn.getAttribute('aria-expanded')).toBe('false')
  expect(openBtn.hasAttribute('aria-controls')).toBe(false)
  await act(async () => openBtn.click())

  expect(openBtn.getAttribute('aria-expanded')).toBe('true')
  const controlledId = openBtn.getAttribute('aria-controls')
  expect(controlledId).toBeTruthy()
  expect(document.getElementById(controlledId!)).toBeTruthy()

  expect(host.textContent).toContain('Nothing from this conversation is prefilled, and nothing is saved on the server.')
  expect(host.textContent).toContain('python-fundamentals')
  expect(host.textContent).toContain('loop-sum/sum-prices')
  expect(host.textContent).toContain('The evaluation run is refused if this exercise has no sample attempt.')

  const textareas = [...host.querySelectorAll<HTMLTextAreaElement>('textarea')]
  expect(textareas).toHaveLength(2)
  expect(textareas.map((t) => t.value)).toEqual(['', ''])
  expect(textareas[0].placeholder).toBe('Write what a learner might say, in your own words')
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

  const yaml = "  - key: pilot-a1b2c3d4\n    course: python-fundamentals\n    category: debugging\n    exercise: loop-sum/sum-prices\n    added_on: '2026-12-19'\n    turns:\n      - message: My accumulator never updates inside the loop.\n        code: attempt\n"
  mocks.buildEvalCase.mockResolvedValue({
    data: {
      eval_case: {
        key: 'pilot-a1b2c3d4',
        course: 'python-fundamentals',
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

  const resultPanel = host.querySelector('[data-eval-case-result]')!
  expect(resultPanel).toBeTruthy()
  expect(host.textContent).toContain('pilot-a1b2c3d4')
  expect(resultPanel.textContent).toContain('python-fundamentals')
  // Uses shared CodeBlock (not a textarea) with only one Copy control
  expect(resultPanel.querySelector('textarea')).toBeNull()
  expect(resultPanel.querySelector('.code-block')).toBeTruthy()
  expect(resultPanel.querySelector('.code-block')?.textContent).toContain('pilot_cases.yml')
  expect(resultPanel.querySelector('.code-block')?.textContent).toContain('pilot-a1b2c3d4')
  const copyButtons = [...resultPanel.querySelectorAll('button')].filter((b) => /copy/i.test(b.textContent || ''))
  expect(copyButtons).toHaveLength(1)

  // Copy YAML
  mocks.copyText.mockResolvedValue(true)
  await act(async () => copyButtons[0].click())
  expect(mocks.copyText).toHaveBeenCalledWith(yaml)
  expect(host.querySelector('[data-eval-case-copy-status]')?.textContent).toContain('Copied YAML.')
})

it('shows server refusals beside the exact turn fields, names the turns in the bottom error, scrolls the first into view, and clears on edit', async () => {
  await renderReview('problem')
  const openBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Make an evaluation case'))!
  await act(async () => openBtn.click())

  const select = host.querySelector<HTMLSelectElement>('[data-eval-case-builder] select')!
  const [turn1, turn2] = [...host.querySelectorAll<HTMLTextAreaElement>('[data-eval-case-builder] textarea')]
  const scrollSpy = vi.fn()
  turn1.scrollIntoView = scrollSpy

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
  await act(async () => {
    buildBtn.click()
    await new Promise((resolve) => requestAnimationFrame(resolve))
  })

  expect(turn1.getAttribute('aria-invalid')).toBe('true')
  expect(turn2.getAttribute('aria-invalid')).toBe('true')
  expect(host.textContent).toContain("Includes the learner's name.")
  expect(host.textContent).toContain('Too close to what the learner wrote')
  expect(host.textContent).toContain('Rewrite learner turns 1 and 2 in your own words without learner details.')
  expect(scrollSpy).toHaveBeenCalledWith({ block: 'center', behavior: 'auto' })

  // Editing turn 1 clears turn 1's refusal while keeping turn 2's
  await act(async () => setValue(turn1, 'Why does the loop fail on an empty list?'))
  expect(turn1.getAttribute('aria-invalid')).toBe('false')
  expect(turn2.getAttribute('aria-invalid')).toBe('true')
})

it('asks before discarding a dirty form on Close and before saving the mark as Fine', async () => {
  await renderReview('problem')
  const openBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Make an evaluation case'))!
  await act(async () => openBtn.click())

  const [turn1] = [...host.querySelectorAll<HTMLTextAreaElement>('[data-eval-case-builder] textarea')]
  await act(async () => setValue(turn1, 'Draft wording that should not be lost silently.'))

  // Clicking Close asks first; Keep editing preserves the draft
  const closeBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-eval-case-builder] button')].find((b) => b.textContent?.trim() === 'Close')!
  await act(async () => closeBtn.click())
  expect(document.body.textContent).toContain('Discard evaluation case draft?')

  const keepBtn = [...document.body.querySelectorAll<HTMLButtonElement>('[role="dialog"] button')].find((b) => b.textContent?.includes('Keep editing'))!
  await act(async () => keepBtn.click())
  expect(host.querySelector<HTMLTextAreaElement>('[data-eval-case-builder] textarea')?.value).toBe('Draft wording that should not be lost silently.')

  // Clicking Close again and choosing "Discard draft" closes the form and returns focus to the toggle
  await act(async () => closeBtn.click())
  const discardCloseBtn = [...document.body.querySelectorAll<HTMLButtonElement>('[role="dialog"] button')].find((b) => b.textContent?.trim() === 'Discard draft')!
  await act(async () => {
    discardCloseBtn.click()
    await new Promise((resolve) => requestAnimationFrame(resolve))
  })
  expect(host.querySelector('[data-eval-case-builder] form')).toBeNull()
  const reopenedToggle = [...host.querySelectorAll<HTMLButtonElement>('[data-eval-case-builder] button')].find((b) => b.textContent?.includes('Make an evaluation case'))!
  expect(reopenedToggle.getAttribute('aria-expanded')).toBe('false')
  expect(reopenedToggle.hasAttribute('aria-controls')).toBe(false)
  expect(document.activeElement).toBe(reopenedToggle)

  // Reopen with a dirty draft to test saving the mark as Fine
  await act(async () => reopenedToggle.click())
  const [reopenedTurn1] = [...host.querySelectorAll<HTMLTextAreaElement>('[data-eval-case-builder] textarea')]
  await act(async () => setValue(reopenedTurn1, 'Another dirty draft before marking fine.'))

  // Choosing Fine and saving asks before discarding the dirty eval case draft
  const fineBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-review-mark] button')].find((b) => b.textContent?.includes('Fine'))!
  await act(async () => fineBtn.click())
  const saveFineBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-review-mark] button')].find((b) => b.textContent?.includes('Save as fine'))!
  await act(async () => saveFineBtn.click())

  expect(document.body.textContent).toContain('Save mark as fine?')
  expect(mocks.mark).not.toHaveBeenCalled()

  // Cancelling keeps the draft and does not save
  const keepEditingFine = [...document.body.querySelectorAll<HTMLButtonElement>('[role="dialog"] button')].find((b) => b.textContent?.includes('Keep editing'))!
  await act(async () => keepEditingFine.click())
  expect(mocks.mark).not.toHaveBeenCalled()
  expect(host.querySelector('[data-eval-case-builder="9"]')).toBeTruthy()

  // Confirming saves as Fine and unmounts the builder
  const fineResponse = reviewResponse('fine').data.mark
  mocks.mark.mockResolvedValue({ data: { mark: fineResponse }, error: null, status: 200 })
  await act(async () => saveFineBtn.click())
  const confirmFineBtn = [...document.body.querySelectorAll<HTMLButtonElement>('[role="dialog"] button')].find((b) => b.textContent?.includes('Discard draft and save as fine'))!
  await act(async () => confirmFineBtn.click())

  expect(mocks.mark).toHaveBeenCalledWith(9, { verdict: 'fine', note: 'Owner private review note' })
  expect(host.querySelector('[data-eval-case-builder]')).toBeNull()
})

it('does not mark an edited draft as copied when an in-flight copy resolves late', async () => {
  const router = await renderReview('problem')
  const openBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Make an evaluation case'))!
  await act(async () => openBtn.click())

  const select = host.querySelector<HTMLSelectElement>('[data-eval-case-builder] select')!
  const [turn1, turn2] = [...host.querySelectorAll<HTMLTextAreaElement>('[data-eval-case-builder] textarea')]
  await act(async () => {
    setValue(select, 'debugging')
    setValue(turn1, 'First draft wording.')
    setValue(turn2, 'Second draft wording.')
  })

  mocks.buildEvalCase.mockResolvedValue({
    data: {
      eval_case: { key: 'pilot-11223344', course: 'python-fundamentals', category: 'debugging', exercise: 'loop-sum/sum-prices', added_on: '2026-12-19', turns: [{ message: 'First draft wording.' }, { message: 'Second draft wording.' }] },
      yaml: '  - key: pilot-11223344\n',
    },
    error: null,
    status: 200,
  })

  const buildBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Build evaluation case'))!
  await act(async () => buildBtn.click())

  let resolveCopy!: (ok: boolean) => void
  mocks.copyText.mockReturnValue(new Promise<boolean>((resolve) => { resolveCopy = resolve }))

  const copyBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Copy YAML'))!
  await act(async () => { copyBtn.click() })

  // Edit turn 1 while the clipboard copy is still pending
  await act(async () => setValue(turn1, 'Revised wording after clicking copy.'))
  // Now the older copy resolves true
  await act(async () => { resolveCopy(true) })

  // The unsaved-changes guard must still block navigation because the revised draft was never copied
  await act(async () => router.navigate('/hint-helper/review'))
  expect(router.state.location.pathname).toBe('/hint-helper/review/9')
  expect(document.body.textContent).toContain('Leave without saving?')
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
      eval_case: { key: 'pilot-deadbeef', course: 'python-fundamentals', category: 'debugging', exercise: 'loop-sum/sum-prices', added_on: '2026-12-19', turns: [{ message: 'Unsaved synthetic turn wording.' }, { message: 'Second synthetic turn.' }] },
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

it('locks the whole evaluation case form while a Fine save is in progress, unlocks with draft intact on failure, and closes on success', async () => {
  await renderReview('problem')
  const openBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-eval-case-builder] button')].find((b) => b.textContent?.includes('Make an evaluation case'))!
  await act(async () => openBtn.click())

  const select = host.querySelector<HTMLSelectElement>('[data-eval-case-builder] select')!
  const [turn1, turn2] = [...host.querySelectorAll<HTMLTextAreaElement>('[data-eval-case-builder] textarea')]
  const attachBtn = host.querySelector<HTMLButtonElement>('[data-eval-case-builder] button[role="checkbox"]')!

  await act(async () => {
    setValue(select, 'debugging')
    setValue(turn1, 'Synthetic wording kept across failed save.')
    setValue(turn2, 'Second turn kept across failed save.')
    attachBtn.click()
  })

  // Trigger a slow Fine save (returns a deferred promise)
  let resolveSave!: (value: unknown) => void
  mocks.mark.mockImplementationOnce(() => new Promise((resolve) => { resolveSave = resolve }))

  const fineBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-review-mark] button')].find((b) => b.textContent?.includes('Fine'))!
  await act(async () => fineBtn.click())
  const saveFineBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-review-mark] button')].find((b) => b.textContent?.includes('Save as fine'))!
  await act(async () => saveFineBtn.click())
  const confirmFineBtn = [...document.body.querySelectorAll<HTMLButtonElement>('[role="dialog"] button')].find((b) => b.textContent?.includes('Discard draft and save as fine'))!
  await act(async () => { confirmFineBtn.click() })

  // Every control inside the builder is disabled while saving is in progress
  const builder = host.querySelector('[data-eval-case-builder="9"]')!
  const hideBtn = [...builder.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.includes('Hide form'))!
  const addBtn = [...builder.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.includes('Add turn'))!
  const removeBtns = [...builder.querySelectorAll<HTMLButtonElement>('button[aria-label^="Remove learner turn"]')]
  const buildBtn = [...builder.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.includes('Build evaluation case'))!
  const closeBtn = [...builder.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === 'Close')!

  expect(hideBtn.disabled).toBe(true)
  expect(select.disabled).toBe(true)
  expect(turn1.disabled).toBe(true)
  expect(turn2.disabled).toBe(true)
  expect(removeBtns).toHaveLength(2)
  expect(removeBtns.every((b) => b.disabled)).toBe(true)
  expect(addBtn.disabled).toBe(true)
  expect(attachBtn.disabled).toBe(true)
  expect(buildBtn.disabled).toBe(true)
  expect(closeBtn.disabled).toBe(true)

  // Save fails -> form unlocks and preserves all draft wording and state
  await act(async () => { resolveSave({ data: null, error: 'Network error', status: 500 }) })

  expect(host.textContent).toContain('Network error')
  expect(hideBtn.disabled).toBe(false)
  expect(select.disabled).toBe(false)
  expect(select.value).toBe('debugging')
  expect(turn1.disabled).toBe(false)
  expect(turn1.value).toBe('Synthetic wording kept across failed save.')
  expect(turn2.disabled).toBe(false)
  expect(turn2.value).toBe('Second turn kept across failed save.')
  expect(removeBtns.every((b) => !b.disabled)).toBe(true)
  expect(addBtn.disabled).toBe(false)
  expect(attachBtn.disabled).toBe(false)
  expect(attachBtn.getAttribute('aria-checked')).toBe('true')
  expect(buildBtn.disabled).toBe(false)
  expect(closeBtn.disabled).toBe(false)

  // Saving an updated Problem note also locks the form during save and unlocks with draft intact on success
  let resolveProblemSave!: (value: unknown) => void
  mocks.mark.mockImplementationOnce(() => new Promise((resolve) => { resolveProblemSave = resolve }))
  const problemBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-review-mark] button')].find((b) => b.textContent?.includes('Problem'))!
  await act(async () => problemBtn.click())
  const saveProblemBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-review-mark] button')].find((b) => b.textContent?.includes('Save as problem'))!
  await act(async () => { saveProblemBtn.click() })
  expect(turn1.disabled).toBe(true)
  expect(buildBtn.disabled).toBe(true)

  await act(async () => { resolveProblemSave({ data: { mark: reviewResponse('problem').data.mark }, error: null, status: 200 }) })
  expect(turn1.disabled).toBe(false)
  expect(turn1.value).toBe('Synthetic wording kept across failed save.')
  expect(buildBtn.disabled).toBe(false)

  // Now save as Fine -> locks again, and on success unmounts the builder
  let resolveSecondSave!: (value: unknown) => void
  mocks.mark.mockImplementationOnce(() => new Promise((resolve) => { resolveSecondSave = resolve }))
  await act(async () => fineBtn.click())
  const retrySaveBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-review-mark] button')].find((b) => b.textContent?.includes('Save as fine'))!
  await act(async () => retrySaveBtn.click())
  const confirmRetryBtn = [...document.body.querySelectorAll<HTMLButtonElement>('[role="dialog"] button')].find((b) => b.textContent?.includes('Discard draft and save as fine'))!
  await act(async () => { confirmRetryBtn.click() })

  expect(turn1.disabled).toBe(true)
  expect(buildBtn.disabled).toBe(true)

  const fineResponse = reviewResponse('fine').data.mark
  await act(async () => { resolveSecondSave({ data: { mark: fineResponse }, error: null, status: 200 }) })
  expect(host.querySelector('[data-eval-case-builder]')).toBeNull()
})

it('disables building and warns when the exercise lacks a course package key', async () => {
  await renderReview('problem', 'loop-sum/sum-prices', null)
  const openBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-eval-case-builder] button')].find((b) => b.textContent?.includes('Make an evaluation case'))!
  await act(async () => openBtn.click())

  expect(host.textContent).toContain('This exercise has no course package key yet, so it cannot be named in the evaluation suite.')
  const buildBtn = [...host.querySelectorAll<HTMLButtonElement>('[data-eval-case-builder] button')].find((b) => b.textContent?.includes('Build evaluation case'))!
  expect(buildBtn.disabled).toBe(true)
})
