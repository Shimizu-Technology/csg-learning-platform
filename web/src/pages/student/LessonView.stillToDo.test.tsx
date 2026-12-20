// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { expect, it, vi } from 'vitest'

/**
 * Usability tour, Dec 5 item 5: a lesson with a reviewed exercise says what
 * is still left in it, near the top, for both lesson layouts.
 */
const state = vi.hoisted(() => ({ getLesson: vi.fn(), v2: true }))
vi.mock('../../lib/api', () => ({ api: { getLesson: state.getLesson, getHelpRequests: vi.fn().mockResolvedValue({ data: { help_requests: [] } }) } }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 9 } }) }))
vi.mock('../../contexts/CohortContext', () => ({ useCohortContext: () => ({ selectedCohortId: 2, ready: true, selectedCohort: { id: 2, features: { student_experience_v2: state.v2 } } }) }))
vi.mock('../../lib/useMediaQuery', () => ({ useMediaQuery: () => false }))
vi.mock('../../components/shared/ContentBlockRenderer', () => ({ ContentBlockRenderer: ({ block }: { block: { title: string } }) => <p>{block.title}</p> }))
vi.mock('../../components/shared/RubricPanel', () => ({ RubricPanel: () => null }))
vi.mock('../../components/student/ContextualHelp', () => ({ ContextualHelp: () => null }))
vi.mock('../../components/shared/LearningObjectivesPanel', () => ({ LearningObjectivesPanel: () => null }))
import { LessonView } from './LessonView'

const navigation = { number: 1, total: 18, next: { id: 43, title: 'QA Lab 1.1.2', module_id: 1 }, previous: null, next_module: false, next_redo: false, course_complete: false, counts: { completed_lessons: 0, total_lessons: 18 }, manual_block_ids: [] }
const blocks = [
  { id: 1, position: 0, block_type: 'text', title: 'Synthetic garden counter', completion_required: false, learner_state: 'complete' },
  { id: 2, position: 1, block_type: 'exercise', title: 'Count seedlings', completion_required: true, learner_state: 'complete', submission_type: 'text_submission', submissions: [{ id: 5, grade: 'A' }] },
  { id: 3, position: 2, block_type: 'exercise', title: 'Sort seedlings', completion_required: true, learner_state: 'not_started', submission_type: 'text_submission', submissions: [] },
]
const lesson = (extra: Record<string, unknown> = {}) => ({
  id: 42, cohort_id: 2, title: 'QA Lab 1.1.1', module_id: 1, lesson_type: 'exercise', objectives: [], content_blocks: blocks,
  learner_status: 'in_progress', capabilities: { read_only: false, can_submit: true }, learning_navigation: navigation,
  outline: { mode: 'program', modules: [] }, ...extra,
})

async function open(value: Record<string, unknown>, v2 = true) {
  state.v2 = v2
  state.getLesson.mockResolvedValue({ data: { lesson: value } })
  Element.prototype.scrollIntoView = vi.fn()
  const host = document.createElement('div'); document.body.appendChild(host)
  const root = createRoot(host)
  await act(async () => root.render(<MemoryRouter initialEntries={['/lessons/42?cohort_id=2']}><Routes><Route path="/lessons/:id" element={<LessonView />} /></Routes></MemoryRouter>))
  return { host, close: () => { act(() => root.unmount()); host.remove() } }
}

