// @vitest-environment jsdom
import { act, useEffect } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, MemoryRouter, RouterProvider, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { withLeaveGuard } from '../../../test/TestRouter'
import { WeeklyReview } from './WeeklyReview'

const mocks = vi.hoisted(() => ({ review: vi.fn(), usage: vi.fn(), sample: vi.fn(), problems: vi.fn(), mark: vi.fn() }))
vi.mock('../../../lib/api', () => ({
  api: {
    getStudyHelperReview: mocks.review,
    getStudyHelperReviewUsage: mocks.usage,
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
  mocks.usage.mockResolvedValue({ data: { schools: [] }, error: null, status: 200 })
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
  expect(status.closest('[data-review-status-line]')!.className).toContain('h-11')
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

/** A button in the open leave dialog; a closing copy is inert. */
const dialogButton = (label: string) =>
  [...document.querySelectorAll('button')].find((item) => item.textContent?.trim() === label && !item.closest('[inert]'))!

const setNote = async (row: Element, value: string) => {
  const note = row.querySelector('textarea')!
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(note, value)
    note.dispatchEvent(new Event('input', { bubbles: true }))
  })
}

it('disables the choice, the note and Cancel while a save is in flight, and keeps the draft when it fails', async () => {
  mocks.review.mockResolvedValue(review())
  await render()
  const row = host.querySelector('[data-review-mark="1"]')!
  await act(async () => button('Problem', row)!.click())
  await setNote(row, 'Too direct')
  let finish: (value: unknown) => void = () => {}
  mocks.mark.mockReturnValue(new Promise((resolve) => { finish = resolve }))
  await act(async () => button('Save as problem', row)!.click())

  const note = row.querySelector('textarea')!
  expect(note.disabled).toBe(true)
  expect(button('Fine', row)!.disabled).toBe(true)
  expect(button('Problem', row)!.disabled).toBe(true)
  expect(button('Cancel', row)!.disabled).toBe(true)
  await act(async () => button('Fine', row)!.click())
  expect(button('Problem', row)!.getAttribute('aria-pressed'), 'a tap during the save changes nothing').toBe('true')

  await act(async () => finish({ data: null, error: 'Server error', status: 500 }))
  expect(row.querySelector('textarea')!.disabled).toBe(false)
  expect(row.querySelector('textarea')!.value).toBe('Too direct')
  expect(button('Problem', row)!.getAttribute('aria-pressed')).toBe('true')
  expect(row.querySelector('[role="status"]')!.textContent).toBe('Server error')
})

const problemsPage = (marks: ReturnType<typeof mark>[], page = 1, total = marks.length) => ({ data: { marks, page, per_page: 25, total_count: total }, error: null, status: 200 })

it('reads the backlog again after a save: a mark changed to Fine leaves it, a note-only edit stays', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValue(problemsPage([mark(3, 'problem', 'Too direct'), mark(4, 'problem', 'Gave it away')]))
  await render('/hint-helper/review?view=problems')
  let row = host.querySelector('[data-review-mark="4"]')!

  // A note-only edit: the server still lists it.
  await act(async () => button('Problem', row)!.click())
  await setNote(row, 'Gave the fix away')
  mocks.mark.mockResolvedValue({ data: { mark: mark(4, 'problem', 'Gave the fix away') }, error: null, status: 200 })
  mocks.problems.mockResolvedValue(problemsPage([mark(3, 'problem', 'Too direct'), mark(4, 'problem', 'Gave the fix away')]))
  await act(async () => button('Save as problem', row)!.click())
  expect(mocks.problems).toHaveBeenLastCalledWith(1)
  expect(host.querySelector('[data-review-mark="4"]')!.textContent).toContain('Gave the fix away')

  // Changed to Fine: it leaves the backlog.
  row = host.querySelector('[data-review-mark="3"]')!
  await act(async () => button('Fine', row)!.click())
  mocks.mark.mockResolvedValue({ data: { mark: mark(3, 'fine', 'Too direct') }, error: null, status: 200 })
  mocks.problems.mockResolvedValue(problemsPage([mark(4, 'problem', 'Gave the fix away')]))
  await act(async () => button('Save as fine', row)!.click())
  expect(host.querySelector('[data-review-mark="3"]')).toBeNull()
  expect(host.querySelector('[data-review-mark="4"]')).toBeTruthy()
})

it('shows the page before when a save empties the last page of the backlog', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(30, 'problem', 'Last one')], 2, 26))
  await render('/hint-helper/review?view=problems&page=2')
  const row = host.querySelector('[data-review-mark="30"]')!
  await act(async () => button('Fine', row)!.click())
  mocks.mark.mockResolvedValue({ data: { mark: mark(30, 'fine', 'Last one') }, error: null, status: 200 })
  mocks.problems.mockResolvedValueOnce(problemsPage([], 2, 25)).mockResolvedValue(problemsPage([mark(3, 'problem', 'Too direct')], 1, 25))
  await act(async () => button('Save as fine', row)!.click())
  expect(seen.location).toBe('/hint-helper/review?view=problems')
  expect(mocks.problems).toHaveBeenLastCalledWith(1)
  expect(host.querySelector('[data-review-mark="3"]')).toBeTruthy()
})

