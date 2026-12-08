// @vitest-environment jsdom
import { act, useEffect } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { WeeklyReview } from './WeeklyReview'

const mocks = vi.hoisted(() => ({ review: vi.fn(), sample: vi.fn(), problems: vi.fn(), mark: vi.fn() }))
vi.mock('../../../lib/api', () => ({
  api: {
    getStudyHelperReview: mocks.review,
    sampleStudyHelperReview: mocks.sample,
    getStudyHelperReviewProblems: mocks.problems,
    markStudyHelperReview: mocks.mark,
  },
}))

type Verdict = 'fine' | 'problem' | null
const mark = (id: number, verdict: Verdict = null, note: string | null = null) => ({
  id, sample_week: '2026-12-07', verdict, note, marked_at: verdict ? '2026-12-09T02:00:00Z' : null,
  school: { id: 1, name: 'Review School' }, cohort: { id: 3, name: 'Helper Cohort' },
  conversation: {
    id: 100 + id, learner: { id: 10 + id, full_name: `Learner ${id}` }, exercise: { content_block_id: 7, title: 'Sum a list', lesson_id: 2, lesson_title: 'Loops' },
    started_at: '2026-12-09T01:00:00Z', last_message_at: '2026-12-09T01:07:00Z', message_count: 4, highest_step: 2, flags: ['blocked_reply'],
  },
})
const weeks = [{ sample_week: '2026-12-07', sampled_count: 2, reviewed_count: 1, problem_count: 0 }]
const review = (sample = [mark(1), mark(2, 'fine')]) => ({ data: { review: { sample_size: 10, sample, weeks } }, error: null, status: 200 })

let host: HTMLDivElement
let root: Root
const seen = { location: '' }

function Where() {
  const current = useLocation()
  useEffect(() => { seen.location = `${current.pathname}${current.search}` })
  return null
}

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

const button = (label: string, scope: ParentNode = host) => [...scope.querySelectorAll('button')].find((item) => item.textContent?.trim().startsWith(label))

async function render(path = '/hint-helper/review') {
  await act(async () => root.render(<MemoryRouter initialEntries={[path]}><WeeklyReview /><Where /></MemoryRouter>))
}

it("lists this week's sample with school, cohort and a link to each conversation, and the weekly counts", async () => {
  mocks.review.mockResolvedValue(review())
  await render()
  const text = host.textContent ?? ''
  expect(text).toContain('1 of 2 reviewed')
  expect(text).toContain('Review School · Helper Cohort')
  expect(text).toContain('Blocked reply')
  expect(host.querySelector('a')?.getAttribute('href')).toBe('/hint-helper/review/1')
  expect(text).toContain('Reviewed each week')
  expect(text).toContain('Dec 7, 2026')
  expect(text).toContain('1 of 2')
  const second = host.querySelector('[data-review-mark="2"]')!
  expect(button('Fine', second)!.getAttribute('aria-pressed')).toBe('true')
})

it('Sample 10 adds conversations and says how many', async () => {
  mocks.review.mockResolvedValue(review([]))
  await render()
  expect(host.textContent).toContain('No conversations sampled this week')
  mocks.sample.mockResolvedValue({ data: { added: 2, review: review().data.review }, error: null, status: 200 })
  await act(async () => button('Sample 10')!.click())
  expect(mocks.sample).toHaveBeenCalledTimes(1)
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe('Added 2 conversations.')
  expect(host.textContent).toContain('Learner 1')

  mocks.sample.mockResolvedValue({ data: { added: 0, review: review().data.review }, error: null, status: 200 })
  await act(async () => button('Sample 10')!.click())
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe('No more conversations from the past week.')
  const status = host.querySelector('[data-sample-status]')!
  expect(status.className).toContain('h-5')
  expect(status.closest('[role="group"]'), 'the status is on its own line, not in the filter row').toBeNull()
})

it('marks a conversation a problem with a note: the note opens below, and Saved keeps its reserved line', async () => {
  mocks.review.mockResolvedValue(review())
  await render()
  const row = host.querySelector('[data-review-mark="1"]')!
  const status = row.querySelector('[role="status"]')!
  expect(status.className).toContain('min-h-5')
  expect(row.querySelector('textarea')).toBeNull()

  await act(async () => button('Problem', row)!.click())
  const note = row.querySelector('textarea')!
  expect(note).toBeTruthy()
  expect(note.getAttribute('maxlength')).toBe('500')
  expect(button('Problem', row)!.getAttribute('aria-pressed')).toBe('true')

  await act(async () => {
    const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
    setter.call(note, 'Gave the fix away')
    note.dispatchEvent(new Event('input', { bubbles: true }))
  })
  mocks.mark.mockResolvedValue({ data: { mark: mark(1, 'problem', 'Gave the fix away') }, error: null, status: 200 })
  await act(async () => button('Save as problem', row)!.click())
  expect(mocks.mark).toHaveBeenCalledWith(1, { verdict: 'problem', note: 'Gave the fix away' })
  expect(row.querySelector('textarea')).toBeNull()
  expect(row.querySelector('[role="status"]')!.textContent).toBe('Saved')
  expect(row.textContent).toContain('Gave the fix away')
  expect(row.querySelector('[role="status"]')).toBe(status)
})

it('a refused mark keeps the note open and says why', async () => {
  mocks.review.mockResolvedValue(review())
  await render()
  const row = host.querySelector('[data-review-mark="1"]')!
  await act(async () => button('Fine', row)!.click())
  mocks.mark.mockResolvedValue({ data: null, error: 'note must be text of at most 500 characters', status: 422 })
  await act(async () => button('Save as fine', row)!.click())
  expect(row.querySelector('textarea')).toBeTruthy()
  expect(row.querySelector('[role="status"]')!.textContent).toBe('note must be text of at most 500 characters')
})

it('the Problems filter lists the backlog from every week, kept in the address', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValue({ data: { marks: [mark(3, 'problem', 'Too direct')], page: 1, per_page: 25, total_count: 1 }, error: null, status: 200 })
  await render()
  await act(async () => button('Problems')!.click())
  expect(seen.location).toBe('/hint-helper/review?view=problems')
  expect(mocks.problems).toHaveBeenCalledWith(1)
  const text = host.textContent ?? ''
  expect(text).toContain('evaluation backlog')
  expect(text).toContain('Too direct')
  expect(text).toContain('Week of Dec 7, 2026')
  expect(button('Problems')!.getAttribute('aria-pressed')).toBe('true')
})

it('anyone but the owner sees the review is unavailable', async () => {
  mocks.review.mockResolvedValue({ data: null, error: 'Not found', status: 404 })
  await render()
  expect(host.textContent).toContain('Weekly review unavailable')
  expect(button('Sample')).toBeUndefined()
})
