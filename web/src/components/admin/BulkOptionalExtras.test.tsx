// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
const mocks = vi.hoisted(() => ({ previewOptionalExtras: vi.fn(), applyOptionalExtras: vi.fn(), success: vi.fn() }))
vi.mock('../../lib/api', () => ({ api: mocks }))
vi.mock('../shared/RecordLink', () => ({ RecordLink: ({ children }: { children: React.ReactNode }) => <a>{children}</a> }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: mocks.success }) }))
vi.mock('../shared/Modal', () => ({
  Modal: ({ open, children, title, footer }: { open: boolean; children: React.ReactNode; title: string; footer: React.ReactNode }) =>
    open ? <div role="dialog" aria-label={title}>{children}{footer}</div> : null,
}))
import { BulkOptionalExtrasAction, optionalExtrasOutcome, optionalExtrasSummary } from './BulkOptionalExtras'

const lesson = (id: number, title: string, blocks: Array<[number, string]>, reason?: string) => ({
  id, title, module: { id: 3, name: 'Week 1' }, required: true,
  blocks: blocks.map(([blockId, blockTitle]) => ({ id: blockId, title: blockTitle, block_type: 'recording' as const })), ...(reason ? { reason } : {}),
})
const guard = 'Every block would be optional. A required lesson needs at least one required block.'
const preview = (filter: string) => ({ data: { optional_extras: {
  filter, video_count: filter === 'all' ? 3 : 2, lesson_count: 2,
  lessons: [lesson(10, 'Build a task list', filter === 'all' ? [[1, 'Class recording'], [2, 'Walkthrough']] : [[1, 'Class recording']]), lesson(11, 'Bonus class', [[4, 'Bonus']])],
  skipped: [lesson(12, 'Monday class', [[5, 'Part 1'], [6, 'Part 2']], guard)],
} } })

let host: HTMLDivElement
let root: Root
beforeEach(() => { vi.clearAllMocks(); host = document.createElement('div'); document.body.append(host); root = createRoot(host) })
afterEach(() => { act(() => root.unmount()); host.remove() })
const button = (text: string) => Array.from(document.querySelectorAll('button')).find((item) => item.textContent?.includes(text))!

it('summarizes the count before saving', () => {
  expect(optionalExtrasSummary({ video_count: 1, lesson_count: 1 })).toBe('1 video in 1 lesson will become optional')
  expect(optionalExtrasSummary({ video_count: 5, lesson_count: 3 })).toBe('5 videos in 3 lessons will become optional')
  expect(optionalExtrasSummary({ video_count: 0, lesson_count: 0 })).toBe('No videos will change.')
})

it('previews class recordings, names guarded lessons, and applies exactly the previewed videos', async () => {
  mocks.previewOptionalExtras.mockImplementation(async (_id: number, { filter }: { filter: string }) => preview(filter))
  mocks.applyOptionalExtras.mockResolvedValue({ data: { optional_extras: { filter: 'all', video_count: 3, lesson_count: 2, lessons: [], skipped: [] } } })
  await act(async () => root.render(<MemoryRouter><BulkOptionalExtrasAction curriculumId={7} moduleId={3} scope="the Week 1 module" /></MemoryRouter>))
  await act(async () => button('Make videos optional').click())

  expect(mocks.previewOptionalExtras).toHaveBeenLastCalledWith(7, { module_id: 3, filter: 'class_recordings' })
  expect(document.querySelector('[role="status"]')?.textContent).toBe('2 videos in 2 lessons will become optional')
  expect(document.body.textContent).toContain('1 lesson left as it is')
  expect(document.body.textContent).toContain(`Monday class: ${guard}`)
  expect(mocks.applyOptionalExtras).not.toHaveBeenCalled()

  const all = Array.from(document.querySelectorAll<HTMLInputElement>('input[type="radio"]'))[1]
  await act(async () => all.click())
  expect(mocks.previewOptionalExtras).toHaveBeenLastCalledWith(7, { module_id: 3, filter: 'all' })
  expect(document.querySelector('[role="status"]')?.textContent).toBe('3 videos in 2 lessons will become optional')

  await act(async () => button('Make 3 videos optional').click())
  expect(mocks.applyOptionalExtras).toHaveBeenCalledWith(7, { block_ids: [1, 2, 4], module_id: 3, filter: 'all' })
  expect(mocks.success).toHaveBeenCalledWith('3 videos are now optional')
  expect(document.querySelector('[role="dialog"]')).toBeNull()
})

it('keeps the dialog open to show lessons skipped while saving, and shows errors', async () => {
  mocks.previewOptionalExtras.mockResolvedValue(preview('class_recordings'))
  mocks.applyOptionalExtras.mockResolvedValueOnce({ error: 'You no longer have lesson editing access.' })
  await act(async () => root.render(<MemoryRouter><BulkOptionalExtrasAction curriculumId={7} scope="every module" /></MemoryRouter>))
  await act(async () => button('Make videos optional').click())
  await act(async () => button('Make 2 videos optional').click())
  expect(document.querySelector('[role="alert"]')?.textContent).toBe('You no longer have lesson editing access.')

  mocks.applyOptionalExtras.mockResolvedValueOnce({ data: { optional_extras: {
    filter: 'class_recordings', video_count: 1, lesson_count: 1, lessons: [lesson(11, 'Bonus class', [[4, 'Bonus']])],
    skipped: [lesson(10, 'Build a task list', [], guard)],
  } } })
  await act(async () => button('Make 2 videos optional').click())
  expect(mocks.success).not.toHaveBeenCalled()
  expect(document.querySelector('[role="dialog"]')).not.toBeNull()
  expect(document.querySelector('[role="status"]')?.textContent).toBe('1 video changed; 1 lesson skipped')
  expect(document.body.textContent).toContain(`Build a task list: ${guard}`)
  expect(button('Make 1 video optional')).toBeUndefined()
  await act(async () => button('Done').click())
  expect(document.querySelector('[role="dialog"]')).toBeNull()
  expect(mocks.applyOptionalExtras).toHaveBeenCalledTimes(2)
})