it('asks before a plain click on a conversation drops an unsaved note, and a modified click opens a new tab', async () => {
  mocks.review.mockResolvedValue(review())
  const router = createMemoryRouter(withLeaveGuard([
    { path: '/hint-helper/review', element: <WeeklyReview /> },
    { path: '/hint-helper/review/:markId', element: <p>Conversation page</p> },
  ]), { initialEntries: ['/hint-helper/review'] })
  await act(async () => root.render(<RouterProvider router={router} />))
  const row = host.querySelector('[data-review-mark="1"]')!
  await act(async () => button('Problem', row)!.click())
  await setNote(row, 'Half-written thought')
  const link = host.querySelector<HTMLAnchorElement>('a[href="/hint-helper/review/1"]')!

  const modified = new MouseEvent('click', { bubbles: true, cancelable: true, metaKey: true })
  await act(async () => link.dispatchEvent(modified))
  expect(modified.defaultPrevented, '⌘-click is left to the browser (a new tab)').toBe(false)
  expect(router.state.location.pathname).toBe('/hint-helper/review')
  expect(document.body.textContent).not.toContain('Leave without saving?')

  await act(async () => link.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })))
  expect(router.state.location.pathname).toBe('/hint-helper/review')
  expect(document.body.textContent).toContain('Leave without saving?')
  await act(async () => dialogButton('Keep editing').click())
  expect(router.state.location.pathname).toBe('/hint-helper/review')
  expect(row.querySelector('textarea')!.value).toBe('Half-written thought')

  await act(async () => link.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })))
  await act(async () => dialogButton('Discard changes and leave').click())
  expect(router.state.location.pathname).toBe('/hint-helper/review/1')
  expect(host.textContent).toContain('Conversation page')
})

it('asks before the filter switch drops an unsaved note', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValue(problemsPage([]))
  const router = createMemoryRouter(withLeaveGuard([{ path: '/hint-helper/review', element: <WeeklyReview /> }]), { initialEntries: ['/hint-helper/review'] })
  await act(async () => root.render(<RouterProvider router={router} />))
  const row = host.querySelector('[data-review-mark="1"]')!
  await act(async () => button('Fine', row)!.click())
  await act(async () => button('Problems')!.click())
  expect(document.body.textContent).toContain('Leave without saving?')
  expect(router.state.location.search).toBe('')
  await act(async () => dialogButton('Keep editing').click())
})