it.each([true, false])('lists the unfinished exercise above the blocks after another is reviewed (redesigned %s)', async (v2) => {
  // Both v2 and legacy API responses include server-computed learner_state on blocks.
  const page = await open(v2 ? lesson() : lesson({ learning_navigation: undefined }), v2)
  try {
    const panel = page.host.querySelector('[data-testid="lesson-still-to-do"]')!
    expect([...panel.querySelectorAll('li')].map((row) => row.textContent)).toEqual(['Exercise: Sort seedlings'])
    // Near the top: before the first block.
    expect(panel.compareDocumentPosition(page.host.querySelector('#block-1')!) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    await act(async () => [...panel.querySelectorAll('a')].find((link) => link.textContent === 'Go to next step')!.click())
    expect(document.activeElement?.id).toBe('block-3')
    expect(document.activeElement?.className).toContain('focus-visible:ring-2')
    expect(page.host.textContent).not.toContain('Lesson complete')
  } finally { page.close() }
})

it.each([true, false])('mounts and focuses the next required playlist video (redesigned %s)', async (v2) => {
  const page = await open(lesson({
    lesson_type: 'video',
    video_layout: 'playlist',
    learning_navigation: v2 ? navigation : undefined,
    content_blocks: [
      { id: 1, block_type: 'video', title: 'Plant the seeds', body: 'Part one', completion_required: true, learner_state: 'complete' },
      { id: 2, block_type: 'video', title: 'Water the seeds', body: 'Part two', completion_required: true, learner_state: 'not_started' },
    ],
  }), v2)
  try {
    const next = [...page.host.querySelectorAll<HTMLAnchorElement>('[data-testid="lesson-still-to-do"] a')]
      .find((link) => link.textContent === 'Go to next step')!
    const playlist = page.host.querySelector('[aria-label="Lesson video playlist"]')!
    const chooseFirst = playlist.querySelector('button')!
    expect(next.textContent).toBe('Go to next step')
    expect(page.host.querySelector('#block-1')).toBeTruthy()
    expect(page.host.querySelector('#block-2')).toBeNull()

    await act(async () => next.click())
    await vi.waitFor(() => expect(document.activeElement?.id).toBe('block-2'))
    expect(playlist.querySelector('[aria-current="true"]')?.textContent).toContain('Water the seeds')
    expect(Element.prototype.scrollIntoView).toHaveBeenCalled()

    await act(async () => chooseFirst.click())
    expect(page.host.querySelector('#block-2')).toBeNull()
    await act(async () => next.click())
    await vi.waitFor(() => expect(document.activeElement?.id).toBe('block-2'))
  } finally { page.close() }
})

it('says the lesson is done in Learn’s words once nothing is left, and drops the old footer message', async () => {
  const finished = blocks.map((block) => ({ ...block, learner_state: 'complete' }))
  const page = await open(lesson({ content_blocks: finished, learner_status: 'done' }))
  try {
    expect(page.host.querySelector('[data-testid="lesson-finished"]')?.textContent).toBe('Done. Nothing left to do in this lesson.')
    expect(page.host.querySelector('[data-testid="lesson-still-to-do"]')).toBeNull()
    expect(page.host.textContent).not.toContain('Lesson complete')
  } finally { page.close() }
})

it('leaves a Pass/Redo redo to the redo banner and lists it beside other unfinished work', async () => {
  const passRedo = (state3: string) => [
    blocks[0],
    { ...blocks[1], learner_state: 'redo_requested', submissions: [{ id: 5, grade: 'R' }], grading_scale: 'pass_redo' },
    { ...blocks[2], learner_state: state3 },
  ]
  const onlyRedo = await open(lesson({ content_blocks: passRedo('submitted'), learner_status: 'redo' }))
  try {
    expect(onlyRedo.host.textContent).toContain('Redo requested')
    expect(onlyRedo.host.querySelector('[data-testid="lesson-still-to-do"]')).toBeNull()
  } finally { onlyRedo.close() }
  const both = await open(lesson({ content_blocks: passRedo('not_started'), learner_status: 'redo' }))
  try {
    expect([...both.host.querySelectorAll('[data-testid="lesson-still-to-do"] li')].map((row) => row.textContent))
      .toEqual(['Exercise: Count seedlingsRedo requested', 'Exercise: Sort seedlings'])
  } finally { both.close() }
})

it('lists nothing to do in a read-only lesson', async () => {
  const page = await open(lesson({ capabilities: { read_only: true, can_submit: false } }))
  try {
    expect(page.host.querySelector('[data-testid="lesson-still-to-do"]')).toBeNull()
  } finally { page.close() }
})

it.each([true, false])('shows unfinished reading and video after submissions close and omits closed exercises (redesigned %s)', async (v2) => {
  const closedBlocks = [
    { id: 10, position: 0, block_type: 'video', title: 'Watch walkthrough', body: 'Part 1', completion_required: true, learner_state: 'not_started' },
    { id: 11, position: 1, block_type: 'text', title: 'Key notes', body: 'Read this', completion_required: true, learner_state: 'in_progress' },
    { id: 12, position: 2, block_type: 'exercise', title: 'Closed exercise', completion_required: true, learner_state: 'not_started', submission_type: 'text_submission', submissions: [] },
  ]
  const page = await open(lesson({
    learning_navigation: v2 ? navigation : undefined,
    content_blocks: closedBlocks,
    learner_status: 'closed',
    submission_window: { week_number: 2, submissions_closed: true, submissions_close_at: '2026-12-01T00:00:00Z' },
  }), v2)
  try {
    const panel = page.host.querySelector('[data-testid="lesson-still-to-do"]')!
    expect(panel).not.toBeNull()
    expect([...panel.querySelectorAll('li a')].map((row) => row.textContent)).toEqual(['Video: Watch walkthrough', 'Reading: Key notesIn progress'])
    expect(panel.textContent).toContain('Submissions are closed for this week')
    expect(panel.textContent).not.toContain('Closed exercise')
    await act(async () => [...panel.querySelectorAll('a')].find((link) => link.textContent === 'Go to next step')!.click())
    expect(document.activeElement?.id).toBe('block-10')
  } finally { page.close() }
})

it('shows the finished message in a closed week when everything is done', async () => {
  const finished = blocks.map((block) => ({ ...block, learner_state: 'complete' }))
  const page = await open(lesson({
    content_blocks: finished,
    learner_status: 'done',
    submission_window: { week_number: 2, submissions_closed: true, submissions_close_at: '2026-12-01T00:00:00Z' },
  }))
  try {
    expect(page.host.querySelector('[data-testid="lesson-finished"]')?.textContent).toBe('Done. Nothing left to do in this lesson.')
    expect(page.host.querySelector('[data-testid="lesson-still-to-do"]')).toBeNull()
  } finally { page.close() }
})

it('hides Still to do in a closed week when only exercises remain unfinished', async () => {
  const page = await open(lesson({
    learner_status: 'closed',
    submission_window: { week_number: 2, submissions_closed: true, submissions_close_at: '2026-12-01T00:00:00Z' },
  }))
  try {
    expect(page.host.querySelector('[data-testid="lesson-still-to-do"]')).toBeNull()
  } finally { page.close() }
})

it('only says the instructor will re-check work the course review covers', async () => {
  const redo = (included: boolean) => [{ ...blocks[1], submission_type: 'manual_complete', learner_state: 'redo_requested', course_review_included: included, submissions: [{ id: 5, grade: 'R' }] }]
  const offer = { review_offer: 'project', instructor_response_target: 'within 5 Guam business days', learner_status: 'redo' }
  const uncovered = await open(lesson({ ...offer, content_blocks: redo(false) }), false)
  try {
    expect(uncovered.host.textContent).toContain('Read the feedback and update your work.')
    expect(uncovered.host.textContent).not.toContain('your instructor will re-check')
  } finally { uncovered.close() }

  const covered = await open(lesson({ ...offer, content_blocks: redo(true) }), false)
  try {
    expect(covered.host.textContent).toContain('your instructor will re-check')
  } finally { covered.close() }
})
