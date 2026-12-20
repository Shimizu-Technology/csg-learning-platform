// @vitest-environment jsdom

import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import { configureSchoolTime } from '../../../lib/schoolTime'
import type { Section } from '../../../lib/useSection'
import type {
  CohortDetail,
  CourseOutline,
  StudentProgressResponse,
  Submission,
} from '../../../types/api'
import { CurriculumTab } from './CurriculumTab'

vi.mock('../../../lib/api', () => ({
  api: {
    getCourseOutline: vi.fn(),
    getLesson: vi.fn(),
  },
}))
vi.mock('../../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ user: { id: 1, is_admin: true, is_staff: true, role: 'admin' } }),
}))
vi.mock('../../../contexts/ToastContext', () => ({
  useToast: () => ({ error: vi.fn(), success: vi.fn() }),
}))

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const cohort: CohortDetail = {
  id: 1,
  name: 'Fall Cohort',
  cohort_type: 'standard',
  curriculum_id: 2,
  curriculum_name: 'Web Dev',
  start_date: '2026-11-01',
  end_date: null,
  github_organization_name: null,
  repository_name: null,
  requires_github: false,
  status: 'active',
  settings: {},
  enrolled_count: 1,
  active_count: 1,
  announcements: [],
  modules: [],
  students: [],
}

const progress: StudentProgressResponse = {
  enrollment: { id: 11, status: 'active', module_assignments: [] },
  user: {
    id: 3,
    full_name: 'Kelvan Student',
    email: 'kelvan@example.com',
    github_username: 'kelvan-dev',
    avatar_url: null,
    last_sign_in_at: null,
    last_seen_at: null,
  },
  cohort: {
    id: 1,
    name: 'Fall Cohort',
    start_date: '2026-11-01',
    status: 'active',
    course_delivery: 'program',
  },
  continue_lesson: { id: 218, title: 'Create the Organizer React Client' },
  personal_plan: {
    title: 'Kelvan Plan',
    description: null,
    target_date: '2026-12-30',
    next_check_in_on: null,
    updated_at: '2026-12-01T00:00:00Z',
    required_count: 2,
    completed_count: 1,
    awaiting_review_count: 1,
    submission_deadlines: [],
    next_lesson: null,
    milestones: [
      {
        title: 'Organizer Launch',
        due_on: '2026-12-12',
        completed_count: 0,
        required_count: 1,
        lessons: [
          {
            lesson_id: 218,
            module_id: 2,
            title: 'Create the Organizer React Client',
            required: true,
            available: true,
            completed: false,
            learner_status: 'redo',
            review_status: 'redo_requested',
          },
        ],
      },
    ],
    requirement_changes: [
      {
        lesson_id: 105,
        title: 'HTTP 218 Reference Notes',
        required: false,
        reason: 'Waived by instructor',
      },
    ],
  },
  overall_progress: { completed: 1, total: 3, percentage: 33 },
  recent_activity: [],
  modules: [
    {
      id: 1,
      name: 'Foundations',
      module_type: 'prework',
      position: 0,
      total_blocks: 1,
      completed_blocks: 1,
      progress_percentage: 100,
      lessons: [
        {
          id: 105,
          title: 'HTTP 218 Reference Notes',
          lesson_type: 'exercise',
          position: 0,
          release_day: 0,
          required: false,
          assigned: true,
          available: true,
          unlock_date: '2026-11-01',
          total_blocks: 1,
          completed_blocks: 1,
          completed: true,
          learner_status: 'done',
          review_status: 'reviewed',
          lesson_assignment: null,
          blocks: [],
        },
      ],
    },
    {
      id: 2,
      name: 'React Client',
      module_type: 'live_class',
      position: 1,
      total_blocks: 2,
      completed_blocks: 1,
      progress_percentage: 50,
      lessons: [
        {
          id: 218,
          title: 'Create the Organizer React Client',
          lesson_type: 'exercise',
          position: 0,
          release_day: 7,
          required: true,
          assigned: true,
          available: true,
          unlock_date: '2026-11-08',
          total_blocks: 1,
          completed_blocks: 0,
          completed: false,
          learner_status: 'redo',
          review_status: 'redo_requested',
          lesson_assignment: null,
          blocks: [],
        },
        {
          id: 219,
          title: 'State & Effects',
          lesson_type: 'exercise',
          position: 1,
          release_day: 8,
          required: true,
          assigned: true,
          available: true,
          unlock_date: '2026-11-09',
          total_blocks: 1,
          completed_blocks: 1,
          completed: true,
          learner_status: 'awaiting_review',
          review_status: 'awaiting_review',
          lesson_assignment: null,
          blocks: [],
        },
      ],
    },
  ],
}