it('drops a backlog refresh that answers after a newer page has loaded', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(3, 'problem', 'Page one')], 1, 30))
  await render('/hint-helper/review?view=problems')
  const row = host.querySelector('[data-review-mark="3"]')!
  await act(async () => button('Problem', row)!.click())
  await setNote(row, 'Page one, edited')
  let finishRefresh: (value: unknown) => void = () => {}
  mocks.mark.mockResolvedValue({ data: { mark: mark(3, 'problem', 'Page one, edited') }, error: null, status: 200 })
  mocks.problems.mockReturnValueOnce(new Promise((resolve) => { finishRefresh = resolve }))
  await act(async () => button('Save as problem', row)!.click())

  mocks.problems.mockResolvedValueOnce(problemsPage([mark(31, 'problem', 'Page two')], 2, 30))
  await act(async () => button('Next')!.click())
  expect(seen.location).toBe('/hint-helper/review?view=problems&page=2')
  expect(host.querySelector('[data-review-mark="31"]')).toBeTruthy()

  await act(async () => finishRefresh(problemsPage([mark(3, 'problem', 'Page one, edited')], 1, 30)))
  expect(host.querySelector('[data-review-mark="31"]'), 'page two stays').toBeTruthy()
  expect(host.querySelector('[data-review-mark="3"]')).toBeNull()
})

it("a failed backlog refresh keeps the saved mark and offers Retry on the reserved line", async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(3, 'problem', 'Too direct')]))
  await render('/hint-helper/review?view=problems')
  const line = host.querySelector('[data-review-status-line]')!
  expect(line.className).toContain('h-11')
  const row = host.querySelector('[data-review-mark="3"]')!
  await act(async () => button('Problem', row)!.click())
  await setNote(row, 'Too direct, again')
  mocks.mark.mockResolvedValue({ data: { mark: mark(3, 'problem', 'Too direct, again') }, error: null, status: 200 })
  mocks.problems.mockResolvedValueOnce({ data: null, error: 'Server error', status: 500 })
  await act(async () => button('Save as problem', row)!.click())

  expect(line.textContent).toContain("Couldn't refresh the list.")
  expect(host.querySelector('[data-review-status-line]'), 'the same reserved line').toBe(line)
  expect(row.textContent).toContain('Too direct, again')
  expect(button('Problem', row)!.disabled, 'the editor is free again').toBe(false)

  mocks.problems.mockResolvedValueOnce(problemsPage([mark(3, 'problem', 'Too direct, again')]))
  await act(async () => button('Retry')!.click())
  expect(line.textContent).not.toContain("Couldn't refresh")
  expect(button('Retry')).toBeUndefined()
})

it('keeps the saved mark\'s editor locked until the backlog refresh lands, so a new draft is never lost', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(3, 'problem', 'Too direct'), mark(4, 'problem', 'Other')]))
  await render('/hint-helper/review?view=problems')
  const row = host.querySelector('[data-review-mark="3"]')!
  await act(async () => button('Fine', row)!.click())
  let finishRefresh: (value: unknown) => void = () => {}
  mocks.mark.mockResolvedValue({ data: { mark: mark(3, 'fine', 'Too direct') }, error: null, status: 200 })
  mocks.problems.mockReturnValueOnce(new Promise((resolve) => { finishRefresh = resolve }))
  await act(async () => button('Save as fine', row)!.click())

  expect(button('Fine', row)!.disabled).toBe(true)
  expect(button('Problem', row)!.disabled).toBe(true)
  await act(async () => button('Problem', row)!.click())
  expect(row.querySelector('textarea'), 'no draft opens while the list reconciles').toBeNull()
  const other = host.querySelector('[data-review-mark="4"]')!
  expect(button('Fine', other)!.disabled, 'other rows stay free').toBe(false)

  await act(async () => finishRefresh(problemsPage([mark(4, 'problem', 'Other')])))
  expect(host.querySelector('[data-review-mark="3"]')).toBeNull()
  expect(button('Fine', host.querySelector('[data-review-mark="4"]')!)!.disabled).toBe(false)
})

