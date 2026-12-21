// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api } from '../../lib/api'
import { resetMaintenanceStateForTests, setMaintenanceState } from '../../lib/maintenance'
import { withLeaveGuard } from '../../test/TestRouter'
import type { LessonBlockEditorResponse, LessonUsage } from '../../types/api'
import { LessonEditor } from './LessonEditor'

const session = vi.hoisted(() => ({ user: { id: 1, role: 'admin', is_staff: true, is_admin: true } as { id: number; role: string; is_staff: boolean; is_admin: boolean; maintenance_exempt?: boolean } }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => session }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn(), error: vi.fn() }) }))
vi.mock('../../contexts/UploadContext', () => ({ useUpload: () => ({ uploads: [], completeDeferredUpload: vi.fn() }) }))
vi.mock('../../components/shared/CodeEditor', () => ({
  CodeEditor: ({ value, onChange }: { value: string; onChange: (value: string) => void }) => <textarea aria-label="Solution code" value={value} onChange={(event) => onChange(event.target.value)} />,
  detectLanguage: () => 'javascript',
}))
vi.mock('../../components/admin/VideoUploadField', () => ({
  VideoUploadField: ({ videoUrl, onVideoUrlChange }: { videoUrl: string; onVideoUrlChange: (url: string) => void }) => <input aria-label="Video link" value={videoUrl} onChange={(event) => onVideoUrlChange(event.target.value)} />,
}))
vi.mock('../../components/admin/AdminVideoPreview', () => ({ AdminVideoPreview: () => null }))
vi.mock('../../components/shared/ContentBlockRenderer', () => ({
  ContentBlockRenderer: ({ block, isStaff }: { block: { block_type: string; title: string | null; body: string | null }; isStaff?: boolean }) => <div data-preview-block={block.block_type} data-staff-preview={isStaff}>{block.title} {block.body}</div>,
}))
vi.mock('../../components/shared/LazyMarkdownEditor', async () => {
  const { MarkdownEditor } = await import('../../components/shared/MarkdownEditor/MarkdownEditor')
  return { LazyMarkdownEditor: MarkdownEditor }
})

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const base = {
  title: null, body: null, video_url: null, filename: null, submission_type: null, effective_submission_type: null, submission_type_explicit: null,
  submission_config: {}, metadata: {}, s3_video_key: null, objective_ids: [], rubric: null, knowledge_check: null, has_s3_video: false, completion_required: false, solution: null,
}
const blocks = [
  { ...base, id: 1, block_type: 'text', position: 0, body: '## Why decisions matter' },
  { ...base, id: 2, block_type: 'video', position: 1, title: 'Walkthrough', video_url: 'https://example.invalid/walkthrough' },
  { ...base, id: 3, block_type: 'exercise', position: 2, title: 'Ticket prices', body: 'Write `ticketPrice(age)`.', filename: 'tickets.js', submission_type_explicit: 'text_submission' },
  { ...base, id: 4, block_type: 'code_challenge', position: 3, title: 'Seniors', body: 'Handle 65 and over.' },
  { ...base, id: 5, block_type: 'checkpoint', position: 4, title: 'Quick check', knowledge_check: { id: 8, prompt: 'What does else run?', options: ['Every other case', 'Nothing'], objective_code: null, attempt_count: 0, latest_attempt: null, correct_option: 0, explanation: 'else catches the rest.', learning_objective_id: null } },
  { ...base, id: 6, block_type: 'recording', position: 5, title: 'Class recording', video_url: 'https://example.invalid/class' },
]

const adminAccess: LessonBlockEditorResponse['access'] = { can_edit: true, reason: 'admin', message: null, grants: [], shared_with: [], shared_with_others_count: 0, copy_cohorts: [], copy_of: null }
const leonGrant = { cohort: { id: 4, name: 'Cohort 3' }, granted_by: { id: 9, full_name: 'Leon Tester' }, granted_at: '2026-11-14T02:00:00Z' }
let access: LessonBlockEditorResponse['access'] = adminAccess

function response(overrides: Partial<LessonBlockEditorResponse['lesson']> = {}): LessonBlockEditorResponse {
  return {
    access,
    completion_impact: { completed_learners: 0, cohorts: [] },
    lesson: {
      id: 2, curriculum_id: 1, module_id: 3, title: 'Make decisions', lesson_type: 'exercise', position: 0, release_day: 0, required: true,
      requires_submission: true, submission_type: 'text_submission', content_blocks_count: blocks.length, archived_at: null,
      updated_at: '2026-11-16T00:00:00.000000Z', objectives: [], content_blocks: blocks, prev_lesson: null, next_lesson: null, ...overrides,
    } as LessonBlockEditorResponse['lesson'],
    block_activity: blocks.map((block) => ({ content_block_id: block.id, submissions: block.id === 3 ? 5 : 0, progress: block.id === 3 ? 5 : 0, watched: 0, check_attempts: 0 })),
    context: {
      curriculum: { id: 1, name: 'Synthetic Web Lab' },
      module: { id: 3, name: 'JavaScript basics', release_days: [{ release_day: 0, week: 1, day_name: 'Monday' }, { release_day: 1, week: 1, day_name: 'Tuesday' }, { release_day: 7, week: 2, day_name: 'Monday' }] },
      used_in: [{ id: 4, name: 'Cohort 3', status: 'active', start_date: '2026-11-10' }],
      other_cohorts_count: 0, submissions_count: 5, waiting_count: 2, open_help_count: 1,
    },
  }
}

let root: Root
let container: HTMLDivElement
let router: ReturnType<typeof createMemoryRouter>
let save: ReturnType<typeof vi.fn>

beforeEach(() => {
  access = adminAccess
  session.user = { id: 1, role: 'admin', is_staff: true, is_admin: true }
  window.localStorage.clear()
  document.execCommand = vi.fn(() => false)
  Element.prototype.scrollIntoView = vi.fn()
  Range.prototype.getClientRects = (() => []) as unknown as Range['getClientRects']
  Range.prototype.getBoundingClientRect = (() => ({ top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0, x: 0, y: 0, toJSON: () => ({}) })) as Range['getBoundingClientRect']
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
  vi.spyOn(api, 'getLessonBlockEditor').mockImplementation(async () => ({ data: response(), error: null }))
  vi.spyOn(api, 'getLearningObjectives').mockResolvedValue({ data: { learning_objectives: [] }, error: null })
  vi.spyOn(api, 'getRubrics').mockResolvedValue({ data: { rubrics: [] }, error: null })
  vi.spyOn(api, 'getRecordUsage').mockResolvedValue({ data: { usage: lessonUsage() }, error: null, status: 200 })
  save = vi.fn(async (_id: number, lesson: { title?: string }) => ({ data: response({ title: lesson.title, updated_at: '2026-11-16T00:00:05.000000Z' }), error: null }))
  vi.spyOn(api, 'saveLessonBlockEditor').mockImplementation(save as never)
})

afterEach(async () => {
  resetMaintenanceStateForTests()
  await act(async () => root.unmount())
  document.querySelectorAll('[data-state="closing"]').forEach((ghost) => ghost.dispatchEvent(new Event('animationend', { bubbles: true })))
  container.remove()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

const settle = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })

/** Opened from Content by default, as the Content studio links do (router state names the origin). */
const fromContent = { returnTo: '/admin/content', returnLabel: 'Content' }

function lessonUsage(): LessonUsage {
  return {
    type: 'lesson', id: 2, title: 'Make decisions', lesson_type: 'lesson', required: true, archived: false, release_day: 0, week: 1, day_name: 'Monday',
    curriculum: { id: 1, name: 'Synthetic Web Lab' }, module: { id: 3, name: 'JavaScript basics' }, can_edit: true, blocks: [], objectives: [],
    cohorts: [{ id: 4, name: 'Cohort 3', status: 'active', course_delivery: 'program', start_date: '2026-11-10', end_date: null, on_sale: false, assigned: true, release_date: '2026-11-10', submissions: 5, waiting: 2, open_help: 1 }],
    other_cohorts_count: 0, help_requests: [], activity: { count: 0, recent: [] }, totals: { submissions: 5, waiting: 2, open_help: 1 },
  }
}

async function mount(path = '/admin/lessons/2/edit', state: unknown = fromContent) {
  router = createMemoryRouter(withLeaveGuard([
    { path: '/admin/lessons/:id/edit', element: <LessonEditor /> },
    { path: '/admin/lessons/:id', element: <p>Lesson page</p> },
    { path: '/admin/content', element: <p>Content library</p> },
  ]), { initialEntries: [{ pathname: path.split('?')[0], search: path.includes('?') ? `?${path.split('?')[1]}` : '', state }] })
  await act(async () => root.render(<RouterProvider router={router} />))
  await settle()
  await settle()
}