const outline: CourseOutline = {
  mode: 'program',
  cohort: { id: 1, name: 'Fall Cohort', cohort_type: 'standard', course_delivery: 'program' },
  course_title: 'Web Dev',
  enrollment_status: 'active',
  paused_since: null,
  read_only: false,
  counts: { completed_lessons: 1, total_lessons: 3 },
  course_week: { current: 2, total: 8 },
  lesson_count: 3,
  next_lesson: {
    id: 218,
    title: 'Create the Organizer React Client',
    kind: 'exercise',
    number: 2,
    status: 'redo',
    required: true,
    available: true,
    opens_on: null,
    todo: true,
    redo_block_id: 2018,
    module_id: 2,
    group_key: 'm2-1',
  },
  current_group_key: 'm2-1',
  filters: { todo: 1, redo: 1 },
  modules: [
    {
      id: 1,
      name: 'Foundations',
      number: 1,
      available: true,
      counts: { completed_lessons: 0, total_lessons: 0 },
      groups: [
        {
          key: 'm1-1',
          label: 'Week 1',
          week: 1,
          opens_on: '2026-11-01',
          available: true,
          current: false,
          this_week: false,
          counts: { completed_lessons: 0, total_lessons: 0 },
          lessons: [
            {
              id: 105,
              title: 'HTTP 218 Reference Notes',
              kind: 'exercise',
              number: 1,
              status: 'done',
              required: false,
              available: true,
              opens_on: null,
              todo: false,
              redo_block_id: null,
            },
          ],
        },
      ],
    },
    {
      id: 2,
      name: 'React Client',
      number: 2,
      available: true,
      counts: { completed_lessons: 1, total_lessons: 2 },
      groups: [
        {
          key: 'm2-1',
          label: 'Week 2',
          week: 2,
          opens_on: '2026-11-08',
          available: true,
          current: true,
          this_week: true,
          counts: { completed_lessons: 1, total_lessons: 2 },
          lessons: [
            {
              id: 218,
              title: 'Create the Organizer React Client',
              kind: 'exercise',
              number: 2,
              status: 'redo',
              required: true,
              available: true,
              opens_on: null,
              todo: true,
              redo_block_id: 2018,
            },
            {
              id: 219,
              title: 'State & Effects',
              kind: 'exercise',
              number: 3,
              status: 'awaiting_review',
              required: true,
              available: true,
              opens_on: null,
              todo: false,
              redo_block_id: null,
            },
          ],
        },
      ],
    },
  ],
}