it('keeps every saved mark\'s editor locked until the latest backlog refresh lands, when two saves overlap', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(3, 'problem', 'Three'), mark(4, 'problem', 'Four'), mark(5, 'problem', 'Five')]))
  await render('/hint-helper/review?view=problems')
  const refreshes: Array<(value: unknown) => void> = []
  mocks.problems.mockImplementation(() => new Promise((resolve) => { refreshes.push(resolve) }))

  for (const id of [3, 4]) {
    const row = host.querySelector(`[data-review-mark="${id}"]`)!
    await act(async () => button('Fine', row)!.click())
    mocks.mark.mockResolvedValueOnce({ data: { mark: mark(id, 'fine', null) }, error: null, status: 200 })
    await act(async () => button('Save as fine', row)!.click())
  }
  const locked = (id: number) => button('Problem', host.querySelector(`[data-review-mark="${id}"]`)!)!.disabled
  expect([locked(3), locked(4), locked(5)]).toEqual([true, true, false])

  await act(async () => refreshes[0](problemsPage([mark(4, 'problem', 'Four'), mark(5, 'problem', 'Five')])))
  expect([locked(3), locked(4)], 'the stale first refresh frees no one').toEqual([true, true])

  await act(async () => refreshes[1](problemsPage([mark(5, 'problem', 'Five')])))
  expect(host.querySelector('[data-review-mark="3"]')).toBeNull()
  expect(host.querySelector('[data-review-mark="4"]')).toBeNull()
  expect(locked(5)).toBe(false)
})

it('drops a weekly-counts answer from before a newer sample', async () => {
  mocks.review.mockResolvedValueOnce(review())
  await render()
  let finishCounts: (value: unknown) => void = () => {}
  mocks.review.mockReturnValueOnce(new Promise((resolve) => { finishCounts = resolve }))
  const row = host.querySelector('[data-review-mark="1"]')!
  await act(async () => button('Fine', row)!.click())
  mocks.mark.mockResolvedValue({ data: { mark: mark(1, 'fine', null) }, error: null, status: 200 })
  await act(async () => button('Save as fine', row)!.click())

  const newer = { ...review().data.review, weeks: [{ sample_week: '2026-12-07', sampled_count: 12, reviewed_count: 2, problem_count: 0 }] }
  mocks.sample.mockResolvedValue({ data: { added: 2, review: newer }, error: null, status: 200 })
  await act(async () => button('Sample 10')!.click())
  const counts = () => host.querySelector('[aria-labelledby="review-weeks-heading"] tbody')!.textContent
  expect(counts()).toContain('2 of 12')

  const older = { ...review().data.review, weeks: [{ sample_week: '2026-12-07', sampled_count: 2, reviewed_count: 2, problem_count: 0 }] }
  await act(async () => finishCounts({ data: { review: older }, error: null, status: 200 }))
  expect(counts(), 'the stale answer is dropped').toContain('2 of 12')
})

