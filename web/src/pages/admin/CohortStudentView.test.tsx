// @vitest-environment jsdom

import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { CohortProvider } from '../../contexts/CohortContext'
import { ToastProvider } from '../../contexts/ToastContext'
import { api } from '../../lib/api'
import { clearRecordRelatedCache } from '../../lib/recordRelatedCache'
import type { CohortDetail, CohortStudentView as CohortStudentViewData, StudentProgressResponse } from '../../types/api'
import { CohortStudentView, previewSectionsForCohort } from './CohortStudentView'

const auth = vi.hoisted(() => ({ user: null as null | { id: number; is_staff: boolean; is_admin: boolean } }))
vi.mock('../../contexts/AuthContext', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../contexts/AuthContext')>()
  return {
    ...actual,
    useAuthContext: () => {
      const value = actual.useAuthContext()
      return auth.user ? { ...value, user: auth.user as never } : value
    },
  }
})

vi.mock('../../lib/api', () => ({
  api: {
    getCohortStudentView: vi.fn(),
    getCohort: vi.fn(),
    getStudentProgress: vi.fn(),
    getAccessibleCohorts: vi.fn(),
    getLesson: vi.fn(),
    getRecordRelated: vi.fn(),
  },
}))

vi.mock('../student/Dashboard', () => ({ Dashboard: (props: unknown) => <><div data-testid="dashboard-props">{JSON.stringify(props)}</div><a href="/lessons/159?cohort_id=4#block-7">Continue learning</a><a href="/modules/9?cohort_id=4">Open module</a></> }))
vi.mock('../student/Materials', () => ({ Materials: ({ previewLessonPath }: { previewLessonPath: (id: number) => string }) => <a href={previewLessonPath(99)}>Open lesson</a> }))
vi.mock('../student/CourseOutline', () => ({ CourseOutline: (props: object) => <p data-testid="outline-props">{JSON.stringify(props)}</p> }))

const student = {
  enrollment_id: 21,
  user_id: 12,
  full_name: 'Alumni Student',
  email: 'alumni@example.com',
  github_username: null,
  status: 'active',
  enrolled_at: '2026-09-26T00:00:00Z',
  invited_at: '2026-09-26T00:00:00Z',
  joined_at: null,
  last_sign_in_at: null,
  module_assignments: [],
}

const cohort = {
  id: 4,
  name: 'CSG Alumni',
  cohort_type: 'alumni',
  curriculum_id: 2,
  curriculum_name: 'CSG Alumni Learning Library',
  start_date: '2026-09-26',
  end_date: null,
  github_organization_name: null,
  repository_name: null,
  requires_github: false,
  status: 'active',
  settings: {},
  enrolled_count: 1,
  active_count: 1,
  announcements: [],
  students: [student],
  modules: [],
} satisfies CohortDetail

const studentView = {
  cohort: {
    id: 4,
    name: 'CSG Alumni',
    cohort_type: 'alumni',
    status: 'active',
    start_date: '2026-09-26',
    end_date: null,
    curriculum_name: 'CSG Alumni Learning Library',
    active_count: 1,
  },
  read_only: true,
  generated_at: '2026-09-26T00:00:00Z',
  summary: {
    assigned_modules: 0,
    available_modules: 0,
    locked_modules: 0,
    total_lessons: 0,
    visible_lessons: 0,
    locked_lessons: 0,
  },
  modules: [],
  dashboard: {
    enrolled: true,
    user: { id: 12, full_name: 'Alumni Student', role: 'student' },
    cohort: { id: 4, name: 'CSG Alumni', cohort_type: 'alumni', start_date: '2026-09-26', status: 'active' },
    overall_progress: { completed: 0, total: 0, percentage: 0 },
    modules: [],
    continue_lesson: null,
    action_items: [],
    resources: [],
    office_hours: [],
  },
  weekly_plan: null,
  announcements: [],
  resources: [],
  recordings: { uploaded_count: 0, legacy_count: 0, items: [] },
} satisfies CohortStudentViewData

const progress = {
  enrollment: { id: 21, status: 'active', module_assignments: [] },
  user: {
    id: 12,
    full_name: 'Alumni Student',
    email: 'alumni@example.com',
    github_username: null,
    avatar_url: null,
    last_sign_in_at: null,
    last_seen_at: null,
  },
  cohort: { id: 4, name: 'CSG Alumni', start_date: '2026-09-26', status: 'active' },
  overall_progress: { completed: 0, total: 0, percentage: 0 },
  modules: [],
  recent_activity: [],
} satisfies StudentProgressResponse

