// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter, Route, Routes, useLocation, useNavigate } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ActivityTimeline } from './ActivityTimeline'
import type { ActivityEvent, ActivityEventsResponse } from '../../types/api'

const { getActivityEvents, experience, auth } = vi.hoisted(() => ({
  getActivityEvents: vi.fn(),
  experience: { v2: false },
  auth: { user: null as { id: number; role: 'admin' | 'instructor' | 'student'; is_staff?: boolean } | null },
}))
vi.mock('../../lib/studentExperience', () => ({ useStudentExperience: () => experience }))
vi.mock('../../lib/api', () => ({ api: { getActivityEvents } }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: auth.user }) }))
const base = { subject_user: { id: 20, name: 'Learner', role: 'student' }, actor: { id: 20, name: 'Learner', role: 'student' }, subject_user_id: 20, cohort_id: 4, cohort_name: 'Cohort 4', record_type: 'Submission', record_id: 800, record_label: 'Arrays', evidence: 'server_record' as const, created_at: '2026-10-22T00:00:00Z' }
const rows: ActivityEvent[] = [
  { ...base, id: 10, event_type: 'submission_created', destination: { id: 800, context: { cohort_id: 4, student_id: 20 }, anchor: {}, kind: 'submission', cohort_id: 4, student_id: 20, submission_id: 800 } },
  { ...base, id: 9, event_type: 'video_started', destination: { id: 77, context: { cohort_id: 9 }, anchor: { block_id: 700 }, kind: 'lesson', destination_path: '/lessons/77?cohort_id=9#block-700', cohort_id: 9, student_id: 20, lesson_id: 77, content_block_id: 700 } },
  { ...base, id: 8, event_type: 'recording_started', destination: { id: 91, context: { cohort_id: 4 }, anchor: {}, kind: 'recording', destination_path: '/recordings?cohort_id=4&recording=91', cohort_id: 4, student_id: 20, recording_id: 91 } },
  { ...base, id: 7, event_type: 'account_signed_in', destination: null },
  { ...base, id: 6, event_type: 'video_started', record_label: 'Deleted', destination: null },
]
let root: Root
let container: HTMLDivElement
function Location() { const location = useLocation(); const navigate = useNavigate(); return <><output>{location.pathname}{location.search}{location.hash}</output><button onClick={() => navigate(-1)}>Back</button></> }
function render(cohortId = 4) {
  root.render(<MemoryRouter initialEntries={['/admin/cohorts/4/students/20/activity']}><Location /><Routes><Route path="/admin/cohorts/4/students/20/activity" element={<ActivityTimeline userId={20} cohortId={cohortId} />} /><Route path="*" element={<p>Destination</p>} /></Routes></MemoryRouter>)
}
async function click(text: string) {
  const button = Array.from(container.querySelectorAll('button,a')).find((item) => item.textContent === text)
  expect(button).toBeTruthy()
  await act(async () => button!.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, button: 0 })))
}
beforeEach(() => {
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
  experience.v2 = false
  auth.user = null
  getActivityEvents.mockReset().mockResolvedValue({ data: { activity_events: rows, next_before_id: null } })
})
afterEach(async () => { await act(async () => root.unmount()); container.remove() })

describe('ActivityTimeline', () => {
  it('leads staff submission activity with a lesson RecordLink and keeps Open submission separate', async () => {
    auth.user = { id: 2, role: 'instructor', is_staff: true }
    const submissions = [{ id: 800, lesson_id: 218, lesson_title: 'Seedling inventory', content_block_title: 'Practice', num_submissions: 2 }]
    await act(async () => root.render(<MemoryRouter><ActivityTimeline userId={20} cohortId={4} submissions={submissions} /></MemoryRouter>))
    const first = container.querySelector('li')!
    const lessonLink = first.querySelector('p a')!
    expect(lessonLink.textContent).toBe('218 · Seedling inventory')
    expect(lessonLink.getAttribute('href')).toContain('/admin/lessons/218')
    expect(first.textContent).toContain('Practice · Attempt 2 · Submitted work')
    const openSubmission = [...first.querySelectorAll('a')].find((link) => link.textContent === 'Open submission')!
    expect(openSubmission.getAttribute('href')).toContain('/admin/submissions/800')
  })

  it('labels both grade export events in account history', async () => {
    getActivityEvents.mockResolvedValue({ data: {
      activity_events: ['grade_progress_exported', 'grade_progress_exported_with_former_learners'].map((event_type, index) => ({
        ...base, id: 14 + index, event_type, record_type: null, record_label: null, record_id: null, destination: null,
      })),
      next_before_id: null,
    } })
    await act(async () => root.render(<MemoryRouter><ActivityTimeline /></MemoryRouter>))
    expect([...container.querySelectorAll('li p:first-child')].map((item) => item.textContent)).toEqual([
      'Exported grades (CSV)', 'Exported grades including former learners (CSV)',
    ])
  })

  it('scopes every load by enrollment and builds links from each event authorized context', async () => {
    await act(async () => render())
    expect(getActivityEvents).toHaveBeenCalledWith({ user_id: 20, cohort_id: 4, category: undefined, before_id: undefined })
    const links = Array.from(container.querySelectorAll('a'))
    expect(links).toHaveLength(3)
    expect(links[0].getAttribute('href')).toContain('/admin/submissions/800?cohort_id=4&student_id=20&return_to=')
    expect(links[1].getAttribute('href')).toBe('/lessons/77?cohort_id=9#block-700')
    expect(links[2].getAttribute('href')).toBe('/recordings?cohort_id=4&recording=91')
    expect(container.querySelectorAll('li')[3].querySelector('a')).toBeNull()
    expect(container.querySelectorAll('li')[4].querySelector('a')).toBeNull()
    await click('Work')
    expect(getActivityEvents).toHaveBeenLastCalledWith({ user_id: 20, cohort_id: 4, category: 'work', before_id: undefined })
    expect(container.querySelector('a')!.getAttribute('href')).toContain('activity_category%3Dwork')
    await click('Open submission')
    expect(container.textContent).toContain('Destination')
    await click('Back')
    expect(container.querySelector('button[aria-pressed="true"]')!.textContent).toBe('Work')
    expect(getActivityEvents).toHaveBeenLastCalledWith({ user_id: 20, cohort_id: 4, category: 'work', before_id: undefined })
  })
  it('ignores late responses from another cohort and scopes pagination', async () => {
    let resolve!: (response: { data: ActivityEventsResponse }) => void
    getActivityEvents.mockImplementationOnce(() => new Promise((done) => { resolve = done }))
    await act(async () => render())
    getActivityEvents.mockResolvedValueOnce({ data: { activity_events: [{ ...rows[0], id: 12, record_label: 'New cohort' }], next_before_id: 12 } })
    await act(async () => render(9))
    expect(getActivityEvents).toHaveBeenLastCalledWith({ user_id: 20, cohort_id: 9, category: undefined, before_id: undefined })
    await act(async () => resolve({ data: { recorded_since: null, activity_events: rows, next_before_id: 6 } }))
    expect(container.textContent).not.toContain('Deleted')
    expect(container.textContent).toContain('New cohort')
    getActivityEvents.mockResolvedValueOnce({ error: 'Offline' })
    await click('Show earlier activity')
    expect(getActivityEvents).toHaveBeenLastCalledWith({ user_id: 20, cohort_id: 9, category: undefined, before_id: 12 })
    expect(container.textContent).toContain('Offline')
    expect(container.textContent).toContain('New cohort')
  })
})