it('keeps a newer save when a delayed sample response arrives, then refetches so new sample rows appear', async () => {
  mocks.review.mockResolvedValueOnce(review())
  await render()

  // Start Sample 10 and hold its response.
  let finishSample: (value: unknown) => void = () => {}
  mocks.sample.mockReturnValueOnce(new Promise((resolve) => { finishSample = resolve }))
  await act(async () => button('Sample 10')!.click())

  // Save an existing mark while Sample 10 is still pending.
  const row = host.querySelector('[data-review-mark="1"]')!
  await act(async () => button('Problem', row)!.click())
  await setNote(row, 'Gave the fix away')
  const savedMark = mark(1, 'problem', 'Gave the fix away')
  const afterSaveWeeks = [{ sample_week: '2026-12-07', sampled_count: 2, reviewed_count: 2, problem_count: 1 }]
  mocks.mark.mockResolvedValueOnce({ data: { mark: savedMark }, error: null, status: 200 })
  mocks.review.mockResolvedValueOnce({ data: { review: { sample_size: 10, sample: [savedMark, mark(2, 'fine')], weeks: afterSaveWeeks } }, error: null, status: 200 })
  await act(async () => button('Save as problem', row)!.click())

  const counts = () => host.querySelector('[aria-labelledby="review-weeks-heading"] tbody')!.textContent
  expect(button('Problem', row)!.getAttribute('aria-pressed')).toBe('true')
  expect(row.textContent).toContain('Gave the fix away')
  expect(counts()).toContain('2 of 2')

  // Sample 10 returns a stale snapshot built before the save, plus a new sampled row.
  let finishRefetch: (value: unknown) => void = () => {}
  mocks.review.mockReturnValueOnce(new Promise((resolve) => { finishRefetch = resolve }))
  const staleSample = {
    sample_size: 10,
    sample: [mark(1, null, null), mark(2, 'fine'), mark(3, null, null)],
    weeks: [{ sample_week: '2026-12-07', sampled_count: 3, reviewed_count: 1, problem_count: 0 }],
  }
  await act(async () => finishSample({ data: { added: 1, review: staleSample }, error: null, status: 200 }))

  // Before the refetch lands, the saved mark and counts are not overwritten.
  expect(button('Problem', host.querySelector('[data-review-mark="1"]')!)!.getAttribute('aria-pressed')).toBe('true')
  expect(host.querySelector('[data-review-mark="1"]')!.textContent).toContain('Gave the fix away')
  expect(counts()).toContain('2 of 2')
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe('Added 1 conversation.')

  // Once the refetch lands, the saved state stays and the newly sampled row appears.
  const freshReview = {
    sample_size: 10,
    sample: [savedMark, mark(2, 'fine'), mark(3, null, null)],
    weeks: [{ sample_week: '2026-12-07', sampled_count: 3, reviewed_count: 2, problem_count: 1 }],
  }
  await act(async () => finishRefetch({ data: { review: freshReview }, error: null, status: 200 }))
  expect(button('Problem', host.querySelector('[data-review-mark="1"]')!)!.getAttribute('aria-pressed')).toBe('true')
  expect(host.querySelector('[data-review-mark="1"]')!.textContent).toContain('Gave the fix away')
  expect(host.querySelector('[data-review-mark="3"]')).toBeTruthy()
  expect(counts()).toContain('2 of 3')
})

it('keeps a newer save when a pending page load finishes with a stale review snapshot, then refetches', async () => {
  mocks.review.mockResolvedValueOnce(review())
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(3, 'problem', 'Too direct')]))
  await render('/hint-helper/review?view=problems')

  // Switch back to This week and hold load()'s review response.
  let finishLoad: (value: unknown) => void = () => {}
  mocks.review.mockReturnValueOnce(new Promise((resolve) => { finishLoad = resolve }))
  await act(async () => button('This week')!.click())

  // Save mark 1 while load() is still in flight.
  const row = host.querySelector('[data-review-mark="1"]')!
  await act(async () => button('Fine', row)!.click())
  await setNote(row, 'Clear hint')
  const savedMark = mark(1, 'fine', 'Clear hint')
  mocks.mark.mockResolvedValueOnce({ data: { mark: savedMark }, error: null, status: 200 })
  mocks.review.mockResolvedValueOnce({
    data: { review: { sample_size: 10, sample: [savedMark, mark(2, 'fine')], weeks: [{ sample_week: '2026-12-07', sampled_count: 2, reviewed_count: 2, problem_count: 0 }] } },
    error: null,
    status: 200,
  })
  await act(async () => button('Save as fine', row)!.click())

  // load() resolves with a stale snapshot where mark 1 is still unmarked; it triggers a refetch instead of overwriting.
  let finishRefetch: (value: unknown) => void = () => {}
  mocks.review.mockReturnValueOnce(new Promise((resolve) => { finishRefetch = resolve }))
  await act(async () => finishLoad(review()))

  expect(button('Fine', host.querySelector('[data-review-mark="1"]')!)!.getAttribute('aria-pressed')).toBe('true')
  expect(host.querySelector('[data-review-mark="1"]')!.textContent).toContain('Clear hint')

  const freshReview = {
    sample_size: 10,
    sample: [savedMark, mark(2, 'fine'), mark(4, null, null)],
    weeks: [{ sample_week: '2026-12-07', sampled_count: 3, reviewed_count: 2, problem_count: 0 }],
  }
  await act(async () => finishRefetch({ data: { review: freshReview }, error: null, status: 200 }))
  expect(button('Fine', host.querySelector('[data-review-mark="1"]')!)!.getAttribute('aria-pressed')).toBe('true')
  expect(host.querySelector('[data-review-mark="1"]')!.textContent).toContain('Clear hint')
  expect(host.querySelector('[data-review-mark="4"]')).toBeTruthy()
})

