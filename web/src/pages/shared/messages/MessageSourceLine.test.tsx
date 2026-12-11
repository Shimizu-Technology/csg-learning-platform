// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it } from 'vitest'
import { MessageSourceLine } from './MessageSourceLine'
import type { MessageSourceSummary } from '../../../types/api'

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>

beforeEach(() => {
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})

afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
})

async function renderCard(source: MessageSourceSummary, staff: boolean, messageId?: number, returnTo?: string) {
  await act(async () => {
    root.render(
      <MemoryRouter>
        <MessageSourceLine source={source} staff={staff} messageId={messageId} returnTo={returnTo} />
      </MemoryRouter>,
    )
  })
}

const threadSource: MessageSourceSummary = {
  type: 'study_helper_thread',
  id: 41,
  title: 'Sum a list',
  lesson_id: 2,
  cohort_id: 3,
  learner_path: '/lessons/2?cohort_id=3#block-7',
}

it('shows staff a card linking to the DM card conversation route with return_to', async () => {
  await renderCard(threadSource, true, 88, '/messages/dm/55')
  const link = host.querySelector('a')!
  expect(link.getAttribute('href')).toBe('/admin/hint-helper/dm-cards/88?return_to=%2Fmessages%2Fdm%2F55')
  expect(link.textContent).toBe('About Sum a list · Hint helper conversation')
})

it('shows the learner a link to their own exercise conversation', async () => {
  await renderCard(threadSource, false, 88, '/messages/dm/55')
  const link = host.querySelector('a')!
  expect(link.getAttribute('href')).toBe('/lessons/2?cohort_id=3#block-7')
  expect(link.textContent).toBe('About Sum a list · your hint conversation')
})

it('renders Shared item unavailable with no link when access is denied or the conversation was purged', async () => {
  const denied: MessageSourceSummary = {
    type: 'study_helper_thread',
    id: null,
    title: 'Shared item unavailable',
    lesson_id: null,
    cohort_id: null,
    learner_path: null,
    unavailable: true,
  }
  await renderCard(denied, true, 88, '/messages/dm/55')
  expect(host.querySelector('a')).toBeNull()
  expect(host.textContent).toBe('Shared item unavailable')
})

it('does not append return_to to non-hint staff source links', async () => {
  await renderCard({
    type: 'submission',
    id: 19,
    title: 'Loops',
    lesson_id: 2,
    cohort_id: 3,
    learner_path: '/lessons/2?cohort_id=3#block-7',
  }, true, 88, '/messages/dm/55?message_id=88')
  const link = host.querySelector('a')!
  expect(link.getAttribute('href')).toBe('/admin/submissions/19?cohort_id=3')
})