it.each([undefined, 20])('On empty activity copy is scoped to the own learner view (userId=%s)', async (userId) => {
  experience.v2 = true
  getActivityEvents.mockResolvedValue({ data: { activity_events: [], next_before_id: null } })
  await act(async () => root.render(<MemoryRouter><ActivityTimeline userId={userId} /></MemoryRouter>))
  expect(container.textContent).toContain(userId ? 'Earlier activity was not backfilled.' : 'Your activity will appear here as you learn.')
  if (userId) expect(container.textContent).not.toContain('as you learn')
  await click('Work')
  expect(container.textContent).toContain('No work activity recorded yet.')
  expect(container.textContent).not.toContain('Your activity will appear')
  if (userId) expect(container.textContent).toContain('Earlier activity was not backfilled.')
  await click('Sign-ins')
  expect(container.textContent).toContain('No sign-ins recorded yet.')
})

it('staff filters stay specific even when an Off course is selected', async () => {
  getActivityEvents.mockResolvedValue({ data: { activity_events: [], next_before_id: null } })
  await act(async () => render())
  await click('Learning')
  expect(container.textContent).toContain('No learning activity recorded yet. Earlier activity was not backfilled.')
  expect(container.textContent).not.toContain('as you learn')
})

it('keeps Profile ActivityTimeline filter chips byte-identical to main when v2 is Off, and uses 44px min-w-11 chips for v2 and staff views', async () => {
  getActivityEvents.mockResolvedValue({ data: { activity_events: [], next_before_id: null } })

  // Off learner Profile (no userId, v2=false): exact main classes without min-w-11 / inline-flex centering.
  experience.v2 = false
  await act(async () => root.render(<MemoryRouter><ActivityTimeline /></MemoryRouter>))
  const offButtons = Array.from(container.querySelectorAll<HTMLButtonElement>('[aria-label="Activity filters"] button'))
  expect(offButtons.map((button) => button.textContent)).toEqual(['All', 'Sign-ins', 'Learning', 'Work'])
  expect(offButtons[0].className).toBe(
    'pressable min-h-11 rounded-full border px-3 text-sm font-semibold border-ink bg-surface-sunken text-ink',
  )
  expect(offButtons[1].className).toBe(
    'pressable min-h-11 rounded-full border px-3 text-sm font-semibold border-line text-ink-secondary hover:bg-surface-sunken',
  )

  // On learner Profile (no userId, v2=true): 44px min-w-11 touch targets.
  experience.v2 = true
  await act(async () => root.render(<MemoryRouter><ActivityTimeline /></MemoryRouter>))
  const onAll = container.querySelector<HTMLButtonElement>('[aria-label="Activity filters"] button')!
  expect(onAll.className).toContain('inline-flex min-h-11 min-w-11 items-center justify-center')

  // Staff workspace (userId present, even when selected cohort is Off): 44px min-w-11 touch targets.
  experience.v2 = false
  await act(async () => root.render(<MemoryRouter key="staff"><ActivityTimeline userId={20} cohortId={4} /></MemoryRouter>))
  const staffAll = container.querySelector<HTMLButtonElement>('[aria-label="Activity filters"] button')!
  expect(staffAll.className).toContain('inline-flex min-h-11 min-w-11 items-center justify-center')
})
