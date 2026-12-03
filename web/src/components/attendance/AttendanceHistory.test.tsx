// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { AttendanceHistory as HistoryPanel, LearnerAttendance } from './AttendanceHistory'
import type { AttendanceHistory } from '../../types/attendance'

const api = vi.hoisted(() => ({ getMyAttendance: vi.fn(), getLearnerAttendance: vi.fn() }))
vi.mock('../../lib/api', () => ({ api }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 1, is_staff: false } }) }))

const fixture: AttendanceHistory = {
  full_name: 'Rowan Example',
  cohort_name: 'Synthetic Cohort',
  summary: { absences: 1, lates: 1, excused: 1, attendance_sessions_taken: 3, at_or_over_attendance_threshold: false },
  history: [{ id: 1, title: 'Late-night class', class_date: '2026-12-02', status: 'absent' }],
}

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>

beforeEach(() => {
  vi.resetAllMocks()
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})

afterEach(() => {
  act(() => root.unmount())
  host.remove()
})

it('makes no request or UI change with the switch off', async () => {
  await act(async () => root.render(<LearnerAttendance cohortId={5} enabled={false} />))
  expect(api.getMyAttendance).not.toHaveBeenCalled()
  expect(host.innerHTML).toBe('')
})

it('uses the class calendar date, shows only the learner record, and hides the limit below threshold', async () => {
  api.getMyAttendance.mockResolvedValue({ data: fixture })
  await act(async () => root.render(<MemoryRouter><LearnerAttendance cohortId={5} enabled showCohort /></MemoryRouter>))
  expect(api.getMyAttendance).toHaveBeenCalledWith(5, expect.any(AbortSignal))
  expect(api.getLearnerAttendance).not.toHaveBeenCalled()
  expect(host.textContent).toContain('Attendance · Synthetic Cohort')
  expect(host.querySelector('a')?.getAttribute('href')).toBe('/cohorts/5')
  expect(host.textContent).toContain('Dec 2, 2026')
  expect(host.textContent).toContain('Absent')
  expect(host.textContent).not.toContain('limit')
  expect(host.querySelector('input,button')).toBeNull()
})

it('shows the limit after it is reached and hides the panel if attendance was just disabled', async () => {
  api.getMyAttendance.mockResolvedValueOnce({ data: {
    ...fixture, summary: { ...fixture.summary, absences: 3, absence_threshold: 3, at_or_over_attendance_threshold: true },
  } }).mockResolvedValueOnce({ data: null, errorCode: 'feature_disabled' })
  await act(async () => root.render(<LearnerAttendance cohortId={5} enabled />))
  expect(host.textContent).toContain('Attendance limit reached (3 missed classes).')
  await act(async () => root.render(<LearnerAttendance cohortId={6} enabled />))
  expect(host.innerHTML).toBe('')
})


it('does not show a limit warning in the observer view when the count is below the threshold', async () => {
  const observed = { ...fixture, summary: { ...fixture.summary, absence_threshold: 3 } }
  await act(async () => root.render(<HistoryPanel data={observed} showFlag />))
  expect(host.textContent).toContain('1 missed')
  expect(host.textContent).not.toContain('limit reached')
})