const submissions: Submission[] = [
  {
    id: 61,
    latest_submission_id: 62,
    cohort_id: 1,
    enrollment_id: 11,
    content_block_id: 2018,
    user_id: 3,
    user_name: 'Kelvan Student',
    submission_type: 'repo_and_live_url_submission',
    text: null,
    grade: 'R',
    grading_scale: 'letter_abc_redo',
    feedback: 'First attempt feedback: add empty state.',
    graded_by: 'Leon Instructor',
    graded_at: '2026-12-01T14:00:00Z',
    github_issue_url: null,
    github_code_url: null,
    repo_url: 'https://github.com/kelvan-dev/organizer-v1',
    pr_url: null,
    live_url: null,
    branch: null,
    commit_sha: null,
    notes: null,
    num_submissions: 1,
    created_at: '2026-12-01T12:00:00Z',
    updated_at: '2026-12-01T14:00:00Z',
    content_block_title: 'Organizer App',
    content_block_type: 'exercise',
    lesson_id: 218,
    lesson_title: 'Create the Organizer React Client',
    module_id: 2,
    module_name: 'React Client',
    module_position: 1,
    filename: null,
    submission_config: {},
    language_hint: null,
    rubric: null,
    cohort_name: 'Fall Cohort',
    course_delivery: 'program',
    week_number: 2,
  },
  {
    id: 62,
    latest_submission_id: 62,
    cohort_id: 1,
    enrollment_id: 11,
    content_block_id: 2018,
    user_id: 3,
    user_name: 'Kelvan Student',
    submission_type: 'repo_and_live_url_submission',
    text: 'Updated client state and added API error banner.',
    grade: 'R',
    grading_scale: 'letter_abc_redo',
    feedback: 'Handle loading spinner on refresh.',
    graded_by: 'Leon Instructor',
    graded_at: '2026-12-03T14:00:00Z',
    github_issue_url: null,
    github_code_url: null,
    repo_url: 'https://github.com/kelvan-dev/organizer',
    pr_url: null,
    live_url: 'https://organizer-kelvan.netlify.app',
    branch: null,
    commit_sha: null,
    notes: null,
    num_submissions: 2,
    created_at: '2026-12-03T12:00:00Z',
    updated_at: '2026-12-03T14:00:00Z',
    content_block_title: 'Organizer App',
    content_block_type: 'exercise',
    lesson_id: 218,
    lesson_title: 'Create the Organizer React Client',
    module_id: 2,
    module_name: 'React Client',
    module_position: 1,
    filename: null,
    submission_config: {},
    language_hint: null,
    rubric: null,
    cohort_name: 'Fall Cohort',
    course_delivery: 'program',
    week_number: 2,
  },
  {
    id: 63,
    latest_submission_id: 63,
    cohort_id: 1,
    enrollment_id: 11,
    content_block_id: 2019,
    user_id: 3,
    user_name: 'Kelvan Student',
    submission_type: 'text_submission',
    text: 'Custom hook implemented with cleanup.',
    grade: null,
    grading_scale: 'letter_abc_redo',
    feedback: null,
    graded_by: null,
    graded_at: null,
    github_issue_url: null,
    github_code_url: null,
    repo_url: null,
    pr_url: null,
    live_url: null,
    branch: null,
    commit_sha: null,
    notes: null,
    num_submissions: 1,
    created_at: '2026-12-04T08:00:00Z',
    updated_at: '2026-12-04T08:00:00Z',
    content_block_title: 'State Lab',
    content_block_type: 'exercise',
    lesson_id: 219,
    lesson_title: 'State & Effects',
    module_id: 2,
    module_name: 'React Client',
    module_position: 1,
    filename: null,
    submission_config: {},
    language_hint: null,
    rubric: null,
    cohort_name: 'Fall Cohort',
    course_delivery: 'program',
    week_number: 2,
  },
]

const readySection: Section<Submission[]> = {
  status: 'success',
  data: submissions,
  error: null,
  retry: vi.fn(),
  update: vi.fn(),
}

let container: HTMLDivElement
let root: Root
let scrollIntoViewSpy: ReturnType<typeof vi.fn>

beforeEach(() => {
  HTMLDialogElement.prototype.showModal = function () { this.setAttribute('open', '') }
  HTMLDialogElement.prototype.close = function () { this.removeAttribute('open') }
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
  scrollIntoViewSpy = vi.fn()
  HTMLElement.prototype.scrollIntoView = scrollIntoViewSpy as unknown as typeof HTMLElement.prototype.scrollIntoView
  window.requestAnimationFrame = ((cb: FrameRequestCallback) => {
    cb(0)
    return 1
  }) as typeof window.requestAnimationFrame
  vi.mocked(api.getCourseOutline).mockResolvedValue({ data: { outline }, error: null })
  vi.mocked(api.getLesson).mockResolvedValue({
    data: {
      lesson: {
        id: 218,
        module_id: 2,
        title: 'Create the Organizer React Client',
        lesson_type: 'exercise',
        position: 0,
        release_day: 7,
        required: true,
        requires_submission: true,
        published: true,
        archived_at: null,
        available: true,
        content_blocks: [
          {
            id: 2018,
            block_type: 'exercise',
            position: 0,
            title: 'Organizer App Prompt',
            body: 'Build the React organizer client with add and filter controls.',
            video_url: null,
            filename: null,
            submission_type: 'repo_and_live_url_submission',
            effective_submission_type: 'repo_and_live_url_submission',
            submission_config: {},
            language_hint: null,
            s3_video_key: null,
            s3_video_url: null,
            s3_video_content_type: null,
            s3_video_size: null,
            s3_video_duration_seconds: null,
            solution: 'SECRET STAFF SOLUTION',
            metadata: {},
            progress: null,
            submissions: [],
            rubric: null,
            knowledge_check: null,
            linked_recordings: [],
            video_sections: [],
          },
        ],
      },
    } as never,
    error: null,
  })
})

