// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, expect, it, vi } from 'vitest'
import { withLessonReturn, type LessonReturn } from '../../lib/hafaStarterLinks'

const STARTER = 'https://code.shimizu-technology.com/?lang=python#project=z.FcxBCsIw&starter=csg-python-pilot%3Aorientation'
const AUTHORED = `${STARTER}&return=${encodeURIComponent(`${window.location.origin}/lessons/42?cohort_id=1`)}`
const state = vi.hoisted(() => ({ getLesson: vi.fn(), cohort: 2, staff: false }))
vi.mock('../../lib/api', () => ({ api: { getLesson: state.getLesson, getHelpRequests: vi.fn().mockResolvedValue({ data: { help_requests: [] } }) } }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 9, is_staff: state.staff } }) }))
vi.mock('../../contexts/CohortContext', () => ({ useCohortContext: () => ({ selectedCohortId: state.cohort, ready: true, selectedCohort: { id: state.cohort, features: { student_experience_v2: false } } }) }))
vi.mock('../../lib/useMediaQuery', () => ({ useMediaQuery: () => false }))
// The real renderers pass lessonReturn to withLessonReturn (MarkdownRenderer.test.tsx); here, what the page hands them.
vi.mock('../../components/shared/ContentBlockRenderer', () => ({
  ContentBlockRenderer: ({ block, lessonReturn }: { block: { id: number }; lessonReturn: LessonReturn }) => (
    <p>
      <a data-starter={block.id} href={withLessonReturn(STARTER, lessonReturn)}>Open starter</a>
      <a data-authored={block.id} href={withLessonReturn(AUTHORED, lessonReturn)}>Open authored starter</a>
    </p>
  ),
}))
vi.mock('../../components/shared/RubricPanel', () => ({ RubricPanel: () => null }))
vi.mock('../../components/student/ContextualHelp', () => ({ ContextualHelp: () => null }))
// The panel's own behavior is tested in StudyHelperPanel.test.tsx; here it would load the real panel.
vi.mock('../../components/student/StudyHelperPanelArea', () => ({ StudyHelperPanelArea: () => null }))
vi.mock('../../components/shared/LearningObjectivesPanel', () => ({ LearningObjectivesPanel: () => null }))
import { LessonView } from './LessonView'

afterEach(() => { state.getLesson.mockReset(); state.staff = false })

function lesson(fromCache = false) {
  return {
    fromCache,
    data: {
      lesson: {
        id: 42, cohort_id: 2, title: 'Loops', module_id: 1, lesson_type: 'exercise', objectives: [],
        content_blocks: [
          { id: 8, position: 0, block_type: 'exercise', study_helper_panel: 'available' },
          { id: 9, position: 1, block_type: 'exercise', study_helper_panel: 'unavailable' },
          { id: 10, position: 2, block_type: 'exercise' },
        ],
      },
    },
  }
}

async function renderLesson(response: ReturnType<typeof lesson>, entry = '/lessons/42?cohort_id=2') {
  state.getLesson.mockResolvedValue(response)
  const container = document.createElement('div'); document.body.appendChild(container)
  const root = createRoot(container)
  await act(async () => root.render(<MemoryRouter initialEntries={[entry]}><Routes><Route path="/lessons/:id" element={<LessonView />} /></Routes></MemoryRouter>))
  const params = (selector: string) => new URLSearchParams(new URL(container.querySelector(selector)!.getAttribute('href')!).hash.slice(1))
  return { params, unmount: () => { act(() => root.unmount()); container.remove() } }
}

it('flags only the block where the server says the helper is available now', async () => {
  const view = await renderLesson(lesson())
  try {
    expect(view.params('[data-starter="8"]').get('return')).toBe(`${window.location.origin}/lessons/42?cohort_id=2#block-8`)
    expect(view.params('[data-starter="8"]').get('helper')).toBe('1')
    expect(view.params('[data-starter="9"]').get('return')).toBe(`${window.location.origin}/lessons/42?cohort_id=2#block-9`)
    expect(view.params('[data-starter="9"]').has('helper')).toBe(false)
    expect(view.params('[data-starter="10"]').has('helper')).toBe(false)
  } finally { view.unmount() }
})

it("keeps an authored return's cohort for a learner in two cohorts", async () => {
  const view = await renderLesson(lesson())
  try {
    expect(view.params('[data-authored="8"]').get('return')).toBe(`${window.location.origin}/lessons/42?cohort_id=1#block-8`)
    expect(view.params('[data-authored="8"]').get('helper')).toBe('1')
    expect(view.params('[data-authored="9"]').get('return')).toBe(`${window.location.origin}/lessons/42?cohort_id=1#block-9`)
    expect(view.params('[data-authored="9"]').has('helper')).toBe(false)
  } finally { view.unmount() }
})

it('gives no flag on a saved copy of the lesson, which cannot say the helper is available', async () => {
  const view = await renderLesson(lesson(true))
  try {
    expect(view.params('[data-starter="8"]').get('return')).toBe(`${window.location.origin}/lessons/42?cohort_id=2#block-8`)
    expect(view.params('[data-starter="8"]').has('helper')).toBe(false)
    expect(view.params('[data-authored="8"]').has('helper')).toBe(false)
  } finally { view.unmount() }
})

it('gives staff no flag, even on a block marked available', async () => {
  state.staff = true
  const view = await renderLesson(lesson())
  try {
    expect(view.params('[data-starter="8"]').get('return')).toBe(`${window.location.origin}/lessons/42?cohort_id=2#block-8`)
    expect(view.params('[data-starter="8"]').has('helper')).toBe(false)
    expect(view.params('[data-authored="8"]').has('helper')).toBe(false)
  } finally { view.unmount() }
})

it('returns to the lesson path, not the address bar, so a trailing slash still gets the flag', async () => {
  const view = await renderLesson(lesson(), '/lessons/42/?cohort_id=2')
  try {
    expect(view.params('[data-starter="8"]').get('return')).toBe(`${window.location.origin}/lessons/42?cohort_id=2#block-8`)
    expect(view.params('[data-starter="8"]').get('helper')).toBe('1')
  } finally { view.unmount() }
})