const cards = () => Array.from(container.querySelectorAll<HTMLElement>('article[data-block-key]'))
const cardLabels = () => cards().map((card) => card.getAttribute('aria-label'))
const button = (label: string, scope: ParentNode = document) => Array.from(scope.querySelectorAll<HTMLButtonElement>('button')).find((item) => item.getAttribute('aria-label') === label || item.textContent?.trim() === label)
const click = async (element: HTMLElement | undefined | null) => {
  expect(element).toBeTruthy()
  await act(async () => element!.click())
  await settle()
}
const type = async (input: HTMLInputElement | HTMLTextAreaElement, value: string) => {
  const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(input), 'value')!.set!
  await act(async () => {
    setter.call(input, value)
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
}
const sentLesson = () => save.mock.calls.at(-1)![1] as { blocks: Array<{ id?: number; client_id?: string; block_type: string; title: string | null }>; removed_block_ids: number[]; title: string; release_day: number }

describe('block lesson editor', () => {
  it('hides submission settings on text video and recording blocks', async () => {
    await mount()
    const aside = container.querySelector('aside[aria-label="Settings"]')!
    for (const index of [0, 1, 5]) {
      await act(async () => cards()[index].dispatchEvent(new Event('pointerdown', { bubbles: true })))
      await settle()
      expect(aside.textContent).not.toContain('Submission type')
    }
  })

  it('adds an unsaved companion exercise immediately after an instructional audit block', async () => {
    await mount('/admin/lessons/2/edit?block=1&add_companion=1')
    expect(cardLabels().slice(0, 3)).toEqual(['Text block, 1 of 7', 'Exercise block, 2 of 7', 'Video block, 3 of 7'])
    expect(cards()[1].getAttribute('aria-current')).toBe('true')
    expect(cards()[0].getAttribute('aria-label')).toBe('Text block, 1 of 7')
    expect(save).not.toHaveBeenCalled()
  })

  it('shows a suggestion only on its original audit block and consumes it after saving', async () => {
    await mount('/admin/lessons/2/edit?block=3&suggest_submission=text_submission')
    expect(container.textContent).toContain('Suggested submission:')
    await act(async () => cards()[0].dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await settle()
    expect(container.textContent).not.toContain('Suggested submission:')
    await act(async () => cards()[2].dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await settle()
    expect(container.textContent).toContain('Suggested submission:')
    await type(cards()[2].querySelector('input')!, 'Updated exercise')
    await click(button('Save'))
    expect(container.textContent).not.toContain('Suggested submission:')
  })

  it('warns before a companion save and cancel keeps the draft unsaved', async () => {
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({ data: { ...response(), completion_impact: { completed_learners: 2, cohorts: [{ id: 4, name: 'Cohort 3', completed_learners: 2 }] } }, error: null }))
    await mount('/admin/lessons/2/edit?block=1&add_companion=1')
    await click(button('Save'))
    const dialog = document.querySelector<HTMLElement>('[role="dialog"]')!
    expect(dialog.textContent).toContain('2 learners finished this lesson')
    expect(dialog.textContent).toContain('Cohort 3')
    expect(save).not.toHaveBeenCalled()
    await click(button('Keep editing', dialog))
    expect(cards()).toHaveLength(7)
    expect(button('Save')!.disabled).toBe(false)
    expect(save).not.toHaveBeenCalled()
    await click(button('Save'))
    await click(button('Add work and reopen'))
    expect(save).toHaveBeenCalledTimes(1)
    expect(save.mock.calls[0][1].confirm_reopen_completed_count).toBe(2)
  })

  it('also warns for manually duplicated work on a completed lesson', async () => {
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({ data: { ...response(), completion_impact: { completed_learners: 1, cohorts: [] } }, error: null }))
    await mount()
    await click(button('Duplicate exercise block'))
    await click(button('Save'))
    expect(document.querySelector('[role="dialog"]')?.textContent).toContain('1 learner finished this lesson')
    expect(save).not.toHaveBeenCalled()
  })

  it('shows other cohorts only as an aggregate and confirms with the total', async () => {
    vi.mocked(api.getLessonBlockEditor).mockResolvedValue({ data: { ...response(), completion_impact: { completed_learners: 3, cohorts: [{ id: 4, name: 'My cohort', completed_learners: 1 }], other_cohorts_completed_learners: 2 } }, error: null })
    await mount('/admin/lessons/2/edit?block=1&add_companion=1')
    await click(button('Save'))
    const dialog = document.querySelector<HTMLElement>('[role="dialog"]')!
    expect(dialog.textContent).toContain('3 learners finished this lesson')
    expect(dialog.textContent).toContain('My cohort: 1 learner')
    expect(dialog.textContent).toContain('Other cohorts: 2 learners')
    expect(dialog.querySelectorAll('a')).toHaveLength(1)
    await click(button('Add work and reopen', dialog))
    expect(save).toHaveBeenCalledTimes(1)
    expect(save.mock.calls[0][1].confirm_reopen_completed_count).toBe(3)
  })

  it('does not ask to reopen when nobody completed the lesson', async () => {
    await mount('/admin/lessons/2/edit?block=1&add_companion=1')
    await click(button('Save'))
    expect(save).toHaveBeenCalledTimes(1)
    expect(document.body.textContent).not.toContain('Reopen finished lessons?')
  })

  it('uses a newer server count when completion changes after the editor loads', async () => {
    save.mockResolvedValueOnce({ data: null, error: 'Reopen', errorCode: 'confirm_reopen_completed', errorCompletionImpact: { completed_learners: 3, cohorts: [] } }).mockResolvedValue({ data: response(), error: null })
    await mount('/admin/lessons/2/edit?block=1&add_companion=1')
    await click(button('Save'))
    expect(document.querySelector('[role="dialog"]')?.textContent).toContain('3 learners finished this lesson')
    await click(button('Add work and reopen'))
    expect(save.mock.calls[1][1].confirm_reopen_completed_count).toBe(3)
  })

  it('does not guess zero completed learners when an older API omits the impact', async () => {
    const data: Partial<LessonBlockEditorResponse> = response()
    delete data.completion_impact
    vi.mocked(api.getLessonBlockEditor).mockResolvedValue({ data: data as LessonBlockEditorResponse, error: null })
    await mount('/admin/lessons/2/edit?block=1&add_companion=1')
    await click(button('Save'))
    expect(save).not.toHaveBeenCalled()
    expect(container.textContent).toContain('completion impact is unavailable')
  })

  it('requires a fresh decision when another learner finishes after the first warning', async () => {
    vi.mocked(api.getLessonBlockEditor).mockResolvedValue({ data: { ...response(), completion_impact: { completed_learners: 1, cohorts: [] } }, error: null })
    save.mockResolvedValueOnce({ data: null, error: 'Count changed', errorCode: 'confirm_reopen_completed', errorCompletionImpact: { completed_learners: 2, cohorts: [] } }).mockResolvedValue({ data: response(), error: null })
    await mount('/admin/lessons/2/edit?block=1&add_companion=1')
    await click(button('Save'))
    await click(button('Add work and reopen'))
    expect(document.querySelector('[role="dialog"]')?.textContent).toContain('2 learners finished this lesson')
    await click(button('Add work and reopen'))
    expect(save.mock.calls.map((call) => call[1].confirm_reopen_completed_count)).toEqual([1, 2])
  })

  it('shows every block in order as an editable card with the two-mode editor on formatted text', async () => {
    await mount()
    expect(cardLabels()).toEqual([
      'Text block, 1 of 6', 'Video block, 2 of 6', 'Exercise block, 3 of 6', 'Code challenge block, 4 of 6', 'Checkpoint block, 5 of 6', 'Recording block, 6 of 6',
    ])
    expect(container.querySelector('h1')?.textContent).toBe('Make decisions')
    expect(container.textContent).toContain('Synthetic Web Lab')
    expect(container.textContent).toContain('Week 1, Mon')
    // Text, exercise, code challenge and checkpoint instructions all use Rich | Markdown.
    expect(container.querySelectorAll('[role="group"][aria-label="Editor mode"]').length).toBe(4)
    expect(Array.from(container.querySelectorAll('[role="group"][aria-label="Editor mode"]'))[0].textContent).toMatch(/Rich.*Markdown/)
    expect(cards()[2].querySelector<HTMLInputElement>('input')!.value).toBe('Ticket prices')
    expect(cards()[4].querySelector<HTMLTextAreaElement>('textarea')!.value).toBe('What does else run?')
    expect(container.textContent).toContain('Saved')
  })

  it('adds a block between, reorders with the keyboard, duplicates and deletes, then saves the whole lesson in order', async () => {
    await mount()
    await click(button('Add block after block 1'))
    await click(Array.from(document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find((item) => item.textContent === 'Checkpoint'))
    expect(cardLabels()[1]).toBe('Checkpoint block, 2 of 7')

    const handle = button('Move Text block, 1 of 7')!
    await act(async () => handle.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true })))
    await settle()
    expect(cardLabels().slice(0, 2)).toEqual(['Checkpoint block, 1 of 7', 'Text block, 2 of 7'])
    expect(container.querySelector('[aria-live="polite"]')!.textContent).toBe('Moved text block to position 2 of 7.')

    await click(button('Duplicate code challenge block'))
    expect(cardLabels()[5]).toBe('Code challenge block, 6 of 8')

    // The exercise has submissions, so it can't be deleted.
    expect(button('Exercise block has learner work and can\'t be deleted')!.disabled).toBe(true)
    await click(button('Delete video block'))
    await click(button('Delete block'))
    expect(cardLabels()).toHaveLength(7)

    await click(button('Save'))
    const lesson = sentLesson()
    expect(lesson.blocks.map((block) => block.id ?? block.block_type)).toEqual(['checkpoint', 1, 3, 4, 'code_challenge', 5, 6])
    expect(lesson.blocks[4]).toMatchObject({ title: 'Seniors', client_id: expect.stringMatching(/^new-/) })
    expect(lesson.removed_block_ids).toEqual([2])
  })

  it('edits an exercise solution in a dialog, outside the movable card', async () => {
    await mount()
    expect(cards()[2].querySelector('textarea[aria-label="Solution code"]')).toBeNull()
    await click(button('Add solution', cards()[2]))
    const dialog = Array.from(document.querySelectorAll('[role="dialog"]')).find((item) => item.textContent?.includes('Solution for Ticket prices'))!
    await type(dialog.querySelector<HTMLTextAreaElement>('textarea[aria-label="Solution code"]')!, 'const ticketPrice = (age) => age < 12 ? 5 : 10')
    await click(button('Done', dialog))
    expect(cards()[2].textContent).toContain('Solution (staff only)· 1 line')
    await click(button('Save'))
    expect((sentLesson().blocks[2] as { solution?: string }).solution).toBe('const ticketPrice = (age) => age < 12 ? 5 : 10')
  })

  it('saves only when asked, with the Save button or the keyboard, and shows the save state', async () => {
    await mount()
    expect(button('Save')!.disabled).toBe(true)
    await type(cards()[2].querySelector('input')!, 'Ticket prices for a cinema')
    expect(container.textContent).toContain('Unsaved changes')
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 1700)) })
    await settle()
    expect(save).not.toHaveBeenCalled()

    await click(button('Save'))
    expect(save).toHaveBeenCalledTimes(1)
    expect(sentLesson().blocks[2].title).toBe('Ticket prices for a cinema')
    expect(container.textContent).toMatch(/Saved · \d+s ago/)
    expect(button('Save')!.disabled).toBe(true)

    await type(cards()[2].querySelector('input')!, 'Ticket prices again')
    await act(async () => { window.dispatchEvent(new KeyboardEvent('keydown', { key: 's', ctrlKey: true, bubbles: true })) })
    await settle()
    expect(save).toHaveBeenCalledTimes(2)
    expect(sentLesson().blocks[2].title).toBe('Ticket prices again')
  })

  it('runs one save at a time and builds each payload from the newest edits and version', async () => {
    const pending: Array<() => void> = []
    save.mockImplementation(async (_id: number, lesson: { title?: string; blocks: unknown[] }) => {
      await new Promise<void>((resolve) => pending.push(resolve))
      return { data: response({ title: lesson.title, updated_at: `2026-11-16T00:00:0${save.mock.calls.length}.000000Z` }), error: null }
    })
    await mount()
    await type(cards()[2].querySelector('input')!, 'First')
    await click(button('Save'))
    await type(cards()[2].querySelector('input')!, 'Second')
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 's', metaKey: true, bubbles: true }))
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 's', metaKey: true, bubbles: true }))
    })
    await settle()
    expect(save).toHaveBeenCalledTimes(1)
    expect(container.textContent).toContain('Saving…')

    await act(async () => pending.shift()!())
    await settle()
    expect(save).toHaveBeenCalledTimes(2)
    const second = save.mock.calls[1][1] as { blocks: Array<{ title: string | null }>; base_updated_at: string }
    expect(second.blocks[2].title).toBe('Second')
    expect(second.base_updated_at).toBe('2026-11-16T00:00:01.000000Z')

    await act(async () => pending.shift()!())
    await settle()
    expect(save).toHaveBeenCalledTimes(2)
    expect(container.textContent).toMatch(/Saved · \d+s ago/)
  })

  it('queues removal of a new block deleted while its first save was in flight', async () => {
    let release: () => void = () => {}
    save.mockImplementationOnce(async () => {
      await new Promise<void>((resolve) => { release = resolve })
      const created = { ...base, id: 7, block_type: 'checkpoint', position: 6, title: 'Draft note' }
      return { data: response({ content_blocks: [...blocks, created], content_blocks_count: 7, updated_at: '2026-11-16T00:00:01.000000Z' }), error: null }
    })
    await mount()
    await click(button('Add block at the end'))
    await click(Array.from(document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find((item) => item.textContent === 'Checkpoint'))
    await type(cards()[6].querySelector('input')!, 'Draft note')
    await click(button('Save'))
    expect(sentLesson().blocks[6]).toMatchObject({ client_id: expect.stringMatching(/^new-/), title: 'Draft note' })

    await click(button('Delete checkpoint block', cards()[6]))
    await click(button('Delete block'))
    expect(cards()).toHaveLength(6)
    await act(async () => release())
    await settle()

    expect(container.textContent).toContain('Unsaved changes')
    await click(button('Save'))
    expect(save).toHaveBeenCalledTimes(2)
    expect(sentLesson().removed_block_ids).toEqual([7])
    expect(sentLesson().blocks.map((block) => block.id)).toEqual([1, 2, 3, 4, 5, 6])
  })

  it('keeps a course review mark moved while a lesson save was in flight', async () => {
    const reviewBlocks = blocks.map((block) => (block.id === 3 ? { ...block, course_review_work: true } : block))
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({ data: response({ content_blocks: reviewBlocks }), error: null }))
    let release: () => void = () => {}
    save.mockImplementationOnce(async () => {
      await new Promise<void>((resolve) => { release = resolve })
      return { data: response({ content_blocks: reviewBlocks, updated_at: '2026-11-16T00:00:01.000000Z' }), error: null }
    })
    vi.spyOn(api, 'setCourseReviewWork').mockResolvedValue({ data: { content_block: { id: 4, course_review_work: true }, cleared_block_ids: [3] }, error: null, status: 200 } as never)
    await mount()
    const mark = (index: number) => cards()[index].querySelector<HTMLInputElement>('[data-course-review-work-mark] input')!
    expect(mark(2).checked).toBe(true)

    await type(cards()[2].querySelector('input')!, 'Ticket prices, revised')
    await click(button('Save'))
    await click(mark(3))
    expect(api.setCourseReviewWork).toHaveBeenCalledWith(4, true, { move: false, replaceBlockId: undefined })
    await act(async () => release())
    await settle()

    expect(mark(3).checked).toBe(true)
    expect(mark(2).checked).toBe(false)
  })

  it('holds the other review marks while one saves and frees them after an error', async () => {
    let finish: (value: unknown) => void = () => {}
    vi.spyOn(api, 'setCourseReviewWork').mockImplementation(() => new Promise((resolve) => { finish = resolve }) as never)
    await mount()
    const mark = (index: number) => cards()[index].querySelector<HTMLInputElement>('[data-course-review-work-mark] input')!

    await click(mark(2))
    expect(mark(2).disabled).toBe(true)
    expect(mark(3).disabled).toBe(true)
    await act(async () => finish({ data: null, error: 'Couldn\'t update the course review mark. Try again.', status: 500 }))
    await settle()

    expect(mark(2).disabled).toBe(false)
    expect(mark(3).disabled).toBe(false)
    expect(mark(2).checked).toBe(false)
    expect(cards()[2].textContent).toContain('Couldn\'t update the course review mark')
  })

  it('keeps a local backup of unsaved edits and restores it only when asked', async () => {
    await mount()
    await type(cards()[2].querySelector('input')!, 'Typed before a crash')
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 500)) })
    expect(window.localStorage.getItem('csg:lesson-editor-draft:v1:1:2')).toContain('Typed before a crash')

    await act(async () => root.unmount())
    root = createRoot(container)
    await mount()
    expect(cards()[2].querySelector('input')!.value).toBe('Ticket prices')
    expect(container.textContent).toContain('This browser kept changes you didn\'t save')
    await click(button('Restore changes'))
    expect(cards()[2].querySelector('input')!.value).toBe('Typed before a crash')
    expect(save).not.toHaveBeenCalled()
    expect(container.textContent).toContain('Unsaved changes')

    await click(button('Save'))
    expect(sentLesson().blocks[2].title).toBe('Typed before a crash')
    await settle()
    expect(window.localStorage.getItem('csg:lesson-editor-draft:v1:1:2')).toBeNull()
  })

  it('offers no restore when the lesson was saved after the backup', async () => {
    window.localStorage.setItem('csg:lesson-editor-draft:v1:1:2', JSON.stringify({
      savedAt: Date.now(), baseUpdatedAt: '2026-11-15T00:00:00.000000Z',
      draft: { title: 'Old', required: true, release_day: 0, blocks: [], removed_block_ids: [], alignments: [] },
    }))
    await mount()
    expect(container.textContent).toContain('the lesson was saved since then')
    expect(button('Restore changes')).toBeUndefined()
    await click(button('Dismiss'))
    expect(window.localStorage.getItem('csg:lesson-editor-draft:v1:1:2')).toBeNull()
  })

  // L-3.1: the header names the lesson's place and Back goes where the editor was opened from.
  it('links the breadcrumb to the curriculum, module and lesson pages, and Back falls back to the lesson page', async () => {
    // The origin is remembered per tab; this tab has none.
    window.sessionStorage.clear()
    await mount('/admin/lessons/2/edit', null)
    const crumbs = Array.from(container.querySelectorAll<HTMLAnchorElement>('nav[aria-label="Breadcrumb"] a')).map((link) => [link.textContent, link.getAttribute('href')])
    expect(crumbs).toEqual([['Synthetic Web Lab', '/admin/curricula/1'], ['JavaScript basics', '/admin/modules/3'], ['2 · Make decisions', '/admin/lessons/2']])
    const back = container.querySelector<HTMLAnchorElement>('header a[data-back-link]')!
    expect(back.getAttribute('aria-label')).toBe('Back to lesson')
    await click(back)
    expect(router.state.location.pathname).toBe('/admin/lessons/2')
  })

  it('goes Back to Grading when opened from Grading', async () => {
    window.sessionStorage.clear()
    await mount('/admin/lessons/2/edit?return_to=%2Fadmin%2Fgrading%3Ffilter%3Dall', null)
    expect(container.querySelector('header a[data-back-link]')!.getAttribute('aria-label')).toBe('Back to Grading · All submissions')
  })

  it('shows the inspector for the lesson and for the selected block', async () => {
    await mount()
    const aside = container.querySelector('aside[aria-label="Settings"]')!
    expect(aside.textContent).toContain('Schedule')
    expect(aside.textContent).toContain('Objectives')
    expect(aside.textContent).toContain('Cohort 3')
    // "Used in" (L-3.1): the cohort, when the lesson opens there, View as student, and its work and help.
    expect(aside.textContent).toContain('Live program · Opened Tue, Nov 10')
    expect(aside.querySelector('a[href="/admin/cohorts/4/student-view/lessons/2"]')?.textContent).toContain('View as student')
    expect(aside.querySelector('a[href="/admin/grading?cohort_id=4&lesson_id=2&filter=all"]')?.textContent).toBe('5 submissions')
    expect(aside.querySelector('a[href="/admin/grading?cohort_id=4&lesson_id=2"]')?.textContent).toBe('2 waiting')
    expect(aside.querySelector('a[href="/admin/support?cohort_id=4&lesson_id=2"]')?.textContent).toBe('1 open help')

    await act(async () => cards()[2].dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await settle()
    expect(button('Exercise block', aside)!.getAttribute('aria-selected')).toBe('true')
    const submission = Array.from(aside.querySelectorAll('label')).find((label) => label.textContent === 'Submission type')!
    expect((document.getElementById(submission.htmlFor) as HTMLSelectElement).value).toBe('text_submission')
    expect(aside.querySelector<HTMLInputElement>('input[placeholder="ticket-price.js"]')!.value).toBe('tickets.js')
    expect(aside.textContent).toContain('Rubric')
    expect(aside.textContent).toContain('Students have work here (5 submissions)')

    await click(button('Lesson', aside))
    const day = aside.querySelector<HTMLSelectElement>('select[aria-label="Day"]')!
    await act(async () => {
      day.value = '1'
      day.dispatchEvent(new Event('change', { bubbles: true }))
    })
    expect(container.textContent).toContain('Week 1, Tue')
  })

  it('previews every block the way students see it', async () => {
    await mount()
    await click(button('Preview'))
    const preview = container.querySelector('[data-testid="lesson-preview"]')!
    expect(Array.from(preview.querySelectorAll('[data-preview-block]')).map((item) => item.getAttribute('data-preview-block')))
      .toEqual(['text', 'video', 'exercise', 'code_challenge', 'checkpoint', 'recording'])
    expect(router.state.location.search).toBe('?preview=true')
  })

  it('keeps a new rubric through inspector tabs and warns before leaving', async () => {
    await mount()
    await act(async () => cards()[2].dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await settle()
    const title = container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')!
    await type(title, 'Unfinished rubric')
    const unloading = new Event('beforeunload', { cancelable: true })
    window.dispatchEvent(unloading)
    expect(unloading.defaultPrevented).toBe(true)
    await click(button('Lesson'))
    await click(button('Exercise block'))
    expect(container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')!.value).toBe('Unfinished rubric')
    await click(container.querySelector<HTMLAnchorElement>('a[aria-label="Back to Content"]'))
    expect(document.body.textContent).toContain('Leave without saving?')
    await click(button('Keep editing'))
    expect(router.state.location.pathname).toBe('/admin/lessons/2/edit')
  })

  it.each([false, true])('keeps separate exercise check drafts and guards navigation with mobile Settings: %s', async (mobile) => {
    if (mobile) {
      vi.stubGlobal('innerWidth', 390)
      vi.stubGlobal('matchMedia', () => ({ matches: true, addEventListener: vi.fn(), removeEventListener: vi.fn() }))
    }
    vi.mocked(api.getLessonBlockEditor).mockResolvedValue({
      data: response({ content_blocks: blocks.map((block) => [3, 4].includes(block.id)
        ? { ...block, submission_type: 'prework_github_sync', submission_type_explicit: 'prework_github_sync' }
        : block) as LessonBlockEditorResponse['lesson']['content_blocks'] }),
      error: null,
    })
    vi.spyOn(api, 'getExerciseCheckPolicy').mockImplementation(async (id) => ({
      data: { content_block_id: id, active_policy: null, versions: [] }, error: null,
    }))
    const savePolicy = vi.spyOn(api, 'saveExerciseCheckPolicy').mockImplementation(async (id, rules) => {
      const policy = {
        id: 90, content_block_id: id, version: 1, active: true, required_checks: rules.required_checks,
        allowed_app_slugs: ['github-actions'], allowed_branch: rules.allowed_branch ?? null,
        expected_workflow_path: null, expected_workflow_sha: null,
        created_by_id: 1, created_by_name: 'Admin', created_at: null, updated_at: null,
      }
      return { data: { content_block_id: id, active_policy: policy, versions: [policy] }, error: null }
    })
    const checkInput = () => container.querySelector<HTMLInputElement>('input[placeholder="exercise-111"]')!
    const branchInput = () => container.querySelector<HTMLInputElement>('input[placeholder="main"]')!
    const closeSettings = async () => { if (mobile) await click(button('Close Settings', container)) }
    const selectExercise = async (index: number) => {
      await closeSettings()
      await act(async () => cards()[index].dispatchEvent(new Event('pointerdown', { bubbles: true })))
      if (mobile) await click(button('Settings', container))
      await settle()
    }
    const back = () => container.querySelector<HTMLAnchorElement>('a[aria-label="Back to Content"]')
    const hasUnloadGuard = () => {
      const event = new Event('beforeunload', { cancelable: true })
      window.dispatchEvent(event)
      return event.defaultPrevented
    }

    await mount('/admin/lessons/2/edit?block_id=3')
    await type(checkInput(), 'first-check')
    await type(branchInput(), 'release')
    await click(button('Lesson', container))
    await click(button('Exercise block', container))
    expect(checkInput().value).toBe('first-check')
    expect(branchInput().value).toBe('release')

    await selectExercise(3)
    expect(checkInput().value).toBe('')
    await type(checkInput(), 'second-check')
    await click(button('Add', container))
    await selectExercise(2)
    expect(checkInput().value).toBe('first-check')
    expect(container.querySelector('[aria-label="Remove second-check"]')).toBeNull()

    await closeSettings()
    expect(hasUnloadGuard()).toBe(true)
    await click(back())
    const leave = Array.from(container.querySelectorAll<HTMLElement>('[role="dialog"]')).at(-1)!
    expect(leave.textContent).toContain('This lesson has unsaved check rules')
    expect(button('Save and leave', leave)).toBeUndefined()
    await click(button('Keep editing', leave))
    expect(router.state.location.pathname).toBe('/admin/lessons/2/edit')
    if (mobile) await click(button('Settings', container))
    await click(button('Save check rules', container))
    expect(savePolicy).toHaveBeenCalledWith(3, expect.objectContaining({ required_checks: ['first-check'], allowed_branch: 'release' }))
    expect(hasUnloadGuard()).toBe(true)
    expect(save).not.toHaveBeenCalled()

    await selectExercise(3)
    expect(container.querySelector('[aria-label="Remove second-check"]')).toBeTruthy()
    await click(button('Reset check-rule edits', container))
    await closeSettings()
    expect(hasUnloadGuard()).toBe(false)
    await click(back())
    expect(router.state.location.pathname).toBe('/admin/content')
  })

  for (const keepOther of [false, true]) it(`drops deleted-block rubric drafts after save; remaining draft: ${keepOther}`, async () => {
    save.mockResolvedValue({ data: response({ content_blocks: blocks.filter((block) => block.id !== 4), content_blocks_count: blocks.length - 1, updated_at: '2026-11-16T00:00:05Z' }), error: null })
    await mount()
    if (keepOther) {
      await act(async () => cards()[2].dispatchEvent(new Event('pointerdown', { bubbles: true })))
      await settle()
      await type(container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')!, 'Keep this rubric')
    }
    await act(async () => cards()[3].dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await settle()
    await type(container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')!, 'Delete this rubric')
    await click(button('Delete code challenge block'))
    await click(button('Delete block'))
    await click(button('Save'))
    await settle()
    const event = new Event('beforeunload', { cancelable: true }); window.dispatchEvent(event)
    expect(event.defaultPrevented).toBe(keepOther)
    await click(container.querySelector<HTMLAnchorElement>('a[aria-label="Back to Content"]'))
    if (keepOther) {
      expect(document.querySelectorAll('[role="dialog"][aria-modal="true"]')).toHaveLength(1)
      expect(document.body.textContent).toContain('unfinished rubric text')
      await click(button('Keep editing'))
      await act(async () => cards()[2].dispatchEvent(new Event('pointerdown', { bubbles: true })))
      await settle()
      expect(container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')!.value).toBe('Keep this rubric')
    } else expect(router.state.location.pathname).toBe('/admin/content')
  })

  it('does not erase rubric edits made during a pending create across inspector tabs', async () => {
    let release!: (value: Awaited<ReturnType<typeof api.createRubric>>) => void
    vi.spyOn(api, 'createRubric').mockImplementation(() => new Promise((resolve) => { release = resolve }))
    await mount()
    await act(async () => cards()[3].dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await settle()
    await type(container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')!, 'Submitted rubric')
    await type(container.querySelector<HTMLInputElement>('input[aria-label="Criterion 1"]')!, 'First criterion')
    await click(button('Add rubric'))
    await click(button('Lesson'))
    await click(button('Code challenge block'))
    await type(container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')!, 'Later rubric edits')
    await act(async () => release({ data: { rubric: { id: 45, title: 'Submitted rubric', description: null, active: true, criteria: [] } }, error: null } as Awaited<ReturnType<typeof api.createRubric>>))
    await settle()
    expect(container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')!.value).toBe('Later rubric edits')
  })

  it('asks before leaving with unsaved edits and can save and leave', async () => {
    await mount()
    await type(cards()[2].querySelector('input')!, 'Changed title')
    await click(container.querySelector<HTMLAnchorElement>('a[aria-label="Back to Content"]'))
    expect(document.body.textContent).toContain('Leave without saving?')
    expect(button('Keep editing')).toBeTruthy()
    expect(button('Discard')).toBeTruthy()
    await click(button('Save and leave'))
    await settle()
    expect(save).toHaveBeenCalledTimes(1)
    expect(router.state.location.pathname).toBe('/admin/content')
  })

  for (const confirmation of ['video', 'reopen'] as const) it(`finishes Save and leave through the ${confirmation} confirmation with accessible focus`, async () => {
    if (confirmation === 'video') {
      save.mockResolvedValueOnce({ data: null, error: 'Confirm the watch reset.', status: 422, errorCode: 'confirm_watch_reset', errorBlockIds: [2] })
      await mount()
      await type(container.querySelector<HTMLInputElement>('input[aria-label="Video link"]')!, 'https://example.invalid/replacement')
    } else {
      vi.mocked(api.getLessonBlockEditor).mockResolvedValue({ data: { ...response(), completion_impact: { completed_learners: 1, cohorts: [] } }, error: null })
      await mount('/admin/lessons/2/edit?block=1&add_companion=1')
    }
    await click(container.querySelector<HTMLAnchorElement>('a[aria-label="Back to Content"]'))
    await click(button('Save and leave'))
    const dialogs = Array.from(document.querySelectorAll<HTMLElement>('[data-app-modal]'))
    const top = dialogs.at(-1)!
    const confirm = confirmation === 'video' ? 'Replace and reset watch time' : 'Add work and reopen'
    expect(top.textContent).toContain(confirm)
    const action = button(confirm, top)!
    await act(async () => action.focus())
    expect(document.activeElement).toBe(action)
    // Cancelling the confirmation returns to the protected draft, rather than hanging the leave request.
    await click(button(confirmation === 'video' ? 'Keep the old video' : 'Keep editing', top))
    await click(button('Keep editing'))
    expect(router.state.location.pathname).toBe('/admin/lessons/2/edit')
    const unload = new Event('beforeunload', { cancelable: true }); window.dispatchEvent(unload)
    expect(unload.defaultPrevented).toBe(true)
    if (confirmation === 'video') save.mockResolvedValueOnce({ data: null, error: 'Confirm the watch reset.', status: 422, errorCode: 'confirm_watch_reset', errorBlockIds: [2] })
    await click(container.querySelector<HTMLAnchorElement>('a[aria-label="Back to Content"]'))
    await click(button('Save and leave'))
    const retry = Array.from(document.querySelectorAll<HTMLElement>('[data-app-modal]')).at(-1)!
    await click(button(confirm, retry))
    await settle()
    expect(router.state.location.pathname).toBe('/admin/content')
    expect(document.querySelector('[role="dialog"]')).toBeNull()
    expect(sentLesson()).toMatchObject(confirmation === 'video' ? { confirm_watch_reset_block_ids: [2] } : { confirm_reopen_completed_count: 1 })
  })

  it('can keep editing or discard when leaving with unsaved edits', async () => {
    await mount()
    await type(cards()[2].querySelector('input')!, 'Changed title')
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 500)) })
    await click(container.querySelector<HTMLAnchorElement>('a[aria-label="Back to Content"]'))
    await click(button('Keep editing'))
    expect(router.state.location.pathname).toBe('/admin/lessons/2/edit')
    expect(cards()[2].querySelector('input')!.value).toBe('Changed title')

    await click(container.querySelector<HTMLAnchorElement>('a[aria-label="Back to Content"]'))
    await click(button('Discard'))
    await settle()
    expect(router.state.location.pathname).toBe('/admin/content')
    expect(save).not.toHaveBeenCalled()
    expect(window.localStorage.getItem('csg:lesson-editor-draft:v1:1:2')).toBeNull()
  })

  it('asks before replacing a watched video and resends the save with the blocks the server named', async () => {
    const message = 'Replacing the video in "Walkthrough" resets watch progress for 3 students. Confirm the reset to save.'
    save.mockResolvedValueOnce({ data: null, error: message, status: 422, errorCode: 'confirm_watch_reset', errorBlockIds: [2] })
    await mount()
    const link = container.querySelector<HTMLInputElement>('input[aria-label="Video link"]')
    expect(link).toBeTruthy()
    await type(link!, 'https://example.invalid/new-walkthrough')
    await click(button('Save'))

    expect(document.body.textContent).toContain(message)
    expect((save.mock.calls[0][1] as { confirm_watch_reset_block_ids?: number[] }).confirm_watch_reset_block_ids).toBeUndefined()
    await click(button('Replace and reset watch time'))
    expect(save).toHaveBeenCalledTimes(2)
    expect((sentLesson() as unknown as { confirm_watch_reset_block_ids: number[] }).confirm_watch_reset_block_ids).toEqual([2])
  })

  it('keeps edits and explains a conflict when another admin saved first', async () => {
    save.mockResolvedValueOnce({ data: null, error: 'Someone else saved this lesson after you opened it.', status: 409, errorCode: 'stale_editor' })
    await mount()
    await type(cards()[2].querySelector('input')!, 'Mine')
    await click(button('Save'))
    expect(container.querySelector('[role="alert"]')!.textContent).toContain('Someone else saved this lesson')
    expect(button('Reload latest version')).toBeTruthy()
    expect(cards()[2].querySelector('input')!.value).toBe('Mine')
    expect(container.textContent).toContain('Not saved: newer version')
  })

  it('refetches clean check rules on reload and preserves another exercise’s unfinished draft', async () => {
    const syncedBlocks = blocks.map((block) => [3, 4].includes(block.id)
      ? { ...block, submission_type: 'prework_github_sync', submission_type_explicit: 'prework_github_sync' }
      : block) as LessonBlockEditorResponse['lesson']['content_blocks']
    vi.mocked(api.getLessonBlockEditor)
      .mockResolvedValueOnce({ data: response({ content_blocks: syncedBlocks }), error: null })
      .mockResolvedValue({ data: response({ content_blocks: syncedBlocks, updated_at: '2026-11-16T00:00:05Z' }), error: null })
    save.mockResolvedValueOnce({ data: null, error: 'Someone else saved this lesson.', status: 409, errorCode: 'stale_editor' })

    let version = 1
    const getPolicy = vi.spyOn(api, 'getExerciseCheckPolicy').mockImplementation(async (id) => {
      const policy = {
        id: id * 10 + version, content_block_id: id, version, active: true, required_checks: [`check-${id}-v${version}`],
        allowed_app_slugs: ['github-actions'], allowed_branch: null, expected_workflow_path: null, expected_workflow_sha: null,
        created_by_id: 1, created_by_name: 'Admin', created_at: null, updated_at: null,
      }
      return { data: { content_block_id: id, active_policy: policy, versions: [policy] }, error: null }
    })
    const selectBlock = async (index: number) => {
      await act(async () => cards()[index].dispatchEvent(new Event('pointerdown', { bubbles: true })))
      await settle()
    }
    const checkInput = () => container.querySelector<HTMLInputElement>('input[placeholder="exercise-111"]')!

    await mount('/admin/lessons/2/edit?block_id=3')
    expect(button('Remove check-3-v1', container)).toBeTruthy()
    await selectBlock(3)
    await type(checkInput(), 'unfinished-check')
    await selectBlock(2)

    version = 2
    await type(cards()[2].querySelector('input')!, 'Conflicting title')
    await click(button('Save'))
    await click(button('Reload latest version'))

    expect(button('Remove check-3-v1', container)).toBeUndefined()
    expect(button('Remove check-3-v2', container)).toBeTruthy()
    expect(container.textContent).toContain('Active · 1 required check · Version 2')
    await selectBlock(3)
    expect(button('Remove check-4-v1', container)).toBeTruthy()
    expect(checkInput().value).toBe('unfinished-check')
    expect(getPolicy.mock.calls.map(([id]) => id)).toEqual([3, 4, 3])
  })
})

describe('lesson editing access', () => {
  const menuItems = async () => {
    await click(button('More lesson actions'))
    return Array.from(document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).map((item) => item.textContent)
  }

  it('shows an instructor without editing access the lesson read only, with who can edit', async () => {
    session.user = { id: 7, role: 'instructor', is_staff: true, is_admin: false }
    access = { can_edit: false, reason: 'no_grant', message: 'Only admins can edit lessons.', grants: [], shared_with: [], shared_with_others_count: 0, copy_cohorts: [], copy_of: null }
    await mount()

    expect(container.textContent).toContain('Read only.')
    expect(container.textContent).toContain('Ask an admin to give you editing access for your cohort.')
    expect(cards()).toHaveLength(0)
    expect(button('Save')).toBeUndefined()
    expect(api.getLearningObjectives).not.toHaveBeenCalled()
  })

  it('uses the saved layout for read-only staff and keeps the optional recording playable', async () => {
    session.user = { id: 7, role: 'instructor', is_staff: true, is_admin: false }
    access = { ...adminAccess, can_edit: false, reason: 'no_grant' }
    vi.mocked(api.getLessonBlockEditor).mockResolvedValue({ data: response({
      video_layout: 'steps',
      content_blocks: blocks.map((block) => block.id === 6 ? { ...block, metadata: { optional_extra: true } } : block),
    }), error: null })
    await mount()

    const parts = container.querySelector('nav[aria-label="Lesson video parts"]')
    expect(parts?.textContent).toContain('Walkthrough')
    expect(parts?.textContent).not.toContain('Class recording')
    const extra = Array.from(container.querySelectorAll('details')).find((item) => item.querySelector('summary')?.textContent?.includes('Optional:'))
    expect(extra?.querySelector('summary')?.textContent).toContain('Class recording')
    expect(extra?.querySelector('[data-preview-block="recording"]')).toBeNull()
    await act(async () => {
      extra!.open = true
      extra!.dispatchEvent(new Event('toggle'))
    })
    expect(extra?.querySelector('[data-preview-block="recording"]')?.getAttribute('data-staff-preview')).toBe('true')
  })

  it('names the other cohorts when a shared curriculum keeps a granted instructor read only', async () => {
    session.user = { id: 7, role: 'instructor', is_staff: true, is_admin: false }
    access = { can_edit: false, reason: 'shared', message: null, grants: [leonGrant], shared_with: [{ id: 5, name: 'Cohort 4' }], shared_with_others_count: 0, copy_cohorts: [], copy_of: null }
    await mount()

    expect(container.textContent).toContain('Read only: Cohort 4 shares this curriculum')
    expect(container.textContent).toContain('Leon gave you this access on Nov 14.')
  })

  it('lets a granted instructor on a shared curriculum make a copy for their cohort, then opens the lesson in the copy', async () => {
    session.user = { id: 7, role: 'instructor', is_staff: true, is_admin: false }
    access = { can_edit: false, reason: 'shared', message: null, grants: [leonGrant], shared_with: [{ id: 5, name: 'Cohort 4' }], shared_with_others_count: 0, copy_cohorts: [{ id: 3, name: 'Cohort 3' }], copy_of: null }
    const preview = vi.spyOn(api, 'getCurriculumCopyPreview').mockResolvedValue({ data: { curriculum_copy_preview: {
      cohort: { id: 3, name: 'Cohort 3' }, source_curriculum: { id: 1, name: 'Web Lab' }, copy_name: 'Web Lab (Cohort 3)', shared_with: [{ id: 5, name: 'Cohort 4' }], shared_with_others_count: 0,
      already_copied: false, copy_curriculum_id: null, can_copy: true, blockers: [],
      counts: { lessons: 4, progresses: 12, submissions: 3, module_assignments: 4, cohort_module_schedules: 1, knowledge_check_attempts: 0 },
    } }, error: null })
    const copy = vi.spyOn(api, 'copyCurriculumForCohort').mockResolvedValue({ data: { curriculum_copy: {
      id: 9, cohort: { id: 3, name: 'Cohort 3' }, source_curriculum: { id: 1, name: 'Web Lab' }, copy_curriculum: { id: 11, name: 'Web Lab (Cohort 3)' },
      created_by: { id: 7, full_name: 'Audreana Tester' }, created_at: '2026-11-16T00:00:00Z', already_copied: false, counts: {}, lesson_ids: { 2: 22 },
    } }, error: null })
    await mount()

    expect(container.textContent).toContain('Make a copy for Cohort 3 to change this lesson without affecting Cohort 4.')
    await click(button('Make a copy for Cohort 3'))
    await settle()
    expect(preview).toHaveBeenCalledWith(3, 1)
    const dialog = document.querySelector('[role="dialog"]')!
    expect(dialog.textContent).toContain('Make a copy for Cohort 3?')
    expect(dialog.textContent).toContain('Cohort 3 switches to its own copy of Web Lab (4 lessons). Its progress, submissions and release dates stay attached. Cohort 4 keeps the shared version.')
    expect(Array.from(dialog.querySelectorAll('[data-testid="copy-counts"] li')).map((item) => item.textContent)).toEqual(['12 steps with progress', '3 submissions', '5 release dates or access settings'])

    await click(button('Make a copy', dialog))
    await settle()
    expect(copy).toHaveBeenCalledWith(3, 1)
    expect(router.state.location.pathname).toBe('/admin/lessons/22/edit')
  })

  it("says when the editor is on a cohort's own copy, and offers admins a copy while cohorts share one", async () => {
    access = { ...adminAccess, copy_cohorts: [{ id: 3, name: 'Cohort 3' }, { id: 5, name: 'Cohort 4' }] }
    vi.spyOn(api, 'getLessonBlockEditor').mockImplementation(async () => ({ data: { ...response(), context: { ...response().context, used_in: [{ id: 3, name: 'Cohort 3', status: 'active', start_date: '2026-11-10' }, { id: 5, name: 'Cohort 4', status: 'active', start_date: '2027-01-12' }] } } as LessonBlockEditorResponse, error: null }))
    await mount()
    const sharing = button('Shared by 2 cohorts')!
    const details = document.getElementById(sharing.getAttribute('aria-controls')!)!
    expect(sharing.getAttribute('aria-expanded')).toBe('false')
    await click(sharing)
    expect(sharing.getAttribute('aria-expanded')).toBe('true')
    expect(details.textContent).toContain('Changes here show up for Cohort 3 and Cohort 4.')
    const copyButton = button('Make a copy for one cohort', details)!
    expect(copyButton).toBeTruthy()
    vi.spyOn(api, 'getCurriculumCopyPreview').mockResolvedValue({ data: { curriculum_copy_preview: {
      cohort: { id: 3, name: 'Cohort 3' }, source_curriculum: { id: 1, name: 'Web Lab' }, copy_name: 'Web Lab (Cohort 3)',
      shared_with: [{ id: 5, name: 'Cohort 4' }], shared_with_others_count: 0, already_copied: false, copy_curriculum_id: null,
      can_copy: true, blockers: [], counts: { lessons: 4 },
    } }, error: null })
    await click(copyButton)
    await settle()
    const copyDialog = document.querySelector('[role="dialog"]')!
    expect(copyDialog).toBeTruthy()
    expect(details.contains(copyDialog)).toBe(false)
    await click(button('Cancel', copyDialog))
    await settle()
    expect(container.textContent).toContain('To change it for one cohort only, make a copy first.')
    expect(button('Make a copy for one cohort')).toBeTruthy()

    await act(async () => root.unmount())
    root = createRoot(container)
    access = { ...adminAccess, copy_of: { cohort: { id: 3, name: 'Cohort 3' }, source_curriculum: { id: 1, name: 'Web Lab' }, created_at: '2026-11-16T00:00:00Z' } }
    vi.spyOn(api, 'getLessonBlockEditor').mockImplementation(async () => ({ data: response(), error: null }))
    await mount()
    expect(container.textContent).toContain("You're editing Cohort 3's copy.")
    expect(container.textContent).toContain('Other cohorts keep the shared Web Lab.')
  })

  it("won't start a copy while the editor has unsaved changes, so leaving can't save them on the shared lesson", async () => {
    access = { ...adminAccess, copy_cohorts: [{ id: 3, name: 'Cohort 3' }, { id: 5, name: 'Cohort 4' }] }
    const shared = (lesson?: Parameters<typeof response>[0]) => ({ ...response(lesson), context: { ...response().context, used_in: [{ id: 3, name: 'Cohort 3', status: 'active', start_date: '2026-11-10' }, { id: 5, name: 'Cohort 4', status: 'active', start_date: '2027-01-12' }] } }) as LessonBlockEditorResponse
    vi.spyOn(api, 'getLessonBlockEditor').mockImplementation(async () => ({ data: shared(), error: null }))
    save.mockImplementation(async (_id: number, lesson: { title?: string }) => ({ data: shared({ title: lesson.title, updated_at: '2026-11-16T00:00:05.000000Z' }), error: null }))
    const preview = vi.spyOn(api, 'getCurriculumCopyPreview')
    const copy = vi.spyOn(api, 'copyCurriculumForCohort')
    await mount()
    expect(button('Make a copy for one cohort')!.disabled).toBe(false)

    await type(cards()[2].querySelector<HTMLInputElement>('input')!, 'Ticket prices, edited')
    const action = button('Make a copy for one cohort')!
    expect(action.disabled).toBe(true)
    expect(document.getElementById(action.getAttribute('aria-describedby')!)?.textContent).toBe('Save or discard your changes first')
    await act(async () => action.click())
    await settle()
    expect(document.querySelector('[role="dialog"]')).toBeNull()
    expect(preview).not.toHaveBeenCalled()
    expect(copy).not.toHaveBeenCalled()

    // Saved (on the shared lesson, knowingly, as an admin): the copy can start.
    await click(button('Save'))
    expect(save).toHaveBeenCalledOnce()
    expect(button('Make a copy for one cohort')!.disabled).toBe(false)
    expect(button('Make a copy for one cohort')!.hasAttribute('aria-describedby')).toBe(false)
  })

  it('lets a granted instructor edit and save, says who gave the access, and keeps lesson structure for admins', async () => {
    session.user = { id: 7, role: 'instructor', is_staff: true, is_admin: false }
    access = { can_edit: true, reason: 'granted', message: null, grants: [leonGrant], shared_with: [], shared_with_others_count: 0, copy_cohorts: [], copy_of: null }
    await mount()

    expect(container.textContent).toContain("You can edit Cohort 3's lessons.")
    expect(container.textContent).toContain('Leon gave you this access on Nov 14.')
    expect(cards()).toHaveLength(blocks.length)
    expect(await menuItems()).toEqual(['Copy link'])
    await act(async () => document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })))

    await type(cards()[2].querySelector('input')!, 'Instructor title')
    await click(button('Save'))
    expect(save).toHaveBeenCalledTimes(1)
  })

  it('duplicates the lesson as an archived copy and opens it', async () => {
    const duplicate = vi.spyOn(api, 'duplicateLesson').mockResolvedValue({ data: { lesson: { ...response().lesson, id: 9, title: 'Make decisions (copy)', archived_at: '2026-11-16T00:00:00Z' } }, error: null })
    await mount()
    expect(await menuItems()).toEqual(['Unpublish to draft', 'Duplicate lesson', 'Move to week or day', 'Copy link', 'Archive lesson'])
    await click(Array.from(document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find((item) => item.textContent === 'Duplicate lesson'))
    expect(document.body.textContent).toContain('It starts archived on the same day')
    await click(Array.from(document.querySelectorAll<HTMLButtonElement>('[role="dialog"] button')).find((item) => item.textContent === 'Duplicate lesson'))

    expect(duplicate).toHaveBeenCalledWith(2)
    expect(router.state.location.pathname).toBe('/admin/lessons/9/edit')
  })

  function moveModules() {
    return [
      { id: 3, curriculum_id: 1, name: 'JavaScript basics', module_type: 'live_class', description: null, position: 0, total_days: null, day_offset: 0, schedule_days: 'weekdays', updated_at: '', scheduled_day_names: [], week_count: 1, lessons_count: 2, archived_lessons_count: 0, submissions_count: 0, deletion_blocked: false,
        lessons: [
          { id: 2, title: 'Make decisions', lesson_type: 'exercise', position: 0, release_day: 0, required: true, requires_submission: true, content_blocks_count: 6, archived_at: null, updated_at: '' },
          { id: 11, title: 'Loops', lesson_type: 'exercise', position: 0, release_day: 2, required: true, requires_submission: false, content_blocks_count: 1, archived_at: null, updated_at: '' },
        ] },
      { id: 8, curriculum_id: 1, name: 'The DOM', module_type: 'live_class', description: null, position: 1, total_days: null, day_offset: 14, schedule_days: 'mwf', updated_at: '', scheduled_day_names: [], week_count: 1, lessons_count: 0, archived_lessons_count: 0, submissions_count: 0, deletion_blocked: false, lessons: [] },
    ]
  }

  it('consumes the companion audit request across add save and move reloads', async () => {
    let saved = response()
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({ data: saved, error: null }))
    save.mockImplementation(async (_id: number, payload: { blocks: Array<{ id?: number; block_type: string; position: number; title?: string; body?: string; submission_type?: string }> }) => {
      saved = response({ updated_at: '2026-11-16T00:00:05.000000Z', content_blocks: payload.blocks.map((block, index) => ({ ...base, ...block, id: block.id || 100 + index, submission_type_explicit: block.submission_type })) as LessonBlockEditorResponse['lesson']['content_blocks'] })
      return { data: saved, error: null }
    })
    mockModules(moveModules())
    const impact = { learners_losing_access: 0, learners_with_work_losing_access: 0, learners_gaining_access: 0, self_paced_learners: false }
    const move = vi.spyOn(api, 'moveLesson').mockImplementation(async (_id, input) => {
      if (!input.dry_run) saved = { ...saved, lesson: { ...saved.lesson, release_day: 1 } }
      return { data: input.dry_run ? { impact } : { lesson: saved.lesson, impact }, error: null }
    })
    await mount('/admin/lessons/2/edit?block=1&add_companion=1')
    expect(cards()).toHaveLength(7)
    await click(button('Save'))
    expect(save).toHaveBeenCalledTimes(1)
    expect(router.state.location.search).not.toContain('add_companion')
    const dialog = await openMoveDialog()
    const day = dialog.querySelectorAll<HTMLSelectElement>('select')[1]
    await act(async () => { day.value = '1'; day.dispatchEvent(new Event('change', { bubbles: true })) })
    await click(button('Move lesson', dialog))
    expect(move).toHaveBeenCalledTimes(2)
    expect(cards()).toHaveLength(7)
    expect(cards().filter((card) => card.querySelector<HTMLInputElement>('input')?.value === 'Exercise: Your work').length).toBe(1)
    expect(button('Save')!.disabled).toBe(true)
    expect(vi.mocked(api.getLessonBlockEditor).mock.calls.length).toBeGreaterThan(1)
  })

  it('moves the lesson to another day and place, checking a module change with a dry run first', async () => {
    const modules = moveModules()
    vi.spyOn(api, 'getCurriculum').mockResolvedValue({ data: { curriculum: { id: 1, name: 'Synthetic Web Lab', description: null, total_weeks: null, status: 'active', updated_at: '', modules_count: 2, modules } }, error: null } as never)
    const impact = { learners_losing_access: 2, learners_with_work_losing_access: 0, learners_gaining_access: 0, self_paced_learners: false }
    const move = vi.spyOn(api, 'moveLesson').mockImplementation(async (_id, body) => ({ data: body.dry_run ? { impact } : { lesson: response().lesson, impact }, error: null }))
    await mount()
    await click(button('More lesson actions'))
    await click(Array.from(document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find((item) => item.textContent === 'Move to week or day'))
    await settle()

    const dialog = document.querySelector<HTMLElement>('[role="dialog"]')!
    const selects = () => Array.from(dialog.querySelectorAll<HTMLSelectElement>('select'))
    const choose = async (select: HTMLSelectElement, value: string) => {
      await act(async () => {
        select.value = value
        select.dispatchEvent(new Event('change', { bubbles: true }))
      })
    }
    await choose(selects()[1], '2')
    expect(Array.from(selects()[2].options).map((option) => option.textContent)).toEqual(['First', 'After "Loops"'])
    await choose(selects()[2], '1')
    // A day change can change who sees the lesson too, so it's checked first.
    await click(button('Move lesson', dialog))
    expect(move).toHaveBeenLastCalledWith(2, { module_id: 3, release_day: 2, position: 1, base_updated_at: '2026-11-16T00:00:00.000000Z', dry_run: true })
    await click(button('Move anyway', dialog))
    expect(move).toHaveBeenLastCalledWith(2, {
      module_id: 3, release_day: 2, position: 1, base_updated_at: '2026-11-16T00:00:00.000000Z',
      expected_impact: { learners_losing_access: 2, learners_gaining_access: 0, self_paced_learners: false },
    })

    move.mockClear()
    await mount()
    await click(button('More lesson actions'))
    await click(Array.from(document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find((item) => item.textContent === 'Move to week or day'))
    await settle()
    const second = Array.from(document.querySelectorAll<HTMLElement>('[role="dialog"]')).at(-1)!
    await choose(second.querySelectorAll('select')[0] as HTMLSelectElement, '8')
    await click(button('Move lesson', second))
    expect(move).toHaveBeenCalledTimes(1)
    expect(move.mock.calls[0][1]).toMatchObject({ module_id: 8, release_day: 0, dry_run: true })
    expect(second.textContent).toContain('2 students will stop seeing this lesson.')
    await click(button('Move anyway', second))
    expect(move).toHaveBeenCalledTimes(2)
    expect(move.mock.calls[1][1]).not.toHaveProperty('dry_run')
    expect(move.mock.calls[1][1]).toMatchObject({ module_id: 8, expected_impact: { learners_losing_access: 2, learners_gaining_access: 0, self_paced_learners: false } })
  })

  const openMoveDialog = async () => {
    await click(button('More lesson actions'))
    await click(Array.from(document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find((item) => item.textContent === 'Move to week or day'))
    await settle()
    return Array.from(document.querySelectorAll<HTMLElement>('[role="dialog"]')).at(-1)!
  }
  const chooseIn = async (select: HTMLSelectElement, value: string) => {
    await act(async () => {
      select.value = value
      select.dispatchEvent(new Event('change', { bubbles: true }))
    })
  }
  const mockModules = (modules = moveModules()) => vi.spyOn(api, 'getCurriculum').mockResolvedValue({ data: { curriculum: { id: 1, name: 'Synthetic Web Lab', description: null, total_weeks: null, status: 'active', updated_at: '', modules_count: modules.length, modules } }, error: null } as never)

  it('keeps a lesson\'s week among the day choices when it moves into a shorter module', async () => {
    const modules = moveModules()
    modules[0].lessons[0].release_day = 70
    vi.spyOn(api, 'getLessonBlockEditor').mockImplementation(async () => ({ data: response({ release_day: 70 }), error: null }))
    mockModules(modules)
    await mount()
    const dialog = await openMoveDialog()
    const selects = () => Array.from(dialog.querySelectorAll<HTMLSelectElement>('select'))
    await chooseIn(selects()[0], '8')

    // Day 70 is a Monday, which "The DOM" (Mon/Wed/Fri, one week) meets.
    expect(selects()[1].value).toBe('70')
    expect(Array.from(selects()[1].options).map((option) => option.value)).toContain('70')
    expect(selects()[1].selectedOptions[0].textContent).toBe('Week 11 · Monday')
  })

  it('ties a dry run to the destination it checked: controls wait for it, and a changed choice is checked again', async () => {
    mockModules()
    const impact = { learners_losing_access: 1, learners_with_work_losing_access: 0, learners_gaining_access: 0, self_paced_learners: false }
    let finishDryRun: (() => void) | null = null
    const move = vi.spyOn(api, 'moveLesson').mockImplementation((_id, body) => body.dry_run
      ? new Promise((resolve) => { finishDryRun = () => resolve({ data: { impact }, error: null }) })
      : Promise.resolve({ data: { lesson: response().lesson, impact }, error: null }) as never)
    await mount()
    const dialog = await openMoveDialog()
    const selects = () => Array.from(dialog.querySelectorAll<HTMLSelectElement>('select'))
    await chooseIn(selects()[0], '8')
    await click(button('Move lesson', dialog))

    // While the dry run is out, the destination can't change.
    expect(selects().every((select) => select.disabled)).toBe(true)
    expect(button('Moving…', dialog)?.disabled).toBe(true)
    await act(async () => { finishDryRun!() })
    await settle()
    expect(dialog.textContent).toContain('1 student will stop seeing this lesson.')

    // Choosing another day drops that answer; the next move checks the new day.
    await chooseIn(selects()[1], '2')
    expect(dialog.textContent).not.toContain('will stop seeing this lesson')
    expect(button('Move lesson', dialog)).toBeTruthy()
    await click(button('Move lesson', dialog))
    expect(move).toHaveBeenCalledTimes(2)
    expect(move.mock.calls[1][1]).toMatchObject({ module_id: 8, release_day: 2, dry_run: true })
    await act(async () => { finishDryRun!() })
    await settle()
    await click(button('Move anyway', dialog))
    expect(move.mock.calls[2][1]).toMatchObject({ module_id: 8, release_day: 2, expected_impact: { learners_losing_access: 1, learners_gaining_access: 0, self_paced_learners: false } })
  })

  it('shows the new numbers when the server says the impact changed since the dry run', async () => {
    mockModules()
    const checked = { learners_losing_access: 1, learners_with_work_losing_access: 0, learners_gaining_access: 0, self_paced_learners: false }
    const now = { ...checked, learners_gaining_access: 3 }
    const move = vi.spyOn(api, 'moveLesson').mockImplementation(async (_id, body) => body.dry_run
      ? { data: { impact: checked }, error: null }
      : body.expected_impact?.learners_gaining_access === 3
        ? { data: { lesson: response().lesson, impact: now }, error: null }
        : { data: null, error: 'Who can open this lesson changed since you checked.', errorCode: 'impact_changed', errorImpact: now } as never)
    await mount()
    const dialog = await openMoveDialog()
    await chooseIn(dialog.querySelectorAll('select')[0] as HTMLSelectElement, '8')
    await click(button('Move lesson', dialog))
    await click(button('Move anyway', dialog))

    expect(dialog.textContent).toContain('Who can open this lesson changed since you checked.')
    expect(dialog.textContent).toContain('3 students will start seeing it.')
    await click(button('Move anyway', dialog))
    expect(move.mock.calls.at(-1)![1]).toMatchObject({ expected_impact: { learners_losing_access: 1, learners_gaining_access: 3, self_paced_learners: false } })
  })

  it('preserves unfinished rubric text on a newly saved block when moving the lesson', async () => {
    const modules = moveModules()
    modules[0].lessons.push({ id: 12, title: 'Variables', lesson_type: 'reading', position: 1, release_day: 0, required: true, requires_submission: false, content_blocks_count: 1, archived_at: null, updated_at: '' })
    mockModules(modules)
    let saved = response()
    save.mockImplementation(async (_id: number, body: { blocks: Array<{ id?: number; block_type: string; title: string | null }> }) => {
      saved = response({ content_blocks: body.blocks.map((block, position) => ({ ...base, ...block, id: block.id || 99, position })), content_blocks_count: body.blocks.length })
      return { data: saved, error: null }
    })
    vi.spyOn(api, 'moveLesson').mockResolvedValue({ data: { lesson: response().lesson, impact: { learners_losing_access: 0, learners_with_work_losing_access: 0, learners_gaining_access: 0, self_paced_learners: false } }, error: null } as never)
    await mount()
    await click(button('Add block at the end'))
    await click(button('Exercise'))
    await settle()
    const newBlock = cards().at(-1)!
    await act(async () => newBlock.dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await settle()
    await type(container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')!, 'Unfinished new block rubric')
    await click(button('Save'))
    expect(button('Save')!.disabled).toBe(true)
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({ data: saved, error: null }))
    const dialog = await openMoveDialog()
    await chooseIn(dialog.querySelectorAll('select')[2] as HTMLSelectElement, '1')
    await click(button('Move lesson', dialog))
    await settle()
    expect(container.querySelector<HTMLInputElement>('input[placeholder="Ticket prices rubric"]')?.value).toBe('Unfinished new block rubric')
    const unload = new Event('beforeunload', { cancelable: true }); window.dispatchEvent(unload)
    expect(unload.defaultPrevented).toBe(true)
    await click(container.querySelector<HTMLAnchorElement>('a[aria-label="Back to Content"]'))
    expect(document.querySelector('[role="dialog"]')?.textContent).toContain('unfinished rubric text')
  })

  it('keeps the move dialog open, and the editor locked, until the moved lesson has reloaded', async () => {
    const modules = moveModules()
    modules[0].lessons.push({ id: 12, title: 'Variables', lesson_type: 'reading', position: 1, release_day: 0, required: true, requires_submission: false, content_blocks_count: 1, archived_at: null, updated_at: '' })
    mockModules(modules)
    let finishMove: (() => void) | null = null
    vi.spyOn(api, 'moveLesson').mockImplementation(() => new Promise((resolve) => {
      finishMove = () => resolve({ data: { lesson: response().lesson, impact: { learners_losing_access: 0, learners_with_work_losing_access: 0, learners_gaining_access: 0, self_paced_learners: false } }, error: null })
    }) as never)
    await mount()
    const dialog = await openMoveDialog()
    // Same day, new place: no dry run needed.
    vi.spyOn(api, 'getLessonBlockEditor').mockImplementation(async () => ({ data: response({ release_day: 0, position: 1, updated_at: '2026-11-16T00:00:09.000000Z' }), error: null }))
    await chooseIn(dialog.querySelectorAll('select')[2] as HTMLSelectElement, '1')
    await click(button('Move lesson', dialog))
    expect(api.moveLesson).toHaveBeenCalledWith(2, { module_id: 3, release_day: 0, position: 1, base_updated_at: '2026-11-16T00:00:00.000000Z' })

    expect(button('Cancel', dialog)?.disabled).toBe(true)
    await act(async () => document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })))
    await settle()
    expect(document.body.contains(dialog)).toBe(true)
    const loadsBefore = vi.mocked(api.getLessonBlockEditor).mock.calls.length

    await act(async () => { finishMove!() })
    await settle()
    await settle()
    expect(document.querySelector('[role="dialog"]')).toBeNull()
    expect(vi.mocked(api.getLessonBlockEditor).mock.calls.length).toBe(loadsBefore + 1)
  })
  it('blocks a move that would hide student work and explains it as access, not only assignment', async () => {
    vi.spyOn(api, 'getCurriculum').mockResolvedValue({ data: { curriculum: { id: 1, name: 'Synthetic Web Lab', description: null, total_weeks: null, status: 'active', updated_at: '', modules_count: 2, modules: moveModules() } }, error: null } as never)
    // The learner is assigned "The DOM", but it opens later: the server counts them.
    const impact = { learners_losing_access: 1, learners_with_work_losing_access: 1, learners_gaining_access: 0, self_paced_learners: false }
    const move = vi.spyOn(api, 'moveLesson').mockResolvedValue({ data: { impact }, error: null } as never)
    await mount()
    await click(button('More lesson actions'))
    await click(Array.from(document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find((item) => item.textContent === 'Move to week or day'))
    await settle()
    const dialog = Array.from(document.querySelectorAll<HTMLElement>('[role="dialog"]')).at(-1)!
    const moduleSelect = dialog.querySelectorAll('select')[0] as HTMLSelectElement
    await act(async () => {
      moduleSelect.value = '8'
      moduleSelect.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await click(button('Move lesson', dialog))

    expect(move).toHaveBeenCalledTimes(1)
    expect(move.mock.calls[0][1]).toMatchObject({ module_id: 8, dry_run: true })
    const alert = dialog.querySelector('[role="alert"]')!.textContent
    expect(alert).toContain('1 student with work in this lesson couldn\'t open it in "The DOM" on that day')
    expect(alert).toContain("that day hasn't opened for them yet, or it falls after their pause")
    expect(alert).toContain('choose a module and day that are already open to them')
    expect(alert).not.toContain("isn't assigned \"The DOM\"")
    expect(alert).not.toContain('Give them that module first')
    expect(button('Move anyway', dialog)?.disabled).toBe(true)
  })
})

describe('local backups without editing access', () => {
  it('keeps unsaved changes when editing access is off, and offers them as text to copy', async () => {
    const writeText = vi.fn(async () => undefined)
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
    session.user = { id: 7, role: 'instructor', is_staff: true, is_admin: false }
    const key = 'csg:lesson-editor-draft:v1:7:2'
    const kept = {
      savedAt: Date.now(), baseUpdatedAt: '2026-11-16T00:00:00.000000Z',
      draft: { title: 'Make decisions', required: true, release_day: 0, removed_block_ids: [], alignments: [],
        blocks: [{ key: 'b1', id: 1, block_type: 'text', title: 'Why', body: 'Typed before access changed', solution: '', filename: '', video_url: '', s3_video_key: null, s3_video_content_type: null, s3_video_size: null, submission_type: null, submission_config: {}, rubric_id: null, video_segments: [], metadata: {}, check: null, check_locked: false }] },
    }
    window.localStorage.setItem(key, JSON.stringify(kept))
    access = { can_edit: false, reason: 'shared', message: null, grants: [leonGrant], shared_with: [{ id: 5, name: 'Cohort 4' }], shared_with_others_count: 0, copy_cohorts: [], copy_of: null }
    await mount()
    await settle()

    expect(window.localStorage.getItem(key)).toContain('Typed before access changed')
    expect(container.textContent).toContain("You can't save them without editing access")
    await click(button('Copy unsaved changes'))
    expect(writeText).toHaveBeenCalledWith(expect.stringContaining('1. Text: Why\nTyped before access changed'))

    // Access comes back: the same backup is offered to restore.
    await act(async () => root.unmount())
    root = createRoot(container)
    access = { can_edit: true, reason: 'granted', message: null, grants: [leonGrant], shared_with: [], shared_with_others_count: 0, copy_cohorts: [], copy_of: null }
    await mount()
    expect(container.textContent).toContain('This browser kept changes you didn\'t save')
    expect(button('Restore changes')).toBeTruthy()
  })
})

describe('maintenance mode save and publish guards', () => {
  it('blocks every publish and save entry point while preserving the draft for non-exempt admins, and allows exempt platform owners', async () => {
    vi.spyOn(api, 'getLessonBlockEditor').mockImplementation(async () => ({ data: response({ published: false }), error: null }))
    const updateLesson = vi.spyOn(api, 'updateLesson').mockResolvedValue({ data: { lesson: response({ published: true }).lesson }, error: null })
    setMaintenanceState({ active: true, message: "We're doing scheduled maintenance.", endsAt: null, retryAfter: 300 })

    await mount()
    await settle()

    // Every Publish button (header + draft notice) is disabled during maintenance.
    const publishButtons = Array.from(container.querySelectorAll('button')).filter((el) => el.textContent?.includes('Publish lesson'))
    expect(publishButtons.length).toBe(2)
    for (const btn of publishButtons) expect(btn.disabled).toBe(true)

    // Overflow menu Publish item is also disabled.
    const moreBtn = container.querySelector<HTMLButtonElement>('button[aria-label="More lesson actions"]')
    expect(moreBtn).toBeTruthy()
    await click(moreBtn!)
    const menuPublish = Array.from(document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find((el) => el.textContent?.includes('Publish lesson'))
    expect(menuPublish).toBeTruthy()
    expect(menuPublish!.disabled).toBe(true)
    expect(updateLesson).not.toHaveBeenCalled()

    // Edit title, then press Cmd+S: runSave stays blocked, draft stays intact, and no API call fires.
    const titleInput = container.querySelector<HTMLInputElement>('input[value="Make decisions"]')
    expect(titleInput).toBeTruthy()
    await act(async () => {
      const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!
      setter.call(titleInput, 'Make decisions edited')
      titleInput!.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 's', metaKey: true, bubbles: true, cancelable: true }))
    })
    await settle()
    expect(save).not.toHaveBeenCalled()
    expect(titleInput!.value).toBe('Make decisions edited')
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('scheduled maintenance')

    // Platform owner exemption: Save and Publish remain enabled during maintenance.
    await act(async () => root.unmount())
    root = createRoot(container)
    session.user = { id: 1, role: 'admin', is_staff: true, is_admin: true, maintenance_exempt: true }
    await mount()
    await settle()

    const ownerPublishButtons = Array.from(container.querySelectorAll('button')).filter((el) => el.textContent?.includes('Publish lesson'))
    expect(ownerPublishButtons.length).toBe(2)
    for (const btn of ownerPublishButtons) expect(btn.disabled).toBe(false)

    const ownerTitleInput = container.querySelector<HTMLInputElement>('input[value="Make decisions"]')
    await act(async () => {
      const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!
      setter.call(ownerTitleInput, 'Owner verified edit')
      ownerTitleInput!.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 's', metaKey: true, bubbles: true, cancelable: true }))
    })
    await settle()
    expect(save).toHaveBeenCalledTimes(1)
  })

  it('shows AI study helper setting on exercise and code_challenge blocks defaulting to Not set, never on checkpoints, and saves changes', async () => {
    await mount()
    const allCards = cards()
    // Cards: 0 text, 1 video, 2 exercise, 3 code_challenge, 4 checkpoint, 5 recording
    const cardSelect = (index: number) => allCards[index].querySelector<HTMLSelectElement>('select[id$="-study-helper"]')

    expect(cardSelect(0)).toBeNull()
    expect(cardSelect(1)).toBeNull()
    expect(cardSelect(2)?.value).toBe('not_set')
    expect(cardSelect(3)?.value).toBe('not_set')
    expect(cardSelect(4)).toBeNull()
    expect(cardSelect(5)).toBeNull()

    // Inspector shows it for exercise & code_challenge, never for checkpoint
    const aside = container.querySelector('aside[aria-label="Settings"]')!
    await act(async () => allCards[4].dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await click(button('Checkpoint block', aside))
    expect(aside.textContent).not.toContain('AI study helper')

    await act(async () => allCards[2].dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await click(button('Exercise block', aside))
    expect(aside.textContent).toContain('AI study helper')

    // Change exercise to Hints on and code_challenge to No AI help
    const exerciseSelect = cardSelect(2)!
    const challengeSelect = cardSelect(3)!
    await act(async () => {
      exerciseSelect.value = 'hints_on'
      exerciseSelect.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await act(async () => {
      challengeSelect.value = 'no_ai_help'
      challengeSelect.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()

    expect(allCards[2].textContent).toContain('Hints on')
    expect(allCards[3].textContent).toContain('No AI help')

    await click(button('Save'))
    expect(save).toHaveBeenCalledTimes(1)
    const savedBlocks = (save.mock.calls.at(-1)![1] as { blocks: Array<{ id?: number; study_helper_setting?: string }> }).blocks
    expect(savedBlocks.find((item) => item.id === 3)?.study_helper_setting).toBe('hints_on')
    expect(savedBlocks.find((item) => item.id === 4)?.study_helper_setting).toBe('no_ai_help')
    expect(savedBlocks.find((item) => item.id === 5)).not.toHaveProperty('study_helper_setting')
  })

  it('says when the helper is paused on a saved Hints on block, and hides it once the draft moves off Hints on', async () => {
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({
      data: response({ content_blocks: blocks.map((block) => block.id === 3 ? { ...block, study_helper_setting: 'hints_on', study_helper_check: 'answer_changed' }
        : block.id === 4 ? { ...block, study_helper_setting: 'hints_on', study_helper_check: 'not_yet_checked' } : block) } as Partial<LessonBlockEditorResponse['lesson']>),
      error: null,
    }))
    await mount()
    const allCards = cards()
    const notice = (card: number) => allCards[card].querySelector('[data-study-helper-paused]')?.textContent
    expect(notice(2)).toBe('Helper paused: answer changed. Rerun needed.')
    expect(notice(3)).toBe('Helper paused: not yet checked.')

    const aside = container.querySelector('aside[aria-label="Settings"]')!
    await act(async () => allCards[2].dispatchEvent(new Event('pointerdown', { bubbles: true })))
    await click(button('Exercise block', aside))
    expect(aside.querySelector('[data-study-helper-paused]')?.textContent).toBe('Helper paused: answer changed. Rerun needed.')

    const select = allCards[3].querySelector<HTMLSelectElement>('select[id$="-study-helper"]')!
    await act(async () => {
      select.value = 'no_ai_help'
      select.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(notice(3)).toBeUndefined()
  })

  it('says nothing when a Hints on block passed its check', async () => {
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({
      data: response({ content_blocks: blocks.map((block) => block.id === 3 ? { ...block, study_helper_setting: 'hints_on', study_helper_check: 'passed' } : block) } as Partial<LessonBlockEditorResponse['lesson']>),
      error: null,
    }))
    await mount()
    expect(container.querySelector('[data-study-helper-paused]')).toBeNull()
    expect(cards()[2].textContent).toContain('Hints on')
  })
})

describe('course final project mark', () => {
  const markedResponse = () => response({ content_blocks: blocks.map((block) => block.id === 4 ? { ...block, study_helper_final_project: true } : block) } as Partial<LessonBlockEditorResponse['lesson']>)

  it('shows the mark to staff but only the platform owner can change it', async () => {
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({ data: markedResponse(), error: null }))
    await mount()
    expect(cards()[3].textContent).toContain('Final project')
    expect(container.querySelector('[data-final-project-mark]')).toBeNull()
  })

  it('saves the owner mark on its own, moves it between blocks, and never puts it in the lesson save', async () => {
    session.user = { ...session.user, is_platform_owner: true } as typeof session.user
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({ data: markedResponse(), error: null }))
    const mark = vi.spyOn(api, 'setStudyHelperFinalProject').mockResolvedValue({
      data: { content_block: { id: 3, study_helper_final_project: true }, cleared_block_ids: [4] }, error: null, status: 200,
    })
    await mount()

    const checkbox = (index: number) => cards()[index].querySelector<HTMLInputElement>('[data-final-project-mark] input[type="checkbox"]')
    expect(checkbox(0)).toBeNull()
    expect(checkbox(4)).toBeNull()
    expect(checkbox(2)?.checked).toBe(false)
    expect(checkbox(3)?.checked).toBe(true)

    await click(checkbox(2))
    expect(mark).toHaveBeenCalledWith(3, true)
    expect(checkbox(2)?.checked).toBe(true)
    expect(checkbox(3)?.checked).toBe(false)
    expect(cards()[2].textContent).toContain('Final project')
    expect(button('Save')?.disabled).toBe(true)

    const title = container.querySelector<HTMLInputElement>('input[value="Make decisions"]')!
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(title, 'Make decisions again')
      title.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await click(button('Save'))
    const savedBlocks = (save.mock.calls.at(-1)![1] as { blocks: Array<Record<string, unknown>> }).blocks
    expect(savedBlocks.every((item) => !('study_helper_final_project' in item))).toBe(true)
  })
  it('shows the study-helper badges on phones in a strip under the header, not inside the phone-hidden group', async () => {
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({
      data: response({ content_blocks: blocks.map((block) => block.id === 4 ? { ...block, study_helper_final_project: true, study_helper_setting: 'no_ai_help' } : block.id === 3 ? { ...block, study_helper_setting: 'hints_on' } : block) } as Partial<LessonBlockEditorResponse['lesson']>),
      error: null,
    }))
    await mount()
    const badges = (card: number, text: string) => Array.from(cards()[card].querySelectorAll<HTMLElement>('[data-tone]')).filter((item) => item.textContent === text)
    // One copy in the header (shown from sm up) and one in the phone strip (hidden from sm up).
    for (const [card, text] of [[3, 'Final project'], [3, 'No AI help'], [2, 'Hints on']] as const) {
      const found = badges(card, text)
      expect(found, `${text} badges`).toHaveLength(2)
      const phone = found.filter((item) => !item.closest('.hidden'))
      expect(phone, `${text} phone badge`).toHaveLength(1)
      expect(phone[0].closest('div')?.className).toContain('sm:hidden')
    }
    // A block with no study-helper badges gets no strip; learner-work counts keep their phone-hidden behavior.
    expect(cards()[0].querySelector('div.sm\\:hidden')).toBeNull()
    expect(badges(2, '5 submissions').every((item) => item.closest('.hidden'))).toBe(true)
    // Staff who aren't the platform owner get no one-click button.
    expect(button('Set to No AI help and save')).toBeUndefined()
  })

  it('confirms an owner mark with an inline Saved, and keeps the alert when saving fails', async () => {
    session.user = { ...session.user, is_platform_owner: true } as typeof session.user
    const mark = vi.spyOn(api, 'setStudyHelperFinalProject')
      .mockResolvedValueOnce({ data: { content_block: { id: 3, study_helper_final_project: true }, cleared_block_ids: [] }, error: null, status: 200 })
      .mockResolvedValueOnce({ data: null, error: 'Server said no.', status: 500 } as never)
    await mount()
    const markEl = (index: number) => cards()[index].querySelector<HTMLElement>('[data-final-project-mark]')!
    const status = (index: number) => markEl(index).querySelector<HTMLElement>('[aria-live="polite"]')!
    expect(status(2)).toBeTruthy()
    expect(status(2).textContent).toBe('')

    await click(markEl(2).querySelector('input'))
    expect(mark).toHaveBeenCalledWith(3, true)
    expect(status(2).textContent).toContain('Saved')
    expect(markEl(2).querySelector('[role="alert"]')).toBeNull()

    await click(markEl(3).querySelector('input'))
    expect(status(3).textContent).toBe('')
    expect(markEl(3).querySelector('[role="alert"]')?.textContent).toContain('Server said no.')
  })

  it('sets a marked block to No AI help in one click through the lesson save', async () => {
    session.user = { ...session.user, is_platform_owner: true } as typeof session.user
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({
      data: response({ content_blocks: blocks.map((block) => block.id === 4 ? { ...block, study_helper_final_project: true } : block.id === 3 ? { ...block, study_helper_final_project: false, study_helper_setting: 'hints_on' } : block) } as Partial<LessonBlockEditorResponse['lesson']>),
      error: null,
    }))
    await mount()
    const setButton = (index: number) => button('Set to No AI help and save', cards()[index])
    expect(setButton(2)).toBeUndefined()
    expect(cards()[3].textContent).toContain('Set it to No AI help.')
    expect(setButton(3)?.disabled).toBe(false)

    await click(setButton(3))
    await settle()
    expect(save).toHaveBeenCalledTimes(1)
    const savedBlocks = (save.mock.calls.at(-1)![1] as { blocks: Array<{ id?: number; study_helper_setting?: string }> }).blocks
    expect(savedBlocks.find((item) => item.id === 4)?.study_helper_setting).toBe('no_ai_help')
    expect(cards()[3].querySelector<HTMLSelectElement>('select[id$="-study-helper"]')?.value).toBe('no_ai_help')
    expect(setButton(3)?.disabled).toBe(true)
    expect(cards()[3].textContent).toContain('It is set to No AI help.')
    expect(button('Save')?.disabled).toBe(true)
  })
  const markedOwner = () => {
    session.user = { ...session.user, is_platform_owner: true } as typeof session.user
    vi.mocked(api.getLessonBlockEditor).mockImplementation(async () => ({
      data: response({ content_blocks: blocks.map((block) => block.id === 4 ? { ...block, study_helper_final_project: true } : block.id === 3 ? { ...block, study_helper_final_project: false, study_helper_setting: 'hints_on' } : block) } as Partial<LessonBlockEditorResponse['lesson']>),
      error: null,
    }))
  }
  const savesNote = 'This also saves your other unsaved changes in this lesson.'

  it('labels the one-click button as a save and warns only when other edits are unsaved', async () => {
    markedOwner()
    await mount()
    expect(button('Set to No AI help and save', cards()[3])).toBeTruthy()
    expect(button('Set to No AI help', cards()[3])).toBeUndefined()
    expect(cards()[3].textContent).not.toContain(savesNote)

    await type(cards()[2].querySelector('input')!, 'Edited')
    expect(cards()[3].textContent).toContain(savesNote)
    expect(button('Set to No AI help and save', cards()[3])?.disabled).toBe(false)

    await click(button('Save'))
    expect(cards()[3].textContent).not.toContain(savesNote)
  })

  it('removes the inline Saved about four seconds after the mark saves', async () => {
    session.user = { ...session.user, is_platform_owner: true } as typeof session.user
    vi.spyOn(api, 'setStudyHelperFinalProject').mockResolvedValue({
      data: { content_block: { id: 3, study_helper_final_project: true }, cleared_block_ids: [] }, error: null, status: 200,
    })
    await mount()
    const markEl = cards()[2].querySelector<HTMLElement>('[data-final-project-mark]')!
    const status = () => markEl.querySelector<HTMLElement>('[aria-live="polite"]')!.textContent
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      await act(async () => markEl.querySelector('input')!.click())
      expect(status()).toContain('Saved')
      await act(async () => { vi.advanceTimersByTime(3900) })
      expect(status()).toContain('Saved')
      await act(async () => { vi.advanceTimersByTime(200) })
      expect(status()).toBe('')
    } finally {
      vi.useRealTimers()
    }
  })

  const oneClick = () => button('Set to No AI help and save', cards()[3])

  it('disables the one-click button after a save conflict', async () => {
    markedOwner()
    save.mockResolvedValueOnce({ data: null, error: 'Someone else saved this lesson.', status: 409, errorCode: 'stale_editor' })
    await mount()
    await type(cards()[2].querySelector('input')!, 'Mine')
    await click(button('Save'))
    expect(container.textContent).toContain('Not saved: newer version')
    expect(oneClick()?.disabled).toBe(true)
  })

  it('disables the one-click button while the lesson saves', async () => {
    markedOwner()
    let release!: () => void
    save.mockImplementation(async () => {
      await new Promise<void>((resolve) => { release = resolve })
      return { data: response(), error: null }
    })
    await mount()
    await click(oneClick())
    expect(oneClick()?.disabled).toBe(true)
    await act(async () => { release() })
    await settle()
  })

  it('disables the one-click button while the checkbox saves', async () => {
    markedOwner()
    let finishMark!: () => void
    vi.spyOn(api, 'setStudyHelperFinalProject').mockImplementation(() => new Promise((resolve) => {
      finishMark = () => resolve({ data: { content_block: { id: 4, study_helper_final_project: true }, cleared_block_ids: [] }, error: null, status: 200 })
    }))
    await mount()
    expect(oneClick()?.disabled).toBe(false)
    await act(async () => cards()[3].querySelector<HTMLInputElement>('[data-final-project-mark] input')!.click())
    expect(oneClick()?.disabled).toBe(true)
    await act(async () => { finishMark() })
    await settle()
    expect(oneClick()?.disabled).toBe(false)
  })

  it('disables the one-click button while writes are paused', async () => {
    markedOwner()
    setMaintenanceState({ active: true, message: "We're doing scheduled maintenance.", endsAt: null, retryAfter: 300 })
    await mount()
    expect(oneClick()?.disabled).toBe(true)
  })
})
