// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, expect, it, vi } from 'vitest'
import { LessonView } from './LessonView'
import { ContentBlockRenderer } from '../../components/shared/ContentBlockRenderer'
import { StudentExperienceProvider } from '../../lib/studentExperience'
import type { RecordRelated } from '../../lib/recordRelated'
import { renderToStaticMarkup } from 'react-dom/server'

const relatedFixture = vi.hoisted(() => ({
  related: undefined as RecordRelated | undefined,
  submissionWindow: undefined as { submissions_close_at: string; submissions_closed: boolean; week_number: number } | undefined,
}))

vi.mock('../../lib/api', () => ({
  api: {
    getLesson: async () => ({
      data: {
        lesson: {
          id: 42,
          cohort_id: 1,
          module_id: 2,
          title: 'Loops',
          lesson_type: 'exercise',
          required: true,
          learner_status: 'awaiting_review',
          content_blocks: [{ id: 8, block_type: 'exercise', position: 0 }],
          objectives: [],
          capabilities: { read_only: false, can_submit: true, features: { student_experience_v2: false } },
          next_lesson: { id: 43, title: 'Functions' },
          submission_window: relatedFixture.submissionWindow,
        },
      },
    }),
    getHelpRequests: async () => ({ data: { help_requests: [] } }),
  },
}))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 3 }, enrollments: [] }) }))
vi.mock('../../contexts/CohortContext', () => ({ useCohortContext: () => ({ selectedCohortId: 1, cohorts: [] }) }))
vi.mock('../../lib/recordRelated', async () => {
  const actual = await vi.importActual<typeof import('../../lib/recordRelated')>('../../lib/recordRelated')
  return {
    ...actual,
    useRecordRelated: () => ({ related: relatedFixture.related, loading: false, error: null, retry: vi.fn() }),
  }
})
vi.mock('../../components/shared/RubricPanel', () => ({ RubricPanel: () => null }))
vi.mock('../../components/student/ContextualHelp', () => ({ ContextualHelp: () => <button>Ask for help</button> }))
vi.mock('../../components/shared/CodeEditor', () => ({
  CodeEditor: ({ value }: { value: string }) => <textarea defaultValue={value} />,
  detectLanguage: () => 'python',
}))
vi.mock('../../components/shared/MarkdownRenderer', () => ({ MarkdownRenderer: () => null }))
vi.mock('../../components/shared/FeedbackBody', () => ({ FeedbackBody: () => null }))
vi.mock('../../lib/useMediaQuery', () => ({ useMediaQuery: () => false }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn(), error: vi.fn() }) }))

afterEach(() => {
  relatedFixture.related = undefined
  relatedFixture.submissionWindow = undefined
})

// Snapshots recorded by temporarily running the unmodified files at 5fa85024.
// Only React's process-global useId suffix is normalized; all other HTML bytes match.
it('keeps the running-program Off lesson markup byte-identical to main 5fa85024', async () => {
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () =>
      root.render(
        <StudentExperienceProvider v2={false}>
          <MemoryRouter initialEntries={['/lessons/42?cohort_id=1']}>
            <Routes>
              <Route path="/lessons/:id" element={<LessonView />} />
            </Routes>
          </MemoryRouter>
        </StudentExperienceProvider>
      )
    )
    expect(host.innerHTML.replace(/_r_[a-z0-9]+_/g, '_react_id_')).toMatchSnapshot()
  } finally {
    await act(async () => root.unmount())
  }
})
it('keeps the Guam closed deadline banner and submission lock text byte-identical to main', async () => {
  relatedFixture.submissionWindow = { submissions_close_at: '2026-11-19T07:00:00Z', submissions_closed: true, week_number: 1 }
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () => root.render(
      <StudentExperienceProvider v2={false}>
        <MemoryRouter initialEntries={['/lessons/42?cohort_id=1']}>
          <Routes><Route path="/lessons/:id" element={<LessonView />} /></Routes>
        </MemoryRouter>
      </StudentExperienceProvider>
    ))
    const paragraphs = [...host.querySelectorAll('p')].map(paragraph => paragraph.innerHTML)
    expect(paragraphs).toContain('Submissions closed Nov 19, 2026, 5:00 PM ChST. You can still review videos, readings, and feedback, but new work cannot be submitted.')
    expect(paragraphs).toContain('Closed Nov 19, 2026, 5:00 PM ChST. Existing submissions and feedback remain visible, but new submissions and redo resubmissions are disabled.')
  } finally {
    await act(async () => root.unmount())
  }
})

