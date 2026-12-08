// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { HintLadders } from './HintLadders'

const mocks = vi.hoisted(() => ({ getLadders: vi.fn(), reset: vi.fn() }))
vi.mock('../../../lib/api', () => ({ api: { getStudyHelperLadders: mocks.getLadders, resetStudyHelperLadder: mocks.reset } }))

const ladder = {
  content_block_id: 7, exercise_title: 'Sum a list', lesson_id: 2, lesson_title: 'Loops', thread_count: 3, ladder_step: 4, highest_step: 4,
  examples_used: 2, example_budget: 2, last_message_at: '2026-12-07T01:00:00Z', ladder_reset_at: null,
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

const button = (label: string) => [...host.querySelectorAll('button')].find((item) => item.textContent === label)

async function render(ladders: object[]) {
  mocks.getLadders.mockResolvedValue({ data: { ladders }, error: null, status: 200 })
  await act(async () => root.render(<MemoryRouter><HintLadders cohortId={3} studentId={11} /></MemoryRouter>))
}

it('shows nothing when the learner has no helper conversations, or the viewer may not see them', async () => {
  await render([])
  expect(mocks.getLadders).toHaveBeenCalledWith(3, 11)
  expect(host.innerHTML).toBe('')

  mocks.getLadders.mockResolvedValue({ data: null, error: 'Forbidden', status: 403 })
  await act(async () => root.render(<MemoryRouter><HintLadders cohortId={4} studentId={11} /></MemoryRouter>))
  expect(host.innerHTML).toBe('')
})

it('shows each exercise\'s step and examples used, and resets one after a confirmation', async () => {
  await render([ladder])
  expect(host.textContent).toContain('Sum a list')
  expect(host.textContent).toContain('Step: Hand-off')
  expect(host.textContent).toContain('Examples used: 2 of 2')
  expect(host.textContent).toContain('3 conversations')
  expect(host.querySelector('[data-record-link]')?.textContent).toBe('Loops')

  await act(async () => button('Reset hints')!.click())
  expect(host.textContent).toContain('Start the hints over on this exercise?')
  mocks.reset.mockResolvedValueOnce({ data: null, error: 'You are not assigned to teach this cohort', status: 403 })
  await act(async () => button('Reset hints')!.click())
  expect(host.querySelector('[role="alert"]')?.textContent).toBe('You are not assigned to teach this cohort')

  const resetLadder = { ...ladder, ladder_step: 0, examples_used: 0, ladder_reset_at: '2026-12-07T02:00:00Z' }
  mocks.reset.mockResolvedValueOnce({ data: { ladder: resetLadder }, error: null, status: 200 })
  await act(async () => button('Reset hints')!.click())
  expect(mocks.reset).toHaveBeenLastCalledWith({ cohort_id: 3, user_id: 11, content_block_id: 7 })
  expect(host.textContent).toContain('Step: Ask')
  expect(host.textContent).toContain('Examples used: 0 of 2')
  expect(host.textContent).toContain('reset')
  expect(host.textContent).not.toContain('Start the hints over')
})

it('cancels without resetting', async () => {
  await render([ladder])
  await act(async () => button('Reset hints')!.click())
  await act(async () => button('Cancel')!.click())
  expect(mocks.reset).not.toHaveBeenCalled()
  expect(host.textContent).not.toContain('Start the hints over')
})