afterEach(async () => {
  await act(async () => root.unmount())
  container.remove()
  vi.clearAllMocks()
})

function renderCurriculum(initialPath = '/admin/cohorts/1/students/3/curriculum') {
  const router = createMemoryRouter(
    [
      {
        path: '/admin/cohorts/:cohortId/students/:id/:tab',
        element: (
          <CurriculumTab
            progress={progress}
            cohort={cohort}
            submissionsSection={readySection}
            submissions={submissions}
            lessonVideos={[]}
            cohortId={1}
            studentId={3}
            returnTo="/admin/cohorts/1/students/3/curriculum"
          />
        ),
      },
    ],
    { initialEntries: [initialPath] },
  )
  return router
}

describe('CurriculumTab', () => {
  it('renders lessons grouped by module/week, shows plan overrides & milestones, and scrolls to current lesson', async () => {
    const router = renderCurriculum()
    await act(async () => root.render(<RouterProvider router={router} />))

    expect(api.getCourseOutline).toHaveBeenCalledWith(1, 3, { includeUnassigned: true })
    expect(container.textContent).toContain('Foundations')
    expect(container.textContent).toContain('Week 1')
    expect(container.textContent).toContain('React Client')
    expect(container.textContent).toContain('Week 2')
    expect(container.textContent).toContain('218 · Create the Organizer React Client')
    expect(container.textContent).toContain('Organizer Launch')
    expect(container.textContent).toContain('Waived by instructor')
    expect(container.textContent).toContain('2 attempts')
    expect(container.querySelector('a[href="https://github.com/kelvan-dev/organizer"]')).toBeTruthy()
    expect(container.querySelector('a[href="https://organizer-kelvan.netlify.app"]')).toBeTruthy()
    expect(scrollIntoViewSpy).toHaveBeenCalled()
  })

  it('links a lesson row to this student\'s Work for that lesson only when there is work', async () => {
    const router = renderCurriculum()
    await act(async () => root.render(<RouterProvider router={router} />))

    const workLink = (lessonId: number) => container.querySelector<HTMLAnchorElement>(`#curriculum-lesson-${lessonId} a[href*="/work"]`)
    expect(workLink(218)?.getAttribute('href')).toBe('/admin/cohorts/1/students/3/work?lesson=218')
    expect(workLink(218)?.textContent).toBe('Submitted work')
    expect(workLink(218)?.getAttribute('aria-label')).toBe('Submitted work for 218 · Create the Organizer React Client')
    expect(workLink(219)?.getAttribute('href')).toBe('/admin/cohorts/1/students/3/work?lesson=219')
    expect(workLink(105)).toBeNull()
  })

  it('filters by lesson number (#218, lesson 218) and status chips', async () => {
    const router = renderCurriculum()
    await act(async () => root.render(<RouterProvider router={router} />))

    const input = container.querySelector<HTMLInputElement>('input[type="search"]')!
    const setSearch = async (value: string) => {
      await act(async () => {
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
        input.dispatchEvent(new Event('input', { bubbles: true }))
      })
    }

    await setSearch('218')
    const bareRows = Array.from(container.querySelectorAll('li[id^="curriculum-lesson-"]')).map((el) => el.id)
    expect(bareRows).toEqual(['curriculum-lesson-218', 'curriculum-lesson-105'])

    await setSearch('lesson 218')
    const rows = Array.from(container.querySelectorAll('li[id^="curriculum-lesson-"]')).map((el) => el.id)
    expect(rows).toEqual(['curriculum-lesson-218'])

    await setSearch('')
    const needsReviewBtn = Array.from(container.querySelectorAll('button')).find((btn) =>
      btn.textContent?.includes('Needs review'),
    )!
    await act(async () => {
      needsReviewBtn.click()
    })
    const reviewRows = Array.from(container.querySelectorAll('li[id^="curriculum-lesson-"]')).map((el) => el.id)
    expect(reviewRows).toEqual(['curriculum-lesson-219'])
  })

  it('shows a locked lesson without fetching its student content', async () => {
    const lockedOutline = structuredClone(outline)
    const lockedLesson = lockedOutline.modules.flatMap((module) => module.groups)
      .flatMap((group) => group.lessons).find((lesson) => lesson.id === 218)!
    lockedLesson.available = false
    vi.mocked(api.getCourseOutline).mockResolvedValueOnce({ data: { outline: lockedOutline }, error: null })
    const router = renderCurriculum()
    await act(async () => root.render(<RouterProvider router={router} />))

    const openButton = container.querySelector<HTMLButtonElement>('button[aria-label^="Open 218"]')!
    await act(async () => openButton.click())

    expect(api.getLesson).not.toHaveBeenCalled()
    expect(document.querySelector('dialog[open]')?.textContent).toContain('This lesson is currently locked')
  })

  it('renders unassigned lessons in place with muted styling and opens without fetching student blocks', async () => {
    const partialProgress: StudentProgressResponse = {
      ...progress,
      modules: [
        progress.modules[0],
        {
          ...progress.modules[1],
          lessons: [
            progress.modules[1].lessons[0],
            {
              id: 2185,
              title: 'Middle Unassigned Practice',
              lesson_type: 'exercise',
              position: 1,
              release_day: 7,
              required: true,
              assigned: false,
              available: false,
              unlock_date: null,
              total_blocks: 1,
              completed_blocks: 0,
              completed: false,
              lesson_assignment: null,
              blocks: [],
            },
            { ...progress.modules[1].lessons[1], position: 2 },
          ],
        },
      ],
    }

    const router = createMemoryRouter(
      [
        {
          path: '/admin/cohorts/:cohortId/students/:id/:tab',
          element: (
            <CurriculumTab
              progress={partialProgress}
              cohort={cohort}
              submissionsSection={readySection}
              submissions={submissions}
              lessonVideos={[]}
              cohortId={1}
              studentId={3}
              returnTo="/admin/cohorts/1/students/3/curriculum"
            />
          ),
        },
      ],
      { initialEntries: ['/admin/cohorts/1/students/3/curriculum'] },
    )
    await act(async () => root.render(<RouterProvider router={router} />))

    const rows = Array.from(container.querySelectorAll('li[id^="curriculum-lesson-"]')).map((el) => el.id)
    expect(rows).toEqual([
      'curriculum-lesson-105',
      'curriculum-lesson-218',
      'curriculum-lesson-2185',
      'curriculum-lesson-219',
    ])
    const unassignedRow = container.querySelector<HTMLLIElement>('li#curriculum-lesson-2185')!
    expect(unassignedRow.dataset.unassigned).toBe('true')
    expect(unassignedRow.textContent).toContain('Not assigned to this student')

    const openBtn = unassignedRow.querySelector<HTMLButtonElement>('button')!
    await act(async () => openBtn.click())
    expect(api.getLesson).not.toHaveBeenCalled()
    expect(document.querySelector('dialog[open]')?.textContent).toContain(
      'This lesson is not assigned to Kelvan Student',
    )
  })

  it('opens the lesson detail drawer with this student enrollment block state, completion, and locks', async () => {
    vi.mocked(api.getLesson).mockResolvedValueOnce({
      data: {
        lesson: {
          id: 218,
          module_id: 2,
          title: 'Create the Organizer React Client',
          lesson_type: 'exercise',
          position: 0,
          release_day: 7,
          required: true,
          requires_submission: true,
          requires_github: false,
          published: true,
          archived_at: null,
          capabilities: {
            read_only: true,
            features: { student_experience_v2: true },
          },
          submission_window: {
            submissions_closed: true,
            submissions_close_at: '2026-12-04T23:59:00Z',
            week_number: 2,
            extended: false,
          },
          content_blocks: [
            {
              id: 2017,
              block_type: 'text',
              position: 0,
              title: 'Setup Guide',
              body: 'Read the setup notes first.',
              video_url: null,
              filename: null,
              submission_type: 'manual_complete',
              effective_submission_type: 'manual_complete',
              submission_config: {},
              language_hint: null,
              s3_video_key: null,
              s3_video_url: null,
              s3_video_content_type: null,
              s3_video_size: null,
              s3_video_duration_seconds: null,
              solution: null,
              metadata: {},
              learner_state: 'complete',
              progress: { status: 'completed', completed_at: '2026-12-02T05:00:00Z' },
              submissions: [],
              rubric: null,
              knowledge_check: null,
              linked_recordings: [],
              video_sections: [],
            },
            {
              id: 2018,
              block_type: 'exercise',
              position: 1,
              title: 'Organizer App Prompt',
              body: 'Build the React organizer client with add and filter controls.',
              video_url: null,
              filename: null,
              submission_type: 'repo_and_live_url_submission',
              effective_submission_type: 'repo_and_live_url_submission',
              submission_config: {},
              language_hint: null,
              s3_video_key: null,
              s3_video_url: null,
              s3_video_content_type: null,
              s3_video_size: null,
              s3_video_duration_seconds: null,
              solution: 'SECRET STAFF SOLUTION',
              metadata: {},
              learner_state: 'redo_requested',
              progress: { status: 'in_progress', completed_at: null },
              submissions: [
                {
                  id: 62,
                  text: 'Updated client state and added API error banner.',
                  grade: 'R',
                  feedback: 'Handle loading spinner on refresh.',
                  graded_at: '2026-12-03T14:00:00Z',
                  num_submissions: 2,
                  created_at: '2026-12-03T12:00:00Z',
                },
              ],
              rubric: null,
              knowledge_check: null,
              linked_recordings: [],
              video_sections: [],
            },
          ],
        },
      } as never,
      error: null,
    })

    const router = renderCurriculum('/admin/cohorts/1/students/3/curriculum?q=%23218&status=redo')
    await act(async () => root.render(<RouterProvider router={router} />))

    const openBtn = container.querySelector<HTMLButtonElement>(
      'button[aria-label="Open 218 · Create the Organizer React Client"]',
    )!
    await act(async () => {
      openBtn.click()
    })

    expect(api.getLesson).toHaveBeenCalledWith(218, 1, { view: 'student', studentId: 3 })
    const dialog = document.querySelector<HTMLElement>('dialog[open]')!
    expect(dialog).toBeTruthy()
    expect(dialog.textContent).toContain('218 · Create the Organizer React Client')
    expect(dialog.textContent).toContain('Attempt #2')
    expect(dialog.textContent).toContain('Attempt #1')
    expect(dialog.textContent).toContain('Handle loading spinner on refresh.')
    expect(dialog.textContent).toContain('First attempt feedback: add empty state.')
    expect(dialog.textContent).toContain('Build the React organizer client with add and filter controls.')
    expect(dialog.textContent).toContain('enrollment is currently read-only')
    expect(dialog.textContent).toContain('Submissions are closed for Kelvan Student (Week 2)')
    expect(dialog.querySelector('[data-student-block="2017"]')?.textContent).toContain('Completed Dec 2')
    expect(dialog.querySelector('[data-student-block="2018"]')?.textContent).toContain('Redo requested')
    expect(dialog.querySelector('[data-student-block="2018"]')?.textContent).toContain('Submissions closed')
    expect(dialog.textContent).not.toContain('SECRET STAFF SOLUTION')
    const review = dialog.querySelector<HTMLAnchorElement>('a[href*="/admin/submissions/62"]')!
    expect(new URL(review.href).searchParams.get('return_to')).toBe(
      '/admin/cohorts/1/students/3/curriculum?q=%23218&status=redo&lesson=218',
    )
    expect(dialog.querySelector('a[href*="/admin/submissions/61"]')).toBeTruthy()
    expect(dialog.querySelector('a[href*="/admin/cohorts/1/student-view/lessons/218?student_id=3"]')).toBeTruthy()

    await act(async () => {
      dialog.dispatchEvent(new Event('cancel', { cancelable: true }))
    })
    expect(document.querySelector('dialog[open]')).toBeNull()
  })

  it('shows submission failure and retry inside the drawer instead of claiming no submissions exist', async () => {
    const retry = vi.fn()
    const failedSubmissionsSection: Section<Submission[]> = {
      status: 'error',
      data: null,
      error: 'Network error',
      retry,
      update: vi.fn(),
    }
    const router = createMemoryRouter(
      [
        {
          path: '/admin/cohorts/:cohortId/students/:studentId/curriculum',
          element: (
            <CurriculumTab
              progress={progress}
              cohort={cohort}
              submissionsSection={failedSubmissionsSection}
              submissions={[]}
              lessonVideos={[]}
              cohortId={1}
              studentId={3}
              returnTo="/admin/cohorts/1/students/3/curriculum"
            />
          ),
        },
      ],
      { initialEntries: ['/admin/cohorts/1/students/3/curriculum?lesson=218'] },
    )

    await act(async () => root.render(<RouterProvider router={router} />))
    const dialog = document.querySelector<HTMLElement>('dialog[open]')!
    expect(dialog).toBeTruthy()
    const attemptsHeading = dialog.querySelector('#curriculum-drawer-attempts-heading')!
    expect(attemptsHeading.textContent).not.toContain('(0)')
    expect(dialog.textContent).toContain('Submission history could not be loaded.')
    expect(dialog.textContent).not.toContain('No submissions recorded for this lesson yet.')
    const retryBtn = Array.from(dialog.querySelectorAll('button')).find((b) => b.textContent?.includes('Retry submissions'))!
    await act(async () => {
      retryBtn.click()
    })
    expect(retry).toHaveBeenCalledTimes(1)
  })

  it('hides the attempt count and shows a loading indicator in the drawer while submission history is loading', async () => {
    const loadingSubmissionsSection: Section<Submission[]> = {
      status: 'loading',
      data: null,
      error: null,
      retry: vi.fn(),
      update: vi.fn(),
    }
    const router = createMemoryRouter(
      [
        {
          path: '/admin/cohorts/:cohortId/students/:studentId/curriculum',
          element: (
            <CurriculumTab
              progress={progress}
              cohort={cohort}
              submissionsSection={loadingSubmissionsSection}
              submissions={[]}
              lessonVideos={[]}
              cohortId={1}
              studentId={3}
              returnTo="/admin/cohorts/1/students/3/curriculum"
            />
          ),
        },
      ],
      { initialEntries: ['/admin/cohorts/1/students/3/curriculum?lesson=218'] },
    )

    await act(async () => root.render(<RouterProvider router={router} />))
    const dialog = document.querySelector<HTMLElement>('dialog[open]')!
    expect(dialog).toBeTruthy()
    const attemptsHeading = dialog.querySelector('#curriculum-drawer-attempts-heading')!
    expect(attemptsHeading.textContent).not.toContain('(0)')
    expect(dialog.textContent).toContain('Loading submission history…')
    expect(dialog.textContent).not.toContain('No submissions recorded for this lesson yet.')
  })

  it('displays a fallback submission-window deadline in the school calendar day when UTC crosses midnight', async () => {
    configureSchoolTime({ time_zone: 'Asia/Tokyo', time_zone_label: 'JST' })
    try {
      vi.mocked(api.getCourseOutline).mockResolvedValue({ data: null, error: 'Unavailable' })
      const lateUtcClose = '2026-12-10T15:30:00Z' // Dec 11, 12:30 AM in UTC+9 school time
      const fallbackProgress: StudentProgressResponse = {
        ...progress,
        personal_plan: null,
        modules: [
          {
            ...progress.modules[0],
            lessons: [
              {
                ...progress.modules[0].lessons[0],
                id: 301,
                title: 'School Midnight Fallback',
                submission_window: {
                  submissions_closed: false,
                  submissions_close_at: lateUtcClose,
                  extended: false,
                  week_number: 1,
                  status: 'open',
                },
              },
            ],
          },
        ],
      }

      const router = createMemoryRouter(
        [
          {
            path: '/admin/cohorts/:cohortId/students/:studentId/curriculum',
            element: (
              <CurriculumTab
                progress={fallbackProgress}
                cohort={cohort}
                submissionsSection={readySection}
                submissions={[]}
                lessonVideos={[]}
                cohortId={1}
                studentId={3}
                returnTo="/admin/cohorts/1/students/3/curriculum"
              />
            ),
          },
        ],
        { initialEntries: ['/admin/cohorts/1/students/3/curriculum?lesson=301'] },
      )

      await act(async () => root.render(<RouterProvider router={router} />))
      expect(container.textContent).toContain('Due Dec 11')
      expect(container.textContent).not.toContain('Due Dec 10')
      const dialog = document.querySelector<HTMLElement>('dialog[open]')!
      expect(dialog.textContent).toContain('Due Dec 11')
    } finally {
      configureSchoolTime()
    }
  })
})
