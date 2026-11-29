// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import type { Section } from '../../../lib/useSection'
import type {
  HelpRequest,
  StudentLessonVideoProgress,
  StudentProgressResponse,
  StudentRecordingProgress,
  Submission,
} from '../../../types/api'
import { OverviewTab } from './OverviewTab'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const ready = <T,>(data: T): Section<T> => ({
  status: 'success',
  data,
  error: null,
  retry: async () => {},
  update: () => {},
})

const progress: StudentProgressResponse = {
  user: { id: 3, full_name: 'QA Program', email: 'program@example.invalid', avatar_url: null, last_active_at: null },
  enrollment: { id: 1, status: 'active' },
  cohort: { id: 1, name: 'QA Program' },
  overall_progress: { completed: 1, total: 18, percentage: 6, completed_lessons: 0, total_lessons: 18 },
  status: { ungraded_count: 1, redo_count: 1, help_request_count: 0, needs_attention: false, label: 'On track', reasons: [] },
  media_summary: { recordings_completed: 0, recordings_total: 1, lesson_videos_completed: 0, lesson_videos_total: 0 },
  modules: [
    {
      id: 1,
      name: 'QA Week 1 - Foundations and Interactive Prework Exercises That Could Overflow A Narrow Phone Grid',
      progress_percentage: 11,
      completed_lessons: 0,
      total_lessons: 6,
      lessons: [],
    },
  ],
  recent_activity: [
    {
      content_block_id: 10,
      block_title: 'Read: Synthetic Garden Counter and Very Long Edge Cases Overview Title',
      completed_at: '2026-11-30T00:00:00Z',
    },
  ],
} as unknown as StudentProgressResponse

describe('OverviewTab narrow-viewport containment (B-P2-3)', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
  })

  it('gives grid children min-w-0 and keeps All modules at a 44px touch target', async () => {
    await act(async () =>
      root.render(
        <MemoryRouter initialEntries={['/admin/cohorts/1/students/3/overview']}>
          <OverviewTab
            aside={<aside data-testid="related">Related</aside>}
            sections={{
              submissions: ready<Submission[]>([]),
              help: ready<HelpRequest[]>([]),
              recordings: ready<StudentRecordingProgress[]>([]),
              videos: ready<StudentLessonVideoProgress[]>([]),
            }}
            progress={progress}
            submissions={[]}
            helpRequests={[]}
            cohortId={1}
            studentId={3}
          />
        </MemoryRouter>,
      ),
    )

    const learningHeading = [...container.querySelectorAll('h2')].find((h) => h.textContent === 'Learning at a glance')!
    const learningSection = learningHeading.closest('section')!
    const mainGrid = learningSection.parentElement!
    const asideColumn = mainGrid.children[1] as HTMLElement

    expect(mainGrid.className).toContain('grid-cols-1')
    expect(learningSection.className).toContain('min-w-0')
    expect(asideColumn.className).toContain('min-w-0')

    const allModulesLink = [...container.querySelectorAll('a')].find((a) => a.textContent === 'All modules')!
    expect(allModulesLink.className).toContain('min-h-11')
    expect(allModulesLink.className).toContain('shrink-0')

    const activityHeading = [...container.querySelectorAll('h2')].find((h) => h.textContent === 'Connected activity')!
    const activitySection = activityHeading.closest('section')!
    expect(activitySection.className).toContain('min-w-0')
  })
})
