import { TestRouter as MemoryRouter } from '../../test/TestRouter'
// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { Route, Routes } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true
import { CohortEnrollment } from '../../components/admin/CohortEnrollment'

const state = vi.hoisted(() => ({ confirm: vi.fn(), deleteOfficeHour: vi.fn(), getCohort: vi.fn(), createUser: vi.fn(), getUsers: vi.fn(), createEnrollment: vi.fn(), error: vi.fn(), success: vi.fn(), role: 'admin', getCohortInstructorAssignments: vi.fn() }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { role: state.role } }) }))
vi.mock('../../lib/api', () => ({ api: state }))
vi.mock('../../lib/realtime', () => ({ subscribeToStaffPresence: async () => () => {} }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ error: state.error, success: state.success }) }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => state.confirm }))
vi.mock('../../components/admin/RecordingUploadManager', () => ({ RecordingUploadManager: () => null }))

let container: HTMLDivElement
let root: Root
const button = (text: string) => [...container.querySelectorAll('button')].find((el) => el.textContent === text)!
const openAndSubmit = async () => {
  await act(async () => root.render(<MemoryRouter initialEntries={['/admin/cohorts/1/settings']}><Routes><Route path="/admin/cohorts/:id/settings" element={<CohortEnrollment cohortId={1} onSaved={async () => {}} />} /></Routes></MemoryRouter>))
  await act(async () => button('Add student').click())
  await act(async () => {
    const input = container.querySelector('#add-student-email')!
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, 'teacher@example.com')
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await act(async () => container.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
}
beforeEach(() => {
  vi.clearAllMocks()
  state.role = 'admin'
  state.getCohortInstructorAssignments.mockResolvedValue({ data: { instructors: [] } })
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
  state.getCohort.mockResolvedValue({ data: { cohort: { id: 1, name: 'Pilot', curriculum_name: 'Python', start_date: '2026-12-01', status: 'active', modules: [], students: [], active_count: 0 } }, error: null })
})
afterEach(() => { act(() => root.unmount()); container.remove() })

it('keeps a staff account conflict in the form with an exact Team destination and no enrollment call', async () => {
  state.createUser.mockResolvedValue({ data: null, error: 'This email belongs to a staff account. Manage their role in Team.', errorCode: 'staff_account_exists' })
  await openAndSubmit()
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('staff account')
  expect(container.querySelector('a[href="/admin/team"]')?.textContent).toBe('Open Team')
  expect(state.createEnrollment).not.toHaveBeenCalled()
  expect((container.querySelector('#add-student-email') as HTMLInputElement).value).toBe('teacher@example.com')
})

it('enrolls an existing student without an account role update', async () => {
  state.createUser.mockResolvedValue({ data: { user: { id: 9, role: 'student' } }, error: null })
  state.createEnrollment.mockResolvedValue({ data: { enrollment: { id: 10 } }, error: null })
  await openAndSubmit()
  expect(state.createEnrollment).toHaveBeenCalledWith(1, 9, true)
  expect(state.success).toHaveBeenCalledWith('Added teacher@example.com to cohort')
  expect(state.getUsers).not.toHaveBeenCalled()
})

it('finds a newly created CSG student in the directory after an ID-free acknowledgment', async () => {
  state.createUser.mockResolvedValue({ data: { message: 'School invitation request received' }, error: null, status: 202 })
  state.getUsers.mockResolvedValue({ data: { users: [{ id: 9, email: 'teacher@example.com' }] }, error: null })
  state.createEnrollment.mockResolvedValue({ data: { enrollment: { id: 10 } }, error: null })
  await openAndSubmit()
  expect(state.getUsers).toHaveBeenCalledWith({ role: 'student' }, { cache: 'no-store' })
  expect(state.createEnrollment).toHaveBeenCalledWith(1, 9, true)
})

it('leaves the roster alone when the acknowledgment has no matching CSG student', async () => {
  state.createUser.mockResolvedValue({ data: { message: 'School invitation request received' }, error: null, status: 202 })
  state.getUsers.mockResolvedValue({ data: { users: [] }, error: null })
  await openAndSubmit()
  expect(state.createEnrollment).not.toHaveBeenCalled()
  expect(state.error).toHaveBeenCalledWith('Failed to create user')
})

it('keeps the entered email and allows retry when enrollment fails', async () => {
  state.createUser.mockResolvedValue({ data: { user: { id: 9, role: 'student' } }, error: null })
  state.createEnrollment.mockResolvedValue({ data: null, error: 'Already enrolled' })
  await openAndSubmit()
  expect(state.error).toHaveBeenCalledWith('Account found, but enrollment failed: Already enrolled')
  expect(container.querySelector('#add-student-email')).not.toBeNull()
})



it('keeps the verified-username warning visible after a successful re-add', async () => {
  const warning = 'GitHub username is verified; skipped this change. Reconnect GitHub to change it.'
  state.createUser.mockResolvedValue({ data: { user: { id: 9, role: 'student' }, warnings: [warning] }, error: null })
  state.createEnrollment.mockResolvedValue({ data: { enrollment: { id: 10 } }, error: null })
  await openAndSubmit()
  expect(container.querySelector('[role="status"]')?.textContent).toBe(warning)
  expect(state.createEnrollment).toHaveBeenCalledWith(1, 9, true)
})
