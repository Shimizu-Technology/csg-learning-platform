// @vitest-environment jsdom

import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { expect, it, vi } from 'vitest'

import { api } from '../../lib/api'
import { CohortAttendance } from './CohortAttendance'

vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 1, is_staff: true } }) }))
vi.mock('../../lib/api', () => ({ api: { getAttendanceSummary: vi.fn() } }))

it('renders attendance learner rows as RecordLinks with a return to the schedule', async () => {
  const counts = { absences: 0, lates: 0, excused: 0, attendance_sessions_taken: 1, at_or_over_attendance_threshold: false }
  vi.mocked(api.getAttendanceSummary).mockResolvedValue({
    data: { learners: [
      { ...counts, enrollment_id: 31, user_id: 12, full_name: 'Rowan Example' },
      { ...counts, enrollment_id: 32, user_id: 14, full_name: 'Taylor Example' },
    ] },
    error: null,
  })
  const container = document.createElement('div')
  const root = createRoot(container)
  const schedulePath = '/admin/cohorts/5?tab=schedule'
  const router = createMemoryRouter([
    { path: '/admin/cohorts/:id', element: <CohortAttendance cohortId={5} /> },
    { path: '/admin/cohorts/:id/students/:userId/overview', element: <p>Learner record</p> },
  ], { initialEntries: [schedulePath] })

  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    const links = [...container.querySelectorAll<HTMLAnchorElement>('li a[data-record-link="student"]')]
    expect(links.map(link => [link.textContent, link.getAttribute('href')])).toEqual([
      ['Rowan Example', '/admin/cohorts/5/students/12/overview'],
      ['Taylor Example', '/admin/cohorts/5/students/14/overview'],
    ])

    await act(async () => links[0].click())
    expect(container.textContent).toBe('Learner record')
    expect(router.state.location.state).toEqual({ returnTo: schedulePath, returnLabel: 'Attendance summary' })
  } finally {
    act(() => root.unmount())
  }
})