it('disables saving when nothing would change', async () => {
  mocks.previewOptionalExtras.mockResolvedValue({ data: { optional_extras: { filter: 'class_recordings', video_count: 0, lesson_count: 0, lessons: [], skipped: [] } } })
  await act(async () => root.render(<MemoryRouter><BulkOptionalExtrasAction curriculumId={7} scope="every module" /></MemoryRouter>))
  await act(async () => button('Make videos optional').click())
  expect(button('Nothing to change').disabled).toBe(true)
})

it('says when previewed videos are no longer in the curriculum', async () => {
  mocks.previewOptionalExtras.mockResolvedValue(preview('class_recordings'))
  mocks.applyOptionalExtras.mockResolvedValue({ data: { optional_extras: {
    filter: 'class_recordings', video_count: 1, lesson_count: 1, lessons: [lesson(11, 'Bonus class', [[4, 'Bonus']])], skipped: [], unavailable_video_count: 1,
  } } })
  await act(async () => root.render(<MemoryRouter><BulkOptionalExtrasAction curriculumId={7} scope="every module" /></MemoryRouter>))
  await act(async () => button('Make videos optional').click())
  await act(async () => button('Make 2 videos optional').click())
  expect(document.querySelector('[role="status"]')?.textContent).toBe('1 video changed; 1 video skipped')
  expect(document.body.textContent).toContain('1 video from the preview is no longer in this curriculum, so it was left alone.')
  expect(button('Done')).toBeDefined()
})

it('describes partial, empty and full outcomes', () => {
  const skipped = [lesson(12, 'Monday class', [], guard)]
  expect(optionalExtrasOutcome({ video_count: 3, skipped: [], unavailable_video_count: undefined })).toBe('3 videos are now optional')
  expect(optionalExtrasOutcome({ video_count: 2, skipped, unavailable_video_count: 2 })).toBe('2 videos changed; 1 lesson and 2 videos skipped')
  expect(optionalExtrasOutcome({ video_count: 0, skipped, unavailable_video_count: undefined })).toBe('No videos were changed')
})

it('shows a busy save as an error, keeps the preview, and lets them try again', async () => {
  mocks.previewOptionalExtras.mockResolvedValue(preview('class_recordings'))
  mocks.applyOptionalExtras.mockResolvedValueOnce({ data: { optional_extras: {
    filter: 'class_recordings', video_count: 0, lesson_count: 0, lessons: [], busy: true,
    skipped: [lesson(10, 'Build a task list', [], 'Someone else is editing these lessons. Nothing was changed. Try again.')],
  } } })
  await act(async () => root.render(<MemoryRouter><BulkOptionalExtrasAction curriculumId={7} scope="every module" /></MemoryRouter>))
  await act(async () => button('Make videos optional').click())
  await act(async () => button('Make 2 videos optional').click())
  expect(document.querySelector('[role="alert"]')?.textContent).toBe('Someone else is editing these lessons. Nothing was changed. Try again.')
  expect(mocks.success).not.toHaveBeenCalled()
  expect(document.querySelector('[role="status"]')?.textContent).toBe('2 videos in 2 lessons will become optional')
  expect(button('Make 2 videos optional').disabled).toBe(false)
})

it('shows a save that changed nothing as a notice with the reasons, not a success', async () => {
  mocks.previewOptionalExtras.mockResolvedValue(preview('class_recordings'))
  mocks.applyOptionalExtras.mockResolvedValueOnce({ data: { optional_extras: {
    filter: 'class_recordings', video_count: 0, lesson_count: 0, lessons: [],
    skipped: [lesson(10, 'Build a task list', [], guard), lesson(11, 'Bonus class', [], 'This lesson was archived after the preview.')],
  } } })
  await act(async () => root.render(<MemoryRouter><BulkOptionalExtrasAction curriculumId={7} scope="every module" /></MemoryRouter>))
  await act(async () => button('Make videos optional').click())
  await act(async () => button('Make 2 videos optional').click())
  expect(mocks.success).not.toHaveBeenCalled()
  const status = document.querySelector('[role="status"]')!
  expect(status.textContent).toBe('No videos were changed')
  expect(status.className).toContain('text-warning-ink')
  expect(document.body.textContent).toContain(`Build a task list: ${guard}`)
  expect(document.body.textContent).toContain('Bonus class: This lesson was archived after the preview.')
  expect(button('Done')).toBeDefined()
})

it('refuses more videos than one save allows', async () => {
  mocks.previewOptionalExtras.mockResolvedValue({ data: { optional_extras: { ...preview('class_recordings').data.optional_extras, video_count: 301, max_video_count: 300 } } })
  await act(async () => root.render(<MemoryRouter><BulkOptionalExtrasAction curriculumId={7} scope="every module" /></MemoryRouter>))
  await act(async () => button('Make videos optional').click())
  expect(document.body.textContent).toContain("That's more than 300 videos at once. Choose one module at a time.")
  expect(button('Make 301 videos optional').disabled).toBe(true)
})
