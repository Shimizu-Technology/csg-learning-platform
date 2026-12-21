// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { CourseReviewWorkMark } from './CourseReviewWorkMark'

const apiMock = vi.hoisted(() => ({ setCourseReviewWork: vi.fn() }))
vi.mock('../../../lib/api', () => ({ api: apiMock }))

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>

afterEach(() => {
  act(() => root?.unmount())
  host?.remove()
  vi.clearAllMocks()
})

async function renderMark(props: Parameters<typeof CourseReviewWorkMark>[0]) {
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
  await act(async () => root.render(<MemoryRouter><CourseReviewWorkMark {...props} /></MemoryRouter>))
}

describe('CourseReviewWorkMark', () => {
  it('marks a block and reports the saved state', async () => {
    const onMarked = vi.fn()
    apiMock.setCourseReviewWork.mockResolvedValue({
      data: { content_block: { id: 10, course_review_work: true }, cleared_block_ids: [] },
      error: null,
      status: 200,
    })
    await renderMark({ blockId: 10, marked: false, onMarked })
    const checkbox = host.querySelector<HTMLInputElement>('input[type="checkbox"]')!
    await act(async () => checkbox.click())
    expect(apiMock.setCourseReviewWork).toHaveBeenCalledWith(10, true, { move: false })
    expect(onMarked).toHaveBeenCalledWith({ id: 10, marked: true, clearedIds: [] })
    expect(host.textContent).toContain('Saved')
  })

  it('names the currently marked block on 409 conflict and lets staff move the mark on purpose', async () => {
    const onMarked = vi.fn()
    apiMock.setCourseReviewWork
      .mockResolvedValueOnce({
        data: null,
        error: '"Warmup exercise" in "Practice" is already marked as this course\'s reviewed work. Move the mark here to replace it.',
        errorCode: 'course_review_work_already_marked',
        errorCurrentBlock: { id: 5, title: 'Warmup exercise', lesson_id: 2, lesson_title: 'Practice' },
        status: 409,
      })
      .mockResolvedValueOnce({
        data: { content_block: { id: 10, course_review_work: true }, cleared_block_ids: [5] },
        error: null,
        status: 200,
      })

    await renderMark({
      blockId: 10,
      marked: false,
      currentMarkedBlock: { id: 5, title: 'Warmup exercise', lesson_id: 2, lesson_title: 'Practice' },
      onMarked,
    })
    expect(host.textContent).toContain('Currently marked: "Warmup exercise" in "Practice"')

    const checkbox = host.querySelector<HTMLInputElement>('input[type="checkbox"]')!
    await act(async () => checkbox.click())
    expect(onMarked).not.toHaveBeenCalled()
    expect(host.querySelector('[role="alert"]')?.textContent).toContain('Warmup exercise')
    expect(host.querySelector('[role="alert"]')?.textContent).toContain('Practice')

    const moveButton = [...host.querySelectorAll('button')].find((b) => b.textContent === 'Move mark here')!
    await act(async () => moveButton.click())
    expect(apiMock.setCourseReviewWork).toHaveBeenLastCalledWith(10, true, { move: true, replaceBlockId: 5 })
    expect(onMarked).toHaveBeenCalledWith({ id: 10, marked: true, clearedIds: [5] })
    expect(host.querySelector('[role="alert"]')).toBeNull()
  })

  it('leaves the existing mark unchanged when staff cancel moving it', async () => {
    const onMarked = vi.fn()
    apiMock.setCourseReviewWork.mockResolvedValueOnce({
      data: null,
      error: '"Warmup exercise" in "Practice" is already marked as this course\'s reviewed work. Move the mark here to replace it.',
      errorCode: 'course_review_work_already_marked',
      errorCurrentBlock: { id: 5, title: 'Warmup exercise', lesson_id: 2, lesson_title: 'Practice' },
      status: 409,
    })
    await renderMark({ blockId: 10, marked: false, onMarked })
    await act(async () => host.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click())
    const cancelButton = [...host.querySelectorAll('button')].find((b) => b.textContent === 'Cancel')!
    await act(async () => cancelButton.click())
    expect(host.querySelector('[role="alert"]')).toBeNull()
    expect(onMarked).not.toHaveBeenCalled()
  })
})
