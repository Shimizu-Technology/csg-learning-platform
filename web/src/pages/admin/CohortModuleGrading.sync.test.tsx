// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../lib/api'
import { CohortModuleGrading } from './CohortModuleGrading'

vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { is_admin: false, is_staff: true } }) }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ error: vi.fn(), success: vi.fn() }) }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => vi.fn().mockResolvedValue(true) }))

const student = (id: number, name: string) => ({ user_id: id, full_name: name, email: `${id}@example.com`, github_username: `user-${id}`, total_exercises: 1, submitted: 0, ungraded: 0, graded: 0, redo: 0 })
const matrix = (overrides = {}) => ({
  cohort_id: 4, cohort_name: 'Prework', module_id: 2, module_name: 'Prework', requires_github: true, repository_name: 'prework',
  github_sync_enabled: true, supports_github_sync: true, open_github_sync_count: 1, github_auto_sync: false,
  students: [student(20, 'Alex Rivera'), student(21, 'Blair Cruz')],
  exercises: [{ id: 8, title: 'Exercise 111', filename: '111.rb', release_day: 0, lesson_title: 'Day 1', requires_submission: true, submission_type: 'prework_github_sync', github_sync: true, submission_window: { submissions_closed: false } }],
  progresses: [], submissions: [],
  ...overrides,
})

let container: HTMLDivElement
let root: Root
beforeEach(() => {
  container = document.createElement('div'); document.body.appendChild(container); root = createRoot(container)
  window.matchMedia = vi.fn().mockReturnValue({ matches: true, addEventListener: vi.fn(), removeEventListener: vi.fn() })
  vi.spyOn(api, 'getFeedbackSnippets').mockResolvedValue({ data: { feedback_snippets: [] }, error: null })
})
afterEach(() => { act(() => root.unmount()); container.remove(); vi.restoreAllMocks() })

async function render(data = matrix()) {
  vi.spyOn(api, 'getCohortModuleSubmissions').mockResolvedValue({ data, error: null } as never)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:cohortId/modules/:moduleId/grading', element: <CohortModuleGrading /> }], { initialEntries: ['/admin/cohorts/4/modules/2/grading'] })
  await act(async () => root.render(<RouterProvider router={router} />))
  await act(async () => { await Promise.resolve() })
  return router
}
const settle = () => act(async () => new Promise<void>((resolve) => setTimeout(resolve, 0)))
const syncNotice = () => [...container.querySelectorAll('[role="status"]')].find((node) => node.textContent?.startsWith('Synced'))
const button = (text: string) => [...container.querySelectorAll('button')].find((item) => item.textContent?.trim().startsWith(text))!

it('uses server statuses for the grid, legend and by-student list', async () => {
  const base = matrix()
  const completed = 'Marked complete (no submission)'
  const missed = 'Missed (submissions closed)'
  const router = await render(matrix({
    students: [{
      ...base.students[0],
      total_exercises: 4,
      statuses_without_attempt: { 8: completed, 9: missed, 10: 'Not submitted' },
    }],
    exercises: ['Reflection', 'Practice', 'Extended practice', 'Revise'].map((title, index) => ({
      ...base.exercises[0], id: 8 + index, title, filename: null, submission_window: { submissions_closed: true },
    })),
    submissions: [{ id: 31, user_id: 20, content_block_id: 11, grade: 'R', num_submissions: 1, created_at: '2026-11-10T00:00:00Z' }],
  }))
  expect(container.querySelector('#grading-cell-20-8')?.getAttribute('title')).toBe(completed)
  expect(container.querySelector('#grading-cell-20-10')?.getAttribute('title')).toBe('Not submitted')
  const missedCell = container.querySelector<HTMLButtonElement>('#grading-cell-20-9')!
  const redoCell = container.querySelector<HTMLButtonElement>('#grading-cell-20-11')!
  expect(missedCell.title).toBe(missed)
  expect(missedCell.disabled).toBe(true)
  expect(missedCell.classList).toContain('bg-surface-sunken')
  expect(missedCell.className).not.toMatch(/hover:bg|bg-warning/)
  expect(redoCell.disabled).toBe(false)
  expect(redoCell.classList).toContain('bg-warning-soft')
  expect(container.querySelector('[data-grid-legend]')?.textContent).toContain(completed)
  expect(container.querySelector('[data-grid-legend]')?.textContent).toContain(missed)

  await act(async () => { await router.navigate('/admin/cohorts/4/modules/2/grading?view=students&student=20') })
  expect(button('Reflection').textContent).toContain(completed)
  expect(button('Practice').textContent).toContain(missed)
  expect(button('Reflection').querySelector('[data-tone]')?.classList).toContain('rounded-lg')
  expect(button('Practice').querySelector('[data-tone]')?.getAttribute('data-tone')).toBe('neutral')
  expect(button('Extended practice').textContent).toContain('Not submitted')
})

