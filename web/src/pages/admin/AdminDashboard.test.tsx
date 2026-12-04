// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../lib/api'
import { configureSchoolTime, configureViewerTime } from '../../lib/schoolTime'
import { AdminDashboard } from './AdminDashboard'

vi.mock('../../contexts/CohortContext', () => ({ useCohortContext: () => ({ cohorts: [{ id: 3, name: 'Cohort 3' }] }) }))
vi.mock('../../components/admin/MessageStudentsDialog', () => ({ useMessageStudent: () => ({ open: vi.fn(), opening: null }) }))

const today = {
  items: [{ id: 7, kind: 'review', urgent: false, student_record: true, user_id: 5, full_name: 'Alex Example', cohort_id: 3, cohort_name: 'Cohort 3', text: 'Try loops', since: '2026-11-16T01:00:00Z', action_label: 'Open grading', web_path: '/admin/grading?cohort_id=3&submission=7', native_path: '/staff/submission/7' }],
  counts: { review: 2 },
  attention_remaining: 0,
  upcoming: [],
}
let container: HTMLDivElement
let root: Root
beforeEach(() => {
  container = document.createElement('div'); document.body.appendChild(container); root = createRoot(container)
  window.matchMedia = vi.fn().mockReturnValue({ matches: true, addEventListener: vi.fn(), removeEventListener: vi.fn() })
  vi.spyOn(api, 'getDashboard').mockResolvedValue({ data: { dashboard: { cohorts: [], today } }, error: null } as never)
})
afterEach(() => { act(() => root.unmount()); container.remove(); vi.restoreAllMocks() })

async function render(path: string) {
  const router = createMemoryRouter([{ path: '/admin', element: <AdminDashboard /> }, { path: '*', element: <p>Elsewhere</p> }], { initialEntries: [path] })
  await act(async () => root.render(<RouterProvider router={router} />))
  await act(async () => { await Promise.resolve() })
  return router
}
const link = (text: string) => [...container.querySelectorAll('a')].find((item) => item.textContent?.includes(text))!

it('sends Waiting for review straight to the Grading workbench, keeping the cohort and a way back', async () => {
  await render('/admin?cohort_id=3')
  expect(link('Waiting for review').getAttribute('href')).toBe('/admin/grading?cohort_id=3&return_to=%2Fadmin%3Fcohort_id%3D3')
  // Open grading opens that attempt in the workbench queue, not the single-record page.
  expect(link('Open grading').getAttribute('href')).toBe('/admin/grading?cohort_id=3&submission=7&return_to=%2Fadmin%3Fcohort_id%3D3')
})

it('links Waiting for review to every cohort when Today is unscoped', async () => {
  await render('/admin')
  expect(link('Waiting for review').getAttribute('href')).toBe('/admin/grading?return_to=%2Fadmin')
})

it('names a cohort outside your list plainly instead of "Cohort N"', async () => {
  await render('/admin?cohort_id=99')
  expect(container.textContent).toContain('Not one of your cohorts')
  expect(container.textContent).not.toContain('Cohort 99')
})

it('marks the active summary filter pill and toggles it off when clicked again', async () => {
  vi.spyOn(api, 'getDashboard').mockResolvedValue({
    data: { dashboard: { cohorts: [], today: { ...today, counts: { help: 2, review: 1 } } } },
    error: null,
  } as never)
  await render('/admin?cohort_id=3&kind=help')
  const helpPill = link('Help requests')
  expect(helpPill.getAttribute('aria-current')).toBe('true')
  expect(helpPill.getAttribute('data-selected')).toBe('true')
  expect(helpPill.getAttribute('href')).toBe('/admin?cohort_id=3')
})

it('marks taken attendance and gives each class the appropriate action', async () => {
  const session = { office_hour_id: 12, class_date: '2026-11-16', cohort_id: 3, cohort_name: 'Cohort 3' }
  vi.mocked(api.getDashboard).mockResolvedValue({
    data: { dashboard: { cohorts: [], today: { ...today, attendance_sessions: [
      { ...session, starts_at: '2026-11-16T01:00:00.123456Z', title: 'Recorded class', recorded: true },
      { ...session, starts_at: '2026-11-23T01:00:00.000000Z', class_date: '2026-11-23', title: 'Unrecorded class', recorded: false },
    ] } } },
    error: null,
  } as never)

  await render('/admin')
  const edit = link('Edit attendance')
  const take = link('Take attendance')
  expect(edit.closest('li')?.textContent).toContain('Taken')
  expect(take.closest('li')?.textContent).not.toContain('Taken')
  expect(edit.dataset.variant).toBe('secondary')
  expect(take.dataset.variant).toBe('primary')
  expect(edit.getAttribute('href')).toBe('/admin/cohorts/3/attendance/12?occurrence=2026-11-16T01%3A00%3A00.123456Z')
  expect(take.getAttribute('href')).toBe('/admin/cohorts/3/attendance/12?occurrence=2026-11-23T01%3A00%3A00.000000Z')
  expect(edit.classList.contains('min-h-11')).toBe(true)
  expect(take.classList.contains('min-h-11')).toBe(true)
})

it('distinguishes two classes on the same school day using the school time zone', async () => {
  configureSchoolTime({ time_zone: 'America/Chicago', time_zone_label: 'CT' })
  configureViewerTime({ time_zone: 'Asia/Tokyo', time_zone_source: 'manual' })
  const session = { cohort_id: 3, cohort_name: 'Cohort 3', title: 'Live class', recorded: false }
  vi.mocked(api.getDashboard).mockResolvedValue({
    data: { dashboard: { cohorts: [], today: { ...today, attendance_sessions: [
      { ...session, office_hour_id: 12, starts_at: '2026-11-16T15:00:00.000000Z', class_date: '2026-11-16' },
      { ...session, office_hour_id: 13, starts_at: '2026-11-17T00:30:00.000000Z', class_date: '2026-11-17' },
    ] } } },
    error: null,
  } as never)

  try {
    await render('/admin')
    const classes = [...container.querySelectorAll('li')].filter((row) => row.textContent?.includes('Live class'))
    expect(classes).toHaveLength(2)
    expect(classes[0].textContent).toContain('Nov 16, 2026, 9:00 AM CST')
    expect(classes[1].textContent).toContain('Nov 16, 2026, 6:30 PM CST')
  } finally {
    configureSchoolTime()
    configureViewerTime(null)
  }
})
