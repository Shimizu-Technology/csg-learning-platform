// @vitest-environment jsdom
import { act, useEffect } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { HintConversations } from './HintConversations'

const mocks = vi.hoisted(() => ({ list: vi.fn() }))
vi.mock('../../../lib/api', () => ({ api: { getStudyHelperConversations: mocks.list } }))

const row = (id: number, flags: string[]) => ({
  id, learner: { id: 10 + id, full_name: `Learner ${id}` }, exercise: { content_block_id: 7, title: 'Sum a list', lesson_id: 2, lesson_title: 'Loops' },
  started_at: '2026-12-09T02:00:00Z', last_message_at: '2026-12-09T02:07:00Z', message_count: 4, highest_step: 4, flags,
})
const counts = { flagged: 2, blocked_reply: 1, reached_step_4: 1, repeated_answer_requests: 0, many_new_threads: 0, worrying: 1, ask_leon: 0 }

let host: HTMLDivElement
let root: Root
const seen = { location: '' }

function Where() {
  const current = useLocation()
  useEffect(() => { seen.location = `${current.pathname}${current.search}` })
  return null
}

beforeEach(() => {
  mocks.list.mockReset()
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
})

const button = (label: string) => [...host.querySelectorAll('button')].find((item) => item.textContent?.startsWith(label))

async function render(path = '/admin/cohorts/3?tab=hint-helper') {
  await act(async () => root.render(<MemoryRouter initialEntries={[path]}><HintConversations cohortId={3} cohortName="Helper Cohort" /><Where /></MemoryRouter>))
}

it('lists each conversation with its learner, exercise, message count, highest step and flags', async () => {
  mocks.list.mockResolvedValue({ data: { conversations: [row(1, ['blocked_reply', 'worrying']), row(2, ['reached_step_4'])], page: 1, per_page: 25, total_count: 2, filter_counts: counts }, error: null, status: 200 })
  await render()
  expect(mocks.list).toHaveBeenCalledWith(3, { flag: null, page: 1 })
  const text = host.textContent ?? ''
  expect(text).toContain('Learner 1')
  expect(text).toContain('Sum a list · Loops')
  expect(text).toContain('4 messages')
  expect(text).toContain('Highest step: Hand-off')
  expect(text).toContain('Worrying message')
  expect(host.querySelector('a')?.getAttribute('href')).toBe('/admin/hint-helper/conversations/1')
  expect(host.querySelector('nav[aria-label="Conversation pages"]')).toBeNull()
})

it('offers a filter for flagged and for each flag, kept in the address', async () => {
  mocks.list.mockResolvedValue({ data: { conversations: [row(1, ['worrying'])], page: 1, per_page: 25, total_count: 1, filter_counts: counts }, error: null, status: 200 })
  await render()
  for (const label of ['All', 'Flagged', 'Blocked reply', 'Reached the hand-off step', 'Repeated requests for the answer', 'Many new threads', 'Worrying message', 'Ask Leon']) {
    expect(button(label), label).toBeTruthy()
  }
  await act(async () => button('Worrying message')!.click())
  expect(seen.location).toBe('/admin/cohorts/3?tab=hint-helper&flag=worrying')
  expect(mocks.list).toHaveBeenLastCalledWith(3, { flag: 'worrying', page: 1 })
  expect(button('Worrying message')!.getAttribute('aria-pressed')).toBe('true')

  await act(async () => button('All')!.click())
  expect(seen.location).toBe('/admin/cohorts/3?tab=hint-helper')
})

it('pages through a long list and says when a filter has nothing', async () => {
  mocks.list.mockResolvedValue({ data: { conversations: [row(1, [])], page: 1, per_page: 25, total_count: 26, filter_counts: counts }, error: null, status: 200 })
  await render()
  expect(host.textContent).toContain('Page 1 of 2')
  await act(async () => button('Next')!.click())
  expect(seen.location).toBe('/admin/cohorts/3?tab=hint-helper&page=2')
  expect(mocks.list).toHaveBeenLastCalledWith(3, { flag: null, page: 2 })

  mocks.list.mockResolvedValue({ data: { conversations: [], page: 1, per_page: 25, total_count: 0, filter_counts: counts }, error: null, status: 200 })
  await act(async () => button('Ask Leon')!.click())
  expect(host.textContent).toContain('No conversations with this flag')
})