it('keeps Off submission and both manual controls byte-identical to main 5fa85024', () => {
  const base = {
    id: 8,
    block_type: 'exercise',
    position: 0,
    title: 'Practice',
    body: null,
    video_url: null,
    filename: null,
    metadata: {},
  }
  for (const submission_type of ['manual_complete', 'text_submission']) {
    const block = {
      ...base,
      submission_type,
      submissions: [
        {
          id: 1,
          text: 'very_long_python_identifier = "answer"',
          grade: null,
          feedback: null,
          graded_at: null,
          num_submissions: 1,
          created_at: '2026-11-17T00:00:00Z',
        },
      ],
    }
    expect(
      renderToStaticMarkup(
        <StudentExperienceProvider v2={false}>
          <ContentBlockRenderer cohortId={1} block={block} />
        </StudentExperienceProvider>
      ).replace(/_r_[a-z0-9]+_/g, '_react_id_')
    ).toMatchSnapshot(submission_type)
  }
})

it('keeps a populated Off lesson Related panel (including a long module title) byte-identical to main', async () => {
  const longModule = 'Week 1 - Foundations and Interactive Prework Exercises'
  relatedFixture.related = {
    type: 'lesson',
    id: 42,
    view: 'learner',
    context: {
      cohort: { id: 1, name: 'Cohort 3' },
      module: { id: 2, name: longModule },
      lesson: { id: 42, title: 'Loops' },
    },
    items: [
      { key: 'your_work', count: 1, value: 'redo_requested', content_block_id: 8, work_count: 1 },
      { key: 'module_grid', count: null, value: longModule, cohort_id: 1, module_id: 2 },
      { key: 'help', count: 1, open_count: 0, value: null },
      { key: 'recordings', count: 4, value: null, cohort_id: 1 },
    ],
  }
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () =>
      root.render(
        <StudentExperienceProvider v2={false}>
          <MemoryRouter initialEntries={['/lessons/42?cohort_id=1']}>
            <Routes>
              <Route path="/lessons/:id" element={<LessonView />} />
            </Routes>
          </MemoryRouter>
        </StudentExperienceProvider>
      )
    )
    const aside = host.querySelector('aside[data-related-panel]')!
    expect(aside).toBeTruthy()
    // Populated Your work row: exact main Trailing classes and no title attribute on the value span.
    const yourWorkRow = aside.querySelector('[data-related-row="your_work"]')!
    const yourWorkTrailing = yourWorkRow.querySelector<HTMLSpanElement>('a > span.ml-auto')!
    expect(yourWorkTrailing.className).toBe('ml-auto inline-flex shrink-0 items-center gap-1.5 text-xs font-semibold tabular-nums text-ink-muted')
    const yourWorkValue = yourWorkTrailing.querySelector<HTMLSpanElement>('span')!
    expect(yourWorkValue.textContent).toBe('Redo requested')
    expect(yourWorkValue.className).toBe('text-warning-ink')
    expect(yourWorkValue.hasAttribute('title')).toBe(false)
    const yourWorkChevron = yourWorkTrailing.querySelector('svg')!
    expect(yourWorkChevron.getAttribute('class')).toBe('lucide lucide-chevron-right h-4 w-4 text-ink-muted')

    // Long module title row: exact main Trailing classes, no truncation or title attribute when Off.
    const moduleRow = aside.querySelector('[data-related-row="module_grid:module"]')!
    const moduleTrailing = moduleRow.querySelector<HTMLSpanElement>('a > span.ml-auto')!
    expect(moduleTrailing.className).toBe('ml-auto inline-flex shrink-0 items-center gap-1.5 text-xs font-semibold tabular-nums text-ink-muted')
    const moduleValue = moduleTrailing.querySelector<HTMLSpanElement>('span')!
    expect(moduleValue.textContent).toBe(longModule)
    expect(moduleValue.className).toBe('')
    expect(moduleValue.hasAttribute('title')).toBe(false)

    // Count badge row: exact main count badge classes without shrink-0.
    const recordingsCount = aside.querySelector<HTMLSpanElement>('[data-related-row="recordings"] [data-related-count]')!
    expect(recordingsCount.className).toBe('inline-flex min-w-6 justify-center rounded-full border px-1.5 py-0.5 border-line bg-surface-sunken text-ink-secondary')
  } finally {
    await act(async () => root.unmount())
  }
})