it('defers Retry while an open draft exists on Problems and runs it once the draft is discarded', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(3, 'problem', 'Too direct'), mark(4, 'problem', 'Other')]))
  await render('/hint-helper/review?view=problems')

  // Save mark 3 as Fine and let the backlog refresh fail.
  const row = host.querySelector('[data-review-mark="3"]')!
  await act(async () => button('Fine', row)!.click())
  mocks.mark.mockResolvedValueOnce({ data: { mark: mark(3, 'fine', 'Too direct') }, error: null, status: 200 })
  mocks.problems.mockResolvedValueOnce({ data: null, error: 'Server error', status: 500 })
  await act(async () => button('Save as fine', row)!.click())
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe("Couldn't refresh the list.")

  // Reopen the Fine row, choose Problem, type a new note, then click Retry.
  await act(async () => button('Problem', row)!.click())
  await setNote(row, 'Wait, still leaked the fix')
  const callsBeforeRetry = mocks.problems.mock.calls.length
  await act(async () => button('Retry')!.click())

  expect(mocks.problems.mock.calls.length, 'replacement waits for the open draft').toBe(callsBeforeRetry)
  expect(host.querySelector('[data-review-mark="3"]')).toBeTruthy()
  expect(button('Problem', row)!.getAttribute('aria-pressed')).toBe('true')
  expect(row.querySelector('textarea')!.value).toBe('Wait, still leaked the fix')
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe('Save or discard your change first.')
  expect(button('Retry')).toBeUndefined()

  // Discarding the draft runs the deferred backlog refresh cleanly.
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(4, 'problem', 'Other')]))
  await act(async () => button('Cancel', row)!.click())
  expect(host.querySelector('[data-review-mark="3"]')).toBeNull()
  expect(host.querySelector('[data-review-mark="4"]')).toBeTruthy()
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe('')
})

it('preserves an open draft across Retry when the owner saves the draft instead of discarding it', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(3, 'problem', 'Too direct'), mark(4, 'problem', 'Other')]))
  await render('/hint-helper/review?view=problems')

  const row = host.querySelector('[data-review-mark="3"]')!
  await act(async () => button('Fine', row)!.click())
  mocks.mark.mockResolvedValueOnce({ data: { mark: mark(3, 'fine', 'Too direct') }, error: null, status: 200 })
  mocks.problems.mockResolvedValueOnce({ data: null, error: 'Server error', status: 500 })
  await act(async () => button('Save as fine', row)!.click())

  await act(async () => button('Problem', row)!.click())
  await setNote(row, 'Actually still broken')
  await act(async () => button('Retry')!.click())
  expect(row.querySelector('textarea')!.value).toBe('Actually still broken')
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe('Save or discard your change first.')

  const updated = mark(3, 'problem', 'Actually still broken')
  mocks.mark.mockResolvedValueOnce({ data: { mark: updated }, error: null, status: 200 })
  mocks.problems.mockResolvedValueOnce(problemsPage([updated, mark(4, 'problem', 'Other')]))
  await act(async () => button('Save as problem', row)!.click())

  expect(mocks.mark).toHaveBeenLastCalledWith(3, { verdict: 'problem', note: 'Actually still broken' })
  expect(host.querySelector('[data-review-mark="3"]')!.textContent).toContain('Actually still broken')
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe('')
})