it('names each student a sync could not finish, and why', async () => {
  await render()
  vi.spyOn(api, 'syncCohortModuleGithub').mockResolvedValue({ data: { synced: 3, students_processed: 2, errors: ['User 21: Student has no GitHub username'], failed_students: [{ user_id: 21, full_name: 'Blair Cruz', errors: ['Verify a repository binding before syncing this module'] }] }, error: null } as never)
  await act(async () => button('Sync all from GitHub').click())
  await act(async () => new Promise<void>((resolve) => setTimeout(resolve, 0)))
  const status = [...container.querySelectorAll('[role="status"]')].find((node) => node.textContent?.startsWith('Synced'))!
  expect(status.textContent).toContain('Synced 3 new submissions. Could not sync 1 student:')
  expect(status.querySelector('li')?.textContent).toBe('Blair Cruz: Verify a repository binding before syncing this module')
  // Each named student opens their record in this cohort.
  expect(status.querySelector('li a')?.getAttribute('href')).toContain('/admin/cohorts/4/students/21')
  expect(status.className).toContain('bg-danger-soft')
})

it('still names students from an older server that only sends flat errors (staggered deploy)', async () => {
  await render()
  vi.spyOn(api, 'syncCohortModuleGithub').mockResolvedValue({ data: { synced: 0, students_processed: 2, errors: ['User 21: No repository name configured for this module', 'User 21: Skipped closed Week 2 GitHub-sync submissions'] }, error: null } as never)
  await act(async () => button('Sync all from GitHub').click())
  await act(async () => new Promise<void>((resolve) => setTimeout(resolve, 0)))
  const status = [...container.querySelectorAll('[role="status"]')].find((node) => node.textContent?.startsWith('Synced'))!
  expect(status.textContent).toContain('Could not sync 1 student:')
  expect([...status.querySelectorAll('li')].map((item) => item.textContent)).toEqual(['Blair Cruz: No repository name configured for this module; Skipped closed Week 2 GitHub-sync submissions'])
})

it('reports a clean sync calmly', async () => {
  await render()
  vi.spyOn(api, 'syncCohortModuleGithub').mockResolvedValue({ data: { synced: 1, errors: [], failed_students: [] }, error: null } as never)
  await act(async () => button('Sync all from GitHub').click())
  await act(async () => new Promise<void>((resolve) => setTimeout(resolve, 0)))
  const status = [...container.querySelectorAll('[role="status"]')].find((node) => node.textContent?.startsWith('Synced'))!
  expect(status.textContent).toBe('Synced 1 new submission')
  expect(status.className).not.toContain('bg-danger-soft')
})

it('says GitHub also syncs every hour only where it really does', async () => {
  await render()
  expect(container.textContent).not.toContain('sync automatically every hour')
  act(() => root.unmount())
  root = createRoot(container)
  await render(matrix({ github_auto_sync: true }))
  expect(container.textContent).toContain('Verified GitHub repositories also sync automatically every hour.')
})

it('uses the Grading workbench chip names: Waiting, Redo, All', async () => {
  await render()
  const chips = [...container.querySelectorAll('[role="group"][aria-label="Submission queue"] button')].map((item) => item.textContent?.replace(/\d+$/, '').trim())
  expect(chips).toEqual(['Waiting', 'Redo', 'All'])
})

it('clears the sync notice when the page moves to another module', async () => {
  const router = await render()
  vi.spyOn(api, 'syncCohortModuleGithub').mockResolvedValue({ data: { synced: 1, errors: [], failed_students: [{ user_id: 21, full_name: 'Blair Cruz', errors: ['No repository'] }] }, error: null } as never)
  await act(async () => button('Sync all from GitHub').click())
  await settle()
  expect(syncNotice()).toBeTruthy()
  await act(async () => { await router.navigate('/admin/cohorts/4/modules/3/grading') })
  await settle()
  expect(syncNotice()).toBeUndefined()
})

it('ignores a sync that answers after the page moved to another cohort', async () => {
  const router = await render()
  let answer!: (value: unknown) => void
  vi.spyOn(api, 'syncCohortModuleGithub').mockImplementation(() => new Promise((resolve) => { answer = resolve }) as never)
  await act(async () => button('Sync all from GitHub').click())
  vi.mocked(api.getCohortModuleSubmissions).mockResolvedValue({ data: matrix({ cohort_id: 9, cohort_name: 'Other cohort', module_id: 5 }), error: null } as never)
  await act(async () => { await router.navigate('/admin/cohorts/9/modules/5/grading') })
  await settle()
  await act(async () => answer({ data: { synced: 2, errors: [], failed_students: [{ user_id: 21, full_name: 'Blair Cruz', errors: ['No repository'] }] }, error: null }))
  await settle()
  // No notice at all, so no failure list linking cohort 4's results into cohort 9's records.
  expect(syncNotice()).toBeUndefined()
  expect(container.querySelector('[role="status"] li a')).toBeNull()
  expect(button('Sync all from GitHub').matches(':disabled')).toBe(false)
})