const standardCohort = {
  ...cohort,
  id: 5,
  name: 'Standard Cohort',
  cohort_type: 'standard',
} satisfies CohortDetail

const standardStudentView = {
  ...studentView,
  cohort: {
    ...studentView.cohort,
    id: 5,
    name: 'Standard Cohort',
    cohort_type: 'standard',
  },
  dashboard: {
    ...studentView.dashboard,
    cohort: {
      ...studentView.dashboard.cohort,
      id: 5,
      name: 'Standard Cohort',
      cohort_type: 'standard',
    },
  },
} satisfies CohortStudentViewData

describe('CohortStudentView routing', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    auth.user = null
    clearRecordRelatedCache()
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
    vi.mocked(api.getCohortStudentView).mockResolvedValue({ data: { student_view: studentView }, error: null })
    vi.mocked(api.getCohort).mockResolvedValue({ data: { cohort }, error: null })
    vi.mocked(api.getStudentProgress).mockResolvedValue({ data: progress, error: null })
    vi.mocked(api.getAccessibleCohorts).mockResolvedValue({ data: { cohorts: [] }, error: null })
    vi.mocked(api.getLesson).mockResolvedValue({ data: { lesson: { title: 'Preview lesson', content_blocks: [] } } as never, error: null })
    vi.mocked(api.getRecordRelated).mockResolvedValue({ data: { related: { type: 'lesson', id: 99, view: 'learner', context: {}, items: [] } }, error: null })
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
    clearRecordRelatedCache()
    auth.user = null
    vi.clearAllMocks()
  })

  it('keeps lesson destinations inside the selected student preview and returns to their workspace', async () => {
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id/student-view/*', element: <CohortStudentView /> }], { initialEntries: ['/admin/cohorts/4/student-view/materials?student_id=12'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.querySelector('a[href="/admin/cohorts/4/student-view/lessons/99?student_id=12"]')).not.toBeNull()
    const backLinks = Array.from(container.querySelectorAll('a')).filter((link) => link.textContent?.includes('Back to student overview'))
    expect(backLinks).toHaveLength(2)
    expect(backLinks.every((link) => link.getAttribute('href') === '/admin/cohorts/4/students/12/overview')).toBe(true)
  })

  it('previews a learner in the new student experience when their cohort has it on, and the template as today', async () => {
    vi.mocked(api.getCohortStudentView).mockResolvedValue({ data: { student_view: { ...studentView, cohort: { ...studentView.cohort, features: { student_experience_v2: true } } } }, error: null })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id/student-view/*', element: <CohortStudentView /> }], { initialEntries: ['/admin/cohorts/4/student-view/materials?student_id=12'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(JSON.parse(container.querySelector('[data-testid="outline-props"]')!.textContent!)).toEqual({ previewStudentId: 12, previewCohortId: 4 })
    await act(async () => { await router.navigate('/admin/cohorts/4/student-view/materials') })
    expect(container.querySelector('[data-testid="outline-props"]')).toBeNull()
    expect(container.textContent).toContain('Open lesson')
  })

  it('redirects a legacy alumni recordings URL to Learn and preserves the selected student', async () => {
    const router = createMemoryRouter(
      [{ path: '/admin/cohorts/:id/student-view/*', element: <CohortStudentView /> }],
      { initialEntries: ['/admin/cohorts/4/student-view/recordings?student_id=12'] },
    )

    await act(async () => {
      root.render(<RouterProvider router={router} />)
    })

    await vi.waitFor(() => {
      expect(router.state.location.pathname).toBe('/admin/cohorts/4/student-view/materials')
      expect(router.state.location.search).toBe('?student_id=12')
    })
  })

  it('preserves the selected learner redos and sessions when the template has no weekly plan', async () => {
    const weekly = { enrolled: true, timezone: 'Pacific/Guam', cohort: { id: 5, name: 'Standard Cohort' },
      redos: [{ id: 'redo-5', kind: 'redo' as const, submission_id: 5, content_block_id: 9, lesson_id: 3, title: 'Ownership check', lesson_title: 'Authentication', feedback: 'Check both users', state: 'open' as const, submission_close_at: null }],
      events: [{ id: 'event-7', kind: 'live_class' as const, event_kind: 'live_class' as const, office_hour_id: 7, title: 'Our next session', description: null, starts_at: '2026-10-31T01:00:00Z', ends_at: '2026-10-31T02:00:00Z', meeting_url: 'https://meet.example.com/class', timezone: 'Pacific/Guam', recurrence: 'once' as const }],
    }
    vi.mocked(api.getCohortStudentView).mockResolvedValue({ data: { student_view: standardStudentView }, error: null })
    vi.mocked(api.getCohort).mockResolvedValue({ data: { cohort: standardCohort }, error: null })
    vi.mocked(api.getStudentProgress).mockResolvedValue({ data: { ...progress, weekly_plan: weekly }, error: null })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id/student-view/*', element: <CohortStudentView /> }], { initialEntries: ['/admin/cohorts/5/student-view?student_id=12'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="dashboard-props"]')?.textContent).toContain('Our next session'))
    const props = JSON.parse(container.querySelector('[data-testid="dashboard-props"]')!.textContent!)
    expect(props.previewWeeklyPlan).toEqual(weekly)
    expect(props.previewData.action_items).toEqual([expect.objectContaining({ type: 'redo', submission_id: 5, lesson_id: 3, content_block_title: 'Ownership check', feedback: 'Check both users', submissions_closed: false })])
  })

  it('shows submitted work in student view while the staff queue still awaits grading', async () => {
    const actual: StudentProgressResponse = {
      ...progress, review_offer: 'none', instructor_response_target: null, review_response_time: '',
      modules: [{
        id: 9, name: 'Basics', module_type: 'live_class', position: 0, total_blocks: 1, completed_blocks: 1, progress_percentage: 100,
        lessons: [{
          id: 42, title: 'Build a page', lesson_type: 'exercise', position: 0, release_day: 0, required: true,
          assigned: true, available: true, unlock_date: null, total_blocks: 1, completed_blocks: 1, completed: true,
          blocks: [], lesson_assignment: null, learner_status: 'awaiting_review', review_status: 'awaiting_review', submitted_without_review: true,
        }],
      }],
    }
    vi.mocked(api.getStudentProgress).mockResolvedValue({ data: actual, error: null })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id/student-view/*', element: <CohortStudentView /> }], { initialEntries: ['/admin/cohorts/4/student-view?student_id=12'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    const props = JSON.parse(container.querySelector('[data-testid="dashboard-props"]')!.textContent!)
    expect(props.previewData.review_offer).toBe('none')
    expect(props.previewData.modules[0].lessons[0]).toMatchObject({ learner_status: 'done', review_status: null, submitted_without_review: true })
  })

  it('builds a selected enrollment from actual lesson-only assignments absent from the template', async () => {
    const task = { lesson_id: 42, module_id: 9, title: 'Individual project', required: true, available: true, completed: false }
    const personal = { title: 'My individual path', description: null, target_date: '2026-12-05', next_check_in_on: null, updated_at: '', required_count: 1, completed_count: 0, awaiting_review_count: 0, milestones: [], next_lesson: task, requirement_changes: [] }
    const actual: StudentProgressResponse = { ...progress, continue_lesson: { id: 42, title: 'Individual project' }, personal_plan: personal, weekly_plan: { enrolled: true, timezone: 'Pacific/Guam', personal_plan: personal }, modules: [{ id: 9, name: 'Individual module', module_type: 'live_class', position: 0, total_blocks: 1, completed_blocks: 0, progress_percentage: 0, lessons: [{ id: 42, title: 'Individual project', lesson_type: 'exercise', position: 0, release_day: 0, required: true, assigned: true, available: true, unlock_date: '2026-10-24', total_blocks: 1, completed_blocks: 0, completed: false, blocks: [], lesson_assignment: { id: 1, unlocked: true, unlock_date_override: null } }] }] }
    vi.mocked(api.getStudentProgress).mockResolvedValue({ data: actual, error: null })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id/student-view/*', element: <CohortStudentView /> }], { initialEntries: ['/admin/cohorts/4/student-view?student_id=12'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="dashboard-props"]')?.textContent).toContain('Individual project'))
    const props = JSON.parse(container.querySelector('[data-testid="dashboard-props"]')!.textContent!)
    expect(props.previewData.modules[0].lessons).toEqual([expect.objectContaining({ id: 42, available: true, required: true })])
    expect(props.previewData.continue_lesson).toEqual({ id: 42, title: 'Individual project' })
    expect(props.previewData.enrollment_status).toBe('active')
    expect(props.previewWeeklyPlan.personal_plan.title).toBe('My individual path')
  })

  it('does not redirect a new cohort using stale alumni preview data', async () => {
    vi.mocked(api.getCohortStudentView).mockImplementation(async (cohortId) => ({
      data: { student_view: cohortId === 5 ? standardStudentView : studentView },
      error: null,
    }))
    vi.mocked(api.getCohort).mockImplementation(async (cohortId) => ({
      data: { cohort: cohortId === 5 ? standardCohort : cohort },
      error: null,
    }))
    const router = createMemoryRouter(
      [{ path: '/admin/cohorts/:id/student-view/*', element: <CohortStudentView /> }],
      { initialEntries: ['/admin/cohorts/4/student-view'] },
    )

    await act(async () => {
      root.render(<RouterProvider router={router} />)
    })
    await vi.waitFor(() => expect(container.textContent).toContain('CSG Alumni'))

    await act(async () => {
      await router.navigate('/admin/cohorts/5/student-view/recordings?student_id=12')
    })

    await vi.waitFor(() => {
      expect(router.state.location.pathname).toBe('/admin/cohorts/5/student-view/recordings')
      expect(router.state.location.search).toBe('?student_id=12')
      expect(container.textContent).toContain('Standard Cohort')
    })
  })

  it('uses the fresh preview response Off flag for RelatedPanel even when the cached cohort list still has v2 On', async () => {
    auth.user = { id: 1, is_staff: true, is_admin: true }
    const lessonProgress: StudentProgressResponse = {
      ...progress,
      modules: [
        {
          id: 9,
          name: 'Week 1 - Foundations and Interactive Prework Exercises',
          module_type: 'live_class',
          position: 0,
          total_blocks: 1,
          completed_blocks: 0,
          progress_percentage: 0,
          lessons: [
            {
              id: 99,
              title: 'Make decisions',
              lesson_type: 'exercise',
              position: 0,
              release_day: 0,
              required: true,
              assigned: true,
              available: true,
              unlock_date: '2026-10-24',
              total_blocks: 1,
              completed_blocks: 0,
              completed: false,
              blocks: [],
              lesson_assignment: { id: 1, unlocked: true, unlock_date_override: null },
            },
          ],
        },
      ],
    }
    const relatedResponse = {
      type: 'lesson' as const,
      id: 99,
      view: 'learner' as const,
      context: { cohort: { id: 4, name: 'CSG Alumni' }, student: { id: 12, name: 'Alumni Student' }, lesson: { id: 99, title: 'Make decisions' } },
      items: [
        { key: 'your_work', count: 1, value: 'redo_requested', content_block_id: 81, work_count: 1 },
        { key: 'help', count: 1, value: null, open_count: 0 },
        { key: 'recordings', count: 4, value: null, cohort_id: 4 },
      ],
    }

    // Cached cohort list still says On (school default was toggled Off without leaving the tab).
    vi.mocked(api.getAccessibleCohorts).mockResolvedValue({
      data: {
        cohorts: [
          {
            id: 4,
            name: 'CSG Alumni',
            cohort_type: 'alumni',
            status: 'active',
            features: { student_experience_v2: true },
            capabilities: { features: { student_experience_v2: true } },
          } as never,
        ],
      },
      error: null,
    })
    // Fresh student-view response says Off.
    vi.mocked(api.getCohortStudentView).mockResolvedValue({
      data: {
        student_view: {
          ...studentView,
          cohort: { ...studentView.cohort, features: { student_experience_v2: false } },
        },
      },
      error: null,
    })
    vi.mocked(api.getStudentProgress).mockResolvedValue({ data: lessonProgress, error: null })
    vi.mocked(api.getLesson).mockResolvedValue({ data: { lesson: { title: 'Make decisions', content_blocks: [] } } as never, error: null })
    vi.mocked(api.getRecordRelated).mockResolvedValue({ data: { related: relatedResponse }, error: null })

    const curriculumReturn = '/admin/cohorts/4/students/12/curriculum?q=%2399&status=redo&lesson=99'
    const search = new URLSearchParams({ student_id: '12', return_to: curriculumReturn })
    const router = createMemoryRouter(
      [{ path: '/admin/cohorts/:id/student-view/*', element: <CohortProvider><CohortStudentView /></CohortProvider> }],
      { initialEntries: [`/admin/cohorts/4/student-view/lessons/99?${search}`] },
    )
    await act(async () => { root.render(<RouterProvider key="off" router={router} />) })
    await vi.waitFor(() => expect(container.querySelector('[data-related-row="your_work"]')).not.toBeNull())
    expect(api.getLesson).toHaveBeenCalledWith(99, 4, { view: 'student', studentId: 12 })
    expect(Array.from(container.querySelectorAll('a')).find((link) => link.textContent?.trim() === 'Back to curriculum')
      ?.getAttribute('href')).toBe(curriculumReturn)

    expect(api.getAccessibleCohorts).toHaveBeenCalled()
    const trailing = container.querySelector<HTMLSpanElement>('[data-related-row="your_work"] a > span.ml-auto')!
    expect(trailing.className).toBe('ml-auto inline-flex shrink-0 items-center gap-1.5 text-xs font-semibold tabular-nums text-ink-muted')
    const valueSpan = trailing.querySelector<HTMLSpanElement>('span')!
    expect(valueSpan.textContent).toBe('Redo requested')
    expect(valueSpan.hasAttribute('title')).toBe(false)
    expect(valueSpan.className).toBe('text-warning-ink')
    const countBadge = container.querySelector<HTMLSpanElement>('[data-related-row="recordings"] [data-related-count]')!
    expect(countBadge.className).not.toContain('shrink-0')
    const chevron = container.querySelector<SVGSVGElement>('[data-related-row="your_work"] a > span.ml-auto svg')!
    expect(chevron.getAttribute('class')).toBe('lucide lucide-chevron-right h-4 w-4 text-ink-muted')

    // Conversely, when the preview response says On while the cached cohort list says Off, truncation applies.
    clearRecordRelatedCache()
    vi.mocked(api.getAccessibleCohorts).mockResolvedValue({
      data: {
        cohorts: [
          {
            id: 4,
            name: 'CSG Alumni',
            cohort_type: 'alumni',
            status: 'active',
            features: { student_experience_v2: false },
            capabilities: { features: { student_experience_v2: false } },
          } as never,
        ],
      },
      error: null,
    })
    vi.mocked(api.getCohortStudentView).mockResolvedValue({
      data: {
        student_view: {
          ...studentView,
          cohort: { ...studentView.cohort, features: { student_experience_v2: true } },
        },
      },
      error: null,
    })
    const onRouter = createMemoryRouter(
      [{ path: '/admin/cohorts/:id/student-view/*', element: <CohortProvider><CohortStudentView /></CohortProvider> }],
      { initialEntries: ['/admin/cohorts/4/student-view/lessons/99?student_id=12'] },
    )
    await act(async () => { root.render(<RouterProvider key="on" router={onRouter} />) })
    await vi.waitFor(() => expect(container.querySelector('[data-related-row="your_work"] span[title="Redo requested"]')).not.toBeNull())
    const onValueSpan = container.querySelector<HTMLSpanElement>('[data-related-row="your_work"] span[title="Redo requested"]')!
    expect(onValueSpan.className).toContain('truncate')
    expect(onValueSpan.parentElement?.className).toContain('max-w-[55%]')
  })
})

describe('previewSectionsForCohort', () => {
  it('keeps alumni recordings inside the learning library', () => {
    expect(previewSectionsForCohort('alumni')).not.toContain('recordings')
    expect(previewSectionsForCohort('alumni')).toContain('materials')
  })

  it('preserves the recordings navigation for regular cohorts', () => {
    expect(previewSectionsForCohort('standard')).toContain('recordings')
  })
})

it('clicks Continue and modules into preview instead of redirecting both to Materials', async () => {
  const element = document.createElement('div'); document.body.appendChild(element); const view = createRoot(element)
  vi.mocked(api.getCohortStudentView).mockResolvedValue({ data: { student_view: studentView }, error: null })
  vi.mocked(api.getCohort).mockResolvedValue({ data: { cohort }, error: null })
  vi.mocked(api.getStudentProgress).mockResolvedValue({ data: progress, error: null })
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id/student-view/*', element: <CohortStudentView /> }], { initialEntries: ['/admin/cohorts/4/student-view?student_id=12'] })
  await act(async () => view.render(<RouterProvider router={router} />))
  await act(async () => (element.querySelector('a[href^="/lessons/"]') as HTMLAnchorElement).click())
  expect(router.state.location.pathname).toBe('/admin/cohorts/4/student-view/lessons/159')
  expect(router.state.location.search).toBe('?student_id=12')
  expect(router.state.location.hash).toBe('#block-7')
  await act(async () => router.navigate('/admin/cohorts/4/student-view?student_id=12'))
  await act(async () => (element.querySelector('a[href^="/modules/"]') as HTMLAnchorElement).click())
  expect(router.state.location.pathname).toBe('/admin/cohorts/4/student-view/modules/9')
  expect(router.state.location.search).toBe('?student_id=12')
  expect(element.querySelector('.bg-surface-page')).not.toBeNull()
  await act(async () => view.unmount()); element.remove()
})

it('ignores a late previous-cohort preview and retries a failed load', async () => {
  const element = document.createElement('div'); document.body.appendChild(element); const view = createRoot(element)
  let resolveOld!: (result: unknown) => void
  vi.mocked(api.getCohortStudentView).mockImplementationOnce(() => new Promise(resolve => { resolveOld = resolve as never })).mockResolvedValue({ data: { student_view: standardStudentView }, error: null })
  vi.mocked(api.getCohort).mockImplementation(async id => ({ data: { cohort: id === 4 ? cohort : standardCohort }, error: null }))
  vi.mocked(api.getStudentProgress).mockResolvedValue({ data: progress, error: null })
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id/student-view/*', element: <CohortStudentView /> }], { initialEntries: ['/admin/cohorts/4/student-view'] })
  await act(async () => view.render(<RouterProvider router={router} />))
  await act(async () => router.navigate('/admin/cohorts/5/student-view'))
  await act(async () => resolveOld({ data: { student_view: studentView }, error: null }))
  expect(element.querySelector('h1')?.textContent).toBe('Standard Cohort')
  vi.mocked(api.getCohortStudentView).mockRejectedValueOnce(new Error('Offline'))
  await act(async () => router.navigate('/admin/cohorts/4/student-view'))
  expect(element.textContent).toContain('Could not load student view')
  await act(async () => [...element.querySelectorAll('button')].find(button => button.textContent === 'Retry student view')!.click())
  expect(element.textContent).not.toContain('Could not load student view')
  await act(async () => view.unmount()); element.remove()
})

describe('review promise in the lesson preview', () => {
  const closed = { submissions_closed: true, submissions_close_at: '2026-01-01T00:00:00Z', week_number: 1 }
  const renderLesson = async (lesson: object, listed: object, query = '') => {
    const element = document.createElement('div'); document.body.appendChild(element); const view = createRoot(element)
    const modules = [{ id: 9, name: 'Week 1', module_type: 'live_class', position: 0, lessons: [{ id: 99, title: 'Build it', assigned: true, available: true, blocks: [], ...listed }] }]
    vi.mocked(api.getCohortStudentView).mockResolvedValue({ data: { student_view: { ...studentView, dashboard: { ...studentView.dashboard, modules } } } as never, error: null })
    vi.mocked(api.getCohort).mockResolvedValue({ data: { cohort }, error: null })
    vi.mocked(api.getStudentProgress).mockResolvedValue({ data: { ...progress, modules } as never, error: null })
    vi.mocked(api.getRecordRelated).mockResolvedValue({ data: null, error: 'none' } as never)
    vi.mocked(api.getLesson).mockResolvedValue({ data: { lesson: {
      id: 99, title: 'Build it', requires_submission: true, review_offer: 'project', instructor_response_target: 'within 5 Guam business days',
      content_blocks: [{ id: 7, block_type: 'exercise', position: 0, title: 'Project', body: 'Share your repository', submission_type: 'repo_url_submission', course_review_included: true, submissions: [] }],
      ...lesson,
    } } as never, error: null })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id/student-view/*', element: <ToastProvider><CohortStudentView /></ToastProvider> }], { initialEntries: [`/admin/cohorts/4/student-view/lessons/99${query}`] })
    await act(async () => view.render(<RouterProvider router={router} />))
    await vi.waitFor(() => expect(element.textContent).toContain('Share your repository'))
    const text = element.textContent || ''
    await act(async () => view.unmount()); element.remove()
    return text
  }
  const promise = 'will review your project'

  it('shows the promise while the student can still submit', async () => {
    expect(await renderLesson({}, {}, '?student_id=12')).toContain(promise)
    expect(await renderLesson({}, {})).toContain(promise)
  })

  it('promises nothing to a student who can no longer submit', async () => {
    expect(await renderLesson({ capabilities: { read_only: true } }, {}, '?student_id=12')).not.toContain(promise)
  })

  it('promises nothing after the deadline, even when only the lesson list has it', async () => {
    expect(await renderLesson({ submission_window: closed }, {}, '?student_id=12')).not.toContain(promise)
    expect(await renderLesson({}, { submission_window: closed })).not.toContain(promise)
  })
})