it('protects a draft opened while Retry is already in flight if the response would remove its row', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(3, 'problem', 'Too direct'), mark(4, 'problem', 'Other')]))
  await render('/hint-helper/review?view=problems')

  const row = host.querySelector('[data-review-mark="3"]')!
  await act(async () => button('Fine', row)!.click())
  mocks.mark.mockResolvedValueOnce({ data: { mark: mark(3, 'fine', 'Too direct') }, error: null, status: 200 })
  mocks.problems.mockResolvedValueOnce({ data: null, error: 'Server error', status: 500 })
  await act(async () => button('Save as fine', row)!.click())

  let finishRetry: (value: unknown) => void = () => {}
  mocks.problems.mockReturnValueOnce(new Promise((resolve) => { finishRetry = resolve }))
  await act(async () => button('Retry')!.click())

  // Open a draft while Retry is in flight.
  await act(async () => button('Problem', row)!.click())
  await setNote(row, 'Changed my mind mid-retry')

  // Retry returns without mark 3; replacement is deferred so the draft is kept.
  await act(async () => finishRetry(problemsPage([mark(4, 'problem', 'Other')])))
  expect(host.querySelector('[data-review-mark="3"]')).toBeTruthy()
  expect(row.querySelector('textarea')!.value).toBe('Changed my mind mid-retry')
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe('Save or discard your change first.')

  // Cancelling the draft runs the deferred refresh.
  mocks.problems.mockResolvedValueOnce(problemsPage([mark(4, 'problem', 'Other')]))
  await act(async () => button('Cancel', row)!.click())
  expect(host.querySelector('[data-review-mark="3"]')).toBeNull()
  expect(host.querySelector('[data-sample-status]')!.textContent).toBe('')
})

it('keeps the weekly review usable while monthly usage is loading or errored, and retries independently', async () => {
  mocks.review.mockResolvedValue(review())
  let finishUsage: (value: unknown) => void = () => {}
  mocks.usage.mockReturnValueOnce(new Promise((resolve) => { finishUsage = resolve }))

  await render()
  expect(host.textContent).toContain("This week's sample")
  expect(host.textContent).toContain('Learner 1')
  expect(host.textContent).toContain("Loading this month's hint helper usage")

  await act(async () => finishUsage({ data: null, error: 'Usage failed', status: 500 }))
  expect(host.textContent).toContain('Usage failed')
  expect(host.textContent).toContain('Learner 1')

  mocks.usage.mockResolvedValueOnce({
    data: {
      schools: [{
        school: { id: 1, name: 'Review School' },
        billing_month: '2026-12',
        time_zone: 'America/Chicago',
        reset_date: '2027-01-01',
        reset_at: '2027-01-01T00:00:00-06:00',
        monthly_limit_microdollars: 25_000_000,
        warning_threshold_bps: 8000,
        settled_microdollars: 4_000_000,
        held_microdollars: 500_000,
        committed_microdollars: 4_500_000,
        remaining_microdollars: 20_500_000,
        budget_reached: false,
        dispatch_paused: false,
        messages_per_day: Array.from({ length: 14 }, (_, idx) => ({
          date: `2026-12-${String(7 + idx).padStart(2, '0')}`,
          count: idx === 13 ? 3 : 0,
        })),
      }],
    },
    error: null,
    status: 200,
  })
  await act(async () => button('Try again')!.click())
  expect(host.textContent).toContain('$4.50 of $25.00 (18%)')
  expect(host.textContent).toContain('3 messages')
})

it('shows the normal usage error state with Retry if the review loads but usage returns 404', async () => {
  mocks.review.mockResolvedValue(review())
  mocks.usage.mockResolvedValueOnce({ data: null, error: 'Not found', status: 404 })
  await render()
  expect(host.textContent).toContain("This week's sample")
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('Not found')
  expect(button('Try again')).toBeDefined()

  mocks.usage.mockResolvedValueOnce({ data: { schools: [] }, error: null, status: 200 })
  await act(async () => button('Try again')!.click())
  expect(host.querySelector('[role="alert"]')).toBeNull()
  expect(host.textContent).toContain('No hint helper budgets, spend, or learner messages yet this month.')
})

it('does not show the usage section when the weekly review is unavailable to non-owners', async () => {
  mocks.review.mockResolvedValue({ data: null, error: 'Not found', status: 404 })
  mocks.usage.mockResolvedValue({ data: null, error: 'Not found', status: 404 })
  await render()
  expect(host.textContent).toContain('Weekly review unavailable')
  expect(host.textContent).not.toContain('This month')
})
